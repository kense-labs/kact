// Pure-K Linux ARM64 Guest Agent (`kvmm-agent`)
// Listens on AF_VSOCK (VMADDR_CID_ANY, port 5000) and serves newline-delimited JSON RPC:
//   ping | exec | upload | download | poweroff
// Zero SSH daemon, zero port-forward races, sub-millisecond RPC over Firecracker hybrid-vsock.

import std;
import os;
import ffi;

extern fn kagent_vsock_listen(port: u32) -> i32;
extern fn kagent_accept(lfd: i32) -> i32;
extern fn kagent_read(fd: i32, buf: u64, cap: u64) -> i64;
extern fn kagent_write_all(fd: i32, buf: u64, len: u64) -> i64;
extern fn kagent_close(fd: i32);
extern fn kagent_sleep_ms(ms: u32);
extern fn kagent_chmod(path: u64, mode: u32) -> i32;
extern fn kagent_poweroff();
extern fn kagent_exec_cmd(
    cmd: u64, cwd: u64,
    out_buf: u64, out_cap: u64, out_len: u64,
    err_buf: u64, err_cap: u64, err_len: u64
) -> i32;

const VSOCK_AGENT_PORT: u32 = 5000;
const MAX_CAPTURE_BYTES: i64 = 1048576; // 1 MiB per stdout/stderr

fn b64_encode(src: const u8[:], out: u8[>..]&) {
    out.clear();
    let tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    var i: i64 = 0;
    while i < src.len {
        let a: u32 = src[i] as u32;
        let has_b = i + 1 < src.len;
        let has_c = i + 2 < src.len;
        let b: u32 = if has_b { src[i + 1] as u32 } else { 0 };
        let c: u32 = if has_c { src[i + 2] as u32 } else { 0 };
        let triple = (a << 16) | (b << 8) | c;
        out.push(tbl[((triple >> 18) & 63) as i64]);
        out.push(tbl[((triple >> 12) & 63) as i64]);
        out.push(if has_b { tbl[((triple >> 6) & 63) as i64] } else { '=' });
        out.push(if has_c { tbl[(triple & 63) as i64] } else { '=' });
        i += 3;
    }
}

fn b64_val(ch: u8) -> i32 {
    if ch >= 'A' && ch <= 'Z' { return (ch - 'A') as i32; }
    if ch >= 'a' && ch <= 'z' { return (ch - 'a') as i32 + 26; }
    if ch >= '0' && ch <= '9' { return (ch - '0') as i32 + 52; }
    if ch == '+' { return 62; }
    if ch == '/' { return 63; }
    return -1;
}

fn b64_decode(src: const u8[:], out: u8[>..]&) {
    out.clear();
    var acc: u32 = 0;
    var bits: i32 = 0;
    for i in src.len {
        if src[i] == '=' { break; }
        let v = b64_val(src[i]);
        if v < 0 { continue; }
        acc = (acc << 6) | (v as u32);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((acc >> (bits as u32)) & 0xFF) as u8);
        }
    }
}

fn json_str(raw: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let pat = str("\"", key, "\"");
    if raw.len < pat.len + 3 { return false; }
    for i in (raw.len - pat.len - 2) {
        if raw[i..(i + pat.len)] == pat[..] {
            var p = i + pat.len;
            while p < raw.len && (raw[p] == ' ' || raw[p] == 9) { p += 1; }
            if p >= raw.len || raw[p] != ':' { continue; }
            p += 1;
            while p < raw.len && (raw[p] == ' ' || raw[p] == 9) { p += 1; }
            if p >= raw.len || raw[p] != '"' { continue; }
            p += 1;
            while p < raw.len && raw[p] != '"' {
                if raw[p] == '\\' && p + 1 < raw.len {
                    p += 1;
                    let esc = raw[p];
                    if esc == 'n' { out.push(10); }
                    else if esc == 'r' { out.push(13); }
                    else if esc == 't' { out.push(9); }
                    else { out.push(esc); }
                } else {
                    out.push(raw[p]);
                }
                p += 1;
            }
            return true;
        }
    }
    return false;
}

