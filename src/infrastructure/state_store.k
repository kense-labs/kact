// Infrastructure Layer: SQLite WAL State Store powered by KBoot ORM (`kboot_orm`).
// Persists v1alpha1-equivalent DevSession, DevResources (optimistic CAS), ring-buffered Logs,
// and ACID Control Command Queue (`trigger` / `enable` / `disable` / `args` / `down`).

namespace state_store;

import std;
import os;
import kboot_ddd;
import kboot_orm;
import src.domain.session_ctx;

struct LogEntry {
    seq: i64 = 0,
    resource_name: u8[..63] = "",
    ts_ms: i64 = 0,
    level: u8[..15] = "info",
    line: u8[..2047] = "",
}

struct ControlCommand {
    id: i64 = 0,
    kind: u8[..31] = "",     // trigger | enable | disable | args | down
    target: u8[..63] = "",
    payload: u8[..511] = "",
}

struct CiRunRecord {
    id: i64 = 0,
    workflow: u8[..127] = "",
    job: u8[..63] = "",
    event: u8[..31] = "push",
    backend: u8[..63] = "host",     // host | krun | k3s-pod | ssh:<name>
    tenant_ns: u8[..63] = "default",
    dryrun: bool = false,
    concurrency: i32 = 2,
    status: u8[..15] = "running",  // running | succeeded | failed | cancelled
    exit_code: i32 = 0,
    cancel_requested: bool = false,
    pod_name: u8[..127] = "",
    started_at_ms: i64 = 0,
    finished_at_ms: i64 = 0,
}

struct CiRunLog {
    seq: i64 = 0,
    run_id: i64 = 0,
    ts_ms: i64 = 0,
    line: u8[..511] = "",
}

fn ensure_parent_dir(db_path: const u8[:]) {
    let sl = rfind(db_path, "/");
    if sl <= 0 { return; }
    let dir = db_path[..sl];
    var cur: u8[>..] = [];
    for i in dir.len {
        let ch = dir[i];
        cur.push(ch);
        if ch == '/' && i > 0 { let _ = make_dir(cur[..]); }
    }
    let _ = make_dir(cur[..]);
}

fn open_and_migrate(db_path: const u8[:]) -> kboot_orm::Db, kboot_ddd::DomainError {
    if db_path != ":memory:" {
        ensure_parent_dir(db_path);
    }
    var db, err = kboot_orm::db_open_sqlite(db_path);
    if kboot_ddd::is_err(err) { return db, err; }

    var ddl: u8[>..] = [];
    ddl.append("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;");
    ddl.append("CREATE TABLE IF NOT EXISTS dev_session (id INTEGER PRIMARY KEY CHECK (id = 1), workspace_name TEXT NOT NULL, mode TEXT NOT NULL, kcl_path TEXT NOT NULL, kcl_error TEXT NOT NULL DEFAULT '', started_at_ms INTEGER NOT NULL, global_gen INTEGER NOT NULL DEFAULT 0, shutting_down INTEGER NOT NULL DEFAULT 0, arg_defs_json TEXT NOT NULL DEFAULT '');");
    ddl.append("CREATE TABLE IF NOT EXISTS dev_resources (name TEXT PRIMARY KEY, kind INTEGER NOT NULL, version INTEGER NOT NULL DEFAULT 1, update_status INTEGER NOT NULL DEFAULT 0, runtime_status INTEGER NOT NULL DEFAULT 0, disabled INTEGER NOT NULL DEFAULT 0, has_initialized INTEGER NOT NULL DEFAULT 0, pending_gen INTEGER NOT NULL DEFAULT 0, active_gen INTEGER NOT NULL DEFAULT 0, completed_gen INTEGER NOT NULL DEFAULT 0, force_full_rebuild INTEGER NOT NULL DEFAULT 0, build_count INTEGER NOT NULL DEFAULT 0, live_update_count INTEGER NOT NULL DEFAULT 0, last_build_mode TEXT NOT NULL DEFAULT 'none', last_image_tag TEXT NOT NULL DEFAULT '', last_container_id TEXT NOT NULL DEFAULT '', last_pod_name TEXT NOT NULL DEFAULT '', last_pod_ip TEXT NOT NULL DEFAULT '', last_error TEXT NOT NULL DEFAULT '', hold_reason TEXT NOT NULL DEFAULT '', last_start_ms INTEGER NOT NULL DEFAULT 0, last_finish_ms INTEGER NOT NULL DEFAULT 0, last_duration_ms INTEGER NOT NULL DEFAULT 0, spec_json TEXT NOT NULL DEFAULT '');");
    ddl.append("CREATE TABLE IF NOT EXISTS dev_logs (seq INTEGER PRIMARY KEY AUTOINCREMENT, resource_name TEXT NOT NULL, ts_ms INTEGER NOT NULL, level TEXT NOT NULL, line TEXT NOT NULL);");
    ddl.append("CREATE INDEX IF NOT EXISTS idx_dev_logs_res ON dev_logs(resource_name, seq);");
    ddl.append("CREATE TABLE IF NOT EXISTS dev_commands (id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, target TEXT NOT NULL DEFAULT '', payload TEXT NOT NULL DEFAULT '', processed INTEGER NOT NULL DEFAULT 0, created_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE TABLE IF NOT EXISTS ci_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, workflow TEXT NOT NULL, job TEXT NOT NULL DEFAULT '', event TEXT NOT NULL DEFAULT 'push', backend TEXT NOT NULL DEFAULT 'host', tenant_ns TEXT NOT NULL DEFAULT 'default', dryrun INTEGER NOT NULL DEFAULT 0, concurrency INTEGER NOT NULL DEFAULT 2, status TEXT NOT NULL DEFAULT 'running', exit_code INTEGER NOT NULL DEFAULT 0, cancel_requested INTEGER NOT NULL DEFAULT 0, pod_name TEXT NOT NULL DEFAULT '', started_at_ms INTEGER NOT NULL DEFAULT 0, finished_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE TABLE IF NOT EXISTS ci_run_logs (seq INTEGER PRIMARY KEY AUTOINCREMENT, run_id INTEGER NOT NULL, ts_ms INTEGER NOT NULL, line TEXT NOT NULL);");
    ddl.append("CREATE INDEX IF NOT EXISTS idx_ci_run_logs_run ON ci_run_logs(run_id, seq);");
    let merr = kboot_orm::db_exec(db, ddl[..]);
    if kboot_ddd::is_err(merr) {
        kboot_orm::db_close(db);
        return db, merr;
    }
    let _ = kboot_orm::db_exec(db, "ALTER TABLE dev_session ADD COLUMN arg_defs_json TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE dev_resources ADD COLUMN spec_json TEXT NOT NULL DEFAULT '';");
    return db, kboot_ddd::ok_err();
}

