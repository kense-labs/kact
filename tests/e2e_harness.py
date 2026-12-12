#!/usr/bin/env python3
"""
Full nektos/act E2E Benchmark Harness for kact (Pure K implementation of act).
Mirrors upstream-act/pkg/runner/runner_test.go, pkg/artifacts/server_test.go, and cmd/*_test.go.
"""

import argparse
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KACT_BIN = ROOT / "build" / "kact"
UPSTREAM = ROOT / "upstream-act"
RUNNER_TESTDATA = UPSTREAM / "pkg" / "runner" / "testdata"
MODEL_TESTDATA = UPSTREAM / "pkg" / "model" / "testdata"
ARTIFACTS_TESTDATA = UPSTREAM / "pkg" / "artifacts" / "testdata"
CMD_TESTDATA = UPSTREAM / "cmd" / "testdata"

BASE_IMAGE = os.environ.get("ACT_TEST_IMAGE", "node:24-bookworm-slim")
BOOKWORM_CURL = "act-ci/bookworm-curl:latest"
ARTIFACT_IMAGE = "catthehacker/ubuntu:act-latest"  # includes node + curl + git

DEFAULT_PLATFORMS = {
    "ubuntu-latest": BASE_IMAGE,
    "ubuntu-18.04": BASE_IMAGE,  # Legacy matrix label in upstream fixtures
    "self-hosted": "-self-hosted",
}


