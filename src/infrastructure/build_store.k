// Infrastructure Layer: Persistent Global Cross-Platform Build Control Plane Store (~/.kact/build.db).
// Decoupled from ephemeral `<workspace>/.kact/dev_state.db` so `kact up` restarts NEVER wipe CI/build history,
// QEMU VM registry, artifact catalog, or release records.

namespace build_store;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.logger;
import .state_store;
import .process_guard;

struct ProjectRecord {
    id: i64 = 0,
    name: u8[..63] = "",
    repo: u8[..127] = "",
    root_dir: u8[..255] = "",
    workflow_path: u8[..127] = ".github/workflows/cross-build.yml",
    version_source: u8[..127] = "",
    last_version: u8[..31] = "",
    created_at_ms: i64 = 0,
}

struct BuildRunRecord {
    id: i64 = 0,
    project: u8[..63] = "",
    version: u8[..31] = "",
    git_ref: u8[..127] = "",
    mode: u8[..15] = "candidate",    // candidate | signed | release
    targets_csv: u8[..127] = "",
    concurrency: i32 = 2,
    run_tests: bool = true,
    code_sign: bool = false,
    auto_release: bool = false,
    status: u8[..15] = "running",    // queued | running | succeeded | failed | cancelled | interrupted
    exit_code: i32 = 0,
    cancel_requested: bool = false,
    started_at_ms: i64 = 0,
    finished_at_ms: i64 = 0,
}

struct BuildJobRecord {
    id: i64 = 0,
    run_id: i64 = 0,
    job_key: u8[..63] = "",
    target_id: u8[..31] = "",
    stage: i32 = 0,
    runner_id: u8[..63] = "",
    needs_csv: u8[..127] = "",
    status: u8[..15] = "pending",    // pending | running | succeeded | failed | skipped | cancelled
    exit_code: i32 = 0,
    last_step_idx: i32 = 0,
    started_at_ms: i64 = 0,
    finished_at_ms: i64 = 0,
}

struct BuildLogRecord {
    seq: i64 = 0,
    run_id: i64 = 0,
    job_key: u8[..63] = "",
    step_name: u8[..63] = "",
    level: u8[..15] = "info",
    ts_ms: i64 = 0,
    line: u8[..2047] = "",
}

struct QemuVmRecord {
    name: u8[..63] = "",
    os: u8[..15] = "linux",          // linux | windows
    os_ver: u8[..63] = "",
    arch: u8[..15] = "arm64",        // arm64 | x64
    accel: u8[..15] = "hvf",         // hvf | tcg
    machine: u8[..31] = "virt",
    cpu: u8[..31] = "host",
    vcpus: i32 = 4,
    ram_mb: i32 = 6144,
    disk_path: u8[..255] = "",
    uefi_code: u8[..255] = "",
    uefi_vars: u8[..255] = "",
    tpm_enabled: bool = false,
    ssh_port: i32 = 22464,
    ssh_key: u8[..255] = "",
    qmp_sock: u8[..255] = "",
    vm_dir: u8[..255] = "",
    state: u8[..15] = "stopped",
    pid: i64 = 0,
    swtpm_pid: i64 = 0,
    active_leases: i32 = 0,
    template_path: u8[..255] = "",
    labels: u8[..255] = "",
    role: u8[..127] = "",
    idle_timeout_sec: i32 = 600,
    last_active_ms: i64 = 0,
    created_at_ms: i64 = 0,
    spec_hash: u8[..64] = "",
    os_layer_hash: u8[..64] = "",
    tools_layer_hash: u8[..64] = "",
    cache_disk_path: u8[..255] = "",
    vm_mode: u8[..15] = "persistent",
    backend: u8[..15] = "kvmm",       // kvmm | knix | ssh-remote
    disk_format: u8[..15] = "raw-cow", // raw-cow | qcow2
    ctl_sock: u8[..255] = "",
    vsock_sock: u8[..255] = "",
    snapshot_path: u8[..255] = "",
    kernel_path: u8[..255] = "",
    initrd_path: u8[..255] = "",
    x64_compat: u8[..15] = "auto",    // auto | rosetta | fex | box64 | none
}

struct ArtifactRecord {
    id: i64 = 0,
    run_id: i64 = 0,
    project: u8[..63] = "",
    version: u8[..31] = "",
    target_id: u8[..31] = "",
    kind: u8[..31] = "archive",      // installer | archive | feed | sbom | checksums | report
    name: u8[..127] = "",
    path: u8[..255] = "",
    sha256: u8[..64] = "",
    size_bytes: i64 = 0,
    sign_status: u8[..31] = "unsigned",
    verified: bool = false,
    created_at_ms: i64 = 0,
}

struct ReleaseRecord {
    id: i64 = 0,
    project: u8[..63] = "",
    tag: u8[..63] = "",
    commit_sha: u8[..63] = "",
    channel: u8[..15] = "stable",    // stable | prerelease | draft
    status: u8[..15] = "draft",      // draft | uploading | published | verified | rolled_back
    notes: u8[..1023] = "",
    phase: i32 = 0,
    created_at_ms: i64 = 0,
    published_at_ms: i64 = 0,
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn resolve_build_db_path(out: u8[>..]&) {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_BUILD_DB", env_p) && env_p.len > 0 {
        out.append(env_p[..]);
        return;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        format(out, home[..], "/.kact/build.db");
        return;
    }
    out.append(".kact/build.db");
}

fn open_build_db() -> kboot_orm::Db, kboot_ddd::DomainError {
    var path: u8[>..] = [];
    resolve_build_db_path(path);
    return open_build_db_at(path[..]);
}

