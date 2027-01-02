// Infrastructure Layer: Pure-K KMobile Studio Process Bridge, Loopback HTTP/MCP Client,
// and Session/Takeover-Aware JSON-RPC 2.0 Proxy.
// Zero copied kmobile source code; delegates strictly to the `kmobile` binary over
// loopback HTTP (`127.0.0.1` only) or stdio MCP without ever touching `X-Studio-Token`.

namespace mobile_studio_bridge;

import std;
import os;
import net;
import json;
import kboot_ddd;
import src.domain.mobile_studio_ctx;
import .env_manager;
import .k3s_admin;
import .process_guard;

// Discover `kmobile` executable in strict priority order:
//   1. KMOBILE_BIN env var
//   2. Sibling /Volumes/GXF-Q-8T/kense/kmobile/build/kmobile or ../kmobile/build/kmobile
//   3. PATH lookup
fn resolve_kmobile_bin(out: u8[>..]&) -> bool {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KMOBILE_BIN", env_p) && env_p.len > 0 && file_exists(env_p[..]) {
        out.append(env_p[..]);
        return true;
    }
    let abs_sib = "/Volumes/GXF-Q-8T/kense/kmobile/build/kmobile";
    if file_exists(abs_sib) {
        out.append(abs_sib);
        return true;
    }
    let rel_sib = "../kmobile/build/kmobile";
    if file_exists(rel_sib) {
        out.append(rel_sib);
        return true;
    }
    if env_manager::find_bin("kmobile", out) && out.len > 0 {
        return true;
    }
    return false;
}

// Loopback-only HTTP/1.1 request to 127.0.0.1:<port>. Never attaches X-Studio-Token.
fn http_loopback_request(port: i32, method: const u8[:], path: const u8[:], body: const u8[:],
                         status_out: i32&, resp_body_out: u8[>..]&, timeout_ms: i32 = 15000) -> bool {
    status_out = 0;
    if !mobile_studio_ctx::valid_loopback_port(port) { return false; }
    let fd = net::connect_tcp("127.0.0.1", port, 3000);
    if fd < 0 { return false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, timeout_ms, timeout_ms);

    var req: u8[>..] = [];
    format(req, method, " ", path, " HTTP/1.1\r\nHost: 127.0.0.1:", port,
           "\r\nAccept: application/json\r\nConnection: close\r\n");
    if body.len > 0 {
        format(req, "Content-Type: application/json\r\nContent-Length: ", body.len, "\r\n");
    }
    req.append("\r\n");
    if body.len > 0 { req.append(body); }

    var off: i64 = 0;
    while off < req.len {
        let n = net::write(fd, req[off..]);
        if n <= 0 { return false; }
        off += n;
    }

    var raw: u8[>..] = [];
    while raw.len < 8388608 {
        let n = net::read(fd, raw, 32768);
        if n <= 0 { break; }
    }
    let sep = find(raw[..], "\r\n\r\n");
    if sep < 0 { return false; }
    let hdr = raw[..sep];
    let sp1 = find(hdr, " ");
    if sp1 < 0 || sp1 + 4 > hdr.len { return false; }
    let code, ok = parse_int(hdr[sp1 + 1..sp1 + 4]);
    if !ok { return false; }
    status_out = code as! i32;
    resp_body_out.append(raw[sep + 4..]);
    return true;
}

fn probe_studio_health(port: i32) -> bool {
    var st: i32 = 0;
    var body: u8[>..] = [];
    if !http_loopback_request(port, "GET", "/health", "", st, body, 2000) {
        return false;
    }
    return st == 200 && find(body[..], "\"ok\":true") >= 0;
}

fn post_mcp_jsonrpc(port: i32, jsonrpc_body: const u8[:], resp_body_out: u8[>..]&) -> i32 {
    var st: i32 = 0;
    if !http_loopback_request(port, "POST", "/mcp", jsonrpc_body, st, resp_body_out, 30000) {
        return -1;
    }
    return st;
}

