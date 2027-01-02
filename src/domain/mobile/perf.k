// Domain Layer (ZERO I/O): Mobile frame budgets and release-gate policy.
// The policy is kept pure so native K verification covers the performance
// thresholds used by the desktop preview and official simulator lanes.

namespace mobile_perf_ctx;

import std;

const FRAME_BUDGET_60HZ_US: i32 = 16700;
const FRAME_BUDGET_120HZ_US: i32 = 8300;
const HEADLESS_BUILD_P95_US: i32 = 8000;
const INPUT_PRESENT_P95_US: i32 = 50000;
const HOT_RELOAD_P95_MS: i32 = 500;
const COLD_START_P95_MS: i32 = 2000;
const SNAPSHOT_P95_MS: i32 = 100;

fn clamp_frame_budget_us(requested_us: i32, refresh_hz: i32) -> i32
    requires valid_refresh: refresh_hz == 60 || refresh_hz == 120
    ensures lower: result >= 1000
    ensures upper: result <= FRAME_BUDGET_60HZ_US
    ensures refresh_rule: (refresh_hz != 120 || result <= FRAME_BUDGET_120HZ_US)
{
    let default_budget = if refresh_hz == 120 { FRAME_BUDGET_120HZ_US } else { FRAME_BUDGET_60HZ_US };
    if requested_us < 1000 { return default_budget; }
    if refresh_hz == 120 && requested_us > FRAME_BUDGET_120HZ_US { return FRAME_BUDGET_120HZ_US; }
    if requested_us > FRAME_BUDGET_60HZ_US { return FRAME_BUDGET_60HZ_US; }
    return requested_us;
}

fn frame_budget_pass(p95_us: i32, max_us: i32, budget_us: i32) -> bool
    requires non_neg_p95: p95_us >= 0
    requires non_neg_max: max_us >= 0
    requires bounded_p95: p95_us <= 1000000000
    requires bounded_max: max_us <= 1000000000
    requires valid_budget: budget_us >= 1000 && budget_us <= FRAME_BUDGET_60HZ_US
    ensures exact: result == (p95_us <= budget_us && max_us <= budget_us * 2)
{
    return p95_us <= budget_us && max_us <= budget_us * 2;
}

fn input_present_budget_pass(p95_us: i32) -> bool
    requires non_neg: p95_us >= 0
    ensures exact: result == (p95_us <= INPUT_PRESENT_P95_US)
{
    return p95_us <= INPUT_PRESENT_P95_US;
}

fn latency_budget_pass(value_ms: i32, budget_ms: i32) -> bool
    requires non_neg_value: value_ms >= 0
    requires positive_budget: budget_ms > 0
    ensures exact: result == (value_ms <= budget_ms)
{
    return value_ms <= budget_ms;
}

fn live_release_gate(artifact_ok: bool, runtime_available: bool, live_smoke_ok: bool) -> bool
    ensures exact: result == (artifact_ok && runtime_available && live_smoke_ok)
{
    return artifact_ok && runtime_available && live_smoke_ok;
}
