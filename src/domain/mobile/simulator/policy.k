// Decisions shared by Studio, CLI scenarios and the simulator MCP endpoint.
// All coordinates are zero-based in the current device's input space.
namespace simulator_policy;

import std;

const MAX_SESSIONS: i32 = 64;
const MAX_SESSION_ID: i64 = 2147483647;
const MAX_DIMENSION: i64 = 32768;
const HOLD_MS: i64 = 1800000;
const RESERVE_MIB: i64 = 1024;
const BOOTING: i64 = 1;
const LIVE: i64 = 2;
const STOPPING: i64 = 3;
const CLOSED: i64 = 4;

fn may_transition(state: i64, next: i64) -> bool
    ensures boot: state != BOOTING || result == (next == LIVE || next == STOPPING)
    ensures live: state != LIVE || result == (next == STOPPING)
    ensures cleanup: state != STOPPING || result == (next == CLOSED || next == LIVE)
    ensures terminal: (state >= BOOTING && state <= STOPPING) || !result
{
    if state == BOOTING { return next == LIVE || next == STOPPING; }
    if state == LIVE { return next == STOPPING; }
    if state == STOPPING { return next == CLOSED || next == LIVE; }
    return false;
}

// Never reuse an old session number, including at exhaustion.
nowrap fn next_session(previous: i64) -> i64
    requires valid: previous >= 0 && previous <= MAX_SESSION_ID
    ensures increases: previous == MAX_SESSION_ID || result == previous + 1
    ensures exhausted: previous != MAX_SESSION_ID || result == 0
    ensures range: result >= 0 && result <= MAX_SESSION_ID
{
    if previous == MAX_SESSION_ID { return 0; }
    return previous + 1;
}

fn accepts_call(state: i64, expected: i64, current: i64,
                agent: bool, writes: bool, held: bool, changed: bool) -> bool
    ensures live_session: !result || (state == LIVE && expected == current && current > 0)
    ensures manual_control: !(agent && writes && (held || changed)) || !result
    ensures passive_access: !(state == LIVE && current > 0 && expected == current && !writes) || result
    ensures owner_access: !(state == LIVE && current > 0 && expected == current && !agent) || result
    ensures normal_access: !(state == LIVE && current > 0 && expected == current && !held && !changed) || result
{
    if state != LIVE || current <= 0 || expected != current { return false; }
    return !agent || !writes || (!held && !changed);
}

nowrap fn hold_deadline(now_ms: i64) -> i64
    requires monotone_clock: now_ms >= 0 && now_ms <= 9223372036854
    ensures expires: result == now_ms + HOLD_MS
    ensures future: result > now_ms
{
    return now_ms + HOLD_MS;
}

fn is_held(now_ms: i64, until_ms: i64) -> bool
    requires monotone_clock: now_ms >= 0
    ensures active_only: result == (until_ms > now_ms)
    ensures released: until_ms != 0 || !result
{
    return now_ms < until_ms;
}

fn valid_point(x: i64, y: i64, width: i64, height: i64) -> bool
    ensures x_bounds: !result || (0 <= x && x < width && width <= MAX_DIMENSION)
    ensures y_bounds: !result || (0 <= y && y < height && height <= MAX_DIMENSION)
    ensures inside: !(x >= 0 && x < width && width <= MAX_DIMENSION && y >= 0 && y < height && height <= MAX_DIMENSION) || result
{
    return width <= MAX_DIMENSION && height <= MAX_DIMENSION && x >= 0 && y >= 0 && x < width && y < height;
}

nowrap fn center(start: i64, size: i64) -> i64
    requires visible: start >= 0 && start <= MAX_DIMENSION && size > 0 && size <= MAX_DIMENSION
    ensures inside: start <= result && result < start + size
    ensures midpoint: result == start + size / 2
{
    return start + size / 2;
}