// Probe an externally configured KMobile Studio URL (`KACT_MOBILE_STUDIO_URL`), strictly loopback-only.
fn probe_configured_studio(studio_url_out: u8[>..]&, mcp_url_out: u8[>..]&, port_out: i32&) -> bool {
    studio_url_out.clear();
    mcp_url_out.clear();
    port_out = 0;
    var env_u: u8[>..] = [];
    if !env("KACT_MOBILE_STUDIO_URL", env_u) || env_u.len == 0 {
        return false;
    }
    var p: i32 = 0;
    var path: u8[>..] = [];
    if !mobile_studio_ctx::parse_loopback_url(env_u[..], p, path) {
        return false;
    }
    if !probe_studio_health(p) {
        return false;
    }
    port_out = p;
    format(studio_url_out, "http://127.0.0.1:", p, "/");
    format(mcp_url_out, "http://127.0.0.1:", p, "/mcp");
    return true;
}

fn format_id_raw(id_node: json::Node?, out: u8[>..]&) {
    out.clear();
    let i_val, has_i = json::as_i64(id_node);
    if has_i { json::format_int(out, i_val); return; }
    let s_val, has_s = json::as_string(id_node);
    if has_s { json::format_string(out, s_val); return; }
    out.append("null");
}

fn format_mcp_tool_reply(id_raw: const u8[:], is_error: bool, text_json: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("{\"jsonrpc\":\"2.0\",\"id\":");
    out.append(id_raw);
    out.append(",\"result\":{\"isError\":");
    out.append(if is_error { "true" } else { "false" });
    out.append(",\"content\":[{\"type\":\"text\",\"text\":");
    json::format_string(out, text_json);
    out.append("}]}}");
}

// Refresh local session cache from live `sessions` MCP tool (read-only, agent=true).
fn refresh_sessions_from_studio(port: i32, cache: mobile_studio_ctx::StudioSessionCache&) -> bool {
    let req = "{\"jsonrpc\":\"2.0\",\"id\":0,\"method\":\"tools/call\",\"params\":{\"name\":\"sessions\",\"arguments\":{}}}";
    var resp: u8[>..] = [];
    let st = post_mcp_jsonrpc(port, req, resp);
    if st != 200 { return false; }

    var rnodes: json::Node[>..] = [];
    var rbuf: u8[>..] = [];
    let rroot, rerr = json::parse(resp[..], rnodes, rbuf);
    if rerr.len > 0 || !rroot { return false; }
    let res = json::member(rroot, "result");
    let content = json::member(res, "content");
    if !content || !content.first { return false; }
    let first = content.first;
    let txt, has_txt = json::as_string(json::member(first, "text"));
    if !has_txt { return false; }

    var pnodes: json::Node[>..] = [];
    var pbuf: u8[>..] = [];
    let proot, perr = json::parse(txt, pnodes, pbuf);
    if perr.len > 0 || !proot { return false; }
    let sess_arr = json::member(proot, "sessions");
    // Mark all currently active entries stale before syncing live list
    for i in cache.entries.len {
        if cache.entries[i].active {
            cache.entries[i].stale = true;
            cache.entries[i].manual_held = false;
        }
    }
    if sess_arr {
        var guard_i: i64 = 0;
        var item: json::Node? = sess_arr.first;
        while item && guard_i < 64 {
            let tgt, has_t = json::as_string(json::member(item, "target"));
            let sid, has_s = json::as_i64(json::member(item, "session"));
            let owned_v, _ = json::as_bool(json::member(item, "owned"));
            let held_v, _ = json::as_bool(json::member(item, "held"));
            if has_t && has_s && sid > 0 {
                mobile_studio_ctx::cache_sync_session(cache, tgt, sid, owned_v, held_v);
            }
            item .= item.next;
            guard_i += 1;
        }
    }
    return true;
}

