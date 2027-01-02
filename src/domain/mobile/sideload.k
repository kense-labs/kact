// Domain Layer (ZERO I/O): Pure-K Sideload Store & iOS/Android App Sideloader Domain Model.
// Inspired by nab138/iloader & AltStore/SideStore: enforces Apple Free/Paid developer account
// quotas (3 active apps, 10 App IDs / 7d, 2 certs, 168h signature refresh), operation state machine,
// fail-closed zip-slip / URL / plist path validation, and intelligent error classification.
// All quota, transition, expiry, and safety policies are proved by K's builtin SMT solver.

namespace mobile_sideload_ctx;

import std;

const FREE_MAX_ACTIVE_APPS: i32 = 3;
const FREE_MAX_APP_IDS_7D: i32 = 10;
const PAID_MAX_ACTIVE_APPS: i32 = 100;
const PAID_MAX_APP_IDS_7D: i32 = 1000;
const MAX_DEV_CERTS: i32 = 2;
const FREE_SIGN_TTL_HOURS: i32 = 168;  // 7 days
const PAID_SIGN_TTL_HOURS: i32 = 8760; // 365 days

// Sideload Operation Pipeline Steps (modeled on iloader/operation.rs)
const STEP_IDLE: i32 = 0;
const STEP_VALIDATE: i32 = 1;
const STEP_QUOTA: i32 = 2;
const STEP_SIGN: i32 = 3;
const STEP_PAIRING: i32 = 4;
const STEP_INSTALL: i32 = 5;
const STEP_DONE: i32 = 6;
const STEP_FAILED: i32 = 7;

// Structured Sideload Error Codes (modeled on iloader/error.rs intelligent advisor)
const ERR_NONE: i32 = 0;
const ERR_MAX_APPS: i32 = 1;
const ERR_MAX_APP_IDS: i32 = 2;
const ERR_MAX_CERTS: i32 = 3;
const ERR_DEV_MODE_OFF: i32 = 4;
const ERR_DEVICE_LOCKED: i32 = 5;
const ERR_USBMUXD_MISSING: i32 = 6;
const ERR_TRUST_REQUIRED: i32 = 7;
const ERR_PAIRING_MISSING: i32 = 8;
const ERR_SIGN_EXPIRED: i32 = 9;
const ERR_BAD_ARCHIVE: i32 = 10;
const ERR_NO_DEVICE: i32 = 11;

struct SideloadAppEntry {
    id: u8[..47] = "",
    name: u8[..63] = "",
    bundle_id: u8[..127] = "",
    version: u8[..31] = "1.0.0",
    platform: u8[..15] = "ios",       // "ios" | "android"
    source_id: u8[..31] = "builtin",
    download_url: u8[..255] = "",
    sha256: u8[..64] = "",
    summary: u8[..127] = "",
    needs_pairing: bool = false,
}

struct SideloadSourceEntry {
    id: u8[..31] = "",
    name: u8[..63] = "",
    url: u8[..255] = "",
    app_count: i32 = 0,
    enabled: bool = true,
}

struct SigningCertInfo {
    fingerprint: u8[..64] = "",
    common_name: u8[..95] = "",
    team_id: u8[..31] = "",
    valid: bool = true,
}

// --- Formally Verified Quota, Expiry & Pipeline Contracts (Native K Builtin SMT) ---

fn max_apps_for_account(is_paid: bool) -> i32
    ensures free_cap: is_paid || result == 3
    ensures paid_cap: !is_paid || result == 100
    ensures positive: result >= 3
{
    if is_paid { return 100; }
    return 3;
}

fn max_app_ids_for_account(is_paid: bool) -> i32
    ensures free_cap: is_paid || result == 10
    ensures paid_cap: !is_paid || result == 1000
    ensures positive: result >= 10
{
    if is_paid { return 1000; }
    return 10;
}

fn can_install_sideload_app(active_apps: i32, app_ids_7d: i32, extensions_cnt: i32, is_paid: bool, is_refresh: bool) -> bool
    requires valid_active: active_apps >= 0 && active_apps <= 200
    requires valid_ids: app_ids_7d >= 0 && app_ids_7d <= 2000
    requires valid_ext: extensions_cnt >= 0 && extensions_cnt <= 16
    ensures refresh_always_allowed: !is_refresh || result
    ensures free_respects_3_apps: !(!is_refresh && !is_paid && active_apps >= 3) || !result
    ensures free_respects_10_ids: !(!is_refresh && !is_paid && (app_ids_7d + 1 + extensions_cnt > 10)) || !result
{
    if is_refresh { return true; }
    if is_paid {
        return active_apps < 100 && (app_ids_7d + 1 + extensions_cnt <= 1000);
    }
    return active_apps < 3 && (app_ids_7d + 1 + extensions_cnt <= 10);
}

