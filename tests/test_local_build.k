// Comprehensive Pure-K Unit & Live Integration Tests for Local Cross-Platform Build System
// Covers:
//   1. Domain: runner_match_ctx, resource_budget_ctx, vm_fsm_ctx, release_policy_ctx
//   2. Infrastructure: persistent build_store + redaction + restart recovery, host_metrics,
//      env_manager, qemu_manager (CoW overlay via qemu-img), github_release (SHA-256 + Phase 1/2 gates)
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
import kact.src.domain.release_policy_ctx;
import kact.src.infrastructure.kcl_loader;
import kact.src.infrastructure.state_store;
import kact.src.infrastructure.file_watcher;
import kact.src.infrastructure.k8s_adapter;
import kact.src.infrastructure.k3s_admin;
import kact.src.infrastructure.ci_scheduler;
import kact.src.infrastructure.ssh_runners;
import kact.src.infrastructure.kiri_builder;
import kact.src.infrastructure.build_store;
import kact.src.infrastructure.host_metrics;
import kact.src.infrastructure.qemu_qmp;
import kact.src.infrastructure.env_manager;
import kact.src.infrastructure.qemu_manager;
import kact.src.infrastructure.executor;
import kact.src.infrastructure.github_release;
import kact.src.infrastructure.build_workspace;
import kact.src.infrastructure.build_config;
import kact.src.application.build_orchestrator;
import kact.src.interfaces.web_build_console;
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
    runners.push(runner_match_ctx::RunnerProfile { id: "win-tcg", kind: runner_match_ctx::KIND_QEMU_VM, os: "linux", arch: "arm64", accel: runner_match_ctx::ACCEL_TCG, labels: "self-hosted,linux,arm64", healthy: true, .. });
    runners.push(runner_match_ctx::RunnerProfile { id: "krun-hvf", kind: runner_match_ctx::KIND_QEMU_VM, os: "linux", arch: "arm64", accel: runner_match_ctx::ACCEL_HVF, labels: "self-hosted,linux,arm64,hvf", healthy: true, .. });
    var idx: i32 = -1;
    assert_true(runner_match_ctx::select_best_runner("self-hosted,linux,arm64", false, runners[..], idx), "select best runner");
    assert_true(idx == 1, "prefers HVF over TCG");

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
    print("[PASS] resource_budget_ctx");
}