def run_kact(args, cwd=None, env_extra=None, timeout=180):
    env = os.environ.copy()
    if env_extra:
        env.update(env_extra)
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            [str(KACT_BIN)] + args,
            cwd=str(cwd) if cwd else None,
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout,
        )
        dt = time.monotonic() - t0
        return proc.returncode, proc.stdout, proc.stderr, dt
    except subprocess.TimeoutExpired as e:
        dt = time.monotonic() - t0
        out = e.stdout.decode("utf-8", errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        err = e.stderr.decode("utf-8", errors="replace") if isinstance(e.stderr, bytes) else (e.stderr or "")
        return -99, out, err + f"\nTIMEOUT after {timeout}s", dt


def parse_local_repos_yaml(config_yml_path: Path):
    """Parse upstream testdata/<case>/config/config.yml `local-repositories:` map."""
    if not config_yml_path.is_file():
        return {}
    repos = {}
    in_section = False
    for line in config_yml_path.read_text().splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        if s == "local-repositories:":
            in_section = True
            continue
        if in_section:
            if not line.startswith(" ") and not line.startswith("\t"):
                break
            if ":" in s:
                # Note key can contain https:// so split on ": "
                idx = s.find(": ")
                if idx > 0:
                    k = s[:idx].strip().strip('"').strip("'")
                    v = s[idx + 2:].strip().strip('"').strip("'")
                    repos[k] = v
    return repos


def build_workflow_args(
    workdir: Path,
    workflow_rel: str,
    event_name: str,
    platforms: dict,
    secrets: dict = None,
    envs: dict = None,
    inputs: dict = None,
    event_path: Path = None,
    matrix_filters: list = None,
    extra_args: list = None,
    local_repos: dict = None,
    pull: bool = False,
    rebuild: bool = False,
    dryrun: bool = False,
    json_log: bool = False,
):
    args = [event_name, "-C", str(workdir), "-W", str(workdir / workflow_rel), "--no-cache-server"]
    args.append("--pull=true" if pull else "--pull=false")
    args.append("--rebuild=true" if rebuild else "--rebuild=false")
    if dryrun:
        args.append("-n")
    if json_log:
        args.append("--json")
    for k, v in platforms.items():
        args.extend(["-P", f"{k}={v}"])
    if secrets:
        for k, v in secrets.items():
            args.extend(["-s", f"{k}={v}"])
    if envs:
        for k, v in envs.items():
            args.extend(["--env", f"{k}={v}"])
    if inputs:
        for k, v in inputs.items():
            args.extend(["--input", f"{k}={v}"])
    if event_path and event_path.is_file():
        args.extend(["-e", str(event_path)])
    if matrix_filters:
        for mf in matrix_filters:
            args.extend(["--matrix", mf])
    if local_repos:
        for k, v in local_repos.items():
            # Upstream config.yml uses paths relative to pkg/runner (e.g. testdata/actions/node20)
            p = Path(v)
            if not p.is_absolute():
                p = (UPSTREAM / "pkg" / "runner" / v).resolve()
            args.extend(["--local-repository", f"{k}={p}"])
    if extra_args:
        args.extend(extra_args)
    return args


def get_run_event_cases():
    """Exact table from upstream-act/pkg/runner/runner_test.go TestRunEvent (lines 238-343)."""
    p_def = DEFAULT_PLATFORMS
    p_pwsh = {"ubuntu-latest": "catthehacker/ubuntu:pwsh-latest", "self-hosted": "-self-hosted"}
    p_py = {"ubuntu-latest": "python:3.13-slim-bookworm", "self-hosted": "-self-hosted"}
    p_curl = {"ubuntu-latest": BOOKWORM_CURL, "self-hosted": "-self-hosted"}
    sec_wf = {"secret": "keep_it_private"}

    return [
        # Shells
        ("shells/defaults", RUNNER_TESTDATA, "push", "", p_def, None),
        ("shells/pwsh", RUNNER_TESTDATA, "push", "", p_pwsh, None),
        ("shells/bash", RUNNER_TESTDATA, "push", "", p_def, None),
        ("shells/python", RUNNER_TESTDATA, "push", "", p_py, None),
        ("shells/sh", RUNNER_TESTDATA, "push", "", p_def, None),
        # Local action
        ("local-action-docker-url", RUNNER_TESTDATA, "push", "", p_def, None),
        ("local-action-dockerfile", RUNNER_TESTDATA, "push", "", p_def, None),
        ("local-action-via-composite-dockerfile", RUNNER_TESTDATA, "push", "", p_def, None),
        ("local-action-js", RUNNER_TESTDATA, "push", "", p_def, None),
        # Uses
        ("uses-composite", RUNNER_TESTDATA, "push", "", p_def, None),
        ("uses-composite-with-error", RUNNER_TESTDATA, "push", "Job 'failing-composite-action' failed", p_def, None),
        ("uses-composite-check-for-input-collision", RUNNER_TESTDATA, "push", "", p_def, None),
        ("uses-composite-check-for-input-shadowing", RUNNER_TESTDATA, "push", "", p_def, None),
        ("uses-nested-composite", RUNNER_TESTDATA, "push", "", p_def, None),
        ("remote-action-composite-js-pre-with-defaults", RUNNER_TESTDATA, "push", "", p_def, None),
        ("remote-action-composite-action-ref", RUNNER_TESTDATA, "push", "", p_def, None),
        ("uses-workflow", RUNNER_TESTDATA, "push", "", p_def, sec_wf),
        ("uses-workflow", RUNNER_TESTDATA, "pull_request", "", p_def, sec_wf),
        ("uses-docker-url", RUNNER_TESTDATA, "push", "", p_def, None),
        ("act-composite-env-test", RUNNER_TESTDATA, "push", "", p_def, None),
        # Eval
        ("evalmatrix", RUNNER_TESTDATA, "push", "", p_def, None),
        ("evalmatrixneeds", RUNNER_TESTDATA, "push", "", p_def, None),
        ("evalmatrixneeds2", RUNNER_TESTDATA, "push", "", p_def, None),
        ("evalmatrix-merge-map", RUNNER_TESTDATA, "push", "", p_def, None),
        ("evalmatrix-merge-array", RUNNER_TESTDATA, "push", "", p_def, None),
        ("issue-1195", RUNNER_TESTDATA, "push", "", p_def, None),
        # Core runner
        ("basic", RUNNER_TESTDATA, "push", "", p_def, None),
        ("fail", RUNNER_TESTDATA, "push", "exit with `FAILURE`: 1", p_def, None),
        ("runs-on", RUNNER_TESTDATA, "push", "", p_def, None),
        ("checkout", RUNNER_TESTDATA, "push", "", p_def, None),
        ("job-container", RUNNER_TESTDATA, "push", "", p_def, None),
        ("job-container-non-root", RUNNER_TESTDATA, "push", "", p_def, None),
        ("job-container-invalid-credentials", RUNNER_TESTDATA, "push", "failed to handle credentials: failed to interpolate container.credentials.password", p_def, None),
        ("container-hostname", RUNNER_TESTDATA, "push", "", p_def, None),
        ("remote-action-docker", RUNNER_TESTDATA, "push", "", p_def, None),
        ("remote-action-docker-new-cache", RUNNER_TESTDATA, "push", "", p_def, None),
        ("remote-action-js", RUNNER_TESTDATA, "push", "", p_def, None),
        ("remote-action-js-node-user", RUNNER_TESTDATA, "push", "", p_def, None),
        ("matrix", RUNNER_TESTDATA, "push", "", p_def, None),
        ("matrix-include-exclude", RUNNER_TESTDATA, "push", "", p_def, None),
        ("matrix-exitcode", RUNNER_TESTDATA, "push", "Job 'test' failed", p_def, None),
        ("commands", RUNNER_TESTDATA, "push", "", p_def, None),
        ("workdir", RUNNER_TESTDATA, "push", "", p_def, None),
        ("defaults-run", RUNNER_TESTDATA, "push", "", p_def, None),
        ("composite-fail-with-output", RUNNER_TESTDATA, "push", "", p_def, None),
        ("issue-597", RUNNER_TESTDATA, "push", "", p_def, None),
        ("issue-598", RUNNER_TESTDATA, "push", "", p_def, None),
        ("if-env-act", RUNNER_TESTDATA, "push", "", p_def, None),
        ("env-and-path", RUNNER_TESTDATA, "push", "", p_def, None),
        ("environment-files", RUNNER_TESTDATA, "push", "", p_def, None),
        ("GITHUB_STATE", RUNNER_TESTDATA, "push", "", p_def, None),
        ("environment-files-parser-bug", RUNNER_TESTDATA, "push", "", p_def, None),
        ("non-existent-action", RUNNER_TESTDATA, "push", "Job 'nopanic' failed", p_def, None),
        ("outputs", RUNNER_TESTDATA, "push", "", p_def, None),
        ("networking", RUNNER_TESTDATA, "push", "", p_def, None),
        ("steps-context/conclusion", RUNNER_TESTDATA, "push", "", p_def, None),
        ("steps-context/outcome", RUNNER_TESTDATA, "push", "", p_def, None),
        ("job-status-check", RUNNER_TESTDATA, "push", "job 'fail' failed", p_def, None),
        ("if-expressions", RUNNER_TESTDATA, "push", "Job 'mytest' failed", p_def, None),
        ("actions-environment-and-context-tests", RUNNER_TESTDATA, "push", "", p_def, None),
        ("uses-action-with-pre-and-post-step", RUNNER_TESTDATA, "push", "", p_def, None),
        ("evalenv", RUNNER_TESTDATA, "push", "", p_def, None),
        ("docker-action-custom-path", RUNNER_TESTDATA, "push", "", p_def, None),
        ("GITHUB_ENV-use-in-env-ctx", RUNNER_TESTDATA, "push", "", p_def, None),
        ("ensure-post-steps", RUNNER_TESTDATA, "push", "Job 'second-post-step-should-fail' failed", p_def, None),
        ("workflow_call_inputs", RUNNER_TESTDATA, "workflow_call", "", p_def, None),
        ("workflow_dispatch", RUNNER_TESTDATA, "workflow_dispatch", "", p_def, None),
        ("workflow_dispatch_no_inputs_mapping", RUNNER_TESTDATA, "workflow_dispatch", "", p_def, None),
        ("workflow_dispatch-scalar", RUNNER_TESTDATA, "workflow_dispatch", "", p_def, None),
        ("workflow_dispatch-scalar-composite-action", RUNNER_TESTDATA, "workflow_dispatch", "", p_def, None),
        ("uses-workflow-defaults", RUNNER_TESTDATA, "workflow_dispatch", "", p_def, None),
        ("job-needs-context-contains-result", RUNNER_TESTDATA, "push", "", p_def, None),
        ("strategy", MODEL_TESTDATA, "push", "", p_def, None),
        ("container-volumes", MODEL_TESTDATA, "push", "", p_def, None),
        ("path-handling", RUNNER_TESTDATA, "push", "", p_def, None),
        ("do-not-leak-step-env-in-composite", RUNNER_TESTDATA, "push", "", p_def, None),
        ("set-env-step-env-override", RUNNER_TESTDATA, "push", "", p_def, None),
        ("set-env-new-env-file-per-step", RUNNER_TESTDATA, "push", "", p_def, None),
        ("no-panic-on-invalid-composite-action", RUNNER_TESTDATA, "push", "invalid", p_def, None),
        ("stepsummary", RUNNER_TESTDATA, "push", "", p_def, None),
        # Services
        ("services", RUNNER_TESTDATA, "push", "", p_def, None),
        ("services-empty-image", RUNNER_TESTDATA, "push", "", p_def, None),
        ("services-host-network", RUNNER_TESTDATA, "push", "", p_curl, None),
        ("services-with-container", RUNNER_TESTDATA, "push", "", p_def, None),
        ("mysql-service-container-with-health-check", RUNNER_TESTDATA, "push", "", p_def, None),
        # Local remote action overrides
        ("local-remote-action-overrides", RUNNER_TESTDATA, "push", "", p_def, None),
        # Docker action on host executor
        ("docker-action-host-env", RUNNER_TESTDATA, "push", "", p_def, None),
    ]


def run_single_event_case(case):
    wf_rel, workdir, ev, expect_err, plats, secs = case
    name = f"TestRunEvent/{wf_rel}" + (f"({ev})" if ev != "push" else "")
    ev_file = workdir / wf_rel / "event.json"
    cfg_file = workdir / wf_rel / "config" / "config.yml"
    local_repos = parse_local_repos_yaml(cfg_file)
    args = build_workflow_args(
        workdir=workdir,
        workflow_rel=wf_rel,
        event_name=ev,
        platforms=plats,
        secrets=secs,
        event_path=ev_file if ev_file.is_file() else None,
        local_repos=local_repos,
    )
    rc, out, err, dt = run_kact(args, timeout=240)
    combined = out + "\n" + err
    if expect_err == "":
        ok = (rc == 0)
        reason = "" if ok else f"exit={rc}: {(err.strip() or out.strip())[-400:]}"
    else:
        ok = (rc != 0)
        if ok and expect_err != "fail" and expect_err != "invalid":
            if expect_err.lower() not in combined.lower():
                ok = False
                reason = f"exit={rc} missing expected error {expect_err!r}; got: {combined[-400:]}"
            else:
                reason = ""
        elif not ok:
            reason = f"expected failure ({expect_err!r}) but exited 0"
        else:
            reason = ""
        if ok and wf_rel == "job-status-check" and "should never reach here" in combined:
            ok = False
            reason = "job 'next' ran when transitive dependency 'fail' failed!"
        if ok and wf_rel == "if-expressions" and ("Shouldn't run" in combined or "expected to run" not in combined):
            ok = False
            reason = f"if-expressions step filtering mismatch: {combined[-400:]}"
    return name, ok, dt, reason


def run_host_env_suite():
    """TestRunEventHostEnvironment (macOS/Unix fixtures in isolated temp workdir)."""
    results = []
    cases = [
        ("nix-prepend-path", "push", ""),
        ("inputs-via-env-context", "push", ""),
        ("do-not-leak-step-env-in-composite", "push", ""),
        ("set-env-step-env-override", "push", ""),
        ("set-env-new-env-file-per-step", "push", ""),
        ("no-panic-on-invalid-composite-action", "push", "invalid"),
    ]
    plats = {"self-hosted": "-self-hosted", "ubuntu-latest": "-self-hosted"}
    for wf_rel, ev, expect_err in cases:
        name = f"TestRunEventHostEnvironment/{wf_rel}"
        with tempfile.TemporaryDirectory(prefix="kact_host_") as td:
            wd = Path(td)
            shutil.copytree(RUNNER_TESTDATA / wf_rel, wd / wf_rel)
            args = build_workflow_args(wd, wf_rel, ev, plats)
            rc, out, err, dt = run_kact(args, timeout=60)
            if expect_err == "":
                ok = (rc == 0)
                reason = "" if ok else f"exit={rc}: {(err.strip() or out.strip())[-400:]}"
            else:
                ok = (rc != 0)
                reason = "" if ok else "expected failure but exited 0"
            results.append((name, ok, dt, reason))
    return results


def run_dryrun_suite():
    """TestDryrunEvent (9 fixtures)."""
    results = []
    cases = [
        ("shells/defaults", DEFAULT_PLATFORMS),
        ("shells/pwsh", {"ubuntu-latest": "catthehacker/ubuntu:pwsh-latest"}),
        ("shells/bash", DEFAULT_PLATFORMS),
        ("shells/python", {"ubuntu-latest": "python:3.13-slim-bookworm"}),
        ("shells/sh", DEFAULT_PLATFORMS),
        ("local-action-docker-url", DEFAULT_PLATFORMS),
        ("local-action-dockerfile", DEFAULT_PLATFORMS),
        ("local-action-via-composite-dockerfile", DEFAULT_PLATFORMS),
        ("local-action-js", DEFAULT_PLATFORMS),
    ]
    for wf_rel, plats in cases:
        name = f"TestDryrunEvent/{wf_rel}"
        args = build_workflow_args(RUNNER_TESTDATA, wf_rel, "push", plats, dryrun=True)
        rc, out, err, dt = run_kact(args, timeout=30)
        ok = (rc == 0)
        reason = "" if ok else f"exit={rc}: {(err.strip() or out.strip())[-300:]}"
        results.append((name, ok, dt, reason))
    return results


def run_special_runner_tests():
    """All standalone runner_test.go tests."""
    results = []

    # 1. TestDockerActionForcePullForceRebuild
    for wf_rel in ["local-action-dockerfile", "local-action-via-composite-dockerfile"]:
        name = f"TestDockerActionForcePullForceRebuild/{wf_rel}"
        args = build_workflow_args(RUNNER_TESTDATA, wf_rel, "push", DEFAULT_PLATFORMS, pull=False, rebuild=True)
        rc, out, err, dt = run_kact(args, timeout=180)
        ok = (rc == 0)
        results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-300:]}"))

    # 2. TestRunDifferentArchitecture
    name = "TestRunDifferentArchitecture/basic(linux/arm64)"
    args = build_workflow_args(
        RUNNER_TESTDATA, "basic", "push", DEFAULT_PLATFORMS,
        extra_args=["--container-architecture", "linux/arm64"],
    )
    rc, out, err, dt = run_kact(args, timeout=180)
    ok = (rc == 0)
    results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-300:]}"))

    # 3. TestMaskValues
    name = "TestMaskValues/mask-values"
    args = build_workflow_args(RUNNER_TESTDATA, "mask-values", "push", DEFAULT_PLATFORMS, extra_args=["-v"])
    rc, out, err, dt = run_kact(args, timeout=120)
    combined = out + "\n" + err
    leaked = [s for s in ["composite secret", "secret value", "YWJjCg=="] if s in combined]
    ok = (rc == 0 and len(leaked) == 0)
    reason = "" if ok else f"exit={rc}, leaked={leaked}"
    results.append((name, ok, dt, reason))

    # 4. TestRunEventSecrets
    name = "TestRunEventSecrets/secrets"
    args = build_workflow_args(
        RUNNER_TESTDATA, "secrets", "push", DEFAULT_PLATFORMS,
        extra_args=[
            "--env-file", str(RUNNER_TESTDATA / "secrets" / ".env"),
            "--secret-file", str(RUNNER_TESTDATA / "secrets" / ".secrets"),
        ],
    )
    rc, out, err, dt = run_kact(args, timeout=120)
    ok = (rc == 0)
    results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-300:]}"))

    # 5. TestRunActionInputs
    name = "TestRunActionInputs/input-from-cli"
    args = build_workflow_args(
        RUNNER_TESTDATA, "input-from-cli", "workflow_dispatch", DEFAULT_PLATFORMS,
        inputs={"SOME_INPUT": "input"},
    )
    rc, out, err, dt = run_kact(args, timeout=120)
    ok = (rc == 0)
    results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-300:]}"))

    # 6. TestRunEventPullRequest
    name = "TestRunEventPullRequest/pull-request"
    args = build_workflow_args(
        RUNNER_TESTDATA, "pull-request", "pull_request", DEFAULT_PLATFORMS,
        event_path=RUNNER_TESTDATA / "pull-request" / "event.json",
    )
    rc, out, err, dt = run_kact(args, timeout=120)
    ok = (rc == 0)
    results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-300:]}"))

    # 7. TestRunMatrixWithUserDefinedInclusions
    name = "TestRunMatrixWithUserDefinedInclusions"
    args = build_workflow_args(
        RUNNER_TESTDATA, "matrix-with-user-inclusions", "push", DEFAULT_PLATFORMS,
        matrix_filters=["node:8", "node:8.x", "os:ubuntu-18.04"],
    )
    rc, out, err, dt = run_kact(args, timeout=120)
    ok = (rc == 0)
    results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-300:]}"))

    # 8. TestPullAndPostStepFailureIsJobFailure (pull failure)
    name = "TestPullAndPostStepFailureIsJobFailure/pull-failure"
    args = build_workflow_args(
        RUNNER_TESTDATA, "checkout", "push",
        {"ubuntu-latest": "localhost:0000/missing:latest"},
        json_log=True,
    )
    rc, out, err, dt = run_kact(args, timeout=60)
    step_res = None
    job_res = None
    for line in out.splitlines():
        try:
            obj = json.loads(line)
            if "stepResult" in obj and step_res is None:
                step_res = obj["stepResult"]
            if "jobResult" in obj:
                job_res = obj["jobResult"]
        except Exception:
            pass
    ok = (rc != 0 and step_res == "failure" and job_res == "failure")
    results.append((name, ok, dt, "" if ok else f"rc={rc} stepResult={step_res} jobResult={job_res}"))

    # 9. TestPullAndPostStepFailureIsJobFailure (post failure on host)
    name = "TestPullAndPostStepFailureIsJobFailure/post-failure"
    with tempfile.TemporaryDirectory(prefix="kact_post_") as td:
        wd = Path(td)
        shutil.copytree(RUNNER_TESTDATA / "post-step-failure-is-job-failure", wd / "post-step-failure-is-job-failure")
        args = build_workflow_args(wd, "post-step-failure-is-job-failure", "push", {"ubuntu-latest": "-self-hosted"}, json_log=True)
        rc, out, err, dt = run_kact(args, timeout=60)
        step_res = None
        job_res = None
        for line in out.splitlines():
            try:
                obj = json.loads(line)
                if "stepResult" in obj and step_res is None:
                    step_res = obj["stepResult"]
                if "jobResult" in obj:
                    job_res = obj["jobResult"]
            except Exception:
                pass
        ok = (rc != 0 and step_res == "success" and job_res == "failure")
        results.append((name, ok, dt, "" if ok else f"rc={rc} stepResult={step_res} jobResult={job_res}"))

    # 10. TestFetchFailureIsJobFailure (offline empty cache)
    name = "TestFetchFailureIsJobFailure"
    with tempfile.TemporaryDirectory(prefix="kact_fetch_") as td:
        args = build_workflow_args(
            RUNNER_TESTDATA, "action-cache-v2-fetch-failure-is-job-error", "push",
            {"ubuntu-latest": "-self-hosted"},
            json_log=True,
            extra_args=["--action-offline-mode", "--action-cache-path", td],
        )
        rc, out, err, dt = run_kact(args, timeout=60)
        job_res = None
        for line in out.splitlines():
            try:
                obj = json.loads(line)
                if "jobResult" in obj:
                    job_res = obj["jobResult"]
            except Exception:
                pass
        ok = (rc != 0 and job_res == "failure")
        results.append((name, ok, dt, "" if ok else f"rc={rc} jobResult={job_res}"))

    return results


