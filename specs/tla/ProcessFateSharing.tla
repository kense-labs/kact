-------------------- MODULE ProcessFateSharing --------------------
EXTENDS Naturals
\* kact fate-sharing model: direct child, same-PGID grandchild, setsid-escaped
\* grandchild (carrying KACT_SESSION_ID), watchdog, and an unrelated sibling session.
VARIABLES kact, watchdog, child, samePgid, escaped, otherSession, swept
vars == <<kact,watchdog,child,samePgid,escaped,otherSession,swept>>

Init == /\ kact="alive" /\ watchdog="watching"
        /\ child=TRUE /\ samePgid=TRUE /\ escaped=TRUE
        /\ otherSession=TRUE /\ swept=FALSE

\* Direct child may exit early leaving same-PGID grandchild alive (Gap #3).
ChildExitEarly ==
    /\ kact="alive" /\ child=TRUE
    /\ child'=FALSE
    /\ UNCHANGED <<kact,watchdog,samePgid,escaped,otherSession,swept>>

\* Clean shutdown (SIGINT / SIGTERM / kact down): stop watchdog, reap PGIDs + session tag.
CleanShutdown ==
    /\ kact="alive"
    /\ kact'="clean"
    /\ watchdog'="stopped"
    /\ child'=FALSE /\ samePgid'=FALSE /\ escaped'=FALSE
    /\ swept'=TRUE
    /\ UNCHANGED <<otherSession>>

\* Hard crash / SIGKILL: kact dies immediately without running teardown.
SigkillKact ==
    /\ kact="alive"
    /\ kact'="dead"
    /\ UNCHANGED <<watchdog,child,samePgid,escaped,otherSession,swept>>

\* Watchdog detects getppid() # parent_pid, sweeps recorded PGIDs + KACT_SESSION_ID, then exits.
WatchdogSweep ==
    /\ kact="dead" /\ watchdog="watching"
    /\ watchdog'="exited"
    /\ child'=FALSE /\ samePgid'=FALSE /\ escaped'=FALSE
    /\ swept'=TRUE
    /\ UNCHANGED <<kact,otherSession>>

Done ==
    /\ kact # "alive" /\ watchdog \in {"stopped","exited"}
    /\ UNCHANGED vars

Next == ChildExitEarly \/ CleanShutdown \/ SigkillKact \/ WatchdogSweep \/ Done

Spec == Init /\ [][Next]_vars

WatchdogOnlyAfterDeath == watchdog="exited" => kact="dead"
ZeroOrphansAfterSweep == swept => (~child /\ ~samePgid /\ ~escaped)
CleanStopsWatchdog == kact="clean" => watchdog="stopped"
NoCrossSessionKill == otherSession=TRUE
====================================================================
