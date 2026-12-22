"""Extract the unmodified comparator and checked-index macro emitted by K."""
import tempfile
from pathlib import Path
import re
import subprocess

root = Path(".bmc").resolve()
root.mkdir(exist_ok=True)
# Emit a fresh translation unit. No persistent cache glob or unrelated probe
# can supply the source used by the bounded comparison proof.
with tempfile.TemporaryDirectory(dir=root) as directory:
    output = Path(directory) / "test_unit_full.c"
    subprocess.run(["k", "--offline", "--locked", "--standalone", "-O0", "--no-bce",
                    "-o", str(output), "test_unit_full.k"], check=True)
    code = output.read_text()


def unique(pattern):
    matches = list(re.finditer(pattern, code, re.M))
    if len({m[0] for m in matches}) != 1:
        raise SystemExit("Unexpected K output for " + pattern)
    return matches[0]


function = unique(r"^static uint8_t (kact_crypto_const_time_eq_\w+)\([^;\n]+\) \{\n(?:[^\n]*\n)*?^\}")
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
