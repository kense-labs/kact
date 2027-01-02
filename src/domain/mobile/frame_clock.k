// Domain Layer (ZERO I/O): Peach-Inspired Deterministic Mobile Frame Clock,
// Fixed-Point Spring & Scroll Momentum Physics, and Zero-GPU Idle Skip Policy.
// Every arithmetic bound, monotonicity invariant, and redraw-skip gate is proved by K's builtin SMT solver.

namespace mobile_frame_clock_ctx;

import std;

const SPRING_MAX_COORD: i32 = 100000;
const SPRING_MAX_VEL: i32 = 50000;
const MAX_CLOCK_DELTA_MS: i64 = 60000;
const MAX_CLOCK_MS: i64 = 3600000000;

struct MobileFrameClock {
    frame_no: i64 = 0,
    timestamp_ms: i64 = 0,
    last_frame_hash: i64 = 0,
    skipped_idle_frames: i64 = 0,
    active_springs: i32 = 0,
}

// --- Formally Verified Deterministic Frame Clock & Physics Contracts (Native K Builtin SMT) ---

fn clamp_dt_ms(dt_ms: i32) -> i32
    ensures lower: result >= 1
    ensures upper: result <= 50
    ensures preserves: !(dt_ms >= 1 && dt_ms <= 50) || result == dt_ms
{
    if dt_ms < 1 { return 1; }
    if dt_ms > 50 { return 50; }
    return dt_ms;
}

fn advance_frame_clock(ts_ms: i64, delta_ms: i64) -> i64
    requires valid_ts: ts_ms >= 0 && ts_ms <= 3600000000
    requires valid_delta: delta_ms >= 0 && delta_ms <= 60000
    ensures monotonic: result >= ts_ms
    ensures exact: result == ts_ms + delta_ms
    ensures bounded: result <= 3600060000
{
    return ts_ms + delta_ms;
}

fn next_frame_no(frame_no: i64) -> i64
    requires valid_frame: frame_no >= 0 && frame_no < 1000000000
    ensures strict_inc: result == frame_no + 1
    ensures positive: result >= 1
{
    return frame_no + 1;
}

fn clamp_scroll_offset(y: i32, max_y: i32) -> i32
    requires valid_max: max_y >= 0 && max_y <= 100000
    ensures non_neg: result >= 0
    ensures bounded: result <= max_y
    ensures preserves: !(y >= 0 && y <= max_y) || result == y
{
    if y < 0 { return 0; }
    if y > max_y { return max_y; }
    return y;
}

fn clamp_spring_coord(v: i32) -> i32
    ensures lower: result >= -100000
    ensures upper: result <= 100000
    ensures preserves: !(v >= -100000 && v <= 100000) || result == v
{
    if v < -100000 { return -100000; }
    if v > 100000 { return 100000; }
    return v;
}

fn clamp_spring_vel(v: i32) -> i32
    ensures lower: result >= -50000
    ensures upper: result <= 50000
    ensures preserves: !(v >= -50000 && v <= 50000) || result == v
{
    if v < -50000 { return -50000; }
    if v > 50000 { return 50000; }
    return v;
}

// Fixed-point 16ms critically-damped iOS/Android spring velocity integrator (units: milli-pt/frame).
// Linear in (pos, vel, target): v' = v + (target - pos)/5 - (v * 35)/100
fn step_spring_vel_16ms(pos: i32, vel: i32, target: i32) -> i32
    requires valid_pos: pos >= -100000 && pos <= 100000
    requires valid_vel: vel >= -50000 && vel <= 50000
    requires valid_tgt: target >= -100000 && target <= 100000
    ensures lower: result >= -50000
    ensures upper: result <= 50000
    ensures zero_at_rest: !(pos == target && vel == 0) || result == 0
{
    let pull = (target - pos) / 5;
    let damp = (vel * 35) / 100;
    let next_v = vel + pull - damp;
    return clamp_spring_vel(next_v);
}