fn open_build_db_at(path: const u8[:]) -> kboot_orm::Db, kboot_ddd::DomainError {
    if path != ":memory:" {
        state_store::ensure_parent_dir(path);
    }
    var db, err = kboot_orm::db_open_sqlite(path);
    if kboot_ddd::is_err(err) { return db, err; }

    var ddl: u8[>..] = [];
    ddl.append("PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;");
    ddl.append("CREATE TABLE IF NOT EXISTS projects (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, repo TEXT NOT NULL DEFAULT '', root_dir TEXT NOT NULL, workflow_path TEXT NOT NULL DEFAULT '.github/workflows/cross-build.yml', version_source TEXT NOT NULL DEFAULT '', last_version TEXT NOT NULL DEFAULT '', created_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE TABLE IF NOT EXISTS build_runs (id INTEGER PRIMARY KEY AUTOINCREMENT, project TEXT NOT NULL, version TEXT NOT NULL DEFAULT '', git_ref TEXT NOT NULL DEFAULT '', mode TEXT NOT NULL DEFAULT 'candidate', targets_csv TEXT NOT NULL DEFAULT '', concurrency INTEGER NOT NULL DEFAULT 2, run_tests INTEGER NOT NULL DEFAULT 1, code_sign INTEGER NOT NULL DEFAULT 0, auto_release INTEGER NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT 'running', exit_code INTEGER NOT NULL DEFAULT 0, cancel_requested INTEGER NOT NULL DEFAULT 0, started_at_ms INTEGER NOT NULL DEFAULT 0, finished_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE TABLE IF NOT EXISTS build_run_owners (run_id INTEGER PRIMARY KEY, owner_pid INTEGER NOT NULL CHECK(owner_pid>0));");
    ddl.append("CREATE TRIGGER IF NOT EXISTS release_build_owner AFTER UPDATE OF status ON build_runs WHEN NEW.status <> 'running' BEGIN DELETE FROM build_run_owners WHERE run_id=NEW.id; END;");
    ddl.append("CREATE TABLE IF NOT EXISTS build_jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, run_id INTEGER NOT NULL, job_key TEXT NOT NULL, target_id TEXT NOT NULL DEFAULT '', stage INTEGER NOT NULL DEFAULT 0, runner_id TEXT NOT NULL DEFAULT '', needs_csv TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'pending', exit_code INTEGER NOT NULL DEFAULT 0, last_step_idx INTEGER NOT NULL DEFAULT 0, started_at_ms INTEGER NOT NULL DEFAULT 0, finished_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE INDEX IF NOT EXISTS idx_build_jobs_run ON build_jobs(run_id, id);");
    ddl.append("CREATE TABLE IF NOT EXISTS build_logs (seq INTEGER PRIMARY KEY AUTOINCREMENT, run_id INTEGER NOT NULL, job_key TEXT NOT NULL DEFAULT '', step_name TEXT NOT NULL DEFAULT '', level TEXT NOT NULL DEFAULT 'info', ts_ms INTEGER NOT NULL DEFAULT 0, line TEXT NOT NULL);");
    ddl.append("CREATE INDEX IF NOT EXISTS idx_build_logs_run ON build_logs(run_id, seq);");
    ddl.append("CREATE TABLE IF NOT EXISTS qemu_vms (name TEXT PRIMARY KEY, os TEXT NOT NULL, os_ver TEXT NOT NULL DEFAULT '', arch TEXT NOT NULL, accel TEXT NOT NULL DEFAULT 'tcg', machine TEXT NOT NULL DEFAULT 'virt', cpu TEXT NOT NULL DEFAULT 'max', vcpus INTEGER NOT NULL DEFAULT 4, ram_mb INTEGER NOT NULL DEFAULT 6144, disk_path TEXT NOT NULL DEFAULT '', uefi_code TEXT NOT NULL DEFAULT '', uefi_vars TEXT NOT NULL DEFAULT '', tpm_enabled INTEGER NOT NULL DEFAULT 0, ssh_port INTEGER NOT NULL DEFAULT 22464, ssh_key TEXT NOT NULL DEFAULT '', qmp_sock TEXT NOT NULL DEFAULT '', vm_dir TEXT NOT NULL DEFAULT '', state TEXT NOT NULL DEFAULT 'stopped', pid INTEGER NOT NULL DEFAULT 0, swtpm_pid INTEGER NOT NULL DEFAULT 0, active_leases INTEGER NOT NULL DEFAULT 0, template_path TEXT NOT NULL DEFAULT '', labels TEXT NOT NULL DEFAULT '', role TEXT NOT NULL DEFAULT '', idle_timeout_sec INTEGER NOT NULL DEFAULT 600, last_active_ms INTEGER NOT NULL DEFAULT 0, created_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE TABLE IF NOT EXISTS artifacts (id INTEGER PRIMARY KEY AUTOINCREMENT, run_id INTEGER NOT NULL, project TEXT NOT NULL, version TEXT NOT NULL DEFAULT '', target_id TEXT NOT NULL DEFAULT '', kind TEXT NOT NULL DEFAULT 'archive', name TEXT NOT NULL, path TEXT NOT NULL, sha256 TEXT NOT NULL DEFAULT '', size_bytes INTEGER NOT NULL DEFAULT 0, sign_status TEXT NOT NULL DEFAULT 'unsigned', verified INTEGER NOT NULL DEFAULT 0, created_at_ms INTEGER NOT NULL DEFAULT 0);");
    ddl.append("CREATE INDEX IF NOT EXISTS idx_artifacts_run ON artifacts(run_id, id);");
    ddl.append("CREATE TABLE IF NOT EXISTS releases (id INTEGER PRIMARY KEY AUTOINCREMENT, project TEXT NOT NULL, tag TEXT NOT NULL, commit_sha TEXT NOT NULL DEFAULT '', channel TEXT NOT NULL DEFAULT 'stable', status TEXT NOT NULL DEFAULT 'draft', notes TEXT NOT NULL DEFAULT '', phase INTEGER NOT NULL DEFAULT 0, created_at_ms INTEGER NOT NULL DEFAULT 0, published_at_ms INTEGER NOT NULL DEFAULT 0, UNIQUE(project, tag));");
    let merr = kboot_orm::db_exec(db, ddl[..]);
    if kboot_ddd::is_err(merr) {
        kboot_orm::db_close(db);
        return db, merr;
    }
    // Idempotent additive migrations for VM-as-Code 3-layer CoW columns (safe on existing build.db)
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN spec_hash TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN os_layer_hash TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN tools_layer_hash TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN cache_disk_path TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN vm_mode TEXT NOT NULL DEFAULT 'persistent';");
    // Idempotent additive migrations for 100% Zero-QEMU KVMM/Knix runtime columns
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN backend TEXT NOT NULL DEFAULT 'kvmm';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN disk_format TEXT NOT NULL DEFAULT 'qcow2';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN ctl_sock TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN vsock_sock TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN snapshot_path TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN kernel_path TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN initrd_path TEXT NOT NULL DEFAULT '';");
    let _ = kboot_orm::db_exec(db, "ALTER TABLE qemu_vms ADD COLUMN x64_compat TEXT NOT NULL DEFAULT 'auto';");
    return db, kboot_ddd::ok_err();
}

