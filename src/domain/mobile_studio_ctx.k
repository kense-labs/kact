// Domain Layer (ZERO I/O): KMobile Studio Loopback URL Validation,
// Agent vs User Privilege Separation, Human Takeover Degrade Policy,
// Stale-Session Tracking, and Owned-Only Cleanup Rules.
// Formally verified via Native K Builtin SMT (`k verify --solver builtin --stats`).

namespace mobile_studio_ctx;

import std;
import kboot_ddd;

let DISPATCH_ALLOW: i32         = 0;
let DISPATCH_DENY_FORBIDDEN: i32 = 1;
let DISPATCH_PAUSED_MANUAL: i32 = 2;
let DISPATCH_REFRESH_STALE: i32 = 3;

let ERR_ACTION_NONE: i32            = 0;
let ERR_ACTION_PAUSE_MANUAL: i32    = 1;
let ERR_ACTION_INVALIDATE_STALE: i32 = 2;

let MAX_TRACKED_SESSIONS: i64 = 32;

struct DeviceSessionEntry {
    active: bool = false,
    target: u8[..63] = "",
    session_id: i64 = 0,
    owned: bool = false,
    manual_held: bool = false,
    stale: bool = false,
}

root struct StudioSessionCache {
    entries: DeviceSessionEntry[>..] = [],
}

// Validate loopback port range (non-privileged TCP ports 1024..65535).
fn valid_loopback_port(port: i32) -> bool
    ensures exact_port_range: result == (port >= 1024 && port <= 65535)
{
    return port >= 1024 && port <= 65535;
}

// Validate port parameter for `kact mobile studio --port`: 0 (auto) or 1024..65535.
fn valid_requested_port(port: i32) -> bool
    ensures exact_req_port: result == (port == 0 || (port >= 1024 && port <= 65535))
{
    return port == 0 || (port >= 1024 && port <= 65535);
}

// Enforce strictly increasing session IDs per device target.
fn should_accept_session_update(prev_session: i64, next_session: i64) -> bool
    ensures requires_positive: !result || next_session > 0
    ensures strictly_monotonic: !result || next_session > prev_session
    ensures exact_monotonic: result == (next_session > 0 && next_session > prev_session)
{
    return next_session > 0 && next_session > prev_session;
}

// Enforce owned-only cleanup: NEVER stop pre-existing host simulators (`owned == false`).
fn should_stop_on_cleanup(owned: bool, session_id: i64) -> bool
    ensures never_stop_unowned: owned || !result
    ensures requires_valid_session: !result || session_id > 0
    ensures exact_cleanup: result == (owned && session_id > 0)
{
    return owned && session_id > 0;
}

// Core agent dispatch gate:
// 1. Agent is ALWAYS forbidden from invoking user-only takeover controls (`take_over`/`hand_back`).
// 2. When a target is under human takeover (`manual_held`), write ops pause gracefully while read-only ops proceed.
// 3. When local session cache is marked stale, agent MUST refresh `sessions` before dispatching.
fn decide_agent_dispatch(is_forbidden: bool, is_read_only: bool, manual_held: bool, session_stale: bool) -> i32
    ensures forbidden_always_denied: !is_forbidden || result == DISPATCH_DENY_FORBIDDEN
    ensures stale_triggers_refresh: !(!is_forbidden && session_stale) || result == DISPATCH_REFRESH_STALE
    ensures manual_pauses_writes: !(!is_forbidden && !session_stale && manual_held && !is_read_only) || result == DISPATCH_PAUSED_MANUAL
    ensures manual_allows_reads: !(!is_forbidden && !session_stale && manual_held && is_read_only) || result == DISPATCH_ALLOW
    ensures valid_verdict: result >= 0 && result <= 3
{
    if is_forbidden { return DISPATCH_DENY_FORBIDDEN; }
    if session_stale { return DISPATCH_REFRESH_STALE; }
    if manual_held && !is_read_only { return DISPATCH_PAUSED_MANUAL; }
    return DISPATCH_ALLOW;
}

// Map error flags from KMobile Studio MCP responses to cache state transitions.
fn classify_error_action(is_manual_control: bool, is_stale_or_missing: bool) -> i32
    ensures stale_takes_priority: !is_stale_or_missing || result == ERR_ACTION_INVALIDATE_STALE
    ensures manual_pauses: !(!is_stale_or_missing && is_manual_control) || result == ERR_ACTION_PAUSE_MANUAL
    ensures none_when_clean: !(!is_stale_or_missing && !is_manual_control) || result == ERR_ACTION_NONE
{
    if is_stale_or_missing { return ERR_ACTION_INVALIDATE_STALE; }
    if is_manual_control { return ERR_ACTION_PAUSE_MANUAL; }
    return ERR_ACTION_NONE;
}