// Inject `"session": <sid>` into the raw JSON-RPC request's `"arguments":{...}` when caller omitted it.
fn inject_session_into_jsonrpc(raw: const u8[:], sid: i64, out: u8[>..]&) -> bool {
    if sid <= 0 { out.append(raw); return false; }
    let aidx = find(raw, "\"arguments\"");
    if aidx < 0 { out.append(raw); return false; }
    let bidx = find(raw[aidx..], "{");
    if bidx < 0 { out.append(raw); return false; }
    let brace_pos = aidx + bidx;
    // Check if next non-space char is '}' (empty object)
    var p = brace_pos + 1;
    while p < raw.len && (raw[p] == ' ' || raw[p] == '\t' || raw[p] == '\r' || raw[p] == '\n') { p += 1; }
    out.append(raw[..brace_pos + 1]);
    format(out, "\"session\":", sid);
    if p < raw.len && raw[p] != '}' {
        out.push(',');
    }
    out.append(raw[brace_pos + 1..]);
    return true;
}

// Update local session cache by inspecting the MCP tool call response.
fn sync_cache_from_mcp_reply(port: i32, tool_name: const u8[:], target: const u8[:],
                             reply_raw: const u8[:], cache: mobile_studio_ctx::StudioSessionCache&) {
    var rnodes: json::Node[>..] = [];
    var rbuf: u8[>..] = [];
    let rroot, rerr = json::parse(reply_raw, rnodes, rbuf);
    if rerr.len > 0 || !rroot { return; }
    let res = json::member(rroot, "result");
    let is_err, _ = json::as_bool(json::member(res, "isError"));
    let content = json::member(res, "content");
    if !content || !content.first { return; }
    let first = content.first;
    let ctype, _ = json::as_string(json::member(first, "type"));
    if ctype != "text" { return; }
    let txt, has_txt = json::as_string(json::member(first, "text"));
    if !has_txt { return; }

    var pnodes: json::Node[>..] = [];
    var pbuf: u8[>..] = [];
    let proot, perr = json::parse(txt, pnodes, pbuf);
    if perr.len > 0 || !proot { return; }

    if is_err {
        let ecode, has_e = json::as_string(json::member(proot, "error"));
        if has_e {
            let act = mobile_studio_ctx::apply_mcp_error(cache, target, ecode);
            if act == mobile_studio_ctx::ERR_ACTION_INVALIDATE_STALE {
                // Immediately refresh live sessions so stale session IDs are never reused
                let _ = refresh_sessions_from_studio(port, cache);
            }
        }
        return;
    }

    if tool_name == "start_android" || tool_name == "start_ios" || tool_name == "start_native" {
        let tgt, has_t = json::as_string(json::member(proot, "target"));
        let sid, has_s = json::as_i64(json::member(proot, "session"));
        let owned_v, has_o = json::as_bool(json::member(proot, "owned"));
        let eff_tgt = if has_t && tgt.len > 0 { tgt } else { target };
        if eff_tgt.len > 0 && has_s && sid > 0 {
            let _ = mobile_studio_ctx::cache_record_start(cache, eff_tgt, sid, if has_o { owned_v } else { true });
        }
    } else if tool_name == "start_group" {
        let results = json::member(proot, "results");
        if results {
            var guard_i: i64 = 0;
            var item: json::Node? = results.first;
            while item && guard_i < 64 {
                let tgt, has_t = json::as_string(json::member(item, "target"));
                let sid, has_s = json::as_i64(json::member(item, "session"));
                let owned_v, has_o = json::as_bool(json::member(item, "owned"));
                if has_t && has_s && sid > 0 {
                    let _ = mobile_studio_ctx::cache_record_start(cache, tgt, sid, if has_o { owned_v } else { true });
                }
                item .= item.next;
                guard_i += 1;
            }
        }
    } else if tool_name == "sessions" {
        let sess_arr = json::member(proot, "sessions");
        if sess_arr {
            var item = sess_arr.first;
            while item {
                let tgt, has_t = json::as_string(json::member(item, "target"));
                let sid, has_s = json::as_i64(json::member(item, "session"));
                let owned_v, _ = json::as_bool(json::member(item, "owned"));
                let held_v, _ = json::as_bool(json::member(item, "held"));
                if has_t && has_s && sid > 0 {
                    mobile_studio_ctx::cache_sync_session(cache, tgt, sid, owned_v, held_v);
                }
                item .= item.next;
            }
        }
    } else if tool_name == "stop" {
        if target.len > 0 {
            mobile_studio_ctx::cache_remove(cache, target);
        }
    }
}

