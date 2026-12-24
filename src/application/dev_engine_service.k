// Application Layer (CQRS): Tilt-Equivalent Dev Engine Reconciler (`up`, `ci`, `down`, `doctor`)
// Coordinates: KCL loader -> FileWatcher -> LiveUpdate / FullRebuild via KRun -> ./k3s & kubectl Deploy ->
// Pure-K TCP Port-Forward -> LocalProcess -> SQLite WAL State Store (shared with :10350 Control API & Web UI).

namespace dev_engine_service;

import std;
import os;
import kboot_ddd;
import kboot_orm;
import src.krun_rt;
import src.domain.workspace_ctx;
import src.domain.session_ctx;
import src.domain.scheduler_ctx;
import src.infrastructure.kcl_loader;
import src.infrastructure.state_store;
import src.infrastructure.file_watcher;
import src.infrastructure.krun_builder;
import src.infrastructure.k8s_adapter;
import src.infrastructure.local_process;
import src.infrastructure.process_guard;

struct EngineOptions {
    self_exe: u8[..255] = "",
    kcl_file: u8[..255] = "",
    work_dir: u8[..255] = ".",
    krun_socket: u8[..255] = "",
    db_path: u8[..255] = "",
    host: u8[..63] = "127.0.0.1",
    port: i32 = 10350,
    mode: u8[..15] = "up", // up | ci
    stream: bool = true,
    open_browser: bool = false,
    poll_ms: i32 = 300,
    timeout_sec: i32 = 0, // 0 = use settings.ci_timeout_sec
    arg_keys: u8[..63][..16] = [],
    arg_vals: u8[..255][..16] = [],
}

struct PendingChanges {
    paths: u8[..255][..64] = [],
}

fn browser_host(host: const u8[:]) -> const u8[:] {
    if host.len == 0 || host == "0.0.0.0" || host == "::" { return "127.0.0.1"; }
    return host;
}

fn launch_browser(host: const u8[:], port: i32) -> bool {
    if port <= 0 { return false; }
    var ci_env: u8[>..] = [];
    if env("CI", ci_env) && ci_env.len > 0 { return false; }
    let url = str("http://", browser_host(host), ":", port, "/");
    var opener: u8[>..] = [];
    var br_env: u8[>..] = [];
    if env("BROWSER", br_env) && br_env.len > 0 {
        let br = trim(br_env[..]);
        if br == "none" { return false; }
        if file_exists(br) { opener.append(br); }
    }
    if opener.len == 0 {
        if file_exists("/usr/bin/open") {
            opener.append("/usr/bin/open");
        } else if file_exists("/usr/bin/xdg-open") {
            var disp: u8[>..] = [];
            if (env("DISPLAY", disp) && disp.len > 0) || (env("WAYLAND_DISPLAY", disp) && disp.len > 0) {
                opener.append("/usr/bin/xdg-open");
            }
        }
    }
    if opener.len == 0 { return false; }
    var argv: u8[>..] = [];
    argv.append(opener[..]); argv.push(0);
    argv.append(url[..]); argv.push(0);
    argv.push(0);
    // Do not tag with KACT_SESSION_ID so kact shutdown never kills the browser.
    let h = proc_spawn_ex(argv[..], "", "", true, "", true, true);
    if h < 0 { return false; }
    let st = proc_poll(h, 500);
    if st < 0 || (st & 4) != 0 { let _ = proc_wait(h); }
    proc_close(h);
    return true;
}

// Deterministic FNV-1a 32-bit hash -> 12 distinct ANSI 256-color codes matching the Web UI palette.
fn resource_ansi_color(res_name: const u8[:]) -> const u8[:] {
    var h: u32 = 2166136261;
    for i in res_name.len {
        h = h ^ res_name[i];
        h = (((h as u64) * 16777619) & 0xffffffff) as! u32;
    }
    let idx = (h % 12) as i32;
    if idx == 0 { return "\x1b[38;5;33m"; }   // blue
    if idx == 1 { return "\x1b[38;5;35m"; }   // emerald
    if idx == 2 { return "\x1b[38;5;135m"; }  // violet
    if idx == 3 { return "\x1b[38;5;172m"; }  // amber
    if idx == 4 { return "\x1b[38;5;197m"; }  // rose
    if idx == 5 { return "\x1b[38;5;37m"; }   // cyan
    if idx == 6 { return "\x1b[38;5;63m"; }   // indigo
    if idx == 7 { return "\x1b[38;5;70m"; }   // lime
    if idx == 8 { return "\x1b[38;5;164m"; }  // fuchsia
    if idx == 9 { return "\x1b[38;5;202m"; }  // orange
    if idx == 10 { return "\x1b[38;5;30m"; }  // teal
    return "\x1b[38;5;39m";                   // sky
}

fn emit_log(db: const kboot_orm::Db&, stream: bool, res_name: const u8[:], level: const u8[:], msg: const u8[:]) {
    state_store::append_log(db, res_name, level, msg);
    if !stream { return; }
    var line: u8[>..] = [];
    let rc = resource_ansi_color(res_name);
    if level == "error" {
        format(line, rc, "[", res_name, "]\x1b[0m \x1b[31m", msg, "\x1b[0m\n");
    } else if level == "ok" {
        format(line, rc, "[", res_name, "]\x1b[0m \x1b[32m", msg, "\x1b[0m\n");
    } else if level == "live" {
        format(line, rc, "[", res_name, "]\x1b[0m \x1b[36m", msg, "\x1b[0m\n");
    } else {
        format(line, rc, "[", res_name, "]\x1b[0m ", msg, "\n");
    }
    write_stdout(line[..]);
    flush_stdout();
}

