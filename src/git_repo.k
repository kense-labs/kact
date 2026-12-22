namespace git_repo;

import std;
import os;
import base64;
import .val;
import .crypto;

// Find nearest parent directory containing `.git` (dir or file).
fn find_git_dir(start_path: const u8[:]) -> u8[>..], bool {
    var cur = val::path_abs(start_path);
    loop {
        let dotgit = val::path_join(cur, ".git");
        let k = stat_kind(dotgit, true);
        if k == 2 {
            return dotgit, true;
        }
        if k == 1 {
            // Worktree / submodule pointer: "gitdir: <path>"
            var txt: u8[>..] = [];
            if read_file(dotgit, txt) {
                let t = trim(txt);
                if starts_with(t, "gitdir:") {
                    let target = trim(t[7..]);
                    if target.len > 0 && target[0] == '/' { return str(target), true; }
                    return val::path_clean(val::path_join(cur, target)), true;
                }
            }
        }
        let next_cur = str(val::path_dir(cur));
        if next_cur == cur { break; }
        cur.clear();
        cur.append(next_cur);
    }
    return str(""), false;
}

// Read `.git/HEAD` -> returns ref like "refs/heads/main" (or "" if detached/missing).
fn find_git_ref(repo_path: const u8[:]) -> u8[>..], bool {
    let gdir, ok = find_git_dir(repo_path);
    if !ok { return str(""), false; }
    var head: u8[>..] = [];
    if !read_file(val::path_join(gdir, "HEAD"), head) { return str(""), false; }
    let t = trim(head);
    if starts_with(t, "ref:") {
        return str(trim(t[4..])), true;
    }
    // Detached HEAD: try finding matching tag in refs/tags
    return str(""), false;
}

fn lookup_ref_sha(gdir: const u8[:], ref_name: const u8[:]) -> u8[>..], bool {
    var loose: u8[>..] = [];
    if read_file(val::path_join(gdir, ref_name), loose) {
        let t = trim(loose);
        if t.len >= 40 { return str(t[..40]), true; }
    }
    var packed: u8[>..] = [];
    if read_file(val::path_join(gdir, "packed-refs"), packed) {
        var pos: i64 = 0;
        while pos < packed.len {
            var nl = pos;
            while nl < packed.len && packed[nl] != '\n' { nl += 1; }
            let line = trim(packed[pos..nl]);
            if line.len > 41 && line[0] != '#' && line[0] != '^' {
                let sp = find(line, " ");
                if sp >= 40 {
                    let rname = trim(line[sp + 1..]);
                    if rname == ref_name {
                        return str(line[..sp]), true;
                    }
                }
            }
            pos = nl + 1;
        }
    }
    return str(""), false;
}

// Find current HEAD commit SHA (40 hex chars).
fn find_git_sha(repo_path: const u8[:]) -> u8[>..], bool {
    let gdir, ok = find_git_dir(repo_path);
    if !ok { return str(""), false; }
    var head: u8[>..] = [];
    if !read_file(val::path_join(gdir, "HEAD"), head) { return str(""), false; }
    let t = trim(head);
    if starts_with(t, "ref:") {
        return lookup_ref_sha(gdir, trim(t[4..]));
    }
    if t.len >= 40 { return str(t[..40]), true; }
    return str(""), false;
}

// Parse remote URL from `.git/config` for `[remote "<remote_name>"]`.
fn find_git_remote_url(repo_path: const u8[:], remote_name: const u8[:]) -> u8[>..], bool {
    let gdir, ok = find_git_dir(repo_path);
    if !ok { return str(""), false; }
    var cfg: u8[>..] = [];
    if !read_file(val::path_join(gdir, "config"), cfg) { return str(""), false; }
    let target_hdr = str("[remote \"", remote_name, "\"]");
    var in_sec = false;
    var pos: i64 = 0;
    while pos < cfg.len {
        var nl = pos;
        while nl < cfg.len && cfg[nl] != '\n' { nl += 1; }
        let line = trim(cfg[pos..nl]);
        if line.len > 0 && line[0] == '[' {
            in_sec = (line == target_hdr);
        } else if in_sec {
            let eq = find(line, "=");
            if eq > 0 && trim(line[..eq]) == "url" {
                return str(trim(line[eq + 1..])), true;
            }
        }
        pos = nl + 1;
    }
    return str(""), false;
}

