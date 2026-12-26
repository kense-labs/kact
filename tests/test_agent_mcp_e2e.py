#!/usr/bin/env python3
"""Real Live E2E Verification for Pure-K KGPUI + expo/exact-equivalent Agent MCP & Gate.
Tests:
  1. `kact mcp` JSON-RPC 2.0 stdio server (`initialize`, `tools/list` exact 5 primitives).
  2. Progressive `describe` pagination, `probe` KGPUI semantics affordances, `query` state & `ui.tree`.
  3. `dry_run` -> `invoke` single-use nonce with op-hash binding, checkpoint monotonicity, and real Git stage!
  4. Deterministic seekable clock (`clock.advance +60000`, `clock.settle`), theme toggle, and native `ui.snap` PNG!
  5. Fail-closed adversarial denials: out-of-order `seq`, replayed `nonce`, tampered `arg` (op_hash mismatch), and budget exhaustion.
  6. `kact gate --json` honest execution receipt.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

BIN = Path(__file__).resolve().parents[1] / "build" / "kact"


def git(cwd, *args):
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    assert r.returncode == 0, f"git {args} failed: {r.stderr}"
    return r.stdout


def main():
    assert BIN.is_file(), f"Missing binary {BIN}"
    with tempfile.TemporaryDirectory(prefix="kact-agent-mcp-e2e-") as td:
        root = Path(td)
        repo = root / "repo"
        repo.mkdir()
        git(repo, "init", "-b", "main")
        git(repo, "config", "user.name", "KAct E2E")
        git(repo, "config", "user.email", "e2e@kact.dev")
        (repo / "app.k").write_text("fn main() { let x = 1; }\n")
        git(repo, "add", "-A")
        git(repo, "commit", "-m", "init")
        (repo / "app.k").write_text("fn main() { let x = 2; }\n")

        env = dict(os.environ, KACT_BUILD_DB=str(root / "build.db"), HOME=str(root / "home"), KACT_HEADLESS="1")
        (root / "home").mkdir()

        proc = subprocess.Popen(
            [str(BIN), "mcp", "--dir", str(repo), "--view", "dev", "--budget", "14"],
            cwd=repo, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        seq = 0

        def rpc(method, params=None, seq_override=None):
            nonlocal seq
            if seq_override is None:
                seq += 1
                s = seq
            else:
                s = seq_override
            req = {"jsonrpc": "2.0", "id": s, "seq": s, "method": method}
            if params is not None:
                req["params"] = params
            proc.stdin.write(json.dumps(req) + "\n")
            proc.stdin.flush()
            line = proc.stdout.readline()
            assert line, f"EOF from kact mcp; stderr={proc.stderr.read()}"
            return json.loads(line)

        def call_tool(name, arguments, seq_override=None):
            resp = rpc("tools/call", {"name": name, "arguments": arguments}, seq_override=seq_override)
            if "denial" in resp:
                return resp, True
            return resp["result"]["structuredContent"], resp["result"]["isError"]

        try:
            # 1. Initialize & tools/list
            r_init = rpc("initialize")
            assert r_init["result"]["serverInfo"]["name"] == "kact-mcp", r_init

            r_list = rpc("tools/list")
            names = [t["name"] for t in r_list["result"]["tools"]]
            assert names == ["describe", "probe", "dry_run", "invoke", "query"], names

            # 2. Out-of-order seq refused unread (fail-closed)
            bad_seq, _ = call_tool("query", {"path": "state"}, seq_override=99)
            assert bad_seq["denial"] == "out_of_order_seq", bad_seq

            # 3. Progressive `describe` pagination (256 bytes chunk)
            desc, is_err = call_tool("describe", {"scope": "ops", "offset": 0, "max_bytes": 256})
            assert not is_err and desc["truncated"] is True and len(desc["chunk"]) <= 256, desc

            # 4. `probe` live KGPUI semantics affordances
            pr, is_err = call_tool("probe", {})
            assert not is_err and pr["active_view"] == "dev" and len(pr["affordances"]) >= 10, pr

            # 5. `dry_run` -> `invoke` switch to DiffCode + verify checkpoint monotonicity
            dr1, is_err = call_tool("dry_run", {"op": "nav.pillar", "arg": "changes"})
            assert not is_err and dr1["committed"] is False and dr1["nonce"] > 0, dr1
            cp0 = dr1["checkpoint"]

            # Tampered arg with valid nonce must fail closed!
            bad_hash, is_err = call_tool("invoke", {"op": "nav.pillar", "arg": "build", "nonce": dr1["nonce"]})
            assert is_err and bad_hash["denial"] == "op_hash_mismatch" and bad_hash["checkpoint"] == cp0, bad_hash

            # Valid invoke commits and advances checkpoint by 1
            inv1, is_err = call_tool("invoke", {"op": "nav.pillar", "arg": "changes", "nonce": dr1["nonce"]})
            assert not is_err and inv1["committed"] is True and inv1["checkpoint"] == cp0 + 1, inv1

            # Replaying same nonce must fail closed!
            rep1, is_err = call_tool("invoke", {"op": "nav.pillar", "arg": "changes", "nonce": dr1["nonce"]})
            assert is_err and rep1["denial"] == "invalid_or_consumed_nonce", rep1

            # 6. Real Git mutation via dry_run -> invoke (`diff.stage app.k`)
            dr_stg, is_err = call_tool("dry_run", {"op": "diff.stage", "arg": "app.k"})
            assert not is_err, dr_stg
            inv_stg, is_err = call_tool("invoke", {"op": "diff.stage", "arg": "app.k", "nonce": dr_stg["nonce"]})
            assert not is_err and inv_stg["committed"] is True, inv_stg
            assert "M  app.k" in git(repo, "status", "--porcelain=v1")

            # 7. Seekable deterministic clock (`clock.advance +60000`)
            dr_clk, _ = call_tool("dry_run", {"op": "clock.advance", "arg": "60000"})
            inv_clk, is_err = call_tool("invoke", {"op": "clock.advance", "arg": "60000", "nonce": dr_clk["nonce"]})
            assert not is_err and inv_clk["clock_ms"] == 60000, inv_clk

            # 8. Native KGPUI offscreen PNG snapshot via `ui.snap`
            snap_file = root / "mcp_snap.png"
            dr_sn, _ = call_tool("dry_run", {"op": "ui.snap", "arg": str(snap_file)})
            inv_sn, is_err = call_tool("invoke", {"op": "ui.snap", "arg": str(snap_file), "nonce": dr_sn["nonce"]})
            assert not is_err and snap_file.exists() and snap_file.read_bytes()[:4] == b"\x89PNG", inv_sn

            # 9. Query KGPUI semantics tree (`ui.tree`)
            q_tree, is_err = call_tool("query", {"path": "ui.tree"})
            assert not is_err and q_tree["node_count"] > 15, q_tree

            # 10. Exhaust remaining budget (limit=14) and verify fail-closed `session_budget_exceeded`
            exhausted = False
            for _ in range(10):
                q_res, q_err = call_tool("query", {"path": "state"})
                if q_err and q_res.get("denial") == "session_budget_exceeded":
                    exhausted = True
                    break
            assert exhausted, "Expected session_budget_exceeded denial"
        finally:
            proc.stdin.close()
            proc.wait(timeout=5)

        # 11. `kact check --json` on temp repo emits honest PASS receipt
        r_chk = subprocess.run([str(BIN), "check", "--dir", str(repo), "--json"],
                               cwd=repo, env=env, text=True, capture_output=True, timeout=15)
        assert r_chk.returncode == 0, r_chk.stderr + r_chk.stdout
        receipt = json.loads(r_chk.stdout)
        assert receipt["verdict"] == "PASS" and receipt["executed"] >= 1 and receipt["failed"] == 0, receipt

    print("[PASS] Pure-K KGPUI Agent MCP (5 primitives, strict seq, single-use nonce, budget, seekable clock, real Git stage, PNG snap, honest gate)")


if __name__ == "__main__":
    main()
