// Infrastructure Layer: Persistent Multi-OS / Multi-Arch SSH Runner Registry & Executor
// Supports:
//   - Direct SSH hosts & `~/.ssh/config` aliases (e.g. `ssh 4090` with optional user/port/key)
//   - Multi-hop Jump Hosts:
//       * `nested`: SSH to jump host, then run `ssh` / `scp` from jump host (e.g. `ssh 4090` -> `ssh toyou`,
//                   honoring the jump host's own `~/.ssh/config` and SSH keys!)
//       * `proxyjump`: OpenSSH `-o ProxyJump=<jump>` direct tunnel using local keys
//   - Windows / macOS / Linux × amd64 / arm64 build runners persisted in `$HOME/.kact/runners.db`.

namespace ssh_runners;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import .state_store;
import .k3s_admin;
import .process_guard;

struct SshRunner {
    id: i64 = 0,
    name: u8[..63] = "",
    host: u8[..127] = "",          // Hostname, IP, or ~/.ssh/config alias (e.g. "4090", "toyou")
    port: i32 = 0,                 // 0 = inherit from ~/.ssh/config (default 22)
    username: u8[..63] = "",       // Empty = inherit from ~/.ssh/config
    auth_key_path: u8[..255] = "",
    jump_host: u8[..127] = "",     // Optional jump host / bastion alias (e.g. "4090")
    jump_mode: u8[..15] = "nested",// nested | proxyjump
    os_kind: u8[..15] = "linux",   // linux | macos | windows
    arch: u8[..15] = "amd64",      // amd64 | arm64
    labels: u8[..127] = "",
    work_dir: u8[..255] = "",
    kact_bin: u8[..127] = "kact",
    status: u8[..15] = "unknown",  // unknown | online | offline
    last_probe_msg: u8[..255] = "",
    last_probe_ms: i64 = 0,
    created_at_ms: i64 = 0,
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn is_safe_host(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 127 || s[0] == '-' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == ':';
        if !ok { return false; }
    }
    return true;
}

fn is_safe_jump_host(s: const u8[:]) -> bool {
    if s.len == 0 { return true; }
    if s.len > 127 || s[0] == '-' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == ':' || c == '@' || c == ',';
        if !ok { return false; }
    }
    return true;
}

fn is_safe_user(s: const u8[:]) -> bool {
    if s.len == 0 { return true; } // Empty = inherit from ~/.ssh/config
    if s.len > 63 || s[0] == '-' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '@';
        if !ok { return false; }
    }
    return true;
}

fn is_safe_remote_path(s: const u8[:], max_len: i64) -> bool {
    if s.len > max_len { return false; }
    if s.len > 0 && (s[0] == '-' || s[s.len - 1] == '\\') { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' ||
                 c == '/' || c == '\\' || c == ':' || c == '~' || c == '+' || c == '@';
        if !ok { return false; }
    }
    return true;
}

fn is_safe_labels(s: const u8[:]) -> bool {
    if s.len > 127 { return false; }
    for i in s.len {
        let c = s[i];
        if c < 0x20 || c == 0x7f || c == '\'' || c == '"' || c == '`' || c == '$' || c == ';' || c == '|' || c == '&' { return false; }
    }
    return true;
}

fn is_valid_os(s: const u8[:]) -> bool {
    return s == "linux" || s == "macos" || s == "windows";
}

fn is_valid_arch(s: const u8[:]) -> bool {
    return s == "amd64" || s == "arm64";
}

fn is_valid_jump_mode(s: const u8[:]) -> bool {
    return s.len == 0 || s == "nested" || s == "proxyjump";
}

fn resolve_runners_db_path(out: u8[>..]&) {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_RUNNERS_DB", env_p) && env_p.len > 0 {
        out.append(env_p[..]);
        return;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        format(out, home[..], "/.kact/runners.db");
        return;
    }
    out.append(".kact/runners.db");
}

fn open_runners_db() -> kboot_orm::Db, kboot_ddd::DomainError {
    var path: u8[>..] = [];
    resolve_runners_db_path(path);
    if path[..] != ":memory:" {
        state_store::ensure_parent_dir(path[..]);
    }
    var db, err = kboot_orm::db_open_sqlite(path[..]);
    if kboot_ddd::is_err(err) { return db, err; }
    // Fast-path: skip CREATE/ALTER DDL on warm DBs that already have jump_mode column
    var has_schema = false;
    let cstmt, cerr = kboot_orm::db_prepare(db, "SELECT 1 FROM pragma_table_info('ssh_runners') WHERE name='jump_mode' LIMIT 1");
    if !kboot_ddd::is_err(cerr) {
        if kboot_orm::sqlite_step(cstmt) == kboot_orm::SQLITE_ROW { has_schema = true; }
        kboot_orm::sqlite_finalize(cstmt);
    }
    if !has_schema {
        var ddl: u8[>..] = [];
        ddl.append("PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;");
        ddl.append("CREATE TABLE IF NOT EXISTS ssh_runners (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, host TEXT NOT NULL, port INTEGER NOT NULL DEFAULT 0, username TEXT NOT NULL DEFAULT '', auth_key_path TEXT NOT NULL DEFAULT '', jump_host TEXT NOT NULL DEFAULT '', jump_mode TEXT NOT NULL DEFAULT 'nested', os_kind TEXT NOT NULL DEFAULT 'linux', arch TEXT NOT NULL DEFAULT 'amd64', labels TEXT NOT NULL DEFAULT '', work_dir TEXT NOT NULL DEFAULT '', kact_bin TEXT NOT NULL DEFAULT 'kact', status TEXT NOT NULL DEFAULT 'unknown', last_probe_msg TEXT NOT NULL DEFAULT '', last_probe_ms INTEGER NOT NULL DEFAULT 0, created_at_ms INTEGER NOT NULL DEFAULT 0);");
        let merr = kboot_orm::db_exec(db, ddl[..]);
        if kboot_ddd::is_err(merr) {
            kboot_orm::db_close(db);
            return db, merr;
        }
        let _ = kboot_orm::db_exec(db, "ALTER TABLE ssh_runners ADD COLUMN jump_host TEXT NOT NULL DEFAULT '';");
        let _ = kboot_orm::db_exec(db, "ALTER TABLE ssh_runners ADD COLUMN jump_mode TEXT NOT NULL DEFAULT 'nested';");
    } else {
        let _ = kboot_orm::db_exec(db, "PRAGMA busy_timeout=5000;");
    }
    return db, kboot_ddd::ok_err();
}

