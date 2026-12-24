// Infrastructure Layer: Unified Local & Cloud (K3s/ARC) CI Scheduler Engine
// Powers the `CI` Management Console in the kact :10350 Web Dashboard:
//   - In-process GitHub Actions workflow & DAG introspection (via val/model/planner/schema)
//   - Strict workflow schema validation
//   - Background CI run execution (Host, KRun container, or K3s Ephemeral Runner Pod)
//   - Incremental SQLite WAL log streaming & cooperative cancellation
//   - Multi-tenant K3s Ephemeral Runner Pool inspection & spawning

namespace ci_scheduler;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.val;
import src.model;
import src.planner;
import src.krun_rt;
import .kcl_loader;
import .k8s_adapter;
import .k3s_admin;
import .krun_builder;
import .state_store;
import .ssh_runners;
import .process_guard;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn is_safe_wf_rel(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 127 { return false; }
    if s[0] == '/' || s[0] == '-' || s[0] == '.' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '/';
        if !ok { return false; }
        if c == '.' && i + 1 < s.len && s[i + 1] == '.' { return false; }
    }
    return true;
}

fn is_safe_ident(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 63 { return false; }
    if s[0] == '-' || s[0] == '.' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.';
        if !ok { return false; }
    }
    return true;
}

fn discover_kact_bin(out: u8[>..]&) -> bool {
    out.clear();
    var eb: u8[>..] = [];
    if env("KACT_BIN", eb) && eb.len > 0 && file_exists(eb[..]) {
        out.append(eb[..]);
        return true;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p0 = str(home[..], "/.local/bin/kact");
        if file_exists(p0[..]) { out.append(p0[..]); return true; }
    }
    let cands: const u8[:][4] = [
        "/opt/homebrew/bin/kact",
        "/usr/local/bin/kact",
        "/usr/bin/kact",
        "./build/kact",
    ];
    for i in 4 {
        if file_exists(cands[i]) { out.append(cands[i]); return true; }
    }
    return false;
}

fn format_run_json(r: const state_store::CiRunRecord&, out: u8[>..]&) {
    format(out, "{\"id\":", r.id, ",\"workflow\":"); jesc(out, r.workflow[..]);
    out.append(",\"job\":"); jesc(out, r.job[..]);
    out.append(",\"event\":"); jesc(out, r.event[..]);
    out.append(",\"backend\":"); jesc(out, r.backend[..]);
    out.append(",\"tenantNs\":"); jesc(out, r.tenant_ns[..]);
    out.append(",\"dryrun\":"); out.append(if r.dryrun { "true" } else { "false" });
    format(out, ",\"concurrency\":", r.concurrency);
    out.append(",\"status\":"); jesc(out, r.status[..]);
    format(out, ",\"exitCode\":", r.exit_code);
    out.append(",\"cancelRequested\":"); out.append(if r.cancel_requested { "true" } else { "false" });
    out.append(",\"podName\":"); jesc(out, r.pod_name[..]);
    format(out, ",\"startedAtMs\":", r.started_at_ms, ",\"finishedAtMs\":", r.finished_at_ms, "}");
}

