---- MODULE KgpuiDashboardStateMachine ----
\* TLA+ formal model of KAct's Single Unified Pure-K KGPUI Dashboard Navigation & Lifecycle.
\* anchor nav_select_view: src/domain/dashboard_nav_ctx.k:157
\* anchor nav_select_pillar: src/domain/dashboard_nav_ctx.k:164
\* anchor apply_action: src/presentation/dashboard_model.k:179
\* anchor run_interactive: src/interfaces/kgpui_dashboard.k:55

EXTENDS Naturals

CONSTANTS MaxSteps

VARIABLES
    step,
    activeView,      \* 0=dev, 1=changes, 2=overview, 3=builds
    lastBuildView,   \* 2=overview, 3=builds
    cmdkOpen,
    diffStagingBusy,
    gpuClosed

vars == <<step, activeView, lastBuildView, cmdkOpen, diffStagingBusy, gpuClosed>>

Views == 0..3
BuildViews == 2..3

Init ==
    /\ step = 0
    /\ activeView = 0
    /\ lastBuildView = 2
    /\ cmdkOpen = FALSE
    /\ diffStagingBusy = FALSE
    /\ gpuClosed = FALSE

SelectView(v) ==
    /\ step < MaxSteps
    /\ ~gpuClosed
    /\ v \in Views
    /\ activeView' = v
    /\ lastBuildView' = IF v \in BuildViews THEN v ELSE lastBuildView
    /\ cmdkOpen' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<diffStagingBusy, gpuClosed>>

SelectPillar(p) ==
    /\ step < MaxSteps
    /\ ~gpuClosed
    /\ p \in {0, 1, 2}
    /\ activeView' = IF p = 0 THEN 0 ELSE IF p = 1 THEN 1 ELSE IF activeView \in BuildViews THEN activeView ELSE lastBuildView
    /\ cmdkOpen' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<lastBuildView, diffStagingBusy, gpuClosed>>

ToggleCmdk ==
    /\ step < MaxSteps
    /\ ~gpuClosed
    /\ cmdkOpen' = ~cmdkOpen
    /\ step' = step + 1
    /\ UNCHANGED <<activeView, lastBuildView, diffStagingBusy, gpuClosed>>

BeginDiffStage ==
    /\ step < MaxSteps
    /\ ~gpuClosed
    /\ activeView = 1
    /\ ~diffStagingBusy
    /\ diffStagingBusy' = TRUE
    /\ step' = step + 1
    /\ UNCHANGED <<activeView, lastBuildView, cmdkOpen, gpuClosed>>

FinishDiffStage ==
    /\ step < MaxSteps
    /\ ~gpuClosed
    /\ diffStagingBusy
    /\ diffStagingBusy' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<activeView, lastBuildView, cmdkOpen, gpuClosed>>

ShutdownClean ==
    /\ step < MaxSteps
    /\ ~gpuClosed
    /\ ~diffStagingBusy
    /\ gpuClosed' = TRUE
    /\ cmdkOpen' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<activeView, lastBuildView, diffStagingBusy>>

Done ==
    /\ (step = MaxSteps \/ gpuClosed)
    /\ UNCHANGED vars

Next ==
    \/ \E v \in Views : SelectView(v)
    \/ \E p \in {0, 1, 2} : SelectPillar(p)
    \/ ToggleCmdk
    \/ BeginDiffStage
    \/ FinishDiffStage
    \/ ShutdownClean
    \/ Done

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---
ValidActiveView == activeView \in Views
LastBuildViewPreserved == lastBuildView \in BuildViews
ClosedWindowHasNoModal == gpuClosed => ~cmdkOpen
ShutdownWaitsForStaging == gpuClosed => ~diffStagingBusy
PillarProjectionTotal == (activeView = 0 \/ activeView = 1 \/ activeView \in BuildViews)

====
