#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCRIPTS="${DMOKA_TLA_SCRIPTS:-/Users/roylin/.gemini/config/plugins/dmoka-skills/skills/model-check-design/scripts}"
export PATH="/opt/homebrew/opt/openjdk@21/bin:/opt/homebrew/opt/openjdk/bin:$PATH"
if [[ -x "/opt/homebrew/opt/openjdk@21/bin/java" ]]; then
    export JAVA="/opt/homebrew/opt/openjdk@21/bin/java"
fi
export TLA2TOOLS_JAR="${TLA2TOOLS_JAR:-$ROOT/build/tla2tools.jar}"
BASE_REF="${BASE_REF:-f10087e4a7ec}"

SPECS=(
    VmLeaseAndBudget
    ReleaseTwoPhaseGate
    WaveSchedulerDag
    VmAsCodeCoW
)

TMP_CFG="$(mktemp -d /tmp/kact-lb-tla-XXXXXX)"
trap 'rm -rf "$TMP_CFG"' EXIT

echo "=== kact Local Cross-Platform Build Formal Verification Suite (4 TLA+ Specs / 19 Invariants) ==="

echo ""
echo "--- [1/5] Code Anchor Verification (anchors.sh) ---"
for s in "${SPECS[@]}"; do
    echo "[$s]"
    bash "$SCRIPTS/anchors.sh" "specs/tla/$s.tla" | tail -n 1
done

echo ""
echo "--- [2/5] Base Exhaustive TLC Verification ---"
for s in "${SPECS[@]}"; do
    echo "[$s — base]"
    bash "$SCRIPTS/model-check-design.sh" "specs/tla/$s.tla" --config "specs/tla/$s.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
done

echo ""
echo "--- [3/5] +1 Scaled Exhaustive TLC Verification ---"
sed 's/MaxSteps = 5/MaxSteps = 6/' "$ROOT/specs/tla/VmLeaseAndBudget.cfg" > "$TMP_CFG/VmLeaseAndBudget_p1.cfg"
sed 's/NumTargets = 2/NumTargets = 3/' "$ROOT/specs/tla/ReleaseTwoPhaseGate.cfg" > "$TMP_CFG/ReleaseTwoPhaseGate_p1.cfg"
sed 's/HasSecondPair = FALSE/HasSecondPair = TRUE/' "$ROOT/specs/tla/WaveSchedulerDag.cfg" > "$TMP_CFG/WaveSchedulerDag_p1.cfg"
sed 's/MaxSteps = 4/MaxSteps = 5/' "$ROOT/specs/tla/VmAsCodeCoW.cfg" > "$TMP_CFG/VmAsCodeCoW_p1.cfg"

echo "[VmLeaseAndBudget — +1 (MaxSteps=6)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/VmLeaseAndBudget.tla" --config "$TMP_CFG/VmLeaseAndBudget_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[ReleaseTwoPhaseGate — +1 (NumTargets=3)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/ReleaseTwoPhaseGate.tla" --config "$TMP_CFG/ReleaseTwoPhaseGate_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[WaveSchedulerDag — +1 (HasSecondPair=TRUE, 5 jobs)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/WaveSchedulerDag.tla" --config "$TMP_CFG/WaveSchedulerDag_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[VmAsCodeCoW — +1 (MaxSteps=5)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/VmAsCodeCoW.tla" --config "$TMP_CFG/VmAsCodeCoW_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"

echo ""
echo "--- [4/5] Able-to-Fail Planted Mutant Proofs (19/19 Invariants) ---"
run_m() {
    echo "[$1]"
    bash "$SCRIPTS/able-to-fail.sh" "$2" --config "$3" --line "$4" --from "$5" --to "$6" | grep -E "VERDICT:|reason:"
}

# VmLeaseAndBudget (5 invariants)
run_m "VmLeaseAndBudget / GuestRamWithinBudget" \
    "specs/tla/VmLeaseAndBudget.tla" "specs/tla/VmLeaseAndBudget.cfg" 75 \
    "guestRamUsed' = guestRamUsed + 1" "guestRamUsed' = guestRamUsed + 2"
run_m "VmLeaseAndBudget / MaxParallelVmsRespected" \
    "specs/tla/VmLeaseAndBudget.tla" "specs/tla/VmLeaseAndBudget.cfg" 69 \
    '/\ Cardinality(ActiveVms) < MaxParallelVms' '/\ TRUE'
run_m "VmLeaseAndBudget / NoOrphanSwtpmOrPid" \
    "specs/tla/VmLeaseAndBudget.tla" "specs/tla/VmLeaseAndBudget.cfg" 134 \
    "swtpmRunning' = [swtpmRunning EXCEPT ![v] = FALSE]" "swtpmRunning' = swtpmRunning"
run_m "VmLeaseAndBudget / ActiveLeaseImpliesBusyAndAlive" \
    "specs/tla/VmLeaseAndBudget.tla" "specs/tla/VmLeaseAndBudget.cfg" 123 \
    "leases' = [leases EXCEPT ![v] = 0]" "leases' = leases"
run_m "VmLeaseAndBudget / EjectSafeMeansAllHalted" \
    "specs/tla/VmLeaseAndBudget.tla" "specs/tla/VmLeaseAndBudget.cfg" 162 \
    '/\ AllHalted' '/\ TRUE'

