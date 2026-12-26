// Domain Layer (ZERO I/O): Six-Architecture Release Completeness & Two-Phase Publish Safety Gate.
// Enforces the core invariant: update feed manifests (*.json) can NEVER be published before all
// required binary assets pass SHA-256 verification, commit consistency, smoke tests, and required signing.
// Formally verified via specs/tla/ReleaseTwoPhaseGate.tla.

namespace release_policy_ctx;

import std;
import kboot_ddd;

struct PlatformAssetStatus {
    target_id: u8[..31] = "",        // darwin-arm64 | darwin-x64 | win32-arm64 | win32-x64 | linux-arm64 | linux-x64
    required: bool = true,
    commit_sha: u8[..63] = "",
    has_installer: bool = false,
    has_archive: bool = false,
    has_checksums: bool = false,
    has_feed: bool = false,
    tests_passed: bool = false,
    signed_notarized: bool = false,
    binary_uploaded: bool = false,
    binary_verified: bool = false,
    feed_published: bool = false,
    public_verified: bool = false,
}

struct ReleasePolicy {
    expected_tag: u8[..63] = "",      // e.g. v0.3.33
    expected_commit: u8[..63] = "",
    require_macos_signed: bool = true,
    require_mobile_signed: bool = false,
    is_prerelease: bool = false,
}

struct GateResult {
    allowed: bool = false,
    phase: i32 = 0,                   // 1 = binaries, 2 = feeds, 3 = verified
    missing_count: i32 = 0,
    blocking_reason: u8[..127] = "",
}

fn can_publish_feeds(phase1_ok: bool, missing_feeds: i32, unverified_binaries: i32) -> bool
    requires non_neg: missing_feeds >= 0 && unverified_binaries >= 0
    ensures strict_two_phase: result == (phase1_ok && missing_feeds == 0 && unverified_binaries == 0)
{
    return phase1_ok && missing_feeds == 0 && unverified_binaries == 0;
}

fn is_valid_semver_tag(tag: const u8[:]) -> bool {
    if tag.len < 6 || tag[0] != 'v' { return false; }
    var dots: i32 = 0;
    var digits_in_seg: i32 = 0;
    var in_pre = false;
    for i in 1..tag.len {
        let c = tag[i];
        if !in_pre {
            if c >= '0' && c <= '9' {
                digits_in_seg += 1;
            } else if c == '.' {
                if digits_in_seg == 0 { return false; }
                dots += 1;
                digits_in_seg = 0;
            } else if c == '-' {
                if dots != 2 || digits_in_seg == 0 { return false; }
                in_pre = true;
            } else {
                return false;
            }
        } else {
            let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '-';
            if !ok { return false; }
        }
    }
    return dots == 2 && digits_in_seg > 0;
}

fn is_macos_target(tid: const u8[:]) -> bool {
    return starts_with(tid, "darwin-") || starts_with(tid, "macos-");
}

fn is_mobile_target(tid: const u8[:]) -> bool {
    return starts_with(tid, "android-") || starts_with(tid, "ios-");
}

fn is_mobile_signing_satisfied(is_mobile: bool, require_signed: bool, signed_ok: bool) -> bool
    ensures fail_closed: !(is_mobile && require_signed && !signed_ok) || !result
    ensures passes_when_exempt: !(!is_mobile || !require_signed) || result
    ensures passes_when_signed: !signed_ok || result
{
    if is_mobile && require_signed {
        return signed_ok;
    }
    return true;
}

// Phase 1 Gate: Can we upload binaries and create/update the GitHub Release draft?
fn evaluate_phase1_binary_gate(pol: const ReleasePolicy&, assets: const PlatformAssetStatus[:], out: GateResult&) {
    out.allowed = false;
    out.phase = 1;
    out.missing_count = 0;
    out.blocking_reason = "";

    if !is_valid_semver_tag(pol.expected_tag[..]) {
        out.blocking_reason = "invalid release tag format (expected vX.Y.Z)";
        return;
    }
    if pol.expected_commit.len < 7 {
        out.blocking_reason = "expected_commit SHA is required";
        return;
    }

    var req_seen: i32 = 0;
    for i in assets.len {
        let a = assets[i];
        if !a.required { continue; }
        req_seen += 1;
        if a.commit_sha[..] != pol.expected_commit[..] {
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("commit mismatch on ", a.target_id[..])[..], 127);
            }
            continue;
        }
        if !a.has_installer || !a.has_archive || !a.has_checksums {
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("missing installer/archive/checksums on ", a.target_id[..])[..], 127);
            }
            continue;
        }
        if !a.tests_passed {
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("smoke tests failed on ", a.target_id[..])[..], 127);
            }
            continue;
        }
        if pol.require_macos_signed && is_macos_target(a.target_id[..]) && !a.signed_notarized {
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("macOS signing/notarization required on ", a.target_id[..])[..], 127);
            }
            continue;
        }
        if !is_mobile_signing_satisfied(is_mobile_target(a.target_id[..]), pol.require_mobile_signed, a.signed_notarized) {
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("mobile signing verification required on ", a.target_id[..])[..], 127);
            }
            continue;
        }
    }

    if req_seen == 0 {
        out.blocking_reason = "no required target platforms configured";
        return;
    }
    if out.missing_count == 0 {
        out.allowed = true;
        out.blocking_reason = "ok";
    }
}

// Phase 2 Barrier: Update feeds (*.json) may ONLY publish after EVERY required target's binaries are uploaded AND verified.
fn evaluate_phase2_feed_gate(pol: const ReleasePolicy&, assets: const PlatformAssetStatus[:], out: GateResult&) {
    evaluate_phase1_binary_gate(pol, assets, out);
    out.phase = 2;
    if !out.allowed { return; }

    out.allowed = false;
    out.blocking_reason = "";
    var missing_feeds: i32 = 0;
    var unverified_bins: i32 = 0;
    for i in assets.len {
        let a = assets[i];
        if !a.required { continue; }
        if !a.has_feed {
            missing_feeds += 1;
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("missing update feed manifest on ", a.target_id[..])[..], 127);
            }
        } else if !a.binary_uploaded || !a.binary_verified {
            unverified_bins += 1;
            out.missing_count += 1;
            if out.blocking_reason.len == 0 {
                out.blocking_reason = kboot_ddd::clip(str("two-phase barrier: binaries not uploaded+verified on ", a.target_id[..])[..], 127);
            }
        }
    }
    if can_publish_feeds(true, missing_feeds, unverified_bins) {
        out.allowed = true;
        out.blocking_reason = "ok";
    }
}

// Phase 3 Verdict: True iff all required platforms have published feeds verified by public download readback.
fn is_release_fully_verified(assets: const PlatformAssetStatus[:]) -> bool {
    var req_seen: i32 = 0;
    for i in assets.len {
        let a = assets[i];
        if !a.required { continue; }
        req_seen += 1;
        if !a.binary_uploaded || !a.binary_verified || !a.feed_published || !a.public_verified {
            return false;
        }
    }
    return req_seen > 0;
}