fn can_issue_dev_cert(existing_certs: i32) -> bool
    requires valid_certs: existing_certs >= 0 && existing_certs <= 32
    ensures exact: result == (existing_certs < 2)
{
    return existing_certs < 2;
}

fn remaining_signature_hours(elapsed_hours: i32, is_paid: bool) -> i32
    requires valid_elapsed: elapsed_hours >= 0 && elapsed_hours <= 100000
    ensures non_neg: result >= 0
    ensures free_bounded: is_paid || result <= 168
    ensures paid_bounded: !is_paid || result <= 8760
{
    let ttl: i32 = if is_paid { 8760 } else { 168 };
    if elapsed_hours >= ttl { return 0; }
    return ttl - elapsed_hours;
}

fn needs_signature_refresh(remaining_hours: i32) -> bool
    requires valid_rem: remaining_hours >= 0 && remaining_hours <= 10000
    ensures exact: result == (remaining_hours <= 24)
{
    return remaining_hours <= 24;
}

fn can_advance_sideload_step(cur: i32, nxt: i32) -> bool
    requires valid_cur: cur >= 0 && cur <= 7
    requires valid_nxt: nxt >= 0 && nxt <= 7
    ensures fail_reachable: !(cur >= 1 && cur <= 5 && nxt == 7) || result
    ensures reset_from_terminal: !((cur == 6 || cur == 7) && nxt == 0) || result
    ensures no_skip_validate: !(cur == 0 && nxt > 1) || !result
{
    if cur == 0 { return nxt == 1; }
    if cur == 6 || cur == 7 { return nxt == 0 || nxt == 1; }
    if nxt == 7 { return true; }
    return nxt == cur + 1;
}

fn quota_usage_pct(used: i32, cap: i32) -> i32
    requires valid_used: used >= 0 && used <= 1000
    requires valid_cap: cap >= 1 && cap <= 1000
    ensures lower: result >= 0
    ensures upper: result <= 100
    ensures full_when_ge: !(used >= cap) || result == 100
{
    if used >= cap { return 100; }
    let pct = (used * 100) / cap;
    if pct < 0 { return 0; }
    if pct > 100 { return 100; }
    return pct;
}

fn is_valid_step(s: i32) -> bool
    ensures exact: result == (s >= 0 && s <= 7)
{
    return s >= 0 && s <= 7;
}

// --- Pure Fail-Closed Security Validators & Intelligent Error Advisor ---

// Rejects zip-slip path traversal (`..`), absolute paths, backslashes, and control bytes inside IPA/APK archives.
fn is_safe_archive_entry(path: const u8[:]) -> bool {
    if path.len == 0 || path.len > 512 { return false; }
    if path[0] == '/' || path[0] == '\\' { return false; }
    if find(path, "..") >= 0 { return false; }
    for i in path.len {
        let c: i32 = path[i];
        if c < 32 || c == 92 || c == 127 { return false; }
    }
    return true;
}

fn is_strict_loopback_http_url(u: const u8[:]) -> bool {
    if !starts_with(u, "http://") { return false; }
    let after = u[7..];
    var rest = after;
    if starts_with(after, "127.0.0.1") {
        rest = after[9..];
    } else if starts_with(after, "localhost") {
        rest = after[9..];
    } else if starts_with(after, "[::1]") {
        rest = after[5..];
    } else {
        return false;
    }
    if rest.len == 0 || rest[0] == '/' { return true; }
    if rest[0] != ':' { return false; }
    var i: i64 = 1;
    var digits: i32 = 0;
    while i < rest.len && rest[i] != '/' {
        let ch = rest[i];
        if ch < '0' || ch > '9' { return false; }
        digits += 1;
        if digits > 5 { return false; }
        i += 1;
    }
    return digits >= 1;
}

fn has_safe_url_chars(u: const u8[:]) -> bool {
    for i in u.len {
        let c: i32 = u[i];
        if c <= 32 || c >= 127 || c == 34 || c == 39 || c == 59 || c == 92 || c == 96 || c == 124 || c == 36 || c == 60 || c == 62 {
            return false;
        }
    }
    return true;
}