fn json_u32(raw: const u8[:], key: const u8[:], def_val: u32) -> u32 {
    let pat = str("\"", key, "\":");
    if raw.len < pat.len { return def_val; }
    for i in (raw.len - pat.len) {
        if raw[i..(i + pat.len)] == pat[..] {
            var p = i + pat.len;
            while p < raw.len && (raw[p] == ' ' || raw[p] == 9) { p += 1; }
            var acc: u32 = 0;
            var any = false;
            while p < raw.len && raw[p] >= '0' && raw[p] <= '9' {
                acc = acc * 10 + ((raw[p] - '0') as u32);
                any = true;
                p += 1;
            }
            return if any { acc } else { def_val };
        }
    }
    return def_val;
}

fn make_cstr(s: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append(s);
    out.push(0);
}

fn rd_u64_le(b: const u8[:]) -> u64 {
    var v: u64 = 0;
    for i in 8 { v |= (b[i] as u64) << ((i * 8) as u64); }
    return v;
}

fn handle_request(cfd: i32, line: const u8[:]) -> bool {
    var op: u8[>..] = [];
    if !json_str(line, "op", op) {
        let resp = "{\"ok\":false,\"error\":\"missing op\"}\n";
        let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
        return false;
    }

    if op[..] == "ping" {
        let resp = "{\"ok\":true,\"pong\":true,\"arch\":\"aarch64\",\"agent\":\"kvmm-agent\"}\n";
        let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
        return false;
    }

    if op[..] == "poweroff" {
        let resp = "{\"ok\":true,\"status\":\"powering_off\"}\n";
        let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
        kagent_close(cfd);
        kagent_sleep_ms(50);
        kagent_poweroff();
        return true;
    }

    if op[..] == "exec" {
        var cmd: u8[>..] = [];
        var cwd: u8[>..] = [];
        if !json_str(line, "cmd", cmd) {
            let resp = "{\"ok\":false,\"error\":\"missing cmd\"}\n";
            let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
            return false;
        }
        let _ = json_str(line, "cwd", cwd);
        var cmd_c: u8[>..] = [];
        var cwd_c: u8[>..] = [];
        make_cstr(cmd[..], cmd_c);
        make_cstr(cwd[..], cwd_c);

        var out_buf: u8[>..] = [];
        var err_buf: u8[>..] = [];
        out_buf.resize(MAX_CAPTURE_BYTES, 0);
        err_buf.resize(MAX_CAPTURE_BYTES, 0);
        var olen_b: u8[8] = [0; 8];
        var elen_b: u8[8] = [0; 8];

        let rc = kagent_exec_cmd(
            ffi::slice_ptr(cmd_c[..]),
            if cwd.len > 0 { ffi::slice_ptr(cwd_c[..]) } else { 0 },
            ffi::slice_ptr(out_buf[..]), MAX_CAPTURE_BYTES as u64, ffi::slice_ptr(olen_b[..]),
            ffi::slice_ptr(err_buf[..]), MAX_CAPTURE_BYTES as u64, ffi::slice_ptr(elen_b[..])
        );
        let olen = rd_u64_le(olen_b[..]) as i64;
        let elen = rd_u64_le(elen_b[..]) as i64;

        var ob64: u8[>..] = [];
        var eb64: u8[>..] = [];
        b64_encode(out_buf[..olen], ob64);
        b64_encode(err_buf[..elen], eb64);

        var resp: u8[>..] = [];
        resp.append("{\"ok\":true,\"exit_code\":");
        resp.append(str(rc)[..]);
        resp.append(",\"stdout_b64\":\"");
        resp.append(ob64[..]);
        resp.append("\",\"stderr_b64\":\"");
        resp.append(eb64[..]);
        resp.append("\"}\n");
        let _ = kagent_write_all(cfd, ffi::slice_ptr(resp[..]), resp.len as u64);
        return false;
    }

    if op[..] == "upload" {
        var path: u8[>..] = [];
        var b64: u8[>..] = [];
        if !json_str(line, "path", path) || !json_str(line, "b64", b64) {
            let resp = "{\"ok\":false,\"error\":\"missing path or b64\"}\n";
            let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
            return false;
        }
        let mode = json_u32(line, "mode", 420); // 0644
        var raw: u8[>..] = [];
        b64_decode(b64[..], raw);
        // Ensure parent directory exists
        var slash: i64 = -1;
        for i in path.len { if path[i] == '/' { slash = i; } }
        if slash > 0 { let _ = os::make_dir_all(path[..slash]); }
        if !os::write_file(path[..], raw[..]) {
            let resp = "{\"ok\":false,\"error\":\"write_file failed\"}\n";
            let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
            return false;
        }
        var pc: u8[>..] = [];
        make_cstr(path[..], pc);
        let _ = kagent_chmod(ffi::slice_ptr(pc[..]), mode);
        let resp = str("{\"ok\":true,\"bytes\":", raw.len, "}\n");
        let _ = kagent_write_all(cfd, ffi::slice_ptr(resp[..]), resp.len as u64);
        return false;
    }

    if op[..] == "download" {
        var path: u8[>..] = [];
        if !json_str(line, "path", path) {
            let resp = "{\"ok\":false,\"error\":\"missing path\"}\n";
            let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
            return false;
        }
        var raw: u8[>..] = [];
        if !os::read_file(path[..], raw) {
            let resp = "{\"ok\":false,\"error\":\"read_file failed\"}\n";
            let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
            return false;
        }
        var b64: u8[>..] = [];
        b64_encode(raw[..], b64);
        var resp: u8[>..] = [];
        resp.append("{\"ok\":true,\"bytes\":");
        resp.append(str(raw.len)[..]);
        resp.append(",\"b64\":\"");
        resp.append(b64[..]);
        resp.append("\"}\n");
        let _ = kagent_write_all(cfd, ffi::slice_ptr(resp[..]), resp.len as u64);
        return false;
    }

    let resp = "{\"ok\":false,\"error\":\"unknown op\"}\n";
    let _ = kagent_write_all(cfd, ffi::slice_ptr(resp), resp.len as u64);
    return false;
}

