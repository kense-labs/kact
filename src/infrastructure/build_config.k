// Infrastructure Layer: Declarative `.kact/build.kcl` Infrastructure Config Loader.
// Reuses src/domain/kcl_ctx.k (zero new parser dependencies) to load per-project host budget policies,
// cross-compile routes, and release safety settings without leaking private syntax into GHA workflows.

namespace build_config;

import std;
import os;
import json;
import kboot_ddd;
import src.val;
import src.yaml;
import src.model;
import src.domain.kcl_ctx;
import src.domain.resource_budget_ctx;
import src.domain.runner_match_ctx;

root struct LocalBuildConfig {
    loaded: bool = false,
    path: u8[..255] = "",
    project_name: u8[..63] = "",
    repo: u8[..127] = "",
    workflow: u8[..127] = ".github/workflows/cross-build.yml",
    version_source: u8[..127] = "",
    targets_csv: u8[..127] = "darwin-arm64,darwin-x64,win32-arm64,win32-x64,linux-arm64,linux-x64",
    vm_root: u8[..255] = "",
    release_channel: u8[..15] = "stable",
    require_macos_signed: bool = true,
    two_phase_barrier: bool = true,
    policy: resource_budget_ctx::HostBudgetPolicy = resource_budget_ctx::HostBudgetPolicy { .. },
    routes: runner_match_ctx::CrossRouteRule[>..] = [],
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn child_i64(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:], fallback: i64) -> i64 {
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid >= 0 && doc.nodes[cid].kind == kcl_ctx::KCL_INT {
        return doc.nodes[cid].int_val;
    }
    return fallback;
}

fn child_bool(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:], fallback: bool) -> bool {
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid >= 0 && doc.nodes[cid].kind == kcl_ctx::KCL_BOOL {
        return doc.nodes[cid].bool_val;
    }
    return fallback;
}

fn child_str(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:]) -> const u8[:] {
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid >= 0 && doc.nodes[cid].kind == kcl_ctx::KCL_STR {
        return kcl_ctx::node_str(doc, cid);
    }
    return "";
}

