// Comprehensive Pure-K Unit & Live Integration Tests for Local Cross-Platform Build System
// Covers:
//   1. Domain: runner_match_ctx, resource_budget_ctx, vm_fsm_ctx, release_policy_ctx
//   2. Infrastructure: persistent build_store + redaction + restart recovery, host_metrics,
//      env_manager, vm_disk & vm_runtime (Pure-K raw-cow, zero QEMU), github_release (SHA-256 + Phase 1/2 gates)
//   3. Live HTTP Control Plane: control_api::start_build_console (GET /, /api/metrics/host,
//      /api/envs, /api/build/overview, POST /api/build/start, POST /api/build/retry, CSRF 403 guard)

import std;
import os;
import net;
import kboot_ddd;
import kboot_orm;
import kact from "..";
import kact.src.tar;
import kact.src.crypto;
import kact.src.logger;
import kact.src.domain.kcl_ctx;
import kact.src.domain.workspace_ctx;
import kact.src.domain.session_ctx;
import kact.src.domain.runner_match_ctx;
import kact.src.domain.resource_budget_ctx;
import kact.src.domain.vm_fsm_ctx;
import kact.src.domain.vm_spec_ctx;
import kact.src.domain.release_policy_ctx;
import kact.src.infrastructure.kcl_loader;
import kact.src.infrastructure.state_store;
import kact.src.infrastructure.file_watcher;
import kact.src.infrastructure.k8s_adapter;
import kact.src.infrastructure.k3s_admin;
import kact.src.infrastructure.ci_scheduler;
import kact.src.infrastructure.ssh_runners;
import kact.src.infrastructure.krun_builder;
import kact.src.infrastructure.build_store;
import kact.src.infrastructure.host_metrics;
import kact.src.infrastructure.env_manager;
import kact.src.infrastructure.vm_disk;
import kact.src.infrastructure.vm_runtime;
import kact.src.infrastructure.vm_spec_store;
import kact.src.infrastructure.vm_iac;
import kact.src.infrastructure.executor;
import kact.src.infrastructure.github_release;
import kact.src.infrastructure.build_workspace;
import kact.src.infrastructure.build_config;
import kact.src.application.build_orchestrator;
import kact.src.interfaces.control_api;
import kact.src.interfaces.remote_client;

fn assert_true(cond: bool, msg: const u8[:]) {
    if !cond {
        print("ASSERT FAILED: ", msg);
        abort(msg);
    }
}

fn test_runner_match_domain() {
    assert_true(runner_match_ctx::runner_matches_all_labels("self-hosted,linux,arm64,hvf,cross-windows", "self-hosted,linux,aarch64"), "subset match + aarch64 alias");
    assert_true(runner_match_ctx::runner_matches_all_labels("self-hosted,windows,x64,tcg", "self-hosted,win32,amd64"), "win32+amd64 canonicalization");
    assert_true(!runner_match_ctx::runner_matches_all_labels("self-hosted,linux,arm64", "self-hosted,linux,x64"), "reject missing label");
    assert_true(!runner_match_ctx::runner_matches_all_labels("self-hosted,linux", ""), "reject empty required labels");

    var runners: runner_match_ctx::RunnerProfile[>..] = [];
    runners.push(runner_match_ctx::RunnerProfile { id: "win-fallback", kind: runner_match_ctx::KIND_SSH_REMOTE, os: "linux", arch: "arm64", accel: runner_match_ctx::ACCEL_FALLBACK, labels: "self-hosted,linux,arm64", healthy: true, .. });
    runners.push(runner_match_ctx::RunnerProfile { id: "krun-hvf", kind: runner_match_ctx::KIND_SSH_REMOTE, os: "linux", arch: "arm64", accel: runner_match_ctx::ACCEL_HVF, labels: "self-hosted,linux,arm64,hvf", healthy: true, .. });
    var idx: i32 = -1;
    assert_true(runner_match_ctx::select_best_runner("self-hosted,linux,arm64", false, runners[..], idx), "select best runner");
    assert_true(idx == 1, "prefers HVF over fallback");

    // Verify Pure-K acceleration ranking: knix-zero-hv > kvmm-hvf > kvmm-tso-x64 > hvf > fallback
    runners.push(runner_match_ctx::RunnerProfile { id: "kvmm-arm64", kind: runner_match_ctx::KIND_KVMM_VM, os: "linux", arch: "arm64", accel: runner_match_ctx::ACCEL_KVMM_HVF, labels: "self-hosted,linux,arm64,kvmm", healthy: true, .. });
    assert_true(runner_match_ctx::select_best_runner("self-hosted,linux,arm64", false, runners[..], idx) && idx == 2, "prefers KVMM HVF over HVF");
    runners.push(runner_match_ctx::RunnerProfile { id: "knix-arm64", kind: runner_match_ctx::KIND_KNIX_SANDBOX, os: "linux", arch: "arm64", accel: runner_match_ctx::ACCEL_KNIX_ZEROHV, labels: "self-hosted,linux,arm64,knix", healthy: true, .. });
    assert_true(runner_match_ctx::select_best_runner("self-hosted,linux,arm64", false, runners[..], idx) && idx == 3, "prefers Knix zero-HV over KVMM HVF");
    assert_true(runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_KVMM_TSO_X64) < runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_FALLBACK), "KVMM Hardware TSO outranks fallback");

    var routes: runner_match_ctx::CrossRouteRule[>..] = [];
    routes.push(runner_match_ctx::CrossRouteRule { target_id: "win32-x64", compile_runner: "krun-arm64", verify_runner: "win-x64", artifact_glob: "*.exe" });
    var ridx: i32 = -1;
    assert_true(runner_match_ctx::resolve_cross_route("WIN32-X64", routes[..], ridx) && ridx == 0, "cross route lookup");
    print("[PASS] runner_match_ctx");
}