fn save_session(db: const kboot_orm::Db&, s: const session_ctx::SessionState&) -> kboot_ddd::DomainError {
    let stmt, err = kboot_orm::db_prepare(db, "INSERT OR REPLACE INTO dev_session(id, workspace_name, mode, kcl_path, kcl_error, started_at_ms, global_gen, shutting_down, arg_defs_json) VALUES(1, ?, ?, ?, ?, ?, ?, ?, ?)");
    if kboot_ddd::is_err(err) { return err; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, s.workspace_name[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, s.mode[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, s.kcl_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, s.kcl_error[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 5, s.started_at_ms);
    let _ = kboot_orm::sqlite_bind_int(stmt, 6, s.global_gen);
    let _ = kboot_orm::sqlite_bind_int(stmt, 7, if s.shutting_down { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_text(stmt, 8, s.arg_defs_json[..]);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return kboot_ddd::err_infra("db", "failed saving dev_session"); }
    return kboot_ddd::ok_err();
}

fn load_session(db: const kboot_orm::Db&, s: session_ctx::SessionState&) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "SELECT workspace_name, mode, kcl_path, kcl_error, started_at_ms, global_gen, shutting_down, arg_defs_json FROM dev_session WHERE id = 1");
    if kboot_ddd::is_err(err) { return false; }
    var ok = false;
    if kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var b1: u8[>..] = []; var b2: u8[>..] = []; var b3: u8[>..] = []; var b4: u8[>..] = []; var b5: u8[>..] = [];
        let _ = kboot_orm::sqlite_col_text(stmt, 0, b1);
        let _ = kboot_orm::sqlite_col_text(stmt, 1, b2);
        let _ = kboot_orm::sqlite_col_text(stmt, 2, b3);
        let _ = kboot_orm::sqlite_col_text(stmt, 3, b4);
        let _ = kboot_orm::sqlite_col_text(stmt, 7, b5);
        s.workspace_name = kboot_ddd::clip(b1[..], 63);
        s.mode = kboot_ddd::clip(b2[..], 15);
        s.kcl_path = kboot_ddd::clip(b3[..], 255);
        s.kcl_error = kboot_ddd::clip(b4[..], 255);
        s.started_at_ms = kboot_orm::sqlite_col_int(stmt, 4);
        s.global_gen = kboot_orm::sqlite_col_int(stmt, 5);
        s.shutting_down = kboot_orm::sqlite_col_int(stmt, 6) != 0;
        s.arg_defs_json = kboot_ddd::clip(b5[..], 4095);
        ok = true;
    }
    kboot_orm::sqlite_finalize(stmt);
    return ok;
}

fn upsert_resource(db: const kboot_orm::Db&, r: const session_ctx::ResourceState&) -> kboot_ddd::DomainError {
    let sql = "INSERT OR REPLACE INTO dev_resources(name, kind, version, update_status, runtime_status, disabled, has_initialized, pending_gen, active_gen, completed_gen, force_full_rebuild, build_count, live_update_count, last_build_mode, last_image_tag, last_container_id, last_pod_name, last_pod_ip, last_error, hold_reason, last_start_ms, last_finish_ms, last_duration_ms, spec_json) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return err; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, r.name[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, r.kind);
    let _ = kboot_orm::sqlite_bind_int(stmt, 3, r.version);
    let _ = kboot_orm::sqlite_bind_int(stmt, 4, r.update_status);
    let _ = kboot_orm::sqlite_bind_int(stmt, 5, r.runtime_status);
    let _ = kboot_orm::sqlite_bind_int(stmt, 6, if r.disabled { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_int(stmt, 7, if r.has_initialized { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_int(stmt, 8, r.pending_gen);
    let _ = kboot_orm::sqlite_bind_int(stmt, 9, r.active_gen);
    let _ = kboot_orm::sqlite_bind_int(stmt, 10, r.completed_gen);
    let _ = kboot_orm::sqlite_bind_int(stmt, 11, if r.force_full_rebuild { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_int(stmt, 12, r.build_count);
    let _ = kboot_orm::sqlite_bind_int(stmt, 13, r.live_update_count);
    let _ = kboot_orm::sqlite_bind_text(stmt, 14, r.last_build_mode[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 15, r.last_image_tag[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 16, r.last_container_id[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 17, r.last_pod_name[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 18, r.last_pod_ip[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 19, r.last_error[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 20, r.hold_reason[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 21, r.last_start_ms);
    let _ = kboot_orm::sqlite_bind_int(stmt, 22, r.last_finish_ms);
    let _ = kboot_orm::sqlite_bind_int(stmt, 23, r.last_duration_ms);
    let _ = kboot_orm::sqlite_bind_text(stmt, 24, r.spec_json[..]);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return kboot_ddd::err_infra("db", "failed upserting dev_resource"); }
    return kboot_ddd::ok_err();
}

fn list_resources(db: const kboot_orm::Db&, out: session_ctx::ResourceState[>..]&) {
    out.clear();
    let sql = "SELECT name, kind, version, update_status, runtime_status, disabled, has_initialized, pending_gen, active_gen, completed_gen, force_full_rebuild, build_count, live_update_count, last_build_mode, last_image_tag, last_container_id, last_pod_name, last_pod_ip, last_error, hold_reason, last_start_ms, last_finish_ms, last_duration_ms, spec_json FROM dev_resources ORDER BY rowid ASC";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return; }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = session_ctx::ResourceState { .. };
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 0, b); r.name = kboot_ddd::clip(b[..], 63);
        r.kind = kboot_orm::sqlite_col_int(stmt, 1) as! i32;
        r.version = kboot_orm::sqlite_col_int(stmt, 2);
        r.update_status = kboot_orm::sqlite_col_int(stmt, 3) as! i32;
        r.runtime_status = kboot_orm::sqlite_col_int(stmt, 4) as! i32;
        r.disabled = kboot_orm::sqlite_col_int(stmt, 5) != 0;
        r.has_initialized = kboot_orm::sqlite_col_int(stmt, 6) != 0;
        r.pending_gen = kboot_orm::sqlite_col_int(stmt, 7);
        r.active_gen = kboot_orm::sqlite_col_int(stmt, 8);
        r.completed_gen = kboot_orm::sqlite_col_int(stmt, 9);
        r.force_full_rebuild = kboot_orm::sqlite_col_int(stmt, 10) != 0;
        r.build_count = kboot_orm::sqlite_col_int(stmt, 11);
        r.live_update_count = kboot_orm::sqlite_col_int(stmt, 12);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 13, b); r.last_build_mode = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 14, b); r.last_image_tag = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 15, b); r.last_container_id = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 16, b); r.last_pod_name = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 17, b); r.last_pod_ip = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 18, b); r.last_error = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 19, b); r.hold_reason = kboot_ddd::clip(b[..], 127);
        r.last_start_ms = kboot_orm::sqlite_col_int(stmt, 20);
        r.last_finish_ms = kboot_orm::sqlite_col_int(stmt, 21);
        r.last_duration_ms = kboot_orm::sqlite_col_int(stmt, 22);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 23, b); r.spec_json = kboot_ddd::clip(b[..], 4095);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn delete_resource(db: const kboot_orm::Db&, name: const u8[:]) {
    let stmt, err = kboot_orm::db_prepare(db, "DELETE FROM dev_resources WHERE name = ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, name);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
}

var g_log_insert_count: i64 = 0;

fn append_log(db: const kboot_orm::Db&, resource: const u8[:], level: const u8[:], line: const u8[:]) {
    let stmt, err = kboot_orm::db_prepare(db, "INSERT INTO dev_logs(resource_name, ts_ms, level, line) VALUES(?, ?, ?, ?)");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, kboot_ddd::clip(resource, 63)[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, kboot_ddd::now_ms());
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, kboot_ddd::clip(level, 15)[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, kboot_ddd::clip(line, 2047)[..]);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    // Keep ring buffer bounded to last 2000 rows (amortized every 100 inserts)
    g_log_insert_count += 1;
    if (g_log_insert_count % 100) == 0 {
        let _ = kboot_orm::db_exec(db, "DELETE FROM dev_logs WHERE seq < (SELECT MAX(seq) - 2000 FROM dev_logs)");
    }
}

fn query_logs(db: const kboot_orm::Db&, resource_filter: const u8[:], after_seq: i64, limit: i32, out: LogEntry[>..]&) {
    out.clear();
    let has_f = resource_filter.len > 0;
    let tail_mode = after_seq <= 0;
    let sql = if tail_mode {
        if has_f {
            "SELECT seq, resource_name, ts_ms, level, line FROM dev_logs WHERE resource_name = ? ORDER BY seq DESC LIMIT ?"
        } else {
            "SELECT seq, resource_name, ts_ms, level, line FROM dev_logs ORDER BY seq DESC LIMIT ?"
        }
    } else if has_f {
        "SELECT seq, resource_name, ts_ms, level, line FROM dev_logs WHERE resource_name = ? AND seq > ? ORDER BY seq ASC LIMIT ?"
    } else {
        "SELECT seq, resource_name, ts_ms, level, line FROM dev_logs WHERE seq > ? ORDER BY seq ASC LIMIT ?"
    };
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return; }
    if tail_mode {
        if has_f {
            let _ = kboot_orm::sqlite_bind_text(stmt, 1, resource_filter);
            let _ = kboot_orm::sqlite_bind_int(stmt, 2, limit);
        } else {
            let _ = kboot_orm::sqlite_bind_int(stmt, 1, limit);
        }
    } else if has_f {
        let _ = kboot_orm::sqlite_bind_text(stmt, 1, resource_filter);
        let _ = kboot_orm::sqlite_bind_int(stmt, 2, after_seq);
        let _ = kboot_orm::sqlite_bind_int(stmt, 3, limit);
    } else {
        let _ = kboot_orm::sqlite_bind_int(stmt, 1, after_seq);
        let _ = kboot_orm::sqlite_bind_int(stmt, 2, limit);
    }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var e = LogEntry { .. };
        e.seq = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); e.resource_name = kboot_ddd::clip(b[..], 63);
        e.ts_ms = kboot_orm::sqlite_col_int(stmt, 2);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); e.level = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); e.line = kboot_ddd::clip(b[..], 2047);
        out.push(e);
    }
    kboot_orm::sqlite_finalize(stmt);
    if tail_mode && out.len > 1 {
        var lo: i64 = 0;
        var hi: i64 = out.len - 1;
        while lo < hi {
            let tmp = out[lo];
            out[lo] = out[hi];
            out[hi] = tmp;
            lo += 1;
            hi -= 1;
        }
    }
}