// Allow ONLY HTTPS URLs or strict loopback HTTP URLs for remote IPA/APK archive downloads (never local paths).
fn is_safe_store_download_url(u: const u8[:]) -> bool {
    if u.len < 10 || u.len > 255 { return false; }
    if !has_safe_url_chars(u) { return false; }
    if starts_with(u, "https://") { return u.len > 10; }
    return is_strict_loopback_http_url(u);
}

// Allow HTTPS URLs, strict loopback HTTP, or local `.json` file paths (no `://` scheme spoofing or `..` traversal).
fn is_safe_store_source_url(u: const u8[:]) -> bool {
    if u.len < 5 || u.len > 255 { return false; }
    if !has_safe_url_chars(u) { return false; }
    if starts_with(u, "https://") { return u.len > 10; }
    if is_strict_loopback_http_url(u) { return true; }
    if find(u, "://") >= 0 || find(u, "..") >= 0 { return false; }
    return ends_with(u, ".json");
}

fn is_known_pairing_app(name: const u8[:]) -> bool {
    return name == "SideStore" || name == "LiveContainer" || name == "Feather" ||
           name == "StikDebug" || name == "Protokolle" || name == "Antrag";
}

fn pairing_target_filename(app_name: const u8[:]) -> const u8[:] {
    if app_name == "SideStore" { return "ALTPairingFile.mobiledevicepairing"; }
    if app_name == "LiveContainer" { return "SideStore/Documents/ALTPairingFile.mobiledevicepairing"; }
    if app_name == "Feather" || app_name == "StikDebug" || app_name == "Protokolle" || app_name == "Antrag" {
        return "pairingFile.plist";
    }
    return "";
}

fn step_name(step: i32) -> const u8[:] {
    if step == STEP_VALIDATE { return "validate_archive"; }
    if step == STEP_QUOTA { return "check_quota"; }
    if step == STEP_SIGN { return "sign_bundle"; }
    if step == STEP_PAIRING { return "place_pairing"; }
    if step == STEP_INSTALL { return "install_device"; }
    if step == STEP_DONE { return "completed"; }
    if step == STEP_FAILED { return "failed"; }
    return "idle";
}

// Classify raw error strings/codes into structured iloader-style error codes.
fn classify_sideload_error(raw: const u8[:]) -> i32 {
    if find(raw, "max_apps") >= 0 || find(raw, "maximum number of installed apps") >= 0 || find(raw, "3 apps") >= 0 { return ERR_MAX_APPS; }
    if find(raw, "max_app_ids") >= 0 || find(raw, "10 App IDs") >= 0 || find(raw, "7460") >= 0 { return ERR_MAX_APP_IDS; }
    if find(raw, "max_certs") >= 0 || find(raw, "7461") >= 0 || find(raw, "maximum number of certificates") >= 0 { return ERR_MAX_CERTS; }
    if find(raw, "developer_mode") >= 0 || find(raw, "Developer Mode") >= 0 { return ERR_DEV_MODE_OFF; }
    if find(raw, "device_locked") >= 0 || find(raw, "DeviceLocked") >= 0 || find(raw, "passcode") >= 0 { return ERR_DEVICE_LOCKED; }
    if find(raw, "usbmuxd") >= 0 { return ERR_USBMUXD_MISSING; }
    if find(raw, "trust") >= 0 || find(raw, "Untrusted") >= 0 { return ERR_TRUST_REQUIRED; }
    if find(raw, "pairing") >= 0 || find(raw, "InvalidHostID") >= 0 { return ERR_PAIRING_MISSING; }
    if find(raw, "expired") >= 0 || find(raw, "signature_expired") >= 0 { return ERR_SIGN_EXPIRED; }
    if find(raw, "traversal") >= 0 || find(raw, "invalid_ipa") >= 0 || find(raw, "invalid_apk") >= 0 || find(raw, "Info.plist") >= 0 { return ERR_BAD_ARCHIVE; }
    if find(raw, "no_device") >= 0 || find(raw, "No device") >= 0 { return ERR_NO_DEVICE; }
    return ERR_NONE;
}