fn emit_multiline_logs(db: const kboot_orm::Db&, stream: bool, res_name: const u8[:], level: const u8[:], text: const u8[:]) {
    var pos: i64 = 0;
    while pos < text.len {
        var end = pos;
        while end < text.len && text[end] != '\n' { end += 1; }
        let ln = trim(text[pos..end]);
        if ln.len > 0 {
            emit_log(db, stream, res_name, level, ln);
        }
        pos = end + 1;
    }
}

fn parse_kv_args_str(raw: const u8[:], keys: u8[..63][..16]&, vals: u8[..255][..16]&) {
    keys.clear();
    vals.clear();
    var pos: i64 = 0;
    while pos < raw.len && keys.len < 16 {
        while pos < raw.len && (raw[pos] == ' ' || raw[pos] == '\t' || raw[pos] == ',') { pos += 1; }
        var end = pos;
        while end < raw.len && raw[end] != ' ' && raw[end] != '\t' && raw[end] != ',' { end += 1; }
        let tok = raw[pos..end];
        let eq = find(tok, "=");
        if eq > 0 {
            keys.push(kboot_ddd::clip(tok[..eq], 63));
            vals.push(kboot_ddd::clip(tok[eq + 1..], 255));
        }
        pos = end;
    }
}

fn sync_all_states_to_db(db: const kboot_orm::Db&, sess: const session_ctx::SessionState&,
                         states: const session_ctx::ResourceState[:]) {
    let _ = state_store::save_session(db, sess);
    for i in states.len {
        let _ = state_store::upsert_resource(db, states[i]);
    }
}

fn ensure_port_forwards(db: const kboot_orm::Db&, stream: bool, r: const workspace_ctx::DevResource&,
                        pod_ip: const u8[:], forwards: k8s_adapter::RunningForward[>..]&) {
    if pod_ip.len == 0 || r.port_forwards.len == 0 { return; }
    for fi in r.port_forwards.len {
        let pf = r.port_forwards[fi];
        // Check if already active for same resource+local_port+pod_ip
        var existing: i64 = -1;
        for j in forwards.len {
            if forwards[j].resource_name[..] == r.name[..] && forwards[j].local_port == pf.local_port {
                existing = j;
                break;
            }
        }
        if existing >= 0 {
            if forwards[existing].active && forwards[existing].target_ip[..] == pod_ip {
                continue;
            }
            if k8s_adapter::start_tcp_forward(r.name[..], pf.host[..], pf.local_port, pod_ip, pf.container_port, forwards[existing]) {
                emit_log(db, stream, r.name[..], "ok", str("port-forward ready: http://", pf.host[..], ":", pf.local_port, " -> ", pod_ip, ":", pf.container_port)[..]);
            }
        } else {
            var rf = k8s_adapter::RunningForward { .. };
            if k8s_adapter::start_tcp_forward(r.name[..], pf.host[..], pf.local_port, pod_ip, pf.container_port, rf) {
                forwards.push(rf);
                emit_log(db, stream, r.name[..], "ok", str("port-forward ready: http://", pf.host[..], ":", pf.local_port, " -> ", pod_ip, ":", pf.container_port)[..]);
            } else {
                emit_log(db, stream, r.name[..], "error", str("port-forward bind failed on ", pf.host[..], ":", pf.local_port)[..]);
            }
        }
    }
}

fn stop_resource_forwards(res_name: const u8[:], forwards: k8s_adapter::RunningForward[>..]&) {
    for j in forwards.len {
        if forwards[j].active && forwards[j].resource_name[..] == res_name {
            k8s_adapter::stop_tcp_forward(forwards[j]);
        }
    }
}

fn stop_resource_proc(res_name: const u8[:], procs: local_process::RunningProc[>..]&) {
    for j in procs.len {
        if procs[j].active && procs[j].resource_name[..] == res_name {
            local_process::stop_background(procs[j]);
        }
    }
}

