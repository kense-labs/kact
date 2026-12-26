#!/usr/bin/env python3
"""Zero-dependency static site generator for KAct (1:1 aligned with K Language KUI site).

Usage:
    python3 docs/site/build.py --out build/site --check
"""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import re
import shutil
import sys
from pathlib import Path
from urllib.parse import urldefrag

REPO_ROOT = Path(__file__).resolve().parents[2]
SITE_SRC = Path(__file__).resolve().parent
VERSION = "v0.7.2"
GITHUB_URL = "https://github.com/kense-labs/kact"
RELEASES_URL = "https://github.com/kense-labs/kact/releases"

DOCS_SPEC = [
    ("overview-zh", "README.zh-CN.md", "快速入门", "KAct 总览与快速开始", "KAct Overview (ZH)"),
    ("overview-en", "README.md", "快速入门", "Overview & Quickstart (EN)", "Overview & Quickstart"),
    ("local-build-architecture", "docs/local-build-architecture.md", "跨平台构建架构", "目标架构与模块设计", "Target Build Architecture"),
    ("local-build-ui", "docs/local-build-ui.md", "跨平台构建架构", "Web 构建控制台 UI", "Web Build Console UI"),
    ("local-build-analysis", "docs/local-build-analysis.md", "跨平台构建架构", "现状审计与能力差距", "Architecture Audit & Gaps"),
    ("vm-as-code", "docs/vm-as-code.md", "虚拟化与代码化虚拟机", "Git 代码化虚拟机 (VM-as-Code)", "Git-Managed VM-as-Code"),
    ("vm-runner", "docs/vm-runner.md", "虚拟化与代码化虚拟机", "虚拟机运行器与生命周期", "VM Runner & Lifecycle"),
    ("local-build-config", "docs/local-build-config.md", "配置、性能与迁移", "声明式配置与 GHA 兼容", "Declarative Config & GHA"),
    ("local-build-performance", "docs/local-build-performance.md", "配置、性能与迁移", "性能基线与交叉编译优化", "Performance & Cross-Compile"),
    ("kstudio-migration", "docs/kstudio-migration.md", "配置、性能与迁移", "KStudio 六架构迁移实践", "KStudio 6-Arch Migration"),
    ("local-build-roadmap", "docs/local-build-roadmap.md", "配置、性能与迁移", "分阶段实施路线图", "Implementation Roadmap"),
    ("verification", "verification/README.md", "形式化验证", "TLA+ 与 CBMC 验证体系", "Formal Verification Suite"),
]

MD_LINK_MAP: dict[str, str] = {}
for _slug, _src, _, _, _ in DOCS_SPEC:
    MD_LINK_MAP[_src] = f"{_slug}.html"
    MD_LINK_MAP[Path(_src).name] = f"{_slug}.html"


# ---------- Official Kense / Klang Emblem & Exact KUI Icons ----------

def kense_emblem_svg(size: int, clip_id: str) -> str:
    return (
        f'<svg class="k-brand-emblem" width="{size}" height="{size}" viewBox="0 0 100 100" fill="none" aria-hidden="true">'
        f'<defs><clipPath id="{clip_id}">'
        '<path d="M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4Z"/>'
        '<path d="M55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5Z"/>'
        '<path d="M71.8 12.8H84.1L76.5 18.9L71.8 12.8Z"/>'
        '</clipPath></defs>'
        '<path fill="currentColor" d="M33.8 14.6V46.7L47.0 35.8L52.2 41.3L38.0 54.0H57.4L85.8 86.4H57.3L34.0 61.2V72.5L17.6 86.8H14.2V34.0Z"/>'
        '<g fill="currentColor">'
        '<path d="M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4Z"/>'
        '<path d="M55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5Z"/>'
        '<path d="M71.8 12.8H84.1L76.5 18.9L71.8 12.8Z"/>'
        '</g>'
        f'<path clip-path="url(#{clip_id})" fill="#4D60FD" d="M36 11H86V14.2C83.2 14.2 81.8 14.8 79.8 14.5C77.5 14.1 76.2 13.0 74.0 15.2C71.8 17.4 69.2 17.0 66.8 15.7C64.2 14.4 62.2 16.2 60.0 20.1C57.6 24.0 54.4 16.4 50.8 17.2C47.5 17.9 45.2 21.2 41.8 21.1C39.2 21.0 37.2 18.2 36 16.5Z"/>'
        '</svg>'
    )


FAVICON_DATA = (
    "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100' fill='none'%3E"
    "%3Cstyle%3E.m%7Bfill:%230B0B0F%7D@media(prefers-color-scheme:dark)%7B.m%7Bfill:%23FCFCFC%7D%7D%3C/style%3E"
    "%3Cdefs%3E%3CclipPath id='c'%3E%3Cpath d='M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4Z'/%3E"
    "%3Cpath d='M55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5Z'/%3E%3Cpath d='M71.8 12.8H84.1L76.5 18.9L71.8 12.8Z'/%3E"
    "%3C/clipPath%3E%3C/defs%3E%3Cpath class='m' d='M33.8 14.6V46.7L47.0 35.8L52.2 41.3L38.0 54.0H57.4L85.8 86.4H57.3L34.0 61.2V72.5L17.6 86.8H14.2V34.0Z'/%3E"
    "%3Cg class='m'%3E%3Cpath d='M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4Z'/%3E%3Cpath d='M55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5Z'/%3E"
    "%3Cpath d='M71.8 12.8H84.1L76.5 18.9L71.8 12.8Z'/%3E%3C/g%3E"
    "%3Cpath clip-path='url(%23c)' fill='%234D60FD' d='M36 11H86V14.2C83.2 14.2 81.8 14.8 79.8 14.5C77.5 14.1 76.2 13.0 74.0 15.2C71.8 17.4 69.2 17.0 66.8 15.7C64.2 14.4 62.2 16.2 60.0 20.1C57.6 24.0 54.4 16.4 50.8 17.2C47.5 17.9 45.2 21.2 41.8 21.1C39.2 21.0 37.2 18.2 36 16.5Z'/%3E%3C/svg%3E"
)


def kui_icon(name: str, size: int) -> str:
    paths = {
        "sun": '<circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M4.93 4.93l1.41 1.41m11.32 11.32 1.41 1.41M2 12h2m16 0h2M4.93 19.07l1.41-1.41M17.66 6.34l1.41-1.41"/>',
        "moon": '<path d="M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6 6 0 0 0 8.268 8.268c.344-.215.825-.004.803.401"/>',
        "palette": '<path d="M12 3a9 9 0 1 0 0 18h.9a2.2 2.2 0 0 0 1.6-3.7 1.55 1.55 0 0 1 1.1-2.65h1.5A4 4 0 0 0 21 10.55C20.65 6.25 16.65 3 12 3Z"/><g fill="currentColor" stroke="none"><circle cx="7.6" cy="11" r="1.2"/><circle cx="10.7" cy="7.8" r="1.2"/><circle cx="15.1" cy="8.2" r="1.2"/></g>',
        "check": '<path d="M5 12.5 9.5 17 19 7.5"/>',
        "github": '<path d="M15 22v-4a4.8 4.8 0 0 0-1-3.2c3.2-.4 6.5-1.6 6.5-7a5.4 5.4 0 0 0-1.5-3.8 5 5 0 0 0-.1-3.8s-1.2-.4-4 1.5a13.4 13.4 0 0 0-7 0C4.3-.2 3.1.2 3.1.2a5 5 0 0 0-.1 3.8A5.4 5.4 0 0 0 1.5 8c0 5.4 3.3 6.6 6.5 7a4.8 4.8 0 0 0-1 3.2v4"/><path d="M9 18c-4.5 1.5-4.5-2.1-6-2.5"/>',
        "search": '<circle cx="11" cy="11" r="7"/><path d="m20 20-3.8-3.8"/>',
        "menu": '<path d="M4 6h16M4 12h16M4 18h16"/>',
        "chevron-r": '<path d="m9 6 6 6-6 6"/>',
    }
    return (
        f'<svg width="{size}" height="{size}" aria-hidden="true" viewBox="0 0 24 24" '
        f'fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">'
        f'{paths[name]}</svg>'
    )


PILLAR_ICONS = {
    "dev": '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3 3 8l9 5 9-5-9-5Z"/><path d="m3 12.5 9 5 9-5"/><path d="m3 17 9 5 9-5"/></svg>',
    "build": '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><rect x="6" y="6" width="12" height="12" rx="2.5"/><path d="M9.5 2.5v3.5M14.5 2.5v3.5M9.5 18v3.5M14.5 18v3.5M2.5 9.5H6M2.5 14.5H6M18 9.5h3.5M18 14.5h3.5"/><path d="M9.5 10h5M9.5 14h5"/></svg>',
    "vm": '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="m12 2.8-8.2 4.6v9.2L12 21.2l8.2-4.6V7.4L12 2.8Z"/><path d="M12 12 3.8 7.4M12 12l8.2-4.6M12 12v9.2"/></svg>',
    "gha": '<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2.5 4.5 5.8v5.7c0 5.1 3.2 9.4 7.5 10.5 4.3-1.1 7.5-5.4 7.5-10.5V5.8L12 2.5Z"/><path d="m9 12.2 2 2 4.2-4.4"/></svg>',
}


# ---------- Built-in Zero-Dependency GFM Markdown -> HTML Converter ----------

def slugify(text: str, seen: dict[str, int]) -> str:
    clean = re.sub(r"<[^>]+>", "", text).strip().lower()
    clean = re.sub(r"[^\w\u4e00-\u9fff\- ]+", "", clean)
    clean = re.sub(r"[\s_]+", "-", clean).strip("-") or "section"
    if clean in seen:
        seen[clean] += 1
        return f"{clean}-{seen[clean]}"
    seen[clean] = 0
    return clean


def rewrite_md_href(href: str, in_docs_dir: bool) -> str:
    if href.startswith(("http://", "https://", "mailto:", "#")):
        return href
    base, frag = urldefrag(href)
    norm = base.lstrip("./")
    while norm.startswith("../"):
        norm = norm[3:]
    target = MD_LINK_MAP.get(norm) or MD_LINK_MAP.get(Path(norm).name)
    if target:
        prefix = "" if in_docs_dir else "docs/"
        return f"{prefix}{target}" + (f"#{frag}" if frag else "")
    if norm.startswith("docs/"):
        rel_doc = norm[5:]
        if (REPO_ROOT / "docs" / rel_doc).exists():
            prefix = "" if in_docs_dir else "docs/"
            return f"{prefix}{rel_doc}" + (f"#{frag}" if frag else "")
    if norm and (REPO_ROOT / "docs" / norm).exists():
        prefix = "" if in_docs_dir else "docs/"
        return f"{prefix}{norm}" + (f"#{frag}" if frag else "")
    if norm and not norm.endswith(".html"):
        return f"{GITHUB_URL}/blob/main/{norm}" + (f"#{frag}" if frag else "")
    return href