fn test_resource_budget_domain() {
    let pol = resource_budget_ctx::HostBudgetPolicy { .. };
    var snap = resource_budget_ctx::HostSnapshot { total_ram_mb: 32768, used_ram_mb: 10240, swap_used_mb: 512, free_disk_gb: 200, active_vms: 0, active_guest_ram_mb: 0, active_native_jobs: 0 };
    var v = resource_budget_ctx::AdmissionVerdict { .. };

    // Admit 1st 6 GiB VM
    let vm_claim = resource_budget_ctx::JobClaim { is_vm: true, vm_already_running: false, is_native_compile: false, ram_mb: 6144, cpu_cores: 4 };
    resource_budget_ctx::evaluate_admission(pol, snap, vm_claim, v);
    assert_true(v.admitted && v.projected_guest_ram_mb == 6144, "admit 1st 6 GiB VM");

    // Reject 3rd concurrent VM (max_parallel_vms = 2)
    snap.active_vms = 2;
    snap.active_guest_ram_mb = 12288;
    snap.used_ram_mb = 16384;
    resource_budget_ctx::evaluate_admission(pol, snap, vm_claim, v);
    assert_true(!v.admitted && v.reason_code[..] == "vm_count_limit", "reject 3rd concurrent VM");

    // Reuse already-running VM does not add guest RAM
    let reuse_claim = resource_budget_ctx::JobClaim { is_vm: true, vm_already_running: true, is_native_compile: false, ram_mb: 6144, cpu_cores: 4 };
    resource_budget_ctx::evaluate_admission(pol, snap, reuse_claim, v);
    assert_true(v.admitted && v.projected_guest_ram_mb == 12288, "allow reusing running VM");

    // Reject when swap pressure >= 4 GiB
    snap.active_vms = 0; snap.active_guest_ram_mb = 0; snap.used_ram_mb = 10240; snap.swap_used_mb = 4096;
    resource_budget_ctx::evaluate_admission(pol, snap, vm_claim, v);
    assert_true(!v.admitted && v.reason_code[..] == "swap_pressure", "reject under swap pressure");

    // Reject when disk < 30 GiB
    snap.swap_used_mb = 0; snap.free_disk_gb = 20;
    resource_budget_ctx::evaluate_admission(pol, snap, vm_claim, v);
    assert_true(!v.admitted && v.reason_code[..] == "disk_low", "reject under low disk");

    // Reject invalid negative / huge claims
    snap.free_disk_gb = 200;
    let bad_claim = resource_budget_ctx::JobClaim { is_vm: true, ram_mb: -1, .. };
    resource_budget_ctx::evaluate_admission(pol, snap, bad_claim, v);
    assert_true(!v.admitted && v.reason_code[..] == "invalid_claim", "reject negative claim");

    assert_true(resource_budget_ctx::compute_safe_vm_concurrency(pol, 4, 6144) == 2, "clamp concurrency to 2 on 32 GiB host");
    assert_true(resource_budget_ctx::estimate_matrix_peak_ram_mb(pol, true, 4, 2, 6144) == 25088, "peak RAM estimate matches policy");

    // Knix zero-HV sandbox consumes 0 guest RAM & CoW snapshot restore discounts shared RAM pages
    snap.active_vms = 2; snap.active_guest_ram_mb = 12288; snap.used_ram_mb = 16384; snap.swap_used_mb = 0; snap.free_disk_gb = 200;
    let knix_claim = resource_budget_ctx::JobClaim { is_vm: false, is_knix_sandbox: true, ram_mb: 512, cpu_cores: 2, .. };
    resource_budget_ctx::evaluate_admission(pol, snap, knix_claim, v);
    assert_true(v.admitted && v.projected_guest_ram_mb == 12288, "Knix zero-HV sandbox admitted without consuming VM slot");
    snap.active_vms = 1; snap.active_guest_ram_mb = 8192; snap.used_ram_mb = 14000;
    let cow_claim = resource_budget_ctx::JobClaim { is_vm: true, vm_already_running: false, cow_shared_ram_mb: 2048, ram_mb: 6144, cpu_cores: 4, .. };
    resource_budget_ctx::evaluate_admission(pol, snap, cow_claim, v);
    assert_true(v.admitted && v.projected_guest_ram_mb == 12288, "CoW snapshot restore accounts for shared RAM pages");

    // Host-RAM-adaptive policy: 16 GiB M5 MacBook Air (must NOT be starved by 7 GiB reserve / 6 GiB VM default!)
    let pol16 = resource_budget_ctx::policy_for_host(16384, 10);
    assert_true(pol16.reserve_host_ram_mb == 3072 && pol16.max_guest_ram_mb == 10240 && pol16.max_parallel_vms == 4, "16 GiB MacBook Air adaptive policy");
    assert_true(resource_budget_ctx::default_vm_ram_mb_for_host(16384) == 2048, "16 GiB default VM RAM is 2 GiB");
    let snap16_busy = resource_budget_ctx::HostSnapshot { total_ram_mb: 16384, used_ram_mb: 7680, swap_used_mb: 0, free_disk_gb: 60, active_vms: 0, active_guest_ram_mb: 0, active_native_jobs: 0 };
    let claim_4g = resource_budget_ctx::JobClaim { is_vm: true, ram_mb: 4096, cpu_cores: 4, .. };
    resource_budget_ctx::evaluate_admission(pol16, snap16_busy, claim_4g, v);
    assert_true(v.admitted, "16 GiB MacBook Air with 7.5 GiB used admits 4 GiB VM (was 0 VMs before fix)");
    let snap16_idle = resource_budget_ctx::HostSnapshot { total_ram_mb: 16384, used_ram_mb: 4608, swap_used_mb: 0, free_disk_gb: 60, active_vms: 1, active_guest_ram_mb: 4096, active_native_jobs: 0 };
    resource_budget_ctx::evaluate_admission(pol16, snap16_idle, claim_4g, v);
    assert_true(v.admitted && v.projected_guest_ram_mb == 8192, "16 GiB MacBook Air admits 2nd 4 GiB VM when 4.5 GiB used");
    assert_true(resource_budget_ctx::autofit_vm_ram_mb(6144, 5300, 10240) == 5300, "autofit bounds 6 GiB request to 5300 MiB headroom");
    let pol64 = resource_budget_ctx::policy_for_host(65536, 16);
    assert_true(pol64.total_ram_mb == 65536 && pol64.max_guest_ram_mb == 53248 && pol64.max_parallel_vms == 8, "64 GiB host scales beyond 32 GiB cap");
    print("[PASS] resource_budget_ctx");
}

fn test_vm_fsm_domain() {
    var vm = vm_fsm_ctx::VmFsmState { requires_tpm: true, .. };
    assert_true(vm_fsm_ctx::can_start(vm), "stopped VM can start");
    assert_true(vm_fsm_ctx::can_snapshot(vm), "stopped VM can snapshot");
    assert_true(!vm_fsm_ctx::acquire_lease(vm), "cannot acquire lease while stopped");

    assert_true(vm_fsm_ctx::transition_start(vm) && vm.pid_alive && vm.vtpm_active, "start sets pid + in-process vtpm");
    assert_true(vm_fsm_ctx::transition_ready(vm, 1000), "ready transition");
    assert_true(vm_fsm_ctx::acquire_lease(vm) && vm.state == vm_fsm_ctx::VM_BUSY && vm.active_leases == 1, "acquire lease");
    assert_true(!vm_fsm_ctx::should_idle_shutdown(vm, 999999, 1000), "never idle-shutdown with active lease");
    assert_true(!vm_fsm_ctx::transition_stop_begin(vm, false), "graceful stop blocked by active lease");

    assert_true(vm_fsm_ctx::release_lease(vm, 2000) && vm.state == vm_fsm_ctx::VM_READY && vm.active_leases == 0, "release lease -> ready");
    assert_true(!vm_fsm_ctx::can_live_snapshot(vm), "ready unpaused VM refuses live snapshot");
    assert_true(vm_fsm_ctx::transition_pause(vm) && vm.state == vm_fsm_ctx::VM_PAUSED, "pause transition for KVMS v2 snapshot");
    assert_true(vm_fsm_ctx::can_live_snapshot(vm), "paused VM with 0 leases allows live snapshot");
    var plist: vm_fsm_ctx::VmFsmState[>..] = [];
    plist.push(vm);
    assert_true(!vm_fsm_ctx::is_eject_safe(plist[..]), "eject unsafe while VM paused");
    assert_true(vm_fsm_ctx::transition_resume(vm, 2000) && vm.state == vm_fsm_ctx::VM_READY, "resume transition restores ready");
    assert_true(!vm_fsm_ctx::should_idle_shutdown(vm, 2500, 1000), "not idle long enough");
    assert_true(vm_fsm_ctx::should_idle_shutdown(vm, 3000, 1000), "idle timeout triggers shutdown");

    var list: vm_fsm_ctx::VmFsmState[>..] = [];
    list.push(vm);
    assert_true(!vm_fsm_ctx::is_eject_safe(list[..]), "eject unsafe while VM running");

    assert_true(vm_fsm_ctx::transition_stop_begin(vm, false), "graceful stop allowed when idle");
    vm_fsm_ctx::transition_stopped(vm);
    assert_true(!vm.pid_alive && !vm.vtpm_active && vm.active_leases == 0, "stopped clears pid + vtpm");
    list[0] = vm;
    assert_true(vm_fsm_ctx::is_eject_safe(list[..]), "eject safe once all halted");
    print("[PASS] vm_fsm_ctx");
}

fn push_row(rows: release_policy_ctx::PlatformAssetStatus[>..]&, tid: const u8[:], signed: bool) {
    rows.push(release_policy_ctx::PlatformAssetStatus {
        target_id: kboot_ddd::clip(tid, 31),
        required: true,
        commit_sha: "abcdef1234567",
        has_installer: true,
        has_archive: true,
        has_checksums: true,
        has_feed: true,
        tests_passed: true,
        signed_notarized: signed,
        binary_uploaded: false,
        binary_verified: false,
        feed_published: false,
        public_verified: false,
    });
}

fn test_release_policy_domain() {
    let pol = release_policy_ctx::ReleasePolicy {
        expected_tag: "v0.3.33",
        expected_commit: "abcdef1234567",
        require_macos_signed: true,
        is_prerelease: false,
    };
    assert_true(release_policy_ctx::is_valid_semver_tag("v0.3.33"), "valid semver");
    assert_true(release_policy_ctx::is_valid_semver_tag("v1.0.0-rc.1"), "valid prerelease semver");
    assert_true(!release_policy_ctx::is_valid_semver_tag("0.3.33"), "reject missing v prefix");

    var rows: release_policy_ctx::PlatformAssetStatus[>..] = [];
    push_row(rows, "darwin-arm64", true);
    push_row(rows, "darwin-x64", true);
    push_row(rows, "win32-arm64", false);
    push_row(rows, "win32-x64", false);
    push_row(rows, "linux-arm64", false);
    push_row(rows, "linux-x64", false);

    var g1 = release_policy_ctx::GateResult { .. };
    var g2 = release_policy_ctx::GateResult { .. };
    // Missing macOS signature blocks Phase 1
    rows[0].signed_notarized = false;
    release_policy_ctx::evaluate_phase1_binary_gate(pol, rows[..], g1);
    assert_true(!g1.allowed, "unsigned macOS blocks phase 1");

    // Fix signature -> Phase 1 passes, but Phase 2 MUST block because binaries not yet uploaded+verified
    rows[0].signed_notarized = true;
    release_policy_ctx::evaluate_phase1_binary_gate(pol, rows[..], g1);
    assert_true(g1.allowed, "phase 1 passes when all 6 complete & macOS signed");
    release_policy_ctx::evaluate_phase2_feed_gate(pol, rows[..], g2);
    assert_true(!g2.allowed, "two-phase barrier blocks feeds before binary upload+verify");

    // Upload + verify all 6 -> Phase 2 passes
    for i in 6 {
        rows[i].binary_uploaded = true;
        rows[i].binary_verified = true;
    }
    release_policy_ctx::evaluate_phase2_feed_gate(pol, rows[..], g2);
    assert_true(g2.allowed, "phase 2 allowed after all 6 binaries uploaded+verified");
    assert_true(!release_policy_ctx::is_release_fully_verified(rows[..]), "not fully verified until feeds published & readback checked");
    for i in 6 {
        rows[i].feed_published = true;
        rows[i].public_verified = true;
    }
    assert_true(release_policy_ctx::is_release_fully_verified(rows[..]), "phase 3 fully verified");
    print("[PASS] release_policy_ctx");
}