fn redact_prefixed_tokens(src: const u8[:], prefix: const u8[:], out: u8[>..]&) {
    out.clear();
    var pos: i64 = 0;
    while pos < src.len {
        let rel = find(src[pos..], prefix);
        if rel < 0 {
            out.append(src[pos..]);
            break;
        }
        let hit = pos + rel;
        out.append(src[pos..hit]);
        out.append("***");
        var end = hit + prefix.len;
        while end < src.len && src[end] != ' ' && src[end] != '\t' && src[end] != '\r' &&
              src[end] != '\n' && src[end] != '"' && src[end] != '\'' {
            end += 1;
        }
        pos = end;
    }
}

// Mask common secret tokens / key headers before persisting build logs to SQLite.
fn redact_sensitive_line(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    var lg = logger::Logger { .. };
    var env_tok: u8[>..] = [];
    if env("GITHUB_TOKEN", env_tok) && env_tok.len >= 6 { logger::add_mask(lg, env_tok[..]); }
    env_tok.clear();
    if env("GH_TOKEN", env_tok) && env_tok.len >= 6 { logger::add_mask(lg, env_tok[..]); }
    env_tok.clear();
    if env("APPLE_CERTIFICATE_PASSWORD", env_tok) && env_tok.len >= 4 { logger::add_mask(lg, env_tok[..]); }
    if find(raw, "BEGIN OPENSSH PRIVATE KEY") >= 0 || find(raw, "BEGIN RSA PRIVATE KEY") >= 0 || find(raw, "BEGIN PRIVATE KEY") >= 0 {
        out.append("[redacted private key material]");
        return;
    }
    var tmp1: u8[>..] = [];
    var tmp2: u8[>..] = [];
    logger::mask_text(lg, raw, tmp1);
    redact_prefixed_tokens(tmp1[..], "ghp_", tmp2);
    redact_prefixed_tokens(tmp2[..], "github_pat_", tmp1);
    redact_prefixed_tokens(tmp1[..], "gho_", tmp2);
    redact_prefixed_tokens(tmp2[..], "ghs_", out);
}