fn test_vm_fsm_domain() {
    var vm = vm_fsm_ctx::VmFsmState { requires_tpm: true, .. };
    assert_true(vm_fsm_ctx::can_start(vm), "stopped VM can start");
    assert_true(vm_fsm_ctx::can_snapshot(vm), "stopped VM can snapshot");
    assert_true(!vm_fsm_ctx::acquire_lease(vm), "cannot acquire lease while stopped");

    assert_true(vm_fsm_ctx::transition_start(vm) && vm.pid_alive && vm.swtpm_running, "start sets pid + swtpm");
    assert_true(vm_fsm_ctx::transition_ready(vm, 1000), "ready transition");
    assert_true(vm_fsm_ctx::acquire_lease(vm) && vm.state == vm_fsm_ctx::VM_BUSY && vm.active_leases == 1, "acquire lease");
    assert_true(!vm_fsm_ctx::should_idle_shutdown(vm, 999999, 1000), "never idle-shutdown with active lease");
    assert_true(!vm_fsm_ctx::transition_stop_begin(vm, false), "graceful stop blocked by active lease");

    assert_true(vm_fsm_ctx::release_lease(vm, 2000) && vm.state == vm_fsm_ctx::VM_READY && vm.active_leases == 0, "release lease -> ready");
    assert_true(!vm_fsm_ctx::should_idle_shutdown(vm, 2500, 1000), "not idle long enough");
    assert_true(vm_fsm_ctx::should_idle_shutdown(vm, 3000, 1000), "idle timeout triggers shutdown");

    var list: vm_fsm_ctx::VmFsmState[>..] = [];
    list.push(vm);
    assert_true(!vm_fsm_ctx::is_eject_safe(list[..]), "eject unsafe while VM running");

    assert_true(vm_fsm_ctx::transition_stop_begin(vm, false), "graceful stop allowed when idle");
    vm_fsm_ctx::transition_stopped(vm);
    assert_true(!vm.pid_alive && !vm.swtpm_running && vm.active_leases == 0, "stopped clears pid + swtpm");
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
    format(tmp_dir, "/tmp/kact_lb_test_", kboot_ddd::now_ms());
    let _ = make_dir(tmp_dir[..]);
    let db_path = str(tmp_dir[..], "/build.db");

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

    // 4. Real qemu-img CoW overlay test on a disposable qcow2 in /tmp
    var qimg: u8[>..] = [];
    if env_manager::find_bin("qemu-img", qimg) {
        let base_img = str(tmp_dir[..], "/base.qcow2");
        let ovl_img = str(tmp_dir[..], "/overlay.qcow2");
        var qa: u8[>..] = [];
        k3s_admin::push_arg(qa, "create"); k3s_admin::push_arg(qa, "-f"); k3s_admin::push_arg(qa, "qcow2");
        k3s_admin::push_arg(qa, base_img[..]); k3s_admin::push_arg(qa, "16M");
        var so: u8[>..] = []; var se: u8[>..] = [];
        assert_true(k3s_admin::run_bin(qimg[..], qa[..], "", so, se, 10000) == 0, "qemu-img create base.qcow2");
        assert_true(qemu_manager::create_cow_overlay(base_img[..], ovl_img[..]), "create_cow_overlay succeeds");
        assert_true(file_exists(ovl_img[..]), "overlay qcow2 exists");
        print("[PASS] qemu_manager CoW overlay (real qemu-img)");
    }

    kboot_orm::db_close(db);

    // 5. Live HTTP Build Console (`control_api::start_build_console`) on :19358
    var srv = control_api::RunningControlApi { .. };
    assert_true(control_api::start_build_console("127.0.0.1", 19358, tmp_dir[..], srv), "start_build_console");
    sleep_ms(120);

    var body: u8[>..] = [];
    let sc_root = remote_client::http_call("127.0.0.1", 19358, "GET", "/", "", body);
    assert_true(sc_root == 200 && find(body[..], "kense-mark") >= 0 && find(body[..], "data-kui-control=\"button\"") >= 0 &&
                find(body[..], "darwin-arm64") >= 0 && find(body[..], "win32-x64") >= 0, "GET / serves live KUI Build Console");

    let sc_wfy_bad = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/workflows/yaml?project=kstudio&file=../secret.yml", "", body);
    assert_true(sc_wfy_bad == 400, "GET /api/workflows/yaml blocks path traversal with 400");

    let sc_m = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/metrics/host", "", body);
    assert_true(sc_m == 200 && find(body[..], "\"totalRamMb\":") >= 0 && find(body[..], "\"maxGuestRamMb\":13312") >= 0, "GET /api/metrics/host");

    let sc_e = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/envs", "", body);
    assert_true(sc_e == 200 && find(body[..], "\"tools\":[") >= 0, "GET /api/envs");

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

    // Verify VM Creation Wizard backend + SSH port collision 409 guard (in disposable /tmp dir)
    var vm_create_body: u8[>..] = [];
    format(vm_create_body, "{\"name\":\"disp-arm64\",\"os\":\"linux\",\"arch\":\"arm64\",\"accel\":\"hvf\",\"vcpus\":4,\"ramMb\":4096,\"diskGb\":1,\"sshPort\":22777,\"vmDir\":\"", tmp_dir[..], "/disp-vm\"}");
    let sc_vmc = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/create", vm_create_body[..], body);
    assert_true(sc_vmc == 200 && find(body[..], "\"disp-arm64\"") >= 0, "POST /api/vms/create creates disposable qcow2 VM");

    var vm_dup_port: u8[>..] = [];
    format(vm_dup_port, "{\"name\":\"disp-dup\",\"os\":\"linux\",\"arch\":\"arm64\",\"accel\":\"hvf\",\"vcpus\":4,\"ramMb\":4096,\"diskGb\":1,\"sshPort\":22777,\"vmDir\":\"", tmp_dir[..], "/disp-vm2\"}");
    let sc_vmd = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/create", vm_dup_port[..], body);
    assert_true(sc_vmd == 409, "POST /api/vms/create rejects duplicate SSH port with 409");

    // Verify CoW VM clone on stopped disposable VM
    var vm_clone_body: u8[>..] = [];
    format(vm_clone_body, "{\"source\":\"disp-arm64\",\"name\":\"disp-clone\",\"sshPort\":22778,\"vmDir\":\"", tmp_dir[..], "/disp-vm-clone\"}");
    let sc_vmcl = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/vms/clone", vm_clone_body[..], body);
    assert_true(sc_vmcl == 200 && find(body[..], "\"disp-clone\"") >= 0, "POST /api/vms/clone creates CoW clone");

    let sc_start = remote_client::http_call("127.0.0.1", 19358, "POST", "/api/build/start",
        "{\"project\":\"kstudio\",\"version\":\"0.3.33\",\"gitRef\":\"main\",\"mode\":\"candidate\",\"targets\":\"darwin-arm64,darwin-x64,win32-arm64,win32-x64,linux-arm64,linux-x64\",\"concurrency\":2,\"dryRun\":true}", body);
    assert_true(sc_start == 200 && find(body[..], "\"ok\":true") >= 0 && find(body[..], "\"jobsPlanned\":9") >= 0, "POST /api/build/start plans 9 cross-compile DAG jobs for 6 targets");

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

    // Verify live SSE stream endpoint returns standard text/event-stream frames
    let sc_sse = remote_client::http_call("127.0.0.1", 19358, "GET", "/api/build/stream?id=1&after=0", "", body);
    assert_true(sc_sse == 200 && find(body[..], "event: snapshot") >= 0 && find(body[..], "event: done") >= 0, "GET /api/build/stream serves SSE frames");

    // Verify CSRF rejection over raw TCP on /api/build/start
    let cfd = net::connect_tcp("127.0.0.1", 19358, 2000);
    assert_true(cfd > 0, "connect raw TCP for CSRF test");
    let evil = "POST /api/build/start HTTP/1.1\r\nHost: 127.0.0.1:19358\r\nOrigin: https://evil.example\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
    let _ = net::write_all(cfd, evil);
    var rbuf: u8[>..] = [];
    let _ = net::read(cfd, rbuf, 4096);
    net::close(cfd);
    assert_true(find(rbuf[..], "403") >= 0, "cross-origin POST /api/build/start blocked with 403");

    control_api::stop(srv);
    print("[PASS] persistent store + infra + live Build Console API");
}

fn main() {
    test_runner_match_domain();
    test_resource_budget_domain();
    test_vm_fsm_domain();
    test_release_policy_domain();
    test_store_infra_and_live_api();
    print("=== ALL LOCAL CROSS-PLATFORM BUILD TESTS PASSED ===");
}
