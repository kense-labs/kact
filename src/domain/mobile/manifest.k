// Domain Layer (ZERO I/O): Declarative `kmobile.kcl` App Manifest Parser & Validators.
// Replaces hardcoded versions, ABIs, icons, and permission descriptions across Android & iOS
// builds with fail-closed validation against XML/Plist/Gradle/shell injection.

namespace mobile_manifest_ctx;

import std;
import kboot_ddd;
import .toolchain;

const MAX_VERSION_CODE: i32 = 2100000000;
const ABI_ARM64_V8A: i32 = 1;
const ABI_ARMEABI_V7A: i32 = 2;
const ABI_X86_64: i32 = 4;

struct MobileAppManifest {
    loaded: bool = false,
    name: u8[..48] = "kmobile_app",
    bundle_id: u8[..127] = "dev.kense.mobile",
    entry: u8[..127] = "app.k",
    version_name: u8[..31] = "1.0.0",
    version_code: i32 = 1,
    icon_path: u8[..255] = "",
    url_scheme: u8[..31] = "kmobile",
    android_min_sdk: i32 = 26,
    android_target_sdk: i32 = 35,
    android_abi_mask: i32 = 1, // default arm64-v8a
    android_cleartext_debug: bool = true,
    ios_bundle_id: u8[..127] = "",
    ios_min_os: u8[..15] = "16.0",
    ios_allow_http: bool = false,
    perm_camera: u8[..127] = "",
    perm_photos: u8[..127] = "",
    perm_microphone: u8[..127] = "",
    perm_notifications: bool = false,
}

// --- Formally Verified Pure Domain Contracts (Native K Builtin SMT) ---

fn is_valid_version_code(vc: i32) -> bool
    ensures exact: result == (vc >= 1 && vc <= 2100000000)
{
    return vc >= 1 && vc <= MAX_VERSION_CODE;
}

fn clamp_version_code(vc: i32) -> i32
    ensures lower: result >= 1
    ensures upper: result <= 2100000000
    ensures preserves: !(vc >= 1 && vc <= 2100000000) || result == vc
{
    if vc < 1 { return 1; }
    if vc > MAX_VERSION_CODE { return MAX_VERSION_CODE; }
    return vc;
}

fn is_valid_abi_mask(mask: i32) -> bool
    ensures exact: result == (mask >= 1 && mask <= 7)
{
    return mask >= 1 && mask <= 7;
}

fn clamp_abi_mask(mask: i32) -> i32
    ensures lower: result >= 1
    ensures upper: result <= 7
    ensures preserves: !(mask >= 1 && mask <= 7) || result == mask
{
    if mask < 1 || mask > 7 { return ABI_ARM64_V8A; }
    return mask;
}

