------------------------ MODULE VmLeaseAndBudget ------------------------
\* sync: f10087e4a7ec
(*
 * Formal TLA+ Specification of kact's QEMU VM Lifecycle FSM, Lease Accounting,
 * 32 GiB Host Memory Budget Scheduler, and External NVMe Safe-Eject Gate.
 *
 * Proves 5 invariants:
 *   1. GuestRamWithinBudget: active guest RAM never exceeds MaxGuestRamUnits.
 *   2. MaxParallelVmsRespected: concurrently running VMs never exceed MaxParallelVms.
 *   3. NoOrphanSwtpmOrPid: STOPPED and ERROR VMs have 0 PIDs, 0 swtpm processes, 0 leases.
 *   4. ActiveLeaseImpliesBusyAndAlive: any active lease requires BUSY state and live PID.
 *   5. EjectSafeMeansAllHalted: external-disk eject is never granted while any VM/PID/swtpm/lease lives.
 *)
EXTENDS Naturals, FiniteSets

CONSTANTS NumVms, MaxParallelVms, MaxGuestRamUnits, MaxLeases, MaxSteps

\* anchor vmState: src/domain/vm_fsm_ctx.k:25@f10087e4a7ec
\* anchor leases: src/domain/vm_fsm_ctx.k:26@f10087e4a7ec
\* anchor pidAlive: src/domain/vm_fsm_ctx.k:27@f10087e4a7ec
\* anchor swtpmRunning: src/domain/vm_fsm_ctx.k:28@f10087e4a7ec
\* anchor requiresTpm: src/domain/vm_fsm_ctx.k:29@f10087e4a7ec
\* anchor guestRamUsed: src/domain/resource_budget_ctx.k:26@f10087e4a7ec
\* anchor swapPressure: src/domain/resource_budget_ctx.k:62@f10087e4a7ec
\* anchor ejectRequested: src/domain/vm_fsm_ctx.k:120@f10087e4a7ec
\* anchor steps: model-only — bounded step budget for finite-state exploration
VARIABLES
    vmState,
    leases,
    pidAlive,
    swtpmRunning,
    requiresTpm,
    guestRamUsed,
    swapPressure,
    ejectRequested,
    steps

vars == <<vmState, leases, pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure, ejectRequested, steps>>

VMs == 1..NumVms

ActiveVms == {v \in VMs : vmState[v] \in {"STARTING", "READY", "BUSY", "STOPPING"}}

AllHalted ==
    \A v \in VMs :
        /\ vmState[v] \in {"STOPPED", "ERROR"}
        /\ ~pidAlive[v]
        /\ ~swtpmRunning[v]
        /\ leases[v] = 0

Init ==
    /\ vmState = [v \in VMs |-> "STOPPED"]
    /\ leases = [v \in VMs |-> 0]
    /\ pidAlive = [v \in VMs |-> FALSE]
    /\ swtpmRunning = [v \in VMs |-> FALSE]
    /\ requiresTpm = [v \in VMs |-> (v > 1)]
    /\ guestRamUsed = 0
    /\ swapPressure = FALSE
    /\ ejectRequested = FALSE
    /\ steps = 0

\* anchor StartVm: src/domain/vm_fsm_ctx.k:50-58@f10087e4a7ec
\* anchor StartVm: src/domain/resource_budget_ctx.k:75-84@f10087e4a7ec
StartVm(v) ==
    /\ steps < MaxSteps
    /\ ~ejectRequested
    /\ ~swapPressure
    /\ vmState[v] \in {"STOPPED", "ERROR"}
    /\ Cardinality(ActiveVms) < MaxParallelVms
    /\ guestRamUsed + 1 <= MaxGuestRamUnits
    /\ vmState' = [vmState EXCEPT ![v] = "STARTING"]
    /\ leases' = [leases EXCEPT ![v] = 0]
    /\ pidAlive' = [pidAlive EXCEPT ![v] = TRUE]
    /\ swtpmRunning' = [swtpmRunning EXCEPT ![v] = requiresTpm[v]]
    /\ guestRamUsed' = guestRamUsed + 1
    /\ steps' = steps + 1
    /\ UNCHANGED <<requiresTpm, swapPressure, ejectRequested>>

\* anchor VmReady: src/domain/vm_fsm_ctx.k:60-66@f10087e4a7ec
VmReady(v) ==
    /\ steps < MaxSteps
    /\ vmState[v] = "STARTING"
    /\ pidAlive[v]
    /\ vmState' = [vmState EXCEPT ![v] = "READY"]
    /\ steps' = steps + 1
    /\ UNCHANGED <<leases, pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure, ejectRequested>>

\* anchor AcquireLease: src/domain/vm_fsm_ctx.k:68-74@f10087e4a7ec
AcquireLease(v) ==
    /\ steps < MaxSteps
    /\ ~ejectRequested
    /\ vmState[v] \in {"READY", "BUSY"}
    /\ pidAlive[v]
    /\ leases[v] < MaxLeases
    /\ leases' = [leases EXCEPT ![v] = leases[v] + 1]
    /\ vmState' = [vmState EXCEPT ![v] = "BUSY"]
    /\ steps' = steps + 1
    /\ UNCHANGED <<pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure, ejectRequested>>

