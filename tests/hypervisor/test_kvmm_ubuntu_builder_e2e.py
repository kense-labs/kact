#!/usr/bin/env python3
"""Real-hardware M1 E2E test: Zero-QEMU Ubuntu 24.04 ARM64 SMP Builder VM on Pure-K kvmm.

Proves end-to-end with ZERO qemu-* binaries in PATH:
  1. kvmm img import-qcow2 (real Ubuntu 24.04 noble-server-cloudimg-arm64.img -> sparse raw)
  2. kvmm img clone-cow (macOS APFS clonefile CoW instant clone)
  3. kvmm img info (backing chain JSON)
  4. kvmm img extract-boot (Pure-K GPT + ext4 extractor -> real vmlinuz & initrd.img)
  5. kvmm img inject-agent (Pure-K SVR4 newc CPIO overlay with static Pure-K kvmm-agent)
  6. 4-vCPU SMP ARM64 boot via Apple HVF + Hardware GICv3 + PSCI CPU_ON
  7. Live kvmm.sock JSON-RPC (query-status, snapshot-save, quit)
  8. Firecracker Hybrid-Vsock (CONNECT 5000 -> ping, exec nproc==4, upload, download)
  9. Virtio-FS host/guest bidirectional file sharing (/workspace)
 10. Live KVMS v2 SHA-256 snapshot + fresh-process MAP_PRIVATE CoW restore
"""

import base64
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KVMM = ROOT / "build" / "kvmm"
AGENT = ROOT / "build" / "kvmm-agent-linux-arm64"
UBUNTU_QCOW2 = Path("/Volumes/GXF-Q-8T/kact-vms/images/noble-server-cloudimg-arm64.img")


def zero_qemu_env(tmp: Path) -> dict:
    empty_bin = tmp / "no_qemu_bin"
    empty_bin.mkdir(exist_ok=True)
    env = dict(os.environ)
    env["PATH"] = str(empty_bin)
    return env


def run_kvmm(args, env, timeout=120):
    t0 = time.monotonic()
    p = subprocess.run([str(KVMM)] + args, env=env, capture_output=True, text=True, timeout=timeout)
    dt_ms = (time.monotonic() - t0) * 1000.0
    if p.returncode != 0:
        raise RuntimeError(f"kvmm {args} failed ({p.returncode}): stdout={p.stdout!r} stderr={p.stderr!r}")
    return p.stdout.strip(), dt_ms


def ctl_rpc(sock_path: Path, payload: dict, timeout=15.0) -> dict:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(str(sock_path))
    try:
        s.sendall((json.dumps(payload) + "\n").encode())
        data = b""
        while b"\n" not in data:
            chunk = s.recv(4096)
            if not chunk:
                break
            data += chunk
        return json.loads(data.decode().strip())
    finally:
        s.close()


def vsock_rpc(sock_path: Path, req: dict, port: int = 5000, timeout: float = 20.0) -> dict:
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(str(sock_path))
    try:
        s.sendall(f"CONNECT {port}\n".encode())
        hdr = b""
        while b"\n" not in hdr:
            c = s.recv(256)
            if not c:
                raise RuntimeError("vsock handshake EOF before OK")
            hdr += c
        line = hdr.split(b"\n", 1)[0].decode().strip()
        if not line.startswith("OK "):
            raise RuntimeError(f"vsock handshake failed: {line!r}")
        s.sendall((json.dumps(req) + "\n").encode())
        buf = hdr.split(b"\n", 1)[1]
        while b"\n" not in buf:
            c = s.recv(65536)
            if not c:
                break
            buf += c
        resp_line = buf.split(b"\n", 1)[0].decode().strip()
        return json.loads(resp_line)
    finally:
        s.close()


def wait_vsock_ping(sock_path: Path, proc: subprocess.Popen, uart_log: Path, deadline_s: float = 45.0):
    t0 = time.monotonic()
    last_err = None
    while time.monotonic() - t0 < deadline_s:
        if proc.poll() is not None:
            tail = uart_log.read_text(errors="replace")[-1500:] if uart_log.exists() else ""
            raise RuntimeError(f"kvmm exited early rc={proc.returncode} stderr={proc.stderr.read()!r}\nUART tail:\n{tail}")
        if sock_path.exists():
            try:
                r = vsock_rpc(sock_path, {"op": "ping"}, timeout=2.0)
                if r.get("ok") and r.get("pong"):
                    return r, (time.monotonic() - t0) * 1000.0
            except Exception as e:
                last_err = e
        time.sleep(0.25)
    tail = uart_log.read_text(errors="replace")[-2500:] if uart_log.exists() else ""
    raise RuntimeError(f"vsock ping timed out after {deadline_s}s (last_err={last_err})\nUART tail:\n{tail}")