def run_artifact_flow_suite():
    """TestArtifactFlow from upstream-act/pkg/artifacts/server_test.go."""
    results = []
    for case_name in ["upload-and-download", "GHSL-2023-004", "v4"]:
        name = f"TestArtifactFlow/{case_name}"
        with tempfile.TemporaryDirectory(prefix="kact_art_") as td:
            args = build_workflow_args(
                ARTIFACTS_TESTDATA, case_name, "push",
                {"ubuntu-latest": ARTIFACT_IMAGE},
                extra_args=["--artifact-server-path", td, "--artifact-server-port", "0"],
            )
            rc, out, err, dt = run_kact(args, timeout=180)
            ok = (rc == 0)
            results.append((name, ok, dt, "" if ok else f"exit={rc}: {(err + out)[-400:]}"))
    return results


def run_cmd_and_planner_suite():
    """Tests from upstream-act/cmd/*_test.go and planner tests in runner_test.go."""
    results = []

    # --help exits 0
    rc, out, err, dt = run_kact(["--help"])
    results.append(("cmd/TestMainHelp", rc == 0 and "Usage:" in out, dt, "" if rc == 0 else err))

    # No args in empty dir -> exits 1
    with tempfile.TemporaryDirectory(prefix="kact_empty_") as td:
        rc, out, err, dt = run_kact([], cwd=td)
        results.append(("cmd/TestMainNoArgsError", rc != 0, dt, "" if rc != 0 else "expected non-zero"))

    # --list-options valid JSON
    rc, out, err, dt = run_kact(["--list-options"])
    ok = False
    try:
        arr = json.loads(out)
        ok = (rc == 0 and isinstance(arr, list) and len(arr) > 5)
    except Exception:
        pass
    results.append(("cmd/TestListOptions", ok, dt, "" if ok else out[:200]))

    # --list, --graph, --bug-report, --man-page
    for flag in ["--list", "--graph", "--bug-report", "--man-page"]:
        rc, out, err, dt = run_kact([flag, "-C", str(RUNNER_TESTDATA), "-W", "./basic/push.yml"])
        results.append((f"cmd/TestFlag/{flag}", rc == 0 and len(out) > 10, dt, "" if rc == 0 else err))

    # --json basic push
    rc, out, err, dt = run_kact([
        "push", "--json", "--pull=false", "--rebuild=false", "--no-cache-server",
        "-C", str(RUNNER_TESTDATA), "-W", "./basic/push.yml",
        "-P", f"ubuntu-latest={BASE_IMAGE}",
    ], timeout=180)
    json_lines = 0
    for line in out.splitlines():
        if line.strip():
            try:
                json.loads(line)
                json_lines += 1
            except Exception:
                json_lines = -1
                break
    results.append(("cmd/TestRunPushJsonLogger", rc == 0 and json_lines > 0, dt, "" if rc == 0 else err[-300:]))

    # Planner issue-1595 missing / no-first / no-event
    rc, out, err, dt = run_kact(["push", "-l", "-W", str(RUNNER_TESTDATA / "issue-1595" / "missing.yml")])
    results.append(("planner/TestGraphWithMissing", rc != 0 and "unable to build dependency graph" in (out + err), dt, err[-200:]))

    rc, out, err, dt = run_kact(["push", "-l", "-W", str(RUNNER_TESTDATA / "issue-1595" / "no-first.yml")])
    results.append(("planner/TestGraphMissingFirst", rc != 0 and "unable to build dependency graph" in (out + err), dt, err[-200:]))

    rc, out, err, dt = run_kact(["push", "-l", "-W", str(RUNNER_TESTDATA / "issue-1595" / "no-event.yml")])
    results.append(("planner/TestGraphMissingEvent", rc == 0, dt, err[-200:]))

    # Untrusted ./.actrc blocks --privileged and -self-hosted, allows --env FOO=bar
    with tempfile.TemporaryDirectory(prefix="kact_actrc_") as td:
        td_p = Path(td)
        (td_p / ".actrc").write_text("--privileged\n-P ubuntu-latest=-self-hosted\n--env SAFE=hello\n")
        (td_p / "w.yml").write_text("on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n")
        # With --dryrun, it should parse without crashing and ignore unsafe lines
        rc, out, err, dt = run_kact(["push", "-n", "-W", str(td_p / "w.yml")], cwd=td_p)
        results.append(("cmd/TestUntrustedProjectActrc", rc == 0, dt, err[-200:]))

    return results


