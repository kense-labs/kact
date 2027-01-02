// Domain Layer (ZERO I/O): Scheduling Policy, Glob Path Matching, and LiveUpdate vs FullRebuild Decision Engine.

namespace scheduler_ctx;

import std;
import kboot_ddd;
import .workspace_ctx;
import .session_ctx;

let DECISION_NONE: i32         = 0;
let DECISION_LIVE_UPDATE: i32  = 1;
let DECISION_FULL_REBUILD: i32 = 2;
let SLOT_UPD_PENDING: i32      = 1; // mirrors session_ctx::UPD_PENDING for native contract scope

root struct UpdateDecision {
    mode: i32 = 0, // DECISION_NONE | DECISION_LIVE_UPDATE | DECISION_FULL_REBUILD
    reason: u8[..127] = "",
    matched_sync_indices: i32[>..] = [],
    triggered_run_indices: i32[>..] = [],
}

// Normalize relative path: strip leading "./" and trailing "/"
fn norm_path(p: const u8[:]) -> const u8[:] {
    var s = trim(p);
    while starts_with(s, "./") { s = s[2..]; }
    while s.len > 1 && s[s.len - 1] == '/' { s = s[..s.len - 1]; }
    return s;
}

// Pure glob matcher supporting `*`, `?`, and `**` path wildcards
recursive fn glob_match_rec(pat: const u8[:], pi: i64, txt: const u8[:], ti: i64) -> bool {
    var p = pi;
    var t = ti;
    while p < pat.len {
        if p + 1 < pat.len && pat[p] == '*' && pat[p + 1] == '*' {
            var np = p + 2;
            if np < pat.len && pat[np] == '/' { np += 1; }
            if np >= pat.len { return true; }
            var k = t;
            while k <= txt.len {
                if glob_match_rec(pat, np, txt, k) { return true; }
                k += 1;
            }
            return false;
        }
        if pat[p] == '*' {
            let np = p + 1;
            var k = t;
            while k <= txt.len {
                if glob_match_rec(pat, np, txt, k) { return true; }
                if k < txt.len && txt[k] == '/' { break; }
                k += 1;
            }
            return false;
        }
        if t >= txt.len { return false; }
        if pat[p] == '?' || pat[p] == txt[t] {
            p += 1;
            t += 1;
        } else {
            return false;
        }
    }
    return t == txt.len;
}

// Check if `rel_path` matches a glob pattern OR directory prefix OR basename
fn path_matches_rule(rule_raw: const u8[:], path_raw: const u8[:]) -> bool {
    let rule = norm_path(rule_raw);
    let path = norm_path(path_raw);
    if rule.len == 0 || path.len == 0 { return false; }
    if path == rule { return true; }
    // Directory prefix match: rule="services/api/src" matches "services/api/src/main.go"
    if starts_with(path, rule) && path.len > rule.len && path[rule.len] == '/' { return true; }
    if glob_match_rec(rule, 0, path, 0) { return true; }
    // Basename match when rule has no '/'
    if find(rule, "/") < 0 {
        let sl = rfind(path, "/");
        let base = if sl >= 0 { path[sl + 1..] } else { path };
        if glob_match_rec(rule, 0, base, 0) { return true; }
    }
    return false;
}

fn is_path_ignored(ws: const workspace_ctx::DevWorkspace&, extra_ignores: const u8[..255][:], rel_path: const u8[:]) -> bool {
    for i in ws.ignores.len {
        if path_matches_rule(ws.ignores[i][..], rel_path) { return true; }
    }
    for i in extra_ignores.len {
        if path_matches_rule(extra_ignores[i][..], rel_path) { return true; }
    }
    return false;
}

