// Domain Layer (ZERO I/O): Agent-Native Session Gate, Deterministic Clock & Fail-Closed MCP Policy.
// Inspired by expo/exact (LLP 1172.025 A2, LLP 1194, LLP 1196, agent/mcp 5-primitive dispatcher):
// enforces strict monotonic seq, bounded paginated discovery, single-use dry_run->invoke nonce with
// operation-hash binding, session call budgets, monotonic checkpoints, and bounded seekable clocks.

namespace agent_session_ctx;

import std;

const DEFAULT_BUDGET_LIMIT: i64 = 500;
const MAX_BUDGET_LIMIT: i64 = 10000;

const MIN_PAGE_BYTES: i64 = 256;
const DEFAULT_PAGE_BYTES: i64 = 8192;
const MAX_PAGE_BYTES: i64 = 32768;

const NONCE_TTL_SEQS: i64 = 16;

const MAX_CLOCK_STEP_MS: i64 = 3600000;
const MAX_CLOCK_MS: i64 = 1000000000000;
const MAX_SETTLE_STEPS: i32 = 256;

const DENY_NONE: i32 = 0;
const DENY_BAD_SEQ: i32 = 1;
const DENY_BUDGET_EXCEEDED: i32 = 2;
const DENY_INVALID_NONCE: i32 = 3;
const DENY_EXPIRED_NONCE: i32 = 4;
const DENY_HASH_MISMATCH: i32 = 5;

struct SessionGateState {
    last_seq: i64 = 0,
    checkpoint: i64 = 1,
    budget_used: i64 = 0,
    budget_limit: i64 = 500,
    pending_nonce: i64 = 0,
    pending_op_hash: i64 = 0,
    pending_exp_seq: i64 = 0,
    clock_ms: i64 = 0,
}

fn check_next_seq(last_seq: i64, req_seq: i64) -> bool
    requires non_neg: last_seq >= 0 && last_seq < 1000000000000
    ensures strict_inc: result == (req_seq == last_seq + 1)
{
    return req_seq == last_seq + 1;
}

fn clamp_page_bytes(req: i64) -> i64
    ensures lower: result >= 256
    ensures upper: result <= 32768
    ensures defaulted: req > 0 || result == 8192
{
    if req <= 0 { return 8192; }
    if req < 256 { return 256; }
    if req > 32768 { return 32768; }
    return req;
}

fn can_charge_budget(used: i64, limit: i64, cost: i64) -> bool
    requires valid: used >= 0 && limit >= 0 && limit <= 10000 && used <= limit && cost >= 1 && cost <= 1000
    ensures exact: result == (used + cost <= limit)
{
    return used + cost <= limit;
}

fn charge_budget(used: i64, limit: i64, cost: i64) -> i64
    requires valid: used >= 0 && limit >= 0 && limit <= 10000 && used <= limit && cost >= 1 && cost <= 1000
    ensures never_exceeds: result <= limit
    ensures monotonic: result >= used
    ensures exact_charge: (used + cost <= limit && result == used + cost) || (used + cost > limit && result == used)
{
    if used + cost > limit { return used; }
    return used + cost;
}

fn next_checkpoint(cur: i64, committed: bool) -> i64
    requires valid: cur >= 0 && cur < 1000000000000
    ensures dry_run_pure: committed || result == cur
    ensures commit_advances: !committed || result == cur + 1
{
    if committed { return cur + 1; }
    return cur;
}

fn classify_invoke_denial(pending_nonce: i64, req_nonce: i64, pending_hash: i64, req_hash: i64,
                          cur_seq: i64, exp_seq: i64, used: i64, limit: i64, cost: i64) -> i32
    requires valid_budget: used >= 0 && limit >= 0 && limit <= 10000 && used <= limit && cost >= 1 && cost <= 1000
    requires valid_seqs: cur_seq >= 0 && exp_seq >= 0
    ensures budget_checked: (used + cost <= limit) || result == 2
    ensures nonce_required: (pending_nonce > 0 && req_nonce == pending_nonce) || result != 0
    ensures hash_required: (pending_hash == req_hash) || result != 0
    ensures ttl_required: (cur_seq <= exp_seq) || result != 0
    ensures bounded_code: result >= 0 && result <= 5
{
    if used + cost > limit { return 2; }
    if pending_nonce <= 0 || req_nonce != pending_nonce { return 3; }
    if cur_seq > exp_seq { return 4; }
    if pending_hash != req_hash { return 5; }
    return 0;
}

fn advance_clock_bounded(now_ms: i64, delta_ms: i64) -> i64
    requires valid_now: now_ms >= 0 && now_ms <= 1000000000000
    ensures monotonic: result >= now_ms
    ensures capped_step: result - now_ms <= 3600000
    ensures capped_total: result <= 1000000000000
    ensures neg_ignored: delta_ms > 0 || result == now_ms
{
    if delta_ms <= 0 { return now_ms; }
    let step = if delta_ms > 3600000 { 3600000 } else { delta_ms };
    if now_ms + step > 1000000000000 { return 1000000000000; }
    return now_ms + step;
}

