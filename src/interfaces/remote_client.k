// Interfaces Layer: Remote HTTP Client for Tilt-equivalent CLI control commands
// Talks to a running `kact up` Control API (default http://127.0.0.1:10350).

namespace remote_client;

import std;
import os;
import net;
import json;
import kboot_ddd;
import kcli;
import src.krun_rt;
import src.infrastructure.kcl_loader;
import src.infrastructure.k8s_adapter;
import src.infrastructure.krun_builder;
import src.domain.workspace_ctx;
import src.domain.scheduler_ctx;

fn http_call(host: const u8[:], port: i32, method: const u8[:], path: const u8[:],
             body: const u8[:], resp_body_out: u8[>..]&) -> i32 {
    resp_body_out.clear();
    for c in path {
        if c == '\r' || c == '\n' || c == ' ' || c == '\t' { return -1; }
    }
    let eff_h = if host.len > 0 { host } else { "127.0.0.1" };
    let fd = net::connect_tcp(eff_h, port, 3000);
    if fd <= 0 { return -1; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, 5000, 3000);

    var req: u8[>..] = [];
    format(req, method, " ", path, " HTTP/1.1\r\nHost: ", eff_h, ":", port, "\r\nX-Kact-Control: 1\r\nConnection: close\r\n");
    if method == "POST" || body.len > 0 {
        format(req, "Content-Type: application/json\r\nContent-Length: ", body.len, "\r\n");
    }
    req.append("\r\n");
    if body.len > 0 { req.append(body); }

    var off: i64 = 0;
    while off < req.len {
        let n = net::write(fd, req[off..]);
        if n <= 0 { return -1; }
        off += n;
    }

    var raw: u8[>..] = [];
    for _ in 512 {
        let n = net::read(fd, raw, 16384);
        if n <= 0 { break; }
    }
    let sep = find(raw[..], "\r\n\r\n");
    if sep < 0 { return -1; }
    let sp = find(raw[..sep], " ");
    var status: i32 = 0;
    if sp > 0 && sp + 4 <= sep {
        let v, ok = parse_int(raw[sp + 1..sp + 4]);
        if ok { status = v as! i32; }
    }
    resp_body_out.append(raw[sep + 4..]);
    return status;
}

fn post_control(host: const u8[:], port: i32, action: const u8[:], name: const u8[:], force: bool, args_str: const u8[:]) -> i32 {
    var payload: u8[>..] = [];
    payload.append("{\"name\":");
    json::format_string(payload, name);
    format(payload, ",\"force\":", if force { "true" } else { "false" });
    if args_str.len > 0 {
        payload.append(",\"args\":");
        json::format_string(payload, args_str);
    }
    payload.push('}');
    var resp: u8[>..] = [];
    let sc = http_call(host, port, "POST", str("/api/control/", action)[..], payload[..], resp);
    if sc < 0 {
        write_stderr(str("kact ", action, ": cannot connect to kact dev control API at http://", host, ":", port, "\n"));
        return 1;
    }
    if sc != 200 {
        write_stderr(str("kact ", action, ": server returned HTTP ", sc, ": ", resp[..], "\n"));
        return 1;
    }
    if name.len > 0 {
        write_stdout(str("kact ", action, " ", name, ": ok\n"));
    } else {
        write_stdout(str("kact ", action, ": ok\n"));
    }
    return 0;
}