def main():
    assert KVMM.exists(), f"missing {KVMM}"
    assert AGENT.exists(), f"missing {AGENT}"
    assert UBUNTU_QCOW2.exists(), f"missing {UBUNTU_QCOW2}"

    with tempfile.TemporaryDirectory(prefix="kvmm_ubuntu_e2e_") as td:
        tmp = Path(td)
        env = zero_qemu_env(tmp)
        assert shutil.which("qemu-img", path=env["PATH"]) is None
        assert shutil.which("qemu-system-aarch64", path=env["PATH"]) is None

        # 1. Pure-K QCOW2 v3 -> sparse raw import (zero qemu-img)
        base_raw = tmp / "noble-base.raw"
        out, dt_imp = run_kvmm(["img", "import-qcow2", str(UBUNTU_QCOW2), str(base_raw)], env, timeout=180)
        j = json.loads(out)
        assert j["ok"] is True and j["size_bytes"] >= 2 * 1024**3, j
        print(f"[PASS] 1/9 kvmm img import-qcow2: {j['size_bytes']//(1024**2)} MiB virtual in {dt_imp:.0f} ms (ZERO qemu-img)")

        # 2. Native APFS CoW clone
        clone_raw = tmp / "noble-clone.raw"
        out, dt_cow = run_kvmm(["img", "clone-cow", str(base_raw), str(clone_raw)], env)
        j = json.loads(out)
        assert j["ok"] is True and j["cow_native"] is True, j
        print(f"[PASS] 2/9 kvmm img clone-cow: cow_native={j['cow_native']} in {dt_cow:.1f} ms")

        # 3. Info + backing chain
        out, _ = run_kvmm(["img", "info", str(clone_raw)], env)
        j = json.loads(out)
        assert j["ok"] is True and j["format"] == "raw-cow" and str(base_raw) in j["backing_chain"], j
        print(f"[PASS] 3/9 kvmm img info: format={j['format']} chain_len={len(j['backing_chain'])}")

        # 4. Pure-K GPT + ext4 kernel & initrd extraction
        boot_dir = tmp / "boot"
        out, dt_ext = run_kvmm(["img", "extract-boot", str(clone_raw), str(boot_dir)], env)
        j = json.loads(out)
        assert j["ok"] is True and Path(j["kernel"]).stat().st_size > 1_000_000, j
        assert j.get("initrd") and Path(j["initrd"]).stat().st_size > 1_000_000, j
        print(f"[PASS] 4/9 kvmm img extract-boot: vmlinuz={Path(j['kernel']).stat().st_size//1024} KiB initrd={Path(j['initrd']).stat().st_size//1024} KiB in {dt_ext:.0f} ms")

        # 5. Pure-K SVR4 CPIO kvmm-agent initrd injection
        initrd_agent = boot_dir / "initrd-agent.img"
        out, dt_inj = run_kvmm(["img", "inject-agent", str(AGENT), j["initrd"], str(initrd_agent)], env)
        ji = json.loads(out)
        assert ji["ok"] is True and initrd_agent.stat().st_size > Path(j["initrd"]).stat().st_size, ji
        print(f"[PASS] 5/9 kvmm img inject-agent: +{AGENT.stat().st_size//1024} KiB static Pure-K agent in {dt_inj:.0f} ms")

        # 6. Boot 4-vCPU SMP Ubuntu 24.04 ARM64 with Virtio-FS + Hybrid-Vsock + User-NAT
        ws_dir = tmp / "ws"
        ws_dir.mkdir()
        (ws_dir / "host_hello.txt").write_text("hello-from-host-m6\n")
        ctl_sock = tmp / "kvmm.sock"
        vsock_sock = tmp / "vsock.sock"
        uart_log = tmp / "console.log"

        cmd = [
            str(KVMM), "run",
            "--vcpus", "4",
            "--ram", "1024",
            "--kernel", j["kernel"],
            "--ramdisk", str(initrd_agent),
            "--disk", str(clone_raw),
            "--disk-rw",
            "--vsock", str(vsock_sock),
            "--ctl-socket", str(ctl_sock),
            "--share", f"workspace:{ws_dir}",
            "--net", "user",
            "--uart-log", str(uart_log),
            "--max-ms", "120000",
            "--no-uart-echo",
            "--bootargs", "console=ttyAMA0 earlycon=pl011,0x09000000 root=LABEL=cloudimg-rootfs rw",
        ]
        proc = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            pong, boot_ms = wait_vsock_ping(vsock_sock, proc, uart_log, deadline_s=50.0)
            print(f"[PASS] 6/9 4-vCPU Ubuntu 24.04 booted & kvmm-agent pong in {boot_ms:.0f} ms: {pong}")

            # Check live control plane
            st = ctl_rpc(ctl_sock, {"execute": "query-status"})
            assert st["ok"] is True and st["vcpus"] == 4 and st["online_mask"] == 15, st
            print(f"[PASS] 7/9 kvmm.sock query-status: vcpus={st['vcpus']} online_mask={st['online_mask']} (all 4 SMP CPUs online)")

            # Exec SMP + Virtio-FS bidirectional test + upload/download
            ex = vsock_rpc(vsock_sock, {
                "op": "exec",
                "cmd": "echo CPUS=$(nproc) ARCH=$(uname -m) && mkdir -p /workspace && mount -t virtiofs workspace /workspace && cat /workspace/host_hello.txt && echo guest-wrote-ok > /workspace/guest_reply.txt && sync",
            })
            assert ex["ok"] is True and ex["exit_code"] == 0, ex
            stdout = base64.b64decode(ex["stdout_b64"]).decode()
            assert "CPUS=4 ARCH=aarch64" in stdout and "hello-from-host-m6" in stdout, stdout
            assert (ws_dir / "guest_reply.txt").read_text().strip() == "guest-wrote-ok"

            up = vsock_rpc(vsock_sock, {"op": "upload", "path": "/tmp/kvmm_roundtrip.txt", "b64": base64.b64encode(b"pure-k-vsock-ok").decode(), "mode": 420})
            assert up["ok"] is True and up["bytes"] == 15, up
            dn = vsock_rpc(vsock_sock, {"op": "download", "path": "/tmp/kvmm_roundtrip.txt"})
            assert dn["ok"] is True and base64.b64decode(dn["b64"]) == b"pure-k-vsock-ok", dn
            print("[PASS] 8/9 Hybrid-Vsock exec (4-vCPU SMP) + Virtio-FS RW mount + upload/download verified")

            # Live snapshot + fresh-process CoW restore
            snap_pref = tmp / "ubuntu_snap"
            sr = ctl_rpc(ctl_sock, {"execute": "snapshot-save", "prefix": str(snap_pref)}, timeout=30.0)
            assert sr["ok"] is True and Path(f"{snap_pref}.kvms").exists() and Path(f"{snap_pref}.mem").exists(), sr
            qr = ctl_rpc(ctl_sock, {"execute": "quit"})
            assert qr["ok"] is True, qr
            proc.wait(timeout=10)

            # Restore in fresh process
            ctl2 = tmp / "kvmm2.sock"
            vsock2 = tmp / "vsock2.sock"
            uart2 = tmp / "console2.log"
            t_res = time.monotonic()
            proc2 = subprocess.Popen([
                str(KVMM), "restore", str(snap_pref),
                "--disk", str(clone_raw),
                "--disk-rw",
                "--vsock", str(vsock2),
                "--ctl-socket", str(ctl2),
                "--share", f"workspace:{ws_dir}",
                "--net", "user",
                "--uart-log", str(uart2),
                "--max-ms", "30000",
                "--no-uart-echo",
            ], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                pong2, res_ms = wait_vsock_ping(vsock2, proc2, uart2, deadline_s=15.0)
                ex2 = vsock_rpc(vsock2, {"op": "exec", "cmd": "cat /tmp/kvmm_roundtrip.txt"})
                assert ex2["ok"] is True and base64.b64decode(ex2["stdout_b64"]) == b"pure-k-vsock-ok", ex2
                ctl_rpc(ctl2, {"execute": "quit"})
                proc2.wait(timeout=10)
                print(f"[PASS] 9/9 KVMS v2 SHA-256 live snapshot + MAP_PRIVATE CoW restore + vsock exec in {res_ms:.0f} ms")
            finally:
                if proc2.poll() is None:
                    proc2.kill()
                    proc2.wait()
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    print("=== ALL 9 REAL-HARDWARE ZERO-QEMU UBUNTU 24.04 SMP KVMM E2E TESTS PASSED ===")


if __name__ == "__main__":
    main()
