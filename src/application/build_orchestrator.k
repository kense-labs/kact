// Application Layer: Cross-Platform Matrix Build Orchestrator.
// Coordinates multi-architecture DAG planning (macOS Native/Cross, Linux KVMM HVF/TSO Cross, Windows KVMM HVF ARM64 + Prism),
// enforces 32 GiB RAM resource_budget_ctx wave admission, persists job/step checkpoints & streaming logs in build.db,
// and supports single-node retry & resume from failed step.

namespace build_orchestrator;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.domain.runner_match_ctx;
import src.domain.resource_budget_ctx;
import src.infrastructure.build_store;
import src.infrastructure.host_metrics;
import src.infrastructure.executor;
import src.infrastructure.vm_runtime;
import src.infrastructure.build_config;
import src.infrastructure.k3s_admin;
import src.infrastructure.process_guard;

struct OrchestratorWorkerCfg {
    run_id: i64 = 0,
    db_path: u8[..255] = "",
    project_dir: u8[..255] = "",
    dry_run: bool = false,
}

struct WaveSlot {
    job_id: i64 = 0,
    handle: i64 = -1,
    active: bool = false,
    exit_code: i32 = 0,
    cancelled: bool = false,
    job_key: u8[..63] = "",
    step_name: u8[..63] = "",
    leased_vm: u8[..63] = "",
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn has_target_in_csv(csv: const u8[:], tid: const u8[:]) -> bool {
    return runner_match_ctx::csv_has_label(csv, tid);
}

fn resolve_route_runners(bcfg: const build_config::LocalBuildConfig&, tid: const u8[:],
                         def_compile: const u8[:], def_verify: const u8[:],
                         out_compile: u8[..63]&, out_verify: u8[..63]&) {
    out_compile = kboot_ddd::clip(def_compile, 63);
    out_verify = kboot_ddd::clip(def_verify, 63);
    var ridx: i32 = -1;
    if bcfg.loaded && runner_match_ctx::resolve_cross_route(tid, bcfg.routes[..], ridx) && ridx >= 0 {
        let r = bcfg.routes[ridx];
        if r.compile_runner.len > 0 { out_compile = r.compile_runner; }
        if r.verify_runner.len > 0 { out_verify = r.verify_runner; }
    }
}

// Plan the 2-Stage Cross-Platform DAG jobs into build_jobs table for a build run,
// applying any `cross_route` overrides declared in `.kact/build.kcl`.
fn plan_cross_platform_jobs(db: const kboot_orm::Db&, run_id: i64, targets_csv: const u8[:],
                            bcfg: const build_config::LocalBuildConfig&) -> i32 {
    var created: i32 = 0;
    var cr: u8[..63] = "";
    var vr: u8[..63] = "";
    if has_target_in_csv(targets_csv, "darwin-arm64") {
        let j = build_store::BuildJobRecord { run_id: run_id, job_key: "build-darwin-arm64", target_id: "darwin-arm64", stage: 0, runner_id: "macos-local", needs_csv: "", status: "pending", .. };
        if build_store::create_build_job(db, j) <= 0 { return -1; }
        created += 1;
    }
    if has_target_in_csv(targets_csv, "darwin-x64") {
        let j = build_store::BuildJobRecord { run_id: run_id, job_key: "build-darwin-x64", target_id: "darwin-x64", stage: 0, runner_id: "macos-local", needs_csv: "", status: "pending", .. };
        if build_store::create_build_job(db, j) <= 0 { return -1; }
        created += 1;
    }
    if has_target_in_csv(targets_csv, "linux-arm64") {
        resolve_route_runners(bcfg, "linux-arm64", "krun-arm64", "krun-arm64", cr, vr);
        let j = build_store::BuildJobRecord { run_id: run_id, job_key: "build-linux-arm64", target_id: "linux-arm64", stage: 0, runner_id: cr, needs_csv: "", status: "pending", .. };
        if build_store::create_build_job(db, j) <= 0 { return -1; }
        created += 1;
        if vr[..] != cr[..] {
            let j1 = build_store::BuildJobRecord { run_id: run_id, job_key: "package-linux-arm64", target_id: "linux-arm64", stage: 1, runner_id: vr, needs_csv: "build-linux-arm64", status: "pending", .. };
            if build_store::create_build_job(db, j1) <= 0 { return -1; }
            created += 1;
        }
    }
    if has_target_in_csv(targets_csv, "linux-x64") {
        resolve_route_runners(bcfg, "linux-x64", "krun-arm64", "krun-amd64", cr, vr);
        let j0 = build_store::BuildJobRecord { run_id: run_id, job_key: "cross-linux-x64", target_id: "linux-x64", stage: 0, runner_id: cr, needs_csv: "", status: "pending", .. };
        let j1 = build_store::BuildJobRecord { run_id: run_id, job_key: "package-linux-x64", target_id: "linux-x64", stage: 1, runner_id: vr, needs_csv: "cross-linux-x64", status: "pending", .. };
        if build_store::create_build_job(db, j0) <= 0 { return -1; }
        created += 1;
        if build_store::create_build_job(db, j1) <= 0 { return -1; }
        created += 1;
    }
    if has_target_in_csv(targets_csv, "win32-arm64") {
        resolve_route_runners(bcfg, "win32-arm64", "krun-arm64", "win-arm64", cr, vr);
        let j0 = build_store::BuildJobRecord { run_id: run_id, job_key: "cross-win32-arm64", target_id: "win32-arm64", stage: 0, runner_id: cr, needs_csv: "", status: "pending", .. };
        let j1 = build_store::BuildJobRecord { run_id: run_id, job_key: "package-win32-arm64", target_id: "win32-arm64", stage: 1, runner_id: vr, needs_csv: "cross-win32-arm64", status: "pending", .. };
        if build_store::create_build_job(db, j0) <= 0 { return -1; }
        created += 1;
        if build_store::create_build_job(db, j1) <= 0 { return -1; }
        created += 1;
    }
    if has_target_in_csv(targets_csv, "win32-x64") {
        resolve_route_runners(bcfg, "win32-x64", "krun-arm64", "win-x64", cr, vr);
        let j0 = build_store::BuildJobRecord { run_id: run_id, job_key: "cross-win32-x64", target_id: "win32-x64", stage: 0, runner_id: cr, needs_csv: "", status: "pending", .. };
        let j1 = build_store::BuildJobRecord { run_id: run_id, job_key: "package-win32-x64", target_id: "win32-x64", stage: 1, runner_id: vr, needs_csv: "cross-win32-x64", status: "pending", .. };
        if build_store::create_build_job(db, j0) <= 0 { return -1; }
        created += 1;
        if build_store::create_build_job(db, j1) <= 0 { return -1; }
        created += 1;
    }
    if has_target_in_csv(targets_csv, "android-arm64") {
        resolve_route_runners(bcfg, "android-arm64", "macos-local", "macos-local", cr, vr);
        let j0 = build_store::BuildJobRecord { run_id: run_id, job_key: "build-android-arm64", target_id: "android-arm64", stage: 0, runner_id: cr, needs_csv: "", status: "pending", .. };
        if build_store::create_build_job(db, j0) <= 0 { return -1; }
        created += 1;
        if vr[..] != cr[..] {
            let j1 = build_store::BuildJobRecord { run_id: run_id, job_key: "package-android-arm64", target_id: "android-arm64", stage: 1, runner_id: vr, needs_csv: "build-android-arm64", status: "pending", .. };
            if build_store::create_build_job(db, j1) <= 0 { return -1; }
            created += 1;
        }
    }
    if has_target_in_csv(targets_csv, "ios-arm64") {
        resolve_route_runners(bcfg, "ios-arm64", "macos-local", "macos-local", cr, vr);
        let j0 = build_store::BuildJobRecord { run_id: run_id, job_key: "build-ios-arm64", target_id: "ios-arm64", stage: 0, runner_id: cr, needs_csv: "", status: "pending", .. };
        if build_store::create_build_job(db, j0) <= 0 { return -1; }
        created += 1;
    }
    return created;
}

fn job_needs_satisfied(jobs: const build_store::BuildJobRecord[:], needs_csv: const u8[:]) -> bool {
    if needs_csv.len == 0 { return true; }
    for i in jobs.len {
        if runner_match_ctx::csv_has_label(needs_csv, jobs[i].job_key[..]) {
            if jobs[i].status[..] != "succeeded" { return false; }
        }
    }
    return true;
}

fn job_needs_failed(jobs: const build_store::BuildJobRecord[:], needs_csv: const u8[:]) -> bool {
    if needs_csv.len == 0 { return false; }
    for i in jobs.len {
        if runner_match_ctx::csv_has_label(needs_csv, jobs[i].job_key[..]) {
            if jobs[i].status[..] == "failed" || jobs[i].status[..] == "cancelled" || jobs[i].status[..] == "skipped" {
                return true;
            }
        }
    }
    return false;
}

// Multiplexed single-writer parallel wave runner (true concurrent OS processes, zero SQLite thread races).
fn run_wave_slots(db: const kboot_orm::Db&, run_id: i64, slots: WaveSlot[>..]&, timeout_sec: i32) {
    let t0 = kboot_ddd::now_ms();
    let max_ms: i64 = if timeout_sec > 0 { (timeout_sec as! i64) * 1000 } else { 1800000 };
    var obuf: u8[>..] = []; var ebuf: u8[>..] = [];
    var carry: u8[>..] = [];
    var ticks: i64 = 0;

    while true {
        var active_cnt: i32 = 0;
        let cancel_now = (ticks % 4) == 0 && (is_cancelled() || build_store::is_build_cancelled(db, run_id));
        let timed_out = (kboot_ddd::now_ms() - t0) >= max_ms;

        for i in slots.len {
            if !slots[i].active { continue; }
            let h = slots[i].handle;
            obuf.clear(); ebuf.clear();
            let _ = proc_read_out(h, obuf, 32768);
            let _ = proc_read_err(h, ebuf, 32768);
            if obuf.len > 0 {
                carry.clear();
                executor::flush_stream_lines(db, run_id, slots[i].job_key[..], slots[i].step_name[..], false, carry, obuf[..]);
                if carry.len > 0 { build_store::append_build_log(db, run_id, slots[i].job_key[..], slots[i].step_name[..], "info", carry[..]); }
            }
            if ebuf.len > 0 {
                carry.clear();
                executor::flush_stream_lines(db, run_id, slots[i].job_key[..], slots[i].step_name[..], true, carry, ebuf[..]);
                if carry.len > 0 { build_store::append_build_log(db, run_id, slots[i].job_key[..], slots[i].step_name[..], "error", carry[..]); }
            }

            if cancel_now {
                slots[i].cancelled = true;
            } else if timed_out {
                build_store::append_build_log(db, run_id, slots[i].job_key[..], slots[i].step_name[..], "error", "[executor] step timed out (SIGKILL)");
            }

            let st = proc_poll(h, 0);
            if st < 0 || (st & 4) != 0 || cancel_now || timed_out {
                var rc: i32 = 0;
                if cancel_now || timed_out {
                    rc = process_guard::terminate_and_reap(h, 0, if timed_out { 0 } else { 1000 });
                } else {
                    for _ in 16 {
                        obuf.clear(); ebuf.clear();
                        let no = proc_read_out(h, obuf, 65536);
                        let ne = proc_read_err(h, ebuf, 65536);
                        if no > 0 {
                            carry.clear();
                            executor::flush_stream_lines(db, run_id, slots[i].job_key[..], slots[i].step_name[..], false, carry, obuf[..]);
                            if carry.len > 0 { build_store::append_build_log(db, run_id, slots[i].job_key[..], slots[i].step_name[..], "info", carry[..]); }
                        }
                        if ne > 0 {
                            carry.clear();
                            executor::flush_stream_lines(db, run_id, slots[i].job_key[..], slots[i].step_name[..], true, carry, ebuf[..]);
                            if carry.len > 0 { build_store::append_build_log(db, run_id, slots[i].job_key[..], slots[i].step_name[..], "error", carry[..]); }
                        }
                        if no <= 0 && ne <= 0 { break; }
                    }
                    rc = proc_wait(h);
                    proc_close(h);
                }
                if slots[i].leased_vm.len > 0 {
                    let _ = vm_runtime::release_vm_lease(db, slots[i].leased_vm[..]);
                }
                slots[i].active = false;
                slots[i].exit_code = if slots[i].cancelled { 130 } else if timed_out { 124 } else { rc };
                if slots[i].cancelled {
                    let _ = build_store::update_build_job(db, slots[i].job_id, "cancelled", 130, 2);
                } else if slots[i].exit_code == 0 {
                    if !build_store::update_build_job(db, slots[i].job_id, "succeeded", 0, 2) {
                        slots[i].exit_code = 1;
                    }
                } else {
                    let _ = build_store::update_build_job(db, slots[i].job_id, "failed", slots[i].exit_code, 2);
                }
            } else {
                active_cnt += 1;
            }
        }
        if active_cnt == 0 { break; }
        ticks += 1;
        sleep_ms(25);
    }
}

fn load_policy_and_workflow(project_dir: const u8[:], tel: const host_metrics::HostTelemetry&,
                            out_pol: resource_budget_ctx::HostBudgetPolicy&, out_wf: u8[..127]&) -> bool {
    var bcfg = build_config::LocalBuildConfig { .. };
    if !build_config::load_for_project_dir(project_dir, bcfg) {
        host_metrics::resolve_host_policy(tel, out_pol);
        out_wf = ".github/workflows/cross-build.yml";
        return false;
    }
    out_pol = bcfg.policy;
    out_wf = if bcfg.workflow.len > 0 { bcfg.workflow } else { ".github/workflows/cross-build.yml" };
    return true;
}

fn resolve_job_script(project_dir: const u8[:], workflow: const u8[:], key: const u8[:], script: u8[>..]&) -> bool {
    script.clear();
    if key.len == 0 { return false; }
    for ch in key {
        if !(ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' || ch == '-' || ch == '_') { return false; }
    }
    if build_config::extract_workflow_job_script(project_dir, workflow, key, script) {
        return trim(script[..]).len > 0;
    }
    script.clear();
    let rel = str("./scripts/ci/", key, ".sh");
    let base_dir = if project_dir.len > 0 { project_dir } else { "." };
    let path = str(base_dir, "/", rel[..]);
    if file_exists(path[..]) {
        // The executor already selects the project working directory.
        format(script, "bash -- ", rel[..]);
        return true;
    }
    // Delegate native mobile targets automatically to `kmobile` when `mobile/kmobile.kcl` or `kmobile.kcl` exists.
    if key == "build-android-arm64" || key == "build-ios-arm64" {
        let mob_sub = if file_exists(str(base_dir, "/mobile/kmobile.kcl")[..]) { "mobile" }
                      else if file_exists(str(base_dir, "/kmobile.kcl")[..]) { "." }
                      else { "" };
        if mob_sub.len > 0 {
            let tgt = if key == "build-android-arm64" { "android-apk" } else { "ios-device" };
            format(script, "set -e\nKMOB=\"$(command -v kmobile || echo /Volumes/GXF-Q-8T/kense/kmobile/build/kmobile)\"\n\"$KMOB\" build --dir ", mob_sub, " --target ", tgt, "\n");
            return true;
        }
    }
    return false;
}

thread_fn orchestrator_worker(cfg: OrchestratorWorkerCfg) {
    var db, oerr = build_store::open_build_db_at(cfg.db_path[..]);
    if kboot_ddd::is_err(oerr) { return; }
    defer kboot_orm::db_close(db);

    var run = build_store::BuildRunRecord { .. };
    if !build_store::find_build_run(db, cfg.run_id, run) { return; }

    var tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(cfg.project_dir[..], tel);
    var pol = resource_budget_ctx::HostBudgetPolicy { .. };
    var wf_rel: u8[..127] = ".github/workflows/cross-build.yml";
    let has_kcl = load_policy_and_workflow(cfg.project_dir[..], tel, pol, wf_rel);
    let def_vm_ram = resource_budget_ctx::default_vm_ram_mb_for_host(pol.total_ram_mb) as i64;
    let safe_conc = resource_budget_ctx::compute_safe_vm_concurrency(pol, run.concurrency, def_vm_ram);
    var hdr: u8[>..] = [];
    format(hdr, "[kact-build] run #", run.id, " project=", run.project[..], " mode=", run.mode[..],
           " targets=", run.targets_csv[..], " safe_vm_conc=", safe_conc,
           " kcl_cfg=", if has_kcl { "loaded" } else { "default" },
           " host_ram=", tel.used_ram_mb, "/", tel.total_ram_mb, "MB swap=", tel.swap_used_mb, "MB");
    build_store::append_build_log(db, cfg.run_id, "scheduler", "Resource Budget", "info", hdr[..]);

    var wave_no: i32 = 0;
    var any_fail = false;
    var cancelled = false;
    var jobs: build_store::BuildJobRecord[>..] = [];
    var slots: WaveSlot[>..] = [];
    for _ in 64 {
        if is_cancelled() || build_store::is_build_cancelled(db, cfg.run_id) {
            cancelled = true;
            break;
        }
        build_store::list_build_jobs(db, cfg.run_id, jobs);
        slots.clear();

        var pending_cnt: i32 = 0;
        var wave_vm_slots: i32 = 0;
        var wave_nat_slots: i32 = 0;
        host_metrics::sample_host(cfg.project_dir[..], tel);
        var proj_guest_mb = tel.active_kvmm_rss_mb;
        var proj_used_mb = tel.used_ram_mb;

        for i in jobs.len {
            if jobs[i].status[..] != "pending" { continue; }
            pending_cnt += 1;
            if job_needs_failed(jobs[..], jobs[i].needs_csv[..]) {
                let _ = build_store::update_build_job(db, jobs[i].id, "skipped", 1, 0);
                build_store::append_build_log(db, cfg.run_id, jobs[i].job_key[..], "Dependency Gate", "warn", "Skipped because upstream cross-compile job failed");
                any_fail = true;
                continue;
            }
            if !job_needs_satisfied(jobs[..], jobs[i].needs_csv[..]) { continue; }

            let is_vm = jobs[i].runner_id[..] != "macos-local";
            if is_vm && wave_vm_slots >= safe_conc { continue; }
            if !is_vm && wave_nat_slots >= pol.max_parallel_native { continue; }

            let vm_warm = is_vm && !cfg.dry_run && vm_runtime::is_vm_currently_running(db, jobs[i].runner_id[..]);
            var snap = host_metrics::to_budget_snapshot(tel, tel.active_kvmm_procs + wave_vm_slots, proj_guest_mb, wave_nat_slots);
            snap.used_ram_mb = proj_used_mb;
            let nat_ram_mb: i64 = if pol.total_ram_mb <= 16384 { 3072 } else { 5632 };
            let claim = resource_budget_ctx::JobClaim {
                is_vm: is_vm,
                vm_already_running: cfg.dry_run || vm_warm,
                is_native_compile: !is_vm,
                ram_mb: if cfg.dry_run { 256 } else if is_vm { def_vm_ram } else { nat_ram_mb },
                cpu_cores: 4,
            };
            var verdict = resource_budget_ctx::AdmissionVerdict { admitted: true, projected_ram_mb: proj_used_mb, projected_guest_ram_mb: proj_guest_mb, .. };
            if !cfg.dry_run {
                resource_budget_ctx::evaluate_admission(pol, snap, claim, verdict);
            }
            if !verdict.admitted {
                if slots.len == 0 {
                    var bmsg: u8[>..] = [];
                    format(bmsg, "[budget] blocked job ", jobs[i].job_key[..], ": ", verdict.reason_code[..],
                           " (used=", tel.used_ram_mb, "MB reclaimable=", tel.reclaimable_ram_mb,
                           "MB reserve=", pol.reserve_host_ram_mb, "MB requested=", claim.ram_mb,
                           "MB swap=", tel.swap_used_mb, "MB/", pol.swap_pause_mb, "MB pressure=L", tel.vm_pressure_level, ")");
                    build_store::append_build_log(db, cfg.run_id, jobs[i].job_key[..], "Resource Budget", "error", bmsg[..]);
                    let _ = build_store::update_build_job(db, jobs[i].id, "failed", 1, 1);
                    any_fail = true;
                }
                continue;
            }

            var script: u8[>..] = [];
            if cfg.dry_run {
                // Keep submitted labels and version metadata out of executable shell text.
                script.append("printf '%s\\n' '[kact-dryrun] simulated step'");
            } else if !resolve_job_script(cfg.project_dir[..], wf_rel[..], jobs[i].job_key[..], script) {
                build_store::append_build_log(db, cfg.run_id, jobs[i].job_key[..], "Resolve", "error", "missing workflow step or CI script");
                let _ = build_store::update_build_job(db, jobs[i].id, "failed", 1, 1);
                any_fail = true;
                continue;
            }
            let sname = if jobs[i].stage == 0 { "Compile & Stage" } else { "Package & Smoke Verify" };
            var req = executor::ExecStepReq {
                run_id: cfg.run_id,
                job_key: jobs[i].job_key,
                step_name: kboot_ddd::clip(sname, 63),
                runner_kind: if cfg.dry_run || !is_vm { runner_match_ctx::KIND_LOCAL_NATIVE } else { runner_match_ctx::KIND_KVMM_VM },
                runner_id: jobs[i].runner_id,
                workdir: if cfg.project_dir.len > 0 { cfg.project_dir } else { "." },
                shell: "bash",
                timeout_sec: 1800,
                script: copy(script),
            };
            var h: i64 = -1;
            var lvm: u8[>..] = [];
            var serr: u8[>..] = [];
            if !build_store::update_build_job(db, jobs[i].id, "running", 0, 1) {
                any_fail = true;
                continue;
            }
            if !executor::spawn_step_handle(db, req, h, lvm, serr) {
                build_store::append_build_log(db, cfg.run_id, jobs[i].job_key[..], sname, "error", serr[..]);
                let _ = build_store::update_build_job(db, jobs[i].id, "failed", 1, 2);
                any_fail = true;
                continue;
            }

            proj_used_mb = verdict.projected_ram_mb;
            proj_guest_mb = verdict.projected_guest_ram_mb;
            if is_vm { wave_vm_slots += 1; } else { wave_nat_slots += 1; }
            slots.push(WaveSlot {
                job_id: jobs[i].id,
                handle: h,
                active: true,
                exit_code: 0,
                cancelled: false,
                job_key: jobs[i].job_key,
                step_name: kboot_ddd::clip(sname, 63),
                leased_vm: kboot_ddd::clip(lvm[..], 63),
            });
        }

        if slots.len == 0 {
            if pending_cnt == 0 { break; }
            var still_ready = false;
            build_store::list_build_jobs(db, cfg.run_id, jobs);
            for k in jobs.len {
                if jobs[k].status[..] == "pending" { still_ready = true; break; }
            }
            if !still_ready { break; }
            sleep_ms(100);
            continue;
        }

        wave_no += 1;
        var wmsg: u8[>..] = [];
        format(wmsg, "[wave #", wave_no, "] dispatched ", slots.len, " parallel job(s) (vm=", wave_vm_slots, ", native=", wave_nat_slots, ")");
        build_store::append_build_log(db, cfg.run_id, "scheduler", "Wave Dispatch", "info", wmsg[..]);

        run_wave_slots(db, cfg.run_id, slots, 1800);

        for k in slots.len {
            if slots[k].cancelled { cancelled = true; }
            else if slots[k].exit_code != 0 { any_fail = true; }
        }
    }

    let status = if cancelled { "cancelled" } else if any_fail { "failed" } else { "succeeded" };
    let exit_code: i32 = if cancelled { 130 } else if any_fail { 1 } else { 0 };
    if !build_store::finish_build_run(db, cfg.run_id, status, exit_code) {
        write_stderr("kact build: could not persist terminal status\n");
    }
}

fn start_cross_build_json(project: const u8[:], version: const u8[:], git_ref: const u8[:],
                          mode: const u8[:], targets_csv: const u8[:], concurrency: i64,
                          run_tests: bool, code_sign: bool, auto_release: bool,
                          dry_run: bool, project_dir: const u8[:], out: u8[>..]&) -> i32 {
    let eff_proj = if project.len > 0 { project } else { "kstudio" };
    let eff_mode = if mode.len > 0 { mode } else { "candidate" };
    let eff_tgts = if targets_csv.len > 0 {
        targets_csv
    } else {
        "darwin-arm64,darwin-x64,win32-arm64,win32-x64,linux-arm64,linux-x64"
    };
    if concurrency > 2147483647 || concurrency < 0 {
        out.append("{\"ok\":false,\"error\":\"invalid concurrency\"}");
        return 400;
    }
    var tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(project_dir, tel);
    var pol = resource_budget_ctx::HostBudgetPolicy { .. };
    host_metrics::resolve_host_policy(tel, pol);
    let def_vm_ram = resource_budget_ctx::default_vm_ram_mb_for_host(pol.total_ram_mb) as i64;
    let eff_c = resource_budget_ctx::compute_safe_vm_concurrency(pol, if concurrency > 0 { concurrency as i32 } else { pol.max_parallel_vms }, def_vm_ram);

    var db_path: u8[>..] = [];
    build_store::resolve_build_db_path(db_path);
    var db, err = build_store::open_build_db_at(db_path[..]);
    if kboot_ddd::is_err(err) {
        out.append("{\"ok\":false,\"error\":\"failed opening persistent build.db\"}");
        return 500;
    }
    defer kboot_orm::db_close(db);

    if eff_proj.len > 63 || version.len > 31 || git_ref.len > 127 || eff_mode.len > 15 ||
       eff_tgts.len > 127 || db_path.len > 255 || project_dir.len > 255 {
        out.append("{\"ok\":false,\"error\":\"build field exceeds capacity\"}");
        return 400;
    }
    var bcfg = build_config::LocalBuildConfig { .. };
    let _ = build_config::load_for_project_dir(project_dir, bcfg);
    if kboot_ddd::is_err(kboot_orm::db_begin(db)) {
        out.append("{\"ok\":false,\"error\":\"failed starting build transaction\"}");
        return 500;
    }
    let rec = build_store::BuildRunRecord {
        project: kboot_ddd::clip(eff_proj, 63),
        version: kboot_ddd::clip(if version.len > 0 { version } else { "0.0.0-dev" }, 31),
        git_ref: kboot_ddd::clip(if git_ref.len > 0 { git_ref } else { "HEAD" }, 127),
        mode: kboot_ddd::clip(eff_mode, 15),
        targets_csv: kboot_ddd::clip(eff_tgts, 127),
        concurrency: eff_c,
        run_tests: run_tests,
        code_sign: code_sign,
        auto_release: auto_release,
        status: "running",
        ..
    };
    let rid = build_store::create_build_run(db, rec);
    let njobs = if rid > 0 { plan_cross_platform_jobs(db, rid, eff_tgts, bcfg) } else { -1 };
    if njobs == 0 {
        let _ = kboot_orm::db_rollback(db);
        out.append("{\"ok\":false,\"error\":\"no recognized targets\"}");
        return 400;
    }
    if njobs < 0 || !build_store::claim_run(db, rid) || kboot_ddd::is_err(kboot_orm::db_commit(db)) {
        let _ = kboot_orm::db_rollback(db);
        out.append("{\"ok\":false,\"error\":\"failed persisting build plan\"}");
        return 500;
    }
    // Close before thread_spawn so child TLS _k_gl does not inherit a stale kboot_orm pool slot.
    kboot_orm::db_close(db);
    let wcfg = OrchestratorWorkerCfg {
        run_id: rid,
        db_path: kboot_ddd::clip(db_path[..], 255),
        project_dir: kboot_ddd::clip(project_dir, 255),
        dry_run: dry_run,
    };
    let _ = thread_spawn(orchestrator_worker, wcfg);

    format(out, "{\"ok\":true,\"id\":", rid, ",\"jobsPlanned\":", njobs, ",\"safeConcurrency\":", eff_c, "}");
    return 200;
}

// Retry failed/interrupted/skipped jobs of an existing run while preserving succeeded upstream cross-compile artifacts!
fn retry_failed_run_json(run_id: i64, project_dir: const u8[:], dry_run: bool, out: u8[>..]&) -> i32 {
    if run_id <= 0 {
        out.append("{\"ok\":false,\"error\":\"invalid run id\"}");
        return 400;
    }
    var db_path: u8[>..] = [];
    build_store::resolve_build_db_path(db_path);
    var db, err = build_store::open_build_db_at(db_path[..]);
    if kboot_ddd::is_err(err) {
        out.append("{\"ok\":false,\"error\":\"failed opening build.db\"}");
        return 500;
    }
    defer kboot_orm::db_close(db);

    if db_path.len > 255 || project_dir.len > 255 {
        out.append("{\"ok\":false,\"error\":\"worker path exceeds capacity\"}");
        return 400;
    }
    var reset_n: i64 = 0;
    let rc = build_store::retry_build_run(db, run_id, reset_n);
    if rc != 200 {
        if rc == 404 { out.append("{\"ok\":false,\"error\":\"build run not found\"}"); }
        else if rc == 409 { out.append("{\"ok\":false,\"error\":\"build run cannot be retried\"}"); }
        else { out.append("{\"ok\":false,\"error\":\"failed resetting build run\"}"); }
        return rc;
    }
    build_store::append_build_log(db, run_id, "scheduler", "Resume", "info", str("[kact-build] resuming run #", run_id, " (", reset_n, " failed/pending jobs reset; succeeded upstream jobs preserved)")[..]);
    // Close before thread_spawn so child TLS _k_gl does not inherit a stale kboot_orm pool slot.
    kboot_orm::db_close(db);

    let wcfg = OrchestratorWorkerCfg {
        run_id: run_id,
        db_path: kboot_ddd::clip(db_path[..], 255),
        project_dir: kboot_ddd::clip(project_dir, 255),
        dry_run: dry_run,
    };
    let _ = thread_spawn(orchestrator_worker, wcfg);

    format(out, "{\"ok\":true,\"id\":", run_id, ",\"resetJobs\":", reset_n, "}");
    return 200;
}

fn query_build_overview_json(out: u8[>..]&) -> i32 {
    out.clear();
    var db, err = build_store::open_build_db();
    if kboot_ddd::is_err(err) {
        out.append("{\"ok\":false,\"error\":\"failed opening build.db\"}");
        return 500;
    }
    defer kboot_orm::db_close(db);

    var runs: build_store::BuildRunRecord[>..] = [];
    build_store::list_build_runs(db, 40, runs);
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(db, projs);
    var rels: build_store::ReleaseRecord[>..] = [];
    build_store::list_releases(db, rels);

    var n_run: i32 = 0; var n_ok: i32 = 0; var n_fail: i32 = 0;
    for i in runs.len {
        if runs[i].status[..] == "running" { n_run += 1; }
        else if runs[i].status[..] == "succeeded" { n_ok += 1; }
        else if runs[i].status[..] == "failed" { n_fail += 1; }
    }

    format(out, "{\"ok\":true,\"stats\":{\"running\":", n_run, ",\"succeeded\":", n_ok,
           ",\"failed\":", n_fail, ",\"totalRuns\":", runs.len, ",\"vms\":", vms.len,
           ",\"projects\":", projs.len, "},\"runs\":[");
    for i in runs.len {
        if i > 0 { out.push(','); }
        build_store::format_run_json(runs[i], out);
    }
    out.append("],\"projects\":[");
    for i in projs.len {
        if i > 0 { out.push(','); }
        out.append("{\"name\":"); jesc(out, projs[i].name[..]);
        out.append(",\"repo\":"); jesc(out, projs[i].repo[..]);
        out.append(",\"rootDir\":"); jesc(out, projs[i].root_dir[..]);
        out.append(",\"workflow\":"); jesc(out, projs[i].workflow_path[..]);
        out.append(",\"version\":"); jesc(out, projs[i].last_version[..]);
        out.push('}');
    }
    out.append("],\"releases\":[");
    for i in rels.len {
        if i > 0 { out.push(','); }
        out.append("{\"project\":"); jesc(out, rels[i].project[..]);
        out.append(",\"tag\":"); jesc(out, rels[i].tag[..]);
        out.append(",\"commit\":"); jesc(out, rels[i].commit_sha[..]);
        out.append(",\"channel\":"); jesc(out, rels[i].channel[..]);
        out.append(",\"status\":"); jesc(out, rels[i].status[..]);
        format(out, ",\"phase\":", rels[i].phase, "}");
    }
    out.append("]}");
    return 200;
}

fn submitted_run_id(response: const u8[:]) -> i64 {
    var nodes: json::Node[>..] = [];
    var buf: u8[>..] = [];
    let root, err = json::parse(response, nodes, buf);
    if err.len != 0 { return 0; }
    let rid, valid = json::as_i64(json::member(root, "id"));
    if !valid || rid <= 0 { return 0; }
    return rid;
}

fn run_is_terminal(status: const u8[:]) -> bool {
    return status == "succeeded" || status == "failed" || status == "cancelled" || status == "interrupted";
}

fn query_run_detail_json(run_id: i64, after_seq: i64, out: u8[>..]&) -> i32 {
    var terminal = false;
    return query_run_snapshot_json(run_id, after_seq, out, terminal);
}

fn query_run_snapshot_json(run_id: i64, after_seq: i64, out: u8[>..]&, terminal: bool&) -> i32 {
    terminal = false;
    out.clear();
    if run_id <= 0 {
        out.append("{\"ok\":false,\"error\":\"invalid run id\"}");
        return 400;
    }
    var db, err = build_store::open_build_db();
    if kboot_ddd::is_err(err) {
        out.append("{\"ok\":false,\"error\":\"failed opening build.db\"}");
        return 500;
    }
    defer kboot_orm::db_close(db);

    var run = build_store::BuildRunRecord { .. };
    if !build_store::find_build_run(db, run_id, run) {
        out.append("{\"ok\":false,\"error\":\"run not found\"}");
        return 404;
    }
    terminal = run_is_terminal(run.status[..]);
    var jobs: build_store::BuildJobRecord[>..] = [];
    build_store::list_build_jobs(db, run_id, jobs);
    var logs: build_store::BuildLogRecord[>..] = [];
    build_store::query_build_logs(db, run_id, after_seq, 400, logs);

    out.append("{\"ok\":true,\"run\":");
    build_store::format_run_json(run, out);
    out.append(",\"jobs\":[");
    for i in jobs.len {
        if i > 0 { out.push(','); }
        build_store::format_job_json(jobs[i], out);
    }
    out.append("],\"logs\":[");
    for i in logs.len {
        if i > 0 { out.push(','); }
        format(out, "{\"seq\":", logs[i].seq, ",\"tsMs\":", logs[i].ts_ms, ",\"job\":");
        jesc(out, logs[i].job_key[..]);
        out.append(",\"step\":"); jesc(out, logs[i].step_name[..]);
        out.append(",\"level\":"); jesc(out, logs[i].level[..]);
        out.append(",\"line\":"); jesc(out, logs[i].line[..]);
        out.push('}');
    }
    out.append("]}");
    return 200;
}