fn test_store_infra_and_live_api() {
    var tmp_dir: u8[>..] = [];
    assert_true(create_temp_dir("kact-lb-", tmp_dir), "create isolated build console directory");
    defer assert_true(remove_dir_all(tmp_dir[..]), "remove console files");
    let db_path = str(tmp_dir[..], "/build.db");
    // The HTTP handlers open their own connections, including when invoked by k test.
    assert_true(setenv("KACT_BUILD_DB", db_path[..]), "isolate all HTTP build store writes");

    // 1. Secret redaction + persistent store + crash recovery
    var red: u8[>..] = [];
    build_store::redact_sensitive_line("GITHUB_TOKEN=ghp_supersecret1234567890 ok", red);
    assert_true(find(red[..], "ghp_supersecret") < 0 && find(red[..], "***") >= 0, "redacts GITHUB_TOKEN");

    var db, derr = build_store::open_build_db_at(db_path[..]);
    assert_true(!kboot_ddd::is_err(derr), "open persistent build.db");
    let orec = build_store::BuildRunRecord {
        project: "kstudio", version: "0.3.33", git_ref: "main", mode: "candidate",
        targets_csv: "darwin-arm64", status: "running", ..
    };
    let orphan_id = build_store::create_build_run(db, orec);
    assert_true(orphan_id > 0, "create orphan running build");
    let rec_n = build_store::recover_interrupted_runs(db);
    assert_true(rec_n >= 1, "recover_interrupted_runs marks orphaned run interrupted");
    var loaded = build_store::BuildRunRecord { .. };
    assert_true(build_store::find_build_run(db, orphan_id, loaded) && loaded.status[..] == "interrupted", "orphan run recovered as interrupted");

    // 2. Host telemetry & toolchain probes
    var ht = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(tmp_dir[..], ht);
    assert_true(ht.total_ram_mb >= 4096 && ht.cpu_cores >= 1, "host telemetry samples real RAM & cores");

    var probes: env_manager::ToolProbe[>..] = [];
    env_manager::probe_host_toolchains(probes);
    assert_true(probes.len >= 6, "probes host toolchains");

    // 2b. Verify .kact/build.kcl declarative infrastructure config parsing & GHA cross-build.yml step extraction
    var bcfg = build_config::LocalBuildConfig { .. };
    if build_config::load_from_file("../kstudio/.kact/build.kcl", bcfg) {
        assert_true(bcfg.loaded && bcfg.project_name[..] == "kstudio" && bcfg.policy.max_parallel_vms == 2 && bcfg.routes.len == 3,
                    "parses kstudio/.kact/build.kcl policy and 3 cross_routes");
        var wf_script: u8[>..] = [];
        assert_true(build_config::extract_workflow_job_script("../kstudio", bcfg.workflow[..], "build-darwin-arm64", wf_script) &&
                    find(wf_script[..], "release-macos") >= 0, "extracts real macos-arm64 run step from kstudio cross-build.yml");
        print("[PASS] build_config (.kact/build.kcl + standard GHA cross-build.yml extraction)");
    }

    // 3. SHA-256 pure-K file digest + release matrix DB gate
    let sample_file = str(tmp_dir[..], "/sample.bin");
    assert_true(write_file(sample_file[..], "kact-local-build-artifact-v1"), "write sample artifact");
    var hex: u8[>..] = [];
    assert_true(github_release::sha256_file_hex(sample_file[..], hex) && hex.len == 64, "pure-K SHA-256 produces 64-char hex");

    // 4. Real Pure-K kvmm raw-cow overlay test on a disposable disk in /tmp (ZERO qemu-img)
    var kvmm_bin: u8[>..] = [];
    if vm_disk::find_kvmm_bin(kvmm_bin) {
        let base_img = str(tmp_dir[..], "/base.raw");
        let ovl_img = str(tmp_dir[..], "/overlay.raw");
        var derr_img: u8[>..] = [];
        assert_true(vm_disk::create_raw(base_img[..], 1, derr_img), "kvmm img create-raw base.raw");
        assert_true(vm_runtime::create_cow_overlay(base_img[..], ovl_img[..]), "Pure-K create_cow_overlay succeeds");
        assert_true(file_exists(ovl_img[..]), "overlay raw-cow exists");
        print("[PASS] Pure-K vm_runtime CoW overlay (zero qemu-img)");
    }

    kboot_orm::db_close(db);

    // 5. Live HTTP Build Console (`control_api::start_build_console`) on :19358
    var srv = control_api::RunningControlApi { .. };
    assert_true(control_api::start_build_console("127.0.0.1", 19358, tmp_dir[..], srv), "start_build_console");
    sleep_ms(120);

    var body: u8[>..] = [];
    let sc_root = remote_client::http_call("127.0.0.1", 19358, "GET", "/", "", body);
    assert_true(sc_root == 200 && find(body[..], "\"engine\":\"kgpui\"") >= 0 && find(body[..], "\"web\":false") >= 0 &&
                find(body[..], "\"mode\":\"overview\"") >= 0, "GET / returns pure-JSON KGPUI Control Plane metadata (zero Web)");

    let sc_wfy_bad = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/workflows/yaml?project=kstudio&file=../secret.yml", "", body);
    assert_true(sc_wfy_bad == 400, "GET /api/workflows/yaml blocks path traversal with 400");

    let sc_m = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/metrics/host", "", body);
    assert_true(sc_m == 200 && find(body[..], "\"totalRamMb\":") >= 0 && find(body[..], "\"maxGuestRamMb\":") >= 0 && find(body[..], "\"reserveHostRamMb\":") >= 0, "GET /api/metrics/host");

    let sc_e = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/envs", "", body);
    assert_true(sc_e == 200 && find(body[..], "\"tools\":[") >= 0, "GET /api/envs");

    let sc_ep = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/envs?profile=tauri-cross", "", body);
    assert_true(sc_ep == 200 && find(body[..], "\"profile\":\"tauri-cross\"") >= 0 && find(body[..], "\"warnings\":[") >= 0,
                "GET /api/envs?profile=tauri-cross returns profile & guardrail warnings");

    let sc_iw = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/init-windows",
        "{\"name\":\"win11-api\",\"isoPath\":\"/tmp/nonexistent-win11.iso\",\"dryRun\":true}", body);
    assert_true(sc_iw == 200 && find(body[..], "\"compliance\":\"local-licensed-iso\"") >= 0, "POST /api/vms/init-windows dryRun");

    var pe_body: u8[>..] = [];
    format(pe_body, "{\"artifactPath\":\"", sample_file[..], "\"}");
    let sc_pe = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/verify-win-pe", pe_body[..], body);
    assert_true(sc_pe == 200 && find(body[..], "\"tier\":\"tier1-cross-precheck\"") >= 0, "POST /api/vms/verify-win-pe Tier-1 precheck");

    let sc_gc = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/gc", "{\"dryRun\":true}", body);
    assert_true(sc_gc == 200 && find(body[..], "\"dryRun\":true") >= 0, "POST /api/vms/gc dryRun");

    let sc_p = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/projects", "", body);
    assert_true(sc_p == 200 && find(body[..], "\"projects\":[") >= 0, "GET /api/projects");

    let sc_r = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/runners", "", body);
    assert_true(sc_r == 200 && find(body[..], "\"macos-local\"") >= 0, "GET /api/runners");

    let sc_c = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/cache", "", body);
    assert_true(sc_c == 200 && find(body[..], "\"pools\":[") >= 0, "GET /api/cache");

    var reg_body: u8[>..] = [];
    format(reg_body, "{\"runId\":1,\"project\":\"kstudio\",\"version\":\"0.3.33\",\"targetId\":\"darwin-arm64\",\"kind\":\"archive\",\"path\":\"", sample_file[..], "\",\"signStatus\":\"notarized\"}");
    let sc_reg = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/artifacts/register", reg_body[..], body);
    assert_true(sc_reg == 200 && find(body[..], "\"sha256\":\"") >= 0, "POST /api/artifacts/register");

    let sc_art = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/artifacts?runId=1", "", body);
    assert_true(sc_art == 200 && find(body[..], "sample.bin") >= 0, "GET /api/artifacts");

    // Verify VM Creation Wizard backend + SSH port collision 409 guard + Pure-K CoW clone (zero qemu-img)
    var kvmm_api: u8[>..] = [];
    if vm_disk::find_kvmm_bin(kvmm_api) {
        var vm_create_body: u8[>..] = [];
        format(vm_create_body, "{\"name\":\"disp-arm64\",\"os\":\"linux\",\"arch\":\"arm64\",\"accel\":\"hvf\",\"vcpus\":4,\"ramMb\":4096,\"diskGb\":1,\"sshPort\":22777,\"vmDir\":\"", tmp_dir[..], "/disp-vm\"}");
        let sc_vmc = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/create", vm_create_body[..], body);
        assert_true(sc_vmc == 200 && find(body[..], "\"disp-arm64\"") >= 0, "POST /api/vms/create creates disposable Pure-K raw-cow VM");

        var vm_dup_port: u8[>..] = [];
        format(vm_dup_port, "{\"name\":\"disp-dup\",\"os\":\"linux\",\"arch\":\"arm64\",\"accel\":\"hvf\",\"vcpus\":4,\"ramMb\":4096,\"diskGb\":1,\"sshPort\":22777,\"vmDir\":\"", tmp_dir[..], "/disp-vm2\"}");
        let sc_vmd = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/create", vm_dup_port[..], body);
        assert_true(sc_vmd == 409, "POST /api/vms/create rejects duplicate SSH port with 409");

        // Verify CoW VM clone on stopped disposable VM
        var vm_clone_body: u8[>..] = [];
        format(vm_clone_body, "{\"source\":\"disp-arm64\",\"name\":\"disp-clone\",\"sshPort\":22778,\"vmDir\":\"", tmp_dir[..], "/disp-vm-clone\"}");
        let sc_vmcl = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/clone", vm_clone_body[..], body);
        assert_true(sc_vmcl == 200 && find(body[..], "\"disp-clone\"") >= 0, "POST /api/vms/clone creates CoW clone");

        let sc_iac_ex = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/iac/export-spec", "{\"write\":false}", body);
        assert_true(sc_iac_ex == 200 && find(body[..], "vm \\\"disp-arm64\\\"") >= 0, "POST /api/vms/iac/export-spec reverse-generates KCL");

        // Verify /api/vms/logs returns 200 empty:true for registered unbooted VM
        let sc_l200 = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/vms/logs?name=disp-arm64", "", body);
        assert_true(sc_l200 == 200 && find(body[..], "\"ok\":true") >= 0 && find(body[..], "\"empty\":true") >= 0, "GET /api/vms/logs unbooted VM -> 200 empty:true");
    }

    let sc_start = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/build/start",
        "{\"project\":\"kstudio\",\"version\":\"0.3.33\",\"gitRef\":\"main\",\"mode\":\"candidate\",\"targets\":\"darwin-arm64,darwin-x64,win32-arm64,win32-x64,linux-arm64,linux-x64\",\"concurrency\":2,\"dryRun\":true}", body);
    assert_true(sc_start == 200 && find(body[..], "\"ok\":true") >= 0 && find(body[..], "\"jobsPlanned\":9") >= 0, "POST /api/build/start plans 9 cross-compile DAG jobs for 6 targets");

    let submitted = build_orchestrator::submitted_run_id(body[..]);
    assert_true(submitted > orphan_id, "the submitted run has its own id");

    // Poll until background dry-run finishes
    var done = false;
    for _ in 60 {
        let sc_ov = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/build/overview", "", body);
        if sc_ov == 200 && find(body[..], "\"succeeded\":1") >= 0 {
            done = true;
            break;
        }
        sleep_ms(100);
    }
    assert_true(done, "6-arch cross-compile DAG dry-run completes with status=succeeded");

    // A recovered run must stop reconnecting, and a nested job cannot close an active stream.
    let stream = str("/api/build/stream?id=", submitted, "&after=0");
    let sc_sse = remote_client::http_call("127.0.0.1", 19358, "GET", stream[..], "", body);
    assert_true(sc_sse == 200 && find(body[..], "event: snapshot") >= 0 && find(body[..], "event: done") >= 0 &&
                find(body[..], "\"status\":\"succeeded\"") >= 0, "GET /api/build/stream serves SSE frames");
    let recovered = str("/api/build/stream?id=", orphan_id, "&after=0");
    let interrupted = remote_client::http_call("127.0.0.1", 19358, "GET", recovered[..], "", body);
    assert_true(interrupted == 200 && find(body[..], "\"status\":\"interrupted\"") >= 0 &&
                find(body[..], "event: done") >= 0, "orphaned run terminates the SSE stream");
    var db2, err2 = build_store::open_build_db_at(db_path[..]);
    assert_true(!kboot_ddd::is_err(err2), "open build fixture");
    let active_id = build_store::create_build_run(db2, orec);
    let child = build_store::BuildJobRecord { run_id: active_id, job_key: "early", status: "succeeded", .. };
    assert_true(active_id > submitted && build_store::create_build_job(db2, child) > 0, "insert completed child");
    kboot_orm::db_close(db2);
    let active_path = str("/api/build/stream?id=", active_id, "&after=0");
    let active = remote_client::http_call("127.0.0.1", 19358, "GET", active_path[..], "", body);
    assert_true(active == 200 && find(body[..], "\"status\":\"running\"") >= 0 &&
                find(body[..], "\"status\":\"succeeded\"") >= 0 && find(body[..], "event: done") < 0,
                "a finished child cannot terminate the running parent stream");

    // Verify CSRF rejection over raw TCP on /api/build/start
    let cfd = net::connect_tcp("127.0.0.1", 19358, 2000);
    assert_true(cfd > 0, "connect raw TCP for CSRF test");
    let evil = "POST /api/build/start HTTP/1.1\r\nHost: 127.0.0.1:19358\r\nOrigin: https://evil.example\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
    let _ = net::write_all(cfd, evil);
    var rbuf: u8[>..] = [];
    let _ = net::read(cfd, rbuf, 4096);
    net::close(cfd);
    assert_true(find(rbuf[..], "403") >= 0, "cross-origin POST /api/build/start blocked with 403");

    // Verify VM-as-Code REST APIs on live server (init + diff)
    let init_dir = str(tmp_dir[..], "/init-ws");
    let _ = make_dir(init_dir[..]);
    var init_req: u8[>..] = [];
    format(init_req, "{\"dir\":\"", init_dir[..], "\"}");
    let sc_iac_i = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/iac/init", init_req[..], body);
    assert_true(sc_iac_i == 200 && find(body[..], "\"hygieneClean\":true") >= 0, "POST /api/vms/iac/init bootstraps starter vms.kcl + vms.lock");
    let sc_iac_i2 = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/iac/init", init_req[..], body);
    assert_true(sc_iac_i2 == 409, "POST /api/vms/iac/init refuses overwrite without force=true");
    let sc_iac_d = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/vms/iac/diff", "", body);
    assert_true(sc_iac_d == 200 && find(body[..], "\"hygiene\":{\"clean\":true") >= 0, "GET /api/vms/iac/diff");

    // Verify /api/vms/logs returns 404 for unknown VM
    let sc_l404 = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/vms/logs?name=no-such-vm-xyz", "", body);
    assert_true(sc_l404 == 404 && find(body[..], "\"ok\":false") >= 0, "GET /api/vms/logs unknown VM -> 404");

    control_api::stop(srv);
    print("[PASS] persistent store + infra + live Build Console API");
}