fn serve_client(cfd: i32) -> bool {
    var acc: u8[>..] = [];
    var tmp: u8[4096] = [0; 4096];
    while true {
        let n = kagent_read(cfd, ffi::slice_ptr(tmp[..]), 4096);
        if n <= 0 { break; }
        acc.append(tmp[..n]);
        // Process all newline-delimited JSON commands in buffer
        while true {
            var nl: i64 = -1;
            for i in acc.len {
                if acc[i] == 10 { nl = i; break; }
            }
            if nl < 0 { break; }
            var line: u8[>..] = [];
            line.append(acc[..nl]);
            var rest: u8[>..] = [];
            if nl + 1 < acc.len { rest.append(acc[(nl + 1)..]); }
            acc.clear();
            acc.append(rest[..]);
            if line.len > 0 {
                if handle_request(cfd, line[..]) { return true; }
            }
        }
        if acc.len > 16777216 { break; }
    }
    return false;
}

fn main() {
    var lfd: i32 = -1;
    var tries: i32 = 0;
    while lfd < 0 {
        lfd = kagent_vsock_listen(VSOCK_AGENT_PORT);
        if lfd < 0 {
            if tries < 5 { write_stderr(str("kvmm-agent: vsock_listen rc=", lfd, "\n")[..]); }
            tries += 1;
            kagent_sleep_ms(200);
        }
    }
    write_stderr("kvmm-agent: listening on AF_VSOCK port 5000\n");
    while true {
        let cfd = kagent_accept(lfd);
        if cfd < 0 { kagent_sleep_ms(20); continue; }
        let stopped = serve_client(cfd);
        if stopped { break; }
        kagent_close(cfd);
    }
    kagent_close(lfd);
}
