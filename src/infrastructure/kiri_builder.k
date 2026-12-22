// Infrastructure Layer: Kiri Image Builder & Live Update Adapter
// Reuses kact's existing pure-K `kiri`, `tar`, `crypto`, `val` modules.
// Directly integrates with ./k3s containers (`k3s_<ns>_<pod>_<uid8>`) for millisecond Live Update!

namespace kiri_builder;

import std;
import os;
import kboot_ddd;
import src.val;
import src.crypto;
import src.tar;
import src.kiri;
import src.domain.workspace_ctx;
import src.domain.scheduler_ctx;
import .kcl_loader;
import .local_process;

// Detect Kiri/Docker-compatible runtime socket (Kiri default -> OrbStack -> /var/run/docker.sock)
fn detect_dev_endpoint(override_uri: const u8[:], ep_out: kiri::Endpoint&) -> bool {
    let ep1, ok1 = kiri::detect_endpoint(override_uri);
    if ok1 && kiri::ping(ep1) {
        ep_out = ep1;
        return true;
    }
    if override_uri.len > 0 && override_uri != "-" { return false; }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let orb = str(home[..], "/.orbstack/run/docker.sock");
        let ep2, ok2 = kiri::parse_endpoint(orb[..]);
        if ok2 && kiri::ping(ep2) { ep_out = ep2; return true; }
    }
    let ep3, ok3 = kiri::parse_endpoint("/var/run/docker.sock");
    if ok3 && kiri::ping(ep3) { ep_out = ep3; return true; }
    return false;
}

// Strip optional :tag suffix (only after the last '/') so registry:port/repo:tag -> registry:port/repo
fn strip_image_tag(ref_s: const u8[:]) -> const u8[:] {
    let last_slash = rfind(ref_s, "/");
    let last_colon = rfind(ref_s, ":");
    if last_colon > last_slash {
        return ref_s[..last_colon];
    }
    return ref_s;
}

// Compute short 12-hex content hash tag for deterministic K8s image rollout
fn compute_image_tag(img: const workspace_ctx::ImageSpec&, tar_bytes: const u8[:], registry: const u8[:], tag_out: u8[>..]&) {
    tag_out.clear();
    let full_hex = kact_crypto::sha256_hex(tar_bytes);
    let hex = if full_hex.len >= 12 { full_hex[..12] } else { full_hex[..] };
    let base_ref = strip_image_tag(img.ref[..]);
    if registry.len > 0 && find(base_ref, "/") < 0 {
        format(tag_out, registry, "/", base_ref, ":kact-", hex[..]);
    } else if registry.len > 0 && !starts_with(base_ref, registry) && find(base_ref, ".") < 0 {
        format(tag_out, registry, "/", base_ref, ":kact-", hex[..]);
    } else {
        format(tag_out, base_ref, ":kact-", hex[..]);
    }
}

// Build container image via custom_cmd OR Kiri Forge / Tar API
fn build_image(ep: const kiri::Endpoint&, ws: const workspace_ctx::DevWorkspace&,
               base_dir: const u8[:], img: const workspace_ctx::ImageSpec&,
               tag_out: u8[>..]&, log_out: u8[>..]&) -> kboot_ddd::DomainError {
    log_out.clear();
    tag_out.clear();

    // Option A: custom_cmd build
    if img.custom_cmd.len > 0 {
        var nb: u8[>..] = [];
        format(nb, kboot_ddd::now_ms());
        format(tag_out, img.ref[..], ":kact-", nb[..]);
        var env_nul: u8[>..] = [];
        env_nul.append("EXPECTED_REF=");
        env_nul.append(tag_out[..]);
        env_nul.push(0);
        env_nul.push(0);
        let rc = local_process::run_shell_sync(img.custom_cmd[..], base_dir, env_nul[..], 300000, log_out);
        if rc != 0 {
            return kboot_ddd::err_infra("custom_build", str("custom_cmd exited with code ", rc)[..]);
        }
        return kboot_ddd::ok_err();
    }

    // Option B: Kiri native build (Forge / tar)
    let ctx_dir = kcl_loader::path_join_rel(base_dir, img.context[..]);
    var archive: u8[>..] = [];
    if !tar::pack_dir(ctx_dir[..], "", true, true, archive) {
        return kboot_ddd::err_infra("image_pack", str("failed packing build context: ", ctx_dir[..])[..]);
    }
    compute_image_tag(img, archive[..], ws.default_registry[..], tag_out);

    // Compute dockerfile path relative to build context if specified
    var rel_df: u8[>..] = [];
    if img.dockerfile.len > 0 {
        let df_norm = scheduler_ctx::norm_path(img.dockerfile[..]);
        let ctx_norm = scheduler_ctx::norm_path(img.context[..]);
        if ctx_norm.len > 0 && ctx_norm != "." && starts_with(df_norm, ctx_norm) && df_norm.len > ctx_norm.len + 1 && df_norm[ctx_norm.len] == '/' {
            rel_df.append(df_norm[ctx_norm.len + 1..]);
        } else {
            rel_df.append(df_norm);
        }
    }

    let berr = kiri::image_build(ep, archive[..], tag_out[..], rel_df[..], "", false);
    if berr.len > 0 {
        log_out.append(berr[..]);
        return kboot_ddd::err_infra("image_build", berr[..]);
    }
    format(log_out, "built image ", tag_out[..], " (", archive.len, " bytes context)");
    return kboot_ddd::ok_err();
}

