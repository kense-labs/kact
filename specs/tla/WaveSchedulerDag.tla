------------------------ MODULE WaveSchedulerDag ------------------------
\* sync: f10087e4a7ec
(*
 * Formal TLA+ Specification of kact's Parallel Multi-Worker Cross-Compile Wave Scheduler
 * (src/application/build_orchestrator.k).
 *
 * Models native macOS job ("nat") + Stage 0 cross-compile VM jobs ("cross1", "cross2")
 * + Stage 1 target-native verify VM jobs ("pkg1" needs "cross1", optional "pkg2" needs "cross2").
 *
 * Proves 4 invariants:
 *   1. DepOrderPreserved: Stage 1 verify job NEVER runs or succeeds before its Stage 0 cross job succeeds.
 *   2. WaveConcurrencyBounded: concurrent VM jobs <= MaxVmConc and concurrent native jobs <= MaxNativeConc.
 *   3. FailedUpstreamNeverRunsDownstream: if Stage 0 fails/cancels, Stage 1 NEVER runs or succeeds.
 *   4. RunTerminalComplete: terminal runStatus has 0 running jobs, and "succeeded" requires all jobs succeeded.
 *)
EXTENDS Naturals, FiniteSets

CONSTANTS MaxVmConc, MaxNativeConc, HasSecondPair

Jobs == IF HasSecondPair THEN {"nat", "cross1", "pkg1", "cross2", "pkg2", "cross3"}
        ELSE {"nat", "cross1", "pkg1", "cross2", "cross3"}

Needs(j) ==
    IF j = "pkg1" THEN {"cross1"}
    ELSE IF j = "pkg2" THEN {"cross2"}
    ELSE {}

IsVm(j) == j # "nat"

\* anchor jobState: src/application/build_orchestrator.k:185-235@f10087e4a7ec
\* anchor runStatus: src/application/build_orchestrator.k:285-291@f10087e4a7ec
\* anchor cancelReq: src/application/build_orchestrator.k:171@f10087e4a7ec
\* anchor waveActive: src/application/build_orchestrator.k:268-277@f10087e4a7ec
VARIABLES
    jobState,
    runStatus,
    cancelReq,
    waveActive

vars == <<jobState, runStatus, cancelReq, waveActive>>

NeedsSatisfied(j) == \A u \in Needs(j) : jobState[u] = "succeeded"
NeedsFailed(j) == \E u \in Needs(j) : jobState[u] \in {"failed", "cancelled", "skipped"}

Init ==
    /\ jobState = [j \in Jobs |-> "pending"]
    /\ runStatus = "running"
    /\ cancelReq = FALSE
    /\ waveActive = FALSE

\* anchor SkipBlockedDownstream: src/application/build_orchestrator.k:186-192@f10087e4a7ec
SkipBlockedDownstream(j) ==
    /\ runStatus = "running"
    /\ ~waveActive
    /\ jobState[j] = "pending"
    /\ NeedsFailed(j)
    /\ jobState' = [jobState EXCEPT ![j] = "skipped"]
    /\ UNCHANGED <<runStatus, cancelReq, waveActive>>

\* anchor DispatchWave: src/application/build_orchestrator.k:193-250@f10087e4a7ec
DispatchWave(S) ==
    /\ runStatus = "running"
    /\ ~waveActive
    /\ ~cancelReq
    /\ S # {}
    /\ \A j \in S : jobState[j] = "pending" /\ NeedsSatisfied(j) /\ ~NeedsFailed(j)
    /\ Cardinality({j \in S : IsVm(j)}) <= MaxVmConc
    /\ Cardinality({j \in S : ~IsVm(j)}) <= MaxNativeConc
    /\ jobState' = [j \in Jobs |-> IF j \in S THEN "running" ELSE jobState[j]]
    /\ waveActive' = TRUE
    /\ UNCHANGED <<runStatus, cancelReq>>

\* anchor CompleteJobOk: src/application/build_orchestrator.k:139-145@f10087e4a7ec
CompleteJobOk(j) ==
    /\ waveActive
    /\ jobState[j] = "running"
    /\ jobState' = [jobState EXCEPT ![j] = "succeeded"]
    /\ UNCHANGED <<runStatus, cancelReq, waveActive>>

\* anchor CompleteJobFail: src/application/build_orchestrator.k:146-148@f10087e4a7ec
CompleteJobFail(j) ==
    /\ waveActive
    /\ jobState[j] = "running"
    /\ jobState' = [jobState EXCEPT ![j] = "failed"]
    /\ UNCHANGED <<runStatus, cancelReq, waveActive>>

\* anchor JoinWave: src/application/build_orchestrator.k:274-276@f10087e4a7ec
JoinWave ==
    /\ waveActive
    /\ \A j \in Jobs : jobState[j] # "running"
    /\ waveActive' = FALSE
    /\ UNCHANGED <<jobState, runStatus, cancelReq>>

\* anchor RequestCancel: src/infrastructure/build_store.k:273-280@f10087e4a7ec
RequestCancel ==
    /\ runStatus = "running"
    /\ ~cancelReq
    /\ cancelReq' = TRUE
    /\ UNCHANGED <<jobState, runStatus, waveActive>>

\* anchor FinishRun: src/application/build_orchestrator.k:285-291@f10087e4a7ec
FinishRun ==
    /\ runStatus = "running"
    /\ ~waveActive
    /\ \A j \in Jobs : jobState[j] # "running"
    /\ (cancelReq \/ (\A j \in Jobs : jobState[j] # "pending"))
    /\ runStatus' =
         IF cancelReq THEN "cancelled"
         ELSE IF \E j \in Jobs : jobState[j] \in {"failed", "skipped", "cancelled"} THEN "failed"
         ELSE "succeeded"
    /\ UNCHANGED <<jobState, cancelReq, waveActive>>

\* anchor Done: model-only — terminal stuttering once run reaches terminal status
Done ==
    /\ runStatus # "running"
    /\ UNCHANGED vars

Next ==
    \/ (\E j \in Jobs : SkipBlockedDownstream(j) \/ CompleteJobOk(j) \/ CompleteJobFail(j))
    \/ (\E S \in SUBSET Jobs : DispatchWave(S))
    \/ JoinWave
    \/ RequestCancel
    \/ FinishRun
    \/ Done

Spec == Init /\ [][Next]_vars

DepOrderPreserved ==
    \A j \in Jobs :
        (jobState[j] \in {"running", "succeeded"}) => (\A u \in Needs(j) : jobState[u] = "succeeded")

WaveConcurrencyBounded ==
    /\ Cardinality({j \in Jobs : IsVm(j) /\ jobState[j] = "running"}) <= MaxVmConc
    /\ Cardinality({j \in Jobs : ~IsVm(j) /\ jobState[j] = "running"}) <= MaxNativeConc

SkippedImpliesUpstreamFailed ==
    \A j \in Jobs :
        (jobState[j] = "skipped") => NeedsFailed(j)

RunTerminalComplete ==
    /\ (runStatus # "running" => (\A j \in Jobs : jobState[j] # "running"))
    /\ (runStatus = "succeeded" => (\A j \in Jobs : jobState[j] = "succeeded"))

=============================================================================
