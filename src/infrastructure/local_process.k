// Infrastructure Layer: Managed Local Process Execution (`local_resource` cmd & serve_cmd + custom_build).

namespace local_process;

import std;
import os;
import net;
import kboot_ddd;
import src.infrastructure.process_guard;

struct RunningProc {
    resource_name: u8[..63] = "",
    handle: i64 = -1,
    active: bool = false,
    pgid_file: u8[..255] = "",
    pgid: i32 = 0,
}

fn build_sh_argv(cmd: const u8[:], record_pgid: bool, out: u8[>..]&) {
    out.clear();
    out.append("/bin/sh"); out.push(0);
    out.append("-c"); out.push(0);
    if record_pgid {
        out.append("printf '%s\\n' \"$$\" > \"$KACT_PGID_FILE\"; ");
    }
    out.append(cmd); out.push(0);
    out.push(0);
}

fn build_guard_env(extra_env_nul: const u8[:], session_id: const u8[:], pgid_file: const u8[:], control_port: i32, out: u8[>..]&) {
    out.clear();
    // Preserve any existing NUL-terminated entries (strip trailing sentinel NUL).
    var keep = extra_env_nul.len;
    while keep > 0 && extra_env_nul[keep - 1] == 0 { keep -= 1; }
    if keep > 0 {
        out.append(extra_env_nul[..keep]);
        out.push(0);
    }
    if session_id.len > 0 {
        out.append("KACT_SESSION_ID=");
        out.append(session_id);
        out.push(0);
    }
    if pgid_file.len > 0 {
        out.append("KACT_PGID_FILE=");
        out.append(pgid_file);
        out.push(0);
    }
    if control_port > 0 {
        out.append(str("KACT_PORT=", control_port)[..]);
        out.push(0);
    }
    if out.len > 0 { out.push(0); }
}

// Run a synchronous command via `/bin/sh -c`, returning exit code and combined stdout+stderr
fn run_shell_sync(cmd: const u8[:], cwd_dir: const u8[:], extra_env_nul: const u8[:],
                  timeout_ms: i32, out_buf: u8[>..]&,
                  session_id: const u8[:] = "", pgid_file: const u8[:] = "", control_port: i32 = 0) -> i32 {
    out_buf.clear();
    var argv: u8[>..] = [];
    build_sh_argv(cmd, pgid_file.len > 0, argv);
    var env_buf: u8[>..] = [];
    build_guard_env(extra_env_nul, session_id, pgid_file, control_port, env_buf);
    let h = proc_spawn_ex(argv[..], cwd_dir, env_buf[..], true, "", true, true);
    if h < 0 {
        out_buf.append("failed to spawn /bin/sh");
        return -1;
    }
    let start_ms = kboot_ddd::now_ms();
    var killed = false;
    var timed_out = false;
    while true {
        let _ = proc_read_out(h, out_buf, 16384);
        let _ = proc_read_err(h, out_buf, 16384);
        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 { break; }
        if is_cancelled() {
            killed = true;
            break;
        }
        if timeout_ms > 0 && (kboot_ddd::now_ms() - start_ms) >= timeout_ms {
            out_buf.append("\n[kact] command timed out\n");
            timed_out = true;
            killed = true;
            break;
        }
    }
    var rc: i32 = 0;
    if killed {
        let pgid = process_guard::read_pgid_file(pgid_file);
        rc = process_guard::terminate_and_reap(h, pgid, if timed_out { 0 } else { 1000 });
    } else {
        let _ = proc_read_out(h, out_buf, 65536);
        let _ = proc_read_err(h, out_buf, 65536);
        rc = proc_wait(h);
        proc_close(h);
    }
    if pgid_file.len > 0 {
        let pgid = process_guard::read_pgid_file(pgid_file);
        if killed && pgid > 1 {
            process_guard::kill_pgid_sig(pgid, 9);
        }
        let _ = delete_file(pgid_file);
    }
    return rc;
}

