// Domain Layer: Pure VM-as-Code Specification, 3-Layer CoW Diff Policy,
// Compliance Gate, and Git Hygiene Validation.
// STRICTLY ZERO I/O (no os, net, sqlite, or process spawning).

namespace vm_spec_ctx;

import std;
import kboot_ddd;

let DIFF_IN_SYNC: i32      = 0;
let DIFF_LOCK_STALE: i32   = 1;
let DIFF_BUILD_LAYER1: i32 = 2;
let DIFF_BUILD_FULL: i32   = 3;
let DIFF_MISSING_VM: i32   = 4;

struct VmProvisionStep {
    name: u8[..63] = "",
    layer: u8[..15] = "tools",       // os | tools
    script: u8[..191] = "",
    env_csv: u8[..255] = "",
}

struct VmSpec {
    name: u8[..63] = "",
    os: u8[..15] = "linux",         // linux | windows
    arch: u8[..15] = "arm64",       // arm64 | x64
    accel: u8[..15] = "hvf",        // hvf | tcg
    vcpus: i32 = 4,
    ram_mb: i32 = 6144,
    disk_gb: i32 = 40,
    uefi: bool = true,
    tpm: bool = false,
    mode: u8[..15] = "persistent",  // persistent | ephemeral
    idle_timeout_sec: i32 = 600,
    labels: u8[..255] = "",
    role: u8[..127] = "",
    base_kind: u8[..31] = "cloudimg", // cloudimg | local-licensed-iso
    base_url: u8[..255] = "",
    base_mirrors: u8[..511] = "",      // comma-separated mirror URLs
    base_sha256: u8[..64] = "",
    base_hint: u8[..127] = "",
    unattend_path: u8[..191] = "",
    ssh_user: u8[..31] = "kact",
    apt_mirror: u8[..127] = "",
    cache_volume: u8[..63] = "",
    cache_mount: u8[..127] = "",
    cache_size_gb: i32 = 40,
    os_layer_hash: u8[..64] = "",
    tools_layer_hash: u8[..64] = "",
    spec_hash: u8[..64] = "",
    provision_count: i32 = 0,
    verify_count: i32 = 0,
}

struct VmLockEntry {
    name: u8[..63] = "",
    spec_hash: u8[..64] = "",
    os_layer_hash: u8[..64] = "",
    tools_layer_hash: u8[..64] = "",
    base_sha256: u8[..64] = "",
    verified_tools: u8[..255] = "",
}

struct VmDiffResult {
    action: i32 = 0,
    needs_layer0: bool = false,
    needs_layer1: bool = false,
    lock_drifted: bool = false,
    preserves_cache: bool = true,
    reason: u8[..191] = "",
}

struct HygieneReport {
    clean: bool = true,
    violation_count: i32 = 0,
    first_violation: u8[..191] = "",
}

fn diff_action_str(action: i32) -> const u8[:] {
    if action == DIFF_IN_SYNC { return "in_sync"; }
    if action == DIFF_LOCK_STALE { return "lock_stale"; }
    if action == DIFF_BUILD_LAYER1 { return "rebuild_layer1"; }
    if action == DIFF_BUILD_FULL { return "rebuild_full"; }
    return "missing_vm";
}

// Compliance Red Line: Never export licensed/proprietary Windows boxes for distribution.
fn can_export_box(spec: const VmSpec&) -> bool {
    if spec.os[..] == "windows" { return false; }
    if spec.base_kind[..] == "local-licensed-iso" { return false; }
    return spec.name.len > 0;
}

// Safety Invariant: Never discard/reset Layer 2 overlay while a build lease or live QEMU owns it.
fn can_reset_overlay(active_leases: i32, vm_state: const u8[:]) -> bool {
    if active_leases > 0 { return false; }
    if vm_state == "running" || vm_state == "busy" || vm_state == "starting" || vm_state == "stopping" {
        return false;
    }
    return true;
}

// Safety Invariant: Provisioning Layer 1 or resetting Layer 2 NEVER wipes detached cache volume.
fn preserves_cache_volume(spec: const VmSpec&) -> bool {
    return spec.cache_volume.len > 0;
}

