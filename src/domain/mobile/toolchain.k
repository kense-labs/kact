// Domain Layer (ZERO I/O): Mobile Toolchain Validation, Target Classification,
// Hot-Reload Debounce/Backoff Policy, and iOS/Android Injection Guardrails.
// All pure policy functions are proved via K's native builtin SMT prover.

namespace mobile_toolchain_ctx;

import std;

const TARGET_INVALID: i32 = -1;
const TARGET_NATIVE: i32 = 0;
const TARGET_IOS_SIM: i32 = 1;
const TARGET_IOS_DEVICE: i32 = 2;
const TARGET_ANDROID_SO: i32 = 3;
const TARGET_ANDROID_APK: i32 = 4;
const TARGET_ANDROID_APK_RELEASE: i32 = 5;
const TARGET_ANDROID_AAB: i32 = 6;
const TARGET_IOS_SIM_UNIVERSAL: i32 = 7;
const TARGET_KNIX_ARM64: i32 = 8;
const TARGET_MACOS_IOS_HOST: i32 = 9;

const ENGINE_INVALID: i32 = -1;
const ENGINE_SIM: i32 = 0;
const ENGINE_KNIX: i32 = 1;
const ENGINE_KVMM_ANDROID: i32 = 2;
const ENGINE_KVMM_IOS: i32 = 3;
const ENGINE_MACOS_IOS: i32 = 4;
const ENGINE_K_NATIVE: i32 = 5;

fn is_valid_run_engine(e: i32) -> bool
    ensures exact: result == (e >= 0 && e <= 5)
{
    return e >= 0 && e <= 5;
}

fn parse_run_engine(s: const u8[:]) -> i32 {
    if s == "" || s == "sim" || s == "default" { return ENGINE_SIM; }
    if s == "knix" || s == "knix-arm64" { return ENGINE_KNIX; }
    if s == "kvmm" || s == "kvmm-android" { return ENGINE_KVMM_ANDROID; }
    if s == "kvmm-ios" || s == "ios-vphone" { return ENGINE_KVMM_IOS; }
    if s == "macos-ios" || s == "ios-fast" { return ENGINE_MACOS_IOS; }
    if s == "k-native" || s == "native-simulator" || s == "pure-k" || s == "k-sim" { return ENGINE_K_NATIVE; }
    return ENGINE_INVALID;
}

fn clamp_native_simulator_frames(frames: i32) -> i32
    ensures lower: result >= 1
    ensures upper: result <= 240
    ensures preserves: !(frames >= 1 && frames <= 240) || result == frames
{
    if frames <= 0 { return 1; }
    if frames > 240 { return 240; }
    return frames;
}

// --- Formally Verified Pure Domain Policies (Native K Builtin SMT) ---

fn is_ascii_alpha(c: i32) -> bool
    ensures exact: result == ((c >= 65 && c <= 90) || (c >= 97 && c <= 122))
{
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

fn is_ascii_alnum(c: i32) -> bool
    ensures exact: result == ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122))
{
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
}

fn is_safe_bundle_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 46 || c == 45 || c == 95
    )
{
    // Alnum + '.' (46) + '-' (45) + '_' (95) — prevents XML/plist/shell injection
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 46 || c == 45 || c == 95;
}

// Strict Apple RFC CFBundleIdentifier character class (NO '_' — prevents Apple Portal Error 35 in iloader/isideload).
fn is_safe_ios_bundle_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 46 || c == 45
    )
    ensures no_underscore: !result || c != 95
{
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 46 || c == 45;
}

fn is_safe_udid_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 45 || c == 58 || c == 46 || c == 95
    )
{
    // Alnum + '-' (45) + ':' (58 for adb tcpip serials) + '.' (46) + '_' (95)
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 45 || c == 58 || c == 46 || c == 95;
}

fn is_safe_url_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 58 || c == 47 || c == 45 || c == 95 || c == 46 || c == 63 || c == 61 || c == 38 || c == 37
    )
{
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 58 || c == 47 || c == 45 || c == 95 || c == 46 || c == 63 || c == 61 || c == 38 || c == 37;
}

fn is_valid_bundle_len(n: i32) -> bool
    ensures exact: result == (n >= 3 && n <= 128)
{
    return n >= 3 && n <= 128;
}

fn is_valid_udid_len(n: i32) -> bool
    ensures exact: result == (n >= 4 && n <= 64)
{
    return n >= 4 && n <= 64;
}

