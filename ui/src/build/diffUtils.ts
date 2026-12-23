// Pure DiffCode-style diff parsing, split-view pairing, word-level intraline diff,
// lightweight syntax highlighting, and collapsible directory tree utilities.

export interface DiffLine {
  kind: "ctx" | "add" | "del" | "meta";
  oldLine: number | null;
  newLine: number | null;
  text: string;
}

export interface DiffHunk {
  id: number;
  header: string;
  oldStart: number;
  oldCount: number;
  newStart: number;
  newCount: number;
  section: string;
  lines: DiffLine[];
}

export interface SplitRow {
  left: DiffLine | null;
  right: DiffLine | null;
  paired: boolean;
}

export interface WordSegment {
  text: string;
  changed: boolean;
}

export interface SyntaxToken {
  text: string;
  cls: "" | "kw" | "str" | "num" | "cmt" | "typ";
}

const HUNK_RE = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(.*)$/;

export function parseUnifiedDiff(raw: string): { hunks: DiffHunk[]; headers: string[] } {
  if (!raw) return { hunks: [], headers: [] };
  const lines = raw.replace(/\r\n/g, "\n").split("\n");
  // Drop single trailing empty line caused by trailing newline
  if (lines.length > 0 && lines[lines.length - 1] === "") lines.pop();

  const headers: string[] = [];
  const hunks: DiffHunk[] = [];
  let cur: DiffHunk | null = null;
  let oldLn = 0;
  let newLn = 0;

  for (const line of lines) {
    const m = HUNK_RE.exec(line);
    if (m) {
      oldLn = Number(m[1]);
      newLn = Number(m[3]);
      cur = {
        id: hunks.length,
        header: line,
        oldStart: oldLn,
        oldCount: m[2] !== undefined ? Number(m[2]) : 1,
        newStart: newLn,
        newCount: m[4] !== undefined ? Number(m[4]) : 1,
        section: (m[5] || "").trim(),
        lines: [],
      };
      hunks.push(cur);
      continue;
    }
    if (!cur) {
      headers.push(line);
      continue;
    }
    if (line.startsWith("+")) {
      cur.lines.push({ kind: "add", oldLine: null, newLine: newLn++, text: line.slice(1) });
    } else if (line.startsWith("-")) {
      cur.lines.push({ kind: "del", oldLine: oldLn++, newLine: null, text: line.slice(1) });
    } else if (line.startsWith("\\")) {
      cur.lines.push({ kind: "meta", oldLine: null, newLine: null, text: line });
    } else {
      cur.lines.push({
        kind: "ctx",
        oldLine: oldLn++,
        newLine: newLn++,
        text: line.startsWith(" ") ? line.slice(1) : line,
      });
    }
  }
  return { hunks, headers };
}

export function buildSplitRows(lines: DiffLine[]): SplitRow[] {
  const rows: SplitRow[] = [];
  let i = 0;
  while (i < lines.length) {
    const ln = lines[i];
    if (ln.kind === "ctx" || ln.kind === "meta") {
      rows.push({ left: ln, right: ln, paired: false });
      i += 1;
      continue;
    }
    const dels: DiffLine[] = [];
    const adds: DiffLine[] = [];
    while (i < lines.length && lines[i].kind === "del") {
      dels.push(lines[i++]);
    }
    while (i < lines.length && lines[i].kind === "add") {
      adds.push(lines[i++]);
    }
    const n = Math.max(dels.length, adds.length);
    for (let k = 0; k < n; k++) {
      const left = k < dels.length ? dels[k] : null;
      const right = k < adds.length ? adds[k] : null;
      rows.push({ left, right, paired: Boolean(left && right) });
    }
  }
  return rows;
}

function splitWordTokens(s: string): string[] {
  const out: string[] = [];
  let i = 0;
  while (i < s.length) {
    const ch = s[i];
    if (/[A-Za-z0-9_]/.test(ch)) {
      let j = i + 1;
      while (j < s.length && /[A-Za-z0-9_]/.test(s[j])) j++;
      out.push(s.slice(i, j));
      i = j;
    } else if (/\s/.test(ch)) {
      let j = i + 1;
      while (j < s.length && /\s/.test(s[j])) j++;
      out.push(s.slice(i, j));
      i = j;
    } else {
      out.push(ch);
      i += 1;
    }
  }
  return out;
}

