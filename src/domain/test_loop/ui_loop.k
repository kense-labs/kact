// Domain Layer (ZERO I/O): Cross-6-OS AI Dev & Test Loop Algebra, LTL Monitor & ddmin Shrinker.
// Bridges KAct's unified 6-OS UiSnapshot/UiAction runtime with KStudio's Bombadil LTL verifier.

namespace ui_loop;

import std;

const ACT_TAP:          i32 = 0;
const ACT_CLICK:        i32 = 1;
const ACT_SWIPE:        i32 = 2;
const ACT_TYPE:         i32 = 3;
const ACT_KEY:          i32 = 4;
const ACT_ROTATE:       i32 = 5;
const ACT_THEME:        i32 = 6;
const ACT_HOME:         i32 = 7;
const ACT_BACK:         i32 = 8;
const ACT_OPEN_URL:     i32 = 9;
const ACT_FAULT_INJECT: i32 = 10;
const ACT_COUNT:        i32 = 11;

const LTL_OK:       i32 = 0;
const LTL_PENDING:  i32 = 1;
const LTL_VIOLATED: i32 = 2;

struct UiNode {
    id: u8[..64] = "",
    role: u8[..32] = "",
    label: u8[..96] = "",
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    enabled: bool = true,
    focused: bool = false,
}

struct UiAction {
    kind: i32 = ACT_TAP,
    target_device: u8[..48] = "",
    x: i32 = 0,
    y: i32 = 0,
    x2: i32 = 0,
    y2: i32 = 0,
    text: u8[..128] = "",
    key_name: u8[..32] = "",
}

struct LoopStepRecord {
    step_idx: i64 = 0,
    action_kind: i32 = ACT_TAP,
    target_device: u8[..48] = "",
    frame_hash: u64 = 0,
    semantic_count: i32 = 0,
    error_count: i32 = 0,
    ltl_status: i32 = LTL_OK,
    duration_ms: i64 = 0,
}

fn is_valid_action(kind: i32) -> bool
    ensures exact: result == (kind >= 0 && kind < 11)
{
    return kind >= ACT_TAP && kind < ACT_COUNT;
}

// Finite-trace LTL monitor step for `Always(trigger => EventuallyWithin(goal, deadline))`
fn eval_ltl_step(violated: bool, active: bool, rem_steps: i64, trigger: bool, goal: bool) -> i32
    requires valid_rem: rem_steps >= 0 && rem_steps <= 1000
    ensures valid_status: result == 0 || result == 1 || result == 2
    ensures sticky_violation: !violated || result == 2
    ensures satisfied_clears: !(!violated && goal && (active || trigger)) || result == 0
    ensures deadline_violation: !(!violated && active && !goal && rem_steps == 0) || result == 2
{
    if violated { return LTL_VIOLATED; }
    let now_active = active || trigger;
    if !now_active { return LTL_OK; }
    if goal { return LTL_OK; }
    if active && rem_steps == 0 { return LTL_VIOLATED; }
    return LTL_PENDING;
}

// Deterministic termination rule for autonomous AI exploration loops.
fn should_stop_loop(step: i64, max_steps: i64, violated: bool, elapsed_ms: i64, budget_ms: i64) -> bool
    requires valid_bounds: step >= 0 && max_steps >= 1 && max_steps <= 100000 && elapsed_ms >= 0 && budget_ms >= 1
    ensures stop_on_violation: !violated || result
    ensures stop_on_steps: step < max_steps || result
    ensures stop_on_budget: elapsed_ms < budget_ms || result
    ensures exact: result == (violated || step >= max_steps || elapsed_ms >= budget_ms)
{
    return violated || step >= max_steps || elapsed_ms >= budget_ms;
}

// ddmin counterexample chunk size: guaranteed positive and strictly <= trace_len.
fn ddmin_chunk_len(trace_len: i64, granularity: i64) -> i64
    requires valid_trace: trace_len >= 1 && trace_len <= 10000
    requires valid_gran: granularity >= 2 && granularity <= 10000
    ensures positive: result >= 1
    ensures bounded: result <= trace_len
{
    let q = trace_len / granularity;
    if q < 1 { return 1; }
    return q;
}

// Deterministic candidate action selector index in [0, candidate_count).
fn pick_action_index(seed: i64, candidate_count: i64) -> i64
    requires valid_seed: seed >= 0
    requires valid_count: candidate_count >= 1 && candidate_count <= 4096
    ensures in_bounds: result >= 0 && result < candidate_count
{
    return seed % candidate_count;
}
