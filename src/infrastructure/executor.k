// Infrastructure Layer: Unified Cross-Platform Executor Dispatch
// Supports Local Native, QEMU VM (auto-start + step SSH), SSH Remote, and Cross Bridge execution.
// Streams stdout/stderr line-by-line into persistent build_store with secret redaction & cooperative cancellation.

namespace executor;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.domain.runner_match_ctx;
import .build_store;
import .ssh_runners;
import .vm_runtime;
import .kvmm_vsock_client;
import .vm_disk;
import .k3s_admin;
import .process_guard;

root struct ExecStepReq {
    run_id: i64 = 0,
    job_key: u8[..63] = "",
    step_name: u8[..63] = "",
    runner_kind: i32 = 1,        // runner_match_ctx::KIND_*
    runner_id: u8[..63] = "macos-local",
    workdir: u8[..255] = ".",
    shell: u8[..15] = "bash",    // bash | sh | pwsh
    timeout_sec: i32 = 1800,
    script: u8[>..] = [],
}

struct ExecStepRes {
    exit_code: i32 = 0,
    timed_out: bool = false,
    cancelled: bool = false,
    duration_ms: i64 = 0,
    err_msg: u8[..255] = "",
}

fn flush_stream_lines(db: const kboot_orm::Db&, run_id: i64, job_key: const u8[:],
                      step_name: const u8[:], is_err: bool, carry: u8[>..]&, chunk: const u8[:]) {
    if chunk.len == 0 { return; }
    carry.append(chunk);
    var pos: i64 = 0;
    while pos < carry.len {
        var nl = pos;
        while nl < carry.len && carry[nl] != '\n' { nl += 1; }
        if nl >= carry.len { break; }
        var en = nl;
        if en > pos && carry[en - 1] == '\r' { en -= 1; }
        let line = carry[pos..en];
        let lvl = if is_err || find(line, "ERROR") >= 0 || find(line, "error:") >= 0 || find(line, "FAILED") >= 0 {
            "error"
        } else if find(line, "✓") >= 0 || find(line, "PASS") >= 0 {
            "ok"
        } else {
            "info"
        };
        build_store::append_build_log(db, run_id, job_key, step_name, lvl, line);
        pos = nl + 1;
    }
    if pos > 0 {
        var rem: u8[>..] = [];
        rem.append(carry[pos..]);
        carry.clear();
        carry.append(rem[..]);
    }
}

// Default UTF-8 locale overrides for Host Executor (prevents makensis v3.13 std::bad_alloc when locale is unset).
fn build_host_locale_env(out: u8[>..]&) {
    out.clear();
    var lc: u8[>..] = [];
    var lg: u8[>..] = [];
    if !env("LC_ALL", lc) || lc.len == 0 {
        out.append("LC_ALL=en_US.UTF-8");
        out.push(0);
    }
    if !env("LANG", lg) || lg.len == 0 {
        out.append("LANG=en_US.UTF-8");
        out.push(0);
    }
    var sid: u8[>..] = [];
    if process_guard::active_session_id(sid) {
        out.append("KACT_SESSION_ID=");
        out.append(sid[..]);
        out.push(0);
    }
    if out.len > 0 { out.push(0); }
}

