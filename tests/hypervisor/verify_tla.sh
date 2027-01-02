#!/usr/bin/env bash
set -euo pipefail
export PATH="/opt/homebrew/opt/openjdk/bin:/opt/homebrew/opt/openjdk@21/bin:/opt/homebrew/opt/openjdk@17/bin:/opt/homebrew/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TLA_JAR="${TLA2TOOLS_JAR:-}"
if [ -z "$TLA_JAR" ]; then
    for cand in "$HOME/.cache/model-check-design/tla2tools-1.8.0.jar" "$ROOT/build/tla2tools-1.7.4.jar" "$ROOT/../kmobile/build/tla2tools.jar"; do
        if [ -f "$cand" ]; then TLA_JAR="$cand"; break; fi
    done
fi
if [ -z "$TLA_JAR" ] || [ ! -f "$TLA_JAR" ]; then
    echo "ERROR: tla2tools.jar not found (set TLA2TOOLS_JAR)" >&2
    exit 1
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

run_tlc() {
    local label="$1"
    local spec="$2"
    local cfg="$3"
    local expect_fail="${4:-0}"
    local log="$TMP/tlc.log"
    local base_tla
    base_tla="$(basename "$spec")"
    local base_cfg
    base_cfg="$(basename "$cfg")"
    cp "$spec" "$TMP/$base_tla" 2>/dev/null || true
    if (cd "$TMP" && java -XX:+UseParallelGC -cp "$TLA_JAR" tlc2.TLC -workers auto -metadir "$TMP/meta_$RANDOM" -config "$base_cfg" "$base_tla") > "$log" 2>&1; then
        if [ "$expect_fail" = "1" ]; then
            echo "[FAIL] Mutant $label unexpectedly PASSED!"
            cat "$log"
            exit 1
        fi
        local stats
        stats="$(grep -E 'states generated' "$log" | tail -n 1 || true)"
        echo "[PASS] $label ($stats)"
    else
        if [ "$expect_fail" = "1" ]; then
            local viol
            viol="$(grep -E 'Invariant .* is violated' "$log" | head -n 1 || true)"
            echo "[MUTANT KILLED] $label -> $viol"
        else
            echo "[FAIL] $label failed!"
            cat "$log"
            exit 1
        fi
    fi
}

echo "=== KVMM Formal TLA+ / TLC Suite (3 Specs / 20 Invariants + 8 Planted Mutants) ==="

# 1. KvmmLifecycle base + +1
cat > "$TMP/lifecycle.cfg" <<'EOF'
SPECIFICATION Spec
CONSTANTS MaxVcpus = 2
CONSTANTS MaxOps = 6
INVARIANTS ValidState GicBeforeVcpus RunRequiresRamAndGic PausedHasNoActiveVcpus StoppedHasNoActiveVcpus SnapshotBarrierAllPaused SnapshotRequiresPaused RestoreRequiresGicAndRam SmpOnlineBounded
EOF
run_tlc "KvmmLifecycle (base MaxVcpus=2, MaxOps=6)" "$ROOT/specs/tla/hypervisor/KvmmLifecycle.tla" "$TMP/lifecycle.cfg"

cat > "$TMP/lifecycle_plus1.cfg" <<'EOF'
SPECIFICATION Spec
CONSTANTS MaxVcpus = 3
CONSTANTS MaxOps = 7
INVARIANTS ValidState GicBeforeVcpus RunRequiresRamAndGic PausedHasNoActiveVcpus StoppedHasNoActiveVcpus SnapshotBarrierAllPaused SnapshotRequiresPaused RestoreRequiresGicAndRam SmpOnlineBounded
EOF
run_tlc "KvmmLifecycle (+1 MaxVcpus=3, MaxOps=7)" "$ROOT/specs/tla/hypervisor/KvmmLifecycle.tla" "$TMP/lifecycle_plus1.cfg"

