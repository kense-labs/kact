import { useMemo, useState } from "react";
import { Badge, Button, Input, KenseIcons } from "@kense/ui";
import type {
  DiffBlameLine,
  DiffBlobResponse,
  DiffCommitFile,
  DiffLogEntry,
  DiffSearchMatch,
} from "./types";
import {
  computeCommitGraph,
  detectLang,
  fmtBytes,
  fmtRelTime,
  renderSafeMarkdownHtml,
  tokenizeSyntax,
} from "./diffUtils";

const GRAPH_COLORS = [
  "var(--brand)",
  "var(--success-strong)",
  "var(--warning-strong)",
  "var(--info-strong, #3b82f6)",
  "#a855f7",
  "#ec4899",
];

/* ---- 1. Image Diff Panel (Side-by-Side / Swipe Slider / Onion Skin) ---- */
export function ImageDiffPanel({
  before,
  after,
  loading,
  t,
}: {
  before: DiffBlobResponse | null;
  after: DiffBlobResponse | null;
  loading: boolean;
  t: (zh: string, en: string) => string;
}) {
  const [mode, setMode] = useState<"side" | "swipe" | "onion">("side");
  const [slider, setSlider] = useState(50);

  const beforeUrl =
    before?.exists && before.encoding === "base64" && before.data
      ? `data:${before.mime};base64,${before.data}`
      : "";
  const afterUrl =
    after?.exists && after.encoding === "base64" && after.data
      ? `data:${after.mime};base64,${after.data}`
      : "";

  if (loading && !beforeUrl && !afterUrl) {
    return <div className="py-12 text-center text-label text-fg-subtle">{t("正在加载图片对比…", "Loading image diff…")}</div>;
  }

  const deltaBytes = (after?.bytes || 0) - (before?.bytes || 0);

  return (
    <div className="p-4 flex flex-col gap-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="diff-seg">
          <button type="button" className={`diff-seg-btn${mode === "side" ? " active" : ""}`} onClick={() => setMode("side")}>
            {t("并排对比", "Side-by-Side")}
          </button>
          <button
            type="button"
            className={`diff-seg-btn${mode === "swipe" ? " active" : ""}`}
            disabled={!beforeUrl || !afterUrl}
            onClick={() => setMode("swipe")}
          >
            {t("滑块对比", "Swipe")}
          </button>
          <button
            type="button"
            className={`diff-seg-btn${mode === "onion" ? " active" : ""}`}
            disabled={!beforeUrl || !afterUrl}
            onClick={() => setMode("onion")}
          >
            {t("叠层透明", "Onion Skin")}
          </button>
        </div>
        <div className="flex items-center gap-2 font-mono text-label text-fg-subtle">
          <span>{t("旧", "Old")}: {before?.exists ? fmtBytes(before.bytes) : "—"}</span>
          <span>→</span>
          <span>{t("新", "New")}: {after?.exists ? fmtBytes(after.bytes) : "—"}</span>
          {deltaBytes !== 0 && (
            <span className={deltaBytes > 0 ? "diff-stat-add" : "diff-stat-del"}>
              ({deltaBytes > 0 ? "+" : ""}{fmtBytes(Math.abs(deltaBytes))})
            </span>
          )}
        </div>
      </div>

      {mode === "side" && (
        <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
          <div className="diff-img-card">
            <div className="diff-img-card-hdr text-fg-danger">{t("变更前 (Before)", "Before")}</div>
            <div className="diff-img-stage">
              {beforeUrl ? (
                <img src={beforeUrl} alt="Before" className="max-h-[420px] max-w-full object-contain" />
              ) : (
                <span className="text-label text-fg-subtle">{t("新增图片（旧版本不存在）", "Added image (no previous version)")}</span>
              )}
            </div>
          </div>
          <div className="diff-img-card">
            <div className="diff-img-card-hdr text-fg-success">{t("变更后 (After)", "After")}</div>
            <div className="diff-img-stage">
              {afterUrl ? (
                <img src={afterUrl} alt="After" className="max-h-[420px] max-w-full object-contain" />
              ) : (
                <span className="text-label text-fg-subtle">{t("已删除图片", "Deleted image")}</span>
              )}
            </div>
          </div>
        </div>
      )}

      {mode === "swipe" && beforeUrl && afterUrl && (
        <div className="flex flex-col items-center gap-3">
          <div className="diff-img-overlay-wrap">
            <img src={afterUrl} alt="After" className="block max-h-[460px] max-w-full object-contain" />
            <div className="diff-img-swipe-top" style={{ clipPath: `inset(0 ${100 - slider}% 0 0)` }}>
              <img src={beforeUrl} alt="Before" className="block max-h-[460px] max-w-full object-contain" />
            </div>
            <div className="diff-img-divider" style={{ left: `${slider}%` }} />
          </div>
          <div className="flex items-center gap-3 w-full max-w-md text-label text-fg-subtle">
            <span>{t("旧", "Before")}</span>
            <input
              type="range"
              min={0}
              max={100}
              value={slider}
              onChange={(e) => setSlider(Number(e.target.value))}
              className="flex-1"
            />
            <span>{t("新", "After")}</span>
          </div>
        </div>
      )}

      {mode === "onion" && beforeUrl && afterUrl && (
        <div className="flex flex-col items-center gap-3">
          <div className="diff-img-overlay-wrap">
            <img src={beforeUrl} alt="Before" className="block max-h-[460px] max-w-full object-contain" />
            <img
              src={afterUrl}
              alt="After"
              className="diff-img-onion-top max-h-[460px] max-w-full object-contain"
              style={{ opacity: slider / 100 }}
            />
          </div>
          <div className="flex items-center gap-3 w-full max-w-md text-label text-fg-subtle">
            <span>{t("旧 0%", "Before 0%")}</span>
            <input
              type="range"
              min={0}
              max={100}
              value={slider}
              onChange={(e) => setSlider(Number(e.target.value))}
              className="flex-1"
            />
            <span>{t("新", "After")} {slider}%</span>
          </div>
        </div>
      )}
    </div>
  );
}