fn test_vm_as_code() {
    // 1. Domain compliance & reset policies
    let lin = vm_spec_ctx::VmSpec { name: "lin-arm64", os: "linux", base_kind: "cloudimg", cache_volume: "cargo-xwin", .. };
    let win = vm_spec_ctx::VmSpec { name: "win-x64", os: "windows", base_kind: "local-licensed-iso", .. };
    assert_true(vm_spec_ctx::can_export_box(lin), "Linux cloudimg VM is box-exportable");
    assert_true(!vm_spec_ctx::can_export_box(win), "Windows local-licensed-iso VM is NEVER box-exportable");
    assert_true(vm_spec_ctx::can_reset_overlay(0, "stopped"), "stopped VM with 0 leases can reset Layer 2");
    assert_true(!vm_spec_ctx::can_reset_overlay(1, "stopped"), "leased VM refuses Layer 2 reset");
    assert_true(!vm_spec_ctx::can_reset_overlay(0, "busy"), "busy VM refuses Layer 2 reset");
    assert_true(!vm_spec_ctx::can_reset_overlay(0, "paused"), "paused VM refuses Layer 2 reset");
    assert_true(vm_spec_ctx::resolve_effective_backend(vm_spec_ctx::BACKEND_AUTO, false, true, true, false) == vm_spec_ctx::BACKEND_KVMM, "Linux auto resolves to KVMM");
    assert_true(vm_spec_ctx::resolve_effective_backend(vm_spec_ctx::BACKEND_AUTO, true, true, true, true) == vm_spec_ctx::BACKEND_SSH_REMOTE, "Windows auto resolves to ssh-remote when remote host configured");
    assert_true(vm_spec_ctx::resolve_effective_backend(vm_spec_ctx::BACKEND_AUTO, true, true, true, false) == vm_spec_ctx::BACKEND_KVMM, "Windows auto resolves to local Pure-K KVMM HVF when no remote host configured (zero QEMU)");
    assert_true(vm_spec_ctx::resolve_effective_backend(vm_spec_ctx::BACKEND_KVMM, true, true, true, false) == vm_spec_ctx::BACKEND_KVMM, "Explicit kvmm preserved for Windows");
    assert_true(vm_spec_ctx::resolve_effective_backend(vm_spec_ctx::BACKEND_KNIX, false, true, true, false) == vm_spec_ctx::BACKEND_KNIX, "Linux explicit knix resolves to knix");

    // 2. Domain Git hygiene validation
    var h_ok = vm_spec_ctx::HygieneReport { .. };
    vm_spec_ctx::validate_git_hygiene("vm \"a\" { os = \"linux\"\n password = \"${__EPHEMERAL__}\" }\n", h_ok);
    assert_true(h_ok.clean && h_ok.violation_count == 0, "clean KCL passes Git hygiene");
    var h_bad = vm_spec_ctx::HygieneReport { .. };
    vm_spec_ctx::validate_git_hygiene("disk = \"/Volumes/NVMe/a.qcow2\"\nkey = \"BEGIN OPENSSH PRIVATE KEY\"\npassword = \"secret123\"\n", h_bad);
    assert_true(!h_bad.clean && h_bad.violation_count >= 3, "host path + private key + raw password caught by Git hygiene");

    // 3. Domain 3-layer CoW diff minimality
    let sp = vm_spec_ctx::VmSpec { name: "b", os_layer_hash: "aaaa", tools_layer_hash: "bbbb", spec_hash: "bbbb", .. };
    let lk = vm_spec_ctx::VmLockEntry { name: "b", os_layer_hash: "aaaa", tools_layer_hash: "bbbb", spec_hash: "bbbb", .. };
    let d_miss = vm_spec_ctx::compute_diff(sp, lk, true, false, "", "");
    assert_true(d_miss.action == vm_spec_ctx::DIFF_MISSING_VM && d_miss.needs_layer0 && d_miss.needs_layer1, "missing VM -> full bake");
    let d_l1 = vm_spec_ctx::compute_diff(sp, lk, true, true, "aaaa", "old1");
    assert_true(d_l1.action == vm_spec_ctx::DIFF_BUILD_LAYER1 && !d_l1.needs_layer0 && d_l1.needs_layer1, "L1-only drift preserves L0");
    let d_l0 = vm_spec_ctx::compute_diff(sp, lk, true, true, "old0", "old1");
    assert_true(d_l0.action == vm_spec_ctx::DIFF_BUILD_FULL && d_l0.needs_layer0 && d_l0.needs_layer1, "L0 drift -> full bake");
    let d_stale = vm_spec_ctx::compute_diff(sp, lk, false, true, "aaaa", "bbbb");
    assert_true(d_stale.action == vm_spec_ctx::DIFF_LOCK_STALE && !d_stale.needs_layer0 && !d_stale.needs_layer1, "missing lock -> lock_stale");
    let d_sync = vm_spec_ctx::compute_diff(sp, lk, true, true, "aaaa", "bbbb");
    assert_true(d_sync.action == vm_spec_ctx::DIFF_IN_SYNC && !d_sync.lock_drifted, "all match -> in_sync");

    // 4. Real 3-layer qcow2 CoW chain, detached cache, seed.iso, <100ms reset + 409 guard, Linux .kbox export/import + Win 403
    var tmp: u8[>..] = [];
    assert_true(create_temp_dir("kact-iac-unit-", tmp), "create private VM directory");
    defer assert_true(remove_dir_all(tmp[..]), "remove private VM files");
    let vm_root = str(tmp[..], "/vm-store");
    let _ = make_dir(str(tmp[..], "/.kact")[..]);
    let _ = make_dir(str(tmp[..], "/.kact/provision")[..]);
    let _ = write_file(str(tmp[..], "/.kact/provision/base.sh")[..], "#!/bin/sh\necho base-v1\n");
    let _ = write_file(str(tmp[..], "/.kact/provision/tools.sh")[..], "#!/bin/sh\necho tools-v1\n");
    let kcl_txt = "vm \"lin-dev\" {\n  os = \"linux\"\n  arch = \"arm64\"\n  accel = \"hvf\"\n  disk_gb = 1\n  mode = \"persistent\"\n  base_image { kind = \"cloudimg\"\n    sha256 = \"1111111111111111111111111111111111111111111111111111111111111111\" }\n  mount \"cargo-cache\" { target = \"/mnt/cache\"\n    size_gb = 1 }\n  provision \"base\" { layer = \"os\"\n    script = \".kact/provision/base.sh\" }\n  provision \"tools\" { layer = \"tools\"\n    script = \".kact/provision/tools.sh\" }\n}\nvm \"win-pkg\" {\n  os = \"windows\"\n  arch = \"x64\"\n  accel = \"tcg\"\n  disk_gb = 1\n  tpm = true\n  mode = \"ephemeral\"\n  base_image { kind = \"local-licensed-iso\"\n    sha256 = \"2222222222222222222222222222222222222222222222222222222222222222\" }\n}\n";
    assert_true(write_file(str(tmp[..], "/.kact/vms.kcl")[..], kcl_txt), "write test .kact/vms.kcl");

    var db, err = build_store::open_build_db_at(str(tmp[..], "/build.db")[..]);
    assert_true(!kboot_ddd::is_err(err), "open iac test db");
    defer kboot_orm::db_close(db);

    var out: u8[>..] = [];
    assert_true(vm_iac::vm_lock_json(tmp[..], out) == 200 && find(out[..], "\"locked\":2") >= 0, "vm_lock_json locks 2 VMs");

    var kvmm_iac: u8[>..] = [];
    if vm_disk::find_kvmm_bin(kvmm_iac) {
        assert_true(vm_iac::vm_up_json(tmp[..], db, "", vm_root[..], true, out) == 200 && find(out[..], "\"converged\":2") >= 0, "vm_up_json converges 3-layer CoW chain");
        assert_true(vm_iac::vm_diff_json(tmp[..], db, out) == 200 && find(out[..], "\"inSync\":2") >= 0, "vm_diff_json reports 2/2 inSync after up");

        // Edit ONLY Layer 1 script -> diff MUST report rebuild_layer1 (needsLayer0:false, needsLayer1:true)!
        let _ = write_file(str(tmp[..], "/.kact/provision/tools.sh")[..], "#!/bin/sh\necho tools-v2\n");
        assert_true(vm_iac::vm_diff_json(tmp[..], db, out) == 200 && find(out[..], "\"action\":\"rebuild_layer1\"") >= 0 && find(out[..], "\"needsLayer0\":false") >= 0, "editing L1 script triggers fast rebuild_layer1 without L0 rebuild");
        assert_true(vm_iac::vm_provision_json(tmp[..], db, "lin-dev", vm_root[..], out) == 200 && find(out[..], "\"layer0Preserved\":true") >= 0 && find(out[..], "\"cachePreserved\":true") >= 0, "vm_provision_json re-bakes L1 preserving L0 + cache");

        // Reset Layer 2 overlay succeeds when stopped (and preserves cache), refused with 409 when live & leased!
        assert_true(vm_iac::vm_reset_json(tmp[..], db, "lin-dev", vm_root[..], out) == 200 && find(out[..], "\"cachePreserved\":true") >= 0, "vm_reset_json resets Layer 2 overlay cleanly");
        var rec_l = build_store::QemuVmRecord { .. };
        assert_true(build_store::find_vm(db, "lin-dev", rec_l), "find lin-dev for lease test");
        rec_l.pid = getpid();
        rec_l.active_leases = 1;
        rec_l.state = "busy";
        let _ = build_store::upsert_vm(db, rec_l);
        assert_true(vm_iac::vm_reset_json(tmp[..], db, "lin-dev", vm_root[..], out) == 409, "vm_reset_json refuses 409 while live & leased");
        rec_l.pid = 0;
        rec_l.active_leases = 0;
        rec_l.state = "stopped";
        let _ = build_store::upsert_vm(db, rec_l);

        // Box export compliance: Windows local-licensed-iso MUST return 403; Linux MUST succeed + roundtrip import!
        let box_path = str(tmp[..], "/lin-dev.kbox.tar.zst");
        assert_true(vm_iac::vm_box_export_json(tmp[..], db, "win-pkg", vm_root[..], box_path[..], out) == 403, "Windows box export blocked with HTTP 403");
        assert_true(vm_iac::vm_box_export_json(tmp[..], db, "lin-dev", vm_root[..], box_path[..], out) == 200 && file_exists(box_path[..]), "Linux .kbox.tar.zst exported");
        let imp_root = str(tmp[..], "/vm-store-imported");
        assert_true(vm_iac::vm_box_import_json(box_path[..], imp_root[..], db, out) == 200 && find(out[..], "\"sha256\":\"") >= 0, "Linux .kbox.tar.zst imported with SHA-256 verification");
    }

    print("[PASS] vm_as_code (Git hygiene, 3-layer CoW diff/bake/reset, lease 409, Linux .kbox + Windows 403)");
}

