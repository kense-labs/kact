#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
SCRIPTS="${DMOKA_TLA_SCRIPTS:-/Users/roylin/.gemini/config/plugins/dmoka-skills/skills/model-check-design/scripts}"
export PATH="/opt/homebrew/opt/openjdk@21/bin:/opt/homebrew/opt/openjdk/bin:$PATH"
if [[ -x "/opt/homebrew/opt/openjdk@21/bin/java" ]]; then
    export JAVA="/opt/homebrew/opt/openjdk@21/bin/java"
fi
TLA_JAR="${TLA2TOOLS_JAR:-}"
if [ -z "$TLA_JAR" ]; then
    for cand in "$ROOT/build/tla2tools-1.7.4.jar" "$ROOT/../kmobile/build/tla2tools.jar" "$HOME/.cache/model-check-design/tla2tools-1.8.0.jar"; do
        if [ -f "$cand" ]; then TLA_JAR="$cand"; break; fi
    done
fi
export TLA2TOOLS_JAR="$TLA_JAR"
SPECS=(MobileDevSession SideloadPipeline SimulatorStudioFleet)
TMP_CFG="$(mktemp -d /tmp/kact-mobile-tla-XXXXXX)"
trap 'rm -rf "$TMP_CFG"' EXIT
echo "=== KAct Mobile Context Formal TLA+ / TLC Suite (3 Specs Base + +1) ==="
for s in "${SPECS[@]}"; do
    echo "[$s — base]"
    bash "$SCRIPTS/model-check-design.sh" "specs/tla/mobile/$s.tla" --config "specs/tla/mobile/$s.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
done
sed 's/MaxSteps = 4/MaxSteps = 5/' "$ROOT/specs/tla/mobile/MobileDevSession.cfg" > "$TMP_CFG/MobileDevSession_p1.cfg"
sed 's/MaxOps = 7/MaxOps = 8/' "$ROOT/specs/tla/mobile/SideloadPipeline.cfg" > "$TMP_CFG/SideloadPipeline_p1.cfg"
sed 's/MaxSessions = 2/MaxSessions = 3/' "$ROOT/specs/tla/mobile/SimulatorStudioFleet.cfg" > "$TMP_CFG/SimulatorStudioFleet_p1.cfg"
echo "[MobileDevSession — +1]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/mobile/MobileDevSession.tla" --config "$TMP_CFG/MobileDevSession_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[SideloadPipeline — +1]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/mobile/SideloadPipeline.tla" --config "$TMP_CFG/SideloadPipeline_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "[SimulatorStudioFleet — +1]"
bash "$SCRIPTS/model-check-design.sh" "specs/tla/mobile/SimulatorStudioFleet.tla" --config "$TMP_CFG/SimulatorStudioFleet_p1.cfg" | grep -E "checks:|deadlock|states:|actions|VERDICT:|reason:"
echo "=== ALL KACT MOBILE TLA+ SPECS PASSED ==="