// Proxy a single JSON-RPC 2.0 line to a running loopback KMobile Studio `/mcp` endpoint
// while enforcing privilege separation, human takeover graceful pause, and stale-session invalidation.
fn proxy_mcp_jsonrpc_line(port: i32, raw_line: const u8[:],
                          cache: mobile_studio_ctx::StudioSessionCache&,
                          reply_out: u8[>..]&) -> bool {
    reply_out.clear();
    let trimmed = trim(raw_line);
    if trimmed.len == 0 { return false; }

    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, jerr = json::parse(trimmed, nodes, jbuf);
    if jerr.len > 0 || !root {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}");
        return true;
    }

    var id_raw: u8[>..] = [];
    format_id_raw(json::member(root, "id"), id_raw);
    let method, _ = json::as_string(json::member(root, "method"));

    if method == "notifications/initialized" || method == "notifications/cancelled" {
        return false;
    }

    if method != "tools/call" {
        let st = post_mcp_jsonrpc(port, trimmed, reply_out);
        if st != 200 {
            reply_out.clear();
            format(reply_out, "{\"jsonrpc\":\"2.0\",\"id\":", id_raw[..],
                   ",\"error\":{\"code\":-32000,\"message\":\"kmobile studio loopback /mcp unreachable\"}}");
        }
        return true;
    }

    let params = json::member(root, "params");
    let tname_s, _ = json::as_string(json::member(params, "name"));
    let targs = json::member(params, "arguments");
    let target_s, _ = json::as_string(json::member(targs, "target"));
    let explicit_sid, has_explicit_sid = json::as_i64(json::member(targs, "session"));
    let tname_b = kboot_ddd::clip(tname_s, 63);
    let target_b = kboot_ddd::clip(target_s, 63);

    var cached_sid: i64 = 0;
    var decision = mobile_studio_ctx::check_tool_dispatch(cache, tname_b[..], target_b[..], cached_sid);

    // 1. Strict privilege separation: agent may never invoke take_over / hand_back.
    if decision == mobile_studio_ctx::DISPATCH_DENY_FORBIDDEN {
        format_mcp_tool_reply(id_raw[..], true,
            "{\"ok\":false,\"error\":\"forbidden_for_agent\",\"message\":\"kact agent cannot invoke user-only takeover controls\"}",
            reply_out);
        return true;
    }

    // 2. Human takeover pause: check live `sessions` once to detect Hand Back; if still held, pause write gracefully.
    if decision == mobile_studio_ctx::DISPATCH_PAUSED_MANUAL {
        let _ = refresh_sessions_from_studio(port, cache);
        decision = mobile_studio_ctx::check_tool_dispatch(cache, tname_b[..], target_b[..], cached_sid);
        if decision == mobile_studio_ctx::DISPATCH_PAUSED_MANUAL {
            var pmsg: u8[>..] = [];
            pmsg.append("{\"ok\":false,\"error\":\"manual_control\",\"paused\":true,\"target\":");
            json::format_string(pmsg, target_b[..]);
            pmsg.append(",\"message\":\"Device is under human takeover; write paused until Hand Back (read-only screenshot/snapshot and other unlocked devices remain available)\"}");
            format_mcp_tool_reply(id_raw[..], true, pmsg[..], reply_out);
            return true;
        }
    }

    // 3. Stale session cache: refresh live sessions first; if caller passed an explicit stale session, reject immediately.
    if decision == mobile_studio_ctx::DISPATCH_REFRESH_STALE {
        let _ = refresh_sessions_from_studio(port, cache);
        decision = mobile_studio_ctx::check_tool_dispatch(cache, tname_b[..], target_b[..], cached_sid);
        if has_explicit_sid && explicit_sid > 0 && cached_sid > 0 && explicit_sid != cached_sid {
            var smsg: u8[>..] = [];
            smsg.append("{\"ok\":false,\"error\":\"stale_session\",\"target\":");
            json::format_string(smsg, target_b[..]);
            format(smsg, ",\"providedSession\":", explicit_sid, ",\"currentSession\":", cached_sid,
                   ",\"message\":\"Local session cache invalidated; query sessions and retry with current session ID\"}");
            format_mcp_tool_reply(id_raw[..], true, smsg[..], reply_out);
            return true;
        }
    }

    // 4. Explicit session binding: if caller omitted session on a session-bound tool, inject our tracked session ID.
    var send_body: u8[>..] = [];
    if !has_explicit_sid && cached_sid > 0 && mobile_studio_ctx::is_session_bound_tool(tname_b[..]) {
        let _ = inject_session_into_jsonrpc(trimmed, cached_sid, send_body);
    } else {
        send_body.append(trimmed);
    }

    var resp_tmp: u8[>..] = [];
    let st = post_mcp_jsonrpc(port, send_body[..], resp_tmp);
    if st != 200 {
        format(reply_out, "{\"jsonrpc\":\"2.0\",\"id\":", id_raw[..],
               ",\"error\":{\"code\":-32000,\"message\":\"kmobile studio loopback /mcp request failed\"}}");
        return true;
    }

    sync_cache_from_mcp_reply(port, tname_b[..], target_b[..], resp_tmp[..], cache);
    reply_out.append(resp_tmp[..]);
    return true;
}