function mergeSegments(segs: WordSegment[]): WordSegment[] {
  const out: WordSegment[] = [];
  for (const s of segs) {
    if (!s.text) continue;
    const prev = out[out.length - 1];
    if (prev && prev.changed === s.changed) {
      prev.text += s.text;
    } else {
      out.push({ text: s.text, changed: s.changed });
    }
  }
  return out;
}

// Fast token-level intraline diff (common prefix/suffix + bounded DP LCS).
export function computeWordDiff(oldText: string, newText: string): { oldSegs: WordSegment[]; newSegs: WordSegment[] } {
  if (oldText === newText) {
    return {
      oldSegs: [{ text: oldText, changed: false }],
      newSegs: [{ text: newText, changed: false }],
    };
  }
  // Guard very long minified lines from quadratic DP
  if (oldText.length > 600 || newText.length > 600) {
    return {
      oldSegs: [{ text: oldText, changed: true }],
      newSegs: [{ text: newText, changed: true }],
    };
  }
  const a = splitWordTokens(oldText);
  const b = splitWordTokens(newText);

  let prefix = 0;
  while (prefix < a.length && prefix < b.length && a[prefix] === b[prefix]) prefix++;
  let suffix = 0;
  while (
    suffix < a.length - prefix &&
    suffix < b.length - prefix &&
    a[a.length - 1 - suffix] === b[b.length - 1 - suffix]
  ) {
    suffix++;
  }

  const aMid = a.slice(prefix, a.length - suffix);
  const bMid = b.slice(prefix, b.length - suffix);

  const oldSegs: WordSegment[] = [];
  const newSegs: WordSegment[] = [];
  if (prefix > 0) {
    const pTxt = a.slice(0, prefix).join("");
    oldSegs.push({ text: pTxt, changed: false });
    newSegs.push({ text: pTxt, changed: false });
  }

  if (aMid.length === 0 || bMid.length === 0 || aMid.length * bMid.length > 4000) {
    if (aMid.length > 0) oldSegs.push({ text: aMid.join(""), changed: true });
    if (bMid.length > 0) newSegs.push({ text: bMid.join(""), changed: true });
  } else {
    const m = aMid.length;
    const n = bMid.length;
    const dp: number[] = new Array((m + 1) * (n + 1)).fill(0);
    for (let i = m - 1; i >= 0; i--) {
      for (let j = n - 1; j >= 0; j--) {
        if (aMid[i] === bMid[j]) {
          dp[i * (n + 1) + j] = dp[(i + 1) * (n + 1) + (j + 1)] + 1;
        } else {
          const down = dp[(i + 1) * (n + 1) + j];
          const right = dp[i * (n + 1) + (j + 1)];
          dp[i * (n + 1) + j] = down >= right ? down : right;
        }
      }
    }
    let i = 0;
    let j = 0;
    while (i < m && j < n) {
      if (aMid[i] === bMid[j]) {
        oldSegs.push({ text: aMid[i], changed: false });
        newSegs.push({ text: bMid[j], changed: false });
        i++;
        j++;
      } else if (dp[(i + 1) * (n + 1) + j] >= dp[i * (n + 1) + (j + 1)]) {
        oldSegs.push({ text: aMid[i++], changed: true });
      } else {
        newSegs.push({ text: bMid[j++], changed: true });
      }
    }
    while (i < m) oldSegs.push({ text: aMid[i++], changed: true });
    while (j < n) newSegs.push({ text: bMid[j++], changed: true });
  }

  if (suffix > 0) {
    const sTxt = a.slice(a.length - suffix).join("");
    oldSegs.push({ text: sTxt, changed: false });
    newSegs.push({ text: sTxt, changed: false });
  }

  return { oldSegs: mergeSegments(oldSegs), newSegs: mergeSegments(newSegs) };
}

