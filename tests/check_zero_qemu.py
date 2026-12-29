#!/usr/bin/env python3
"""Fail-closed static CI gate verifying 100% Zero-QEMU in kact/src/.

Ensures `kact` contains ZERO QEMU / QMP / qemu-img / swtpm / edk2 / qemu-legacy
code, imports, or binary invocations anywhere in `kact/src/` or `kact.k`.

Preserves read-only SQLite backward compatibility for the existing physical
`qemu_vms` table name and `QemuVmRecord` struct inside `build_store.k` so
existing `~/.kact/build.db` databases never lose data.
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

FORBIDDEN_FILES = [
    ROOT / "src/infrastructure/qemu_manager.k",
    ROOT / "src/infrastructure/qemu_qmp.k",
]

# Patterns forbidden in ANY code line (non-comment) of kact/src/**/*.k and kact.k
FORBIDDEN_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("qemu-system binary", re.compile(r"qemu-system", re.IGNORECASE)),
    ("qemu-img binary", re.compile(r"qemu-img", re.IGNORECASE)),
    ("swtpm daemon", re.compile(r"\bswtpm\b", re.IGNORECASE)),
    ("qemu_manager module", re.compile(r"\bqemu_manager\b")),
    ("qemu_qmp module", re.compile(r"\bqemu_qmp\b")),
    ("QEMU firmware path (/share/qemu/)", re.compile(r"/share/qemu/", re.IGNORECASE)),
    ("QEMU edk2 firmware", re.compile(r"edk2-|QEMU_EFI", re.IGNORECASE)),
    ("qemu-legacy backend", re.compile(r"qemu-legacy|BACKEND_QEMU_LEGACY")),
    ("QEMU TCG accel", re.compile(r"\bACCEL_TCG\b|\bKIND_QEMU_VM\b")),
]

# Explicit backward-compat allowlist: physical SQLite table/column names in build_store.k
# (never execute any QEMU/swtpm binary; preserves existing ~/.kact/build.db schemas).
ALLOWED_DB_COMPAT_TOKENS = (
    "swtpm_pid",
    "qmp_sock",
    "qemu_vms",
    "QemuVmRecord",
)


def strip_line_comment(line: str) -> str:
    in_str = False
    esc = False
    for i, ch in enumerate(line):
        if esc:
            esc = False
            continue
        if ch == "\\" and in_str:
            esc = True
            continue
        if ch == '"':
            in_str = not in_str
        elif not in_str and ch == "/" and i + 1 < len(line) and line[i + 1] == "/":
            return line[:i]
    return line


def main() -> int:
    violations: list[str] = []

    for f in FORBIDDEN_FILES:
        if f.exists():
            violations.append(f"FORBIDDEN FILE STILL EXISTS: {f.relative_to(ROOT)}")

    targets = sorted((ROOT / "src").rglob("*.k"))
    if (ROOT / "kact.k").exists():
        targets.append(ROOT / "kact.k")

    for path in targets:
        rel = path.relative_to(ROOT)
        text = path.read_text(encoding="utf-8")
        for lineno, raw_line in enumerate(text.splitlines(), 1):
            code = strip_line_comment(raw_line)
            if not code.strip():
                continue
            for label, pat in FORBIDDEN_PATTERNS:
                if pat.search(code):
                    # Allow strictly-scoped SQLite column/struct names (never binary names)
                    if label == "swtpm daemon" and "swtpm_pid" in code and not re.search(r'"[^"]*\bswtpm\b[^"]*"', code):
                        continue
                    violations.append(f"{rel}:{lineno}: [{label}] {raw_line.strip()}")

    if violations:
        print(f"FAIL: kact Zero-QEMU static CI gate found {len(violations)} violation(s):", file=sys.stderr)
        for v in violations:
            print(f"  - {v}", file=sys.stderr)
        return 1

    print(f"PASS: kact Zero-QEMU static CI gate verified {len(targets)} Pure-K source files (0 QEMU/QMP/qemu-img/swtpm/edk2/qemu-legacy references)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
