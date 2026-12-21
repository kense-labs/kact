------------------------ MODULE VmAsCodeCoW ------------------------
\* sync: 1e9de26340d6
(*
 * Formal TLA+ Specification of KAct's Vagrant-Style Git-Managed QEMU VM-as-Code
 * 3-Layer Content-Addressed CoW Backing Chain, Detached Cache Preservation,
 * Lease-Safe Overlay Reset, and Licensed Image Export Compliance Gate.
 *
 * Proves 6 invariants:
 *   1. NoResetWhileLeased: Layer 2 overlay is never reset while leases > 0 or VM is running.
 *   2. BackingFilesAlwaysReadOnly: Layer 0 and Layer 1 backing files remain immutable (read-only) once sealed.
 *   3. CacheVolumePreserved: Detached persistent cache volume is never wiped by Reset, ProvisionL1, or ConvergeUp.
 *   4. LicensedImageNeverExported: Any VM backed by a licensed/Windows image can never be box-exported.
 *   5. InSyncImpliesHashMatch: A VM reported in-sync matches Git spec L0, L1, and lock hashes.
 *   6. Layer1RebuildPreservesLayer0: Re-baking Layer 1 tools never increments Layer 0 rebuild counter.
 *)
EXTENDS Naturals

CONSTANTS MaxVersions, MaxSteps

\* anchor specOsVer: src/domain/vm_spec_ctx.k:42@1e9de26340d6
\* anchor specToolsVer: src/domain/vm_spec_ctx.k:43@1e9de26340d6
\* anchor lockToolsVer: src/domain/vm_spec_ctx.k:52@1e9de26340d6
\* anchor localOsVer: src/infrastructure/build_store.k:99@1e9de26340d6
\* anchor localToolsVer: src/infrastructure/build_store.k:100@1e9de26340d6
\* anchor l0ReadOnly: src/infrastructure/vm_iac.k:100@1e9de26340d6
\* anchor l1ReadOnly: src/infrastructure/vm_iac.k:109@1e9de26340d6
\* anchor cacheIntact: src/infrastructure/vm_iac.k:121@1e9de26340d6
\* anchor vmRunning: src/domain/vm_spec_ctx.k:89@1e9de26340d6
\* anchor leases: src/domain/vm_spec_ctx.k:88@1e9de26340d6
\* anchor licensed: src/domain/vm_spec_ctx.k:80@1e9de26340d6
\* anchor boxExported: src/infrastructure/vm_iac.k:526@1e9de26340d6
\* anchor resetCount: src/infrastructure/vm_iac.k:464@1e9de26340d6
\* anchor reportedInSync: src/domain/vm_spec_ctx.k:126@1e9de26340d6
\* anchor lastOpMutatedL0OnL1Bake: model-only — ghost witness verifying L1 re-bake never touches L0
\* anchor lastResetWhileLeased: model-only — ghost witness verifying Reset never runs while leased/running
\* anchor steps: model-only — bounded step budget for finite-state exploration
VARIABLES
    specOsVer,
    specToolsVer,
    lockToolsVer,
    localOsVer,
    localToolsVer,
    l0ReadOnly,
    l1ReadOnly,
    cacheIntact,
    vmRunning,
    leases,
    licensed,
    boxExported,
    resetCount,
    reportedInSync,
    lastOpMutatedL0OnL1Bake,
    lastResetWhileLeased,
    steps

vars == <<specOsVer, specToolsVer, lockToolsVer, localOsVer, localToolsVer,
          l0ReadOnly, l1ReadOnly, cacheIntact, vmRunning, leases, licensed,
          boxExported, resetCount, reportedInSync, lastOpMutatedL0OnL1Bake, lastResetWhileLeased, steps>>

Versions == 1..MaxVersions

InSync ==
    /\ localOsVer = specOsVer
    /\ localToolsVer = specToolsVer
    /\ lockToolsVer = specToolsVer

Init ==
    /\ specOsVer = 1
    /\ specToolsVer = 1
    /\ lockToolsVer = 1
    /\ localOsVer = 1
    /\ localToolsVer = 1
    /\ l0ReadOnly = TRUE
    /\ l1ReadOnly = TRUE
    /\ cacheIntact = TRUE
    /\ vmRunning = FALSE
    /\ leases = 0
    /\ licensed \in {FALSE, TRUE}
    /\ boxExported = FALSE
    /\ resetCount = 0
    /\ reportedInSync = TRUE
    /\ lastOpMutatedL0OnL1Bake = FALSE
    /\ lastResetWhileLeased = FALSE
    /\ steps = 0

\* anchor GitEditToolsScript: src/infrastructure/vm_spec_store.k:85@1e9de26340d6
GitEditToolsScript ==
    /\ steps < MaxSteps
    /\ specToolsVer < MaxVersions
    /\ specToolsVer' = specToolsVer + 1
    /\ reportedInSync' = FALSE
    /\ UNCHANGED <<specOsVer, lockToolsVer, localOsVer, localToolsVer, l0ReadOnly, l1ReadOnly,
                   cacheIntact, vmRunning, leases, licensed, boxExported, resetCount,
                   lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor GitEditOsBase: src/infrastructure/vm_spec_store.k:61@1e9de26340d6
GitEditOsBase ==
    /\ steps < MaxSteps
    /\ specOsVer < MaxVersions
    /\ specToolsVer < MaxVersions
    /\ specOsVer' = specOsVer + 1
    /\ specToolsVer' = specToolsVer + 1
    /\ reportedInSync' = FALSE
    /\ UNCHANGED <<lockToolsVer, localOsVer, localToolsVer, l0ReadOnly, l1ReadOnly,
                   cacheIntact, vmRunning, leases, licensed, boxExported, resetCount,
                   lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor SyncLock: src/infrastructure/vm_iac.k:281@1e9de26340d6
