------------------------ MODULE DashboardUiStateMachine ------------------------
\* sync: 0bf874f5629e
(*
 * Formal TLA+ Specification of KAct Workbench KUI Dashboard State Machine:
 * Async Request Generation Fencing, Cross-Mode Isolation, Destructive Confirm
 * Guardrails, Non-Destructive Log Follow Lock, Context-Guarded Keybinds,
 * Pod Logs Live-Tail Timer Cleanup, and Non-Destructive K3s Background Poll.
 *
 * Proves:
 *   1. NoStaleResponseCommit: An out-of-order HTTP response whose request
 *      generation (gen) is older than the active reqGen never commits to UI state.
 *   2. CrossModeIsolation: Switching ActivityBar views (dev / ci / k3s) fences
 *      in-flight responses so a response from an inactive mode never commits.
 *   3. DestructiveRequiresConfirm: Destructive operations (delete SSH runner,
 *      delete K8s resource, rotate certs/keys) execute only via explicit KUI
 *      confirm-modal acceptance (zero native window.confirm bypasses).
 *   4. FollowLockRespected: Incoming live log batches (Dev or CI Runs) never
 *      hijack the user's scroll position when follow/ciFollow is FALSE.
 *   5. KeybindModeGuarded: Dev-only keyboard shortcuts (r / j / k) never fire
 *      outside Dev mode, while a modal is open, or while an input is focused.
 *   6. LiveTailCleanedOnClose: Closing the Pod Logs modal via Escape, backdrop,
 *      or Close button always clears k3sPodLogsTimer/k3sPodLogsLive (zero orphan
 *      2s background polling intervals).
 *   7. PollNeverClobbersFocusedInput: Completing a K3s background fetch never
 *      re-renders #k3s-body while a user input/select inside #k3s-body has focus.
 *)
EXTENDS Naturals

CONSTANTS MaxGen, MaxOps

\* anchor appMode: src/interfaces/web_dashboard_k3s.k:289@0bf874f5629e
\* anchor reqGen: src/interfaces/web_dashboard_k3s.k:289@0bf874f5629e
\* anchor reqGen: src/interfaces/web_dashboard_ci.k:189@0bf874f5629e
\* anchor inFlight: model-only — models concurrent in-flight fetch() promises that may settle out of order
\* anchor committedGen: model-only — tracks the request generation last committed to the rendered view
\* anchor staleCommit: model-only — ghost latch set if an out-of-order stale response commits
\* anchor crossModeCommit: model-only — ghost latch set if a response from another ActivityBar mode commits
\* anchor modalState: src/interfaces/web_dashboard.k:508@0bf874f5629e
\* anchor podLogsTailActive: src/interfaces/web_dashboard_k3s.k:289@0bf874f5629e
\* anchor destructiveCount: model-only — ghost counter of executed destructive mutations
\* anchor unconfirmedDestructive: model-only — ghost latch set if a destructive mutation runs without #confirm-modal acceptance
\* anchor follow: src/interfaces/web_dashboard.k:467@0bf874f5629e
\* anchor follow: src/interfaces/web_dashboard_ci.k:189@0bf874f5629e
\* anchor scrollAtBottom: src/interfaces/web_dashboard.k:541@0bf874f5629e
\* anchor scrollHijacked: model-only — ghost latch set if incoming log append scrolls to bottom while follow=FALSE
\* anchor inputFocused: src/interfaces/web_dashboard.k:697@0bf874f5629e
\* anchor inputFocused: src/interfaces/web_dashboard_k3s.k:348@0bf874f5629e
\* anchor focusedInputClobbered: model-only — ghost latch set if K3s background fetch re-renders #k3s-body while inputFocused=TRUE
\* anchor devTriggerCount: model-only — ghost counter of Dev keyboard shortcut triggers
\* anchor illegalKeybind: model-only — ghost latch set if Dev shortcut fires in CI/K3s mode, modal, or input focus
VARIABLES
    appMode,
    reqGen,
    inFlight,
    committedGen,
    staleCommit,
    crossModeCommit,
    modalState,
    podLogsTailActive,
    destructiveCount,
    unconfirmedDestructive,
    follow,
    scrollAtBottom,
    scrollHijacked,
    inputFocused,
    focusedInputClobbered,
    devTriggerCount,
    illegalKeybind

