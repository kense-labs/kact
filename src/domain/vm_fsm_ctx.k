// Domain Layer (ZERO I/O): Pure-K KVMM VM Lifecycle Finite State Machine, Lease Accounting & Safe-Eject Rules.
// Guarantees:
//   - Zero orphan vTPM / VM PIDs in STOPPED / ERROR states (vTPM runs in-process inside kvmm)
//   - Leases only acquired when VM is READY or BUSY (never while STOPPED / STOPPING / ERROR)
//   - Idle shutdown never fires while active_leases > 0
//   - External NVMe safe eject requires every VM stopped with 0 leases, 0 PIDs, 0 active vTPM instances
// Formally verified via specs/tla/VmLeaseAndBudget.tla.

namespace vm_fsm_ctx;

import std;
import kboot_ddd;

let VM_CREATED: i32      = 0;
let VM_PROVISIONING: i32 = 1;
let VM_STOPPED: i32      = 2;
let VM_STARTING: i32     = 3;
let VM_READY: i32        = 4;
let VM_BUSY: i32         = 5;
let VM_STOPPING: i32     = 6;
let VM_SNAPSHOTTING: i32 = 7;
let VM_ERROR: i32        = 8;
let VM_PAUSED: i32       = 9;

struct VmFsmState {
    state: i32 = 2,          // VM_STOPPED
    active_leases: i32 = 0,
    pid_alive: bool = false,
    vtpm_active: bool = false,
    requires_tpm: bool = false,
    ram_mb: i64 = 6144,
    idle_since_ms: i64 = 0,
}

fn state_name(st: i32) -> const u8[:] {
    if st == VM_CREATED { return "created"; }
    if st == VM_PROVISIONING { return "provisioning"; }
    if st == VM_STOPPED { return "stopped"; }
    if st == VM_STARTING { return "starting"; }
    if st == VM_READY { return "ready"; }
    if st == VM_BUSY { return "busy"; }
    if st == VM_STOPPING { return "stopping"; }
    if st == VM_SNAPSHOTTING { return "snapshotting"; }
    if st == VM_PAUSED { return "paused"; }
    return "error";
}

fn can_start(vm: const VmFsmState&) -> bool
    ensures exact: result == (vm.state == 2 || vm.state == 0 || vm.state == 8)
{
    return vm.state == VM_STOPPED || vm.state == VM_CREATED || vm.state == VM_ERROR;
}

fn transition_start(vm: VmFsmState&) -> bool
    ensures started_live: (!result) || (vm.state == 3 && vm.pid_alive && vm.active_leases == 0 && vm.vtpm_active == vm.requires_tpm)
{
    if !can_start(vm) { return false; }
    vm.state = VM_STARTING;
    vm.active_leases = 0;
    vm.pid_alive = true;
    vm.vtpm_active = vm.requires_tpm;
    vm.idle_since_ms = 0;
    return true;
}

fn transition_ready(vm: VmFsmState&, now_ms: i64) -> bool
    ensures ready_state: (!result) || (vm.state == 4 && vm.active_leases == 0 && vm.idle_since_ms == now_ms)
{
    if vm.state != VM_STARTING || !vm.pid_alive { return false; }
    vm.state = VM_READY;
    vm.active_leases = 0;
    vm.idle_since_ms = now_ms;
    return true;
}

fn acquire_lease(vm: VmFsmState&) -> bool
    requires non_neg_leases: vm.active_leases >= 0 && vm.active_leases < 1000000
    ensures busy_on_acquire: (!result) || (vm.state == 5 && vm.active_leases > 0 && vm.pid_alive)
{
    if (vm.state != VM_READY && vm.state != VM_BUSY) || !vm.pid_alive { return false; }
    vm.active_leases += 1;
    vm.state = VM_BUSY;
    vm.idle_since_ms = 0;
    return true;
}