fn cmd_get(ctx: kcli::Context&, host: const u8[:], port: i32, kind_arg: const u8[:], name_arg: const u8[:], output_fmt: const u8[:]) -> i32 {
    var path: u8[>..] = [];
    if kind_arg == "uisession" || kind_arg == "uisessions" || kind_arg == "session" {
        path.append("/api/v1alpha1/uisessions");
    } else if name_arg.len > 0 {
        format(path, "/api/v1alpha1/uiresources/", name_arg);
    } else {
        path.append("/api/v1alpha1/uiresources");
    }
    var body: u8[>..] = [];
    let sc = http_call(host, port, "GET", path[..], "", body);
    if sc < 0 {
        kcli::ctx_write_err(ctx, str("kact get: cannot connect to control API at http://", host, ":", port, "\n"));
        kcli::ctx_flush(ctx);
        return 1;
    }
    if sc != 200 {
        kcli::ctx_write_err(ctx, str("kact get: HTTP ", sc, " ", body[..], "\n"));
        kcli::ctx_flush(ctx);
        return 1;
    }
    if output_fmt == "json" || kind_arg == "uisession" || kind_arg == "uisessions" || kind_arg == "session" {
        kcli::ctx_write_out(ctx, body[..]);
        kcli::ctx_write_out(ctx, "\n");
        kcli::ctx_flush(ctx);
        return 0;
    }

    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, perr = json::parse(body[..], nodes, jbuf);
    if perr.len > 0 || !root {
        kcli::ctx_write_out(ctx, body[..]);
        kcli::ctx_write_out(ctx, "\n");
        kcli::ctx_flush(ctx);
        return 0;
    }

    var t = kcli::Table { .. };
    let hdrs: (const u8[:])[7] = ["NAME", "KIND", "UPDATE", "RUNTIME", "MODE", "POD / IP", "DURATION"];
    kcli::table_init(t, hdrs[..]);

    let items = json::member(root, "items");
    if items {
        var cur .= items.first;
        while cur {
            let nm, _ = json::as_string(json::member(cur, "name"));
            let kd, _ = json::as_string(json::member(cur, "kind"));
            let us, _ = json::as_string(json::member(cur, "updateStatus"));
            let rs, _ = json::as_string(json::member(cur, "runtimeStatus"));
            let bm, _ = json::as_string(json::member(cur, "lastBuildMode"));
            let pn, _ = json::as_string(json::member(cur, "podName"));
            let pi, _ = json::as_string(json::member(cur, "podIP"));
            let dis, _ = json::as_bool(json::member(cur, "disabled"));
            let dur, _ = json::as_i64(json::member(cur, "lastDurationMs"));
            let pip_s = if pn.len > 0 { str(pn, " (", pi, ")") } else { str("-") };
            let dur_s = str(dur, "ms");
            let row: (const u8[:])[7] = [
                nm,
                kd,
                if dis { "disabled" } else { us },
                if dis { "disabled" } else { rs },
                bm,
                pip_s[..],
                dur_s[..],
            ];
            kcli::table_add_row(t, row[..]);
            cur .= cur.next;
        }
    } else {
        let nm, _ = json::as_string(json::member(root, "name"));
        let kd, _ = json::as_string(json::member(root, "kind"));
        let us, _ = json::as_string(json::member(root, "updateStatus"));
        let rs, _ = json::as_string(json::member(root, "runtimeStatus"));
        let bm, _ = json::as_string(json::member(root, "lastBuildMode"));
        let pn, _ = json::as_string(json::member(root, "podName"));
        let dur, _ = json::as_i64(json::member(root, "lastDurationMs"));
        let dur_s = str(dur, "ms");
        let row: (const u8[:])[7] = [nm, kd, us, rs, bm, if pn.len > 0 { pn } else { "-" }, dur_s[..]];
        kcli::table_add_row(t, row[..]);
    }
    kcli::table_render(t, ctx);
    kcli::ctx_flush(ctx);
    return 0;
}

fn cmd_logs(host: const u8[:], port: i32, resource: const u8[:], follow: bool) -> i32 {
    var last_seq: i64 = 0;
    while !is_cancelled() {
        var path: u8[>..] = [];
        format(path, "/api/control/logs?after=", last_seq, "&limit=200");
        if resource.len > 0 {
            format(path, "&resource=", resource);
        }
        var body: u8[>..] = [];
        let sc = http_call(host, port, "GET", path[..], "", body);
        if sc < 0 {
            write_stderr(str("kact logs: cannot connect to control API at http://", host, ":", port, "\n"));
            return 1;
        }
        var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
        let root, perr = json::parse(body[..], nodes, jbuf);
        if perr.len == 0 && root {
            let logs = json::member(root, "logs");
            if logs {
                var cur .= logs.first;
                while cur {
                    let seq, _ = json::as_i64(json::member(cur, "seq"));
                    let rn, _ = json::as_string(json::member(cur, "resource"));
                    let ln, _ = json::as_string(json::member(cur, "line"));
                    if seq > last_seq { last_seq = seq; }
                    write_stdout(str("[", rn, "] ", ln, "\n"));
                    cur .= cur.next;
                }
                flush_stdout();
            }
        }
        if !follow { break; }
        sleep_ms(300);
    }
    return 0;
}

