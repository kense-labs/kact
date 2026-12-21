------------------------ MODULE ReleaseTwoPhaseGate ------------------------
\* sync: f10087e4a7ec
(*
 * Formal TLA+ Specification of kact's Six-Architecture Release Completeness
 * and Two-Phase Publish Safety Barrier.
 *
 * Target 1 represents macOS (requiring Developer ID signing + notarization on stable).
 * Targets 2..NumTargets represent Windows / Linux architectures.
 *
 * Proves 4 invariants:
 *   1. NoFeedBeforeAllBinariesVerified: update feed manifests NEVER publish before every
 *      required target has its binary uploaded AND SHA-256 verified.
 *   2. StableRequiresMacosSigned: macOS binary/feed NEVER publishes unsigned.
 *   3. NoCommitMismatchUploaded: no mismatched-commit or failed-test artifact is ever uploaded/published.
 *   4. VerifiedImpliesAllPublished: release status reaches VERIFIED iff all targets are uploaded,
 *      verified, feed-published, and public-download verified.
 *)
EXTENDS Naturals

CONSTANTS NumTargets

\* anchor built: src/domain/release_policy_ctx.k:15-17@f10087e4a7ec
\* anchor commitMatches: src/domain/release_policy_ctx.k:14@f10087e4a7ec
\* anchor testsPassed: src/domain/release_policy_ctx.k:19@f10087e4a7ec
\* anchor macosSigned: src/domain/release_policy_ctx.k:20@f10087e4a7ec
\* anchor binaryUploaded: src/domain/release_policy_ctx.k:21@f10087e4a7ec
\* anchor binaryVerified: src/domain/release_policy_ctx.k:22@f10087e4a7ec
\* anchor feedPublished: src/domain/release_policy_ctx.k:23@f10087e4a7ec
\* anchor publicVerified: src/domain/release_policy_ctx.k:24@f10087e4a7ec
\* anchor releaseStatus: src/infrastructure/build_store.k:121@f10087e4a7ec
VARIABLES
    built,
    commitMatches,
    testsPassed,
    macosSigned,
    binaryUploaded,
    binaryVerified,
    feedPublished,
    publicVerified,
    releaseStatus

vars == <<built, commitMatches, testsPassed, macosSigned, binaryUploaded, binaryVerified, feedPublished, publicVerified, releaseStatus>>

Targets == 1..NumTargets

Phase1TargetReady(t) ==
    /\ built[t]
    /\ commitMatches[t]
    /\ testsPassed[t]
    /\ (t = 1 => macosSigned[t])

AllBinariesVerified ==
    \A u \in Targets :
        /\ Phase1TargetReady(u)
        /\ binaryUploaded[u]
        /\ binaryVerified[u]

Init ==
    /\ built = [t \in Targets |-> FALSE]
    /\ commitMatches = [t \in Targets |-> FALSE]
    /\ testsPassed = [t \in Targets |-> FALSE]
    /\ macosSigned = [t \in Targets |-> FALSE]
    /\ binaryUploaded = [t \in Targets |-> FALSE]
    /\ binaryVerified = [t \in Targets |-> FALSE]
    /\ feedPublished = [t \in Targets |-> FALSE]
    /\ publicVerified = [t \in Targets |-> FALSE]
    /\ releaseStatus = "DRAFT"

\* anchor BuildTargetOk: src/domain/release_policy_ctx.k:94-114@f10087e4a7ec
BuildTargetOk(t) ==
    /\ releaseStatus \in {"DRAFT", "UPLOADING"}
    /\ ~binaryUploaded[t]
    /\ built' = [built EXCEPT ![t] = TRUE]
    /\ commitMatches' = [commitMatches EXCEPT ![t] = TRUE]
    /\ testsPassed' = [testsPassed EXCEPT ![t] = TRUE]
    /\ UNCHANGED <<macosSigned, binaryUploaded, binaryVerified, feedPublished, publicVerified, releaseStatus>>

\* anchor BuildTargetBad: src/domain/release_policy_ctx.k:94-114@f10087e4a7ec
BuildTargetBad(t) ==
    /\ releaseStatus = "DRAFT"
    /\ ~built[t]
    /\ built' = [built EXCEPT ![t] = TRUE]
    /\ commitMatches' = [commitMatches EXCEPT ![t] = FALSE]
    /\ testsPassed' = [testsPassed EXCEPT ![t] = TRUE]
    /\ UNCHANGED <<macosSigned, binaryUploaded, binaryVerified, feedPublished, publicVerified, releaseStatus>>