# 2. VirtqueueProtocol base + +1
cat > "$TMP/vq.cfg" <<'EOF'
SPECIFICATION Spec
CONSTANTS QSize = 2
CONSTANTS MaxChain = 2
CONSTANTS MaxOps = 6
INVARIANTS InFlightBounded UsedMatchesConsumed ChainDepthBounded ResetClearsIrq NoProgressBeforeReady
EOF
run_tlc "VirtqueueProtocol (base QSize=2, MaxOps=6)" "$ROOT/specs/tla/hypervisor/VirtqueueProtocol.tla" "$TMP/vq.cfg"

cat > "$TMP/vq_plus1.cfg" <<'EOF'
SPECIFICATION Spec
CONSTANTS QSize = 3
CONSTANTS MaxChain = 3
CONSTANTS MaxOps = 7
INVARIANTS InFlightBounded UsedMatchesConsumed ChainDepthBounded ResetClearsIrq NoProgressBeforeReady
EOF
run_tlc "VirtqueueProtocol (+1 QSize=3, MaxOps=7)" "$ROOT/specs/tla/hypervisor/VirtqueueProtocol.tla" "$TMP/vq_plus1.cfg"

# 2b. KvmmWindowsDevices base + +1
cat > "$TMP/win_dev.cfg" <<'EOF'
SPECIFICATION Spec
CONSTANTS QSize = 3
CONSTANTS MaxOps = 5
INVARIANTS NvmeRingBounded NvmeIoRequiresReady NvmeCompletedMatchesConsumed VtpmValidState VtpmStartClearsAfterExec PflashMappingCoherent
EOF
run_tlc "KvmmWindowsDevices (base QSize=3, MaxOps=5)" "$ROOT/specs/tla/hypervisor/KvmmWindowsDevices.tla" "$TMP/win_dev.cfg"

cat > "$TMP/win_dev_plus1.cfg" <<'EOF'
SPECIFICATION Spec
CONSTANTS QSize = 4
CONSTANTS MaxOps = 6
INVARIANTS NvmeRingBounded NvmeIoRequiresReady NvmeCompletedMatchesConsumed VtpmValidState VtpmStartClearsAfterExec PflashMappingCoherent
EOF
run_tlc "KvmmWindowsDevices (+1 QSize=4, MaxOps=6)" "$ROOT/specs/tla/hypervisor/KvmmWindowsDevices.tla" "$TMP/win_dev_plus1.cfg"

# 3. Planted Mutants (Able-to-Fail Proofs)
python3 - "$ROOT" "$TMP" <<'PYEOF'
import sys
from pathlib import Path
root, tmp = Path(sys.argv[1]), Path(sys.argv[2])
lc = (root / "specs/tla/hypervisor/KvmmLifecycle.tla").read_text()
vq = (root / "specs/tla/hypervisor/VirtqueueProtocol.tla").read_text()

# Mutant 1: CreateVcpu allowed in INIT state before GIC created
m1 = lc.replace("MODULE KvmmLifecycle", "MODULE MutGic").replace(
    "CreateVcpu ==\n    /\\ ops < MaxOps\n    /\\ vmState = 1\n    /\\ gicCreated",
    "CreateVcpu ==\n    /\\ ops < MaxOps\n    /\\ vmState \\in {0, 1}\n    /\\ TRUE"
)
(tmp / "MutGic.tla").write_text(m1)

# Mutant 2: PauseAll forgets to clear activeVcpus
m2 = lc.replace("MODULE KvmmLifecycle", "MODULE MutPause").replace(
    "PauseAll ==\n    /\\ ops < MaxOps\n    /\\ vmState = 2\n    /\\ activeVcpus > 0\n    /\\ vmState' = 3\n    /\\ activeVcpus' = 0",
    "PauseAll ==\n    /\\ ops < MaxOps\n    /\\ vmState = 2\n    /\\ activeVcpus > 0\n    /\\ vmState' = 3\n    /\\ activeVcpus' = activeVcpus"
)
(tmp / "MutPause.tla").write_text(m2)

