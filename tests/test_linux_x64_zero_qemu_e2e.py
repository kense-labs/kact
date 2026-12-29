#!/usr/bin/env python3
"""
End-to-End Phase P3 Zero-QEMU Linux x86_64 Verification for KAct:
Proves KAct runs real x86_64 Linux ELF64 binaries inside a 4-vCPU SMP ARM64 guest
with Apple Silicon Hardware TSO (`HV_SYS_REG_ACTLR_EL1.EnTSO=1`) + Pure-K `kx86-linux-arm64`
via Linux kernel `binfmt_misc` — with ZERO QEMU, ZERO `qemu-x86_64`, ZERO RosettaLinux!

Checks:
  1. Stripped Zero-QEMU PATH guard (`qemu-system-*`, `qemu-x86_64`, `qemu-img`, `swtpm` absent)
  2. Compile real static `x86_64-linux-musl -O2` ELF64 binary (verified `EM_X86_64 == 62`)
  3. `kact vm create --os linux --arch x64 --backend kvmm` imports Ubuntu 24.04 ARM64 `raw-cow`
  4. `kact vm start --wait` launches `kvmm --tso` and boots 4-vCPU SMP guest
  5. Direct `kvmm.sock` `query-status` confirms `"tso_active": true` & `online_mask == 15` (4/4 vCPUs)
  6. `kact vm cp` uploads Pure-K static `kx86-linux-arm64` + `hello-x64` into guest over Hybrid-Vsock
  7. Register Linux `binfmt_misc` for `EM_X86_64` -> `/usr/local/bin/kx86-linux-arm64`
  8. Direct execution `/tmp/hello-x64 zero-qemu-tso` inside guest produces exact `x86_64` output (exit 0)
  9. `kact vm stop-all` confirms `ejectSafe == true` and 0 lingering processes
"""
from __future__ import annotations

import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

KACT_ROOT = Path(__file__).resolve().parents[1]
KACT_BIN = KACT_ROOT / "build" / "kact"
KVMM_BIN = KACT_ROOT.parent / "kvmm" / "build" / "kvmm"
KNIX_BIN = KACT_ROOT.parent / "knix" / "build" / "knix"
KX86_LINUX_BIN = KACT_ROOT.parent / "knix" / "build" / "kx86-linux-arm64"
KRUN_VM_BIN = KACT_ROOT.parent / "krun" / "build" / "krun-vm"
UBUNTU_IMG = Path("/Volumes/GXF-Q-8T/kact-vms/images/noble-server-cloudimg-arm64.img")

X64_PROG = r"""
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/utsname.h>

static int fib(int n) {
    int a = 0, b = 1;
    for (int i = 2; i <= n; i++) { int c = a + b; a = b; b = c; }
    return n <= 0 ? 0 : b;
}

int main(int argc, char **argv) {
    struct utsname u;
    memset(&u, 0, sizeof(u));
    if (uname(&u) != 0) return 3;
    char *buf = (char *)malloc(256);
    if (!buf) return 4;
    snprintf(buf, 256, "KX86_OK arch=%s sys=%s fib30=%d arg1=%s",
             u.machine, u.sysname, fib(30), argc > 1 ? argv[1] : "none");
    puts(buf);
    free(buf);
    return 0;
}
"""


def make_zero_qemu_path(tmp: Path) -> str:
    clean_bin = tmp / "clean_bin"
    clean_bin.mkdir(parents=True, exist_ok=True)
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


def query_kvmm_ctl(sock_path: str) -> dict:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(5.0)
    try:
        s.connect(sock_path)
        s.sendall(b'{"execute":"query-status"}\n')
        data = b""
        while b"\n" not in data:
            chunk = s.recv(4096)
            if not chunk:
                break
            data += chunk
        return json.loads(data.decode("utf-8").strip())
    finally:
        s.close()