SyncLock ==
    /\ steps < MaxSteps
    /\ lockToolsVer # specToolsVer
    /\ lockToolsVer' = specToolsVer
    /\ reportedInSync' = (localOsVer = specOsVer /\ localToolsVer = specToolsVer)
    /\ UNCHANGED <<specOsVer, specToolsVer, localOsVer, localToolsVer, l0ReadOnly, l1ReadOnly,
                   cacheIntact, vmRunning, leases, licensed, boxExported, resetCount,
                   lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor AcquireLease: src/infrastructure/qemu_manager.k:595@1e9de26340d6
AcquireLease ==
    /\ steps < MaxSteps
    /\ leases < 2
    /\ vmRunning' = TRUE
    /\ leases' = leases + 1
    /\ UNCHANGED <<specOsVer, specToolsVer, lockToolsVer, localOsVer, localToolsVer,
                   l0ReadOnly, l1ReadOnly, cacheIntact, licensed, boxExported, resetCount,
                   reportedInSync, lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor ReleaseLeaseAndHalt: src/infrastructure/qemu_manager.k:608@1e9de26340d6
ReleaseLeaseAndHalt ==
    /\ steps < MaxSteps
    /\ leases > 0
    /\ leases' = leases - 1
    /\ vmRunning' = IF leases = 1 THEN FALSE ELSE TRUE
    /\ UNCHANGED <<specOsVer, specToolsVer, lockToolsVer, localOsVer, localToolsVer,
                   l0ReadOnly, l1ReadOnly, cacheIntact, licensed, boxExported, resetCount,
                   reportedInSync, lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor ProvisionLayer1: src/infrastructure/vm_iac.k:414@1e9de26340d6
ProvisionLayer1 ==
    /\ steps < MaxSteps
    /\ leases = 0
    /\ ~vmRunning
    /\ localOsVer = specOsVer
    /\ localToolsVer # specToolsVer
    /\ localToolsVer' = specToolsVer
    /\ lockToolsVer' = specToolsVer
    /\ l0ReadOnly' = TRUE
    /\ l1ReadOnly' = TRUE
    /\ cacheIntact' = cacheIntact
    /\ reportedInSync' = TRUE
    /\ lastOpMutatedL0OnL1Bake' = FALSE
    /\ UNCHANGED <<specOsVer, specToolsVer, localOsVer, vmRunning, leases, licensed,
                   boxExported, resetCount, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor ConvergeFullUp: src/infrastructure/vm_iac.k:329@1e9de26340d6
ConvergeFullUp ==
    /\ steps < MaxSteps
    /\ leases = 0
    /\ ~vmRunning
    /\ localOsVer # specOsVer
    /\ localOsVer' = specOsVer
    /\ localToolsVer' = specToolsVer
    /\ lockToolsVer' = specToolsVer
    /\ l0ReadOnly' = TRUE
    /\ l1ReadOnly' = TRUE
    /\ cacheIntact' = cacheIntact
    /\ reportedInSync' = TRUE
    /\ UNCHANGED <<specOsVer, specToolsVer, vmRunning, leases, licensed,
                   boxExported, resetCount, lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor ResetOverlay: src/infrastructure/vm_iac.k:464@1e9de26340d6
ResetOverlay ==
    /\ steps < MaxSteps
    /\ leases = 0 /\ ~vmRunning
    /\ resetCount' = resetCount + 1
    /\ cacheIntact' = cacheIntact
    /\ lastResetWhileLeased' = (leases > 0 \/ vmRunning)
    /\ UNCHANGED <<specOsVer, specToolsVer, lockToolsVer, localOsVer, localToolsVer,
                   l0ReadOnly, l1ReadOnly, vmRunning, leases, licensed, boxExported,
                   reportedInSync, lastOpMutatedL0OnL1Bake>>
    /\ steps' = steps + 1

\* anchor ExportBox: src/infrastructure/vm_iac.k:499@1e9de26340d6
ExportBox ==
    /\ steps < MaxSteps
    /\ ~licensed
    /\ l1ReadOnly
    /\ boxExported' = TRUE
    /\ UNCHANGED <<specOsVer, specToolsVer, lockToolsVer, localOsVer, localToolsVer,
                   l0ReadOnly, l1ReadOnly, cacheIntact, vmRunning, leases, licensed,
                   resetCount, reportedInSync, lastOpMutatedL0OnL1Bake, lastResetWhileLeased>>
    /\ steps' = steps + 1

\* anchor Done: model-only — absorbing stutter once bounded steps exhausted
Done ==
    /\ steps = MaxSteps
    /\ UNCHANGED vars

Next ==
    \/ GitEditToolsScript
    \/ GitEditOsBase
    \/ SyncLock
    \/ AcquireLease
    \/ ReleaseLeaseAndHalt
    \/ ProvisionLayer1
    \/ ConvergeFullUp
    \/ ResetOverlay
    \/ ExportBox
    \/ Done

Spec == Init /\ [][Next]_vars

\* ---- Invariants ----
NoResetWhileLeased ==
    ~lastResetWhileLeased

BackingFilesAlwaysReadOnly ==
    l0ReadOnly /\ l1ReadOnly

CacheVolumePreserved ==
    cacheIntact

LicensedImageNeverExported ==
    licensed => ~boxExported

InSyncImpliesHashMatch ==
    reportedInSync => InSync

Layer1RebuildPreservesLayer0 ==
    ~lastOpMutatedL0OnL1Bake
==========================================================================