def render_inline(text: str, in_docs_dir: bool = True) -> str:
    code_slots: list[str] = []

    def stash_code(m: re.Match[str]) -> str:
        idx = len(code_slots)
        code_slots.append(f"<code>{html.escape(m.group(1))}</code>")
        return f"\x00CODE{idx}\x00"

    text = re.sub(r"`([^`]+)`", stash_code, text)
    text = html.escape(text, quote=False)
    def repl_img(m: re.Match[str]) -> str:
        alt = m.group(1) or ""
        raw_src = html.unescape(m.group(2)).strip().split()[0]
        src = rewrite_md_href(raw_src, in_docs_dir)
        cap = f'<figcaption style="text-align:center;font-size:12.5px;opacity:.72;margin-top:6px;">{alt}</figcaption>' if alt else ""
        return (
            f'<figure style="margin:18px 0;">'
            f'<img src="{html.escape(src, quote=True)}" alt="{html.escape(alt, quote=True)}" loading="lazy" '
            f'style="max-width:100%;height:auto;border-radius:10px;border:1px solid var(--k-border,#e5e7eb);box-shadow:0 4px 18px rgba(0,0,0,.07);display:block;margin:0 auto;">'
            f'{cap}</figure>'
        )

    text = re.sub(r"!\[([^\]]*)\]\(([^)]+)\)", repl_img, text)

    def repl_link(m: re.Match[str]) -> str:
        label = m.group(1)
        raw_href = html.unescape(m.group(2)).strip().split()[0]
        href = rewrite_md_href(raw_href, in_docs_dir)
        ext = ' target="_blank" rel="noopener noreferrer"' if href.startswith(("http://", "https://")) else ""
        return f'<a href="{html.escape(href, quote=True)}"{ext}>{label}</a>'

    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", repl_link, text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"(?<!\*)\*([^*]+)\*(?!\*)", r"<em>\1</em>", text)
    text = re.sub(r"~~([^~]+)~~", r"<del>\1</del>", text)
    for idx, slot in enumerate(code_slots):
        text = text.replace(f"\x00CODE{idx}\x00", slot)
    return text


def is_table_sep(line: str) -> bool:
    s = line.strip()
    if "|" not in s:
        return False
    cells = [c.strip() for c in s.strip("|").split("|")]
    return bool(cells) and all(re.match(r"^:?-{2,}:?$", c) for c in cells)


_TBL_NUM_RE = re.compile(
    r"^[~≈<>≤≥±+\-–—]?\s*(?:0x[0-9a-fA-F]+|v?\d[\d,_.]*(?:\s*[-–—/×x]\s*\d[\d,_.]*)?)"
    r"(?:\s*(?:%|ms|µs|us|ns|s|min|h|d|B|KB|KiB|MB|MiB|GB|GiB|TB|bps|KB/s|MB/s|GB/s|ops/s|req/s|RPS|QPS|Hz|MHz|GHz|×|x|pt|px|rem|条|个|项|次|行|核|包|套|章|卷|层|级|年|天|小时|分钟|秒))?$"
)
_TBL_NEUTRAL_RE = re.compile(r"^[-–—/·•\s]*$|^(?:N/A|n/a|TBD|None|无)$")


def _tbl_visual_len(cell_html: str) -> tuple[float, str]:
    t = html.unescape(re.sub(r"<[^>]+>", "", cell_html))
    t = re.sub(r"\s+", " ", t).strip()
    n = 0.0
    for ch in t:
        n += 1.85 if (ord(ch) > 127 and ch not in "·•—–×±≤≥≈→←↔✓✗⚠✅❌") else 1.0
    return n, t


def _tbl_pct_val(vals: list[float], q: float) -> float:
    if not vals:
        return 0.0
    s = sorted(vals)
    return s[min(len(s) - 1, int(round((len(s) - 1) * q)))]


def render_optimized_table(headers: list[str], rows: list[list[str]], in_docs_dir: bool) -> str:
    th_cells = [render_inline(h, in_docs_dir) for h in headers]
    body_cells = [[render_inline(c, in_docs_dir) for c in r] for r in rows]
    ncols = max([len(th_cells)] + [len(r) for r in body_cells]) if th_cells or body_cells else 0
    if ncols < 2:
        th_html = "".join(f"<th>{c}</th>" for c in th_cells)
        body_html = "".join("<tr>" + "".join(f"<td>{c}</td>" for c in r) + "</tr>" for r in body_cells)
        return f'<div class="table-wrap"><table><thead><tr>{th_html}</tr></thead><tbody>{body_html}</tbody></table></div>'

    cols: list[tuple[str, float, float]] = []
    for ci in range(ncols):
        hdr_w = _tbl_visual_len(th_cells[ci])[0] if ci < len(th_cells) else 0.0
        body_lens: list[float] = []
        num_hits = 0
        non_neutral = 0
        for r in body_cells:
            if ci >= len(r):
                continue
            w, txt = _tbl_visual_len(r[ci])
            body_lens.append(w)
            if not _TBL_NEUTRAL_RE.match(txt):
                non_neutral += 1
                if _TBL_NUM_RE.match(txt):
                    num_hits += 1
        max_w = max(body_lens) if body_lens else 0.0
        p75_w = _tbl_pct_val(body_lens, 0.75)
        is_num = non_neutral >= 2 and (num_hits / non_neutral) >= 0.80 and hdr_w <= 22.0
        hdr_px = min(180.0, hdr_w * 8.2 + 34.0)
        if is_num:
            cls = "col-num"
            min_px = max(88.0, hdr_px, min(158.0, max_w * 7.6 + 34.0))
            grow = 0.05
        elif max_w <= 16.0 and hdr_w <= 16.0:
            cls = "col-compact" if (max_w <= 14.0 and hdr_w <= 14.0) else ""
            min_px = max(88.0, hdr_px, min(152.0, max_w * 7.6 + 34.0))
            grow = 0.08 if cls else 0.16
        elif p75_w <= 34.0:
            cls = ""
            rep = max(hdr_w, 0.75 * p75_w + 0.25 * max_w)
            min_px = max(124.0, hdr_px, min(168.0, min(rep, 26.0) * 5.8 + 26.0))
            grow = max(0.35, min(1.3, (rep / 24.0) ** 0.75))
        else:
            cls = ""
            rep = max(hdr_w, 0.80 * p75_w + 0.20 * max_w)
            min_px = max(172.0, hdr_px, min(220.0, 145.0 + min(rep, 120.0) * 0.50))
            grow = max(1.5, min(6.0, 1.0 + ((max(rep, 25.0) - 24.0) ** 0.72) * 0.24))
        cols.append((cls, min_px, grow))

    sum_min = sum(c[1] for c in cols)
    ref_w = max(800.0, sum_min)
    surplus = max(0.0, ref_w - sum_min)
    tot_grow = sum(c[2] for c in cols) or 1.0
    widths_px = [c[1] + surplus * (c[2] / tot_grow) for c in cols]
    tot_px = sum(widths_px)
    pcts = [round(w / tot_px * 100.0, 1) for w in widths_px]
    diff = round(100.0 - sum(pcts), 1)
    idx_max = max(range(ncols), key=lambda i: pcts[i])
    pcts[idx_max] = round(pcts[idx_max] + diff, 1)
    tbl_min = round(min(sum_min, 1280.0))

    colgroup = "<colgroup>" + "".join(
        f'<col style="width:{pcts[i]}%"' + (f' class="{cols[i][0]}"' if cols[i][0] else "") + ">"
        for i in range(ncols)
    ) + "</colgroup>"
    th_html = "".join(
        f'<th class="{cols[i][0]}">{c}</th>' if (i < len(cols) and cols[i][0]) else f"<th>{c}</th>"
        for i, c in enumerate(th_cells)
    )
    body_html = "".join(
        "<tr>" + "".join(
            f'<td class="{cols[i][0]}">{c}</td>' if (i < len(cols) and cols[i][0]) else f"<td>{c}</td>"
            for i, c in enumerate(r)
        ) + "</tr>"
        for r in body_cells
    )
    return (
        f'<div class="table-wrap">'
        f'<table data-cols="{ncols}" style="--tbl-min-w:{tbl_min}px">'
        f"{colgroup}<thead><tr>{th_html}</tr></thead><tbody>{body_html}</tbody>"
        f"</table></div>"
    )


def split_table_row(line: str) -> list[str]:
    return [c.strip() for c in line.strip().strip("|").split("|")]


LANG_DISPLAY = {
    "kcl": "KCL", "k": "K", "klang": "K", "yaml": "YAML", "yml": "YAML",
    "bash": "Shell", "sh": "Shell", "shell": "Shell", "zsh": "Shell",
    "json": "JSON", "sql": "SQL", "tla": "TLA+", "c": "C", "toml": "TOML",
    "mermaid": "Diagram", "text": "Text", "txt": "Text", "console": "Shell",
}

_KW_SET = {
    "workspace", "local_resource", "k8s_resource", "live_update", "vm", "base_image", "mount", "provision",
    "host", "project", "guard", "if", "else", "elif", "then", "fi", "for", "in", "do", "done", "while",
    "fn", "let", "var", "const", "mut", "pub", "struct", "enum", "type", "match", "defer", "errdefer", "using", "async", "await",
    "return", "import", "from", "export", "true", "false", "null", "nil", "self", "try", "catch",
    "name", "on", "jobs", "steps", "strategy", "matrix", "runs-on", "uses", "run", "with", "env", "needs",
    "SELECT", "FROM", "WHERE", "CREATE", "TABLE", "INSERT", "INTO", "UPDATE", "SET", "PRIMARY", "KEY", "TEXT", "INTEGER",
    "MODULE", "EXTENDS", "VARIABLES", "CONSTANT", "CONSTANTS", "THEOREM", "INIT", "NEXT",
    "kact", "curl", "git", "make", "python3", "node", "cargo", "ssh", "scp", "gh", "brew", "chmod",
}

_TY_SET = {
    "arm64", "x64", "hvf", "tcg", "cloudimg", "persistent", "ephemeral", "linux", "macos", "windows",
    "darwin", "win32", "int", "str", "bool", "u32", "u64", "i64", "void",
}

_TOKEN_RE = re.compile(
    r'(//.*$|#.*$|\\\*.*$'
    r'|"(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\''
    r'|\$\{\{[^}]*\}\}|\$[A-Za-z_][A-Za-z0-9_]*'
    r'|--?[A-Za-z][A-Za-z0-9-]*'
    r'|\b\d+(?:\.\d+)?(?:GiB|MB|KB|ms|G|s)?\b'
    r'|\b[A-Za-z_][A-Za-z0-9_-]*\b)'
)