fn enqueue_command(db: const kboot_orm::Db&, kind: const u8[:], target: const u8[:], payload: const u8[:]) -> kboot_ddd::DomainError {
    let stmt, err = kboot_orm::db_prepare(db, "INSERT INTO dev_commands(kind, target, payload, processed, created_at_ms) VALUES(?, ?, ?, 0, ?)");
    if kboot_ddd::is_err(err) { return err; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, kboot_ddd::clip(kind, 31)[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, kboot_ddd::clip(target, 63)[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, kboot_ddd::clip(payload, 511)[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 4, kboot_ddd::now_ms());
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return kboot_ddd::err_infra("db", "failed enqueuing control command"); }
    return kboot_ddd::ok_err();
}

fn drain_commands(db: const kboot_orm::Db&, out: ControlCommand[>..]&) {
    out.clear();
    let berr = kboot_orm::db_begin(db);
    if kboot_ddd::is_err(berr) { return; }
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, kind, target, payload FROM dev_commands WHERE processed = 0 ORDER BY id ASC LIMIT 32");
    if kboot_ddd::is_err(err) {
        let _ = kboot_orm::db_rollback(db);
        return;
    }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var cmd = ControlCommand { .. };
        cmd.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); cmd.kind = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); cmd.target = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); cmd.payload = kboot_ddd::clip(b[..], 511);
        out.push(cmd);
    }
    kboot_orm::sqlite_finalize(stmt);
    var failed = false;
    for i in out.len {
        let up, uerr = kboot_orm::db_prepare(db, "UPDATE dev_commands SET processed = 1 WHERE id = ?");
        if kboot_ddd::is_err(uerr) { failed = true; break; }
        let _ = kboot_orm::sqlite_bind_int(up, 1, out[i].id);
        let urc = kboot_orm::sqlite_step(up);
        kboot_orm::sqlite_finalize(up);
        if urc != kboot_orm::SQLITE_DONE { failed = true; break; }
    }
    if failed {
        let _ = kboot_orm::db_rollback(db);
        out.clear();
        return;
    }
    let cerr = kboot_orm::db_commit(db);
    if kboot_ddd::is_err(cerr) {
        let _ = kboot_orm::db_rollback(db);
        out.clear();
    }
}

