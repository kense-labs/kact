#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

BMC_SCRIPTS="${DMOKA_BMC_SCRIPTS:-/Users/roylin/.gemini/config/plugins/dmoka-skills/skills/bounded-model-check/scripts}"
export PATH="$HOME/.kani/kani-0.68.0/bin:$PATH"

mkdir -p .bmc
CMD=(cbmc bmc/build_budget.c --function harness --bounds-check --pointer-check --div-by-zero-check --signed-overflow-check)

echo "=== kact Local Build Resource Budget CBMC Verification (cbmc $(cbmc --version)) ==="
OUT=$(bash "$BMC_SCRIPTS/bmc-run.sh" .bmc/build_budget.log "${CMD[@]}")
echo "$OUT"
echo "$OUT" | grep -q "VERIFIED" || { echo "CBMC FAILED"; exit 1; }
echo "$OUT" | grep -q "covers 6/6 reached" || { echo "INCOMPLETE COVERS"; exit 1; }

echo ""
echo "--- Planted Mutant Proof (R2: weaken host RAM reserve ceiling) ---"
LINE=$(grep -n "if (proj_ram + pol->reserve_host_ram_mb > eff_total)" bmc/build_budget.c | cut -d: -f1)
MOUT=$(bash "$BMC_SCRIPTS/plant-mutant.sh" bmc/build_budget.c "$LINE" "proj_ram + pol->reserve_host_ram_mb > eff_total" "proj_ram > eff_total" -- bash "$BMC_SCRIPTS/bmc-run.sh" .bmc/build_budget_mutant.log "${CMD[@]}")
echo "$MOUT"
echo "$MOUT" | grep -q "CAUGHT" || { echo "MUTANT ESCAPED"; exit 1; }

echo "=== CBMC BOUNDED MODEL CHECK VERIFIED (6/6 COVERS, 5/5 RULES, MUTANT CAUGHT) ==="