// Extract "owner/repo" slug from a GitHub URL (HTTPS or SSH).
fn parse_github_slug(url: const u8[:], github_instance: const u8[:]) -> u8[>..], bool {
    var u = trim(url);
    if ends_with(u, "/") { u = u[..u.len - 1]; }
    if ends_with(u, ".git") { u = u[..u.len - 4]; }
    // Look for github_instance (e.g. "github.com")
    let gi = if github_instance.len > 0 { github_instance } else { "github.com" };
    let idx = find(u, gi);
    if idx < 0 { return str(""), false; }
    var rest = u[idx + gi.len..];
    if rest.len == 0 { return str(""), false; }
    let has_colon = rest[0] == ':';
    if rest[0] == ':' || rest[0] == '/' { rest = rest[1..]; }
    else { return str(""), false; }
    // Handle optional port (e.g. :443/owner/repo)
    if has_colon && find(u, "://") >= 0 {
        let sl = find(rest, "/");
        if sl <= 0 { return str(""), false; }
        rest = rest[sl + 1..];
    }
    let sl = find(rest, "/");
    if sl <= 0 || sl + 1 >= rest.len { return str(""), false; }
    return str(rest), true;
}

fn find_github_repo(repo_path: const u8[:], github_instance: const u8[:], remote_name: const u8[:]) -> u8[>..], bool {
    let rname = if remote_name.len > 0 { remote_name } else { "origin" };
    let url, ok = find_git_remote_url(repo_path, rname);
    if !ok { return str(""), false; }
    return parse_github_slug(url, github_instance);
}

// ---- Run `git` subprocess helper ----

fn run_git_cmd_auth(cwd_path: const u8[:], args_list: const u8[:][:],
                    auth_url: const u8[:], token: const u8[:],
                    stdout_out: u8[>..]&, stderr_out: u8[>..]&) -> i32 {
    var argv: u8[>..] = [];
    argv.append("git");
    argv.push(0);
    for a in args_list {
        argv.append(a);
        argv.push(0);
    }
    argv.push(0);

    var envb: u8[>..] = [];
    envb.append("GIT_TERMINAL_PROMPT=0");
    envb.push(0);
    if token.len > 0 && starts_with(auth_url, "https://") {
        // Scope extraheader to the HTTPS origin via env so token never appears in argv or .git/config
        let host_rest = auth_url[8..];
        let sl = find(host_rest, "/");
        let origin = if sl > 0 { auth_url[..8 + sl] } else { auth_url };
        var b64: u8[>..] = [];
        base64::encode(b64, str("x-access-token:", token)[..]);
        envb.append("GIT_CONFIG_COUNT=1");
        envb.push(0);
        format(envb, "GIT_CONFIG_KEY_0=http.", origin, "/.extraheader");
        envb.push(0);
        format(envb, "GIT_CONFIG_VALUE_0=AUTHORIZATION: basic ", b64[..]);
        envb.push(0);
    }
    envb.push(0);

    let pid = proc_spawn_ex(argv, cwd_path, envb, true, "", true, true);
    if pid <= 0 { return -1; }
    var out_done = false;
    var err_done = false;
    while !out_done || !err_done {
        let _ = proc_poll(pid, 100);
        if !out_done {
            let r = proc_read_out(pid, stdout_out, 65536);
            if r == 0 || r == -1 { out_done = true; }
        }
        if !err_done {
            let r = proc_read_err(pid, stderr_out, 65536);
            if r == 0 || r == -1 { err_done = true; }
        }
    }
    let rc = proc_wait(pid);
    proc_close(pid);
    return rc;
}

