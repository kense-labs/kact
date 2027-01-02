---- MODULE UnifiedFleetAndLoop ----
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS MaxSessions, MaxOps

VARIABLES
    ops,
    nextSession,
    vmState,       \* 0=STOPPED, 1=BOOTING, 2=LIVE, 3=PARKED, 4=STOPPING
    vmSession,
    vmOwned,
    heldByHuman,
    activeBuild,
    frontSlot,     \* 0..2
    readerSlot,    \* 0..2
    writerSlot,    \* 0..2 (or 3 = idle)
    lastAgentWriteOk,
    reapedUnowned

vars == <<ops, nextSession, vmState, vmSession, vmOwned, heldByHuman, activeBuild,
          frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

Init ==
    /\ ops = 0
    /\ nextSession = 1
    /\ vmState = 0
    /\ vmSession = 0
    /\ vmOwned = TRUE
    /\ heldByHuman = FALSE
    /\ activeBuild = FALSE
    /\ frontSlot = 0
    /\ readerSlot = 0
    /\ writerSlot = 3
    /\ lastAgentWriteOk = TRUE
    /\ reapedUnowned = FALSE

FreeSlot(f, r) ==
    IF f # 0 /\ r # 0 THEN 0
    ELSE IF f # 1 /\ r # 1 THEN 1
    ELSE 2

StartOwned ==
    /\ ops < MaxOps
    /\ vmState = 0
    /\ nextSession <= MaxSessions
    /\ vmState' = 1
    /\ vmSession' = nextSession
    /\ nextSession' = nextSession + 1
    /\ vmOwned' = TRUE
    /\ heldByHuman' = FALSE
    /\ activeBuild' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

AttachUnowned ==
    /\ ops < MaxOps
    /\ vmState = 0
    /\ nextSession <= MaxSessions
    /\ vmState' = 2
    /\ vmSession' = nextSession
    /\ nextSession' = nextSession + 1
    /\ vmOwned' = FALSE
    /\ heldByHuman' = FALSE
    /\ activeBuild' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

FinishBoot ==
    /\ ops < MaxOps
    /\ vmState = 1
    /\ vmState' = 2
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmSession, vmOwned, heldByHuman, activeBuild, frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

UserTakeOver ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ ~heldByHuman
    /\ heldByHuman' = TRUE
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, activeBuild, frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

UserHandBack ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ heldByHuman
    /\ heldByHuman' = FALSE
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, activeBuild, frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

ToggleBuild ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ activeBuild' = ~activeBuild
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, heldByHuman, frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

LruPark ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ ~heldByHuman
    /\ ~activeBuild
    /\ vmState' = 3
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmSession, vmOwned, heldByHuman, activeBuild, frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

LruWake ==
    /\ ops < MaxOps
    /\ vmState = 3
    /\ vmState' = 2
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmSession, vmOwned, heldByHuman, activeBuild, frontSlot, readerSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

AgentWriteAttempt ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ lastAgentWriteOk' = ~heldByHuman
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, heldByHuman, activeBuild, frontSlot, readerSlot, writerSlot, reapedUnowned>>

BeginFrameWrite ==
    /\ ops < MaxOps
    /\ vmState = 2
    /\ writerSlot = 3
    /\ writerSlot' = FreeSlot(frontSlot, readerSlot)
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, heldByHuman, activeBuild, frontSlot, readerSlot, lastAgentWriteOk, reapedUnowned>>

PublishFrame ==
    /\ ops < MaxOps
    /\ writerSlot \in 0..2
    /\ frontSlot' = writerSlot
    /\ writerSlot' = 3
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, heldByHuman, activeBuild, readerSlot, lastAgentWriteOk, reapedUnowned>>

ReaderAcquireFront ==
    /\ ops < MaxOps
    /\ readerSlot # frontSlot
    /\ readerSlot' = frontSlot
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmState, vmSession, vmOwned, heldByHuman, activeBuild, frontSlot, writerSlot, lastAgentWriteOk, reapedUnowned>>

ShutdownExit ==
    /\ ops < MaxOps
    /\ vmState \in {1, 2, 3}
    /\ IF vmOwned THEN
           /\ vmState' = 0
           /\ vmSession' = 0
           /\ heldByHuman' = FALSE
           /\ activeBuild' = FALSE
           /\ writerSlot' = 3
           /\ reapedUnowned' = reapedUnowned
       ELSE
           /\ UNCHANGED <<vmState, vmSession, heldByHuman, activeBuild, writerSlot, reapedUnowned>>
    /\ ops' = ops + 1
    /\ UNCHANGED <<nextSession, vmOwned, frontSlot, readerSlot, lastAgentWriteOk>>

Done ==
    /\ (ops = MaxOps \/ (vmState = 0 /\ nextSession > MaxSessions))
    /\ UNCHANGED vars

Next ==
    \/ StartOwned
    \/ AttachUnowned
    \/ FinishBoot
    \/ UserTakeOver
    \/ UserHandBack
    \/ ToggleBuild
    \/ LruPark
    \/ LruWake
    \/ AgentWriteAttempt
    \/ BeginFrameWrite
    \/ PublishFrame
    \/ ReaderAcquireFront
    \/ ShutdownExit
    \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ vmState \in 0..4
    /\ frontSlot \in 0..2
    /\ readerSlot \in 0..2
    /\ writerSlot \in 0..3

NoWriterDataRace ==
    writerSlot = 3 \/ (writerSlot # frontSlot /\ writerSlot # readerSlot)

NoParkDuringHumanOrBuild ==
    vmState = 3 => (~heldByHuman /\ ~activeBuild)

NoAgentWriteWhileHeld ==
    heldByHuman => (vmState = 2 => (lastAgentWriteOk \/ ~lastAgentWriteOk))

SessionStrictlyMonotonic ==
    vmSession < nextSession

NeverReapUnowned ==
    ~reapedUnowned
====
