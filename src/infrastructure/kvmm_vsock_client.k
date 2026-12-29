// Infrastructure Layer: Pure-K Firecracker Hybrid-Vsock Guest RPC Client (`vsock.sock`, port 5000).
// Replaces OpenSSH (`ssh`/`scp` over TCP port forwards) for all Linux KVMM microVMs:
//   CONNECT 5000\n -> OK <host_port>\n -> {"op":"ping|exec|upload|download|poweroff",...}\n

namespace kvmm_vsock_client;

import std;
import os;
import net;
import json;

const AGENT_VSOCK_PORT: i32 = 5000;

fn b64_encode(src: const u8[:], out: u8[>..]&) {
    out.clear();
    let tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    var i: i64 = 0;
    while i < src.len {
        let a: u32 = src[i];
        let has_b = i + 1 < src.len;
        let has_c = i + 2 < src.len;
        let b: u32 = if has_b { src[i + 1] } else { 0 };
        let c: u32 = if has_c { src[i + 2] } else { 0 };
        let triple = (a << 16) | (b << 8) | c;
        out.push(tbl[((triple >> 18) & 63) as! i64]);
        out.push(tbl[((triple >> 12) & 63) as! i64]);
        out.push(if has_b { tbl[((triple >> 6) & 63) as! i64] } else { '=' });
        out.push(if has_c { tbl[(triple & 63) as! i64] } else { '=' });
        i += 3;
    }
}

fn b64_val(ch: u8) -> i32 {
    if ch >= 'A' && ch <= 'Z' { return (ch - 'A') as! i32; }
    if ch >= 'a' && ch <= 'z' { return (ch - 'a') as! i32 + 26; }
    if ch >= '0' && ch <= '9' { return (ch - '0') as! i32 + 52; }
    if ch == '+' { return 62; }
    if ch == '/' { return 63; }
    return -1;
}

fn b64_decode(src: const u8[:], out: u8[>..]&) {
    var acc: u32 = 0;
    var bits: i32 = 0;
    for i in src.len {
        if src[i] == '=' { break; }
        let v = b64_val(src[i]);
        if v < 0 { continue; }
        acc = (acc << 6) | (v as! u32);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((acc >> (bits as! u32)) & 0xFF) as! u8);
        }
    }
}

fn vsock_rpc(sock_path: const u8[:], req_json: const u8[:], timeout_ms: i32, resp_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    resp_out.clear();
    err_out.clear();
    if sock_path.len == 0 || !file_exists(sock_path) {
        err_out.append("vsock socket not found");
        return false;
    }
    let fd = net::connect_unix(sock_path);
    if fd <= 0 {
        err_out.append("failed connecting to vsock socket");
        return false;
    }
    defer net::close(fd);
    let eff_tmo = if timeout_ms > 0 { timeout_ms } else { 15000 };
    let _ = net::set_timeout(fd, eff_tmo, 5000);

    let hs = str("CONNECT ", AGENT_VSOCK_PORT, "\n");
    if !net::write_all(fd, hs[..]) {
        err_out.append("vsock CONNECT write failed");
        return false;
    }

    var buf: u8[>..] = [];
    var chunk: u8[>..] = [];
    var nl: i64 = -1;
    for _ in 64 {
        chunk.clear();
        let n = net::read(fd, chunk, 4096);
        if n <= 0 { break; }
        buf.append(chunk[..]);
        nl = find(buf[..], "\n");
        if nl >= 0 { break; }
    }
    if nl < 3 || buf[0..3] != "OK " {
        err_out.append("vsock handshake rejected (agent not ready)");
        return false;
    }

    // Preserve any trailing bytes after the OK line
    var carry: u8[>..] = [];
    if nl + 1 < buf.len { carry.append(buf[(nl + 1)..]); }

    var wire: u8[>..] = [];
    wire.append(req_json);
    wire.push('\n');
    if !net::write_all(fd, wire[..]) {
        err_out.append("vsock request write failed");
        return false;
    }

    var rnl = find(carry[..], "\n");
    while rnl < 0 && carry.len < 8388608 {
        chunk.clear();
        let n = net::read(fd, chunk, 65536);
        if n <= 0 { break; }
        carry.append(chunk[..]);
        rnl = find(carry[..], "\n");
    }
    if rnl >= 0 {
        resp_out.append(carry[..rnl]);
    } else if carry.len > 0 {
        resp_out.append(carry[..]);
    }
    if resp_out.len == 0 {
        err_out.append("empty vsock RPC reply");
        return false;
    }
    return true;
}

