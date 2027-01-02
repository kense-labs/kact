// Domain Layer (ZERO I/O): bounded deterministic mobile-agent replay trace.
// The trace stores committed MCP operations and the resulting logical frame hash.

namespace mobile_replay_ctx;

import std;

const MAX_REPLAY_EVENTS: i32 = 128;
const MAX_REPLAY_OP_BYTES: i32 = 63;
const MAX_REPLAY_ARG_BYTES: i32 = 255;

struct ReplayEvent {
    seq: i64 = 0,
    checkpoint: i64 = 0,
    clock_ms: i64 = 0,
    op: u8[..63] = "",
    arg: u8[..255] = "",
    ok: bool = false,
    frame_hash: i64 = 0,
}

struct ReplayTrace {
    events: ReplayEvent[..128] = [],
    rolling_hash: i64 = 0,
    dropped: i64 = 0,
}

fn clamp_replay_op_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 63
    ensures preserves: !(n >= 0 && n <= 63) || result == n
{
    if n < 0 { return 0; }
    if n > MAX_REPLAY_OP_BYTES { return MAX_REPLAY_OP_BYTES; }
    return n;
}

fn clamp_replay_arg_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 255
    ensures preserves: !(n >= 0 && n <= 255) || result == n
{
    if n < 0 { return 0; }
    if n > MAX_REPLAY_ARG_BYTES { return MAX_REPLAY_ARG_BYTES; }
    return n;
}

fn replay_hash_step(cur: i64, seq: i64, checkpoint: i64, clock_ms: i64,
                    op: const u8[:], arg: const u8[:], ok: bool, frame_hash: i64) -> i64 {
    var h = if cur <= 0 { 2166136261 } else { cur };
    h = ((h ^ seq) * 16777619) & 4294967295;
    h = ((h ^ checkpoint) * 16777619) & 4294967295;
    h = ((h ^ clock_ms) * 16777619) & 4294967295;
    h = ((h ^ (if ok { 1 } else { 0 })) * 16777619) & 4294967295;
    h = ((h ^ frame_hash) * 16777619) & 4294967295;
    for i in op.len { h = ((h ^ op[i]) * 16777619) & 4294967295; }
    h = ((h ^ 58) * 16777619) & 4294967295;
    for i in arg.len { h = ((h ^ arg[i]) * 16777619) & 4294967295; }
    return h;
}

fn append_event(trace: ReplayTrace&, seq: i64, checkpoint: i64, clock_ms: i64,
                op: const u8[:], arg: const u8[:], ok: bool, frame_hash: i64) {
    if trace.events.len >= MAX_REPLAY_EVENTS {
        var retained: ReplayEvent[>..] = [];
        for i in 1..trace.events.len { retained.push(trace.events[i]); }
        trace.events.clear();
        for i in retained.len { trace.events.push(retained[i]); }
        trace.dropped += 1;
    }
    let op_len = clamp_replay_op_len(op.len as! i32) as! i64;
    let arg_len = clamp_replay_arg_len(arg.len as! i32) as! i64;
    let op_c = op[..op_len];
    let arg_c = arg[..arg_len];
    trace.events.push(ReplayEvent {
        seq: if seq < 0 { 0 } else { seq },
        checkpoint: if checkpoint < 0 { 0 } else { checkpoint },
        clock_ms: if clock_ms < 0 { 0 } else { clock_ms },
        op: op_c,
        arg: arg_c,
        ok: ok,
        frame_hash: if frame_hash < 0 { 0 } else { frame_hash },
    });
    trace.rolling_hash = replay_hash_step(trace.rolling_hash, seq, checkpoint, clock_ms, op_c, arg_c, ok, frame_hash);
}

fn clear_trace(trace: ReplayTrace&) {
    trace.events.clear();
    trace.rolling_hash = 0;
    trace.dropped = 0;
}
