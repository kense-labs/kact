"""Extract the unmodified comparator and checked-index macro emitted by K."""
import os
from pathlib import Path
import re
import subprocess

root = Path(".bmc").resolve()
root.mkdir(exist_ok=True)
env = dict(os.environ, K_HOME=str(root / "home"))
subprocess.run(["k", "build", "test_unit_full.k", "-O0", "--no-bce",
                "-o", str(root / "probe")], env=env, check=True)
paths = list((root / "home/build/prog").glob("test_unit_full-*/test_unit_full.c"))
if len(paths) != 1:
    raise SystemExit(f"Expected one generated translation unit, found {len(paths)}")
code = paths[0].read_text()


def unique(pattern):
    matches = list(re.finditer(pattern, code, re.M))
    if len({m[0] for m in matches}) != 1:
        raise SystemExit("Unexpected K output for " + pattern)
    return matches[0]


function = unique(r"^static uint8_t (crypto_const_time_eq_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
if function[0].count("K_IDX(") != 2:
    raise SystemExit("Expected both checked slice reads")
parts = [
    unique(r"^typedef int64_t k_i64 K_ALIGN1;")[0],
    unique(r"^typedef struct \{ uint8_t \*data; int64_t len; \} sl_u8;")[0],
    unique(r"^#define K_IDX\(i, n, f, l\) \\\n.*\\\n.*")[0],
    function[0],
    "#define compare " + function[1],
]
(root / "compare.h").write_text("\n".join(parts) + "\n")
