#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCRIPTS="${DMOKA_TLA_SCRIPTS:-/Users/roylin/.gemini/config/plugins/dmoka-skills/skills/model-check-design/scripts}"
export PATH="/opt/homebrew/opt/openjdk/bin:$PATH"
BASE_REF="${BASE_REF:-22f804f6bc14}"

SPECS=(
    DevReconcileLoop
    ResourceDagAndDisable
    ControlPlaneCasAndCleanup
)

TMP_CFG="$(mktemp -d /tmp/kact-tla-plus1-XXXXXX)"
trap 'rm -rf "$TMP_CFG"' EXIT

echo "=== kact Dev Engine Formal Verification Suite (3 TLA+ Specs / 11 Invariants, sync=$BASE_REF) ==="

echo ""
echo "--- [1/5] Code Anchor Verification (anchors.sh) ---"
for s in "${SPECS[@]}"; do
    echo "[$s]"
    bash "$SCRIPTS/anchors.sh" "specs/tla/$s.tla" --repo "$ROOT" | tail -n 1
done

echo ""
echo "--- [2/5] Base Exhaustive TLC Verification ---"
for s in "${SPECS[@]}"; do
    echo "[$s — base]"
    bash "$SCRIPTS/model-check-design.sh" "specs/tla/$s.tla" --config "specs/tla/$s.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
done

echo ""
echo "--- [3/5] +1 Scaled Exhaustive TLC Verification ---"
sed 's/MaxGen = 3/MaxGen = 4/' "$ROOT/specs/tla/DevReconcileLoop.cfg" > "$TMP_CFG/DevReconcileLoop_p1.cfg"
sed 's/MaxSteps = 8/MaxSteps = 10/' "$ROOT/specs/tla/ResourceDagAndDisable.cfg" > "$TMP_CFG/ResourceDagAndDisable_p1.cfg"
sed 's/MaxCmds = 2/MaxCmds = 3/' "$ROOT/specs/tla/ControlPlaneCasAndCleanup.cfg" > "$TMP_CFG/ControlPlaneCasAndCleanup_p1.cfg"

echo "[DevReconcileLoop — +1 (MaxGen=4)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/DevReconcileLoop.tla" --config "$TMP_CFG/DevReconcileLoop_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[ResourceDagAndDisable — +1 (MaxSteps=10)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/ResourceDagAndDisable.tla" --config "$TMP_CFG/ResourceDagAndDisable_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[ControlPlaneCasAndCleanup — +1 (MaxCmds=3)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/ControlPlaneCasAndCleanup.tla" --config "$TMP_CFG/ControlPlaneCasAndCleanup_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"

echo ""
echo "--- [4/5] Able-to-Fail Planted Mutant Proofs (11/11 Invariants) ---"
run_m() {
    echo "[$1]"
    bash "$SCRIPTS/able-to-fail.sh" "$2" --config "$3" --line "$4" --from "$5" --to "$6" | grep -E "VERDICT:|reason:"
}

run_m "DevReconcileLoop / NoLostFileChange" \
    "specs/tla/DevReconcileLoop.tla" "specs/tla/DevReconcileLoop.cfg" 82 \
    'IF ~disabled /\ pendingGen > activeGen THEN "PENDING"' 'IF FALSE THEN "PENDING"'
run_m "DevReconcileLoop / FallbackNeverLiveUpdates" \
    "specs/tla/DevReconcileLoop.tla" "specs/tla/DevReconcileLoop.cfg" 89 \
    '/\ hasInitialized /\ ~forceFull' '/\ TRUE'
run_m "DevReconcileLoop / MonotonicGeneration" \
    "specs/tla/DevReconcileLoop.tla" "specs/tla/DevReconcileLoop.cfg" 70 \
    "activeGen' = pendingGen" "activeGen' = pendingGen + 1"
run_m "DevReconcileLoop / DisabledNeverStartsBuild" \
    "specs/tla/DevReconcileLoop.tla" "specs/tla/DevReconcileLoop.cfg" 69 \
    '/\ ~disabled /\ updateStatus = "PENDING"' '/\ updateStatus \in {"PENDING", "NONE"}'

run_m "ResourceDagAndDisable / DepReadinessGating" \
    "specs/tla/ResourceDagAndDisable.tla" "specs/tla/ResourceDagAndDisable.cfg" 78 \
    '/\ DbReady' '/\ TRUE'
run_m "ResourceDagAndDisable / DisabledDepBlocksDownstream" \
    "specs/tla/ResourceDagAndDisable.tla" "specs/tla/ResourceDagAndDisable.cfg" 104 \
    '/\ ~dbDis /\ dbUpd # "IN_PROGRESS" /\ apiUpd # "IN_PROGRESS"' '/\ ~dbDis /\ dbUpd # "IN_PROGRESS"'
run_m "ResourceDagAndDisable / CiPassRequiresAllReady" \
    "specs/tla/ResourceDagAndDisable.tla" "specs/tla/ResourceDagAndDisable.cfg" 114 \
    'ELSE IF (dbDis \/ DbReady) /\ (apiDis \/ ApiReady) THEN "PASS"' 'ELSE IF TRUE THEN "PASS"'

run_m "ControlPlaneCasAndCleanup / ZeroOrphanForwardsOnShutdown" \
    "specs/tla/ControlPlaneCasAndCleanup.tla" "specs/tla/ControlPlaneCasAndCleanup.cfg" 128 \
    "fwdActive' = FALSE" "fwdActive' = fwdActive"
run_m "ControlPlaneCasAndCleanup / DisabledHasNoLiveForward" \
    "specs/tla/ControlPlaneCasAndCleanup.tla" "specs/tla/ControlPlaneCasAndCleanup.cfg" 74 \
    "fwdActive' = FALSE" "fwdActive' = fwdActive"
run_m "ControlPlaneCasAndCleanup / CommandsProcessedAtMostOnce" \
    "specs/tla/ControlPlaneCasAndCleanup.tla" "specs/tla/ControlPlaneCasAndCleanup.cfg" 71 \
    'cmdState'\'' = [cmdState EXCEPT ![id] = "done"]' "cmdState' = cmdState"
run_m "ControlPlaneCasAndCleanup / ValidForwardTarget" \
    "specs/tla/ControlPlaneCasAndCleanup.tla" "specs/tla/ControlPlaneCasAndCleanup.cfg" 117 \
    '/\ ~shuttingDown /\ ~disabled /\ podIp > 0' '/\ ~shuttingDown /\ podIp >= 0'

echo ""
echo "--- [5/5] Frozen Invariants & Escape-Hatch Audit ---"
for s in "${SPECS[@]}"; do
    bash "$SCRIPTS/freeze.sh" check "specs/tla/$s.tla" --config "specs/tla/$s.cfg"
done
bash "$SCRIPTS/escape-hatches.sh" "$BASE_REF"

echo ""
echo "=== ALL 3 KACT DEV ENGINE TLA+ SPECS (11/11 INVARIANTS) VERIFIED WITH 0 ESCAPE HATCHES ==="
