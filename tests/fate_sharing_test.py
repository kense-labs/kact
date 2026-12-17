"""End-to-end fate-sharing ("同生同死") test for kact:
1. Graceful `kact down` kills direct child, same-PGID grandchild, and setsid-escaped grandchild.
2. `SIGINT` (Ctrl+C) kills entire tree + watchdog.
3. `SIGKILL` (`kill -9 kact`) triggers watchdog to kill entire tree (including setsid grandchild) and clean state.
4. Early-exiting direct child has its same-PGID grandchild reaped automatically by `poll_background`.
5. Stale `.kact/pids/<dead_pid>` sessions are automatically swept on `kact down` / `kact up`.
In every case an unrelated sibling process outside the kact session stays untouched.
"""
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
KACT = ROOT / "build/kact"
PY = sys.executable


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def alive(pid):
    if pid <= 1:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def wait_dead(pids, timeout=6.0, label=""):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        still = [p for p in pids if alive(p)]
        if not still:
            return
        time.sleep(0.05)
    still = [p for p in pids if alive(p)]
    raise AssertionError(f"{label}: leaked live processes: {still}")


def wait_file_json(path, timeout=10.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists():
            try:
                data = json.loads(path.read_text())
                if "child" in data and "grandchild" in data and "escaped" in data:
                    return data
            except Exception:
                pass
        time.sleep(0.05)
    raise AssertionError(f"timed out waiting for {path}")


def write_fixture(work, mode="tree"):
    if mode == "tree":
        worker = work / "worker.py"
        worker.write_text(f"""import json, os, subprocess, sys, time
from pathlib import Path
out = Path({str(work / 'pids.json')!r})
gc = subprocess.Popen([{PY!r}, "-c", "import time; time.sleep(120)"])
esc = subprocess.Popen([{PY!r}, "-c", "import time; time.sleep(120)"], start_new_session=True)
out.write_text(json.dumps(dict(child=os.getpid(), grandchild=gc.pid, escaped=esc.pid, kact_port=os.getenv("KACT_PORT", ""))))
time.sleep(120)
""")
        kcl = f"""workspace {{ name = "fate-test" }}
local_resource "svc" {{
    cmd = "true"
    serve_cmd = "exec {PY} {worker}"
    links = [{{ name = "Gateway", url = "http://127.0.0.1:18080/" }}]
}}
"""
    else:
        worker = work / "early_exit.py"
        worker.write_text(f"""import json, os, subprocess
from pathlib import Path
out = Path({str(work / 'early.json')!r})
gc = subprocess.Popen([{PY!r}, "-c", "import time; time.sleep(120)"])
out.write_text(json.dumps(dict(child=os.getpid(), grandchild=gc.pid, escaped=0)))
""")
        kcl = f"""workspace {{ name = "early-exit-test" }}
local_resource "svc" {{
    cmd = "true"
    serve_cmd = "{PY} {worker}"
}}
"""
    (work / "kact.kcl").write_text(kcl)


def run_tree_case(name, kill_mode, subcmd="up", extra_args=()):
    work = Path(tempfile.mkdtemp(prefix=f"kact-fate-{name}-", dir="/tmp"))
    unrelated = subprocess.Popen([PY, "-c", "import time; time.sleep(120)"], start_new_session=True)
    proc = None
    pids = {}
    try:
        write_fixture(work, "tree")
        port = free_port()
        opened_file = work / "opened_url.txt"
        fake_browser = work / "fake-browser.sh"
        fake_browser.write_text(f"#!/bin/sh\nprintf '%s' \"$1\" > {str(opened_file)!r}\n")
        fake_browser.chmod(0o755)
        env = dict(os.environ)
        env.pop("CI", None)
        env["BROWSER"] = str(fake_browser)
        proc = subprocess.Popen(
            [str(KACT), subcmd, "-f", str(work / "kact.kcl"), "--port", str(port), "--no-stream", *extra_args],
            cwd=str(work),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        pids = wait_file_json(work / "pids.json")
        assert pids.get("kact_port") == str(port), f"{name}: expected KACT_PORT={port}, got {pids.get('kact_port')!r}"
        expect_open = (subcmd == "dev" and "--no-open" not in extra_args)
        if expect_open:
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and not opened_file.exists():
                time.sleep(0.05)
            assert opened_file.exists(), f"{name}: kact dev did not auto-open browser"
            assert opened_file.read_text() == f"http://127.0.0.1:{port}/", opened_file.read_text()
            import urllib.request
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/v1alpha1/uiresources", timeout=3) as r:
                ui_res = json.loads(r.read())
            svc = next(x for x in ui_res["items"] if x["name"] == "svc")
            assert svc["spec"]["links"] == [{"name": "Gateway", "url": "http://127.0.0.1:18080/"}], svc["spec"]
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=3) as r:
                html = r.read().decode()
            assert "function declaredLinks(" in html and "topEps.map(endpointLink)" in html
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/api/control/logs?limit=20", timeout=3) as r:
                lg = json.loads(r.read())
            assert any("endpoints: Gateway: http://127.0.0.1:18080/" in x.get("line", "") for x in lg.get("logs", [])), lg
        else:
            assert not opened_file.exists(), f"{name}: unexpected browser open: {opened_file.read_text()}"
        tracked = [pids["child"], pids["grandchild"], pids["escaped"]]
        assert all(alive(p) for p in tracked), tracked
        assert alive(unrelated.pid)

        # Ensure PGID file was recorded under .kact/pids/<kact_pid>
        sdir = work / ".kact/pids" / str(proc.pid)
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline and not list(sdir.glob("*.pgid")):
            time.sleep(0.05)
        assert list(sdir.glob("*.pgid")), f"missing pgid files in {sdir}"

        if kill_mode == "down":
            rc = subprocess.run(
                [str(KACT), "down", "-f", str(work / "kact.kcl"), "--port", str(port)],
                cwd=str(work), capture_output=True, timeout=15,
            )
            assert rc.returncode == 0, rc.stderr.decode(errors="replace")
            proc.wait(timeout=10)
        elif kill_mode == "sigint":
            proc.send_signal(signal.SIGINT)
            proc.wait(timeout=10)
        elif kill_mode == "sigkill":
            proc.kill()
            proc.wait(timeout=5)
        else:
            raise ValueError(kill_mode)

        wait_dead(tracked, timeout=6.0, label=name)
        # Session dir must be cleaned up (either by kact clean exit or watchdog after SIGKILL)
        deadline = time.monotonic() + 4.0
        while time.monotonic() < deadline and sdir.exists():
            time.sleep(0.05)
        assert not sdir.exists(), f"{name}: session dir {sdir} not cleaned up"
        assert alive(unrelated.pid), f"{name}: unrelated process was killed!"
        print(f"PASS kact fate-sharing ({name}): child, same-PGID grandchild & setsid grandchild all reaped; unrelated untouched", flush=True)
    finally:
        if proc and proc.poll() is None:
            proc.kill()
            proc.wait()
        for k in ("child", "grandchild", "escaped"):
            p = pids.get(k, 0)
            if alive(p):
                try:
                    os.kill(p, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        if unrelated.poll() is None:
            unrelated.kill()
            unrelated.wait()
        shutil.rmtree(work, ignore_errors=True)


def run_early_exit_case():
    work = Path(tempfile.mkdtemp(prefix="kact-fate-early-", dir="/tmp"))
    proc = None
    pids = {}
    try:
        write_fixture(work, "early")
        port = free_port()
        proc = subprocess.Popen(
            [str(KACT), "up", "-f", str(work / "kact.kcl"), "--port", str(port), "--no-stream"],
            cwd=str(work), stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        pids = wait_file_json(work / "early.json")
        # Direct child exited right after spawning same-PGID grandchild; poll_background must reap grandchild!
        wait_dead([pids["child"], pids["grandchild"]], timeout=6.0, label="early-exit")
        proc.send_signal(signal.SIGINT)
        proc.wait(timeout=10)
        print("PASS kact early-exit child: orphaned same-PGID grandchild automatically reaped", flush=True)
    finally:
        if proc and proc.poll() is None:
            proc.kill()
            proc.wait()
        for k in ("child", "grandchild", "escaped"):
            p = pids.get(k, 0)
            if alive(p):
                try:
                    os.kill(p, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        shutil.rmtree(work, ignore_errors=True)


def run_stale_reap_case():
    work = Path(tempfile.mkdtemp(prefix="kact-fate-stale-", dir="/tmp"))
    orphan = subprocess.Popen([PY, "-c", "import time; time.sleep(120)"], start_new_session=True)
    try:
        (work / "kact.kcl").write_text('workspace { name = "stale-test" }\n')
        stale_dir = work / ".kact/pids/999999"
        stale_dir.mkdir(parents=True)
        (stale_dir / "session.id").write_text("999999-1000")
        (stale_dir / "1.pgid").write_text(f"{orphan.pid}\n")
        assert alive(orphan.pid)
        res = subprocess.run(
            [str(KACT), "down", "-f", str(work / "kact.kcl"), "--port", str(free_port())],
            cwd=str(work), capture_output=True, timeout=15,
        )
        assert res.returncode == 0, res.stderr.decode(errors="replace")
        rc_orphan = orphan.wait(timeout=4.0)
        assert rc_orphan < 0, rc_orphan
        assert not stale_dir.exists()
        print("PASS kact stale session recovery: leftover crashed PGID reaped on kact down", flush=True)
    finally:
        if orphan.poll() is None:
            orphan.kill()
            orphan.wait()
        shutil.rmtree(work, ignore_errors=True)


def run_dev_help_case():
    res = subprocess.run([str(KACT), "dev", "--help"], capture_output=True, text=True, timeout=10)
    assert res.returncode == 0, res.stderr
    assert "kact dev" in res.stdout or "dev" in res.stdout, res.stdout
    assert "Choose a default image" not in res.stdout and "Choose a default image" not in res.stderr
    print("PASS kact dev --help: routed to Dev Orchestrator (not Actions prompt)", flush=True)


def main():
    if not __debug__:
        raise RuntimeError("enable assertions")
    assert KACT.is_file(), f"build {KACT} first"
    run_dev_help_case()
    run_tree_case("kact-dev-down", "down", subcmd="dev")
    run_tree_case("kact-dev-no-open", "down", subcmd="dev", extra_args=("--no-open",))
    run_tree_case("kact-down", "down")
    run_tree_case("sigint", "sigint")
    run_tree_case("sigkill-watchdog", "sigkill")
    run_early_exit_case()
    run_stale_reap_case()


if __name__ == "__main__":
    main()
