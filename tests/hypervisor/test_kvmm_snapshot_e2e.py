#!/usr/bin/env python3
"""E2E 2/3: Verify Firecracker-style MAP_PRIVATE CoW Snapshot Save & <50ms Restore on REAL Android 36 GKI."""
import json
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KVMM = ROOT / "build" / "kvmm"
A36_DIR = Path("/Users/roylin/Library/Android/sdk/system-images/android-36/google_apis_playstore/arm64-v8a")
KERNEL = A36_DIR / "kernel-ranchu"
RAMDISK = A36_DIR / "ramdisk.img"


def main() -> None:
    assert KVMM.is_file() and KERNEL.is_file() and RAMDISK.is_file()
    with tempfile.TemporaryDirectory(prefix="kvmm-snap-e2e-") as td:
        tmp = Path(td)
        snap = tmp / "a36_init"
        ulog_restored = tmp / "restored.log"

        # 1. Cold boot Android 36 to /init and save full snapshot (GPR + PAC + SIMD + GICv3 + Virtio + RAM)
        p1 = subprocess.run([
            str(KVMM), "boot",
            "--kernel", str(KERNEL),
            "--ramdisk", str(RAMDISK),
            "--ram-mb", "256",
            "--cmdline", "console=ttyAMA0 earlycon=pl011,0x09000000",
            "--stop-marker", "Run /init as init process",
            "--snapshot-out", str(snap),
            "--max-ms", "8000",
            "--json",
        ], capture_output=True, text=True, check=True, timeout=20)
        r1 = json.loads(p1.stdout)
        assert r1["ok"] and r1["marker_hit"] and r1["snapshot_saved"], r1
        kvms_file = Path(str(snap) + ".kvms")
        mem_file = Path(str(snap) + ".mem")
        assert kvms_file.is_file() and kvms_file.stat().st_size > 1344
        assert mem_file.is_file() and mem_file.stat().st_size == 256 * 1024 * 1024
        print(f"[PASS] 1/3 Android 36 /init snapshot captured (state={kvms_file.stat().st_size}B, ram=256MiB)")

        # 2. Instant MAP_PRIVATE CoW restore in brand-new process (<50ms setup, zero Oops/FPAC!)
        p2 = subprocess.run([
            str(KVMM), "restore",
            "--from", str(snap),
            "--max-ms", "400",
            "--uart-log", str(ulog_restored),
            "--json",
        ], capture_output=True, text=True, check=True, timeout=20)
        r2 = json.loads(p2.stdout)
        uart = ulog_restored.read_text(errors="replace")
        assert r2["ok"] is True, (r2, uart)
        assert r2["setup_us"] < 50000, f"CoW snapshot restore too slow: {r2['setup_us']}us (>50ms)"
        assert "Oops" not in uart and "FPAC" not in uart and "Kernel panic" not in uart, uart
        print(f"[PASS] 2/3 Fresh-process CoW Android 36 restore in {r2['setup_us']/1000:.2f}ms (zero Oops/FPAC, exits={r2['exits_total']}, uart={r2['uart_bytes']}B)")

        # 3. Fail-closed tampered snapshot rejection
        bad = tmp / "tampered"
        Path(str(bad) + ".mem").write_bytes(b"\x00" * 4096)
        raw = bytearray(kvms_file.read_bytes())
        raw[0] ^= 0xFF  # corrupt KVMS magic
        Path(str(bad) + ".kvms").write_bytes(bytes(raw))
        p3 = subprocess.run([str(KVMM), "restore", "--from", str(bad), "--json"], capture_output=True, text=True, timeout=10)
        assert p3.returncode != 0, p3.stdout
        print("[PASS] 3/3 Tampered KVMS snapshot header rejected fail-closed")


if __name__ == "__main__":
    main()
