// Infrastructure Layer: K3s & Kubernetes Control Plane Admin Adapter
// Powers the K3s Control Plane Management views in the kact :10350 Web Dashboard.
// All subprocess calls use strict argv arrays (zero shell interpolation) and allowlisted
// resource kinds / RFC-1123 name validation.

namespace k3s_admin;

import std;
import os;
import json;
import kboot_ddd;
import .kcl_loader;
import .k8s_adapter;
import .process_guard;

struct K3sTarget {
    base_dir: u8[..255] = "",
    kubectl_bin: u8[..255] = "",
    kubeconfig: u8[..255] = "",
    k3s_bin: u8[..255] = "",
    data_dir: u8[..255] = "",
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn is_safe_k8s_name(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 253 { return false; }
    if s[0] == '-' || s[0] == '.' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '_';
        if !ok { return false; }
        if c == '.' && i + 1 < s.len && s[i + 1] == '.' { return false; }
    }
    return true;
}

fn is_safe_flag_val(s: const u8[:], max_len: i64) -> bool {
    if s.len == 0 || s.len > max_len { return false; }
    if s[0] == '-' { return false; }
    for i in s.len {
        let c = s[i];
        if c < 0x20 || c == 0x7f { return false; }
    }
    return true;
}

fn looks_like_json_obj_or_arr(s: const u8[:]) -> bool {
    let t = trim(s);
    if t.len < 2 { return false; }
    return (t[0] == '{' && t[t.len - 1] == '}') || (t[0] == '[' && t[t.len - 1] == ']');
}

fn push_arg(argv: u8[>..]&, s: const u8[:]) {
    argv.append(s);
    argv.push(0);
}