export function detectLang(path: string): string {
  const lower = path.toLowerCase();
  const base = lower.split("/").pop() || "";
  if (base === "makefile" || base === "dockerfile") return "sh";
  const dot = base.lastIndexOf(".");
  if (dot < 0) return "plain";
  const ext = base.slice(dot + 1);
  if (ext === "k") return "k";
  if (ext === "ts" || ext === "tsx" || ext === "js" || ext === "jsx" || ext === "mjs" || ext === "cjs") return "ts";
  if (ext === "rs") return "rust";
  if (ext === "go") return "go";
  if (ext === "py") return "py";
  if (ext === "c" || ext === "h" || ext === "cpp" || ext === "hpp" || ext === "cc") return "c";
  if (ext === "sh" || ext === "bash" || ext === "zsh" || ext === "kcl" || ext === "toml" || ext === "yml" || ext === "yaml") return "hash";
  if (ext === "json") return "json";
  if (ext === "css" || ext === "scss") return "css";
  if (ext === "html" || ext === "xml" || ext === "svg") return "html";
  if (ext === "sql") return "sql";
  return "plain";
}

const KW_SETS: Record<string, Set<string>> = {
  k: new Set([
    "fn", "let", "var", "const", "struct", "enum", "namespace", "import", "from", "return",
    "if", "else", "for", "in", "while", "loop", "break", "continue", "defer", "extern",
    "true", "false", "null", "requires", "ensures", "invariant", "as", "export", "pub", "match",
  ]),
  ts: new Set([
    "import", "export", "from", "function", "const", "let", "var", "return", "if", "else",
    "for", "while", "switch", "case", "break", "continue", "type", "interface", "class",
    "extends", "implements", "async", "await", "new", "try", "catch", "finally", "throw",
    "true", "false", "null", "undefined", "void", "typeof", "keyof", "as", "default", "readonly",
  ]),
  rust: new Set([
    "fn", "let", "mut", "const", "pub", "struct", "enum", "impl", "trait", "use", "mod",
    "return", "if", "else", "for", "in", "while", "loop", "match", "break", "continue",
    "async", "await", "unsafe", "where", "type", "true", "false", "self", "Self", "ref", "as",
  ]),
  go: new Set([
    "package", "import", "func", "var", "const", "type", "struct", "interface", "return",
    "if", "else", "for", "range", "switch", "case", "default", "break", "continue", "defer",
    "go", "chan", "select", "map", "true", "false", "nil",
  ]),
  py: new Set([
    "def", "class", "import", "from", "as", "return", "if", "elif", "else", "for", "in",
    "while", "try", "except", "finally", "with", "yield", "async", "await", "pass", "break",
    "continue", "lambda", "and", "or", "not", "is", "True", "False", "None", "raise",
  ]),
  c: new Set([
    "int", "long", "char", "void", "bool", "float", "double", "unsigned", "signed", "const",
    "static", "struct", "enum", "typedef", "union", "return", "if", "else", "for", "while",
    "do", "switch", "case", "break", "continue", "sizeof", "extern", "inline", "true", "false", "NULL",
  ]),
  hash: new Set([
    "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
    "function", "export", "local", "return", "true", "false", "null", "package", "dependencies",
  ]),
  sql: new Set([
    "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE",
    "TABLE", "INDEX", "PRIMARY", "KEY", "NOT", "NULL", "AND", "OR", "ORDER", "BY", "GROUP",
    "LIMIT", "JOIN", "LEFT", "ON", "AS", "BEGIN", "COMMIT", "ROLLBACK",
    "select", "from", "where", "insert", "into", "values", "update", "set", "delete", "create",
  ]),
};

const SLASH_COMMENT_LANGS = new Set(["k", "ts", "rust", "go", "c", "css"]);
const HASH_COMMENT_LANGS = new Set(["py", "hash", "sh"]);