// Pure Diff Engine: Computes minimal layer rebuild plan (Layer 0 vs Layer 1 vs Lock-only vs In-Sync).
fn compute_diff(spec: const VmSpec&, lock: const VmLockEntry&, has_lock: bool,
                local_exists: bool, local_os_hash: const u8[:], local_tools_hash: const u8[:]) -> VmDiffResult {
    var r = VmDiffResult {
        preserves_cache: true,
        ..
    };
    let lock_ok = has_lock && lock.spec_hash.len > 0 && lock.spec_hash[..] == spec.spec_hash[..] &&
                  lock.os_layer_hash[..] == spec.os_layer_hash[..] &&
                  lock.tools_layer_hash[..] == spec.tools_layer_hash[..];
    r.lock_drifted = !lock_ok;

    if !local_exists {
        r.action = DIFF_MISSING_VM;
        r.needs_layer0 = true;
        r.needs_layer1 = true;
        r.reason = "VM declared in .kact/vms.kcl is not yet provisioned locally";
        return r;
    }

    let l0_match = local_os_hash.len > 0 && local_os_hash == spec.os_layer_hash[..];
    let l1_match = local_tools_hash.len > 0 && local_tools_hash == spec.tools_layer_hash[..];

    if !l0_match {
        r.action = DIFF_BUILD_FULL;
        r.needs_layer0 = true;
        r.needs_layer1 = true;
        r.reason = "Layer 0 OS base or base_image SHA-256 changed; full L0+L1 bake required";
        return r;
    }

    if !l1_match {
        r.action = DIFF_BUILD_LAYER1;
        r.needs_layer0 = false;
        r.needs_layer1 = true;
        r.reason = "Layer 0 OS base unchanged; fast Layer 1 toolchain CoW re-bake only";
        return r;
    }

    if r.lock_drifted {
        r.action = DIFF_LOCK_STALE;
        r.needs_layer0 = false;
        r.needs_layer1 = false;
        r.reason = "Local templates match spec, but .kact/vms.lock is missing or out of date";
        return r;
    }

    r.action = DIFF_IN_SYNC;
    r.needs_layer0 = false;
    r.needs_layer1 = false;
    r.reason = "Local 3-layer CoW templates and .kact/vms.lock match .kact/vms.kcl";
    return r;
}

fn record_violation(rep: HygieneReport&, msg: const u8[:]) {
    rep.clean = false;
    rep.violation_count += 1;
    if rep.first_violation.len == 0 {
        rep.first_violation = kboot_ddd::clip(msg, 191);
    }
}

// Pure Git Hygiene Validator: Reject host absolute paths, private keys, tokens, or raw passwords in Git-tracked VM specs.
fn validate_git_hygiene(content: const u8[:], rep: HygieneReport&) {
    if find(content, "BEGIN OPENSSH PRIVATE KEY") >= 0 || find(content, "BEGIN RSA PRIVATE KEY") >= 0 ||
       find(content, "BEGIN EC PRIVATE KEY") >= 0 || find(content, "BEGIN PRIVATE KEY") >= 0 {
        record_violation(rep, "private key material forbidden in Git-tracked VM spec");
    }
    if find(content, "ghp_") >= 0 || find(content, "github_pat_") >= 0 || find(content, "AKIA") >= 0 {
        record_violation(rep, "API token or cloud access key forbidden in Git-tracked VM spec");
    }
    if find(content, "/Volumes/") >= 0 {
        record_violation(rep, "host-specific /Volumes/ absolute path forbidden; use ${env.KACT_VM_ROOT}");
    }
    if find(content, "/Users/") >= 0 {
        record_violation(rep, "host-specific /Users/ absolute path forbidden in Git-tracked VM spec");
    }
    // Check for literal non-placeholder password assignments (`password = "..."` without `${`)
    var pos: i64 = 0;
    while pos < content.len {
        var end = pos;
        while end < content.len && content[end] != '\n' { end += 1; }
        let ln = trim(content[pos..end]);
        pos = end + 1;
        if ln.len == 0 || ln[0] == '#' || (ln.len >= 2 && ln[0] == '/' && ln[1] == '/') { continue; }
        let p_idx = find(ln, "password");
        if p_idx >= 0 {
            let eq = find(ln[p_idx..], "=");
            if eq > 0 && find(ln[p_idx + eq..], "\"") >= 0 && find(ln[p_idx + eq..], "${") < 0 && find(ln[p_idx + eq..], "__EPHEMERAL") < 0 {
                record_violation(rep, "hardcoded password literal forbidden; inject ephemeral password at seed.iso time");
            }
        }
    }
}
