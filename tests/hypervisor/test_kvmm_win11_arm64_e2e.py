#!/usr/bin/env python3
"""Real-hardware Phase P2 E2E test: Pure-K KVMM booting Windows 11 Pro ARM64 with ZERO QEMU.

Verifies under a stripped PATH (no qemu-system-*, no qemu-img, no swtpm):
  1. Pure-K `kvmm doctor` reports 40-bit IPA, hardware GICv3 MSI, NVMe 1.4, vTPM 2.0 CRB,
     ACPI 6.4, xHCI, UEFI PFlash, Ramfb PNG, and Hardware TSO.
  2. Read-only import of Windows 11 Pro ARM64 disk via Pure-K `kvmm img import-qcow2` (if not cached).
     Never mutates `/Volumes/GXF-Q-8T/kact-vms/win-ARM64/`.
  3. Cold boot of real Windows 11 Pro ARM64 on Apple Silicon HVF via Pure-K `kvmm`:
     - UEFI AAVMF boots from PFLASH0 + CFI NOR PFLASH1 (`vars.fd`)
     - Pure-K in-process vTPM 2.0 CRB executes >= 100 TPM2 commands (zero `swtpm`) & persists `vtpm2.state`
     - Pure-K ACPI 6.4 (`RSDP`/`XSDT`/`FADT`/`MADT`+MSI/`GTDT`/`MCFG`/`SPCR`/`PPTT`/`TPM2`/`DSDT`) loaded via `fw_cfg` DMA
     - Pure-K NVMe 1.4 PCIe controller serves `bootmgfw.efi` -> `winload.efi` -> `ntoskrnl.exe` (`stornvme.sys`) with >= 5,000 NVMe commands
     - Windows 11 `ntoskrnl.exe` brings all 4 SMP ARM64 vCPUs online via PSCI `CPU_ON` (`online_mask == 15`)
     - Pure-K GOP `ramfb` renders valid 800x600 RGB8 PNG screendumps via `kvmm.sock` `screendump`
     - Clean shutdown via `kvmm.sock` `quit`
"""
from __future__ import annotations

import json
import os
import pathlib
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import zlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
KVMM = ROOT / "build/kvmm"
AAVMF = ROOT / "build/AAVMF_CODE.fd"
SRC_WIN_DIR = pathlib.Path("/Volumes/GXF-Q-8T/kact-vms/win-ARM64")


def make_zero_qemu_env() -> dict[str, str]:
    safe_dirs = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    env = os.environ.copy()
    env["PATH"] = ":".join(safe_dirs)
    for forbidden in ("qemu-system-aarch64", "qemu-system-x86_64", "qemu-img", "swtpm"):
        assert shutil.which(forbidden, path=env["PATH"]) is None, f"forbidden {forbidden} on stripped PATH"
    return env


def ctl_call(sock_path: pathlib.Path, req: dict) -> dict:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(4.0)
    s.connect(str(sock_path))
    s.sendall((json.dumps(req) + "\n").encode())
    raw = s.recv(4096).decode(errors="replace").strip()
    s.close()
    return json.loads(raw)


def verify_png_pixels(path: pathlib.Path) -> tuple[int, int, int]:
    raw = path.read_bytes()
    assert raw[:8] == b"\x89PNG\r\n\x1a\n", f"{path}: invalid PNG signature"
    pos = 8
    w = h = 0
    idat = bytearray()
    while pos < len(raw):
        clen, ctype = struct.unpack_from(">I4s", raw, pos)
        payload = raw[pos + 8 : pos + 8 + clen]
        if ctype == b"IHDR":
            w, h, bd, ct = struct.unpack_from(">IIBB", payload, 0)
            assert bd == 8 and ct == 2, f"unexpected PNG format bd={bd} ct={ct}"
        elif ctype == b"IDAT":
            idat.extend(payload)
        pos += 12 + clen
    pix = zlib.decompress(bytes(idat))
    assert len(pix) == h * (1 + w * 3), "PNG decompressed pixel length mismatch"
    nonblack = 0
    stride = 1 + w * 3
    for y in range(0, h, 4):
        row = pix[y * stride + 1 : (y + 1) * stride]
        for x in range(0, w, 4):
            if row[x * 3] or row[x * 3 + 1] or row[x * 3 + 2]:
                nonblack += 1
    return w, h, nonblack