// Execute a single build/deploy/live_update/local step for resource `idx`
fn execute_resource_update(db: const kboot_orm::Db&, stream: bool, budget: i32,
                           ws: const workspace_ctx::DevWorkspace&, base_dir: const u8[:],
                           kubectl_bin: const u8[:], kubeconfig: const u8[:],
                           has_krun: bool, krun_ep: const krun_rt::Endpoint&,
                           idx: i32, states: session_ctx::ResourceState[>..]&,
                           pending: PendingChanges[>..]&,
                           built_tags: u8[..255][>..]&,
                           forwards: k8s_adapter::RunningForward[>..]&,
                           procs: local_process::RunningProc[>..]&,
                           sg: process_guard::SessionGuard&) {
    let r = ws.resources[idx];
    let now0 = kboot_ddd::now_ms();
    session_ctx::begin_build(states[idx], now0);
    let _ = state_store::upsert_resource(db, states[idx]);

    // ---- Case A: Local Resource (`cmd` and/or `serve_cmd`) ----
    if r.kind == workspace_ctx::RES_LOCAL {
        let cwd = kcl_loader::path_join_rel(base_dir, r.dir[..]);
        var ok = true;
        var err_msg: u8[>..] = [];
        if r.cmd.len > 0 {
            emit_log(db, stream, r.name[..], "info", str("running local cmd: ", r.cmd[..])[..]);
            var out: u8[>..] = [];
            var cmd_pgid: u8[>..] = [];
            process_guard::alloc_pgid_file(sg, cmd_pgid);
            let rc = local_process::run_shell_sync(r.cmd[..], cwd[..], "", budget, out, sg.session_id[..], cmd_pgid[..], sg.control_port);
            emit_multiline_logs(db, stream, r.name[..], if rc == 0 { "info" } else { "error" }, out[..]);
            if rc != 0 {
                ok = false;
                format(err_msg, "local cmd exited with code ", rc);
            }
        }
        if ok && r.serve_cmd.len > 0 {
            stop_resource_proc(r.name[..], procs);
            var rp = local_process::RunningProc { .. };
            var srv_pgid: u8[>..] = [];
            process_guard::alloc_pgid_file(sg, srv_pgid);
            if local_process::start_background(r.name[..], r.serve_cmd[..], cwd[..], rp, sg.session_id[..], srv_pgid[..], sg.control_port) {
                var placed = false;
                for pi in procs.len {
                    if !procs[pi].active {
                        procs[pi] = rp;
                        placed = true;
                        break;
                    }
                }
                if !placed { procs.push(rp); }
                states[idx].runtime_status = if r.readiness_url.len > 0 { session_ctx::RT_PENDING } else { session_ctx::RT_OK };
                emit_log(db, stream, r.name[..], "ok", str("started serve_cmd: ", r.serve_cmd[..])[..]);
            } else {
                ok = false;
                states[idx].runtime_status = session_ctx::RT_ERROR;
                err_msg.append("failed starting serve_cmd");
            }
        } else if ok && r.serve_cmd.len == 0 {
            states[idx].runtime_status = session_ctx::RT_NOT_APPLICABLE;
        } else if !ok {
            states[idx].runtime_status = session_ctx::RT_ERROR;
        }
        pending[idx].paths.clear();
        let _ = session_ctx::finish_build(states[idx], ok, false, err_msg[..], kboot_ddd::now_ms());
        let done_msg: u8[>..] = if ok { str("local update OK (", states[idx].last_duration_ms, " ms)") } else { str(err_msg[..]) };
        emit_log(db, stream, r.name[..], if ok { "ok" } else { "error" }, done_msg[..]);
        let _ = state_store::upsert_resource(db, states[idx]);
        return;
    }

    // ---- Case B: Kubernetes Resource (LiveUpdate fast path OR Full KRun Build + ./k3s Apply) ----
    var did_live_update = false;
    var ok = true;
    var err_msg: u8[>..] = [];

    if r.image_idx >= 0 && r.image_idx < ws.images.len {
        let img = ws.images[r.image_idx];
        let pod_running = (states[idx].runtime_status == session_ctx::RT_OK) && (states[idx].last_container_id.len > 0);
        var dec = scheduler_ctx::UpdateDecision { .. };
        scheduler_ctx::classify_image_changes(ws, img, pending[idx].paths[..], pod_running,
                                              states[idx].has_initialized, states[idx].force_full_rebuild, dec);

        if dec.mode == scheduler_ctx::DECISION_LIVE_UPDATE && has_krun {
            emit_log(db, stream, r.name[..], "live", str("Live Update -> container ", states[idx].last_container_id[..])[..]);
            var lu_log: u8[>..] = [];
            let lu_err = krun_builder::live_update_container(krun_ep, base_dir, img, dec, states[idx].last_container_id[..], lu_log);
            emit_multiline_logs(db, stream, r.name[..], "live", lu_log[..]);
            if !kboot_ddd::is_err(lu_err) {
                did_live_update = true;
            } else {
                // Automatic safe fallback to full rebuild if live update fails!
                emit_log(db, stream, r.name[..], "info", str("Live Update fallback to full rebuild: ", lu_err.message[..])[..]);
            }
        }

        if !did_live_update {
            if !has_krun && img.custom_cmd.len == 0 {
                ok = false;
                err_msg.append("KRun CRI v1 runtime socket unavailable for image build");
            } else {
                emit_log(db, stream, r.name[..], "info", str("building image '", img.ref[..], "' (", dec.reason[..], ")")[..]);
                var new_tag: u8[>..] = [];
                var b_log: u8[>..] = [];
                let berr = krun_builder::build_image(krun_ep, ws, base_dir, img, new_tag, b_log);
                if kboot_ddd::is_err(berr) {
                    ok = false;
                    err_msg.append(berr.message[..]);
                    emit_log(db, stream, r.name[..], "error", berr.message[..]);
                } else {
                    built_tags[r.image_idx] = kboot_ddd::clip(new_tag[..], 255);
                    states[idx].last_image_tag = kboot_ddd::clip(new_tag[..], 255);
                    emit_log(db, stream, r.name[..], "info", b_log[..]);
                }
            }
        }
    }

    // Apply K8s manifests on full build / initial deploy (skipped on Live Update fast path!)
    if ok && !did_live_update {
        var raw_yaml: u8[>..] = [];
        let rerr = k8s_adapter::render_k8s_sources(kubectl_bin, ws, base_dir, raw_yaml);
        if kboot_ddd::is_err(rerr) {
            ok = false;
            err_msg.append(rerr.message[..]);
        } else if raw_yaml.len > 0 {
            var refs: u8[..255][>..] = [];
            for ii in ws.images.len { refs.push(ws.images[ii].ref); }
            var final_yaml: u8[>..] = [];
            var rw_cnt: i32 = 0;
            workspace_ctx::rewrite_yaml_images(raw_yaml[..], refs[..], built_tags[..], final_yaml, rw_cnt);

            var a_log: u8[>..] = [];
            let aerr = k8s_adapter::apply_manifests(kubectl_bin, kubeconfig, final_yaml[..], a_log);
            emit_multiline_logs(db, stream, r.name[..], if kboot_ddd::is_err(aerr) { "error" } else { "info" }, a_log[..]);
            if kboot_ddd::is_err(aerr) {
                ok = false;
                err_msg.append(aerr.message[..]);
            } else {
                states[idx].runtime_status = session_ctx::RT_PENDING;
            }
        }
    }

    pending[idx].paths.clear();
    let _ = session_ctx::finish_build(states[idx], ok, did_live_update, err_msg[..], kboot_ddd::now_ms());
    if ok {
        let mode_lbl = if did_live_update { "Live Update OK" } else { "Deploy OK" };
        emit_log(db, stream, r.name[..], if did_live_update { "live" } else { "ok" },
                 str(mode_lbl, " (", states[idx].last_duration_ms, " ms)")[..]);
    } else {
        emit_log(db, stream, r.name[..], "error", str("Update FAILED: ", err_msg[..])[..]);
    }
    let _ = state_store::upsert_resource(db, states[idx]);
}