// Run any spawned argv with streaming logs to build_store, timeout, and DB cancellation check.
fn run_streaming_argv(db: const kboot_orm::Db&, req: const ExecStepReq&, argv: const u8[:], cwd_dir: const u8[:], res: ExecStepRes&) {
    res = ExecStepRes { .. };
    let t0 = kboot_ddd::now_ms();
    var env_buf: u8[>..] = [];
    build_host_locale_env(env_buf);
    let h = proc_spawn_ex(argv, cwd_dir, env_buf[..], true, "", true, true);
    if h < 0 {
        res.exit_code = -1;
        res.err_msg = "failed spawning executor process";
        res.duration_ms = kboot_ddd::now_ms() - t0;
        build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", res.err_msg[..]);
        return;
    }

    var obuf: u8[>..] = []; var ebuf: u8[>..] = [];
    var ocarry: u8[>..] = []; var ecarry: u8[>..] = [];
    var ticks: i64 = 0;
    let max_ms: i64 = if req.timeout_sec > 0 { (req.timeout_sec as! i64) * 1000 } else { 1800000 };

    while true {
        obuf.clear(); ebuf.clear();
        let _ = proc_read_out(h, obuf, 32768);
        let _ = proc_read_err(h, ebuf, 32768);
        flush_stream_lines(db, req.run_id, req.job_key[..], req.step_name[..], false, ocarry, obuf[..]);
        flush_stream_lines(db, req.run_id, req.job_key[..], req.step_name[..], true, ecarry, ebuf[..]);

        let st = proc_poll(h, 50);
        if st < 0 || (st & 4) != 0 { break; }
        ticks += 1;
        let elapsed = kboot_ddd::now_ms() - t0;
        if elapsed >= max_ms {
            res.timed_out = true;
            build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", "[executor] step timed out (SIGKILL)");
            break;
        }
        if (ticks % 4) == 0 && (is_cancelled() || build_store::is_build_cancelled(db, req.run_id)) {
            res.cancelled = true;
            build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "warn", "[executor] cancellation requested (SIGTERM -> SIGKILL)");
            break;
        }
    }

    var rc: i32 = 0;
    if res.cancelled || res.timed_out {
        rc = process_guard::terminate_and_reap(h, 0, if res.timed_out { 0 } else { 1000 });
    } else {
        for _ in 32 {
            obuf.clear(); ebuf.clear();
            let no = proc_read_out(h, obuf, 65536);
            let ne = proc_read_err(h, ebuf, 65536);
            if no > 0 { flush_stream_lines(db, req.run_id, req.job_key[..], req.step_name[..], false, ocarry, obuf[..]); }
            if ne > 0 { flush_stream_lines(db, req.run_id, req.job_key[..], req.step_name[..], true, ecarry, ebuf[..]); }
            if no <= 0 && ne <= 0 { break; }
        }
        rc = proc_wait(h);
        proc_close(h);
    }
    if ocarry.len > 0 { build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "info", ocarry[..]); }
    if ecarry.len > 0 { build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", ecarry[..]); }
    res.exit_code = if res.cancelled { 130 } else if res.timed_out { 124 } else { rc };
    res.duration_ms = kboot_ddd::now_ms() - t0;
}

// Local Native Executor (macOS / Linux / Host shell)
fn exec_local_step(db: const kboot_orm::Db&, req: const ExecStepReq&, res: ExecStepRes&) {
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, if req.shell[..] == "sh" { "/bin/sh" } else { "/bin/bash" });
    k3s_admin::push_arg(argv, "-c");
    k3s_admin::push_arg(argv, req.script[..]);
    argv.push(0);
    run_streaming_argv(db, req, argv[..], req.workdir[..], res);
}

// Check whether host ~/.ssh/config defines a safe localhost alias for `vm_name` (hostname == 127.0.0.1).
fn has_localhost_ssh_alias(ssh_bin: const u8[:], vm_name: const u8[:]) -> bool {
    if vm_name.len == 0 { return false; }
    var qa: u8[>..] = [];
    k3s_admin::push_arg(qa, "-G");
    k3s_admin::push_arg(qa, vm_name);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(ssh_bin, qa[..], "", so, se, 3000) != 0 { return false; }
    return find(so[..], "hostname 127.0.0.1\n") >= 0;
}

// Step-level SSH Executor for remote SSH VMs — zero remote kact binary required!
fn exec_ssh_vm_step(db: const kboot_orm::Db&, v: const build_store::QemuVmRecord&, req: const ExecStepReq&, res: ExecStepRes&) {
    var ssh_bin: u8[>..] = [];
    if !ssh_runners::discover_tool("ssh", ssh_bin) {
        res = ExecStepRes { exit_code: -1, err_msg: "ssh binary not found on host", .. };
        return;
    }
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, ssh_bin[..]);
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "BatchMode=yes");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "ConnectTimeout=30");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "ClearAllForwardings=yes");

    if has_localhost_ssh_alias(ssh_bin[..], v.name[..]) {
        k3s_admin::push_arg(argv, v.name[..]);
    } else {
        var port_s: u8[>..] = []; format(port_s, v.ssh_port);
        k3s_admin::push_arg(argv, "-p"); k3s_admin::push_arg(argv, port_s[..]);
        if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
            k3s_admin::push_arg(argv, "-i"); k3s_admin::push_arg(argv, v.ssh_key[..]);
        }
        let kh = str(v.vm_dir[..], "/known_hosts");
        if v.vm_dir.len > 0 && file_exists(kh[..]) {
            k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=yes");
            k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, str("UserKnownHostsFile=", kh[..])[..]);
        } else {
            k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=accept-new");
        }
        var u_b: u8[>..] = [];
        vm_runtime::default_vm_ssh_user(v, "", u_b);
        var tgt_b: u8[>..] = [];
        if u_b.len > 0 { format(tgt_b, u_b[..], "@127.0.0.1"); } else { tgt_b.append("127.0.0.1"); }
        k3s_admin::push_arg(argv, tgt_b[..]);
    }

    var remote_cmd: u8[>..] = [];
    if v.os[..] == "windows" {
        ssh_runners::format_ps_encoded_cmd(req.script[..], remote_cmd);
    } else {
        remote_cmd.append(req.script[..]);
    }
    k3s_admin::push_arg(argv, remote_cmd[..]);
    argv.push(0);

    run_streaming_argv(db, req, argv[..], "", res);
}