fn create_ci_run(db: const kboot_orm::Db&, r: const CiRunRecord&) -> i64 {
    let stmt, err = kboot_orm::db_prepare(db, "INSERT INTO ci_runs(workflow, job, event, backend, tenant_ns, dryrun, concurrency, status, exit_code, cancel_requested, pod_name, started_at_ms, finished_at_ms) VALUES(?, ?, ?, ?, ?, ?, ?, 'running', 0, 0, ?, ?, 0)");
    if kboot_ddd::is_err(err) { return -1; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, r.workflow[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, r.job[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, r.event[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, r.backend[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 5, r.tenant_ns[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 6, if r.dryrun { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_int(stmt, 7, r.concurrency);
    let _ = kboot_orm::sqlite_bind_text(stmt, 8, r.pod_name[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 9, kboot_ddd::now_ms());
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return -1; }
    let id_stmt, ierr = kboot_orm::db_prepare(db, "SELECT last_insert_rowid()");
    if kboot_ddd::is_err(ierr) { return -1; }
    var rid: i64 = -1;
    if kboot_orm::sqlite_step(id_stmt) == kboot_orm::SQLITE_ROW {
        rid = kboot_orm::sqlite_col_int(id_stmt, 0);
    }
    kboot_orm::sqlite_finalize(id_stmt);
    return rid;
}

fn set_ci_run_pod(db: const kboot_orm::Db&, run_id: i64, pod_name: const u8[:]) {
    let stmt, err = kboot_orm::db_prepare(db, "UPDATE ci_runs SET pod_name = ? WHERE id = ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, pod_name);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, run_id);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
}

fn finish_ci_run(db: const kboot_orm::Db&, run_id: i64, status: const u8[:], exit_code: i32) {
    let stmt, err = kboot_orm::db_prepare(db, "UPDATE ci_runs SET status = ?, exit_code = ?, finished_at_ms = ? WHERE id = ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, status);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, exit_code);
    let _ = kboot_orm::sqlite_bind_int(stmt, 3, kboot_ddd::now_ms());
    let _ = kboot_orm::sqlite_bind_int(stmt, 4, run_id);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
}

fn request_ci_run_cancel(db: const kboot_orm::Db&, run_id: i64) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "UPDATE ci_runs SET cancel_requested = 1 WHERE id = ? AND status = 'running'");
    if kboot_ddd::is_err(err) { return false; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    return rc == kboot_orm::SQLITE_DONE;
}

fn is_ci_run_cancelled(db: const kboot_orm::Db&, run_id: i64) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "SELECT cancel_requested FROM ci_runs WHERE id = ?");
    if kboot_ddd::is_err(err) { return false; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    var res = false;
    if kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        res = kboot_orm::sqlite_col_int(stmt, 0) != 0;
    }
    kboot_orm::sqlite_finalize(stmt);
    return res;
}

fn list_ci_runs(db: const kboot_orm::Db&, limit: i32, out: CiRunRecord[>..]&) {
    out.clear();
    let lim = if limit <= 0 { 50 } else if limit > 200 { 200 } else { limit };
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, workflow, job, event, backend, tenant_ns, dryrun, concurrency, status, exit_code, cancel_requested, pod_name, started_at_ms, finished_at_ms FROM ci_runs ORDER BY id DESC LIMIT ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, lim);
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = CiRunRecord { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); r.workflow = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.job = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.event = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.backend = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.tenant_ns = kboot_ddd::clip(b[..], 63);
        r.dryrun = kboot_orm::sqlite_col_int(stmt, 6) != 0;
        r.concurrency = kboot_orm::sqlite_col_int(stmt, 7) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 8, b); r.status = kboot_ddd::clip(b[..], 15);
        r.exit_code = kboot_orm::sqlite_col_int(stmt, 9) as! i32;
        r.cancel_requested = kboot_orm::sqlite_col_int(stmt, 10) != 0;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 11, b); r.pod_name = kboot_ddd::clip(b[..], 127);
        r.started_at_ms = kboot_orm::sqlite_col_int(stmt, 12);
        r.finished_at_ms = kboot_orm::sqlite_col_int(stmt, 13);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn find_ci_run_by_id(db: const kboot_orm::Db&, run_id: i64, out: CiRunRecord&) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, workflow, job, event, backend, tenant_ns, dryrun, concurrency, status, exit_code, cancel_requested, pod_name, started_at_ms, finished_at_ms FROM ci_runs WHERE id = ? LIMIT 1");
    if kboot_ddd::is_err(err) { return false; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    var ok = false;
    var b: u8[>..] = [];
    if kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        out.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); out.workflow = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); out.job = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); out.event = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); out.backend = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); out.tenant_ns = kboot_ddd::clip(b[..], 63);
        out.dryrun = kboot_orm::sqlite_col_int(stmt, 6) != 0;
        out.concurrency = kboot_orm::sqlite_col_int(stmt, 7) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 8, b); out.status = kboot_ddd::clip(b[..], 15);
        out.exit_code = kboot_orm::sqlite_col_int(stmt, 9) as! i32;
        out.cancel_requested = kboot_orm::sqlite_col_int(stmt, 10) != 0;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 11, b); out.pod_name = kboot_ddd::clip(b[..], 127);
        out.started_at_ms = kboot_orm::sqlite_col_int(stmt, 12);
        out.finished_at_ms = kboot_orm::sqlite_col_int(stmt, 13);
        ok = true;
    }
    kboot_orm::sqlite_finalize(stmt);
    return ok;
}

