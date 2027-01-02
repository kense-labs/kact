---- MODULE MobileDevSession ----
\* TLA+ formal model of KAct's Pure-K KUI+KGPUI Mobile Dev, Deterministic Frame Clock, Idle Skip, & iOS/Android Deploy Lifecycle.
\* anchor can_app_transition: src/domain/mobile_device_ctx.k:184
\* anchor next_reload_gen: src/domain/mobile_device_ctx.k:198
\* anchor hot_reload_should_fire: src/domain/mobile_toolchain_ctx.k:80
\* anchor should_skip_gpu_redraw: src/domain/mobile_frame_clock_ctx.k:143
\* anchor rebuild_and_capture_live_frame: src/application/mobile_hot_reload_service.k:106

EXTENDS Naturals

CONSTANTS MaxSteps

VARIABLES
    step,
    appState,       \* 0=stopped, 1=building, 2=running, 3=reloading, 4=error
    reloadGen,
    prevGen,
    lastGoodGen,
    frameNo,
    prevFrameNo,
    frameDirty,
    idleSkipped,
    touchActive,
    pendingReload,
    artifactReady,
    deploying,
    orient,         \* 0=portrait, 1=landscape
    keyboardOpen

vars == <<step, appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, idleSkipped, touchActive, pendingReload, artifactReady, deploying, orient, keyboardOpen>>

States == 0..4

Init ==
    /\ step = 0
    /\ appState = 0
    /\ reloadGen = 1
    /\ prevGen = 1
    /\ lastGoodGen = 1
    /\ frameNo = 0
    /\ prevFrameNo = 0
    /\ frameDirty = TRUE
    /\ idleSkipped = FALSE
    /\ touchActive = FALSE
    /\ pendingReload = FALSE
    /\ artifactReady = FALSE
    /\ deploying = FALSE
    /\ orient = 0
    /\ keyboardOpen = FALSE

StartBuild ==
    /\ step < MaxSteps
    /\ appState \in {0, 4}
    /\ ~deploying
    /\ appState' = 1
    /\ touchActive' = FALSE
    /\ pendingReload' = FALSE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, artifactReady, deploying, orient, keyboardOpen>>

BuildSucceed ==
    /\ step < MaxSteps
    /\ appState = 1
    /\ appState' = 2
    /\ artifactReady' = TRUE
    /\ lastGoodGen' = reloadGen
    /\ frameDirty' = TRUE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<reloadGen, prevGen, frameNo, prevFrameNo, touchActive, pendingReload, deploying, orient, keyboardOpen>>

BuildFail ==
    /\ step < MaxSteps
    /\ appState \in {1, 3}
    /\ appState' = 4
    /\ touchActive' = FALSE
    /\ pendingReload' = FALSE
    /\ idleSkipped' = FALSE
    /\ lastGoodGen' = lastGoodGen
    /\ step' = step + 1
    /\ UNCHANGED <<reloadGen, prevGen, frameNo, prevFrameNo, frameDirty, artifactReady, deploying, orient, keyboardOpen>>

StepFrame ==
    /\ step < MaxSteps
    /\ appState = 2
    /\ frameDirty
    /\ prevFrameNo' = frameNo
    /\ frameNo' = frameNo + 1
    /\ frameDirty' = FALSE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, touchActive, pendingReload, artifactReady, deploying, orient, keyboardOpen>>

IdleSkip ==
    /\ step < MaxSteps
    /\ appState = 2
    /\ ~frameDirty
    /\ ~touchActive
    /\ prevFrameNo' = frameNo
    /\ frameNo' = frameNo + 1
    /\ idleSkipped' = TRUE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameDirty, touchActive, pendingReload, artifactReady, deploying, orient, keyboardOpen>>

FileChanged ==
    /\ step < MaxSteps
    /\ appState \in {2, 4}
    /\ ~pendingReload
    /\ pendingReload' = TRUE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, idleSkipped, touchActive, artifactReady, deploying, orient, keyboardOpen>>

