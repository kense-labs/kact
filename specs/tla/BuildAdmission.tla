---- MODULE BuildAdmission ----
EXTENDS Naturals, FiniteSets

CONSTANT Clients
VARIABLES remaining, run, jobs, owners, live, cancel
vars == <<remaining, run, jobs, owners, live, cancel>>
Tasks == {"compile", "package"}

Init ==
    /\ remaining = Clients
    /\ run = "empty"
    /\ jobs = {}
    /\ owners = {}
    /\ live = {}
    /\ cancel = FALSE

\* A successful initial transaction installs the whole DAG and a unique owner.
\* A retry resets only unfinished checkpoints under the same write transaction.
Claim(c) ==
    /\ c \in remaining
    /\ run \in {"empty", "failed", "interrupted", "cancelled"}
    /\ remaining' = remaining \ {c}
    /\ run' = "running"
    /\ jobs' = Tasks
    /\ owners' = owners \cup {c}
    /\ live' = live \cup {c}
    /\ cancel' = FALSE

\* Failure after inserting the first task rolls the plan back before returning.
WriteFailure(c) ==
    /\ c \in remaining
    /\ run = "empty"
    /\ remaining' = remaining \ {c}
    /\ jobs' = {}
    /\ UNCHANGED <<run, owners, live, cancel>>

Cancel ==
    /\ run = "running"
    /\ ~cancel
    /\ cancel' = TRUE
    /\ UNCHANGED <<remaining, run, jobs, owners, live>>

Crash(c) ==
    /\ c \in live
    /\ live' = live \ {c}
    /\ UNCHANGED <<remaining, run, jobs, owners, cancel>>

\* Recovery stays atomic with the job reset. A live owner blocks recovery.
Recover ==
    /\ run = "running"
    /\ live = {}
    /\ run' = "interrupted"
    /\ owners' = {}
    /\ UNCHANGED <<remaining, jobs, live, cancel>>

Finish ==
    /\ run = "running"
    /\ live # {}
    /\ run' \in IF cancel THEN {"cancelled"} ELSE {"succeeded", "failed"}
    /\ owners' = {}
    /\ live' = {}
    /\ UNCHANGED <<remaining, jobs, cancel>>

Next ==
    \/ \E c \in Clients : Claim(c) \/ WriteFailure(c) \/ Crash(c)
    \/ Cancel \/ Recover \/ Finish
    \/ /\ run # "running"
       /\ UNCHANGED vars

Spec == Init /\ [][Next]_vars /\ WF_vars(Recover) /\ WF_vars(Finish)
AllOrNothing == IF run = "empty" THEN jobs = {} ELSE jobs = Tasks
UniqueOwner == Cardinality(owners) = (IF run = "running" THEN 1 ELSE 0)
NoLiveTakeover == live \subseteq owners
CancellationWins == cancel => run # "succeeded"
EventuallySettled == (run = "running") ~> (run # "running")
====
