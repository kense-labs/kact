// Infrastructure Layer: Fate-Sharing Process Group & Parent-Death Watchdog Guard.
// Guarantees managed local_resource children, same-PGID grandchildren, and escaped
// setsid/setpgid descendants terminate when kact exits cleanly OR dies by SIGKILL.

namespace process_guard;

import std;
import os;
import kboot_ddd;

extern fn c_getpid() -> i32 = "getpid";
extern fn c_getppid() -> i32 = "getppid";
extern fn c_getpgrp() -> i32 = "getpgrp";
extern fn c_kill(pid: i32, sig: i32) -> i32 = "kill";

struct SessionGuard {
    active: bool = false,
    parent_pid: i32 = 0,
    session_id: u8[..63] = "",
    session_dir: u8[..255] = "",
    pids_root: u8[..255] = "",
    watchdog_handle: i64 = -1,
    next_seq: i64 = 0,
    control_port: i32 = 0,
}

var g_active_session_id: u8[..63] = "";

fn active_session_id(out: u8[>..]&) -> bool {
    out.clear();
    if g_active_session_id.len == 0 { return false; }
    out.append(g_active_session_id[..]);
    return true;
}

// Gracefully stop a spawned child (and its process group) with SIGTERM -> bounded drain/poll -> SIGKILL -> wait + close.
// Guarantees zero zombie processes and never hangs on SIGTERM-ignoring children.
fn terminate_and_reap(h: i64, pgid: i32 = 0, grace_ms: i32 = 1000) -> i32 {
    if h < 0 { return -1; }
    let _ = proc_kill(h, 15);
    if pgid > 1 { kill_pgid_sig(pgid, 15); }
    var drain: u8[>..] = [];
    var exited = false;
    let steps = if grace_ms > 0 { (grace_ms + 24) / 25 } else { 0 };
    for _ in steps {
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
        let _ = proc_kill(h, 9);
        if pgid > 1 { kill_pgid_sig(pgid, 9); }
    }
    let rc = proc_wait(h);
    proc_close(h);
    if pgid > 1 && pgid_alive(pgid) {
        kill_pgid_sig(pgid, 9);
    }
    return rc;
}

fn valid_session_id(id: const u8[:]) -> bool {
    if id.len < 1 || id.len > 63 { return false; }
    for b in id {
        if !(b >= '0' && b <= '9' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b == '-' || b == '_') {
            return false;
        }
    }
    return true;
}

fn parse_pos_i32(raw: const u8[:]) -> i32 {
    let t = trim(raw);
    if t.len == 0 { return 0; }
    let n, ok = parse_int(t, 10);
    if !ok || n <= 1 || n > 2147483647 || str(n) != t { return 0; }
    return n as! i32;
}

fn is_safe_target(target: i32, self_pid: i32, self_pgid: i32, parent_pid: i32) -> bool {
    return target > 1 && target != self_pid && target != self_pgid && target != parent_pid;
}

fn pgid_alive(pgid: i32) -> bool {
    if pgid <= 1 { return false; }
    return c_kill(-pgid, 0) == 0 || c_kill(pgid, 0) == 0;
}

fn pid_alive(pid: i32) -> bool {
    if pid <= 1 { return false; }
    return c_kill(pid, 0) == 0;
}

fn kill_pgid_sig(pgid: i32, sig: i32) {
    let self_pid = c_getpid();
    let self_pgid = c_getpgrp();
    if pgid <= 1 || pgid == self_pid || pgid == self_pgid { return; }
    let _ = c_kill(-pgid, sig);
    let _ = c_kill(pgid, sig);
}

fn read_pgid_file(path: const u8[:]) -> i32 {
    if path.len == 0 { return 0; }
    var buf: u8[>..] = [];
    if !read_file(path, buf) { return 0; }
    return parse_pos_i32(buf[..]);
}