// Parse non-wildcard `Host` aliases from `~/.ssh/config` (names only, never secrets/keys)
fn list_ssh_config_hosts_json(out: u8[>..]&) {
    out.clear();
    out.append("{\"ok\":true,\"hosts\":[");
    var home: u8[>..] = [];
    if !env("HOME", home) || home.len == 0 {
        out.append("]}");
        return;
    }
    let cfg_path = str(home[..], "/.ssh/config");
    var buf: u8[>..] = [];
    if !file_exists(cfg_path[..]) || !read_file(cfg_path[..], buf) {
        out.append("]}");
        return;
    }
    var emitted: i64 = 0;
    var pos: i64 = 0;
    while pos < buf.len {
        var end = pos;
        while end < buf.len && buf[end] != '\n' { end += 1; }
        let ln = trim(buf[pos..end]);
        pos = end + 1;
        if ln.len < 6 || ln[0] == '#' { continue; }
        // Case-insensitive "Host " prefix
        let is_host = (ln[0] == 'H' || ln[0] == 'h') && (ln[1] == 'o' || ln[1] == 'O') &&
                      (ln[2] == 's' || ln[2] == 'S') && (ln[3] == 't' || ln[3] == 'T') &&
                      (ln[4] == ' ' || ln[4] == '\t');
        if !is_host { continue; }
        let rest = trim(ln[5..]);
        var i: i64 = 0;
        while i < rest.len {
            while i < rest.len && (rest[i] == ' ' || rest[i] == '\t') { i += 1; }
            var j = i;
            while j < rest.len && rest[j] != ' ' && rest[j] != '\t' && rest[j] != '#' { j += 1; }
            if j > i {
                let tok = rest[i..j];
                if find(tok, "*") < 0 && find(tok, "?") < 0 && find(tok, "!") < 0 && is_safe_host(tok) {
                    if emitted > 0 { out.push(','); }
                    jesc(out, tok);
                    emitted += 1;
                }
            }
            if j < rest.len && rest[j] == '#' { break; }
            i = j;
        }
    }
    out.append("]}");
}

fn format_runner_json(r: const SshRunner&, out: u8[>..]&) {
    format(out, "{\"id\":", r.id, ",\"name\":"); jesc(out, r.name[..]);
    out.append(",\"host\":"); jesc(out, r.host[..]);
    format(out, ",\"port\":", r.port);
    out.append(",\"username\":"); jesc(out, r.username[..]);
    out.append(",\"authKeyPath\":"); jesc(out, r.auth_key_path[..]);
    out.append(",\"jumpHost\":"); jesc(out, r.jump_host[..]);
    out.append(",\"jumpMode\":"); jesc(out, r.jump_mode[..]);
    out.append(",\"os\":"); jesc(out, r.os_kind[..]);
    out.append(",\"arch\":"); jesc(out, r.arch[..]);
    out.append(",\"labels\":"); jesc(out, r.labels[..]);
    out.append(",\"workDir\":"); jesc(out, r.work_dir[..]);
    out.append(",\"kactBin\":"); jesc(out, r.kact_bin[..]);
    out.append(",\"status\":"); jesc(out, r.status[..]);
    out.append(",\"lastProbeMsg\":"); jesc(out, r.last_probe_msg[..]);
    format(out, ",\"lastProbeMs\":", r.last_probe_ms, ",\"createdAtMs\":", r.created_at_ms, "}");
}