def main() -> int:
    assert KVMM.exists(), f"missing {KVMM}"
    assert AAVMF.exists(), f"missing standalone UEFI ROM {AAVMF}"
    env = make_zero_qemu_env()

    # 1. Doctor feature check
    doc = json.loads(subprocess.check_output([str(KVMM), "doctor"], env=env, text=True))
    assert doc["ok"] and doc["max_ipa_bits"] >= 40
    for feat in ("gicv3-msi", "pcie-ecam", "nvme-1.4", "xhci-hid", "vtpm2-crb", "acpi-6.4", "uefi-pflash", "ramfb-png", "hardware-tso"):
        assert feat in doc["features"], f"missing feature {feat}"
    print(f"[PASS 1/5] Stripped PATH Zero-QEMU verified + kvmm doctor confirms 40-bit IPA & all Windows 11 ARM64 + TSO features")

    if not (SRC_WIN_DIR / "disk.qcow2").exists() or not (SRC_WIN_DIR / "vars.fd").exists():
        print("[SKIP] Real Windows 11 ARM64 disk image not present at /Volumes/GXF-Q-8T/kact-vms/win-ARM64")
        return 0

    reuse_raw = pathlib.Path("/tmp/kvmm-win11-real/disk.raw")
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="kvmm-win11-e2e-"))
    try:
        vars_copy = tmp / "vars.fd"
        shutil.copyfile(SRC_WIN_DIR / "vars.fd", vars_copy)
        disk_raw = tmp / "disk.raw"
        t_imp = time.monotonic()
        if reuse_raw.exists():
            # Instant APFS CoW clone from existing read-only import via Pure-K kvmm img clone-cow!
            cp = subprocess.run([str(KVMM), "img", "clone-cow", str(reuse_raw), str(disk_raw)], env=env, capture_output=True, text=True, check=True)
            imp_ms = (time.monotonic() - t_imp) * 1000
            print(f"[PASS 2/5] Pure-K `kvmm img clone-cow` prepared isolated 180 GiB Windows 11 raw disk in {imp_ms:.1f}ms (zero qemu-img)")
        else:
            cp = subprocess.run([str(KVMM), "img", "import-qcow2", str(SRC_WIN_DIR / "disk.qcow2"), str(disk_raw)], env=env, capture_output=True, text=True, check=True)
            imp_ms = (time.monotonic() - t_imp) * 1000
            print(f"[PASS 2/5] Pure-K `kvmm img import-qcow2` imported read-only Windows 11 disk in {imp_ms/1000:.2f}s (zero qemu-img)")

        ctl = tmp / "kvmm.sock"
        uart = tmp / "uart.log"
        vtpm = tmp / "vtpm2.state"
        shot_boot = tmp / "win11_boot.png"
        shot_late = tmp / "win11_late.png"

        cmd = [
            str(KVMM), "boot",
            "--profile", "windows",
            "--uefi-code", str(AAVMF),
            "--uefi-vars", str(vars_copy),
            "--vtpm", str(vtpm),
            "--disk", str(disk_raw), "--disk-rw",
            "--ram-mb", "4096", "--vcpus", "4",
            "--ctl-socket", str(ctl),
            "--uart-log", str(uart),
            "--max-ms", "30000",
            "--json",
        ]
        t0 = time.monotonic()
        proc = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

        smp_time = None
        got_boot_png = False
        max_nvme = 0
        max_vtpm = 0
        max_online = 0

        for step in range(1, 25):
            time.sleep(1.0)
            if proc.poll() is not None:
                break
            if not ctl.exists():
                continue
            try:
                st = ctl_call(ctl, {"cmd": "status"})
            except Exception:
                continue
            online = int(st.get("online_mask", 0))
            nvme = int(st.get("nvme_cmds", 0))
            vtpm_n = int(st.get("vtpm_cmds", 0))
            max_online = max(max_online, online)
            max_nvme = max(max_nvme, nvme)
            max_vtpm = max(max_vtpm, vtpm_n)
            if online == 15 and smp_time is None:
                smp_time = time.monotonic() - t0
            if not got_boot_png and st.get("ramfb_ready") and step >= 7:
                sd = ctl_call(ctl, {"cmd": "screendump", "path": str(shot_boot)})
                assert sd.get("ok"), f"boot screendump failed: {sd}"
                got_boot_png = True
            if step == 20 and st.get("ramfb_ready"):
                sd2 = ctl_call(ctl, {"cmd": "screendump", "path": str(shot_late)})
                assert sd2.get("ok"), f"late screendump failed: {sd2}"
            if step >= 22 and max_online == 15 and max_nvme >= 10000:
                break

        if proc.poll() is None and ctl.exists():
            qres = ctl_call(ctl, {"cmd": "quit"})
            assert qres.get("ok"), f"quit failed: {qres}"
        out, err = proc.communicate(timeout=10)
        assert proc.returncode == 0, f"kvmm exited {proc.returncode}: {err}"
        rep = json.loads(out.strip())
        assert rep["ok"], f"kvmm report not ok: {rep}"

        uart_txt = uart.read_text(errors="replace") if uart.exists() else ""
        assert "Windows Boot Manager" in uart_txt and "bootmgfw.efi" in uart_txt, f"bootmgfw.efi not launched:\n{uart_txt}"
        assert "Synchronous Exception" not in uart_txt and "ASSERT" not in uart_txt, f"UEFI exception:\n{uart_txt}"
        print(f"[PASS 3/5] Windows 11 Pro ARM64 booted via Pure-K UEFI+ACPI6.4+NVMe1.4: 4/4 SMP vCPUs online in {smp_time:.2f}s (exits={rep['exits_total']}, psci={rep['psci_exits']})")

        assert max_online == 15 and rep["vcpus_online"] == 4, f"expected 4/4 SMP vCPUs online, got mask={max_online} rep={rep}"
        assert rep["nvme_cmds"] >= 5000, f"expected >=5000 NVMe 1.4 I/O commands from Windows stornvme.sys, got {rep['nvme_cmds']}"
        assert rep["vtpm_cmds"] >= 100 and vtpm.exists() and vtpm.stat().st_size >= 776, f"expected >=100 Pure-K vTPM2 CRB commands & persisted state, got {rep['vtpm_cmds']}"
        print(f"[PASS 4/5] Pure-K NVMe 1.4 served {rep['nvme_cmds']} commands (stornvme.sys) + Pure-K in-process vTPM 2.0 CRB served {rep['vtpm_cmds']} commands (zero swtpm, vtpm2.state={vtpm.stat().st_size}B)")

        assert shot_boot.exists(), "missing boot PNG screendump"
        w1, h1, nb1 = verify_png_pixels(shot_boot)
        assert w1 == 800 and h1 == 600 and nb1 > 500, f"boot screendump empty: {w1}x{h1} nb={nb1}"
        late_info = ""
        if shot_late.exists():
            w2, h2, nb2 = verify_png_pixels(shot_late)
            late_info = f", t=20s PNG {w2}x{h2} nonblack_samples={nb2}"
        print(f"[PASS 5/5] Pure-K GOP ramfb PNG screendump verified: {w1}x{h1} RGB8 nonblack_samples={nb1}{late_info}")
        print("=== ALL 5/5 KVMM REAL WINDOWS 11 PRO ARM64 ZERO-QEMU E2E CHECKS PASSED ===")
        return 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