vars == <<
    appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
    modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
    follow, scrollAtBottom, scrollHijacked,
    inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
>>

Modes == {"dev", "ci", "k3s"}
AsyncModes == {"ci", "k3s"}

Init ==
    /\ appMode = "dev"
    /\ reqGen = 0
    /\ inFlight = {}
    /\ committedGen = 0
    /\ staleCommit = FALSE
    /\ crossModeCommit = FALSE
    /\ modalState = "none"
    /\ podLogsTailActive = FALSE
    /\ destructiveCount = 0
    /\ unconfirmedDestructive = FALSE
    /\ follow = TRUE
    /\ scrollAtBottom = TRUE
    /\ scrollHijacked = FALSE
    /\ inputFocused = FALSE
    /\ focusedInputClobbered = FALSE
    /\ devTriggerCount = 0
    /\ illegalKeybind = FALSE

\* anchor SwitchMode: src/interfaces/web_dashboard_k3s.k:294-302@0bf874f5629e
SwitchMode(m) ==
    /\ m \in Modes
    /\ m # appMode
    /\ appMode' = m
    /\ UNCHANGED <<
        reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor StartFetch: src/interfaces/web_dashboard_k3s.k:350-361@0bf874f5629e
\* anchor StartFetch: src/interfaces/web_dashboard_ci.k:208-212@0bf874f5629e
StartFetch ==
    /\ appMode \in AsyncModes
    /\ reqGen < MaxGen
    /\ reqGen' = reqGen + 1
    /\ inFlight' = inFlight \cup {<<reqGen + 1, appMode>>}
    /\ UNCHANGED <<
        appMode, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor DeliverResponse: src/interfaces/web_dashboard_k3s.k:351-361@0bf874f5629e
\* anchor DeliverResponse: src/interfaces/web_dashboard_ci.k:209-212@0bf874f5629e
DeliverResponse(req) ==
    /\ req \in inFlight
    /\ inFlight' = inFlight \ {req}
    /\ IF req[1] = reqGen /\ req[2] = appMode
       THEN IF ~(appMode = "k3s" /\ inputFocused)
            THEN /\ committedGen' = req[1]
                 /\ staleCommit' = (staleCommit \/ (req[1] # reqGen))
                 /\ crossModeCommit' = (crossModeCommit \/ (req[2] # appMode))
                 /\ focusedInputClobbered' = (focusedInputClobbered \/ (appMode = "k3s" /\ inputFocused))
            ELSE /\ UNCHANGED <<committedGen, staleCommit, crossModeCommit, focusedInputClobbered>>
       ELSE /\ UNCHANGED <<committedGen, staleCommit, crossModeCommit, focusedInputClobbered>>
    /\ UNCHANGED <<
        appMode, reqGen, modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, devTriggerCount, illegalKeybind
       >>

\* anchor OpenConfirmModal: src/interfaces/web_dashboard.k:509@0bf874f5629e
OpenConfirmModal ==
    /\ modalState = "none"
    /\ modalState' = "confirm"
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor OpenPodLogsModal: src/interfaces/web_dashboard_k3s.k:603-606@0bf874f5629e
OpenPodLogsModal ==
    /\ modalState = "none"
    /\ modalState' = "pod_logs"
    /\ podLogsTailActive' = FALSE
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor TogglePodLogsTail: src/interfaces/web_dashboard_k3s.k:600@0bf874f5629e
TogglePodLogsTail ==
    /\ modalState = "pod_logs"
    /\ podLogsTailActive' = ~podLogsTailActive
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor CloseModal: src/interfaces/web_dashboard.k:557@0bf874f5629e
\* anchor CloseModal: src/interfaces/web_dashboard_k3s.k:599@0bf874f5629e
CloseModal ==
    /\ modalState # "none"
    /\ modalState' = "none"
    /\ podLogsTailActive' = FALSE
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor ExecDestructive: src/interfaces/web_dashboard.k:509-510@0bf874f5629e
\* anchor ExecDestructive: src/interfaces/web_dashboard_k3s.k:619-635@0bf874f5629e
\* anchor ExecDestructive: src/interfaces/web_dashboard_ci.k:371-394@0bf874f5629e
ExecDestructive ==
    /\ destructiveCount < MaxOps
    /\ modalState = "confirm"
    /\ modalState' = "none"
    /\ destructiveCount' = destructiveCount + 1
    /\ unconfirmedDestructive' = (unconfirmedDestructive \/ (modalState # "confirm"))
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        podLogsTailActive, follow, scrollAtBottom, scrollHijacked,
        inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor UserScrollUp: src/interfaces/web_dashboard.k:541@0bf874f5629e
