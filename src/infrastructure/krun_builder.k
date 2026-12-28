// Infrastructure Layer: Pure-K KRun-Native OCI / Dockerfile Builder, Live Update Sync,
// K3s Container Discovery, and Image GC (ZERO Kiri, ZERO Docker Engine HTTP, ZERO external builders).

namespace krun_builder;

import std;
import os;
import json;
import kboot_ddd;
import src.krun_rt;
import src.val;
import src.tar;
import src.crypto;
import src.domain.krun_dockerfile_ctx;
import src.domain.workspace_ctx;
import src.domain.scheduler_ctx;
import .kcl_loader;
import .local_process;

// Detect & auto-start local KRun CRI v1 endpoint (strictly KRun, never Docker/OrbStack/Kiri).
fn detect_dev_endpoint(override_uri: const u8[:], ep_out: krun_rt::Endpoint&) -> bool {
    let ep, ok = krun_rt::detect_endpoint(override_uri);
    if !ok { return false; }
    let err = krun_rt::ensure_ready(ep);
    if err.len > 0 { return false; }
    ep_out = ep;
    return true;
}

fn strip_image_tag(ref_s: const u8[:]) -> const u8[:] {
    let last_slash = rfind(ref_s, "/");
    let last_colon = rfind(ref_s, ":");
    if last_colon > last_slash {
        return ref_s[..last_colon];
    }
    return ref_s;
}

// Compute short 12-hex content hash tag for deterministic K8s image rollout.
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

// ── Pure-K KRun-Native Dockerfile / OCI Builder ──

fn expand_df_vars(s: const u8[:], keys: const u8[..127][:], vals: const u8[..511][:], out: u8[>..]&) {
    out.clear();
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '$' && i + 1 < s.len {
            if s[i + 1] == '{' {
                var e = i + 2;
                while e < s.len && s[e] != '}' { e += 1; }
                if e < s.len {
                    let vn = s[i + 2..e];
                    var found = false;
                    var ki: i64 = keys.len - 1;
                    while ki >= 0 {
                        if keys[ki][..] == vn { out.append(vals[ki][..]); found = true; break; }
                        ki -= 1;
                    }
                    let _ = found;
                    i = e + 1;
                    continue;
                }
            } else {
                var e = i + 1;
                while e < s.len && ((s[e] >= 'A' && s[e] <= 'Z') || (s[e] >= 'a' && s[e] <= 'z') || s[e] == '_' || (e > i + 1 && s[e] >= '0' && s[e] <= '9')) {
                    e += 1;
                }
                if e > i + 1 {
                    let vn = s[i + 1..e];
                    var ki: i64 = keys.len - 1;
                    while ki >= 0 {
                        if keys[ki][..] == vn { out.append(vals[ki][..]); break; }
                        ki -= 1;
                    }
                    i = e;
                    continue;
                }
            }
        }
        out.push(s[i]);
        i += 1;
    }
}

fn copy_host_path_recursive(src: const u8[:], dst: const u8[:]) -> bool {
    var s_stack: u8[..1023][>..] = [];
    var d_stack: u8[..1023][>..] = [];
    s_stack.push(kboot_ddd::clip(src, 1023));
    d_stack.push(kboot_ddd::clip(dst, 1023));
    while s_stack.len > 0 {
        let cur_s = s_stack[s_stack.len - 1];
        let cur_d = d_stack[d_stack.len - 1];
        s_stack.pop();
        d_stack.pop();
        let sk = stat_kind(cur_s[..], false);
        if sk == 1 {
            var data: u8[>..] = [];
            if !read_file(cur_s[..], data) { return false; }
            if !val::mkdir_all(val::path_dir(cur_d[..])) { return false; }
            if stat_kind(cur_d[..], false) == 3 { let _ = delete_file(cur_d[..]); }
            if !write_file(cur_d[..], data[..]) { return false; }
            let m = stat_mode(cur_s[..], false);
            if m > 0 { let _ = chmod(cur_d[..], m & 511); }
        } else if sk == 3 {
            var ltgt: u8[>..] = [];
            if !readlink(cur_s[..], ltgt) { return false; }
            if !val::mkdir_all(val::path_dir(cur_d[..])) { return false; }
            if stat_kind(cur_d[..], false) != 0 { let _ = delete_file(cur_d[..]); }
            if !symlink(ltgt[..], cur_d[..]) { return false; }
        } else if sk == 2 {
            if !val::mkdir_all(cur_d[..]) { return false; }
            var entries: u8[>..] = [];
            if !list_dir(cur_s[..], entries) { continue; }
            var pos: i64 = 0;
            while pos < entries.len {
                var nl = pos;
                while nl < entries.len && entries[nl] != '\n' { nl += 1; }
                let name = entries[pos..nl];
                pos = nl + 1;
                if name.len == 0 || name == "." || name == ".." { continue; }
                let cs = val::path_join(cur_s[..], name);
                let cd = val::path_join(cur_d[..], name);
                s_stack.push(kboot_ddd::clip(cs[..], 1023));
                d_stack.push(kboot_ddd::clip(cd[..], 1023));
            }
        } else {
            return false;
        }
    }
    return true;
}