// ---- Projects ----
fn upsert_project(db: const kboot_orm::Db&, p: const ProjectRecord&) -> kboot_ddd::DomainError {
    let sql = "INSERT INTO projects(name, repo, root_dir, workflow_path, version_source, last_version, created_at_ms) VALUES(?, ?, ?, ?, ?, ?, ?) ON CONFLICT(name) DO UPDATE SET repo=excluded.repo, root_dir=excluded.root_dir, workflow_path=excluded.workflow_path, version_source=excluded.version_source, last_version=excluded.last_version";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return err; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, p.name[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, p.repo[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, p.root_dir[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, p.workflow_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 5, p.version_source[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 6, p.last_version[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 7, if p.created_at_ms > 0 { p.created_at_ms } else { kboot_ddd::now_ms() });
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return kboot_ddd::err_infra("db", "failed upserting project"); }
    return kboot_ddd::ok_err();
}

fn list_projects(db: const kboot_orm::Db&, out: ProjectRecord[>..]&) {
    out.clear();
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, name, repo, root_dir, workflow_path, version_source, last_version, created_at_ms FROM projects ORDER BY id ASC");
    if kboot_ddd::is_err(err) { return; }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = ProjectRecord { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); r.name = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.repo = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.root_dir = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.workflow_path = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.version_source = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); r.last_version = kboot_ddd::clip(b[..], 31);
        r.created_at_ms = kboot_orm::sqlite_col_int(stmt, 7);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

// ---- Build Runs & Jobs ----
fn create_build_run(db: const kboot_orm::Db&, r: const BuildRunRecord&) -> i64 {
    let sql = "INSERT INTO build_runs(project, version, git_ref, mode, targets_csv, concurrency, run_tests, code_sign, auto_release, status, exit_code, cancel_requested, started_at_ms, finished_at_ms) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?, 0)";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return -1; }
    if kboot_orm::sqlite_bind_text(stmt, 1, r.project[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 2, r.version[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 3, r.git_ref[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 4, r.mode[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 5, r.targets_csv[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_int(stmt, 6, r.concurrency) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_int(stmt, 7, if r.run_tests { 1 } else { 0 }) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_int(stmt, 8, if r.code_sign { 1 } else { 0 }) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_int(stmt, 9, if r.auto_release { 1 } else { 0 }) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 10, if r.status.len > 0 { r.status[..] } else { "running" }) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_int(stmt, 11, kboot_ddd::now_ms()) != kboot_orm::SQLITE_OK {
        kboot_orm::sqlite_finalize(stmt);
        return -1;
    }
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE || kboot_orm::sqlite_changes(db.handle) != 1 { return -1; }
    let id_s, ierr = kboot_orm::db_prepare(db, "SELECT last_insert_rowid()");
    if kboot_ddd::is_err(ierr) { return -1; }
    var rid: i64 = -1;
    if kboot_orm::sqlite_step(id_s) == kboot_orm::SQLITE_ROW { rid = kboot_orm::sqlite_col_int(id_s, 0); }
    kboot_orm::sqlite_finalize(id_s);
    return rid;
}

// One SQL statement resolves a late cancellation and refuses false success
// if a checkpoint write failed or the scheduler exhausted its wave budget.
fn finish_build_run(db: const kboot_orm::Db&, run_id: i64, status: const u8[:], exit_code: i32) -> bool {
    let sql = """
        UPDATE build_runs
        SET status = CASE
                WHEN cancel_requested = 1 THEN 'cancelled'
                WHEN ?1 = 'succeeded' AND (
                    NOT EXISTS(SELECT 1 FROM build_jobs WHERE run_id = ?4) OR
                    EXISTS(SELECT 1 FROM build_jobs WHERE run_id = ?4 AND status <> 'succeeded')
                ) THEN 'failed'
                ELSE ?1 END,
            exit_code = CASE
                WHEN cancel_requested = 1 THEN 130
                WHEN ?1 = 'succeeded' AND (
                    NOT EXISTS(SELECT 1 FROM build_jobs WHERE run_id = ?4) OR
                    EXISTS(SELECT 1 FROM build_jobs WHERE run_id = ?4 AND status <> 'succeeded')
                ) THEN 1
                ELSE ?2 END,
            finished_at_ms = ?3
        WHERE id = ?4 AND status = 'running'
    """;
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(stmt);
    return kboot_orm::sqlite_bind_text(stmt, 1, status) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 2, exit_code) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 3, kboot_ddd::now_ms()) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 4, run_id) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_DONE && kboot_orm::sqlite_changes(db.handle) == 1;
}

fn request_build_cancel(db: const kboot_orm::Db&, run_id: i64) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "UPDATE build_runs SET cancel_requested = 1 WHERE id = ? AND status IN ('queued','running')");
    if kboot_ddd::is_err(err) { return false; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    return rc == kboot_orm::SQLITE_DONE && kboot_orm::sqlite_changes(db.handle) == 1;
}

fn is_build_cancelled(db: const kboot_orm::Db&, run_id: i64) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "SELECT cancel_requested FROM build_runs WHERE id = ?");
    if kboot_ddd::is_err(err) { return false; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    var res = false;
    if kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW { res = kboot_orm::sqlite_col_int(stmt, 0) != 0; }
    kboot_orm::sqlite_finalize(stmt);
    return res;
}

// Call only inside a write transaction. BEGIN IMMEDIATE serializes ownership,
// checkpoint resets, and recovery with respect to the scheduler.
fn claim_run(db: const kboot_orm::Db&, run_id: i64) -> bool {
    let pid = process_guard::c_getpid();
    if pid <= 0 { return false; }
    let sql = str("INSERT INTO build_run_owners(run_id, owner_pid) VALUES(", run_id, ",", pid, ")");
    return !kboot_ddd::is_err(kboot_orm::db_exec(db, sql[..])) && kboot_orm::sqlite_changes(db.handle) == 1;
}

fn count_jobs(db: const kboot_orm::Db&, run_id: i64, running_only: bool) -> i64 {
    let sql = if running_only {
        "SELECT COUNT(*) FROM build_jobs WHERE run_id = ? AND status = 'running'"
    } else {
        "SELECT COUNT(*) FROM build_jobs WHERE run_id = ? AND status <> 'succeeded'"
    };
    let stmt, err = kboot_orm::db_prepare(db, sql[..]);
    if kboot_ddd::is_err(err) { return -1; }
    defer kboot_orm::sqlite_finalize(stmt);
    if kboot_orm::sqlite_bind_int(stmt, 1, run_id) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_step(stmt) != kboot_orm::SQLITE_ROW { return -1; }
    return kboot_orm::sqlite_col_int(stmt, 0);
}

fn reset_failed_jobs(db: const kboot_orm::Db&, run_id: i64, reset_n: i64&) -> i32 {
    let sql = str("UPDATE build_runs SET status='running', exit_code=0, cancel_requested=0, finished_at_ms=0 WHERE id=", run_id,
                  " AND status IN ('failed','cancelled','interrupted')");
    if kboot_ddd::is_err(kboot_orm::db_exec(db, sql[..])) { return 500; }
    if kboot_orm::sqlite_changes(db.handle) != 1 {
        var rec = BuildRunRecord { .. };
        return if find_build_run(db, run_id, rec) { 409 } else { 404 };
    }
    reset_n = count_jobs(db, run_id, false);
    if reset_n < 0 { return 500; }
    if reset_n == 0 { return 409; }
    let reset = str("UPDATE build_jobs SET status='pending', exit_code=0, started_at_ms=0, finished_at_ms=0 WHERE run_id=",
                    run_id, " AND status <> 'succeeded'");
    if kboot_ddd::is_err(kboot_orm::db_exec(db, reset[..])) || kboot_orm::sqlite_changes(db.handle) != reset_n ||
       !claim_run(db, run_id) { return 500; }
    return 200;
}

fn retry_build_run(db: const kboot_orm::Db&, run_id: i64, reset_n: i64&) -> i32 {
    if kboot_ddd::is_err(kboot_orm::db_begin(db)) { return 500; }
    let code = reset_failed_jobs(db, run_id, reset_n);
    if code == 200 && !kboot_ddd::is_err(kboot_orm::db_commit(db)) { return 200; }
    let _ = kboot_orm::db_rollback(db);
    return if code == 200 { 500 } else { code };
}

fn find_orphaned_runs(db: const kboot_orm::Db&, orphaned: i64[>..]&) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "SELECT r.id, COALESCE(o.owner_pid,0) FROM build_runs r LEFT JOIN build_run_owners o ON o.run_id=r.id WHERE r.status='running'");
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(stmt);
    var rc = kboot_orm::sqlite_step(stmt);
    while rc == kboot_orm::SQLITE_ROW {
        let pid = kboot_orm::sqlite_col_int(stmt, 1);
        if pid < 0 || pid > 2147483647 { return false; }
        // Old schemas have no owner. A second console must leave live workers alone.
        if pid == 0 || (pid > 1 && !process_guard::pid_alive(pid as i32)) {
            orphaned.push(kboot_orm::sqlite_col_int(stmt, 0));
        }
        rc = kboot_orm::sqlite_step(stmt);
    }
    return rc == kboot_orm::SQLITE_DONE;
}

fn interrupt_orphans(db: const kboot_orm::Db&) -> i64 {
    var orphaned: i64[>..] = [];
    if !find_orphaned_runs(db, orphaned) { return -1; }
    for i in orphaned.len {
        let id = orphaned[i];
        let expected = count_jobs(db, id, true);
        let children = str("UPDATE build_jobs SET status='interrupted' WHERE status='running' AND run_id=", id);
        if expected < 0 || kboot_ddd::is_err(kboot_orm::db_exec(db, children[..])) ||
           kboot_orm::sqlite_changes(db.handle) != expected { return -1; }
        let parent = str("UPDATE build_runs SET status='interrupted', finished_at_ms=", kboot_ddd::now_ms(),
                         " WHERE status='running' AND id=", id);
        if kboot_ddd::is_err(kboot_orm::db_exec(db, parent[..])) ||
           kboot_orm::sqlite_changes(db.handle) != 1 { return -1; }
    }
    return orphaned.len;
}

fn recover_interrupted_runs(db: const kboot_orm::Db&) -> i64 {
    if kboot_ddd::is_err(kboot_orm::db_begin(db)) { return -1; }
    let result = interrupt_orphans(db);
    if result >= 0 && !kboot_ddd::is_err(kboot_orm::db_commit(db)) { return result; }
    let _ = kboot_orm::db_rollback(db);
    return -1;
}

