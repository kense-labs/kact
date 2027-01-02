// Interfaces Layer: Local Control Plane HTTP API (:10350) powered by Pure-K HTTP + SQLite WAL
// Runs in a dedicated background OS thread sharing the ACID WAL state store with dev_engine_service.
// Exposes:
//   - GET  /                         (Embedded single-file Web Dashboard)
//   - GET  /healthz                  (Liveness check)
//   - GET  /api/v1alpha1/view        (Session + UIResources + incremental Logs snapshot)
//   - GET  /api/v1alpha1/uisessions  (Tilt v1alpha1-style UISessionList)
//   - GET  /api/v1alpha1/uiresources (Tilt v1alpha1-style UIResourceList)
//   - GET  /api/control/logs         (JSON or SSE log query)
//   - POST /api/control/trigger | enable | disable | args | down

namespace control_api;

import std;
import os;
import net;
import json;
import kboot_ddd;
import kboot_orm;
import src.domain.workspace_ctx;
import src.domain.session_ctx;
import src.domain.resource_budget_ctx;
import src.infrastructure.state_store;
import src.infrastructure.build_store;
import src.infrastructure.host_metrics;
import src.infrastructure.vm_runtime;
import src.infrastructure.vm_iac;
import src.infrastructure.env_manager;
import src.infrastructure.github_release;
import src.infrastructure.build_workspace;
import src.infrastructure.build_config;
import src.infrastructure.executor;
import src.infrastructure.k3s_admin;
import src.infrastructure.ci_scheduler;
import src.infrastructure.ssh_runners;
import src.infrastructure.mobile_studio_bridge;
import src.application.build_orchestrator;
import .diff_api;

const UI_MODE_DEV: i32 = 0;
const UI_MODE_CONSOLE: i32 = 1;
const UI_MODE_DIFF: i32 = 2;

struct ControlServerCfg {
    host: u8[..63] = "127.0.0.1",
    port: i32 = 10350,
    db_path: u8[..255] = "",
    cancel_slot: i64 = -1,
    default_ui_mode: i32 = 0,
    k3s_target: k3s_admin::K3sTarget = k3s_admin::K3sTarget { .. },
}

struct RunningControlApi {
    host: u8[..63] = "127.0.0.1",
    port: i32 = 10350,
    listen_fd: i64 = -1,
    cancel_slot: i64 = -1,
    thread_id: i64 = -1,
    active: bool = false,
}

fn json_esc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn format_resource_json(r: const session_ctx::ResourceState&, out: u8[>..]&) {
    out.append("{\"name\":"); json_esc(out, r.name[..]);
    out.append(",\"kind\":"); json_esc(out, if r.kind == workspace_ctx::RES_K8S { "k8s" } else { "local" });
    format(out, ",\"version\":", r.version);
    out.append(",\"updateStatus\":"); json_esc(out, session_ctx::update_status_str(r.update_status));
    out.append(",\"runtimeStatus\":"); json_esc(out, session_ctx::runtime_status_str(r.runtime_status));
    format(out, ",\"disabled\":", if r.disabled { "true" } else { "false" });
    format(out, ",\"hasInitialized\":", if r.has_initialized { "true" } else { "false" });
    format(out, ",\"pendingGen\":", r.pending_gen, ",\"completedGen\":", r.completed_gen);
    format(out, ",\"buildCount\":", r.build_count, ",\"liveUpdateCount\":", r.live_update_count);
    out.append(",\"lastBuildMode\":"); json_esc(out, r.last_build_mode[..]);
    out.append(",\"imageTag\":"); json_esc(out, r.last_image_tag[..]);
    out.append(",\"containerId\":"); json_esc(out, r.last_container_id[..]);
    out.append(",\"podName\":"); json_esc(out, r.last_pod_name[..]);
    out.append(",\"podIP\":"); json_esc(out, r.last_pod_ip[..]);
    out.append(",\"lastError\":"); json_esc(out, r.last_error[..]);
    out.append(",\"holdReason\":"); json_esc(out, r.hold_reason[..]);
    format(out, ",\"lastFinishMs\":", r.last_finish_ms, ",\"lastDurationMs\":", r.last_duration_ms);
    out.append(",\"spec\":");
    if r.spec_json.len >= 2 && r.spec_json[0] == '{' && r.spec_json[r.spec_json.len - 1] == '}' { out.append(r.spec_json[..]); } else { out.append("null"); }
    out.push('}');
}

fn format_session_json(s: const session_ctx::SessionState&, out: u8[>..]&) {
    out.append("{\"workspace\":"); json_esc(out, s.workspace_name[..]);
    out.append(",\"mode\":"); json_esc(out, s.mode[..]);
    out.append(",\"kclPath\":"); json_esc(out, s.kcl_path[..]);
    out.append(",\"kclError\":"); json_esc(out, s.kcl_error[..]);
    format(out, ",\"startedAtMs\":", s.started_at_ms, ",\"globalGen\":", s.global_gen);
    format(out, ",\"shuttingDown\":", if s.shutting_down { "true" } else { "false" });
    out.append(",\"argDefs\":");
    if s.arg_defs_json.len >= 2 && s.arg_defs_json[0] == '[' && s.arg_defs_json[s.arg_defs_json.len - 1] == ']' { out.append(s.arg_defs_json[..]); } else { out.append("[]"); }
    out.push('}');
}

fn format_logs_json(logs: const state_store::LogEntry[:], out: u8[>..]&) {
    out.push('[');
    for i in logs.len {
        if i > 0 { out.push(','); }
        format(out, "{\"seq\":", logs[i].seq, ",\"tsMs\":", logs[i].ts_ms, ",\"resource\":");
        json_esc(out, logs[i].resource_name[..]);
        out.append(",\"level\":"); json_esc(out, logs[i].level[..]);
        out.append(",\"line\":"); json_esc(out, logs[i].line[..]);
        out.push('}');
    }
    out.push(']');
}

fn hex_nibble(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return (c - '0') as! i32; }
    if c >= 'a' && c <= 'f' { return (c - 'a' + 10) as! i32; }
    if c >= 'A' && c <= 'F' { return (c - 'A' + 10) as! i32; }
    return -1;
}

fn url_decode(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    var i: i64 = 0;
    while i < raw.len {
        if raw[i] == '%' && i + 2 < raw.len {
            let hi = hex_nibble(raw[i + 1]);
            let lo = hex_nibble(raw[i + 2]);
            if hi >= 0 && lo >= 0 {
                out.push(((hi << 4) | lo) as! u8);
                i += 3;
                continue;
            }
        } else if raw[i] == '+' {
            out.push(' ');
            i += 1;
            continue;
        }
        out.push(raw[i]);
        i += 1;
    }
}

fn query_param(qs: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < qs.len {
        var amp = pos;
        while amp < qs.len && qs[amp] != '&' { amp += 1; }
        let part = qs[pos..amp];
        let eq = find(part, "=");
        if eq > 0 && part[..eq] == key {
            url_decode(part[eq + 1..], out);
            return true;
        }
        pos = amp + 1;
    }
    return false;
}

fn eq_ci(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        let ca = if a[i] >= 'A' && a[i] <= 'Z' { a[i] + 32 } else { a[i] };
        let cb = if b[i] >= 'A' && b[i] <= 'Z' { b[i] + 32 } else { b[i] };
        if ca != cb { return false; }
    }
    return true;
}

fn starts_with_ci(s: const u8[:], pfx: const u8[:]) -> bool {
    if s.len < pfx.len { return false; }
    return eq_ci(s[..pfx.len], pfx);
}

fn get_hdr(hdr_block: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < hdr_block.len {
        var end = pos;
        while end < hdr_block.len && hdr_block[end] != '\n' { end += 1; }
        var ln = hdr_block[pos..end];
        if ln.len > 0 && ln[ln.len - 1] == '\r' { ln = ln[..ln.len - 1]; }
        let col = find(ln, ":");
        if col > 0 && eq_ci(trim(ln[..col]), key) {
            out.append(trim(ln[col + 1..]));
            return true;
        }
        pos = end + 1;
    }
    return false;
}

