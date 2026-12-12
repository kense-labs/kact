---- MODULE Stage ----
\* sync: 5fcfe40d33a0fcf40f9ac35cde7609fd0a0f0fed
EXTENDS Naturals, FiniteSets, Sequences
CONSTANTS Width, Limit, Cap
\* The first job has fail-fast enabled, the second leaves its siblings running.
Tasks == 1..(2 * Width)
Jobs == {1, 2}
Job(t) == IF t <= Width THEN 1 ELSE 2
\* anchor state: src/runner.k:2141@5fcfe40
\* anchor queue: src/runner.k:2130@5fcfe40
\* anchor taken: src/runner.k:2209-2213@5fcfe40
\* anchor result: src/runner.k:2232-2258@5fcfe40
\* anchor failed: model-only — monotone history of processed failure messages
\* anchor late: model-only — records any launch after its job's fail-fast failure
VARIABLES state, queue, taken, result, failed, late
vars == <<state, queue, taken, result, failed, late>>

Init == /\ state = [t \in Tasks |-> "pending"]
        /\ queue = <<>>
        /\ taken = 0
        /\ result = [j \in Jobs |-> "unset"]
        /\ failed = {}
        /\ late = FALSE

Active == {t \in Tasks : state[t] = "running"}
Count(j) == Cardinality({t \in Active : Job(t) = j})
Eligible == {t \in Tasks : state[t] = "pending" /\ Count(Job(t)) < Cap}
CanLaunch == Cardinality(Active) < Limit /\ Eligible # {}

\* Only the coordinator reads or changes state. Its first eligible task is
\* unchanged by posts. An immediate post commutes with recording the spawn.
\* anchor Launch: src/runner.k:2186-2202@5fcfe40
Launch == /\ taken = 0 /\ CanLaunch
          /\ \E t \in Eligible :
               /\ \A u \in Eligible : t <= u
               /\ state' = [state EXCEPT ![t] = "running"]
               /\ late' = (late \/ (Job(t) = 1 /\ 1 \in failed))
          /\ UNCHANGED <<queue, taken, result, failed>>

\* anchor Post: src/runner.k:2116-2130@5fcfe40
Post == /\ \E t \in Active :
             /\ \A i \in 1..Len(queue) : queue[i] # t
             /\ queue' = Append(queue, t)
        /\ UNCHANGED <<state, taken, result, failed, late>>

\* anchor Receive: src/runner.k:2206-2217@5fcfe40
Receive == /\ taken = 0 /\ ~CanLaunch /\ Len(queue) > 0
           /\ taken' = Head(queue)
           /\ queue' = Tail(queue)
           /\ state' = [state EXCEPT ![Head(queue)] = "done"]
           /\ UNCHANGED <<result, failed, late>>

\* Outcome choice is delayed until the sole reader uses it. Posts cannot
\* observe the result write or cancellation scan. No launch during the scan.
\* anchor Process: src/runner.k:2232-2258@5fcfe40
Process == /\ taken # 0
           /\ LET j == Job(taken) IN
              \E r \in {"failure", "success", "cancelled", "skipped"} :
                /\ failed' = IF r = "failure" THEN failed \cup {j} ELSE failed
                /\ result' = [result EXCEPT ![j] =
                     IF @ = "failure" THEN @
                     ELSE IF r = "skipped" /\ @ # "unset" THEN @ ELSE r]
                /\ state' = [t \in Tasks |->
                     IF r = "failure" /\ j = 1 /\ Job(t) = j /\ state[t] = "pending"
                     THEN "cancelled" ELSE state[t]]
           /\ taken' = 0 /\ UNCHANGED <<queue, late>>

\* anchor Done: src/runner.k:2206@5fcfe40
Done == /\ taken = 0 /\ Active = {} /\ Eligible = {}
        /\ UNCHANGED vars

Next == Launch \/ Post \/ Receive \/ Process \/ Done
StageLimit == Cardinality(Active) <= Limit
JobLimit == \A j \in Jobs : Count(j) <= Cap
NoLateLaunch == ~late
FailureSticks == \A j \in failed : result[j] = "failure"
====