fn list_runners(out: SshRunner[>..]&) {
    out.clear();
    var db, err = open_runners_db();
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::db_close(db);
    let stmt, perr = kboot_orm::db_prepare(db, "SELECT id, name, host, port, username, auth_key_path, jump_host, jump_mode, os_kind, arch, labels, work_dir, kact_bin, status, last_probe_msg, last_probe_ms, created_at_ms FROM ssh_runners ORDER BY id ASC");
    if kboot_ddd::is_err(perr) { return; }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = SshRunner { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); r.name = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.host = kboot_ddd::clip(b[..], 127);
        r.port = kboot_orm::sqlite_col_int(stmt, 3) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.username = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.auth_key_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); r.jump_host = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 7, b); r.jump_mode = kboot_ddd::clip(if b.len > 0 { b[..] } else { "nested" }, 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 8, b); r.os_kind = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 9, b); r.arch = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 10, b); r.labels = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 11, b); r.work_dir = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 12, b); r.kact_bin = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 13, b); r.status = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 14, b); r.last_probe_msg = kboot_ddd::clip(b[..], 255);
        r.last_probe_ms = kboot_orm::sqlite_col_int(stmt, 15);
        r.created_at_ms = kboot_orm::sqlite_col_int(stmt, 16);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn find_runner_by_id(id: i64, out: SshRunner&) -> bool {
    var rs: SshRunner[>..] = [];
    list_runners(rs);
    for i in rs.len {
        if rs[i].id == id { out = rs[i]; return true; }
    }
    return false;
}

fn find_runner_by_name(name: const u8[:], out: SshRunner&) -> bool {
    var rs: SshRunner[>..] = [];
    list_runners(rs);
    for i in rs.len {
        if rs[i].name[..] == name { out = rs[i]; return true; }
    }
    return false;
}

fn append_runners_json_array(out: u8[>..]&) {
    var rs: SshRunner[>..] = [];
    list_runners(rs);
    out.push('[');
    for i in rs.len {
        if i > 0 { out.push(','); }
        format_runner_json(rs[i], out);
    }
    out.push(']');
}

fn add_runner_json(edit_id: i64, name: const u8[:], host: const u8[:], port: i64, username: const u8[:],
                   auth_key_path: const u8[:], jump_host: const u8[:], jump_mode: const u8[:],
                   os_kind: const u8[:], arch: const u8[:],
                   labels: const u8[:], work_dir: const u8[:], kact_bin: const u8[:],
                   out: u8[>..]&) -> i32 {
    let eff_name = if name.len > 0 { name } else { host };
    let eff_port: i32 = if port <= 0 { 0 } else if port > 65535 { -1 } else { port as! i32 };
    let eff_os = if os_kind.len > 0 { os_kind } else { "linux" };
    let eff_arch = if arch.len > 0 { arch } else { "amd64" };
    let eff_jmode = if jump_mode.len > 0 { jump_mode } else { "nested" };
    let eff_kact = if kact_bin.len > 0 { kact_bin } else if eff_os == "windows" { "kact.exe" } else { "kact" };
    let eff_dir = if work_dir.len > 0 { work_dir } else if eff_os == "windows" { "C:/kact-builds" } else { "/tmp/kact-builds" };

    if !k3s_admin::is_safe_k8s_name(eff_name) || !is_safe_host(host) || eff_port < 0 || !is_safe_user(username) ||
       !is_safe_jump_host(jump_host) || !is_valid_jump_mode(eff_jmode) ||
       (eff_jmode != "proxyjump" && find(jump_host, ",") >= 0) ||
       !is_valid_os(eff_os) || !is_valid_arch(eff_arch) ||
       !is_safe_remote_path(auth_key_path, 255) || !is_safe_labels(labels) ||
       !is_safe_remote_path(eff_dir, 255) || !is_safe_remote_path(eff_kact, 127) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid SSH runner parameters (check name, host/alias, port, jumpHost, os, arch, paths)\"}");
        return 400;
    }

    var db, derr = open_runners_db();
    if kboot_ddd::is_err(derr) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"failed opening runners database\"}"); return 500;
    }
    defer kboot_orm::db_close(db);

    var eff_lbl: u8[>..] = [];
    if labels.len > 0 {
        eff_lbl.append(labels);
    } else {
        format(eff_lbl, "self-hosted,", eff_os, ",", eff_arch);
    }

    let sql = if edit_id > 0 {
        "UPDATE ssh_runners SET name=?, host=?, port=?, username=?, auth_key_path=?, jump_host=?, jump_mode=?, os_kind=?, arch=?, labels=?, work_dir=?, kact_bin=?, status='unknown', last_probe_msg='', last_probe_ms=0 WHERE id=?"
    } else {
        "INSERT INTO ssh_runners(name, host, port, username, auth_key_path, jump_host, jump_mode, os_kind, arch, labels, work_dir, kact_bin, status, last_probe_msg, last_probe_ms, created_at_ms) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'unknown', '', 0, ?) ON CONFLICT(name) DO UPDATE SET host=excluded.host, port=excluded.port, username=excluded.username, auth_key_path=excluded.auth_key_path, jump_host=excluded.jump_host, jump_mode=excluded.jump_mode, os_kind=excluded.os_kind, arch=excluded.arch, labels=excluded.labels, work_dir=excluded.work_dir, kact_bin=excluded.kact_bin, status='unknown', last_probe_msg='', last_probe_ms=0"
    };
    let stmt, perr = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(perr) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"failed preparing save\"}"); return 500;
    }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, eff_name);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, host);
    let _ = kboot_orm::sqlite_bind_int(stmt, 3, eff_port);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, username);
    let _ = kboot_orm::sqlite_bind_text(stmt, 5, auth_key_path);
    let _ = kboot_orm::sqlite_bind_text(stmt, 6, jump_host);
    let _ = kboot_orm::sqlite_bind_text(stmt, 7, eff_jmode);
    let _ = kboot_orm::sqlite_bind_text(stmt, 8, eff_os);
    let _ = kboot_orm::sqlite_bind_text(stmt, 9, eff_arch);
    let _ = kboot_orm::sqlite_bind_text(stmt, 10, eff_lbl[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 11, eff_dir);
    let _ = kboot_orm::sqlite_bind_text(stmt, 12, eff_kact);
    let _ = kboot_orm::sqlite_bind_int(stmt, 13, if edit_id > 0 { edit_id } else { kboot_ddd::now_ms() });
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE {
        out.clear(); out.append("{\"ok\":false,\"error\":\"failed saving SSH runner\"}"); return 500;
    }

    var saved = SshRunner { .. };
    let _ = find_runner_by_name(eff_name, saved);
    out.clear();
    out.append("{\"ok\":true,\"runner\":");
    format_runner_json(saved, out);
    out.push('}');
    return 200;
}

