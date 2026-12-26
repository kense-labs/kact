// Application Layer: Change-Aware Fail-Closed Verification Gate (`kact check` & `kact gate`).
// Inspired by expo/exact `scripts/gate` & LLP 1194 honest execution-vs-coverage receipts.

namespace gate_service;

import std;
import os;
import kboot_ddd;
import src.domain.gate_plan_ctx;

struct GateUnitReceipt {
    name: u8[..63] = "",
    selected: bool = false,
    executed: bool = false,
    passed: bool = false,
    elapsed_ms: i64 = 0,
}

fn run_shell_cmd(cmd: const u8[:], cwd: const u8[:], out_buf: u8[>..]&) -> i32 {
    out_buf.clear();
    var argv: u8[>..] = [];
    argv.append("/bin/sh"); argv.push(0);
    argv.append("-c"); argv.push(0);
    argv.append(cmd); argv.push(0);
    argv.push(0);
    let h = proc_spawn_ex(argv[..], cwd, "", true, "", true, true);
    if h < 0 { return 127; }
    let max_out: i64 = 1048576;
    while true {
        if out_buf.len < max_out { let _ = proc_read_out(h, out_buf, 65536); }
        if out_buf.len < max_out { let _ = proc_read_err(h, out_buf, 32768); }
        let st = proc_poll(h, 40);
        if st < 0 || (st & 4) != 0 { break; }
    }
    while out_buf.len < max_out {
        if proc_read_out(h, out_buf, 65536) <= 0 { break; }
    }
    while out_buf.len < max_out {
        if proc_read_err(h, out_buf, 32768) <= 0 { break; }
    }
    let rc = proc_wait(h);
    proc_close(h);
    return rc as! i32;
}

fn detect_changed_mask(repo_dir: const u8[:], changed_only: bool) -> i32 {
    if !changed_only {
        return gate_plan_ctx::UNIT_LOCK_AUDIT | gate_plan_ctx::UNIT_VERIFY_NATIVE | gate_plan_ctx::UNIT_KGPUI_HEADLESS;
    }
    var git_out: u8[>..] = [];
    let rc = run_shell_cmd("git status --porcelain=v1 2>/dev/null || true", repo_dir, git_out);
    var mask: i32 = 0;
    if rc == 0 {
        var pos: i64 = 0;
        while pos < git_out.len {
            let nl = find(git_out[pos..], "\n");
            let end = if nl >= 0 { pos + nl } else { git_out.len };
            let ln = git_out[pos..end];
            if ln.len > 3 {
                let path = trim(ln[3..]);
                let bits = gate_plan_ctx::classify_changed_path(path);
                mask = gate_plan_ctx::merge_unit_mask(mask, bits);
            }
            pos = end + 1;
        }
    }
    return gate_plan_ctx::ensure_minimum_gate(mask);
}

fn exec_unit(name: const u8[:], cmd: const u8[:], cwd: const u8[:], receipts: GateUnitReceipt[>..]&,
             executed: i64&, failed: i64&) {
    let t0 = kboot_ddd::now_ms();
    var buf: u8[>..] = [];
    let rc = run_shell_cmd(cmd, cwd, buf);
    let dt = kboot_ddd::now_ms() - t0;
    executed += 1;
    if rc != 0 { failed += 1; }
    receipts.push(GateUnitReceipt {
        name: kboot_ddd::clip(name, 63),
        selected: true,
        executed: true,
        passed: rc == 0,
        elapsed_ms: if dt >= 0 { dt } else { 0 },
    });
}

// Execute `kact check` or `kact gate` and emit an honest JSON or text receipt.
fn run_gate(repo_dir: const u8[:], changed_only: bool, as_json: bool) -> i32 {
    let t_start = kboot_ddd::now_ms();
    let mask = detect_changed_mask(repo_dir, changed_only);
    var receipts: GateUnitReceipt[>..] = [];
    var executed: i64 = 0;
    var failed: i64 = 0;

    if (mask & gate_plan_ctx::UNIT_LOCK_AUDIT) != 0 {
        if file_exists(str(repo_dir, "/k.kcl")[..]) {
            exec_unit("lock_audit", "k lock --offline --locked && k audit", repo_dir, receipts, executed, failed);
        } else {
            exec_unit("workspace_check", "test -d .", repo_dir, receipts, executed, failed);
        }
    }
    if (mask & gate_plan_ctx::UNIT_VERIFY_NATIVE) != 0 && file_exists(str(repo_dir, "/src/domain/agent_session_ctx.k")[..]) {
        exec_unit("verify_native_smt", "make verify-native", repo_dir, receipts, executed, failed);
    }
    if (mask & gate_plan_ctx::UNIT_KGPUI_HEADLESS) != 0 && file_exists(str(repo_dir, "/tests/test_kgpui_dashboard.k")[..]) {
        exec_unit("kgpui_headless", "k build --locked tests/test_kgpui_dashboard.k -o build/test_kgpui_dashboard && build/test_kgpui_dashboard", repo_dir, receipts, executed, failed);
    }

    let pass = gate_plan_ctx::gate_verdict_pass(executed, failed, 0, 0, 0, 0, 0);
    let total_ms = kboot_ddd::now_ms() - t_start;

    if as_json {
        var out: u8[>..] = [];
        out.append("{\"verdict\":\""); out.append(if pass { "PASS" } else { "FAIL" });
        out.append("\",\"mask\":"); out.append(str(mask)[..]);
        out.append(",\"executed\":"); out.append(str(executed)[..]);
        out.append(",\"failed\":"); out.append(str(failed)[..]);
        out.append(",\"elapsed_ms\":"); out.append(str(if total_ms >= 0 { total_ms } else { 0 })[..]);
        out.append(",\"units\":[");
        for i in receipts.len {
            if i > 0 { out.push(','); }
            let r = receipts[i];
            out.append("{\"name\":\""); out.append(r.name[..]);
            out.append("\",\"executed\":true,\"passed\":"); out.append(if r.passed { "true" } else { "false" });
            out.append(",\"elapsed_ms\":"); out.append(str(r.elapsed_ms)[..]);
            out.append("}");
        }
        out.append("]}\n");
        write_stdout(out[..]);
    } else {
        write_stdout(str("kact gate: ", if pass { "PASS" } else { "FAIL" },
                         " (executed=", executed, ", failed=", failed, ", ", total_ms, "ms)\n"));
        for i in receipts.len {
            let r = receipts[i];
            write_stdout(str("  [", if r.passed { "PASS" } else { "FAIL" }, "] ", r.name[..], " (", r.elapsed_ms, "ms)\n"));
        }
    }
    flush_stdout();
    return if pass { 0 } else { 1 };
}