// Pure-K Hybrid-Vsock Step Executor for KVMM MicroVMs (zero OpenSSH, zero TCP port forwards!)
fn exec_kvmm_vsock_step(db: const kboot_orm::Db&, v: const build_store::QemuVmRecord&, req: const ExecStepReq&, res: ExecStepRes&) {
    res = ExecStepRes { .. };
    let t0 = kboot_ddd::now_ms();
    var vsock_p: u8[>..] = [];
    vm_runtime::effective_vsock_sock(v, vsock_p);
    var ec: i32 = -1;
    var so: u8[>..] = []; var se: u8[>..] = []; var err: u8[>..] = [];
    let tmo_ms: i32 = if req.timeout_sec > 0 && req.timeout_sec < 3600 { req.timeout_sec * 1000 } else { 1800000 };
    let ok = kvmm_vsock_client::exec_cmd(vsock_p[..], req.script[..], "", tmo_ms, ec, so, se, err);
    if !ok {
        res.exit_code = -1;
        res.err_msg = kboot_ddd::clip(err[..], 255);
        res.duration_ms = kboot_ddd::now_ms() - t0;
        build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", res.err_msg[..]);
        return;
    }
    var ocarry: u8[>..] = []; var ecarry: u8[>..] = [];
    flush_stream_lines(db, req.run_id, req.job_key[..], req.step_name[..], false, ocarry, so[..]);
    flush_stream_lines(db, req.run_id, req.job_key[..], req.step_name[..], true, ecarry, se[..]);
    if ocarry.len > 0 { build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "info", ocarry[..]); }
    if ecarry.len > 0 { build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", ecarry[..]); }
    res.exit_code = ec;
    res.duration_ms = kboot_ddd::now_ms() - t0;
}

