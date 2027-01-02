#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
export PATH="/opt/homebrew/opt/openjdk@21/bin:/opt/homebrew/opt/openjdk/bin:$PATH"
TLA_JAR="${TLA2TOOLS_JAR:-}"
if [ -z "$TLA_JAR" ]; then
    for cand in "$ROOT/build/tla2tools-1.7.4.jar" "$ROOT/../kmobile/build/tla2tools.jar" "$HOME/.cache/model-check-design/tla2tools-1.8.0.jar"; do
        if [ -f "$cand" ]; then TLA_JAR="$cand"; break; fi
    done
fi
TMP="$(mktemp -d /tmp/kact-fleet-tla-XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

run_tlc() {
    local label="$1" spec="$2" cfg="$3" expect_fail="${4:-0}"
    local log="$TMP/tlc.log"
    cp "$spec" "$TMP/$(basename "$spec")" 2>/dev/null || true
    cp "$cfg" "$TMP/$(basename "$cfg")" 2>/dev/null || true
    if (cd "$TMP" && java -XX:+UseParallelGC -cp "$TLA_JAR" tlc2.TLC -workers auto -metadir "$TMP/meta_$RANDOM" -config "$(basename "$cfg")" "$(basename "$spec")") > "$log" 2>&1; then
        if [ "$expect_fail" = "1" ]; then echo "[FAIL] Mutant $label unexpectedly PASSED"; cat "$log"; exit 1; fi
        echo "[PASS] $label ($(grep -E 'states generated' "$log" | tail -n 1))"
    else
        if [ "$expect_fail" = "1" ]; then
            echo "[MUTANT KILLED] $label -> $(grep -E 'Invariant .* is violated' "$log" | head -n 1)"
        else
            echo "[FAIL] $label failed"; cat "$log"; exit 1
        fi
    fi
}

echo "=== UnifiedFleetAndLoop TLA+ / TLC Verification (Base + +1 + 4 Planted Mutants) ==="
run_tlc "UnifiedFleetAndLoop (base MaxOps=5)" "$ROOT/specs/tla/UnifiedFleetAndLoop.tla" "$ROOT/specs/tla/UnifiedFleetAndLoop.cfg" 0

sed 's/MaxOps = 5/MaxOps = 6/' "$ROOT/specs/tla/UnifiedFleetAndLoop.cfg" > "$TMP/p1.cfg"
run_tlc "UnifiedFleetAndLoop (+1 MaxOps=6)" "$ROOT/specs/tla/UnifiedFleetAndLoop.tla" "$TMP/p1.cfg" 0

python3 - "$ROOT" "$TMP" <<'PYEOF'
import sys
from pathlib import Path
root, tmp = Path(sys.argv[1]), Path(sys.argv[2])
base = (root / "specs/tla/UnifiedFleetAndLoop.tla").read_text()

# Mutant 1: Frame writer picks frontSlot (violates NoWriterDataRace)
m1 = base.replace("MODULE UnifiedFleetAndLoop", "MODULE MutRace").replace(
    "writerSlot' = FreeSlot(frontSlot, readerSlot)",
    "writerSlot' = frontSlot"
)
(tmp / "MutRace.tla").write_text(m1)

# Mutant 2: LruPark ignores heldByHuman (violates NoParkDuringHumanOrBuild)
m2 = base.replace("MODULE UnifiedFleetAndLoop", "MODULE MutParkHuman").replace(
    "    /\\ ~heldByHuman\n    /\\ ~activeBuild",
    "    /\\ TRUE\n    /\\ ~activeBuild"
)
(tmp / "MutParkHuman.tla").write_text(m2)

# Mutant 3: LruPark ignores activeBuild (violates NoParkDuringHumanOrBuild)
m3 = base.replace("MODULE UnifiedFleetAndLoop", "MODULE MutParkBuild").replace(
    "    /\\ ~heldByHuman\n    /\\ ~activeBuild",
    "    /\\ ~heldByHuman\n    /\\ TRUE"
)
(tmp / "MutParkBuild.tla").write_text(m3)

# Mutant 4: ShutdownExit reaps unowned host simulator (violates NeverReapUnowned)
m4 = base.replace("MODULE UnifiedFleetAndLoop", "MODULE MutReapUnowned").replace(
    "           /\\ UNCHANGED <<vmState, vmSession, heldByHuman, activeBuild, writerSlot, reapedUnowned>>",
    "           /\\ reapedUnowned' = TRUE\n           /\\ UNCHANGED <<vmState, vmSession, heldByHuman, activeBuild, writerSlot>>"
)
(tmp / "MutReapUnowned.tla").write_text(m4)
PYEOF

run_tlc "Mutant 1 (NoWriterDataRace)" "$TMP/MutRace.tla" "$ROOT/specs/tla/UnifiedFleetAndLoop.cfg" 1
run_tlc "Mutant 2 (NoParkDuringHuman)" "$TMP/MutParkHuman.tla" "$ROOT/specs/tla/UnifiedFleetAndLoop.cfg" 1
run_tlc "Mutant 3 (NoParkDuringBuild)" "$TMP/MutParkBuild.tla" "$ROOT/specs/tla/UnifiedFleetAndLoop.cfg" 1
run_tlc "Mutant 4 (NeverReapUnowned)" "$TMP/MutReapUnowned.tla" "$ROOT/specs/tla/UnifiedFleetAndLoop.cfg" 1
echo "=== ALL UNIFIED FLEET & LOOP TLA+ SPECS PASSED ==="