fn test_v06_optimizations() {
    // 1. P0 #2: Pressure-aware macOS memory telemetry & detailed budget rejection JSON
    var ht = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host("/tmp", ht);
    assert_true(ht.total_ram_mb >= 4096 && ht.available_ram_mb >= 0 && ht.vm_pressure_level >= 1,
                "host_metrics samples pressure-aware available & reclaimable RAM");
    let pol = resource_budget_ctx::HostBudgetPolicy { .. };
    var tjson: u8[>..] = [];
    host_metrics::format_telemetry_json(ht, pol, tjson);
    assert_true(find(tjson[..], "\"reclaimableRamMb\":") >= 0 && find(tjson[..], "\"vmPressureLevel\":") >= 0,
                "telemetry JSON includes reclaimableRamMb and vmPressureLevel");
    var rej: u8[>..] = [];
    let rej_v = resource_budget_ctx::AdmissionVerdict { admitted: false, reason_code: "host_ram_limit", projected_ram_mb: 29000, .. };
    host_metrics::format_budget_rejection_json(pol, ht, 0, 4096, rej_v, rej);
    assert_true(find(rej[..], "\"usedRamMb\":") >= 0 && find(rej[..], "\"reclaimableRamMb\":") >= 0 &&
                find(rej[..], "\"reserveRamMb\":7168") >= 0 && find(rej[..], "\"requestedRamMb\":4096") >= 0 &&
                find(rej[..], "--ram ") >= 0,
                "budget rejection JSON exposes full breakdown and --ram hint");

    // 2. P1 #4: zstd never false-drifts & rust-cross / tauri-cross profiles probe guardrails
    var def_probes: env_manager::ToolProbe[>..] = [];
    env_manager::probe_host_toolchains(def_probes);
    for i in def_probes.len {
        if def_probes[i].name[..] == "zstd" && def_probes[i].status[..] != "missing" {
            assert_true(def_probes[i].status[..] == "ok", "zstd v1.5+/v1.6+ never false-reports drift");
        }
    }
    var rc_probes: env_manager::ToolProbe[>..] = [];
    var rc_warns: u8[..255][>..] = [];
    env_manager::probe_toolchains_for_profile("tauri-cross", rc_probes, rc_warns);
    var rc_json: u8[>..] = [];
    env_manager::format_env_probes_with_warnings_json("tauri-cross", rc_probes[..], rc_warns[..], rc_json);
    assert_true(find(rc_json[..], "\"profile\":\"tauri-cross\"") >= 0 &&
                find(rc_json[..], "rustc (PATH priority)") >= 0 &&
                find(rc_json[..], "cargo-xwin") >= 0 &&
                find(rc_json[..], "makensis (NSIS)") >= 0 &&
                find(rc_json[..], "xwin CRT cache") >= 0 &&
                find(rc_json[..], "\"warnings\":[") >= 0,
                "tauri-cross profile probes rustup conflict, cargo-xwin, makensis, xwin cache");

    // 3. P0 #1 + P1 #3: Decoupled runtime config fingerprint, real file:// cloudimg download/verify/convert,
    //    auto SSH keypair + seed.iso injection, vm logs, vm gc, and vm rm (--purge & lease guard)
    var tmp: u8[>..] = [];
    assert_true(create_temp_dir("kact-opt6-", tmp), "create private VM directory");
    defer assert_true(remove_dir_all(tmp[..]), "remove private VM files");
    let vm_root = str(tmp[..], "/vm-store");
    let _ = make_dir(str(tmp[..], "/.kact")[..]);
    let _ = make_dir(str(tmp[..], "/.kact/provision")[..]);
    let _ = write_file(str(tmp[..], "/.kact/provision/tools.sh")[..], "#!/bin/sh\necho ok\n");

    var db, derr = build_store::open_build_db_at(str(tmp[..], "/build.db")[..]);
    assert_true(!kboot_ddd::is_err(derr), "open opt6 db");
    defer kboot_orm::db_close(db);

    var kvmm_p: u8[>..] = [];
    if vm_disk::find_kvmm_bin(kvmm_p) {
        // Create a real tiny Pure-K raw disk image to serve over file:// URL and compute its real SHA-256 (ZERO qemu-img)
        let src_img = str(tmp[..], "/ubuntu-test-cloudimg.img");
        var derr_s: u8[>..] = [];
        assert_true(vm_disk::create_raw(src_img[..], 1, derr_s), "create local cloudimg fixture via Pure-K kvmm img");
        var img_sha: u8[>..] = [];
        assert_true(vm_iac::sha256_file_stream(src_img[..], img_sha) && img_sha.len == 64, "hash local cloudimg fixture");

        var kcl1: u8[>..] = [];
        format(kcl1,
            "vm \"dev-lin\" {\n  os = \"linux\"\n  arch = \"arm64\"\n  accel = \"hvf\"\n",
            "  vcpus = 4\n  ram_mb = 4096\n  disk_gb = 1\n  idle_timeout_sec = 600\n",
            "  apt_mirror = \"https://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports\"\n",
            "  base_image {\n    kind = \"cloudimg\"\n    url = \"file://", src_img[..], "\"\n",
            "    sha256 = \"", img_sha[..], "\"\n  }\n",
            "  provision \"tools\" { layer = \"tools\"\n    script = \".kact/provision/tools.sh\" }\n}\n");
        assert_true(write_file(str(tmp[..], "/.kact/vms.kcl")[..], kcl1[..]), "write kcl1");

        // Non-dry-run vm up downloads from file://, verifies SHA-256, converts+resizes Layer 0, generates SSH keypair & seed.iso!
        var out: u8[>..] = [];
        assert_true(vm_iac::vm_up_json(tmp[..], db, "dev-lin", vm_root[..], false, out) == 200 &&
                    find(out[..], "\"sshKey\":\"") >= 0 && find(out[..], "\"sshUser\":\"kact\"") >= 0,
                    "non-dry-run vm_up downloads+verifies+converts cloudimg and generates SSH keypair");
        let ud_path = str(vm_root[..], "/vms/dev-lin/.seed-stage/user-data");
        var ud_raw: u8[>..] = [];
        assert_true(read_file(ud_path[..], ud_raw) && find(ud_raw[..], "ssh-ed25519 ") >= 0 &&
                    find(ud_raw[..], "mirrors.tuna.tsinghua.edu.cn") >= 0 && find(ud_raw[..], "name: kact") >= 0,
                    "seed.iso user-data injects auto-generated SSH pubkey, kact sudo user, and APT mirror");
        var rec1 = build_store::QemuVmRecord { .. };
        assert_true(build_store::find_vm(db, "dev-lin", rec1) && rec1.ssh_key.len > 0 && file_exists(rec1.ssh_key[..]),
                    "DB record stores auto-generated ssh_key");
        let old_tools_hash = rec1.tools_layer_hash;
        let old_os_hash = rec1.os_layer_hash;

        // P1 #3: Changing ram_mb (4096->2048), vcpus (4->2), idle_timeout_sec (600->120) MUST NOT change template hashes!
        var kcl2: u8[>..] = [];
        format(kcl2,
            "vm \"dev-lin\" {\n  os = \"linux\"\n  arch = \"arm64\"\n  accel = \"hvf\"\n",
            "  vcpus = 2\n  ram_mb = 2048\n  disk_gb = 1\n  idle_timeout_sec = 120\n",
            "  apt_mirror = \"https://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports\"\n",
            "  base_image {\n    kind = \"cloudimg\"\n    url = \"file://", src_img[..], "\"\n",
            "    sha256 = \"", img_sha[..], "\"\n  }\n",
            "  provision \"tools\" { layer = \"tools\"\n    script = \".kact/provision/tools.sh\" }\n}\n");
        assert_true(write_file(str(tmp[..], "/.kact/vms.kcl")[..], kcl2[..]), "write kcl2 with modified ram_mb/vcpus");
        assert_true(vm_iac::vm_diff_json(tmp[..], db, out) == 200 && find(out[..], "\"action\":\"in_sync\"") >= 0,
                    "changing ram_mb/vcpus/idle_timeout keeps template hashes identical (in_sync, no orphan template)");
        assert_true(vm_iac::vm_up_json(tmp[..], db, "dev-lin", vm_root[..], true, out) == 200, "re-run vm_up updates runtime fields");
        var rec2 = build_store::QemuVmRecord { .. };
        assert_true(build_store::find_vm(db, "dev-lin", rec2) && rec2.ram_mb == 2048 && rec2.vcpus == 2 &&
                    rec2.tools_layer_hash[..] == old_tools_hash[..] && rec2.os_layer_hash[..] == old_os_hash[..],
                    "DB updates ram_mb/vcpus without changing os_layer_hash or tools_layer_hash");

        // P1 #3: vm gc reclaims orphan template while preserving active Layer 0 & Layer 1
        let orphan_tpl = str(vm_root[..], "/templates/tpl-dev-lin-deadbeef.raw");
        assert_true(write_file(orphan_tpl[..], "orphan-raw-bytes"), "plant orphan template");
        assert_true(vm_iac::vm_gc_json(tmp[..], db, vm_root[..], true, out) == 200 &&
                    find(out[..], "\"removedCount\":1") >= 0 && file_exists(orphan_tpl[..]),
                    "vm gc --dry-run reports 1 orphan without deleting");
        assert_true(vm_iac::vm_gc_json(tmp[..], db, vm_root[..], false, out) == 200 &&
                    find(out[..], "\"removedCount\":1") >= 0 && !file_exists(orphan_tpl[..]) &&
                    file_exists(rec2.template_path[..]),
                    "vm gc deletes orphan template while preserving active Layer 0/1 backing chain");

        // P1 #3: vm logs prints trailing console.log lines
        let _ = write_file(str(rec2.vm_dir[..], "/console.log")[..], "line1\nline2\nline3\nBOOT_OK\n");
        out.clear();
        assert_true(vm_runtime::vm_logs_text(db, "dev-lin", 2, out) == 200 && find(out[..], "BOOT_OK") >= 0 && find(out[..], "line1") < 0,
                    "vm_logs_text returns requested tail lines");

        // P1 #3: vm rm refuses while leased, succeeds with --purge when stopped
        rec2.active_leases = 1; rec2.pid = getpid(); rec2.state = "busy";
        let _ = build_store::upsert_vm(db, rec2);
        out.clear();
        assert_true(vm_runtime::rm_vm_json(db, "dev-lin", true, false, out) == 409, "vm rm refuses 409 while leased");
        rec2.active_leases = 0; rec2.pid = 0; rec2.state = "stopped";
        let _ = build_store::upsert_vm(db, rec2);
        out.clear();
        assert_true(vm_runtime::rm_vm_json(db, "dev-lin", true, false, out) == 200 &&
                    find(out[..], "\"purgedDir\":true") >= 0 && !build_store::find_vm(db, "dev-lin", rec2),
                    "vm rm --purge removes DB record and VM directory");
    }

    // 4. P2 #5: init-windows compliance gate & verify-win-pe Tier-1 pre-check
    var out2: u8[>..] = [];
    assert_true(vm_iac::vm_init_windows_json(tmp[..], db, "win11-test", "", vm_root[..], true, out2) == 400 &&
                find(out2[..], "compliance gate") >= 0,
                "init-windows enforces --iso local-licensed-iso compliance gate");
    assert_true(vm_iac::vm_init_windows_json(tmp[..], db, "win11-test", "/nonexistent/Win11.iso", vm_root[..], true, out2) == 200 &&
                find(out2[..], "\"compliance\":\"local-licensed-iso\"") >= 0 && find(out2[..], "\"prereqs\":{") >= 0,
                "init-windows --dry-run reports prereqs and compliance metadata");
    // Relative --iso path canonicalizes via realpath so install.iso symlink is never broken
    assert_true(vm_iac::vm_init_windows_json(tmp[..], db, "win11-rel", "kact.k", vm_root[..], true, out2) == 200 &&
                find(out2[..], "\"isoFound\":true") >= 0 && find(out2[..], "\"isoPath\":\"/") >= 0,
                "init-windows canonicalizes existing relative --iso path to absolute path");
    let fake_pe = str(tmp[..], "/sample-setup.exe");
    assert_true(write_file(fake_pe[..], "MZ_SYNTHETIC_PE_PAYLOAD"), "write synthetic PE fixture");
    assert_true(vm_iac::vm_verify_win_pe_json(db, fake_pe[..], "", "", out2) == 200 &&
                find(out2[..], "\"tier\":\"tier1-cross-precheck\"") >= 0 &&
                find(out2[..], "\"zeroVcruntime140\":true") >= 0,
                "verify-win-pe produces Tier-1 cross-precheck report");

    // Regression: 3-char non-PE files inside an extracted archive must NOT match `.exe`/`.dll` (nm.len - 4 == -1)
    var zip_p: u8[>..] = [];
    if env_manager::find_bin("zip", zip_p) {
        let zsrc = str(tmp[..], "/zsrc");
        let _ = make_dir(zsrc[..]);
        let _ = write_file(str(zsrc[..], "/foo")[..], "not-a-pe");
        let _ = write_file(str(zsrc[..], "/app.exe")[..], "MZ_SYNTHETIC_APP");
        let zfile = str(tmp[..], "/bundle.zip");
        var zargs: u8[>..] = [];
        k3s_admin::push_arg(zargs, "-q"); k3s_admin::push_arg(zargs, "-j");
        k3s_admin::push_arg(zargs, zfile[..]);
        k3s_admin::push_arg(zargs, str(zsrc[..], "/foo")[..]);
        k3s_admin::push_arg(zargs, str(zsrc[..], "/app.exe")[..]);
        var zso: u8[>..] = []; var zse: u8[>..] = [];
        if k3s_admin::run_bin(zip_p[..], zargs[..], "", zso, zse, 5000) == 0 && file_exists(zfile[..]) {
            assert_true(vm_iac::vm_verify_win_pe_json(db, zfile[..], "", "", out2) == 200 &&
                        find(out2[..], "app.exe") >= 0 && find(out2[..], "/foo\"") < 0,
                        "verify-win-pe ignores 3-char non-PE filenames in extracted archives");
        }
    }

    // 5. Cloud-init SSH user parsing & GHA alias mapping (zero QEMU)
    let mac_dir = str(tmp[..], "/mac_vm");
    let _ = make_dir(mac_dir[..]);
    let vm_custom = build_store::QemuVmRecord { name: "custom-lin", vm_dir: kboot_ddd::clip(mac_dir[..], 255), .. };
    assert_true(write_file(str(mac_dir[..], "/user-data")[..], "#cloud-config\nusers:\n  - name: roylin\n"), "write user-data");
    var user_buf: u8[>..] = [];
    vm_runtime::default_vm_ssh_user(vm_custom, "", user_buf);
    assert_true(user_buf[..] == "roylin", "default_vm_ssh_user parses cloud-init user-data");
    assert_true(build_config::map_job_key_to_gha_alias("package-linux-arm64") == "linux-arm64-verify", "package-linux-arm64 GHA alias");

    print("[PASS] v0.6 optimizations (cloudimg+SSH+seed, macOS RAM guard, hash decouple, rm/gc/logs, rust-cross probe, init-windows & verify-win-pe)");
}

