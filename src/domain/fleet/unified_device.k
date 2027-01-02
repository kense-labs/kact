// Domain Layer (ZERO I/O): Unified 6-OS Device & VM Aggregate Policy.
// Covers Windows, macOS, Linux, openKylin, Android, and iOS under one formal state machine:
// monotonic session IDs, agent/human Take Over authority separation, host/guest compatibility,
// OS box export compliance, and owned-only cleanup guarantees.

namespace unified_device;

import std;

const OS_WINDOWS:   i32 = 0;
const OS_MACOS:     i32 = 1;
const OS_LINUX:     i32 = 2;
const OS_OPENKYLIN: i32 = 3;
const OS_ANDROID:   i32 = 4;
const OS_IOS:       i32 = 5;
const OS_COUNT:     i32 = 6;

const ENGINE_HVF:       i32 = 0;
const ENGINE_VZ_DARWIN: i32 = 1;
const ENGINE_KVM:       i32 = 2;
const ENGINE_WHPX:      i32 = 3;
const ENGINE_KNIX:      i32 = 4;
const ENGINE_K_NATIVE:  i32 = 5;
const ENGINE_SIMCTL:    i32 = 6;
const ENGINE_ADB_EMU:   i32 = 7;
const ENGINE_COUNT:     i32 = 8;

const STATE_STOPPED:  i32 = 0;
const STATE_BOOTING:  i32 = 1;
const STATE_LIVE:     i32 = 2;
const STATE_PARKED:   i32 = 3;
const STATE_STOPPING: i32 = 4;

const AUTH_ALLOW:               i32 = 0;
const AUTH_ERR_FORBIDDEN_AGENT: i32 = 1;
const AUTH_ERR_MANUAL_CONTROL:  i32 = 2;
const AUTH_ERR_STALE_SESSION:   i32 = 3;

const MAX_SESSION_ID: i64 = 2147483647;

struct DeviceSession {
    id: u8[..48] = "",
    os_family: i32 = OS_LINUX,
    engine: i32 = ENGINE_HVF,
    state: i32 = STATE_STOPPED,
    session_id: i64 = 0,
    owned: bool = true,
    held_by_human: bool = false,
    ram_mib: i32 = 1024,
    width_px: i32 = 1280,
    height_px: i32 = 720,
    frame_ring_key: u8[..128] = "",
    worker_pid: i64 = 0,
    snapshot_ready: bool = false,
}

fn is_valid_os(os_id: i32) -> bool
    ensures exact: result == (os_id >= 0 && os_id < 6)
{
    return os_id >= OS_WINDOWS && os_id < OS_COUNT;
}

fn is_valid_engine(engine: i32) -> bool
    ensures exact: result == (engine >= 0 && engine < 8)
{
    return engine >= ENGINE_HVF && engine < ENGINE_COUNT;
}

fn is_valid_state(st: i32) -> bool
    ensures exact: result == (st >= 0 && st <= 4)
{
    return st >= STATE_STOPPED && st <= STATE_STOPPING;
}

fn may_transition(cur: i32, nxt: i32) -> bool
    ensures from_stopped: cur != 0 || result == (nxt == 1)
    ensures from_booting: cur != 1 || result == (nxt == 2 || nxt == 4)
    ensures from_live: cur != 2 || result == (nxt == 3 || nxt == 4)
    ensures from_parked: cur != 3 || result == (nxt == 2 || nxt == 4)
    ensures from_stopping: cur != 4 || result == (nxt == 0)
    ensures invalid_cur: (cur >= 0 && cur <= 4) || !result
{
    if cur == STATE_STOPPED { return nxt == STATE_BOOTING; }
    if cur == STATE_BOOTING { return nxt == STATE_LIVE || nxt == STATE_STOPPING; }
    if cur == STATE_LIVE { return nxt == STATE_PARKED || nxt == STATE_STOPPING; }
    if cur == STATE_PARKED { return nxt == STATE_LIVE || nxt == STATE_STOPPING; }
    if cur == STATE_STOPPING { return nxt == STATE_STOPPED; }
    return false;
}

// Monotonic session ID allocation; returns 0 on exhaustion so stale IDs can never be reused.
fn next_session_id(prev: i64) -> i64
    requires non_neg: prev >= 0 && prev <= 2147483647
    ensures monotonic_or_exhausted: (prev == 2147483647 && result == 0) || (prev < 2147483647 && result == prev + 1)
    ensures never_repeats_prev: result != prev || prev == 0
{
    if prev >= MAX_SESSION_ID { return 0; }
    return prev + 1;
}

// Licensing & compliance hard guardrail: Windows and macOS boxes can never be exported.
fn can_export_os_box(os_id: i32) -> bool
    requires valid: os_id >= 0 && os_id < 6
    ensures no_windows_export: os_id != 0 || !result
    ensures no_macos_export: os_id != 1 || !result
    ensures open_os_allowed: (os_id != 2 && os_id != 3) || result
{
    return os_id == OS_LINUX || os_id == OS_OPENKYLIN;
}

