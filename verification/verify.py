"""Run the frozen checks from the repository root. No production edits."""
from pathlib import Path
import os
import shutil
import subprocess

BASE = "84eb9e7b7961cccb60ec67404af02893965d7491"
# Last committed KRun migration and helper additions. Keep Stage anchors
# and escape-hatch checks tied to BASE, including its original line numbers.
SOURCE_REV = "93142c9790ea88ef7483700537c499d520d7ba3c"
PIN = "d1006e14b02b3aa8ea2c4e7532eeeb6db1b41ede"
TOOLS = Path("build/dmoka-skills")
TLA = TOOLS / "skills/model-check-design/scripts"
BMC = TOOLS / "skills/bounded-model-check/scripts"
SPEC = "specs/tla/Stage.tla"


def run(*args, expect=None):
    out = subprocess.run(args, text=True, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT)
    print(out.stdout, end="", flush=True)
    out.check_returncode()
    if expect and expect not in out.stdout:
        raise SystemExit(f"Missing evidence: {expect}")
    return out.stdout


def check_sources():
    run("git", "diff", "--exit-code", SOURCE_REV, "--", "src/runner.k", "src/crypto.k")
    # The KRun import adds one line before the scheduler. The new helper
    # adds twenty lines immediately before const_time_eq.
    for path, start, shift in (("src/runner.k", 835, 1), ("src/crypto.k", 180, 20)):
        frozen = subprocess.check_output(["git", "show", f"{BASE}:{path}"])
        expected = frozen.splitlines(keepends=True)[start - 1:]
        current = Path(path).read_bytes().splitlines(keepends=True)[start - 1 + shift:]
        if not expected or current != expected:
            raise SystemExit(f"Frozen verification source changed in {path} from line {start}")


def prepare():
    if not (TOOLS / ".git").exists():
        run("git", "init", TOOLS)
        run("git", "-C", TOOLS, "fetch", "--depth=1", "https://github.com/dmoka/skills.git", PIN)
        run("git", "-C", TOOLS, "checkout", "--detach", PIN)
    if run("git", "-C", TOOLS, "rev-parse", "HEAD").strip() != PIN:
        raise SystemExit("Unexpected dmoka/skills version")
    run("git", "-C", TOOLS, "diff", "--exit-code", PIN, "--", "skills")
    check_sources()
    # The pinned setup script replaces mismatched jars. Keep its 1.7.4
    # installation private so it cannot overwrite a caller's TLC toolchain.
    os.environ["TLA2TOOLS_JAR"] = str(Path("build/tla2tools-1.7.4.jar").resolve())
    if Path("/opt/homebrew/opt/openjdk@21/bin/java").exists():
        os.environ.setdefault("JAVA", "/opt/homebrew/opt/openjdk@21/bin/java")
    bundled = Path.home() / ".kani/kani-0.68.0/bin"
    if not shutil.which("cbmc") and (bundled / "cbmc").is_file():
        os.environ["PATH"] = str(bundled) + os.pathsep + os.environ["PATH"]
    run("cbmc", "--version")
    run("k", "--version")
    run(TLA / "setup.sh", expect="READY")


def stage():
    run(TLA / "anchors.sh", SPEC, "--repo", ".", expect="ANCHORS OK")
    for size in ("Stage", "Larger"):
        config = f"specs/tla/{size}.cfg"
        run(TLA / "freeze.sh", "check", SPEC, "--config", config)
        run(TLA / "model-check-design.sh", SPEC, "--config", config, expect="VERDICT: PASS")
    mutations = [
        (28, "< Limit", "<= Limit", "StageLimit"),
        (27, "< Cap", "<= Cap", "JobLimit"),
        (65, 'THEN "cancelled"', 'THEN "pending"', "NoLateLaunch"),
        (61, '"failure"', '"missing"', "FailureSticks"),
    ]
    for line, old, new, rule in mutations:
        run(TLA / "able-to-fail.sh", SPEC, "--config", "specs/tla/Stage.cfg",
            "--line", str(line), "--from", old, "--to", new,
            expect=f"Invariant {rule} is violated.")
    run(TLA / "escape-hatches.sh", BASE, expect="escape hatches: 0")


def comparison():
    run(BMC / "freeze-rule.sh", "--check", "verification/bmc-rules.md", expect="FROZEN")
    run("python3", "bmc/extract.py")
    command = ["cbmc", "-I.bmc", "bmc/comparison.c", "--function", "harness", "--unwind", "33"]
    check = BMC / "bmc-run.sh"
    verdict = run(check, ".bmc/comparison.log", *command, expect="VERIFIED")
    if "covers 5/5 reached" not in verdict:
        raise SystemExit("Incomplete coverage")
    header = Path(".bmc/compare.h")
    original = header.read_bytes()
    line, = [i for i, text in enumerate(header.read_text().splitlines(), 1)
             if "diff_g =" in text and " | " in text]
    run(BMC / "plant-mutant.sh", header, str(line), " | ", " ^ ", "--",
        check, ".bmc/mutant.log", *command, expect="CAUGHT")
    if header.read_bytes() != original:
        raise SystemExit("Generated header was not restored")
    failures = [line for line in Path(".bmc/mutant.log").read_text().splitlines()
                if line.endswith(": FAILURE") and "cover:" not in line]
    if len(failures) != 1 or "R1: exact signature equality" not in failures[0]:
        raise SystemExit(f"Unexpected mutant failures: {failures}")
    run(BMC / "escape-hatches.sh", BASE, expect="0 new escape hatch")


if __name__ == "__main__":
    prepare()
    stage()
    comparison()