fn query_overview_json(db: const kboot_orm::Db&, k3s_cfg: const k3s_admin::K3sTarget&, out: u8[>..]&) {
    let base_dir = k3s_cfg.base_dir[..];
    var wf_dir: u8[>..] = [];
    if base_dir.len > 0 {
        wf_dir = kcl_loader::path_join_rel(base_dir, ".github/workflows");
    } else {
        wf_dir.append(".github/workflows");
    }

    var p = val::Pool { .. };
    var st = model::Store { .. };
    var wf_ids: i64[>..] = [];
    var wf_err: u8[>..] = [];
    if stat_kind(wf_dir[..], true) == 2 {
        wf_ids, wf_err = planner::load_workflows_from_path(p, st, wf_dir[..], false, false);
    }

    var runs: state_store::CiRunRecord[>..] = [];
    state_store::list_ci_runs(db, 60, runs);
    var n_run: i64 = 0; var n_ok: i64 = 0; var n_fail: i64 = 0; var n_can: i64 = 0;
    for i in runs.len {
        if runs[i].status[..] == "running" { n_run += 1; }
        else if runs[i].status[..] == "succeeded" { n_ok += 1; }
        else if runs[i].status[..] == "failed" { n_fail += 1; }
        else if runs[i].status[..] == "cancelled" { n_can += 1; }
    }

    var k3s_eff = k3s_admin::K3sTarget { .. };
    k3s_admin::resolve_live_target(k3s_cfg, k3s_eff);
    var krun_ep = krun_rt::Endpoint { .. };
    let has_krun = krun_builder::detect_dev_endpoint("", krun_ep);
    var kact_b: u8[>..] = [];
    let has_kact = discover_kact_bin(kact_b);

    out.clear();
    out.append("{\"baseDir\":"); jesc(out, base_dir);
    out.append(",\"workflowsDir\":"); jesc(out, wf_dir[..]);
    out.append(",\"parseError\":"); jesc(out, wf_err[..]);
    out.append(",\"backends\":{\"host\":true,\"krun\":");
    out.append(if has_krun { "true" } else { "false" });
    out.append(",\"k3s\":");
    out.append(if k3s_eff.kubeconfig.len > 0 && k3s_eff.kubectl_bin.len > 0 { "true" } else { "false" });
    out.append(",\"hasKactBin\":");
    out.append(if has_kact { "true" } else { "false" });
    out.append("},\"stats\":{\"workflows\":");
    format(out, wf_ids.len, ",\"running\":", n_run, ",\"succeeded\":", n_ok, ",\"failed\":", n_fail, ",\"cancelled\":", n_can, ",\"totalRuns\":", runs.len, "},\"workflows\":[");

    for wi in wf_ids.len {
        if wi > 0 { out.push(','); }
        let wf = st.workflows[wf_ids[wi]];
        let wfile = val::sget(p, wf.file);
        let wname = val::sget(p, wf.name);
        out.append("{\"file\":"); jesc(out, wfile);
        out.append(",\"name\":"); jesc(out, if wname.len > 0 { wname } else { wfile });
        out.append(",\"events\":[");
        let evs = model::workflow_events(p, wf);
        for ei in evs.len {
            if ei > 0 { out.push(','); }
            jesc(out, val::sget(p, evs[ei]));
        }
        out.append("],\"jobs\":[");
        for ji in wf.job_count {
            if ji > 0 { out.push(','); }
            let jb = st.jobs[wf.job_start + ji];
            let jid = val::sget(p, jb.job_id);
            let jnm = val::sget(p, jb.name);
            let juses = val::sget(p, jb.uses);
            out.append("{\"id\":"); jesc(out, jid);
            out.append(",\"name\":"); jesc(out, if jnm.len > 0 { jnm } else { jid });
            out.append(",\"uses\":"); jesc(out, juses);
            format(out, ",\"stepsCount\":", jb.step_count);
            out.append(",\"needs\":[");
            let nds = model::job_needs(p, jb);
            for ni in nds.len {
                if ni > 0 { out.push(','); }
                jesc(out, val::sget(p, nds[ni]));
            }
            out.append("],\"runsOn\":[");
            let ros = model::job_runs_on(p, jb.raw_runs_on);
            for ri in ros.len {
                if ri > 0 { out.push(','); }
                jesc(out, val::sget(p, ros[ri]));
            }
            var mcnt: i64 = 1;
            if jb.raw_strategy >= 0 {
                let mat_id = val::obj_get(p, jb.raw_strategy, "matrix");
                if mat_id >= 0 {
                    let combos, merr = model::expand_matrix(p, mat_id);
                    if merr.len == 0 && combos.len > 0 { mcnt = combos.len; }
                }
            }
            format(out, "],\"matrixCount\":", mcnt, "}");
        }
        out.append("]}");
    }

    out.append("],\"runs\":[");
    for ri in runs.len {
        if ri > 0 { out.push(','); }
        format_run_json(runs[ri], out);
    }
    out.append("],\"sshRunners\":");
    ssh_runners::append_runners_json_array(out);
    out.push('}');
}

