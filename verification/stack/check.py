"""Verify context selection and the argument guard before loading credentials."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parents[1] / "src/interfaces/stack_cli.k"


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def replace(text, old, new):
    require(text.count(old) == 1, "expected one anchor for " + old)
    return text.replace(old, new)


def verify_tlc():
    jar = Path(os.getenv("TLA2TOOLS_JAR", "~/.cache/model-check-design/tla2tools-1.8.0.jar")).expanduser().resolve()
    require(jar.is_file(), "set TLA2TOOLS_JAR")
    spec = (HERE / "StackContext.tla").read_text()
    cases = {
        "base": spec,
        "Confirmed": replace(spec, "confirmation = explicit", "TRUE"),
        "ReadOnly": replace(spec, " /\\ ~body\n", "\n"),
        "Precedence": replace(spec, 'environment # "" THEN environment', 'environment # "" THEN saved'),
        "Terminates": replace(spec, "WF_vars(Resolve)", "TRUE"),
    }
    for name, model in cases.items():
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "StackContext.tla").write_text(model)
            Path(tmp, "StackContext.cfg").write_bytes((HERE / "StackContext.cfg").read_bytes())
            run = subprocess.run(["java", "-XX:+UseParallelGC", "-cp", str(jar), "tlc2.TLC",
                                  "-workers", "1", "-continue", "StackContext"], cwd=tmp,
                                 text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
            out = run.stdout
            totals = re.findall(r"^([\d,]+) states generated, ([\d,]+) distinct states found, 0 states left on queue\.$", out, re.M)
            errors = set(re.findall(r"^Error: (.*)$", out, re.M))
            require(len(totals) == 1 and int(totals[0][1].replace(",", "")) == 648, out[-1500:])
            if name == "base":
                require(run.returncode == 0 and not errors and "No error has been found." in out
                        and "Finished checking temporal properties" in out, out[-1500:])
            elif name == "Terminates":
                require(run.returncode == 13 and errors == {"Temporal property Terminates was violated.",
                        "The following behavior constitutes a counter-example:"} and "Stuttering" in out, out[-1500:])
            else:
                require(run.returncode == 0 and errors == {f"Invariant {name} is violated.",
                        "The behavior up to this point is:"} and "State 2:" in out, out[-1500:])
            print("TLC", name, *totals[0], "0 states left on queue")


def guard(source):
    checks = {"selected.len == 0": '(= selected "")', "confirm[..] != selected[..]": "(distinct confirm selected)",
              "confirm.len > 0": '(distinct confirm "")', "file.len > 0": '(distinct file "")'}
    match = re.search(r'if method\[\.\.\] != "GET" \{\s+if ([^{}]+) \{ return fail\("writes require [^"]+"\); \}\s+'
                      r'\} else if ([^{}]+) \{ return fail\("GET takes no body or confirmation"\); \}', source)
    require(match and match.end() < source.index('!env("KACT_STACK_CONTEXT"'), "guard missing or after fallback")
    conditions = ["(or " + " ".join(checks[item] for item in expr.split(" || ")) + ")" for expr in match.groups()]
    return "(not (ite write " + " ".join(conditions) + "))"


def verify_z3():
    raw = SOURCE.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == (HERE / "source.sha256").read_text().strip(),
            "review changed stack_cli.k before renewing the source hash")
    src = raw.decode()
    cases = {"base": src,
             "implicit_write": replace(src, "selected.len == 0 || confirm", "confirm"),
             "wrong_target": replace(src, " || confirm[..] != selected[..]", ""),
             "get_body": replace(src, "confirm.len > 0 || file.len > 0", "confirm.len > 0")}
    for name, variant in cases.items():
        query = f"""
(declare-const write Bool)
(declare-const selected String)
(declare-const confirm String)
(declare-const file String)
(assert (distinct {guard(variant)}
 (ite write (and (distinct selected "") (= selected confirm)) (and (= file "") (= confirm "")))))
(check-sat)
"""
        if name != "base":
            query += "(get-value (write selected confirm file))"
        run = subprocess.run(["z3", "-in"], input=query, capture_output=True, text=True, check=True, timeout=15)
        answer = run.stdout.strip()
        require(not run.stderr and (answer == "unsat" if name == "base" else answer.startswith("sat\n((")), answer)
        print("Z3", name, answer)


if __name__ == "__main__":
    verify_z3()
    verify_tlc()