// Spawn one step as a non-blocking OS child process handle (for multiplexed parallel wave execution).
fn spawn_step_handle(db: const kboot_orm::Db&, req: const ExecStepReq&,
                     out_h: i64&, out_leased_vm: u8[>..]&, out_err: u8[>..]&) -> bool {
    out_h = -1;
    out_leased_vm.clear();
    out_err.clear();

    var argv: u8[>..] = [];
    var cwd_dir: u8[>..] = [];
    if req.runner_kind == runner_match_ctx::KIND_KVMM_VM || req.runner_kind == runner_match_ctx::KIND_SSH_REMOTE {
        var v = build_store::QemuVmRecord { .. };
        if !build_store::find_vm(db, req.runner_id[..], v) {
            out_err.append("target VM not registered");
            return false;
        }
        var start_out: u8[>..] = [];
        let sc = vm_runtime::start_vm_opts(db, v.name[..], 0, true, 120, start_out);
        if sc != 200 {
            out_err.append(start_out[..]);
            return false;
        }
        if vm_runtime::acquire_vm_lease(db, v.name[..]) {
            out_leased_vm.append(v.name[..]);
        }
        if vm_runtime::is_kvmm_backend(v) {
            let self_argv = args();
            let self_bin = if self_argv.len > 0 { self_argv[0] } else { "kact" };
            k3s_admin::push_arg(argv, self_bin);
            k3s_admin::push_arg(argv, "vm");
            k3s_admin::push_arg(argv, "exec");
            k3s_admin::push_arg(argv, v.name[..]);
            k3s_admin::push_arg(argv, "--");
            k3s_admin::push_arg(argv, req.script[..]);
            argv.push(0);
        } else {
            var ssh_bin: u8[>..] = [];
            if !ssh_runners::discover_tool("ssh", ssh_bin) {
                if out_leased_vm.len > 0 { let _ = vm_runtime::release_vm_lease(db, out_leased_vm[..]); out_leased_vm.clear(); }
                out_err.append("ssh binary not found on host");
                return false;
            }
            k3s_admin::push_arg(argv, ssh_bin[..]);
            k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "BatchMode=yes");
            k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "ConnectTimeout=30");
            k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "ClearAllForwardings=yes");
            if has_localhost_ssh_alias(ssh_bin[..], v.name[..]) {
                k3s_admin::push_arg(argv, v.name[..]);
            } else {
                var port_s: u8[>..] = []; format(port_s, v.ssh_port);
                k3s_admin::push_arg(argv, "-p"); k3s_admin::push_arg(argv, port_s[..]);
                if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
                    k3s_admin::push_arg(argv, "-i"); k3s_admin::push_arg(argv, v.ssh_key[..]);
                }
                let kh = str(v.vm_dir[..], "/known_hosts");
                if v.vm_dir.len > 0 && file_exists(kh[..]) {
                    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=yes");
                    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, str("UserKnownHostsFile=", kh[..])[..]);
                } else {
                    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=accept-new");
                }
                var u_b: u8[>..] = [];
                vm_runtime::default_vm_ssh_user(v, "", u_b);
                var tgt_b: u8[>..] = [];
                if u_b.len > 0 { format(tgt_b, u_b[..], "@127.0.0.1"); } else { tgt_b.append("127.0.0.1"); }
                k3s_admin::push_arg(argv, tgt_b[..]);
            }
            var remote_cmd: u8[>..] = [];
            if v.os[..] == "windows" {
                ssh_runners::format_ps_encoded_cmd(req.script[..], remote_cmd);
            } else {
                remote_cmd.append(req.script[..]);
            }
            k3s_admin::push_arg(argv, remote_cmd[..]);
            argv.push(0);
        }
    } else {
        k3s_admin::push_arg(argv, if req.shell[..] == "sh" { "/bin/sh" } else { "/bin/bash" });
        k3s_admin::push_arg(argv, "-c");
        k3s_admin::push_arg(argv, req.script[..]);
        argv.push(0);
        cwd_dir.append(req.workdir[..]);
    }

    var env_buf: u8[>..] = [];
    build_host_locale_env(env_buf);
    let h = proc_spawn_ex(argv[..], cwd_dir[..], env_buf[..], true, "", true, true);
    if h < 0 {
        if out_leased_vm.len > 0 {
            let _ = vm_runtime::release_vm_lease(db, out_leased_vm[..]);
            out_leased_vm.clear();
        }
        out_err.append("failed spawning executor process");
        return false;
    }
    out_h = h;
    return true;
}