fn query_workflow_yaml_json(k3s_cfg: const k3s_admin::K3sTarget&, file: const u8[:], out: u8[>..]&) -> i32 {
    if !is_safe_wf_rel(file) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid workflow filename\"}");
        return 400;
    }
    var wf_dir: u8[>..] = [];
    if k3s_cfg.base_dir.len > 0 {
        wf_dir = kcl_loader::path_join_rel(k3s_cfg.base_dir[..], ".github/workflows");
    } else {
        wf_dir.append(".github/workflows");
    }
    let full = kcl_loader::path_join_rel(wf_dir[..], file);
    if !file_exists(full[..]) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"workflow file not found\"}");
        return 404;
    }
    var content: u8[>..] = [];
    let ok = read_file(full[..], content);
    var fcopy: u8[>..] = []; fcopy.append(file);
    out.clear();
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    out.append(",\"file\":"); jesc(out, fcopy[..]);
    out.append(",\"content\":"); jesc(out, content[..]);
    out.push('}');
    return 200;
}

fn validate_workflows_json(k3s_cfg: const k3s_admin::K3sTarget&, file: const u8[:], out: u8[>..]&) -> i32 {
    if file.len > 0 && !is_safe_wf_rel(file) {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"invalid workflow filename\"}");
        return 400;
    }
    var wf_dir: u8[>..] = [];
    if k3s_cfg.base_dir.len > 0 {
        wf_dir = kcl_loader::path_join_rel(k3s_cfg.base_dir[..], ".github/workflows");
    } else {
        wf_dir.append(".github/workflows");
    }
    var target: u8[>..] = [];
    if file.len > 0 {
        target = kcl_loader::path_join_rel(wf_dir[..], file);
    } else {
        target.append(wf_dir[..]);
    }
    var p = val::Pool { .. };
    var st = model::Store { .. };
    let wf_ids, err = planner::load_workflows_from_path(p, st, target[..], false, true);
    let ok = err.len == 0;
    out.clear();
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    format(out, ",\"workflowCount\":", wf_ids.len);
    out.append(",\"error\":"); jesc(out, err[..]);
    out.push('}');
    return 200;
}

fn query_run_logs_json(db: const kboot_orm::Db&, run_id: i64, after_seq: i64, out: u8[>..]&) -> i32 {
    out.clear();
    if run_id <= 0 {
        out.append("{\"ok\":false,\"error\":\"invalid run id\"}");
        return 400;
    }
    var logs: state_store::CiRunLog[>..] = [];
    state_store::query_ci_run_logs(db, run_id, after_seq, 400, logs);
    var rec = state_store::CiRunRecord { .. };
    let found = state_store::find_ci_run_by_id(db, run_id, rec);
    out.append("{\"ok\":true,\"run\":");
    if found { format_run_json(rec, out); } else { out.append("null"); }
    out.append(",\"logs\":[");
    for i in logs.len {
        if i > 0 { out.push(','); }
        format(out, "{\"seq\":", logs[i].seq, ",\"tsMs\":", logs[i].ts_ms, ",\"line\":");
        jesc(out, logs[i].line[..]);
        out.push('}');
    }
    out.append("]}");
    return 200;
}

struct CiWorkerCfg {
    run_id: i64 = 0,
    db_path: u8[..255] = "",
    base_dir: u8[..255] = "",
    kact_bin: u8[..255] = "",
    workflow: u8[..127] = "",
    job: u8[..63] = "",
    event: u8[..31] = "push",
    backend: u8[..63] = "host",
    tenant_ns: u8[..63] = "default",
    dryrun: bool = false,
    concurrency: i32 = 2,
    k3s_target: k3s_admin::K3sTarget = k3s_admin::K3sTarget { .. },
}

fn emit_chunk_lines(db: const kboot_orm::Db&, run_id: i64, carry: u8[>..]&, chunk: const u8[:]) {
    if chunk.len == 0 { return; }
    carry.append(chunk);
    var pos: i64 = 0;
    while pos < carry.len {
        var nl = pos;
        while nl < carry.len && carry[nl] != '\n' { nl += 1; }
        if nl >= carry.len { break; }
        var end = nl;
        if end > pos && carry[end - 1] == '\r' { end -= 1; }
        state_store::append_ci_run_log(db, run_id, carry[pos..end]);
        pos = nl + 1;
    }
    if pos > 0 {
        var rem: u8[>..] = [];
        rem.append(carry[pos..]);
        carry.clear();
        carry.append(rem[..]);
    }
    if carry.len > 480 {
        state_store::append_ci_run_log(db, run_id, carry[..]);
        carry.clear();
    }
}