// Start a long-lived background process (`local_resource.serve_cmd`)
fn start_background(resource_name: const u8[:], cmd: const u8[:], cwd_dir: const u8[:],
                    rp: RunningProc&, session_id: const u8[:] = "", pgid_file: const u8[:] = "", control_port: i32 = 0) -> bool {
    stop_background(rp);
    if is_cancelled() { return false; }
    var argv: u8[>..] = [];
    build_sh_argv(cmd, pgid_file.len > 0, argv);
    var env_buf: u8[>..] = [];
    build_guard_env("", session_id, pgid_file, control_port, env_buf);
    let h = proc_spawn_ex(argv[..], cwd_dir, env_buf[..], true, "", true, true);
    if h < 0 { return false; }
    rp.resource_name = kboot_ddd::clip(resource_name, 63);
    rp.handle = h;
    rp.active = true;
    rp.pgid_file = kboot_ddd::clip(pgid_file, 255);
    rp.pgid = 0;
    return true;
}

// Drain non-blocking output from a running background process; returns false if process exited
fn poll_background(rp: RunningProc&, out_buf: u8[>..]&) -> bool {
    if !rp.active || rp.handle < 0 { return false; }
    if rp.pgid <= 1 && rp.pgid_file.len > 0 {
        rp.pgid = process_guard::read_pgid_file(rp.pgid_file[..]);
    }
    let _ = proc_read_out(rp.handle, out_buf, 8192);
    let _ = proc_read_err(rp.handle, out_buf, 8192);
    let st = proc_poll(rp.handle, 0);
    if st < 0 || (st & 4) != 0 {
        let _ = proc_read_out(rp.handle, out_buf, 32768);
        let _ = proc_read_err(rp.handle, out_buf, 32768);
        let _ = proc_wait(rp.handle);
        proc_close(rp.handle);
        // Reap any grandchildren left alive in the exited direct child's PGID.
        if rp.pgid <= 1 && rp.pgid_file.len > 0 {
            rp.pgid = process_guard::read_pgid_file(rp.pgid_file[..]);
        }
        if rp.pgid > 1 {
            process_guard::kill_pgid_sig(rp.pgid, 15);
            for _ in 20 {
                if !process_guard::pgid_alive(rp.pgid) { break; }
                sleep_ms(25);
            }
            if process_guard::pgid_alive(rp.pgid) {
                process_guard::kill_pgid_sig(rp.pgid, 9);
            }
        }
        if rp.pgid_file.len > 0 { let _ = delete_file(rp.pgid_file[..]); }
        rp.handle = -1;
        rp.active = false;
        rp.pgid = 0;
        rp.pgid_file = "";
        return false;
    }
    return true;
}