def _hl_tokens(line: str, mode: str) -> str:
    out: list[str] = []
    last = 0
    for m in _TOKEN_RE.finditer(line):
        if m.start() > last:
            out.append(html.escape(line[last:m.start()]))
        tok = m.group(0)
        rest = line[m.end():]
        if tok.startswith(("//", "#", "\\*")):
            out.append(f'<span class="co">{html.escape(tok)}</span>')
        elif tok.startswith(('"', "'")):
            out.append(f'<span class="st">{html.escape(tok)}</span>')
        elif tok.startswith(("${{", "$")):
            out.append(f'<span class="cn">{html.escape(tok)}</span>')
        elif tok.startswith("-"):
            out.append(f'<span class="bu">{html.escape(tok)}</span>')
        elif tok[0].isdigit():
            out.append(f'<span class="dv">{html.escape(tok)}</span>')
        elif tok in _KW_SET:
            out.append(f'<span class="kw">{html.escape(tok)}</span>')
        elif tok in _TY_SET:
            out.append(f'<span class="dt">{html.escape(tok)}</span>')
        elif re.match(r"^\s*=", rest):
            out.append(f'<span class="fu">{html.escape(tok)}</span>')
        else:
            out.append(html.escape(tok))
        last = m.end()
    if last < len(line):
        out.append(html.escape(line[last:]))
    return "".join(out)


def highlight_code_block(code: str, lang: str) -> str:
    mode = (lang or "").lower().strip()
    if mode in ("text", "txt", "mermaid", ""):
        # Auto-detect simple shell or YAML snippets when untagged
        if re.search(r"^\s*(\$ |kact |curl |git |make |python3 )", code, re.M):
            mode = "bash"
        elif re.search(r"^\s*(name|on|jobs|vm|host|workspace)\s*[:{]", code, re.M):
            mode = "yaml" if ":" in code.splitlines()[0] else "kcl"
        else:
            return html.escape(code)
    out_lines: list[str] = []
    for raw in code.splitlines():
        if re.match(r"^\s*(//|#|\\\*)", raw):
            out_lines.append(f'<span class="co">{html.escape(raw)}</span>')
            continue
        if mode in ("yaml", "yml"):
            my = re.match(r"^(\s*-?\s*)([A-Za-z0-9_.-]+)(:)(\s*)(.*)$", raw)
            if my:
                out_lines.append(
                    f'{html.escape(my.group(1))}<span class="fu">{html.escape(my.group(2))}</span>'
                    f'<span class="op">:</span>{html.escape(my.group(4))}{_hl_tokens(my.group(5), mode)}'
                )
                continue
        if mode == "json":
            mj = re.match(r'^(\s*)("[^"]+")(\s*:\s*)(.*)$', raw)
            if mj:
                out_lines.append(
                    f'{html.escape(mj.group(1))}<span class="fu">{html.escape(mj.group(2))}</span>'
                    f'<span class="op">{html.escape(mj.group(3))}</span>{_hl_tokens(mj.group(4), mode)}'
                )
                continue
        out_lines.append(_hl_tokens(raw, mode))
    return "\n".join(out_lines)


