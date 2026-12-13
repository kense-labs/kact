------------------------ MODULE ControlPlaneCasAndCleanup ------------------------
\* sync: 22f804f6bc14
(*
 * Formal TLA+ Specification of kact's :10350 Control Plane Command Queue,
 * Pure-K TCP Port-Forward Rebind, Local serve_cmd Process Ownership, & Clean Shutdown.
 *
 * Proves:
 *   1. ZeroOrphanForwardsOnShutdown: Once shuttingDown=TRUE, zero TCP port-forwards
 *      and zero local serve_cmd background processes remain active.
 *   2. DisabledHasNoLiveForward: A disabled resource has neither a live TCP port-forward
 *      nor a running local serve_cmd process.
 *   3. CommandsProcessedAtMostOnce: Every SQLite control_commands row is drained and
 *      executed at most once (processed=1 CAS prevents duplicate execution).
 *   4. ValidForwardTarget: An active TCP port-forward always targets a live Pod IP (>0)
 *      and never binds while the resource is disabled or shutting down.
 *)
EXTENDS Naturals

CONSTANTS MaxCmds

\* anchor shuttingDown: src/application/dev_engine_service.k:615@22f804f6bc14
\* anchor disabled: src/domain/session_ctx.k:37@22f804f6bc14
\* anchor podIp: src/domain/session_ctx.k:50@22f804f6bc14
\* anchor fwdActive: src/application/dev_engine_service.k:111@22f804f6bc14
\* anchor fwdTargetIp: src/application/dev_engine_service.k:111@22f804f6bc14
\* anchor procActive: src/application/dev_engine_service.k:139@22f804f6bc14
\* anchor enqueued: src/infrastructure/state_store.k:215@22f804f6bc14
\* anchor cmdState: src/infrastructure/state_store.k:228@22f804f6bc14
\* anchor cmdExecCount: model-only — ghost counter per control_commands row to prove at-most-once execution
\* anchor badRebind: model-only — ghost latch recording illegal port-forward bind on disabled/shutdown/empty podIp
VARIABLES
    shuttingDown,
    disabled,
    podIp,
    fwdActive,
    fwdTargetIp,
    procActive,
    enqueued,
    cmdState,
    cmdExecCount,
    badRebind

vars == <<shuttingDown, disabled, podIp, fwdActive, fwdTargetIp, procActive, enqueued, cmdState, cmdExecCount, badRebind>>

CmdIds == 1..MaxCmds

Init ==
    /\ shuttingDown = FALSE
    /\ disabled = FALSE
    /\ podIp = 0
    /\ fwdActive = FALSE
    /\ fwdTargetIp = 0
    /\ procActive = FALSE
    /\ enqueued = 0
    /\ cmdState = [id \in CmdIds |-> "empty"]
    /\ cmdExecCount = [id \in CmdIds |-> 0]
    /\ badRebind = FALSE

\* anchor EnqueueCmd: src/infrastructure/state_store.k:215-226@22f804f6bc14
EnqueueCmd ==
    /\ ~shuttingDown
    /\ enqueued < MaxCmds
    /\ enqueued' = enqueued + 1
    /\ cmdState' = [cmdState EXCEPT ![enqueued + 1] = "pending"]
    /\ UNCHANGED <<shuttingDown, disabled, podIp, fwdActive, fwdTargetIp, procActive, cmdExecCount, badRebind>>

\* anchor DrainAndExecDisable: src/application/dev_engine_service.k:504-513@22f804f6bc14
DrainAndExecDisable(id) ==
    /\ ~shuttingDown
    /\ cmdState[id] = "pending"
    /\ cmdState' = [cmdState EXCEPT ![id] = "done"]
    /\ cmdExecCount' = [cmdExecCount EXCEPT ![id] = @ + 1]
    /\ disabled' = TRUE
    /\ fwdActive' = FALSE
    /\ fwdTargetIp' = 0
    /\ procActive' = FALSE
    /\ podIp' = 0
    /\ UNCHANGED <<shuttingDown, enqueued, badRebind>>

