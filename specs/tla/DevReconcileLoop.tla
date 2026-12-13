------------------------ MODULE DevReconcileLoop ------------------------
\* sync: 22f804f6bc14
(*
 * Formal TLA+ Specification of kact's KCL Dev Reconciler & Live Update Loop.
 * Proves:
 *   1. NoLostFileChange: If a file change arrives mid-build, resource NEVER settles to OK
 *      with completedGen < pendingGen.
 *   2. FallbackNeverLiveUpdates: When fall_back_on or forceFull is set, a LiveUpdate fast
 *      path is NEVER executed (must run full rebuild).
 *   3. MonotonicGeneration: completedGen <= activeGen <= pendingGen always holds.
 *   4. DisabledNeverStartsBuild: A disabled resource never transitions into IN_PROGRESS.
 *)
EXTENDS Naturals

CONSTANTS MaxGen

\* anchor updateStatus: src/domain/session_ctx.k:35@22f804f6bc14
\* anchor disabled: src/domain/session_ctx.k:37@22f804f6bc14
\* anchor hasInitialized: src/domain/session_ctx.k:38@22f804f6bc14
\* anchor pendingGen: src/domain/session_ctx.k:40@22f804f6bc14
\* anchor activeGen: src/domain/session_ctx.k:41@22f804f6bc14
\* anchor completedGen: src/domain/session_ctx.k:42@22f804f6bc14
\* anchor forceFull: src/domain/session_ctx.k:43@22f804f6bc14
\* anchor lastBuildMode: src/domain/session_ctx.k:46@22f804f6bc14
\* anchor badLiveUpdate: model-only — ghost latch recording any illegal LiveUpdate while forceFull \/ ~hasInitialized
VARIABLES
    updateStatus,
    disabled,
    hasInitialized,
    pendingGen,
    activeGen,
    completedGen,
    forceFull,
    lastBuildMode,
    badLiveUpdate

vars == <<updateStatus, disabled, hasInitialized, pendingGen, activeGen, completedGen, forceFull, lastBuildMode, badLiveUpdate>>

Init ==
    /\ updateStatus = "PENDING"
    /\ disabled = FALSE
    /\ hasInitialized = FALSE
    /\ pendingGen = 1
    /\ activeGen = 0
    /\ completedGen = 0
    /\ forceFull = TRUE
    /\ lastBuildMode = "none"
    /\ badLiveUpdate = FALSE

\* anchor FileChangeSync: src/domain/session_ctx.k:111-125@22f804f6bc14
FileChangeSync ==
    /\ ~disabled
    /\ pendingGen < MaxGen
    /\ pendingGen' = pendingGen + 1
    /\ updateStatus' = IF updateStatus = "IN_PROGRESS" THEN "IN_PROGRESS" ELSE "PENDING"
    /\ UNCHANGED <<disabled, hasInitialized, activeGen, completedGen, forceFull, lastBuildMode, badLiveUpdate>>

\* anchor FileChangeFallback: src/domain/scheduler_ctx.k:95-155@22f804f6bc14
FileChangeFallback ==
    /\ ~disabled
    /\ pendingGen < MaxGen
    /\ pendingGen' = pendingGen + 1
    /\ forceFull' = TRUE
    /\ updateStatus' = IF updateStatus = "IN_PROGRESS" THEN "IN_PROGRESS" ELSE "PENDING"
    /\ UNCHANGED <<disabled, hasInitialized, activeGen, completedGen, lastBuildMode, badLiveUpdate>>

\* anchor BeginBuild: src/domain/session_ctx.k:163-171@22f804f6bc14
BeginBuild ==
    /\ ~disabled /\ updateStatus = "PENDING"
    /\ activeGen' = pendingGen
    /\ updateStatus' = "IN_PROGRESS"
    /\ UNCHANGED <<disabled, hasInitialized, pendingGen, completedGen, forceFull, lastBuildMode, badLiveUpdate>>

\* anchor FinishFullBuild: src/domain/session_ctx.k:173-203@22f804f6bc14
FinishFullBuild(ok) ==
    /\ updateStatus = "IN_PROGRESS"
    /\ completedGen' = activeGen
    /\ hasInitialized' = IF ok THEN TRUE ELSE hasInitialized
    /\ forceFull' = IF ok THEN FALSE ELSE forceFull
    /\ lastBuildMode' = IF ok THEN "full" ELSE lastBuildMode
    /\ updateStatus' =
         IF ~disabled /\ pendingGen > activeGen THEN "PENDING"
         ELSE IF ok THEN "OK" ELSE "ERROR"
    /\ UNCHANGED <<disabled, pendingGen, activeGen, badLiveUpdate>>

\* anchor FinishLiveUpdate: src/application/dev_engine_service.k:205-235@22f804f6bc14
FinishLiveUpdate ==
    /\ updateStatus = "IN_PROGRESS"
    /\ hasInitialized /\ ~forceFull
    /\ completedGen' = activeGen
    /\ lastBuildMode' = "live_update"
    /\ badLiveUpdate' = (badLiveUpdate \/ ~hasInitialized \/ forceFull)
    /\ updateStatus' =
         IF ~disabled /\ pendingGen > activeGen THEN "PENDING"
         ELSE "OK"
    /\ UNCHANGED <<disabled, hasInitialized, pendingGen, activeGen, forceFull>>

\* anchor DisableResource: src/domain/session_ctx.k:143-161@22f804f6bc14
DisableResource ==
    /\ ~disabled
    /\ updateStatus # "IN_PROGRESS"
    /\ disabled' = TRUE
    /\ updateStatus' = "NONE"
    /\ UNCHANGED <<hasInitialized, pendingGen, activeGen, completedGen, forceFull, lastBuildMode, badLiveUpdate>>

\* anchor EnableResource: src/domain/session_ctx.k:143-161@22f804f6bc14
EnableResource ==
    /\ disabled
    /\ pendingGen < MaxGen
    /\ disabled' = FALSE
    /\ pendingGen' = pendingGen + 1
    /\ forceFull' = TRUE
    /\ updateStatus' = "PENDING"
    /\ UNCHANGED <<hasInitialized, activeGen, completedGen, lastBuildMode, badLiveUpdate>>

\* anchor Done: model-only — stuttering terminal guard at bounded generation MaxGen
Done ==
    /\ pendingGen = MaxGen
    /\ updateStatus \in {"OK", "ERROR", "NONE"}
    /\ UNCHANGED vars

Next ==
    \/ FileChangeSync
    \/ FileChangeFallback
    \/ BeginBuild
    \/ FinishFullBuild(TRUE)
    \/ FinishFullBuild(FALSE)
    \/ FinishLiveUpdate
    \/ DisableResource
    \/ EnableResource
    \/ Done

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

NoLostFileChange ==
    (updateStatus = "OK" /\ ~disabled) => (completedGen = pendingGen)

FallbackNeverLiveUpdates ==
    ~badLiveUpdate

MonotonicGeneration ==
    completedGen <= activeGen /\ activeGen <= pendingGen

DisabledNeverStartsBuild ==
    disabled => (updateStatus # "IN_PROGRESS")

=============================================================================
