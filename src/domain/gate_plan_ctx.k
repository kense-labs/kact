// Domain Layer (ZERO I/O): Change-Aware Verification Gate Selection & Fail-Closed Verdict Policy.
// Inspired by expo/exact (LLP 1194 honest receipts & scripts/gate): maps changed files to required
// verification units and guarantees fail-closed PASS verdicts (requiring executed > 0, zero failures,
// zero counterexamples/vacuous/weak_spec/unknowns, and zero skipped required units).

namespace gate_plan_ctx;

import std;

const UNIT_LOCK_AUDIT: i32 = 1;
const UNIT_VERIFY_NATIVE: i32 = 2;
const UNIT_KGPUI_HEADLESS: i32 = 4;
const UNIT_KGPUI_GPU: i32 = 8;
const UNIT_DEV_ENGINE: i32 = 16;
const UNIT_LOCAL_BUILD: i32 = 32;
const UNIT_GIT_DIFF: i32 = 64;
const UNIT_AGENT_MCP: i32 = 128;
const UNIT_TLA: i32 = 256;
const UNIT_ALL_MASK: i32 = 511;

fn gate_verdict_pass(executed: i64, failed: i64, counterexamples: i64,
                     vacuous: i64, weak_spec: i64, unknown: i64, skipped_required: i64) -> bool
    requires non_neg: executed >= 0 && failed >= 0 && counterexamples >= 0 && vacuous >= 0 && weak_spec >= 0 && unknown >= 0 && skipped_required >= 0
    ensures requires_work: !result || executed > 0
    ensures zero_failures: !result || failed == 0
    ensures zero_cex: !result || counterexamples == 0
    ensures zero_vacuous: !result || vacuous == 0
    ensures zero_weak: !result || weak_spec == 0
    ensures zero_unknown: !result || unknown == 0
    ensures zero_skipped: !result || skipped_required == 0
{
    return executed > 0 && failed == 0 && counterexamples == 0 &&
           vacuous == 0 && weak_spec == 0 && unknown == 0 && skipped_required == 0;
}

fn ensure_minimum_gate(mask: i32) -> i32
    requires valid: mask >= 0 && mask <= 511
    ensures bounded: result >= 1 && result <= 511
    ensures odd_has_lock_audit: (result % 2) == 1
    ensures non_empty: result >= mask
{
    if mask == 0 { return 3; }
    if (mask % 2) == 0 { return mask + 1; }
    return mask;
}

fn clamp_unit_count(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 9
    ensures preserves: !(n >= 0 && n <= 9) || result == n
{
    if n < 0 { return 0; }
    if n > 9 { return 9; }
    return n;
}

fn merge_unit_mask(cur: i32, add_bits: i32) -> i32 {
    return (cur | add_bits) & 511;
}

fn classify_changed_path(rel: const u8[:]) -> i32 {
    if rel.len == 0 { return 0; }
    if starts_with(rel, "src/domain/agent_session_ctx.k") || starts_with(rel, "src/interfaces/agent_mcp.k") ||
       starts_with(rel, "src/interfaces/session_socket.k") || starts_with(rel, "src/application/agent_runtime_service.k") {
        return UNIT_LOCK_AUDIT | UNIT_VERIFY_NATIVE | UNIT_KGPUI_HEADLESS | UNIT_AGENT_MCP | UNIT_TLA;
    }
    if starts_with(rel, "src/domain/dashboard_nav_ctx.k") || starts_with(rel, "src/presentation/") ||
       starts_with(rel, "src/interfaces/kgpui_dashboard.k") || starts_with(rel, "src/interfaces/ktui_dashboard.k") {
        return UNIT_LOCK_AUDIT | UNIT_VERIFY_NATIVE | UNIT_KGPUI_HEADLESS | UNIT_KGPUI_GPU | UNIT_TLA;
    }
    if starts_with(rel, "src/domain/git_diff_ctx.k") || starts_with(rel, "src/infrastructure/git_diff") ||
       starts_with(rel, "src/interfaces/diff_api.k") {
        return UNIT_LOCK_AUDIT | UNIT_VERIFY_NATIVE | UNIT_GIT_DIFF | UNIT_KGPUI_HEADLESS;
    }
    if starts_with(rel, "src/domain/") {
        return UNIT_LOCK_AUDIT | UNIT_VERIFY_NATIVE | UNIT_DEV_ENGINE | UNIT_LOCAL_BUILD | UNIT_TLA;
    }
    if starts_with(rel, "src/application/dev_engine_service.k") || starts_with(rel, "src/infrastructure/process_guard.k") ||
       starts_with(rel, "src/infrastructure/kcl_loader.k") {
        return UNIT_LOCK_AUDIT | UNIT_DEV_ENGINE | UNIT_AGENT_MCP | UNIT_TLA;
    }
    if starts_with(rel, "src/application/build_orchestrator.k") ||
       starts_with(rel, "src/infrastructure/kvmm_") || starts_with(rel, "src/infrastructure/vm_") ||
       starts_with(rel, "src/infrastructure/build_") {
        return UNIT_LOCK_AUDIT | UNIT_LOCAL_BUILD | UNIT_TLA;
    }
    if starts_with(rel, "src/") || rel == "kact.k" || rel == "k.kcl" || rel == "k.lock" {
        return UNIT_LOCK_AUDIT | UNIT_VERIFY_NATIVE | UNIT_KGPUI_HEADLESS | UNIT_DEV_ENGINE | UNIT_LOCAL_BUILD | UNIT_GIT_DIFF | UNIT_AGENT_MCP;
    }
    if starts_with(rel, "specs/tla/") {
        return UNIT_TLA;
    }
    return UNIT_LOCK_AUDIT;
}
