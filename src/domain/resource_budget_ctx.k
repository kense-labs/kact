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

    if proj_ram + pol.reserve_host_ram_mb > eff_total {
        out.reason_code = "host_ram_limit";
        return;
    }

    out.admitted = true;
    out.reason_code = "ok";
}

// Compute safe clamped VM concurrency for UI / CLI matrix runs on this host.
fn compute_safe_vm_concurrency(pol: const HostBudgetPolicy&, requested: i32, avg_vm_ram_mb: i64) -> i32 {
    var eff = requested;
    if eff < 1 { eff = 1; }
    if eff > pol.max_parallel_vms { eff = pol.max_parallel_vms; }
    if avg_vm_ram_mb > 0 {
        let by_ram = (pol.max_guest_ram_mb / avg_vm_ram_mb) as! i32;
        if by_ram < 1 { return 1; }
        if eff > by_ram { eff = by_ram; }
    }
    return eff;
}

// Estimate whether a requested multi-target matrix exceeds host RAM ceiling if run all at once.
fn estimate_matrix_peak_ram_mb(pol: const HostBudgetPolicy&, has_macos: bool, vm_count: i32,
                               vm_concurrency: i32, per_vm_ram_mb: i64) -> i64 {
    let eff_vm = if vm_count < vm_concurrency { vm_count } else { vm_concurrency };
    let clamped_vm = if eff_vm < 0 { 0 } else { eff_vm };
    let nat_mb: i64 = if has_macos { 5632 } else { 0 };
    return pol.reserve_host_ram_mb + nat_mb + clamped_vm * per_vm_ram_mb;
}
