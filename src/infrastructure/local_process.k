// Infrastructure Layer: Managed Local Process Execution (`local_resource` cmd & serve_cmd + custom_build).

namespace local_process;

import std;
import os;
import net;
import kboot_ddd;

struct RunningProc {
    resource_name: u8[..63] = "",
    handle: i64 = -1,
    active: bool = false,
}

fn build_sh_argv(cmd: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append("/bin/sh"); out.push(0);
    out.append("-c"); out.push(0);
    out.append(cmd); out.push(0);
    out.push(0);
}

// Run a synchronous command via `/bin/sh -c`, returning exit code and combined stdout+stderr
fn run_shell_sync(cmd: const u8[:], cwd_dir: const u8[:], extra_env_nul: const u8[:],
                  timeout_ms: i32, out_buf: u8[>..]&) -> i32 {
    out_buf.clear();
    var argv: u8[>..] = [];
    build_sh_argv(cmd, argv);
    let h = proc_spawn_ex(argv[..], cwd_dir, extra_env_nul, true, "", true, true);
    if h < 0 {
        out_buf.append("failed to spawn /bin/sh");
        return -1;
    }
    let start_ms = kboot_ddd::now_ms();
    while true {
        let _ = proc_read_out(h, out_buf, 16384);
        let _ = proc_read_err(h, out_buf, 16384);
        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 { break; }
        if is_cancelled() {
            let _ = proc_kill(h, 15);
            break;
        }
        if timeout_ms > 0 && (kboot_ddd::now_ms() - start_ms) >= timeout_ms {
            let _ = proc_kill(h, 9);
            out_buf.append("\n[kact] command timed out\n");
            break;
        }
    }
    let _ = proc_read_out(h, out_buf, 65536);
    let _ = proc_read_err(h, out_buf, 65536);
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

// Start a long-lived background process (`local_resource.serve_cmd`)
fn start_background(resource_name: const u8[:], cmd: const u8[:], cwd_dir: const u8[:], rp: RunningProc&) -> bool {
    stop_background(rp);
    var argv: u8[>..] = [];
    build_sh_argv(cmd, argv);
    let h = proc_spawn_ex(argv[..], cwd_dir, "", true, "", true, true);
    if h < 0 { return false; }
    rp.resource_name = kboot_ddd::clip(resource_name, 63);
    rp.handle = h;
    rp.active = true;
    return true;
}

// Drain non-blocking output from a running background process; returns false if process exited
fn poll_background(rp: RunningProc&, out_buf: u8[>..]&) -> bool {
    if !rp.active || rp.handle < 0 { return false; }
    let _ = proc_read_out(rp.handle, out_buf, 8192);
    let _ = proc_read_err(rp.handle, out_buf, 8192);
    let st = proc_poll(rp.handle, 0);
    if st < 0 || (st & 4) != 0 {
        let _ = proc_read_out(rp.handle, out_buf, 32768);
        let _ = proc_read_err(rp.handle, out_buf, 32768);
        let _ = proc_wait(rp.handle);
        proc_close(rp.handle);
        rp.handle = -1;
        rp.active = false;
        return false;
    }
    return true;
}

fn stop_background(rp: RunningProc&) {
    if !rp.active || rp.handle < 0 { return; }
    let _ = proc_kill(rp.handle, 15);
    var drain: u8[>..] = [];
    var exited = false;
    for _ in 60 {
        drain.clear();
        let _ = proc_read_out(rp.handle, drain, 8192);
        let _ = proc_read_err(rp.handle, drain, 8192);
        let st = proc_poll(rp.handle, 50);
        if st < 0 || (st & 4) != 0 { exited = true; break; }
    }
    if !exited {
        let _ = proc_kill(rp.handle, 9);
    }
    let _ = proc_wait(rp.handle);
    proc_close(rp.handle);
    rp.handle = -1;
    rp.active = false;
}

// Pure-K HTTP GET readiness probe for `local_resource.readiness_url` (e.g. http://127.0.0.1:8800/healthz)
fn probe_http_ready(url: const u8[:]) -> bool {
    var rest = url;
    if starts_with(rest, "http://") { rest = rest[7..]; }
    else { return false; }
    let slash = find(rest, "/");
    let authority = if slash >= 0 { rest[..slash] } else { rest };
    let path = if slash >= 0 { rest[slash..] } else { "/" };
    let colon = find(authority, ":");
    let host = if colon >= 0 { authority[..colon] } else { authority };
    var port: i32 = 80;
    if colon >= 0 {
        let pv, ok = parse_int(authority[colon + 1..]);
        if !ok || pv < 1 || pv > 65535 { return false; }
        port = pv as! i32;
    }
    let eff_h = if host.len == 0 || host == "0.0.0.0" { "127.0.0.1" } else { host };
    let fd = net::connect_tcp(eff_h, port, 500);
    if fd <= 0 { return false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, 1000, 1000);
    var req: u8[>..] = [];
    format(req, "GET ", path, " HTTP/1.1\r\nHost: ", eff_h, ":", port, "\r\nConnection: close\r\n\r\n");
    if net::write(fd, req[..]) <= 0 { return false; }
    var resp: u8[>..] = [];
    let n = net::read(fd, resp, 512);
    if n <= 0 { return false; }
    let sp = find(resp[..], " ");
    if sp > 0 && sp + 4 <= resp.len {
        let sc, ok = parse_int(resp[sp + 1..sp + 4]);
        if ok && sc >= 200 && sc < 400 { return true; }
    }
    return false;
}
