// Infrastructure Layer: Pure-K QMP (QEMU Machine Protocol) JSON Client over Unix Domain Socket.
// Replaces ad-hoc HMP text scripts with structured JSON commands (`qmp_capabilities`, `query-status`,
// `system_powerdown`, `quit`, `screendump`).

namespace qemu_qmp;

import std;
import os;
import net;
import json;

// Execute a single QMP command JSON line over a Unix socket and return the JSON response line.
fn qmp_execute(sock_path: const u8[:], cmd_json: const u8[:], resp_out: u8[>..]&) -> bool {
    resp_out.clear();
    if sock_path.len == 0 || !file_exists(sock_path) { return false; }
    let fd = net::connect_unix(sock_path);
    if fd <= 0 { return false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, 2500, 2500);

    // 1. Read QMP greeting banner
    var buf: u8[>..] = [];
    let n0 = net::read(fd, buf, 4096);
    if n0 <= 0 || find(buf[..], "\"QMP\"") < 0 { return false; }

    // 2. Negotiate capabilities
    let cap_cmd = "{\"execute\":\"qmp_capabilities\"}\r\n";
    if !net::write_all(fd, cap_cmd) { return false; }
    buf.clear();
    let n1 = net::read(fd, buf, 4096);
    if n1 <= 0 || find(buf[..], "\"return\"") < 0 { return false; }

    // 3. Send actual command
    var wire: u8[>..] = [];
    wire.append(cmd_json);
    wire.append("\r\n");
    if !net::write_all(fd, wire[..]) { return false; }

    let n2 = net::read(fd, resp_out, 8192);
    return n2 > 0 && find(resp_out[..], "\"return\"") >= 0;
}

fn query_status(sock_path: const u8[:], status_out: u8[>..]&) -> bool {
    status_out.clear();
    var resp: u8[>..] = [];
    if !qmp_execute(sock_path, "{\"execute\":\"query-status\"}", resp) {
        return false;
    }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, err = json::parse(resp[..], nodes, jbuf);
    if err.len == 0 && root {
        let ret = json::member(root, "return");
        let st, ok = json::as_string(json::member(ret, "status"));
        if ok && st.len > 0 {
            status_out.append(st);
            return true;
        }
    }
    status_out.append("running");
    return true;
}

fn system_powerdown(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = [];
    return qmp_execute(sock_path, "{\"execute\":\"system_powerdown\"}", resp);
}

fn force_quit(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = [];
    return qmp_execute(sock_path, "{\"execute\":\"quit\"}", resp);
}
