"""Exhaustively verify build ownership, publication and recovery at both bounds."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASE = ROOT / "specs/tla"
JAR = Path(os.environ.get("TLA2TOOLS_JAR", ROOT / "build/tla2tools.jar")).resolve()
JAVA = os.environ.get("JAVA", "java")
MODEL = "BuildAdmission"
MUTANTS = (
    ("AllOrNothing", "jobs' = {}", 'jobs\' = {"compile"}'),
    ("UniqueOwner", 'run \\in {"empty", "failed"', 'run \\in {"running", "empty", "failed"'),
    ("NoLiveTakeover", 'live = {}\n    /\\ run\' = "interrupted"', 'TRUE\n    /\\ run\' = "interrupted"'),
    ("CancellationWins", 'IF cancel THEN {"cancelled"}', 'IF cancel THEN {"succeeded"}'),
    ("EventuallySettled", r" /\ WF_vars(Recover)", ""),
)


def mutate(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"mutation site changed for {old!r}")
    return source.replace(old, new)


def run_tlc(size, code, config, target=None):
    with tempfile.TemporaryDirectory(prefix="kact-admission-") as folder:
        path = Path(folder)
        (path / (MODEL + ".tla")).write_text(code)
        (path / (MODEL + ".cfg")).write_text(config)
        command = [JAVA, "-XX:+UseSerialGC", "-cp", str(JAR), "tlc2.TLC",
                   "-workers", "1", "-lncheck", "final", "-config", MODEL + ".cfg"]
        if target:
            command.append("-continue")
        proc = subprocess.run(command + [MODEL], cwd=path, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=240)
    log = proc.stdout
    totals = re.search(r"^([1-9][\d,]*) states generated, ([1-9][\d,]*) distinct states found, 0 states left on queue\.$", log, re.M)
    errors = set(re.findall(r"Invariant (\w+) is violated", log))
    temporal = "Temporal properties were violated" in log
    diagnostics = set(re.findall(r"^Error: (.+)$", log, re.M))
    if target is None:
        valid = proc.returncode == 0 and "Model checking completed. No error has been found." in log
        valid = valid and not errors and not temporal and "Error:" not in log
    elif target == "EventuallySettled":
        valid = proc.returncode == 13 and temporal and "counter-example" in log and "State 1:" in log and not errors
        valid = valid and all("Temporal properties were violated" in e or "counter-example" in e for e in diagnostics)
    else:
        valid = proc.returncode in (0, 12) and errors == {target} and not temporal and "behavior up to this point" in log and "State 1:" in log
        valid = valid and all(f"Invariant {target} is violated" in e or "behavior up to this point" in e for e in diagnostics)
    if not totals or "Finished in" not in log or not valid or any(s in log for s in ["Exception", "Deadlock reached", "OutOfMemory", "Assertion failed"]):
        raise RuntimeError(f"{size} {target} exit {proc.returncode}: {log[-1800:]}")
    print("TLC", size, target or "valid", totals[0], flush=True)


def check_models():
    code = (BASE / (MODEL + ".tla")).read_text()
    if hashlib.sha256(code.encode()).hexdigest() != "4e07cb6144394dc4d929a62c6b29a1d49857d5a781321ef0b6d7bc1ea2f8e240":
        raise RuntimeError("Review changes to the transition system and property mutations")
    for size, clients in (("base", "{1, 2, 3}"), ("large", "{1, 2, 3, 4}")):
        config = (BASE / f"{MODEL}.{size}.cfg").read_text()
        expected = f"SPECIFICATION Spec\nCONSTANT Clients = {clients}\n"
        expected += "".join(f"INVARIANT {name}\n" for name, _, _ in MUTANTS[:-1])
        expected += "PROPERTY EventuallySettled\n"
        if config != expected:
            raise RuntimeError("model size or obligations changed")
        run_tlc(size, code, config)
        for name, old, new in MUTANTS:
            run_tlc(size, mutate(code, old, new), config, name)


if __name__ == "__main__":
    check_models()