// Refresh live Pod phase, Pod IP, KRun container ID, and pure-K TCP Port-Forwards for all enabled K8s resources
fn poll_runtime_status(db: const kboot_orm::Db&, stream: bool,
                       ws: const workspace_ctx::DevWorkspace&,
                       kubectl_bin: const u8[:], kubeconfig: const u8[:],
                       has_krun: bool, krun_ep: const krun_rt::Endpoint&,
                       states: session_ctx::ResourceState[>..]&,
                       forwards: k8s_adapter::RunningForward[>..]&,
                       procs: local_process::RunningProc[>..]&) {
    // Poll background local processes
    var pout: u8[>..] = [];
    for j in procs.len {
        if !procs[j].active { continue; }
        pout.clear();
        let alive = local_process::poll_background(procs[j], pout);
        if pout.len > 0 { emit_multiline_logs(db, stream, procs[j].resource_name[..], "info", pout[..]); }
        if !alive {
            let ri = workspace_ctx::find_resource_idx(ws, procs[j].resource_name[..]);
            if ri >= 0 && !states[ri].disabled {
                states[ri].runtime_status = session_ctx::RT_ERROR;
                states[ri].last_error = "serve_cmd exited unexpectedly";
                let _ = state_store::upsert_resource(db, states[ri]);
                emit_log(db, stream, procs[j].resource_name[..], "error", "serve_cmd exited unexpectedly");
            }
        } else {
            let ri = workspace_ctx::find_resource_idx(ws, procs[j].resource_name[..]);
            if ri >= 0 && !states[ri].disabled && states[ri].runtime_status == session_ctx::RT_PENDING && ws.resources[ri].readiness_url.len > 0 {
                if local_process::probe_http_ready(ws.resources[ri].readiness_url[..]) {
                    states[ri].runtime_status = session_ctx::RT_OK;
                    let _ = state_store::upsert_resource(db, states[ri]);
                    emit_log(db, stream, procs[j].resource_name[..], "ok", str("readiness probe OK: ", ws.resources[ri].readiness_url[..])[..]);
                }
            }
        }
    }

    // Poll K8s pods (./k3s or any K8s)
    if kubectl_bin.len == 0 { return; }
    var pname: u8[>..] = []; var phase: u8[>..] = []; var pip: u8[>..] = []; var cid: u8[>..] = [];
    for i in ws.resources.len {
        let r = ws.resources[i];
        if r.kind != workspace_ctx::RES_K8S || states[i].disabled || !states[i].has_initialized { continue; }
        if k8s_adapter::query_workload_pod(kubectl_bin, kubeconfig, r.ns[..], r.workload[..], pname, phase, pip) {
            var changed = false;
            if states[i].last_pod_name[..] != pname[..] {
                states[i].last_pod_name = kboot_ddd::clip(pname[..], 127);
                changed = true;
            }
            if states[i].last_pod_ip[..] != pip[..] {
                states[i].last_pod_ip = kboot_ddd::clip(pip[..], 63);
                changed = true;
            }
            var new_rt = session_ctx::RT_PENDING;
            if phase[..] == "Running" || phase[..] == "Succeeded" {
                new_rt = session_ctx::RT_OK;
            } else if phase[..] == "Failed" {
                new_rt = session_ctx::RT_ERROR;
            }
            if states[i].runtime_status != new_rt {
                states[i].runtime_status = new_rt;
                changed = true;
                if new_rt == session_ctx::RT_OK {
                    emit_log(db, stream, r.name[..], "ok", str("Pod ", pname[..], " Ready (IP=", pip[..], ")")[..]);
                }
            }
            if new_rt == session_ctx::RT_OK && has_krun {
                if krun_builder::find_k3s_container(krun_ep, r.ns[..], pname[..], cid) {
                    if states[i].last_container_id[..] != cid[..] {
                        states[i].last_container_id = kboot_ddd::clip(cid[..], 127);
                        changed = true;
                    }
                }
            }
            if new_rt == session_ctx::RT_OK && pip.len > 0 {
                ensure_port_forwards(db, stream, r, pip[..], forwards);
            }
            if changed {
                let _ = state_store::upsert_resource(db, states[i]);
            }
        }
    }
}