fn run_bin(bin_path: const u8[:], extra_args: const u8[:], stdin_data: const u8[:],
           stdout_out: u8[>..]&, stderr_out: u8[>..]&, timeout_ms: i32) -> i32 {
    stdout_out.clear();
    stderr_out.clear();
    if bin_path.len == 0 {
        stderr_out.append("executable not found");
        return -1;
    }
    var argv: u8[>..] = [];
    push_arg(argv, bin_path);
    argv.append(extra_args);
    argv.push(0);

    let h = proc_spawn_ex(argv[..], "", "", true, stdin_data, true, true);
    if h < 0 {
        stderr_out.append("failed to spawn process");
        return -1;
    }
    let start = kboot_ddd::now_ms();
    let max_out: i64 = 8388608;
    let max_err: i64 = 1048576;
    var aborted = false;
    var timed_out = false;
    while true {
        if stdout_out.len < max_out { let _ = proc_read_out(h, stdout_out, 65536); }
        if stderr_out.len < max_err { let _ = proc_read_err(h, stderr_out, 32768); }
        let st = proc_poll(h, 40);
        if st < 0 || (st & 4) != 0 { break; }
        if is_cancelled() { aborted = true; break; }
        if timeout_ms > 0 && (kboot_ddd::now_ms() - start) >= timeout_ms {
            stderr_out.append("\ncommand timed out\n");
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

fn discover_k3s_bin(base_dir: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var env_b: u8[>..] = [];
    if env("K3S_BIN", env_b) && env_b.len > 0 && file_exists(env_b[..]) {
        out.append(env_b[..]);
        return true;
    }
    // Prefer bundled `k3s` installed right beside the `kact` binary
    var exe_dir: u8[>..] = [];
    if resource_dir(exe_dir) && exe_dir.len > 0 {
        let bundled = str(exe_dir[..], "k3s");
        if file_exists(bundled[..]) { out.append(bundled[..]); return true; }
    }
    if base_dir.len > 0 {
        let p0 = kcl_loader::path_join_rel(base_dir, "../k3s/build/k3s");
        if file_exists(p0[..]) { out.append(p0[..]); return true; }
        let p1 = kcl_loader::path_join_rel(base_dir, "k3s");
        if file_exists(p1[..]) { out.append(p1[..]); return true; }
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let ph = str(home[..], "/.local/bin/k3s");
        if file_exists(ph[..]) { out.append(ph[..]); return true; }
    }
    let cands: const u8[:][4] = [
        "/opt/homebrew/bin/k3s",
        "/usr/local/bin/k3s",
        "/usr/bin/k3s",
        "/bin/k3s",
    ];
    for i in 4 {
        if file_exists(cands[i]) { out.append(cands[i]); return true; }
    }
    return false;
}

fn discover_live_kubeconfig(base_dir: const u8[:], hint: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if hint.len > 0 && file_exists(hint) {
        out.append(hint);
        return true;
    }
    if base_dir.len > 0 {
        let ck = kcl_loader::path_join_rel(base_dir, ".k3s/kubeconfig.yaml");
        if file_exists(ck[..]) { out.append(ck[..]); return true; }
        let c0 = kcl_loader::path_join_rel(base_dir, ".k3s-dev/kubeconfig.yaml");
        if file_exists(c0[..]) { out.append(c0[..]); return true; }
        let c1 = kcl_loader::path_join_rel(base_dir, "k3s-data/kubeconfig.yaml");
        if file_exists(c1[..]) { out.append(c1[..]); return true; }
        let c2 = kcl_loader::path_join_rel(base_dir, "kubeconfig.yaml");
        if file_exists(c2[..]) { out.append(c2[..]); return true; }
        let c3 = kcl_loader::path_join_rel(base_dir, "../k3s/k3s-data/kubeconfig.yaml");
        if file_exists(c3[..]) { out.append(c3[..]); return true; }
    }
    var env_kc: u8[>..] = [];
    if env("KUBECONFIG", env_kc) && env_kc.len > 0 {
        let col = find(env_kc[..], ":");
        let first = if col >= 0 { env_kc[..col] } else { env_kc[..] };
        if file_exists(first) { out.append(first); return true; }
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let c4 = str(home[..], "/.kube/config");
        if file_exists(c4[..]) { out.append(c4[..]); return true; }
    }
    return false;
}

fn discover_data_dir(base_dir: const u8[:], kubeconfig: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if kubeconfig.len > 0 {
        let d = kcl_loader::path_dirname(kubeconfig);
        let db = str(d, "/state.db");
        if file_exists(db[..]) { out.append(d); return true; }
        let sub_d = str(d, "/data");
        let sub_db = str(sub_d[..], "/state.db");
        if file_exists(sub_db[..]) { out.append(sub_d[..]); return true; }
    }
    if base_dir.len > 0 {
        let dk = kcl_loader::path_join_rel(base_dir, ".k3s/data");
        let dbk = str(dk[..], "/state.db");
        if file_exists(dbk[..]) { out.append(dk[..]); return true; }
        let d0 = kcl_loader::path_join_rel(base_dir, ".k3s-dev");
        let db0 = str(d0[..], "/state.db");
        if file_exists(db0[..]) { out.append(d0[..]); return true; }
        let d1 = kcl_loader::path_join_rel(base_dir, "k3s-data");
        let db1 = str(d1[..], "/state.db");
        if file_exists(db1[..]) { out.append(d1[..]); return true; }
        let d2 = kcl_loader::path_join_rel(base_dir, "../k3s/k3s-data");
        let db2 = str(d2[..], "/state.db");
        if file_exists(db2[..]) { out.append(d2[..]); return true; }
    }
    return false;
}

fn resolve_live_target(cfg: const K3sTarget&, eff: K3sTarget&) {
    eff.base_dir = cfg.base_dir;
    if cfg.kubectl_bin.len > 0 && file_exists(cfg.kubectl_bin[..]) {
        eff.kubectl_bin = cfg.kubectl_bin;
    } else {
        var kb: u8[>..] = [];
        if k8s_adapter::discover_kubectl(kb) { eff.kubectl_bin = kboot_ddd::clip(kb[..], 255); }
    }
    var kc: u8[>..] = [];
    if discover_live_kubeconfig(cfg.base_dir[..], cfg.kubeconfig[..], kc) {
        eff.kubeconfig = kboot_ddd::clip(kc[..], 255);
    } else {
        eff.kubeconfig = cfg.kubeconfig;
    }
    if cfg.k3s_bin.len > 0 && file_exists(cfg.k3s_bin[..]) {
        eff.k3s_bin = cfg.k3s_bin;
    } else {
        var k3: u8[>..] = [];
        if discover_k3s_bin(cfg.base_dir[..], k3) { eff.k3s_bin = kboot_ddd::clip(k3[..], 255); }
    }
    if cfg.data_dir.len > 0 {
        let chk = str(cfg.data_dir[..], "/state.db");
        if file_exists(chk[..]) {
            eff.data_dir = cfg.data_dir;
            return;
        }
    }
    var dd: u8[>..] = [];
    if discover_data_dir(cfg.base_dir[..], eff.kubeconfig[..], dd) {
        eff.data_dir = kboot_ddd::clip(dd[..], 255);
    }
}

fn kubectl_raw_get(t: const K3sTarget&, api_path: const u8[:],
                   out: u8[>..]&, err_out: u8[>..]&, timeout_ms: i32) -> bool {
    out.clear();
    err_out.clear();
    if t.kubectl_bin.len == 0 {
        err_out.append("kubectl not found");
        return false;
    }
    var args: u8[>..] = [];
    push_arg(args, "get");
    push_arg(args, "--raw");
    push_arg(args, api_path);
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", out, err_out, timeout_ms);
    return rc == 0;
}

fn build_resource_api_path(kind: const u8[:], ns: const u8[:], path_out: u8[>..]&) -> bool {
    path_out.clear();
    if ns.len > 0 && !is_safe_k8s_name(ns) { return false; }
    let eff_ns = if ns.len > 0 { ns } else { "default" };

    if kind == "nodes" { path_out.append("/api/v1/nodes"); return true; }
    if kind == "namespaces" { path_out.append("/api/v1/namespaces"); return true; }
    if kind == "pvs" { path_out.append("/api/v1/persistentvolumes"); return true; }
    if kind == "storageclasses" { path_out.append("/apis/storage.k8s.io/v1/storageclasses"); return true; }
    if kind == "crds" { path_out.append("/apis/apiextensions.k8s.io/v1/customresourcedefinitions"); return true; }

    if kind == "pods" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/pods"); } else { path_out.append("/api/v1/pods"); }
        return true;
    }
    if kind == "deployments" {
        if ns.len > 0 { format(path_out, "/apis/apps/v1/namespaces/", ns, "/deployments"); } else { path_out.append("/apis/apps/v1/deployments"); }
        return true;
    }
    if kind == "daemonsets" {
        if ns.len > 0 { format(path_out, "/apis/apps/v1/namespaces/", ns, "/daemonsets"); } else { path_out.append("/apis/apps/v1/daemonsets"); }
        return true;
    }
    if kind == "replicasets" {
        if ns.len > 0 { format(path_out, "/apis/apps/v1/namespaces/", ns, "/replicasets"); } else { path_out.append("/apis/apps/v1/replicasets"); }
        return true;
    }
    if kind == "jobs" {
        if ns.len > 0 { format(path_out, "/apis/batch/v1/namespaces/", ns, "/jobs"); } else { path_out.append("/apis/batch/v1/jobs"); }
        return true;
    }
    if kind == "cronjobs" {
        if ns.len > 0 { format(path_out, "/apis/batch/v1/namespaces/", ns, "/cronjobs"); } else { path_out.append("/apis/batch/v1/cronjobs"); }
        return true;
    }
    if kind == "services" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/services"); } else { path_out.append("/api/v1/services"); }
        return true;
    }
    if kind == "endpoints" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/endpoints"); } else { path_out.append("/api/v1/endpoints"); }
        return true;
    }
    if kind == "ingresses" {
        if ns.len > 0 { format(path_out, "/apis/networking.k8s.io/v1/namespaces/", ns, "/ingresses"); } else { path_out.append("/apis/networking.k8s.io/v1/ingresses"); }
        return true;
    }
    if kind == "networkpolicies" {
        if ns.len > 0 { format(path_out, "/apis/networking.k8s.io/v1/namespaces/", ns, "/networkpolicies"); } else { path_out.append("/apis/networking.k8s.io/v1/networkpolicies"); }
        return true;
    }
    if kind == "configmaps" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/configmaps"); } else { path_out.append("/api/v1/configmaps"); }
        return true;
    }
    if kind == "secrets" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/secrets"); } else { path_out.append("/api/v1/secrets"); }
        return true;
    }
    if kind == "pvcs" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/persistentvolumeclaims"); } else { path_out.append("/api/v1/persistentvolumeclaims"); }
        return true;
    }
    if kind == "serviceaccounts" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/serviceaccounts"); } else { path_out.append("/api/v1/serviceaccounts"); }
        return true;
    }
    if kind == "events" {
        if ns.len > 0 { format(path_out, "/api/v1/namespaces/", ns, "/events"); } else { path_out.append("/api/v1/events"); }
        return true;
    }
    return false;
}