/* ---- 2. Markdown Live Preview Panel ---- */
export function MarkdownPreviewPanel({
  text,
  loading,
  revLabel,
  t,
}: {
  text: string;
  loading: boolean;
  revLabel: string;
  t: (zh: string, en: string) => string;
}) {
  const html = useMemo(() => renderSafeMarkdownHtml(text || ""), [text]);
  if (loading && !text) {
    return <div className="py-12 text-center text-label text-fg-subtle">{t("正在渲染 Markdown 预览…", "Rendering Markdown preview…")}</div>;
  }
  return (
    <div className="p-5">
      <div className="flex items-center justify-between mb-3 pb-2 border-b border-border-subtle text-label text-fg-subtle">
        <span>{t("Markdown 实时预览（只读安全渲染）", "Markdown Live Preview (Safe Read-Only Render)")}</span>
        <Badge variant="soft" size="sm" color="gray">{revLabel}</Badge>
      </div>
      <div className="md-preview" dangerouslySetInnerHTML={{ __html: html }} />
    </div>
  );
}

/* ---- 3. Git Blame (Annotate) Panel ---- */
export function BlamePanel({
  path,
  lines,
  truncated,
  loading,
  error,
  en,
  onOpenCommit,
  t,
}: {
  path: string;
  lines: DiffBlameLine[];
  truncated: boolean;
  loading: boolean;
  error: string;
  en: boolean;
  onOpenCommit: (sha: string) => void;
  t: (zh: string, en: string) => string;
}) {
  const lang = useMemo(() => detectLang(path), [path]);
  const { minTs, maxTs } = useMemo(() => {
    let mn = Number.MAX_SAFE_INTEGER;
    let mx = 0;
    for (const l of lines) {
      if (l.timestamp > 0) {
        if (l.timestamp < mn) mn = l.timestamp;
        if (l.timestamp > mx) mx = l.timestamp;
      }
    }
    return { minTs: mn === Number.MAX_SAFE_INTEGER ? 0 : mn, maxTs: mx };
  }, [lines]);

  if (loading && lines.length === 0) {
    return <div className="py-12 text-center text-label text-fg-subtle">{t("正在加载 Git Blame 逐行追溯…", "Loading Git Blame annotations…")}</div>;
  }
  if (error) {
    return <div className="p-6 text-center text-label text-fg-danger">{error}</div>;
  }
  if (lines.length === 0) {
    return <div className="py-12 text-center text-label text-fg-subtle">{t("暂无 Blame 记录（文件可能尚未提交）", "No blame annotations (file may be untracked)")}</div>;
  }

  return (
    <div className="flex flex-col">
      {truncated && (
        <div className="px-3 py-1.5 bg-warning-surface text-fg-warning text-label border-b border-border-subtle">
          {t("仅显示前 5,000 行 Blame 标注以保持流畅。", "Showing first 5,000 blame lines for smooth performance.")}
        </div>
      )}
      {lines.map((ln, idx) => {
        const sameAsPrev = idx > 0 && lines[idx - 1].sha === ln.sha;
        const isUncommitted = /^0+$/.test(ln.sha);
        const recency =
          maxTs > minTs && ln.timestamp > 0 ? Math.max(0.08, (ln.timestamp - minTs) / (maxTs - minTs)) : 0.2;
        const toks = tokenizeSyntax(ln.text, lang);
        return (
          <div key={ln.line} className={`diff-blame-row${sameAsPrev ? " grouped" : ""}`}>
            <div
              className="diff-blame-gutter"
              title={`${ln.shortSha} · ${ln.author} · ${fmtRelTime(ln.timestamp, en)}\n${ln.summary}`}
              style={{
                borderLeftColor: isUncommitted
                  ? "var(--warning-strong)"
                  : `color-mix(in srgb, var(--brand) ${Math.round(recency * 85)}%, var(--border))`,
              }}
            >
              {!sameAsPrev ? (
                <>
                  {isUncommitted ? (
                    <span className="font-mono text-[11px] text-fg-warning">uncomm.</span>
                  ) : (
                    <button
                      type="button"
                      className="diff-blame-sha"
                      onClick={() => onOpenCommit(ln.sha)}
                    >
                      {ln.shortSha}
                    </button>
                  )}
                  <span className="truncate text-[11px] text-fg-muted flex-1">{ln.author}</span>
                  <span className="text-[10.5px] text-fg-subtle flex-none">{fmtRelTime(ln.timestamp, en)}</span>
                </>
              ) : (
                <span className="text-[10.5px] text-fg-subtle opacity-35">│</span>
              )}
            </div>
            <span className="diff-ln">{ln.line}</span>
            <span className="diff-code-cell">
              {toks.map((tk, ti) =>
                tk.cls ? (
                  <span key={ti} className={`diff-tok-${tk.cls}`}>{tk.text}</span>
                ) : (
                  <span key={ti}>{tk.text}</span>
                ),
              )}
            </span>
          </div>
        );
      })}
    </div>
  );
}

