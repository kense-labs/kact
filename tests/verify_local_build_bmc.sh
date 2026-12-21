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

echo "=== CBMC BOUNDED MODEL CHECK #1 VERIFIED (build_budget: 6/6 COVERS, 5/5 RULES, MUTANT CAUGHT) ==="

echo ""
CMD2=(cbmc bmc/vm_iac_policy.c --function harness --bounds-check --pointer-check --div-by-zero-check --signed-overflow-check)
echo "=== kact VM-as-Code Policy CBMC Verification (cbmc $(cbmc --version)) ==="
OUT2=$(bash "$BMC_SCRIPTS/bmc-run.sh" .bmc/vm_iac_policy.log "${CMD2[@]}")
echo "$OUT2"
echo "$OUT2" | grep -q "VERIFIED" || { echo "CBMC vm_iac_policy FAILED"; exit 1; }
echo "$OUT2" | grep -q "covers 6/6 reached" || { echo "INCOMPLETE COVERS in vm_iac_policy"; exit 1; }

echo ""
echo "--- Planted Mutant Proof (V1: drop Windows compliance block on box export) ---"
LINE2=$(grep -n "if (os_kind == OS_WINDOWS) return false;" bmc/vm_iac_policy.c | cut -d: -f1)
MOUT2=$(bash "$BMC_SCRIPTS/plant-mutant.sh" bmc/vm_iac_policy.c "$LINE2" "if (os_kind == OS_WINDOWS) return false;" "if (0) return false;" -- bash "$BMC_SCRIPTS/bmc-run.sh" .bmc/vm_iac_policy_mutant.log "${CMD2[@]}")
echo "$MOUT2"
echo "$MOUT2" | grep -q "CAUGHT" || { echo "MUTANT V1 ESCAPED"; exit 1; }

echo "=== ALL CBMC BOUNDED MODEL CHECKS VERIFIED (12/12 COVERS, 10/10 RULES, 2/2 MUTANTS CAUGHT) ==="