fn clear_finished_ci_runs(db: const kboot_orm::Db&) {
    let _ = kboot_orm::db_exec(db, "DELETE FROM ci_run_logs WHERE run_id IN (SELECT id FROM ci_runs WHERE status != 'running'); DELETE FROM ci_runs WHERE status != 'running';");
}

fn append_ci_run_log(db: const kboot_orm::Db&, run_id: i64, line: const u8[:]) {
    let stmt, err = kboot_orm::db_prepare(db, "INSERT INTO ci_run_logs(run_id, ts_ms, line) VALUES(?, ?, ?)");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, kboot_ddd::now_ms());
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, kboot_ddd::clip(line, 511)[..]);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
}

fn query_ci_run_logs(db: const kboot_orm::Db&, run_id: i64, after_seq: i64, limit: i32, out: CiRunLog[>..]&) {
    out.clear();
    let lim = if limit <= 0 { 300 } else if limit > 1000 { 1000 } else { limit };
    let stmt, err = kboot_orm::db_prepare(db, "SELECT seq, run_id, ts_ms, line FROM ci_run_logs WHERE run_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, after_seq);
    let _ = kboot_orm::sqlite_bind_int(stmt, 3, lim);
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var e = CiRunLog { .. };
        e.seq = kboot_orm::sqlite_col_int(stmt, 0);
        e.run_id = kboot_orm::sqlite_col_int(stmt, 1);
        e.ts_ms = kboot_orm::sqlite_col_int(stmt, 2);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); e.line = kboot_ddd::clip(b[..], 511);
        out.push(e);
    }
    kboot_orm::sqlite_finalize(stmt);
}
