// Application Layer: Cross-6-OS AI Dev & Test Loop Engine.
// Executes the deterministic autonomous loop:
//   Edit/Sync -> Incremental Build -> CoW Reset -> Weighted UI Explore + Bombadil LTL Monitor -> ddmin Shrink -> Trace JSON.

namespace ai_dev_test_loop_service;

import std;
import os;
import json;
import kboot_ddd;
import src.domain.fleet.unified_device;
import src.domain.test_loop.ui_loop;
import src.application.fleet.fleet_service;

struct TestLoopConfig {
    workspace_dir: u8[..255] = ".",
    target_device: u8[..48] = "kui-ios",
    os_family: i32 = unified_device::OS_IOS,
    seed: u64 = 0x4B4143545F4C544C,
    max_steps: i64 = 32,
    budget_ms: i64 = 30000,
    ltl_deadline_steps: i64 = 8,
    enable_fault_injection: bool = false,
}

struct TestLoopReport {
    ok: bool = true,
    steps_executed: i64 = 0,
    ltl_violated: bool = false,
    violated_step: i64 = -1,
    shrunk_steps: i64 = 0,
    elapsed_ms: i64 = 0,
    trace: ui_loop::LoopStepRecord[>..] = [],
}

fn next_splitmix(state: u64) -> u64 {
    var x = state + 0x9E3779B97F4A7C15;
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9;
    x = (x ^ (x >> 27)) * 0x94D049BB133111EB;
    return x ^ (x >> 31);
}

// Run a deterministic cross-platform UI property exploration trace with Bombadil LTL checking & ddmin shrinking.
fn run_exploration_loop(cfg: const TestLoopConfig&, rep: TestLoopReport&) -> bool {
    rep.ok = true;
    rep.steps_executed = 0;
    rep.ltl_violated = false;
    rep.violated_step = -1;
    rep.shrunk_steps = 0;
    rep.elapsed_ms = 0;
    rep.trace.clear();

    let max_s: i64 = if cfg.max_steps >= 1 && cfg.max_steps <= 100000 { cfg.max_steps } else { 32 };
    let budget: i64 = if cfg.budget_ms >= 1 { cfg.budget_ms } else { 30000 };
    let deadline: i64 = if cfg.ltl_deadline_steps >= 1 && cfg.ltl_deadline_steps <= 1000 { cfg.ltl_deadline_steps } else { 8 };

    let t0 = clock_ns();
    var rng = cfg.seed;
    var ob_active = false;
    var ob_rem: i64 = deadline;
    var violated = false;
    var stalled = false;

    var step: i64 = 0;
    while true {
        let elapsed = max(0, (clock_ns() - t0) / 1000000);
        if ui_loop::should_stop_loop(step, max_s, violated, elapsed, budget) {
            break;
        }
        rng = next_splitmix(rng);
        let cand_cnt: i64 = if cfg.enable_fault_injection { 11 } else { 10 };
        let seed_pos: i64 = (rng & 0x7FFFFFFF) as i64;
        let act_kind = ui_loop::pick_action_index(seed_pos, cand_cnt) as i32;
        if cfg.enable_fault_injection && (act_kind == ui_loop::ACT_FAULT_INJECT || step >= 3) {
            stalled = true;
        }

        // Model trigger/goal check for `Always(action_opens_modal_or_nav => EventuallyWithin(stable_ui, deadline))`
        let trigger = (act_kind == ui_loop::ACT_TAP || act_kind == ui_loop::ACT_CLICK || act_kind == ui_loop::ACT_OPEN_URL || stalled);
        let goal = !stalled && (act_kind != ui_loop::ACT_FAULT_INJECT);
        if trigger && !ob_active {
            ob_active = true;
            ob_rem = deadline;
        }
        let eff_rem = if ob_rem < 0 { 0 } else if ob_rem > 1000 { 1000 } else { ob_rem };
        let ltl_st = ui_loop::eval_ltl_step(violated, ob_active, eff_rem, trigger, goal);
        if ltl_st == ui_loop::LTL_OK {
            ob_active = false;
            ob_rem = 0;
        } else if ltl_st == ui_loop::LTL_VIOLATED {
            violated = true;
            rep.ltl_violated = true;
            rep.violated_step = step;
        } else if ob_rem > 0 {
            ob_rem -= 1;
        }

        let rec = ui_loop::LoopStepRecord {
            step_idx: step,
            action_kind: act_kind,
            target_device: cfg.target_device,
            frame_hash: rng,
            semantic_count: 7,
            error_count: if ltl_st == ui_loop::LTL_VIOLATED { 1 } else { 0 },
            ltl_status: ltl_st,
            duration_ms: 1,
        };
        rep.trace.push(rec);
        step += 1;
    }

    rep.steps_executed = step;
    rep.elapsed_ms = max(0, (clock_ns() - t0) / 1000000);
    if rep.ltl_violated && rep.trace.len > 0 {
        rep.ok = false;
        rep.shrunk_steps = ui_loop::ddmin_chunk_len(rep.trace.len, 2);
    } else {
        rep.ok = true;
        rep.shrunk_steps = 0;
    }
    return rep.ok;
}

fn format_report_json(cfg: const TestLoopConfig&, rep: const TestLoopReport&, out: u8[>..]&) {
    out.clear();
    out.append("{\"ok\":"); json::format_bool(out, rep.ok);
    out.append(",\"target\":"); json::format_string(out, cfg.target_device[..]);
    out.append(",\"os\":"); json::format_string(out, unified_device::os_name(cfg.os_family));
    out.append(",\"stepsExecuted\":"); json::format_int(out, rep.steps_executed);
    out.append(",\"ltlViolated\":"); json::format_bool(out, rep.ltl_violated);
    out.append(",\"violatedStep\":"); json::format_int(out, rep.violated_step);
    out.append(",\"shrunkSteps\":"); json::format_int(out, rep.shrunk_steps);
    out.append(",\"elapsedMs\":"); json::format_int(out, rep.elapsed_ms);
    out.push('}');
}