export function tokenizeSyntax(text: string, lang: string): SyntaxToken[] {
  if (!text || lang === "plain" || text.length > 600) {
    return [{ text, cls: "" }];
  }
  const kws = KW_SETS[lang];
  const slashCmt = SLASH_COMMENT_LANGS.has(lang);
  const hashCmt = HASH_COMMENT_LANGS.has(lang);
  const out: SyntaxToken[] = [];
  let i = 0;

  const push = (t: string, cls: SyntaxToken["cls"]) => {
    const prev = out[out.length - 1];
    if (prev && prev.cls === cls) prev.text += t;
    else out.push({ text: t, cls });
  };

  while (i < text.length) {
    const ch = text[i];
    if (slashCmt && ch === "/" && text[i + 1] === "/") {
      push(text.slice(i), "cmt");
      break;
    }
    if (hashCmt && ch === "#") {
      push(text.slice(i), "cmt");
      break;
    }
    if (lang === "sql" && ch === "-" && text[i + 1] === "-") {
      push(text.slice(i), "cmt");
      break;
    }
    if (ch === '"' || ch === "'" || (lang === "ts" && ch === "`")) {
      let j = i + 1;
      while (j < text.length) {
        if (text[j] === "\\") {
          j += 2;
          continue;
        }
        if (text[j] === ch) {
          j += 1;
          break;
        }
        j += 1;
      }
      push(text.slice(i, j), "str");
      i = j;
      continue;
    }
    if (ch === "@" && /[A-Za-z_]/.test(text[i + 1] || "")) {
      let j = i + 1;
      while (j < text.length && /[A-Za-z0-9_:]/.test(text[j])) j++;
      push(text.slice(i, j), "typ");
      i = j;
      continue;
    }
    if (/[0-9]/.test(ch) && (i === 0 || !/[A-Za-z0-9_]/.test(text[i - 1]))) {
      let j = i + 1;
      while (j < text.length && /[0-9a-fA-FxX._]/.test(text[j])) j++;
      push(text.slice(i, j), "num");
      i = j;
      continue;
    }
    if (/[A-Za-z_]/.test(ch)) {
      let j = i + 1;
      while (j < text.length && /[A-Za-z0-9_]/.test(text[j])) j++;
      const word = text.slice(i, j);
      if (kws && kws.has(word)) {
        push(word, "kw");
      } else if (/^[A-Z][A-Za-z0-9_]*$/.test(word) && word.length > 1) {
        push(word, "typ");
      } else {
        push(word, "");
      }
      i = j;
      continue;
    }
    push(ch, "");
    i += 1;
  }
  return out;
}

export interface FileTreeEntry<T> {
  key: string;
  name: string;
  path: string;
  isDir: boolean;
  children?: FileTreeEntry<T>[];
  item?: T;
}

export function buildFileTree<T extends { path: string }>(items: T[]): FileTreeEntry<T>[] {
  const root: FileTreeEntry<T>[] = [];
  const dirMap = new Map<string, FileTreeEntry<T>>();

  const ensureDir = (dirPath: string): FileTreeEntry<T> => {
    const existing = dirMap.get(dirPath);
    if (existing) return existing;
    const parts = dirPath.split("/");
    const name = parts[parts.length - 1];
    const node: FileTreeEntry<T> = { key: `dir:${dirPath}`, name, path: dirPath, isDir: true, children: [] };
    dirMap.set(dirPath, node);
    if (parts.length === 1) {
      root.push(node);
    } else {
      const parent = ensureDir(parts.slice(0, -1).join("/"));
      parent.children!.push(node);
    }
    return node;
  };

  for (const item of items) {
    const parts = item.path.split("/");
    const name = parts[parts.length - 1];
    const leaf: FileTreeEntry<T> = { key: `file:${item.path}`, name, path: item.path, isDir: false, item };
    if (parts.length === 1) {
      root.push(leaf);
    } else {
      const parent = ensureDir(parts.slice(0, -1).join("/"));
      parent.children!.push(leaf);
    }
  }

  // Compact single-child directory chains (e.g. src/domain -> "src/domain") & sort dirs first
  const compact = (nodes: FileTreeEntry<T>[]): FileTreeEntry<T>[] => {
    const out: FileTreeEntry<T>[] = [];
    for (const n of nodes) {
      if (n.isDir && n.children) {
        let cur = n;
        while (cur.children && cur.children.length === 1 && cur.children[0].isDir) {
          const only = cur.children[0];
          cur = {
            ...only,
            name: `${cur.name}/${only.name}`,
          };
        }
        cur.children = compact(cur.children || []);
        out.push(cur);
      } else {
        out.push(n);
      }
    }
    out.sort((a, b) => {
      if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
      return a.name.localeCompare(b.name);
    });
    return out;
  };

  return compact(root);
}

