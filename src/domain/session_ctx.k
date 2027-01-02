// Domain Layer (ZERO I/O): Session & UIResource State Machine (Tilt v1alpha1-equivalent)
// Pure state transitions with explicit generation counters so in-flight builds NEVER lose
// concurrent file changes (`pending_gen > active_gen => requeue`).

namespace session_ctx;

import std;
import json;
import kboot_ddd;
import .workspace_ctx;

// UpdateStatus (matches Tilt v1alpha1 UpdateStatus)
let UPD_NONE: i32        = 0;
let UPD_PENDING: i32     = 1;
let UPD_IN_PROGRESS: i32 = 2;
let UPD_OK: i32          = 3;
let UPD_ERROR: i32       = 4;

// RuntimeStatus (matches Tilt v1alpha1 RuntimeStatus)
let RT_NONE: i32           = 0;
let RT_PENDING: i32        = 1;
let RT_OK: i32             = 2;
let RT_ERROR: i32          = 3;
let RT_NOT_APPLICABLE: i32 = 4;

// CI Verdict
let CI_RUNNING: i32 = 0;
let CI_PASS: i32    = 1;
let CI_FAIL: i32    = 2;
let CI_TIMEOUT: i32 = 3;

struct ResourceState {
    name: u8[..63] = "",
    kind: i32 = 0, // workspace_ctx::RES_K8S | RES_LOCAL
    version: i64 = 1,
    update_status: i32 = 0,
    runtime_status: i32 = 0,
    disabled: bool = false,
    has_initialized: bool = false,
    // Monotonic dirty generation tracking (TLA+ DevReconcileLoop invariant: no lost change)
    pending_gen: i64 = 0,
    active_gen: i64 = 0,
    completed_gen: i64 = 0,
    force_full_rebuild: bool = false,
    build_count: i64 = 0,
    live_update_count: i64 = 0,
    last_build_mode: u8[..31] = "none", // none | full | live_update | local
    last_image_tag: u8[..255] = "",
    last_container_id: u8[..127] = "",
    last_pod_name: u8[..127] = "",
    last_pod_ip: u8[..63] = "",
    last_error: u8[..255] = "",
    hold_reason: u8[..127] = "",
    last_start_ms: i64 = 0,
    last_finish_ms: i64 = 0,
    last_duration_ms: i64 = 0,
    spec_json: u8[..4095] = "",
}

struct SessionState {
    workspace_name: u8[..63] = "kact-dev",
    mode: u8[..15] = "up", // up | ci
    started_at_ms: i64 = 0,
    global_gen: i64 = 0,
    kcl_path: u8[..255] = "kact.kcl",
    kcl_error: u8[..255] = "",
    arg_defs_json: u8[..4095] = "",
    active_builds: i32 = 0,
    shutting_down: bool = false,
}

fn update_status_str(st: i32) -> const u8[:] {
    if st == UPD_PENDING { return "pending"; }
    if st == UPD_IN_PROGRESS { return "in_progress"; }
    if st == UPD_OK { return "ok"; }
    if st == UPD_ERROR { return "error"; }
    return "none";
}

fn runtime_status_str(st: i32) -> const u8[:] {
    if st == RT_PENDING { return "pending"; }
    if st == RT_OK { return "ok"; }
    if st == RT_ERROR { return "error"; }
    if st == RT_NOT_APPLICABLE { return "not_applicable"; }
    return "none";
}

fn format_resource_spec_json(r: const workspace_ctx::DevResource&, one_shot: bool, declaration_order: i64, out: u8[>..]&) {
    out.clear();
    out.append("{\"ns\":"); json::format_string(out, if r.ns.len > 0 { r.ns[..] } else { "default" });
    out.append(",\"dir\":"); json::format_string(out, r.dir[..]);
    out.append(",\"readinessUrl\":"); json::format_string(out, r.readiness_url[..]);
    out.append(",\"triggerMode\":"); json::format_string(out, if r.trigger_mode == workspace_ctx::TRIGGER_MANUAL { "manual" } else { "auto" });
    out.append(",\"sidebar\":"); out.append(if r.sidebar { "true" } else { "false" });
    format(out, ",\"declarationOrder\":", declaration_order);
    out.append(",\"oneShot\":"); out.append(if one_shot { "true" } else { "false" });
    out.append(",\"labels\":[");
    for i in r.labels.len { if i > 0 { out.push(','); } json::format_string(out, r.labels[i][..]); }
    out.append("],\"resourceDeps\":[");
    for i in r.resource_deps.len { if i > 0 { out.push(','); } json::format_string(out, r.resource_deps[i][..]); }
    out.append("],\"links\":[");
    for i in r.links.len {
        if i > 0 { out.push(','); }
        out.append("{\"name\":"); json::format_string(out, r.links[i].name[..]);
        out.append(",\"url\":"); json::format_string(out, r.links[i].url[..]);
        out.push('}');
    }
    out.append("],\"portForwards\":[");
    for i in r.port_forwards.len {
        if i > 0 { out.push(','); }
        out.append("{\"host\":"); json::format_string(out, if r.port_forwards[i].host.len > 0 { r.port_forwards[i].host[..] } else { "127.0.0.1" });
        format(out, ",\"localPort\":", r.port_forwards[i].local_port, ",\"containerPort\":", r.port_forwards[i].container_port, "}");
    }
    out.append("],\"watchPaths\":[");
    for i in r.deps.len { if i > 0 { out.push(','); } json::format_string(out, r.deps[i][..]); }
    out.append("]}");
}