// Run one-shot `kact down`: tear down all K8s manifests from `kact.kcl`
fn run_down(opts: const EngineOptions&) -> i32 {
    var kcl_path: u8[>..] = [];
    if !kcl_loader::resolve_kcl_path(opts.kcl_file[..], opts.work_dir[..], kcl_path) {
        write_stderr("kact down: kact.kcl not found (pass -f <path>)\n");
        return 1;
    }
    var ws = workspace_ctx::DevWorkspace { .. };
    var files: u8[..255][>..] = [];
    let lerr = kcl_loader::load_workspace(kcl_path[..], opts.arg_keys[..], opts.arg_vals[..], ws, files);
    if kboot_ddd::is_err(lerr) {
        write_stderr(str("kact down: ", lerr.message[..], "\n"));
        return 1;
    }
    let base_dir = kcl_loader::path_dirname(kcl_path[..]);
    process_guard::reap_stale_sessions(base_dir);
    var has_k8s = ws.k8s_sources.len > 0;
    for i in ws.resources.len {
        if ws.resources[i].kind == workspace_ctx::RES_K8S { has_k8s = true; break; }
    }
    if has_k8s {
        var kubectl_bin: u8[>..] = [];
        if !k8s_adapter::discover_kubectl(kubectl_bin) {
            write_stderr("kact down: kubectl not found on PATH\n");
            return 1;
        }
        var kubeconfig: u8[>..] = [];
        let _ = kcl_loader::resolve_kubeconfig(ws, base_dir, kubeconfig);
        // Fail-closed allow_k8s_contexts guard before tearing down any K8s manifests/workloads
        if ws.allow_k8s_contexts.len > 0 {
            var cur_ctx: u8[>..] = [];
            if !k8s_adapter::get_current_context(kubectl_bin[..], kubeconfig[..], cur_ctx) {
                write_stderr("kact down: cannot determine current kube context while allow_k8s_contexts is set\n");
                return 1;
            }
            if !workspace_ctx::is_context_allowed(ws, cur_ctx[..]) {
                write_stderr(str("kact down: kube context '", cur_ctx[..], "' is not in workspace.allow_k8s_contexts\n"));
                return 1;
            }
        }
        var raw_yaml: u8[>..] = [];
        let rerr = k8s_adapter::render_k8s_sources(kubectl_bin[..], ws, base_dir, raw_yaml);
        if !kboot_ddd::is_err(rerr) && raw_yaml.len > 0 {
            var dlog: u8[>..] = [];
            k8s_adapter::delete_manifests(kubectl_bin[..], kubeconfig[..], raw_yaml[..], dlog);
            if dlog.len > 0 { write_stdout(dlog[..]); }
        }
        for i in ws.resources.len {
            if ws.resources[i].kind == workspace_ctx::RES_K8S {
                k8s_adapter::delete_workload(kubectl_bin[..], kubeconfig[..], ws.resources[i].ns[..], ws.resources[i].workload[..]);
            }
        }
    }
    write_stdout(str("kact down: cleaned up workspace '", ws.name[..], "'\n"));
    return 0;
}

// Run `kact doctor` (preflight check for kact.kcl, KRun CRI socket, kubectl, and ./k3s connectivity)
fn run_doctor(opts: const EngineOptions&) -> i32 {
    write_stdout("kact doctor — Pure-K Dev & Actions Engine (KBoot 4-Layer DDD)\n");
    var kcl_path: u8[>..] = [];
    var ws = workspace_ctx::DevWorkspace { .. };
    var has_kcl = kcl_loader::resolve_kcl_path(opts.kcl_file[..], opts.work_dir[..], kcl_path);
    if has_kcl {
        var files: u8[..255][>..] = [];
        let lerr = kcl_loader::load_workspace(kcl_path[..], opts.arg_keys[..], opts.arg_vals[..], ws, files);
        if kboot_ddd::is_err(lerr) {
            write_stdout(str("  [FAIL] kact.kcl: ", lerr.message[..], "\n"));
        } else {
            write_stdout(str("  [OK]   kact.kcl: ", kcl_path[..], " (workspace=", ws.name[..], ", images=", ws.images.len, ", resources=", ws.resources.len, ")\n"));
        }
    } else {
        write_stdout("  [INFO] kact.kcl: not found in current directory\n");
    }

    var ep = krun_rt::Endpoint { .. };
    if krun_builder::detect_dev_endpoint(opts.krun_socket[..], ep) {
        let kv, kerr = krun_rt::engine_version(ep);
        if kerr.len == 0 && kv.len > 0 {
            write_stdout(str("  [OK]   krun CRI v1 socket: ", ep.raw_uri[..], " (krun=", kv[..], ")\n"));
        } else {
            write_stdout(str("  [OK]   krun CRI v1 socket: ", ep.raw_uri[..], "\n"));
        }
    } else {
        write_stdout("  [WARN] krun CRI v1 socket: not reachable\n");
    }

    var kubectl_bin: u8[>..] = [];
    if k8s_adapter::discover_kubectl(kubectl_bin) {
        write_stdout(str("  [OK]   kubectl: ", kubectl_bin[..], "\n"));
        let base_dir = if has_kcl { kcl_loader::path_dirname(kcl_path[..]) } else { opts.work_dir[..] };
        var kc: u8[>..] = [];
        if kcl_loader::resolve_kubeconfig(ws, base_dir, kc) {
            var ctx: u8[>..] = [];
            let _ = k8s_adapter::get_current_context(kubectl_bin[..], kc[..], ctx);
            write_stdout(str("  [OK]   kubeconfig: ", kc[..], " (context=", ctx[..], ")\n"));
        } else {
            write_stdout("  [WARN] kubeconfig: not found (set workspace.kubeconfig or KUBECONFIG)\n");
        }
    } else {
        write_stdout("  [WARN] kubectl: not found\n");
    }
    return 0;
}