fn is_safe_version_char(c: i32) -> bool
    ensures exact: result == (
        (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
        c == 46 || c == 45
    )
{
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
           c == 46 || c == 45;
}

fn is_safe_xml_text_char(c: i32) -> bool
    ensures no_xml_breakout: !result || (c != 60 && c != 62 && c != 38 && c != 34 && c != 39 && c != 0)
{
    if c < 32 { return false; }
    if c == 60 || c == 62 || c == 38 || c == 34 || c == 39 { return false; } // < > & " '
    return true;
}

fn clamp_target_sdk(min_sdk: i32, target_sdk: i32) -> i32
    requires valid_min: min_sdk >= 21 && min_sdk <= 36
    ensures at_least_min: result >= min_sdk
    ensures upper: result <= 36
{
    var t = target_sdk;
    if t < min_sdk { t = min_sdk; }
    if t > 36 { t = 36; }
    return t;
}

fn needs_apk_v1_signing(min_sdk: i32) -> bool
    requires valid_min: min_sdk >= 21 && min_sdk <= 36
    ensures exact: result == (min_sdk < 24)
{
    return min_sdk < 24;
}

fn is_safe_rel_path_char(c: i32) -> bool
    ensures no_ctrl_or_inject: !result || (c >= 33 && c <= 126 && c != 92 && c != 34 && c != 39 && c != 36 && c != 96)
{
    if c < 33 || c > 126 { return false; }
    if c == 92 || c == 34 || c == 39 || c == 36 || c == 96 { return false; } // \ " ' $ `
    return true;
}

// --- Pure String Validators & Lightweight `kmobile.kcl` Key-Value Parser ---

fn is_safe_rel_path(p: const u8[:]) -> bool {
    if p.len == 0 || p.len > 255 { return false; }
    if p[0] == '/' || find(p, "..") >= 0 { return false; }
    for i in p.len {
        if !is_safe_rel_path_char(p[i]) { return false; }
    }
    return true;
}

fn escape_kotlin_string(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    for i in raw.len {
        let ch = raw[i];
        if ch < 32 { continue; }
        if ch == '\\' || ch == '"' || ch == '$' {
            out.push('\\');
        }
        out.push(ch);
    }
}

fn line_has_key(line: const u8[:], key: const u8[:]) -> bool {
    if !starts_with(line, key) || line.len <= key.len { return false; }
    let next = line[key.len];
    return next == ' ' || next == '\t' || next == '=';
}

fn validate_version_name(s: const u8[:]) -> bool {
    if s.len < 1 || s.len > 31 { return false; }
    if s[0] < 48 || s[0] > 57 { return false; }
    for i in s.len {
        if !is_safe_version_char(s[i]) { return false; }
    }
    return true;
}

fn validate_ios_min_os(s: const u8[:]) -> bool {
    if s.len < 2 || s.len > 12 { return false; }
    var dots: i32 = 0;
    for i in s.len {
        let ch: i32 = s[i];
        if ch == 46 {
            dots += 1;
        } else if ch < 48 || ch > 57 {
            return false;
        }
    }
    return dots >= 1 && dots <= 2;
}

fn sanitize_xml_text(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    for i in raw.len {
        if out.len >= 127 { break; }
        let b = raw[i];
        let bi: i32 = b;
        if bi >= 128 || is_safe_xml_text_char(bi) {
            out.push(b);
        }
    }
}

fn parse_abi_csv(csv: const u8[:]) -> i32 {
    var mask: i32 = 0;
    if find(csv, "arm64-v8a") >= 0 { mask |= ABI_ARM64_V8A; }
    if find(csv, "armeabi-v7a") >= 0 { mask |= ABI_ARMEABI_V7A; }
    if find(csv, "x86_64") >= 0 { mask |= ABI_X86_64; }
    return clamp_abi_mask(mask);
}

// Convert reverse-DNS bundle_id (e.g. `dev.kense.kchat-beta`) into valid Java package path (`dev/kense/kchat_beta`)
// and dotted Java package (`dev.kense.kchat_beta`) and JNI C symbol prefix (`dev_kense_kchat_1beta`).
fn bundle_id_to_java_pkg(bundle_id: const u8[:], pkg_dot: u8[>..]&, pkg_dir: u8[>..]&, jni_prefix: u8[>..]&) -> bool {
    pkg_dot.clear();
    pkg_dir.clear();
    jni_prefix.clear();
    if !mobile_toolchain_ctx::validate_bundle_id(bundle_id) {
        return false;
    }
    for i in bundle_id.len {
        let ch = bundle_id[i];
        if ch == '.' {
            pkg_dot.push('.');
            pkg_dir.push('/');
            jni_prefix.push('_');
        } else if ch == '-' {
            pkg_dot.push('_');
            pkg_dir.push('_');
            jni_prefix.append("_1");
        } else if ch == '_' {
            pkg_dot.push('_');
            pkg_dir.push('_');
            jni_prefix.append("_1");
        } else {
            pkg_dot.push(ch);
            pkg_dir.push(ch);
            jni_prefix.push(ch);
        }
    }
    return pkg_dot.len > 0;
}

fn extract_quoted_value(line: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let eq = find(line, "=");
    if eq < 0 { return false; }
    var i: i64 = eq + 1;
    while i < line.len && (line[i] == ' ' || line[i] == '\t') { i += 1; }
    if i >= line.len || line[i] != '"' { return false; }
    i += 1;
    while i < line.len && line[i] != '"' {
        if line[i] == '\\' && i + 1 < line.len {
            i += 1;
        }
        out.push(line[i]);
        i += 1;
    }
    return i < line.len && line[i] == '"';
}

fn extract_int_value(line: const u8[:], out_v: i32&) -> bool {
    let eq = find(line, "=");
    if eq < 0 { return false; }
    var i: i64 = eq + 1;
    while i < line.len && (line[i] == ' ' || line[i] == '\t') { i += 1; }
    var end = i;
    while end < line.len && line[end] >= '0' && line[end] <= '9' { end += 1; }
    if end == i { return false; }
    let v, ok = parse_int(line[i..end]);
    if !ok { return false; }
    out_v = v as! i32;
    return true;
}

// Parse `kmobile.kcl` (and legacy `kact.kcl` `kui_mobile_app` blocks) cleanly in Pure-K.
fn parse_manifest_text(raw: const u8[:], out: MobileAppManifest&) -> bool {
    out.loaded = false;
    var section: i32 = 0; // 0=root, 1=app/kui_mobile_app, 2=android, 3=ios, 4=permissions
    var start: i64 = 0;
    var val: u8[>..] = [];
    var clean: u8[>..] = [];
    var has_target_sdk = false;
    var raw_target_sdk: i32 = 35;
    while start < raw.len {
        var end = start;
        while end < raw.len && raw[end] != '\n' { end += 1; }
        let line = trim(raw[start..end]);
        start = end + 1;
        if line.len == 0 || starts_with(line, "//") || starts_with(line, "#") { continue; }
        if starts_with(line, "app ") || starts_with(line, "app{") || starts_with(line, "kui_mobile_app ") {
            section = 1;
            continue;
        }
        if starts_with(line, "android ") || starts_with(line, "android{") {
            section = 2;
            continue;
        }
        if starts_with(line, "ios ") || starts_with(line, "ios{") {
            section = 3;
            continue;
        }
        if starts_with(line, "permissions") && find(line, "{") >= 0 {
            section = 4;
            continue;
        }
        if line == "}" {
            section = if section == 4 { 3 } else { 0 };
            continue;
        }

        if line_has_key(line, "name") && extract_quoted_value(line, val) && mobile_toolchain_ctx::validate_app_name(val[..]) {
            if section == 1 || section == 0 { out.name = kboot_ddd::clip(val[..], 48); out.loaded = true; }
        } else if line_has_key(line, "bundle_id") && extract_quoted_value(line, val) {
            if section == 3 {
                if mobile_toolchain_ctx::validate_ios_bundle_id(val[..]) {
                    out.ios_bundle_id = kboot_ddd::clip(val[..], 127); out.loaded = true;
                }
            } else if mobile_toolchain_ctx::validate_bundle_id(val[..]) {
                out.bundle_id = kboot_ddd::clip(val[..], 127); out.loaded = true;
            }
        } else if line_has_key(line, "entry") && extract_quoted_value(line, val) && is_safe_rel_path(val[..]) {
            out.entry = kboot_ddd::clip(val[..], 127); out.loaded = true;
        } else if line_has_key(line, "version_name") && extract_quoted_value(line, val) && validate_version_name(val[..]) {
            out.version_name = kboot_ddd::clip(val[..], 31); out.loaded = true;
        } else if line_has_key(line, "version_code") {
            var vc: i32 = 1;
            if extract_int_value(line, vc) {
                out.version_code = clamp_version_code(vc);
                out.loaded = true;
            }
        } else if line_has_key(line, "icon") && extract_quoted_value(line, val) && is_safe_rel_path(val[..]) {
            out.icon_path = kboot_ddd::clip(val[..], 255); out.loaded = true;
        } else if (line_has_key(line, "scheme") || line_has_key(line, "url_scheme")) && extract_quoted_value(line, val) && mobile_toolchain_ctx::validate_app_name(val[..]) {
            out.url_scheme = kboot_ddd::clip(val[..], 31); out.loaded = true;
        } else if line_has_key(line, "min_sdk") {
            var ms: i32 = 26;
            if extract_int_value(line, ms) {
                out.android_min_sdk = mobile_toolchain_ctx::clamp_min_sdk(ms);
                out.loaded = true;
            }
        } else if line_has_key(line, "target_sdk") {
            var ts: i32 = 35;
            if extract_int_value(line, ts) {
                raw_target_sdk = ts;
                has_target_sdk = true;
                out.loaded = true;
            }
        } else if line_has_key(line, "abis") {
            out.android_abi_mask = parse_abi_csv(line);
            out.loaded = true;
        } else if line_has_key(line, "cleartext_debug") {
            out.android_cleartext_debug = find(line, "true") >= 0;
            out.loaded = true;
        } else if line_has_key(line, "min_os") && extract_quoted_value(line, val) && validate_ios_min_os(val[..]) {
            out.ios_min_os = kboot_ddd::clip(val[..], 15); out.loaded = true;
        } else if line_has_key(line, "allow_http") {
            out.ios_allow_http = find(line, "true") >= 0;
            out.loaded = true;
        } else if line_has_key(line, "camera") && extract_quoted_value(line, val) {
            sanitize_xml_text(val[..], clean);
            out.perm_camera = kboot_ddd::clip(clean[..], 127); out.loaded = true;
        } else if line_has_key(line, "photos") && extract_quoted_value(line, val) {
            sanitize_xml_text(val[..], clean);
            out.perm_photos = kboot_ddd::clip(clean[..], 127); out.loaded = true;
        } else if line_has_key(line, "microphone") && extract_quoted_value(line, val) {
            sanitize_xml_text(val[..], clean);
            out.perm_microphone = kboot_ddd::clip(clean[..], 127); out.loaded = true;
        } else if line_has_key(line, "notifications") {
            out.perm_notifications = find(line, "true") >= 0;
            out.loaded = true;
        }
    }
    if has_target_sdk {
        out.android_target_sdk = clamp_target_sdk(out.android_min_sdk, raw_target_sdk);
    } else {
        out.android_target_sdk = clamp_target_sdk(out.android_min_sdk, out.android_target_sdk);
    }
    return out.loaded;
}