def markdown_to_html(md_text: str, in_docs_dir: bool = True, is_zh: bool = True) -> tuple[str, list[tuple[int, str, str]], str]:
    lines = md_text.splitlines()
    out: list[str] = []
    toc: list[tuple[int, str, str]] = []
    seen_ids: dict[str, int] = {}
    first_h1 = ""
    i = 0
    n = len(lines)

    while i < n:
        line = lines[i]
        stripped = line.strip()
        if not stripped:
            i += 1
            continue

        m_fence = re.match(r"^(`{3,}|~{3,})(.*)$", stripped)
        if m_fence:
            fence_char = m_fence.group(1)[0]
            fence_len = len(m_fence.group(1))
            lang = m_fence.group(2).strip().split()[0] if m_fence.group(2).strip() else ""
            i += 1
            code_lines: list[str] = []
            while i < n:
                if re.match(rf"^\s*{re.escape(fence_char)}{{{fence_len},}}\s*$", lines[i]):
                    i += 1
                    break
                code_lines.append(lines[i])
                i += 1
            cls = f' class="language-{html.escape(lang, quote=True)}"' if lang else ""
            raw_code = "\n".join(code_lines)
            hl_code = highlight_code_block(raw_code, lang)
            lang_label = LANG_DISPLAY.get(lang.lower(), lang.upper() if lang else "Code")
            copy_lbl = "复制" if is_zh else "Copy"
            out.append(
                f'<div class="kui-code-wrap">'
                f'<div class="kui-code-head"><span class="kui-code-lang">{html.escape(lang_label)}</span>'
                f'<button type="button" class="kui-copy-btn">{copy_lbl}</button></div>'
                f'<pre><code{cls}>{hl_code}</code></pre></div>'
            )
            continue

        if re.match(r"^(\*{3,}|-{3,}|_{3,})$", stripped):
            out.append("<hr>")
            i += 1
            continue

        m_h = re.match(r"^(#{1,6})\s+(.+?)\s*#*$", stripped)
        if m_h:
            lvl = len(m_h.group(1))
            raw_title = m_h.group(2).strip()
            plain_title = re.sub(r"`([^`]+)`", r"\1", re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", raw_title))
            if lvl == 1 and not first_h1:
                first_h1 = plain_title
            hid = slugify(plain_title, seen_ids)
            if lvl in (2, 3):
                toc.append((lvl, hid, plain_title))
            out.append(f'<h{lvl} id="{hid}">{render_inline(raw_title, in_docs_dir)}</h{lvl}>')
            i += 1
            continue

        if "|" in line and i + 1 < n and is_table_sep(lines[i + 1]):
            headers = split_table_row(line)
            i += 2
            rows: list[list[str]] = []
            while i < n and lines[i].strip() and "|" in lines[i]:
                rows.append(split_table_row(lines[i]))
                i += 1
            out.append(render_optimized_table(headers, rows, in_docs_dir))
            continue

        if stripped.startswith(">"):
            bq_lines: list[str] = []
            while i < n and lines[i].strip().startswith(">"):
                bq_lines.append(re.sub(r"^\s*>\s?", "", lines[i]))
                i += 1
            inner_html, _, _ = markdown_to_html("\n".join(bq_lines), in_docs_dir, is_zh)
            out.append(f"<blockquote>{inner_html}</blockquote>")
            continue

        if re.match(r"^\s*[-*+]\s+", line):
            items: list[str] = []
            while i < n and re.match(r"^\s*[-*+]\s+", lines[i]):
                item_txt = re.sub(r"^\s*[-*+]\s+", "", lines[i])
                i += 1
                while i < n and lines[i].startswith("  ") and not re.match(r"^\s*[-*+]\s+", lines[i]):
                    item_txt += " " + lines[i].strip()
                    i += 1
                items.append(f"<li>{render_inline(item_txt, in_docs_dir)}</li>")
            out.append("<ul>" + "".join(items) + "</ul>")
            continue

        if re.match(r"^\s*\d+\.\s+", line):
            items = []
            while i < n and re.match(r"^\s*\d+\.\s+", lines[i]):
                item_txt = re.sub(r"^\s*\d+\.\s+", "", lines[i])
                i += 1
                while i < n and lines[i].startswith("  ") and not re.match(r"^\s*\d+\.\s+", lines[i]):
                    item_txt += " " + lines[i].strip()
                    i += 1
                items.append(f"<li>{render_inline(item_txt, in_docs_dir)}</li>")
            out.append("<ol>" + "".join(items) + "</ol>")
            continue

        para_lines: list[str] = [stripped]
        i += 1
        while i < n:
            nxt = lines[i]
            ns = nxt.strip()
            if (
                not ns
                or ns.startswith(("#", ">", "```", "~~~"))
                or re.match(r"^\s*[-*+]\s+", nxt)
                or re.match(r"^\s*\d+\.\s+", nxt)
                or re.match(r"^(\*{3,}|-{3,}|_{3,})$", ns)
                or ("|" in nxt and i + 1 < n and is_table_sep(lines[i + 1]))
            ):
                break
            para_lines.append(ns)
            i += 1
        out.append(f"<p>{render_inline(' '.join(para_lines), in_docs_dir)}</p>")

    return "\n".join(out), toc, first_h1


# ---------- Shared KUI Chrome (1:1 with Klang) ----------

def render_head(title: str, desc: str, lang: str, layout: str, root: str, css_v: str) -> str:
    return f"""<!DOCTYPE html>
<html lang="{'zh-CN' if lang == 'zh' else 'en'}" data-lang="{lang}" data-theme="light" data-accent="neutral" data-layout="{layout}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title>
<meta name="description" content="{html.escape(desc)}">
<link rel="icon" type="image/svg+xml" href="{FAVICON_DATA}">
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Geist:wght@400;500;600;700&display=swap" rel="stylesheet">
<script>
(function(){{
  try{{
    var r=document.documentElement;
    var t=localStorage.getItem("kact-site-theme");
    if(t==="dark"||t==="light") r.setAttribute("data-theme",t);
    else if(window.matchMedia&&window.matchMedia("(prefers-color-scheme: dark)").matches) r.setAttribute("data-theme","dark");
    var a=localStorage.getItem("kact-site-accent")||"neutral";
    r.setAttribute("data-accent",a);
  }}catch(_){{}}
  window.__KACT_ROOT__={json.dumps(root)};
}})();
</script>
<link rel="stylesheet" href="{root}style.css?v={css_v}">
</head>"""


def render_topbar(lang: str, root: str, zh_href: str, en_href: str) -> str:
    is_zh = lang == "zh"
    home_href = f"{root}index.html" if is_zh else f"{root}en/index.html"
    presets = [
        ("neutral", "中性", "Neutral"),
        ("blue", "蓝色", "Blue"),
        ("violet", "紫色", "Violet"),
        ("teal", "青色", "Teal"),
        ("rose", "玫瑰色", "Rose"),
        ("amber", "琥珀色", "Amber"),
    ]
    check = f'<span class="check" aria-hidden="true">{kui_icon("check", 14)}</span>'
    opts = "".join(
        f'<button type="button" class="accent-option" data-accent-value="{pid}" role="menuitemradio" aria-checked="{"true" if pid == "neutral" else "false"}">'
        f'<span class="swatch" style="--swatch:var(--swatch-{pid})" aria-hidden="true"></span>'
        f'<span>{zh_n if is_zh else en_n}</span>{check}</button>'
        for pid, zh_n, en_n in presets
    )
    return f"""<header class="topbar product">
  <div class="inner">
    <div class="company-brand-group">
      <button type="button" class="mobile-nav-btn" id="k-mobile-nav" aria-label="Toggle navigation" aria-expanded="false">{kui_icon("menu", 16)}</button>
      <div class="brand-split">
        <a class="brand-product brand-wordmark" href="{home_href}" aria-label="KAct home">
          <span class="brand-home" aria-hidden="true">{kense_emblem_svg(24, "kense-bars-top")}</span>
          <span>KAct</span>
        </a>
      </div>
    </div>
    <div class="actions">
      <div class="controls">
        <button type="button" class="chip" data-search-open aria-label="{'搜索文档 (⌘K)' if is_zh else 'Search docs (⌘K)'}" title="{'搜索文档 (⌘K)' if is_zh else 'Search docs (⌘K)'}">{kui_icon("search", 15)}</button>
        <button type="button" class="chip" id="k-theme-toggle" aria-label="{'切换主题' if is_zh else 'Toggle theme'}" title="{'切换主题' if is_zh else 'Toggle theme'}"><span class="sun">{kui_icon("sun", 15)}</span><span class="moon">{kui_icon("moon", 15)}</span></button>
        <div class="accent-picker">
          <button type="button" class="chip accent-trigger" data-accent-trigger aria-label="{'主题色' if is_zh else 'Accent color'}" title="{'主题色' if is_zh else 'Accent color'}" aria-haspopup="menu" aria-expanded="false">{kui_icon("palette", 17)}</button>
          <div class="accent-menu" data-accent-menu role="menu">
            <div class="accent-title">{'主题色' if is_zh else 'Accent color'}</div>
            {opts}
          </div>
        </div>
        <div class="lang">
          <button type="button" class="lang-trigger" data-lang-trigger aria-haspopup="menu" aria-expanded="false" aria-label="{'语言' if is_zh else 'Language'}">
            <span data-lang-label>{'中文' if is_zh else 'English'}</span>
            <span class="lang-short" aria-hidden="true">{'中' if is_zh else 'EN'}</span>
            <span class="chev" aria-hidden="true"></span>
          </button>
          <ul class="lang-menu" data-lang-menu role="menu" hidden>
            <li role="none"><a class="lang-option" href="{zh_href}" role="menuitemradio" aria-checked="{'true' if is_zh else 'false'}">中文</a></li>
            <li role="none"><a class="lang-option" href="{en_href}" role="menuitemradio" aria-checked="{'false' if is_zh else 'true'}">English</a></li>
          </ul>
        </div>
      </div>
      <a class="cta" href="{GITHUB_URL}" target="_blank" rel="noreferrer" aria-label="GitHub">{kui_icon("github", 15)}<span>GitHub</span></a>
    </div>
  </div>
</header>"""


def render_cmdk(lang: str) -> str:
    is_zh = lang == "zh"
    return f"""<div class="kui-cmdk-backdrop" id="k-cmdk-backdrop" role="dialog" aria-modal="true" aria-label="{'搜索文档' if is_zh else 'Search documentation'}">
  <div class="kui-cmdk">
    <div class="kui-cmdk-head">
      {kui_icon("search", 15)}
      <input type="text" id="k-cmdk-input" class="kui-cmdk-input" placeholder="{'搜索 KAct 文档、代码化虚拟机、波次调度与形式化证明…' if is_zh else 'Search KAct docs, VM-as-Code, wave scheduler, TLA+…'}" autocomplete="off">
      <kbd class="kui-cmdk-esc" id="k-cmdk-close">ESC</kbd>
    </div>
    <div class="kui-cmdk-results" id="k-cmdk-results"></div>
    <div class="kui-cmdk-foot">
      <span>{'↑↓ 选择 · Enter 打开 · Esc 关闭' if is_zh else '↑↓ navigate · Enter open · Esc close'}</span>
      <span id="k-cmdk-count"></span>
    </div>
  </div>
</div>"""


def render_footer(lang: str, root: str) -> str:
    is_zh = lang == "zh"
    home_href = f"{root}index.html" if is_zh else f"{root}en/index.html"
    return f"""<footer class="k-company-footer k-bounds">
  <div class="k-footer-card">
    <div class="k-footer-grid">
      <div class="k-footer-brand">
        <a class="k-footer-lockup" href="{home_href}">
          {kense_emblem_svg(22, "kense-bars-footer")}
          <span>KAct</span>
        </a>
        <p>{'100% 纯 K 构建的本地全栈开发编排、6 架构跨平台构建、Git 代码化虚拟机与本地 GitHub Actions 执行引擎。' if is_zh else '100% pure-K local full-stack dev orchestrator, 6-arch cross-platform build system, Git VM-as-Code, and local GitHub Actions engine.'}</p>
      </div>
      <div class="k-footer-col">
        <h3>{'核心文档' if is_zh else 'Documentation'}</h3>
        <ul>
          <li><a href="{root}docs/overview-{'zh' if is_zh else 'en'}.html">{'快速开始与总览' if is_zh else 'Overview & Quickstart'}</a></li>
          <li><a href="{root}docs/local-build-architecture.html">{'跨平台构建架构' if is_zh else 'Build Architecture'}</a></li>
          <li><a href="{root}docs/local-build-ui.html">{'Web 构建控制台' if is_zh else 'Web Build Console'}</a></li>
          <li><a href="{root}docs/local-build-config.html">{'声明式配置与 GHA' if is_zh else 'Declarative Config & GHA'}</a></li>
        </ul>
      </div>
      <div class="k-footer-col">
        <h3>{'虚拟化与优化' if is_zh else 'Virtualization & Tuning'}</h3>
        <ul>
          <li><a href="{root}docs/vm-as-code.html">{'Git 代码化虚拟机 (VM-as-Code)' if is_zh else 'Git VM-as-Code'}</a></li>
          <li><a href="{root}docs/vm-runner.html">{'虚拟机运行器生命周期' if is_zh else 'VM Runner Lifecycle'}</a></li>
          <li><a href="{root}docs/local-build-performance.html">{'性能基线与波次调度' if is_zh else 'Performance & Waves'}</a></li>
          <li><a href="{root}docs/kstudio-migration.html">{'KStudio 六架构实战' if is_zh else 'KStudio 6-Arch Practice'}</a></li>
        </ul>
      </div>
      <div class="k-footer-col">
        <h3>{'验证与发布' if is_zh else 'Verification & Releases'}</h3>
        <ul>
          <li><a href="{root}docs/verification.html">{'TLA+ & CBMC 形式化验证' if is_zh else 'TLA+ & CBMC Proofs'}</a></li>
          <li><a href="{root}docs/local-build-roadmap.html">{'分阶段实施路线图' if is_zh else 'Implementation Roadmap'}</a></li>
          <li><a href="{RELEASES_URL}" target="_blank" rel="noreferrer">{'GitHub Releases 归档' if is_zh else 'GitHub Releases'}</a></li>
          <li><a href="{GITHUB_URL}" target="_blank" rel="noreferrer">kense-labs/kact</a></li>
        </ul>
      </div>
    </div>
    <div class="k-footer-legal">
      <span>© KAct {VERSION} · Kense Labs · Pure K (klang ≥ 0.9.3)</span>
      <a href="{RELEASES_URL}/tag/{VERSION}" target="_blank" rel="noreferrer">{'发布说明 ' + VERSION if is_zh else 'Release ' + VERSION}</a>
    </div>
  </div>
</footer>"""


# ---------- Landing Page Renderer (1:1 with klang/docs/site/landing.py) ----------

def render_landing(lang: str, css_v: str, js_v: str) -> str:
    is_zh = lang == "zh"
    root = "./" if is_zh else "../"
    zh_href = "index.html" if is_zh else "../index.html"
    en_href = "en/index.html" if is_zh else "index.html"
    title = "KAct — 本地跨平台构建与开发编排平台" if is_zh else "KAct — Local Cross-Platform Build & Dev Platform"
    desc = (
        "100% 纯 K 构建的本地全栈开发编排、6 架构本地跨平台构建、Vagrant 风格 Git 代码化虚拟机与本地 GitHub Actions 引擎。"
        if is_zh
        else "100% pure-K local full-stack dev orchestrator, 6-arch local cross-platform build system, Vagrant-style Git build VMs, and local GitHub Actions engine."
    )

    # Exact 3-slot Klang reel (native / emerald / indigo) with concise labels so ZH & EN never clip
    reel_items = (
        [
            ("dev", 0, '<path d="M6 8.5 11.5 13 6 17.5M13.5 17.5h6.5"/><rect x="3" y="4" width="20" height="18" rx="3"/>', "六平台打包"),
            ("build", 1, '<path d="m13 3-8.5 4.8v9.4L13 22l8.5-4.8V7.8L13 3Z"/><path d="M13 12.5 4.5 7.8M13 12.5l8.5-4.7M13 12.5V22"/>', "代码化虚拟机"),
            ("vm", -1, '<path d="M14.5 3 6 14h6l-1.5 9L20 11.5h-6L14.5 3Z"/>', "本地 CI & K3s"),
        ]
        if is_zh
        else [
            ("dev", 0, '<path d="M6 8.5 11.5 13 6 17.5M13.5 17.5h6.5"/><rect x="3" y="4" width="20" height="18" rx="3"/>', "6-Arch Builds"),
            ("build", 1, '<path d="m13 3-8.5 4.8v9.4L13 22l8.5-4.8V7.8L13 3Z"/><path d="M13 12.5 4.5 7.8M13 12.5l8.5-4.7M13 12.5V22"/>', "Git Build VMs"),
            ("vm", -1, '<path d="M14.5 3 6 14h6l-1.5 9L20 11.5h-6L14.5 3Z"/>', "Local CI & K3s"),
        ]
    )
    reel_html = "".join(
        f'<span class="k-ticket k-ticket--{cls}" data-slot="{slot}">'
        f'<span class="k-ticket-tile"><svg width="24" height="24" viewBox="0 0 26 26" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">{svg}</svg></span>'
        f'<span>{html.escape(lbl)}</span></span>'
        for cls, slot, svg, lbl in reel_items
    )

    cmd_tabs = [
        ("macOS / Linux", "curl -fsSL https://raw.githubusercontent.com/kense-labs/kact/main/scripts/install.sh | sh", True),
        ("kact up (K3s)", "kact up --port 10350   # KCL DAG + Bundled k3s v1.37.7 + Live Update", False),
        ("kact ui", "kact ui --port 10360   # 6-Arch Build Console + Wave Scheduler + VM Cockpit", False),
        ("kact vm", "kact vm up && kact vm start dev-lin --wait && kact vm ssh dev-lin", False),
        ("kact env", "kact env probe --profile tauri-cross   # Rust/LLVM/NSIS/PATH Guardrails", False),
    ]
    cmd_tabs_html = "".join(
        f'<button type="button" class="k-cmd-tab" aria-selected="{"true" if sel else "false"}" data-cmd="{html.escape(cmd, quote=True)}">{lbl}</button>'
        for lbl, cmd, sel in cmd_tabs
    )

    start_href = f"{root}docs/overview-{'zh' if is_zh else 'en'}.html"
    docs_href = f"{root}docs/local-build-architecture.html"

    pillars = (
        [
            ("dev", start_href, "一条命令拉起全栈开发环境（kact up）", "写一份 kact.kcl 就能同时管本机服务和 Kubernetes 容器。内置轻量 K3s 免装 Docker Desktop，改代码自动热更新，按 Ctrl+C 一键全清干净。"),
            ("build", docs_href, "一台 Mac 打全 6 种系统安装包（kact build）", "不用买多台机器，也不用等 GitHub Actions 排队。一台 Apple Silicon Mac 就能编出 macOS / Windows / Linux（ARM64 + x64）全部 6 个安装包，并附带实时网页控制台。"),
            ("vm", f"{root}docs/vm-as-code.html", "像写代码一样管理构建虚拟机（kact vm）", "把本地构建虚拟机的配置与脚本提交进 Git（类似 Vagrant），新人拉代码就能还原一模一样的编译机；三层快照磁盘 <0.1 秒恢复干净环境，还不丢几十 GB 编译缓存。"),
            ("gha", f"{root}docs/local-build-config.html", "本地直跑 GitHub Actions 与防 404 发版", "一行不改就能在本机运行仓库里现有的 .github/workflows/*.yml，省掉云端 Runner 账单；发版前自动校验 6 份安装包可公开下载，确认无误才推自动更新。"),
        ]
        if is_zh
        else [
            ("dev", start_href, "One Command for Full-Stack Dev (kact up)", "Manage local processes and Kubernetes together in one kact.kcl with bundled K3s (no Docker Desktop needed), instant hot-reload, and clean Ctrl+C teardown."),
            ("build", docs_href, "Build All 6 Platforms on One Mac (kact build)", "No cloud CI queues or extra build boxes. Compile and package macOS, Windows, and Linux (ARM64 + x64) on a single Apple Silicon Mac with a live web dashboard."),
            ("vm", f"{root}docs/vm-as-code.html", "Manage Build VMs in Git Like Code (kact vm)", "Commit build VM configs and setup scripts to Git like Vagrant. Three-layer disk snapshots reset to a clean OS in <0.1s while keeping 40+ GB build caches intact."),
            ("gha", f"{root}docs/local-build-config.html", "Run GitHub Actions Locally & Ship Safely", "Run existing .github/workflows/*.yml locally with zero cloud runner bills, and verify every platform installer is publicly downloadable before unlocking auto-updates."),
        ]
    )
    pillars_html = "".join(
        f'<article class="k-pillar-card"><div class="k-pillar-head"><span class="k-pillar-icon" aria-hidden="true">{PILLAR_ICONS[k]}</span>'
        f'<h3><a href="{href}">{h3} <span aria-hidden="true">→</span></a></h3></div><p>{p}</p></article>'
        for k, href, h3, p in pillars
    )

    gateways = (
        [
            ("目标架构与模块设计", f"{root}docs/local-build-architecture.html", "深入 Workflow Engine、波次调度器、本地虚拟机管理器、产物库与三段式发布门禁。"),
            ("Git 代码化虚拟机规范", f"{root}docs/vm-as-code.html", "详解 .kact/vms.kcl、L0/L1/L2 三层写时复制磁盘拓扑、独立缓存盘与 .kbox 合规模型。"),
            ("Web 构建控制台 UI", f"{root}docs/local-build-ui.html", "12 视图 @kense/ui 控制台：6 架构矩阵、DAG/SSE 日志、压力感知内存守卫、VM 驾驶舱与 PE 预检。"),
            ("KStudio 六架构实战", f"{root}docs/kstudio-migration.html", "从零散脚本迁移至声明式 KAct 流水线，彻底消除 Windows 双目标重复编译。"),
        ]
        if is_zh
        else [
            ("Target Build Architecture", f"{root}docs/local-build-architecture.html", "Workflow Engine, Wave Scheduler, Local VM Manager, Artifact Store, and 3-Stage Release Gate."),
            ("Git VM-as-Code", f"{root}docs/vm-as-code.html", ".kact/vms.kcl schema, 3-layer CoW disk topology, detached caches, and 403 compliance."),
            ("Web Build Console UI", f"{root}docs/local-build-ui.html", "12-view @kense/ui console: 6-arch matrix, DAG/SSE logs, pressure-aware RAM guard, VM cockpit & Win PE pre-check."),
            ("KStudio 6-Arch Practice", f"{root}docs/kstudio-migration.html", "Real-world v0.3.32 migration eliminating scattered scripts and double MSVC builds."),
        ]
    )
    gateways_html = "".join(
        f'<a class="k-gateway-card" href="{href}"><strong>{html.escape(h)} <span aria-hidden="true">→</span></strong><p>{html.escape(p)}</p></a>'
        for h, href, p in gateways
    )

    cow_default_out = (
        "$ kact vm provision linux-arm64-builder\n"
        "✓ 底层系统盘未变 → 跳过 15 分钟 OS 安装\n"
        "✓ 基于系统盘重新封存只读工具层快照 (chmod 0444)\n"
        "✓ 独立 42 GiB 编译缓存盘完好无损"
        if is_zh
        else "$ kact vm provision linux-arm64-builder\n"
        "✓ OS layer unchanged → skipped OS reinstall\n"
        "✓ Sealed new read-only tools layer (chmod 0444)\n"
        "✓ Detached 42 GiB build cache preserved"
    )
    fv_default_code = (
        "// 无论并发任务以什么顺序到达，永远保证：\n"
        "// 1. 所有运行中虚拟机总内存 ≤ 13 GiB\n"
        "// 2. 同时最多运行 2 台虚拟机\n"
        "// 3. 虚拟机停止或崩溃后绝不残留僵尸虚拟机进程\n"
        "Inv_GuestRamWithinBudget == SumGuestRam(active) <= 13312\n"
        "Inv_MaxParallelVms       == Cardinality(active) <= 2"
    )
    fv_default_out = (
        "✓ TLA+ 全状态检验通过（5/5 规则，0 死锁）\n"
        "✓ CBMC 有界模型检验通过（5/5 断言，6/6 覆盖）"
        if is_zh
        else "✓ TLA+ passed (5/5 invariants, 0 deadlocks)\n"
        "✓ CBMC 6.11 passed (5/5 assertions, 6/6 covers)"
    )
    arch_default_log = (
        "$ kact build --target darwin-arm64\n"
        "# 执行环境: 本机原生 macOS\n"
        "# 产出文件: KStudio-arm64.dmg, KStudio-arm64.zip\n"
        "# 签名公证: codesign + xcrun notarytool 已通过"
    )

    body = f"""<body>
<div class="site-shell">
{render_topbar(lang, root, zh_href, en_href)}
<div class="k-landing-page k-landing-clean">
  <section class="k-cover k-cover--clean" aria-labelledby="k-cover-title">
    <div class="k-hero-copy">
      <h1 id="k-cover-title">
        <span class="k-title-prefix">{'本地开发与发版，一台 Mac 搞定' if is_zh else 'One local engine for'}</span>
        <span class="k-reel" data-k-reel role="button" tabindex="0" aria-label="{'点击切换能力视角' if is_zh else 'Click to cycle capability'}">
          <span class="k-aperture">{reel_html}</span>
        </span>
      </h1>
      <p class="k-lead" id="k-cover-lead">{'KAct 把原本分散在云端 CI 和手工脚本里的三件事合而为一：一条命令拉起带 K3s 的全栈开发环境、零修改在本地跑 GitHub Actions 省下云端账单，并在一台 Apple Silicon Mac 上编出 macOS / Windows / Linux 全部 6 种安装包。' if is_zh else 'KAct unifies your local dev stack and cross-platform CI in one binary: spin up local services + bundled K3s in one command, run GitHub Actions locally with zero cloud runner bills, and build all 6 macOS / Windows / Linux installers on one Mac.'}</p>
      <div class="k-cta-row">
        <a class="k-cover-btn k-cover-btn--primary" href="{start_href}">{'快速开始' if is_zh else 'Get Started'} <span aria-hidden="true">→</span></a>
        <a class="k-cover-btn k-cover-btn--secondary" href="{docs_href}">{'浏览全部文档' if is_zh else 'Documentation'}</a>
      </div>
    </div>

    <div class="k-agent-row">
      <div class="k-cmd-dock" role="region" aria-label="{'快速安装与命令' if is_zh else 'Quick install and CLI commands'}">
        <div class="k-cmd-tabs" role="tablist">{cmd_tabs_html}</div>
        <div class="k-cmd-bar">
          <span class="k-cmd-prompt" aria-hidden="true">$</span>
          <code class="k-cmd-code" id="k-hero-cmd">{html.escape(cmd_tabs[0][1])}</code>
          <button type="button" class="k-cmd-copy" id="k-hero-cmd-copy">{'复制' if is_zh else 'Copy'}</button>
        </div>
      </div>
    </div>
  </section>

  <!-- Core Primitives (1:1 with Klang) -->
  <section class="k-section k-bounds" id="features" aria-labelledby="k-specimens-heading">
    <div class="k-section-head">
      <div>
        <h2 id="k-specimens-heading">{'KAct 能帮你解决哪四件事？' if is_zh else 'Four problems KAct solves for you'}</h2>
        <p class="k-section-note">{'不需要复杂的云端配置，也不用折腾一堆零散脚本。下载单个 KAct 二进制，就能覆盖从写代码、跑测试到多平台发版的完整流程。' if is_zh else 'No cloud CI setup or fragile glue scripts. One binary covers coding, testing, VM management, and 6-platform releases.'}</p>
      </div>
      <a class="k-more-link" href="{docs_href}">{'文档总览' if is_zh else 'All documentation'} <span aria-hidden="true">→</span></a>
    </div>
    <div class="k-clean-pillars">{pillars_html}</div>
  </section>

  <!-- Live Typing Syntax & Capabilities Showcase (1:1 with Klang) -->
  <section class="k-section k-bounds" id="k-type-showcase" aria-labelledby="k-type-heading">
    <div class="k-section-head">
      <div>
        <h2 id="k-type-heading">{'5 分钟看懂：5 个真实使用场景' if is_zh else 'See it in action: 5 real workflows'}</h2>
        <p class="k-section-note">{'点击下方不同场景，左侧看需要写什么配置，右侧看本机运行后的真实效果。' if is_zh else 'Click any workflow below to see the exact config you write on the left and what happens locally on the right.'}</p>
      </div>
      <a class="k-more-link" href="{root}docs/local-build-config.html">{'阅读配置规范' if is_zh else 'Configuration Guide'} <span aria-hidden="true">→</span></a>
    </div>
    <div class="k-type-toolbar">
      <div class="k-pill-tabs k-type-tabs" role="tablist">
        <button type="button" class="k-pill-tab k-type-tab" data-type-chapter="dev" aria-pressed="true">{'1. 启动本地开发' if is_zh else '1. Local Dev'}</button>
        <button type="button" class="k-pill-tab k-type-tab" data-type-chapter="cross" aria-pressed="false">{'2. 打包 6 个平台' if is_zh else '2. 6-Platform Build'}</button>
        <button type="button" class="k-pill-tab k-type-tab" data-type-chapter="vm" aria-pressed="false">{'3. Git 管理虚拟机' if is_zh else '3. Git Build VMs'}</button>
        <button type="button" class="k-pill-tab k-type-tab" data-type-chapter="gha" aria-pressed="false">{'4. 本地跑 GitHub Actions' if is_zh else '4. Local GitHub Actions'}</button>
        <button type="button" class="k-pill-tab k-type-tab" data-type-chapter="release" aria-pressed="false">{'5. 安全校验发版' if is_zh else '5. Safe Release'}</button>
      </div>
      <div class="k-type-controls">
        <button type="button" class="k-mini-btn" id="k-type-replay">{'重播打字' if is_zh else 'Replay'}</button>
        <button type="button" class="k-mini-btn" id="k-type-skip">{'显示全文' if is_zh else 'Show Full'}</button>
        <button type="button" class="k-mini-btn" id="k-type-auto" aria-pressed="true">{'自动轮播' if is_zh else 'Auto'}</button>
      </div>
    </div>
    <div class="k-type-stage">
      <div class="k-code-card k-type-editor">
        <div class="k-code-card-bar">
          <div class="k-type-file-wrap"><span class="k-type-dots" aria-hidden="true"><i></i><i></i><i></i></span><span id="k-type-filename">kact.kcl</span></div>
          <span class="k-code-tag" id="k-type-lang-tag">KCL · typing...</span>
        </div>
        <div class="k-type-code-shell">
          <div class="k-type-gutter" id="k-type-gutter" aria-hidden="true">1</div>
          <pre class="k-live-pre k-type-pre"><code id="k-type-code"></code><span class="k-type-caret" id="k-type-caret" aria-hidden="true"></span></pre>
        </div>
      </div>
      <div class="k-type-side">
        <div class="k-diag-console k-type-term">
          <div class="k-code-card-bar">
            <span id="k-type-cmd">$ kact up --port 10350</span>
            <span class="k-diag-pill k-diag-pill--ok" id="k-type-verdict">{'等待输入…' if is_zh else 'Typing…'}</span>
          </div>
          <div class="k-diag-body k-type-term-body" id="k-type-term-out"></div>
        </div>
        <div class="k-type-meta-card">
          <p class="k-type-desc" id="k-type-desc"></p>
          <div class="k-type-chips" id="k-type-chips"></div>
        </div>
      </div>
    </div>
  </section>

  <!-- Interactive Architecture Workbench (1:1 with Klang Studio) -->
  <section class="k-section k-bounds" id="k-live-studio" aria-labelledby="k-studio-heading">
    <div class="k-section-head">
      <div>
        <h2 id="k-studio-heading">{'点一点就懂：KAct 背后的 4 个核心设计' if is_zh else 'Interactive tour: 4 core designs under the hood'}</h2>
        <p class="k-section-note">{'不用啃晦涩文档，直接点按演练：为什么 32G Mac 跑虚拟机不卡死、怎么 0.1 秒还原干净环境、一台 Mac 如何编出 6 个平台，以及怎么保证不发错版本。' if is_zh else 'Click through the 4 key ideas: why a 32G Mac never freezes, how <0.1s VM resets keep caches, how 6 platforms build on one Mac, and how releases stay safe.'}</p>
      </div>
      <a class="k-more-link" href="{root}docs/local-build-ui.html">{'查看可视化构建控制台' if is_zh else 'Open Build Console Spec'} <span aria-hidden="true">→</span></a>
    </div>

    <div class="k-live-toolbar">
      <div class="k-pill-tabs" data-k-pill-bar="studio" role="tablist">
        <span class="k-pill-indicator" aria-hidden="true"></span>
        <button type="button" class="k-pill-tab" data-studio-tab="wave" aria-pressed="true">{'内存防卡死调度' if is_zh else 'RAM Guard'}</button>
        <button type="button" class="k-pill-tab" data-studio-tab="cow" aria-pressed="false">{'磁盘三层秒级重置' if is_zh else '3-Layer Disk Reset'}</button>
        <button type="button" class="k-pill-tab" data-studio-tab="arch" aria-pressed="false">{'6 平台怎么编出来' if is_zh else '6-Platform Routing'}</button>
        <button type="button" class="k-pill-tab" data-studio-tab="fv" aria-pressed="false">{'自动化安全护栏' if is_zh else 'Safety Guardrails'}</button>
      </div>
    </div>

    <div class="k-live-shell">
      <!-- Pane 1: Wave Scheduler (Klang Stack Visualizer pattern) -->
      <div class="k-studio-pane" data-studio-pane="wave">
        <div class="k-pane-head">
          <div class="k-step-pills">
            <button type="button" class="k-step-pill" data-wave-step="0" aria-pressed="true">{'1. 预算检查' if is_zh else '1. Admit'}</button>
            <button type="button" class="k-step-pill" data-wave-step="1" aria-pressed="false">{'2. 波次 1 并行' if is_zh else '2. Wave 1'}</button>
            <button type="button" class="k-step-pill" data-wave-step="2" aria-pressed="false">{'3. 峰值受控' if is_zh else '3. Peak Cap'}</button>
            <button type="button" class="k-step-pill" data-wave-step="3" aria-pressed="false">{'4. Swap 限流' if is_zh else '4. Swap Guard'}</button>
          </div>
          <div class="k-pane-actions">
            <button type="button" class="k-mini-btn k-mini-btn--solid" id="wb-wave-next">{'下一步 →' if is_zh else 'Step →'}</button>
          </div>
        </div>
        <div class="k-studio-split">
          <div class="k-code-card">
            <div class="k-code-card-bar"><span>.kact/build.kcl</span><span class="k-code-tag" id="wb-wave-line-tag">step 1 · budget init</span></div>
            <div class="k-sim-lines" id="wb-wave-code">
              <div class="k-sim-line is-active" data-line="0"><i>1</i><span><b class="kw">host</b> {{ ram_limit_gb = 32; reserve_host_gb = 7; }}</span></div>
              <div class="k-sim-line is-active" data-line="0"><i>2</i><span><b class="kw">guard</b> max_guest_ram = 13G; max_parallel_vms = 2;</span></div>
              <div class="k-sim-line" data-line="1"><i>3</i><span><em class="ty">wave_1</em>: dispatch(macos-local, krun-arm64 <em class="cm">/* HVF 6G */</em>);</span></div>
              <div class="k-sim-line" data-line="1"><i>4</i><span>  cross_compile(win32-arm64, win32-x64, linux-x64);</span></div>
              <div class="k-sim-line" data-line="2"><i>5</i><span><em class="ty">wave_2</em>: dispatch(win-x64 <em class="cm">/* TCG 6G, sum=12G ≤ 13G */</em>);</span></div>
              <div class="k-sim-line" data-line="2"><i>6</i><span>  queue_3rd_vm_until_lease_released();</span></div>
              <div class="k-sim-line" data-line="3"><i>7</i><span><b class="kw">if</b> host_swap &gt;= 4G {{ clamp_new_vm_dispatch(); }}</span></div>
            </div>
          </div>
          <div class="k-mem-stage">
            <div class="k-mem-track-card">
              <div class="k-mem-head">
                <strong>{'32 GiB Apple Silicon 内存预算条' if is_zh else '32 GiB Apple Silicon RAM Budget'}</strong>
                <span class="k-sp-badge" id="wb-ram-readout">Guest 0G / 13G Cap</span>
              </div>
              <div class="k-stack-bar">
                <div class="k-stack-seg k-stack-seg--root" id="wb-ram-host" style="width:34%"><span>Host · 11G</span></div>
                <div class="k-stack-seg k-stack-seg--scope" id="wb-ram-vm1" style="width:0%"><span>HVF · 6G</span></div>
                <div class="k-stack-seg k-stack-seg--grow" id="wb-ram-vm2" style="width:0%"><span>TCG · 6G</span></div>
                <div class="k-sp-cursor" id="wb-sp-cursor" style="left:35%"><i>CAP</i></div>
              </div>
              <div class="k-mem-stats">
                <div><span>{'并行 VM' if is_zh else 'Active VMs'}</span><strong id="wb-stat-vms">0 / 2</strong></div>
                <div><span>{'宿主机 Swap' if is_zh else 'Host Swap'}</span><strong id="wb-stat-swap">0.4 GiB</strong></div>
                <div><span>{'调度状态' if is_zh else 'Status'}</span><strong id="wb-stat-status">{'空闲就绪' if is_zh else 'Ready'}</strong></div>
              </div>
            </div>
            <div class="k-mem-track-card">
              <div class="k-mem-head">
                <span>{'对比：无预算控制并发启动 3+ 台 VM' if is_zh else 'Contrast: Unbounded 3+ VMs'}</span>
                <span class="k-heap-badge">{'18G+ Swap 抖动卡死' if is_zh else '18G+ Swap Thrash'}</span>
              </div>
              <div class="k-heap-grid" aria-hidden="true">
                <i class="on"></i><i></i><i class="on"></i><i class="frag"></i><i class="on"></i><i></i><i class="on"></i><i class="on"></i><i class="frag"></i><i></i><i class="on"></i><i class="frag"></i><i class="on"></i><i></i><i class="on"></i><i class="frag"></i><i class="on"></i><i class="on"></i>
              </div>
              <p class="k-mem-caption" id="wb-wave-log"></p>
            </div>
          </div>
        </div>
      </div>

      <!-- Pane 2: 3-Layer CoW (Klang Cordis Inspector pattern) -->
      <div class="k-studio-pane" data-studio-pane="cow" hidden>
        <div class="k-pane-head">
          <div class="k-step-pills">
            <button type="button" class="k-step-pill" data-cow-act="bake_l1" aria-pressed="true">{'重烘焙 L1' if is_zh else 'Re-Bake L1'}</button>
            <button type="button" class="k-step-pill" data-cow-act="reset_l2" aria-pressed="false">{'<100ms 重置 L2' if is_zh else '<100ms Reset L2'}</button>
            <button type="button" class="k-step-pill" data-cow-act="export_linux" aria-pressed="false">{'导出 Linux .kbox' if is_zh else 'Export .kbox'}</button>
            <button type="button" class="k-step-pill" data-cow-act="block_win" aria-pressed="false">{'导出 Windows (403)' if is_zh else 'Windows (403)'}</button>
          </div>
          <span class="k-diag-pill k-diag-pill--ok" id="wb-cow-pill">{'仅重烘焙 L1 · L0 与缓存零损耗' if is_zh else 'L1 Re-Baked · L0 & Cache Intact'}</span>
        </div>
        <div class="k-cordis-grid">
          <div class="k-cordis-nodes">
            <button type="button" class="k-cordis-node" data-cow-node="l2">
              <span class="k-node-dot"></span>
              <div><strong>Layer 2 · overlay.qcow2</strong><small>{'可写增量盘 · 每次构建 <100ms 瞬时重置' if is_zh else 'Ephemeral RW overlay · <100ms reset'}</small></div>
              <span class="k-node-tag">RW</span>
            </button>
            <button type="button" class="k-cordis-node is-selected" data-cow-node="l1">
              <span class="k-node-dot"></span>
              <div><strong>Layer 1 · tpl-&lt;hash8&gt;.qcow2</strong><small>{'Rust / cargo-xwin / Inno 工具链封存层' if is_zh else 'Sealed toolchain backing layer'}</small></div>
              <span class="k-node-tag">0444 RO</span>
            </button>
            <button type="button" class="k-cordis-node" data-cow-node="l0">
              <span class="k-node-dot is-warn"></span>
              <div><strong>Layer 0 · os-&lt;hash8&gt;.qcow2</strong><small>{'纯净 OS 基盘 · Windows 授权介质硬禁导出' if is_zh else 'Clean OS base · Windows export blocked'}</small></div>
              <span class="k-node-tag">0444 RO</span>
            </button>
            <button type="button" class="k-cordis-node" data-cow-node="cache">
              <span class="k-node-dot"></span>
              <div><strong>Detached · cargo-xwin-cache</strong><small>{'独立 42 GiB virtio-blk 缓存盘，重置零损耗' if is_zh else 'Detached 42 GiB virtio-blk cache'}</small></div>
              <span class="k-node-tag">PERSIST</span>
            </button>
          </div>
          <div class="k-cordis-inspector">
            <div class="k-code-card-bar"><span>.kact/vms.kcl + .kact/vms.lock</span><span class="k-code-tag">TLA+ 6/6 · CBMC 5/5</span></div>
            <div class="k-cordis-detail" id="wb-cow-detail">{'修改工具链脚本后仅重烘焙 Layer 1，跳过长达 15 分钟的 OS 基盘安装，独立缓存盘零损耗。' if is_zh else 'Modifying tool scripts only re-bakes Layer 1 — skipping OS reinstall while preserving detached caches.'}</div>
            <pre class="k-cordis-log" id="wb-cow-out">{html.escape(cow_default_out)}</pre>
          </div>
        </div>
      </div>

      <!-- Pane 3: 6-Arch Routing (Klang Cordis Inspector pattern) -->
      <div class="k-studio-pane" data-studio-pane="arch" hidden>
        <div class="k-pane-head">
          <div class="k-step-pills">
            <span class="k-cordis-lock-pill">{'一台 Apple Silicon Mac → 6 种目标架构' if is_zh else 'One Apple Silicon Mac → 6 Target Arches'}</span>
            <span class="k-cordis-gen-pill">{'重编译走 Native/HVF · TCG 仅封装冒烟' if is_zh else 'Heavy Compiles on Native/HVF · Minimal TCG'}</span>
          </div>
          <div class="k-pane-actions"><a class="k-mini-btn k-mini-btn--solid" href="{root}docs/kstudio-migration.html">{'KStudio 实测 →' if is_zh else 'KStudio Practice →'}</a></div>
        </div>
        <div class="k-cordis-grid">
          <div class="k-cordis-nodes">
            <button type="button" class="k-cordis-node is-selected" data-arch-id="darwin-arm64"><span class="k-node-dot"></span><div><strong>darwin-arm64</strong><small>DMG · ZIP · Apple Notarized</small></div><span class="k-node-tag">NATIVE</span></button>
            <button type="button" class="k-cordis-node" data-arch-id="darwin-x64"><span class="k-node-dot"></span><div><strong>darwin-x64</strong><small>Cross Native + Rosetta 2 Smoke</small></div><span class="k-node-tag">CROSS</span></button>
            <button type="button" class="k-cordis-node" data-arch-id="linux-arm64"><span class="k-node-dot"></span><div><strong>linux-arm64</strong><small>HVF VM Workhorse (~90%+)</small></div><span class="k-node-tag">HVF</span></button>
            <button type="button" class="k-cordis-node" data-arch-id="linux-x64"><span class="k-node-dot"></span><div><strong>linux-x64</strong><small>HVF Cross → x86_64 TCG Smoke</small></div><span class="k-node-tag">HVF→TCG</span></button>
            <button type="button" class="k-cordis-node" data-arch-id="win32-arm64"><span class="k-node-dot"></span><div><strong>win32-arm64</strong><small>cargo-xwin → Inno Setup EXE</small></div><span class="k-node-tag">XWIN</span></button>
            <button type="button" class="k-cordis-node" data-arch-id="win32-x64"><span class="k-node-dot"></span><div><strong>win32-x64</strong><small>cargo-xwin → Win11 TPM2 Verify</small></div><span class="k-node-tag">WIN11</span></button>
          </div>
          <div class="k-cordis-inspector">
            <div class="k-code-card-bar"><span id="arch-d-title">darwin-arm64 · Host Native</span><span class="k-code-tag" id="arch-d-tag">NATIVE · 100%</span></div>
            <div class="k-cordis-detail" id="arch-d-detail">{'直接在 Apple Silicon 宿主机执行编译、测试、codesign 签名与 xcrun notarytool 公证，零虚拟化开销。' if is_zh else 'Builds, tests, codesigns, and notarizes directly on Apple Silicon host with zero VM overhead.'}</div>
            <pre class="k-cordis-log" id="arch-d-log">{html.escape(arch_default_log)}</pre>
          </div>
        </div>
      </div>

      <!-- Pane 4: TLA+ & CBMC Formal Proofs (Klang k verify pattern) -->
      <div class="k-studio-pane" data-studio-pane="fv" hidden>
        <div class="k-pane-head">
          <div class="k-step-pills">
            <button type="button" class="k-step-pill" data-fv-spec="budget" aria-pressed="true">VmLeaseAndBudget</button>
            <button type="button" class="k-step-pill" data-fv-spec="cow" aria-pressed="false">VmAsCodeCoW</button>
            <button type="button" class="k-step-pill" data-fv-spec="release" aria-pressed="false">ReleaseTwoPhaseGate</button>
            <button type="button" class="k-step-pill" data-fv-spec="dag" aria-pressed="false">WaveDag + Dev TLA+</button>
          </div>
          <span class="k-diag-pill k-diag-pill--ok" id="wb-fv-pill">5 TLA+ · 5 CBMC · 6/6 Covers</span>
        </div>
        <div class="k-studio-split">
          <div class="k-code-card">
            <div class="k-code-card-bar"><span id="wb-fv-file">specs/tla/VmLeaseAndBudget.tla</span><span class="k-code-tag">TLA+ / CBMC 6.11</span></div>
            <pre class="k-live-pre" id="wb-fv-code">{html.escape(fv_default_code)}</pre>
          </div>
          <div class="k-diag-stage">
            <div class="k-diag-console">
              <div class="k-code-card-bar"><span id="wb-fv-cmd">$ tlc VmLeaseAndBudget.tla && cbmc bmc/build_budget.c</span><span class="k-code-tag">EXIT 0</span></div>
              <div class="k-diag-body" id="wb-fv-out">{html.escape(fv_default_out)}</div>
            </div>
            <div class="k-root-graph" id="wb-fv-note">{'保证 32 GiB Apple Silicon Mac 在任何并发交错与异常退出下绝不超发内存、绝不残留孤儿虚拟机进程。' if is_zh else 'Guarantees a 32 GiB Apple Silicon Mac never overcommits guest RAM or leaks orphan VM processes.'}</div>
          </div>
        </div>
      </div>
    </div>
  </section>

  <!-- Benchmarks & 4-Col Gateway Links (1:1 with Klang) -->
  <section class="k-section k-bounds" id="k-benchmarks" aria-labelledby="k-bench-heading">
    <div class="k-section-head">
      <div>
        <h2 id="k-bench-heading">{'真实效率提升与可靠性数据' if is_zh else 'Real-world speedups & reliability'}</h2>
        <p class="k-section-note">{'所有数据来自 32 GiB Apple Silicon Mac 实机测试，关键调度、磁盘重置与发版逻辑均通过形式化模型验证与端到端回归测试。' if is_zh else 'Measured on a 32 GiB Apple Silicon Mac, with scheduler, disk reset, and release rules verified via formal models and hardware E2E tests.'}</p>
      </div>
      <a class="k-more-link" href="{root}docs/verification.html">{'查看完整验证报告' if is_zh else 'Full verification report'} <span aria-hidden="true">→</span></a>
    </div>

    <div class="k-metric-bento">
      <div class="k-metric-tile"><strong class="k-metric-big">6<span>{'大平台' if is_zh else 'Platforms'}</span></strong><p>{'一台 Apple Silicon Mac 编出 macOS / Windows / Linux × ARM64 / x64' if is_zh else 'Build macOS / Windows / Linux (ARM64 & x64) on one Mac'}</p></div>
      <div class="k-metric-tile"><strong class="k-metric-big">0<span>{'云端费' if is_zh else 'Cloud $'}</span></strong><p>{'直接在本机跑标准 GitHub Actions，不依赖云端托管 Runner' if is_zh else 'Run standard GitHub Actions locally with zero runner bills'}</p></div>
      <div class="k-metric-tile"><strong class="k-metric-big">&lt;0.1<span>{'秒' if is_zh else 's'}</span></strong><p>{'瞬时还原干净构建虚拟机，完整保留 40+ GiB 编译缓存' if is_zh else 'Reset to a clean build VM while keeping 40+ GiB caches'}</p></div>
      <div class="k-metric-tile"><strong class="k-metric-big">100<span>%</span></strong><p>{'纯 K 单二进制开箱即用，无需额外装 Go / Rust / Node 后台服务' if is_zh else 'Pure-K single binary — no extra Go / Rust / Node daemons'}</p></div>
    </div>

    <div class="k-bench-explorer">
      <div class="k-bench-bar-head">
        <div class="k-pill-tabs" data-k-pill-bar="bench">
          <span class="k-pill-indicator" aria-hidden="true"></span>
          <button type="button" class="k-pill-tab" data-bench-metric="speed" aria-pressed="true">{'构建加速与重置' if is_zh else 'Speedup & Reset'}</button>
          <button type="button" class="k-pill-tab" data-bench-metric="safety" aria-pressed="false">{'形式化验证与 E2E' if is_zh else 'Formal Proofs & E2E'}</button>
        </div>
        <span class="k-bench-legend"><i></i>{'Apple Silicon 32 GiB 实测 · 零云端 Runner' if is_zh else 'Apple Silicon 32 GiB · Zero Cloud Runners'}</span>
      </div>
      <div class="k-bench-rows" id="k-bench-rows"></div>
    </div>

    <div class="k-gateway-grid">{gateways_html}</div>
  </section>
</div>
{render_footer(lang, root)}
{render_cmdk(lang)}
</div>
<script src="{root}site.js?v={js_v}"></script>
</body>
</html>"""
    return render_head(title, desc, lang, "landing", root, css_v) + "\n" + body


# ---------- Documentation Page Renderer (1:1 with Klang Docs Frame) ----------

def render_doc_page(
    slug: str,
    title: str,
    body_html: str,
    toc: list[tuple[int, str, str]],
    prev_doc: tuple[str, str] | None,
    next_doc: tuple[str, str] | None,
    css_v: str,
    js_v: str,
) -> str:
    root = "../"
    lang = "en" if slug == "overview-en" else "zh"

    groups: list[tuple[str, list[tuple[str, str]]]] = []
    group_idx: dict[str, int] = {}
    for d_slug, _, grp, t_zh, _ in DOCS_SPEC:
        if grp not in group_idx:
            group_idx[grp] = len(groups)
            groups.append((grp, []))
        groups[group_idx[grp]][1].append((d_slug, t_zh))

    aside_html = ""
    chev = f'<span class="sb-group-chevron" aria-hidden="true">{kui_icon("chevron-r", 13)}</span>'
    for grp, items in groups:
        links = "".join(
            f'<a class="aside-link{" is-active" if s == slug else ""}" href="{s}.html">{html.escape(t)}</a>'
            for s, t in items
        )
        aside_html += (
            f'<details class="sb-group" open>'
            f'<summary class="sb-group-head"><span class="sb-group-label">{chev}<span>{html.escape(grp)}</span></span>'
            f'<span class="sb-group-count">{len(items)}</span></summary>'
            f'<div class="sb-links">{links}</div></details>'
        )

    toc_html = "".join(
        f'<li class="toc-h{lvl}"><a href="#{hid}">{html.escape(txt)}</a></li>'
        for lvl, hid, txt in toc[:36]
    )
    outline_block = (
        f'<aside class="doc-outline" aria-label="On this page"><div class="doc-outline-title">'
        f'{"本页目录" if lang == "zh" else "On this page"}</div><ul>{toc_html}</ul></aside>'
        if toc_html
        else '<aside class="doc-outline"></aside>'
    )

    pager_left = f'<a href="{prev_doc[0]}.html">← {html.escape(prev_doc[1])}</a>' if prev_doc else "<span></span>"
    pager_right = f'<a href="{next_doc[0]}.html">{html.escape(next_doc[1])} →</a>' if next_doc else "<span></span>"

    page_html = f"""<body>
<div class="site-shell">
{render_topbar(lang, root, "overview-zh.html", "overview-en.html")}
<div class="docs-frame">
  <aside class="aside" aria-label="Documentation Navigation">
    <div class="scroll">{aside_html}</div>
  </aside>
  <main class="docs-main">
    <article class="doc-body">{body_html}</article>
    <nav class="doc-pager" aria-label="Document pagination">{pager_left}{pager_right}</nav>
  </main>
  {outline_block}
</div>
{render_footer(lang, root)}
{render_cmdk(lang)}
</div>
<script src="{root}site.js?v={js_v}"></script>
</body>
</html>"""
    return render_head(f"{title} — KAct Docs", f"KAct Documentation: {title}", lang, "docs", root, css_v) + "\n" + page_html


# ---------- Link & Asset Integrity Checker ----------

def check_site(out_dir: Path) -> list[str]:
    errors: list[str] = []
    html_files = sorted(out_dir.rglob("*.html"))
    if not html_files:
        return ["No HTML files generated"]

    ids_by_file: dict[Path, set[str]] = {}
    for f in html_files:
        ids_by_file[f.resolve()] = set(re.findall(r'\bid="([^"]+)"', f.read_text(encoding="utf-8")))

    attr_re = re.compile(r'\b(?:href|src)="([^"]+)"')
    for f in html_files:
        txt = f.read_text(encoding="utf-8")
        for raw in attr_re.findall(txt):
            if raw.startswith(("http://", "https://", "mailto:", "data:", "javascript:")):
                continue
            path_part, frag = urldefrag(raw)
            path_part = path_part.split("?", 1)[0]
            target = (f.parent / path_part).resolve() if path_part else f.resolve()
            if not target.exists():
                errors.append(f"{f.relative_to(out_dir)} -> missing target '{raw}'")
                continue
            if frag and target.suffix == ".html" and frag not in ids_by_file.get(target, set()):
                errors.append(f"{f.relative_to(out_dir)} -> missing anchor '#{frag}' in {target.relative_to(out_dir)}")

    if not (out_dir / "search.json").exists():
        errors.append("Missing search.json")
    return errors


# ---------- Main Build Pipeline ----------

def short_hash(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()[:8]


def build_site(out_dir: Path, run_check: bool) -> int:
    if out_dir.exists():
        shutil.rmtree(out_dir)
    (out_dir / "en").mkdir(parents=True, exist_ok=True)
    (out_dir / "docs").mkdir(parents=True, exist_ok=True)

    css_src = SITE_SRC / "style.css"
    js_src = SITE_SRC / "site.js"
    css_v = short_hash(css_src)
    js_v = short_hash(js_src)
    shutil.copy2(css_src, out_dir / "style.css")
    shutil.copy2(js_src, out_dir / "site.js")

    fonts_src = SITE_SRC / "fonts"
    if fonts_src.exists():
        shutil.copytree(fonts_src, out_dir / "fonts")

    proto_src = REPO_ROOT / "docs" / "local-build-prototype.html"
    if proto_src.exists():
        shutil.copy2(proto_src, out_dir / "docs" / "local-build-prototype.html")

    tut_src = REPO_ROOT / "docs" / "dashboard-tutorial.html"
    if tut_src.exists():
        shutil.copy2(tut_src, out_dir / "docs" / "dashboard-tutorial.html")

    kact_tut_src = REPO_ROOT / "docs" / "kact-tutorial.html"
    if kact_tut_src.exists():
        shutil.copy2(kact_tut_src, out_dir / "docs" / "kact-tutorial.html")

    shots_src = REPO_ROOT / "docs" / "screenshots"
    if shots_src.exists():
        shutil.copytree(shots_src, out_dir / "docs" / "screenshots")

    (out_dir / "index.html").write_text(render_landing("zh", css_v, js_v), encoding="utf-8")
    (out_dir / "en" / "index.html").write_text(render_landing("en", css_v, js_v), encoding="utf-8")

    search_items: list[dict[str, str]] = [
        {"title": "KAct 首页 · 本地跨平台构建与全栈开发编排", "section": "首页", "url": "index.html", "snippet": "单台 Apple Silicon Mac 6 架构构建、同捆 K3s、Git 代码化虚拟机、本地 GHA 引擎"},
        {"title": "交互工作台 · 32 GiB 波次调度 & 三层 CoW", "section": "首页", "url": "index.html#k-live-studio", "snippet": "32 GiB 宿主机内存保护、Layer 0/1/2 CoW、6 架构路由、TLA+ 与 CBMC 形式化证明"},
        {"title": "KAct English Landing Page", "section": "Home (EN)", "url": "en/index.html", "snippet": "6-Arch Local Cross-Platform Build, Git VM-as-Code, Bundled k3s, Local GHA"},
    ]

    doc_records: list[tuple[str, str, str, list[tuple[int, str, str]]]] = []
    for slug, rel_path, grp, title_zh, _ in DOCS_SPEC:
        src_path = REPO_ROOT / rel_path
        if not src_path.exists():
            continue
        is_zh_doc = slug != "overview-en"
        body_html, toc, first_h1 = markdown_to_html(src_path.read_text(encoding="utf-8"), in_docs_dir=True, is_zh=is_zh_doc)
        display_title = title_zh or first_h1 or slug
        doc_records.append((slug, display_title, body_html, toc))
        plain_snippet = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", body_html)).strip()[:140]
        search_items.append({"title": display_title, "section": grp, "url": f"docs/{slug}.html", "snippet": plain_snippet})
        for lvl, hid, htxt in toc:
            if lvl == 2:
                search_items.append({"title": htxt, "section": display_title, "url": f"docs/{slug}.html#{hid}", "snippet": f"{grp} · {display_title}"})

    for idx, (slug, display_title, body_html, toc) in enumerate(doc_records):
        prev_d = (doc_records[idx - 1][0], doc_records[idx - 1][1]) if idx > 0 else None
        next_d = (doc_records[idx + 1][0], doc_records[idx + 1][1]) if idx + 1 < len(doc_records) else None
        (out_dir / "docs" / f"{slug}.html").write_text(
            render_doc_page(slug, display_title, body_html, toc, prev_d, next_d, css_v, js_v),
            encoding="utf-8",
        )

    (out_dir / "search.json").write_text(json.dumps(search_items, ensure_ascii=False, indent=2), encoding="utf-8")
    (out_dir / ".nojekyll").write_text("", encoding="utf-8")
    print(f"[kact-site] built {len(doc_records) + 2} HTML pages + {len(search_items)} search entries -> {out_dir}")

    if run_check:
        errs = check_site(out_dir)
        if errs:
            print(f"[kact-site] CHECK FAILED ({len(errs)} error(s)):", file=sys.stderr)
            for e in errs[:40]:
                print("  -", e, file=sys.stderr)
            return 1
        print(f"[kact-site] CHECK PASSED: 0 broken links across {len(doc_records) + 2} pages")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Build the KAct static documentation & product site.")
    ap.add_argument("--out", default="build/site", help="Output directory (default: build/site)")
    ap.add_argument("--check", action="store_true", help="Verify all internal links, assets, and anchors")
    args = ap.parse_args()
    out_dir = Path(args.out)
    if not out_dir.is_absolute():
        out_dir = REPO_ROOT / out_dir
    return build_site(out_dir, args.check)


if __name__ == "__main__":
    raise SystemExit(main())