fn run_k3s_pod_worker(db: const kboot_orm::Db&, cfg: const CiWorkerCfg&) {
    var t = k3s_admin::K3sTarget { .. };
    k3s_admin::resolve_live_target(cfg.k3s_target, t);
    if t.kubectl_bin.len == 0 || t.kubeconfig.len == 0 {
        state_store::append_ci_run_log(db, cfg.run_id, "[kact-ci] error: K3s kubeconfig or kubectl not available");
        state_store::finish_ci_run(db, cfg.run_id, "failed", 1);
        return;
    }
    var pod_name: u8[>..] = [];
    format(pod_name, "kact-ci-run-", cfg.run_id, "-", kboot_ddd::now_ms() % 100000);
    state_store::set_ci_run_pod(db, cfg.run_id, pod_name[..]);

    var desc: u8[>..] = [];
    format(desc, "echo '[kact-ci-runner] pod=", pod_name[..], " tenant=", cfg.tenant_ns[..], " workflow=", cfg.workflow[..], " event=", cfg.event[..], "'; id; uname -a; sleep 1; echo '[kact-ci-runner] completed'");
    var yml: u8[>..] = [];
    format(yml, "apiVersion: v1\nkind: Pod\nmetadata:\n  name: ", pod_name[..], "\n  namespace: ", cfg.tenant_ns[..], "\n  labels:\n    app.kubernetes.io/managed-by: kact-ci\n    kact.dev/runner: \"true\"\n    kact.dev/run-id: \"", cfg.run_id, "\"\nspec:\n  restartPolicy: Never\n  containers:\n    - name: runner\n      image: busybox:1.36\n      command: [\"sh\", \"-c\", ");
    jesc(yml, desc[..]);
    yml.append("]\n");

    var sout: u8[>..] = []; var serr: u8[>..] = [];
    var a_args: u8[>..] = [];
    k3s_admin::push_arg(a_args, "apply"); k3s_admin::push_arg(a_args, "-f"); k3s_admin::push_arg(a_args, "-");
    let rc = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], a_args[..], yml[..], sout, serr, 15000);
    if rc != 0 {
        state_store::append_ci_run_log(db, cfg.run_id, str("[kact-ci] failed scheduling K3s runner pod: ", trim(serr[..]))[..]);
        state_store::finish_ci_run(db, cfg.run_id, "failed", rc);
        return;
    }
    state_store::append_ci_run_log(db, cfg.run_id, str("[kact-ci] scheduled ephemeral pod ", cfg.tenant_ns[..], "/", pod_name[..])[..]);

    var phase: u8[>..] = [];
    var cancelled = false;
    for _ in 60 {
        if state_store::is_ci_run_cancelled(db, cfg.run_id) {
            cancelled = true;
            var d_args: u8[>..] = [];
            k3s_admin::push_arg(d_args, "delete"); k3s_admin::push_arg(d_args, "pod");
            k3s_admin::push_arg(d_args, pod_name[..]); k3s_admin::push_arg(d_args, "-n"); k3s_admin::push_arg(d_args, cfg.tenant_ns[..]);
            let _ = k8s_adapter::run_kubectl(t.kubectl_bin[..], t.kubeconfig[..], d_args[..], "", sout, serr, 10000);
            state_store::append_ci_run_log(db, cfg.run_id, "[kact-ci] cancelled and deleted ephemeral runner pod");
            break;
        }
        var path: u8[>..] = [];
        format(path, "/api/v1/namespaces/", cfg.tenant_ns[..], "/pods/", pod_name[..]);
        if k3s_admin::kubectl_raw_get(t, path[..], sout, serr, 4000) {
            if find(sout[..], "\"phase\":\"Succeeded\"") >= 0 || find(sout[..], "\"phase\": \"Succeeded\"") >= 0 {
                phase.clear(); phase.append("Succeeded"); break;
            }
            if find(sout[..], "\"phase\":\"Failed\"") >= 0 || find(sout[..], "\"phase\": \"Failed\"") >= 0 {
                phase.clear(); phase.append("Failed"); break;
            }
        }
        sleep_ms(500);
    }

    var log_p: u8[>..] = [];
    format(log_p, "/api/v1/namespaces/", cfg.tenant_ns[..], "/pods/", pod_name[..], "/log?tailLines=200");
    if !cancelled && k3s_admin::kubectl_raw_get(t, log_p[..], sout, serr, 5000) {
        var carry: u8[>..] = [];
        emit_chunk_lines(db, cfg.run_id, carry, sout[..]);
        if carry.len > 0 { state_store::append_ci_run_log(db, cfg.run_id, carry[..]); }
    }
    if cancelled {
        state_store::finish_ci_run(db, cfg.run_id, "cancelled", 130);
    } else if phase[..] == "Succeeded" {
        state_store::finish_ci_run(db, cfg.run_id, "succeeded", 0);
    } else if phase[..] == "Failed" {
        state_store::finish_ci_run(db, cfg.run_id, "failed", 1);
    } else {
        state_store::append_ci_run_log(db, cfg.run_id, "[kact-ci] error: runner pod timed out waiting for completion");
        state_store::finish_ci_run(db, cfg.run_id, "failed", 124);
    }
}

