"""Check the actual SQLite eligibility predicates for retry and step admission."""
import hashlib
import json
from pathlib import Path
import re
import subprocess

STORE = Path(__file__).resolve().parents[1] / "src/infrastructure/build_store.k"
PIN = "cffac7f9fa0471c23f16bfe415474a50d61fcba65832ff4609d909aa4a8032ee"
PRELUDE = """
(set-logic QF_SLIA)
(declare-const parent String)
(declare-const child String)
(declare-const cancel Int)
(declare-const run_id Int)
(declare-const owner_id Int)
(declare-const job_id Int)
(declare-const selected_id Int)
(assert (and (> job_id 0) (> selected_id 0) (> run_id 0) (> owner_id 0)))
"""


def unique(pattern, text):
    matches = re.findall(pattern, text)
    if len(matches) != 1:
        raise ValueError(f"expected one source predicate, found {len(matches)}")
    return matches[0]


def retry_guard(src):
    statuses = unique(r'''UPDATE build_runs SET status='running', exit_code=0, cancel_requested=0, finished_at_ms=0 WHERE id=", run_id,
                  " AND status IN \(('[a-z_]+'(?:,'[a-z_]+')*)\)"\);''', src)
    values = [json.dumps(t.strip("'")) for t in statuses.split(",")]
    return "(or " + " ".join(f"(= parent {v})" for v in values) + ")"


def job_guard(src):
    task, run, flag = unique(
        r"""UPDATE build_jobs SET status = \?, exit_code = \?, last_step_idx = \?, started_at_ms = \? WHERE id = \? AND status = '([a-z_]+)' AND EXISTS \(SELECT 1 FROM build_runs WHERE id = build_jobs.run_id AND status = '([a-z_]+)' AND cancel_requested=([0-9]+)\)\"""", src)
    return (f'(and (= job_id selected_id) (= child "{task}") (= owner_id run_id) '
            f'(= parent "{run}") (= cancel {flag}))')


def prove(label, actual, expected, result):
    smt = PRELUDE + f"(assert (xor {actual} {expected}))\n(check-sat)\n"
    if result == "sat":
        if label != "retry.3":
            smt = smt.replace("(check-sat)", f"(assert {actual})\n(check-sat)")
        smt += "(get-value (parent child cancel job_id selected_id run_id owner_id))\n"
    run = subprocess.run(["z3", "-in"], text=True, input=smt, capture_output=True, timeout=30, check=True)
    lines = run.stdout.splitlines()
    if not lines or lines[0] != result or run.stderr or "(error" in run.stdout or (result == "sat" and len(lines) == 1):
        raise RuntimeError(f"{label}: {run.stdout} {run.stderr}")
    print("Z3", label, " ".join(lines))


def check():
    raw = STORE.read_bytes()
    if hashlib.sha256(raw).hexdigest() != PIN:
        raise RuntimeError("build_store.k changed; review both SQL predicates and their mutations")
    source = raw.decode()
    checks = [
        ("retry", retry_guard, '(or (= parent "failed") (= parent "cancelled") (= parent "interrupted"))', [
            ("'failed','cancelled','interrupted'", "'failed','cancelled','interrupted','running'"),
            ("'failed','cancelled','interrupted'", "'failed','cancelled','interrupted','succeeded'"),
            ("'failed','cancelled','interrupted'", "'failed','cancelled'")]),
        ("dispatch", job_guard,
         '(and (= job_id selected_id) (= child "pending") (= owner_id run_id) (= parent "running") (= cancel 0))', [
            ("status = 'pending' AND EXISTS", "status = 'succeeded' AND EXISTS"),
            ("status = 'running' AND cancel_requested=0", "status = 'interrupted' AND cancel_requested=0"),
            ("status = 'running' AND cancel_requested=0", "status = 'running' AND cancel_requested=1")])]
    for name, extract, expected, faults in checks:
        prove(name, extract(source), expected, "unsat")
        for index, (old, new) in enumerate(faults, 1):
            if source.count(old) != 1:
                raise RuntimeError(f"ambiguous mutation for {name} {index}")
            prove(f"{name}.{index}", extract(source.replace(old, new)), expected, "sat")


if __name__ == "__main__":
    check()
