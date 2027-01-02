#!/usr/bin/env python3
"""Real End-to-End Integration Test Suite for KAct + KMobile Studio GA.

Verifies:
  1. `kact mobile studio --port <P> --no-open --json` launches real `kmobile studio`,
     parses & verifies loopback preview URLs (`studioUrl`, `mcpUrl`, `/health`),
     and never leaks `X-Studio-Token`.
  2. Non-loopback or token-bearing URLs are strictly rejected.
  3. `kact ui` Control Plane `/api/mobile/studio` exposes loopback preview metadata.
  4. `kact mobile mcp --url http://127.0.0.1:<P>/mcp` orchestrates multi-device
     side-by-side groups (`start_group`), `screenshot` (Base64 PNG), `snapshot`, `tap`,
     enforces agent privilege separation (`take_over`/`hand_back` forbidden),
     handles human takeover (`manual_control` graceful write pause + read-only/sibling
     continuation + `Hand Back` resume), and invalidates stale sessions (`stale_session`).
  5. Direct stdio `kact mobile mcp` and `kact mobile scenario --artifact-out` execute cleanly.
  6. SIGINT cleanly stops `kact mobile studio` and reaps owned `kmobile` child (0 leftovers).
"""

import base64
import http.client
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KACT = ROOT / "build" / "kact"
STUDIO_PORT = 18953
UI_PORT = 19753


def http_req(method, path, body=None, headers=None, port=STUDIO_PORT):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=20)
    hdrs = dict(headers or {})
    if body is not None and not isinstance(body, (bytes, bytearray)):
        body = json.dumps(body).encode("utf-8")
        hdrs.setdefault("Content-Type", "application/json")
    conn.request(method, path, body=body, headers=hdrs)
    resp = conn.getresponse()
    data = resp.read()
    ct = resp.getheader("Content-Type", "")
    conn.close()
    return resp.status, ct, data