fn delete_runner_json(id: i64, out: u8[>..]&) -> i32 {
    if id <= 0 {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid runner id\"}"); return 400;
    }
    var db, derr = open_runners_db();
    if kboot_ddd::is_err(derr) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"failed opening runners database\"}"); return 500;
    }
    defer kboot_orm::db_close(db);
    let stmt, perr = kboot_orm::db_prepare(db, "DELETE FROM ssh_runners WHERE id = ?");
    if kboot_ddd::is_err(perr) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"failed deleting runner\"}"); return 500;
    }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, id);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    out.clear();
    out.append(if rc == kboot_orm::SQLITE_DONE { "{\"ok\":true}" } else { "{\"ok\":false,\"error\":\"delete failed\"}" });
    return 200;
}

fn update_runner_probe(id: i64, status: const u8[:], msg: const u8[:]) {
    var db, derr = open_runners_db();
    if kboot_ddd::is_err(derr) { return; }
    defer kboot_orm::db_close(db);
    let stmt, perr = kboot_orm::db_prepare(db, "UPDATE ssh_runners SET status = ?, last_probe_msg = ?, last_probe_ms = ? WHERE id = ?");
    if kboot_ddd::is_err(perr) { return; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, status);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, kboot_ddd::clip(msg, 255)[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 3, kboot_ddd::now_ms());
    let _ = kboot_orm::sqlite_bind_int(stmt, 4, id);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
}

fn expand_tilde(path: const u8[:], out: u8[>..]&) {
    out.clear();
    if path.len >= 2 && path[0] == '~' && path[1] == '/' {
        var home: u8[>..] = [];
        if env("HOME", home) && home.len > 0 {
            format(out, home[..], path[1..]);
            return;
        }
    }
    out.append(path);
}

fn discover_tool(name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let p1 = str("/usr/bin/", name);
    if file_exists(p1[..]) { out.append(p1[..]); return true; }
    let p2 = str("/usr/local/bin/", name);
    if file_exists(p2[..]) { out.append(p2[..]); return true; }
    let p3 = str("/opt/homebrew/bin/", name);
    if file_exists(p3[..]) { out.append(p3[..]); return true; }
    return false;
}

fn format_target_dest(r: const SshRunner&, out: u8[>..]&) {
    out.clear();
    if r.username.len > 0 {
        format(out, r.username[..], "@", r.host[..]);
    } else {
        out.append(r.host[..]);
    }
}

fn is_nested_jump(r: const SshRunner&) -> bool {
    return r.jump_host.len > 0 && r.jump_mode[..] != "proxyjump";
}

// Common SSH/SCP flags for direct or ProxyJump mode (honors ~/.ssh/config when port==0 / user=="" / key=="")
fn append_ssh_common_args(r: const SshRunner&, for_scp: bool, args: u8[>..]&) {
    k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, "BatchMode=yes");
    k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, "StrictHostKeyChecking=accept-new");
    k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, "ConnectTimeout=8");
    if r.jump_host.len > 0 && r.jump_mode[..] == "proxyjump" {
        var pj: u8[>..] = []; format(pj, "ProxyJump=", r.jump_host[..]);
        k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, pj[..]);
    }
    if r.port > 0 {
        var port_s: u8[>..] = []; format(port_s, r.port);
        k3s_admin::push_arg(args, if for_scp { "-P" } else { "-p" });
        k3s_admin::push_arg(args, port_s[..]);
    }
    if r.auth_key_path.len > 0 {
        var kp: u8[>..] = []; expand_tilde(r.auth_key_path[..], kp);
        k3s_admin::push_arg(args, "-i");
        k3s_admin::push_arg(args, kp[..]);
    }
}

// Common outer SSH/SCP flags when connecting to the jump host (`ssh 4090 ...`)
fn append_jump_outer_args(args: u8[>..]&) {
    k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, "BatchMode=yes");
    k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, "StrictHostKeyChecking=accept-new");
    k3s_admin::push_arg(args, "-o"); k3s_admin::push_arg(args, "ConnectTimeout=8");
}