BeginReload ==
    /\ step < MaxSteps
    /\ appState \in {2, 4}
    /\ ~touchActive
    /\ ~deploying
    /\ appState' = 3
    /\ pendingReload' = FALSE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, touchActive, artifactReady, deploying, orient, keyboardOpen>>

FinishReload ==
    /\ step < MaxSteps
    /\ appState = 3
    /\ appState' = 2
    /\ prevGen' = reloadGen
    /\ reloadGen' = reloadGen + 1
    /\ lastGoodGen' = reloadGen + 1
    /\ artifactReady' = TRUE
    /\ frameDirty' = TRUE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<frameNo, prevFrameNo, touchActive, pendingReload, deploying, orient, keyboardOpen>>

BeginDeploy ==
    /\ step < MaxSteps
    /\ appState = 2
    /\ artifactReady
    /\ ~deploying
    /\ deploying' = TRUE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, idleSkipped, touchActive, pendingReload, artifactReady, orient, keyboardOpen>>

FinishDeploy ==
    /\ step < MaxSteps
    /\ deploying
    /\ deploying' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, idleSkipped, touchActive, pendingReload, artifactReady, orient, keyboardOpen>>

BeginTouch ==
    /\ step < MaxSteps
    /\ appState = 2
    /\ ~touchActive
    /\ touchActive' = TRUE
    /\ frameDirty' = TRUE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, pendingReload, artifactReady, deploying, orient, keyboardOpen>>

EndTouch ==
    /\ step < MaxSteps
    /\ touchActive
    /\ touchActive' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, idleSkipped, pendingReload, artifactReady, deploying, orient, keyboardOpen>>

ToggleOrient ==
    /\ step < MaxSteps
    /\ appState = 2
    /\ orient' = IF orient = 0 THEN 1 ELSE 0
    /\ frameDirty' = TRUE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, touchActive, pendingReload, artifactReady, deploying, keyboardOpen>>

ToggleKeyboard ==
    /\ step < MaxSteps
    /\ appState = 2
    /\ keyboardOpen' = ~keyboardOpen
    /\ frameDirty' = TRUE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<appState, reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, touchActive, pendingReload, artifactReady, deploying, orient>>

StopApp ==
    /\ step < MaxSteps
    /\ appState # 0
    /\ appState' = 0
    /\ touchActive' = FALSE
    /\ pendingReload' = FALSE
    /\ deploying' = FALSE
    /\ keyboardOpen' = FALSE
    /\ idleSkipped' = FALSE
    /\ step' = step + 1
    /\ UNCHANGED <<reloadGen, prevGen, lastGoodGen, frameNo, prevFrameNo, frameDirty, artifactReady, orient>>

Done ==
    /\ step = MaxSteps
    /\ UNCHANGED vars

Next ==
    \/ StartBuild
    \/ BuildSucceed
    \/ BuildFail
    \/ StepFrame
    \/ IdleSkip
    \/ FileChanged
    \/ BeginReload
    \/ FinishReload
    \/ BeginDeploy
    \/ FinishDeploy
    \/ BeginTouch
    \/ EndTouch
    \/ ToggleOrient
    \/ ToggleKeyboard
    \/ StopApp
    \/ Done

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---
ValidAppState == appState \in States
ReloadGenMonotonic == reloadGen >= prevGen /\ reloadGen >= 1
FrameClockMonotonic == frameNo >= prevFrameNo
IdleSkipOnlyWhenRunningAndClean == idleSkipped => (appState = 2 /\ ~frameDirty /\ ~touchActive)
NoTouchWhileNotRunning == touchActive => appState = 2
StoppedClearsUi == appState = 0 => (~touchActive /\ ~keyboardOpen /\ ~deploying)
ValidOrient == orient \in {0, 1}
NoDeployWhileBuilding == deploying => (appState = 2 /\ artifactReady)
ErrorStatePreservesLastGoodGen == appState = 4 => (lastGoodGen = reloadGen /\ lastGoodGen >= 1)
NoReloadDuringActiveTouch == appState = 3 => (~touchActive /\ ~deploying)

====