// Classify a batch of changed relative file paths for an ImageSpec into NONE / LIVE_UPDATE / FULL_REBUILD
fn classify_image_changes(ws: const workspace_ctx::DevWorkspace&, img: const workspace_ctx::ImageSpec&,
                          changed_paths: const u8[..255][:], pod_running: bool,
                          has_initialized: bool, force_full: bool,
                          dec: UpdateDecision&) {
    dec.mode = DECISION_NONE;
    dec.reason = "";
    dec.matched_sync_indices.clear();
    dec.triggered_run_indices.clear();

    if force_full || !has_initialized {
        dec.mode = DECISION_FULL_REBUILD;
        dec.reason = if !has_initialized { "initial build" } else { "forced full rebuild" };
        return;
    }

    // Filter changed paths relevant to this image context / only / ignore rules
    let ctx_norm = norm_path(img.context[..]);
    var relevant: u8[..255][>..] = [];
    for i in changed_paths.len {
        let cp = norm_path(changed_paths[i][..]);
        if cp.len == 0 { continue; }
        if is_path_ignored(ws, img.ignore[..], cp) { continue; }
        // Must fall inside context (if context != ".")
        if ctx_norm.len > 0 && ctx_norm != "." {
            if !path_matches_rule(ctx_norm, cp) { continue; }
        }
        // If `only` is specified, path must match at least one `only` entry
        if img.only.len > 0 {
            var in_only = false;
            for oi in img.only.len {
                if path_matches_rule(img.only[oi][..], cp) { in_only = true; break; }
            }
            if !in_only { continue; }
        }
        relevant.push(kboot_ddd::clip(cp, 255));
    }

    if relevant.len == 0 {
        dec.mode = DECISION_NONE;
        dec.reason = "no relevant file changes";
        return;
    }

    if !img.live_update.enabled || img.live_update.syncs.len == 0 || !pod_running {
        dec.mode = DECISION_FULL_REBUILD;
        dec.reason = if !pod_running { "no running pod for live_update" } else { "live_update disabled" };
        return;
    }

    // Check fall_back_on rules first (any match forces full rebuild)
    for i in relevant.len {
        let p = relevant[i][..];
        for fi in img.live_update.fall_back_on.len {
            if path_matches_rule(img.live_update.fall_back_on[fi][..], p) {
                dec.mode = DECISION_FULL_REBUILD;
                dec.reason = kboot_ddd::clip(str("fall_back_on matched: ", p)[..], 127);
                return;
            }
        }
    }

    // Every relevant changed file must match at least one sync rule to stay in LiveUpdate fast path
    for i in relevant.len {
        let p = relevant[i][..];
        var matched_sync: i32 = -1;
        for si in img.live_update.syncs.len {
            if path_matches_rule(img.live_update.syncs[si].src[..], p) {
                matched_sync = si as! i32;
                break;
            }
        }
        if matched_sync < 0 {
            dec.mode = DECISION_FULL_REBUILD;
            dec.reason = kboot_ddd::clip(str("changed file outside live_update sync: ", p)[..], 127);
            dec.matched_sync_indices.clear();
            return;
        }
        var seen = false;
        for k in dec.matched_sync_indices.len {
            if dec.matched_sync_indices[k] == matched_sync { seen = true; break; }
        }
        if !seen { dec.matched_sync_indices.push(matched_sync); }
    }

    // Collect triggered `run` commands
    for ri in img.live_update.runs.len {
        let rr = img.live_update.runs[ri];
        var fire = (rr.triggers.len == 0);
        if !fire {
            for ti in rr.triggers.len {
                for pi in relevant.len {
                    if path_matches_rule(rr.triggers[ti][..], relevant[pi][..]) {
                        fire = true;
                        break;
                    }
                }
                if fire { break; }
            }
        }
        if fire {
            dec.triggered_run_indices.push(ri as! i32);
        }
    }

    dec.mode = should_live_update(has_initialized, force_full, img.live_update.enabled,
                                  img.live_update.syncs.len > 0, pod_running, false, true);
    dec.reason = "live_update sync fast path";
}

fn should_live_update(has_initialized: bool, force_full: bool, live_enabled: bool,
                      has_syncs: bool, pod_running: bool, hit_fallback: bool, all_synced: bool) -> i32
    ensures valid_mode: result == DECISION_LIVE_UPDATE || result == DECISION_FULL_REBUILD
    ensures fallback_forces_full: !(force_full || !has_initialized || hit_fallback || !all_synced || !live_enabled || !has_syncs || !pod_running) || result == DECISION_FULL_REBUILD
    ensures live_update_exact: (result == DECISION_LIVE_UPDATE) == (has_initialized && !force_full && live_enabled && has_syncs && pod_running && !hit_fallback && all_synced)
{
    if has_initialized && !force_full && live_enabled && has_syncs && pod_running && !hit_fallback && all_synced {
        return DECISION_LIVE_UPDATE;
    }
    return DECISION_FULL_REBUILD;
}

fn can_launch_slot(disabled: bool, update_status: i32, active_builds: i32, max_parallel: i32) -> bool
    ensures disabled_blocked: !disabled || !result
    ensures requires_pending: !result || update_status == SLOT_UPD_PENDING
    ensures respects_parallel_cap: !result || active_builds < max_parallel
{
    if disabled { return false; }
    if update_status != SLOT_UPD_PENDING { return false; }
    return active_builds < max_parallel;
}

// Decide whether resource `res_idx` is eligible to launch right now under DAG + concurrency + trigger policies
fn check_resource_runnable(ws: const workspace_ctx::DevWorkspace&, states: const session_ctx::ResourceState[:],
                           res_idx: i32, active_builds: i32, hold_out: u8[>..]&) -> bool {
    hold_out.clear();
    if res_idx < 0 || res_idx >= ws.resources.len || res_idx >= states.len { return false; }
    let r = ws.resources[res_idx];
    let st = states[res_idx];

    if !can_launch_slot(st.disabled, st.update_status, active_builds, ws.settings.max_parallel_updates) {
        if st.disabled {
            hold_out.append("disabled");
        } else if st.update_status == session_ctx::UPD_PENDING && active_builds >= ws.settings.max_parallel_updates {
            hold_out.append("waiting for build slot");
        }
        return false;
    }
    // Check all upstream resource_deps
    for di in r.resource_deps.len {
        let dep_name = r.resource_deps[di][..];
        let dep_idx = workspace_ctx::find_resource_idx(ws, dep_name);
        if dep_idx < 0 || dep_idx >= states.len { continue; }
        let dst = states[dep_idx];
        if dst.disabled {
            format(hold_out, "waiting on disabled dependency: ", dep_name);
            return false;
        }
        if !session_ctx::is_resource_ready(dst) {
            format(hold_out, "waiting on dependency: ", dep_name);
            return false;
        }
    }
    return true;
}

// Check if changed files affect a local_resource's `deps`
fn local_resource_affected(ws: const workspace_ctx::DevWorkspace&, res: const workspace_ctx::DevResource&,
                           changed_paths: const u8[..255][:]) -> bool {
    if res.deps.len == 0 { return false; }
    var empty_ign: u8[..255][>..] = [];
    for i in changed_paths.len {
        let cp = norm_path(changed_paths[i][..]);
        if cp.len == 0 || is_path_ignored(ws, empty_ign[..], cp) { continue; }
        for di in res.deps.len {
            if path_matches_rule(res.deps[di][..], cp) { return true; }
        }
    }
    return false;
}