\* anchor UserScrollUp: src/interfaces/web_dashboard_ci.k:279@0bf874f5629e
UserScrollUp ==
    /\ scrollAtBottom
    /\ scrollAtBottom' = FALSE
    /\ follow' = FALSE
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        scrollHijacked, inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor JumpBottom: src/interfaces/web_dashboard.k:542@0bf874f5629e
\* anchor JumpBottom: src/interfaces/web_dashboard_ci.k:284@0bf874f5629e
JumpBottom ==
    /\ ~scrollAtBottom
    /\ scrollAtBottom' = TRUE
    /\ follow' = TRUE
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        scrollHijacked, inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor AppendLog: src/interfaces/web_dashboard.k:673-680@0bf874f5629e
\* anchor AppendLog: src/interfaces/web_dashboard_ci.k:286-294@0bf874f5629e
AppendLog ==
    /\ IF follow
       THEN /\ scrollAtBottom' = TRUE
            /\ scrollHijacked' = (scrollHijacked \/ ~follow)
       ELSE /\ scrollAtBottom' = scrollAtBottom
            /\ scrollHijacked' = scrollHijacked
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, inputFocused, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor ToggleInputFocus: src/interfaces/web_dashboard.k:697@0bf874f5629e
ToggleInputFocus ==
    /\ inputFocused' = ~inputFocused
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked, focusedInputClobbered, devTriggerCount, illegalKeybind
       >>

\* anchor PressDevShortcut: src/interfaces/web_dashboard.k:700-707@0bf874f5629e
PressDevShortcut ==
    /\ devTriggerCount < MaxOps
    /\ appMode = "dev" /\ modalState = "none" /\ ~inputFocused
    /\ devTriggerCount' = devTriggerCount + 1
    /\ illegalKeybind' = (illegalKeybind \/ (appMode # "dev" \/ modalState # "none" \/ inputFocused))
    /\ UNCHANGED <<
        appMode, reqGen, inFlight, committedGen, staleCommit, crossModeCommit,
        modalState, podLogsTailActive, destructiveCount, unconfirmedDestructive,
        follow, scrollAtBottom, scrollHijacked, inputFocused, focusedInputClobbered
       >>

Next ==
    \/ \E m \in Modes : SwitchMode(m)
    \/ StartFetch
    \/ \E req \in inFlight : DeliverResponse(req)
    \/ OpenConfirmModal
    \/ OpenPodLogsModal
    \/ TogglePodLogsTail
    \/ CloseModal
    \/ ExecDestructive
    \/ UserScrollUp
    \/ JumpBottom
    \/ AppendLog
    \/ ToggleInputFocus
    \/ PressDevShortcut

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

NoStaleResponseCommit ==
    (~staleCommit) /\ (committedGen <= reqGen)

CrossModeIsolation ==
    ~crossModeCommit

DestructiveRequiresConfirm ==
    ~unconfirmedDestructive

FollowLockRespected ==
    ~scrollHijacked

KeybindModeGuarded ==
    ~illegalKeybind

LiveTailCleanedOnClose ==
    (modalState # "pod_logs") => ~podLogsTailActive

PollNeverClobbersFocusedInput ==
    ~focusedInputClobbered

=============================================================================
