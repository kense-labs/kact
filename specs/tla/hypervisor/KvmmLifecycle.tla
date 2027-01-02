---- MODULE KvmmLifecycle ----
EXTENDS Naturals

CONSTANTS MaxVcpus, MaxOps

VARIABLES
    vmState,        \* 0=INIT, 1=CONFIGURED, 2=RUNNING, 3=PAUSED, 4=STOPPED
    ramMapped,      \* BOOLEAN
    gicCreated,     \* BOOLEAN
    vcpusCreated,   \* 0..MaxVcpus
    onlineVcpus,    \* 0..MaxVcpus (PSCI online vCPUs: starts at 1 on boot, grows via CpuOn, shrinks via CpuOff)
    activeVcpus,    \* 0..MaxVcpus (currently inside hv_vcpu_run)
    snapInProgress, \* BOOLEAN (true while coordinator collects SMP vCPU regs + writes KVMS v2 SHA-256 snapshot)
    snapCount,      \* 0..MaxOps
    restored,       \* BOOLEAN
    ops

vars == <<vmState, ramMapped, gicCreated, vcpusCreated, onlineVcpus, activeVcpus, snapInProgress, snapCount, restored, ops>>

Init ==
    /\ vmState = 0
    /\ ramMapped = FALSE
    /\ gicCreated = FALSE
    /\ vcpusCreated = 0
    /\ onlineVcpus = 0
    /\ activeVcpus = 0
    /\ snapInProgress = FALSE
    /\ snapCount = 0
    /\ restored = FALSE
    /\ ops = 0

MapRamAndCreateGic ==
    /\ ops < MaxOps
    /\ vmState = 0
    /\ ~ramMapped
    /\ ~gicCreated
    /\ vcpusCreated = 0
    /\ ramMapped' = TRUE
    /\ gicCreated' = TRUE
    /\ vmState' = 1
    /\ UNCHANGED <<vcpusCreated, onlineVcpus, activeVcpus, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

CreateVcpu ==
    /\ ops < MaxOps
    /\ vmState = 1
    /\ gicCreated
    /\ vcpusCreated < MaxVcpus
    /\ vcpusCreated' = vcpusCreated + 1
    /\ UNCHANGED <<vmState, ramMapped, gicCreated, onlineVcpus, activeVcpus, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

RestoreSnapshot ==
    /\ ops < MaxOps
    /\ vmState = 1
    /\ ramMapped
    /\ gicCreated
    /\ vcpusCreated > 0
    /\ activeVcpus = 0
    /\ ~snapInProgress
    /\ ~restored
    /\ restored' = TRUE
    /\ onlineVcpus' = 1
    /\ UNCHANGED <<vmState, ramMapped, gicCreated, vcpusCreated, activeVcpus, snapInProgress, snapCount>>
    /\ ops' = ops + 1

StartRun ==
    /\ ops < MaxOps
    /\ vmState \in {1, 3}
    /\ ~snapInProgress
    /\ ramMapped /\ gicCreated /\ vcpusCreated > 0
    /\ vmState' = 2
    /\ onlineVcpus' = IF onlineVcpus = 0 THEN 1 ELSE onlineVcpus
    /\ activeVcpus' = IF onlineVcpus = 0 THEN 1 ELSE onlineVcpus
    /\ UNCHANGED <<ramMapped, gicCreated, vcpusCreated, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

PsciCpuOn ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ ~snapInProgress
    /\ onlineVcpus < vcpusCreated
    /\ onlineVcpus' = onlineVcpus + 1
    /\ activeVcpus' = activeVcpus + 1
    /\ UNCHANGED <<vmState, ramMapped, gicCreated, vcpusCreated, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

PsciCpuOff ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ ~snapInProgress
    /\ onlineVcpus > 1
    /\ activeVcpus > 1
    /\ onlineVcpus' = onlineVcpus - 1
    /\ activeVcpus' = activeVcpus - 1
    /\ UNCHANGED <<vmState, ramMapped, gicCreated, vcpusCreated, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

PauseAll ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ activeVcpus > 0
    /\ vmState' = 3
    /\ activeVcpus' = 0
    /\ UNCHANGED <<ramMapped, gicCreated, vcpusCreated, onlineVcpus, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

BeginSnapshot ==
    /\ ops < MaxOps
    /\ vmState = 3
    /\ activeVcpus = 0
    /\ ~snapInProgress
    /\ ramMapped /\ gicCreated
    /\ snapInProgress' = TRUE
    /\ UNCHANGED <<vmState, ramMapped, gicCreated, vcpusCreated, onlineVcpus, activeVcpus, snapCount, restored>>
    /\ ops' = ops + 1

FinishSnapshot ==
    /\ ops < MaxOps
    /\ snapInProgress
    /\ snapInProgress' = FALSE
    /\ snapCount' = snapCount + 1
    /\ UNCHANGED <<vmState, ramMapped, gicCreated, vcpusCreated, onlineVcpus, activeVcpus, restored>>
    /\ ops' = ops + 1

ShutdownVm ==
    /\ ops < MaxOps
    /\ vmState \in {1, 2, 3}
    /\ ~snapInProgress
    /\ vmState' = 4
    /\ activeVcpus' = 0
    /\ UNCHANGED <<ramMapped, gicCreated, vcpusCreated, onlineVcpus, snapInProgress, snapCount, restored>>
    /\ ops' = ops + 1

DoneStutter ==
    /\ (ops >= MaxOps \/ vmState = 4)
    /\ UNCHANGED vars

Next ==
    \/ MapRamAndCreateGic
    \/ CreateVcpu
    \/ RestoreSnapshot
    \/ StartRun
    \/ PsciCpuOn
    \/ PsciCpuOff
    \/ PauseAll
    \/ BeginSnapshot
    \/ FinishSnapshot
    \/ ShutdownVm
    \/ DoneStutter

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---
ValidState == vmState \in 0..4 /\ activeVcpus <= onlineVcpus /\ onlineVcpus <= vcpusCreated /\ vcpusCreated <= MaxVcpus
GicBeforeVcpus == vcpusCreated > 0 => gicCreated
RunRequiresRamAndGic == vmState = 2 => (ramMapped /\ gicCreated /\ vcpusCreated > 0 /\ onlineVcpus > 0)
PausedHasNoActiveVcpus == vmState = 3 => activeVcpus = 0
StoppedHasNoActiveVcpus == vmState = 4 => activeVcpus = 0
SnapshotBarrierAllPaused == snapInProgress => (vmState = 3 /\ activeVcpus = 0 /\ ramMapped /\ gicCreated)
SnapshotRequiresPaused == snapCount > 0 => (ramMapped /\ gicCreated /\ vcpusCreated > 0)
RestoreRequiresGicAndRam == restored => (ramMapped /\ gicCreated /\ vcpusCreated > 0)
SmpOnlineBounded == onlineVcpus <= vcpusCreated /\ (vmState = 2 => activeVcpus = onlineVcpus)

====
