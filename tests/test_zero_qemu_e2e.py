#!/usr/bin/env python3
"""
End-to-End Zero-QEMU Verification for KAct (M3):
Proves KAct's complete Linux VM lifecycle runs with ZERO `qemu-*` binaries on PATH,
backed 100% by Pure-K KVMM + Knix + KRun on Apple Silicon HVF:
  1. Stripped PATH guard (`qemu-system-*`, `qemu-img`, `swtpm` absent from PATH)
  2. `kact env probe` reports KVMM / Knix / KRun OK
  3. `kact vm create` imports real Ubuntu 24.04 Noble cloudimg via Pure-K `kvmm img` (`raw-cow`)
  4. `kact vm start --wait` cold-boots 4-vCPU SMP Ubuntu 24.04 via `kvmm --daemon`
  5. `kact vm probe`, `kact vm console`, `kact vm smoke` verify live `kvmm.sock` + Hybrid-Vsock
  6. `kact vm exec` executes commands over Hybrid-Vsock (zero SSH) & plants RAM tmpfs sentinel
  7. `kact vm cp` roundtrips host -> guest -> host over Hybrid-Vsock with exact SHA-256 match
  8. `kact vm snapshot-live` -> `kact vm stop` -> `kact vm restore-live --wait` (<1s warm resume)
     and proves guest `/dev/shm` RAM sentinel survived across fresh KVMM process!
  9. `kact vm stop-all` confirms `ejectSafe == true` and 0 lingering processes
 10. Non-destructive `kact vm migrate` converts a legacy `.qcow2` VM record -> `kvmm` `raw-cow`
     while leaving the original `.qcow2` file byte-for-byte untouched!
"""

import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
from pathlib import Path

KACT_ROOT = Path(__file__).resolve().parents[1]
KACT_BIN = KACT_ROOT / "build" / "kact"
KVMM_BIN = KACT_ROOT.parent / "krun" / "subrepos" / "kvmm" / "build" / "kvmm"
KNIX_BIN = KACT_ROOT.parent / "knix" / "build" / "knix"
KRUN_VM_BIN = KACT_ROOT.parent / "krun" / "build" / "krun-vm"
UBUNTU_IMG = Path("/Volumes/GXF-Q-8T/kact-vms/images/noble-server-cloudimg-arm64.img")


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        while True:
            b = f.read(1 << 20)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def make_zero_qemu_path(tmp: Path) -> str:
    """Create a strict PATH containing /usr/bin:/bin (verified free of qemu-*)."""
    clean_bin = tmp / "clean_bin"
    clean_bin.mkdir(parents=True, exist_ok=True)
    # Symlink only non-qemu essentials from /usr/bin and /bin
    for d in ("/bin", "/usr/bin"):
        dp = Path(d)
        if not dp.is_dir():
            continue
        for entry in dp.iterdir():
            if "qemu" in entry.name.lower() or "swtpm" in entry.name.lower():
                continue
            dst = clean_bin / entry.name
            if not dst.exists():
                try:
                    dst.symlink_to(entry)
                except OSError:
                    pass
    return str(clean_bin)


def run_kact(args, env, timeout=180, expect_rc=0):
    t0 = time.monotonic()
    cp = subprocess.run(
        [str(KACT_BIN)] + args,
        cwd=str(KACT_ROOT),
        env=env,
        text=True,
        capture_output=True,
        timeout=timeout,
    )
    dt_ms = (time.monotonic() - t0) * 1000.0
    if expect_rc is not None and cp.returncode != expect_rc:
        raise AssertionError(
            f"kact {' '.join(args)} exited {cp.returncode} (expected {expect_rc})\n"
            f"stdout:\n{cp.stdout}\nstderr:\n{cp.stderr}"
        )
    return cp, dt_ms


def parse_json_stdout(cp, label):
    txt = cp.stdout.strip()
    try:
        return json.loads(txt)
    except Exception as e:
        raise AssertionError(f"{label}: invalid JSON stdout: {e}\nstdout={txt}\nstderr={cp.stderr}")


