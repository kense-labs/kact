// Domain Layer (ZERO I/O): Pure-K Anisette v3 + Apple GSA / Developer Portal Auth FSM,
// Credential Hygiene Policy, Store IPA Download Integrity Guard, and 4-State Platform Matrix Policy.
// All state transitions, header completeness checks, download caps, and matrix state rules
// are formally proved by K's native builtin SMT solver (`k verify --solver builtin --stats`).

namespace mobile_apple_auth_ctx;

import std;

// Apple GSA / Developer Portal Auth FSM States
const AUTH_LOGGED_OUT: i32 = 0;
const AUTH_ANISETTE_READY: i32 = 1;
const AUTH_SRP_CHALLENGE: i32 = 2;
const AUTH_TWO_FACTOR: i32 = 3;
const AUTH_AUTHENTICATED: i32 = 4;
const AUTH_LOCKED_ERR: i32 = 5;

// Honest 4-State Cross-Platform Compatibility Matrix (inspired by aurora-silicon/hardware-validation)
const MATRIX_VERIFIED: i32 = 0;         // Built AND executed live on this host
const MATRIX_OFFLINE_ARTIFACT: i32 = 1; // Real cross-compiled binary artifact produced, live runtime absent
const MATRIX_MISSING_SDK: i32 = 2;      // Required OS SDK / cross-compiler not installed on host
const MATRIX_FAILING: i32 = 3;          // Toolchain present, probe/build failed

// Store IPA max download size: 512 MiB
const MAX_STORE_IPA_BYTES: i64 = 536870912;

struct AppleAccountSession {
    state: i32 = 0, // AUTH_*
    apple_id: u8[..127] = "",
    team_id: u8[..31] = "",
    team_name: u8[..63] = "",
    anisette_url: u8[..191] = "https://ani.sidestore.io",
    portal_url: u8[..191] = "https://developerservices2.apple.com",
    token_hash: u8[..64] = "", // SHA-256 of scoped session token (NEVER raw password!)
    is_paid: bool = false,
    updated_at: i64 = 0,
}

// --- Formally Verified Auth FSM, Anisette, Download & Matrix Contracts (Native K Builtin SMT) ---

fn is_valid_auth_state(st: i32) -> bool
    ensures exact: result == (st >= 0 && st <= 5)
{
    return st >= 0 && st <= 5;
}

// Enforces strict GSA auth progression: cannot jump from LOGGED_OUT directly to AUTHENTICATED;
// logout (to 0) and error (to 5) are always safe transitions.
fn can_auth_transition(cur: i32, nxt: i32) -> bool
    requires valid_cur: cur >= 0 && cur <= 5
    requires valid_nxt: nxt >= 0 && nxt <= 5
    ensures logout_always_ok: !(nxt == 0) || result
    ensures no_skip_from_logged_out: !(cur == 0 && nxt == 4) || !result
    ensures no_skip_from_anisette: !(cur == 1 && nxt == 4) || !result
    ensures auth_only_from_srp_or_2fa: !(nxt == 4 && cur != 2 && cur != 3 && cur != 4) || !result
{
    if nxt == 0 { return true; }
    if nxt == 5 { return true; }
    if cur == nxt { return true; }
    if cur == 0 { return nxt == 1; }
    if cur == 1 { return nxt == 2; }
    if cur == 2 { return nxt == 3 || nxt == 4; }
    if cur == 3 { return nxt == 4; }
    if cur == 4 { return nxt == 1; }
    return false;
}

// 6-digit Apple 2FA trusted-device code length check.
fn is_valid_2fa_code_len(n: i32) -> bool
    requires non_neg: n >= 0 && n <= 64
    ensures exact: result == (n == 6)
{
    return n == 6;
}

// Anisette v3 header completeness contract: all 5 core Apple machine headers must be non-empty and bounded.
fn is_valid_anisette_headers(md_len: i32, mdm_len: i32, lu_len: i32, rinfo_len: i32, dev_len: i32) -> bool
    requires non_neg: md_len >= 0 && mdm_len >= 0 && lu_len >= 0 && rinfo_len >= 0 && dev_len >= 0
    ensures rejects_empty_md: !(md_len == 0) || !result
    ensures rejects_empty_mdm: !(mdm_len == 0) || !result
    ensures rejects_empty_lu: !(lu_len == 0) || !result
    ensures rejects_oversized: !(md_len > 256 || mdm_len > 256 || dev_len > 128) || !result
{
    if md_len <= 0 || md_len > 256 { return false; }
    if mdm_len <= 0 || mdm_len > 256 { return false; }
    if lu_len <= 0 || lu_len > 256 { return false; }
    if rinfo_len <= 0 || rinfo_len > 64 { return false; }
    if dev_len <= 0 || dev_len > 128 { return false; }
    return true;
}

// Store IPA download & integrity pre-flight gate.
// expected_sha_len must be 0 (unsigned/unpinned source) or exactly 64 (valid SHA-256 hex);
// actual_bytes must be strictly positive and <= max_bytes (<= 512 MiB).
fn can_download_store_ipa(url_safe: bool, expected_sha_len: i32, actual_bytes: i64, max_bytes: i64) -> bool
    requires valid_sha_len: expected_sha_len >= 0 && expected_sha_len <= 256
    requires valid_cap: max_bytes > 0 && max_bytes <= 536870912
    requires valid_actual: actual_bytes >= 0 && actual_bytes <= 2147483647
    ensures unsafe_url_blocked: url_safe || !result
    ensures zero_bytes_blocked: !(actual_bytes == 0) || !result
    ensures oversized_blocked: !(actual_bytes > max_bytes) || !result
    ensures bad_sha_len_blocked: !(expected_sha_len != 0 && expected_sha_len != 64) || !result
{
    if !url_safe { return false; }
    if actual_bytes <= 0 || actual_bytes > max_bytes { return false; }
    if expected_sha_len != 0 && expected_sha_len != 64 { return false; }
    return true;
}