fn materialize_container_rootfs(ep: const krun_rt::Endpoint&, cid: const u8[:],
                                active_rootfs: const u8[:], dest_dir: const u8[:]) -> bool {
    if !val::mkdir_all(dest_dir) { return false; }
    if cid.len > 0 && ep.state_dir.len > 0 {
        let cbase = str(ep.state_dir[..], "/containers/", cid);
        var rv_path: u8[>..] = [];
        if read_file(str(cbase[..], "/ro-view")[..], rv_path) {
            let rv = trim(rv_path[..]);
            if rv.len > 0 && stat_kind(rv, false) == 2 {
                if !copy_host_path_recursive(rv, dest_dir) { return false; }
            }
        }
        if stat_kind(active_rootfs, false) == 2 {
            if !copy_host_path_recursive(active_rootfs, dest_dir) { return false; }
        }
        let upper = str(cbase[..], "/upper");
        if stat_kind(upper[..], false) == 2 {
            if !copy_host_path_recursive(upper[..], dest_dir) { return false; }
        }
        return true;
    }
    return copy_host_path_recursive(active_rootfs, dest_dir);
}

fn resolve_build_target(ep: const krun_rt::Endpoint&, cid: const u8[:], rootfs: const u8[:],
                        workdir: const u8[:], dst_arg: const u8[:], out: u8[>..]&) -> bool {
    var combined: u8[>..] = [];
    if starts_with(dst_arg, "/") {
        combined.append(dst_arg);
    } else if workdir.len > 0 {
        combined.append(val::path_join(workdir, dst_arg));
    } else {
        combined.append(dst_arg);
    }
    let clean = val::path_clean(combined[..]);
    if cid.len > 0 {
        return krun_rt::resolve_container_host_path(ep, cid, clean[..], out);
    }
    return resolve_rootfs_target(rootfs, "/", clean[..], out);
}

fn resolve_rootfs_target(rootfs: const u8[:], workdir: const u8[:], dst_arg: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var combined: u8[>..] = [];
    if starts_with(dst_arg, "/") {
        combined.append(dst_arg);
    } else {
        if workdir.len > 0 { combined.append(val::path_join(workdir, dst_arg)); }
        else { combined.append(dst_arg); }
    }
    let rel_buf = val::path_clean(combined[..]);
    var off: i64 = 0;
    while off < rel_buf.len && rel_buf[off] == '/' { off += 1; }
    let rel = rel_buf[off..];
    if rel == ".." || starts_with(rel, "../") { return false; }
    if rel.len == 0 || rel == "." { out.append(rootfs); }
    else { out.append(val::path_join(rootfs, rel)); }
    return true;
}

fn parse_exec_or_shell_cmd(raw_arg: const u8[:], p: val::Pool&, out_arr: i64&) -> bool {
    let t = trim(raw_arg);
    if t.len >= 2 && t[0] == '[' && t[t.len - 1] == ']' {
        let parsed, jerr = val::parse_json(p, t);
        if jerr.len == 0 && parsed >= 0 && p.vals[parsed].kind == val::KIND_ARR {
            out_arr = parsed;
            return true;
        }
    }
    out_arr = val::new_arr(p);
    val::arr_push(p, out_arr, val::new_str(p, "/bin/sh"));
    val::arr_push(p, out_arr, val::new_str(p, "-c"));
    val::arr_push(p, out_arr, val::new_str(p, t));
    return false;
}