/* ---- 4. SVG Topological Commit Graph List ---- */
export function CommitGraphList({
  commits,
  activeSha,
  commitFiles,
  commitLoading,
  activeFileKey,
  en,
  onSelectCommit,
  onSelectFile,
  t,
}: {
  commits: DiffLogEntry[];
  activeSha: string;
  commitFiles: DiffCommitFile[];
  commitLoading: boolean;
  activeFileKey: string;
  en: boolean;
  onSelectCommit: (sha: string) => void;
  onSelectFile: (sha: string, f: DiffCommitFile) => void;
  t: (zh: string, en: string) => string;
}) {
  const graphRows = useMemo(() => computeCommitGraph(commits), [commits]);
  const laneStep = 13;
  const rowH = 54;
  const cy = 20;

  return (
    <div className="flex flex-col">
      {commits.map((c, idx) => {
        const g = graphRows[idx];
        const isSel = c.sha === activeSha;
        const svgW = Math.max(24, Math.min(78, (g?.maxLanes || 1) * laneStep + 10));
        const cx = 10 + (g?.lane || 0) * laneStep;
        const nodeColor = GRAPH_COLORS[(g?.colorIdx || 0) % GRAPH_COLORS.length];
        const refParts = c.refs ? c.refs.split(",").map((x) => x.trim()).filter(Boolean) : [];

        return (
          <div key={c.sha} className={`diff-commit-block${isSel ? " active" : ""}`}>
            <button type="button" className="diff-graph-row" onClick={() => onSelectCommit(c.sha)}>
              <svg width={svgW} height={rowH} className="flex-none" aria-hidden="true">
                {idx > 0 && (
                  <line x1={cx} y1={0} x2={cx} y2={cy} stroke={nodeColor} strokeWidth={1.75} opacity={0.6} />
                )}
                {(g?.edges || []).map((e, ei) => {
                  const x1 = 10 + e.fromLane * laneStep;
                  const x2 = 10 + e.toLane * laneStep;
                  const col = GRAPH_COLORS[e.colorIdx % GRAPH_COLORS.length];
                  if (e.kind === "pass") {
                    return <line key={ei} x1={x1} y1={0} x2={x2} y2={rowH} stroke={col} strokeWidth={1.5} opacity={0.55} />;
                  }
                  if (x1 === x2) {
                    return <line key={ei} x1={x1} y1={cy} x2={x2} y2={rowH} stroke={col} strokeWidth={1.75} opacity={0.85} />;
                  }
                  const d = `M ${x1} ${cy} C ${x1} ${cy + 16}, ${x2} ${rowH - 14}, ${x2} ${rowH}`;
                  return <path key={ei} d={d} fill="none" stroke={col} strokeWidth={1.65} opacity={0.85} />;
                })}
                <circle
                  cx={cx}
                  cy={cy}
                  r={isSel ? 4.5 : 3.6}
                  fill={isSel ? nodeColor : "var(--surface-floating)"}
                  stroke={nodeColor}
                  strokeWidth={2}
                />
              </svg>
              <div className="flex-1 min-w-0 py-1.5 pr-2">
                <div className="flex items-center justify-between gap-2">
                  <span className="font-mono text-[11.5px] font-semibold text-fg-brand">{c.shortSha}</span>
                  <span className="text-[11px] text-fg-subtle flex-none">{fmtRelTime(c.timestamp, en)}</span>
                </div>
                <div className="text-label font-medium text-fg-default truncate text-left">{c.subject}</div>
                <div className="flex items-center gap-1 mt-0.5 flex-wrap">
                  <span className="text-[11px] text-fg-subtle truncate max-w-[110px]">{c.author}</span>
                  {refParts.slice(0, 2).map((rp) => (
                    <Badge
                      key={rp}
                      variant="soft"
                      size="sm"
                      status={rp.includes("HEAD") ? "success" : rp.startsWith("tag:") ? "warning" : "info"}
                      className="max-w-[130px] truncate"
                    >
                      {rp.replace(/^HEAD -> /, "HEAD·")}
                    </Badge>
                  ))}
                </div>
              </div>
            </button>
            {isSel && (
              <div className="diff-commit-files">
                {commitLoading ? (
                  <div className="px-3 py-2 text-[11.5px] text-fg-subtle">{t("读取变更文件…", "Loading changed files…")}</div>
                ) : commitFiles.length === 0 ? (
                  <div className="px-3 py-2 text-[11.5px] text-fg-subtle">{t("无文件变更", "No changed files")}</div>
                ) : (
                  commitFiles.map((cf) => {
                    const key = `commit:${c.sha}:${cf.path}`;
                    const active = activeFileKey === key;
                    return (
                      <button
                        key={key}
                        type="button"
                        className={`diff-file-row${active ? " active" : ""}`}
                        onClick={() => onSelectFile(c.sha, cf)}
                      >
                        <span className={`diff-code ${cf.status === "A" ? "diff-code-add" : cf.status === "D" ? "diff-code-del" : cf.status === "R" ? "diff-code-ren" : "diff-code-mod"}`}>
                          {cf.status || "M"}
                        </span>
                        <span className="diff-file-name">
                          <span className="truncate">{cf.path}</span>
                        </span>
                        <span className="diff-file-stat">
                          {cf.binary ? (
                            <span className="text-fg-subtle">BIN</span>
                          ) : (
                            <>
                              {cf.additions > 0 && <span className="diff-stat-add">+{cf.additions}</span>}
                              {cf.deletions > 0 && <span className="diff-stat-del">-{cf.deletions}</span>}
                            </>
                          )}
                        </span>
                      </button>
                    );
                  })
                )}
              </div>
            )}
          </div>
        );
      })}
    </div>
  );
}

