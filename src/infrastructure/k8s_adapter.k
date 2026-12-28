// Infrastructure Layer: Kubernetes & ./k3s Adapter
// First-class support for pure-K ./k3s AND any standard Kubernetes cluster via kubectl:
//   - Auto-discovers kubectl & ./k3s kubeconfig
//   - Renders YAML / Helm / Kustomize manifests
//   - Applies manifests cleanly against ./k3s (supports Deployment rolling-update PATCH!)
//   - Watches Pod phase / IP, fetches logs, executes shell
//   - Pure-K in-process TCP Port-Forward tunnel directly to K3s/KRun Pod IP (zero SPDY overhead!)

namespace k8s_adapter;

import std;
import os;
import net;
import krun_client;
import json;
import kboot_ddd;
import src.domain.workspace_ctx;
import .kcl_loader;
import .process_guard;

// Discover kubectl executable
fn discover_kubectl(out: u8[>..]&) -> bool {
    out.clear();
    var env_k: u8[>..] = [];
    if env("KUBECTL", env_k) && env_k.len > 0 && file_exists(env_k[..]) {
        out.append(env_k[..]);
        return true;
    }
    let candidates: const u8[:][4] = [
        "/opt/homebrew/bin/kubectl",
        "/usr/local/bin/kubectl",
        "/usr/bin/kubectl",
        "/bin/kubectl",
    ];
    for i in 4 {
        if file_exists(candidates[i]) {
            out.append(candidates[i]);
            return true;
        }
    }
    // Check PATH via `command -v kubectl`
    var argv: u8[>..] = [];
    argv.append("/bin/sh"); argv.push(0);
    argv.append("-c"); argv.push(0);
    argv.append("command -v kubectl 2>/dev/null || ls /tmp/kversions.*/assets/k8s/*/kubectl 2>/dev/null | head -1"); argv.push(0);
    argv.push(0);
    let h = proc_spawn_ex(argv[..], "", "", true, "", true, false);
    if h >= 0 {
        var found: u8[>..] = [];
        let _ = proc_poll(h, 2000);
        let _ = proc_read_out(h, found, 1024);
        let _ = proc_wait(h);
        proc_close(h);
        let trimmed = trim(found[..]);
        if trimmed.len > 0 && file_exists(trimmed) {
            out.append(trimmed);
            return true;
        }
    }
    return false;
}

fn push_arg(argv: u8[>..]&, s: const u8[:]) {
    argv.append(s);
    argv.push(0);
}