fn run_inherited_child(argv: const u8[:]) -> i32 {
    install_cancel_handlers();
    let h = proc_spawn_ex(argv, "", "", false, "", false, false);
    if h < 0 { return 1; }
    while !is_cancelled() {
        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 {
            let rc = proc_wait(h);
            proc_close(h);
            return rc;
        }
    }
    return stop_owned_studio_child(h);
}

// Gracefully stop an owned `kmobile studio` child: forward SIGINT (2) first so kmobile reaps ONLY owned simulators.
fn stop_owned_studio_child(h: i64) -> i32 {
    if h < 0 { return 0; }
    let _ = proc_kill(h, 2); // SIGINT -> triggers kmobile's owned-only cleanup
    var drain: u8[>..] = [];
    var exited = false;
    for _ in 200 { // up to 5s graceful shutdown
        drain.clear();
        let _ = proc_read_out(h, drain, 16384);
        let _ = proc_read_err(h, drain, 16384);
        let st = proc_poll(h, 25);
        if st < 0 || (st & 4) != 0 {
            exited = true;
            break;
        }
    }
    if !exited {
        return process_guard::terminate_and_reap(h, 0, 1500);
    }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

// `kact mobile studio [--dir DIR] [--port PORT] [--no-open] [--open] [--json]`
// Always starts `kmobile studio --no-open`, parses loopback URLs, verifies `/health`,
// emits structured preview link (never leaking X-Studio-Token), and cleanly forwards SIGINT/SIGTERM.
fn run_mobile_studio(args: const u8[:][:]) -> i32 {
    var dir: u8[..255] = "";
    var req_port: i32 = 0;
    var open_browser = false;
    var as_json = false;
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Launch KMobile Multi-Platform Simulator Studio managed by KAct (loopback-only).\n");
            write_stdout("Usage:\n  kact mobile studio [--dir DIR] [--port PORT] [--no-open] [--open] [--json]\n");
            return 0;
        }
        if (a == "--dir" || a == "-C") && i + 1 < args.len {
            dir = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        if a == "--port" && i + 1 < args.len {
            let v, ok = parse_int(args[i + 1]);
            if !ok || !mobile_studio_ctx::valid_requested_port(v as! i32) {
                write_stderr("kact mobile studio: invalid --port (must be 0 or 1024..65535)\n");
                return 1;
            }
            req_port = v as! i32;
            i += 2; continue;
        }
        if a == "--no-open" { open_browser = false; i += 1; continue; }
        if a == "--open" { open_browser = true; i += 1; continue; }
        if a == "--json" { as_json = true; i += 1; continue; }
        i += 1;
    }

    var bin: u8[>..] = [];
    if !resolve_kmobile_bin(bin) {
        write_stderr("kact mobile studio: kmobile binary not found (set KMOBILE_BIN or build ../kmobile/build/kmobile)\n");
        return 1;
    }

    install_cancel_handlers();
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, bin[..]);
    k3s_admin::push_arg(argv, "studio");
    if dir.len > 0 {
        k3s_admin::push_arg(argv, "--dir");
        k3s_admin::push_arg(argv, dir[..]);
    }
    if req_port > 0 {
        var ps: u8[>..] = [];
        format(ps, req_port);
        k3s_admin::push_arg(argv, "--port");
        k3s_admin::push_arg(argv, ps[..]);
    }
    // Always pass --no-open so kact owns preview presentation & loopback verification.
    k3s_admin::push_arg(argv, "--no-open");
    argv.push(0);

    let h = proc_spawn_ex(argv[..], "", "", false, "", true, true);
    if h < 0 {
        write_stderr("kact mobile studio: failed to spawn kmobile studio\n");
        return 1;
    }

    var out_buf: u8[>..] = [];
    var err_buf: u8[>..] = [];
    var parsed_port: i32 = 0;
    var studio_url: u8[>..] = [];
    var mcp_url: u8[>..] = [];
    var ready = false;
    var child_exited = false;
    let start_ms = kboot_ddd::now_ms();

    while !is_cancelled() && (kboot_ddd::now_ms() - start_ms) < 15000 {
        let _ = proc_read_out(h, out_buf, 16384);
        let _ = proc_read_err(h, err_buf, 16384);
        if parsed_port == 0 && out_buf.len > 0 {
            var pos: i64 = 0;
            while pos < out_buf.len {
                var nl = find(out_buf[pos..], "\n");
                let end = if nl < 0 { out_buf.len } else { pos + nl };
                let line = out_buf[pos..end];
                if mobile_studio_ctx::parse_studio_listening_line(line, parsed_port, studio_url, mcp_url) {
                    break;
                }
                if nl < 0 { break; }
                pos = end + 1;
            }
        }
        if parsed_port > 0 && probe_studio_health(parsed_port) {
            ready = true;
            break;
        }
        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 {
            child_exited = true;
            break;
        }
    }

    if !ready {
        let rc = if child_exited { let r = proc_wait(h); proc_close(h); r } else { stop_owned_studio_child(h) };
        if err_buf.len > 0 { write_stderr(err_buf[..]); }
        write_stderr("kact mobile studio: failed to verify loopback Studio /health readiness\n");
        return if rc != 0 { rc } else { 1 };
    }

    // Emit structured preview metadata (strictly loopback URLs, zero X-Studio-Token).
    var meta: u8[>..] = [];
    format(meta, "{\"ok\":true,\"service\":\"kact-mobile-studio\",\"studioUrl\":");
    json::format_string(meta, studio_url[..]);
    meta.append(",\"mcpUrl\":");
    json::format_string(meta, mcp_url[..]);
    var health_url: u8[>..] = [];
    format(health_url, "http://127.0.0.1:", parsed_port, "/health");
    meta.append(",\"healthUrl\":");
    json::format_string(meta, health_url[..]);
    format(meta, ",\"port\":", parsed_port, ",\"ready\":true}\n");
    write_stdout(meta[..]);
    if !as_json {
        write_stdout(str("Preview (Side-by-Side Grid & Human Take Over): ", studio_url[..], "\n")[..]);
        write_stdout(str("Agent MCP Endpoint (agent-scoped):             ", mcp_url[..], "\n")[..]);
        write_stdout("Press Ctrl+C to stop KAct-owned KMobile Studio cleanly.\n");
    }
    flush_stdout();

    var headless: u8[>..] = [];
    let is_headless = env("KACT_HEADLESS", headless) && headless.len > 0 && headless[..] != "0";
    if open_browser && !is_headless {
        var open_args: u8[>..] = [];
        k3s_admin::push_arg(open_args, "/usr/bin/open");
        k3s_admin::push_arg(open_args, studio_url[..]);
        open_args.push(0);
        let p = spawn(open_args[..], "/dev/null", "/dev/null", 3000);
        if p >= 0 { let _ = wait(p as! u64); child_close(p as! u64); }
    }

    // Supervise child until SIGINT/SIGTERM or natural exit.
    var drain: u8[>..] = [];
    while !is_cancelled() {
        drain.clear();
        let _ = proc_read_out(h, drain, 16384);
        drain.clear();
        let _ = proc_read_err(h, drain, 16384);
        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 {
            let rc = proc_wait(h);
            proc_close(h);
            return rc;
        }
    }

    return stop_owned_studio_child(h);
}