// Parse one line of `ps axeww -o pid=,pgid=,command=` and return true if it
// carries the exact environment token `KACT_SESSION_ID=<session_id>`.
fn parse_ps_match(line: const u8[:], session_id: const u8[:],
                  self_pid: i32, self_pgid: i32, parent_pid: i32,
                  out_pid: i32&, out_pgid: i32&) -> bool {
    out_pid = 0;
    out_pgid = 0;
    if !valid_session_id(session_id) || line.len == 0 { return false; }
    var pos: i64 = 0;
    while pos < line.len && (line[pos] == ' ' || line[pos] == '\t') { pos += 1; }
    let p_start = pos;
    while pos < line.len && line[pos] >= '0' && line[pos] <= '9' { pos += 1; }
    if pos == p_start { return false; }
    let pid = parse_pos_i32(line[p_start..pos]);
    while pos < line.len && (line[pos] == ' ' || line[pos] == '\t') { pos += 1; }
    let g_start = pos;
    while pos < line.len && line[pos] >= '0' && line[pos] <= '9' { pos += 1; }
    if pos == g_start { return false; }
    let pgid = parse_pos_i32(line[g_start..pos]);
    if !is_safe_target(pid, self_pid, self_pgid, parent_pid) { return false; }

    var needle: u8[>..] = [];
    needle.append("KACT_SESSION_ID=");
    needle.append(session_id);
    let rest = line[pos..];
    var scan: i64 = 0;
    while scan + needle.len <= rest.len {
        let rel = find(rest[scan..], needle[..]);
        if rel < 0 { return false; }
        let idx = scan + rel;
        let before_ok = (idx == 0 || rest[idx - 1] == ' ' || rest[idx - 1] == '\t' || rest[idx - 1] == 0);
        let after = idx + needle.len;
        let after_ok = (after == rest.len || rest[after] == ' ' || rest[after] == '\t' ||
                        rest[after] == '\r' || rest[after] == '\n' || rest[after] == 0);
        if before_ok && after_ok {
            out_pid = pid;
            out_pgid = pgid;
            return true;
        }
        scan = idx + 1;
    }
    return false;
}

fn push_unique(list: i32[>..]&, val: i32) {
    if val <= 1 { return; }
    for i in list.len {
        if list[i] == val { return; }
    }
    list.push(val);
}

// Collect any processes (including setsid/setpgid escaped descendants) carrying KACT_SESSION_ID=<session_id>.
fn collect_session_pids(session_id: const u8[:], parent_pid: i32,
                        out_pids: i32[>..]&, out_pgids: i32[>..]&) {
    if !valid_session_id(session_id) { return; }
    let self_pid = c_getpid();
    let self_pgid = c_getpgrp();
    // On Linux, scan /proc/<pid>/environ directly without spawning ps.
    if file_exists("/proc/self/environ") {
        var entries: u8[>..] = [];
        if list_dir("/proc", entries) {
            var needle: u8[>..] = [];
            needle.append("KACT_SESSION_ID=");
            needle.append(session_id);
            var pos: i64 = 0;
            while pos < entries.len {
                var end = pos;
                while end < entries.len && entries[end] != '\n' { end += 1; }
                let name = entries[pos..end];
                pos = end + 1;
                let pid = parse_pos_i32(name);
                if !is_safe_target(pid, self_pid, self_pgid, parent_pid) { continue; }
                var env_buf: u8[>..] = [];
                if !read_file(str("/proc/", name, "/environ")[..], env_buf) { continue; }
                var scan: i64 = 0;
                while scan + needle.len <= env_buf.len {
                    let rel = find(env_buf[scan..], needle[..]);
                    if rel < 0 { break; }
                    let idx = scan + rel;
                    let before_ok = (idx == 0 || env_buf[idx - 1] == 0);
                    let after = idx + needle.len;
                    let after_ok = (after == env_buf.len || env_buf[after] == 0);
                    if before_ok && after_ok {
                        push_unique(out_pids, pid);
                        break;
                    }
                    scan = idx + 1;
                }
            }
            return;
        }
    }
    // macOS / BSD: query process table with environment via /bin/ps axeww.
    var argv: u8[>..] = [];
    argv.append("/bin/ps"); argv.push(0);
    argv.append("axeww"); argv.push(0);
    argv.append("-o"); argv.push(0);
    argv.append("pid=,pgid=,command="); argv.push(0);
    argv.push(0);
    let h = proc_spawn_ex(argv[..], "", "", true, "", true, false);
    if h < 0 { return; }
    var ps_out: u8[>..] = [];
    let start_ms = kboot_ddd::now_ms();
    while true {
        let _ = proc_read_out(h, ps_out, 65536);
        let st = proc_poll(h, 25);
        if st < 0 || (st & 4) != 0 { break; }
        if kboot_ddd::now_ms() - start_ms > 3000 {
            let _ = proc_kill(h, 9);
            break;
        }
    }
    let _ = proc_read_out(h, ps_out, 262144);
    let _ = proc_wait(h);
    proc_close(h);

    var pos: i64 = 0;
    while pos < ps_out.len {
        var end = pos;
        while end < ps_out.len && ps_out[end] != '\n' { end += 1; }
        var mpid: i32 = 0;
        var mpgid: i32 = 0;
        if parse_ps_match(ps_out[pos..end], session_id, self_pid, self_pgid, parent_pid, mpid, mpgid) {
            push_unique(out_pids, mpid);
            if is_safe_target(mpgid, self_pid, self_pgid, parent_pid) {
                push_unique(out_pgids, mpgid);
            }
        }
        pos = end + 1;
    }
}