// -1 means that the requested group exceeds the hard slot limit.
nowrap fn admission_cost(android: i64, ios: i64, native: i64) -> i64
    requires counts: android >= 0 && android <= 64 && ios >= 0 && ios <= 64 && native >= 0 && native <= 64
    ensures full: (android + ios + native <= MAX_SESSIONS) || result == -1
    ensures estimate: (android + ios + native > MAX_SESSIONS) || result == android * 2048 + ios * 1536 + native * 128
    ensures bounded: result >= -1 && result <= 131072
{
    if android + ios + native > MAX_SESSIONS { return -1; }
    return android * 2048 + ios * 1536 + native * 128;
}

nowrap fn fits(available_mib: i64, pending_mib: i64, needed_mib: i64) -> bool
    requires bounded_pending: pending_mib >= 0 && pending_mib <= 131072
    requires bounded_request: needed_mib >= -1 && needed_mib <= 131072
    ensures reserve: !result || available_mib >= pending_mib + needed_mib + RESERVE_MIB
    ensures invalid_group: needed_mib >= 0 || !result
    ensures accepts: !(needed_mib >= 0 && available_mib >= pending_mib + needed_mib + RESERVE_MIB) || result
{
    return needed_mib >= 0 && available_mib >= pending_mib + needed_mib + RESERVE_MIB;
}

// The emulator reserves consecutive console + ADB ports. Always allocate pairs.
nowrap fn console_port(index: i64) -> i64
    requires slot: index >= 0 && index < 64
    ensures exact: result == 5554 + index * 2
    ensures port_pair: result >= 5554 && result + 1 <= 5681
{
    return 5554 + index * 2;
}

fn valid_target(name: const u8[:]) -> bool
    ensures bounded: !result || (name.len > 0 && name.len <= 48)
{
    if name.len < 1 || name.len > 48 { return false; }
    var i: i64 = 0;
    while i < name.len
        invariant 0 <= i && i <= name.len
        decreases name.len - i
    {
        let c = name[i];
        if !(c >= 'a' && c <= 'z') && !(i > 0 && ((c >= '0' && c <= '9') || c == '_' || c == '-')) {
            return false;
        }
        i += 1;
    }
    return true;
}

// Agents may never claim or release human takeover locks.
fn may_manage_takeover(agent: bool) -> bool
    ensures user_only: result == !agent
{
    return !agent;
}

// Studio only listens on local loopback interfaces.
fn is_loopback_bind(host: const u8[:]) -> bool
    ensures loopback_len: !result || (host.len == 3 || host.len == 9)
{
    if host.len == 3 {
        return host[0] == ':' && host[1] == ':' && host[2] == '1';
    }
    if host.len != 9 { return false; }
    let v4 = host[0] == '1' && host[1] == '2' && host[2] == '7' &&
             host[3] == '.' && host[4] == '0' && host[5] == '.' &&
             host[6] == '0' && host[7] == '.' && host[8] == '1';
    let lh = host[0] == 'l' && host[1] == 'o' && host[2] == 'c' &&
             host[3] == 'a' && host[4] == 'l' && host[5] == 'h' &&
             host[6] == 'o' && host[7] == 's' && host[8] == 't';
    return v4 || lh;
}

// Accept ephemeral port 0 or unprivileged local ports 1024..65535.
fn valid_studio_port(port: i64) -> bool
    ensures range: result == (port == 0 || (port >= 1024 && port <= 65535))
{
    return port == 0 || (port >= 1024 && port <= 65535);
}

// Only reap simulator instances started by this Studio process.
fn should_reap_on_exit(owned: bool, state: i64) -> bool
    ensures owned_active: result == (owned && (state == BOOTING || state == LIVE))
{
    return owned && (state == BOOTING || state == LIVE);
}

// Reject any call targeting a closed or mismatched session number.
fn is_stale_session(expected: i64, current: i64) -> bool
    ensures mismatch: result == (current <= 0 || expected != current)
{
    return current <= 0 || expected != current;
}

const LOCALE_EN: i64 = 0;
const LOCALE_ZH_CN: i64 = 1;
const LOCALE_ZH_TW: i64 = 2;
const LOCALE_JA: i64 = 3;
const LOCALE_KO: i64 = 4;