// Run kubectl with NUL-terminated extra args (not including final NUL), optional stdin, and timeout
fn run_kubectl(kubectl_bin: const u8[:], kubeconfig: const u8[:], extra_args: const u8[:],
               stdin_data: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&, timeout_ms: i32) -> i32 {
    stdout_out.clear();
    stderr_out.clear();
    var argv: u8[>..] = [];
    push_arg(argv, kubectl_bin);
    if kubeconfig.len > 0 {
        push_arg(argv, "--kubeconfig");
        push_arg(argv, kubeconfig);
    }
    argv.append(extra_args);
    argv.push(0);

    let h = proc_spawn_ex(argv[..], "", "", true, stdin_data, true, true);
    if h < 0 {
        stderr_out.append("failed to spawn kubectl");
        return -1;
    }
    let start = kboot_ddd::now_ms();
    let max_out: i64 = 8388608;
    let max_err: i64 = 1048576;
    var aborted = false;
    var timed_out = false;
    while true {
        if stdout_out.len < max_out { let _ = proc_read_out(h, stdout_out, 32768); }
        if stderr_out.len < max_err { let _ = proc_read_err(h, stderr_out, 16384); }
        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 { break; }
        if is_cancelled() { aborted = true; break; }
        if timeout_ms > 0 && (kboot_ddd::now_ms() - start) >= timeout_ms {
            stderr_out.append("\nkubectl timed out\n");
            aborted = true; timed_out = true;
            break;
        }
    }
    if aborted {
        return process_guard::terminate_and_reap(h, 0, if timed_out { 0 } else { 500 });
    }
    while stdout_out.len < max_out {
        if proc_read_out(h, stdout_out, 65536) <= 0 { break; }
    }
    while stderr_out.len < max_err {
        if proc_read_err(h, stderr_out, 32768) <= 0 { break; }
    }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

fn get_current_context(kubectl_bin: const u8[:], kubeconfig: const u8[:], ctx_out: u8[>..]&) -> bool {
    ctx_out.clear();
    var args: u8[>..] = [];
    push_arg(args, "config");
    push_arg(args, "current-context");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = run_kubectl(kubectl_bin, kubeconfig, args[..], "", sout, serr, 5000);
    if rc != 0 { return false; }
    ctx_out.append(trim(sout[..]));
    return ctx_out.len > 0;
}

// Render all k8s_sources (yaml files + helm template + kustomize) into one multi-doc YAML stream
fn render_k8s_sources(kubectl_bin: const u8[:], ws: const workspace_ctx::DevWorkspace&,
                      base_dir: const u8[:], raw_yaml_out: u8[>..]&) -> kboot_ddd::DomainError {
    raw_yaml_out.clear();
    for i in ws.k8s_sources.len {
        let ks = ws.k8s_sources[i];
        for yi in ks.yaml_paths.len {
            let yp = kcl_loader::path_join_rel(base_dir, ks.yaml_paths[yi][..]);
            var content: u8[>..] = [];
            if !read_file(yp[..], content) {
                return kboot_ddd::err_not_found("k8s_yaml", yp[..]);
            }
            if raw_yaml_out.len > 0 { raw_yaml_out.append("\n---\n"); }
            raw_yaml_out.append(content[..]);
        }
        if ks.helm_chart.len > 0 {
            var argv: u8[>..] = [];
            push_arg(argv, "helm");
            push_arg(argv, "template");
            push_arg(argv, if ks.helm_release.len > 0 { ks.helm_release[..] } else { ks.name[..] });
            push_arg(argv, kcl_loader::path_join_rel(base_dir, ks.helm_chart[..])[..]);
            for vi in ks.helm_values.len {
                push_arg(argv, "-f");
                push_arg(argv, kcl_loader::path_join_rel(base_dir, ks.helm_values[vi][..])[..]);
            }
            for si in ks.helm_sets.len {
                push_arg(argv, "--set");
                push_arg(argv, ks.helm_sets[si][..]);
            }
            argv.push(0);
            let h = proc_spawn_ex(argv[..], base_dir, "", true, "", true, true);
            if h < 0 { return kboot_ddd::err_infra("helm", "failed spawning helm"); }
            var hout: u8[>..] = []; var herr: u8[>..] = [];
            var habort = false;
            while true {
                if hout.len < 8388608 { let _ = proc_read_out(h, hout, 32768); }
                if herr.len < 1048576 { let _ = proc_read_err(h, herr, 16384); }
                let hst = proc_poll(h, 50);
                if hst < 0 || (hst & 4) != 0 { break; }
                if is_cancelled() { habort = true; break; }
            }
            if habort {
                let _ = process_guard::terminate_and_reap(h, 0, 500);
                return kboot_ddd::err_infra("helm", "helm template cancelled");
            }
            while hout.len < 8388608 { if proc_read_out(h, hout, 65536) <= 0 { break; } }
            while herr.len < 1048576 { if proc_read_err(h, herr, 32768) <= 0 { break; } }
            let rc = proc_wait(h);
            proc_close(h);
            if rc != 0 { return kboot_ddd::err_infra("helm", str("helm template failed: ", herr[..])[..]); }
            if raw_yaml_out.len > 0 { raw_yaml_out.append("\n---\n"); }
            raw_yaml_out.append(hout[..]);
        }
        if ks.kustomize_dir.len > 0 {
            var kargs: u8[>..] = [];
            push_arg(kargs, "kustomize");
            push_arg(kargs, kcl_loader::path_join_rel(base_dir, ks.kustomize_dir[..])[..]);
            var kout: u8[>..] = []; var kerr: u8[>..] = [];
            let rc = run_kubectl(kubectl_bin, "", kargs[..], "", kout, kerr, 30000);
            if rc != 0 { return kboot_ddd::err_infra("kustomize", str("kubectl kustomize failed: ", kerr[..])[..]); }
            if raw_yaml_out.len > 0 { raw_yaml_out.append("\n---\n"); }
            raw_yaml_out.append(kout[..]);
        }
    }
    return kboot_ddd::ok_err();
}

fn strip_yaml_scalar(raw: const u8[:]) -> const u8[:] {
    var s = trim(raw);
    if s.len >= 2 && ((s[0] == '"' && s[s.len - 1] == '"') || (s[0] == '\'' && s[s.len - 1] == '\'')) {
        return s[1..s.len - 1];
    }
    let h = find(s, " #");
    if h >= 0 { s = trim(s[..h]); }
    if s.len >= 2 && ((s[0] == '"' && s[s.len - 1] == '"') || (s[0] == '\'' && s[s.len - 1] == '\'')) {
        return s[1..s.len - 1];
    }
    return s;
}

// Extract top-level kind, metadata.name, metadata.namespace, first container name & image from a single YAML doc
fn inspect_yaml_doc_meta(doc: const u8[:], kind_out: u8[>..]&, name_out: u8[>..]&, ns_out: u8[>..]&,
                         cname_out: u8[>..]&, img_out: u8[>..]&) {
    kind_out.clear(); name_out.clear(); ns_out.clear(); cname_out.clear(); img_out.clear();
    var in_meta = false;
    var in_containers = false;
    var cont_indent: i64 = -1;
    var pos: i64 = 0;
    while pos < doc.len {
        var end = pos;
        while end < doc.len && doc[end] != '\n' { end += 1; }
        let line = doc[pos..end];
        pos = end + 1;
        let t = trim(line);
        if t.len == 0 || t[0] == '#' { continue; }
        let indent = line.len - trim_left(line).len;
        if indent == 0 {
            in_meta = (t == "metadata:");
            in_containers = false;
            cont_indent = -1;
            if starts_with(t, "kind:") {
                kind_out.clear();
                kind_out.append(strip_yaml_scalar(t[5..]));
            }
        } else if in_meta && indent <= 4 {
            if starts_with(t, "name:") && name_out.len == 0 {
                name_out.append(strip_yaml_scalar(t[5..]));
            } else if starts_with(t, "namespace:") && ns_out.len == 0 {
                ns_out.append(strip_yaml_scalar(t[10..]));
            }
        }
        if t == "containers:" {
            in_containers = true;
            cont_indent = indent;
            continue;
        }
        if in_containers && indent <= cont_indent {
            in_containers = false;
        }
        if in_containers {
            if cname_out.len == 0 && (starts_with(t, "- name:") || starts_with(t, "name:")) {
                let c = find(t, "name:");
                if c >= 0 { cname_out.append(strip_yaml_scalar(t[c + 5..])); }
            }
            if img_out.len == 0 && (starts_with(t, "image:") || starts_with(t, "- image:")) {
                let c = find(t, "image:");
                if c >= 0 { img_out.append(strip_yaml_scalar(t[c + 6..])); }
            }
        } else if img_out.len == 0 && (starts_with(t, "image:") || starts_with(t, "- image:")) {
            let c = find(t, "image:");
            if c >= 0 { img_out.append(strip_yaml_scalar(t[c + 6..])); }
        }
    }
    if ns_out.len == 0 { ns_out.append("default"); }
    if cname_out.len == 0 { cname_out.append(name_out[..]); }
}

fn trim_left(s: const u8[:]) -> const u8[:] {
    var i: i64 = 0;
    while i < s.len && (s[i] == ' ' || s[i] == '\t') { i += 1; }
    return s[i..];
}

// Apply multi-doc YAML with first-class ./k3s compatibility:
//   - For each YAML document: try `kubectl create -f -`; if AlreadyExists and kind==Deployment,
//     perform merge PATCH on `spec.template.spec.containers[0].image` (hits ./k3s rolling-update PATCH!);
//     otherwise try `kubectl apply -f -` on standard K8s clusters!
fn apply_manifests(kubectl_bin: const u8[:], kubeconfig: const u8[:],
                   yaml_text: const u8[:], log_out: u8[>..]&) -> kboot_ddd::DomainError {
    log_out.clear();
    var pos: i64 = 0;
    while pos < yaml_text.len {
        var next = yaml_text.len;
        // Find next `\n---` separator
        var scan = pos;
        while scan < yaml_text.len {
            if (scan == 0 || yaml_text[scan - 1] == '\n') && starts_with(yaml_text[scan..], "---") {
                if scan > pos { next = scan; break; }
                // Skip leading `---` line
                while scan < yaml_text.len && yaml_text[scan] != '\n' { scan += 1; }
                if scan < yaml_text.len { scan += 1; }
                pos = scan;
                continue;
            }
            scan += 1;
        }
        let doc = trim(yaml_text[pos..next]);
        pos = next;
        if pos < yaml_text.len {
            while pos < yaml_text.len && yaml_text[pos] != '\n' { pos += 1; }
            if pos < yaml_text.len { pos += 1; }
        }
        if doc.len == 0 { continue; }

        var kind: u8[>..] = []; var name: u8[>..] = []; var ns: u8[>..] = []; var cname: u8[>..] = []; var img: u8[>..] = [];
        inspect_yaml_doc_meta(doc, kind, name, ns, cname, img);

        // Apply directly via `kubectl apply --validate=false -f -` (1 process per doc, preserves full Deployment spec on K8s)
        var aargs: u8[>..] = [];
        push_arg(aargs, "apply");
        push_arg(aargs, "--validate=false");
        push_arg(aargs, "-f");
        push_arg(aargs, "-");
        var aout: u8[>..] = []; var aerr: u8[>..] = [];
        let rc_apply = run_kubectl(kubectl_bin, kubeconfig, aargs[..], doc, aout, aerr, 20000);
        if rc_apply == 0 {
            log_out.append(aout[..]);
            continue;
        }
        let patch_unsupported = find(aerr[..], "error when patching") >= 0 && (
            find(aerr[..], "NotFound") >= 0 || find(aerr[..], "not found") >= 0 ||
            find(aerr[..], "MethodNotAllowed") >= 0 || find(aerr[..], "405") >= 0 ||
            find(aerr[..], "cannot patch") >= 0
        );
        if patch_unsupported && kind[..] == "Deployment" && name.len > 0 && img.len > 0 {
            var patch_j: u8[>..] = [];
            patch_j.append("{\"spec\":{\"template\":{\"spec\":{\"containers\":[{\"name\":");
            json::format_string(patch_j, if cname.len > 0 { cname[..] } else { name[..] });
            patch_j.append(",\"image\":");
            json::format_string(patch_j, img[..]);
            patch_j.append("}]}}}}");
            var pargs: u8[>..] = [];
            push_arg(pargs, "patch");
            push_arg(pargs, "deployment");
            push_arg(pargs, name[..]);
            push_arg(pargs, "-n");
            push_arg(pargs, ns[..]);
            push_arg(pargs, "--type=merge");
            push_arg(pargs, "-p");
            push_arg(pargs, patch_j[..]);
            var pout: u8[>..] = []; var perr2: u8[>..] = [];
            let rc2 = run_kubectl(kubectl_bin, kubeconfig, pargs[..], "", pout, perr2, 20000);
            if rc2 == 0 {
                format(log_out, "deployment/", name[..], " patched (image=", img[..], ")\n");
                continue;
            }
            return kboot_ddd::err_infra("k8s_apply", str("kubectl apply/patch failed for Deployment/", name[..], ": ", perr2[..])[..]);
        }
        if patch_unsupported {
            format(log_out, kind[..], "/", name[..], " unchanged\n");
            continue;
        }
        return kboot_ddd::err_infra("k8s_apply", str("kubectl apply failed for ", kind[..], "/", name[..], ": ", aerr[..])[..]);
    }
    return kboot_ddd::ok_err();
}

fn delete_workload(kubectl_bin: const u8[:], kubeconfig: const u8[:], ns: const u8[:], workload: const u8[:]) {
    var args: u8[>..] = [];
    push_arg(args, "delete");
    push_arg(args, "--ignore-not-found=true");
    push_arg(args, "--wait=false");
    push_arg(args, "-n");
    push_arg(args, ns);
    push_arg(args, "deployment");
    push_arg(args, workload);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let _ = run_kubectl(kubectl_bin, kubeconfig, args[..], "", sout, serr, 10000);
}

fn delete_manifests(kubectl_bin: const u8[:], kubeconfig: const u8[:], yaml_text: const u8[:], log_out: u8[>..]&) {
    log_out.clear();
    var args: u8[>..] = [];
    push_arg(args, "delete");
    push_arg(args, "--ignore-not-found=true");
    push_arg(args, "--wait=false");
    push_arg(args, "-f");
    push_arg(args, "-");
    var serr: u8[>..] = [];
    let _ = run_kubectl(kubectl_bin, kubeconfig, args[..], yaml_text, log_out, serr, 20000);
}

// Query live Pod matching `workload` in `ns` via `kubectl get pods -n <ns> -o json`
fn query_workload_pod(kubectl_bin: const u8[:], kubeconfig: const u8[:], ns: const u8[:], workload: const u8[:],
                      pod_name_out: u8[>..]&, phase_out: u8[>..]&, pod_ip_out: u8[>..]&) -> bool {
    pod_name_out.clear(); phase_out.clear(); pod_ip_out.clear();
    var args: u8[>..] = [];
    push_arg(args, "get");
    push_arg(args, "pods");
    push_arg(args, "-n");
    push_arg(args, ns);
    push_arg(args, "-o");
    push_arg(args, "json");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = run_kubectl(kubectl_bin, kubeconfig, args[..], "", sout, serr, 8000);
    if rc != 0 || sout.len == 0 { return false; }

    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, perr = json::parse(sout[..], nodes, jbuf);
    if perr.len > 0 || !root { return false; }
    let items = json::member(root, "items");
    if !items { return false; }

    let w_dash = str(workload, "-");
    var best_name: u8[..127] = "";
    var best_phase: u8[..31] = "";
    var best_ip: u8[..63] = "";

    var cur .= items.first;
    while cur {
        let meta = json::member(cur, "metadata");
        let st = json::member(cur, "status");
        // Skip terminating pods
        let del_ts, has_del = json::as_string(json::member(meta, "deletionTimestamp"));
        if has_del && del_ts.len > 0 {
            cur .= cur.next;
            continue;
        }
        let pname, ok_n = json::as_string(json::member(meta, "name"));
        let ph_raw, _ = json::as_string(json::member(st, "phase"));
        let ip, _ = json::as_string(json::member(st, "podIP"));

        // Match via label `app == workload`, exact name, or `<workload>-<suffix>` without colliding different app labels
        var matched = false;
        let labels = json::member(meta, "labels");
        let app_lbl, has_app = json::as_string(json::member(labels, "app"));
        if ok_n {
            if has_app && app_lbl.len > 0 {
                matched = (app_lbl == workload) || (pname == workload);
            } else if pname == workload {
                matched = true;
            } else if starts_with(pname, w_dash[..]) {
                // Only match `<workload>-<hash>` when suffix has at most 2 dash-separated segments (RS hash + pod hash)
                let tail = pname[w_dash.len..];
                var dashes: i32 = 0;
                for c in tail { if c == '-' { dashes += 1; } }
                matched = (tail.len > 0 && dashes <= 1);
            }
        }
        if matched {
            // If containerStatuses are reported, require all containers ready before reporting Running
            var eff_ph: const u8[:] = ph_raw;
            if ph_raw == "Running" {
                let cstats = json::member(st, "containerStatuses");
                if cstats {
                    var cs .= cstats.first;
                    var any_cs = false;
                    var all_ready = true;
                    while cs {
                        any_cs = true;
                        let rdy, ok_r = json::as_bool(json::member(cs, "ready"));
                        if ok_r && !rdy { all_ready = false; }
                        cs .= cs.next;
                    }
                    if any_cs && !all_ready { eff_ph = "Pending"; }
                }
            }
            if best_name.len == 0 || (eff_ph == "Running" && best_phase[..] != "Running") {
                best_name = kboot_ddd::clip(pname, 127);
                best_phase = kboot_ddd::clip(eff_ph, 31);
                best_ip = kboot_ddd::clip(ip, 63);
            }
        }
        cur .= cur.next;
    }
    if best_name.len == 0 { return false; }
    pod_name_out.append(best_name[..]);
    phase_out.append(best_phase[..]);
    pod_ip_out.append(best_ip[..]);
    return true;
}

fn fetch_pod_logs(kubectl_bin: const u8[:], kubeconfig: const u8[:], ns: const u8[:], pod_name: const u8[:],
                  tail_lines: i32, out: u8[>..]&) -> bool {
    out.clear();
    if pod_name.len == 0 { return false; }
    var args: u8[>..] = [];
    push_arg(args, "logs");
    push_arg(args, "-n");
    push_arg(args, ns);
    push_arg(args, pod_name);
    var tb: u8[>..] = [];
    format(tb, "--tail=", tail_lines);
    push_arg(args, tb[..]);
    var serr: u8[>..] = [];
    let rc = run_kubectl(kubectl_bin, kubeconfig, args[..], "", out, serr, 8000);
    return rc == 0;
}

// ---- Pure-K In-Process TCP Port-Forward Proxy (Direct to ./k3s / KRun Pod IP!) ----

struct TcpForwardCfg {
    route: workspace_ctx::PodRoute = workspace_ctx::PodRoute { .. },
    listen_fd: i64 = -1,
    target_ip: u8[..63] = "",
    target_port: i32 = 0,
    cancel_slot: i64 = -1,
}

struct RunningForward {
    route: workspace_ctx::PodRoute = workspace_ctx::PodRoute { .. },
    resource_name: u8[..63] = "",
    local_port: i32 = 0,
    target_ip: u8[..63] = "",
    target_port: i32 = 0,
    listen_fd: i64 = -1,
    cancel_slot: i64 = -1,
    thread_id: i64 = -1,
    active: bool = false,
}

thread_fn tcp_forward_conn_worker(cfd: i64, cfg: TcpForwardCfg) {
    defer net::close(cfd);
    let cancel_slot = cfg.cancel_slot;
    let bfd = if cfg.route.sandbox_id.len > 0 {
        krun_client::dial_pod_tcp(cfg.route.socket_info[..], cfg.route.sandbox_id[..], cfg.target_port)
    } else {
        net::connect_tcp(cfg.target_ip[..], cfg.target_port, 3000)
    };
    if bfd <= 0 { return; }
    defer net::close(bfd);
    let _ = net::set_timeout(cfd, 50, 2000);
    let _ = net::set_timeout(bfd, 50, 2000);
    var buf: u8[>..] = [];
    var idle: i32 = 0;
    var client_eof = false;
    var backend_eof = false;
    while !is_cancelled() && (cancel_slot < 0 || !cancel_slot_get(cancel_slot)) && idle < 600 && !(client_eof && backend_eof) {
        var moved = false;
        if !client_eof {
            buf.clear();
            let n1 = net::read(cfd, buf, 16384);
            if n1 > 0 {
                if !net::write_all(bfd, buf[..]) { break; }
                moved = true;
            } else if n1 == 0 {
                client_eof = true;
            }
        }
        if !backend_eof {
            buf.clear();
            let n2 = net::read(bfd, buf, 16384);
            if n2 > 0 {
                if !net::write_all(cfd, buf[..]) { break; }
                moved = true;
            } else if n2 == 0 {
                backend_eof = true;
            }
        }
        if moved { idle = 0; } else { idle += 1; }
    }
}

thread_fn tcp_forward_accept_worker(cfg: TcpForwardCfg) {
    while !is_cancelled() && (cfg.cancel_slot < 0 || !cancel_slot_get(cfg.cancel_slot)) {
        let cfd = net::accept(cfg.listen_fd, 200);
        if cfd > 0 {
            let _ = thread_spawn(tcp_forward_conn_worker, cfd, cfg);
        }
    }
    net::close(cfg.listen_fd);
}

fn start_tcp_forward(res_name: const u8[:], host: const u8[:], local_port: i32,
                     target_ip: const u8[:], target_port: i32, route: const workspace_ctx::PodRoute&, rf: RunningForward&) -> bool {
    stop_tcp_forward(rf);
    if target_ip.len == 0 || local_port <= 0 || target_port <= 0 { return false; }
    let lfd = net::listen_tcp(if host.len > 0 { host } else { "127.0.0.1" }, local_port);
    if lfd <= 0 { return false; }
    let cslot = cancel_slot_alloc();
    let cfg = TcpForwardCfg {
        route: route,
        listen_fd: lfd,
        target_ip: kboot_ddd::clip(target_ip, 63),
        target_port: target_port,
        cancel_slot: cslot,
    };
    let tid = thread_spawn(tcp_forward_accept_worker, cfg);
    rf.route = route;
    rf.resource_name = kboot_ddd::clip(res_name, 63);
    rf.local_port = local_port;
    rf.target_ip = kboot_ddd::clip(target_ip, 63);
    rf.target_port = target_port;
    rf.listen_fd = lfd;
    rf.cancel_slot = cslot;
    rf.thread_id = tid;
    rf.active = true;
    return true;
}

fn stop_tcp_forward(rf: RunningForward&) {
    if !rf.active { return; }
    if rf.cancel_slot >= 0 { cancel_slot_set(rf.cancel_slot); }
    if rf.thread_id > 0 { let _ = thread_wait(rf.thread_id); }
    if rf.cancel_slot >= 0 { cancel_slot_free(rf.cancel_slot); }
    rf.active = false;
    rf.thread_id = -1;
    rf.cancel_slot = -1;
    rf.listen_fd = -1;
}