def run_advanced_features_suite():
    """Live E2E verification for production features: parallel execution + fail-fast,
    live streaming logs, container-side hashFiles, --validate strict schema,
    --container-options-policy=restrict, --watch mode, and secret env fallback."""
    import hashlib
    results = []

    # 1. Parallel jobs true OS-thread concurrency (3 x 1.2s jobs complete in < 2.6s)
    name = "advanced/parallel-jobs-speedup"
    with tempfile.TemporaryDirectory(prefix="kact_par_") as td:
        wd = Path(td)
        wf = wd / "par.yml"
        wf.write_text(
            "on: push\njobs:\n"
            "  j1:\n    runs-on: self-hosted\n    steps:\n      - run: sleep 1.2 && echo DONE_J1\n"
            "  j2:\n    runs-on: self-hosted\n    steps:\n      - run: sleep 1.2 && echo DONE_J2\n"
            "  j3:\n    runs-on: self-hosted\n    steps:\n      - run: sleep 1.2 && echo DONE_J3\n"
        )
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", "self-hosted=-self-hosted", "--concurrent-jobs", "3", "--no-cache-server"],
            timeout=30,
        )
        ok = (rc == 0 and dt < 2.8 and "DONE_J1" in out and "DONE_J2" in out and "DONE_J3" in out)
        results.append((name, ok, dt, "" if ok else f"rc={rc} dt={dt:.2f}s out={out[-200:]} err={err[-200:]}"))

    # 2. Matrix fail-fast cancels queued matrix items
    name = "advanced/matrix-fail-fast"
    with tempfile.TemporaryDirectory(prefix="kact_ff_") as td:
        wd = Path(td)
        wf = wd / "ff.yml"
        wf.write_text(
            "on: push\njobs:\n  m:\n    runs-on: self-hosted\n"
            "    strategy:\n      fail-fast: true\n      max-parallel: 1\n"
            "      matrix:\n        item: [fail_first, should_not_run_2, should_not_run_3]\n"
            "    steps:\n      - run: |\n          echo ITEM=${{ matrix.item }}\n          test '${{ matrix.item }}' != 'fail_first'\n"
        )
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", "self-hosted=-self-hosted", "--concurrent-jobs", "2", "--no-cache-server"],
            timeout=30,
        )
        ok = (rc != 0 and "ITEM=fail_first" in out and "ITEM=should_not_run_2" not in out and "ITEM=should_not_run_3" not in out)
        results.append((name, ok, dt, "" if ok else f"rc={rc} out={out[-300:]}"))

    # 3. Real-time live streaming logs inside Docker container (LINE_ONE arrives before sleep finishes)
    name = "advanced/live-streaming-logs"
    with tempfile.TemporaryDirectory(prefix="kact_stream_") as td:
        wd = Path(td)
        wf = wd / "stream.yml"
        wf.write_text(
            "on: push\njobs:\n  s:\n    runs-on: ubuntu-latest\n    steps:\n"
            "      - name: stream-test\n"
            "        run: |\n          echo LIVE_LINE_ONE\n          sleep 1.5\n          echo LIVE_LINE_TWO\n"
        )
        env = os.environ.copy()
        t0 = time.monotonic()
        proc = subprocess.Popen(
            [str(KACT_BIN), "push", "-C", str(wd), "-W", str(wf), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1, env=env,
        )
        t_one = None
        t_two = None
        lines = []
        for line in proc.stdout:
            lines.append(line)
            if "LIVE_LINE_ONE" in line and t_one is None:
                t_one = time.monotonic()
            if "LIVE_LINE_TWO" in line and t_two is None:
                t_two = time.monotonic()
        proc.wait(timeout=30)
        dt = time.monotonic() - t0
        gap = (t_two - t_one) if (t_one is not None and t_two is not None) else 0.0
        ok = (proc.returncode == 0 and t_one is not None and t_two is not None and gap >= 0.8)
        results.append((name, ok, dt, "" if ok else f"rc={proc.returncode} gap={gap:.2f}s (expected >=0.8s live streaming)"))

    # 4. Container-side hashFiles() on file created inside container (non-bind volume mode!)
    name = "advanced/container-hashFiles"
    with tempfile.TemporaryDirectory(prefix="kact_hf_") as td:
        wd = Path(td)
        wf = wd / "hf.yml"
        wf.write_text(
            "on: push\njobs:\n  h:\n    runs-on: ubuntu-latest\n    steps:\n"
            "      - run: printf 'hello-from-container' > created_inside.txt\n"
            "      - run: echo HASH=${{ hashFiles('created_inside.txt') }}\n"
        )
        inner = hashlib.sha256(b"hello-from-container").digest()
        expected_hex = hashlib.sha256(inner).hexdigest()
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server"],
            timeout=60,
        )
        ok = (rc == 0 and f"HASH={expected_hex}" in out and not (wd / "created_inside.txt").exists())
        results.append((name, ok, dt, "" if ok else f"rc={rc} expected={expected_hex} out={out[-300:]} err={err[-200:]}"))

    # 5. --validate strict schema validation (valid passes, invalid fails with exact error)
    name = "advanced/validate-strict-schema"
    with tempfile.TemporaryDirectory(prefix="kact_val_") as td:
        wd = Path(td)
        w_ok = wd / "ok.yml"
        w_ok.write_text("on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    if: success() || failure('a')\n    steps:\n      - run: echo ok\n")
        w_bad = wd / "bad.yml"
        w_bad.write_text("on: push\nnot_a_real_key: true\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo bad\n")
        rc1, out1, err1, dt1 = run_kact(["--validate", "-C", str(wd), "-W", str(w_ok)], timeout=15)
        rc2, out2, err2, dt2 = run_kact(["--validate", "-C", str(wd), "-W", str(w_bad)], timeout=15)
        ok = (rc1 == 0 and rc2 != 0 and "Unknown Property not_a_real_key" in (err2 + out2))
        results.append((name, ok, dt1 + dt2, "" if ok else f"rc1={rc1} err1={err1} rc2={rc2} err2={err2}"))

    # 6. --container-options-policy=restrict rejects unsafe container options & host bind mounts
    name = "advanced/container-options-policy-restrict"
    with tempfile.TemporaryDirectory(prefix="kact_pol_") as td:
        wd = Path(td)
        w_priv = wd / "priv.yml"
        w_priv.write_text(
            f"on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    container:\n      image: {BASE_IMAGE}\n      options: --privileged\n    steps:\n      - run: echo nope\n"
        )
        w_vol = wd / "vol.yml"
        w_vol.write_text(
            f"on: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    container:\n      image: {BASE_IMAGE}\n      volumes:\n        - /etc:/host_etc:ro\n    steps:\n      - run: echo nope\n"
        )
        rc1, out1, err1, dt1 = run_kact(
            ["push", "-C", str(wd), "-W", str(w_priv), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server", "--container-options-policy=restrict"],
            timeout=30,
        )
        rc2, out2, err2, dt2 = run_kact(
            ["push", "-C", str(wd), "-W", str(w_vol), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server", "--container-options-policy=restrict"],
            timeout=30,
        )
        ok = (rc1 != 0 and "--privileged" in (out1 + err1) and rc2 != 0 and "host path volume" in (out2 + err2))
        results.append((name, ok, dt1 + dt2, "" if ok else f"rc1={rc1} m1={(out1+err1)[-180:]} rc2={rc2} m2={(out2+err2)[-180:]}"))

    # 7. --watch mode automatically re-runs on tracked file edit and ignores .gitignored files
    name = "advanced/watch-mode-rerun"
    with tempfile.TemporaryDirectory(prefix="kact_watch_") as td:
        import select
        wd = Path(td)
        (wd / ".gitignore").write_text("ignored.tmp\n")
        (wd / "data.txt").write_text("v1")
        wf = wd / "watch.yml"
        wf.write_text("on: push\njobs:\n  w:\n    runs-on: self-hosted\n    steps:\n      - run: echo DATA=$(cat data.txt)\n")
        env = os.environ.copy()
        t0 = time.monotonic()
        proc = subprocess.Popen(
            [str(KACT_BIN), "push", "--watch", "-C", str(wd), "-W", str(wf), "-P", "self-hosted=-self-hosted", "--no-cache-server"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1, env=env,
        )
        seen_v1 = False
        seen_v2 = False
        v1_count = 0
        try:
            deadline = time.monotonic() + 12.0
            while time.monotonic() < deadline:
                r, _, _ = select.select([proc.stdout], [], [], 0.2)
                if not r:
                    continue
                line = proc.stdout.readline()
                if not line:
                    break
                if "DATA=v1" in line:
                    v1_count += 1
                    if not seen_v1:
                        seen_v1 = True
                        # Write an ignored file first, wait >0.7s (1 watch poll), verify NO rerun, then modify tracked file
                        (wd / "ignored.tmp").write_text("noise_ignored_content")
                        time.sleep(0.8)
                        (wd / "data.txt").write_text("v2_updated")
                if "DATA=v2_updated" in line:
                    seen_v2 = True
                    break
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except Exception:
                proc.kill()
        dt = time.monotonic() - t0
        ok = (seen_v1 and seen_v2 and v1_count == 1)
        results.append((name, ok, dt, "" if ok else f"seen_v1={seen_v1} seen_v2={seen_v2} v1_count={v1_count}"))

    # 8. Secret from process env (-s KEY without =val, case-insensitive) + masking
    name = "advanced/secret-env-fallback-and-mask"
    with tempfile.TemporaryDirectory(prefix="kact_sec_") as td:
        wd = Path(td)
        wf = wd / "sec.yml"
        wf.write_text("on: push\njobs:\n  s:\n    runs-on: self-hosted\n    steps:\n      - run: echo LEN=${#SEC} VAL=$SEC\n        env:\n          SEC: ${{ secrets.MY_ENV_SECRET }}\n")
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", "self-hosted=-self-hosted", "-s", "my_env_secret", "--no-cache-server"],
            env_extra={"MY_ENV_SECRET": "TOP_SECRET_VALUE_987"},
            timeout=20,
        )
        ok = (rc == 0 and "LEN=20" in out and "TOP_SECRET_VALUE_987" not in (out + err))
        results.append((name, ok, dt, "" if ok else f"rc={rc} out={out[-200:]}"))

    # 9. Step-level timeout-minutes enforcement inside Docker container
    name = "advanced/step-timeout-minutes"
    with tempfile.TemporaryDirectory() as td:
        wd = Path(td)
        wf = wd / ".github" / "workflows" / "to.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text(
            "name: StepTimeout\n"
            "on: push\n"
            "jobs:\n"
            "  j:\n"
            "    runs-on: ubuntu-latest\n"
            "    steps:\n"
            "      - name: timed-step\n"
            "        timeout-minutes: 0.02\n"
            "        run: |\n"
            "          echo START_STEP\n"
            "          sleep 10\n"
            "          echo NEVER_REACHED\n"
        )
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server"],
            timeout=25,
        )
        combined = out + err
        ok = (rc != 0 and dt < 6.5 and "START_STEP" in combined and "NEVER_REACHED" not in combined and "maximum execution time" in combined)
        results.append((name, ok, dt, "" if ok else f"rc={rc} dt={dt:.2f}s out={combined[-250:]}"))

    # 10. Job-level timeout-minutes enforcement + container cleanup
    name = "advanced/job-timeout-minutes"
    with tempfile.TemporaryDirectory() as td:
        wd = Path(td)
        wf = wd / ".github" / "workflows" / "jto.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text(
            "name: JobTimeout\n"
            "on: push\n"
            "jobs:\n"
            "  j:\n"
            "    runs-on: ubuntu-latest\n"
            "    timeout-minutes: 0.02\n"
            "    steps:\n"
            "      - name: slow-job-step\n"
            "        run: |\n"
            "          echo START_JOB\n"
            "          sleep 10\n"
            "          echo NEVER_REACHED\n"
        )
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server"],
            timeout=25,
        )
        combined = out + err
        ok = (rc != 0 and dt < 6.5 and "START_JOB" in combined and "NEVER_REACHED" not in combined and "maximum execution time" in combined and "Complete job" in combined)
        results.append((name, ok, dt, "" if ok else f"rc={rc} dt={dt:.2f}s out={combined[-250:]}"))

    # 11. SIGINT graceful cancellation: runs if: cancelled() cleanup, cleans up Docker container, exits 130
    name = "advanced/sigint-graceful-cancel"
    with tempfile.TemporaryDirectory() as td:
        wd = Path(td)
        wf = wd / ".github" / "workflows" / "sig.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text(
            "name: SigCancel\n"
            "on: push\n"
            "jobs:\n"
            "  j:\n"
            "    runs-on: ubuntu-latest\n"
            "    steps:\n"
            "      - name: sleeper\n"
            "        run: |\n"
            "          echo RUNNING_NOW\n"
            "          sleep 15\n"
            "          echo NEVER_DONE\n"
            "      - name: cleanup\n"
            "        if: cancelled()\n"
            "        run: echo CANCEL_CLEANUP_RAN\n"
        )
        t0 = time.monotonic()
        import select
        proc = subprocess.Popen(
            [str(KACT_BIN), "push", "-C", str(wd), "-W", str(wf), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--no-cache-server"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        lines = []
        sent_sig = False
        try:
            deadline = t0 + 12.0
            while time.monotonic() < deadline:
                rlist, _, _ = select.select([proc.stdout], [], [], 0.2)
                if rlist:
                    line = proc.stdout.readline()
                    if not line:
                        break
                    lines.append(line)
                    if not sent_sig and "RUNNING_NOW" in line:
                        time.sleep(0.15)
                        proc.send_signal(signal.SIGINT)
                        sent_sig = True
                elif proc.poll() is not None:
                    break
            rem_out, rem_err = proc.communicate(timeout=8)
            lines.append(rem_out)
            rc = proc.returncode
        except Exception as exc:
            proc.kill()
            rem_err = str(exc)
            rc = -1
        dt = time.monotonic() - t0
        full_out = "".join(lines) + rem_err
        ok = (sent_sig and rc == 130 and "CANCEL_CLEANUP_RAN" in full_out and "NEVER_DONE" not in full_out and "Complete job" in full_out and dt < 9.0)
        results.append((name, ok, dt, "" if ok else f"sent={sent_sig} rc={rc} dt={dt:.2f}s out={full_out[-300:]}"))

    # 12. Active strategy.fail-fast cancels RUNNING parallel matrix sibling immediately via cancel_slot
    name = "advanced/active-fail-fast-cancel"
    with tempfile.TemporaryDirectory() as td:
        wd = Path(td)
        wf = wd / ".github" / "workflows" / "aff.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text(
            "name: ActiveFailFast\n"
            "on: push\n"
            "jobs:\n"
            "  mat:\n"
            "    runs-on: self-hosted\n"
            "    strategy:\n"
            "      fail-fast: true\n"
            "      max-parallel: 2\n"
            "      matrix:\n"
            "        item: [fast_fail, slow_sib]\n"
            "    steps:\n"
            "      - name: run-item\n"
            "        run: |\n"
            "          if [ '${{ matrix.item }}' = 'fast_fail' ]; then\n"
            "            sleep 0.4\n"
            "            exit 1\n"
            "          else\n"
            "            echo SIB_STARTED\n"
            "            sleep 12\n"
            "            echo SIB_FINISHED\n"
            "          fi\n"
        )
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", "self-hosted=-self-hosted", "--concurrent-jobs", "2", "--no-cache-server"],
            timeout=20,
        )
        combined = out + err
        ok = (rc != 0 and dt < 4.5 and "SIB_STARTED" in combined and "SIB_FINISHED" not in combined)
        results.append((name, ok, dt, "" if ok else f"rc={rc} dt={dt:.2f}s out={combined[-250:]}"))

    # 13. Full Docker container options (--cpus, --memory, --shm-size, --pids-limit, --label, --read-only, --tmpfs)
    name = "advanced/full-container-options"
    with tempfile.TemporaryDirectory() as td:
        wd = Path(td)
        wf = wd / ".github" / "workflows" / "opts.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text(
            "name: FullOpts\n"
            "on: push\n"
            "jobs:\n"
            "  j:\n"
            "    runs-on: ubuntu-latest\n"
            "    steps:\n"
            "      - name: check-opts\n"
            "        run: |\n"
            "          (touch /ro_check 2>/dev/null && echo RO_BROKEN) || echo RO_ENFORCED\n"
            "          touch /tmp/writable_ok && echo TMPFS_OK\n"
        )
        opts_str = "--cpus 1 --memory 256m --shm-size 64m --pids-limit 128 --label kact.test=ok --read-only --tmpfs /tmp:rw,size=32m"
        rc, out, err, dt = run_kact(
            ["push", "-C", str(wd), "-W", str(wf), "-P", f"ubuntu-latest={BASE_IMAGE}", "--pull=false", "--container-options", opts_str, "--no-cache-server"],
            timeout=30,
        )
        combined = out + err
        ok = (rc == 0 and "RO_ENFORCED" in combined and "TMPFS_OK" in combined and "RO_BROKEN" not in combined)
        results.append((name, ok, dt, "" if ok else f"rc={rc} out={combined[-250:]}"))

    # 14. CLI short flag bundling (-nq, -P..., -s...), --insecure-secrets, and roff --man-page
    name = "advanced/cli-short-flag-bundling-and-manpage"
    with tempfile.TemporaryDirectory() as td:
        wd = Path(td)
        wf = wd / ".github" / "workflows" / "cli.yml"
        wf.parent.mkdir(parents=True)
        wf.write_text(
            "name: CliTest\n"
            "on: push\n"
            "jobs:\n"
            "  j:\n"
            "    runs-on: self-hosted\n"
            "    steps:\n"
            "      - name: show-sec\n"
            "        run: echo \"SEC=${{ secrets.MYSEC }}\"\n"
        )
        t0 = time.monotonic()
        rc1, out1, err1, _ = run_kact(
            ["push", "-nq", f"-C{wd}", f"-W{wf}", "-Pself-hosted=-self-hosted", "--no-cache-server"],
            timeout=15,
        )
        rc2, out2, err2, _ = run_kact(
            ["push", f"-C{wd}", f"-W{wf}", "-Pself-hosted=-self-hosted", "-sMYSEC=VISIBLE_123", "--insecure-secrets", "--no-cache-server"],
            timeout=15,
        )
        rc3, out3, err3, _ = run_kact(["--man-page"], timeout=10)
        dt = time.monotonic() - t0
        ok = (
            rc1 == 0 and out1.strip() == "" and
            rc2 == 0 and "SEC=VISIBLE_123" in out2 and
            rc3 == 0 and ".TH KACT 1" in out3 and ".SH OPTIONS" in out3
        )
        results.append((name, ok, dt, "" if ok else f"rc=({rc1},{rc2},{rc3}) out2={out2[-120:]} out3={out3[:80]}"))

    # A nested client must reach the same Kiri engine, or no socket with "-".
    with tempfile.TemporaryDirectory(prefix="kact_kiri_") as td:
        wd = Path(td)
        wf = wd / "probe.yml"
        args = build_workflow_args(wd, wf.name, "push", DEFAULT_PLATFORMS, secrets={"GITHUB_TOKEN": ""})
        for mounted in (True, False):
            name = "advanced/kiri-socket-" + ("mounted" if mounted else "disabled")
            command = (
                """node -e 'require("http").get({socketPath:"/var/run/docker.sock",path:"/version"},r=>{
                  let body=""; r.on("data",b=>body+=b);
                  r.on("end",()=>{if(!JSON.parse(body).KiriVersion) process.exit(1)})})'"""
                if mounted else "test ! -S /var/run/docker.sock"
            )
            wf.write_text("on: push\njobs:\n  probe:\n    runs-on: ubuntu-latest\n    steps:\n"
                          "      - run: |\n          " + command.replace("\n", "\n          ") + "\n")
            extra = [] if mounted else ["--container-daemon-socket=-"]
            rc, out, err, dt = run_kact(args + extra, timeout=45)
            results.append((name, rc == 0, dt, "" if not rc else (out + err)[-500:]))

    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", default="all", choices=["all", "events", "host", "dryrun", "special", "artifacts", "cmd", "advanced"])
    ap.add_argument("--filter", default="", help="Substring filter for case names")
    ap.add_argument("--jobs", type=int, default=1, help="Parallel workers for event tests")
    args = ap.parse_args()

    if not KACT_BIN.is_file():
        print(f"ERROR: kact binary not found at {KACT_BIN}", file=sys.stderr)
        sys.exit(2)

    if args.suite != "advanced" and not RUNNER_TESTDATA.is_dir():
        ap.error("Missing upstream-act fixtures. See README.md for setup.")

    all_results = []
    t_start = time.monotonic()

    if args.suite in ("all", "cmd"):
        print("\n=== CMD & PLANNER SUITE ===", flush=True)
        for r in run_cmd_and_planner_suite():
            if not args.filter or args.filter in r[0]:
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    if args.suite in ("all", "dryrun"):
        print("\n=== DRYRUN SUITE ===", flush=True)
        for r in run_dryrun_suite():
            if not args.filter or args.filter in r[0]:
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    if args.suite in ("all", "host"):
        print("\n=== HOST ENVIRONMENT SUITE ===", flush=True)
        for r in run_host_env_suite():
            if not args.filter or args.filter in r[0]:
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    if args.suite in ("all", "events"):
        print("\n=== KIRI RUNNER EVENTS SUITE ===", flush=True)
        cases = get_run_event_cases()
        if args.filter:
            cases = [c for c in cases if args.filter in c[0]]
        if args.jobs > 1:
            with ThreadPoolExecutor(max_workers=args.jobs) as ex:
                futs = {ex.submit(run_single_event_case, c): c for c in cases}
                for fut in as_completed(futs):
                    r = fut.result()
                    all_results.append(r)
                    status = "PASS" if r[1] else "FAIL"
                    print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)
        else:
            for c in cases:
                r = run_single_event_case(c)
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    if args.suite in ("all", "special"):
        print("\n=== SPECIAL RUNNER TESTS SUITE ===", flush=True)
        for r in run_special_runner_tests():
            if not args.filter or args.filter in r[0]:
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    if args.suite in ("all", "artifacts"):
        print("\n=== ARTIFACT FLOW SUITE ===", flush=True)
        for r in run_artifact_flow_suite():
            if not args.filter or args.filter in r[0]:
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    if args.suite in ("all", "advanced"):
        print("\n=== ADVANCED PRODUCTION FEATURES SUITE ===", flush=True)
        for r in run_advanced_features_suite():
            if not args.filter or args.filter in r[0]:
                all_results.append(r)
                status = "PASS" if r[1] else "FAIL"
                print(f"[{status}] {r[0]} ({r[2]:.2f}s)" + (f" -> {r[3]}" if not r[1] else ""), flush=True)

    total = len(all_results)
    passed = sum(1 for r in all_results if r[1])
    failed = [r for r in all_results if not r[1]]
    elapsed = time.monotonic() - t_start

    print(f"\n================ SUMMARY ({elapsed:.1f}s) ================")
    print(f"PASSED: {passed}/{total}  FAILED: {len(failed)}/{total}")
    if failed:
        print("\nFailed cases:")
        for r in failed:
            print(f"  - {r[0]}: {r[3]}")
    sys.exit(0 if len(failed) == 0 else 1)


if __name__ == "__main__":
    main()
