---- MODULE VirtqueueProtocol ----
EXTENDS Naturals

CONSTANTS QSize, MaxChain, MaxOps

VARIABLES
    ready,
    availIdx,
    lastAvail,
    usedIdx,
    irqAsserted,
    chainSteps,
    ops

vars == <<ready, availIdx, lastAvail, usedIdx, irqAsserted, chainSteps, ops>>

Init ==
    /\ ready = FALSE
    /\ availIdx = 0
    /\ lastAvail = 0
    /\ usedIdx = 0
    /\ irqAsserted = FALSE
    /\ chainSteps = 0
    /\ ops = 0

EnableQueue ==
    /\ ops < MaxOps
    /\ ~ready
    /\ ready' = TRUE
    /\ UNCHANGED <<availIdx, lastAvail, usedIdx, irqAsserted, chainSteps>>
    /\ ops' = ops + 1

GuestEnqueue ==
    /\ ops < MaxOps
    /\ ready
    /\ availIdx - lastAvail < QSize
    /\ availIdx' = availIdx + 1
    /\ UNCHANGED <<ready, lastAvail, usedIdx, irqAsserted, chainSteps>>
    /\ ops' = ops + 1

HostStepDescriptor ==
    /\ ops < MaxOps
    /\ ready
    /\ lastAvail < availIdx
    /\ chainSteps < MaxChain
    /\ chainSteps' = chainSteps + 1
    /\ UNCHANGED <<ready, availIdx, lastAvail, usedIdx, irqAsserted>>
    /\ ops' = ops + 1

HostCompleteRequest ==
    /\ ops < MaxOps
    /\ ready
    /\ lastAvail < availIdx
    /\ lastAvail' = lastAvail + 1
    /\ usedIdx' = usedIdx + 1
    /\ irqAsserted' = TRUE
    /\ chainSteps' = 0
    /\ UNCHANGED <<ready, availIdx>>
    /\ ops' = ops + 1

GuestAckIrq ==
    /\ ops < MaxOps
    /\ irqAsserted
    /\ irqAsserted' = FALSE
    /\ UNCHANGED <<ready, availIdx, lastAvail, usedIdx, chainSteps>>
    /\ ops' = ops + 1

ResetDevice ==
    /\ ops < MaxOps
    /\ ready
    /\ ready' = FALSE
    /\ availIdx' = 0
    /\ lastAvail' = 0
    /\ usedIdx' = 0
    /\ irqAsserted' = FALSE
    /\ chainSteps' = 0
    /\ ops' = ops + 1

DoneStutter ==
    /\ ops >= MaxOps
    /\ UNCHANGED vars

Next ==
    \/ EnableQueue
    \/ GuestEnqueue
    \/ HostStepDescriptor
    \/ HostCompleteRequest
    \/ GuestAckIrq
    \/ ResetDevice
    \/ DoneStutter

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---
InFlightBounded == availIdx >= lastAvail /\ (availIdx - lastAvail) <= QSize
UsedMatchesConsumed == usedIdx = lastAvail
ChainDepthBounded == chainSteps <= MaxChain
ResetClearsIrq == ~ready => ~irqAsserted
NoProgressBeforeReady == ~ready => (availIdx = 0 /\ lastAvail = 0 /\ usedIdx = 0)

====