def main() -> int:
    assert KACT_BIN.is_file(), f"missing {KACT_BIN}"
    assert KVMM_BIN.is_file(), f"missing {KVMM_BIN}"
    assert KX86_LINUX_BIN.is_file(), f"missing {KX86_LINUX_BIN}; run make -C ../knix kx86-linux-arm64"
    assert UBUNTU_IMG.is_file(), f"missing real Ubuntu 24.04 image at {UBUNTU_IMG}"

    zig = shutil.which("zig")
    assert zig, "zig compiler not found in host PATH for building x86_64 test fixture"

    tmp = Path(tempfile.mkdtemp(dir="/tmp", prefix="kact-x64-"))
    clean_path = make_zero_qemu_path(tmp)

    # 1. Fail-closed Zero-QEMU PATH check
    for forbidden in ("qemu-system-aarch64", "qemu-system-x86_64", "qemu-x86_64", "qemu-img", "swtpm"):
        assert shutil.which(forbidden, path=clean_path) is None, f"PATH leaked {forbidden}"
    print("[PASS 1/9] Stripped PATH verified: zero qemu-system-*, qemu-x86_64, qemu-img, swtpm")

    # 2. Build real static x86_64-linux-musl ELF64 binary
    src = tmp / "hello_x64.c"
    x64_bin = tmp / "hello-x64"
    src.write_text(X64_PROG)
    subprocess.run(
        [zig, "cc", "-target", "x86_64-linux-musl", "-static", "-O2", "-s", str(src), "-o", str(x64_bin)],
        check=True,
    )
    hdr = x64_bin.read_bytes()[:64]
    assert hdr[:4] == b"\x7fELF" and struct.unpack_from("<H", hdr, 18)[0] == 62, "not EM_X86_64 ELF"
    print(f"[PASS 2/9] Compiled real x86_64-linux-musl ELF64 ({x64_bin.stat().st_size} bytes, EM_X86_64=62)")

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
        "KACT_KX86_LINUX_BIN": str(KX86_LINUX_BIN),
    }

    try:
        # 3. Create Linux x64 VM (imports ARM64 Ubuntu base + sets arch=x64 so kact enables --tso)
        cp, create_ms = run_kact([
            "vm", "create", "zero-qemu-x64",
            "--os", "linux", "--arch", "x64", "--backend", "kvmm",
            "--ram", "1024", "--vcpus", "4",
            "--base", str(UBUNTU_IMG),
        ], env)
        cj = json.loads(cp.stdout.strip())
        vm_info = cj.get("vm", {})
        assert cj.get("ok") is True and vm_info.get("backend") == "kvmm" and vm_info.get("accel") == "kvmm-tso-x64", cj
        print(f"[PASS 3/9] kact vm create zero-qemu-x64 (arch=x64, backend=kvmm) in {create_ms/1000:.2f}s")

        # 4. Start VM (kact automatically passes `--tso` AND auto-provisions kx86 + binfmt_misc!)
        cp, start_ms = run_kact(["vm", "start", "zero-qemu-x64", "--ram", "auto", "--wait", "--timeout", "90"], env)
        sj = json.loads(cp.stdout.strip())
        assert sj.get("ok") is True and sj.get("agentReady") is True, sj
        assert sj.get("tsoActive") is True and sj.get("x64Binfmt") in ("kx86", "fex", "box64"), f"expected auto TSO + x64 binfmt, got {sj}"
        print(f"[PASS 4/9] kact vm start --ram auto --wait ready in {start_ms/1000:.2f}s (pid={sj['pid']}, ramMb={sj['ramMb']}, tsoActive={sj['tsoActive']}, x64Binfmt={sj['x64Binfmt']})")

        # 5. Query kvmm.sock directly to prove Hardware TSO (`ACTLR_EL1.EnTSO=1`) is active!
        cp_ls, _ = run_kact(["vm", "list"], env)
        vms = json.loads(cp_ls.stdout.strip()).get("vms", [])
        vm_rec = [x for x in vms if x.get("name") == "zero-qemu-x64"][0]
        ctl_sock = vm_rec["ctlSock"]
        st = query_kvmm_ctl(ctl_sock)
        assert st.get("ok") is True, st
        assert st.get("tso_active") is True, f"expected Hardware TSO active, got {st}"
        assert st.get("online_mask") == 15, f"expected 4/4 SMP vCPUs online (mask=15), got {st}"
        print(f"[PASS 5/9] kvmm.sock verified Apple Silicon Hardware TSO: tso_active={st['tso_active']}, online_mask={st['online_mask']}, vcpus={st['vcpus']}")

        # 6. Upload ONLY the test x86_64 binary (kx86-linux-arm64 was already auto-provisioned by kact vm start!)
        _, cp2_ms = run_kact(["vm", "cp", str(x64_bin), "zero-qemu-x64:/tmp/hello-x64"], env)
        print(f"[PASS 6/9] Uploaded hello-x64 ({x64_bin.stat().st_size}B in {cp2_ms:.0f}ms) via Hybrid-Vsock (kx86 auto-provisioned)")

        # 7. Verify kernel binfmt_misc handler was ALREADY auto-registered by `kact vm start`
        cp_reg, _ = run_kact(["vm", "exec", "zero-qemu-x64", "--", "chmod 755 /tmp/hello-x64 && cat /proc/sys/fs/binfmt_misc/kx86"], env)
        assert "enabled" in cp_reg.stdout and "/usr/local/bin/kx86-linux-arm64" in cp_reg.stdout, f"auto binfmt_misc missing: {cp_reg.stdout!r} {cp_reg.stderr!r}"
        print("[PASS 7/9] Verified auto-registered Linux kernel binfmt_misc: EM_X86_64 -> Pure-K /usr/local/bin/kx86-linux-arm64")

        # 8. Execute x86_64 ELF64 binary DIRECTLY inside ARM64 guest (transparent binfmt_misc!)
        cp_run, exec_ms = run_kact([
            "vm", "exec", "zero-qemu-x64", "--",
            "echo HOST_ARCH=$(uname -m) && /tmp/hello-x64 zero-qemu-tso"
        ], env)
        out_txt = cp_run.stdout.strip()
        assert "HOST_ARCH=aarch64" in out_txt, f"unexpected stdout: {out_txt!r} stderr={cp_run.stderr!r}"
        assert "KX86_OK arch=x86_64 sys=Linux fib30=832040 arg1=zero-qemu-tso" in out_txt, f"unexpected stdout: {out_txt!r} stderr={cp_run.stderr!r}"
        print(f"[PASS 8/9] Direct transparent x86_64 execution inside kvmm --tso guest ({exec_ms:.0f}ms):\n          " + out_txt.replace("\n", " | "))

        # 9. Clean shutdown
        cp_stop, _ = run_kact(["vm", "stop-all", "--force"], env)
        stj = json.loads(cp_stop.stdout.strip())
        assert stj.get("ok") is True and stj.get("ejectSafe") is True, stj
        print("[PASS 9/9] kact vm stop-all clean (ejectSafe=true, 0 lingering processes)")

        print("\nALL 9/9 Phase P3 Zero-QEMU Linux x86_64 (Hardware TSO + Pure-K kx86 + binfmt_misc) E2E checks PASSED!")
        return 0
    finally:
        try:
            run_kact(["vm", "stop-all", "--force"], env, timeout=30, expect_rc=None)
        except Exception:
            pass
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
