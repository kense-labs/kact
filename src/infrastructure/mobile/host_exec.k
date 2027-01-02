// Infrastructure Layer: Pure-K Host Process Execution, Binary Discovery, Path Helpers & File Stamps.
// Zero zombies: bounded drain + SIGTERM -> SIGKILL + proc_wait + proc_close on timeout or Ctrl+C.

namespace host_exec;

import std;
import os;
import kboot_ddd;

struct FileStamp {
    rel_path: u8[..255] = "",
    mtime: i64 = 0,
    size: i64 = 0,
}

fn push_arg(argv: u8[>..]&, s: const u8[:]) {
    argv.append(s);
    argv.push(0);
}

fn terminate_and_reap(h: i64, grace_ms: i32 = 500) -> i32 {
    if h < 0 { return -1; }
    let _ = proc_kill(h, 15);
    var drain: u8[>..] = [];
    var exited = false;
    let steps = if grace_ms > 0 { (grace_ms + 24) / 25 } else { 0 };
    for _ in steps {
        drain.clear();
        let _ = proc_read_out(h, drain, 16384);
        let _ = proc_read_err(h, drain, 16384);
        let st = proc_poll(h, 25);
        if st < 0 || (st & 4) != 0 { exited = true; break; }
    }
    if !exited { let _ = proc_kill(h, 9); }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

fn run_bin(bin_path: const u8[:], extra_args: const u8[:], stdin_data: const u8[:],
           stdout_out: u8[>..]&, stderr_out: u8[>..]&, timeout_ms: i32) -> i32 {
    stdout_out.clear();
    stderr_out.clear();
    if bin_path.len == 0 {
        stderr_out.append("executable not found");
        return -1;
    }
    var argv: u8[>..] = [];
    push_arg(argv, bin_path);
    argv.append(extra_args);
    argv.push(0);

    let h = proc_spawn_ex(argv[..], "", "", true, stdin_data, true, true);
    if h < 0 {
        stderr_out.append("failed to spawn process");
        return -1;
    }
    let start = kboot_ddd::now_ms();
    let max_out: i64 = 8388608;
    let max_err: i64 = 1048576;
    var aborted = false;
    var timed_out = false;
    var discard: u8[>..] = [];
    while true {
        if stdout_out.len < max_out {
            let _ = proc_read_out(h, stdout_out, 65536);
        } else {
            discard.clear();
            let _ = proc_read_out(h, discard, 65536);
        }
        if stderr_out.len < max_err {
            let _ = proc_read_err(h, stderr_out, 32768);
        } else {
            discard.clear();
            let _ = proc_read_err(h, discard, 32768);
        }
        let st = proc_poll(h, 40);
        if st < 0 || (st & 4) != 0 { break; }
        if is_cancelled() { aborted = true; break; }
        if timeout_ms > 0 && (kboot_ddd::now_ms() - start) >= timeout_ms {
            stderr_out.append("\ncommand timed out\n");
            aborted = true; timed_out = true;
            break;
        }
    }
    if aborted {
        return terminate_and_reap(h, if timed_out { 0 } else { 500 });
    }
    while stdout_out.len < max_out {
        if proc_read_out(h, stdout_out, 65536) <= 0 { break; }
    }
    while stderr_out.len < max_err {
        if proc_read_err(h, stderr_out, 32768) <= 0 { break; }
    }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

fn is_regular_file(path: const u8[:]) -> bool {
    return stat_kind(path, true) == 1;
}

fn find_bin_in_path(name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var penv: u8[>..] = [];
    if !env("PATH", penv) || penv.len == 0 { return false; }
    var pos: i64 = 0;
    while pos < penv.len {
        var end = pos;
        while end < penv.len && penv[end] != ':' { end += 1; }
        let dir = trim(penv[pos..end]);
        pos = end + 1;
        if dir.len == 0 { continue; }
        let cand = str(dir, "/", name);
        if is_regular_file(cand[..]) {
            out.append(cand[..]);
            return true;
        }
    }
    return false;
}

fn find_bin(name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if find_bin_in_path(name, out) { return true; }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p0 = str(home[..], "/.klang/bin/", name);
        if is_regular_file(p0[..]) { out.append(p0[..]); return true; }
        let p1 = str(home[..], "/.local/bin/", name);
        if is_regular_file(p1[..]) { out.append(p1[..]); return true; }
        let p2 = str(home[..], "/.cargo/bin/", name);
        if is_regular_file(p2[..]) { out.append(p2[..]); return true; }
    }
    let dirs: const u8[:][15] = [
        "/opt/homebrew/opt/llvm/bin/",
        "/opt/homebrew/opt/llvm@21/bin/",
        "/opt/homebrew/opt/llvm@20/bin/",
        "/opt/homebrew/opt/llvm@19/bin/",
        "/opt/homebrew/opt/lld/bin/",
        "/opt/homebrew/opt/lld@21/bin/",
        "/opt/homebrew/opt/lld@20/bin/",
        "/opt/homebrew/bin/",
        "/usr/local/opt/llvm/bin/",
        "/usr/local/opt/lld/bin/",
        "/usr/local/bin/",
        "/usr/bin/",
        "/bin/",
        "/usr/sbin/",
        "/sbin/",
    ];
    for i in dirs.len {
        let cand = str(dirs[i], name);
        if is_regular_file(cand[..]) {
            out.append(cand[..]);
            return true;
        }
    }
    return false;
}

fn mkdir_all(path: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    if is_dir(path) { return true; }
    var pos: i64 = 0;
    if path[0] == '/' { pos = 1; }
    while pos <= path.len {
        var next = pos;
        while next < path.len && path[next] != '/' { next += 1; }
        if next > 0 {
            let sub = path[..next];
            if !is_dir(sub) {
                if !make_dir(sub) && !is_dir(sub) { return false; }
            }
        }
        pos = next + 1;
    }
    return is_dir(path);
}

fn is_ignored_dir(name: const u8[:]) -> bool {
    return name == ".git" || name == ".kact" || name == ".kmobile" || name == "node_modules" ||
           name == "build" || name == "target" || name == ".venv" || name == "__pycache__";
}

// Lightweight Pure-K recursive file stamp scanner for mobile project hot-reload.
fn scan_mobile_sources(root_dir: const u8[:], out: FileStamp[>..]&) {
    out.clear();
    var stack: u8[..255][>..] = [];
    stack.push("");
    var entries_raw: u8[>..] = [];
    while stack.len > 0 && out.len < 4096 {
        let rel_dir = stack[stack.len - 1];
        stack.pop();
        let full_dir = if rel_dir.len == 0 { str(root_dir) } else { str(root_dir, "/", rel_dir[..]) };
        entries_raw.clear();
        if !list_dir(full_dir[..], entries_raw) { continue; }
        var pos: i64 = 0;
        while pos < entries_raw.len {
            var end = pos;
            while end < entries_raw.len && entries_raw[end] != '\n' { end += 1; }
            let name = entries_raw[pos..end];
            pos = end + 1;
            if name.len == 0 { continue; }
            let rel_p = if rel_dir.len == 0 { str(name) } else { str(rel_dir[..], "/", name) };
            if rel_p.len > 255 { continue; }
            let full_p = str(root_dir, "/", rel_p[..]);
            let kind = stat_kind(full_p[..], false);
            if kind == 2 {
                if is_ignored_dir(name) { continue; }
                stack.push(kboot_ddd::clip(rel_p[..], 255));
            } else if kind == 1 {
                out.push(FileStamp {
                    rel_path: kboot_ddd::clip(rel_p[..], 255),
                    mtime: stat_mtime(full_p[..], false),
                    size: stat_size(full_p[..], false),
                });
            }
        }
    }
}

fn find_stamp(snaps: const FileStamp[:], rel_path: const u8[:]) -> i64 {
    for i in snaps.len {
        if snaps[i].rel_path[..] == rel_path { return i; }
    }
    return -1;
}

fn diff_snapshots(prev: const FileStamp[:], curr: const FileStamp[:], changed_out: u8[..255][>..]&) {
    changed_out.clear();
    for i in curr.len {
        let p = curr[i].rel_path[..];
        let pi = find_stamp(prev, p);
        if pi < 0 || prev[pi].mtime != curr[i].mtime || prev[pi].size != curr[i].size {
            changed_out.push(curr[i].rel_path);
        }
    }
    for i in prev.len {
        let p = prev[i].rel_path[..];
        if find_stamp(curr, p) < 0 {
            changed_out.push(prev[i].rel_path);
        }
    }
}