// Core Dev Engine loop (drives both `kact up` and `kact ci`; shared SQLite DB lets :10350 Control API serve live state!)
fn run_dev_loop(db: const kboot_orm::Db&, opts: const EngineOptions&,
                ws_init: workspace_ctx::DevWorkspace&, kcl_path: const u8[:], base_dir: const u8[:],
                kubectl_bin: const u8[:], kubeconfig: const u8[:],
                has_krun: bool, krun_ep: const krun_rt::Endpoint&) -> i32 {
    var ws = ws_init;
    var ad_buf: u8[>..] = [];
    session_ctx::format_arg_defs_json(ws, ad_buf);
    var sess = session_ctx::SessionState {
        workspace_name: ws.name,
        mode: opts.mode,
        started_at_ms: kboot_ddd::now_ms(),
        global_gen: 1,
        kcl_path: kboot_ddd::clip(kcl_path, 255),
        arg_defs_json: kboot_ddd::clip(ad_buf[..], 4095),
        ..
    };

    var states: session_ctx::ResourceState[>..] = [];
    session_ctx::init_resource_states(ws, states);
    var pending: PendingChanges[>..] = [];
    for _ in ws.resources.len { pending.push(PendingChanges { .. }); }
    var built_tags: u8[..255][>..] = [];
    for ii in ws.images.len { built_tags.push(ws.images[ii].ref); }
    var forwards: k8s_adapter::RunningForward[>..] = [];
    var procs: local_process::RunningProc[>..] = [];
    var sg = process_guard::SessionGuard { .. };
    process_guard::start(opts.self_exe[..], base_dir, sg);
    sg.control_port = opts.port;

    sync_all_states_to_db(db, sess, states[..]);
    emit_log(db, opts.stream, "kact", "ok",
             str("started '", ws.name[..], "' (mode=", opts.mode[..], ", resources=", ws.resources.len,
                 ", control-api=http://", opts.host[..], ":", opts.port, ")")[..]);
    if opts.open_browser && launch_browser(opts.host[..], opts.port) {
        emit_log(db, opts.stream, "kact", "ok",
                 str("opened browser: http://", browser_host(opts.host[..]), ":", opts.port, "/")[..]);
    }
    var ep_line: u8[>..] = [];
    var seen_urls: u8[..255][>..] = [];
    for ri in ws.resources.len {
        for li in ws.resources[ri].links.len {
            let lk = ws.resources[ri].links[li];
            if lk.url.len == 0 { continue; }
            var dup = false;
            for si in seen_urls.len {
                if seen_urls[si][..] == lk.url[..] { dup = true; break; }
            }
            if dup { continue; }
            seen_urls.push(lk.url);
            if ep_line.len > 0 { ep_line.append("  |  "); }
            if lk.name.len > 0 && lk.name[..] != lk.url[..] {
                ep_line.append(lk.name[..]);
                ep_line.append(": ");
            }
            ep_line.append(lk.url[..]);
        }
    }
    if ep_line.len > 0 {
        emit_log(db, opts.stream, "kact", "ok", str("endpoints: ", ep_line[..])[..]);
    }

    var prev_snaps: file_watcher::FileStamp[>..] = [];
    var curr_snaps: file_watcher::FileStamp[>..] = [];
    var changed: u8[..255][>..] = [];
    file_watcher::scan_dir_iter(base_dir, ws, prev_snaps);

    let ci_mode = (opts.mode[..] == "ci");
    let timeout_ms: i64 = (if opts.timeout_sec > 0 { opts.timeout_sec } else { ws.settings.ci_timeout_sec }) * 1000;
    var exit_code: i32 = 0;

    while !is_cancelled() && !sess.shutting_down {
        // 1. Drain control commands from :10350 API (`trigger` / `enable` / `disable` / `args` / `down`)
        var cmds: state_store::ControlCommand[>..] = [];
        state_store::drain_commands(db, cmds);
        for ci in cmds.len {
            let cmd = cmds[ci];
            if cmd.kind[..] == "down" {
                sess.shutting_down = true;
                emit_log(db, opts.stream, "kact", "info", "received remote down command");
                break;
            }
            let ridx = workspace_ctx::find_resource_idx(ws, cmd.target[..]);
            if cmd.kind[..] == "trigger" && ridx >= 0 {
                sess.global_gen += 1;
                let force_full = (cmd.payload[..] == "full");
                let terr = session_ctx::apply_trigger(states[ridx], sess.global_gen, force_full);
                if kboot_ddd::is_err(terr) {
                    emit_log(db, opts.stream, cmd.target[..], "error", terr.message[..]);
                } else {
                    emit_log(db, opts.stream, cmd.target[..], "info", if force_full { "manual full rebuild triggered" } else { "manual trigger queued" });
                    let _ = state_store::upsert_resource(db, states[ridx]);
                }
            } else if cmd.kind[..] == "disable" && ridx >= 0 {
                sess.global_gen += 1;
                session_ctx::apply_disable(states[ridx], true, sess.global_gen);
                let _ = state_store::upsert_resource(db, states[ridx]);
                stop_resource_forwards(ws.resources[ridx].name[..], forwards);
                stop_resource_proc(ws.resources[ridx].name[..], procs);
                if ws.resources[ridx].kind == workspace_ctx::RES_K8S && kubectl_bin.len > 0 {
                    k8s_adapter::delete_workload(kubectl_bin, kubeconfig, ws.resources[ridx].ns[..], ws.resources[ridx].workload[..]);
                }
                emit_log(db, opts.stream, cmd.target[..], "info", "resource disabled");
            } else if cmd.kind[..] == "enable" && ridx >= 0 {
                sess.global_gen += 1;
                session_ctx::apply_disable(states[ridx], false, sess.global_gen);
                emit_log(db, opts.stream, cmd.target[..], "ok", "resource enabled & queued");
                let _ = state_store::upsert_resource(db, states[ridx]);
            } else if cmd.kind[..] == "args" {
                var new_ak: u8[..63][..16] = [];
                var new_av: u8[..255][..16] = [];
                parse_kv_args_str(cmd.payload[..], new_ak, new_av);
                var next_ws = workspace_ctx::DevWorkspace { .. };
                var lfiles: u8[..255][>..] = [];
                let lerr = kcl_loader::load_workspace(kcl_path, new_ak[..], new_av[..], next_ws, lfiles);
                if kboot_ddd::is_err(lerr) {
                    sess.kcl_error = kboot_ddd::clip(lerr.message[..], 255);
                    emit_log(db, opts.stream, "kact", "error", str("args reload failed: ", lerr.message[..])[..]);
                } else {
                    var ctx_ok = true;
                    var next_has_k8s = next_ws.k8s_sources.len > 0;
                    for ri2 in next_ws.resources.len {
                        if next_ws.resources[ri2].kind == workspace_ctx::RES_K8S { next_has_k8s = true; break; }
                    }
                    if next_has_k8s && next_ws.allow_k8s_contexts.len > 0 {
                        var cur_ctx: u8[>..] = [];
                        if kubectl_bin.len == 0 || !k8s_adapter::get_current_context(kubectl_bin, kubeconfig, cur_ctx) ||
                           !workspace_ctx::is_context_allowed(next_ws, cur_ctx[..]) {
                            ctx_ok = false;
                            sess.kcl_error = "reloaded workspace context rejected by allow_k8s_contexts";
                            emit_log(db, opts.stream, "kact", "error", sess.kcl_error[..]);
                        }
                    }
                    if ctx_ok {
                        // Stop & remove resources deleted by the reloaded workspace
                        for old_i in ws.resources.len {
                            let old_name = ws.resources[old_i].name[..];
                            if workspace_ctx::find_resource_idx(next_ws, old_name) < 0 {
                                stop_resource_forwards(old_name, forwards);
                                stop_resource_proc(old_name, procs);
                                state_store::delete_resource(db, old_name);
                            }
                        }
                        // Reconcile state vectors for the new workspace
                        var next_states: session_ctx::ResourceState[>..] = [];
                        session_ctx::init_resource_states(next_ws, next_states);
                        var ad_buf2: u8[>..] = [];
                        session_ctx::format_arg_defs_json(next_ws, ad_buf2);
                        sess.arg_defs_json = kboot_ddd::clip(ad_buf2[..], 4095);
                        sess.global_gen += 1;
                        for ni in next_ws.resources.len {
                            let old_idx = workspace_ctx::find_resource_idx(ws, next_ws.resources[ni].name[..]);
                            if old_idx >= 0 && old_idx < states.len {
                                let prev_st = states[old_idx];
                                next_states[ni].version = prev_st.version + 1;
                                next_states[ni].disabled = prev_st.disabled;
                                next_states[ni].has_initialized = prev_st.has_initialized;
                                next_states[ni].build_count = prev_st.build_count;
                                next_states[ni].live_update_count = prev_st.live_update_count;
                                next_states[ni].last_image_tag = prev_st.last_image_tag;
                                next_states[ni].last_container_id = prev_st.last_container_id;
                                next_states[ni].last_pod_name = prev_st.last_pod_name;
                                next_states[ni].last_pod_ip = prev_st.last_pod_ip;
                            }
                            if !next_states[ni].disabled {
                                session_ctx::mark_dirty(next_states[ni], sess.global_gen, true);
                            }
                        }
                        var next_pending: PendingChanges[>..] = [];
                        for _ in next_ws.resources.len { next_pending.push(PendingChanges { .. }); }
                        var next_tags: u8[..255][>..] = [];
                        for ii in next_ws.images.len { next_tags.push(next_ws.images[ii].ref); }

                        workspace_ctx::replace_workspace(ws, next_ws);
                        states.clear();
                        for i in next_states.len { states.push(next_states[i]); }
                        pending.clear();
                        for i in next_pending.len { pending.push(next_pending[i]); }
                        built_tags.clear();
                        for i in next_tags.len { built_tags.push(next_tags[i]); }
                        sess.workspace_name = ws.name;
                        sess.kcl_error = "";
                        sync_all_states_to_db(db, sess, states[..]);
                        emit_log(db, opts.stream, "kact", "ok", str("reloaded kact.kcl with args: ", cmd.payload[..])[..]);
                    }
                }
                let _ = state_store::save_session(db, sess);
            }
        }
        if sess.shutting_down { break; }

        // 2. Scan workspace files for live changes (in `up` mode)
        if !ci_mode {
            file_watcher::scan_dir_iter(base_dir, ws, curr_snaps);
            file_watcher::diff_snapshots(prev_snaps[..], curr_snaps[..], changed);
            if changed.len > 0 {
                prev_snaps.clear();
                for si in curr_snaps.len { prev_snaps.push(curr_snaps[si]); }
                sess.global_gen += 1;

                for ri in ws.resources.len {
                    let r = ws.resources[ri];
                    if states[ri].disabled || r.trigger_mode == workspace_ctx::TRIGGER_MANUAL { continue; }
                    if r.kind == workspace_ctx::RES_K8S && r.image_idx >= 0 && r.image_idx < ws.images.len {
                        let img = ws.images[r.image_idx];
                        var dec = scheduler_ctx::UpdateDecision { .. };
                        scheduler_ctx::classify_image_changes(ws, img, changed[..], true, true, false, dec);
                        if dec.mode != scheduler_ctx::DECISION_NONE {
                            // Only queue paths relevant to this image so unrelated edits don't saturate the 64-path cap
                            let ctx_n = scheduler_ctx::norm_path(img.context[..]);
                            for ci2 in changed.len {
                                let cp = scheduler_ctx::norm_path(changed[ci2][..]);
                                let in_ctx = (ctx_n.len == 0 || ctx_n == "." || cp == ctx_n || (starts_with(cp, ctx_n) && cp.len > ctx_n.len && cp[ctx_n.len] == '/'));
                                if in_ctx && pending[ri].paths.len < 64 {
                                    pending[ri].paths.push(changed[ci2]);
                                }
                            }
                            session_ctx::mark_dirty(states[ri], sess.global_gen, dec.mode == scheduler_ctx::DECISION_FULL_REBUILD);
                            let _ = state_store::upsert_resource(db, states[ri]);
                            emit_log(db, opts.stream, r.name[..], "info", str("file change detected (", dec.reason[..], ")")[..]);
                        }
                    } else if r.kind == workspace_ctx::RES_LOCAL {
                        if scheduler_ctx::local_resource_affected(ws, r, changed[..]) {
                            session_ctx::mark_dirty(states[ri], sess.global_gen, false);
                            let _ = state_store::upsert_resource(db, states[ri]);
                            emit_log(db, opts.stream, r.name[..], "info", "file change detected -> re-running local resource");
                        }
                    }
                }
            }
        }

        // 3. Poll live runtime status (./k3s Pods, KRun container IDs, TCP Port-Forwards, Local Procs)
        poll_runtime_status(db, opts.stream, ws, kubectl_bin, kubeconfig, has_krun, krun_ep, states, forwards, procs);

        // 4. Launch eligible pending resources in topological DAG order
        var hold: u8[>..] = [];
        for ri in ws.resources.len {
            if is_cancelled() { break; }
            if scheduler_ctx::check_resource_runnable(ws, states[..], ri as! i32, 0, hold) {
                let budget = session_ctx::local_budget_ms(ci_mode, kboot_ddd::now_ms() - sess.started_at_ms, timeout_ms, ws.resources[ri].cmd_timeout_sec);
                if budget == 0 { break; }
                execute_resource_update(db, opts.stream, budget, ws, base_dir, kubectl_bin, kubeconfig,
                                        has_krun, krun_ep, ri as! i32, states, pending, built_tags, forwards, procs, sg);
            } else if hold.len > 0 && states[ri].hold_reason[..] != hold[..] {
                states[ri].hold_reason = kboot_ddd::clip(hold[..], 127);
                let _ = state_store::upsert_resource(db, states[ri]);
            }
        }

        // 5. Evaluate `kact ci` terminal verdict
        if ci_mode {
            let elapsed = kboot_ddd::now_ms() - sess.started_at_ms;
            let v = session_ctx::evaluate_ci_verdict(ws, states[..], elapsed, timeout_ms);
            if v == session_ctx::CI_PASS {
                emit_log(db, opts.stream, "kact", "ok", str("CI PASSED: all resources ready in ", elapsed, " ms")[..]);
                exit_code = 0;
                break;
            } else if v == session_ctx::CI_FAIL {
                emit_log(db, opts.stream, "kact", "error", "CI FAILED: one or more resources entered error state");
                exit_code = 1;
                break;
            } else if v == session_ctx::CI_TIMEOUT {
                emit_log(db, opts.stream, "kact", "error", str("CI TIMED OUT after ", elapsed, " ms")[..]);
                exit_code = 124;
                break;
            }
        }

        var rem_ms = if opts.poll_ms > 50 { opts.poll_ms } else { 250 };
        while rem_ms > 0 && !is_cancelled() && !sess.shutting_down {
            let chunk = if rem_ms > 50 { 50 } else { rem_ms };
            sleep_ms(chunk);
            rem_ms -= chunk;
        }
    }

    // 6. Clean teardown in reverse DAG order (dependents first, base infra like postgres last)
    sess.shutting_down = true;
    let _ = state_store::save_session(db, sess);
    process_guard::mark_shutting_down(sg);
    for j in forwards.len { k8s_adapter::stop_tcp_forward(forwards[j]); }

    // Compute topological depth for each workspace resource so waves tear down leaf -> root.
    var depth: i32[>..] = [];
    for _ in ws.resources.len { depth.push(0); }
    var max_depth: i32 = 0;
    for _ in ws.resources.len {
        var changed = false;
        for ri in ws.resources.len {
            let r = ws.resources[ri];
            var d: i32 = depth[ri];
            for di in r.resource_deps.len {
                let dep_idx = workspace_ctx::find_resource_idx(ws, r.resource_deps[di][..]);
                if dep_idx >= 0 && depth[dep_idx] + 1 > d {
                    d = depth[dep_idx] + 1;
                }
            }
            if d != depth[ri] {
                depth[ri] = d;
                if d > max_depth { max_depth = d; }
                changed = true;
            }
        }
        if !changed { break; }
    }
    var stopped: bool[>..] = [];
    for _ in procs.len { stopped.push(false); }
    var wave: i64[>..] = [];
    var d = max_depth;
    while d >= 0 {
        wave.clear();
        for j in procs.len {
            if !procs[j].active || stopped[j] { continue; }
            let ri = workspace_ctx::find_resource_idx(ws, procs[j].resource_name[..]);
            let pd = if ri >= 0 { depth[ri] } else { max_depth };
            if pd == d {
                wave.push(j);
                stopped[j] = true;
            }
        }
        if wave.len > 0 { local_process::stop_batch_background(procs, wave[..]); }
        d -= 1;
    }
    wave.clear();
    for j in procs.len {
        if procs[j].active { wave.push(j); }
    }
    if wave.len > 0 { local_process::stop_batch_background(procs, wave[..]); }

    krun_rt::shutdown_managed();
    process_guard::stop_clean(sg);
    return exit_code;
}