fn cmd_wait(host: const u8[:], port: i32, target_res: const u8[:], timeout_sec: i32) -> i32 {
    let start = kboot_ddd::now_ms();
    let lim_ms: i64 = (if timeout_sec > 0 { timeout_sec } else { 120 }) * 1000;
    while !is_cancelled() {
        var body: u8[>..] = [];
        let sc = http_call(host, port, "GET", "/api/v1alpha1/uiresources", "", body);
        if sc == 200 {
            var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
            let root, perr = json::parse(body[..], nodes, jbuf);
            if perr.len == 0 && root {
                let items = json::member(root, "items");
                if items {
                    var matched = 0;
                    var all_ok = true;
                    var any_err = false;
                    var cur .= items.first;
                    while cur {
                        let nm, _ = json::as_string(json::member(cur, "name"));
                        let dis, _ = json::as_bool(json::member(cur, "disabled"));
                        let us, _ = json::as_string(json::member(cur, "updateStatus"));
                        let rs, _ = json::as_string(json::member(cur, "runtimeStatus"));
                        if target_res.len == 0 || nm == target_res {
                            if !dis {
                                matched += 1;
                                if us == "error" || rs == "error" { any_err = true; }
                                if !(us == "ok" && (rs == "ok" || rs == "not_applicable")) {
                                    all_ok = false;
                                }
                            }
                        }
                        cur .= cur.next;
                    }
                    if any_err {
                        write_stderr("kact wait: resource entered error state\n");
                        return 1;
                    }
                    if matched > 0 && all_ok {
                        write_stdout("kact wait: condition met (Ready)\n");
                        return 0;
                    }
                }
            }
        }
        if kboot_ddd::now_ms() - start >= lim_ms {
            write_stderr("kact wait: timed out waiting for resources\n");
            return 124;
        }
        sleep_ms(300);
    }
    return 130;
}

fn cmd_dump(host: const u8[:], port: i32) -> i32 {
    var body: u8[>..] = [];
    let sc = http_call(host, port, "GET", "/api/v1alpha1/view", "", body);
    if sc < 0 {
        write_stderr(str("kact dump: cannot connect to control API at http://", host, ":", port, "\n"));
        return 1;
    }
    write_stdout(body[..]);
    write_stdout("\n");
    return 0;
}

fn cmd_docker_prune(krun_socket: const u8[:]) -> i32 {
    var ep = krun_rt::Endpoint { .. };
    if !krun_builder::detect_dev_endpoint(krun_socket, ep) {
        write_stderr("kact docker-prune: KRun CRI v1 socket unavailable\n");
        return 1;
    }
    var out: u8[>..] = [];
    let err = krun_builder::prune_dangling_images(ep, out);
    if kboot_ddd::is_err(err) {
        write_stderr(str("kact docker-prune: ", err.message[..], "\n"));
        return 1;
    }
    write_stdout(out[..]);
    write_stdout("\n");
    return 0;
}

fn cmd_shell(host: const u8[:], port: i32, res_name: const u8[:], cmd_str: const u8[:], krun_socket: const u8[:]) -> i32 {
    if res_name.len == 0 {
        write_stderr("kact shell: resource name is required\n");
        return 2;
    }
    var body: u8[>..] = [];
    let sc = http_call(host, port, "GET", str("/api/v1alpha1/uiresources/", res_name)[..], "", body);
    if sc != 200 {
        write_stderr(str("kact shell: resource '", res_name, "' not found at http://", host, ":", port, "\n"));
        return 1;
    }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, _ = json::parse(body[..], nodes, jbuf);
    let cid_raw, _ = json::as_string(json::member(root, "containerId"));
    if cid_raw.len == 0 {
        write_stderr(str("kact shell: no live KRun container ID for '", res_name, "'\n"));
        return 1;
    }
    let cid_copy = kboot_ddd::clip(cid_raw, 127);
    var ep = krun_rt::Endpoint { .. };
    if !krun_builder::detect_dev_endpoint(krun_socket, ep) {
        write_stderr("kact shell: KRun CRI v1 socket unavailable\n");
        return 1;
    }
    var img = workspace_ctx::ImageSpec { .. };
    img.live_update.enabled = true;
    img.live_update.runs.push(workspace_ctx::RunRule { cmd: kboot_ddd::clip(if cmd_str.len > 0 { cmd_str } else { "uname -a" }, 511), .. });
    var dec = scheduler_ctx::UpdateDecision { .. };
    dec.triggered_run_indices.push(0);
    var out: u8[>..] = [];
    let err = krun_builder::live_update_container(ep, ".", img, dec, cid_copy[..], out);
    write_stdout(out[..]);
    if kboot_ddd::is_err(err) {
        write_stderr(str("kact shell: ", err.message[..], "\n"));
        return 1;
    }
    return 0;
}