# ReleaseTwoPhaseGate (4 invariants)
run_m "ReleaseTwoPhaseGate / NoFeedBeforeAllBinariesVerified" \
    "specs/tla/ReleaseTwoPhaseGate.tla" "specs/tla/ReleaseTwoPhaseGate.cfg" 116 \
    '/\ AllBinariesVerified' '/\ binaryUploaded[t]'
run_m "ReleaseTwoPhaseGate / StableRequiresMacosSigned" \
    "specs/tla/ReleaseTwoPhaseGate.tla" "specs/tla/ReleaseTwoPhaseGate.cfg" 50 \
    '/\ (t = 1 => macosSigned[t])' '/\ TRUE'
run_m "ReleaseTwoPhaseGate / NoCommitMismatchUploaded" \
    "specs/tla/ReleaseTwoPhaseGate.tla" "specs/tla/ReleaseTwoPhaseGate.cfg" 48 \
    '/\ commitMatches[t]' '/\ TRUE'
run_m "ReleaseTwoPhaseGate / VerifiedImpliesAllPublished" \
    "specs/tla/ReleaseTwoPhaseGate.tla" "specs/tla/ReleaseTwoPhaseGate.cfg" 132 \
    '/\ \A t \in Targets : binaryUploaded[t] /\ binaryVerified[t] /\ feedPublished[t] /\ publicVerified[t]' '/\ TRUE'

# WaveSchedulerDag (4 invariants)
run_m "WaveSchedulerDag / DepOrderPreserved" \
    "specs/tla/WaveSchedulerDag.tla" "specs/tla/WaveSchedulerDag.cfg" 66 \
    '/\ \A j \in S : jobState[j] = "pending" /\ NeedsSatisfied(j) /\ ~NeedsFailed(j)' '/\ \A j \in S : jobState[j] = "pending" /\ ~NeedsFailed(j)'
run_m "WaveSchedulerDag / WaveConcurrencyBounded" \
    "specs/tla/WaveSchedulerDag.tla" "specs/tla/WaveSchedulerDag.cfg" 67 \
    '/\ Cardinality({j \in S : IsVm(j)}) <= MaxVmConc' '/\ TRUE'
run_m "WaveSchedulerDag / SkippedImpliesUpstreamFailed" \
    "specs/tla/WaveSchedulerDag.tla" "specs/tla/WaveSchedulerDag.cfg" 56 \
    '/\ NeedsFailed(j)' '/\ TRUE'
run_m "WaveSchedulerDag / RunTerminalComplete" \
    "specs/tla/WaveSchedulerDag.tla" "specs/tla/WaveSchedulerDag.cfg" 106 \
    '/\ (cancelReq \/ (\A j \in Jobs : jobState[j] # "pending"))' '/\ TRUE'

# VmAsCodeCoW (6 invariants — every mutant mutates a real action transition)
run_m "VmAsCodeCoW / NoResetWhileLeased" \
    "specs/tla/VmAsCodeCoW.tla" "specs/tla/VmAsCodeCoW.cfg" 181 \
    '/\ leases = 0 /\ ~vmRunning' '/\ TRUE'
run_m "VmAsCodeCoW / BackingFilesAlwaysReadOnly" \
    "specs/tla/VmAsCodeCoW.tla" "specs/tla/VmAsCodeCoW.cfg" 153 \
    "l1ReadOnly' = TRUE" "l1ReadOnly' = FALSE"
run_m "VmAsCodeCoW / CacheVolumePreserved" \
    "specs/tla/VmAsCodeCoW.tla" "specs/tla/VmAsCodeCoW.cfg" 183 \
    "cacheIntact' = cacheIntact" "cacheIntact' = FALSE"
run_m "VmAsCodeCoW / LicensedImageNeverExported" \
    "specs/tla/VmAsCodeCoW.tla" "specs/tla/VmAsCodeCoW.cfg" 193 \
    '/\ ~licensed' '/\ TRUE'
run_m "VmAsCodeCoW / Layer1RebuildPreservesLayer0" \
    "specs/tla/VmAsCodeCoW.tla" "specs/tla/VmAsCodeCoW.cfg" 156 \
    "lastOpMutatedL0OnL1Bake' = FALSE" "lastOpMutatedL0OnL1Bake' = TRUE"
run_m "VmAsCodeCoW / InSyncImpliesHashMatch" \
    "specs/tla/VmAsCodeCoW.tla" "specs/tla/VmAsCodeCoW.cfg" 115 \
    "reportedInSync' = (localOsVer = specOsVer /\ localToolsVer = specToolsVer)" "reportedInSync' = TRUE"

echo ""
echo "--- [5/5] Frozen Invariants & Escape-Hatch Audit ---"
for s in "${SPECS[@]}"; do
    if [[ ! -f "specs/tla/$s.frozen" ]]; then
        bash "$SCRIPTS/freeze.sh" record "specs/tla/$s.tla" --config "specs/tla/$s.cfg"
    fi
    bash "$SCRIPTS/freeze.sh" check "specs/tla/$s.tla" --config "specs/tla/$s.cfg"
done
bash "$SCRIPTS/escape-hatches.sh" "$BASE_REF"

echo ""
echo "=== ALL 4 KACT LOCAL BUILD TLA+ SPECS (19/19 INVARIANTS) VERIFIED WITH 0 ESCAPE HATCHES ==="