fn run_git_cmd(cwd_path: const u8[:], args_list: const u8[:][:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) -> i32 {
    return run_git_cmd_auth(cwd_path, args_list, "", "", stdout_out, stderr_out);
}

// Atomic cross-thread / cross-process lock using symlink creation (atomic on POSIX).
// Falls back cleanly if symlink is unsupported (e.g. non-elevated Windows).
fn acquire_dir_lock(lock_path: const u8[:], timeout_ms: i64) -> bool {
    let tag = str("pid=", getpid(), "-", clock_ns());
    let deadline = clock_ns() + timeout_ms * 1000000;
    var attempts: i32 = 0;
    loop {
        if symlink(tag, lock_path) {
            return true;
        }
        // Check if lock exists (if stat_kind == 0 after failure, symlink unsupported on this FS -> proceed unlocked)
        let lk = stat_kind(lock_path, false);
        if lk == 0 {
            return false;
        }
        // Reclaim stale lock older than 120s
        let mt = stat_mtime(lock_path, false);
        let now_sec = time_ns() / 1000000000;
        if mt > 0 && now_sec - mt > 120 {
            let _ = delete_file(lock_path);
            continue;
        }
        if clock_ns() >= deadline {
            return false;
        }
        sleep_ms(25);
        attempts += 1;
        if attempts > 4000 { return false; }
    }
    return false;
}

fn release_dir_lock(lock_path: const u8[:]) {
    let _ = delete_file(lock_path);
}

fn is_valid_cached_action(dest: const u8[:]) -> bool {
    if !is_dir(dest) { return false; }
    return stat_kind(val::path_join(dest, ".git"), true) != 0 ||
           file_exists(val::path_join(dest, "action.yml")) ||
           file_exists(val::path_join(dest, "action.yaml"));
}

// Fetch / clone a remote GitHub action into cache_dir/act-<hash> with atomic lockfile + staging
// and return the checked-out local directory path.
fn fetch_remote_action(cache_dir: const u8[:], clone_url: const u8[:], ref_name: const u8[:],
                       token: const u8[:], offline_mode: bool) -> u8[>..], u8[>..] {
    let key = str(clone_url, "@", ref_name);
    let h = kact_crypto::sha256_hex(key);
    let dest = val::path_join(cache_dir, str("act-", h[..16]));

    if is_valid_cached_action(dest) {
        return dest, str("");
    }
    if offline_mode {
        return str(""), str("offline mode enabled and action not cached: ", key);
    }

    let _ = val::mkdir_all(cache_dir);
    let lock_path = str(dest, ".lock");
    let locked = acquire_dir_lock(lock_path, 60000);

    // Double-check after acquiring lock (another concurrent worker may have just finished cloning!)
    if is_valid_cached_action(dest) {
        if locked { release_dir_lock(lock_path); }
        return dest, str("");
    }

    // Clone into a private staging dir then rename atomically into `dest`
    let stage = str(dest, ".tmp-", getpid(), "-", clock_ns());
    let _ = val::remove_all(stage);

    // Pass token via GIT_CONFIG_* env header (never in argv, .git/config, or error logs)
    var cloned = false;
    var last_err: u8[>..] = [];
    var out1: u8[>..] = [];
    var err1: u8[>..] = [];
    var c1: const u8[:][>..] = ["clone", "--depth", "1", "--branch", ref_name, clone_url, stage];
    let rc1 = run_git_cmd_auth("", c1[..], clone_url, token, out1, err1);
    if rc1 == 0 {
        cloned = true;
    } else {
        // Fallback for full commit SHA or unadvertised ref: init + fetch --depth 1 + checkout FETCH_HEAD
        let _ = val::remove_all(stage);
        let _ = val::mkdir_all(stage);
        var out2: u8[>..] = [];
        var err2: u8[>..] = [];
        var c_init: const u8[:][>..] = ["init"];
        if run_git_cmd(stage, c_init[..], out2, err2) != 0 {
            last_err = str("git init failed for ", clone_url, ": ", err2);
        } else {
            var c_rem: const u8[:][>..] = ["remote", "add", "origin", clone_url];
            let _ = run_git_cmd(stage, c_rem[..], out2, err2);
            out2.clear(); err2.clear();
            var c_fetch: const u8[:][>..] = ["fetch", "--depth", "1", "origin", ref_name];
            let rc_fetch = run_git_cmd_auth(stage, c_fetch[..], clone_url, token, out2, err2);
            if rc_fetch != 0 {
                out2.clear(); err2.clear();
                var c_full: const u8[:][>..] = ["fetch", "origin"];
                if run_git_cmd_auth(stage, c_full[..], clone_url, token, out2, err2) != 0 {
                    last_err = str("unable to clone ", clone_url, "@", ref_name, ": ", trim(err2));
                } else {
                    out2.clear(); err2.clear();
                    var c_co2: const u8[:][>..] = ["checkout", ref_name];
                    if run_git_cmd(stage, c_co2[..], out2, err2) != 0 {
                        last_err = str("unable to checkout ", ref_name, " in ", clone_url, ": ", trim(err2));
                    } else {
                        cloned = true;
                    }
                }
            } else {
                out2.clear(); err2.clear();
                var c_co: const u8[:][>..] = ["checkout", "FETCH_HEAD"];
                if run_git_cmd(stage, c_co[..], out2, err2) != 0 {
                    last_err = str("unable to checkout FETCH_HEAD for ", clone_url, "@", ref_name, ": ", trim(err2));
                } else {
                    cloned = true;
                }
            }
        }
    }

    if !cloned {
        let _ = val::remove_all(stage);
        if locked { release_dir_lock(lock_path); }
        return str(""), last_err;
    }

    let _ = val::remove_all(dest);
    if !rename_file(stage, dest) {
        // If another writer won the race without symlink lock, reuse valid dest
        let _ = val::remove_all(stage);
        if !is_valid_cached_action(dest) {
            if locked { release_dir_lock(lock_path); }
            return str(""), str("failed to move cloned action into cache: ", dest);
        }
    }
    if locked { release_dir_lock(lock_path); }
    return dest, str("");
}
