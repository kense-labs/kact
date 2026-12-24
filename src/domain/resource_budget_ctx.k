// Domain Layer (ZERO I/O): 32 GiB Apple Silicon Memory-Pressure-Aware Resource Budget Scheduler.
// Prevents concurrent QEMU VMs + native Rust/LLVM compilation from exhausting host RAM or causing swap thrashing.
// Formally verified via specs/tla/VmLeaseAndBudget.tla and CBMC bounds checks.

namespace resource_budget_ctx;

import std;
import kboot_ddd;

struct HostBudgetPolicy {
    total_ram_mb: i64 = 32768,
    reserve_host_ram_mb: i64 = 7168,   // Always preserve >= 7 GiB for macOS + GUI session
    max_guest_ram_mb: i64 = 13312,     // <= 2x 6 GiB VMs (+ overhead) concurrently
    max_parallel_vms: i32 = 2,
    max_parallel_native: i32 = 1,
    swap_pause_mb: i64 = 4096,         // Pause new heavy dispatches if macOS swap >= 4 GiB
    min_free_disk_gb: i64 = 30,        // External NVMe safety floor
}

struct HostSnapshot {
    total_ram_mb: i64 = 32768,
    used_ram_mb: i64 = 7168,
    swap_used_mb: i64 = 0,
    free_disk_gb: i64 = 100,
    active_vms: i32 = 0,
    active_guest_ram_mb: i64 = 0,
    active_native_jobs: i32 = 0,
}

struct JobClaim {
    is_vm: bool = false,
    vm_already_running: bool = false,
    is_native_compile: bool = false,
    ram_mb: i64 = 0,
    cpu_cores: i32 = 1,
}

struct AdmissionVerdict {
    admitted: bool = false,
    reason_code: u8[..31] = "",
    projected_ram_mb: i64 = 0,
    projected_guest_ram_mb: i64 = 0,
}

fn is_ram_budget_ok(used_mb: i64, delta_mb: i64, reserve_mb: i64, total_mb: i64) -> bool
    requires bounded: used_mb >= 0 && used_mb <= 1048576 && delta_mb >= 0 && delta_mb <= 131072 && reserve_mb >= 0 && reserve_mb <= 1048576 && total_mb >= 0 && total_mb <= 2097152
    ensures exact: result == ((used_mb + delta_mb + reserve_mb) <= total_mb)
{
    return (used_mb + delta_mb + reserve_mb) <= total_mb;
}

fn clamp_vm_concurrency(requested: i32, max_parallel: i32, ram_cap: i32) -> i32
    requires valid_caps: max_parallel >= 1 && max_parallel <= 64 && ram_cap >= 1 && ram_cap <= 64
    ensures at_least_one: result >= 1
    ensures within_parallel: result <= max_parallel
    ensures within_ram_cap: result <= ram_cap
{
    var eff = requested;
    if eff < 1 { eff = 1; }
    if eff > max_parallel { eff = max_parallel; }
    if eff > ram_cap { eff = ram_cap; }
    return eff;
}

// Fail-closed admission check for scheduling a new job onto the local host or a QEMU VM.
fn evaluate_admission(pol: const HostBudgetPolicy&, snap: const HostSnapshot&,
                      claim: const JobClaim&, out: AdmissionVerdict&) {
    out.admitted = false;
    out.reason_code = "";
    out.projected_ram_mb = snap.used_ram_mb;
    out.projected_guest_ram_mb = snap.active_guest_ram_mb;

    // Bounds & overflow defense
    if claim.ram_mb < 0 || claim.ram_mb > 131072 || pol.total_ram_mb <= 0 || pol.reserve_host_ram_mb < 0 {
        out.reason_code = "invalid_claim";
        return;
    }
    if snap.free_disk_gb < pol.min_free_disk_gb {
        out.reason_code = "disk_low";
        return;
    }
    if snap.swap_used_mb >= pol.swap_pause_mb {
        out.reason_code = "swap_pressure";
        return;
    }

    if claim.is_native_compile && snap.active_native_jobs >= pol.max_parallel_native {
        out.reason_code = "native_slot_full";
        return;
    }

    let delta_guest_mb: i64 = if claim.is_vm && !claim.vm_already_running { claim.ram_mb } else { 0 };
    let delta_host_mb: i64 = if claim.is_vm && claim.vm_already_running { 0 } else { claim.ram_mb };

    if claim.is_vm && !claim.vm_already_running {
        if snap.active_vms >= pol.max_parallel_vms {
            out.reason_code = "vm_count_limit";
            return;
        }
        if snap.active_guest_ram_mb + delta_guest_mb > pol.max_guest_ram_mb {
            out.reason_code = "guest_ram_limit";
            return;
        }
    }

    let eff_total = if snap.total_ram_mb > 0 && snap.total_ram_mb < pol.total_ram_mb {
        snap.total_ram_mb
    } else {
        pol.total_ram_mb
    };
    let proj_ram = snap.used_ram_mb + delta_host_mb;
    out.projected_ram_mb = proj_ram;
    out.projected_guest_ram_mb = snap.active_guest_ram_mb + delta_guest_mb;

    if !is_ram_budget_ok(snap.used_ram_mb, delta_host_mb, pol.reserve_host_ram_mb, eff_total) {
        out.reason_code = "host_ram_limit";
        return;
    }

    out.admitted = true;
    out.reason_code = "ok";
}

// Compute safe clamped VM concurrency for UI / CLI matrix runs on this host.
fn compute_safe_vm_concurrency(pol: const HostBudgetPolicy&, requested: i32, avg_vm_ram_mb: i64) -> i32 {
    let max_p: i32 = if pol.max_parallel_vms < 1 { 1 } else if pol.max_parallel_vms > 64 { 64 } else { pol.max_parallel_vms };
    var ram_cap: i32 = max_p;
    if avg_vm_ram_mb > 0 {
        let by_ram_64 = pol.max_guest_ram_mb / avg_vm_ram_mb;
        ram_cap = if by_ram_64 < 1 { 1 } else if by_ram_64 > 64 { 64 } else { by_ram_64 as! i32 };
    }
    return clamp_vm_concurrency(requested, max_p, ram_cap);
}

// Estimate whether a requested multi-target matrix exceeds host RAM ceiling if run all at once.
fn estimate_matrix_peak_ram_mb(pol: const HostBudgetPolicy&, has_macos: bool, vm_count: i32,
                               vm_concurrency: i32, per_vm_ram_mb: i64) -> i64
    requires valid_reserve: pol.reserve_host_ram_mb >= 0 && pol.reserve_host_ram_mb <= 1048576
    requires valid_vm_bounds: vm_count <= 64 && vm_concurrency <= 64
    requires valid_per_vm: per_vm_ram_mb >= 0 && per_vm_ram_mb <= 131072
    ensures above_reserve: result >= pol.reserve_host_ram_mb
    ensures macos_overhead: (!has_macos) || (result >= pol.reserve_host_ram_mb + 5632)
{
    let eff_vm = if vm_count < vm_concurrency { vm_count } else { vm_concurrency };
    let clamped_vm: i64 = if eff_vm < 0 { 0 } else { eff_vm };
    let nat_mb: i64 = if has_macos { 5632 } else { 0 };
    return pol.reserve_host_ram_mb + nat_mb + clamped_vm * per_vm_ram_mb;
}