\* anchor DrainAndExecEnable: src/application/dev_engine_service.k:514-519@22f804f6bc14
DrainAndExecEnable(id) ==
    /\ ~shuttingDown
    /\ cmdState[id] = "pending"
    /\ disabled
    /\ cmdState' = [cmdState EXCEPT ![id] = "done"]
    /\ cmdExecCount' = [cmdExecCount EXCEPT ![id] = @ + 1]
    /\ disabled' = FALSE
    /\ UNCHANGED <<shuttingDown, podIp, fwdActive, fwdTargetIp, procActive, enqueued, badRebind>>

\* anchor DrainAndExecDown: src/application/dev_engine_service.k:488-492@22f804f6bc14
DrainAndExecDown(id) ==
    /\ ~shuttingDown
    /\ cmdState[id] = "pending"
    /\ cmdState' = [cmdState EXCEPT ![id] = "done"]
    /\ cmdExecCount' = [cmdExecCount EXCEPT ![id] = @ + 1]
    /\ shuttingDown' = TRUE
    /\ fwdActive' = FALSE
    /\ fwdTargetIp' = 0
    /\ procActive' = FALSE
    /\ UNCHANGED <<disabled, podIp, enqueued, badRebind>>

\* anchor StartLocalProc: src/application/dev_engine_service.k:175-182@22f804f6bc14
StartLocalProc ==
    /\ ~shuttingDown /\ ~disabled /\ ~procActive
    /\ procActive' = TRUE
    /\ UNCHANGED <<shuttingDown, disabled, podIp, fwdActive, fwdTargetIp, enqueued, cmdState, cmdExecCount, badRebind>>

\* anchor PodBecomeReady: src/application/dev_engine_service.k:317-340@22f804f6bc14
PodBecomeReady(ip) ==
    /\ ~shuttingDown /\ ~disabled
    /\ podIp < ip
    /\ podIp' = ip
    /\ UNCHANGED <<shuttingDown, disabled, fwdActive, fwdTargetIp, procActive, enqueued, cmdState, cmdExecCount, badRebind>>

\* anchor EnsurePortForward: src/application/dev_engine_service.k:97-127@22f804f6bc14
EnsurePortForward ==
    /\ ~shuttingDown /\ ~disabled /\ podIp > 0
    /\ (~fwdActive \/ fwdTargetIp # podIp)
    /\ fwdActive' = TRUE
    /\ fwdTargetIp' = podIp
    /\ badRebind' = (badRebind \/ disabled \/ shuttingDown \/ podIp = 0)
    /\ UNCHANGED <<shuttingDown, disabled, podIp, procActive, enqueued, cmdState, cmdExecCount>>

\* anchor TeardownOnSignal: src/application/dev_engine_service.k:614-619@22f804f6bc14
TeardownOnSignal ==
    /\ ~shuttingDown
    /\ shuttingDown' = TRUE
    /\ fwdActive' = FALSE
    /\ fwdTargetIp' = 0
    /\ procActive' = FALSE
    /\ UNCHANGED <<disabled, podIp, enqueued, cmdState, cmdExecCount, badRebind>>

\* anchor Done: model-only — stuttering terminal guard after clean shutdown
Done ==
    /\ shuttingDown
    /\ UNCHANGED vars

Next ==
    \/ EnqueueCmd
    \/ \E id \in CmdIds : DrainAndExecDisable(id)
    \/ \E id \in CmdIds : DrainAndExecEnable(id)
    \/ \E id \in CmdIds : DrainAndExecDown(id)
    \/ StartLocalProc
    \/ \E ip \in {1, 2} : PodBecomeReady(ip)
    \/ EnsurePortForward
    \/ TeardownOnSignal
    \/ Done

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

ZeroOrphanForwardsOnShutdown ==
    shuttingDown => (~fwdActive /\ ~procActive)

DisabledHasNoLiveForward ==
    disabled => (~fwdActive /\ ~procActive)

CommandsProcessedAtMostOnce ==
    \A id \in CmdIds : cmdExecCount[id] <= 1

ValidForwardTarget ==
    (~badRebind) /\ (fwdActive => (fwdTargetIp > 0 /\ ~disabled /\ ~shuttingDown))

=============================================================================