fn format_arg_defs_json(ws: const workspace_ctx::DevWorkspace&, out: u8[>..]&) {
    out.clear();
    out.push('[');
    for i in ws.arg_defs.len {
        if i > 0 { out.push(','); }
        out.append("{\"name\":"); json::format_string(out, ws.arg_defs[i].name[..]);
        out.append(",\"type\":"); json::format_string(out, ws.arg_defs[i].arg_type[..]);
        out.append(",\"default\":"); json::format_string(out, ws.arg_defs[i].default_val[..]);
        out.append(",\"usage\":"); json::format_string(out, ws.arg_defs[i].usage[..]);
        out.push('}');
    }
    out.push(']');
}

fn init_resource_states(ws: const workspace_ctx::DevWorkspace&, states: ResourceState[>..]&) {
    states.clear();
    var spec_buf: u8[>..] = [];
    for i in ws.resources.len {
        let r = ws.resources[i];
        let is_oneshot_local = (r.kind == workspace_ctx::RES_LOCAL && r.serve_cmd.len == 0);
        let init_rt = if is_oneshot_local { RT_NOT_APPLICABLE } else { RT_NONE };
        let init_upd = if r.auto_init { UPD_PENDING } else { UPD_NONE };
        let init_gen: i64 = if r.auto_init { 1 } else { 0 };
        format_resource_spec_json(r, is_oneshot_local, i, spec_buf);
        states.push(ResourceState {
            name: r.name,
            kind: r.kind,
            version: 1,
            update_status: init_upd,
            runtime_status: init_rt,
            disabled: false,
            has_initialized: false,
            pending_gen: init_gen,
            active_gen: 0,
            completed_gen: 0,
            force_full_rebuild: r.auto_init,
            spec_json: kboot_ddd::clip(spec_buf[..], 4095),
            ..
        });
    }
}

// Mark resource dirty on file change; NEVER drops an update if already IN_PROGRESS
fn mark_dirty(rs: ResourceState&, next_gen: i64, force_full: bool) {
    if rs.disabled { return; }
    if next_gen > rs.pending_gen {
        rs.pending_gen = next_gen;
    }
    if force_full {
        rs.force_full_rebuild = true;
    }
    if rs.update_status != UPD_IN_PROGRESS {
        rs.update_status = UPD_PENDING;
    }
    rs.version += 1;
}

// Explicit manual trigger (`kact trigger <name>` or Web UI Trigger button)
fn apply_trigger(rs: ResourceState&, next_gen: i64, force_full: bool) -> kboot_ddd::DomainError {
    if rs.disabled {
        return kboot_ddd::err_conflict("resource_disabled", str("cannot trigger disabled resource '", rs.name[..], "'")[..]);
    }
    rs.pending_gen = next_gen;
    if force_full || !rs.has_initialized {
        rs.force_full_rebuild = true;
    }
    if rs.update_status != UPD_IN_PROGRESS {
        rs.update_status = UPD_PENDING;
    }
    rs.hold_reason = "";
    rs.version += 1;
    return kboot_ddd::ok_err();
}

// Enable / Disable resource dynamically (`kact disable` / `kact enable`)
fn apply_disable(rs: ResourceState&, disable: bool, next_gen: i64) {
    if disable {
        rs.disabled = true;
        rs.update_status = UPD_NONE;
        rs.runtime_status = RT_NONE;
        rs.hold_reason = "disabled";
        rs.last_pod_name = "";
        rs.last_pod_ip = "";
        rs.last_container_id = "";
        rs.version += 1;
    } else if rs.disabled {
        rs.disabled = false;
        rs.hold_reason = "";
        rs.pending_gen = next_gen;
        rs.force_full_rebuild = true;
        rs.update_status = UPD_PENDING;
        rs.version += 1;
    }
}

fn begin_build(rs: ResourceState&, now_ms: i64) {
    rs.active_gen = rs.pending_gen;
    rs.update_status = UPD_IN_PROGRESS;
    rs.last_start_ms = now_ms;
    rs.last_error = "";
    rs.hold_reason = "";
    rs.version += 1;
}

fn needs_requeue_after_build(disabled: bool, pending_gen: i64, active_gen: i64) -> bool
    ensures disabled_never_requeues: !disabled || !result
    ensures exact_requeue: result == (!disabled && pending_gen > active_gen)
{
    return (!disabled) && (pending_gen > active_gen);
}

