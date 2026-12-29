// Infrastructure Layer: Pure-K KVMM Control Plane JSON-RPC Client (`kvmm.sock`).
// Direct zero-handshake JSON-RPC over Unix domain sockets:
//   query-status | pause | resume | snapshot-save | system-powerdown | quit | screendump

namespace kvmm_ctl;

import std;
import os;
import net;
import json;

fn ctl_execute_ms(sock_path: const u8[:], cmd_json: const u8[:], timeout_ms: i32, resp_out: u8[>..]&) -> bool {
    resp_out.clear();
    if sock_path.len == 0 || !file_exists(sock_path) { return false; }
    let fd = net::connect_unix(sock_path);
    if fd <= 0 { return false; }
    defer net::close(fd);
    let eff_tmo = if timeout_ms > 0 { timeout_ms } else { 3000 };
    let _ = net::set_timeout(fd, eff_tmo, eff_tmo);

    var wire: u8[>..] = [];
    wire.append(cmd_json);
    wire.push('\n');
    if !net::write_all(fd, wire[..]) { return false; }

    var chunk: u8[>..] = [];
    for _ in 16 {
        chunk.clear();
        let n = net::read(fd, chunk, 8192);
        if n <= 0 { break; }
        resp_out.append(chunk[..]);
        if find(resp_out[..], "\n") >= 0 { break; }
    }
    return resp_out.len > 0 && find(resp_out[..], "\"ok\":true") >= 0;
}

fn ctl_execute(sock_path: const u8[:], cmd_json: const u8[:], resp_out: u8[>..]&) -> bool {
    return ctl_execute_ms(sock_path, cmd_json, 3000, resp_out);
}

fn query_status(sock_path: const u8[:], status_out: u8[>..]&) -> bool {
    status_out.clear();
    var resp: u8[>..] = [];
    if !ctl_execute(sock_path, "{\"execute\":\"query-status\"}", resp) { return false; }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, err = json::parse(resp[..], nodes, jbuf);
    if err.len == 0 && root {
        let st, ok = json::as_string(json::member(root, "status"));
        if ok && st.len > 0 {
            status_out.append(st);
            return true;
        }
    }
    status_out.append("running");
    return true;
}

fn pause_vm(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = [];
    return ctl_execute(sock_path, "{\"execute\":\"pause\"}", resp);
}

fn resume_vm(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = [];
    return ctl_execute(sock_path, "{\"execute\":\"resume\"}", resp);
}

fn snapshot_save(sock_path: const u8[:], prefix: const u8[:]) -> bool {
    var cmd: u8[>..] = [];
    cmd.append("{\"execute\":\"snapshot-save\",\"prefix\":");
    json::format_string(cmd, prefix);
    cmd.push('}');
    var resp: u8[>..] = [];
    return ctl_execute_ms(sock_path, cmd[..], 30000, resp);
}

fn system_powerdown(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = [];
    return ctl_execute(sock_path, "{\"execute\":\"system-powerdown\"}", resp);
}

fn force_quit(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = [];
    return ctl_execute(sock_path, "{\"execute\":\"quit\"}", resp);
}