# Mutant 3: ResetDevice leaks irqAsserted
m3 = vq.replace("MODULE VirtqueueProtocol", "MODULE MutResetIrq").replace(
    "    /\\ usedIdx' = 0\n    /\\ irqAsserted' = FALSE",
    "    /\\ usedIdx' = 0\n    /\\ irqAsserted' = irqAsserted"
)
(tmp / "MutResetIrq.tla").write_text(m3)

# Mutant 4: HostCompleteRequest drifts usedIdx ahead of lastAvail
m4 = vq.replace("MODULE VirtqueueProtocol", "MODULE MutUsed").replace(
    "usedIdx' = usedIdx + 1",
    "usedIdx' = usedIdx + 2"
)
(tmp / "MutUsed.tla").write_text(m4)

# Mutant 5: StartRun resumes vCPUs while SnapshotBarrier is active
m5 = lc.replace("MODULE KvmmLifecycle", "MODULE MutSnapRace").replace(
    "StartRun ==\n    /\\ ops < MaxOps\n    /\\ vmState \\in {1, 3}\n    /\\ ~snapInProgress",
    "StartRun ==\n    /\\ ops < MaxOps\n    /\\ vmState \\in {1, 3}\n    /\\ TRUE"
)
(tmp / "MutSnapRace.tla").write_text(m5)

wd = (root / "specs/tla/hypervisor/KvmmWindowsDevices.tla").read_text()
# Mutant 6: NVMe CQ posts more completions than SQ commands processed
m6 = wd.replace("MODULE KvmmWindowsDevices", "MODULE MutNvmeCq").replace(
    "cqPosted' = cqPosted + 1",
    "cqPosted' = cqPosted + 2"
)
(tmp / "MutNvmeCq.tla").write_text(m6)

# Mutant 7: vTPM2 FinishExec forgets to clear vtpmStart
m7 = wd.replace("MODULE KvmmWindowsDevices", "MODULE MutVtpmStart").replace(
    "vtpmStart' = FALSE",
    "vtpmStart' = TRUE"
)
(tmp / "MutVtpmStart.tla").write_text(m7)

# Mutant 8: PflashEnterCfi forgets to unmap HVF RO pages
m8 = wd.replace("MODULE KvmmWindowsDevices", "MODULE MutPflashMap").replace(
    "pflashHvMapped' = FALSE",
    "pflashHvMapped' = TRUE"
)
(tmp / "MutPflashMap.tla").write_text(m8)
PYEOF

run_tlc "Mutant 1 (GicBeforeVcpus)" "$TMP/MutGic.tla" "$TMP/lifecycle.cfg" 1
run_tlc "Mutant 2 (PausedHasNoActiveVcpus)" "$TMP/MutPause.tla" "$TMP/lifecycle.cfg" 1
run_tlc "Mutant 3 (ResetClearsIrq)" "$TMP/MutResetIrq.tla" "$TMP/vq.cfg" 1
run_tlc "Mutant 4 (UsedMatchesConsumed)" "$TMP/MutUsed.tla" "$TMP/vq.cfg" 1
run_tlc "Mutant 5 (SnapshotBarrierAllPaused)" "$TMP/MutSnapRace.tla" "$TMP/lifecycle_plus1.cfg" 1
run_tlc "Mutant 6 (NvmeCompletedMatchesConsumed)" "$TMP/MutNvmeCq.tla" "$TMP/win_dev.cfg" 1
run_tlc "Mutant 7 (VtpmStartClearsAfterExec)" "$TMP/MutVtpmStart.tla" "$TMP/win_dev.cfg" 1
run_tlc "Mutant 8 (PflashMappingCoherent)" "$TMP/MutPflashMap.tla" "$TMP/win_dev.cfg" 1

echo "=== ALL KVMM TLA+ SPECS & PLANTED MUTANTS PASSED ==="