fn is_allowed_host(host_hdr: const u8[:], bound_host: const u8[:]) -> bool {
    if host_hdr.len == 0 { return true; }
    var h = trim(host_hdr);
    if h.len > 0 && h[0] == '[' {
        let rb = find(h, "]");
        if rb > 0 { h = h[..rb + 1]; }
    } else {
        let col = find(h, ":");
        if col > 0 { h = h[..col]; }
    }
    return eq_ci(h, "127.0.0.1") || eq_ci(h, "localhost") || eq_ci(h, "[::1]") || (bound_host.len > 0 && eq_ci(h, bound_host));
}

fn is_allowed_origin(origin_hdr: const u8[:], bound_host: const u8[:], port: i32) -> bool {
    if origin_hdr.len == 0 { return true; }
    var p1: u8[>..] = []; format(p1, "http://127.0.0.1:", port);
    var p2: u8[>..] = []; format(p2, "http://localhost:", port);
    var p3: u8[>..] = []; format(p3, "http://[::1]:", port);
    if eq_ci(origin_hdr, p1[..]) || eq_ci(origin_hdr, p2[..]) || eq_ci(origin_hdr, p3[..]) { return true; }
    if bound_host.len > 0 {
        var p4: u8[>..] = []; format(p4, "http://", bound_host, ":", port);
        if eq_ci(origin_hdr, p4[..]) { return true; }
    }
    return false;
}

// Validate CSRF / DNS-rebinding defenses for mutating POST /api/* requests
fn is_control_post_authorized(hdr_block: const u8[:], bound_host: const u8[:], port: i32) -> bool {
    var host_v: u8[>..] = [];
    if !get_hdr(hdr_block, "Host", host_v) || !is_allowed_host(host_v[..], bound_host) {
        return false;
    }
    var orig_v: u8[>..] = [];
    if get_hdr(hdr_block, "Origin", orig_v) && !is_allowed_origin(orig_v[..], bound_host, port) {
        return false;
    }
    var ct_v: u8[>..] = [];
    if !get_hdr(hdr_block, "Content-Type", ct_v) || !starts_with_ci(ct_v[..], "application/json") {
        return false;
    }
    var ctl_v: u8[>..] = [];
    if !get_hdr(hdr_block, "X-Kact-Control", ctl_v) || ctl_v[..] != "1" {
        return false;
    }
    return true;
}

fn send_http(fd: i64, status: i32, ctype: const u8[:], body: const u8[:]) {
    let reason = if status == 200 { "OK" } else if status == 400 { "Bad Request" } else if status == 403 { "Forbidden" } else if status == 404 { "Not Found" } else if status == 413 { "Payload Too Large" } else if status == 503 { "Service Unavailable" } else { "Internal Server Error" };
    var resp: u8[>..] = [];
    format(resp, "HTTP/1.1 ", status, " ", reason, "\r\nContent-Type: ", ctype, "\r\nContent-Length: ", body.len, "\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n");
    resp.append(body);
    var off: i64 = 0;
    while off < resp.len {
        let n = net::write(fd, resp[off..]);
        if n <= 0 { break; }
        off += n;
    }
}

