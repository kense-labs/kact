------------------------ MODULE ResourceDagAndDisable ------------------------
\* sync: 22f804f6bc14
(*
 * Formal TLA+ Specification of kact's Resource DAG Dependency Gating, Disable/Enable,
 * and `kact ci` Terminal Convergence.
 *
 * Models an upstream resource `db` and downstream resource `api` (api depends on db).
 * Proves:
 *   1. DepReadinessGating: `api` NEVER launches unless `db` is Ready.
 *   2. DisabledDepBlocksDownstream: While `db` is disabled, `api` cannot be IN_PROGRESS.
 *   3. CiPassRequiresAllReady: `kact ci` NEVER returns PASS unless every enabled resource is Ready.
 *)
EXTENDS Naturals

CONSTANTS MaxSteps

\* anchor dbUpd: src/domain/session_ctx.k:35@22f804f6bc14
\* anchor dbRt: src/domain/session_ctx.k:36@22f804f6bc14
\* anchor dbDis: src/domain/session_ctx.k:37@22f804f6bc14
\* anchor apiUpd: src/domain/session_ctx.k:35@22f804f6bc14
\* anchor apiRt: src/domain/session_ctx.k:36@22f804f6bc14
\* anchor apiDis: src/domain/session_ctx.k:37@22f804f6bc14
\* anchor apiLaunchedWithDbReady: model-only — ghost latch proving db was Ready when api launched
\* anchor ciVerdict: src/domain/session_ctx.k:213-231@22f804f6bc14
\* anchor steps: model-only — finite exploration step bound
VARIABLES
    dbUpd, dbRt, dbDis,
    apiUpd, apiRt, apiDis,
    apiLaunchedWithDbReady,
    ciVerdict,
    steps

vars == <<dbUpd, dbRt, dbDis, apiUpd, apiRt, apiDis, apiLaunchedWithDbReady, ciVerdict, steps>>

DbReady == (~dbDis) /\ (dbUpd = "OK") /\ (dbRt = "OK")
ApiReady == (~apiDis) /\ (apiUpd = "OK") /\ (apiRt = "OK")

Init ==
    /\ dbUpd = "PENDING"
    /\ dbRt = "NONE"
    /\ dbDis = FALSE
    /\ apiUpd = "PENDING"
    /\ apiRt = "NONE"
    /\ apiDis = FALSE
    /\ apiLaunchedWithDbReady = TRUE
    /\ ciVerdict = "RUNNING"
    /\ steps = 0

\* anchor DbStartBuild: src/domain/scheduler_ctx.k:204-240@22f804f6bc14
DbStartBuild ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ ~dbDis /\ dbUpd = "PENDING"
    /\ dbUpd' = "IN_PROGRESS"
    /\ steps' = steps + 1
    /\ UNCHANGED <<dbRt, dbDis, apiUpd, apiRt, apiDis, apiLaunchedWithDbReady, ciVerdict>>

\* anchor DbFinishBuild: src/domain/session_ctx.k:173-203@22f804f6bc14
DbFinishBuild(ok) ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ dbUpd = "IN_PROGRESS"
    /\ dbUpd' = IF ok THEN "OK" ELSE "ERROR"
    /\ dbRt' = IF ok THEN "PENDING" ELSE "ERROR"
    /\ steps' = steps + 1
    /\ UNCHANGED <<dbDis, apiUpd, apiRt, apiDis, apiLaunchedWithDbReady, ciVerdict>>

\* anchor DbPodReady: src/application/dev_engine_service.k:327-339@22f804f6bc14
DbPodReady ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ ~dbDis /\ dbUpd = "OK" /\ dbRt = "PENDING"
    /\ dbRt' = "OK"
    /\ steps' = steps + 1
    /\ UNCHANGED <<dbUpd, dbDis, apiUpd, apiRt, apiDis, apiLaunchedWithDbReady, ciVerdict>>

\* anchor ApiStartBuild: src/domain/scheduler_ctx.k:204-240@22f804f6bc14
ApiStartBuild ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ ~apiDis /\ apiUpd = "PENDING"
    /\ DbReady
    /\ apiUpd' = "IN_PROGRESS"
    /\ apiLaunchedWithDbReady' = DbReady
    /\ steps' = steps + 1
    /\ UNCHANGED <<dbUpd, dbRt, dbDis, apiRt, apiDis, ciVerdict>>

\* anchor ApiFinishBuild: src/domain/session_ctx.k:173-203@22f804f6bc14
ApiFinishBuild(ok) ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ apiUpd = "IN_PROGRESS"
    /\ apiUpd' = IF ok THEN "OK" ELSE "ERROR"
    /\ apiRt' = IF ok THEN "PENDING" ELSE "ERROR"
    /\ steps' = steps + 1
    /\ UNCHANGED <<dbUpd, dbRt, dbDis, apiDis, apiLaunchedWithDbReady, ciVerdict>>

\* anchor ApiPodReady: src/application/dev_engine_service.k:327-339@22f804f6bc14
ApiPodReady ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ ~apiDis /\ apiUpd = "OK" /\ apiRt = "PENDING"
    /\ apiRt' = "OK"
    /\ steps' = steps + 1
    /\ UNCHANGED <<dbUpd, dbRt, dbDis, apiUpd, apiDis, apiLaunchedWithDbReady, ciVerdict>>

\* anchor DisableDb: src/domain/session_ctx.k:143-161@22f804f6bc14
DisableDb ==
    /\ steps < MaxSteps /\ ciVerdict = "RUNNING"
    /\ ~dbDis /\ dbUpd # "IN_PROGRESS" /\ apiUpd # "IN_PROGRESS"
    /\ dbDis' = TRUE /\ dbUpd' = "NONE" /\ dbRt' = "NONE"
    /\ steps' = steps + 1
    /\ UNCHANGED <<apiUpd, apiRt, apiDis, apiLaunchedWithDbReady, ciVerdict>>

\* anchor EvaluateCi: src/domain/session_ctx.k:213-231@22f804f6bc14
EvaluateCi ==
    /\ ciVerdict = "RUNNING"
    /\ ciVerdict' =
         IF (~dbDis /\ (dbUpd = "ERROR" \/ dbRt = "ERROR")) \/ (~apiDis /\ (apiUpd = "ERROR" \/ apiRt = "ERROR")) THEN "FAIL"
         ELSE IF (dbDis \/ DbReady) /\ (apiDis \/ ApiReady) THEN "PASS"
         ELSE "RUNNING"
    /\ UNCHANGED <<dbUpd, dbRt, dbDis, apiUpd, apiRt, apiDis, apiLaunchedWithDbReady, steps>>

\* anchor Done: model-only — stuttering terminal guard after CI verdict or step bound
Done ==
    /\ (ciVerdict # "RUNNING" \/ steps = MaxSteps)
    /\ UNCHANGED vars

Next ==
    \/ DbStartBuild
    \/ DbFinishBuild(TRUE)
    \/ DbFinishBuild(FALSE)
    \/ DbPodReady
    \/ ApiStartBuild
    \/ ApiFinishBuild(TRUE)
    \/ ApiFinishBuild(FALSE)
    \/ ApiPodReady
    \/ DisableDb
    \/ EvaluateCi
    \/ Done

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

DepReadinessGating ==
    apiLaunchedWithDbReady

DisabledDepBlocksDownstream ==
    ~(dbDis /\ apiUpd = "IN_PROGRESS")

CiPassRequiresAllReady ==
    (ciVerdict = "PASS") => ((dbDis \/ DbReady) /\ (apiDis \/ ApiReady))

=============================================================================