fn release_lease(vm: VmFsmState&, now_ms: i64) -> bool
    requires non_neg_leases: vm.active_leases >= 0
    ensures stays_non_neg: vm.active_leases >= 0
{
    if vm.active_leases <= 0 { return false; }
    vm.active_leases -= 1;
    if vm.active_leases == 0 && vm.state == VM_BUSY {
        vm.state = VM_READY;
        vm.idle_since_ms = now_ms;
    }
    return true;
}

fn should_idle_shutdown(vm: const VmFsmState&, now_ms: i64, idle_timeout_ms: i64) -> bool
    requires non_neg_times: now_ms >= 0 && vm.idle_since_ms >= 0
    ensures never_while_leased: (!result) || (vm.state == 4 && vm.active_leases == 0 && idle_timeout_ms > 0)
{
    if vm.state != VM_READY || vm.active_leases != 0 || idle_timeout_ms <= 0 { return false; }
    if vm.idle_since_ms <= 0 || now_ms < vm.idle_since_ms { return false; }
    return (now_ms - vm.idle_since_ms) >= idle_timeout_ms;
}

fn transition_stop_begin(vm: VmFsmState&, force: bool) -> bool
    requires non_neg_leases: vm.active_leases >= 0
    ensures stopping_state: (!result) || (vm.state == 6)
    ensures graceful_respects_leases: (!result) || force || (vm.active_leases == 0)
{
    if vm.state == VM_STOPPED || vm.state == VM_CREATED { return false; }
    if !force && vm.active_leases > 0 { return false; }
    vm.state = VM_STOPPING;
    if force { vm.active_leases = 0; }
    return true;
}

fn transition_stopped(vm: VmFsmState&)
    ensures halted_clean: vm.state == 2 && vm.active_leases == 0 && !vm.pid_alive && !vm.vtpm_active
{
    vm.state = VM_STOPPED;
    vm.active_leases = 0;
    vm.pid_alive = false;
    vm.vtpm_active = false;
    vm.idle_since_ms = 0;
}

fn transition_crash(vm: VmFsmState&)
    ensures crashed_clean: vm.state == 8 && vm.active_leases == 0 && !vm.pid_alive && !vm.vtpm_active
{
    vm.state = VM_ERROR;
    vm.active_leases = 0;
    vm.pid_alive = false;
    vm.vtpm_active = false;
    vm.idle_since_ms = 0;
}

fn transition_pause(vm: VmFsmState&) -> bool
    requires non_neg_leases: vm.active_leases >= 0
    ensures paused_clean: (!result) || (vm.state == 9 && vm.active_leases == 0 && vm.pid_alive)
{
    if vm.state != VM_READY || vm.active_leases != 0 || !vm.pid_alive { return false; }
    vm.state = VM_PAUSED;
    return true;
}

fn transition_resume(vm: VmFsmState&, now_ms: i64) -> bool
    ensures resumed_clean: (!result) || (vm.state == 4 && vm.active_leases == 0 && vm.pid_alive && vm.idle_since_ms == now_ms)
{
    if vm.state != VM_PAUSED || vm.active_leases != 0 || !vm.pid_alive { return false; }
    vm.state = VM_READY;
    vm.idle_since_ms = now_ms;
    return true;
}

fn can_live_snapshot(vm: const VmFsmState&) -> bool
    ensures exact_paused: result == (vm.state == 9 && vm.active_leases == 0 && vm.pid_alive)
{
    return vm.state == VM_PAUSED && vm.active_leases == 0 && vm.pid_alive;
}

fn can_snapshot(vm: const VmFsmState&) -> bool
    ensures exact_offline: result == (vm.state == 2 && vm.active_leases == 0 && !vm.pid_alive && !vm.vtpm_active)
{
    return vm.state == VM_STOPPED && vm.active_leases == 0 && !vm.pid_alive && !vm.vtpm_active;
}

fn is_eject_safe(vms: const VmFsmState[:]) -> bool {
    for i in vms.len {
        let v = vms[i];
        let halted = v.state == VM_STOPPED || v.state == VM_CREATED || v.state == VM_ERROR;
        if !halted || v.pid_alive || v.vtpm_active || v.active_leases != 0 {
            return false;
        }
    }
    return true;
}