thread_fn ci_run_worker(cfg: CiWorkerCfg) {
    var db, oerr = state_store::open_and_migrate(cfg.db_path[..]);
    if kboot_ddd::is_err(oerr) { return; }
    defer kboot_orm::db_close(db);

    if cfg.backend[..] == "k3s-pod" {
        run_k3s_pod_worker(db, cfg);
        return;
    }
    if starts_with(cfg.backend[..], "ssh:") {
        ssh_runners::execute_remote_ssh_run(db, cfg.run_id, cfg.backend[4..], cfg.base_dir[..],
                                            cfg.workflow[..], cfg.job[..], cfg.event[..],
                                            cfg.dryrun, cfg.concurrency);
        return;
    }

    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, cfg.kact_bin[..]);
    k3s_admin::push_arg(argv, cfg.event[..]);
    if cfg.base_dir.len > 0 {
        k3s_admin::push_arg(argv, "-C");
        k3s_admin::push_arg(argv, cfg.base_dir[..]);
    }
    if cfg.workflow.len > 0 {
        var wf_rel: u8[>..] = [];
        format(wf_rel, ".github/workflows/", cfg.workflow[..]);
        k3s_admin::push_arg(argv, "-W");
        k3s_admin::push_arg(argv, wf_rel[..]);
    }
    if cfg.job.len > 0 {
        k3s_admin::push_arg(argv, "-j");
        k3s_admin::push_arg(argv, cfg.job[..]);
    }
    if cfg.dryrun {
        k3s_admin::push_arg(argv, "-n");
    }
    var conc_s: u8[>..] = [];
    format(conc_s, cfg.concurrency);
    k3s_admin::push_arg(argv, "--concurrent-jobs");
    k3s_admin::push_arg(argv, conc_s[..]);
    if cfg.backend[..] == "host" {
        k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, "ubuntu-latest=-self-hosted");
        k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, "ubuntu-24.04=-self-hosted");
        k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, "ubuntu-22.04=-self-hosted");
        k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, "ubuntu-24.04-arm=-self-hosted");
        k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, "macos-latest=-self-hosted");
        k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, "macos-15=-self-hosted");
    }
    argv.push(0);

    var hdr: u8[>..] = [];
    format(hdr, "[kact-ci] run #", cfg.run_id, " event=", cfg.event[..], " backend=", cfg.backend[..],
           if cfg.dryrun { " (dry-run)" } else { "" });
    if cfg.workflow.len > 0 { format(hdr, " workflow=", cfg.workflow[..]); }
    if cfg.job.len > 0 { format(hdr, " job=", cfg.job[..]); }
    state_store::append_ci_run_log(db, cfg.run_id, hdr[..]);

    var env_buf: u8[>..] = [];
    var sid: u8[>..] = [];
    if process_guard::active_session_id(sid) {
        env_buf.append("KACT_SESSION_ID=");
        env_buf.append(sid[..]);
        env_buf.push(0);
        env_buf.push(0);
    }
    let h = proc_spawn_ex(argv[..], "", env_buf[..], true, "", true, true);
    if h < 0 {
        state_store::append_ci_run_log(db, cfg.run_id, "[kact-ci] failed spawning kact process");
        state_store::finish_ci_run(db, cfg.run_id, "failed", -1);
        return;
    }

    var obuf: u8[>..] = [];
    var ebuf: u8[>..] = [];
    var ocarry: u8[>..] = [];
    var ecarry: u8[>..] = [];
    var cancelled = false;
    var ticks: i64 = 0;

    while true {
        obuf.clear(); ebuf.clear();
        let _ = proc_read_out(h, obuf, 32768);
        let _ = proc_read_err(h, ebuf, 32768);
        emit_chunk_lines(db, cfg.run_id, ocarry, obuf[..]);
        emit_chunk_lines(db, cfg.run_id, ecarry, ebuf[..]);
        let st = proc_poll(h, 60);
        if st < 0 || (st & 4) != 0 { break; }
        ticks += 1;
        if (ticks % 3) == 0 && (is_cancelled() || state_store::is_ci_run_cancelled(db, cfg.run_id)) {
            cancelled = true;
            state_store::append_ci_run_log(db, cfg.run_id, "[kact-ci] cancellation requested (SIGTERM -> SIGKILL)");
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
            if no > 0 { emit_chunk_lines(db, cfg.run_id, ocarry, obuf[..]); }
            if ne > 0 { emit_chunk_lines(db, cfg.run_id, ecarry, ebuf[..]); }
            if no <= 0 && ne <= 0 { break; }
        }
        rc = proc_wait(h);
        proc_close(h);
    }
    if ocarry.len > 0 { state_store::append_ci_run_log(db, cfg.run_id, ocarry[..]); }
    if ecarry.len > 0 { state_store::append_ci_run_log(db, cfg.run_id, ecarry[..]); }
    if cancelled {
        state_store::finish_ci_run(db, cfg.run_id, "cancelled", 130);
    } else if rc == 0 {
        state_store::finish_ci_run(db, cfg.run_id, "succeeded", 0);
    } else {
        state_store::finish_ci_run(db, cfg.run_id, "failed", rc);
    }
}