// Fixed-point 16ms spring position step: snaps cleanly to target when within settling epsilon.
fn step_spring_pos_16ms(pos: i32, next_vel: i32, target: i32) -> i32
    requires valid_pos: pos >= -100000 && pos <= 100000
    requires valid_vel: next_vel >= -50000 && next_vel <= 50000
    requires valid_tgt: target >= -100000 && target <= 100000
    ensures lower: result >= -100000
    ensures upper: result <= 100000
    ensures settles_at_rest: !(pos == target && next_vel == 0) || result == target
{
    let sum = pos + next_vel;
    if sum < -100000 { return -100000; }
    if sum > 100000 { return 100000; }
    if sum >= target - 3 && sum <= target + 3 && next_vel >= -3 && next_vel <= 3 {
        return target;
    }
    return sum;
}

fn is_spring_settled(pos: i32, vel: i32, target: i32) -> bool
    requires valid_pos: pos >= -100000 && pos <= 100000
    requires valid_vel: vel >= -50000 && vel <= 50000
    requires valid_tgt: target >= -100000 && target <= 100000
    ensures rest_is_settled: !(pos == target && vel == 0) || result
{
    let diff = if target >= pos { target - pos } else { pos - target };
    let abs_v = if vel >= 0 { vel } else { -vel };
    return diff <= 3 && abs_v <= 3;
}

// Inertial scroll momentum decay (92% per 16ms frame, strict contraction toward 0, stops cleanly at |vel| <= 2).
fn decay_scroll_vel_16ms(vel: i32) -> i32
    requires valid_vel: vel >= -50000 && vel <= 50000
    ensures bounded_lo: result >= -50000
    ensures bounded_hi: result <= 50000
    ensures zero_stays_zero: vel != 0 || result == 0
    ensures pos_shrinks: vel <= 0 || (result >= 0 && result < vel)
    ensures neg_shrinks: vel >= 0 || (result <= 0 && result > vel)
{
    if vel >= -2 && vel <= 2 { return 0; }
    return (vel * 92) / 100;
}

// Peach-style Zero-GPU Idle Skip gate: skips redundant GPU rasterization iff frame hash is unchanged
// and no spring/scroll motion program is active.
fn should_skip_gpu_redraw(prev_hash: i64, curr_hash: i64, active_springs: i32, force_redraw: bool) -> bool
    requires non_neg_springs: active_springs >= 0 && active_springs <= 64
    ensures never_when_forced: !force_redraw || !result
    ensures never_when_animating: active_springs == 0 || !result
    ensures never_on_hash_change: (prev_hash == curr_hash && prev_hash != 0) || !result
    ensures skips_when_static: !(!force_redraw && active_springs == 0 && prev_hash != 0 && prev_hash == curr_hash) || result
{
    if force_redraw { return false; }
    if active_springs > 0 { return false; }
    if prev_hash == 0 || prev_hash != curr_hash { return false; }
    return true;
}

fn tick_frame_clock(c: MobileFrameClock&, delta_ms: i64, frame_hash: i64, force_redraw: bool) -> bool {
    let d = if delta_ms < 0 { 0 } else if delta_ms > MAX_CLOCK_DELTA_MS { MAX_CLOCK_DELTA_MS } else { delta_ms };
    if c.timestamp_ms >= 0 && c.timestamp_ms <= MAX_CLOCK_MS {
        c.timestamp_ms = advance_frame_clock(c.timestamp_ms, d);
    }
    if c.frame_no >= 0 && c.frame_no < 999999999 {
        c.frame_no = next_frame_no(c.frame_no);
    }
    let sp = if c.active_springs < 0 { 0 } else if c.active_springs > 64 { 64 } else { c.active_springs };
    let skip = should_skip_gpu_redraw(c.last_frame_hash, frame_hash, sp, force_redraw);
    if skip {
        c.skipped_idle_frames += 1;
        return false; // skipped GPU redraw!
    }
    c.last_frame_hash = frame_hash;
    return true; // GPU redraw required
}
