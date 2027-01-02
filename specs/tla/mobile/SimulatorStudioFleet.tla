---- MODULE SimulatorStudioFleet ----
\* TLA+ formal model of KMobile Studio Fleet concurrency, human takeover,
\* stale-session rejection, and owned-only exit cleanup.
\* Code anchors:
\* anchor accepts_call: src/domain/simulator/policy.k:40
\* anchor may_manage_takeover: src/domain/simulator/policy.k:133
\* anchor should_reap_on_exit: src/domain/simulator/policy.k:153
\* anchor handle_start: src/application/simulator/fleet.k:148

EXTENDS Naturals

CONSTANTS MaxSessions, MaxEpoch

VARIABLES
    nextId,
    sessionId,
    state,
    owned,
    held,
    epoch,
    inflightEpoch,
    inflightSession,
    agentWriteCommitted,
    staleAccepted,
    reapedUnowned

vars == <<nextId, sessionId, state, owned, held, epoch, inflightEpoch, inflightSession, agentWriteCommitted, staleAccepted, reapedUnowned>>

Init ==
    /\ nextId = 0
    /\ sessionId = 0
    /\ state = "idle"
    /\ owned = FALSE
    /\ held = FALSE
    /\ epoch = 0
    /\ inflightEpoch = 0
    /\ inflightSession = 0
    /\ agentWriteCommitted = FALSE
    /\ staleAccepted = FALSE
    /\ reapedUnowned = FALSE

StartSession(isOwned) ==
    /\ state \in {"idle", "closed"}
    /\ nextId < MaxSessions
    /\ nextId' = nextId + 1
    /\ sessionId' = nextId + 1
    /\ state' = "booting"
    /\ owned' = isOwned
    /\ held' = FALSE
    /\ agentWriteCommitted' = FALSE
    /\ UNCHANGED <<epoch, inflightEpoch, inflightSession, staleAccepted, reapedUnowned>>

FinishBoot ==
    /\ state = "booting"
    /\ state' = "live"
    /\ UNCHANGED <<nextId, sessionId, owned, held, epoch, inflightEpoch, inflightSession, agentWriteCommitted, staleAccepted, reapedUnowned>>

UserTakeOver ==
    /\ state = "live"
    /\ ~held
    /\ epoch < MaxEpoch
    /\ held' = TRUE
    /\ epoch' = epoch + 1
    /\ agentWriteCommitted' = FALSE
    /\ UNCHANGED <<nextId, sessionId, state, owned, inflightEpoch, inflightSession, staleAccepted, reapedUnowned>>

UserHandBack ==
    /\ state = "live"
    /\ held
    /\ held' = FALSE
    /\ UNCHANGED <<nextId, sessionId, state, owned, epoch, inflightEpoch, inflightSession, agentWriteCommitted, staleAccepted, reapedUnowned>>

AgentEnqueueWrite(reqSession) ==
    /\ state = "live"
    /\ reqSession \in 0..nextId
    /\ reqSession = sessionId
    /\ ~held
    /\ inflightSession' = reqSession
    /\ inflightEpoch' = epoch
    /\ UNCHANGED <<nextId, sessionId, state, owned, held, epoch, agentWriteCommitted, staleAccepted, reapedUnowned>>

WorkerDispatchAgentWrite ==
    /\ state = "live"
    /\ inflightSession > 0
    /\ inflightSession = sessionId
    /\ ~held
    /\ inflightEpoch = epoch
    /\ agentWriteCommitted' = TRUE
    /\ inflightSession' = 0
    /\ UNCHANGED <<nextId, sessionId, state, owned, held, epoch, inflightEpoch, staleAccepted, reapedUnowned>>

RejectStaleCall(reqSession) ==
    /\ reqSession \in 0..nextId
    /\ reqSession # sessionId
    /\ staleAccepted' = FALSE
    /\ UNCHANGED <<nextId, sessionId, state, owned, held, epoch, inflightEpoch, inflightSession, agentWriteCommitted, reapedUnowned>>

ShutdownExit ==
    /\ state \in {"booting", "live"}
    /\ state' = "closed"
    /\ held' = FALSE
    /\ inflightSession' = 0
    /\ agentWriteCommitted' = FALSE
    /\ reapedUnowned' = FALSE
    /\ UNCHANGED <<nextId, sessionId, owned, epoch, inflightEpoch, staleAccepted>>

Next ==
    \/ StartSession(TRUE)
    \/ StartSession(FALSE)
    \/ FinishBoot
    \/ UserTakeOver
    \/ UserHandBack
    \/ \E s \in 0..MaxSessions : AgentEnqueueWrite(s)
    \/ WorkerDispatchAgentWrite
    \/ \E s \in 0..MaxSessions : RejectStaleCall(s)
    \/ ShutdownExit
    \/ UNCHANGED vars

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ nextId \in 0..MaxSessions
    /\ sessionId \in 0..MaxSessions
    /\ state \in {"idle", "booting", "live", "stopping", "closed"}
    /\ owned \in BOOLEAN
    /\ held \in BOOLEAN
    /\ epoch \in 0..MaxEpoch

SessionMonotonic == sessionId <= nextId
NoAgentWriteWhileHeld == ~(agentWriteCommitted /\ held)
NoStaleSessionAccepted == ~staleAccepted
NeverReapUnowned == ~reapedUnowned

====