fn is_valid_url_len(n: i32) -> bool
    ensures exact: result == (n >= 4 && n <= 256)
{
    return n >= 4 && n <= 256;
}

fn is_valid_http_url_len(n: i32) -> bool
    ensures exact: result == (n >= 8 && n <= 2048)
{
    return n >= 8 && n <= 2048;
}

fn is_safe_header_char(c: i32) -> bool
    ensures exact: result == ((c >= 32 && c <= 126) || c == 9)
    ensures no_crlf: !result || (c != 10 && c != 13 && c != 0)
{
    return (c >= 32 && c <= 126) || c == 9;
}

fn is_safe_path_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 47 || c == 46 || c == 45 || c == 95 || c == 43
    )
    ensures no_shell_meta: !result || (c != 0 && c != 10 && c != 13 && c != 34 && c != 39 && c != 59 && c != 92 && c != 96 && c != 124)
{
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 47 || c == 46 || c == 45 || c == 95 || c == 43;
}

fn is_safe_http_char(c: i32) -> bool
    ensures exact: result == (c >= 33 && c <= 126)
    ensures no_ctrl_or_space: !result || (c > 32 && c != 127)
{
    return c >= 33 && c <= 126;
}

fn is_safe_version_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 46 || c == 45 || c == 95
    )
    ensures no_slash_or_ctrl: !result || (c != 47 && c != 92 && c != 0 && c != 10 && c != 13)
{
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 46 || c == 45 || c == 95;
}

fn is_valid_port_digits_len(n: i32) -> bool
    ensures exact: result == (n >= 1 && n <= 5)
{
    return n >= 1 && n <= 5;
}

fn is_png_magic(b0: i32, b1: i32, b2: i32, b3: i32, b4: i32, b5: i32, b6: i32, b7: i32) -> bool
    ensures exact: result == (
        b0 == 137 && b1 == 80 && b2 == 78 && b3 == 71 &&
        b4 == 13 && b5 == 10 && b6 == 26 && b7 == 10
    )
{
    return b0 == 137 && b1 == 80 && b2 == 78 && b3 == 71 &&
           b4 == 13 && b5 == 10 && b6 == 26 && b7 == 10;
}

fn hot_reload_should_fire(elapsed_ms: i32, debounce_ms: i32, app_state: i32, touch_active: bool) -> bool
    requires valid_elapsed: elapsed_ms >= 0 && elapsed_ms <= 86400000
    requires valid_debounce: debounce_ms >= 50 && debounce_ms <= 5000
    requires valid_state: app_state >= 0 && app_state <= 4
    ensures never_during_touch: !touch_active || !result
    ensures only_running_or_err: !result || (app_state == 2 || app_state == 4)
    ensures respects_debounce: !result || elapsed_ms >= debounce_ms
{
    if touch_active { return false; }
    if app_state != 2 && app_state != 4 { return false; }
    return elapsed_ms >= debounce_ms;
}

fn reload_backoff_ms(attempt: i32) -> i32
    requires non_neg: attempt >= 0 && attempt <= 100
    ensures lower: result >= 200
    ensures upper: result <= 5000
{
    if attempt <= 0 { return 200; }
    if attempt == 1 { return 400; }
    if attempt == 2 { return 800; }
    if attempt == 3 { return 1600; }
    if attempt == 4 { return 3200; }
    return 5000;
}

fn can_deploy_mobile_app(app_state: i32, artifact_ready: bool, target_online: bool) -> bool
    requires valid_state: app_state >= 0 && app_state <= 4
    ensures requires_artifact: artifact_ready || !result
    ensures requires_online: target_online || !result
    ensures never_while_building: !(app_state == 1 || app_state == 3) || !result
{
    if !artifact_ready || !target_online { return false; }
    if app_state == 1 || app_state == 3 { return false; }
    return true;
}

fn doctor_readiness_pct(has_k: i32, has_ios_sdk: i32, has_sim_rt: i32, has_ndk_or_zig: i32, has_adb: i32) -> i32
    requires bin_flags: has_k >= 0 && has_k <= 1 && has_ios_sdk >= 0 && has_ios_sdk <= 1 && has_sim_rt >= 0 && has_sim_rt <= 1 && has_ndk_or_zig >= 0 && has_ndk_or_zig <= 1 && has_adb >= 0 && has_adb <= 1
    ensures lower: result >= 0
    ensures upper: result <= 100
    ensures zero_without_k: has_k != 0 || result <= 70
{
    return has_k * 30 + has_ios_sdk * 25 + has_sim_rt * 15 + has_ndk_or_zig * 20 + has_adb * 10;
}