fn list_build_runs(db: const kboot_orm::Db&, limit: i32, out: BuildRunRecord[>..]&) {
    out.clear();
    let lim = if limit <= 0 { 40 } else if limit > 200 { 200 } else { limit };
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, project, version, git_ref, mode, targets_csv, concurrency, run_tests, code_sign, auto_release, status, exit_code, cancel_requested, started_at_ms, finished_at_ms FROM build_runs ORDER BY id DESC LIMIT ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, lim);
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = BuildRunRecord { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); r.project = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.version = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.git_ref = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.mode = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.targets_csv = kboot_ddd::clip(b[..], 127);
        r.concurrency = kboot_orm::sqlite_col_int(stmt, 6) as! i32;
        r.run_tests = kboot_orm::sqlite_col_int(stmt, 7) != 0;
        r.code_sign = kboot_orm::sqlite_col_int(stmt, 8) != 0;
        r.auto_release = kboot_orm::sqlite_col_int(stmt, 9) != 0;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 10, b); r.status = kboot_ddd::clip(b[..], 15);
        r.exit_code = kboot_orm::sqlite_col_int(stmt, 11) as! i32;
        r.cancel_requested = kboot_orm::sqlite_col_int(stmt, 12) != 0;
        r.started_at_ms = kboot_orm::sqlite_col_int(stmt, 13);
        r.finished_at_ms = kboot_orm::sqlite_col_int(stmt, 14);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn find_build_run(db: const kboot_orm::Db&, run_id: i64, out: BuildRunRecord&) -> bool {
    var all: BuildRunRecord[>..] = [];
    list_build_runs(db, 200, all);
    for i in all.len {
        if all[i].id == run_id { out = all[i]; return true; }
    }
    return false;
}

fn create_build_job(db: const kboot_orm::Db&, j: const BuildJobRecord&) -> i64 {
    let sql = "INSERT INTO build_jobs(run_id, job_key, target_id, stage, runner_id, needs_csv, status, exit_code, last_step_idx, started_at_ms, finished_at_ms) VALUES(?, ?, ?, ?, ?, ?, ?, 0, 0, 0, 0)";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return -1; }
    if kboot_orm::sqlite_bind_int(stmt, 1, j.run_id) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 2, j.job_key[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 3, j.target_id[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_int(stmt, 4, j.stage) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 5, j.runner_id[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 6, j.needs_csv[..]) != kboot_orm::SQLITE_OK ||
       kboot_orm::sqlite_bind_text(stmt, 7, if j.status.len > 0 { j.status[..] } else { "pending" }) != kboot_orm::SQLITE_OK {
        kboot_orm::sqlite_finalize(stmt);
        return -1;
    }
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE || kboot_orm::sqlite_changes(db.handle) != 1 { return -1; }
    let id_s, ierr = kboot_orm::db_prepare(db, "SELECT last_insert_rowid()");
    if kboot_ddd::is_err(ierr) { return -1; }
    var jid: i64 = -1;
    if kboot_orm::sqlite_step(id_s) == kboot_orm::SQLITE_ROW { jid = kboot_orm::sqlite_col_int(id_s, 0); }
    kboot_orm::sqlite_finalize(id_s);
    return jid;
}

fn update_build_job(db: const kboot_orm::Db&, job_id: i64, status: const u8[:], exit_code: i32, step_idx: i32) -> bool {
    let sql = if status == "running" {
        "UPDATE build_jobs SET status = ?, exit_code = ?, last_step_idx = ?, started_at_ms = ? WHERE id = ? AND status = 'pending' AND EXISTS (SELECT 1 FROM build_runs WHERE id = build_jobs.run_id AND status = 'running' AND cancel_requested=0)"
    } else {
        "UPDATE build_jobs SET status = ?, exit_code = ?, last_step_idx = ?, finished_at_ms = ? WHERE id = ? AND status IN ('pending','running')"
    };
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(stmt);
    return kboot_orm::sqlite_bind_text(stmt, 1, status) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 2, exit_code) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 3, step_idx) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 4, kboot_ddd::now_ms()) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_bind_int(stmt, 5, job_id) == kboot_orm::SQLITE_OK &&
           kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_DONE && kboot_orm::sqlite_changes(db.handle) == 1;
}