// Find live container ID on Kiri/Docker for a ./k3s pod (`k3s_<ns>_<pod>_*`) or standard K8s container
fn find_k3s_container(ep: const kiri::Endpoint&, ns: const u8[:], pod_name: const u8[:], cid_out: u8[>..]&) -> bool {
    cid_out.clear();
    if pod_name.len == 0 { return false; }
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = kiri::api_request(ep, "GET", "/containers/json?all=false", "", "", "", rh, rb);
    if code != 200 { return false; }

    var p = val::Pool { .. };
    let arr, jerr = val::parse_json(p, rb[..]);
    if jerr.len > 0 || arr < 0 { return false; }
    let k3s_prefix = str("/k3s_", ns, "_", pod_name, "_");
    let k8s_substr = str("_", pod_name, "_", ns, "_");

    let n = val::arr_len(p, arr);
    for i in n {
        let obj = val::arr_get(p, arr, i);
        let names = val::obj_get(p, obj, "Names");
        if names < 0 { continue; }
        let nn = val::arr_len(p, names);
        for j in nn {
            let nm = val::sget(p, p.vals[val::arr_get(p, names, j)].sval);
            // Skip Kubernetes pause/sandbox containers
            if starts_with(nm, "/k8s_POD_") || starts_with(nm, "k8s_POD_") || find(nm, "_POD_") >= 0 { continue; }
            if starts_with(nm, k3s_prefix[..]) || find(nm, k8s_substr[..]) >= 0 {
                let cid = val::obj_get_str(p, obj, "Id");
                if cid.len > 0 {
                    cid_out.append(cid);
                    return true;
                }
            }
        }
    }
    return false;
}