// Credential hygiene gate: session files must ALWAYS be 0600 (384 decimal) and must NEVER store plaintext password.
fn is_safe_session_persistence(file_mode: i32, contains_raw_password: bool, token_hash_len: i32) -> bool
    requires valid_mode: file_mode >= 0 && file_mode <= 511
    requires valid_hash_len: token_hash_len >= 0 && token_hash_len <= 128
    ensures never_raw_password: !contains_raw_password || !result
    ensures requires_0600: !(file_mode != 384) || !result
    ensures requires_sha256_token: !(token_hash_len != 64) || !result
{
    if contains_raw_password { return false; }
    if file_mode != 384 { return false; }
    return token_hash_len == 64;
}

// Honest 4-state platform matrix classifier: never inflates offline artifact builds to `verified`.
fn classify_platform_matrix_state(has_toolchain: bool, has_live_runtime: bool, last_check_failed: bool) -> i32
    ensures valid_range: result >= 0 && result <= 3
    ensures no_toolchain_means_missing: has_toolchain || result == 2
    ensures failed_means_failing: !(has_toolchain && last_check_failed) || result == 3
    ensures no_runtime_never_verified: !(has_toolchain && !last_check_failed && !has_live_runtime) || result == 1
    ensures full_ready_is_verified: !(has_toolchain && !last_check_failed && has_live_runtime) || result == 0
{
    if !has_toolchain { return 2; }
    if last_check_failed { return 3; }
    if !has_live_runtime { return 1; }
    return 0;
}

// Apple usbmuxd binary packet length guard (16-byte header + XML plist <= max_len).
fn is_valid_usbmux_packet_len(hdr_len: i64, max_len: i64) -> bool
    requires valid_max: max_len >= 16 && max_len <= 4194304
    requires valid_hdr: hdr_len >= 0 && hdr_len <= 16777216
    ensures rejects_short: !(hdr_len < 16) || !result
    ensures rejects_oversized: !(hdr_len > max_len) || !result
    ensures accepts_header_only: !(hdr_len == 16) || result
    ensures exact_range: result == (hdr_len >= 16 && hdr_len <= max_len)
{
    return hdr_len >= 16 && hdr_len <= max_len;
}

fn is_safe_http_header_byte(c: i32) -> bool
    ensures exact: result == (c >= 32 && c <= 126)
{
    return c >= 32 && c <= 126;
}

// --- Pure String Validators (Fail-Closed Against Header/Shell Injection) ---

fn validate_http_header_value(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 512 { return false; }
    for i in s.len {
        if !is_safe_http_header_byte(s[i]) { return false; }
    }
    return true;
}

fn validate_2fa_code(s: const u8[:]) -> bool {
    if s.len != 6 { return false; }
    for i in 6 {
        let ch = s[i];
        if ch < '0' || ch > '9' { return false; }
    }
    return true;
}

fn validate_apple_id_email(s: const u8[:]) -> bool {
    if s.len < 5 || s.len > 127 { return false; }
    var at_pos: i64 = -1;
    var has_dot_after: bool = false;
    for i in s.len {
        let ch = s[i];
        if ch <= 32 || ch >= 127 || ch == '"' || ch == '\'' || ch == '\\' || ch == ';' || ch == '&' || ch == '|' || ch == '$' || ch == '`' {
            return false;
        }
        if ch == '@' {
            if at_pos >= 0 { return false; }
            at_pos = i;
        } else if ch == '.' && at_pos > 0 && i > at_pos + 1 {
            has_dot_after = true;
        }
    }
    return at_pos > 0 && at_pos < s.len - 3 && has_dot_after;
}

fn is_strict_loopback_http_url(s: const u8[:]) -> bool {
    if !starts_with(s, "http://") { return false; }
    let after = s[7..];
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

fn validate_anisette_url(s: const u8[:]) -> bool {
    if s.len < 10 || s.len > 191 { return false; }
    for i in s.len {
        let ch = s[i];
        if ch <= 32 || ch >= 127 || ch == '"' || ch == '\'' || ch == '\\' || ch == ';' || ch == '&' || ch == '|' || ch == '$' || ch == '`' {
            return false;
        }
    }
    if starts_with(s, "https://") { return true; }
    return is_strict_loopback_http_url(s);
}

fn validate_sha256_hex(s: const u8[:]) -> bool {
    if s.len != 64 { return false; }
    for i in 64 {
        let ch = s[i];
        let is_hex = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f') || (ch >= 'A' && ch <= 'F');
        if !is_hex { return false; }
    }
    return true;
}

fn auth_state_name(st: i32) -> const u8[:] {
    if st == AUTH_LOGGED_OUT { return "logged_out"; }
    if st == AUTH_ANISETTE_READY { return "anisette_ready"; }
    if st == AUTH_SRP_CHALLENGE { return "srp_challenge"; }
    if st == AUTH_TWO_FACTOR { return "two_factor_required"; }
    if st == AUTH_AUTHENTICATED { return "authenticated"; }
    return "locked_error";
}

fn matrix_state_name(st: i32) -> const u8[:] {
    if st == MATRIX_VERIFIED { return "verified"; }
    if st == MATRIX_OFFLINE_ARTIFACT { return "offline_artifact"; }
    if st == MATRIX_MISSING_SDK { return "missing_sdk"; }
    return "failing";
}