\* anchor SignMacos: src/domain/release_policy_ctx.k:115-121@f10087e4a7ec
SignMacos ==
    /\ releaseStatus \in {"DRAFT", "UPLOADING"}
    /\ built[1]
    /\ ~macosSigned[1]
    /\ macosSigned' = [macosSigned EXCEPT ![1] = TRUE]
    /\ UNCHANGED <<built, commitMatches, testsPassed, binaryUploaded, binaryVerified, feedPublished, publicVerified, releaseStatus>>

\* anchor UploadBinary: src/domain/release_policy_ctx.k:74-132@f10087e4a7ec
UploadBinary(t) ==
    /\ releaseStatus \in {"DRAFT", "UPLOADING"}
    /\ ~binaryUploaded[t]
    /\ Phase1TargetReady(t)
    /\ binaryUploaded' = [binaryUploaded EXCEPT ![t] = TRUE]
    /\ releaseStatus' = "UPLOADING"
    /\ UNCHANGED <<built, commitMatches, testsPassed, macosSigned, binaryVerified, feedPublished, publicVerified>>

\* anchor VerifyBinary: src/domain/release_policy_ctx.k:150-155@f10087e4a7ec
VerifyBinary(t) ==
    /\ releaseStatus = "UPLOADING"
    /\ binaryUploaded[t]
    /\ ~binaryVerified[t]
    /\ binaryVerified' = [binaryVerified EXCEPT ![t] = TRUE]
    /\ UNCHANGED <<built, commitMatches, testsPassed, macosSigned, binaryUploaded, feedPublished, publicVerified, releaseStatus>>

\* anchor PublishFeed: src/domain/release_policy_ctx.k:135-161@f10087e4a7ec
PublishFeed(t) ==
    /\ releaseStatus \in {"UPLOADING", "PUBLISHED"}
    /\ ~feedPublished[t]
    /\ AllBinariesVerified
    /\ feedPublished' = [feedPublished EXCEPT ![t] = TRUE]
    /\ releaseStatus' = "PUBLISHED"
    /\ UNCHANGED <<built, commitMatches, testsPassed, macosSigned, binaryUploaded, binaryVerified, publicVerified>>

\* anchor VerifyPublicReadback: src/domain/release_policy_ctx.k:164-175@f10087e4a7ec
VerifyPublicReadback(t) ==
    /\ releaseStatus = "PUBLISHED"
    /\ feedPublished[t]
    /\ ~publicVerified[t]
    /\ publicVerified' = [publicVerified EXCEPT ![t] = TRUE]
    /\ UNCHANGED <<built, commitMatches, testsPassed, macosSigned, binaryUploaded, binaryVerified, feedPublished, releaseStatus>>

\* anchor MarkReleaseVerified: src/domain/release_policy_ctx.k:164-175@f10087e4a7ec
MarkReleaseVerified ==
    /\ releaseStatus = "PUBLISHED"
    /\ \A t \in Targets : binaryUploaded[t] /\ binaryVerified[t] /\ feedPublished[t] /\ publicVerified[t]
    /\ releaseStatus' = "VERIFIED"
    /\ UNCHANGED <<built, commitMatches, testsPassed, macosSigned, binaryUploaded, binaryVerified, feedPublished, publicVerified>>

\* anchor RollbackRelease: src/infrastructure/build_store.k:121@f10087e4a7ec
RollbackRelease ==
    /\ releaseStatus = "PUBLISHED"
    /\ releaseStatus' = "ROLLED_BACK"
    /\ UNCHANGED <<built, commitMatches, testsPassed, macosSigned, binaryUploaded, binaryVerified, feedPublished, publicVerified>>

\* anchor Done: model-only — terminal stuttering after release verified or rolled back
Done ==
    /\ releaseStatus \in {"VERIFIED", "ROLLED_BACK"}
    /\ UNCHANGED vars

Next ==
    \/ (\E t \in Targets :
           \/ BuildTargetOk(t)
           \/ BuildTargetBad(t)
           \/ UploadBinary(t)
           \/ VerifyBinary(t)
           \/ PublishFeed(t)
           \/ VerifyPublicReadback(t))
    \/ SignMacos
    \/ MarkReleaseVerified
    \/ RollbackRelease
    \/ Done

Spec == Init /\ [][Next]_vars

NoFeedBeforeAllBinariesVerified ==
    (\E t \in Targets : feedPublished[t]) => (\A u \in Targets : binaryUploaded[u] /\ binaryVerified[u])

StableRequiresMacosSigned ==
    (binaryUploaded[1] \/ feedPublished[1]) => macosSigned[1]

NoCommitMismatchUploaded ==
    \A t \in Targets : (binaryUploaded[t] \/ feedPublished[t]) => (commitMatches[t] /\ testsPassed[t])

VerifiedImpliesAllPublished ==
    (releaseStatus = "VERIFIED") => (\A t \in Targets : binaryUploaded[t] /\ binaryVerified[t] /\ feedPublished[t] /\ publicVerified[t])

=============================================================================
