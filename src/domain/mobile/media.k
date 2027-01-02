// Domain Layer (ZERO I/O): Native Mobile Media Picker, Voice Audio, Notifications,
// Runtime Permissions, and Legacy Android Keyboard Detection Guardrails.
// All bounds and state policies are proved via Native K Builtin SMT.

namespace mobile_media_ctx;

import std;

// Media picker request kinds
const MEDIA_PHOTO: i32 = 1;
const MEDIA_CAMERA: i32 = 2;
const MEDIA_FILE: i32 = 3;

// Runtime permission IDs
const PERM_CAMERA: i32 = 1;
const PERM_PHOTOS: i32 = 2;
const PERM_MICROPHONE: i32 = 3;
const PERM_NOTIFICATIONS: i32 = 4;

// Bounds
const AUDIO_MIN_RATE_HZ: i32 = 8000;
const AUDIO_MAX_RATE_HZ: i32 = 48000;
const AUDIO_MAX_SEC: i32 = 300;
const MAX_ATTACHMENT_BYTES: i64 = 52428800; // 50 MiB ceiling
const MAX_NOTIF_TITLE_BYTES: i32 = 128;
const MAX_NOTIF_BODY_BYTES: i32 = 512;

// --- Formally Verified Pure Domain Contracts (Native K Builtin SMT) ---

fn is_valid_media_kind(kind: i32) -> bool
    ensures exact: result == (kind >= 1 && kind <= 3)
{
    return kind >= 1 && kind <= 3;
}

fn is_valid_permission_id(perm_id: i32) -> bool
    ensures exact: result == (perm_id >= 1 && perm_id <= 4)
{
    return perm_id >= 1 && perm_id <= 4;
}

fn clamp_audio_sample_rate(hz: i32) -> i32
    ensures lower: result >= 8000
    ensures upper: result <= 48000
    ensures preserves: !(hz >= 8000 && hz <= 48000) || result == hz
{
    if hz < AUDIO_MIN_RATE_HZ { return AUDIO_MIN_RATE_HZ; }
    if hz > AUDIO_MAX_RATE_HZ { return AUDIO_MAX_RATE_HZ; }
    return hz;
}

fn clamp_audio_max_sec(sec: i32) -> i32
    ensures lower: result >= 1
    ensures upper: result <= 300
    ensures preserves: !(sec >= 1 && sec <= 300) || result == sec
{
    if sec < 1 { return 1; }
    if sec > AUDIO_MAX_SEC { return AUDIO_MAX_SEC; }
    return sec;
}

fn is_attachment_size_admissible(byte_len: i64) -> bool
    ensures exact: result == (byte_len >= 1 && byte_len <= 52428800)
{
    return byte_len >= 1 && byte_len <= MAX_ATTACHMENT_BYTES;
}

fn clamp_notif_title_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 128
    ensures preserves: !(n >= 0 && n <= 128) || result == n
{
    if n < 0 { return 0; }
    if n > MAX_NOTIF_TITLE_BYTES { return MAX_NOTIF_TITLE_BYTES; }
    return n;
}

fn clamp_notif_body_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 512
    ensures preserves: !(n >= 0 && n <= 512) || result == n
{
    if n < 0 { return 0; }
    if n > MAX_NOTIF_BODY_BYTES { return MAX_NOTIF_BODY_BYTES; }
    return n;
}

fn clamp_notif_id(id: i32) -> i32
    ensures positive: result >= 1
    ensures bounded: result <= 1000000
    ensures preserves: !(id >= 1 && id <= 1000000) || result == id
{
    if id < 1 { return 1; }
    if id > 1000000 { return 1000000; }
    return id;
}

// Legacy Android (API 21-29) soft keyboard height heuristic from root height & visible bottom.
// Returns 0 when obscured bottom height is < 15% of screen (navigation bar only), else bounded kb_pt.
fn detect_legacy_keyboard_pt(root_h_pt: i32, visible_bottom_pt: i32) -> i32
    requires valid_root: root_h_pt >= 160 && root_h_pt <= 4096
    requires valid_vis: visible_bottom_pt >= 0 && visible_bottom_pt <= root_h_pt
    ensures non_neg: result >= 0
    ensures leaves_content_room: result <= root_h_pt - 80
{
    let diff = root_h_pt - visible_bottom_pt;
    let thresh = (root_h_pt * 15) / 100;
    if diff <= thresh { return 0; }
    let cap = root_h_pt - 80;
    return if diff > cap { cap } else { diff };
}

fn is_safe_notif_byte(b: i32) -> bool
    ensures no_ctrl: !result || b >= 32
{
    return b >= 32;
}

fn sanitize_notif_text(raw: const u8[:], max_len: i32, out: u8[>..]&) {
    out.clear();
    let cap = if max_len < 0 { 0 } else if max_len > MAX_NOTIF_BODY_BYTES { MAX_NOTIF_BODY_BYTES } else { max_len };
    for i in raw.len {
        if (out.len as! i32) >= cap { break; }
        let b = raw[i];
        let bi: i32 = b;
        if bi >= 128 || is_safe_notif_byte(bi) {
            out.push(b);
        } else if b == '\n' || b == '\t' {
            out.push(' ');
        }
    }
}