fn set_kv(keys: u8[..127][>..]&, vals: u8[..511][>..]&, k: const u8[:], v: const u8[:]) {
    for i in keys.len {
        if keys[i][..] == k {
            vals[i] = kboot_ddd::clip(v, 511);
            return;
        }
    }
    keys.push(kboot_ddd::clip(k, 127));
    vals.push(kboot_ddd::clip(v, 511));
}

// Build an OCI image purely on KRun (`FROM`/`ARG`/`ENV`/`WORKDIR`/`COPY`/`ADD`/`RUN`/`ENTRYPOINT`/`CMD`/`USER`/`LABEL`)
// and import it directly into KRun's OCI store via `krun cri load --tag <tag>`.
fn image_build_oci(ep: const krun_rt::Endpoint&, tar_context: const u8[:], tag: const u8[:],
                   dockerfile: const u8[:], platform: const u8[:], pull_parent: bool) -> u8[>..] {
    if !krun_dockerfile_ctx::is_safe_image_tag(tag) {
        return str("krun image build failed: invalid target tag '", tag, "'");
    }
    let ready_err = krun_rt::ensure_ready(ep);
    if ready_err.len > 0 { return ready_err; }

    var tmp_base: u8[>..] = [];
    temp_dir(tmp_base);
    if tmp_base.len == 0 { tmp_base.append("/tmp"); }
    var build_dir: u8[>..] = [];
    format(build_dir, tmp_base[..], "/kact-krun-build-", getpid(), "-", clock_ns());
    let ctx_dir = str(build_dir[..], "/ctx");
    let oci_dir = str(build_dir[..], "/oci");
    if !val::mkdir_all(ctx_dir[..]) || !val::mkdir_all(oci_dir[..]) {
        return str("krun image build failed: cannot create temp build directory");
    }
    defer val::remove_all(build_dir[..]);

    if !krun_rt::extract_tar_to_dir(tar_context, ctx_dir[..]) {
        return str("krun image build failed: cannot extract build context tar");
    }

    let df_rel = if dockerfile.len > 0 { dockerfile } else { "Dockerfile" };
    if !krun_dockerfile_ctx::is_safe_copy_rel_path(df_rel) {
        return str("krun image build failed: unsafe Dockerfile path: ", df_rel);
    }
    let df_full = val::path_join(ctx_dir[..], df_rel);
    var df_src: u8[>..] = [];
    if !read_file(df_full[..], df_src) {
        return str("krun image build failed: Dockerfile not found: ", df_rel);
    }

    var steps: krun_dockerfile_ctx::DfStep[>..] = [];
    krun_dockerfile_ctx::parse_dockerfile(df_src[..], steps);
    if steps.len == 0 {
        return str("krun image build failed: empty Dockerfile");
    }

    // Build state across stages
    var stage_names: u8[..63][>..] = [];
    var stage_roots: u8[..511][>..] = [];
    var active_cid: u8[>..] = [];
    var active_rootfs: u8[>..] = [];
    var is_scratch = false;

    var arg_k: u8[..127][>..] = []; var arg_v: u8[..511][>..] = [];
    var env_k: u8[..127][>..] = []; var env_v: u8[..511][>..] = [];
    var lbl_k: u8[..127][>..] = []; var lbl_v: u8[..511][>..] = [];
    var workdir: u8[>..] = []; workdir.append("/");
    var user_s: u8[>..] = [];
    var p = val::Pool { .. };
    var ep_arr: i64 = -1;
    var cmd_arr: i64 = -1;

    defer {
        if active_cid.len > 0 { krun_rt::container_remove(ep, active_cid[..], true, true); }
    }

    for si in steps.len {
        let st = steps[si];
        var exp_arg: u8[>..] = [];
        // Merge ARG + ENV for variable expansion
        var all_k: u8[..127][>..] = []; var all_v: u8[..511][>..] = [];
        for i in arg_k.len { all_k.push(arg_k[i]); all_v.push(arg_v[i]); }
        for i in env_k.len { set_kv(all_k, all_v, env_k[i][..], env_v[i][..]); }
        if st.kind == krun_dockerfile_ctx::DF_RUN {
            exp_arg.append(st.arg[..]);
        } else {
            expand_df_vars(st.arg[..], all_k[..], all_v[..], exp_arg);
        }

        if st.kind == krun_dockerfile_ctx::DF_ARG {
            let eq = find(exp_arg[..], "=");
            if eq > 0 { set_kv(arg_k, arg_v, trim(exp_arg[..eq]), trim(exp_arg[eq + 1..])); }
            continue;
        }

        if st.kind == krun_dockerfile_ctx::DF_FROM {
            // Snapshot previous stage rootfs if multi-stage
            if active_rootfs.len > 0 && stage_names.len > stage_roots.len {
                var snap_dir: u8[>..] = [];
                format(snap_dir, build_dir[..], "/stage-", stage_roots.len);
                let _ = materialize_container_rootfs(ep, active_cid[..], active_rootfs[..], snap_dir[..]);
                stage_roots.push(kboot_ddd::clip(snap_dir[..], 511));
            }
            if active_cid.len > 0 {
                krun_rt::container_remove(ep, active_cid[..], true, true);
                active_cid.clear();
            }
            active_rootfs.clear();
            workdir.clear(); workdir.append("/");
            ep_arr = -1; cmd_arr = -1; user_s.clear();

            // Parse `[--platform=...] <base_image> [AS <alias>]`
            let toks = krun_rt::split_shell_words(p, exp_arg[..]);
            let tn = val::arr_len(p, toks);
            var base_img: u8[>..] = [];
            var alias_name: u8[>..] = [];
            var ti: i64 = 0;
            while ti < tn {
                let tk = val::as_str(p, val::arr_get(p, toks, ti));
                if starts_with(tk, "--platform=") { ti += 1; continue; }
                if base_img.len == 0 { base_img.append(tk); ti += 1; continue; }
                if krun_dockerfile_ctx::eq_ci(tk, "AS") && ti + 1 < tn {
                    alias_name.append(val::as_str(p, val::arr_get(p, toks, ti + 1)));
                    ti += 2;
                    continue;
                }
                ti += 1;
            }
            if base_img.len == 0 { return str("krun image build failed: FROM missing base image"); }
            if alias_name.len > 0 { stage_names.push(kboot_ddd::clip(alias_name[..], 63)); }
            else {
                var idx_s: u8[>..] = []; format(idx_s, stage_names.len);
                stage_names.push(kboot_ddd::clip(idx_s[..], 63));
            }

            if krun_dockerfile_ctx::eq_ci(base_img[..], "SCRATCH") {
                is_scratch = true;
                format(active_rootfs, build_dir[..], "/scratch-rootfs-", si);
                let _ = val::mkdir_all(active_rootfs[..]);
                continue;
            }
            is_scratch = false;
            if pull_parent || !krun_rt::image_exists(ep, base_img[..], platform) {
                let perr = krun_rt::image_pull(ep, base_img[..], platform, "");
                if perr.len > 0 { return perr; }
            }
            // Start an ephemeral KRun build container holding the live writable rootfs
            let cobj = val::new_obj(p);
            val::obj_set_str(p, cobj, "Image", base_img[..]);
            let sleep_ep = val::new_arr(p);
            val::arr_push(p, sleep_ep, val::new_str(p, "/bin/sh"));
            val::arr_push(p, sleep_ep, val::new_str(p, "-c"));
            val::arr_push(p, sleep_ep, val::new_str(p, "while true; do sleep 60; done"));
            val::obj_set(p, cobj, "Entrypoint", sleep_ep);
            var cjson: u8[>..] = [];
            val::to_json(p, cobj, cjson, 0, false);
            var cname: u8[>..] = [];
            format(cname, "kact-dfbuild-", getpid(), "-", clock_ns());
            let cid, cerr = krun_rt::container_create(ep, cname[..], cjson[..], platform);
            if cerr.len > 0 { return str("krun image build container create failed: ", cerr); }
            active_cid.append(cid[..]);
            let serr = krun_rt::container_start(ep, active_cid[..]);
            if serr.len > 0 { return str("krun image build container start failed: ", serr); }
            format(active_rootfs, ep.state_dir[..], "/containers/", active_cid[..], "/rootfs");
            continue;
        }

        if st.kind == krun_dockerfile_ctx::DF_ENV {
            let trimmed = trim(exp_arg[..]);
            let eq = find(trimmed, "=");
            let sp = find(trimmed, " ");
            if eq > 0 && (sp < 0 || eq < sp) {
                // KEY=VAL [KEY2=VAL2 ...]
                let toks = krun_rt::split_shell_words(p, trimmed);
                let tn = val::arr_len(p, toks);
                for ti in tn {
                    let kv = val::as_str(p, val::arr_get(p, toks, ti));
                    let keq = find(kv, "=");
                    if keq > 0 { set_kv(env_k, env_v, kv[..keq], kv[keq + 1..]); }
                }
            } else if sp > 0 {
                set_kv(env_k, env_v, trim(trimmed[..sp]), trim(trimmed[sp + 1..]));
            }
            continue;
        }

        if st.kind == krun_dockerfile_ctx::DF_WORKDIR {
            let wd_arg = trim(exp_arg[..]);
            if starts_with(wd_arg, "/") {
                workdir.clear(); workdir.append(val::path_clean(wd_arg));
            } else {
                let joined = val::path_join(workdir[..], wd_arg);
                workdir.clear(); workdir.append(val::path_clean(joined[..]));
            }
            if active_rootfs.len > 0 {
                var host_wd: u8[>..] = [];
                if resolve_build_target(ep, active_cid[..], active_rootfs[..], "/", workdir[..], host_wd) {
                    let _ = val::mkdir_all(host_wd[..]);
                }
            }
            continue;
        }

        if st.kind == krun_dockerfile_ctx::DF_COPY || st.kind == krun_dockerfile_ctx::DF_ADD {
            if active_rootfs.len == 0 { return str("krun image build failed: COPY/ADD before FROM"); }
            let toks = krun_rt::split_shell_words(p, exp_arg[..]);
            let tn = val::arr_len(p, toks);
            var src_base: u8[>..] = [];
            src_base.append(ctx_dir[..]);
            var paths: u8[..511][>..] = [];
            for ti in tn {
                let tk = val::as_str(p, val::arr_get(p, toks, ti));
                if starts_with(tk, "--from=") {
                    let from_name = tk[7..];
                    var matched = false;
                    for si2 in stage_roots.len {
                        if stage_names[si2][..] == from_name {
                            src_base.clear(); src_base.append(stage_roots[si2][..]);
                            matched = true; break;
                        }
                    }
                    if !matched { return str("krun image build failed: unknown --from stage '", from_name, "'"); }
                } else if starts_with(tk, "--") {
                    // Ignore --chown / --chmod flags cleanly
                } else {
                    paths.push(kboot_ddd::clip(tk, 511));
                }
            }
            if paths.len < 2 { return str("krun image build failed: COPY requires source and destination"); }
            let dst_raw = paths[paths.len - 1][..];
            let dst_is_dir = ends_with(dst_raw, "/") || dst_raw == "." || paths.len > 2;
            var host_dst_base: u8[>..] = [];
            if !resolve_build_target(ep, active_cid[..], active_rootfs[..], workdir[..], dst_raw, host_dst_base) {
                return str("krun image build failed: invalid COPY destination: ", dst_raw);
            }
            for pi in (paths.len - 1) {
                let src_rel = paths[pi][..];
                if src_rel != "." && !krun_dockerfile_ctx::is_safe_copy_rel_path(src_rel) {
                    return str("krun image build failed: unsafe COPY source: ", src_rel);
                }
                let host_src = if src_rel == "." { str(src_base[..]) } else { val::path_join(src_base[..], src_rel) };
                let sk = stat_kind(host_src[..], false);
                if sk == 0 { return str("krun image build failed: COPY source not found: ", src_rel); }
                var final_dst: u8[>..] = [];
                if sk == 1 && (dst_is_dir || stat_kind(host_dst_base[..], false) == 2) {
                    final_dst.append(val::path_join(host_dst_base[..], val::path_base(host_src[..])));
                } else {
                    final_dst.append(host_dst_base[..]);
                }
                if !copy_host_path_recursive(host_src[..], final_dst[..]) {
                    return str("krun image build failed: COPY failed for ", src_rel);
                }
            }
            continue;
        }

        if st.kind == krun_dockerfile_ctx::DF_RUN {
            if is_scratch || active_cid.len == 0 {
                return str("krun image build failed: RUN requires a non-scratch FROM base image");
            }
            var run_cmd: i64 = -1;
            let _ = parse_exec_or_shell_cmd(exp_arg[..], p, run_cmd);
            let run_env = val::new_arr(p);
            for ei in env_k.len {
                val::arr_push(p, run_env, val::new_str(p, str(env_k[ei][..], "=", env_v[ei][..])));
            }
            var so: u8[>..] = []; var se: u8[>..] = [];
            let ec, rerr = krun_rt::exec_run(ep, active_cid[..], run_cmd, run_env, p, workdir[..], user_s[..], so, se, 300);
            if rerr.len > 0 { return str("krun image build RUN error: ", rerr); }
            if ec != 0 {
                return str("krun image build RUN exited ", ec, " (line ", st.line_no, "): ", trim(se[..]), " ", trim(so[..]));
            }
            continue;
        }

        if st.kind == krun_dockerfile_ctx::DF_ENTRYPOINT {
            let _ = parse_exec_or_shell_cmd(exp_arg[..], p, ep_arr);
            continue;
        }
        if st.kind == krun_dockerfile_ctx::DF_CMD {
            let _ = parse_exec_or_shell_cmd(exp_arg[..], p, cmd_arr);
            continue;
        }
        if st.kind == krun_dockerfile_ctx::DF_USER {
            user_s.clear(); user_s.append(trim(exp_arg[..]));
            continue;
        }
        if st.kind == krun_dockerfile_ctx::DF_LABEL {
            let toks = krun_rt::split_shell_words(p, exp_arg[..]);
            let tn = val::arr_len(p, toks);
            for ti in tn {
                let kv = val::as_str(p, val::arr_get(p, toks, ti));
                let keq = find(kv, "=");
                if keq > 0 { set_kv(lbl_k, lbl_v, kv[..keq], kv[keq + 1..]); }
            }
            continue;
        }
    }

    if active_rootfs.len == 0 {
        return str("krun image build failed: Dockerfile contains no FROM instruction");
    }

    // Stop build container cleanly before packing final rootfs layer
    if active_cid.len > 0 {
        krun_rt::container_stop(ep, active_cid[..], 1);
    }

    // Materialize merged rootfs (`ro-view` + `rootfs` + `upper`) and pack into OCI/docker-load layer.tar
    let merged_dir = str(build_dir[..], "/merged");
    if !materialize_container_rootfs(ep, active_cid[..], active_rootfs[..], merged_dir[..]) {
        return str("krun image build failed: unable to materialize final rootfs");
    }
    var layer_tar: u8[>..] = [];
    if !tar::pack_dir(merged_dir[..], "", false, false, layer_tar) {
        return str("krun image build failed: unable to pack final rootfs layer");
    }
    let layer_path = str(oci_dir[..], "/layer.tar");
    if !write_file(layer_path[..], layer_tar[..]) {
        return str("krun image build failed: unable to write layer.tar");
    }
    let layer_sha = kact_crypto::sha256_hex(layer_tar[..]);

    // Build OCI config.json
    let cfg_root = val::new_obj(p);
    var arch: u8[>..] = [];
    if !host_arch(arch) || arch.len == 0 { arch.append("arm64"); }
    val::obj_set_str(p, cfg_root, "architecture", arch[..]);
    val::obj_set_str(p, cfg_root, "os", "linux");

    let cfg_obj = val::new_obj(p);
    if workdir.len > 0 { val::obj_set_str(p, cfg_obj, "WorkingDir", workdir[..]); }
    if user_s.len > 0 { val::obj_set_str(p, cfg_obj, "User", user_s[..]); }
    if env_k.len > 0 {
        let ea = val::new_arr(p);
        for i in env_k.len { val::arr_push(p, ea, val::new_str(p, str(env_k[i][..], "=", env_v[i][..]))); }
        val::obj_set(p, cfg_obj, "Env", ea);
    }
    if ep_arr >= 0 { val::obj_set(p, cfg_obj, "Entrypoint", ep_arr); }
    if cmd_arr >= 0 { val::obj_set(p, cfg_obj, "Cmd", cmd_arr); }
    if lbl_k.len > 0 {
        let lo = val::new_obj(p);
        for i in lbl_k.len { val::obj_set_str(p, lo, lbl_k[i][..], lbl_v[i][..]); }
        val::obj_set(p, cfg_obj, "Labels", lo);
    }
    val::obj_set(p, cfg_root, "config", cfg_obj);

    let rfs_obj = val::new_obj(p);
    val::obj_set_str(p, rfs_obj, "type", "layers");
    let diffs = val::new_arr(p);
    val::arr_push(p, diffs, val::new_str(p, str("sha256:", layer_sha[..])));
    val::obj_set(p, rfs_obj, "diff_ids", diffs);
    val::obj_set(p, cfg_root, "rootfs", rfs_obj);

    var cfg_json: u8[>..] = [];
    val::to_json(p, cfg_root, cfg_json, 0, false);
    if !write_file(str(oci_dir[..], "/config.json")[..], cfg_json[..]) {
        return str("krun image build failed: unable to write config.json");
    }

    // Write docker-load manifest.json consumed directly by `krun cri load`
    let man_arr = val::new_arr(p);
    let man_obj = val::new_obj(p);
    val::obj_set_str(p, man_obj, "Config", "config.json");
    let rtags = val::new_arr(p);
    val::arr_push(p, rtags, val::new_str(p, tag));
    val::obj_set(p, man_obj, "RepoTags", rtags);
    let layers = val::new_arr(p);
    val::arr_push(p, layers, val::new_str(p, "layer.tar"));
    val::obj_set(p, man_obj, "Layers", layers);
    val::arr_push(p, man_arr, man_obj);
    var man_json: u8[>..] = [];
    val::to_json(p, man_arr, man_json, 0, false);
    if !write_file(str(oci_dir[..], "/manifest.json")[..], man_json[..]) {
        return str("krun image build failed: unable to write manifest.json");
    }

    // Import into KRun's OCI store via `krun cri load`
    return krun_rt::image_load(ep, oci_dir[..], tag);
}

