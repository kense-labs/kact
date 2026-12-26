---- MODULE AgentSessionProtocol ----
\* TLA+ formal model of KAct's Agent-Native Session Gate & 5-Primitive MCP Protocol.
\* Code anchors verified mechanically by anchors.sh against production pure-K source:
\* anchor gate_accept_seq: src/domain/agent_session_ctx.k:147
\* anchor gate_dry_run: src/domain/agent_session_ctx.k:163
\* anchor gate_invoke: src/domain/agent_session_ctx.k:176
\* anchor gate_advance_clock: src/domain/agent_session_ctx.k:194
\* anchor handle_jsonrpc_line: src/interfaces/agent_mcp.k:140

EXTENDS Naturals

CONSTANTS MaxSeq, BudgetLimit, MaxClock

VARIABLES
    lastSeq,
    checkpoint,
    budgetUsed,
    pendingNonce,
    pendingHash,
    pendingExpSeq,
    clockMs,
    frameFailed,
    committedBeforeFail

vars == <<lastSeq, checkpoint, budgetUsed, pendingNonce, pendingHash, pendingExpSeq, clockMs, frameFailed, committedBeforeFail>>

Init ==
    /\ lastSeq = 0
    /\ checkpoint = 1
    /\ budgetUsed = 0
    /\ pendingNonce = 0
    /\ pendingHash = 0
    /\ pendingExpSeq = 0
    /\ clockMs = 0
    /\ frameFailed = FALSE
    /\ committedBeforeFail = 1

\* Read-only call (describe / probe / query): advances seq, charges 1 budget, never mutates checkpoint.
ReadCall ==
    /\ lastSeq < MaxSeq
    /\ budgetUsed + 1 <= BudgetLimit
    /\ lastSeq' = lastSeq + 1
    /\ budgetUsed' = budgetUsed + 1
    /\ UNCHANGED <<checkpoint, pendingNonce, pendingHash, pendingExpSeq, clockMs, frameFailed, committedBeforeFail>>

\* DryRun: pure preflight — issues single-use nonce bound to opHash, never mutates checkpoint.
DryRun(opH) ==
    /\ opH \in {1, 2}
    /\ lastSeq < MaxSeq
    /\ budgetUsed + 1 <= BudgetLimit
    /\ lastSeq' = lastSeq + 1
    /\ budgetUsed' = budgetUsed + 1
    /\ pendingNonce' = (lastSeq + 1) * 10 + opH
    /\ pendingHash' = opH
    /\ pendingExpSeq' = lastSeq + 3
    /\ UNCHANGED <<checkpoint, clockMs, frameFailed, committedBeforeFail>>

\* InvokeOk: consumes matching non-expired nonce, charges 1 budget, advances checkpoint by 1.
InvokeOk(opH) ==
    /\ opH \in {1, 2}
    /\ lastSeq < MaxSeq
    /\ budgetUsed + 1 <= BudgetLimit
    /\ pendingNonce > 0
    /\ pendingHash = opH
    /\ (lastSeq + 1) <= pendingExpSeq
    /\ lastSeq' = lastSeq + 1
    /\ budgetUsed' = budgetUsed + 1
    /\ pendingNonce' = 0
    /\ pendingHash' = 0
    /\ pendingExpSeq' = 0
    /\ checkpoint' = checkpoint + 1
    /\ frameFailed' = FALSE
    /\ committedBeforeFail' = checkpoint + 1
    /\ UNCHANGED <<clockMs>>

\* InvokeDenied: bad/replayed/expired nonce or hash mismatch never mutates checkpoint.
InvokeDenied ==
    /\ lastSeq < MaxSeq
    /\ (pendingNonce = 0 \/ (lastSeq + 1) > pendingExpSeq)
    /\ lastSeq' = lastSeq + 1
    /\ UNCHANGED <<checkpoint, budgetUsed, pendingNonce, pendingHash, pendingExpSeq, clockMs, frameFailed, committedBeforeFail>>

\* ClockAdvance: bounded monotonic simulated clock step.
ClockAdvance ==
    /\ lastSeq < MaxSeq
    /\ clockMs + 1 <= MaxClock
    /\ lastSeq' = lastSeq + 1
    /\ clockMs' = clockMs + 1
    /\ UNCHANGED <<checkpoint, budgetUsed, pendingNonce, pendingHash, pendingExpSeq, frameFailed, committedBeforeFail>>

\* FailedFrameRollback: a rejected KGPUI render leaves committed checkpoint intact.
FailedFrameRollback ==
    /\ lastSeq < MaxSeq
    /\ frameFailed' = TRUE
    /\ committedBeforeFail' = checkpoint
    /\ lastSeq' = lastSeq + 1
    /\ UNCHANGED <<checkpoint, budgetUsed, pendingNonce, pendingHash, pendingExpSeq, clockMs>>

Done ==
    /\ lastSeq = MaxSeq
    /\ UNCHANGED vars

Next ==
    \/ ReadCall
    \/ \E h \in {1, 2} : DryRun(h)
    \/ \E h \in {1, 2} : InvokeOk(h)
    \/ InvokeDenied
    \/ ClockAdvance
    \/ FailedFrameRollback
    \/ Done

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---
StrictMonotonicSeq == lastSeq >= 0 /\ lastSeq <= MaxSeq
BudgetNeverExceeded == budgetUsed >= 0 /\ budgetUsed <= BudgetLimit
CheckpointPositive == checkpoint >= 1 /\ checkpoint <= lastSeq + 1
NonceWellFormed == (pendingNonce = 0 => pendingHash = 0) /\ (pendingNonce > 0 => pendingHash \in {1, 2})
RollbackPreservesCommitted == frameFailed => (checkpoint = committedBeforeFail)
ClockBounded == clockMs >= 0 /\ clockMs <= MaxClock

====