/* ---- 5. Global Repo/Changes Search Drawer ---- */
export function GlobalSearchPanel({
  query,
  scope,
  matches,
  loading,
  onQueryChange,
  onScopeChange,
  onSearch,
  onSelectMatch,
  onClose,
  t,
}: {
  query: string;
  scope: "changes" | "repo";
  matches: DiffSearchMatch[];
  loading: boolean;
  onQueryChange: (q: string) => void;
  onScopeChange: (s: "changes" | "repo") => void;
  onSearch: () => void;
  onSelectMatch: (m: DiffSearchMatch) => void;
  onClose: () => void;
  t: (zh: string, en: string) => string;
}) {
  return (
    <div className="diff-search-drawer">
      <form
        className="flex flex-wrap items-center gap-2 p-2.5 border-b border-border-subtle bg-surface-raised"
        onSubmit={(e) => {
          e.preventDefault();
          onSearch();
        }}
      >
        <KenseIcons.search size={14} className="text-fg-subtle flex-none" />
        <div className="flex-1 min-w-[180px]">
          <Input
            size="sm"
            autoFocus
            placeholder={t("全文检索代码（支持变更文件或全仓库）…", "Search across changed files or entire repository…")}
            value={query}
            onChange={(e) => onQueryChange(e.target.value)}
          />
        </div>
        <div className="diff-seg">
          <button
            type="button"
            className={`diff-seg-btn${scope === "changes" ? " active" : ""}`}
            onClick={() => onScopeChange("changes")}
          >
            {t("变更文件", "Changed")}
          </button>
          <button
            type="button"
            className={`diff-seg-btn${scope === "repo" ? " active" : ""}`}
            onClick={() => onScopeChange("repo")}
          >
            {t("全仓库", "Whole Repo")}
          </button>
        </div>
        <Button type="submit" variant="primary" size="xs" disabled={loading || !query.trim()}>
          {loading ? t("搜索中…", "Searching…") : t("搜索", "Search")}
        </Button>
        <Button type="button" variant="ghost" size="xs" iconOnly aria-label="Close search" onClick={onClose}>
          <KenseIcons.close size={13} />
        </Button>
      </form>
      <div className="max-h-56 overflow-y-auto divide-y divide-border-subtle">
        {matches.length === 0 ? (
          <div className="py-5 text-center text-label text-fg-subtle">
            {loading ? t("正在无锁检索…", "Searching lock-free…") : t("输入关键词后回车搜索", "Type a query and press Enter")}
          </div>
        ) : (
          matches.map((m, i) => (
            <button
              key={`${m.path}:${m.line}:${i}`}
              type="button"
              className="diff-search-hit"
              onClick={() => onSelectMatch(m)}
            >
              <span className="font-mono text-[11.5px] font-semibold text-fg-brand shrink-0">
                {m.path}:{m.line}
              </span>
              <span className="font-mono text-[11.5px] text-fg-muted truncate">{m.text.trim()}</span>
            </button>
          ))
        )}
      </div>
    </div>
  );
}