// Build nested inner ssh invocation string executed ON jump_host (compatible with Windows & POSIX jump hosts)
fn format_nested_ssh_cmd(r: const SshRunner&, inner_cmd: const u8[:], out: u8[>..]&) {
    out.clear();
    var dest: u8[>..] = []; format_target_dest(r, dest);
    out.append("ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8");
    if r.port > 0 { format(out, " -p ", r.port); }
    if r.auth_key_path.len > 0 { format(out, " -i ", r.auth_key_path[..]); }
    format(out, " ", dest[..], " \"", inner_cmd, "\"");
}

// Encode ASCII PowerShell script as UTF-16LE Base64 for `-EncodedCommand` (immune to cmd.exe/PowerShell/sh quoting & metacharacters)
fn encode_ps_b64(script: const u8[:], out: u8[>..]&) {
    out.clear();
    let tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    var utf16: u8[>..] = [];
    for i in script.len {
        utf16.push(script[i]);
        utf16.push(0);
    }
    var i: i64 = 0;
    while i < utf16.len {
        let b0: i32 = utf16[i];
        let has1 = i + 1 < utf16.len;
        let has2 = i + 2 < utf16.len;
        let b1: i32 = if has1 { utf16[i + 1] } else { 0 };
        let b2: i32 = if has2 { utf16[i + 2] } else { 0 };
        out.push(tbl[(b0 >> 2) & 63]);
        out.push(tbl[((b0 & 3) << 4) | ((b1 >> 4) & 15)]);
        out.push(if has1 { tbl[((b1 & 15) << 2) | ((b2 >> 6) & 3)] } else { '=' });
        out.push(if has2 { tbl[b2 & 63] } else { '=' });
        i += 3;
    }
}

fn format_ps_encoded_cmd(script: const u8[:], out: u8[>..]&) {
    var b64: u8[>..] = [];
    encode_ps_b64(script, b64);
    out.clear();
    format(out, "powershell -NoProfile -EncodedCommand ", b64[..]);
}

// Build quote-free target probe command (works directly and nested through Windows or POSIX jump hosts)
fn format_probe_inner(r: const SshRunner&, out: u8[>..]&) {
    out.clear();
    if r.os_kind[..] == "windows" {
        var ps: u8[>..] = [];
        format(ps, "$v=(Get-Command ", r.kact_bin[..], " -ErrorAction SilentlyContinue);Write-Output([System.Runtime.InteropServices.RuntimeInformation]::OSDescription+' | '+[System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture+' | kact='+$(if($v){$v.Source}else{'missing'}))");
        format_ps_encoded_cmd(ps[..], out);
    } else {
        format(out, "uname -s -m && (command -v ", r.kact_bin[..], " >/dev/null 2>&1 && ", r.kact_bin[..], " --version || echo kact=missing)");
    }
}

fn probe_runner_json(id: i64, out: u8[>..]&) -> i32 {
    var r = SshRunner { .. };
    if !find_runner_by_id(id, r) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"SSH runner not found\"}"); return 404;
    }
    var ssh_bin: u8[>..] = [];
    if !discover_tool("ssh", ssh_bin) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"ssh client not found\"}"); return 500;
    }

    var inner: u8[>..] = [];
    format_probe_inner(r, inner);

    var args: u8[>..] = [];
    if is_nested_jump(r) {
        append_jump_outer_args(args);
        k3s_admin::push_arg(args, r.jump_host[..]);
        var hop_cmd: u8[>..] = [];
        format_nested_ssh_cmd(r, inner[..], hop_cmd);
        k3s_admin::push_arg(args, hop_cmd[..]);
    } else {
        append_ssh_common_args(r, false, args);
        var dest: u8[>..] = []; format_target_dest(r, dest);
        k3s_admin::push_arg(args, dest[..]);
        k3s_admin::push_arg(args, inner[..]);
    }

    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k3s_admin::run_bin(ssh_bin[..], args[..], "", sout, serr, 15000);
    let ok = rc == 0;
    var summary: u8[>..] = [];
    if ok {
        let trimmed = trim(sout[..]);
        for i in trimmed.len {
            let ch = trimmed[i];
            summary.push(if ch == '\n' || ch == '\r' { ' ' } else { ch });
        }
    } else {
        let trimmed = trim(serr[..]);
        if trimmed.len > 0 { summary.append(trimmed); } else { summary.append("SSH connection failed"); }
    }
    update_runner_probe(id, if ok { "online" } else { "offline" }, summary[..]);

    out.clear();
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    out.append(",\"status\":"); jesc(out, if ok { "online" } else { "offline" });
    out.append(",\"message\":"); jesc(out, summary[..]);
    out.append(",\"stdout\":"); jesc(out, sout[..]);
    out.append(",\"stderr\":"); jesc(out, serr[..]);
    out.push('}');
    return 200;
}

