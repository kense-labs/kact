"""Use two independently provisioned KStack servers and the real kact executable."""
import contextlib
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

KACT = Path(os.environ.get("KACT_BIN", "build/kact")).resolve()
_default_kstack = Path(__file__).resolve().parents[2] / "kstack" / "build" / "kstack"
_kstack_env = os.environ.get("KSTACK_BIN")
SERVER = Path(_kstack_env).resolve() if _kstack_env else _default_kstack
if not SERVER.is_file():
    raise SystemExit(
        f"KStack server binary not found at {SERVER}. "
        "Build ../kstack or set KSTACK_BIN=/path/to/kstack before running `make e2e-stack`."
    )
http = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def request(origin, route, body=None, jwt=None, method=None):
    headers = {"Content-Type": "application/json"}
    if jwt:
        headers["Authorization"] = "Bearer " + jwt
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(origin + "/api/v1/" + route, data, headers, method=method)
    with http.open(req, timeout=8) as response:
        return json.loads(response.read() or b"{}")


@contextlib.contextmanager
def service(root):
    root.mkdir(mode=0o700)
    password = secrets.token_urlsafe(28) + "Aa9!"
    (root / "initial-credentials").write_text(json.dumps({"user": "admin", "password": password}))
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    address = f"127.0.0.1:{port}"
    origin = "http://" + address
    proc = subprocess.Popen([SERVER, "serve", "--data", root, "--addr", address],
                            env=dict(os.environ, GPUWORKS_USAGE_REPORT="off"),
                            cwd=root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(200):
            if proc.poll() is not None:
                raise RuntimeError("KStack exited during startup")
            try:
                jwt = request(origin, "auth/login", {"username": "admin", "password": password})["token"]
                break
            except urllib.error.URLError:
                time.sleep(.15)
        else:
            raise TimeoutError("KStack login")
        yield origin, jwt
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise
        with socket.socket() as check:
            assert check.connect_ex(("127.0.0.1", port)) != 0


def exercise(root, a, b):
    env = {k: v for k, v in os.environ.items() if not k.startswith(("KSTACK_", "KACT_STACK_"))}
    settings = root / "contexts"
    env["KACT_STACK_HOME"] = str(settings)
    minted = []
    def cli(*args, code=0):
        run = subprocess.run([KACT, "stack", *args], capture_output=True, text=True, env=env, timeout=30)
        for token in minted:
            if token in run.stdout or token in run.stderr:
                raise AssertionError("platform token disclosed")
        if run.returncode != code:
            raise AssertionError(f"{args[0]}: expected {code}, got {run.returncode}: {run.stderr[:160]}")
        return run.stdout if code == 0 else run.stderr

    for name, (origin, jwt), scope in [("dev", a, "write"), ("prod", b, "read")]:
        var = f"KSTACK_{name.upper()}_TOKEN"
        issued = request(origin, "platform-tokens", {"name": "kact-"+name, "scope": scope}, jwt)
        env[var] = issued["token"]
        minted.append(issued["token"])
        cli("context", "set", name, "--server", origin, "--token-env", var)
        assert origin in cli("context", "show", name)
    cli("context", "use", "dev")
    assert cli("context", "current").strip() == "dev"
    assert len(cli("context", "list").splitlines()) == 2
    assert all(t not in p.read_text() for p in settings.iterdir() for t in minted)
    assert json.loads(cli("whoami"))["username"] == "admin"
    for cmd in ["health", "summary", "nodes list", "gpus list", "instances list", "models list", "deployments list"]:
        json.loads(cli(*cmd.split()))
    json.loads(cli("nodes", "list", "--query", "page=1", "--query", "page_size=10"))
    cli("context", "set", "bad", "--server", a[0], "--token-env", "KSTACK_DEV_TOKEN", "--ca-file", str(root), code=2)
    cli("nodes", "get", "a/b", code=2)
    cli("nodes", "list", "--context", "dev", "--context", "prod", code=2)
    cli("api", "GET", "/nodes", code=2)
    cli("api", "GET", "nodes/../nodes", code=2)
    cli("nodes", "list", "--file", "missing", code=2)
    print("PASS contexts, authentication and live inventory")
    path = root / "network.json"
    path.write_text(json.dumps(dict(name="kact-test", roles=["storage_sync"], type="host_ethernet", cidr="10.30.0.0/16")))
    create = ["networks", "create", "--file", str(path)]
    invalid = root / "invalid.json"
    invalid.write_text("{")
    cli("networks", "create", "--file", str(invalid), "--context", "dev", "--confirm", "dev", code=2)
    cli(*create, code=2)
    cli(*create, "--context", "dev", "--confirm", "prod", code=2)
    assert "403" in cli(*create, "--context", "prod", "--confirm", "prod", code=1)
    cli(*create, "--context", "dev", "--confirm", "dev")
    rows = json.loads(cli("networks", "list"))["items"]
    row = next(row for row in rows if row["name"] == "kact-test")
    ident = str(row["id"])
    assert "kact-test" in cli("networks", "get", ident)
    env["KACT_STACK_CONTEXT"] = "prod"
    assert "kact-test" not in cli("networks", "list")
    assert "kact-test" in cli("api", "GET", "networks", "--context", "dev")
    cli("networks", "delete", ident, "--context", "dev", "--confirm", "dev")
    assert "kact-test" not in cli("networks", "list", "--context", "dev")
    print("PASS writes, confirmation, read-only denial, overrides and data isolation")
    request(b[0], "platform-tokens/" + str(issued["item"]["id"]), jwt=b[1], method="DELETE")
    assert "401" in cli("whoami", code=1)
    for address in ["http://example.com", "https://example.com/path", "http://127.0.0.1:0"]:
        cli("context", "set", "bad", "--server", address, "--token-env", "KSTACK_DEV_TOKEN", code=2)
    cli("context", "remove", "prod")
    cli("whoami", code=2)
    cli("context", "remove", "dev")
    cli("context", "current", code=2)
    assert not cli("context", "list")
    print("PASS revocation, local errors and persisted context cleanup")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        with service(root/"a") as a, service(root/"b") as b:
            exercise(root, a, b)
    print("PASS both KStack processes stopped and ports closed")