// Complete build/deploy/live-update; returns true if a newer file change arrived mid-build and must re-run
fn finish_build(rs: ResourceState&, ok: bool, is_live_update: bool, err_msg: const u8[:], now_ms: i64) -> bool {
    rs.completed_gen = rs.active_gen;
    rs.last_finish_ms = now_ms;
    rs.last_duration_ms = if now_ms >= rs.last_start_ms { now_ms - rs.last_start_ms } else { 0 };
    rs.build_count += 1;
    if ok {
        rs.has_initialized = true;
        rs.force_full_rebuild = false;
        if is_live_update {
            rs.live_update_count += 1;
            rs.last_build_mode = "live_update";
        } else if rs.kind == workspace_ctx::RES_LOCAL {
            rs.last_build_mode = "local";
        } else {
            rs.last_build_mode = "full";
        }
        rs.last_error = "";
    } else {
        rs.last_error = kboot_ddd::clip(err_msg, 255);
    }

    let needs_requeue = needs_requeue_after_build(rs.disabled, rs.pending_gen, rs.active_gen);
    if needs_requeue {
        rs.update_status = UPD_PENDING;
    } else {
        rs.update_status = if ok { UPD_OK } else { UPD_ERROR };
    }
    rs.version += 1;
    return needs_requeue;
}

fn is_ready_state(disabled: bool, update_status: i32, runtime_status: i32) -> bool
    ensures disabled_never_ready: !disabled || !result
    ensures requires_upd_ok: !result || update_status == UPD_OK
    ensures exact_ready: result == (!disabled && update_status == UPD_OK && (runtime_status == RT_NOT_APPLICABLE || runtime_status == RT_OK))
{
    if disabled { return false; }
    if update_status != UPD_OK { return false; }
    if runtime_status == RT_NOT_APPLICABLE { return true; }
    return runtime_status == RT_OK;
}

// Check whether a single resource satisfies downstream dependency readiness
fn is_resource_ready(rs: const ResourceState&) -> bool {
    return is_ready_state(rs.disabled, rs.update_status, rs.runtime_status);
}

// Pure overflow-safe command_sec -> ms conversion, clamped to [0, 2147483647].
fn clamp_command_ms(command_sec: i64) -> i64
    requires bounded_cmd: command_sec >= -2147483648 && command_sec <= 2147483647
    ensures non_negative_cap: result >= 0 && result <= 2147483647
    ensures non_positive_zero: !(command_sec <= 0) || result == 0
    ensures large_clamped: !(command_sec > 2147483) || result == 2147483647
    ensures exact_scaled: !(command_sec > 0 && command_sec <= 2147483) || result == command_sec * 1000
{
    if command_sec <= 0 { return 0; }
    if command_sec > 2147483 { return 2147483647; }
    return command_sec * 1000;
}

// Pure overflow-safe budget calculation in i64, clamped to [0, 2147483647].
fn compute_budget_ms(ci: bool, elapsed: i64, timeout: i64, limit: i64) -> i64
    requires valid_limit: limit >= 0 && limit <= 2147483647
    requires bounded_elapsed: elapsed >= -2147483648 && elapsed <= 1000000000000
    requires bounded_timeout: timeout >= -2147483648 && timeout <= 1000000000000
    ensures in_i32_range: result >= 0 && result <= 2147483647
    ensures expired_zero: !(ci && timeout > 0 && elapsed >= timeout) || result == 0
    ensures default_non_ci: !(!ci && limit == 0) || result == 120000
    ensures respects_limit: !(limit > 0) || result <= limit
{
    if !ci || timeout <= 0 {
        if limit > 0 { return limit; }
        return 120000;
    }
    if elapsed >= timeout { return 0; }
    let eff_elapsed: i64 = if elapsed > 0 { elapsed } else { 0 };
    let remaining = timeout - eff_elapsed;
    if limit > 0 && remaining > limit { return limit; }
    if remaining > 2147483647 { return 2147483647; }
    return remaining;
}

// A synchronous local build can use the remaining CI time. Zero means
// the session expired and no further resource should be launched.
fn local_budget_ms(ci: bool, elapsed: i64, timeout: i64, command_sec: i32 = 0) -> i32 {
    let limit = clamp_command_ms(command_sec);
    return compute_budget_ms(ci, elapsed, timeout, limit) as! i32;
}

// Evaluate `kact ci` terminal verdict across all auto_init enabled resources
fn evaluate_ci_verdict(ws: const workspace_ctx::DevWorkspace&, states: const ResourceState[:],
                       elapsed_ms: i64, timeout_ms: i64) -> i32 {
    if timeout_ms > 0 && elapsed_ms >= timeout_ms {
        return CI_TIMEOUT;
    }
    var all_ready = true;
    for i in ws.resources.len {
        if i >= states.len { return CI_RUNNING; }
        let r = ws.resources[i];
        let st = states[i];
        if st.disabled || !r.auto_init { continue; }
        if st.update_status == UPD_ERROR || st.runtime_status == RT_ERROR {
            return CI_FAIL;
        }
        if !is_resource_ready(st) {
            all_ready = false;
        }
    }
    return if all_ready { CI_PASS } else { CI_RUNNING };
}
