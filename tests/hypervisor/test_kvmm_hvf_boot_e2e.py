#!/usr/bin/env python3
"""E2E 1/3: Verify KVMM doctor + Zero-QEMU cold boot of REAL Android 36 ARM64 GKI kernel to /init."""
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
    assert KVMM.is_file(), f"missing {KVMM}"

    # 1. Hardware virtualization doctor probe
    p = subprocess.run([str(KVMM), "doctor", "--json"], capture_output=True, text=True, check=True, timeout=10)
    doc = json.loads(p.stdout)
    assert doc["ok"] is True, doc
    assert doc["max_vcpus"] >= 1 and doc["max_ipa_bits"] >= 36, doc
    assert doc["gic_dist_size"] > 0 and doc["gic_redist_size"] > 0 and doc["spi_count"] >= 64, doc
    print(f"[PASS] 1/2 kvmm doctor: backend={doc['backend']} max_vcpus={doc['max_vcpus']} max_ipa={doc['max_ipa_bits']} spi_count={doc['spi_count']}")

    # 2. Boot REAL Android 36 ARM64 GKI kernel-ranchu + ramdisk.img with ZERO QEMU
    assert KERNEL.is_file() and RAMDISK.is_file(), f"missing Android 36 system image at {A36_DIR}"
    with tempfile.TemporaryDirectory(prefix="kvmm-boot-e2e-") as td:
        ulog = Path(td) / "uart.log"
        cmd = [
            str(KVMM), "boot",
            "--kernel", str(KERNEL),
            "--ramdisk", str(RAMDISK),
            "--ram-mb", "256",
            "--cmdline", "console=ttyAMA0 earlycon=pl011,0x09000000",
            "--stop-marker", "Run /init as init process",
            "--max-ms", "8000",
            "--uart-log", str(ulog),
            "--json",
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, check=True, timeout=20)
        rep = json.loads(res.stdout)
        uart = ulog.read_text(errors="replace")
        assert rep["ok"] is True and rep["marker_hit"] is True, (rep, uart[-400:])
        assert "Booting Linux" in uart, uart[:400]
        assert "uart-pl011 9000000.pl011" in uart, uart[-600:]
        assert "Run /init as init process" in uart, uart[-600:]
        assert "Internal error: Oops" not in uart and "Kernel panic" not in uart, uart[-600:]
        print(
            f"[PASS] 2/2 REAL Android 36 ARM64 GKI booted to /init ZERO-QEMU "
            f"(setup={rep['setup_us']/1000:.1f}ms, boot_to_init={rep['run_us']/1000:.1f}ms, "
            f"exits={rep['exits_total']}, psci={rep['psci_exits']}, uart={rep['uart_bytes']}B)"
        )


if __name__ == "__main__":
    main()