// The triggers exercise actual sqlite3_step errors and silent RAISE(IGNORE) writes.
fn fixture_sql(db: const kboot_orm::Db&, sql: const u8[:]) {
    assert_true(!kboot_ddd::is_err(kboot_orm::db_exec(db, sql)), sql);
}

fn test_durable_admission() {
    var dir: u8[>..] = [];
    assert_true(create_temp_dir("kact-tx-", dir), "create admission test directory");
    defer assert_true(remove_dir_all(dir[..]), "remove admission test files");
    let path = str(dir[..], "/build.db");
    assert_true(setenv("KACT_BUILD_DB", path[..]), "isolate admission test store");
    var db, err = build_store::open_build_db_at(path[..]);
    assert_true(!kboot_ddd::is_err(err), "open WAL database");
    defer kboot_orm::db_close(db);
    var out: u8[>..] = [];
    var runs: build_store::BuildRunRecord[>..] = [];
    var jobs: build_store::BuildJobRecord[>..] = [];
    fixture_sql(db, "CREATE TRIGGER reject_job BEFORE INSERT ON build_jobs WHEN NEW.stage=1 BEGIN SELECT RAISE(ABORT,'reject stage 1'); END;");
    let rc = build_orchestrator::start_cross_build_json("test", "1", "main", "candidate", "linux-x64", 1, true, false, false, true, dir[..], out);
    assert_true(rc == 500, "failed second insert rejects the whole build");
    build_store::list_build_runs(db, 8, runs);
    build_store::list_build_jobs(db, 1, jobs);
    assert_true(runs.len == 0 && jobs.len == 0, "no partial run or jobs after rollback");
    fixture_sql(db, "DROP TRIGGER reject_job; CREATE TRIGGER ignore_job BEFORE INSERT ON build_jobs WHEN NEW.stage=1 BEGIN SELECT RAISE(IGNORE); END;");
    out.clear();
    assert_true(build_orchestrator::start_cross_build_json("test", "1", "main", "candidate", "linux-x64", 1, true, false, false, true, dir[..], out) == 500,
                "ignored write cannot reuse last_insert_rowid");
    fixture_sql(db, "DROP TRIGGER ignore_job;");
    build_store::list_build_runs(db, 8, runs);
    assert_true(runs.len == 0, "ignored write rolled back");
    out.clear();
    assert_true(build_orchestrator::start_cross_build_json("test", "1", "main", "candidate", "not-a-target", 1, true, false, false, true, dir[..], out) == 400,
                "a build without any recognized target is invalid");
    assert_true(!build_store::request_build_cancel(db, 999), "cannot cancel a missing run");

    let run = build_store::BuildRunRecord { project: "test", status: "running", .. };
    let id = build_store::create_build_run(db, run);
    let job = build_store::BuildJobRecord { run_id: id, job_key: "build", status: "running", .. };
    assert_true(id > 0 && build_store::create_build_job(db, job) > 0, "seed run and running job");
    out.clear();
    assert_true(build_orchestrator::retry_failed_run_json(id, dir[..], true, out) == 409, "retry cannot claim an active run");
    fixture_sql(db, "CREATE TRIGGER reject_recovery BEFORE UPDATE OF status ON build_runs BEGIN SELECT RAISE(ABORT,'stop recovery'); END;");
    assert_true(build_store::recover_interrupted_runs(db) < 0, "recovery cannot silently succeed after a failed update");
    build_store::list_build_jobs(db, id, jobs);
    assert_true(jobs.len == 1 && jobs[0].status[..] == "running", "failed recovery rolled back children");
    fixture_sql(db, "DROP TRIGGER reject_recovery;");
    assert_true(build_store::recover_interrupted_runs(db) == 1 && build_store::recover_interrupted_runs(db) == 0, "recovery is idempotent");
    fixture_sql(db, "CREATE TRIGGER reject_retry BEFORE UPDATE OF status ON build_jobs BEGIN SELECT RAISE(ABORT,'stop reset'); END;");
    out.clear();
    assert_true(build_orchestrator::retry_failed_run_json(id, dir[..], true, out) == 500, "retry fails on storage failure");
    var stored = build_store::BuildRunRecord { .. };
    assert_true(build_store::find_build_run(db, id, stored) && stored.status[..] == "interrupted", "failed retry releases its claim");
    build_store::list_build_jobs(db, id, jobs);
    assert_true(jobs.len == 1 && jobs[0].status[..] == "interrupted", "failed retry preserves child checkpoints");
    fixture_sql(db, "DROP TRIGGER reject_retry;");
    var reset_count: i64 = 0;
    assert_true(build_store::retry_build_run(db, id, reset_count) == 200 && reset_count == 1, "first retry owns the run");
    assert_true(build_store::retry_build_run(db, id, reset_count) == 409, "duplicate retry is rejected");
    assert_true(build_store::recover_interrupted_runs(db) == 0, "an active process survives concurrent console startup");
    assert_true(build_store::finish_build_run(db, id, "succeeded", 0), "complete worker");
    assert_true(build_store::find_build_run(db, id, stored) && stored.status[..] == "failed" && stored.exit_code != 0,
                "partial checkpoints cannot be published as success");
    assert_true(!build_store::finish_build_run(db, id, "succeeded", 0) && !build_store::request_build_cancel(db, id),
                "stale completion or cancellation cannot overwrite terminal state");
    assert_true(build_store::retry_build_run(db, id, reset_count) == 200 && build_store::request_build_cancel(db, id),
                "retry after failure accepts a cancellation");
    assert_true(!build_store::update_build_job(db, jobs[0].id, "running", 0, 1), "claim after cancellation denied");
    assert_true(build_store::finish_build_run(db, id, "succeeded", 0) && build_store::find_build_run(db, id, stored) &&
                stored.status[..] == "cancelled" && stored.exit_code == 130, "a late cancellation wins a completion race");
    var script: u8[>..] = [];
    assert_true(!build_orchestrator::resolve_job_script(dir[..], "absent.yml", "build-darwin-arm64", script),
                "missing steps are never substituted with a successful command");
    assert_true(!build_orchestrator::resolve_job_script(dir[..], "absent.yml", "../escape", script),
                "reject invalid job keys");
    print("[PASS] atomic plan, retry, cancellation and recovery under SQLite faults");
}