\* anchor ReleaseLease: src/domain/vm_fsm_ctx.k:76-84@f10087e4a7ec
ReleaseLease(v) ==
    /\ steps < MaxSteps
    /\ leases[v] > 0
    /\ leases' = [leases EXCEPT ![v] = leases[v] - 1]
    /\ vmState' = [vmState EXCEPT ![v] = IF leases[v] = 1 /\ vmState[v] = "BUSY" THEN "READY" ELSE vmState[v]]
    /\ steps' = steps + 1
    /\ UNCHANGED <<pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure, ejectRequested>>

\* anchor IdleShutdownBegin: src/domain/vm_fsm_ctx.k:86-98@f10087e4a7ec
IdleShutdownBegin(v) ==
    /\ steps < MaxSteps
    /\ vmState[v] = "READY"
    /\ leases[v] = 0
    /\ vmState' = [vmState EXCEPT ![v] = "STOPPING"]
    /\ steps' = steps + 1
    /\ UNCHANGED <<leases, pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure, ejectRequested>>

\* anchor ForceStopBegin: src/domain/vm_fsm_ctx.k:92-98@f10087e4a7ec
ForceStopBegin(v) ==
    /\ steps < MaxSteps
    /\ vmState[v] \in {"STARTING", "READY", "BUSY"}
    /\ vmState' = [vmState EXCEPT ![v] = "STOPPING"]
    /\ leases' = [leases EXCEPT ![v] = 0]
    /\ steps' = steps + 1
    /\ UNCHANGED <<pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure, ejectRequested>>

\* anchor CompleteStop: src/domain/vm_fsm_ctx.k:100-106@f10087e4a7ec
CompleteStop(v) ==
    /\ steps < MaxSteps
    /\ vmState[v] = "STOPPING"
    /\ vmState' = [vmState EXCEPT ![v] = "STOPPED"]
    /\ leases' = [leases EXCEPT ![v] = 0]
    /\ pidAlive' = [pidAlive EXCEPT ![v] = FALSE]
    /\ swtpmRunning' = [swtpmRunning EXCEPT ![v] = FALSE]
    /\ guestRamUsed' = IF guestRamUsed > 0 THEN guestRamUsed - 1 ELSE 0
    /\ steps' = steps + 1
    /\ UNCHANGED <<requiresTpm, swapPressure, ejectRequested>>

\* anchor VmCrash: src/domain/vm_fsm_ctx.k:108-114@f10087e4a7ec
VmCrash(v) ==
    /\ steps < MaxSteps
    /\ vmState[v] \in {"STARTING", "READY", "BUSY", "STOPPING"}
    /\ vmState' = [vmState EXCEPT ![v] = "ERROR"]
    /\ leases' = [leases EXCEPT ![v] = 0]
    /\ pidAlive' = [pidAlive EXCEPT ![v] = FALSE]
    /\ swtpmRunning' = [swtpmRunning EXCEPT ![v] = FALSE]
    /\ guestRamUsed' = IF guestRamUsed > 0 THEN guestRamUsed - 1 ELSE 0
    /\ steps' = steps + 1
    /\ UNCHANGED <<requiresTpm, swapPressure, ejectRequested>>

\* anchor ToggleSwapPressure: src/domain/resource_budget_ctx.k:62-65@f10087e4a7ec
ToggleSwapPressure ==
    /\ steps < MaxSteps
    /\ swapPressure' = ~swapPressure
    /\ steps' = steps + 1
    /\ UNCHANGED <<vmState, leases, pidAlive, swtpmRunning, requiresTpm, guestRamUsed, ejectRequested>>

\* anchor RequestEject: src/domain/vm_fsm_ctx.k:120-129@f10087e4a7ec
RequestEject ==
    /\ steps < MaxSteps
    /\ ~ejectRequested
    /\ AllHalted
    /\ ejectRequested' = TRUE
    /\ steps' = steps + 1
    /\ UNCHANGED <<vmState, leases, pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure>>

\* anchor ClearEject: model-only — re-mount external volume to resume builds
ClearEject ==
    /\ steps < MaxSteps
    /\ ejectRequested
    /\ ejectRequested' = FALSE
    /\ steps' = steps + 1
    /\ UNCHANGED <<vmState, leases, pidAlive, swtpmRunning, requiresTpm, guestRamUsed, swapPressure>>

\* anchor Done: model-only — bounded horizon terminal stuttering
Done ==
    /\ steps = MaxSteps
    /\ UNCHANGED vars

Next ==
    \/ (\E v \in VMs :
           \/ StartVm(v)
           \/ VmReady(v)
           \/ AcquireLease(v)
           \/ ReleaseLease(v)
           \/ IdleShutdownBegin(v)
           \/ ForceStopBegin(v)
           \/ CompleteStop(v)
           \/ VmCrash(v))
    \/ ToggleSwapPressure
    \/ RequestEject
    \/ ClearEject
    \/ Done

Spec == Init /\ [][Next]_vars

GuestRamWithinBudget == guestRamUsed <= MaxGuestRamUnits

MaxParallelVmsRespected == Cardinality(ActiveVms) <= MaxParallelVms

NoOrphanSwtpmOrPid ==
    \A v \in VMs :
        vmState[v] \in {"STOPPED", "ERROR"} => (~pidAlive[v] /\ ~swtpmRunning[v] /\ leases[v] = 0)

ActiveLeaseImpliesBusyAndAlive ==
    \A v \in VMs :
        leases[v] > 0 => (vmState[v] = "BUSY" /\ pidAlive[v])

EjectSafeMeansAllHalted ==
    ejectRequested => AllHalted

=============================================================================