// Execute millisecond Live Update directly into a running K3s Kiri container (`PUT /archive` + `exec`)
fn live_update_container(ep: const kiri::Endpoint&, base_dir: const u8[:],
                         img: const workspace_ctx::ImageSpec&,
                         dec: const scheduler_ctx::UpdateDecision&,
                         cid: const u8[:], log_out: u8[>..]&) -> kboot_ddd::DomainError {
    if cid.len == 0 {
        return kboot_ddd::err_infra("live_update", "missing running container ID");
    }
    var lbuf: u8[>..] = [];

    // 1. Sync matched host paths directly into container filesystem via tar + PUT /archive
    for i in dec.matched_sync_indices.len {
        let si = dec.matched_sync_indices[i];
        if si < 0 || si >= img.live_update.syncs.len { continue; }
        let sr = img.live_update.syncs[si];
        let host_src = kcl_loader::path_join_rel(base_dir, sr.src[..]);
        let sk = stat_kind(host_src[..], false);
        if sk == 2 {
            var archive: u8[>..] = [];
            if !tar::pack_dir(host_src[..], "", true, true, archive) {
                return kboot_ddd::err_infra("live_update_pack", str("failed packing sync dir: ", host_src[..])[..]);
            }
            let perr = kiri::container_put_archive(ep, cid, sr.dst[..], archive[..]);
            if perr.len > 0 {
                return kboot_ddd::err_infra("live_update_sync", perr[..]);
            }
            format(lbuf, "synced dir ", sr.src[..], " -> ", sr.dst[..], " (", archive.len, " B)\n");
        } else if sk == 1 {
            var fdata: u8[>..] = [];
            if !read_file(host_src[..], fdata) {
                return kboot_ddd::err_infra("live_update_read", str("failed reading sync file: ", host_src[..])[..]);
            }
            var dst_dir: u8[>..] = [];
            var dst_name: u8[>..] = [];
            if sr.dst.len > 0 && sr.dst[sr.dst.len - 1] == '/' {
                // Destination is a directory: preserve source basename
                dst_dir.append(if sr.dst.len > 1 { sr.dst[..sr.dst.len - 1] } else { "/" });
                let ssl = rfind(sr.src[..], "/");
                dst_name.append(if ssl >= 0 { sr.src[ssl + 1..] } else { sr.src[..] });
            } else {
                let sl = rfind(sr.dst[..], "/");
                dst_dir.append(if sl > 0 { sr.dst[..sl] } else { "/" });
                dst_name.append(if sl >= 0 { sr.dst[sl + 1..] } else { sr.dst[..] });
            }
            let perr = kiri::copy_file_to_container(ep, cid, dst_dir[..], dst_name[..], 420, fdata[..]);
            if perr.len > 0 {
                return kboot_ddd::err_infra("live_update_sync", perr[..]);
            }
            format(lbuf, "synced file ", sr.src[..], " -> ", sr.dst[..], " (", fdata.len, " B)\n");
        } else {
            return kboot_ddd::err_not_found("live_update_src", host_src[..]);
        }
    }

    // 2. Run triggered commands inside container via Kiri Exec API
    for i in dec.triggered_run_indices.len {
        let ri = dec.triggered_run_indices[i];
        if ri < 0 || ri >= img.live_update.runs.len { continue; }
        let cmd = img.live_update.runs[ri].cmd[..];
        var p = val::Pool { .. };
        let cmd_arr = val::new_arr(p);
        val::arr_push(p, cmd_arr, val::new_str(p, "/bin/sh"));
        val::arr_push(p, cmd_arr, val::new_str(p, "-c"));
        val::arr_push(p, cmd_arr, val::new_str(p, cmd));
        var sout: u8[>..] = [];
        var serr: u8[>..] = [];
        let ec, eerr = kiri::exec_run(ep, cid, cmd_arr, -1, p, "", "", sout, serr);
        if eerr.len > 0 {
            return kboot_ddd::err_infra("live_update_exec", eerr[..]);
        }
        format(lbuf, "run '", cmd, "' -> exit=", ec, "\n");
        if sout.len > 0 { lbuf.append(sout[..]); }
        if serr.len > 0 { lbuf.append(serr[..]); }
        if ec != 0 {
            log_out.clear();
            log_out.append(lbuf[..]);
            return kboot_ddd::err_infra("live_update_run", str("live_update run exited with code ", ec)[..]);
        }
    }

    // 3. Optional restart_container
    if img.live_update.restart_container {
        var rh: u8[>..] = [];
        var rb: u8[>..] = [];
        let code = kiri::api_request(ep, "POST", str("/containers/", cid, "/restart?t=2")[..], "", "", "", rh, rb);
        if code != 204 && code != 200 {
            return kboot_ddd::err_infra("live_update_restart", str("container restart failed (", code, ")")[..]);
        }
        lbuf.append("restarted container\n");
    }

    log_out.clear();
    log_out.append(lbuf[..]);
    return kboot_ddd::ok_err();
}

// Prune dangling images via Kiri (`kact docker-prune`)
fn prune_dangling_images(ep: const kiri::Endpoint&, log_out: u8[>..]&) -> kboot_ddd::DomainError {
    log_out.clear();
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = kiri::api_request(ep, "POST", "/images/prune", "", "", "", rh, rb);
    if code != 200 {
        return kboot_ddd::err_infra("docker_prune", str("image prune failed (", code, "): ", rb[..])[..]);
    }
    log_out.append(rb[..]);
    return kboot_ddd::ok_err();
}