fn collect_pgid_files(session_dir: const u8[:], parent_pid: i32, out_pgids: i32[>..]&) {
    var entries: u8[>..] = [];
    if !list_dir(session_dir, entries) { return; }
    let self_pid = c_getpid();
    let self_pgid = c_getpgrp();
    var pos: i64 = 0;
    while pos < entries.len {
        var end = pos;
        while end < entries.len && entries[end] != '\n' { end += 1; }
        let name = entries[pos..end];
        pos = end + 1;
        if ends_with(name, ".pgid") {
            let pgid = read_pgid_file(str(session_dir, "/", name)[..]);
            if is_safe_target(pgid, self_pid, self_pgid, parent_pid) {
                push_unique(out_pgids, pgid);
            }
        }
    }
}

fn remove_session_dir(session_dir: const u8[:]) {
    var entries: u8[>..] = [];
    if list_dir(session_dir, entries) {
        var pos: i64 = 0;
        while pos < entries.len {
            var end = pos;
            while end < entries.len && entries[end] != '\n' { end += 1; }
            let name = entries[pos..end];
            pos = end + 1;
            if name.len > 0 {
                let _ = delete_file(str(session_dir, "/", name)[..]);
            }
        }
    }
    let _ = delete_dir(session_dir);
}

// Reap all recorded process groups AND any escaped descendants carrying session_id:
// SIGTERM -> wait up to 1.5s -> SIGKILL survivors -> remove session dir.
fn sweep_session_dir(session_dir: const u8[:], session_id: const u8[:], parent_pid: i32) {
    var pgids: i32[>..] = [];
    var pids: i32[>..] = [];
    let self_pid = c_getpid();
    let self_pgid = c_getpgrp();

    collect_pgid_files(session_dir, parent_pid, pgids);
    collect_session_pids(session_id, parent_pid, pids, pgids);

    for i in pgids.len {
        if is_safe_target(pgids[i], self_pid, self_pgid, parent_pid) {
            let _ = c_kill(-pgids[i], 15);
            let _ = c_kill(pgids[i], 15);
        }
    }
    for i in pids.len {
        if is_safe_target(pids[i], self_pid, self_pgid, parent_pid) {
            let _ = c_kill(pids[i], 15);
        }
    }

    if pgids.len > 0 || pids.len > 0 {
        for _ in 30 {
            var any_alive = false;
            for i in pgids.len { if pgid_alive(pgids[i]) { any_alive = true; break; } }
            if !any_alive {
                for i in pids.len { if pid_alive(pids[i]) { any_alive = true; break; } }
            }
            if !any_alive { break; }
            sleep_ms(50);
        }
    }

    // Re-collect in case a dying process spawned another child during SIGTERM grace.
    collect_pgid_files(session_dir, parent_pid, pgids);
    collect_session_pids(session_id, parent_pid, pids, pgids);
    for i in pgids.len {
        if is_safe_target(pgids[i], self_pid, self_pgid, parent_pid) {
            let _ = c_kill(-pgids[i], 9);
            let _ = c_kill(pgids[i], 9);
        }
    }
    for i in pids.len {
        if is_safe_target(pids[i], self_pid, self_pgid, parent_pid) {
            let _ = c_kill(pids[i], 9);
        }
    }
    // Wait briefly for kernel reaping so ports and lockfiles are released before returning.
    if pgids.len > 0 || pids.len > 0 {
        for _ in 20 {
            var any_alive = false;
            for i in pgids.len { if pgid_alive(pgids[i]) { any_alive = true; break; } }
            if !any_alive {
                for i in pids.len { if pid_alive(pids[i]) { any_alive = true; break; } }
            }
            if !any_alive { break; }
            sleep_ms(25);
        }
    }

    remove_session_dir(session_dir);
}

// Reap any leftover session directories whose owning kact PID is no longer alive
// (and wait briefly if a previous kact for this workspace is actively shutting down).
fn reap_stale_sessions(base_dir: const u8[:]) {
    let pids_root = if base_dir.len == 0 || base_dir == "." { str(".kact/pids") } else { str(base_dir, "/.kact/pids") };
    var entries: u8[>..] = [];
    if !list_dir(pids_root[..], entries) { return; }
    let self_pid = c_getpid();
    var pos: i64 = 0;
    while pos < entries.len {
        var end = pos;
        while end < entries.len && entries[end] != '\n' { end += 1; }
        let name = entries[pos..end];
        pos = end + 1;
        let old_pid = parse_pos_i32(name);
        if old_pid <= 1 || old_pid == self_pid { continue; }
        let old_dir = str(pids_root[..], "/", name);
        if pid_alive(old_pid) && file_exists(str(old_dir[..], "/shutting_down")[..]) {
            for _ in 100 {
                if !pid_alive(old_pid) { break; }
                sleep_ms(100);
            }
        }
        if !pid_alive(old_pid) {
            var sid_buf: u8[>..] = [];
            let _ = read_file(str(old_dir[..], "/session.id")[..], sid_buf);
            let sid = trim(sid_buf[..]);
            sweep_session_dir(old_dir[..], sid, old_pid);
        }
    }
}