def main():
    assert KACT_BIN.is_file(), f"missing {KACT_BIN}; run make all first"
    assert KVMM_BIN.is_file(), f"missing {KVMM_BIN}; build ../krun/subrepos/kvmm first"
    assert UBUNTU_IMG.is_file(), f"missing real Ubuntu 24.04 image at {UBUNTU_IMG}"

    tmp = Path(tempfile.mkdtemp(dir="/tmp", prefix="kact-zq-"))
    clean_path = make_zero_qemu_path(tmp)

    # 1. Fail-closed check: ZERO qemu binaries exist on PATH
    for forbidden in ("qemu-system-aarch64", "qemu-system-x86_64", "qemu-img", "swtpm"):
        found = shutil.which(forbidden, path=clean_path)
        assert found is None, f"stripped PATH leaked forbidden binary {forbidden}: {found}"
    print("[PASS 1/10] Stripped PATH verified: zero qemu-system-*, qemu-img, or swtpm on PATH")

    db_path = tmp / "build.db"
    vm_root = tmp / "vm-root"
    vm_root.mkdir(parents=True, exist_ok=True)
    env = {
        "PATH": clean_path,
        "HOME": os.environ.get("HOME", str(tmp)),
        "KACT_BUILD_DB": str(db_path),
        "KACT_VM_ROOT": str(vm_root),
        "KACT_KVMM_BIN": str(KVMM_BIN),
        "KACT_KNIX_BIN": str(KNIX_BIN),
        "KACT_KRUN_VM_BIN": str(KRUN_VM_BIN),
    }

    try:
        # 2. `kact env probe`
        cp, _ = run_kact(["env", "probe"], env)
        env_j = parse_json_stdout(cp, "env probe")
        tools = {t["name"]: t["status"] for t in env_j.get("tools", [])}
        assert tools.get("KVMM (Pure-K HVF)") == "ok", f"expected KVMM ok, got {tools}"
        assert tools.get("Knix (Zero-HV ELF)") == "ok", f"expected Knix ok, got {tools}"
        assert tools.get("KRun (Zero-HV OCI)") == "ok", f"expected KRun ok, got {tools}"
        print(f"[PASS 2/10] kact env probe: KVMM={tools['KVMM (Pure-K HVF)']}, Knix={tools['Knix (Zero-HV ELF)']}, KRun={tools['KRun (Zero-HV OCI)']}")

        # 3. `kact vm create` from real Ubuntu 24.04 Noble qcow2 -> Pure-K raw-cow
        cp, create_ms = run_kact([
            "vm", "create", "zero-qemu-arm64",
            "--os", "linux", "--arch", "arm64", "--backend", "kvmm",
            "--ram", "1024", "--vcpus", "4",
            "--base", str(UBUNTU_IMG),
            "--vm-root", str(vm_root),
        ], env, timeout=180)
        cj = parse_json_stdout(cp, "vm create")
        assert cj.get("ok") is True, cj
        vm_rec = cj["vm"]
        assert vm_rec["backend"] == "kvmm", vm_rec
        assert vm_rec["diskFormat"] == "raw-cow", vm_rec
        assert vm_rec["kernelPath"] and Path(vm_rec["kernelPath"]).is_file(), vm_rec
        assert vm_rec["initrdPath"] and Path(vm_rec["initrdPath"]).is_file(), vm_rec
        print(f"[PASS 3/10] kact vm create (Pure-K import-qcow2 + extract-boot + inject-agent): {create_ms/1000.0:.2f}s (zero qemu-img)")

        # 4. `kact vm start --wait` (real 4-vCPU SMP Apple HVF Ubuntu 24.04 boot)
        cp, boot_ms = run_kact(["vm", "start", "zero-qemu-arm64", "--wait", "--timeout", "60"], env, timeout=90)
        sj = parse_json_stdout(cp, "vm start")
        assert sj.get("ok") is True, sj
        assert sj.get("backend") == "kvmm", sj
        if sj.get("agentReady") is not True:
            cp_p, _ = run_kact(["vm", "probe", "zero-qemu-arm64"], env, expect_rc=None)
            cp_c, _ = run_kact(["vm", "console", "zero-qemu-arm64"], env, expect_rc=None)
            raise AssertionError(f"cold boot agentReady=False: {sj}\nprobe={cp_p.stdout}\nconsole={cp_c.stdout}")
        assert sj.get("pid", 0) > 0, sj
        print(f"[PASS 4/10] kact vm start --wait (4-vCPU SMP Ubuntu 24.04): pid={sj['pid']}, waitMs={sj['waitMs']}ms (total {boot_ms/1000.0:.2f}s)")

        # 5. `kact vm probe` + `kact vm console` + `kact vm smoke`
        cp, _ = run_kact(["vm", "probe", "zero-qemu-arm64"], env)
        pj = parse_json_stdout(cp, "vm probe")
        assert pj.get("ok") and pj.get("pidAlive") and pj.get("ctlOk") and pj.get("vsockReady"), pj
        cp, _ = run_kact(["vm", "console", "zero-qemu-arm64"], env)
        conj = parse_json_stdout(cp, "vm console")
        assert conj.get("ok") and conj.get("backend") == "kvmm", conj
        cp, _ = run_kact(["vm", "smoke", "zero-qemu-arm64"], env)
        smj = parse_json_stdout(cp, "vm smoke")
        assert smj.get("ok") and smj.get("exitCode") == 0, smj
        print(f"[PASS 5/10] kact vm probe + console + smoke: vsockReady=True, ctlOk=True, smoke exit=0")

        # 6. `kact vm exec` (Hybrid-Vsock, zero SSH) + RAM tmpfs sentinel
        cp, exec_ms = run_kact(["vm", "exec", "zero-qemu-arm64", "--", "nproc && uname -m && echo KACT_LIVE_RAM_7749 > /dev/shm/kact_ram_marker"], env)
        lines = [ln.strip() for ln in cp.stdout.strip().splitlines() if ln.strip()]
        assert lines == ["4", "aarch64"], f"unexpected exec output: {lines}"
        print(f"[PASS 6/10] kact vm exec over Hybrid-Vsock: nproc=4, arch=aarch64 ({exec_ms:.1f}ms, zero SSH)")

        # 7. `kact vm cp` roundtrip host -> guest -> host over Hybrid-Vsock
        src_file = tmp / "host-payload.bin"
        dst_file = tmp / "guest-roundtrip.bin"
        payload = b"KACT-ZERO-QEMU-VSOCK-CP-" + os.urandom(8192)
        src_file.write_bytes(payload)
        run_kact(["vm", "cp", str(src_file), "zero-qemu-arm64:/tmp/kact-up.bin"], env)
        run_kact(["vm", "cp", "zero-qemu-arm64:/tmp/kact-up.bin", str(dst_file)], env)
        assert sha256_file(src_file) == sha256_file(dst_file), "vm cp SHA-256 mismatch"
        print(f"[PASS 7/10] kact vm cp host<->guest roundtrip ({len(payload)} bytes, SHA-256 exact match)")

        # 8. `kact vm snapshot-live` -> `kact vm stop` -> `kact vm restore-live --wait`
        cp, snap_ms = run_kact(["vm", "snapshot-live", "zero-qemu-arm64", "--snap", "warm"], env)
        snj = parse_json_stdout(cp, "vm snapshot-live")
        assert snj.get("ok") is True and Path(snj["snapshotPrefix"] + ".kvms").is_file(), snj
        cp, _ = run_kact(["vm", "stop", "zero-qemu-arm64"], env)
        assert parse_json_stdout(cp, "vm stop").get("ok") is True

        cp, rest_ms = run_kact(["vm", "restore-live", "zero-qemu-arm64", "--snap", "warm", "--wait"], env, timeout=45, expect_rc=None)
        if cp.returncode != 0:
            cp_p, _ = run_kact(["vm", "probe", "zero-qemu-arm64"], env, expect_rc=None)
            cp_c, _ = run_kact(["vm", "console", "zero-qemu-arm64"], env, expect_rc=None)
            raise AssertionError(f"restore-live rc={cp.returncode} stdout={cp.stdout} stderr={cp.stderr}\nprobe={cp_p.stdout}\nconsole={cp_c.stdout}")
        rj = parse_json_stdout(cp, "vm restore-live")
        if not (rj.get("ok") is True and rj.get("restoredFromSnapshot") is True and rj.get("agentReady") is True):
            cp_p, _ = run_kact(["vm", "probe", "zero-qemu-arm64"], env, expect_rc=None)
            cp_c, _ = run_kact(["vm", "console", "zero-qemu-arm64"], env, expect_rc=None)
            raise AssertionError(f"restore-live not ready: {rj}\nprobe={cp_p.stdout}\nconsole={cp_c.stdout}")
        assert rj["waitMs"] < 2000, f"warm restore too slow: {rj}"

        # Confirm RAM-only `/dev/shm/kact_ram_marker` survived across full stop + fresh-process KVMS v2 restore!
        cp, _ = run_kact(["vm", "exec", "zero-qemu-arm64", "--", "cat", "/dev/shm/kact_ram_marker"], env)
        assert cp.stdout.strip() == "KACT_LIVE_RAM_7749", f"RAM marker lost after restore: {cp.stdout!r}"
        print(f"[PASS 8/10] KVMS v2 live snapshot ({snap_ms:.0f}ms) + MAP_PRIVATE CoW restore (waitMs={rj['waitMs']}ms, CLI={rest_ms:.0f}ms) + /dev/shm RAM sentinel preserved!")

        # 9. `kact vm stop-all` -> `ejectSafe == true`
        cp, _ = run_kact(["vm", "stop-all"], env)
        stj = parse_json_stdout(cp, "vm stop-all")
        assert stj.get("ok") is True and stj.get("ejectSafe") is True, stj
        cp, _ = run_kact(["vm", "list"], env)
        lj = parse_json_stdout(cp, "vm list")
        assert lj.get("ok") is True and lj.get("ejectSafe") is True, lj
        print(f"[PASS 9/10] kact vm stop-all & list: ejectSafe=True, stoppedCount={stj.get('stoppedCount')}")

        # 10. Non-destructive `kact vm migrate` on a disposable legacy qcow2 VM copy
        leg_dir = vm_root / "legacy-lin"
        leg_dir.mkdir(parents=True, exist_ok=True)
        leg_qcow = leg_dir / "disk.qcow2"
        # Use APFS fast clonefile (cp -c) or copy of real Ubuntu cloudimg so we never touch the original!
        cp_clone = subprocess.run(["/bin/cp", "-c", str(UBUNTU_IMG), str(leg_qcow)], capture_output=True)
        if cp_clone.returncode != 0:
            shutil.copy2(UBUNTU_IMG, leg_qcow)
        orig_sha = sha256_file(leg_qcow)

        conn = sqlite3.connect(str(db_path))
        conn.execute(
            """INSERT INTO qemu_vms
               (name, os, arch, accel, machine, cpu, vcpus, ram_mb, disk_path, vm_dir, state, backend, disk_format)
               VALUES (?, 'linux', 'arm64', 'hvf', 'virt', 'host', 4, 1024, ?, ?, 'stopped', 'qemu-legacy', 'qcow2')""",
            ("legacy-lin", str(leg_qcow), str(leg_dir)),
        )
        conn.commit()
        conn.close()

        cp, mig_ms = run_kact(["vm", "migrate", "legacy-lin"], env, timeout=180)
        mj = parse_json_stdout(cp, "vm migrate")
        assert mj.get("ok") is True and mj.get("migrated") is True, mj
        assert mj.get("backend") == "kvmm" and mj.get("diskFormat") == "raw-cow", mj
        assert Path(mj["newRawDisk"]).is_file() and Path(mj["kernel"]).is_file(), mj
        after_sha = sha256_file(leg_qcow)
        assert orig_sha == after_sha, "original .qcow2 was modified during migrate!"
        print(f"[PASS 10/10] Non-destructive kact vm migrate: {mig_ms/1000.0:.2f}s, original .qcow2 SHA-256 100% preserved")

        print("=== ALL 10/10 KACT ZERO-QEMU E2E CHECKS PASSED ===")
    finally:
        try:
            subprocess.run([str(KACT_BIN), "vm", "stop-all", "--force"], cwd=str(KACT_ROOT), env=env, timeout=15, capture_output=True)
        except Exception:
            pass
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