fn doctor_readiness_pct_bool(has_k: bool, has_ios_sdk: bool, has_sim_rt: bool, has_ndk_or_zig: bool, has_adb: bool) -> i32 {
    return doctor_readiness_pct(
        if has_k { 1 } else { 0 },
        if has_ios_sdk { 1 } else { 0 },
        if has_sim_rt { 1 } else { 0 },
        if has_ndk_or_zig { 1 } else { 0 },
        if has_adb { 1 } else { 0 },
    );
}

fn clamp_reload_port(port: i32) -> i32
    ensures lower: result >= 1024
    ensures upper: result <= 65535
    ensures preserves: !(port >= 1024 && port <= 65535) || result == port
{
    if port < 1024 { return 18890; }
    if port > 65535 { return 65535; }
    return port;
}

fn clamp_min_sdk(sdk: i32) -> i32
    ensures lower: result >= 21
    ensures upper: result <= 36
    ensures preserves: !(sdk >= 21 && sdk <= 36) || result == sdk
{
    if sdk < 21 { return 21; }
    if sdk > 36 { return 36; }
    return sdk;
}

// --- Pure String Validators (Fail-Closed Against Shell/XML/Plist Injection) ---

fn validate_bundle_id(s: const u8[:]) -> bool {
    if !is_valid_bundle_len(s.len as! i32) { return false; }
    if !is_ascii_alpha(s[0]) { return false; }
    var dots: i32 = 0;
    var prev_dot = false;
    for i in s.len {
        let ch: i32 = s[i];
        if !is_safe_bundle_char(ch) { return false; }
        if ch == 46 {
            if prev_dot || i + 1 == s.len { return false; }
            dots += 1;
            prev_dot = true;
        } else {
            prev_dot = false;
        }
    }
    return dots >= 1;
}

// Strict iOS CFBundleIdentifier validator (reverse-DNS, alphanumeric + '.' + '-', NO underscores).
fn validate_ios_bundle_id(s: const u8[:]) -> bool {
    if !is_valid_bundle_len(s.len as! i32) { return false; }
    if !is_ascii_alpha(s[0]) { return false; }
    var dots: i32 = 0;
    var prev_dot = false;
    for i in s.len {
        let ch: i32 = s[i];
        if !is_safe_ios_bundle_char(ch) { return false; }
        if ch == 46 {
            if prev_dot || i + 1 == s.len { return false; }
            dots += 1;
            prev_dot = true;
        } else {
            if prev_dot && !is_ascii_alnum(ch) { return false; }
            prev_dot = false;
        }
    }
    return dots >= 1 && s[s.len - 1] != '-';
}

fn ios_bundle_char(c: i32) -> i32
    ensures underscore_rule: (c == 95 && result == 45) || (c != 95 && result == c)
{
    if c == 95 { return 45; }
    return c;
}

fn validate_app_name(s: const u8[:]) -> bool {
    if s.len < 1 || s.len > 48 { return false; }
    if !is_ascii_alpha(s[0]) { return false; }
    for i in s.len {
        let ch: i32 = s[i];
        if !is_ascii_alnum(ch) && ch != 95 && ch != 45 { return false; }
    }
    return true;
}

fn validate_udid(s: const u8[:]) -> bool {
    if !is_valid_udid_len(s.len as! i32) { return false; }
    for i in s.len {
        if !is_safe_udid_char(s[i]) { return false; }
    }
    return true;
}

fn validate_deep_link(s: const u8[:]) -> bool {
    if !is_valid_url_len(s.len as! i32) { return false; }
    let colon = find(s, "://");
    if colon < 1 || colon > 24 { return false; }
    for i in colon {
        let ch: i32 = s[i];
        if !is_ascii_alnum(ch) && ch != 45 && ch != 46 { return false; }
    }
    for i in s.len {
        if !is_safe_url_char(s[i]) { return false; }
    }
    return true;
}

fn validate_http_url(s: const u8[:]) -> bool {
    if !is_valid_http_url_len(s.len as! i32) { return false; }
    if !starts_with(s, "http://") && !starts_with(s, "https://") { return false; }
    for i in s.len {
        if !is_safe_http_char(s[i]) { return false; }
    }
    return true;
}