fn start_ci_run_json(db: const kboot_orm::Db&, db_path: const u8[:], k3s_cfg: const k3s_admin::K3sTarget&,
                     workflow: const u8[:], job: const u8[:], event: const u8[:],
                     backend: const u8[:], tenant_ns: const u8[:], dryrun: bool, concurrency: i64,
                     out: u8[>..]&) -> i32 {
    let eff_ev = if event.len > 0 { event } else { "push" };
    let eff_be = if backend.len > 0 { backend } else { "host" };
    let eff_ns = if tenant_ns.len > 0 { tenant_ns } else { "default" };
    let eff_c: i32 = if concurrency <= 0 { 2 } else if concurrency > 16 { 16 } else { concurrency as! i32 };

    if workflow.len > 0 && !is_safe_wf_rel(workflow) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid workflow path\"}"); return 400;
    }
    if job.len > 0 && !is_safe_ident(job) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid job id\"}"); return 400;
    }
    if !is_safe_ident(eff_ev) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid event name\"}"); return 400;
    }
    let is_ssh = starts_with(eff_be, "ssh:");
    if !is_ssh && eff_be != "host" && eff_be != "krun" && eff_be != "k3s-pod" {
        out.clear(); out.append("{\"ok\":false,\"error\":\"backend must be host, krun, k3s-pod, or ssh:<runner>\"}"); return 400;
    }
    if is_ssh && !k3s_admin::is_safe_k8s_name(eff_be[4..]) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid SSH runner name\"}"); return 400;
    }
    if !k3s_admin::is_safe_k8s_name(eff_ns) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid tenant namespace\"}"); return 400;
    }

    var kact_b: u8[>..] = [];
    if !is_ssh && eff_be != "k3s-pod" && !discover_kact_bin(kact_b) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"kact executable not found (set KACT_BIN)\"}"); return 500;
    }

    var rec = state_store::CiRunRecord {
        workflow: kboot_ddd::clip(workflow, 127),
        job: kboot_ddd::clip(job, 63),
        event: kboot_ddd::clip(eff_ev, 31),
        backend: kboot_ddd::clip(eff_be, 63),
        tenant_ns: kboot_ddd::clip(eff_ns, 63),
        dryrun: dryrun,
        concurrency: eff_c,
        ..
    };
    let rid = state_store::create_ci_run(db, rec);
    if rid <= 0 {
        out.clear(); out.append("{\"ok\":false,\"error\":\"failed creating ci_run record\"}"); return 500;
    }

    let wcfg = CiWorkerCfg {
        run_id: rid,
        db_path: kboot_ddd::clip(db_path, 255),
        base_dir: k3s_cfg.base_dir,
        kact_bin: kboot_ddd::clip(kact_b[..], 255),
        workflow: rec.workflow,
        job: rec.job,
        event: rec.event,
        backend: rec.backend,
        tenant_ns: rec.tenant_ns,
        dryrun: dryrun,
        concurrency: eff_c,
        k3s_target: k3s_cfg,
    };
    let _ = thread_spawn(ci_run_worker, wcfg);

    out.clear();
    format(out, "{\"ok\":true,\"id\":", rid, "}");
    return 200;
}