fn list_build_jobs(db: const kboot_orm::Db&, run_id: i64, out: BuildJobRecord[>..]&) {
    out.clear();
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, run_id, job_key, target_id, stage, runner_id, needs_csv, status, exit_code, last_step_idx, started_at_ms, finished_at_ms FROM build_jobs WHERE run_id = ? ORDER BY stage ASC, id ASC");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = BuildJobRecord { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        r.run_id = kboot_orm::sqlite_col_int(stmt, 1);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.job_key = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.target_id = kboot_ddd::clip(b[..], 31);
        r.stage = kboot_orm::sqlite_col_int(stmt, 4) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.runner_id = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); r.needs_csv = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 7, b); r.status = kboot_ddd::clip(b[..], 15);
        r.exit_code = kboot_orm::sqlite_col_int(stmt, 8) as! i32;
        r.last_step_idx = kboot_orm::sqlite_col_int(stmt, 9) as! i32;
        r.started_at_ms = kboot_orm::sqlite_col_int(stmt, 10);
        r.finished_at_ms = kboot_orm::sqlite_col_int(stmt, 11);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn append_build_log(db: const kboot_orm::Db&, run_id: i64, job_key: const u8[:],
                    step_name: const u8[:], level: const u8[:], raw_line: const u8[:]) {
    var safe_line: u8[>..] = [];
    redact_sensitive_line(raw_line, safe_line);
    let stmt, err = kboot_orm::db_prepare(db, "INSERT INTO build_logs(run_id, job_key, step_name, level, ts_ms, line) VALUES(?, ?, ?, ?, ?, ?)");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, kboot_ddd::clip(job_key, 63)[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, kboot_ddd::clip(step_name, 63)[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, kboot_ddd::clip(level, 15)[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 5, kboot_ddd::now_ms());
    let _ = kboot_orm::sqlite_bind_text(stmt, 6, kboot_ddd::clip(safe_line[..], 2047)[..]);
    let _ = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
}

fn query_build_logs(db: const kboot_orm::Db&, run_id: i64, after_seq: i64, limit: i32, out: BuildLogRecord[>..]&) {
    out.clear();
    let lim = if limit <= 0 { 300 } else if limit > 1000 { 1000 } else { limit };
    let stmt, err = kboot_orm::db_prepare(db, "SELECT seq, run_id, job_key, step_name, level, ts_ms, line FROM build_logs WHERE run_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?");
    if kboot_ddd::is_err(err) { return; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
    let _ = kboot_orm::sqlite_bind_int(stmt, 2, after_seq);
    let _ = kboot_orm::sqlite_bind_int(stmt, 3, lim);
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = BuildLogRecord { .. };
        r.seq = kboot_orm::sqlite_col_int(stmt, 0);
        r.run_id = kboot_orm::sqlite_col_int(stmt, 1);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.job_key = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.step_name = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.level = kboot_ddd::clip(b[..], 15);
        r.ts_ms = kboot_orm::sqlite_col_int(stmt, 5);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); r.line = kboot_ddd::clip(b[..], 2047);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

// ---- VM Registry (KVMM / Knix / SSH-Remote / Opt-in Legacy QEMU) ----
fn upsert_vm(db: const kboot_orm::Db&, v: const QemuVmRecord&) -> kboot_ddd::DomainError {
    let sql = "INSERT INTO qemu_vms(name, os, os_ver, arch, accel, machine, cpu, vcpus, ram_mb, disk_path, uefi_code, uefi_vars, tpm_enabled, ssh_port, ssh_key, qmp_sock, vm_dir, state, pid, swtpm_pid, active_leases, template_path, labels, role, idle_timeout_sec, last_active_ms, created_at_ms, spec_hash, os_layer_hash, tools_layer_hash, cache_disk_path, vm_mode, backend, disk_format, ctl_sock, vsock_sock, snapshot_path, kernel_path, initrd_path, x64_compat) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(name) DO UPDATE SET os=excluded.os, os_ver=excluded.os_ver, arch=excluded.arch, accel=excluded.accel, machine=excluded.machine, cpu=excluded.cpu, vcpus=excluded.vcpus, ram_mb=excluded.ram_mb, disk_path=excluded.disk_path, uefi_code=excluded.uefi_code, uefi_vars=excluded.uefi_vars, tpm_enabled=excluded.tpm_enabled, ssh_port=excluded.ssh_port, ssh_key=excluded.ssh_key, qmp_sock=excluded.qmp_sock, vm_dir=excluded.vm_dir, state=excluded.state, pid=excluded.pid, swtpm_pid=excluded.swtpm_pid, active_leases=excluded.active_leases, template_path=excluded.template_path, labels=excluded.labels, role=excluded.role, idle_timeout_sec=excluded.idle_timeout_sec, last_active_ms=excluded.last_active_ms, spec_hash=excluded.spec_hash, os_layer_hash=excluded.os_layer_hash, tools_layer_hash=excluded.tools_layer_hash, cache_disk_path=excluded.cache_disk_path, vm_mode=excluded.vm_mode, backend=excluded.backend, disk_format=excluded.disk_format, ctl_sock=excluded.ctl_sock, vsock_sock=excluded.vsock_sock, snapshot_path=excluded.snapshot_path, kernel_path=excluded.kernel_path, initrd_path=excluded.initrd_path, x64_compat=excluded.x64_compat";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return err; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, v.name[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, v.os[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, v.os_ver[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, v.arch[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 5, v.accel[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 6, v.machine[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 7, v.cpu[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 8, v.vcpus);
    let _ = kboot_orm::sqlite_bind_int(stmt, 9, v.ram_mb);
    let _ = kboot_orm::sqlite_bind_text(stmt, 10, v.disk_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 11, v.uefi_code[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 12, v.uefi_vars[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 13, if v.tpm_enabled { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_int(stmt, 14, v.ssh_port);
    let _ = kboot_orm::sqlite_bind_text(stmt, 15, v.ssh_key[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 16, v.qmp_sock[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 17, v.vm_dir[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 18, v.state[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 19, v.pid);
    let _ = kboot_orm::sqlite_bind_int(stmt, 20, v.swtpm_pid);
    let _ = kboot_orm::sqlite_bind_int(stmt, 21, v.active_leases);
    let _ = kboot_orm::sqlite_bind_text(stmt, 22, v.template_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 23, v.labels[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 24, v.role[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 25, v.idle_timeout_sec);
    let _ = kboot_orm::sqlite_bind_int(stmt, 26, v.last_active_ms);
    let _ = kboot_orm::sqlite_bind_int(stmt, 27, if v.created_at_ms > 0 { v.created_at_ms } else { kboot_ddd::now_ms() });
    let _ = kboot_orm::sqlite_bind_text(stmt, 28, v.spec_hash[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 29, v.os_layer_hash[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 30, v.tools_layer_hash[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 31, v.cache_disk_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 32, if v.vm_mode.len > 0 { v.vm_mode[..] } else { "persistent" });
    let _ = kboot_orm::sqlite_bind_text(stmt, 33, if v.backend.len > 0 { v.backend[..] } else { "kvmm" });
    let _ = kboot_orm::sqlite_bind_text(stmt, 34, if v.disk_format.len > 0 { v.disk_format[..] } else { "raw-cow" });
    let _ = kboot_orm::sqlite_bind_text(stmt, 35, v.ctl_sock[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 36, v.vsock_sock[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 37, v.snapshot_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 38, v.kernel_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 39, v.initrd_path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 40, if v.x64_compat.len > 0 { v.x64_compat[..] } else { "auto" });
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return kboot_ddd::err_infra("db", "failed upserting qemu_vm"); }
    return kboot_ddd::ok_err();
}

fn list_vms(db: const kboot_orm::Db&, out: QemuVmRecord[>..]&) {
    out.clear();
    let stmt, err = kboot_orm::db_prepare(db, "SELECT name, os, os_ver, arch, accel, machine, cpu, vcpus, ram_mb, disk_path, uefi_code, uefi_vars, tpm_enabled, ssh_port, ssh_key, qmp_sock, vm_dir, state, pid, swtpm_pid, active_leases, template_path, labels, role, idle_timeout_sec, last_active_ms, created_at_ms, spec_hash, os_layer_hash, tools_layer_hash, cache_disk_path, vm_mode, backend, disk_format, ctl_sock, vsock_sock, snapshot_path, kernel_path, initrd_path, x64_compat FROM qemu_vms ORDER BY name ASC");
    if kboot_ddd::is_err(err) { return; }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var v = QemuVmRecord { .. };
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 0, b); v.name = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); v.os = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); v.os_ver = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); v.arch = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); v.accel = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); v.machine = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); v.cpu = kboot_ddd::clip(b[..], 31);
        v.vcpus = kboot_orm::sqlite_col_int(stmt, 7) as! i32;
        v.ram_mb = kboot_orm::sqlite_col_int(stmt, 8) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 9, b); v.disk_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 10, b); v.uefi_code = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 11, b); v.uefi_vars = kboot_ddd::clip(b[..], 255);
        v.tpm_enabled = kboot_orm::sqlite_col_int(stmt, 12) != 0;
        v.ssh_port = kboot_orm::sqlite_col_int(stmt, 13) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 14, b); v.ssh_key = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 15, b); v.qmp_sock = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 16, b); v.vm_dir = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 17, b); v.state = kboot_ddd::clip(b[..], 15);
        v.pid = kboot_orm::sqlite_col_int(stmt, 18);
        v.swtpm_pid = kboot_orm::sqlite_col_int(stmt, 19);
        v.active_leases = kboot_orm::sqlite_col_int(stmt, 20) as! i32;
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 21, b); v.template_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 22, b); v.labels = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 23, b); v.role = kboot_ddd::clip(b[..], 127);
        v.idle_timeout_sec = kboot_orm::sqlite_col_int(stmt, 24) as! i32;
        v.last_active_ms = kboot_orm::sqlite_col_int(stmt, 25);
        v.created_at_ms = kboot_orm::sqlite_col_int(stmt, 26);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 27, b); v.spec_hash = kboot_ddd::clip(b[..], 64);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 28, b); v.os_layer_hash = kboot_ddd::clip(b[..], 64);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 29, b); v.tools_layer_hash = kboot_ddd::clip(b[..], 64);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 30, b); v.cache_disk_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 31, b); v.vm_mode = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 32, b); v.backend = kboot_ddd::clip(if b.len > 0 { b[..] } else { "kvmm" }, 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 33, b); v.disk_format = kboot_ddd::clip(if b.len > 0 { b[..] } else { "qcow2" }, 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 34, b); v.ctl_sock = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 35, b); v.vsock_sock = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 36, b); v.snapshot_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 37, b); v.kernel_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 38, b); v.initrd_path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 39, b); v.x64_compat = kboot_ddd::clip(if b.len > 0 { b[..] } else { "auto" }, 15);
        out.push(v);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn find_vm(db: const kboot_orm::Db&, name: const u8[:], out: QemuVmRecord&) -> bool {
    var all: QemuVmRecord[>..] = [];
    list_vms(db, all);
    for i in all.len {
        if all[i].name[..] == name { out = all[i]; return true; }
    }
    return false;
}