// Execute a CI workflow on a remote Windows / macOS / Linux SSH Runner (direct, ProxyJump, or nested hop):
fn execute_remote_ssh_run(db: const kboot_orm::Db&, run_id: i64, runner_name: const u8[:],
                          base_dir: const u8[:], workflow: const u8[:], job: const u8[:],
                          event: const u8[:], dryrun: bool, concurrency: i32) {
    var r = SshRunner { .. };
    if !find_runner_by_name(runner_name, r) {
        state_store::append_ci_run_log(db, run_id, str("[kact-ssh] error: SSH runner not found: ", runner_name)[..]);
        state_store::finish_ci_run(db, run_id, "failed", 1);
        return;
    }

    var ssh_bin: u8[>..] = []; var scp_bin: u8[>..] = []; var tar_bin: u8[>..] = [];
    if !discover_tool("ssh", ssh_bin) || !discover_tool("scp", scp_bin) || !discover_tool("tar", tar_bin) {
        state_store::append_ci_run_log(db, run_id, "[kact-ssh] error: ssh, scp, and tar binaries are required locally");
        state_store::finish_ci_run(db, run_id, "failed", 1);
        return;
    }

    var dest_host: u8[>..] = []; format_target_dest(r, dest_host);
    var info: u8[>..] = [];
    format(info, "[kact-ssh] run #", run_id, " -> ", r.name[..], " (", r.os_kind[..], "/", r.arch[..], ") ");
    if r.jump_host.len > 0 { format(info, r.jump_host[..], " [", r.jump_mode[..], "] -> "); }
    format(info, dest_host[..]);
    if r.port > 0 { format(info, ":", r.port); }
    state_store::append_ci_run_log(db, run_id, info[..]);

    // 1. Pack clean workspace tarball (unique timestamp prevents restart collisions)
    let run_nonce = kboot_ddd::now_ms() % 1000000;
    var tmp_tar: u8[>..] = [];
    format(tmp_tar, "/tmp/kact_ssh_sync_", run_id, "_", run_nonce, ".tar.gz");
    var t_args: u8[>..] = [];
    k3s_admin::push_arg(t_args, "--exclude=.git");
    k3s_admin::push_arg(t_args, "--exclude=.kact");
    k3s_admin::push_arg(t_args, "--exclude=.k3s");
    k3s_admin::push_arg(t_args, "--exclude=.k3s-dev");
    k3s_admin::push_arg(t_args, "--exclude=node_modules");
    k3s_admin::push_arg(t_args, "--exclude=build");
    k3s_admin::push_arg(t_args, "--exclude=dist");
    k3s_admin::push_arg(t_args, "-czf");
    k3s_admin::push_arg(t_args, tmp_tar[..]);
    k3s_admin::push_arg(t_args, "-C");
    k3s_admin::push_arg(t_args, if base_dir.len > 0 { base_dir } else { "." });
    k3s_admin::push_arg(t_args, ".");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let trc = k3s_admin::run_bin(tar_bin[..], t_args[..], "", sout, serr, 30000);
    defer delete_file(tmp_tar[..]);
    if trc != 0 {
        state_store::append_ci_run_log(db, run_id, str("[kact-ssh] failed packing workspace: ", trim(serr[..]))[..]);
        state_store::finish_ci_run(db, run_id, "failed", trc);
        return;
    }

    // 2. Create remote build directory on target machine
    var rdir: u8[>..] = [];
    format(rdir, r.work_dir[..], "/run-", run_id, "-", run_nonce);
    var rtar: u8[>..] = [];
    format(rtar, rdir[..], "/src.tar.gz");

    var mk_inner: u8[>..] = [];
    if r.os_kind[..] == "windows" {
        var ps_mk: u8[>..] = [];
        format(ps_mk, "New-Item -ItemType Directory -Force -Path '", rdir[..], "' | Out-Null");
        format_ps_encoded_cmd(ps_mk[..], mk_inner);
    } else {
        format(mk_inner, "mkdir -p ", rdir[..]);
    }
    var mk_args: u8[>..] = [];
    if is_nested_jump(r) {
        append_jump_outer_args(mk_args);
        k3s_admin::push_arg(mk_args, r.jump_host[..]);
        var hop_mk: u8[>..] = []; format_nested_ssh_cmd(r, mk_inner[..], hop_mk);
        k3s_admin::push_arg(mk_args, hop_mk[..]);
    } else {
        append_ssh_common_args(r, false, mk_args);
        k3s_admin::push_arg(mk_args, dest_host[..]);
        k3s_admin::push_arg(mk_args, mk_inner[..]);
    }
    let mrc = k3s_admin::run_bin(ssh_bin[..], mk_args[..], "", sout, serr, 20000);
    if mrc != 0 {
        state_store::append_ci_run_log(db, run_id, str("[kact-ssh] ssh connect/mkdir failed: ", trim(serr[..]))[..]);
        update_runner_probe(r.id, "offline", trim(serr[..]));
        state_store::finish_ci_run(db, run_id, "failed", mrc);
        return;
    }

    // 3. Upload workspace tarball (direct/ProxyJump scp OR 2-hop via jump host)
    state_store::append_ci_run_log(db, run_id, str("[kact-ssh] syncing workspace -> ", rdir[..])[..]);
    if is_nested_jump(r) {
        var hop_file: u8[>..] = []; format(hop_file, "kact_hop_", run_id, "_", run_nonce, ".tar.gz");
        var sc1: u8[>..] = [];
        append_jump_outer_args(sc1);
        k3s_admin::push_arg(sc1, tmp_tar[..]);
        var dst1: u8[>..] = []; format(dst1, r.jump_host[..], ":", hop_file[..]);
        k3s_admin::push_arg(sc1, dst1[..]);
        let s1 = k3s_admin::run_bin(scp_bin[..], sc1[..], "", sout, serr, 60000);
        if s1 != 0 {
            state_store::append_ci_run_log(db, run_id, str("[kact-ssh] scp to jump host failed: ", trim(serr[..]))[..]);
            state_store::finish_ci_run(db, run_id, "failed", s1);
            return;
        }
        var sc2_cmd: u8[>..] = [];
        sc2_cmd.append("scp -o BatchMode=yes -o StrictHostKeyChecking=accept-new");
        if r.port > 0 { format(sc2_cmd, " -P ", r.port); }
        if r.auth_key_path.len > 0 { format(sc2_cmd, " -i ", r.auth_key_path[..]); }
        format(sc2_cmd, " ", hop_file[..], " ", dest_host[..], ":", rtar[..]);
        var sc2: u8[>..] = [];
        append_jump_outer_args(sc2);
        k3s_admin::push_arg(sc2, r.jump_host[..]);
        k3s_admin::push_arg(sc2, sc2_cmd[..]);
        let s2 = k3s_admin::run_bin(ssh_bin[..], sc2[..], "", sout, serr, 60000);
        // Best-effort cleanup of temp tarball on jump host (POSIX rm, fallback to Windows cmd del)
        var cln: u8[>..] = [];
        append_jump_outer_args(cln);
        k3s_admin::push_arg(cln, r.jump_host[..]);
        var cln_cmd: u8[>..] = []; format(cln_cmd, "rm -f ", hop_file[..]);
        k3s_admin::push_arg(cln, cln_cmd[..]);
        var d1: u8[>..] = []; var d2: u8[>..] = [];
        if k3s_admin::run_bin(ssh_bin[..], cln[..], "", d1, d2, 5000) != 0 {
            var cln_w: u8[>..] = [];
            append_jump_outer_args(cln_w);
            k3s_admin::push_arg(cln_w, r.jump_host[..]);
            var cln_wcmd: u8[>..] = []; format(cln_wcmd, "cmd /c del /f /q ", hop_file[..]);
            k3s_admin::push_arg(cln_w, cln_wcmd[..]);
            let _ = k3s_admin::run_bin(ssh_bin[..], cln_w[..], "", d1, d2, 5000);
        }
        if s2 != 0 {
            state_store::append_ci_run_log(db, run_id, str("[kact-ssh] scp from jump host to target failed: ", trim(serr[..]))[..]);
            state_store::finish_ci_run(db, run_id, "failed", s2);
            return;
        }
    } else {
        var sc_args: u8[>..] = [];
        append_ssh_common_args(r, true, sc_args);
        k3s_admin::push_arg(sc_args, tmp_tar[..]);
        var scp_dst: u8[>..] = [];
        format(scp_dst, dest_host[..], ":", rtar[..]);
        k3s_admin::push_arg(sc_args, scp_dst[..]);
        let src = k3s_admin::run_bin(scp_bin[..], sc_args[..], "", sout, serr, 60000);
        if src != 0 {
            state_store::append_ci_run_log(db, run_id, str("[kact-ssh] scp upload failed: ", trim(serr[..]))[..]);
            state_store::finish_ci_run(db, run_id, "failed", src);
            return;
        }
    }

    // 4. Extract & execute remote kact on target OS/Arch (quote-free inner cmd for clean nested hop!)
    var kact_flags: u8[>..] = [];
    format(kact_flags, event);
    if workflow.len > 0 { format(kact_flags, " -W .github/workflows/", workflow); }
    if job.len > 0 { format(kact_flags, " -j ", job); }
    if dryrun { kact_flags.append(" -n"); }
    format(kact_flags, " --concurrent-jobs ", concurrency);
    kact_flags.append(" -P ubuntu-latest=-self-hosted -P ubuntu-24.04=-self-hosted -P ubuntu-22.04=-self-hosted -P ubuntu-24.04-arm=-self-hosted -P macos-latest=-self-hosted -P macos-15=-self-hosted -P windows-latest=-self-hosted -P windows-2022=-self-hosted");

    var remote_inner: u8[>..] = [];
    if r.os_kind[..] == "windows" {
        var ps_run: u8[>..] = [];
        format(ps_run, "Set-Location '", rdir[..], "'; tar -xzf src.tar.gz; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }; Remove-Item -Force src.tar.gz -ErrorAction SilentlyContinue; & '", r.kact_bin[..], "' ", kact_flags[..], "; exit $LASTEXITCODE");
        format_ps_encoded_cmd(ps_run[..], remote_inner);
    } else {
        format(remote_inner, "cd ", rdir[..], " && tar -xzf src.tar.gz && rm -f src.tar.gz && ", r.kact_bin[..], " ", kact_flags[..]);
    }

    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, ssh_bin[..]);
    if is_nested_jump(r) {
        append_jump_outer_args(argv);
        k3s_admin::push_arg(argv, r.jump_host[..]);
        var hop_run: u8[>..] = []; format_nested_ssh_cmd(r, remote_inner[..], hop_run);
        k3s_admin::push_arg(argv, hop_run[..]);
    } else {
        append_ssh_common_args(r, false, argv);
        k3s_admin::push_arg(argv, dest_host[..]);
        k3s_admin::push_arg(argv, remote_inner[..]);
    }
    argv.push(0);

    state_store::append_ci_run_log(db, run_id, str("[kact-ssh] executing on ", r.os_kind[..], "/", r.arch[..], ": ", r.kact_bin[..], " ", event)[..]);
    let h = proc_spawn_ex(argv[..], "", "", true, "", true, true);
    if h < 0 {
        state_store::append_ci_run_log(db, run_id, "[kact-ssh] failed spawning ssh execution process");
        state_store::finish_ci_run(db, run_id, "failed", -1);
        return;
    }

    var obuf: u8[>..] = []; var ebuf: u8[>..] = [];
    var ocarry: u8[>..] = []; var ecarry: u8[>..] = [];
    var cancelled = false;
    var ticks: i64 = 0;
    while true {
        obuf.clear(); ebuf.clear();
        let _ = proc_read_out(h, obuf, 32768);
        let _ = proc_read_err(h, ebuf, 32768);
        var p1: i64 = 0; ocarry.append(obuf[..]);
        while p1 < ocarry.len {
            var nl = p1; while nl < ocarry.len && ocarry[nl] != '\n' { nl += 1; }
            if nl >= ocarry.len { break; }
            var en = nl; if en > p1 && ocarry[en - 1] == '\r' { en -= 1; }
            state_store::append_ci_run_log(db, run_id, ocarry[p1..en]);
            p1 = nl + 1;
        }
        if p1 > 0 { var rem: u8[>..] = []; rem.append(ocarry[p1..]); ocarry.clear(); ocarry.append(rem[..]); }
        var p2: i64 = 0; ecarry.append(ebuf[..]);
        while p2 < ecarry.len {
            var nl = p2; while nl < ecarry.len && ecarry[nl] != '\n' { nl += 1; }
            if nl >= ecarry.len { break; }
            var en = nl; if en > p2 && ecarry[en - 1] == '\r' { en -= 1; }
            state_store::append_ci_run_log(db, run_id, ecarry[p2..en]);
            p2 = nl + 1;
        }
        if p2 > 0 { var rem2: u8[>..] = []; rem2.append(ecarry[p2..]); ecarry.clear(); ecarry.append(rem2[..]); }

        let st = proc_poll(h, 60);
        if st < 0 || (st & 4) != 0 { break; }
        ticks += 1;
        if (ticks % 3) == 0 && (is_cancelled() || state_store::is_ci_run_cancelled(db, run_id)) {
            cancelled = true;
            state_store::append_ci_run_log(db, run_id, "[kact-ssh] cancellation requested (SIGTERM -> SIGKILL)");
            break;
        }
    }
    var rc: i32 = 0;
    if cancelled {
        rc = process_guard::terminate_and_reap(h, 0, 1000);
    } else {
        for _ in 64 {
            obuf.clear(); ebuf.clear();
            let no = proc_read_out(h, obuf, 65536);
            let ne = proc_read_err(h, ebuf, 65536);
            if no > 0 {
                ocarry.append(obuf[..]);
                var dp1: i64 = 0;
                while dp1 < ocarry.len {
                    var nl = dp1; while nl < ocarry.len && ocarry[nl] != '\n' { nl += 1; }
                    if nl >= ocarry.len { break; }
                    var en = nl; if en > dp1 && ocarry[en - 1] == '\r' { en -= 1; }
                    state_store::append_ci_run_log(db, run_id, ocarry[dp1..en]);
                    dp1 = nl + 1;
                }
                if dp1 > 0 { var rem: u8[>..] = []; rem.append(ocarry[dp1..]); ocarry.clear(); ocarry.append(rem[..]); }
            }
            if ne > 0 {
                ecarry.append(ebuf[..]);
                var dp2: i64 = 0;
                while dp2 < ecarry.len {
                    var nl = dp2; while nl < ecarry.len && ecarry[nl] != '\n' { nl += 1; }
                    if nl >= ecarry.len { break; }
                    var en = nl; if en > dp2 && ecarry[en - 1] == '\r' { en -= 1; }
                    state_store::append_ci_run_log(db, run_id, ecarry[dp2..en]);
                    dp2 = nl + 1;
                }
                if dp2 > 0 { var rem2: u8[>..] = []; rem2.append(ecarry[dp2..]); ecarry.clear(); ecarry.append(rem2[..]); }
            }
            if no <= 0 && ne <= 0 { break; }
        }
        rc = proc_wait(h);
        proc_close(h);
    }
    if ocarry.len > 0 { state_store::append_ci_run_log(db, run_id, trim(ocarry[..])); }
    if ecarry.len > 0 { state_store::append_ci_run_log(db, run_id, trim(ecarry[..])); }
    update_runner_probe(r.id, "online", if rc == 0 { "last run succeeded" } else { "last run exited non-zero" });
    if cancelled {
        state_store::finish_ci_run(db, run_id, "cancelled", 130);
    } else if rc == 0 {
        state_store::finish_ci_run(db, run_id, "succeeded", 0);
    } else {
        state_store::finish_ci_run(db, run_id, "failed", rc);
    }
}