fn test_mobile_target_orchestration() {
    var bcfg = build_config::LocalBuildConfig { .. };
    let tmp = str("/tmp/kact_mob_orch_", kboot_ddd::now_ms());
    let _ = make_dir(tmp[..]);
    let db_p = str(tmp[..], "/build.db");
    var db, oerr = build_store::open_build_db_at(db_p[..]);
    assert_true(!kboot_ddd::is_err(oerr), "open temp mobile orch build.db");
    defer kboot_orm::db_close(db);

    let rrec = build_store::BuildRunRecord {
        project: "kchat", version: "0.2.16", git_ref: "HEAD", mode: "candidate",
        targets_csv: "android-arm64,ios-arm64", status: "queued", ..
    };
    let rid = build_store::create_build_run(db, rrec);
    assert_true(rid > 0, "create mobile build run");
    let created = build_orchestrator::plan_cross_platform_jobs(db, rid, "android-arm64,ios-arm64", bcfg);
    assert_true(created == 2, "plans build-android-arm64 and build-ios-arm64");

    var jobs: build_store::BuildJobRecord[>..] = [];
    build_store::list_build_jobs(db, rid, jobs);
    assert_true(jobs.len == 2 && jobs[0].job_key[..] == "build-android-arm64" && jobs[1].job_key[..] == "build-ios-arm64",
                "mobile job keys match expected android-arm64 and ios-arm64");

    // Verify automatic kmobile delegation when kmobile.kcl exists
    assert_true(write_file(str(tmp[..], "/kmobile.kcl")[..], "app { name = \"kchat\" }\n"), "write kmobile.kcl");
    var script: u8[>..] = [];
    assert_true(build_orchestrator::resolve_job_script(tmp[..], "absent.yml", "build-android-arm64", script) &&
                find(script[..], "kmobile") >= 0 && find(script[..], "android-apk") >= 0,
                "delegates build-android-arm64 to kmobile when kmobile.kcl is present");
    assert_true(build_orchestrator::resolve_job_script(tmp[..], "absent.yml", "build-ios-arm64", script) &&
                find(script[..], "ios-device") >= 0,
                "delegates build-ios-arm64 to kmobile when kmobile.kcl is present");

    // Verify release_policy_ctx mobile signing gate
    assert_true(release_policy_ctx::is_mobile_target("android-arm64") && release_policy_ctx::is_mobile_target("ios-arm64"),
                "recognizes mobile target IDs");
    assert_true(!release_policy_ctx::is_mobile_signing_satisfied(true, true, false),
                "blocks unsigned mobile artifact when require_mobile_signed=true");
    assert_true(release_policy_ctx::is_mobile_signing_satisfied(true, true, true),
                "allows signed mobile artifact");
    print("[PASS] mobile target orchestration (android-arm64, ios-arm64, kmobile delegation & release gate)");
}

fn main() {
    test_durable_admission();
    test_runner_match_domain();
    test_resource_budget_domain();
    test_vm_fsm_domain();
    test_release_policy_domain();
    test_mobile_target_orchestration();
    test_vm_as_code();
    test_v06_optimizations();
    test_store_infra_and_live_api();
    print("=== ALL LOCAL CROSS-PLATFORM BUILD TESTS PASSED ===");
}