// Strictly allowlisted read-only smoke check against an ALREADY running VM (Hybrid-Vsock for KVMM, SSH for legacy QEMU).
fn exec_vm_readonly_smoke_json(db: const kboot_orm::Db&, vm_name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, vm_name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    vm_runtime::refresh_vm_liveness(db, v);
    if v.state[..] != "ready" && v.state[..] != "busy" && v.state[..] != "running" {
        out.append("{\"ok\":false,\"error\":\"VM is not currently running (refusing cold boot for read-only smoke)\"}");
        return 409;
    }
    if vm_runtime::is_kvmm_backend(v) {
        let leased = vm_runtime::acquire_vm_lease(db, v.name[..]);
        let t0 = kboot_ddd::now_ms();
        var vsock_p: u8[>..] = [];
        vm_runtime::effective_vsock_sock(v, vsock_p);
        var rc: i32 = -1;
        var so: u8[>..] = []; var se: u8[>..] = []; var err: u8[>..] = [];
        let ok = kvmm_vsock_client::exec_cmd(vsock_p[..], "uname -sm && whoami", "", 10000, rc, so, se, err);
        let dur = kboot_ddd::now_ms() - t0;
        if leased { let _ = vm_runtime::release_vm_lease(db, v.name[..]); }
        out.append("{\"ok\":"); out.append(if ok && rc == 0 { "true" } else { "false" });
        out.append(",\"backend\":\"kvmm\",\"name\":"); json::format_string(out, v.name[..]);
        format(out, ",\"exitCode\":", rc, ",\"durationMs\":", dur, ",\"output\":");
        json::format_string(out, trim(if so.len > 0 { so[..] } else if se.len > 0 { se[..] } else { err[..] }));
        out.push('}');
        return 200;
    }
    var ssh_bin: u8[>..] = [];
    if !ssh_runners::discover_tool("ssh", ssh_bin) {
        out.append("{\"ok\":false,\"error\":\"ssh binary not found\"}");
        return 500;
    }
    let is_tcg = v.accel[..] == "tcg";
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "BatchMode=yes");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, if is_tcg { "ConnectTimeout=25" } else { "ConnectTimeout=8" });
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "ClearAllForwardings=yes");
    if has_localhost_ssh_alias(ssh_bin[..], v.name[..]) {
        k3s_admin::push_arg(argv, v.name[..]);
    } else {
        var port_s: u8[>..] = []; format(port_s, v.ssh_port);
        k3s_admin::push_arg(argv, "-p"); k3s_admin::push_arg(argv, port_s[..]);
        if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
            k3s_admin::push_arg(argv, "-i"); k3s_admin::push_arg(argv, v.ssh_key[..]);
        }
        k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=no");
        var u_b: u8[>..] = [];
        vm_runtime::default_vm_ssh_user(v, "", u_b);
        var tgt_b: u8[>..] = [];
        if u_b.len > 0 { format(tgt_b, u_b[..], "@127.0.0.1"); } else { tgt_b.append("127.0.0.1"); }
        k3s_admin::push_arg(argv, tgt_b[..]);
    }
    if v.os[..] == "windows" {
        var psc: u8[>..] = [];
        ssh_runners::format_ps_encoded_cmd("Write-Output \"WINDOWS_GUEST_OK:$env:PROCESSOR_ARCHITECTURE\"", psc);
        k3s_admin::push_arg(argv, psc[..]);
    } else {
        k3s_admin::push_arg(argv, "uname -sm && whoami");
    }

    let leased = vm_runtime::acquire_vm_lease(db, v.name[..]);
    let t0 = kboot_ddd::now_ms();
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(ssh_bin[..], argv[..], "", so, se, if is_tcg { 30000 } else { 10000 });
    let dur = kboot_ddd::now_ms() - t0;
    if leased { let _ = vm_runtime::release_vm_lease(db, v.name[..]); }

    out.append("{\"ok\":"); out.append(if rc == 0 { "true" } else { "false" });
    out.append(",\"name\":"); json::format_string(out, v.name[..]);
    format(out, ",\"exitCode\":", rc, ",\"durationMs\":", dur, ",\"output\":");
    json::format_string(out, trim(if so.len > 0 { so[..] } else { se[..] }));
    out.push('}');
    return 200;
}

// Unified Executor Dispatch
fn dispatch_step(db: const kboot_orm::Db&, req: const ExecStepReq&, res: ExecStepRes&) {
    if req.runner_kind == runner_match_ctx::KIND_KVMM_VM || req.runner_kind == runner_match_ctx::KIND_SSH_REMOTE {
        var v = build_store::QemuVmRecord { .. };
        if !build_store::find_vm(db, req.runner_id[..], v) {
            res = ExecStepRes { exit_code: 1, err_msg: "target VM not registered", .. };
            build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", res.err_msg[..]);
            return;
        }
        var start_out: u8[>..] = [];
        let sc = vm_runtime::start_vm_opts(db, v.name[..], 0, true, 120, start_out);
        if sc != 200 {
            res = ExecStepRes { exit_code: 1, err_msg: kboot_ddd::clip(start_out[..], 255), .. };
            build_store::append_build_log(db, req.run_id, req.job_key[..], req.step_name[..], "error", start_out[..]);
            return;
        }
        let _ = build_store::find_vm(db, req.runner_id[..], v);
        let leased = vm_runtime::acquire_vm_lease(db, v.name[..]);
        if vm_runtime::is_kvmm_backend(v) {
            exec_kvmm_vsock_step(db, v, req, res);
        } else {
            exec_ssh_vm_step(db, v, req, res);
        }
        if leased { let _ = vm_runtime::release_vm_lease(db, v.name[..]); }
        return;
    }
    exec_local_step(db, req, res);
}