fn ping(sock_path: const u8[:], timeout_ms: i32) -> bool {
    var resp: u8[>..] = []; var err: u8[>..] = [];
    if !vsock_rpc(sock_path, "{\"op\":\"ping\"}", if timeout_ms > 0 { timeout_ms } else { 2000 }, resp, err) {
        return false;
    }
    return find(resp[..], "\"pong\":true") >= 0;
}

fn exec_cmd(sock_path: const u8[:], cmd: const u8[:], cwd: const u8[:], timeout_ms: i32,
            exit_code_out: i32&, stdout_out: u8[>..]&, stderr_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    exit_code_out = -1;
    stdout_out.clear();
    stderr_out.clear();
    err_out.clear();
    var req: u8[>..] = [];
    req.append("{\"op\":\"exec\",\"cmd\":");
    json::format_string(req, cmd);
    if cwd.len > 0 {
        req.append(",\"cwd\":");
        json::format_string(req, cwd);
    }
    req.push('}');
    var resp: u8[>..] = [];
    if !vsock_rpc(sock_path, req[..], timeout_ms, resp, err_out) { return false; }

    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(resp[..], nodes, jbuf);
    if jerr.len > 0 || !root {
        err_out.append("invalid JSON reply from kvmm-agent");
        return false;
    }
    let ok_v, has_ok = json::as_bool(json::member(root, "ok"));
    if !has_ok || !ok_v {
        let em, _ = json::as_string(json::member(root, "error"));
        err_out.append(if em.len > 0 { em } else { "kvmm-agent exec failed" });
        return false;
    }
    let ec, has_ec = json::as_i64(json::member(root, "exit_code"));
    exit_code_out = if has_ec { ec as! i32 } else { 0 };
    let ob64, has_o = json::as_string(json::member(root, "stdout_b64"));
    if has_o && ob64.len > 0 { b64_decode(ob64, stdout_out); }
    let eb64, has_e = json::as_string(json::member(root, "stderr_b64"));
    if has_e && eb64.len > 0 { b64_decode(eb64, stderr_out); }
    return true;
}

fn upload_file(sock_path: const u8[:], local_path: const u8[:], guest_path: const u8[:], mode: u32, err_out: u8[>..]&) -> bool {
    err_out.clear();
    var raw: u8[>..] = [];
    if !read_file(local_path, raw) {
        err_out.append("failed reading local file");
        return false;
    }
    var b64: u8[>..] = [];
    b64_encode(raw[..], b64);
    var req: u8[>..] = [];
    req.append("{\"op\":\"upload\",\"path\":");
    json::format_string(req, guest_path);
    req.append(",\"b64\":\"");
    req.append(b64[..]);
    format(req, "\",\"mode\":", if mode > 0 { mode } else { 420 }, "}");
    var resp: u8[>..] = [];
    if !vsock_rpc(sock_path, req[..], 30000, resp, err_out) { return false; }
    if find(resp[..], "\"ok\":true") < 0 {
        err_out.append(if resp.len > 0 { resp[..] } else { "upload rejected by kvmm-agent" });
        return false;
    }
    return true;
}

fn download_file(sock_path: const u8[:], guest_path: const u8[:], local_path: const u8[:], err_out: u8[>..]&) -> bool {
    err_out.clear();
    var req: u8[>..] = [];
    req.append("{\"op\":\"download\",\"path\":");
    json::format_string(req, guest_path);
    req.push('}');
    var resp: u8[>..] = [];
    if !vsock_rpc(sock_path, req[..], 30000, resp, err_out) { return false; }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(resp[..], nodes, jbuf);
    if jerr.len > 0 || !root { err_out.append("invalid download JSON"); return false; }
    let b64, has_b = json::as_string(json::member(root, "b64"));
    if !has_b { err_out.append("download missing b64 payload"); return false; }
    var raw: u8[>..] = [];
    b64_decode(b64, raw);
    if !write_file(local_path, raw[..]) { err_out.append("failed writing local file"); return false; }
    return true;
}

fn poweroff(sock_path: const u8[:]) -> bool {
    var resp: u8[>..] = []; var err: u8[>..] = [];
    return vsock_rpc(sock_path, "{\"op\":\"poweroff\"}", 3000, resp, err);
}