// Constant-time comparison for the per-run loopback Studio user token.
fn constant_time_equal(a: const u8[:], b: const u8[:]) -> bool
    ensures same_len: !result || a.len == b.len
{
    if a.len != b.len || a.len == 0 { return false; }
    var diff: u8 = 0;
    var i: i64 = 0;
    while i < a.len
        invariant 0 <= i && i <= a.len
        decreases a.len - i
    {
        diff = diff | (a[i] ^ b[i]);
        i += 1;
    }
    return diff == 0;
}

// Resolve canonical UI locale code with strict priority and bounded range [0..4].
fn resolve_studio_locale(is_zh_tw: bool, is_zh: bool, is_ja: bool, is_ko: bool) -> i64
    ensures bounded: result >= LOCALE_EN && result <= LOCALE_KO
    ensures zh_tw_priority: !is_zh_tw || result == LOCALE_ZH_TW
    ensures zh_cn_match: !(!is_zh_tw && is_zh) || result == LOCALE_ZH_CN
    ensures ja_match: !(!is_zh_tw && !is_zh && is_ja) || result == LOCALE_JA
    ensures ko_match: !(!is_zh_tw && !is_zh && !is_ja && is_ko) || result == LOCALE_KO
    ensures fallback_en: !(!is_zh_tw && !is_zh && !is_ja && !is_ko) || result == LOCALE_EN
{
    if is_zh_tw { return LOCALE_ZH_TW; }
    if is_zh { return LOCALE_ZH_CN; }
    if is_ja { return LOCALE_JA; }
    if is_ko { return LOCALE_KO; }
    return LOCALE_EN;
}

fn lower_ascii(b: u8) -> u8 {
    return if b >= 'A' && b <= 'Z' { b + 32 } else { b };
}

fn has_ci_sub(hay: const u8[:], needle_lower: const u8[:]) -> bool {
    if needle_lower.len == 0 || hay.len < needle_lower.len { return false; }
    var i: i64 = 0;
    while i + needle_lower.len <= hay.len {
        var ok = true;
        var j: i64 = 0;
        while j < needle_lower.len {
            if lower_ascii(hay[i + j]) != needle_lower[j] { ok = false; break; }
            j += 1;
        }
        if ok { return true; }
        i += 1;
    }
    return false;
}

// Parse HTTP Accept-Language (e.g. "zh-CN,zh;q=0.9,en;q=0.8") or POSIX LANG/LC_ALL ("zh_CN.UTF-8").
// Returns -1 if no supported locale token is present so callers can fall back to the next source.
fn detect_locale_from_header(raw: const u8[:]) -> i64 {
    var pos: i64 = 0;
    while pos < raw.len {
        var end = pos;
        while end < raw.len && raw[end] != ',' { end += 1; }
        let seg = raw[pos..end];
        pos = end + 1;
        // Strip leading spaces and optional ";q=..."
        var s: i64 = 0;
        while s < seg.len && (seg[s] == ' ' || seg[s] == '\t') { s += 1; }
        var e = s;
        while e < seg.len && seg[e] != ';' && seg[e] != '.' && seg[e] != '@' && seg[e] != ' ' { e += 1; }
        if e - s < 2 { continue; }
        let tok = seg[s..e];
        let c0 = lower_ascii(tok[0]);
        let c1 = lower_ascii(tok[1]);
        if c0 == 'z' && c1 == 'h' {
            let is_tw = has_ci_sub(tok, "tw") || has_ci_sub(tok, "hk") || has_ci_sub(tok, "mo") || has_ci_sub(tok, "hant");
            return resolve_studio_locale(is_tw, true, false, false);
        }
        if c0 == 'j' && c1 == 'a' { return resolve_studio_locale(false, false, true, false); }
        if c0 == 'k' && c1 == 'o' { return resolve_studio_locale(false, false, false, true); }
        if c0 == 'e' && c1 == 'n' { return resolve_studio_locale(false, false, false, false); }
    }
    return -1;
}

fn locale_bcp47(code: i64) -> const u8[:] {
    if code == LOCALE_ZH_CN { return "zh-CN"; }
    if code == LOCALE_ZH_TW { return "zh-TW"; }
    if code == LOCALE_JA { return "ja"; }
    if code == LOCALE_KO { return "ko"; }
    return "en";
}