fn is_deletable_kind(kind: const u8[:]) -> bool {
    return kind == "pod" || kind == "deployment" || kind == "daemonset" ||
           kind == "replicaset" || kind == "job" || kind == "cronjob" ||
           kind == "service" || kind == "ingress" || kind == "networkpolicy" ||
           kind == "configmap" || kind == "secret" || kind == "pvc" ||
           kind == "pv" || kind == "storageclass" || kind == "crd" ||
           kind == "serviceaccount" || kind == "namespace" || kind == "node";
}

fn is_cluster_scoped_kind(kind: const u8[:]) -> bool {
    return kind == "namespace" || kind == "node" || kind == "pv" ||
           kind == "storageclass" || kind == "crd";
}

fn read_kubeconfig_context(kc_path: const u8[:], ctx_out: u8[>..]&) {
    ctx_out.clear();
    if kc_path.len == 0 || !file_exists(kc_path) { return; }
    var buf: u8[>..] = [];
    if !read_file(kc_path, buf) { return; }
    var pos: i64 = 0;
    while pos < buf.len {
        var end = pos;
        while end < buf.len && buf[end] != '\n' { end += 1; }
        let ln = trim(buf[pos..end]);
        if starts_with(ln, "current-context:") {
            let v = trim(ln[16..]);
            if v.len >= 2 && ((v[0] == '"' && v[v.len - 1] == '"') || (v[0] == '\'' && v[v.len - 1] == '\'')) {
                ctx_out.append(v[1..v.len - 1]);
            } else {
                ctx_out.append(v);
            }
            return;
        }
        pos = end + 1;
    }
}