fn ensure_dir(dir: const u8[:]) {
    var cur: u8[>..] = [];
    for i in dir.len {
        let ch = dir[i];
        cur.push(ch);
        if ch == '/' && i > 0 { let _ = make_dir(cur[..]); }
    }
    if cur.len > 0 { let _ = make_dir(cur[..]); }
}

fn start(self_exe: const u8[:], base_dir: const u8[:], sg: SessionGuard&) {
    reap_stale_sessions(base_dir);
    let pid = c_getpid();
    sg.parent_pid = pid;
    var sid: u8[>..] = [];
    format(sid, pid, "-", kboot_ddd::now_ms());
    sg.session_id = kboot_ddd::clip(sid[..], 63);
    g_active_session_id = sg.session_id;
    let root = if base_dir.len == 0 || base_dir == "." { str(".kact/pids") } else { str(base_dir, "/.kact/pids") };
    var eff_root: u8[>..] = [];
    eff_root.append(root[..]);
    var sdir = str(eff_root[..], "/", pid);
    ensure_dir(sdir[..]);
    if !write_file(str(sdir[..], "/session.id")[..], sg.session_id[..]) {
        eff_root.clear();
        eff_root.append("/tmp/kact-pids");
        sdir = str(eff_root[..], "/", pid);
        ensure_dir(sdir[..]);
        let _ = write_file(str(sdir[..], "/session.id")[..], sg.session_id[..]);
    }
    sg.pids_root = kboot_ddd::clip(eff_root[..], 255);
    sg.session_dir = kboot_ddd::clip(sdir[..], 255);
    sg.next_seq = 0;
    sg.active = true;

    // Resolve kact executable path automatically if caller did not pass one.
    var exe_resolved: u8[>..] = [];
    if self_exe.len > 0 {
        if !realpath(self_exe, exe_resolved) || exe_resolved.len == 0 {
            exe_resolved.clear();
            exe_resolved.append(self_exe);
        }
    } else {
        let av = args();
        if av.len > 0 && av[0].len > 0 {
            if !realpath(av[0], exe_resolved) || exe_resolved.len == 0 {
                exe_resolved.clear();
                exe_resolved.append(av[0]);
            }
        }
    }

    // Spawn fate-sharing watchdog in its own process group (without KACT_SESSION_ID in env).
    if exe_resolved.len > 0 {
        var argv: u8[>..] = [];
        argv.append(exe_resolved[..]); argv.push(0);
        argv.append("__watchdog"); argv.push(0);
        argv.append(str(pid)[..]); argv.push(0);
        argv.append(sg.session_id[..]); argv.push(0);
        argv.append(sg.session_dir[..]); argv.push(0);
        argv.push(0);
        sg.watchdog_handle = proc_spawn_ex(argv[..], "", "", true, "", true, true);
    }
}

fn alloc_pgid_file(sg: SessionGuard&, out: u8[>..]&) {
    out.clear();
    if !sg.active || sg.session_dir.len == 0 { return; }
    sg.next_seq += 1;
    format(out, sg.session_dir[..], "/", sg.next_seq, ".pgid");
}

fn mark_shutting_down(sg: SessionGuard&) {
    if !sg.active || sg.session_dir.len == 0 { return; }
    let _ = write_file(str(sg.session_dir[..], "/shutting_down")[..], "1");
}

fn stop_clean(sg: SessionGuard&) {
    if !sg.active { return; }
    mark_shutting_down(sg);
    // Stop watchdog first so it doesn't race with our clean sweep.
    if sg.watchdog_handle >= 0 {
        let _ = terminate_and_reap(sg.watchdog_handle, 0, 750);
        sg.watchdog_handle = -1;
    }
    sweep_session_dir(sg.session_dir[..], sg.session_id[..], sg.parent_pid);
    if g_active_session_id[..] == sg.session_id[..] {
        g_active_session_id = "";
    }
    sg.active = false;
}

// Entry point for `kact __watchdog <parent_pid> <session_id> <session_dir>`.
// Monitors parent liveness via getppid() (immune to PID reuse) and sweeps the
// entire session tree the instant the parent dies by SIGKILL or crash.
fn run_watchdog(parent_pid_raw: const u8[:], session_id: const u8[:], session_dir: const u8[:]) -> i32 {
    install_cancel_handlers();
    let parent_pid = parse_pos_i32(parent_pid_raw);
    if parent_pid <= 1 || !valid_session_id(session_id) || session_dir.len == 0 { return 2; }
    while !is_cancelled() {
        if c_getppid() != parent_pid || !pid_alive(parent_pid) {
            sweep_session_dir(session_dir, session_id, parent_pid);
            return 0;
        }
        sleep_ms(120);
    }
    return 0;
}