// Stop a wave of background processes in parallel (shared SIGTERM grace -> SIGKILL survivors).
fn stop_batch_background(procs: RunningProc[>..]&, indices: const i64[:]) {
    if indices.len == 0 { return; }
    var active_count: i64 = 0;
    for k in indices.len {
        let j = indices[k];
        if j < 0 || j >= procs.len || !procs[j].active || procs[j].handle < 0 { continue; }
        if procs[j].pgid <= 1 && procs[j].pgid_file.len > 0 {
            procs[j].pgid = process_guard::read_pgid_file(procs[j].pgid_file[..]);
        }
        let _ = proc_kill(procs[j].handle, 15);
        if procs[j].pgid > 1 { process_guard::kill_pgid_sig(procs[j].pgid, 15); }
        active_count += 1;
    }
    if active_count == 0 { return; }

    var done: bool[>..] = [];
    for _ in indices.len { done.push(false); }
    var drain: u8[>..] = [];
    // Shared 3s SIGTERM grace across all processes in this wave.
    for _ in 60 {
        var remaining: i64 = 0;
        for k in indices.len {
            if done[k] { continue; }
            let j = indices[k];
            if j < 0 || j >= procs.len || !procs[j].active || procs[j].handle < 0 {
                done[k] = true;
                continue;
            }
            drain.clear();
            let _ = proc_read_out(procs[j].handle, drain, 8192);
            let _ = proc_read_err(procs[j].handle, drain, 8192);
            let st = proc_poll(procs[j].handle, 0);
            if (st < 0 || (st & 4) != 0) && (procs[j].pgid <= 1 || !process_guard::pgid_alive(procs[j].pgid)) {
                done[k] = true;
            } else {
                remaining += 1;
            }
        }
        if remaining == 0 { break; }
        sleep_ms(50);
    }

    // SIGKILL any stubborn survivors in parallel, then wait briefly for kernel reaping.
    var killed_any = false;
    for k in indices.len {
        if done[k] { continue; }
        let j = indices[k];
        if j < 0 || j >= procs.len || !procs[j].active || procs[j].handle < 0 { continue; }
        let _ = proc_kill(procs[j].handle, 9);
        if procs[j].pgid > 1 { process_guard::kill_pgid_sig(procs[j].pgid, 9); }
        killed_any = true;
    }
    if killed_any {
        for _ in 20 {
            var any_alive = false;
            for k in indices.len {
                if done[k] { continue; }
                let j = indices[k];
                if j < 0 || j >= procs.len || !procs[j].active || procs[j].handle < 0 { continue; }
                if procs[j].pgid > 1 && process_guard::pgid_alive(procs[j].pgid) {
                    any_alive = true;
                    break;
                }
            }
            if !any_alive { break; }
            sleep_ms(25);
        }
    }

    for k in indices.len {
        let j = indices[k];
        if j < 0 || j >= procs.len || !procs[j].active || procs[j].handle < 0 { continue; }
        let _ = proc_wait(procs[j].handle);
        proc_close(procs[j].handle);
        if procs[j].pgid > 1 && process_guard::pgid_alive(procs[j].pgid) {
            process_guard::kill_pgid_sig(procs[j].pgid, 9);
        }
        if procs[j].pgid_file.len > 0 { let _ = delete_file(procs[j].pgid_file[..]); }
        procs[j].handle = -1;
        procs[j].active = false;
        procs[j].pgid = 0;
        procs[j].pgid_file = "";
    }
}

fn stop_background(rp: RunningProc&) {
    if !rp.active || rp.handle < 0 { return; }
    if rp.pgid <= 1 && rp.pgid_file.len > 0 {
        rp.pgid = process_guard::read_pgid_file(rp.pgid_file[..]);
    }
    let _ = proc_kill(rp.handle, 15);
    if rp.pgid > 1 { process_guard::kill_pgid_sig(rp.pgid, 15); }
    var drain: u8[>..] = [];
    var exited = false;
    for _ in 60 {
        drain.clear();
        let _ = proc_read_out(rp.handle, drain, 8192);
        let _ = proc_read_err(rp.handle, drain, 8192);
        let st = proc_poll(rp.handle, 50);
        if st < 0 || (st & 4) != 0 {
            if rp.pgid <= 1 || !process_guard::pgid_alive(rp.pgid) {
                exited = true;
                break;
            }
        }
    }
    if !exited {
        let _ = proc_kill(rp.handle, 9);
        if rp.pgid > 1 { process_guard::kill_pgid_sig(rp.pgid, 9); }
    }
    let _ = proc_wait(rp.handle);
    proc_close(rp.handle);
    if rp.pgid > 1 && process_guard::pgid_alive(rp.pgid) {
        process_guard::kill_pgid_sig(rp.pgid, 9);
    }
    if rp.pgid_file.len > 0 { let _ = delete_file(rp.pgid_file[..]); }
    rp.handle = -1;
    rp.active = false;
    rp.pgid = 0;
    rp.pgid_file = "";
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