// Build container image via custom_cmd OR KRun-native Dockerfile/OCI builder.
fn build_image(ep: const krun_rt::Endpoint&, ws: const workspace_ctx::DevWorkspace&,
               base_dir: const u8[:], img: const workspace_ctx::ImageSpec&,
               tag_out: u8[>..]&, log_out: u8[>..]&) -> kboot_ddd::DomainError {
    log_out.clear();
    tag_out.clear();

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

    let ctx_dir = kcl_loader::path_join_rel(base_dir, img.context[..]);
    var archive: u8[>..] = [];
    if !tar::pack_dir(ctx_dir[..], "", true, true, archive) {
        return kboot_ddd::err_infra("image_pack", str("failed packing build context: ", ctx_dir[..])[..]);
    }
    compute_image_tag(img, archive[..], ws.default_registry[..], tag_out);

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

    let berr = image_build_oci(ep, archive[..], tag_out[..], rel_df[..], "", false);
    if berr.len > 0 {
        log_out.append(berr[..]);
        return kboot_ddd::err_infra("image_build", berr[..]);
    }
    format(log_out, "built image ", tag_out[..], " via krun (", archive.len, " bytes context)");
    return kboot_ddd::ok_err();
}

// Find live container ID on KRun CRI v1 for a ./k3s pod (`k3s.io/namespace` + `k3s.io/pod`).
fn find_k3s_container(ep: const krun_rt::Endpoint&, ns: const u8[:], pod_name: const u8[:],
                      cid_out: u8[>..]&, sb_out: u8[>..]&) -> bool {
    cid_out.clear(); sb_out.clear();
    if pod_name.len == 0 { return false; }
    let namespace_key = if ns.len > 0 { "k3s.io/namespace" } else { "" };
    if krun_rt::container_find_by_label(ep, "k3s.io/pod", pod_name, namespace_key, ns, cid_out, sb_out) {
        return true;
    }
    let standard_key = if ns.len > 0 { "io.kubernetes.pod.namespace" } else { "" };
    return krun_rt::container_find_by_label(ep, "io.kubernetes.pod.name", pod_name, standard_key, ns, cid_out, sb_out);
}