// Check if a tool name is user-only and forbidden for agents.
fn is_agent_forbidden_tool(tool: const u8[:]) -> bool {
    return tool == "take_over" || tool == "hand_back";
}

// Check if a tool is read-only (allowed even when a device is under human manual_control).
fn is_agent_read_only_tool(tool: const u8[:]) -> bool {
    return tool == "devices" || tool == "sessions" || tool == "activity" ||
           tool == "screenshot" || tool == "snapshot" || tool == "wait_for" ||
           tool == "wait_ready" || tool == "check_app" || tool == "logs" ||
           tool == "profile";
}

// Check if a tool requires a device target + monotonic session binding.
fn is_session_bound_tool(tool: const u8[:]) -> bool {
    if tool == "devices" || tool == "sessions" || tool == "activity" ||
       tool == "start_android" || tool == "start_ios" || tool == "start_native" ||
       tool == "start_group" {
        return false;
    }
    return tool.len > 0;
}

// Strict loopback URL validation: only allows `http://127.0.0.1:<port>...`,
// `http://localhost:<port>...`, or `http://[::1]:<port>...`, with valid non-privileged port,
// no credentials (`@`), no query token leakage (`token=`/`X-Studio-Token`), and no control bytes.
fn parse_loopback_url(url: const u8[:], port_out: i32&, path_out: u8[>..]&) -> bool {
    port_out = 0;
    path_out.clear();
    if url.len < 16 || url.len > 256 { return false; }
    for i in url.len {
        let c = url[i];
        if c <= 0x20 || c >= 0x7f || c == '@' || c == '\\' { return false; }
    }
    if find(url, "token=") >= 0 || find(url, "X-Studio-Token") >= 0 || find(url, "x-studio-token") >= 0 {
        return false;
    }
    if !starts_with(url, "http://") { return false; }
    let rest = url[7..];
    var host_len: i64 = 0;
    if starts_with(rest, "127.0.0.1:") {
        host_len = 10;
    } else if starts_with(rest, "localhost:") {
        host_len = 10;
    } else if starts_with(rest, "[::1]:") {
        host_len = 6;
    } else {
        return false;
    }
    let after_host = rest[host_len..];
    var slash: i64 = find(after_host, "/");
    let port_str = if slash >= 0 { after_host[..slash] } else { after_host };
    if port_str.len == 0 || port_str.len > 5 { return false; }
    for i in port_str.len {
        if port_str[i] < '0' || port_str[i] > '9' { return false; }
    }
    let pv, ok = parse_int(port_str);
    if !ok || !valid_loopback_port(pv as! i32) { return false; }
    port_out = pv as! i32;
    if slash >= 0 {
        let p = after_host[slash..];
        if find(p, "?") >= 0 || find(p, "#") >= 0 { return false; }
        path_out.append(p);
    } else {
        path_out.append("/");
    }
    return true;
}

fn is_loopback_url(url: const u8[:]) -> bool {
    var p: i32 = 0;
    var path: u8[>..] = [];
    return parse_loopback_url(url, p, path);
}

// Parse `kmobile studio` stdout line:
//   "KMobile Studio listening on http://127.0.0.1:<port>/ (loopback only)"
// and derive canonical loopback `studioUrl` and `mcpUrl`.
fn parse_studio_listening_line(line: const u8[:], port_out: i32&,
                               studio_url_out: u8[>..]&, mcp_url_out: u8[>..]&) -> bool {
    port_out = 0;
    studio_url_out.clear();
    mcp_url_out.clear();
    let idx = find(line, "http://127.0.0.1:");
    if idx < 0 { return false; }
    let tail = line[idx..];
    var end: i64 = 0;
    while end < tail.len && tail[end] > 0x20 && tail[end] != ')' && tail[end] != '"' && tail[end] != '\'' {
        end += 1;
    }
    let cand = tail[..end];
    var p: i32 = 0;
    var path: u8[>..] = [];
    if !parse_loopback_url(cand, p, path) { return false; }
    port_out = p;
    format(studio_url_out, "http://127.0.0.1:", p, "/");
    format(mcp_url_out, "http://127.0.0.1:", p, "/mcp");
    return true;
}

