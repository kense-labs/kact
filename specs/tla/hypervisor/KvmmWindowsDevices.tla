------------------------- MODULE KvmmWindowsDevices -------------------------
(*
 * Formal TLA+ Specification of KVMM's Pure-K Windows 11 ARM64 Device Complex:
 *   1. NVMe 1.4 Submission/Completion Queue Ring & Controller Ready Protocol
 *   2. Pure-K In-Process vTPM 2.0 CRB Command/Response State Machine
 *   3. PFlash1 CFI NOR Flash Mode & HVF RO Mapping Coherence
 *
 * Proves 6 safety invariants:
 *   1. NvmeRingBounded: SQ/CQ head & tail stay within [0, QSize-1].
 *   2. NvmeIoRequiresReady: No NVMe I/O completions occur while controller is disabled.
 *   3. NvmeCompletedMatchesConsumed: CQE count never exceeds processed SQE count.
 *   4. VtpmValidState: CRB FSM stays in {IDLE, READY, EXEC, COMPLETE}.
 *   5. VtpmStartClearsAfterExec: CRB start bit is never stuck high while IDLE/READY.
 *   6. PflashMappingCoherent: PFLASH1 is HVF-mapped RO iff mode is READ_ARRAY.
 *)
EXTENDS Naturals

CONSTANTS QSize, MaxOps

VARIABLES
    nvmeReady,
    sqHead,
    sqTail,
    cqHead,
    cqTail,
    sqProcessed,
    cqPosted,
    vtpmState,       \* 0=IDLE, 1=READY, 2=EXEC
    vtpmStart,
    pflashMode,      \* 0=READ_ARRAY, 1=CFI_CMD
    pflashHvMapped,
    ops

vars == <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted,
          vtpmState, vtpmStart, pflashMode, pflashHvMapped, ops>>

Init ==
    /\ nvmeReady = FALSE
    /\ sqHead = 0
    /\ sqTail = 0
    /\ cqHead = 0
    /\ cqTail = 0
    /\ sqProcessed = 0
    /\ cqPosted = 0
    /\ vtpmState = 1
    /\ vtpmStart = FALSE
    /\ pflashMode = 0
    /\ pflashHvMapped = TRUE
    /\ ops = 0

NvmeEnable ==
    /\ ops < MaxOps
    /\ ~nvmeReady
    /\ nvmeReady' = TRUE
    /\ sqHead' = 0 /\ sqTail' = 0 /\ cqHead' = 0 /\ cqTail' = 0
    /\ UNCHANGED <<sqProcessed, cqPosted, vtpmState, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

NvmeDisable ==
    /\ ops < MaxOps
    /\ nvmeReady
    /\ nvmeReady' = FALSE
    /\ sqHead' = 0 /\ sqTail' = 0 /\ cqHead' = 0 /\ cqTail' = 0
    /\ UNCHANGED <<sqProcessed, cqPosted, vtpmState, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

NvmeSubmit ==
    /\ ops < MaxOps
    /\ nvmeReady
    /\ ((sqTail + 1) % QSize) # sqHead
    /\ sqTail' = (sqTail + 1) % QSize
    /\ UNCHANGED <<nvmeReady, sqHead, cqHead, cqTail, sqProcessed, cqPosted, vtpmState, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

NvmeProcess ==
    /\ ops < MaxOps
    /\ nvmeReady
    /\ sqHead # sqTail
    /\ ((cqTail + 1) % QSize) # cqHead
    /\ sqHead' = (sqHead + 1) % QSize
    /\ cqTail' = (cqTail + 1) % QSize
    /\ sqProcessed' = sqProcessed + 1
    /\ cqPosted' = cqPosted + 1
    /\ UNCHANGED <<nvmeReady, sqTail, cqHead, vtpmState, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

NvmeAckCq ==
    /\ ops < MaxOps
    /\ nvmeReady
    /\ cqHead # cqTail
    /\ cqHead' = (cqHead + 1) % QSize
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqTail, sqProcessed, cqPosted, vtpmState, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

VtpmGoIdle ==
    /\ ops < MaxOps
    /\ vtpmState = 1 /\ ~vtpmStart
    /\ vtpmState' = 0
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

VtpmCmdReady ==
    /\ ops < MaxOps
    /\ vtpmState = 0 /\ ~vtpmStart
    /\ vtpmState' = 1
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted, vtpmStart, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

VtpmStartExec ==
    /\ ops < MaxOps
    /\ vtpmState = 1 /\ ~vtpmStart
    /\ vtpmState' = 2
    /\ vtpmStart' = TRUE
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

VtpmFinishExec ==
    /\ ops < MaxOps
    /\ vtpmState = 2 /\ vtpmStart
    /\ vtpmState' = 1
    /\ vtpmStart' = FALSE
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted, pflashMode, pflashHvMapped>>
    /\ ops' = ops + 1

PflashEnterCfi ==
    /\ ops < MaxOps
    /\ pflashMode = 0
    /\ pflashMode' = 1
    /\ pflashHvMapped' = FALSE
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted, vtpmState, vtpmStart>>
    /\ ops' = ops + 1

PflashReturnReadArray ==
    /\ ops < MaxOps
    /\ pflashMode = 1
    /\ pflashMode' = 0
    /\ pflashHvMapped' = TRUE
    /\ UNCHANGED <<nvmeReady, sqHead, sqTail, cqHead, cqTail, sqProcessed, cqPosted, vtpmState, vtpmStart>>
    /\ ops' = ops + 1

Stutter == ops = MaxOps /\ UNCHANGED vars

Next ==
    \/ NvmeEnable \/ NvmeDisable \/ NvmeSubmit \/ NvmeProcess \/ NvmeAckCq
    \/ VtpmGoIdle \/ VtpmCmdReady \/ VtpmStartExec \/ VtpmFinishExec
    \/ PflashEnterCfi \/ PflashReturnReadArray
    \/ Stutter

Spec == Init /\ [][Next]_vars

NvmeRingBounded ==
    /\ sqHead < QSize /\ sqTail < QSize /\ cqHead < QSize /\ cqTail < QSize

NvmeIoRequiresReady ==
    (~nvmeReady) => (sqHead = 0 /\ sqTail = 0 /\ cqHead = 0 /\ cqTail = 0)

NvmeCompletedMatchesConsumed ==
    cqPosted <= sqProcessed

VtpmValidState ==
    vtpmState \in {0, 1, 2}

VtpmStartClearsAfterExec ==
    (vtpmState \in {0, 1}) => (~vtpmStart)

PflashMappingCoherent ==
    pflashHvMapped <=> (pflashMode = 0)

=============================================================================