fn load_from_file(kcl_path: const u8[:], out: LocalBuildConfig&) -> bool {
    out.loaded = false;
    out.routes.clear();
    if kcl_path.len == 0 || !file_exists(kcl_path) { return false; }
    var src: u8[>..] = [];
    if !read_file(kcl_path, src) { return false; }

    var doc = kcl_ctx::KclDoc { .. };
    let perr = kcl_ctx::parse(src[..], doc);
    if kboot_ddd::is_err(perr) || doc.root < 0 { return false; }

    out.loaded = true;
    out.path = kboot_ddd::clip(kcl_path, 255);

    var cur = doc.nodes[doc.root].first_child;
    while cur >= 0 {
        let key = kcl_ctx::node_key(doc, cur);
        let lbl = kcl_ctx::node_label(doc, cur);
        if key == "host" {
            let ram_gb = child_i64(doc, cur, "ram_limit_gb", 32);
            let res_gb = child_i64(doc, cur, "reserve_host_gb", 7);
            let gst_gb = child_i64(doc, cur, "max_guest_ram_gb", 13);
            let mvms = child_i64(doc, cur, "max_parallel_vms", 2);
            let mnat = child_i64(doc, cur, "max_parallel_native", 1);
            let swp_gb = child_i64(doc, cur, "swap_pause_gb", 4);
            let dsk_gb = child_i64(doc, cur, "min_free_disk_gb", 30);
            if ram_gb >= 8 && ram_gb <= 512 { out.policy.total_ram_mb = ram_gb * 1024; }
            if res_gb >= 2 && res_gb <= 128 { out.policy.reserve_host_ram_mb = res_gb * 1024; }
            if gst_gb >= 2 && gst_gb <= 256 { out.policy.max_guest_ram_mb = gst_gb * 1024; }
            if mvms >= 1 && mvms <= 8 { out.policy.max_parallel_vms = mvms as! i32; }
            if mnat >= 1 && mnat <= 4 { out.policy.max_parallel_native = mnat as! i32; }
            if swp_gb >= 1 && swp_gb <= 64 { out.policy.swap_pause_mb = swp_gb * 1024; }
            if dsk_gb >= 5 && dsk_gb <= 1024 { out.policy.min_free_disk_gb = dsk_gb; }
            let vr_raw = child_str(doc, cur, "vm_root");
            if vr_raw.len > 0 {
                var ekeys: u8[..63][>..] = []; var evals: u8[..255][>..] = [];
                var ev: u8[>..] = [];
                if env("KACT_VM_ROOT", ev) && ev.len > 0 {
                    ekeys.push("KACT_VM_ROOT");
                    evals.push(kboot_ddd::clip(ev[..], 255));
                }
                var akeys: u8[..63][>..] = []; var avals: u8[..255][>..] = [];
                var exp: u8[>..] = [];
                kcl_ctx::expand_template(vr_raw, ekeys[..], evals[..], akeys[..], avals[..], exp);
                out.vm_root = kboot_ddd::clip(exp[..], 255);
            }
        } else if key == "project" {
            if lbl.len > 0 { out.project_name = kboot_ddd::clip(lbl, 63); }
            let rp = child_str(doc, cur, "repo");
            if rp.len > 0 { out.repo = kboot_ddd::clip(rp, 127); }
            let wf = child_str(doc, cur, "workflow");
            if wf.len > 0 { out.workflow = kboot_ddd::clip(wf, 127); }
            let vs = child_str(doc, cur, "version_source");
            if vs.len > 0 { out.version_source = kboot_ddd::clip(vs, 127); }
            let tg_id = kcl_ctx::find_child(doc, cur, "targets");
            if tg_id >= 0 && doc.nodes[tg_id].kind == kcl_ctx::KCL_LIST {
                var tcsv: u8[>..] = [];
                var item = doc.nodes[tg_id].first_child;
                while item >= 0 {
                    let s = kcl_ctx::node_str(doc, item);
                    if s.len > 0 {
                        if tcsv.len > 0 { tcsv.push(','); }
                        tcsv.append(s);
                    }
                    item = doc.nodes[item].next_sibling;
                }
                if tcsv.len > 0 { out.targets_csv = kboot_ddd::clip(tcsv[..], 127); }
            }
        } else if key == "cross_route" && lbl.len > 0 {
            let cr = child_str(doc, cur, "compile_runner");
            let vr = child_str(doc, cur, "verify_runner");
            let ag = child_str(doc, cur, "artifact_glob");
            out.routes.push(runner_match_ctx::CrossRouteRule {
                target_id: kboot_ddd::clip(lbl, 31),
                compile_runner: kboot_ddd::clip(cr, 63),
                verify_runner: kboot_ddd::clip(vr, 63),
                artifact_glob: kboot_ddd::clip(ag, 127),
            });
        } else if key == "release" {
            let ch = child_str(doc, cur, "channel");
            if ch.len > 0 { out.release_channel = kboot_ddd::clip(ch, 15); }
            out.require_macos_signed = child_bool(doc, cur, "require_macos_signed", true);
            out.two_phase_barrier = child_bool(doc, cur, "two_phase_feed_barrier", true);
        }
        cur = doc.nodes[cur].next_sibling;
    }
    return true;
}

fn load_for_project_dir(project_dir: const u8[:], out: LocalBuildConfig&) -> bool {
    if project_dir.len == 0 { return false; }
    let p = str(project_dir, "/.kact/build.kcl");
    return load_from_file(p[..], out);
}

