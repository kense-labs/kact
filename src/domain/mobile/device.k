// Domain Layer (ZERO I/O): KUI + KGPUI Mobile Device Profiles, Safe-Area Geometry,
// Multi-Touch Gesture Policy, and Hot-Reload App Session FSM (Inspired by expo/exact).
// All policy functions carry native K `requires`/`ensures` contracts proved via `--solver builtin`.

namespace mobile_device_ctx;

import std;
import kboot_ddd;

const DEVICE_IPHONE_16_PRO: i32 = 0;
const DEVICE_IPHONE_SE: i32 = 1;
const DEVICE_IPAD_PRO_11: i32 = 2;
const DEVICE_PIXEL_9_PRO: i32 = 3;
const DEVICE_GALAXY_S25: i32 = 4;
const DEVICE_COUNT: i32 = 5;

const PLATFORM_IOS: i32 = 0;
const PLATFORM_ANDROID: i32 = 1;

const ORIENT_PORTRAIT: i32 = 0;
const ORIENT_LANDSCAPE: i32 = 1;

const SWIPE_NONE: i32 = 0;
const SWIPE_LEFT: i32 = 1;
const SWIPE_RIGHT: i32 = 2;
const SWIPE_UP: i32 = 3;
const SWIPE_DOWN: i32 = 4;

const APP_STOPPED: i32 = 0;
const APP_BUILDING: i32 = 1;
const APP_RUNNING: i32 = 2;
const APP_RELOADING: i32 = 3;
const APP_ERROR: i32 = 4;

const MOBILE_TARGET_KUI_SIM: i32 = 0;
const MOBILE_TARGET_IOS_SIM: i32 = 1;
const MOBILE_TARGET_IOS_DEVICE: i32 = 2;
const MOBILE_TARGET_ANDROID_APK: i32 = 3;

struct DeviceProfile {
    id: i32 = 0,
    slug: u8[..31] = "iphone-16-pro",
    name: u8[..47] = "iPhone 16 Pro",
    os_label: u8[..31] = "iOS 18.2",
    platform: i32 = 0, // PLATFORM_IOS / PLATFORM_ANDROID
    width_pt: i32 = 393,
    height_pt: i32 = 852,
    scale_x: i32 = 3,
    safe_top: i32 = 59,
    safe_bottom: i32 = 34,
    corner_radius: i32 = 44,
    has_dynamic_island: bool = true,
}

struct TouchGestureEvent {
    seq: i64 = 0,
    kind: u8[..15] = "tap", // tap / swipe / pinch / key / deep_link / rotate / reload
    x1: i32 = 0,
    y1: i32 = 0,
    x2: i32 = 0,
    y2: i32 = 0,
    scale_milli: i32 = 1000,
    detail: u8[..95] = "",
    ok: bool = true,
}

struct HostMobileDevice {
    platform: i32 = 0, // 0=iOS, 1=Android
    udid: u8[..63] = "",
    name: u8[..63] = "",
    runtime: u8[..47] = "",
    state: u8[..23] = "Shutdown", // Booted / Shutdown / device / offline
}

// --- Formally Verified Pure Domain Policies (Native K Builtin SMT) ---