// Host-to-engine & guest-OS matrix admissibility (Zero QEMU).
fn can_run_on_host(host_os: i32, guest_os: i32, engine: i32) -> bool
    requires valid_host: host_os == 0 || host_os == 1 || host_os == 2 || host_os == 3
    requires valid_guest: guest_os >= 0 && guest_os < 6
    requires valid_engine: engine >= 0 && engine < 8
    ensures macos_guest_apple_only: guest_os != 1 || !result || (host_os == 1 && engine == 1)
    ensures hvf_darwin_only: engine != 0 || !result || host_os == 1
    ensures vz_darwin_only: engine != 1 || !result || (host_os == 1 && guest_os == 1)
    ensures kvm_linux_only: engine != 2 || !result || (host_os == 2 || host_os == 3)
    ensures whpx_win_only: engine != 3 || !result || host_os == 0
    ensures simctl_darwin_ios: engine != 6 || !result || (host_os == 1 && guest_os == 5)
{
    if engine == ENGINE_VZ_DARWIN {
        return host_os == OS_MACOS && guest_os == OS_MACOS;
    }
    if guest_os == OS_MACOS {
        return false;
    }
    if engine == ENGINE_HVF {
        return host_os == OS_MACOS;
    }
    if engine == ENGINE_KVM {
        return host_os == OS_LINUX || host_os == OS_OPENKYLIN;
    }
    if engine == ENGINE_WHPX {
        return host_os == OS_WINDOWS;
    }
    if engine == ENGINE_SIMCTL {
        return host_os == OS_MACOS && guest_os == OS_IOS;
    }
    if engine == ENGINE_K_NATIVE {
        return guest_os == OS_ANDROID || guest_os == OS_IOS;
    }
    if engine == ENGINE_ADB_EMU {
        return guest_os == OS_ANDROID;
    }
    if engine == ENGINE_KNIX {
        return guest_os == OS_LINUX || guest_os == OS_OPENKYLIN;
    }
    return false;
}

// Unified authority + Take Over + stale-session gate for every device/VM operation.
fn authorize_device_op(is_agent: bool, is_write: bool, is_takeover_mgmt: bool,
                       held_by_human: bool, expected_session: i64, current_session: i64) -> i32
    requires valid_sessions: expected_session >= 0 && current_session >= 0
    ensures valid_code: result >= 0 && result <= 3
    ensures agent_cannot_manage_takeover: !(is_agent && is_takeover_mgmt) || result == 1
    ensures stale_always_blocked: !(current_session == 0 || expected_session != current_session) || (is_agent && is_takeover_mgmt) || result == 3
    ensures human_hold_blocks_agent_write: !(is_agent && is_write && !is_takeover_mgmt && held_by_human && current_session > 0 && expected_session == current_session) || result == 2
    ensures agent_read_allowed_during_hold: !(is_agent && !is_write && !is_takeover_mgmt && held_by_human && current_session > 0 && expected_session == current_session) || result == 0
    ensures user_allowed_on_fresh: !(!is_agent && current_session > 0 && expected_session == current_session) || result == 0
{
    if is_agent && is_takeover_mgmt {
        return AUTH_ERR_FORBIDDEN_AGENT;
    }
    if current_session == 0 || expected_session != current_session {
        return AUTH_ERR_STALE_SESSION;
    }
    if is_agent && is_write && held_by_human {
        return AUTH_ERR_MANUAL_CONTROL;
    }
    return AUTH_ALLOW;
}

// Owned-only shutdown invariant: host pre-existing simulators/VMs (owned == false) are never stopped.
fn should_cleanup_on_exit(owned: bool, state: i32) -> bool
    requires valid_state: state >= 0 && state <= 4
    ensures never_reap_unowned: owned || !result
    ensures active_owned_reaped: !(owned && (state == 1 || state == 2 || state == 3)) || result
    ensures stopped_not_reaped: !(state == 0 || state == 4) || !result
{
    return owned && (state == STATE_BOOTING || state == STATE_LIVE || state == STATE_PARKED);
}

fn os_name(os_id: i32) -> const u8[:] {
    if os_id == OS_WINDOWS { return "windows"; }
    if os_id == OS_MACOS { return "macos"; }
    if os_id == OS_LINUX { return "linux"; }
    if os_id == OS_OPENKYLIN { return "openkylin"; }
    if os_id == OS_ANDROID { return "android"; }
    if os_id == OS_IOS { return "ios"; }
    return "unknown";
}

fn parse_os_name(s: const u8[:]) -> i32 {
    if s == "windows" || s == "win11" || s == "windows-arm64" || s == "windows-x64" { return OS_WINDOWS; }
    if s == "macos" || s == "darwin" || s == "macos-arm64" { return OS_MACOS; }
    if s == "linux" || s == "ubuntu" || s == "debian" || s == "alpine" { return OS_LINUX; }
    if s == "openkylin" || s == "kylin" { return OS_OPENKYLIN; }
    if s == "android" || s == "android-gki" { return OS_ANDROID; }
    if s == "ios" || s == "ios-vphone" || s == "iphone" { return OS_IOS; }
    return -1;
}