fn query_runners_json(k3s_cfg: const k3s_admin::K3sTarget&, ns: const u8[:], out: u8[>..]&) -> i32 {
    if ns.len > 0 && !k3s_admin::is_safe_k8s_name(ns) {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid namespace\"}"); return 400;
    }
    var t = k3s_admin::K3sTarget { .. };
    k3s_admin::resolve_live_target(k3s_cfg, t);
    var krun_ep = krun_rt::Endpoint { .. };
    let has_krun = krun_builder::detect_dev_endpoint("", krun_ep);

    var path: u8[>..] = [];
    if ns.len > 0 {
        format(path, "/api/v1/namespaces/", ns, "/pods?labelSelector=kact.dev%2Frunner%3Dtrue");
    } else {
        path.append("/api/v1/pods?labelSelector=kact.dev%2Frunner%3Dtrue");
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let k3s_ok = k3s_admin::kubectl_raw_get(t, path[..], sout, serr, 4000);

    var kact_b: u8[>..] = [];
    let has_kact_bin = discover_kact_bin(kact_b);
    out.clear();
    out.append("{\"ok\":true,\"local\":{\"host\":true,\"hasKactBin\":");
    out.append(if has_kact_bin { "true" } else { "false" });
    out.append(",\"krun\":");
    out.append(if has_krun { "true" } else { "false" });
    out.append("},\"k3sConnected\":");
    out.append(if k3s_ok { "true" } else { "false" });
    out.append(",\"pods\":");
    if k3s_ok && k3s_admin::looks_like_json_obj_or_arr(sout[..]) { out.append(trim(sout[..])); } else { out.append("null"); }
    out.append(",\"sshRunners\":");
    ssh_runners::append_runners_json_array(out);
    out.push('}');
    return 200;
}

fn spawn_runner_pod_json(k3s_cfg: const k3s_admin::K3sTarget&, ns: const u8[:], name: const u8[:],
                         image: const u8[:], cmd: const u8[:], out: u8[>..]&) -> i32 {
    let eff_ns = if ns.len > 0 { ns } else { "default" };
    let eff_img = if image.len > 0 { image } else { "busybox:1.36" };
    let eff_cmd = if cmd.len > 0 { cmd } else { "echo 'kact ephemeral runner ready'; sleep 3600" };
    var eff_nm: u8[>..] = [];
    if name.len > 0 {
        eff_nm.append(name);
    } else {
        format(eff_nm, "kact-runner-", kboot_ddd::now_ms() % 1000000);
    }
    if !k3s_admin::is_safe_k8s_name(eff_ns) || !k3s_admin::is_safe_k8s_name(eff_nm[..]) || !k3s_admin::is_safe_flag_val(eff_img, 180) || eff_cmd.len > 1024 {
        out.clear(); out.append("{\"ok\":false,\"error\":\"invalid runner pod parameters\"}"); return 400;
    }
    var yml: u8[>..] = [];
    format(yml, "apiVersion: v1\nkind: Pod\nmetadata:\n  name: ", eff_nm[..], "\n  namespace: ", eff_ns, "\n  labels:\n    app.kubernetes.io/managed-by: kact-ci\n    kact.dev/runner: \"true\"\n    kact.dev/tenant: ", eff_ns, "\nspec:\n  restartPolicy: Never\n  containers:\n    - name: runner\n      image: ");
    jesc(yml, eff_img);
    yml.append("\n      command: [\"sh\", \"-c\", ");
    jesc(yml, eff_cmd);
    yml.append("]\n");
    return k3s_admin::apply_yaml_json(k3s_cfg, yml[..], false, out);
}