fn serve_dashboard_meta(fd: i64, hdr_block: const u8[:], init_mode: const u8[:]) {
    var body_out: u8[>..] = [];
    format(body_out, "{\"engine\":\"kgpui\",\"web\":false,\"mode\":\"", init_mode,
           "\",\"views\":14,\"endpoints\":{\"healthz\":\"/healthz\",\"readyz\":\"/readyz\",\"mobileStudio\":\"/api/mobile/studio\",\"view\":\"/api/v1alpha1/view\",\"diff\":\"/api/diff/status\",\"mcp\":\"kact mcp\"}}");
    var etag: u8[>..] = [];
    format(etag, "W/\"kact-kgpui-", init_mode, "-", body_out.len, "\"");
    var inm: u8[>..] = [];
    if get_hdr(hdr_block, "If-None-Match", inm) && trim(inm[..]) == etag[..] {
        var resp304: u8[>..] = [];
        format(resp304, "HTTP/1.1 304 Not Modified\r\nETag: ", etag[..], "\r\nCache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        var off0: i64 = 0;
        while off0 < resp304.len {
            let n = net::write(fd, resp304[off0..]);
            if n <= 0 { break; }
            off0 += n;
        }
        return;
    }
    var resp: u8[>..] = [];
    format(resp, "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ", body_out.len, "\r\nETag: ", etag[..], "\r\nCache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n");
    resp.append(body_out[..]);
    var off: i64 = 0;
    while off < resp.len {
        let n = net::write(fd, resp[off..]);
        if n <= 0 { break; }
        off += n;
    }
}

fn handle_request(db: const kboot_orm::Db&, cfg: const ControlServerCfg&, hdr_block: const u8[:],
                  method: const u8[:], full_target: const u8[:], body: const u8[:], fd: i64) {
    let qidx = find(full_target, "?");
    let path = if qidx >= 0 { full_target[..qidx] } else { full_target };
    let qs = if qidx >= 0 { full_target[qidx + 1..] } else { "" };

    // 1. Pure-JSON KGPUI Control Plane Discovery (`/` — zero Web/HTML/JS served)
    if method == "GET" && (path == "/" || path == "/index.html") {
        let mode = if cfg.default_ui_mode == UI_MODE_DIFF {
            "changes"
        } else if cfg.default_ui_mode == UI_MODE_CONSOLE {
            "overview"
        } else {
            "dev"
        };
        serve_dashboard_meta(fd, hdr_block, mode);
        return;
    }

    if method == "GET" && path == "/dev" {
        serve_dashboard_meta(fd, hdr_block, "dev");
        return;
    }

    if method == "GET" && (path == "/build" || path == "/ui") {
        serve_dashboard_meta(fd, hdr_block, "overview");
        return;
    }

    if method == "GET" && path == "/diff" {
        serve_dashboard_meta(fd, hdr_block, "changes");
        return;
    }

    // 2. Healthz & Readyz
    if method == "GET" && path == "/healthz" {
        send_http(fd, 200, "application/json", "{\"status\":\"ok\"}");
        return;
    }
    if method == "GET" && path == "/readyz" {
        let ping_err = kboot_orm::db_exec(db, "SELECT 1;");
        if kboot_ddd::is_err(ping_err) {
            send_http(fd, 503, "application/json", "{\"status\":\"not_ready\",\"db\":\"error\"}");
        } else {
            send_http(fd, 200, "application/json", "{\"status\":\"ready\",\"db\":\"ok\"}");
        }
        return;
    }
    if method == "GET" && path == "/api/mobile/studio" {
        var host_v: u8[>..] = [];
        if !get_hdr(hdr_block, "Host", host_v) || !is_allowed_host(host_v[..], cfg.host[..]) {
            send_http(fd, 403, "application/json", "{\"error\":\"forbidden: invalid Host header\"}");
            return;
        }
        var surl: u8[>..] = [];
        var murl: u8[>..] = [];
        var sport: i32 = 0;
        let ok = mobile_studio_bridge::probe_configured_studio(surl, murl, sport);
        var resp_j: u8[>..] = [];
        if ok {
            resp_j.append("{\"ok\":true,\"ready\":true,\"studioUrl\":");
            json::format_string(resp_j, surl[..]);
            resp_j.append(",\"mcpUrl\":");
            json::format_string(resp_j, murl[..]);
            format(resp_j, ",\"port\":", sport, "}");
        } else {
            resp_j.append("{\"ok\":true,\"ready\":false,\"studioUrl\":\"\",\"mcpUrl\":\"\",\"hint\":\"Run `kact mobile studio --no-open` to start loopback multi-device Studio\"}");
        }
        send_http(fd, 200, "application/json", resp_j[..]);
        return;
    }

    // DNS-rebinding protection for all /api/* routes (blocks cross-domain Host exfiltration of secrets/kubeconfig)
    if starts_with(path, "/api/") {
        var host_v: u8[>..] = [];
        if !get_hdr(hdr_block, "Host", host_v) || !is_allowed_host(host_v[..], cfg.host[..]) {
            send_http(fd, 403, "application/json", "{\"error\":\"forbidden: invalid Host header\"}");
            return;
        }
    }

    // 3. Unified View Snapshot (`session` + `resources` + incremental `logs`)
    if method == "GET" && path == "/api/v1alpha1/view" {
        var after_s: u8[>..] = [];
        var after_seq: i64 = 0;
        if query_param(qs, "after", after_s) {
            let v, ok = parse_int(after_s[..]);
            if ok { after_seq = v; }
        }
        var sess = session_ctx::SessionState { .. };
        let _ = state_store::load_session(db, sess);
        var rs: session_ctx::ResourceState[>..] = [];
        state_store::list_resources(db, rs);
        var logs: state_store::LogEntry[>..] = [];
        state_store::query_logs(db, "", after_seq, 200, logs);

        var out: u8[>..] = [];
        out.append("{\"session\":");
        format_session_json(sess, out);
        out.append(",\"resources\":[");
        for i in rs.len {
            if i > 0 { out.push(','); }
            format_resource_json(rs[i], out);
        }
        out.append("],\"logs\":");
        format_logs_json(logs[..], out);
        out.push('}');
        send_http(fd, 200, "application/json", out[..]);
        return;
    }

    // 4. Tilt v1alpha1-style UISessionList & UIResourceList
    if method == "GET" && path == "/api/v1alpha1/uisessions" {
        var sess = session_ctx::SessionState { .. };
        let _ = state_store::load_session(db, sess);
        var out: u8[>..] = [];
        out.append("{\"apiVersion\":\"kact.dev/v1alpha1\",\"kind\":\"UISessionList\",\"items\":[{\"metadata\":{\"name\":\"kact.kcl\"},\"status\":");
        format_session_json(sess, out);
        out.append("}]}");
        send_http(fd, 200, "application/json", out[..]);
        return;
    }

    if method == "GET" && path == "/api/v1alpha1/uiresources" {
        var rs: session_ctx::ResourceState[>..] = [];
        state_store::list_resources(db, rs);
        var out: u8[>..] = [];
        out.append("{\"apiVersion\":\"kact.dev/v1alpha1\",\"kind\":\"UIResourceList\",\"items\":[");
        for i in rs.len {
            if i > 0 { out.push(','); }
            format_resource_json(rs[i], out);
        }
        out.append("]}");
        send_http(fd, 200, "application/json", out[..]);
        return;
    }

    if method == "GET" && starts_with(path, "/api/v1alpha1/uiresources/") {
        var target_name: u8[>..] = [];
        url_decode(path[26..], target_name);
        var rs: session_ctx::ResourceState[>..] = [];
        state_store::list_resources(db, rs);
        for i in rs.len {
            if rs[i].name[..] == target_name[..] {
                var out: u8[>..] = [];
                format_resource_json(rs[i], out);
                send_http(fd, 200, "application/json", out[..]);
                return;
            }
        }
        send_http(fd, 404, "application/json", "{\"error\":\"resource not found\"}");
        return;
    }

    // 5. Logs endpoint (`GET /api/control/logs?resource=<name>&after=<seq>&limit=<n>`)
    if method == "GET" && path == "/api/control/logs" {
        var res_f: u8[>..] = [];
        let _ = query_param(qs, "resource", res_f);
        var after_s: u8[>..] = [];
        var after_seq: i64 = 0;
        if query_param(qs, "after", after_s) {
            let v, ok = parse_int(after_s[..]);
            if ok { after_seq = v; }
        }
        var lim_s: u8[>..] = [];
        var limit: i32 = 200;
        if query_param(qs, "limit", lim_s) {
            let v, ok = parse_int(lim_s[..]);
            if ok && v > 0 && v <= 1000 { limit = v as! i32; }
        }
        var logs: state_store::LogEntry[>..] = [];
        state_store::query_logs(db, res_f[..], after_seq, limit, logs);
        var out: u8[>..] = [];
        out.append("{\"logs\":");
        format_logs_json(logs[..], out);
        out.push('}');
        send_http(fd, 200, "application/json", out[..]);
        return;
    }

    // 6. Control mutations (`POST /api/control/trigger|enable|disable|args|down`)
    if method == "POST" && starts_with(path, "/api/control/") {
        if !is_control_post_authorized(hdr_block, cfg.host[..], cfg.port) {
            send_http(fd, 403, "application/json", "{\"error\":\"forbidden: cross-origin or missing application/json Content-Type\"}");
            return;
        }
        let action = path[13..];
        var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
        let root, jerr = json::parse(body, nodes, jbuf);
        if body.len > 0 && jerr.len > 0 {
            send_http(fd, 400, "application/json", "{\"error\":\"invalid json body\"}");
            return;
        }
        var name: u8[..63] = "";
        var payload: u8[..511] = "";
        if root {
            let ns, okn = json::as_string(json::member(root, "name"));
            if okn { name = kboot_ddd::clip(ns, 63); }
            let force_b, okf = json::as_bool(json::member(root, "force"));
            let args_s, oka = json::as_string(json::member(root, "args"));
            if oka {
                payload = kboot_ddd::clip(args_s, 511);
            } else if okf && force_b {
                payload = "full";
            }
        }
        if action == "trigger-all" {
            var rlist: session_ctx::ResourceState[>..] = [];
            state_store::list_resources(db, rlist);
            var n_enq: i64 = 0;
            for i in rlist.len {
                if !rlist[i].disabled {
                    let _ = state_store::enqueue_command(db, "trigger", rlist[i].name[..], payload[..]);
                    n_enq += 1;
                }
            }
            var ob: u8[>..] = [];
            format(ob, "{\"ok\":true,\"count\":", n_enq, "}");
            send_http(fd, 200, "application/json", ob[..]);
            return;
        }
        if action == "trigger" || action == "enable" || action == "disable" || action == "args" || action == "down" {
            let cerr = state_store::enqueue_command(db, action, name[..], payload[..]);
            if kboot_ddd::is_err(cerr) {
                send_http(fd, 500, "application/json", "{\"error\":\"failed enqueuing command\"}");
                return;
            }
            send_http(fd, 200, "application/json", "{\"ok\":true}");
            return;
        }
    }

    // 7. K3s Control Plane Read APIs (`GET /api/k3s/*`)
    if method == "GET" && starts_with(path, "/api/k3s/") {
        var kout: u8[>..] = [];
        if path == "/api/k3s/overview" {
            k3s_admin::query_overview_json(cfg.k3s_target, kout);
            send_http(fd, 200, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/resources" {
            var kind_v: u8[>..] = [];
            var ns_v: u8[>..] = [];
            let _ = query_param(qs, "kind", kind_v);
            let _ = query_param(qs, "ns", ns_v);
            let st = k3s_admin::query_resources_json(cfg.k3s_target, kind_v[..], ns_v[..], kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/events" {
            var ns_v: u8[>..] = [];
            var name_v: u8[>..] = [];
            let _ = query_param(qs, "ns", ns_v);
            let _ = query_param(qs, "name", name_v);
            let st = k3s_admin::query_object_events_json(cfg.k3s_target, ns_v[..], name_v[..], kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/pod-logs" {
            var ns_v: u8[>..] = [];
            var name_v: u8[>..] = [];
            var tail_s: u8[>..] = [];
            var ctr_v: u8[>..] = [];
            var prev_v: u8[>..] = [];
            var ts_v: u8[>..] = [];
            let _ = query_param(qs, "ns", ns_v);
            let _ = query_param(qs, "name", name_v);
            let _ = query_param(qs, "container", ctr_v);
            let _ = query_param(qs, "previous", prev_v);
            let _ = query_param(qs, "timestamps", ts_v);
            var tail: i64 = 200;
            if query_param(qs, "tail", tail_s) {
                let tv, ok = parse_int(tail_s[..]);
                if ok { tail = tv; }
            }
            let prev_b = prev_v[..] == "true" || prev_v[..] == "1";
            let ts_b = ts_v[..] == "true" || ts_v[..] == "1";
            let st = k3s_admin::query_pod_logs_json(cfg.k3s_target, ns_v[..], name_v[..], tail, ctr_v[..], prev_b, ts_b, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/ops" {
            var op_v: u8[>..] = [];
            let _ = query_param(qs, "op", op_v);
            let st = k3s_admin::query_op_json(cfg.k3s_target, op_v[..], kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
    }

    // 8. K3s Control Plane Mutations (`POST /api/k3s/*`, CSRF / Origin / Host / JSON protected)
    if method == "POST" && starts_with(path, "/api/k3s/") {
        if !is_control_post_authorized(hdr_block, cfg.host[..], cfg.port) {
            send_http(fd, 403, "application/json", "{\"error\":\"forbidden: cross-origin or missing application/json Content-Type\"}");
            return;
        }
        var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
        let root, jerr = json::parse(body, nodes, jbuf);
        if body.len > 0 && jerr.len > 0 {
            send_http(fd, 400, "application/json", "{\"ok\":false,\"error\":\"invalid json body\"}");
            return;
        }
        var kout: u8[>..] = [];
        if path == "/api/k3s/apply" {
            let yml, _ = json::as_string(json::member(root, "yaml"));
            let dry, okd = json::as_bool(json::member(root, "dryRun"));
            let st = k3s_admin::apply_yaml_json(cfg.k3s_target, yml, okd && dry, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/delete" {
            let knd, _ = json::as_string(json::member(root, "kind"));
            let ns, _ = json::as_string(json::member(root, "ns"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let st = k3s_admin::delete_resource_json(cfg.k3s_target, knd, ns, nm, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/scale" {
            let ns, _ = json::as_string(json::member(root, "ns"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let reps, okr = json::as_i64(json::member(root, "replicas"));
            let st = k3s_admin::scale_deployment_json(cfg.k3s_target, ns, nm, if okr { reps } else { -1 }, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/restart" {
            let ns, _ = json::as_string(json::member(root, "ns"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let knd, _ = json::as_string(json::member(root, "kind"));
            let st = k3s_admin::restart_deployment_json(cfg.k3s_target, ns, nm, knd, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/node-action" {
            let nm, _ = json::as_string(json::member(root, "name"));
            let act, _ = json::as_string(json::member(root, "action"));
            let st = k3s_admin::node_action_json(cfg.k3s_target, nm, act, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/namespace-create" {
            let nm, _ = json::as_string(json::member(root, "name"));
            let st = k3s_admin::create_namespace_json(cfg.k3s_target, nm, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/exec" {
            let ns, _ = json::as_string(json::member(root, "ns"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let ctr, _ = json::as_string(json::member(root, "container"));
            let cmd, _ = json::as_string(json::member(root, "cmd"));
            let st = k3s_admin::exec_pod_json(cfg.k3s_target, ns, nm, ctr, cmd, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/sa-token" {
            let ns, _ = json::as_string(json::member(root, "ns"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let st = k3s_admin::mint_sa_token_json(cfg.k3s_target, ns, nm, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/can-i" {
            let vb, _ = json::as_string(json::member(root, "verb"));
            let res, _ = json::as_string(json::member(root, "resource"));
            let ns, _ = json::as_string(json::member(root, "ns"));
            let st = k3s_admin::can_i_json(cfg.k3s_target, vb, res, ns, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
        if path == "/api/k3s/op" {
            let op, _ = json::as_string(json::member(root, "op"));
            let a1, _ = json::as_string(json::member(root, "arg1"));
            let a2, _ = json::as_string(json::member(root, "arg2"));
            let a3, _ = json::as_string(json::member(root, "arg3"));
            let st = k3s_admin::mutate_op_json(cfg.k3s_target, op, a1, a2, a3, kout);
            send_http(fd, st, "application/json", kout[..]);
            return;
        }
    }

    // 9. Unified CI Scheduler Read APIs (`GET /api/ci/*`)
    if method == "GET" && starts_with(path, "/api/ci/") {
        var cout: u8[>..] = [];
        if path == "/api/ci/overview" {
            ci_scheduler::query_overview_json(db, cfg.k3s_target, cout);
            send_http(fd, 200, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/workflow-yaml" {
            var wf_f: u8[>..] = [];
            let _ = query_param(qs, "file", wf_f);
            let st = ci_scheduler::query_workflow_yaml_json(cfg.k3s_target, wf_f[..], cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/run-logs" {
            var id_s: u8[>..] = []; var af_s: u8[>..] = [];
            var rid: i64 = 0; var aseq: i64 = 0;
            if query_param(qs, "id", id_s) { let v, ok = parse_int(id_s[..]); if ok { rid = v; } }
            if query_param(qs, "after", af_s) { let v, ok = parse_int(af_s[..]); if ok { aseq = v; } }
            let st = ci_scheduler::query_run_logs_json(db, rid, aseq, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/runners" {
            var ns_v: u8[>..] = [];
            let _ = query_param(qs, "ns", ns_v);
            let st = ci_scheduler::query_runners_json(cfg.k3s_target, ns_v[..], cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/ssh-config-hosts" {
            ssh_runners::list_ssh_config_hosts_json(cout);
            send_http(fd, 200, "application/json", cout[..]);
            return;
        }
    }

    // 10. Unified CI Scheduler Mutations (`POST /api/ci/*`, CSRF protected)
    if method == "POST" && starts_with(path, "/api/ci/") {
        if !is_control_post_authorized(hdr_block, cfg.host[..], cfg.port) {
            send_http(fd, 403, "application/json", "{\"error\":\"forbidden: cross-origin or missing application/json Content-Type\"}");
            return;
        }
        var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
        let root, jerr = json::parse(body, nodes, jbuf);
        if body.len > 0 && jerr.len > 0 {
            send_http(fd, 400, "application/json", "{\"ok\":false,\"error\":\"invalid json body\"}");
            return;
        }
        var cout: u8[>..] = [];
        if path == "/api/ci/validate" {
            let wf_f, _ = json::as_string(json::member(root, "file"));
            let st = ci_scheduler::validate_workflows_json(cfg.k3s_target, wf_f, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/run" {
            let wf, _ = json::as_string(json::member(root, "workflow"));
            let jb, _ = json::as_string(json::member(root, "job"));
            let ev, _ = json::as_string(json::member(root, "event"));
            let be, _ = json::as_string(json::member(root, "backend"));
            let ns, _ = json::as_string(json::member(root, "tenantNs"));
            let dry, okd = json::as_bool(json::member(root, "dryrun"));
            let conc, okc = json::as_i64(json::member(root, "concurrency"));
            let st = ci_scheduler::start_ci_run_json(db, cfg.db_path[..], cfg.k3s_target, wf, jb, ev, be, ns, okd && dry, if okc { conc } else { 2 }, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/cancel" {
            let rid, okr = json::as_i64(json::member(root, "id"));
            if !okr || rid <= 0 {
                send_http(fd, 400, "application/json", "{\"ok\":false,\"error\":\"invalid run id\"}");
                return;
            }
            let ok = state_store::request_ci_run_cancel(db, rid);
            send_http(fd, 200, "application/json", if ok { "{\"ok\":true}" } else { "{\"ok\":false}" });
            return;
        }
        if path == "/api/ci/clear-runs" {
            state_store::clear_finished_ci_runs(db);
            send_http(fd, 200, "application/json", "{\"ok\":true}");
            return;
        }
        if path == "/api/ci/spawn-runner" {
            let ns, _ = json::as_string(json::member(root, "ns"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let img, _ = json::as_string(json::member(root, "image"));
            let cmd, _ = json::as_string(json::member(root, "cmd"));
            let st = ci_scheduler::spawn_runner_pod_json(cfg.k3s_target, ns, nm, img, cmd, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/ssh-runner/add" {
            let eid, oke = json::as_i64(json::member(root, "id"));
            let nm, _ = json::as_string(json::member(root, "name"));
            let hst, _ = json::as_string(json::member(root, "host"));
            let prt, okp = json::as_i64(json::member(root, "port"));
            let usr, _ = json::as_string(json::member(root, "username"));
            let keyp, _ = json::as_string(json::member(root, "authKeyPath"));
            let jh, _ = json::as_string(json::member(root, "jumpHost"));
            let jm, _ = json::as_string(json::member(root, "jumpMode"));
            let osk, _ = json::as_string(json::member(root, "os"));
            let arc, _ = json::as_string(json::member(root, "arch"));
            let lbl, _ = json::as_string(json::member(root, "labels"));
            let wd, _ = json::as_string(json::member(root, "workDir"));
            let kb, _ = json::as_string(json::member(root, "kactBin"));
            let st = ssh_runners::add_runner_json(if oke { eid } else { 0 }, nm, hst, if okp { prt } else { 0 }, usr, keyp, jh, jm, osk, arc, lbl, wd, kb, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/ssh-runner/delete" {
            let rid, okr = json::as_i64(json::member(root, "id"));
            let st = ssh_runners::delete_runner_json(if okr { rid } else { -1 }, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
        if path == "/api/ci/ssh-runner/probe" {
            let rid, okr = json::as_i64(json::member(root, "id"));
            let st = ssh_runners::probe_runner_json(if okr { rid } else { -1 }, cout);
            send_http(fd, st, "application/json", cout[..]);
            return;
        }
    }

    // 11. Cross-Platform Build Control Plane Read APIs (`GET /api/metrics/*`, `/api/build/*`, `/api/vms*`, `/api/envs`, `/api/releases/*`)
    if method == "GET" && handle_build_get(cfg, path, qs, fd) {
        return;
    }

    // 12. Cross-Platform Build Control Plane Mutations (`POST /api/build/*`, `/api/vms/*`, `/api/projects/*`, `/api/artifacts/*`, `/api/releases/*`, `/api/diff/*`, CSRF protected)
    if method == "POST" && (starts_with(path, "/api/build/") || starts_with(path, "/api/vms/") ||
                            starts_with(path, "/api/projects/") || starts_with(path, "/api/artifacts/") ||
                            starts_with(path, "/api/releases/") || starts_with(path, "/api/diff/")) {
        handle_build_post(cfg, path, hdr_block, body, fd);
        return;
    }

    send_http(fd, 404, "application/json", "{\"error\":\"not found\"}");
}

fn handle_build_get(cfg: const ControlServerCfg&, path: const u8[:], qs: const u8[:], fd: i64) -> bool {
    var bout: u8[>..] = [];
    if path == "/api/metrics/host" {
        var tel = host_metrics::HostTelemetry { .. };
        host_metrics::sample_host(cfg.k3s_target.base_dir[..], tel);
        var pol = resource_budget_ctx::HostBudgetPolicy { .. };
        host_metrics::resolve_host_policy(tel, pol);
        host_metrics::format_telemetry_json(tel, pol, bout);
        send_http(fd, 200, "application/json", bout[..]);
        return true;
    }
    if path == "/api/build/overview" {
        let st = build_orchestrator::query_build_overview_json(bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/build/run" {
        var id_s: u8[>..] = []; var af_s: u8[>..] = [];
        var rid: i64 = 0; var aseq: i64 = 0;
        if query_param(qs, "id", id_s) { let v, ok = parse_int(id_s[..]); if ok { rid = v; } }
        if query_param(qs, "after", af_s) { let v, ok = parse_int(af_s[..]); if ok { aseq = v; } }
        let st = build_orchestrator::query_run_detail_json(rid, aseq, bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/build/stream" {
        var id_s: u8[>..] = []; var af_s: u8[>..] = [];
        var rid: i64 = 0; var aseq: i64 = 0;
        if query_param(qs, "id", id_s) { let v, ok = parse_int(id_s[..]); if ok { rid = v; } }
        if query_param(qs, "after", af_s) { let v, ok = parse_int(af_s[..]); if ok { aseq = v; } }
        var terminal = false;
        let st = build_orchestrator::query_run_snapshot_json(rid, aseq, bout, terminal);
        var sse: u8[>..] = [];
        sse.append("retry: 1000\nevent: snapshot\ndata: ");
        sse.append(bout[..]);
        sse.append("\n\n");
        if st != 200 || terminal {
            sse.append("event: done\ndata: {\"done\":true}\n\n");
        }
        send_http(fd, 200, "text/event-stream; charset=utf-8", sse[..]);
        return true;
    }
    if path == "/api/vms" {
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) {
            send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
            return true;
        }
        defer kboot_orm::db_close(bdb);
        vm_runtime::list_vms_json(bdb, bout);
        send_http(fd, 200, "application/json", bout[..]);
        return true;
    }
    if path == "/api/vms/console" {
        var nm: u8[>..] = [];
        let _ = query_param(qs, "name", nm);
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) {
            send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
            return true;
        }
        defer kboot_orm::db_close(bdb);
        let st = vm_runtime::query_vm_console_json(bdb, nm[..], bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/vms/logs" {
        var nm: u8[>..] = []; var tl_s: u8[>..] = [];
        let _ = query_param(qs, "name", nm);
        var tail_n: i32 = 120;
        if query_param(qs, "tail", tl_s) {
            let v, ok = parse_int(tl_s[..]);
            if ok && v > 0 { tail_n = v as! i32; }
        }
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) {
            send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
            return true;
        }
        defer kboot_orm::db_close(bdb);
        var vm_rec = build_store::QemuVmRecord { .. };
        if !build_store::find_vm(bdb, nm[..], vm_rec) {
            bout.clear();
            bout.append("{\"ok\":false,\"error\":\"VM not found\",\"name\":");
            json::format_string(bout, nm[..]);
            bout.push('}');
            send_http(fd, 404, "application/json", bout[..]);
            return true;
        }
        var raw_logs: u8[>..] = [];
        let st = vm_runtime::vm_logs_text(bdb, nm[..], tail_n, raw_logs);
        let is_empty = st != 200;
        bout.clear();
        bout.append("{\"ok\":true,\"name\":"); json::format_string(bout, nm[..]);
        format(bout, ",\"tail\":", tail_n, ",\"empty\":", if is_empty { "true" } else { "false" }, ",\"logs\":");
        json::format_string(bout, if is_empty { "" } else { raw_logs[..] });
        bout.push('}');
        send_http(fd, 200, "application/json", bout[..]);
        return true;
    }
    if path == "/api/vms/iac/diff" {
        var bd: u8[>..] = [];
        let _ = query_param(qs, "dir", bd);
        let eff_bd = if bd.len > 0 { bd[..] } else if cfg.k3s_target.base_dir.len > 0 { cfg.k3s_target.base_dir[..] } else { "." };
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) {
            send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
            return true;
        }
        defer kboot_orm::db_close(bdb);
        let st = vm_iac::vm_diff_json(eff_bd, bdb, bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/vms/iac/spec" {
        var bd: u8[>..] = [];
        let _ = query_param(qs, "dir", bd);
        let eff_bd = if bd.len > 0 { bd[..] } else if cfg.k3s_target.base_dir.len > 0 { cfg.k3s_target.base_dir[..] } else { "." };
        let st = vm_iac::vm_spec_files_json(eff_bd, bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/envs" {
        var prof: u8[>..] = [];
        let _ = query_param(qs, "profile", prof);
        var probes: env_manager::ToolProbe[>..] = [];
        var warns: u8[..255][>..] = [];
        env_manager::probe_toolchains_for_profile(prof[..], probes, warns);
        env_manager::format_env_probes_with_warnings_json(prof[..], probes[..], warns[..], bout);
        send_http(fd, 200, "application/json", bout[..]);
        return true;
    }
    if path == "/api/releases/verify" {
        var pj: u8[>..] = []; var tg: u8[>..] = []; var cm: u8[>..] = [];
        let _ = query_param(qs, "project", pj);
        let _ = query_param(qs, "tag", tg);
        let _ = query_param(qs, "commit", cm);
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) {
            send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
            return true;
        }
        defer kboot_orm::db_close(bdb);
        let st = github_release::verify_release_matrix_json(bdb, pj[..], tg[..], cm[..], true, false, bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/releases/probe-gh" {
        var rp: u8[>..] = []; var tg: u8[>..] = [];
        let _ = query_param(qs, "repo", rp);
        let _ = query_param(qs, "tag", tg);
        let st = github_release::probe_github_release_json(rp[..], tg[..], bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if path == "/api/projects" || path == "/api/projects/config" || path == "/api/workflows" ||
       path == "/api/workflows/yaml" || path == "/api/runners" || path == "/api/artifacts" || path == "/api/vms/probe" {
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) {
            send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
            return true;
        }
        defer kboot_orm::db_close(bdb);
        if path == "/api/projects" {
            let st = build_workspace::list_projects_json(bdb, cfg.k3s_target.base_dir[..], bout);
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
        if path == "/api/projects/config" {
            handle_project_config_get(bdb, cfg.k3s_target.base_dir[..], qs, bout);
            send_http(fd, 200, "application/json", bout[..]);
            return true;
        }
        if path == "/api/workflows" {
            var pj: u8[>..] = [];
            let _ = query_param(qs, "project", pj);
            let st = build_workspace::list_workflows_json(bdb, pj[..], cfg.k3s_target.base_dir[..], bout);
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
        if path == "/api/workflows/yaml" {
            var pj: u8[>..] = []; var fl: u8[>..] = [];
            let _ = query_param(qs, "project", pj);
            let _ = query_param(qs, "file", fl);
            let st = build_workspace::read_workflow_yaml_json(bdb, pj[..], fl[..], cfg.k3s_target.base_dir[..], bout);
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
        if path == "/api/runners" {
            let st = build_workspace::query_runners_json(bdb, cfg.k3s_target.base_dir[..], bout);
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
        if path == "/api/artifacts" {
            var rs: u8[>..] = [];
            var rid: i64 = 0;
            if query_param(qs, "runId", rs) { let v, ok = parse_int(rs[..]); if ok { rid = v; } }
            let st = build_workspace::list_artifacts_json(bdb, rid, bout);
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
        if path == "/api/vms/probe" {
            var nm: u8[>..] = [];
            let _ = query_param(qs, "name", nm);
            let st = vm_runtime::probe_vm_json(bdb, nm[..], bout);
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
    }
    if path == "/api/cache" {
        var dp: u8[>..] = [];
        let _ = query_param(qs, "deep", dp);
        let st = build_workspace::query_cache_json(dp[..] == "1" || dp[..] == "true", bout);
        send_http(fd, st, "application/json", bout[..]);
        return true;
    }
    if starts_with(path, "/api/diff/") {
        let st = diff_api::handle_get(cfg.k3s_target.base_dir[..], path, qs, bout);
        if st > 0 {
            send_http(fd, st, "application/json", bout[..]);
            return true;
        }
    }
    return false;
}

fn handle_build_post(cfg: const ControlServerCfg&, path: const u8[:], hdr_block: const u8[:], body: const u8[:], fd: i64) {
    if !is_control_post_authorized(hdr_block, cfg.host[..], cfg.port) {
        send_http(fd, 403, "application/json", "{\"error\":\"forbidden: cross-origin or missing application/json Content-Type\"}");
        return;
    }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(body, nodes, jbuf);
    if body.len > 0 && jerr.len > 0 {
        send_http(fd, 400, "application/json", "{\"ok\":false,\"error\":\"invalid json body\"}");
        return;
    }
    var bout: u8[>..] = [];
    if path == "/api/build/start" {
        let pj, _ = json::as_string(json::member(root, "project"));
        let vr, _ = json::as_string(json::member(root, "version"));
        let rf, _ = json::as_string(json::member(root, "gitRef"));
        let md, _ = json::as_string(json::member(root, "mode"));
        let tg, _ = json::as_string(json::member(root, "targets"));
        let conc, okc = json::as_i64(json::member(root, "concurrency"));
        let rt, okrt = json::as_bool(json::member(root, "runTests"));
        let cs, okcs = json::as_bool(json::member(root, "codeSign"));
        let ar, okar = json::as_bool(json::member(root, "autoRelease"));
        let dr, okdr = json::as_bool(json::member(root, "dryRun"));
        let st = build_orchestrator::start_cross_build_json(pj, vr, rf, md, tg,
            if okc { conc } else { 2 }, if okrt { rt } else { true },
            okcs && cs, okar && ar, okdr && dr, cfg.k3s_target.base_dir[..], bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/build/retry" {
        let rid, okr = json::as_i64(json::member(root, "id"));
        let dr, okdr = json::as_bool(json::member(root, "dryRun"));
        let st = build_orchestrator::retry_failed_run_json(if okr { rid } else { 0 }, cfg.k3s_target.base_dir[..], okdr && dr, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/build/cancel" {
        let rid, okr = json::as_i64(json::member(root, "id"));
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) { send_http(fd, 500, "application/json", "{\"ok\":false}"); return; }
        defer kboot_orm::db_close(bdb);
        let ok = okr && rid > 0 && build_store::request_build_cancel(bdb, rid);
        send_http(fd, if ok { 200 } else { 400 }, "application/json", if ok { "{\"ok\":true}" } else { "{\"ok\":false}" });
        return;
    }
    var bdb, berr = build_store::open_build_db();
    if kboot_ddd::is_err(berr) {
        send_http(fd, 500, "application/json", "{\"ok\":false,\"error\":\"failed opening build.db\"}");
        return;
    }
    defer kboot_orm::db_close(bdb);
    if path == "/api/vms/import-root" {
        let vr, _ = json::as_string(json::member(root, "vmRoot"));
        let st = vm_runtime::import_vm_root_dir(bdb, vr, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/create" {
        let st = handle_vm_create_post(bdb, body, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/clone" {
        let sn, _ = json::as_string(json::member(root, "source"));
        let nn, _ = json::as_string(json::member(root, "name"));
        let sp, oksp = json::as_i64(json::member(root, "sshPort"));
        let nd, _ = json::as_string(json::member(root, "vmDir"));
        let st = vm_runtime::clone_vm_json(bdb, sn, nn, if oksp { sp as! i32 } else { 22699 }, nd, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/start" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let rm_mb, okr = json::as_i64(json::member(root, "ramMb"));
        let wt, okw = json::as_bool(json::member(root, "wait"));
        let to, okt = json::as_i64(json::member(root, "timeoutSec"));
        let st = vm_runtime::start_vm_opts(bdb, nm, if okr { rm_mb as! i32 } else { 0 }, okw && wt, if okt { to as! i32 } else { 180 }, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/rm" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let pg, okp = json::as_bool(json::member(root, "purge"));
        let fc, okf = json::as_bool(json::member(root, "force"));
        var vm_out: u8[>..] = [];
        let st = vm_runtime::rm_vm_json(bdb, nm, okp && pg, okf && fc, vm_out);
        send_http(fd, st, "application/json", vm_out[..]);
        return;
    }
    if path == "/api/vms/gc" {
        let bd_s, _ = json::as_string(json::member(root, "dir"));
        let vr, _ = json::as_string(json::member(root, "vmRoot"));
        let dr, okd = json::as_bool(json::member(root, "dryRun"));
        let eff_bd = if bd_s.len > 0 { bd_s } else if cfg.k3s_target.base_dir.len > 0 { cfg.k3s_target.base_dir[..] } else { "." };
        var gc_out: u8[>..] = [];
        let st = vm_iac::vm_gc_json(eff_bd, bdb, vr, okd && dr, gc_out);
        send_http(fd, st, "application/json", gc_out[..]);
        return;
    }
    if path == "/api/vms/init-windows" {
        let bd_s, _ = json::as_string(json::member(root, "dir"));
        let nm, _ = json::as_string(json::member(root, "name"));
        let iso, _ = json::as_string(json::member(root, "isoPath"));
        let vr, _ = json::as_string(json::member(root, "vmRoot"));
        let dr, okd = json::as_bool(json::member(root, "dryRun"));
        let eff_bd = if bd_s.len > 0 { bd_s } else if cfg.k3s_target.base_dir.len > 0 { cfg.k3s_target.base_dir[..] } else { "." };
        var win_out: u8[>..] = [];
        let st = vm_iac::vm_init_windows_json(eff_bd, bdb, nm, iso, vr, okd && dr, win_out);
        send_http(fd, st, "application/json", win_out[..]);
        return;
    }
    if path == "/api/vms/verify-win-pe" {
        let art, _ = json::as_string(json::member(root, "artifactPath"));
        let vm_n, _ = json::as_string(json::member(root, "execVm"));
        let cli_c, _ = json::as_string(json::member(root, "cliCmd"));
        var pe_out: u8[>..] = [];
        let st = vm_iac::vm_verify_win_pe_json(bdb, art, vm_n, cli_c, pe_out);
        send_http(fd, st, "application/json", pe_out[..]);
        return;
    }
    if path == "/api/vms/stop" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let fc, okf = json::as_bool(json::member(root, "force"));
        let st = vm_runtime::stop_vm(bdb, nm, okf && fc, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/stop-all" {
        let fc, okf = json::as_bool(json::member(root, "force"));
        let st = vm_runtime::stop_all_vms(bdb, okf && fc, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/snapshot" || path == "/api/vms/restore" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let sn, _ = json::as_string(json::member(root, "snapshot"));
        let st = vm_runtime::snapshot_vm(bdb, nm, sn, path == "/api/vms/restore", bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/snapshot-live" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let sn, _ = json::as_string(json::member(root, "snapshot"));
        let st = vm_runtime::snapshot_live_vm(bdb, nm, sn, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/restore-live" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let sn, _ = json::as_string(json::member(root, "snapshot"));
        let wt, okw = json::as_bool(json::member(root, "wait"));
        let st = vm_runtime::restore_live_vm(bdb, nm, sn, okw && wt, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/migrate" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let st = vm_runtime::migrate_vm_to_kvmm(bdb, nm, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/exec" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let cmd, _ = json::as_string(json::member(root, "cmd"));
        let cwd_s, _ = json::as_string(json::member(root, "cwd"));
        let to, okt = json::as_i64(json::member(root, "timeoutSec"));
        let st = vm_runtime::exec_vm_json(bdb, nm, cmd, cwd_s, if okt { to as! i32 } else { 120 }, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/reap-idle" {
        let st = vm_runtime::reap_idle_vms_json(bdb, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/vms/exec-smoke" {
        let nm, _ = json::as_string(json::member(root, "name"));
        let st = executor::exec_vm_readonly_smoke_json(bdb, nm, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if starts_with(path, "/api/vms/iac/") {
        let bd_s, _ = json::as_string(json::member(root, "dir"));
        var eff_bd_buf: u8[>..] = [];
        eff_bd_buf.append(if bd_s.len > 0 { bd_s } else if cfg.k3s_target.base_dir.len > 0 { cfg.k3s_target.base_dir[..] } else { "." });
        let nm, _ = json::as_string(json::member(root, "name"));
        let vr, _ = json::as_string(json::member(root, "vmRoot"));
        var iac_out: u8[>..] = [];
        if path == "/api/vms/iac/init" {
            let fr, okf = json::as_bool(json::member(root, "force"));
            let st = vm_iac::vm_init_json(eff_bd_buf[..], okf && fr, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/lock" {
            let st = vm_iac::vm_lock_json(eff_bd_buf[..], iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/export-spec" {
            let wd, okw = json::as_bool(json::member(root, "write"));
            let st = vm_iac::vm_export_spec_json(eff_bd_buf[..], bdb, okw && wd, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/up" {
            let dr, okd = json::as_bool(json::member(root, "dryRun"));
            let st = vm_iac::vm_up_json(eff_bd_buf[..], bdb, nm, vr, okd && dr, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/provision" {
            let st = vm_iac::vm_provision_json(eff_bd_buf[..], bdb, nm, vr, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/reset" {
            let st = vm_iac::vm_reset_json(eff_bd_buf[..], bdb, nm, vr, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/box-export" {
            let of, _ = json::as_string(json::member(root, "outFile"));
            let st = vm_iac::vm_box_export_json(eff_bd_buf[..], bdb, nm, vr, of, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
        if path == "/api/vms/iac/box-import" {
            let bf, _ = json::as_string(json::member(root, "boxFile"));
            var r_vr: u8[>..] = [];
            vm_iac::resolve_vm_root(eff_bd_buf[..], vr, r_vr);
            let st = vm_iac::vm_box_import_json(bf, r_vr[..], bdb, iac_out);
            send_http(fd, st, "application/json", iac_out[..]);
            return;
        }
    }
    if path == "/api/projects/discover" {
        let bd, _ = json::as_string(json::member(root, "baseDir"));
        let eff_bd = if bd.len > 0 { bd } else { cfg.k3s_target.base_dir[..] };
        let st = build_workspace::discover_projects_json(bdb, eff_bd, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/artifacts/register" {
        let rid, okr = json::as_i64(json::member(root, "runId"));
        let pj, _ = json::as_string(json::member(root, "project"));
        let vr, _ = json::as_string(json::member(root, "version"));
        let tg, _ = json::as_string(json::member(root, "targetId"));
        let kd, _ = json::as_string(json::member(root, "kind"));
        let fp, _ = json::as_string(json::member(root, "path"));
        let ss, _ = json::as_string(json::member(root, "signStatus"));
        let st = build_workspace::register_artifact_json(bdb, if okr { rid } else { 0 }, pj, vr, tg, kd, fp, ss, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if path == "/api/releases/stage-checksums" {
        let pj, _ = json::as_string(json::member(root, "project"));
        let tg, _ = json::as_string(json::member(root, "tag"));
        let cm, _ = json::as_string(json::member(root, "commit"));
        let sd, _ = json::as_string(json::member(root, "stageDir"));
        let st = github_release::stage_checksums_and_feeds_json(bdb, pj, tg, cm, sd, bout);
        send_http(fd, st, "application/json", bout[..]);
        return;
    }
    if starts_with(path, "/api/diff/") {
        let st = diff_api::handle_post(bdb, cfg.k3s_target.base_dir[..], path, root, bout);
        if st > 0 {
            send_http(fd, st, "application/json", bout[..]);
            return;
        }
    }
    send_http(fd, 404, "application/json", "{\"error\":\"not found\"}");
}

fn handle_vm_create_post(bdb: const kboot_orm::Db&, body: const u8[:], bout: u8[>..]&) -> i32 {
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(body, nodes, jbuf);
    if body.len > 0 && jerr.len > 0 {
        bout.append("{\"ok\":false,\"error\":\"invalid json body\"}");
        return 400;
    }
    let nm, _ = json::as_string(json::member(root, "name"));
    let os_k, _ = json::as_string(json::member(root, "os"));
    let ar, _ = json::as_string(json::member(root, "arch"));
    let be, _ = json::as_string(json::member(root, "backend"));
    let vc, okvc = json::as_i64(json::member(root, "vcpus"));
    let rm, okrm = json::as_i64(json::member(root, "ramMb"));
    let dg, okdg = json::as_i64(json::member(root, "diskGb"));
    let sp, oksp = json::as_i64(json::member(root, "sshPort"));
    let vd, _ = json::as_string(json::member(root, "vmDir"));
    let bt, _ = json::as_string(json::member(root, "baseTemplate"));
    let lb, _ = json::as_string(json::member(root, "labels"));
    var vm_out: u8[>..] = [];
    let st = vm_runtime::create_vm_json(bdb, nm, os_k, ar,
        if okvc { vc as! i32 } else { 4 },
        if okrm { rm as! i32 } else { 4096 },
        if okdg { dg as! i32 } else { 40 },
        if oksp { sp as! i32 } else { 22664 },
        bt, vd, lb, be, vm_out);
    bout.clear();
    bout.append(vm_out[..]);
    return st;
}

fn handle_project_config_get(bdb: const kboot_orm::Db&, base_dir: const u8[:], qs: const u8[:], bout: u8[>..]&) {
    var pj: u8[>..] = [];
    let _ = query_param(qs, "project", pj);
    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(bdb, projs);
    if projs.len == 0 {
        var tmp: u8[>..] = [];
        let _ = build_workspace::discover_projects_json(bdb, base_dir, tmp);
        build_store::list_projects(bdb, projs);
    }
    var target_dir: u8[>..] = [];
    for i in projs.len {
        if pj.len == 0 || projs[i].name[..] == pj[..] {
            target_dir.append(projs[i].root_dir[..]);
            break;
        }
    }
    if target_dir.len == 0 { target_dir.append(base_dir); }
    var bcfg = build_config::LocalBuildConfig { .. };
    let _ = build_config::load_for_project_dir(target_dir[..], bcfg);
    build_config::format_config_json(bcfg, bout);
}

fn find_hdr_end(buf: const u8[:]) -> i64 {
    if buf.len < 4 { return -1; }
    for i in buf.len - 3 {
        if buf[i] == '\r' && buf[i + 1] == '\n' && buf[i + 2] == '\r' && buf[i + 3] == '\n' {
            return i;
        }
    }
    return -1;
}

fn parse_clen(hdr: const u8[:]) -> i64 {
    var pos: i64 = 0;
    while pos < hdr.len {
        var end = pos;
        while end < hdr.len && hdr[end] != '\n' { end += 1; }
        let ln = hdr[pos..end];
        if ln.len > 15 {
            var low: u8[15] = [0; 15];
            for j in 15 {
                let c = ln[j];
                low[j] = if c >= 'A' && c <= 'Z' { c + 32 } else { c };
            }
            if low[..] == "content-length:" {
                let v, ok = parse_int(trim(ln[15..]));
                if ok && v >= 0 { return v; }
            }
        }
        pos = end + 1;
    }
    return 0;
}

struct PendingConn {
    fd: i64 = -1,
    accepted_ms: i64 = 0,
}

fn serve_connection(db: const kboot_orm::Db&, cfg: const ControlServerCfg&, fd: i64, raw: u8[>..]&) {
    let _ = net::set_timeout(fd, 500, 3000);
    raw.clear();
    var hend: i64 = -1;
    var clen: i64 = 0;
    var too_large = false;
    let rstart = kboot_ddd::now_ms();
    while (kboot_ddd::now_ms() - rstart) < 5000 {
        let n = net::read(fd, raw, 16384);
        if n <= 0 { break; }
        if hend < 0 {
            hend = find_hdr_end(raw[..]);
            if hend >= 0 {
                clen = parse_clen(raw[..hend]);
                if clen > 1048576 { too_large = true; break; }
            } else if raw.len > 32768 {
                too_large = true;
                break;
            }
        }
        if raw.len > 1081344 { too_large = true; break; }
        if hend >= 0 && raw.len >= hend + 4 + clen { break; }
    }
    if too_large {
        send_http(fd, 413, "application/json", "{\"error\":\"request body too large\"}");
    } else if hend > 0 && raw.len < hend + 4 + clen {
        send_http(fd, 400, "application/json", "{\"error\":\"incomplete request body\"}");
    } else if hend > 0 {
        let nl = find(raw[..hend], "\r\n");
        let rline = if nl >= 0 { raw[..nl] } else { raw[..hend] };
        let hdr_block = if nl >= 0 && nl + 2 <= hend { raw[nl + 2..hend] } else { "" };
        let sp1 = find(rline, " ");
        if sp1 > 0 {
            let method = rline[..sp1];
            let rest = rline[sp1 + 1..];
            let sp2 = find(rest, " ");
            let target = if sp2 > 0 { rest[..sp2] } else { rest };
            let body = if hend + 4 + clen <= raw.len { raw[hend + 4..hend + 4 + clen] } else { raw[hend + 4..] };
            handle_request(db, cfg, hdr_block, method, target, body, fd);
        }
    }
}

thread_fn control_api_worker(cfg: ControlServerCfg, listen_fd: i64) {
    var db, oerr = state_store::open_and_migrate(cfg.db_path[..]);
    if kboot_ddd::is_err(oerr) {
        net::close(listen_fd);
        return;
    }
    defer kboot_orm::db_close(db);
    defer net::close(listen_fd);

    var raw: u8[>..] = [];
    // Track accepted connections so idle browser preconnect sockets never head-of-line block real requests.
    var pending: PendingConn[>..] = [];
    while !is_cancelled() && (cfg.cancel_slot < 0 || !cancel_slot_get(cfg.cancel_slot)) {
        for accept_i in 8 {
            let wait_ms: i32 = if accept_i == 0 && pending.len == 0 { 50 } else { 0 };
            let fd = net::accept(listen_fd, wait_ms);
            if fd <= 0 { break; }
            let now_acc = kboot_ddd::now_ms();
            if pending.len >= 16 {
                var oldest: i64 = 0;
                for j in 1..pending.len {
                    if pending[j].accepted_ms < pending[oldest].accepted_ms { oldest = j; }
                }
                net::close(pending[oldest].fd);
                pending[oldest] = PendingConn { fd: fd, accepted_ms: now_acc };
            } else {
                pending.push(PendingConn { fd: fd, accepted_ms: now_acc });
            }
        }

        var served_any = false;
        let now = kboot_ddd::now_ms();
        var i: i64 = 0;
        while i < pending.len {
            let p = net::poll_read(pending[i].fd, 0);
            if p > 0 {
                let cfd = pending[i].fd;
                let last = pending.len - 1;
                if i < last { pending[i] = pending[last]; }
                let _ = pending.pop();
                serve_connection(db, cfg, cfd, raw);
                net::close(cfd);
                served_any = true;
            } else if p < 0 || (now - pending[i].accepted_ms) >= 2500 {
                net::close(pending[i].fd);
                let last = pending.len - 1;
                if i < last { pending[i] = pending[last]; }
                let _ = pending.pop();
            } else {
                i += 1;
            }
        }
        if !served_any && pending.len > 0 {
            sleep_ms(5);
        }
    }
    for k in pending.len {
        net::close(pending[k].fd);
    }
}

fn start_with_k3s(host: const u8[:], port: i32, db_path: const u8[:],
                  base_dir: const u8[:], kubectl_bin: const u8[:], kubeconfig: const u8[:],
                  srv: RunningControlApi&) -> bool {
    let eff_h = if host.len > 0 { host } else { "127.0.0.1" };
    let lfd = net::listen_tcp(eff_h, port);
    if lfd <= 0 { return false; }
    let cslot = cancel_slot_alloc();
    let cfg = ControlServerCfg {
        host: kboot_ddd::clip(eff_h, 63),
        port: port,
        db_path: kboot_ddd::clip(db_path, 255),
        cancel_slot: cslot,
        k3s_target: k3s_admin::K3sTarget {
            base_dir: kboot_ddd::clip(base_dir, 255),
            kubectl_bin: kboot_ddd::clip(kubectl_bin, 255),
            kubeconfig: kboot_ddd::clip(kubeconfig, 255),
            ..
        },
    };
    let tid = thread_spawn(control_api_worker, cfg, lfd);
    srv.host = kboot_ddd::clip(eff_h, 63);
    srv.port = port;
    srv.listen_fd = lfd;
    srv.cancel_slot = cslot;
    srv.thread_id = tid;
    srv.active = true;
    return true;
}

fn start(host: const u8[:], port: i32, db_path: const u8[:], srv: RunningControlApi&) -> bool {
    return start_with_k3s(host, port, db_path, "", "", "", srv);
}

fn start_console_mode(host: const u8[:], port: i32, base_dir: const u8[:], ui_mode: i32, srv: RunningControlApi&) -> bool {
    let eff_h = if host.len > 0 { host } else { "127.0.0.1" };
    let lfd = net::listen_tcp(eff_h, port);
    if lfd <= 0 { return false; }
    var db_p: u8[>..] = [];
    build_store::resolve_build_db_path(db_p);
    var bdb, berr = build_store::open_build_db_at(db_p[..]);
    if kboot_ddd::is_err(berr) {
        net::close(lfd);
        return false;
    }
    let recovered = build_store::recover_interrupted_runs(bdb);
    kboot_orm::db_close(bdb);
    if recovered < 0 {
        net::close(lfd);
        return false;
    }
    let cslot = cancel_slot_alloc();
    if cslot < 0 {
        net::close(lfd);
        return false;
    }
    let cfg = ControlServerCfg {
        host: kboot_ddd::clip(eff_h, 63),
        port: port,
        db_path: ":memory:",
        cancel_slot: cslot,
        default_ui_mode: ui_mode,
        k3s_target: k3s_admin::K3sTarget {
            base_dir: kboot_ddd::clip(base_dir, 255),
            ..
        },
    };
    let tid = thread_spawn(control_api_worker, cfg, lfd);
    srv.host = kboot_ddd::clip(eff_h, 63);
    srv.port = port;
    srv.listen_fd = lfd;
    srv.cancel_slot = cslot;
    srv.thread_id = tid;
    srv.active = true;
    return true;
}

fn start_dev_console(host: const u8[:], port: i32, base_dir: const u8[:], srv: RunningControlApi&) -> bool {
    return start_console_mode(host, port, base_dir, UI_MODE_DEV, srv);
}

fn start_build_console(host: const u8[:], port: i32, base_dir: const u8[:], srv: RunningControlApi&) -> bool {
    return start_console_mode(host, port, base_dir, UI_MODE_CONSOLE, srv);
}

fn start_diff_console(host: const u8[:], port: i32, base_dir: const u8[:], srv: RunningControlApi&) -> bool {
    return start_console_mode(host, port, base_dir, UI_MODE_DIFF, srv);
}

fn stop(srv: RunningControlApi&) {
    if !srv.active { return; }
    if srv.cancel_slot >= 0 { cancel_slot_set(srv.cancel_slot); }
    if srv.thread_id > 0 { let _ = thread_wait(srv.thread_id); }
    if srv.cancel_slot >= 0 { cancel_slot_free(srv.cancel_slot); }
    srv.active = false;
    srv.thread_id = -1;
    srv.cancel_slot = -1;
    srv.listen_fd = -1;
}