// `kact mobile mcp [--url http://127.0.0.1:<port>/mcp] [--dir DIR]`
fn run_mobile_mcp(args: const u8[:][:]) -> i32 {
    var url: u8[..255] = "";
    var dir: u8[..255] = "";
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Run KMobile Studio MCP (JSON-RPC 2.0 over stdio or loopback HTTP proxy).\n");
            write_stdout("Usage:\n  kact mobile mcp [--url http://127.0.0.1:<port>/mcp] [--dir DIR]\n");
            return 0;
        }
        if a == "--url" && i + 1 < args.len {
            url = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        if (a == "--dir" || a == "-C") && i + 1 < args.len {
            dir = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        i += 1;
    }

    if url.len == 0 {
        var env_u: u8[>..] = [];
        if env("KACT_MOBILE_STUDIO_URL", env_u) && env_u.len > 0 {
            url = kboot_ddd::clip(env_u[..], 255);
        }
    }

    // Mode A: Proxy stdio JSON-RPC 2.0 to a running loopback Studio `/mcp` with full safety guards.
    if url.len > 0 {
        var port: i32 = 0;
        var path: u8[>..] = [];
        if !mobile_studio_ctx::parse_loopback_url(url[..], port, path) {
            write_stderr("kact mobile mcp: rejected non-loopback or unsafe Studio URL (only 127.0.0.1/localhost/::1 allowed)\n");
            return 1;
        }
        if !probe_studio_health(port) {
            write_stderr(str("kact mobile mcp: Studio loopback server not ready on 127.0.0.1:", port, "\n")[..]);
            return 1;
        }
        install_cancel_handlers();
        var cache = mobile_studio_ctx::StudioSessionCache { .. };
        let _ = refresh_sessions_from_studio(port, cache);

        var line: u8[>..] = [];
        var reply: u8[>..] = [];
        while !is_cancelled() {
            line.clear();
            if !read_line(line) { break; }
            if proxy_mcp_jsonrpc_line(port, line[..], cache, reply) {
                reply.push('\n');
                write_stdout(reply[..]);
                flush_stdout();
            }
        }
        return 0;
    }

    // Mode B: Direct stdio `kmobile studio mcp` passthrough (full 30+ tools, agent=true, owned-only cleanup).
    var bin: u8[>..] = [];
    if !resolve_kmobile_bin(bin) {
        write_stderr("kact mobile mcp: kmobile binary not found (set KMOBILE_BIN or build ../kmobile/build/kmobile)\n");
        return 1;
    }
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, bin[..]);
    k3s_admin::push_arg(argv, "studio");
    k3s_admin::push_arg(argv, "mcp");
    if dir.len > 0 {
        k3s_admin::push_arg(argv, "--dir");
        k3s_admin::push_arg(argv, dir[..]);
    }
    argv.push(0);
    return run_inherited_child(argv[..]);
}

