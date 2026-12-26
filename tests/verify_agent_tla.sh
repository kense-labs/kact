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

SPECS=(
    AgentSessionProtocol
    KgpuiDashboardStateMachine
)

TMP_CFG="$(mktemp -d /tmp/kact-agent-tla-XXXXXX)"
trap 'rm -rf "$TMP_CFG"' EXIT

echo "=== KAct Pure-K KGPUI & Agent Session Formal Verification Suite (2 TLA+ Specs / 11 Invariants) ==="

echo ""
echo "--- [1/4] Base Exhaustive TLC Verification ---"
for s in "${SPECS[@]}"; do
    echo "[$s — base]"
    bash "$SCRIPTS/model-check-design.sh" "specs/tla/$s.tla" --config "specs/tla/$s.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
done

echo ""
echo "--- [2/4] +1 Scaled Exhaustive TLC Verification ---"
sed 's/MaxSeq = 4/MaxSeq = 5/' "$ROOT/specs/tla/AgentSessionProtocol.cfg" > "$TMP_CFG/AgentSessionProtocol_p1.cfg"
sed 's/MaxSteps = 4/MaxSteps = 5/' "$ROOT/specs/tla/KgpuiDashboardStateMachine.cfg" > "$TMP_CFG/KgpuiDashboardStateMachine_p1.cfg"

echo "[AgentSessionProtocol — +1 (MaxSeq=5)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/AgentSessionProtocol.tla" --config "$TMP_CFG/AgentSessionProtocol_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[KgpuiDashboardStateMachine — +1 (MaxSteps=5)]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/KgpuiDashboardStateMachine.tla" --config "$TMP_CFG/KgpuiDashboardStateMachine_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"

echo ""
echo "--- [3/4] Able-to-Fail Planted Mutant Proofs ---"
run_m() {
    echo "[$1]"
    bash "$SCRIPTS/able-to-fail.sh" "$2" --config "$3" --line "$4" --from "$5" --to "$6" | grep -E "VERDICT:|reason:"
}

run_m "AgentSessionProtocol / BudgetNeverExceeded" \
    "specs/tla/AgentSessionProtocol.tla" "specs/tla/AgentSessionProtocol.cfg" 41 \
    '/\ budgetUsed + 1 <= BudgetLimit' '/\ TRUE'
run_m "AgentSessionProtocol / NonceWellFormed" \
    "specs/tla/AgentSessionProtocol.tla" "specs/tla/AgentSessionProtocol.cfg" 69 \
    "pendingHash' = 0" "pendingHash' = pendingHash"
run_m "AgentSessionProtocol / RollbackPreservesCommitted" \
    "specs/tla/AgentSessionProtocol.tla" "specs/tla/AgentSessionProtocol.cfg" 95 \
    "committedBeforeFail' = checkpoint" "committedBeforeFail' = checkpoint + 1"
run_m "KgpuiDashboardStateMachine / ClosedWindowHasNoModal" \
    "specs/tla/KgpuiDashboardStateMachine.tla" "specs/tla/KgpuiDashboardStateMachine.cfg" 81 \
    "cmdkOpen' = FALSE" "cmdkOpen' = cmdkOpen"
run_m "KgpuiDashboardStateMachine / ShutdownWaitsForStaging" \
    "specs/tla/KgpuiDashboardStateMachine.tla" "specs/tla/KgpuiDashboardStateMachine.cfg" 79 \
    '/\ ~diffStagingBusy' '/\ TRUE'

echo ""
echo "--- [4/4] Done: All Pure-K KGPUI & Agent Session TLA+ checks PASSED ---"
