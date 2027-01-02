// Domain Layer (ZERO I/O): Cross-Platform Mobile Host Bridge Protocol (IME, Lifecycle,
// Back Navigation, Clipboard, Safe Area / Keyboard Insets, and Haptic Guardrails).
// All bounds, enum ranges, and layout-avoidance invariants are proved via Native K SMT.

namespace mobile_platform_ctx;

import std;

// App Lifecycle Events (Host -> K)
const LIFE_FOREGROUND: i32 = 1;
const LIFE_BACKGROUND: i32 = 2;
const LIFE_LOW_MEMORY: i32 = 3;
const LIFE_TERMINATING: i32 = 4;

// IME Events (Host -> K)
const IME_COMMIT_TEXT: i32 = 1;
const IME_SET_COMPOSING: i32 = 2;
const IME_DELETE_BACKWARD: i32 = 3;
const IME_ACTION_DONE: i32 = 4;
const IME_ACTION_SEND: i32 = 5;

// Platform Commands (K -> Host)
const PLAT_CMD_NONE: i32 = 0;
const PLAT_CMD_CLIPBOARD_SET: i32 = 1;
const PLAT_CMD_CLIPBOARD_GET: i32 = 2;
const PLAT_CMD_HAPTIC: i32 = 3;
const PLAT_CMD_OPEN_URL: i32 = 4;
const PLAT_CMD_SHOW_KEYBOARD: i32 = 5;
const PLAT_CMD_HIDE_KEYBOARD: i32 = 6;

const HAPTIC_LIGHT: i32 = 0;
const HAPTIC_MEDIUM: i32 = 1;
const HAPTIC_HEAVY: i32 = 2;
const HAPTIC_SELECTION: i32 = 3;

const MAX_IME_UTF8_BYTES: i32 = 4096;
const MAX_CLIPBOARD_BYTES: i32 = 16384;
const MAX_KEYBOARD_HEIGHT_PT: i32 = 1024;
const MAX_SAFE_INSET_PT: i32 = 256;

// --- Formally Verified Pure Domain Contracts (Native K Builtin SMT) ---

fn is_valid_lifecycle_event(ev: i32) -> bool
    ensures exact: result == (ev >= 1 && ev <= 4)
{
    return ev >= 1 && ev <= 4;
}

fn is_valid_ime_event(ev: i32) -> bool
    ensures exact: result == (ev >= 1 && ev <= 5)
{
    return ev >= 1 && ev <= 5;
}

fn is_valid_platform_cmd(cmd: i32) -> bool
    ensures exact: result == (cmd >= 0 && cmd <= 6)
{
    return cmd >= 0 && cmd <= 6;
}

fn clamp_haptic_style(style: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 3
    ensures preserves: !(style >= 0 && style <= 3) || result == style
{
    if style < 0 { return 0; }
    if style > 3 { return 3; }
    return style;
}

fn clamp_safe_inset(inset_pt: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 256
    ensures preserves: !(inset_pt >= 0 && inset_pt <= 256) || result == inset_pt
{
    if inset_pt < 0 { return 0; }
    if inset_pt > MAX_SAFE_INSET_PT { return MAX_SAFE_INSET_PT; }
    return inset_pt;
}

fn clamp_keyboard_height(kb_pt: i32, viewport_h: i32) -> i32
    requires valid_vh: viewport_h >= 160 && viewport_h <= 4096
    ensures non_neg: result >= 0
    ensures bounded_max: result <= 1024
    ensures leaves_content_room: result <= viewport_h - 80
{
    if kb_pt <= 0 { return 0; }
    var lim = viewport_h - 80;
    if lim > MAX_KEYBOARD_HEIGHT_PT { lim = MAX_KEYBOARD_HEIGHT_PT; }
    if kb_pt > lim { return lim; }
    return kb_pt;
}

fn effective_bottom_inset(safe_bottom: i32, keyboard_h: i32, viewport_h: i32) -> i32
    requires valid_sb: safe_bottom >= 0 && safe_bottom <= 256
    requires valid_vh: viewport_h >= 160 && viewport_h <= 4096
    ensures non_neg: result >= 0
    ensures covers_safe: result >= safe_bottom || result == viewport_h - 80
    ensures leaves_room: result <= viewport_h - 80
{
    let kb = clamp_keyboard_height(keyboard_h, viewport_h);
    let raw = if kb > safe_bottom { kb } else { safe_bottom };
    let cap = viewport_h - 80;
    return if raw > cap { cap } else { raw };
}

fn clamp_ime_utf8_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 4096
    ensures preserves: !(n >= 0 && n <= 4096) || result == n
{
    if n < 0 { return 0; }
    if n > MAX_IME_UTF8_BYTES { return MAX_IME_UTF8_BYTES; }
    return n;
}

fn clamp_clipboard_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 16384
    ensures preserves: !(n >= 0 && n <= 16384) || result == n
{
    if n < 0 { return 0; }
    if n > MAX_CLIPBOARD_BYTES { return MAX_CLIPBOARD_BYTES; }
    return n;
}

fn should_run_display_link(needs_tick: bool, app_in_foreground: bool, active_springs: i32) -> bool
    requires valid_springs: active_springs >= 0 && active_springs <= 64
    ensures paused_in_bg: app_in_foreground || !result
    ensures runs_when_needed: !(app_in_foreground && (needs_tick || active_springs > 0)) || result
{
    if !app_in_foreground { return false; }
    return needs_tick || active_springs > 0;
}
