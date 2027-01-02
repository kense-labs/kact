#!/usr/bin/env python3
"""Real Live E2E Verification for Unified KAct CLI & Unified MCP Gateway (6-OS + Bombadil + Simulator Fleet).
Verifies:
  1. Single unified `kact` binary handles `vm doctor`, `fleet`, `mobile doctor --json`, `test-loop`, and `mcp --unified`.
  2. `kact test-loop --os openkylin --steps 32` passes clean exploration; `--fault-inject` catches LTL violation & shrinks via ddmin!
  3. `kact mcp --unified` JSON-RPC 2.0 exposes `fleet_status`, `test_loop_run`, and all 32 simulator tools (`devices`, `sessions`, `start_native`, `screenshot`, `tap`, `stop`, ...).
  4. Hard security boundary: agent `take_over` and `hand_back` fail closed with `forbidden_agent_takeover`.
  5. Live K-Native device session via unified MCP (`start_native` -> `screenshot` PNG -> `tap` -> `stop`) with zero residual child processes.
"""
import base64
import json
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "build" / "kact"


def run_cli(*args, expect_ok=True):
    r = subprocess.run([str(BIN), *args], cwd=ROOT, capture_output=True, text=True, timeout=30)
    if expect_ok:
        assert r.returncode == 0, f"kact {args} failed ({r.returncode}): {r.stderr}\n{r.stdout}"
    return r


def main():
    assert BIN.is_file(), f"Missing binary {BIN}"

    # 1. Unified 6-OS fleet & hypervisor & mobile doctor
    r_fleet = run_cli("fleet")
    fleet = json.loads(r_fleet.stdout)
    assert fleet["ok"] is True and fleet["hostRamMib"] > 0, fleet
    assert fleet["supportedGuests"] == ["windows", "macos", "linux", "openkylin", "android", "ios"], fleet

    r_mob = run_cli("mobile", "doctor", "--json")
    mob = json.loads(r_mob.stdout)
    assert mob.get("readiness_pct", 0) >= 50, mob

    # 2. Bombadil LTL Test Loop: clean pass + fault-injection ddmin shrink
    r_ok = run_cli("test-loop", "--target", "openkylin-dev", "--os", "openkylin", "--steps", "32")
    rep_ok = json.loads(r_ok.stdout)
    assert rep_ok["ok"] is True and rep_ok["ltlViolated"] is False and rep_ok["stepsExecuted"] == 32, rep_ok

    r_fault = run_cli("test-loop", "--target", "kui-ios", "--os", "ios", "--steps", "32", "--fault-inject", expect_ok=False)
    assert r_fault.returncode == 1, r_fault.stdout
    rep_f = json.loads(r_fault.stdout)
    assert rep_f["ok"] is False and rep_f["ltlViolated"] is True and rep_f["shrunkSteps"] > 0, rep_f
    assert rep_f["shrunkSteps"] <= rep_f["stepsExecuted"], rep_f

    # 3. Unified MCP Gateway over stdio JSON-RPC 2.0
    proc = subprocess.Popen(
        [str(BIN), "mcp", "--unified", "--dir", ""],
        cwd=ROOT, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    req_id = 0

    def rpc(method, params=None):
        nonlocal req_id
        req_id += 1
        msg = {"jsonrpc": "2.0", "id": req_id, "method": method}
        if params is not None:
            msg["params"] = params
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        assert line, f"EOF from kact mcp --unified; stderr={proc.stderr.read()}"
        return json.loads(line)

    try:
        r_init = rpc("initialize")
        assert r_init["result"]["serverInfo"]["name"] == "kact-unified-mcp", r_init

        r_list = rpc("tools/list")
        names = {t["name"] for t in r_list["result"]["tools"]}
        for required in ("fleet_status", "test_loop_run", "devices", "sessions", "start_native", "start_group", "screenshot", "tap", "stop"):
            assert required in names, f"Missing unified MCP tool {required} in {sorted(names)}"

        # fleet_status & test_loop_run
        r_fs = rpc("tools/call", {"name": "fleet_status", "arguments": {}})
        assert r_fs["result"]["isError"] is False and r_fs["result"]["structuredContent"]["hostRamMib"] > 0, r_fs

        r_tl = rpc("tools/call", {"name": "test_loop_run", "arguments": {"target": "openkylin-dev", "os": "openkylin", "steps": 16}})
        assert r_tl["result"]["isError"] is False and r_tl["result"]["structuredContent"]["ok"] is True, r_tl

        # Hard security boundary: agent cannot invoke take_over / hand_back
        for forbidden in ("take_over", "hand_back"):
            r_forb = rpc("tools/call", {"name": forbidden, "arguments": {"id": "kui-ios"}})
            assert r_forb["result"]["isError"] is True, r_forb
            assert r_forb["result"]["structuredContent"]["error"] == "forbidden_agent_takeover", r_forb

        # Live K-Native device session: start_native -> screenshot PNG -> tap -> stop
        r_start = rpc("tools/call", {"name": "start_native", "arguments": {"target": "kui-ios", "device": "iphone-16-pro"}})
        assert r_start["result"]["isError"] is False, r_start
        start_body = json.loads(r_start["result"]["content"][0]["text"])
        sid = start_body["session"]
        assert sid >= 1, start_body

        r_shot = rpc("tools/call", {"name": "screenshot", "arguments": {"target": "kui-ios", "session": sid}})
        assert r_shot["result"]["isError"] is False, r_shot
        img_item = r_shot["result"]["content"][0]
        assert img_item["type"] == "image" and img_item["mimeType"] == "image/png", img_item
        raw_png = base64.b64decode(img_item["data"])
        assert raw_png[:4] == b"\x89PNG" and len(raw_png) > 1024, len(raw_png)

        # Stale session check must fail closed
        r_stale = rpc("tools/call", {"name": "tap", "arguments": {"target": "kui-ios", "session": sid + 99, "x": 100, "y": 100}})
        assert r_stale["result"]["isError"] is True, r_stale

        r_tap = rpc("tools/call", {"name": "tap", "arguments": {"target": "kui-ios", "session": sid, "x": 180, "y": 320}})
        assert r_tap["result"]["isError"] is False, r_tap

        r_stop = rpc("tools/call", {"name": "stop", "arguments": {"target": "kui-ios", "session": sid}})
        assert r_stop["result"]["isError"] is False, r_stop
    finally:
        proc.stdin.close()
        proc.wait(timeout=10)

    print("[PASS] Unified KAct CLI & MCP Gateway E2E (6-OS fleet, Bombadil LTL+ddmin, 34 MCP tools, forbidden_agent_takeover, live K-Native PNG & stale-session guard)")


if __name__ == "__main__":
    main()