// `kact mobile scenario <file.json> [--dir DIR] [--artifact-out PATH]`
fn run_mobile_scenario(args: const u8[:][:]) -> i32 {
    var file_path: u8[..255] = "";
    var dir: u8[..255] = "";
    var artifact_out: u8[..255] = "";
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Run a cross-platform KMobile Studio scenario and emit its JSON receipt.\n");
            write_stdout("Usage:\n  kact mobile scenario <scenario.json> [--dir DIR] [--artifact-out PATH]\n");
            return 0;
        }
        if (a == "--dir" || a == "-C") && i + 1 < args.len {
            dir = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        if a == "--artifact-out" && i + 1 < args.len {
            artifact_out = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        if file_path.len == 0 && !starts_with(a, "-") {
            file_path = kboot_ddd::clip(a, 255);
        }
        i += 1;
    }
    if file_path.len == 0 {
        write_stderr("kact mobile scenario: missing <scenario.json> path\n");
        return 1;
    }
    var bin: u8[>..] = [];
    if !resolve_kmobile_bin(bin) {
        write_stderr("kact mobile scenario: kmobile binary not found (set KMOBILE_BIN or build ../kmobile/build/kmobile)\n");
        return 1;
    }

    var extra: u8[>..] = [];
    k3s_admin::push_arg(extra, "studio");
    k3s_admin::push_arg(extra, "scenario");
    k3s_admin::push_arg(extra, file_path[..]);
    if dir.len > 0 {
        k3s_admin::push_arg(extra, "--dir");
        k3s_admin::push_arg(extra, dir[..]);
    }
    var so: u8[>..] = [];
    var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(bin[..], extra[..], "", so, se, 300000);
    if so.len > 0 {
        write_stdout(so[..]);
        if artifact_out.len > 0 {
            let _ = write_file(artifact_out[..], so[..]);
        }
    }
    if se.len > 0 {
        write_stderr(se[..]);
    }
    return rc;
}