// Session cache helpers (pure domain state).
fn cache_find(cache: const StudioSessionCache&, target: const u8[:]) -> i64 {
    for i in cache.entries.len {
        if cache.entries[i].active && cache.entries[i].target[..] == target {
            return i;
        }
    }
    return -1;
}

fn cache_record_start(cache: StudioSessionCache&, target: const u8[:], session_id: i64, owned: bool) -> bool {
    if target.len == 0 || session_id <= 0 { return false; }
    let idx = cache_find(cache, target);
    if idx >= 0 {
        if !should_accept_session_update(cache.entries[idx].session_id, session_id) {
            return false;
        }
        cache.entries[idx].session_id = session_id;
        cache.entries[idx].owned = owned;
        cache.entries[idx].manual_held = false;
        cache.entries[idx].stale = false;
        return true;
    }
    if cache.entries.len >= MAX_TRACKED_SESSIONS { return false; }
    cache.entries.push(DeviceSessionEntry {
        active: true,
        target: kboot_ddd::clip(target, 63),
        session_id: session_id,
        owned: owned,
        manual_held: false,
        stale: false,
    });
    return true;
}

fn cache_sync_session(cache: StudioSessionCache&, target: const u8[:], session_id: i64, owned: bool, manual_held: bool) {
    if target.len == 0 || session_id <= 0 { return; }
    let idx = cache_find(cache, target);
    if idx >= 0 {
        if session_id >= cache.entries[idx].session_id {
            cache.entries[idx].session_id = session_id;
            cache.entries[idx].owned = owned;
            cache.entries[idx].manual_held = manual_held;
            cache.entries[idx].stale = false;
        }
        return;
    }
    if cache.entries.len < MAX_TRACKED_SESSIONS {
        cache.entries.push(DeviceSessionEntry {
            active: true,
            target: kboot_ddd::clip(target, 63),
            session_id: session_id,
            owned: owned,
            manual_held: manual_held,
            stale: false,
        });
    }
}

fn cache_mark_manual(cache: StudioSessionCache&, target: const u8[:], held: bool) {
    let idx = cache_find(cache, target);
    if idx >= 0 {
        cache.entries[idx].manual_held = held;
    } else if held && target.len > 0 && cache.entries.len < MAX_TRACKED_SESSIONS {
        cache.entries.push(DeviceSessionEntry {
            active: true,
            target: kboot_ddd::clip(target, 63),
            session_id: 0,
            owned: false,
            manual_held: true,
            stale: false,
        });
    }
}

fn cache_invalidate(cache: StudioSessionCache&, target: const u8[:]) {
    let idx = cache_find(cache, target);
    if idx >= 0 {
        cache.entries[idx].session_id = 0;
        cache.entries[idx].stale = true;
        cache.entries[idx].manual_held = false;
    }
}

fn cache_remove(cache: StudioSessionCache&, target: const u8[:]) {
    let idx = cache_find(cache, target);
    if idx >= 0 {
        cache.entries[idx].active = false;
        cache.entries[idx].session_id = 0;
        cache.entries[idx].manual_held = false;
        cache.entries[idx].stale = false;
    }
}

// Inspect cache and return dispatch decision for a tool call on `target`.
fn check_tool_dispatch(cache: const StudioSessionCache&, tool: const u8[:], target: const u8[:],
                       cached_session_out: i64&) -> i32 {
    cached_session_out = 0;
    let forb = is_agent_forbidden_tool(tool);
    let ro = is_agent_read_only_tool(tool);
    var held = false;
    var stale = false;
    if target.len > 0 && is_session_bound_tool(tool) {
        let idx = cache_find(cache, target);
        if idx >= 0 {
            cached_session_out = cache.entries[idx].session_id;
            held = cache.entries[idx].manual_held;
            stale = cache.entries[idx].stale;
        }
    }
    return decide_agent_dispatch(forb, ro, held, stale);
}

// Apply an MCP response error string (`manual_control`, `stale_session`, `session_not_found`) to cache.
fn apply_mcp_error(cache: StudioSessionCache&, target: const u8[:], err_code: const u8[:]) -> i32 {
    let is_manual = (err_code == "manual_control");
    let is_stale = (err_code == "stale_session" || err_code == "session_not_found");
    let act = classify_error_action(is_manual, is_stale);
    if target.len > 0 {
        if act == ERR_ACTION_INVALIDATE_STALE {
            cache_invalidate(cache, target);
        } else if act == ERR_ACTION_PAUSE_MANUAL {
            cache_mark_manual(cache, target, true);
        }
    }
    return act;
}
