#!/usr/bin/env bash
set -euo pipefail

# Local Cross-Platform Build Benchmark & Telemetry Harness for kact
# Collects real host metrics, toolchain probe latency, dry-run 6-arch DAG scheduling latency,
# and optional qemu-img CoW overlay creation time (zero mutation of production VMs).

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KACT="${KACT_BIN:-$ROOT/build/kact}"
TMP_DIR="$(mktemp -d /tmp/kact-bench-XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT
export KACT_BUILD_DB="$TMP_DIR/bench.db"

if [[ ! -x "$KACT" ]]; then
  echo "ERROR: $KACT not found. Run 'make build/kact' first." >&2
  exit 1
fi

ms_now() {
  python3 -c 'import time; print(int(time.time()*1000))'
}

echo "=== kact Local Cross-Platform Build Benchmark ==="
echo "Host: $(uname -sm) | Cores: $(sysctl -n hw.ncpu) | RAM: $(( $(sysctl -n hw.memsize) / 1073741824 )) GiB"

t0=$(ms_now)
"$KACT" env probe > "$TMP_DIR/env.json"
t1=$(ms_now)
echo "[bench] env probe: $((t1 - t0)) ms"

t0=$(ms_now)
"$KACT" build --project kstudio --release-version 0.3.33-bench --dry-run --wait > "$TMP_DIR/build.json"
t1=$(ms_now)
echo "[bench] 6-arch (9-job cross-compile DAG) dry-run: $((t1 - t0)) ms"

if command -v qemu-img >/dev/null 2>&1; then
  t0=$(ms_now)
  qemu-img create -f qcow2 "$TMP_DIR/base.qcow2" 64M >/dev/null
  qemu-img create -f qcow2 -F qcow2 -b "$TMP_DIR/base.qcow2" "$TMP_DIR/overlay.qcow2" >/dev/null
  t1=$(ms_now)
  echo "[bench] qemu-img CoW overlay (64M virtual): $((t1 - t0)) ms"
fi

if [[ -n "${KACT_VM_ROOT:-}" && -d "${KACT_VM_ROOT}" ]]; then
  t0=$(ms_now)
  "$KACT" vm import-root "$KACT_VM_ROOT" > "$TMP_DIR/vms.json"
  t1=$(ms_now)
  echo "[bench] vm import-root ($KACT_VM_ROOT): $((t1 - t0)) ms -> $(cat "$TMP_DIR/vms.json")"
fi
echo "=== Benchmark Complete ==="
