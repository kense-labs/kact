"""Black-box checks that require only a local kact build, Git and a POSIX shell."""
import json
import os
from pathlib import Path
import signal
import sqlite3
from concurrent.futures import ThreadPoolExecutor
import socketserver
import subprocess
import tempfile
import threading
import time
import unittest

BIN = Path(__file__).resolve().parents[1] / "build" / "kact"


class CliTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.wd = self.root / "repo"
        self.wd.mkdir()
        self.env = dict(os.environ, KACT_BUILD_DB=str(self.root / "build.db"), HOME=str(self.root / "home"), XDG_CONFIG_HOME="", GITHUB_REPOSITORY="", BROWSER="none")
        self.workflow = self.wd / "workflow.yml"
        self.write_job("echo ready")
        self.args = [str(BIN), "push", "-C", str(self.wd), "-W", self.workflow.name,
                     "-P", "self-hosted=-self-hosted", "--no-cache-server", "-s", "GITHUB_TOKEN="]

    def test_parallel_build_wait_tracks_submission(self):
        def submit(index):
            project = f"queued-{index}"
            command = [str(BIN), "build", "-C", str(self.wd), "--project", project,
                       "--release-version", "0.1.0", "--targets", "darwin-arm64", "--dry-run", "--wait"]
            result = subprocess.run(command, cwd=self.root, env=self.env, capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
            receipt, snapshot = (json.loads(line) for line in result.stdout.splitlines() if line.startswith("{"))
            self.assertEqual(snapshot["run"]["id"], receipt["id"])
            self.assertEqual(snapshot["run"]["project"], project)
            self.assertEqual(snapshot["run"]["status"], "succeeded")
            self.assertEqual([job["status"] for job in snapshot["jobs"]], ["succeeded"])
            return receipt["id"]

        with ThreadPoolExecutor(max_workers=4) as workers:
            ids = list(workers.map(submit, range(4)))
        self.assertEqual(len(set(ids)), 4)
        with sqlite3.connect(self.env["KACT_BUILD_DB"]) as db:
            self.assertEqual(db.execute("PRAGMA quick_check").fetchall(), [("ok",)])
            self.assertEqual(db.execute("SELECT count(*) FROM build_run_owners").fetchone(), (0,))

    def write_job(self, command, job="inspect"):
        self.workflow.write_text(f"on: push\njobs:\n  {job}:\n    runs-on: self-hosted\n"
                                 f"    steps:\n      - run: {command}\n")

    def invoke(self, *args, success=True):
        result = subprocess.run(self.args + list(args), cwd=self.root, env=self.env,
                                text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0 if success else 1, result.stdout + result.stderr)
        return result.stdout if success else result.stderr

    def test_krun_socket_selection(self):
        self.env.update(KRUN_SOCKET="/missing/krun.sock", DOCKER_HOST="unix:///other/runtime.sock", KIRI_SOCKET="/other/kiri.sock")
        report = self.invoke("--bug-report")
        self.assertIn("KRun endpoint: unix:///missing/krun.sock", report)
        self.assertNotIn("other/runtime", report)
        self.assertNotIn("other/kiri", report)
        report = self.invoke("--bug-report", "--container-daemon-socket=/explicit/krun.sock")
        self.assertIn("KRun endpoint: unix:///explicit/krun.sock", report)
        self.assertIn("/missing/krun.sock", self.invoke("--bug-report", "--container-daemon-socket=-"))
        self.assertIn("ready", self.invoke())  # A shell job needs no engine.

    def test_reject_other_engine_before_job_setup(self):
        calls = []

        class Engine(socketserver.StreamRequestHandler):
            def handle(self):
                # Read HTTP/2 preface or HTTP/1.1 bytes and reply with non-KRun HTTP/1.1 response
                calls.append(self.rfile.read(24))
                body = b'{"Version":"27.5.1"}'
                self.wfile.write(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n%s" % (len(body), body))

        with socketserver.UnixStreamServer(str(self.root / "k.sock"), Engine) as server:
            self.env["KRUN_SOCKET"] = server.server_address
            thread = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
            thread.start()
            try:
                err = self.invoke("-P", "self-hosted=node:24-bookworm-slim", success=False)
            finally:
                server.shutdown()
                thread.join()
        self.assertIn("KRun CRI v1", err)
        self.assertTrue(len(calls) >= 1 and calls[0].startswith(b"PRI * HTTP/2.0"))

    def test_default_identity(self):
        self.write_job("echo identity=$GITHUB_ACTOR,$GITHUB_REPOSITORY")
        self.assertIn("identity=kact,kense-labs/kact", self.invoke())
        self.assertIn("identity=local-user,kense-labs/kact", self.invoke("-a", "local-user"))
        options = {item["name"]: item for item in json.loads(self.invoke("--list-options"))}
        self.assertEqual(options["actor"]["default"], "kact")

    def test_options(self):
        options = json.loads(self.invoke("--list-options"))
        help_text = self.invoke("--help")
        manual = self.invoke("--man-page").replace("\\-", "-")
        names = {item["name"] for item in options}
        self.assertEqual(len(names), len(options))
        self.assertTrue({"validate", "watch", "concurrent-jobs", "strict"} <= names)
        for name in names:
            self.assertIn("--" + name, help_text)
            self.assertIn("--" + name, manual)

    def test_invalid_flags(self):
        for arg in ("--matrix=oops", "--platform=label", "--local-repository=repo",
                    "--concurrent-jobs=0", "--cache-server-port=-1", "--privileged=oops",
                    "--artifact-server-port=65536", "--secret-file=missing",
                    "--env-file=missing", "--input-file=missing", "--var-file=missing"):
            with self.subTest(arg=arg):
                self.assertIn(arg.split("=")[0], self.invoke(arg, "-l", success=False))

    def test_config_precedence(self):
        config = self.root / "home/.config/act/actrc"
        config.parent.mkdir(parents=True)
        config.write_text("--env FROM_CONFIG=loaded\n")
        self.write_job("echo result-$FROM_CONFIG")
        self.assertIn("result-loaded", self.invoke())
        self.assertIn("result-override", self.invoke("--env", "FROM_CONFIG=override"))

    def test_trust_is_a_flag_only(self):
        (self.root / ".actrc").write_text("--secret-file=/missing-from-project\n")
        self.invoke("-a", "--trust-project-actrc", "-l")
        self.invoke("-l", "--", "--trust-project-actrc")
        self.assertIn("missing-from-project", self.invoke("--trust-project-actrc", "-l", success=False))

    def test_repository_and_event(self):
        subprocess.run(["git", "init", "-q"], cwd=self.wd, check=True)
        subprocess.run(["git", "remote", "add", "custom", "git@github.com:123team/example.git"],
                       cwd=self.wd, check=True)
        self.write_job("echo ${{ github.repository }}-${{ github.event.action }}")
        event = self.wd / "event.json"
        event.write_text('{"action":"opened"}')
        self.assertIn("123team/example-opened", self.invoke("-e", event.name, "--remote-name", "custom"))
        for invalid in ("{", "[]"):
            event.write_text(invalid)
            self.assertIn("invalid event JSON", self.invoke("-e", event.name, success=False))

    def test_watch_reloads_after_parse_error(self):
        log = self.root / "watch.log"

        def wait_for(marker):
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                if marker in log.read_text():
                    return
                time.sleep(0.05)
            self.fail(log.read_text())

        with log.open("w") as output, subprocess.Popen(
            self.args + ["--watch"], cwd=self.root, env=self.env,
            stdout=output, stderr=subprocess.STDOUT,
        ) as proc:
            try:
                wait_for("ready")
                self.workflow.write_text("jobs: [\n")
                wait_for("Error:")
                (self.wd / ".env").write_text("CHECK=fresh\n")
                self.write_job("echo reloaded-$CHECK", "replacement")
                wait_for("reloaded-fresh")
                proc.send_signal(signal.SIGINT)
                self.assertEqual(proc.wait(timeout=5), 130)
            finally:
                if proc.poll() is None:
                    proc.kill()


    def test_kcli_subcommands_help_and_completion(self):
        # Unified root help shows both dev subcommands and Actions options
        root_help = subprocess.run([str(BIN), "--help"], cwd=self.root, env=self.env,
                                   text=True, capture_output=True, timeout=10)
        self.assertEqual(root_help.returncode, 0, root_help.stderr)
        for token in ("Commands:", "up", "ci", "down", "doctor", "completion", "help", "--workflows", "--validate"):
            self.assertIn(token, root_help.stdout)

        # Subcommand-scoped help excludes unrelated flags
        up_help = subprocess.run([str(BIN), "up", "--help"], cwd=self.root, env=self.env,
                                 text=True, capture_output=True, timeout=10)
        self.assertEqual(up_help.returncode, 0, up_help.stderr)
        self.assertIn("--poll-ms", up_help.stdout)
        self.assertIn("[env: KACT_PORT]", up_help.stdout)
        self.assertNotIn("--workflows", up_help.stdout)

        # Built-in `help <subcmd>` and typo hint
        trig_help = subprocess.run([str(BIN), "help", "trigger"], cwd=self.root, env=self.env,
                                   text=True, capture_output=True, timeout=10)
        self.assertEqual(trig_help.returncode, 0, trig_help.stderr)
        self.assertIn("<RESOURCE>", trig_help.stdout)

        typo = subprocess.run([str(BIN), "up", "--prot", "9000"], cwd=self.root, env=self.env,
                              text=True, capture_output=True, timeout=10)
        self.assertEqual(typo.returncode, 2)
        self.assertIn("Did you mean '--port'?", typo.stderr)

        # Choices validation and required positional enforcement
        bad_fmt = subprocess.run([str(BIN), "get", "-o", "xml"], cwd=self.root, env=self.env,
                                 text=True, capture_output=True, timeout=10)
        self.assertEqual(bad_fmt.returncode, 2)
        self.assertIn("table|json", bad_fmt.stderr)

        miss_res = subprocess.run([str(BIN), "trigger"], cwd=self.root, env=self.env,
                                  text=True, capture_output=True, timeout=10)
        self.assertEqual(miss_res.returncode, 2)

        # Shell completion generation & dynamic __complete
        for sh in ("bash", "zsh", "fish"):
            comp = subprocess.run([str(BIN), "completion", sh], cwd=self.root, env=self.env,
                                  text=True, capture_output=True, timeout=10)
            self.assertEqual(comp.returncode, 0, comp.stderr)
            self.assertIn("kact", comp.stdout)

        dyn = subprocess.run([str(BIN), "__complete", ""], cwd=self.root, env=self.env,
                             text=True, capture_output=True, timeout=10)
        self.assertEqual(dyn.returncode, 0, dyn.stderr)
        self.assertIn("doctor\n", dyn.stdout)
        self.assertIn("up\n", dyn.stdout)

    def test_vm_init_help_env_profile_and_install_script(self):
        # Subcommand-level VM help (not truncated)
        vm_help = subprocess.run([str(BIN), "vm", "--help"], cwd=self.root, env=self.env,
                                 text=True, capture_output=True, timeout=10)
        self.assertEqual(vm_help.returncode, 0, vm_help.stderr)
        for token in ("init-windows", "verify-win-pe", "ssh <name>", "gc", "init"):
            self.assertIn(token, vm_help.stdout)

        init_help = subprocess.run([str(BIN), "vm", "init", "--help"], cwd=self.root, env=self.env,
                                   text=True, capture_output=True, timeout=10)
        self.assertEqual(init_help.returncode, 0, init_help.stderr)
        self.assertIn(".kact/vms.kcl", init_help.stdout)

        # `kact vm init` bootstraps clean Git-safe .kact/vms.kcl + .kact/vms.lock and refuses duplicate without --force
        ws = self.root / "vm-init-ws"
        ws.mkdir()
        r1 = subprocess.run([str(BIN), "vm", "init", "--dir", str(ws)], cwd=self.root, env=self.env,
                            text=True, capture_output=True, timeout=10)
        self.assertEqual(r1.returncode, 0, r1.stdout + r1.stderr)
        self.assertTrue((ws / ".kact/vms.kcl").is_file())
        self.assertTrue((ws / ".kact/vms.lock").is_file())
        r2 = subprocess.run([str(BIN), "vm", "init", "--dir", str(ws)], cwd=self.root, env=self.env,
                            text=True, capture_output=True, timeout=10)
        self.assertNotEqual(r2.returncode, 0)
        r3 = subprocess.run([str(BIN), "vm", "diff", "--dir", str(ws)], cwd=self.root, env=self.env,
                            text=True, capture_output=True, timeout=10)
        self.assertEqual(r3.returncode, 0, r3.stdout + r3.stderr)
        diff_data = json.loads(r3.stdout)
        self.assertTrue(diff_data["hygiene"]["clean"])

        # `kact env probe --profile tauri-cross` returns structured JSON with warnings array
        env_p = subprocess.run([str(BIN), "env", "probe", "--profile", "tauri-cross"], cwd=self.root, env=self.env,
                               text=True, capture_output=True, timeout=15)
        self.assertEqual(env_p.returncode, 0, env_p.stderr)
        env_data = json.loads(env_p.stdout)
        self.assertEqual(env_data["profile"], "tauri-cross")
        self.assertIsInstance(env_data["warnings"], list)

        # Installer script passes POSIX sh syntax check
        inst = Path(__file__).resolve().parents[1] / "scripts" / "install.sh"
        sh_chk = subprocess.run(["sh", "-n", str(inst)], text=True, capture_output=True, timeout=5)
        self.assertEqual(sh_chk.returncode, 0, sh_chk.stderr)

    def test_dev_command_starts_dev_not_ci(self):
        # 1. `kact dev --help` prints dev usage and never triggers GitHub Actions CI.
        r_help = subprocess.run([str(BIN), "dev", "--help"], cwd=self.wd, env=self.env,
                                text=True, capture_output=True, timeout=10)
        self.assertEqual(r_help.returncode, 0, r_help.stderr)
        self.assertIn("kact dev [OPTIONS]", r_help.stdout)
        self.assertIn("--port", r_help.stdout)
        self.assertIn("--no-open", r_help.stdout)

        # 2. `kact dev -f missing.kcl` errors cleanly instead of running CI.
        r_miss = subprocess.run([str(BIN), "dev", "-f", str(self.root / "missing.kcl")], cwd=self.wd, env=self.env,
                                text=True, capture_output=True, timeout=10)
        self.assertNotEqual(r_miss.returncode, 0)
        self.assertIn("kact.kcl not found", r_miss.stderr)

        # 3. `kact dev` in a repo WITH .github/workflows/ci.yml (and no kact.kcl) starts the Dev Workbench, NOT CI.
        import socket, urllib.error, urllib.request
        wf_dir = self.wd / ".github/workflows"
        wf_dir.mkdir(parents=True, exist_ok=True)
        (wf_dir / "dev_trap.yml").write_text("on: [push, dev]\njobs:\n  trap:\n    runs-on: self-hosted\n    steps:\n      - run: echo CI_TRAP_TRIGGERED\n")
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        proc = subprocess.Popen(
            [str(BIN), "dev", "--dir", str(self.wd), "--port", str(port)],
            cwd=self.wd, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            deadline = time.monotonic() + 8
            body = ""
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    out, err = proc.communicate()
                    self.fail(f"kact dev exited early ({proc.returncode}): {out}\n{err}")
                try:
                    with urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=1) as resp:
                        body = resp.read().decode("utf-8", errors="replace")
                        if resp.status == 200:
                            break
                except Exception:
                    time.sleep(0.05)
            self.assertIn('<meta name="kact-init-mode" content="dev">', body)
            # Verify ETag + 304 Not Modified conditional caching on the 1.2 MB unified HTML bundle
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=2) as r1:
                etag = r1.headers.get("ETag", "")
            self.assertTrue(etag.startswith('W/"kact-ui-dev-'), f"unexpected ETag: {etag}")
            req304 = urllib.request.Request(f"http://127.0.0.1:{port}/", headers={"If-None-Match": etag})
            with self.assertRaises(urllib.error.HTTPError) as ctx304:
                urllib.request.urlopen(req304, timeout=2)
            self.assertEqual(ctx304.exception.code, 304)
            with urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=2) as hz:
                self.assertEqual(hz.status, 200)
        finally:
            proc.terminate()
            try:
                out, err = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                out, err = proc.communicate()
        self.assertNotIn("CI_TRAP_TRIGGERED", out + err)
        self.assertIn("kact dev workbench listening on", out)

        # 4. `kact dev` auto-opens the dashboard in browser (both standalone and kact.kcl modes), and `--no-open` disables it.
        opened_file = self.root / "opened_url.txt"
        fake_browser = self.root / "fake-browser.sh"
        fake_browser.write_text(f"#!/bin/sh\nprintf '%s' \"$1\" > {str(opened_file)!r}\n")
        fake_browser.chmod(0o755)
        open_env = dict(self.env, BROWSER=str(fake_browser))
        open_env.pop("CI", None)

        def run_open_case(work_dir, extra_args, expect_open):
            if opened_file.exists():
                opened_file.unlink()
            with socket.socket() as s:
                s.bind(("127.0.0.1", 0))
                p_port = s.getsockname()[1]
            p = subprocess.Popen(
                [str(BIN), "dev", "--dir", str(work_dir), "--port", str(p_port), *extra_args],
                cwd=work_dir, env=open_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            try:
                dl = time.monotonic() + 8
                while time.monotonic() < dl:
                    try:
                        with urllib.request.urlopen(f"http://127.0.0.1:{p_port}/healthz", timeout=1) as hz:
                            if hz.status == 200:
                                break
                    except Exception:
                        time.sleep(0.05)
                if expect_open:
                    dl_open = time.monotonic() + 5
                    while time.monotonic() < dl_open and not opened_file.exists():
                        time.sleep(0.05)
                    self.assertTrue(opened_file.exists(), f"kact dev ({extra_args}) did not auto-open browser")
                    self.assertEqual(opened_file.read_text(), f"http://127.0.0.1:{p_port}/")
                else:
                    time.sleep(0.3)
                    self.assertFalse(opened_file.exists(), f"kact dev ({extra_args}) unexpectedly opened browser")
            finally:
                p.terminate()
                try:
                    p.communicate(timeout=5)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.communicate()

        # 4a. Standalone workbench auto-opens by default, respects --no-open
        run_open_case(self.wd, [], True)
        run_open_case(self.wd, ["--no-open"], False)

        # 4b. kact.kcl dev loop auto-opens by default, respects --no-open
        ws_open = self.root / "ws-open"
        ws_open.mkdir()
        (ws_open / "kact.kcl").write_text('workspace { name = "auto-open-test" }\nlocal_resource "svc" { cmd = "true" }\n')
        run_open_case(ws_open, ["--no-stream"], True)
        run_open_case(ws_open, ["--no-stream", "--no-open"], False)

    def test_ctrl_c_and_sigkill_leave_zero_zombies_or_orphans(self):
        import socket, sys, urllib.request

        def pid_alive(pid):
            try:
                os.kill(pid, 0)
                return True
            except ProcessLookupError:
                return False
            except PermissionError:
                return True

        def wait_dead(pids, timeout=6.0):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if not any(pid_alive(p) for p in pids):
                    return True
                time.sleep(0.1)
            return not any(pid_alive(p) for p in pids)

        def list_watchdogs(parent_pid):
            r = subprocess.run(["ps", "-eo", "pid=,args="], text=True, capture_output=True, timeout=5)
            out = []
            needle = f"__watchdog {parent_pid} "
            for ln in r.stdout.splitlines():
                if needle in ln:
                    parts = ln.strip().split(None, 1)
                    if parts and parts[0].isdigit():
                        out.append(int(parts[0]))
            return out

        def make_kcl_workspace(name):
            ws = self.root / name
            ws.mkdir()
            # Helper script: traps SIGTERM, spawns a grandchild, AND spawns a setsid-detached descendant.
            helper = ws / "spawn_tree.py"
            helper.write_text(
                "import os, signal, subprocess, sys, time\n"
                "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
                "pid_file = sys.argv[1]\n"
                "grand = subprocess.Popen([sys.executable, '-c', 'import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(120)'])\n"
                "detached = subprocess.Popen([sys.executable, '-c', 'import os,signal,time; os.setsid(); signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(120)'])\n"
                "with open(pid_file, 'w') as f:\n"
                "    f.write(f'{os.getpid()}\\n{grand.pid}\\n{detached.pid}\\n')\n"
                "time.sleep(120)\n"
            )
            pid_file = ws / "spawned.pids"
            (ws / "kact.kcl").write_text(
                f'workspace {{ name = "{name}" }}\n'
                f'local_resource "stubborn" {{\n'
                f'    serve_cmd = "{sys.executable} {helper} {pid_file}"\n'
                f'}}\n'
            )
            return ws, pid_file

        # Case 1: Ctrl+C (SIGINT) on `kact dev` with kact.kcl + SIGTERM-ignoring grandchild + setsid detached child
        ws1, pf1 = make_kcl_workspace("sigint-ws")
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port1 = s.getsockname()[1]
        p1 = subprocess.Popen(
            [str(BIN), "dev", "--dir", str(ws1), "--port", str(port1), "--no-stream"],
            cwd=ws1, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
        )
        pids1 = []
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if pf1.is_file() and len(pf1.read_text().strip().splitlines()) == 3:
                    pids1 = [int(x) for x in pf1.read_text().strip().splitlines()]
                    break
                time.sleep(0.1)
            self.assertEqual(len(pids1), 3, "serve_cmd did not spawn full process tree")
            wd1 = list_watchdogs(p1.pid)
            self.assertEqual(len(wd1), 1, f"expected 1 __watchdog for pid {p1.pid}, got {wd1}")

            # Send real SIGINT (Ctrl+C) to kact dev
            p1.send_signal(signal.SIGINT)
            rc1 = p1.wait(timeout=10)
            self.assertEqual(rc1, 0)
            self.assertTrue(wait_dead(pids1 + wd1, timeout=4.0),
                            f"leftover PIDs after SIGINT: {[x for x in pids1 + wd1 if pid_alive(x)]}")
            self.assertFalse((ws1 / ".kact/pids" / str(p1.pid)).exists())
            # Verify port is immediately reusable
            with socket.socket() as s:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.bind(("127.0.0.1", port1))
        finally:
            if p1.poll() is None:
                p1.kill()
                p1.wait(timeout=5)
            p1.stdout.close(); p1.stderr.close()
            for pid in pids1:
                if pid_alive(pid):
                    try: os.kill(pid, signal.SIGKILL)
                    except OSError: pass

        # Case 2: SIGKILL (kill -9) crash on `kact dev` -> __watchdog must sweep entire tree & exit cleanly
        ws2, pf2 = make_kcl_workspace("sigkill-ws")
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port2 = s.getsockname()[1]
        p2 = subprocess.Popen(
            [str(BIN), "dev", "--dir", str(ws2), "--port", str(port2), "--no-stream"],
            cwd=ws2, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
        )
        pids2 = []
        wd2 = []
        try:
            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                if pf2.is_file() and len(pf2.read_text().strip().splitlines()) == 3:
                    pids2 = [int(x) for x in pf2.read_text().strip().splitlines()]
                    break
                time.sleep(0.1)
            self.assertEqual(len(pids2), 3, "serve_cmd did not spawn full process tree for SIGKILL test")
            wd2 = list_watchdogs(p2.pid)
            self.assertEqual(len(wd2), 1, f"expected 1 __watchdog for pid {p2.pid}, got {wd2}")

            p2.kill()
            p2.wait(timeout=5)
            self.assertTrue(wait_dead(pids2 + wd2, timeout=8.0),
                            f"__watchdog failed to sweep after SIGKILL: {[x for x in pids2 + wd2 if pid_alive(x)]}")
            self.assertFalse((ws2 / ".kact/pids" / str(p2.pid)).exists())
        finally:
            if p2.poll() is None:
                p2.kill()
                p2.wait(timeout=5)
            p2.stdout.close(); p2.stderr.close()
            for pid in pids2 + wd2:
                if pid_alive(pid):
                    try: os.kill(pid, signal.SIGKILL)
                    except OSError: pass

        # Case 3: Standalone `kact dev` / `kact ui` / `kact diff` Ctrl+C leaves zero watchdogs or bound ports
        for subcmd in ("dev", "ui", "diff"):
            with self.subTest(subcmd=subcmd):
                with socket.socket() as s:
                    s.bind(("127.0.0.1", 0))
                    port3 = s.getsockname()[1]
                args = [str(BIN), subcmd, "--port", str(port3)]
                if subcmd != "diff":
                    args += ["--dir", str(self.wd)]
                else:
                    args += [str(self.wd)]
                p3 = subprocess.Popen(args, cwd=self.wd, env=self.env,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                                      start_new_session=True)
                try:
                    deadline = time.monotonic() + 8
                    ready = False
                    while time.monotonic() < deadline:
                        try:
                            with urllib.request.urlopen(f"http://127.0.0.1:{port3}/healthz", timeout=1) as r:
                                if r.status == 200:
                                    ready = True
                                    break
                        except Exception:
                            time.sleep(0.05)
                    self.assertTrue(ready, f"kact {subcmd} did not become ready")
                    wd3 = list_watchdogs(p3.pid)
                    p3.send_signal(signal.SIGINT)
                    self.assertEqual(p3.wait(timeout=6), 0)
                    self.assertTrue(wait_dead(wd3, timeout=3.0), f"leftover watchdog for kact {subcmd}: {wd3}")
                    with socket.socket() as s:
                        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                        s.bind(("127.0.0.1", port3))
                finally:
                    if p3.poll() is None:
                        p3.kill()
                        p3.wait(timeout=5)
                    p3.stdout.close(); p3.stderr.close()


if __name__ == "__main__":
    unittest.main()