// Unified dispatcher for `kact mobile <subcommand> ...`
fn run_mobile_cli(args: const u8[:][:]) -> i32 {
    if args.len == 0 || args[0] == "-h" || args[0] == "--help" {
        write_stdout("KAct Mobile Simulator Orchestrator (delegates to Enterprise GA `kmobile`)\n\n");
        write_stdout("Usage:\n");
        write_stdout("  kact mobile studio [--dir DIR] [--port PORT] [--no-open] [--open] [--json]\n");
        write_stdout("  kact mobile mcp [--url http://127.0.0.1:<port>/mcp] [--dir DIR]\n");
        write_stdout("  kact mobile scenario <file.json> [--dir DIR] [--artifact-out PATH]\n");
        return 0;
    }
    if args[0] == "studio" { return run_mobile_studio(args[1..]); }
    if args[0] == "mcp" { return run_mobile_mcp(args[1..]); }
    if args[0] == "scenario" { return run_mobile_scenario(args[1..]); }

    // Passthrough any other kmobile subcommand with exit-code preservation
    var bin: u8[>..] = [];
    if !resolve_kmobile_bin(bin) {
        write_stderr("kact mobile: kmobile binary not found (set KMOBILE_BIN or build ../kmobile/build/kmobile)\n");
        return 1;
    }
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, bin[..]);
    for i in args.len { k3s_admin::push_arg(argv, args[i]); }
    argv.push(0);
    return run_inherited_child(argv[..]);
}