fn format_config_json(cfg: const LocalBuildConfig&, out: u8[>..]&) {
    out.append("{\"ok\":true,\"loaded\":");
    out.append(if cfg.loaded { "true" } else { "false" });
    out.append(",\"path\":"); jesc(out, cfg.path[..]);
    out.append(",\"project\":"); jesc(out, cfg.project_name[..]);
    out.append(",\"repo\":"); jesc(out, cfg.repo[..]);
    out.append(",\"workflow\":"); jesc(out, cfg.workflow[..]);
    out.append(",\"versionSource\":"); jesc(out, cfg.version_source[..]);
    out.append(",\"targets\":"); jesc(out, cfg.targets_csv[..]);
    out.append(",\"release\":{\"channel\":"); jesc(out, cfg.release_channel[..]);
    format(out, ",\"requireMacosSigned\":", if cfg.require_macos_signed { "true" } else { "false" },
           ",\"twoPhaseBarrier\":", if cfg.two_phase_barrier { "true" } else { "false" }, "}");
    format(out, ",\"policy\":{\"totalRamMb\":", cfg.policy.total_ram_mb,
           ",\"reserveHostRamMb\":", cfg.policy.reserve_host_ram_mb,
           ",\"maxGuestRamMb\":", cfg.policy.max_guest_ram_mb,
           ",\"maxParallelVms\":", cfg.policy.max_parallel_vms,
           ",\"maxParallelNative\":", cfg.policy.max_parallel_native,
           ",\"swapPauseMb\":", cfg.policy.swap_pause_mb,
           ",\"minFreeDiskGb\":", cfg.policy.min_free_disk_gb, "},\"crossRoutes\":[");
    for i in cfg.routes.len {
        if i > 0 { out.push(','); }
        out.append("{\"targetId\":"); jesc(out, cfg.routes[i].target_id[..]);
        out.append(",\"compileRunner\":"); jesc(out, cfg.routes[i].compile_runner[..]);
        out.append(",\"verifyRunner\":"); jesc(out, cfg.routes[i].verify_runner[..]);
        out.push('}');
    }
    out.append("]}");
}

fn map_job_key_to_gha_alias(job_key: const u8[:]) -> const u8[:] {
    if job_key == "build-darwin-arm64" { return "macos-arm64"; }
    if job_key == "build-darwin-x64" { return "macos-x64"; }
    if job_key == "build-linux-arm64" { return "linux-arm64"; }
    if job_key == "package-linux-arm64" { return "linux-arm64-verify"; }
    if job_key == "cross-linux-x64" { return "linux-x64-cross"; }
    if job_key == "package-linux-x64" { return "linux-x64-verify"; }
    if job_key == "cross-win32-arm64" { return "win-arm64-cross"; }
    if job_key == "package-win32-arm64" { return "win-arm64-verify"; }
    if job_key == "cross-win32-x64" { return "win-x64-cross"; }
    if job_key == "package-win32-x64" { return "win-x64-verify"; }
    if job_key == "build-android-arm64" { return "android-arm64"; }
    if job_key == "package-android-arm64" { return "android-arm64-verify"; }
    if job_key == "build-ios-arm64" { return "ios-arm64"; }
    return job_key;
}

// Parse standard `.github/workflows/cross-build.yml` (via kact's native YAML+Model parser)
// and extract all `run:` step commands for `job_key` (or its standard alias) as a shell script.
fn extract_workflow_job_script(project_dir: const u8[:], workflow_rel: const u8[:],
                               job_key: const u8[:], out_script: u8[>..]&) -> bool {
    out_script.clear();
    if project_dir.len == 0 { return false; }
    let rel = if workflow_rel.len > 0 { workflow_rel } else { ".github/workflows/cross-build.yml" };
    let full = str(project_dir, "/", rel);
    if !file_exists(full[..]) { return false; }

    var raw: u8[>..] = [];
    if !read_file(full[..], raw) || raw.len == 0 { return false; }

    var pool = val::Pool { .. };
    let root_id, yerr = yaml::parse(pool, raw[..]);
    if yerr.len > 0 || root_id < 0 { return false; }

    var st = model::Store { .. };
    let wf_id, werr = model::load_workflow(pool, st, root_id, rel, full[..], false);
    if werr.len > 0 || wf_id < 0 { return false; }

    var jid = model::workflow_find_job(pool, st, wf_id, job_key);
    if jid < 0 {
        let alias = map_job_key_to_gha_alias(job_key);
        if alias != job_key {
            jid = model::workflow_find_job(pool, st, wf_id, alias);
        }
    }
    if jid < 0 || jid >= st.jobs.len { return false; }

    let jb = st.jobs[jid];
    var steps_added: i32 = 0;
    for si in jb.step_start..jb.step_start + jb.step_count {
        if si < 0 || si >= st.steps.len { break; }
        let run_cmd = trim(val::sget(pool, st.steps[si].run));
        if run_cmd.len == 0 { continue; }
        if steps_added == 0 { out_script.append("set -e\n"); }
        out_script.append(run_cmd);
        out_script.push('\n');
        steps_added += 1;
    }
    return steps_added > 0;
}