fn clamp_device_idx(idx: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result < 5
    ensures preserves_valid: !(idx >= 0 && idx < 5) || result == idx
{
    if idx < 0 || idx >= 5 { return 0; }
    return idx;
}

fn clamp_orient(orient: i32) -> i32
    ensures binary: result == 0 || result == 1
    ensures preserves: !(orient == 0 || orient == 1) || result == orient
{
    if orient == 1 { return 1; }
    return 0;
}

fn effective_width(portrait_w: i32, portrait_h: i32, orient: i32) -> i32
    requires pos_dims: portrait_w >= 200 && portrait_w <= 2048 && portrait_h >= 200 && portrait_h <= 2048
    requires valid_orient: orient == 0 || orient == 1
    ensures portrait_rule: orient != 0 || result == portrait_w
    ensures landscape_rule: orient != 1 || result == portrait_h
    ensures bounded: result >= 200 && result <= 2048
{
    if orient == 1 { return portrait_h; }
    return portrait_w;
}

fn effective_height(portrait_w: i32, portrait_h: i32, orient: i32) -> i32
    requires pos_dims: portrait_w >= 200 && portrait_w <= 2048 && portrait_h >= 200 && portrait_h <= 2048
    requires valid_orient: orient == 0 || orient == 1
    ensures portrait_rule: orient != 0 || result == portrait_h
    ensures landscape_rule: orient != 1 || result == portrait_w
    ensures bounded: result >= 200 && result <= 2048
{
    if orient == 1 { return portrait_w; }
    return portrait_h;
}

fn clamp_keyboard_height(req: i32, eff_h: i32) -> i32
    requires valid_h: eff_h >= 200 && eff_h <= 2048
    ensures non_neg: result >= 0
    ensures at_most_half: result <= eff_h / 2
{
    if req <= 0 { return 0; }
    let cap = eff_h / 2;
    if req > cap { return cap; }
    return req;
}

fn content_height(eff_h: i32, safe_top: i32, safe_bottom: i32, kb_h: i32) -> i32
    requires valid_h: eff_h >= 200 && eff_h <= 2048
    requires valid_safe: safe_top >= 0 && safe_top <= 80 && safe_bottom >= 0 && safe_bottom <= 60
    requires valid_kb: kb_h >= 0 && kb_h <= eff_h / 2
    ensures positive: result >= 0
    ensures bounded: result <= eff_h
{
    let used = safe_top + safe_bottom + kb_h;
    if used >= eff_h { return 0; }
    return eff_h - used;
}

fn clamp_touch_coord(v: i32, limit: i32) -> i32
    requires valid_limit: limit >= 1 && limit <= 4096
    ensures lower: result >= 0
    ensures upper: result <= limit
{
    if v < 0 { return 0; }
    if v > limit { return limit; }
    return v;
}

fn classify_swipe_dir_mag(abs_dx: i32, abs_dy: i32, dx_neg: bool, dy_neg: bool, threshold: i32) -> i32
    requires non_neg: abs_dx >= 0 && abs_dx <= 4096 && abs_dy >= 0 && abs_dy <= 4096
    requires pos_thresh: threshold >= 1 && threshold <= 512
    ensures valid_dir: result >= 0 && result <= 4
    ensures none_when_small: !(abs_dx < threshold && abs_dy < threshold) || result == 0
    ensures horiz_rule: !(abs_dx >= threshold && abs_dx >= abs_dy) || (result == 1 || result == 2)
    ensures vert_rule: !(abs_dy >= threshold && abs_dy > abs_dx) || (result == 3 || result == 4)
{
    if abs_dx < threshold && abs_dy < threshold { return 0; }
    if abs_dx >= abs_dy {
        if dx_neg { return 1; }
        return 2;
    }
    if dy_neg { return 3; }
    return 4;
}

fn classify_swipe_dir(dx: i32, dy: i32, threshold: i32) -> i32 {
    let ax = if dx < 0 { 0 - dx } else { dx };
    let ay = if dy < 0 { 0 - dy } else { dy };
    let t = if threshold < 1 { 1 } else if threshold > 512 { 512 } else { threshold };
    return classify_swipe_dir_mag(if ax > 4096 { 4096 } else { ax }, if ay > 4096 { 4096 } else { ay }, dx < 0, dy < 0, t);
}

fn clamp_pinch_scale(scale_milli: i32) -> i32
    ensures lower: result >= 250
    ensures upper: result <= 4000
    ensures preserves: !(scale_milli >= 250 && scale_milli <= 4000) || result == scale_milli
{
    if scale_milli < 250 { return 250; }
    if scale_milli > 4000 { return 4000; }
    return scale_milli;
}

fn clamp_gesture_steps(steps: i32) -> i32
    ensures lower: result >= 2
    ensures upper: result <= 32
    ensures preserves: !(steps >= 2 && steps <= 32) || result == steps
{
    if steps < 2 { return 2; }
    if steps > 32 { return 32; }
    return steps;
}

fn can_app_transition(from_st: i32, to_st: i32) -> bool
    requires valid_states: from_st >= 0 && from_st <= 4 && to_st >= 0 && to_st <= 4
    ensures stopped_only_builds: from_st != 0 || result == (to_st == 1 || to_st == 0)
    ensures building_resolves: from_st != 1 || result == (to_st == 2 || to_st == 4 || to_st == 0)
    ensures reloading_resolves: from_st != 3 || result == (to_st == 2 || to_st == 4 || to_st == 0)
{
    if from_st == APP_STOPPED { return to_st == APP_BUILDING || to_st == APP_STOPPED; }
    if from_st == APP_BUILDING { return to_st == APP_RUNNING || to_st == APP_ERROR || to_st == APP_STOPPED; }
    if from_st == APP_RUNNING { return to_st == APP_RELOADING || to_st == APP_STOPPED || to_st == APP_ERROR; }
    if from_st == APP_RELOADING { return to_st == APP_RUNNING || to_st == APP_ERROR || to_st == APP_STOPPED; }
    return to_st == APP_BUILDING || to_st == APP_STOPPED;
}

fn next_reload_gen(cur_gen: i64) -> i64
    requires valid_gen: cur_gen >= 0 && cur_gen < 1000000000
    ensures strictly_monotonic: result == cur_gen + 1
    ensures positive: result >= 1
{
    return cur_gen + 1;
}

// --- Device Registry & Lookup Helpers ---

fn profile_for(idx: i32) -> DeviceProfile {
    let i = clamp_device_idx(idx);
    if i == DEVICE_IPHONE_SE {
        return DeviceProfile {
            id: DEVICE_IPHONE_SE,
            slug: "iphone-se",
            name: "iPhone SE (3rd gen)",
            os_label: "iOS 18.2",
            platform: PLATFORM_IOS,
            width_pt: 375,
            height_pt: 667,
            scale_x: 2,
            safe_top: 20,
            safe_bottom: 0,
            corner_radius: 16,
            has_dynamic_island: false,
        };
    }
    if i == DEVICE_IPAD_PRO_11 {
        return DeviceProfile {
            id: DEVICE_IPAD_PRO_11,
            slug: "ipad-pro-11",
            name: "iPad Pro 11\"",
            os_label: "iPadOS 18.2",
            platform: PLATFORM_IOS,
            width_pt: 834,
            height_pt: 1194,
            scale_x: 2,
            safe_top: 24,
            safe_bottom: 20,
            corner_radius: 26,
            has_dynamic_island: false,
        };
    }
    if i == DEVICE_PIXEL_9_PRO {
        return DeviceProfile {
            id: DEVICE_PIXEL_9_PRO,
            slug: "pixel-9-pro",
            name: "Pixel 9 Pro",
            os_label: "Android 15",
            platform: PLATFORM_ANDROID,
            width_pt: 412,
            height_pt: 915,
            scale_x: 3,
            safe_top: 48,
            safe_bottom: 24,
            corner_radius: 36,
            has_dynamic_island: false,
        };
    }
    if i == DEVICE_GALAXY_S25 {
        return DeviceProfile {
            id: DEVICE_GALAXY_S25,
            slug: "galaxy-s25",
            name: "Galaxy S25",
            os_label: "Android 15",
            platform: PLATFORM_ANDROID,
            width_pt: 384,
            height_pt: 854,
            scale_x: 3,
            safe_top: 40,
            safe_bottom: 24,
            corner_radius: 32,
            has_dynamic_island: false,
        };
    }
    return DeviceProfile {
        id: DEVICE_IPHONE_16_PRO,
        slug: "iphone-16-pro",
        name: "iPhone 16 Pro",
        os_label: "iOS 18.2",
        platform: PLATFORM_IOS,
        width_pt: 393,
        height_pt: 852,
        scale_x: 3,
        safe_top: 59,
        safe_bottom: 34,
        corner_radius: 44,
        has_dynamic_island: true,
    };
}

fn device_idx_from_slug(slug: const u8[:]) -> i32 {
    if slug == "iphone-16-pro" || slug == "iphone" || slug == "ios" { return DEVICE_IPHONE_16_PRO; }
    if slug == "iphone-se" || slug == "se" { return DEVICE_IPHONE_SE; }
    if slug == "ipad-pro-11" || slug == "ipad" { return DEVICE_IPAD_PRO_11; }
    if slug == "pixel-9-pro" || slug == "pixel" || slug == "android" { return DEVICE_PIXEL_9_PRO; }
    if slug == "galaxy-s25" || slug == "galaxy" { return DEVICE_GALAXY_S25; }
    return DEVICE_IPHONE_16_PRO;
}

fn app_state_name(st: i32) -> const u8[:] {
    if st == APP_BUILDING { return "building"; }
    if st == APP_RUNNING { return "running"; }
    if st == APP_RELOADING { return "reloading"; }
    if st == APP_ERROR { return "error"; }
    return "stopped";
}

fn swipe_dir_name(d: i32) -> const u8[:] {
    if d == SWIPE_LEFT { return "left"; }
    if d == SWIPE_RIGHT { return "right"; }
    if d == SWIPE_UP { return "up"; }
    if d == SWIPE_DOWN { return "down"; }
    return "none";
}