fn query_overview_json(cfg: const K3sTarget&, out: u8[>..]&) {
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);

    var ctx: u8[>..] = [];
    read_kubeconfig_context(t.kubeconfig[..], ctx);

    // 2 fast kubectl calls total (~65ms) instead of 10 serial spawns (~370ms):
    //   1) /version (doubles as connectivity/healthz probe)
    //   2) single batched `kubectl get nodes,namespaces,pods,deployments,services,events -A -o json`
    var ver_out: u8[>..] = []; var ver_err: u8[>..] = [];
    let connected = kubectl_raw_get(t, "/version", ver_out, ver_err, 3000);

    var bnd_out: u8[>..] = []; var bnd_err: u8[>..] = [];
    var bnd_rc: i32 = 0;
    if connected {
        var args: u8[>..] = [];
        push_arg(args, "get");
        push_arg(args, "nodes,namespaces,pods,deployments,services,events");
        push_arg(args, "-A");
        push_arg(args, "-o");
        push_arg(args, "json");
        bnd_rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", bnd_out, bnd_err, 4500);
    }

    out.clear();
    out.append("{\"connected\":");
    out.append(if connected { "true" } else { "false" });
    out.append(",\"hasKubectl\":"); out.append(if t.kubectl_bin.len > 0 { "true" } else { "false" });
    out.append(",\"hasK3sBin\":"); out.append(if t.k3s_bin.len > 0 { "true" } else { "false" });
    out.append(",\"context\":"); jesc(out, ctx[..]);
    out.append(",\"kubeconfig\":"); jesc(out, t.kubeconfig[..]);
    out.append(",\"dataDir\":"); jesc(out, t.data_dir[..]);
    out.append(",\"healthz\":"); jesc(out, if connected { "ok" } else { "" });
    out.append(",\"error\":"); jesc(out, if !connected { trim(ver_err[..]) } else if bnd_rc != 0 { trim(bnd_err[..]) } else { "" });
    out.append(",\"version\":");
    if connected && looks_like_json_obj_or_arr(ver_out[..]) { out.append(trim(ver_out[..])); } else { out.append("null"); }
    out.append(",\"bundle\":");
    if connected && looks_like_json_obj_or_arr(bnd_out[..]) { out.append(trim(bnd_out[..])); } else { out.append("null"); }
    out.push('}');
}