def send_rpc(proc, req_obj):
    proc.stdin.write(json.dumps(req_obj) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    assert line, f"EOF from kact mobile mcp while waiting for id={req_obj.get('id')}"
    return json.loads(line)


def call_tool(proc, req_id, name, arguments=None):
    resp = send_rpc(
        proc,
        {
            "jsonrpc": "2.0",
            "id": req_id,
            "method": "tools/call",
            "params": {"name": name, "arguments": arguments or {}},
        },
    )
    res = resp["result"]
    content = res["content"][0]
    if content["type"] == "image":
        return not res["isError"], content
    return not res["isError"], json.loads(content["text"])


def test_reject_non_loopback_and_token_urls():
    for bad_url in (
        "http://evil.example:18900/mcp",
        "http://192.168.1.10:18900/mcp",
        "http://127.0.0.1:80/mcp",
        "http://127.0.0.1:18900/mcp?token=deadbeef",
        "http://user@127.0.0.1:18900/mcp",
    ):
        res = subprocess.run(
            [str(KACT), "mobile", "mcp", "--url", bad_url],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            timeout=10,
        )
        assert res.returncode != 0, f"Expected rejection for unsafe URL {bad_url}"
    print("  [OK] Non-loopback, privileged-port, credential, and token-query URLs rejected")


def test_studio_lifecycle_mcp_takeover_and_stale_session():
    studio_proc = subprocess.Popen(
        [str(KACT), "mobile", "studio", "--port", str(STUDIO_PORT), "--no-open", "--json"],
        cwd=str(ROOT),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    ui_proc = None
    tmp_dir = tempfile.TemporaryDirectory(prefix="kact-mobile-e2e-")
    try:
        # 1. Read structured JSON preview envelope from `kact mobile studio`
        first_line = studio_proc.stdout.readline()
        assert first_line, f"kact mobile studio exited early: {studio_proc.stderr.read()}"
        meta = json.loads(first_line)
        assert meta["ok"] is True and meta["ready"] is True, meta
        assert meta["studioUrl"] == f"http://127.0.0.1:{STUDIO_PORT}/", meta
        assert meta["mcpUrl"] == f"http://127.0.0.1:{STUDIO_PORT}/mcp", meta
        assert "token" not in first_line.lower(), "Token leaked in kact mobile studio output!"

        # Verify /health directly
        st, _, hbody = http_req("GET", "/health", port=STUDIO_PORT)
        assert st == 200 and b'"ok":true' in hbody
        print(f"  [OK] kact mobile studio launched & verified loopback preview: {meta['studioUrl']}")

        # 2. Fetch Studio browser HTML as the human user to get the per-run user token
        st, ct, html = http_req("GET", "/", port=STUDIO_PORT)
        assert st == 200 and "text/html" in ct
        m = re.search(rb'const TOKEN="([0-9a-f]{32})";', html)
        assert m, "Studio HTML missing embedded per-run user token"
        user_token = m.group(1).decode("ascii")
        assert user_token not in first_line, "X-Studio-Token must never appear in kact output"
        user_hdr = {"X-Studio-Token": user_token}

        # 3. Verify KAct Control Plane `/api/mobile/studio` exposes loopback preview link without leaking token
        ui_env = dict(
            os.environ,
            KACT_HEADLESS="1",
            KACT_BUILD_DB=os.path.join(tmp_dir.name, "build.db"),
            KACT_MOBILE_STUDIO_URL=meta["studioUrl"],
        )
        ui_proc = subprocess.Popen(
            [str(KACT), "ui", "--host", "127.0.0.1", "--port", str(UI_PORT), "--dir", str(ROOT)],
            cwd=str(ROOT),
            env=ui_env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        deadline = time.time() + 10.0
        while time.time() < deadline:
            try:
                ust, _, _ = http_req("GET", "/healthz", port=UI_PORT)
                if ust == 200:
                    break
            except OSError:
                pass
            time.sleep(0.1)
        ust, _, udata = http_req("GET", "/api/mobile/studio", port=UI_PORT)
        assert ust == 200, f"/api/mobile/studio returned {ust}: {udata}"
        umeta = json.loads(udata.decode("utf-8"))
        assert umeta["ready"] is True and umeta["studioUrl"] == meta["studioUrl"]
        assert umeta["mcpUrl"] == meta["mcpUrl"]
        assert user_token.encode("ascii") not in udata
        print("  [OK] kact Control Plane GET /api/mobile/studio exposes loopback preview (zero token)")

        # 4. Connect `kact mobile mcp --url http://127.0.0.1:<P>/mcp`
        mcp_proc = subprocess.Popen(
            [str(KACT), "mobile", "mcp", "--url", meta["mcpUrl"]],
            cwd=str(ROOT),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            r_init = send_rpc(mcp_proc, {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
            assert r_init["result"]["serverInfo"]["name"] == "kmobile-studio-mcp"

            r_list = send_rpc(mcp_proc, {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}})
            tool_names = {t["name"] for t in r_list["result"]["tools"]}
            required_tools = {
                "devices", "sessions", "activity",
                "start_android", "start_ios", "start_native", "start_group", "stop",
                "screenshot", "snapshot", "wait_for", "wait_ready",
                "tap", "tap_element", "tap_and_observe", "swipe", "type", "key",
                "home", "back", "recent", "open_url", "install", "launch",
                "terminate", "check_app", "rotate", "theme", "pinch", "reload",
                "logs", "profile",
            }
            missing = required_tools - tool_names
            assert not missing, f"Missing tools from MCP tools/list: {missing}"
            assert "take_over" not in tool_names and "hand_back" not in tool_names
            print(f"  [OK] kact mobile mcp exposed all {len(tool_names)} agent tools (user takeover excluded)")

            # 5. Side-by-side device group launch via kact MCP proxy
            ok, grp = call_tool(
                mcp_proc,
                3,
                "start_group",
                {
                    "devices": [
                        {"engine": "k-native", "target": "kui-ios", "profile": "iphone-16-pro"},
                        {"engine": "k-native", "target": "kui-android", "profile": "pixel-9-pro"},
                    ]
                },
            )
            assert ok and grp["ok"] is True and len(grp["results"]) == 2, grp
            s_ios = grp["results"][0]["session"]
            s_and = grp["results"][1]["session"]
            assert s_ios > 0 and s_and > s_ios

            # Screenshot (Base64 PNG), snapshot, and tap (without explicit session -> auto-injected!)
            ok, img = call_tool(mcp_proc, 4, "screenshot", {"target": "kui-ios"})
            assert ok and img["mimeType"] == "image/png"
            assert base64.b64decode(img["data"])[:8] == b"\x89PNG\r\n\x1a\n"

            ok, snap = call_tool(mcp_proc, 5, "snapshot", {"target": "kui-ios"})
            assert ok and snap["ok"] is True and len(snap["controls"]) > 0

            ok, tapped = call_tool(mcp_proc, 6, "tap", {"target": "kui-ios", "x": 196, "y": 420})
            assert ok and tapped["ok"] is True
            print(f"  [OK] Side-by-side group started (kui-ios=#{s_ios}, kui-android=#{s_and}), screenshot/snapshot/tap passed")

            # 6. Privilege separation: agent cannot invoke take_over or hand_back
            ok, denied1 = call_tool(mcp_proc, 7, "take_over", {"target": "kui-ios", "session": s_ios})
            assert not ok and denied1["error"] == "forbidden_for_agent", denied1
            ok, denied2 = call_tool(mcp_proc, 8, "hand_back", {"target": "kui-ios", "session": s_ios})
            assert not ok and denied2["error"] == "forbidden_for_agent", denied2

            # 7. Human Take Over on kui-ios via browser user token
            st, _, hdata = http_req(
                "POST",
                "/api/action",
                {"action": "take_over", "params": {"target": "kui-ios", "session": s_ios}},
                headers=user_hdr,
                port=STUDIO_PORT,
            )
            assert st == 200 and json.loads(hdata)["held"] is True

            # First agent write sees manual_control and marks device paused in kact proxy
            ok, blocked1 = call_tool(mcp_proc, 9, "tap", {"target": "kui-ios", "x": 100, "y": 100})
            assert not ok and blocked1["error"] == "manual_control", blocked1

            # Second agent write is gracefully paused locally (with paused=true)
            ok, blocked2 = call_tool(mcp_proc, 10, "tap", {"target": "kui-ios", "x": 100, "y": 100})
            assert not ok and blocked2["error"] == "manual_control" and blocked2.get("paused") is True, blocked2

            # Read-only screenshot on held device still succeeds!
            ok, img2 = call_tool(mcp_proc, 11, "screenshot", {"target": "kui-ios"})
            assert ok and img2["mimeType"] == "image/png"

            # Unlocked sibling device (kui-android) write still succeeds!
            ok, sib_tap = call_tool(mcp_proc, 12, "tap", {"target": "kui-android", "x": 120, "y": 240})
            assert ok and sib_tap["ok"] is True

            # Human clicks Hand Back -> kact proxy detects release and resumes writes!
            st, _, hbdata = http_req(
                "POST",
                "/api/action",
                {"action": "hand_back", "params": {"target": "kui-ios", "session": s_ios}},
                headers=user_hdr,
                port=STUDIO_PORT,
            )
            assert st == 200 and json.loads(hbdata)["held"] is False

            ok, resumed = call_tool(mcp_proc, 13, "tap", {"target": "kui-ios", "x": 120, "y": 240})
            assert ok and resumed["ok"] is True, resumed
            print("  [OK] Human Take Over graceful write pause, read-only/sibling continuation & Hand Back resume verified")

            # 8. Stale session rejection & cache invalidation
            st, _, sdata = http_req(
                "POST",
                "/api/action",
                {"action": "stop", "params": {"target": "kui-ios", "session": s_ios}},
                headers=user_hdr,
                port=STUDIO_PORT,
            )
            assert st == 200 and json.loads(sdata)["ok"] is True
            st, _, rdata = http_req(
                "POST",
                "/api/action",
                {"action": "start_native", "params": {"target": "kui-ios", "profile": "iphone-16-pro"}},
                headers=user_hdr,
                port=STUDIO_PORT,
            )
            s_ios_new = json.loads(rdata)["session"]
            assert s_ios_new > s_and

            # Sending old session ID MUST be rejected with stale_session and invalidate cache
            ok, stale_res = call_tool(mcp_proc, 14, "tap", {"target": "kui-ios", "session": s_ios, "x": 100, "y": 100})
            assert not ok and stale_res["error"] == "stale_session", stale_res

            # After cache refresh, tapping with current session succeeds
            ok, fresh_tap = call_tool(mcp_proc, 15, "tap", {"target": "kui-ios", "session": s_ios_new, "x": 120, "y": 240})
            assert ok and fresh_tap["ok"] is True, fresh_tap
            print(f"  [OK] Stale session (#{s_ios}) rejected & refreshed to current session (#{s_ios_new})")
        finally:
            mcp_proc.stdin.close()
            assert mcp_proc.wait(timeout=10) == 0

    finally:
        if ui_proc is not None and ui_proc.poll() is None:
            ui_proc.terminate()
            try:
                ui_proc.wait(timeout=10)
            except subprocess.TimeoutExpired:
                ui_proc.kill()
        studio_proc.send_signal(signal.SIGINT)
        rc = studio_proc.wait(timeout=15)
        tmp_dir.cleanup()
        assert rc == 0, f"kact mobile studio did not exit cleanly on SIGINT (rc={rc})"

    # Verify /health is down and zero lingering kmobile studio process for STUDIO_PORT
    try:
        http_req("GET", "/health", port=STUDIO_PORT)
        raise AssertionError("Studio port still listening after SIGINT!")
    except OSError:
        pass
    ps = subprocess.run(["pgrep", "-f", f"studio --port {STUDIO_PORT}"], capture_output=True, text=True)
    assert ps.returncode != 0, f"Lingering kmobile studio process detected: {ps.stdout}"
    print("  [OK] SIGINT cleanly terminated kact mobile studio with zero lingering kmobile processes")


def test_stdio_mcp_and_scenario_artifact():
    # 1. Direct stdio `kact mobile mcp`
    proc = subprocess.Popen(
        [str(KACT), "mobile", "mcp"],
        cwd=str(ROOT),
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        r1 = send_rpc(proc, {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}})
        assert r1["result"]["serverInfo"]["name"] == "kmobile-studio-mcp"
        ok, started = call_tool(proc, 2, "start_native", {"target": "kact-stdio-ui"})
        assert ok and started["ok"] is True and started["session"] > 0
        ok, stopped = call_tool(proc, 3, "stop", {"target": "kact-stdio-ui", "session": started["session"]})
        assert ok and stopped["ok"] is True
    finally:
        proc.stdin.close()
        assert proc.wait(timeout=10) == 0
    print("  [OK] Direct stdio `kact mobile mcp` lifecycle verified")

    # 2. Cross-platform scenario via `kact mobile scenario --artifact-out`
    with tempfile.TemporaryDirectory(prefix="kact-mobile-scen-") as td:
        png_out = os.path.join(td, "ios-kui.png")
        artifact_out = os.path.join(td, "receipt.json")
        scen_path = os.path.join(td, "scenario.json")
        scenario = {
            "name": "kact-cross-platform-smoke",
            "devices": [
                {"engine": "k-native", "target": "ios-kui", "profile": "iphone-16-pro"},
                {"engine": "k-native", "target": "and-kui", "profile": "pixel-9-pro"},
            ],
            "steps": [
                {"action": "tap", "target": "ios-kui", "x": 196, "y": 420},
                {"action": "swipe", "target": "and-kui", "x1": 180, "y1": 600, "x2": 180, "y2": 220, "durationMs": 200},
                {"action": "rotate", "target": "ios-kui", "orientation": "landscape"},
                {"action": "theme", "target": "and-kui", "theme": "light"},
                {"action": "tap", "target": "ios-kui", "session": 999999, "x": 10, "y": 10, "expectError": True},
                {"action": "screenshot", "target": "ios-kui", "save": png_out},
            ],
        }
        Path(scen_path).write_text(json.dumps(scenario), encoding="utf-8")
        res = subprocess.run(
            [str(KACT), "mobile", "scenario", scen_path, "--artifact-out", artifact_out],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
            timeout=60,
        )
        assert res.returncode == 0, f"scenario failed: {res.stdout} {res.stderr}"
        receipt = json.loads(res.stdout)
        assert receipt["ok"] is True and receipt["devices"] == 2 and len(receipt["steps"]) == 6
        assert all("durationMs" in s for s in receipt["steps"])
        assert os.path.isfile(png_out) and os.path.getsize(png_out) > 500
        assert os.path.isfile(artifact_out) and json.loads(Path(artifact_out).read_text())["ok"] is True
    print("  [OK] `kact mobile scenario --artifact-out` executed multi-device group, expectError, PNG & JSON receipt")


if __name__ == "__main__":
    assert KACT.is_file(), f"Missing {KACT}; run `make all` first"
    print("=== KAct + KMobile Studio GA Integration E2E Suite ===")
    test_reject_non_loopback_and_token_urls()
    test_studio_lifecycle_mcp_takeover_and_stale_session()
    test_stdio_mcp_and_scenario_artifact()
    print("=== PASS: ALL KACT + KMOBILE STUDIO E2E CHECKS PASSED ===")