export function fmtRelTime(unixSec: number, en: boolean): string {
  if (!unixSec) return "—";
  const diff = Math.max(0, Math.floor(Date.now() / 1000) - unixSec);
  if (diff < 60) return en ? `${diff}s ago` : `${diff} 秒前`;
  if (diff < 3600) {
    const m = Math.floor(diff / 60);
    return en ? `${m}m ago` : `${m} 分钟前`;
  }
  if (diff < 86400) {
    const h = Math.floor(diff / 3600);
    return en ? `${h}h ago` : `${h} 小时前`;
  }
  const d = Math.floor(diff / 86400);
  if (d < 30) return en ? `${d}d ago` : `${d} 天前`;
  const dt = new Date(unixSec * 1000);
  return dt.toISOString().slice(0, 10);
}

export function fmtBytes(bytes: number): string {
  if (!bytes || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
}

export function isImagePath(path: string): boolean {
  const lower = path.toLowerCase();
  return (
    lower.endsWith(".png") ||
    lower.endsWith(".jpg") ||
    lower.endsWith(".jpeg") ||
    lower.endsWith(".gif") ||
    lower.endsWith(".webp") ||
    lower.endsWith(".svg") ||
    lower.endsWith(".ico") ||
    lower.endsWith(".bmp")
  );
}

export function isMarkdownPath(path: string): boolean {
  const lower = path.toLowerCase();
  return lower.endsWith(".md") || lower.endsWith(".markdown") || lower.endsWith(".mdx");
}

function buildPatchHeader(path: string, headers: string[]): string[] {
  const hasFrom = headers.some((h) => h.startsWith("--- "));
  const hasTo = headers.some((h) => h.startsWith("+++ "));
  if (hasFrom && hasTo) {
    return headers.filter(
      (h) =>
        h.startsWith("diff --git ") ||
        h.startsWith("old mode ") ||
        h.startsWith("new mode ") ||
        h.startsWith("deleted file mode ") ||
        h.startsWith("new file mode ") ||
        h.startsWith("rename from ") ||
        h.startsWith("rename to ") ||
        h.startsWith("index ") ||
        h.startsWith("--- ") ||
        h.startsWith("+++ "),
    );
  }
  return [`diff --git a/${path} b/${path}`, `--- a/${path}`, `+++ b/${path}`];
}

// Build a valid `git apply` unified patch for a single hunk.
export function buildHunkPatch(path: string, hunk: DiffHunk, headers: string[]): string {
  const out = [...buildPatchHeader(path, headers)];
  out.push(hunk.header);
  for (const ln of hunk.lines) {
    if (ln.kind === "add") out.push(`+${ln.text}`);
    else if (ln.kind === "del") out.push(`-${ln.text}`);
    else if (ln.kind === "meta") out.push(ln.text);
    else out.push(` ${ln.text}`);
  }
  return `${out.join("\n")}\n`;
}

// Build a valid `git apply` unified patch containing ONLY selected changed lines inside a hunk.
// - For forward (`stage`): unselected `-` becomes context ` `, unselected `+` is omitted.
// - For reverse (`unstage` / `discard` with `-R`): unselected `+` becomes context ` `, unselected `-` is omitted.
export function buildSelectedLinesPatch(
  path: string,
  hunk: DiffHunk,
  selectedIndices: Set<number>,
  mode: "stage" | "unstage" | "discard",
  headers: string[],
): string | null {
  const reverse = mode === "unstage" || mode === "discard";
  const body: string[] = [];
  let oldCount = 0;
  let newCount = 0;
  let changedSelected = 0;

  for (let i = 0; i < hunk.lines.length; i++) {
    const ln = hunk.lines[i];
    if (ln.kind === "meta") {
      body.push(ln.text);
      continue;
    }
    if (ln.kind === "ctx") {
      body.push(` ${ln.text}`);
      oldCount++;
      newCount++;
      continue;
    }
    const picked = selectedIndices.has(i);
    if (ln.kind === "add") {
      if (picked) {
        body.push(`+${ln.text}`);
        newCount++;
        changedSelected++;
      } else if (reverse) {
        // Reverse apply (`-R`) matches existing `+` lines in target; unselected `+` stays as context.
        body.push(` ${ln.text}`);
        oldCount++;
        newCount++;
      }
    } else if (ln.kind === "del") {
      if (picked) {
        body.push(`-${ln.text}`);
        oldCount++;
        changedSelected++;
      } else if (!reverse) {
        // Forward apply matches original `-` lines in index; unselected `-` stays as context.
        body.push(` ${ln.text}`);
        oldCount++;
        newCount++;
      }
    }
  }

  if (changedSelected === 0) return null;
  const out = [...buildPatchHeader(path, headers)];
  out.push(`@@ -${hunk.oldStart},${oldCount} +${hunk.newStart},${newCount} @@`);
  out.push(...body);
  return `${out.join("\n")}\n`;
}

export interface GraphEdge {
  fromLane: number;
  toLane: number;
  colorIdx: number;
  kind: "pass" | "out" | "merge";
}

export interface CommitGraphRow {
  sha: string;
  lane: number;
  colorIdx: number;
  maxLanes: number;
  edges: GraphEdge[];
}

// Compute compact SVG topological commit graph lanes & parent edges for Git Graph view.
export function computeCommitGraph(commits: Array<{ sha: string; parents?: string[] }>): CommitGraphRow[] {
  const active: Array<string | null> = [];
  const laneColors: number[] = [];
  let nextColor = 0;
  const rows: CommitGraphRow[] = [];

  const allocColor = () => {
    const c = nextColor % 6;
    nextColor++;
    return c;
  };

  for (const c of commits) {
    let lane = active.indexOf(c.sha);
    if (lane === -1) {
      lane = active.indexOf(null);
      if (lane === -1) {
        lane = active.length;
        active.push(c.sha);
        laneColors.push(allocColor());
      } else {
        active[lane] = c.sha;
        laneColors[lane] = allocColor();
      }
    }
    const colorIdx = laneColors[lane] ?? 0;
    const parents = c.parents || [];
    const edges: GraphEdge[] = [];

    // Pass-through edges for all other active lanes
    for (let l = 0; l < active.length; l++) {
      if (l === lane) continue;
      if (active[l] === c.sha) {
        // Collapse duplicate pointer into this commit node
        edges.push({ fromLane: l, toLane: lane, colorIdx: laneColors[l] ?? 0, kind: "merge" });
        active[l] = null;
      } else if (active[l] !== null) {
        edges.push({ fromLane: l, toLane: l, colorIdx: laneColors[l] ?? 0, kind: "pass" });
      }
    }

    if (parents.length === 0) {
      active[lane] = null;
    } else {
      const p0 = parents[0];
      const existingP0 = active.indexOf(p0);
      if (existingP0 !== -1 && existingP0 !== lane) {
        edges.push({ fromLane: lane, toLane: existingP0, colorIdx, kind: "out" });
        active[lane] = null;
      } else {
        active[lane] = p0;
        edges.push({ fromLane: lane, toLane: lane, colorIdx, kind: "out" });
      }
      for (let pi = 1; pi < parents.length; pi++) {
        const p = parents[pi];
        let target = active.indexOf(p);
        let pColor = colorIdx;
        if (target === -1) {
          target = active.indexOf(null);
          pColor = allocColor();
          if (target === -1) {
            target = active.length;
            active.push(p);
            laneColors.push(pColor);
          } else {
            active[target] = p;
            laneColors[target] = pColor;
          }
        } else {
          pColor = laneColors[target] ?? colorIdx;
        }
        edges.push({ fromLane: lane, toLane: target, colorIdx: pColor, kind: "merge" });
      }
    }

    while (active.length > 0 && active[active.length - 1] === null) {
      active.pop();
      laneColors.pop();
    }

    const maxLaneSeen = Math.max(
      lane + 1,
      active.length,
      ...edges.map((e) => Math.max(e.fromLane, e.toLane) + 1),
    );
    rows.push({ sha: c.sha, lane, colorIdx, maxLanes: maxLaneSeen, edges });
  }
  return rows;
}

function escapeHtml(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function renderInlineMd(raw: string): string {
  let s = escapeHtml(raw);
  // Inline code
  s = s.replace(/`([^`]+)`/g, "<code>$1</code>");
  // Bold + italic
  s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
  s = s.replace(/\*([^*]+)\*/g, "<em>$1</em>");
  s = s.replace(/~~([^~]+)~~/g, "<del>$1</del>");
  // Safe links (http/https/relative/# only — never javascript:)
  s = s.replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_m, text, url) => {
    const trimmed = String(url).trim();
    if (/^(https?:\/\/|\/|#|\.\.?\/)/i.test(trimmed)) {
      return `<a href="${trimmed}" target="_blank" rel="noopener noreferrer">${text}</a>`;
    }
    return `${text} (${trimmed})`;
  });
  return s;
}

// XSS-safe Markdown live preview renderer for `.md` files (zero external dependencies).
export function renderSafeMarkdownHtml(md: string): string {
  const lines = md.replace(/\r\n/g, "\n").split("\n");
  const out: string[] = [];
  let inCode = false;
  let codeBuf: string[] = [];
  let inUl = false;
  let inOl = false;

  const closeLists = () => {
    if (inUl) {
      out.push("</ul>");
      inUl = false;
    }
    if (inOl) {
      out.push("</ol>");
      inOl = false;
    }
  };

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.trim().startsWith("```")) {
      closeLists();
      if (!inCode) {
        inCode = true;
        codeBuf = [];
      } else {
        out.push(`<pre class="md-pre"><code>${escapeHtml(codeBuf.join("\n"))}</code></pre>`);
        inCode = false;
      }
      continue;
    }
    if (inCode) {
      codeBuf.push(line);
      continue;
    }

    const trimmed = line.trim();
    if (!trimmed) {
      closeLists();
      continue;
    }

    // GFM Table
    if (trimmed.includes("|") && i + 1 < lines.length && /^\|?[\s:-]+\|[\s|:-]*$/.test(lines[i + 1].trim())) {
      closeLists();
      const splitRow = (r: string) =>
        r
          .trim()
          .replace(/^\|/, "")
          .replace(/\|$/, "")
          .split("|")
          .map((c) => c.trim());
      const headers = splitRow(trimmed);
      i += 2;
      const bodyRows: string[][] = [];
      while (i < lines.length && lines[i].trim().includes("|")) {
        bodyRows.push(splitRow(lines[i]));
        i++;
      }
      i--;
      out.push(
        `<div class="md-table-wrap"><table class="md-table"><thead><tr>${headers
          .map((h) => `<th>${renderInlineMd(h)}</th>`)
          .join("")}</tr></thead><tbody>${bodyRows
          .map((r) => `<tr>${r.map((c) => `<td>${renderInlineMd(c)}</td>`).join("")}</tr>`)
          .join("")}</tbody></table></div>`,
      );
      continue;
    }

    // Headings
    const hm = /^(#{1,6})\s+(.*)$/.exec(trimmed);
    if (hm) {
      closeLists();
      const lvl = hm[1].length;
      out.push(`<h${lvl}>${renderInlineMd(hm[2])}</h${lvl}>`);
      continue;
    }

    // Horizontal rule
    if (/^(-{3,}|\*{3,}|_{3,})$/.test(trimmed)) {
      closeLists();
      out.push("<hr/>");
      continue;
    }

    // Blockquote
    if (trimmed.startsWith(">")) {
      closeLists();
      out.push(`<blockquote>${renderInlineMd(trimmed.replace(/^>\s?/, ""))}</blockquote>`);
      continue;
    }

    // Unordered / task list
    const ulm = /^[-*+]\s+(.*)$/.exec(trimmed);
    if (ulm) {
      if (inOl) {
        out.push("</ol>");
        inOl = false;
      }
      if (!inUl) {
        out.push("<ul>");
        inUl = true;
      }
      const item = ulm[1]
        .replace(/^\[x\]\s+/i, "☑ ")
        .replace(/^\[\s\]\s+/, "☐ ");
      out.push(`<li>${renderInlineMd(item)}</li>`);
      continue;
    }

    // Ordered list
    const olm = /^\d+\.\s+(.*)$/.exec(trimmed);
    if (olm) {
      if (inUl) {
        out.push("</ul>");
        inUl = false;
      }
      if (!inOl) {
        out.push("<ol>");
        inOl = true;
      }
      out.push(`<li>${renderInlineMd(olm[1])}</li>`);
      continue;
    }

    closeLists();
    out.push(`<p>${renderInlineMd(trimmed)}</p>`);
  }

  if (inCode) {
    out.push(`<pre class="md-pre"><code>${escapeHtml(codeBuf.join("\n"))}</code></pre>`);
  }
  closeLists();
  return out.join("\n");
}