fn query_resources_json(cfg: const K3sTarget&, kind: const u8[:], ns: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var path: u8[>..] = [];
    if !build_resource_api_path(kind, ns, path) {
        out.append("{\"ok\":false,\"error\":\"unsupported resource kind or invalid namespace\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    var ok = kubectl_raw_get(t, path[..], sout, serr, 5000);
    // Fallback for k3s control planes that only register namespaced routes for replicasets/jobs/cronjobs
    if !ok && ns.len == 0 && (kind == "replicasets" || kind == "jobs" || kind == "cronjobs") && (find(serr[..], "404") >= 0 || find(serr[..], "NotFound") >= 0) {
        var fb_path: u8[>..] = [];
        if build_resource_api_path(kind, "default", fb_path) {
            var fb_out: u8[>..] = []; var fb_err: u8[>..] = [];
            if kubectl_raw_get(t, fb_path[..], fb_out, fb_err, 4000) {
                ok = true;
                sout.clear(); sout.append(fb_out[..]);
                serr.clear();
            }
        }
    }
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    out.append(",\"kind\":"); jesc(out, kind);
    out.append(",\"ns\":"); jesc(out, ns);
    out.append(",\"path\":"); jesc(out, path[..]);
    out.append(",\"data\":");
    if ok && looks_like_json_obj_or_arr(sout[..]) { out.append(trim(sout[..])); } else { out.append("null"); }
    out.append(",\"error\":"); jesc(out, trim(serr[..]));
    out.push('}');
    return 200;
}

fn query_object_events_json(cfg: const K3sTarget&, ns: const u8[:], name: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    if name.len == 0 || !is_safe_k8s_name(name) || (ns.len > 0 && !is_safe_k8s_name(ns)) {
        out.append("{\"ok\":false,\"error\":\"invalid namespace or object name\"}");
        return 400;
    }
    var path: u8[>..] = [];
    if ns.len > 0 {
        format(path, "/api/v1/namespaces/", ns, "/events?fieldSelector=involvedObject.name=", name);
    } else {
        format(path, "/api/v1/events?fieldSelector=involvedObject.name=", name);
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let ok = kubectl_raw_get(t, path[..], sout, serr, 4000);
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    out.append(",\"data\":");
    if ok && looks_like_json_obj_or_arr(sout[..]) { out.append(trim(sout[..])); } else { out.append("null"); }
    out.append(",\"error\":"); jesc(out, trim(serr[..]));
    out.push('}');
    return 200;
}

fn query_pod_logs_json(cfg: const K3sTarget&, ns: const u8[:], name: const u8[:], tail: i64, container: const u8[:], previous: bool, timestamps: bool, out: u8[>..]&) -> i32 {
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    if !is_safe_k8s_name(eff_ns) || !is_safe_k8s_name(name) || (container.len > 0 && !is_safe_k8s_name(container)) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid namespace, pod, or container name\"}");
        return 400;
    }
    let lim = if tail <= 0 { 200 } else if tail > 2000 { 2000 } else { tail };
    var path: u8[>..] = [];
    format(path, "/api/v1/namespaces/", eff_ns, "/pods/", name, "/log?tailLines=", lim);
    if container.len > 0 { format(path, "&container=", container); }
    if previous { path.append("&previous=true"); }
    if timestamps { path.append("&timestamps=true"); }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let ok = kubectl_raw_get(t, path[..], sout, serr, 6000);
    out.clear();
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    out.append(",\"ns\":"); jesc(out, eff_ns);
    out.append(",\"name\":"); jesc(out, name);
    out.append(",\"container\":"); jesc(out, container);
    out.append(",\"logs\":"); jesc(out, sout[..]);
    out.append(",\"error\":"); jesc(out, trim(serr[..]));
    out.push('}');
    return 200;
}

fn format_cmd_result(ok: bool, rc: i32, sout: const u8[:], serr: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    format(out, ",\"exitCode\":", rc);
    out.append(",\"stdout\":"); jesc(out, sout);
    out.append(",\"stderr\":"); jesc(out, serr);
    out.push('}');
}

fn query_op_json(cfg: const K3sTarget&, op: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);

    if op == "kubeconfig" {
        if t.kubeconfig.len == 0 || !file_exists(t.kubeconfig[..]) {
            format_cmd_result(false, 1, "", "kubeconfig file not found", out);
            return 200;
        }
        var content: u8[>..] = [];
        let ok = read_file(t.kubeconfig[..], content);
        format_cmd_result(ok, if ok { 0 } else { 1 }, content[..], if ok { "" } else { "failed reading kubeconfig" }, out);
        return 200;
    }

    if op == "metrics" {
        var sout: u8[>..] = []; var serr: u8[>..] = [];
        let ok = kubectl_raw_get(t, "/metrics", sout, serr, 4000);
        format_cmd_result(ok, if ok { 0 } else { 1 }, sout[..], serr[..], out);
        return 200;
    }

    if op == "ddd" {
        var sout: u8[>..] = []; var serr: u8[>..] = [];
        let ok = kubectl_raw_get(t, "/k3s/ddd", sout, serr, 4000);
        format_cmd_result(ok, if ok { 0 } else { 1 }, sout[..], serr[..], out);
        return 200;
    }

    if t.k3s_bin.len == 0 {
        format_cmd_result(false, 1, "", "k3s binary not found (set K3S_BIN or install k3s in PATH)", out);
        return 200;
    }

    var args: u8[>..] = [];
    if op == "doctor" {
        push_arg(args, "doctor");
    } else if op == "check-config" {
        push_arg(args, "check-config");
    } else if op == "tokens" {
        push_arg(args, "token"); push_arg(args, "list");
    } else if op == "certs" {
        push_arg(args, "certificate"); push_arg(args, "status");
    } else if op == "secrets-encrypt" {
        push_arg(args, "secrets-encrypt"); push_arg(args, "status");
    } else if op == "snapshots" {
        push_arg(args, "etcd-snapshot"); push_arg(args, "ls");
    } else {
        out.append("{\"ok\":false,\"error\":\"unsupported op\"}");
        return 400;
    }

    if t.data_dir.len > 0 {
        push_arg(args, "--data-dir");
        push_arg(args, t.data_dir[..]);
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = run_bin(t.k3s_bin[..], args[..], "", sout, serr, 8000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn apply_yaml_json(cfg: const K3sTarget&, yaml_text: const u8[:], dry_run: bool, out: u8[>..]&) -> i32 {
    if yaml_text.len == 0 || yaml_text.len > 524288 {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"yaml payload empty or too large\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var args: u8[>..] = [];
    push_arg(args, "apply");
    push_arg(args, "--validate=false");
    if dry_run { push_arg(args, "--dry-run=client"); }
    push_arg(args, "-f");
    push_arg(args, "-");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], yaml_text, sout, serr, 15000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn delete_resource_json(cfg: const K3sTarget&, kind: const u8[:], ns: const u8[:], name: const u8[:], out: u8[>..]&) -> i32 {
    if !is_deletable_kind(kind) || !is_safe_k8s_name(name) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid resource kind or name\"}");
        return 400;
    }
    let cluster_scoped = is_cluster_scoped_kind(kind);
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    if !cluster_scoped && !is_safe_k8s_name(eff_ns) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid namespace\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var args: u8[>..] = [];
    push_arg(args, "delete");
    push_arg(args, kind);
    push_arg(args, name);
    if !cluster_scoped {
        push_arg(args, "-n");
        push_arg(args, eff_ns);
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 15000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn scale_deployment_json(cfg: const K3sTarget&, ns: const u8[:], name: const u8[:], replicas: i64, out: u8[>..]&) -> i32 {
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    if !is_safe_k8s_name(eff_ns) || !is_safe_k8s_name(name) || replicas < 0 || replicas > 50 {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid deployment scale parameters (0..50)\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var patch_json: u8[>..] = [];
    format(patch_json, "{\"spec\":{\"replicas\":", replicas, "}}");
    var args: u8[>..] = [];
    push_arg(args, "patch");
    push_arg(args, "deployment");
    push_arg(args, name);
    push_arg(args, "-n");
    push_arg(args, eff_ns);
    push_arg(args, "--type=merge");
    push_arg(args, "-p");
    push_arg(args, patch_json[..]);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 10000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn restart_deployment_json(cfg: const K3sTarget&, ns: const u8[:], name: const u8[:], kind: const u8[:], out: u8[>..]&) -> i32 {
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    let eff_kind = if kind == "daemonset" { "daemonset" } else { "deployment" };
    if !is_safe_k8s_name(eff_ns) || !is_safe_k8s_name(name) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid workload restart parameters\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var target: u8[>..] = []; format(target, eff_kind, "/", name);
    var args: u8[>..] = [];
    push_arg(args, "rollout");
    push_arg(args, "restart");
    push_arg(args, target[..]);
    push_arg(args, "-n");
    push_arg(args, eff_ns);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    var rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 10000);
    // Pure-K K3s validates spec.replicas on Deployment merge-patch; preserve replicas and stamp restartedAt.
    if rc != 0 && eff_kind == "deployment" && find(serr[..], "replicas must be") >= 0 {
        var gargs: u8[>..] = [];
        push_arg(gargs, "get");
        push_arg(gargs, "deployment");
        push_arg(gargs, name);
        push_arg(gargs, "-n");
        push_arg(gargs, eff_ns);
        push_arg(gargs, "-o");
        push_arg(gargs, "jsonpath={.spec.replicas}");
        var gsout: u8[>..] = []; var gserr: u8[>..] = [];
        let grc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], gargs[..], "", gsout, gserr, 6000);
        var cur_rep: i64 = 1;
        if grc == 0 {
            let trimmed = trim(gsout[..]);
            if trimmed.len > 0 {
                var parsed: i64 = 0; var ok_num = true;
                for i in trimmed.len {
                    let c = trimmed[i];
                    if c >= '0' && c <= '9' { parsed = parsed * 10 + (c - '0'); }
                    else { ok_num = false; break; }
                }
                if ok_num && parsed >= 0 && parsed <= 1024 { cur_rep = parsed; }
            }
        }
        var pjson: u8[>..] = [];
        let ts = kboot_ddd::now_ms();
        format(pjson, "{\"metadata\":{\"annotations\":{\"kubectl.kubernetes.io/restartedAt\":\"", ts, "\"}},\"spec\":{\"replicas\":", cur_rep, ",\"template\":{\"metadata\":{\"annotations\":{\"kubectl.kubernetes.io/restartedAt\":\"", ts, "\"}}}}}");
        var pargs: u8[>..] = [];
        push_arg(pargs, "patch");
        push_arg(pargs, "deployment");
        push_arg(pargs, name);
        push_arg(pargs, "-n");
        push_arg(pargs, eff_ns);
        push_arg(pargs, "--type=merge");
        push_arg(pargs, "-p");
        push_arg(pargs, pjson[..]);
        sout.clear(); serr.clear();
        rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], pargs[..], "", sout, serr, 10000);
    }
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn node_action_json(cfg: const K3sTarget&, name: const u8[:], action: const u8[:], out: u8[>..]&) -> i32 {
    if !is_safe_k8s_name(name) || (action != "cordon" && action != "uncordon" && action != "delete") {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid node name or action\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var args: u8[>..] = [];
    if action == "delete" {
        push_arg(args, "delete");
        push_arg(args, "node");
        push_arg(args, name);
    } else {
        push_arg(args, action);
        push_arg(args, name);
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 10000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn create_namespace_json(cfg: const K3sTarget&, name: const u8[:], out: u8[>..]&) -> i32 {
    if !is_safe_k8s_name(name) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid namespace name\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var args: u8[>..] = [];
    push_arg(args, "create");
    push_arg(args, "namespace");
    push_arg(args, name);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 10000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn exec_pod_json(cfg: const K3sTarget&, ns: const u8[:], name: const u8[:], container: const u8[:], cmd: const u8[:], out: u8[>..]&) -> i32 {
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    if !is_safe_k8s_name(eff_ns) || !is_safe_k8s_name(name) || (container.len > 0 && !is_safe_k8s_name(container)) || cmd.len == 0 || cmd.len > 2048 {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid exec parameters\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var args: u8[>..] = [];
    push_arg(args, "exec");
    push_arg(args, "-n");
    push_arg(args, eff_ns);
    push_arg(args, name);
    if container.len > 0 {
        push_arg(args, "-c");
        push_arg(args, container);
    }
    push_arg(args, "--");
    push_arg(args, "/bin/sh");
    push_arg(args, "-c");
    push_arg(args, cmd);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 15000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn mint_sa_token_json(cfg: const K3sTarget&, ns: const u8[:], name: const u8[:], out: u8[>..]&) -> i32 {
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    if !is_safe_k8s_name(eff_ns) || !is_safe_k8s_name(name) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid serviceaccount parameters\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var args: u8[>..] = [];
    push_arg(args, "create");
    push_arg(args, "token");
    push_arg(args, name);
    push_arg(args, "-n");
    push_arg(args, eff_ns);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], "", sout, serr, 8000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}

fn is_safe_rbac_resource(r: const u8[:]) -> bool {
    if r == "*" { return true; }
    let sl = find(r, "/");
    if sl < 0 { return is_safe_k8s_name(r); }
    if sl == 0 || sl + 1 >= r.len { return false; }
    return is_safe_k8s_name(r[0..sl]) && is_safe_k8s_name(r[(sl + 1)..r.len]);
}

fn can_i_json(cfg: const K3sTarget&, verb: const u8[:], resource: const u8[:], ns: const u8[:], out: u8[>..]&) -> i32 {
    let ok_v = verb == "get" || verb == "list" || verb == "watch" || verb == "create" ||
               verb == "update" || verb == "patch" || verb == "delete" || verb == "*";
    if !ok_v || !is_safe_rbac_resource(resource) || (ns.len > 0 && !is_safe_k8s_name(ns)) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid RBAC verb, resource, or namespace\"}");
        return 400;
    }
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    var req_json: u8[>..] = [];
    req_json.append("{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SelfSubjectAccessReview\",\"spec\":{\"resourceAttributes\":{\"namespace\":");
    jesc(req_json, if ns.len > 0 { ns } else { "default" });
    req_json.append(",\"verb\":"); jesc(req_json, verb);
    req_json.append(",\"resource\":"); jesc(req_json, resource);
    req_json.append("}}}");
    var args: u8[>..] = [];
    push_arg(args, "create");
    push_arg(args, "-f");
    push_arg(args, "-");
    push_arg(args, "-o");
    push_arg(args, "json");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], args[..], req_json[..], sout, serr, 8000);
    if rc == 0 {
        let allowed = find(sout[..], "\"allowed\": true") >= 0 || find(sout[..], "\"allowed\":true") >= 0;
        format_cmd_result(true, if allowed { 0 } else { 1 }, if allowed { "yes" } else { "no" }, "", out);
        return 200;
    }
    format_cmd_result(false, rc, trim(sout[..]), trim(serr[..]), out);
    return 200;
}

fn mutate_op_json(cfg: const K3sTarget&, op: const u8[:], arg1: const u8[:], arg2: const u8[:], arg3: const u8[:], out: u8[>..]&) -> i32 {
    var t = K3sTarget { .. };
    resolve_live_target(cfg, t);
    if t.k3s_bin.len == 0 {
        format_cmd_result(false, 1, "", "k3s binary not found (set K3S_BIN or install k3s in PATH)", out);
        return 200;
    }
    var args: u8[>..] = [];
    if op == "token-create" {
        push_arg(args, "token"); push_arg(args, "create");
        if arg1.len > 0 {
            if !is_safe_flag_val(arg1, 64) { out.clear(); out.append("{\"ok\":false,\"error\":\"invalid token role\"}"); return 400; }
            push_arg(args, "--role"); push_arg(args, arg1);
        }
        if arg2.len > 0 {
            if !is_safe_flag_val(arg2, 32) { out.clear(); out.append("{\"ok\":false,\"error\":\"invalid token ttl\"}"); return 400; }
            push_arg(args, "--ttl"); push_arg(args, arg2);
        }
        if arg3.len > 0 {
            if !is_safe_flag_val(arg3, 128) { out.clear(); out.append("{\"ok\":false,\"error\":\"invalid token description\"}"); return 400; }
            push_arg(args, "--description"); push_arg(args, arg3);
        }
    } else if op == "token-delete" {
        if !is_safe_flag_val(arg1, 128) {
            out.clear(); out.append("{\"ok\":false,\"error\":\"invalid token id\"}"); return 400;
        }
        push_arg(args, "token"); push_arg(args, "delete"); push_arg(args, arg1);
    } else if op == "token-rotate" {
        if !is_safe_flag_val(arg1, 128) {
            out.clear(); out.append("{\"ok\":false,\"error\":\"new token required\"}"); return 400;
        }
        push_arg(args, "token"); push_arg(args, "rotate"); push_arg(args, "--new-token"); push_arg(args, arg1);
    } else if op == "cert-check" {
        push_arg(args, "certificate"); push_arg(args, "check");
    } else if op == "cert-rotate" {
        push_arg(args, "certificate"); push_arg(args, "rotate");
    } else if op == "secrets-enable" {
        push_arg(args, "secrets-encrypt"); push_arg(args, "enable");
    } else if op == "secrets-disable" {
        push_arg(args, "secrets-encrypt"); push_arg(args, "disable");
    } else if op == "secrets-prepare" {
        push_arg(args, "secrets-encrypt"); push_arg(args, "prepare");
    } else if op == "secrets-reencrypt" {
        push_arg(args, "secrets-encrypt"); push_arg(args, "reencrypt");
    } else if op == "secrets-rotate-keys" {
        push_arg(args, "secrets-encrypt"); push_arg(args, "rotate-keys");
    } else if op == "snapshot-save" {
        push_arg(args, "etcd-snapshot"); push_arg(args, "save");
        if arg1.len > 0 {
            if !is_safe_k8s_name(arg1) { out.clear(); out.append("{\"ok\":false,\"error\":\"invalid snapshot name\"}"); return 400; }
            push_arg(args, "--name"); push_arg(args, arg1);
        }
    } else if op == "snapshot-prune" {
        push_arg(args, "etcd-snapshot"); push_arg(args, "prune");
        if arg1.len > 0 {
            let rv, okr = parse_int(arg1);
            if !okr || rv < 1 || rv > 1000 { out.clear(); out.append("{\"ok\":false,\"error\":\"snapshot retention must be 1..1000\"}"); return 400; }
            push_arg(args, "--snapshot-retention"); push_arg(args, arg1);
        }
    } else if op == "snapshot-delete" {
        if !is_safe_k8s_name(arg1) {
            out.clear(); out.append("{\"ok\":false,\"error\":\"invalid snapshot name\"}"); return 400;
        }
        push_arg(args, "etcd-snapshot"); push_arg(args, "delete"); push_arg(args, "--name"); push_arg(args, arg1);
    } else {
        out.clear(); out.append("{\"ok\":false,\"error\":\"unsupported k3s op\"}"); return 400;
    }

    if t.data_dir.len > 0 {
        push_arg(args, "--data-dir");
        push_arg(args, t.data_dir[..]);
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = run_bin(t.k3s_bin[..], args[..], "", sout, serr, 15000);
    format_cmd_result(rc == 0, rc, sout[..], serr[..], out);
    return 200;
}