fn clamp_settle_steps(req: i32) -> i32
    ensures lower: result >= 1
    ensures upper: result <= 256
    ensures defaulted: req > 0 || result == 64
{
    if req <= 0 { return 64; }
    if req > 256 { return 256; }
    return req;
}

fn derive_nonce_id(cur_seq: i64, op_hash: i64) -> i64
    requires seq_valid: cur_seq >= 0 && cur_seq <= 1000000000
    requires hash_valid: op_hash >= 0 && op_hash <= 1000000000
    ensures positive: result >= 1
{
    let raw = cur_seq * 131 + op_hash + 1;
    return raw;
}

fn hash_op_bytes(op: const u8[:], args: const u8[:]) -> i64 {
    var h: i64 = 5381;
    for i in op.len {
        h = ((h * 33) + op[i]) % 999999937;
    }
    h = ((h * 33) + 58) % 999999937;
    for i in args.len {
        h = ((h * 33) + args[i]) % 999999937;
    }
    if h < 0 { h = -h; }
    return h;
}

fn gate_accept_seq(st: SessionGateState&, req_seq: i64) -> bool {
    if st.last_seq < 0 || st.last_seq >= 1000000000000 { return false; }
    if !check_next_seq(st.last_seq, req_seq) { return false; }
    st.last_seq = req_seq;
    return true;
}

fn gate_charge_read(st: SessionGateState&) -> bool {
    let lim = if st.budget_limit < 0 || st.budget_limit > MAX_BUDGET_LIMIT { DEFAULT_BUDGET_LIMIT } else { st.budget_limit };
    let used = if st.budget_used < 0 { 0 } else if st.budget_used > lim { lim } else { st.budget_used };
    if !can_charge_budget(used, lim, 1) { return false; }
    st.budget_used = charge_budget(used, lim, 1);
    return true;
}

// Dry-run issues a single-use nonce bound to op_hash without mutating checkpoint.
fn gate_dry_run(st: SessionGateState&, op_hash: i64) -> i64 {
    if !gate_charge_read(st) { return 0; }
    let seq_c = if st.last_seq < 0 { 0 } else if st.last_seq > 1000000000 { 1000000000 } else { st.last_seq };
    let h_c = if op_hash < 0 { 0 } else if op_hash > 1000000000 { op_hash % 1000000000 } else { op_hash };
    let nonce = derive_nonce_id(seq_c, h_c);
    st.pending_nonce = nonce;
    st.pending_op_hash = h_c;
    st.pending_exp_seq = seq_c + NONCE_TTL_SEQS;
    st.checkpoint = next_checkpoint(st.checkpoint, false);
    return nonce;
}

// Invoke validates & consumes the single-use nonce, charges budget, and advances checkpoint on success.
fn gate_invoke(st: SessionGateState&, req_nonce: i64, op_hash: i64) -> i32 {
    let lim = if st.budget_limit < 0 || st.budget_limit > MAX_BUDGET_LIMIT { DEFAULT_BUDGET_LIMIT } else { st.budget_limit };
    let used = if st.budget_used < 0 { 0 } else if st.budget_used > lim { lim } else { st.budget_used };
    let h_c = if op_hash < 0 { 0 } else if op_hash > 1000000000 { op_hash % 1000000000 } else { op_hash };
    let cur_s = if st.last_seq < 0 { 0 } else { st.last_seq };
    let exp_s = if st.pending_exp_seq < 0 { 0 } else { st.pending_exp_seq };
    let denial = classify_invoke_denial(st.pending_nonce, req_nonce, st.pending_op_hash, h_c, cur_s, exp_s, used, lim, 1);
    if denial != DENY_NONE { return denial; }
    st.budget_used = charge_budget(used, lim, 1);
    st.pending_nonce = 0;
    st.pending_op_hash = 0;
    st.pending_exp_seq = 0;
    if st.checkpoint >= 0 && st.checkpoint < 1000000000000 {
        st.checkpoint = next_checkpoint(st.checkpoint, true);
    }
    return DENY_NONE;
}

fn gate_advance_clock(st: SessionGateState&, delta_ms: i64) -> i64 {
    let cur = if st.clock_ms < 0 { 0 } else if st.clock_ms > MAX_CLOCK_MS { MAX_CLOCK_MS } else { st.clock_ms };
    st.clock_ms = advance_clock_bounded(cur, delta_ms);
    return st.clock_ms;
}

fn denial_code_str(denial: i32) -> const u8[:] {
    if denial == DENY_BAD_SEQ { return "out_of_order_seq"; }
    if denial == DENY_BUDGET_EXCEEDED { return "session_budget_exceeded"; }
    if denial == DENY_INVALID_NONCE { return "invalid_or_consumed_nonce"; }
    if denial == DENY_EXPIRED_NONCE { return "expired_nonce"; }
    if denial == DENY_HASH_MISMATCH { return "op_hash_mismatch"; }
    return "ok";
}