// Execute KRun Live Update inside a running container: sync changed files + ExecSync run commands + optional restart.
fn live_update_container(ep: const krun_rt::Endpoint&, base_dir: const u8[:],
                         img: const workspace_ctx::ImageSpec&, dec: const scheduler_ctx::UpdateDecision&,
                         cid: const u8[:], log_out: u8[>..]&) -> kboot_ddd::DomainError {
    if cid.len == 0 {
        return kboot_ddd::err_infra("live_update", "empty KRun container id");
    }

    for i in img.live_update.syncs.len {
        let sr = img.live_update.syncs[i];
        let src_abs = kcl_loader::path_join_rel(base_dir, sr.src[..]);
        let sk = stat_kind(src_abs[..], false);
        if sk == 2 {
            var archive: u8[>..] = [];
            if !tar::pack_dir(src_abs[..], "", true, true, archive) {
                return kboot_ddd::err_infra("live_update_sync", str("failed packing sync dir: ", src_abs[..])[..]);
            }
            let perr = krun_rt::container_put_archive(ep, cid, sr.dst[..], archive[..]);
            if perr.len > 0 {
                return kboot_ddd::err_infra("live_update_sync", perr[..]);
            }
            format(log_out, "  [sync] ", sr.src[..], " -> ", sr.dst[..], " (", archive.len, "B)\n");
        } else if sk == 1 {
            var fdata: u8[>..] = [];
            if !read_file(src_abs[..], fdata) {
                return kboot_ddd::err_infra("live_update_sync", str("failed reading sync file: ", src_abs[..])[..]);
            }
            let dst_slash = rfind(sr.dst[..], "/");
            var dst_dir: u8[>..] = [];
            var dst_name: u8[>..] = [];
            if dst_slash > 0 {
                dst_dir.append(sr.dst[..dst_slash]);
                dst_name.append(sr.dst[dst_slash + 1..]);
            } else {
                dst_dir.append("/");
                dst_name.append(if dst_slash == 0 { sr.dst[1..] } else { sr.dst[..] });
            }
            let perr = krun_rt::copy_file_to_container(ep, cid, dst_dir[..], dst_name[..], 420, fdata[..]);
            if perr.len > 0 {
                return kboot_ddd::err_infra("live_update_sync", perr[..]);
            }
            format(log_out, "  [sync] ", sr.src[..], " -> ", sr.dst[..], " (", fdata.len, "B)\n");
        }
    }

    var p = val::Pool { .. };
    for ri in dec.triggered_run_indices.len {
        let idx = dec.triggered_run_indices[ri];
        if idx < 0 || idx >= img.live_update.runs.len { continue; }
        let rr = img.live_update.runs[idx];
        let cmd_arr = val::new_arr(p);
        val::arr_push(p, cmd_arr, val::new_str(p, "/bin/sh"));
        val::arr_push(p, cmd_arr, val::new_str(p, "-c"));
        val::arr_push(p, cmd_arr, val::new_str(p, rr.cmd[..]));
        var sout: u8[>..] = []; var serr: u8[>..] = [];
        let ec, eerr = krun_rt::exec_run(ep, cid, cmd_arr, -1, p, "", "", sout, serr);
        format(log_out, "  [run]  ", rr.cmd[..], " -> exit ", ec, "\n");
        if sout.len > 0 { log_out.append(sout[..]); if sout[sout.len - 1] != '\n' { log_out.push('\n'); } }
        if serr.len > 0 { log_out.append(serr[..]); if serr[serr.len - 1] != '\n' { log_out.push('\n'); } }
        if eerr.len > 0 || ec != 0 {
            let emsg: u8[>..] = if eerr.len > 0 { copy(eerr) } else { str("run exited ", ec) };
            return kboot_ddd::err_infra("live_update_run", emsg[..]);
        }
    }

    if img.live_update.restart_container {
        krun_rt::container_stop(ep, cid, 2);
        let serr = krun_rt::container_start(ep, cid);
        if serr.len > 0 {
            return kboot_ddd::err_infra("live_update_restart", serr[..]);
        }
        log_out.append("  [restart] container restarted via KRun CRI v1\n");
    }
    return kboot_ddd::ok_err();
}

// Garbage-collect unreferenced OCI images via `krun cri gc`.
fn prune_dangling_images(ep: const krun_rt::Endpoint&, log_out: u8[>..]&) -> kboot_ddd::DomainError {
    log_out.clear();
    let err = krun_rt::image_prune(ep, log_out);
    if err.len > 0 { return kboot_ddd::err_infra("krun_gc", err[..]); }
    return kboot_ddd::ok_err();
}