fn delete_vm(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    let stmt, err = kboot_orm::db_prepare(db, "DELETE FROM qemu_vms WHERE name = ?");
    if kboot_ddd::is_err(err) { return false; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, name);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    return rc == kboot_orm::SQLITE_DONE;
}

// ---- Artifacts & Releases ----
fn record_artifact(db: const kboot_orm::Db&, a: const ArtifactRecord&) -> i64 {
    let sql = "INSERT INTO artifacts(run_id, project, version, target_id, kind, name, path, sha256, size_bytes, sign_status, verified, created_at_ms) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return -1; }
    let _ = kboot_orm::sqlite_bind_int(stmt, 1, a.run_id);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, a.project[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, a.version[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, a.target_id[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 5, a.kind[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 6, a.name[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 7, a.path[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 8, a.sha256[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 9, a.size_bytes);
    let _ = kboot_orm::sqlite_bind_text(stmt, 10, a.sign_status[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 11, if a.verified { 1 } else { 0 });
    let _ = kboot_orm::sqlite_bind_int(stmt, 12, kboot_ddd::now_ms());
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return -1; }
    let id_s, ierr = kboot_orm::db_prepare(db, "SELECT last_insert_rowid()");
    if kboot_ddd::is_err(ierr) { return -1; }
    var aid: i64 = -1;
    if kboot_orm::sqlite_step(id_s) == kboot_orm::SQLITE_ROW { aid = kboot_orm::sqlite_col_int(id_s, 0); }
    kboot_orm::sqlite_finalize(id_s);
    return aid;
}

fn list_artifacts(db: const kboot_orm::Db&, run_id: i64, limit: i32, out: ArtifactRecord[>..]&) {
    out.clear();
    let lim = if limit <= 0 { 100 } else if limit > 500 { 500 } else { limit };
    let sql = if run_id > 0 {
        "SELECT id, run_id, project, version, target_id, kind, name, path, sha256, size_bytes, sign_status, verified, created_at_ms FROM artifacts WHERE run_id = ? ORDER BY id DESC LIMIT ?"
    } else {
        "SELECT id, run_id, project, version, target_id, kind, name, path, sha256, size_bytes, sign_status, verified, created_at_ms FROM artifacts ORDER BY id DESC LIMIT ?"
    };
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return; }
    if run_id > 0 {
        let _ = kboot_orm::sqlite_bind_int(stmt, 1, run_id);
        let _ = kboot_orm::sqlite_bind_int(stmt, 2, lim);
    } else {
        let _ = kboot_orm::sqlite_bind_int(stmt, 1, lim);
    }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = ArtifactRecord { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        r.run_id = kboot_orm::sqlite_col_int(stmt, 1);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.project = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.version = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.target_id = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.kind = kboot_ddd::clip(b[..], 31);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); r.name = kboot_ddd::clip(b[..], 127);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 7, b); r.path = kboot_ddd::clip(b[..], 255);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 8, b); r.sha256 = kboot_ddd::clip(b[..], 64);
        r.size_bytes = kboot_orm::sqlite_col_int(stmt, 9);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 10, b); r.sign_status = kboot_ddd::clip(b[..], 31);
        r.verified = kboot_orm::sqlite_col_int(stmt, 11) != 0;
        r.created_at_ms = kboot_orm::sqlite_col_int(stmt, 12);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

fn upsert_release(db: const kboot_orm::Db&, r: const ReleaseRecord&) -> kboot_ddd::DomainError {
    let sql = "INSERT INTO releases(project, tag, commit_sha, channel, status, notes, phase, created_at_ms, published_at_ms) VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(project, tag) DO UPDATE SET commit_sha=excluded.commit_sha, channel=excluded.channel, status=excluded.status, notes=excluded.notes, phase=excluded.phase, published_at_ms=excluded.published_at_ms";
    let stmt, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return err; }
    let _ = kboot_orm::sqlite_bind_text(stmt, 1, r.project[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 2, r.tag[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 3, r.commit_sha[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 4, r.channel[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 5, r.status[..]);
    let _ = kboot_orm::sqlite_bind_text(stmt, 6, r.notes[..]);
    let _ = kboot_orm::sqlite_bind_int(stmt, 7, r.phase);
    let _ = kboot_orm::sqlite_bind_int(stmt, 8, if r.created_at_ms > 0 { r.created_at_ms } else { kboot_ddd::now_ms() });
    let _ = kboot_orm::sqlite_bind_int(stmt, 9, r.published_at_ms);
    let rc = kboot_orm::sqlite_step(stmt);
    kboot_orm::sqlite_finalize(stmt);
    if rc != kboot_orm::SQLITE_DONE { return kboot_ddd::err_infra("db", "failed upserting release"); }
    return kboot_ddd::ok_err();
}

fn list_releases(db: const kboot_orm::Db&, out: ReleaseRecord[>..]&) {
    out.clear();
    let stmt, err = kboot_orm::db_prepare(db, "SELECT id, project, tag, commit_sha, channel, status, notes, phase, created_at_ms, published_at_ms FROM releases ORDER BY id DESC LIMIT 50");
    if kboot_ddd::is_err(err) { return; }
    var b: u8[>..] = [];
    while kboot_orm::sqlite_step(stmt) == kboot_orm::SQLITE_ROW {
        var r = ReleaseRecord { .. };
        r.id = kboot_orm::sqlite_col_int(stmt, 0);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 1, b); r.project = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 2, b); r.tag = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 3, b); r.commit_sha = kboot_ddd::clip(b[..], 63);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 4, b); r.channel = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 5, b); r.status = kboot_ddd::clip(b[..], 15);
        b.clear(); let _ = kboot_orm::sqlite_col_text(stmt, 6, b); r.notes = kboot_ddd::clip(b[..], 1023);
        r.phase = kboot_orm::sqlite_col_int(stmt, 7) as! i32;
        r.created_at_ms = kboot_orm::sqlite_col_int(stmt, 8);
        r.published_at_ms = kboot_orm::sqlite_col_int(stmt, 9);
        out.push(r);
    }
    kboot_orm::sqlite_finalize(stmt);
}

// ---- JSON formatters for Control API ----
fn format_run_json(r: const BuildRunRecord&, out: u8[>..]&) {
    format(out, "{\"id\":", r.id, ",\"project\":"); jesc(out, r.project[..]);
    out.append(",\"version\":"); jesc(out, r.version[..]);
    out.append(",\"gitRef\":"); jesc(out, r.git_ref[..]);
    out.append(",\"mode\":"); jesc(out, r.mode[..]);
    out.append(",\"targets\":"); jesc(out, r.targets_csv[..]);
    format(out, ",\"concurrency\":", r.concurrency, ",\"runTests\":", if r.run_tests { "true" } else { "false" },
           ",\"codeSign\":", if r.code_sign { "true" } else { "false" }, ",\"autoRelease\":", if r.auto_release { "true" } else { "false" },
           ",\"status\":"); jesc(out, r.status[..]);
    format(out, ",\"exitCode\":", r.exit_code, ",\"startedAtMs\":", r.started_at_ms, ",\"finishedAtMs\":", r.finished_at_ms, "}");
}

fn format_job_json(j: const BuildJobRecord&, out: u8[>..]&) {
    format(out, "{\"id\":", j.id, ",\"runId\":", j.run_id, ",\"jobKey\":"); jesc(out, j.job_key[..]);
    out.append(",\"targetId\":"); jesc(out, j.target_id[..]);
    format(out, ",\"stage\":", j.stage, ",\"runnerId\":"); jesc(out, j.runner_id[..]);
    out.append(",\"needs\":"); jesc(out, j.needs_csv[..]);
    out.append(",\"status\":"); jesc(out, j.status[..]);
    format(out, ",\"exitCode\":", j.exit_code, ",\"lastStepIdx\":", j.last_step_idx,
           ",\"startedAtMs\":", j.started_at_ms, ",\"finishedAtMs\":", j.finished_at_ms, "}");
}

fn format_vm_json(v: const QemuVmRecord&, out: u8[>..]&) {
    out.append("{\"name\":"); jesc(out, v.name[..]);
    out.append(",\"os\":"); jesc(out, v.os[..]);
    out.append(",\"osVer\":"); jesc(out, v.os_ver[..]);
    out.append(",\"arch\":"); jesc(out, v.arch[..]);
    out.append(",\"accel\":"); jesc(out, v.accel[..]);
    out.append(",\"machine\":"); jesc(out, v.machine[..]);
    format(out, ",\"vcpus\":", v.vcpus, ",\"ramMb\":", v.ram_mb, ",\"tpm\":", if v.tpm_enabled { "true" } else { "false" },
           ",\"sshPort\":", v.ssh_port, ",\"state\":"); jesc(out, v.state[..]);
    format(out, ",\"pid\":", v.pid, ",\"swtpmPid\":", v.swtpm_pid, ",\"activeLeases\":", v.active_leases);
    out.append(",\"diskPath\":"); jesc(out, v.disk_path[..]);
    out.append(",\"vmDir\":"); jesc(out, v.vm_dir[..]);
    out.append(",\"labels\":"); jesc(out, v.labels[..]);
    out.append(",\"role\":"); jesc(out, v.role[..]);
    out.append(",\"specHash\":"); jesc(out, v.spec_hash[..]);
    out.append(",\"osLayerHash\":"); jesc(out, v.os_layer_hash[..]);
    out.append(",\"toolsLayerHash\":"); jesc(out, v.tools_layer_hash[..]);
    out.append(",\"cacheDiskPath\":"); jesc(out, v.cache_disk_path[..]);
    out.append(",\"vmMode\":"); jesc(out, if v.vm_mode.len > 0 { v.vm_mode[..] } else { "persistent" });
    out.append(",\"backend\":"); jesc(out, if v.backend.len > 0 { v.backend[..] } else { "kvmm" });
    out.append(",\"diskFormat\":"); jesc(out, if v.disk_format.len > 0 { v.disk_format[..] } else { "qcow2" });
    out.append(",\"ctlSock\":"); jesc(out, v.ctl_sock[..]);
    out.append(",\"vsockSock\":"); jesc(out, v.vsock_sock[..]);
    out.append(",\"snapshotPath\":"); jesc(out, v.snapshot_path[..]);
    out.append(",\"kernelPath\":"); jesc(out, v.kernel_path[..]);
    out.append(",\"initrdPath\":"); jesc(out, v.initrd_path[..]);
    out.append(",\"x64Compat\":"); jesc(out, if v.x64_compat.len > 0 { v.x64_compat[..] } else { "auto" });
    format(out, ",\"idleTimeoutSec\":", v.idle_timeout_sec, "}");
}
