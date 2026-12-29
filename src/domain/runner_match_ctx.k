// Domain Layer (ZERO I/O): Multi-Label Runner Matching & Cross-Compile Route Resolution.
// Solves runner_env.k's single-label lookup limitation with full GitHub Actions subset matching:
// a runner matches `runs-on: [l1, l2, ...]` iff its label set is a superset of all required labels.

namespace runner_match_ctx;

import std;
import kboot_ddd;

let KIND_LOCAL_NATIVE: i32   = 1;
let KIND_SSH_REMOTE: i32     = 3;
let KIND_KRUN_CONTAINER: i32 = 4;
let KIND_CROSS_BRIDGE: i32   = 5;
let KIND_KVMM_VM: i32        = 6;
let KIND_KNIX_SANDBOX: i32   = 7;

let ACCEL_NATIVE: i32        = 1;
let ACCEL_HVF: i32           = 2;
let ACCEL_CONTAINER: i32     = 3;
let ACCEL_SSH: i32           = 4;
let ACCEL_FALLBACK: i32      = 5;
let ACCEL_KNIX_ZEROHV: i32   = 6;
let ACCEL_KVMM_HVF: i32      = 7;
let ACCEL_KVMM_TSO_X64: i32  = 8;

struct RunnerProfile {
    id: u8[..63] = "",
    kind: i32 = 1,
    os: u8[..15] = "macos",      // macos | linux | windows
    arch: u8[..15] = "arm64",    // arm64 | x64
    accel: i32 = 1,              // ACCEL_*
    labels: u8[..255] = "",      // comma-separated labels
    max_cpus: i32 = 4,
    ram_mb: i32 = 6144,
    supports_gui: bool = false,
    healthy: bool = true,
}

struct CrossRouteRule {
    target_id: u8[..31] = "",      // e.g. linux-x64, win32-x64, win32-arm64
    compile_runner: u8[..63] = "", // e.g. krun-arm64
    verify_runner: u8[..63] = "",  // e.g. krun-amd64, win-x64, win-arm64
    artifact_glob: u8[..127] = "",
}

fn eq_ci(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        let ca = if a[i] >= 'A' && a[i] <= 'Z' { a[i] + 32 } else { a[i] };
        let cb = if b[i] >= 'A' && b[i] <= 'Z' { b[i] + 32 } else { b[i] };
        if ca != cb { return false; }
    }
    return true;
}

// Normalize architecture synonyms so "amd64"/"x86_64"/"x64" and "aarch64"/"arm64" match transparently.
fn canonical_label(raw: const u8[:]) -> const u8[:] {
    let s = trim(raw);
    if eq_ci(s, "amd64") || eq_ci(s, "x86_64") || eq_ci(s, "x64") { return "x64"; }
    if eq_ci(s, "aarch64") || eq_ci(s, "arm64") { return "arm64"; }
    if eq_ci(s, "darwin") || eq_ci(s, "macos") { return "macos"; }
    if eq_ci(s, "win32") || eq_ci(s, "windows") { return "windows"; }
    return s;
}

fn csv_has_label(csv: const u8[:], wanted_raw: const u8[:]) -> bool {
    let wanted = canonical_label(wanted_raw);
    if wanted.len == 0 { return true; }
    var pos: i64 = 0;
    while pos <= csv.len {
        var end = pos;
        while end < csv.len && csv[end] != ',' { end += 1; }
        let tok = canonical_label(csv[pos..end]);
        if tok.len > 0 && eq_ci(tok, wanted) {
            return true;
        }
        pos = end + 1;
    }
    return false;
}

// Returns true iff every non-empty label in `required_csv` exists in `runner_csv`.
fn runner_matches_all_labels(runner_csv: const u8[:], required_csv: const u8[:]) -> bool {
    var pos: i64 = 0;
    var req_count: i32 = 0;
    while pos <= required_csv.len {
        var end = pos;
        while end < required_csv.len && required_csv[end] != ',' { end += 1; }
        let tok = trim(required_csv[pos..end]);
        if tok.len > 0 {
            req_count += 1;
            if !csv_has_label(runner_csv, tok) {
                return false;
            }
        }
        pos = end + 1;
    }
    return req_count > 0;
}

// Lower rank number = faster / more preferred execution backend.
// Strictly ranks native -> knix zero-HV -> kvmm HVF -> kvmm TSO x64 -> HVF -> container -> ssh -> fallback.
fn accel_rank(accel: i32) -> i32
    ensures bounded: result >= 1 && result <= 8
    ensures native_first: !(accel == 1) || result == 1
    ensures knix_beats_kvmm: !(accel == 6) || result == 2
    ensures kvmm_beats_hvf: !(accel == 7) || result == 3
    ensures tso_x64_beats_fallback: !(accel == 8) || result == 4
    ensures fallback_last: !(accel == 5) || result == 8
{
    if accel == ACCEL_NATIVE { return 1; }
    if accel == ACCEL_KNIX_ZEROHV { return 2; }
    if accel == ACCEL_KVMM_HVF { return 3; }
    if accel == ACCEL_KVMM_TSO_X64 { return 4; }
    if accel == ACCEL_HVF { return 5; }
    if accel == ACCEL_CONTAINER { return 6; }
    if accel == ACCEL_SSH { return 7; }
    return 8;
}

// Pick the best matching healthy runner for a job's `runs-on` label CSV.
fn select_best_runner(required_csv: const u8[:], require_gui: bool,
                      runners: const RunnerProfile[:], out_idx: i32&) -> bool {
    out_idx = -1;
    var best_rank: i32 = 999;
    for i in runners.len {
        let r = runners[i];
        if !r.healthy { continue; }
        if require_gui && !r.supports_gui { continue; }
        if !runner_matches_all_labels(r.labels[..], required_csv) { continue; }
        let rk = accel_rank(r.accel);
        if out_idx < 0 || rk < best_rank {
            out_idx = i as! i32;
            best_rank = rk;
        }
    }
    return out_idx >= 0;
}

fn resolve_cross_route(target_id: const u8[:], routes: const CrossRouteRule[:], out_idx: i32&) -> bool {
    out_idx = -1;
    for i in routes.len {
        if eq_ci(routes[i].target_id[..], target_id) {
            out_idx = i as! i32;
            return true;
        }
    }
    return false;
}

fn accel_name(accel: i32) -> const u8[:] {
    if accel == ACCEL_NATIVE { return "native"; }
    if accel == ACCEL_KNIX_ZEROHV { return "knix-zero-hv"; }
    if accel == ACCEL_KVMM_HVF { return "kvmm-hvf"; }
    if accel == ACCEL_KVMM_TSO_X64 { return "kvmm-tso-x64"; }
    if accel == ACCEL_HVF { return "hvf"; }
    if accel == ACCEL_CONTAINER { return "container"; }
    if accel == ACCEL_SSH { return "ssh"; }
    return "fallback";
}

fn kind_name(kind: i32) -> const u8[:] {
    if kind == KIND_LOCAL_NATIVE { return "local_native"; }
    if kind == KIND_SSH_REMOTE { return "ssh_remote"; }
    if kind == KIND_KRUN_CONTAINER { return "krun_container"; }
    if kind == KIND_CROSS_BRIDGE { return "cross_bridge"; }
    if kind == KIND_KVMM_VM { return "kvmm_vm"; }
    if kind == KIND_KNIX_SANDBOX { return "knix_sandbox"; }
    return "unknown";
}