fn error_code_str(code: i32) -> const u8[:] {
    if code == ERR_MAX_APPS { return "max_apps_exceeded"; }
    if code == ERR_MAX_APP_IDS { return "max_app_ids_7d"; }
    if code == ERR_MAX_CERTS { return "max_certs_exceeded"; }
    if code == ERR_DEV_MODE_OFF { return "developer_mode_disabled"; }
    if code == ERR_DEVICE_LOCKED { return "device_locked"; }
    if code == ERR_USBMUXD_MISSING { return "usbmuxd_missing"; }
    if code == ERR_TRUST_REQUIRED { return "trust_cert_required"; }
    if code == ERR_PAIRING_MISSING { return "pairing_file_missing"; }
    if code == ERR_SIGN_EXPIRED { return "signature_expired"; }
    if code == ERR_BAD_ARCHIVE { return "invalid_archive"; }
    if code == ERR_NO_DEVICE { return "no_device_connected"; }
    return "unknown";
}

fn error_remediation_en(code: i32) -> const u8[:] {
    if code == ERR_MAX_APPS { return "Free Apple ID allows 3 active sideloaded apps. Deactivate or remove one app, or use LiveContainer."; }
    if code == ERR_MAX_APP_IDS { return "Free Apple ID allows 10 App IDs per 7 days. Disable unused App Extensions or wait for expired IDs to roll off."; }
    if code == ERR_MAX_CERTS { return "Development certificate limit (2) reached. Revoke an unused certificate in Sideload -> Certs."; }
    if code == ERR_DEV_MODE_OFF { return "Enable Developer Mode on iOS: Settings -> Privacy & Security -> Developer Mode, then reboot."; }
    if code == ERR_DEVICE_LOCKED { return "Unlock your iPhone/iPad with passcode and keep the screen awake while installing."; }
    if code == ERR_USBMUXD_MISSING { return "Install/start usbmuxd (macOS built-in, Linux: systemctl start usbmuxd, Windows: Apple Devices/iTunes)."; }
    if code == ERR_TRUST_REQUIRED { return "Trust your developer certificate on iOS: Settings -> General -> VPN & Device Management."; }
    if code == ERR_PAIRING_MISSING { return "Re-pair device over USB (tap 'Trust This Computer') and regenerate/import the pairing file."; }
    if code == ERR_SIGN_EXPIRED { return "7-day development signature expired. Click 'Refresh' in KAct Sideload Store over USB or Wi-Fi."; }
    if code == ERR_BAD_ARCHIVE { return "Archive failed integrity/security validation (missing Info.plist/Manifest or unsafe path traversal)."; }
    if code == ERR_NO_DEVICE { return "Connect an iOS/Android device over USB (or boot a simulator) and click Probe."; }
    return "Check device connection, signing identity, and Sideload Logs for exact diagnostics.";
}

fn error_remediation_zh(code: i32) -> const u8[:] {
    if code == ERR_MAX_APPS { return "免费 Apple ID 最多激活 3 个侧载应用：请停用/卸载一个旧应用，或使用 LiveContainer 容器。"; }
    if code == ERR_MAX_APP_IDS { return "免费账号 7 天内最多注册 10 个 App ID：请安装时移除非必要 Extension 或等待旧 ID 过期。"; }
    if code == ERR_MAX_CERTS { return "开发证书已达上限（2 个）：请在「侧载商店 -> 证书」中吊销未使用的旧证书后重试。"; }
    if code == ERR_DEV_MODE_OFF { return "请在 iPhone/iPad 开启开发者模式：设置 -> 隐私与安全性 -> 开发者模式，重启后再安装。"; }
    if code == ERR_DEVICE_LOCKED { return "请先解锁 iPhone/iPad 屏幕并保持亮屏，再执行侧载安装。"; }
    if code == ERR_USBMUXD_MISSING { return "未检测到 usbmuxd 服务（macOS 自带；Linux 请启动 usbmuxd；Windows 请安装 Apple Devices/iTunes）。"; }
    if code == ERR_TRUST_REQUIRED { return "请在设备中信任开发者证书：设置 -> 通用 -> VPN 与设备管理 -> 信任该 Apple ID。"; }
    if code == ERR_PAIRING_MISSING { return "缺少有效配对文件：请通过 USB 连接设备并点击「信任此电脑」，然后重新导出并导入配对文件。"; }
    if code == ERR_SIGN_EXPIRED { return "7 天免费开发签名已过期：请在 KAct 侧载商店中点击「刷新签名」续期。"; }
    if code == ERR_BAD_ARCHIVE { return "安装包校验未通过（缺少 Info.plist/Manifest 或包含非法路径穿越），已安全拒绝。"; }
    if code == ERR_NO_DEVICE { return "未检测到已连接的真机或模拟器：请插入 USB 数据线并点击「探测」。"; }
    return "请检查设备连接、代码签名证书及侧载日志中的具体报错。";
}