fn validate_open_url(s: const u8[:]) -> bool {
    if !is_valid_http_url_len(s.len as! i32) && !(s.len >= 5 && s.len <= 2048) { return false; }
    for i in s.len {
        if !is_safe_http_char(s[i]) { return false; }
    }
    if starts_with(s, "https://") || starts_with(s, "http://") || starts_with(s, "mailto:") || starts_with(s, "tel:") {
        return true;
    }
    // Block dangerous schemes explicitly (`file:`, `javascript:`, `intent:`, `content:`, `data:`)
    if starts_with(s, "file:") || starts_with(s, "javascript:") || starts_with(s, "intent:") ||
       starts_with(s, "content:") || starts_with(s, "data:") {
        return false;
    }
    return validate_deep_link(s);
}

fn validate_header_safe(s: const u8[:]) -> bool {
    if s.len > 4096 { return false; }
    for i in s.len {
        if !is_safe_header_char(s[i]) { return false; }
    }
    return true;
}

fn validate_safe_png_out_path(s: const u8[:]) -> bool {
    if s.len < 5 || s.len > 255 { return false; }
    if !ends_with(s, ".png") { return false; }
    if find(s, "..") >= 0 { return false; }
    for i in s.len {
        if !is_safe_path_char(s[i]) { return false; }
    }
    if s[0] == '/' {
        if !starts_with(s, "/tmp/") && !starts_with(s, "/private/tmp/") && !starts_with(s, "/var/folders/") {
            return false;
        }
    }
    return true;
}

fn is_all_ascii_digits(s: const u8[:]) -> bool {
    if !is_valid_port_digits_len(s.len as! i32) { return false; }
    for i in s.len {
        let ch: i32 = s[i];
        if ch < 48 || ch > 57 { return false; }
    }
    return true;
}

fn is_loopback_host_valid(host: const u8[:]) -> bool {
    if host.len == 0 || host.len > 64 { return false; }
    var rest = host;
    if starts_with(host, "127.0.0.1") {
        rest = host[9..];
    } else if starts_with(host, "localhost") {
        rest = host[9..];
    } else if starts_with(host, "[::1]") {
        rest = host[5..];
    } else {
        return false;
    }
    if rest.len == 0 { return true; }
    if rest[0] != ':' { return false; }
    return is_all_ascii_digits(rest[1..]);
}

fn is_loopback_origin_valid(origin: const u8[:]) -> bool {
    if origin.len == 0 { return true; }
    if starts_with(origin, "http://") {
        return is_loopback_host_valid(origin[7..]);
    }
    if starts_with(origin, "https://") {
        return is_loopback_host_valid(origin[8..]);
    }
    return false;
}

fn sanitize_filename_segment(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    var prev_dot = false;
    for i in raw.len {
        if out.len >= 48 { break; }
        let ch: i32 = raw[i];
        if is_safe_version_char(ch) {
            if ch == 46 {
                if out.len == 0 || prev_dot { continue; }
                prev_dot = true;
                out.push('.');
            } else {
                prev_dot = false;
                out.push(raw[i]);
            }
        } else {
            prev_dot = false;
            out.push('_');
        }
    }
    if out.len == 0 { out.push('0'); }
}

fn has_png_magic(buf: const u8[:]) -> bool {
    if buf.len < 8 { return false; }
    return is_png_magic(buf[0], buf[1], buf[2], buf[3], buf[4], buf[5], buf[6], buf[7]);
}

fn parse_mobile_target(t: const u8[:]) -> i32 {
    if t == "" || t == "native" || t == "kui-sim" { return TARGET_NATIVE; }
    if t == "ios-sim" || t == "ios" { return TARGET_IOS_SIM; }
    if t == "ios-sim-universal" { return TARGET_IOS_SIM_UNIVERSAL; }
    if t == "ios-device" || t == "ipa" { return TARGET_IOS_DEVICE; }
    if t == "android-so" || t == "android" { return TARGET_ANDROID_SO; }
    if t == "android-apk" || t == "apk" { return TARGET_ANDROID_APK; }
    if t == "android-apk-release" || t == "apk-release" { return TARGET_ANDROID_APK_RELEASE; }
    if t == "android-aab" || t == "aab" { return TARGET_ANDROID_AAB; }
    if t == "knix-arm64" || t == "knix" { return TARGET_KNIX_ARM64; }
    if t == "macos-ios" || t == "ios-fast" { return TARGET_MACOS_IOS_HOST; }
    return TARGET_INVALID;
}
