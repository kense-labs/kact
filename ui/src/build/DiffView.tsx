import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Alert,
  AlertIcon,
  AlertTitle,
  Badge,
  Button,
  Card,
  CardContent,
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  Empty,
  EmptyDescription,
  EmptyHeader,
  EmptyMedia,
  EmptyTitle,
  Input,
  KenseIcons,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  Tooltip,
} from "@kense/ui";
import {
  apiGet,
  apiPost,
  type DiffBlameResponse,
  type DiffBlobResponse,
  type DiffCommitDetailResponse,
  type DiffCommitFile,
  type DiffCompareResponse,
  type DiffFileResponse,
  type DiffLogEntry,
  type DiffLogResponse,
  type DiffRefsResponse,
  type DiffSearchMatch,
  type DiffSearchResponse,
  type DiffStashEntry,
  type DiffStashesResponse,
  type DiffStashShowResponse,
  type DiffStatusFile,
  type DiffStatusResponse,
  type ProjectInfo,
} from "./types";
import {
  buildFileTree,
  buildHunkPatch,
  buildSelectedLinesPatch,
  buildSplitRows,
  computeWordDiff,
  detectLang,
  fmtRelTime,
  isImagePath,
  isMarkdownPath,
  parseUnifiedDiff,
  tokenizeSyntax,
  type DiffHunk,
  type DiffLine,
  type FileTreeEntry,
  type WordSegment,
} from "./diffUtils";
import {
  BlamePanel,
  CommitGraphList,
  GlobalSearchPanel,
  ImageDiffPanel,
  MarkdownPreviewPanel,
} from "./DiffPanels";

export interface DiffViewProps {
  projects: ProjectInfo[];
  initialProject?: string;
  initialDir?: string;
  en: boolean;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}

type DiffScope = "unstaged" | "staged" | "untracked" | "commit" | "branch" | "stash";
type PanelMode = "working" | "compare" | "graph" | "stashes";
type LayoutMode = "split" | "unified";
type ViewerMode = "diff" | "blame" | "fileHistory" | "markdown" | "image";
type ScopeFilter = "all" | "staged" | "unstaged" | "untracked" | "conflict";

interface SelectableFile {
  key: string;
  path: string;
  oldPath: string;
  scope: DiffScope;
  code: string;
  additions: number;
  deletions: number;
  binary: boolean;
  commit?: string;
  baseRef?: string;
  stashRef?: string;
}

const DEFAULT_WORKSPACE_SENTINEL = "__workspace__";

function codeBadgeClass(code: string): string {
  if (code === "A" || code === "?") return "diff-code diff-code-add";
  if (code === "D") return "diff-code diff-code-del";
  if (code === "R" || code === "C") return "diff-code diff-code-ren";
  if (code === "U") return "diff-code diff-code-con";
  return "diff-code diff-code-mod";
}

function renderHighlightedText(text: string, lang: string, findQ: string, keyPrefix: string) {
  if (findQ) {
    const low = text.toLowerCase();
    const qLow = findQ.toLowerCase();
    if (low.includes(qLow)) {
      const parts: Array<{ s: string; hit: boolean }> = [];
      let pos = 0;
      while (pos < text.length) {
        const idx = low.indexOf(qLow, pos);
        if (idx < 0) {
          parts.push({ s: text.slice(pos), hit: false });
          break;
        }
        if (idx > pos) parts.push({ s: text.slice(pos, idx), hit: false });
        parts.push({ s: text.slice(idx, idx + findQ.length), hit: true });
        pos = idx + findQ.length;
      }
      return parts.map((p, i) =>
        p.hit ? (
          <mark key={`${keyPrefix}-f-${i}`} className="diff-find-hit">{p.s}</mark>
        ) : (
          <span key={`${keyPrefix}-n-${i}`}>{p.s}</span>
        ),
      );
    }
  }
  const toks = tokenizeSyntax(text, lang);
  return toks.map((tk, idx) =>
    tk.cls ? (
      <span key={`${keyPrefix}-${idx}`} className={`diff-tok-${tk.cls}`}>{tk.text}</span>
    ) : (
      <span key={`${keyPrefix}-${idx}`}>{tk.text}</span>
    ),
  );
}

function renderWordSegments(segs: WordSegment[], kind: "add" | "del", lang: string, findQ: string, keyPrefix: string) {
  return segs.map((seg, idx) =>
    seg.changed ? (
      <mark key={`${keyPrefix}-w-${idx}`} className={kind === "add" ? "diff-word-add" : "diff-word-del"}>
        {renderHighlightedText(seg.text, lang, findQ, `${keyPrefix}-ws-${idx}`)}
      </mark>
    ) : (
      <span key={`${keyPrefix}-u-${idx}`}>{renderHighlightedText(seg.text, lang, findQ, `${keyPrefix}-us-${idx}`)}</span>
    ),
  );
}

function buildQuery(params: Record<string, string | number | boolean | undefined>): string {
  const parts: string[] = [];
  for (const [k, v] of Object.entries(params)) {
    if (v === undefined || v === "") continue;
    parts.push(`${encodeURIComponent(k)}=${encodeURIComponent(String(v))}`);
  }
  return parts.length > 0 ? `?${parts.join("&")}` : "";
}

export function DiffView({ projects, initialProject, initialDir, en, toast, t }: DiffViewProps) {
  // Repo target selection
  const [selectedProject, setSelectedProject] = useState<string>(initialProject || DEFAULT_WORKSPACE_SENTINEL);
  const [customDir, setCustomDir] = useState<string>(initialDir || "");
  const [dirInput, setDirInput] = useState<string>(initialDir || "");

  // Workspace & viewer modes
  const [panelMode, setPanelMode] = useState<PanelMode>("working");
  const [layout, setLayout] = useState<LayoutMode>("split");
  const [viewerMode, setViewerMode] = useState<ViewerMode>("diff");
  const [ignoreWs, setIgnoreWs] = useState(false);
  const [fullContext, setFullContext] = useState(false);
  const [wrapLines, setWrapLines] = useState(false);
  const [autoRefresh, setAutoRefresh] = useState(true);
  const [treeMode, setTreeMode] = useState(true);
  const [scopeFilter, setScopeFilter] = useState<ScopeFilter>("all");
  const [fileQuery, setFileQuery] = useState("");
  const [commitQuery, setCommitQuery] = useState("");
  const [collapsedDirs, setCollapsedDirs] = useState<Set<string>>(() => new Set());
  const [busyOp, setBusyOp] = useState(false);
  const [confirmDlg, setConfirmDlg] = useState<{
    title: string;
    desc: string;
    okLabel: string;
    onConfirm: () => void;
  } | null>(null);

  // In-file find & global search
  const [showFind, setShowFind] = useState(false);
  const [findQuery, setFindQuery] = useState("");
  const [showGlobalSearch, setShowGlobalSearch] = useState(false);
  const [globalQuery, setGlobalQuery] = useState("");
  const [globalScope, setGlobalScope] = useState<"changes" | "repo">("changes");
  const [globalMatches, setGlobalMatches] = useState<DiffSearchMatch[]>([]);
  const [globalLoading, setGlobalLoading] = useState(false);

  // Working tree state
  const [status, setStatus] = useState<DiffStatusResponse | null>(null);
  const [statusLoading, setStatusLoading] = useState(false);
  const [statusErr, setStatusErr] = useState("");
  const lastFingerprintRef = useRef("");

  // Commit panel state
  const [commitMsg, setCommitMsg] = useState("");
  const [amendMode, setAmendMode] = useState(false);

  // Refs (branches/tags) & Compare with Branch state
  const [refs, setRefs] = useState<DiffRefsResponse | null>(null);
  const [newBranchName, setNewBranchName] = useState("");
  const [graphBranchFilter, setGraphBranchFilter] = useState<string>("__all__");
  const [compareBase, setCompareBase] = useState<string>("");
  const [compareData, setCompareData] = useState<DiffCompareResponse | null>(null);
  const [compareLoading, setCompareLoading] = useState(false);

  // Git Graph / Commit History state
  const [commits, setCommits] = useState<DiffLogEntry[]>([]);
  const [logLoading, setLogLoading] = useState(false);
  const [activeCommitSha, setActiveCommitSha] = useState("");
  const [commitDetail, setCommitDetail] = useState<DiffCommitDetailResponse | null>(null);
  const [commitLoading, setCommitLoading] = useState(false);

  // Stashes state
  const [stashes, setStashes] = useState<DiffStashEntry[]>([]);
  const [activeStashRef, setActiveStashRef] = useState("");
  const [stashDetail, setStashDetail] = useState<DiffStashShowResponse | null>(null);
  const [stashMsg, setStashMsg] = useState("");
  const [stashUntracked, setStashUntracked] = useState(true);

  // Active file, diff, line selection, blame, file history, image & markdown preview
  const [activeFile, setActiveFile] = useState<SelectableFile | null>(null);
  const [diffData, setDiffData] = useState<DiffFileResponse | null>(null);
  const [diffLoading, setDiffLoading] = useState(false);
  const [diffErr, setDiffErr] = useState("");
  const [activeHunkIdx, setActiveHunkIdx] = useState(0);
  const [selHunkId, setSelHunkId] = useState<number | null>(null);
  const [selLineIdxs, setSelLineIdxs] = useState<Set<number>>(() => new Set());
  const lastClickedLineRef = useRef<number | null>(null);

  const [blameData, setBlameData] = useState<DiffBlameResponse | null>(null);
  const [blameLoading, setBlameLoading] = useState(false);
  const [blameErr, setBlameErr] = useState("");

  const [fileHist, setFileHist] = useState<DiffLogEntry[]>([]);
  const [fileHistLoading, setFileHistLoading] = useState(false);
  const [fileHistSha, setFileHistSha] = useState("");
  const [fileHistDiff, setFileHistDiff] = useState<DiffFileResponse | null>(null);

  const [imgBefore, setImgBefore] = useState<DiffBlobResponse | null>(null);
  const [imgAfter, setImgAfter] = useState<DiffBlobResponse | null>(null);
  const [imgLoading, setImgLoading] = useState(false);

  const [mdText, setMdText] = useState("");
  const [mdLoading, setMdLoading] = useState(false);

  const hunkRefs = useRef<Map<number, HTMLDivElement>>(new Map());
  const diffScrollRef = useRef<HTMLDivElement>(null);

  const clearLineSelection = useCallback(() => {
    setSelHunkId(null);
    setSelLineIdxs(new Set());
    lastClickedLineRef.current = null;
  }, []);

  useEffect(() => {
    if (initialProject) {
      setSelectedProject(initialProject);
      setCustomDir("");
      setDirInput("");
      setActiveFile(null);
      setActiveCommitSha("");
      setCommitDetail(null);
      lastFingerprintRef.current = "";
    }
  }, [initialProject]);

  useEffect(() => {
    if (initialDir) {
      setCustomDir(initialDir);
      setDirInput(initialDir);
      setSelectedProject(DEFAULT_WORKSPACE_SENTINEL);
      setActiveFile(null);
      setActiveCommitSha("");
      setCommitDetail(null);
      lastFingerprintRef.current = "";
    }
  }, [initialDir]);

  const repoParams = useMemo(() => {
    if (customDir.trim()) return { dir: customDir.trim() };
    if (selectedProject && selectedProject !== DEFAULT_WORKSPACE_SENTINEL) {
      return { project: selectedProject };
    }
    return {};
  }, [customDir, selectedProject]);

  // Working Tree file buckets
  const workingItems = useMemo(() => {
    const files: DiffStatusFile[] = status?.files || [];
    const q = fileQuery.trim().toLowerCase();
    const matchesQ = (f: DiffStatusFile) =>
      !q || f.path.toLowerCase().includes(q) || (f.oldPath && f.oldPath.toLowerCase().includes(q));

    const conflicts: SelectableFile[] = [];
    const staged: SelectableFile[] = [];
    const unstaged: SelectableFile[] = [];
    const untracked: SelectableFile[] = [];

    for (const f of files) {
      if (!matchesQ(f)) continue;
      if (f.conflict) {
        conflicts.push({
          key: `conflict:${f.path}`,
          path: f.path,
          oldPath: f.oldPath || "",
          scope: "unstaged",
          code: "U",
          additions: f.additions,
          deletions: f.deletions,
          binary: f.binary,
        });
        continue;
      }
      if (f.staged) {
        staged.push({
          key: `staged:${f.path}`,
          path: f.path,
          oldPath: f.oldPath || "",
          scope: "staged",
          code: f.stagedStatus || "M",
          additions: f.stagedAdditions,
          deletions: f.stagedDeletions,
          binary: f.binary,
        });
      }
      if (f.unstaged) {
        unstaged.push({
          key: `unstaged:${f.path}`,
          path: f.path,
          oldPath: f.oldPath || "",
          scope: "unstaged",
          code: f.unstagedStatus || "M",
          additions: f.additions,
          deletions: f.deletions,
          binary: f.binary,
        });
      }
      if (f.untracked) {
        untracked.push({
          key: `untracked:${f.path}`,
          path: f.path,
          oldPath: "",
          scope: "untracked",
          code: "?",
          additions: f.additions,
          deletions: 0,
          binary: f.binary,
        });
      }
    }

    const visible: SelectableFile[] = [];
    if (scopeFilter === "all" || scopeFilter === "conflict") visible.push(...conflicts);
    if (scopeFilter === "all" || scopeFilter === "staged") visible.push(...staged);
    if (scopeFilter === "all" || scopeFilter === "unstaged") visible.push(...unstaged);
    if (scopeFilter === "all" || scopeFilter === "untracked") visible.push(...untracked);
    return { conflicts, staged, unstaged, untracked, visible };
  }, [status, fileQuery, scopeFilter]);

  const compareFiles: SelectableFile[] = useMemo(() => {
    const raw = compareData?.files || [];
    const q = fileQuery.trim().toLowerCase();
    return raw
      .filter((f) => !q || f.path.toLowerCase().includes(q))
      .map((f) => ({
        key: `branch:${compareBase}:${f.path}`,
        path: f.path,
        oldPath: f.oldPath || "",
        scope: "branch",
        code: f.status || "M",
        additions: f.additions,
        deletions: f.deletions,
        binary: f.binary,
        baseRef: compareBase,
      }));
  }, [compareData, compareBase, fileQuery]);

  const commitFiles: SelectableFile[] = useMemo(() => {
    const raw: DiffCommitFile[] = commitDetail?.files || [];
    const sha = commitDetail?.commit?.sha || activeCommitSha;
    return raw.map((f) => ({
      key: `commit:${sha}:${f.path}`,
      path: f.path,
      oldPath: f.oldPath || "",
      scope: "commit",
      code: f.status || "M",
      additions: f.additions,
      deletions: f.deletions,
      binary: f.binary,
      commit: sha,
    }));
  }, [commitDetail, activeCommitSha]);

  const stashFiles: SelectableFile[] = useMemo(() => {
    const raw = stashDetail?.files || [];
    return raw.map((f) => ({
      key: `stash:${activeStashRef}:${f.path}`,
      path: f.path,
      oldPath: f.oldPath || "",
      scope: "stash",
      code: f.status || "M",
      additions: f.additions,
      deletions: f.deletions,
      binary: f.binary,
      stashRef: activeStashRef,
    }));
  }, [stashDetail, activeStashRef]);

  const navFiles =
    panelMode === "working"
      ? workingItems.visible
      : panelMode === "compare"
        ? compareFiles
        : panelMode === "stashes"
          ? stashFiles
          : commitFiles;

  // ---- Fetchers ----
  const fetchStatus = useCallback(
    async (silent = false) => {
      if (!silent) setStatusLoading(true);
      try {
        const res = await apiGet<DiffStatusResponse>(`/api/diff/status${buildQuery(repoParams)}`);
        setStatusErr("");
        const changed = !res.fingerprint || res.fingerprint !== lastFingerprintRef.current;
        if (changed) {
          lastFingerprintRef.current = res.fingerprint || "";
          setStatus(res);
          if (!customDir && res.repoRoot) setDirInput(res.repoRoot);
        }
        return changed;
      } catch (e) {
        if (!silent) {
          setStatusErr(e instanceof Error ? e.message : String(e));
          setStatus(null);
        }
        return false;
      } finally {
        if (!silent) setStatusLoading(false);
      }
    },
    [repoParams, customDir],
  );

  const fetchRefs = useCallback(async () => {
    try {
      const res = await apiGet<DiffRefsResponse>(`/api/diff/refs${buildQuery(repoParams)}`);
      setRefs(res);
      if (!compareBase && res.branches.length > 0) {
        const other = res.branches.find((b) => !b.current) || res.branches[0];
        setCompareBase(other.name);
      }
    } catch {
      setRefs(null);
    }
  }, [repoParams, compareBase]);

  const fetchStashes = useCallback(async () => {
    try {
      const res = await apiGet<DiffStashesResponse>(`/api/diff/stashes${buildQuery(repoParams)}`);
      const list = res.stashes || [];
      setStashes(list);
      if (list.length > 0 && !list.some((s) => s.ref === activeStashRef)) {
        setActiveStashRef(list[0].ref);
      } else if (list.length === 0) {
        setActiveStashRef("");
        setStashDetail(null);
      }
    } catch {
      setStashes([]);
    }
  }, [repoParams, activeStashRef]);

  const fetchStashShow = useCallback(
    async (sref: string, path = "") => {
      if (!sref) return;
      try {
        const res = await apiGet<DiffStashShowResponse>(
          `/api/diff/stash-show${buildQuery({ ...repoParams, ref: sref, path })}`,
        );
        setStashDetail(res);
        if (path) {
          setDiffData({
            ok: true,
            repoRoot: res.repoRoot,
            path,
            scope: "stash",
            commit: sref,
            ignoreWs: false,
            context: 3,
            fullContext: false,
            binary: false,
            truncated: false,
            additions: res.additions || 0,
            deletions: res.deletions || 0,
            diff: res.diff,
          });
        }
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e), "warn");
      }
    },
    [repoParams, toast],
  );

  const fetchCompare = useCallback(
    async (base: string) => {
      if (!base) return;
      setCompareLoading(true);
      try {
        const res = await apiGet<DiffCompareResponse>(`/api/diff/compare${buildQuery({ ...repoParams, base })}`);
        setCompareData(res);
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e), "warn");
        setCompareData(null);
      } finally {
        setCompareLoading(false);
      }
    },
    [repoParams, toast],
  );

  const fetchLog = useCallback(async () => {
    setLogLoading(true);
    try {
      const qs = buildQuery({ ...repoParams, limit: 80, branch: graphBranchFilter });
      const res = await apiGet<DiffLogResponse>(`/api/diff/log${qs}`);
      const list = res.commits || [];
      setCommits(list);
      if (list.length > 0 && !list.some((c) => c.sha === activeCommitSha)) {
        setActiveCommitSha(list[0].sha);
      }
    } catch {
      setCommits([]);
    } finally {
      setLogLoading(false);
    }
  }, [repoParams, graphBranchFilter, activeCommitSha]);

  const fetchCommitDetail = useCallback(
    async (sha: string) => {
      if (!sha) return;
      setCommitLoading(true);
      try {
        const res = await apiGet<DiffCommitDetailResponse>(`/api/diff/commit${buildQuery({ ...repoParams, commit: sha })}`);
        setCommitDetail(res);
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e), "warn");
      } finally {
        setCommitLoading(false);
      }
    },
    [repoParams, toast],
  );

  const fetchFileDiff = useCallback(
    async (file: SelectableFile | null, silent = false) => {
      if (!file) {
        setDiffData(null);
        setDiffErr("");
        return;
      }
      if (file.scope === "stash" && file.stashRef) {
        await fetchStashShow(file.stashRef, file.path);
        return;
      }
      if (!silent) setDiffLoading(true);
      setDiffErr("");
      try {
        const qs = buildQuery({
          ...repoParams,
          path: file.path,
          scope: file.scope,
          commit: file.commit || "",
          base: file.baseRef || "",
          ignoreWs: ignoreWs ? "1" : "0",
          context: 3,
          full: fullContext ? "1" : "0",
        });
        const res = await apiGet<DiffFileResponse>(`/api/diff/file${qs}`);
        setDiffData(res);
        setActiveHunkIdx(0);
      } catch (e) {
        setDiffErr(e instanceof Error ? e.message : String(e));
        setDiffData(null);
      } finally {
        if (!silent) setDiffLoading(false);
      }
    },
    [repoParams, ignoreWs, fullContext, fetchStashShow],
  );

  const fetchBlame = useCallback(
    async (file: SelectableFile) => {
      setBlameLoading(true);
      setBlameErr("");
      try {
        const res = await apiGet<DiffBlameResponse>(
          `/api/diff/blame${buildQuery({ ...repoParams, path: file.path, commit: file.commit || "" })}`,
        );
        setBlameData(res);
      } catch (e) {
        setBlameErr(e instanceof Error ? e.message : String(e));
        setBlameData(null);
      } finally {
        setBlameLoading(false);
      }
    },
    [repoParams],
  );

  const fetchFileHistory = useCallback(
    async (file: SelectableFile) => {
      setFileHistLoading(true);
      setFileHistDiff(null);
      try {
        const res = await apiGet<DiffLogResponse>(
          `/api/diff/log${buildQuery({ ...repoParams, path: file.path, limit: 40 })}`,
        );
        const list = res.commits || [];
        setFileHist(list);
        if (list.length > 0) {
          setFileHistSha(list[0].sha);
        } else {
          setFileHistSha("");
        }
      } catch {
        setFileHist([]);
      } finally {
        setFileHistLoading(false);
      }
    },
    [repoParams],
  );

  const fetchImageBlobs = useCallback(
    async (file: SelectableFile) => {
      setImgLoading(true);
      try {
        const parentSha =
          file.scope === "commit" && file.commit
            ? commits.find((c) => c.sha === file.commit)?.parents?.[0] || ""
            : "";
        const beforeRev =
          file.scope === "staged"
            ? "HEAD"
            : file.scope === "branch" && file.baseRef
              ? file.baseRef
              : file.scope === "commit"
                ? parentSha
                : file.scope === "untracked"
                  ? ""
                  : "INDEX";
        const afterRev =
          file.scope === "staged"
            ? "INDEX"
            : file.scope === "commit" && file.commit
              ? file.commit
              : "WORKTREE";
        const [b, a] = await Promise.all([
          beforeRev
            ? apiGet<DiffBlobResponse>(`/api/diff/blob${buildQuery({ ...repoParams, path: file.path, rev: beforeRev, mode: "base64" })}`)
            : Promise.resolve(null),
          apiGet<DiffBlobResponse>(`/api/diff/blob${buildQuery({ ...repoParams, path: file.path, rev: afterRev, mode: "base64" })}`),
        ]);
        setImgBefore(b);
        setImgAfter(a);
      } catch {
        setImgBefore(null);
        setImgAfter(null);
      } finally {
        setImgLoading(false);
      }
    },
    [repoParams, commits],
  );

  const fetchMarkdownBlob = useCallback(
    async (file: SelectableFile) => {
      setMdLoading(true);
      try {
        const rev = file.scope === "staged" ? "INDEX" : file.scope === "commit" && file.commit ? file.commit : "WORKTREE";
        const res = await apiGet<DiffBlobResponse>(
          `/api/diff/blob${buildQuery({ ...repoParams, path: file.path, rev, mode: "text" })}`,
        );
        setMdText(res.data || "");
      } catch {
        setMdText("");
      } finally {
        setMdLoading(false);
      }
    },
    [repoParams],
  );

  const refreshAll = useCallback(
    async (reloadFile = true) => {
      lastFingerprintRef.current = "";
      await fetchStatus(false);
      void fetchRefs();
      void fetchStashes();
      if (panelMode === "graph") void fetchLog();
      if (panelMode === "compare" && compareBase) void fetchCompare(compareBase);
      if (panelMode === "stashes" && activeStashRef) void fetchStashShow(activeStashRef);
      if (reloadFile && activeFile) void fetchFileDiff(activeFile, false);
    },
    [fetchStatus, fetchRefs, fetchStashes, fetchLog, fetchCompare, fetchStashShow, fetchFileDiff, panelMode, compareBase, activeStashRef, activeFile],
  );

  // ---- Lifecycle effects ----
  useEffect(() => {
    lastFingerprintRef.current = "";
    void fetchStatus(false);
    void fetchRefs();
    void fetchStashes();
  }, [fetchStatus, fetchRefs, fetchStashes]);

  useEffect(() => {
    if (panelMode === "graph") void fetchLog();
    else if (panelMode === "compare" && compareBase) void fetchCompare(compareBase);
    else if (panelMode === "stashes") {
      void fetchStashes();
      if (activeStashRef) void fetchStashShow(activeStashRef);
    }
  }, [panelMode, compareBase, activeStashRef, fetchLog, fetchCompare, fetchStashes, fetchStashShow]);

  useEffect(() => {
    if (panelMode === "graph" && activeCommitSha) {
      void fetchCommitDetail(activeCommitSha);
    }
  }, [panelMode, activeCommitSha, fetchCommitDetail]);

  // Auto-select first available file for the active panel
  useEffect(() => {
    if (navFiles.length === 0) {
      if (activeFile) {
        setActiveFile(null);
        setDiffData(null);
      }
      return;
    }
    const stillExists = activeFile && navFiles.find((x) => x.key === activeFile.key);
    if (!stillExists) {
      setActiveFile(navFiles[0]);
      setViewerMode(isImagePath(navFiles[0].path) ? "image" : "diff");
      clearLineSelection();
    }
  }, [navFiles, activeFile, clearLineSelection]);

  // Load diff/blame/history/image/markdown whenever activeFile or viewerMode changes
  useEffect(() => {
    clearLineSelection();
    if (!activeFile) return;
    if (viewerMode === "diff") {
      void fetchFileDiff(activeFile, false);
    } else if (viewerMode === "blame") {
      void fetchBlame(activeFile);
    } else if (viewerMode === "fileHistory") {
      void fetchFileHistory(activeFile);
    } else if (viewerMode === "image") {
      void fetchImageBlobs(activeFile);
    } else if (viewerMode === "markdown") {
      void fetchMarkdownBlob(activeFile);
    }
  }, [activeFile, viewerMode, fetchFileDiff, fetchBlame, fetchFileHistory, fetchImageBlobs, fetchMarkdownBlob, clearLineSelection]);

  // Load diff for selected commit in File History sub-view
  useEffect(() => {
    if (viewerMode !== "fileHistory" || !activeFile || !fileHistSha) return;
    apiGet<DiffFileResponse>(
      `/api/diff/file${buildQuery({ ...repoParams, path: activeFile.path, scope: "commit", commit: fileHistSha, ignoreWs: ignoreWs ? "1" : "0" })}`,
    )
      .then(setFileHistDiff)
      .catch(() => setFileHistDiff(null));
  }, [viewerMode, activeFile, fileHistSha, repoParams, ignoreWs]);

  // Lock-free 2.5s auto-refresh poll in Working Tree mode
  useEffect(() => {
    if (!autoRefresh || panelMode !== "working") return;
    const timer = window.setInterval(() => {
      if (document.hidden) return;
      void fetchStatus(true).then((changed) => {
        if (changed && activeFile && viewerMode === "diff") {
          void fetchFileDiff(activeFile, true);
        }
      });
    }, 2500);
    return () => window.clearInterval(timer);
  }, [autoRefresh, panelMode, fetchStatus, fetchFileDiff, activeFile, viewerMode]);

  // ---- Interactive Git Mutations (CSRF-protected POST /api/diff/*) ----
  const runMutation = useCallback(
    async (endpoint: string, payload: Record<string, unknown>, okMsg: string, resetCommit = false) => {
      setBusyOp(true);
      try {
        await apiPost(endpoint, { ...repoParams, ...payload });
        toast(okMsg);
        clearLineSelection();
        if (resetCommit) {
          setCommitMsg("");
          setAmendMode(false);
        }
        await refreshAll(true);
      } catch (e) {
        toast(e instanceof Error ? e.message : String(e), "warn");
      } finally {
        setBusyOp(false);
      }
    },
    [repoParams, toast, clearLineSelection, refreshAll],
  );

  const stageFile = (path: string) =>
    void runMutation("/api/diff/stage", { paths: [path] }, t(`已暂存 ${path}`, `Staged ${path}`));
  const unstageFile = (path: string) =>
    void runMutation("/api/diff/unstage", { paths: [path] }, t(`已取消暂存 ${path}`, `Unstaged ${path}`));
  const discardFile = (file: SelectableFile) => {
    const desc =
      file.scope === "untracked"
        ? t(`确定删除未跟踪文件 ${file.path} 吗？此操作不可撤销。`, `Delete untracked file ${file.path}? This cannot be undone.`)
        : t(`确定回滚 ${file.path} 的未暂存修改吗？`, `Discard unstaged changes in ${file.path}?`);
    setConfirmDlg({
      title: file.scope === "untracked" ? t("删除未跟踪文件", "Delete Untracked File") : t("回滚文件修改", "Discard File Changes"),
      desc,
      okLabel: file.scope === "untracked" ? t("确认删除", "Delete") : t("确认回滚", "Discard"),
      onConfirm: () =>
        void runMutation(
          "/api/diff/discard",
          { paths: [file.path], untracked: file.scope === "untracked" },
          t(`已回滚 ${file.path}`, `Discarded ${file.path}`),
        ),
    });
  };

  const applyHunkAction = (hunk: DiffHunk, action: "stage" | "unstage" | "discard") => {
    if (!activeFile) return;
    const patch = buildHunkPatch(activeFile.path, hunk, parsed.headers);
    const label =
      action === "stage"
        ? t("已暂存该 Hunk", "Staged hunk")
        : action === "unstage"
          ? t("已取消暂存该 Hunk", "Unstaged hunk")
          : t("已回滚该 Hunk", "Rolled back hunk");
    if (action === "discard") {
      setConfirmDlg({
        title: t("回滚 Hunk 变更", "Roll Back Hunk"),
        desc: t(`确定回滚 ${activeFile.path} 中的该变更块吗？`, `Roll back this hunk in ${activeFile.path}?`),
        okLabel: t("确认回滚", "Roll Back"),
        onConfirm: () => void runMutation("/api/diff/apply-patch", { action, patch }, label),
      });
      return;
    }
    void runMutation("/api/diff/apply-patch", { action, patch }, label);
  };

  const applySelectedLinesAction = (action: "stage" | "unstage" | "discard") => {
    if (!activeFile || selHunkId === null || selLineIdxs.size === 0) return;
    const hunk = parsed.hunks.find((h) => h.id === selHunkId);
    if (!hunk) return;
    const patch = buildSelectedLinesPatch(activeFile.path, hunk, selLineIdxs, action, parsed.headers);
    if (!patch) {
      toast(t("请至少选择一行新增或删除的变更行", "Select at least one added or removed line"), "warn");
      return;
    }
    const label =
      action === "stage"
        ? t(`已暂存选中的 ${selLineIdxs.size} 行`, `Staged ${selLineIdxs.size} selected lines`)
        : action === "unstage"
          ? t(`已取消暂存选中的 ${selLineIdxs.size} 行`, `Unstaged ${selLineIdxs.size} selected lines`)
          : t(`已回滚选中的 ${selLineIdxs.size} 行`, `Discarded ${selLineIdxs.size} selected lines`);
    if (action === "discard") {
      setConfirmDlg({
        title: t("回滚选中行", "Discard Selected Lines"),
        desc: t(`确定回滚选中的 ${selLineIdxs.size} 行变更吗？`, `Discard ${selLineIdxs.size} selected lines in ${activeFile.path}?`),
        okLabel: t("确认回滚", "Discard"),
        onConfirm: () => void runMutation("/api/diff/apply-patch", { action, patch }, label),
      });
      return;
    }
    void runMutation("/api/diff/apply-patch", { action, patch }, label);
  };

  const handleCommit = () => {
    const trimmed = commitMsg.trim();
    if (!trimmed) {
      toast(t("请输入提交说明", "Please enter a commit message"), "warn");
      return;
    }
    void runMutation(
      "/api/diff/commit",
      { message: trimmed, amend: amendMode },
      amendMode ? t("已修正上次提交 (Amend)", "Amended last commit") : t("提交成功", "Committed staged changes"),
      true,
    );
  };

  const handleUndoLastCommit = () => {
    setConfirmDlg({
      title: t("撤销最近一次提交", "Undo Last Commit"),
      desc: t("将执行 git reset --soft HEAD~1，保留所有改动在暂存区。", "Runs git reset --soft HEAD~1, keeping all changes staged."),
      okLabel: t("确认撤销", "Undo Commit"),
      onConfirm: () => void runMutation("/api/diff/commit", { undoLast: true }, t("已撤销最近一次提交", "Undid last commit (soft reset)")),
    });
  };

  const handleCheckout = (branch: string, create = false) => {
    if (!branch.trim()) return;
    void runMutation(
      "/api/diff/checkout",
      { branch: branch.trim(), create },
      create ? t(`已创建并切换分支 ${branch}`, `Created & checked out ${branch}`) : t(`已切换到分支 ${branch}`, `Checked out ${branch}`),
    );
    if (create) setNewBranchName("");
  };

  const handleStashAction = (action: "push" | "apply" | "pop" | "drop", ref?: string) => {
    const exec = () => {
      void runMutation(
        "/api/diff/stash",
        { action, ref: ref || "", message: stashMsg, includeUntracked: stashUntracked },
        action === "push" ? t("已保存 Stash", "Saved stash") : t(`Stash ${action} 完成`, `Stash ${action} succeeded`),
      );
      if (action === "push") setStashMsg("");
    };
    if (action === "drop") {
      setConfirmDlg({
        title: t("删除 Stash", "Drop Stash"),
        desc: t(`确定永久删除 ${ref} 吗？此操作不可撤销。`, `Permanently drop ${ref}? This cannot be undone.`),
        okLabel: t("确认删除", "Drop"),
        onConfirm: exec,
      });
      return;
    }
    exec();
  };

  const runGlobalSearch = async () => {
    if (!globalQuery.trim()) return;
    setGlobalLoading(true);
    try {
      const res = await apiGet<DiffSearchResponse>(
        `/api/diff/search${buildQuery({ ...repoParams, q: globalQuery.trim(), scope: globalScope })}`,
      );
      setGlobalMatches(res.matches || []);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
      setGlobalMatches([]);
    } finally {
      setGlobalLoading(false);
    }
  };

  // ---- Diff parsing & Find count ----
  const activeDiffText = viewerMode === "fileHistory" ? fileHistDiff?.diff || "" : diffData?.diff || "";
  const parsed = useMemo(() => parseUnifiedDiff(activeDiffText), [activeDiffText]);
  const lang = useMemo(() => detectLang(activeFile?.path || ""), [activeFile?.path]);

  const findHitCount = useMemo(() => {
    const q = findQuery.trim().toLowerCase();
    if (!q || !activeDiffText) return 0;
    let cnt = 0;
    for (const h of parsed.hunks) {
      for (const l of h.lines) {
        if (l.text.toLowerCase().includes(q)) cnt++;
      }
    }
    return cnt;
  }, [findQuery, activeDiffText, parsed.hunks]);

  const jumpToHunk = useCallback(
    (delta: number) => {
      if (parsed.hunks.length === 0) return;
      const next = Math.max(0, Math.min(parsed.hunks.length - 1, activeHunkIdx + delta));
      setActiveHunkIdx(next);
      const el = hunkRefs.current.get(next);
      if (el) el.scrollIntoView({ behavior: "smooth", block: "start" });
    },
    [parsed.hunks.length, activeHunkIdx],
  );

  const stepFile = useCallback(
    (delta: number) => {
      if (navFiles.length === 0) return;
      const curIdx = activeFile ? navFiles.findIndex((x) => x.key === activeFile.key) : -1;
      const nextIdx = curIdx < 0 ? 0 : Math.max(0, Math.min(navFiles.length - 1, curIdx + delta));
      const f = navFiles[nextIdx];
      setActiveFile(f);
      setViewerMode(isImagePath(f.path) ? "image" : "diff");
      if (diffScrollRef.current) diffScrollRef.current.scrollTop = 0;
    },
    [navFiles, activeFile],
  );

  // DiffCode keyboard shortcuts: F7/Shift+F7, [/], Cmd+F, Cmd+Shift+F, Alt+V, Alt+Up/Down
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement | null)?.tagName || "";
      const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";
      if ((e.metaKey || e.ctrlKey) && e.shiftKey && e.key.toLowerCase() === "f") {
        e.preventDefault();
        setShowGlobalSearch((v) => !v);
        return;
      }
      if ((e.metaKey || e.ctrlKey) && !e.shiftKey && e.key.toLowerCase() === "f") {
        e.preventDefault();
        setShowFind((v) => !v);
        return;
      }
      if (e.key === "Escape") {
        if (selLineIdxs.size > 0) clearLineSelection();
        else if (showFind) setShowFind(false);
        else if (showGlobalSearch) setShowGlobalSearch(false);
        return;
      }
      if (typing) return;
      if (e.key === "]" || (e.key === "F7" && !e.shiftKey)) {
        e.preventDefault();
        jumpToHunk(1);
      } else if (e.key === "[" || (e.key === "F7" && e.shiftKey)) {
        e.preventDefault();
        jumpToHunk(-1);
      } else if (e.altKey && e.key.toLowerCase() === "v") {
        e.preventDefault();
        setLayout((l) => (l === "split" ? "unified" : "split"));
      } else if (e.altKey && e.key === "ArrowDown") {
        e.preventDefault();
        stepFile(1);
      } else if (e.altKey && e.key === "ArrowUp") {
        e.preventDefault();
        stepFile(-1);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [jumpToHunk, stepFile, selLineIdxs.size, clearLineSelection, showFind, showGlobalSearch]);

  const copyText = (txt: string, label: string) => {
    if (!txt) return;
    navigator.clipboard?.writeText(txt).then(
      () => toast(t(`已复制 ${label}`, `Copied ${label}`)),
      () => toast(t("复制失败", "Copy failed"), "warn"),
    );
  };

  const copySelectedAgentRef = () => {
    if (!activeFile || selHunkId === null || selLineIdxs.size === 0) return;
    const hunk = parsed.hunks.find((h) => h.id === selHunkId);
    if (!hunk) return;
    const lnos: number[] = [];
    for (const idx of selLineIdxs) {
      const ln = hunk.lines[idx];
      if (!ln) continue;
      const n = ln.newLine ?? ln.oldLine;
      if (n !== null) lnos.push(n);
    }
    if (lnos.length === 0) return;
    lnos.sort((a, b) => a - b);
    const refStr =
      lnos[0] === lnos[lnos.length - 1]
        ? `${activeFile.path}:L${lnos[0]}`
        : `${activeFile.path}:L${lnos[0]}-L${lnos[lnos.length - 1]}`;
    copyText(refStr, refStr);
  };

  const handleToggleLineSelect = (hunkId: number, lineIdx: number, kind: DiffLine["kind"], shiftKey: boolean) => {
    if (kind !== "add" && kind !== "del") return;
    if (selHunkId !== null && selHunkId !== hunkId) {
      setSelHunkId(hunkId);
      setSelLineIdxs(new Set([lineIdx]));
      lastClickedLineRef.current = lineIdx;
      return;
    }
    setSelHunkId(hunkId);
    setSelLineIdxs((prev) => {
      const next = new Set(prev);
      if (shiftKey && lastClickedLineRef.current !== null) {
        const hunk = parsed.hunks.find((h) => h.id === hunkId);
        const lo = Math.min(lastClickedLineRef.current, lineIdx);
        const hi = Math.max(lastClickedLineRef.current, lineIdx);
        for (let k = lo; k <= hi; k++) {
          const lk = hunk?.lines[k]?.kind;
          if (lk === "add" || lk === "del") next.add(k);
        }
      } else if (next.has(lineIdx)) {
        next.delete(lineIdx);
      } else {
        next.add(lineIdx);
      }
      if (next.size === 0) setSelHunkId(null);
      return next;
    });
    lastClickedLineRef.current = lineIdx;
  };

  const openFile = (f: SelectableFile) => {
    setActiveFile(f);
    setViewerMode(isImagePath(f.path) ? "image" : "diff");
    clearLineSelection();
    if (diffScrollRef.current) diffScrollRef.current.scrollTop = 0;
  };

  const filteredCommits = useMemo(() => {
    const q = commitQuery.trim().toLowerCase();
    if (!q) return commits;
    return commits.filter(
      (c) =>
        c.shortSha.toLowerCase().includes(q) ||
        c.subject.toLowerCase().includes(q) ||
        c.author.toLowerCase().includes(q) ||
        c.refs.toLowerCase().includes(q),
    );
  }, [commits, commitQuery]);

  // ---- Renderers ----
  const renderFileRow = (f: SelectableFile, depth = 0, showActions = false) => {
    const isActive = activeFile?.key === f.key;
    const baseName = f.path.split("/").pop() || f.path;
    return (
      <div
        key={f.key}
        className={`diff-file-wrap${isActive ? " active" : ""}`}
        style={{ paddingLeft: `${8 + depth * 13}px` }}
      >
        <button
          type="button"
          className="diff-file-main"
          title={f.oldPath ? `${f.oldPath} → ${f.path}` : f.path}
          onClick={() => openFile(f)}
        >
          <span className={codeBadgeClass(f.code)}>{f.code}</span>
          <span className="diff-file-name">
            <span className="truncate">{treeMode && showActions ? baseName : f.path}</span>
            {f.oldPath && <span className="text-[10.5px] text-fg-subtle truncate">← {f.oldPath.split("/").pop()}</span>}
          </span>
          <span className="diff-file-stat">
            {f.binary ? (
              <span className="text-fg-subtle">BIN</span>
            ) : (
              <>
                {f.additions > 0 && <span className="diff-stat-add">+{f.additions}</span>}
                {f.deletions > 0 && <span className="diff-stat-del">-{f.deletions}</span>}
              </>
            )}
          </span>
        </button>
        {showActions && (
          <div className="diff-file-acts">
            {(f.scope === "unstaged" || f.scope === "untracked") && (
              <>
                <button
                  type="button"
                  className="diff-mini-btn"
                  title={t("暂存文件 (Stage)", "Stage file")}
                  disabled={busyOp}
                  onClick={(e) => {
                    e.stopPropagation();
                    stageFile(f.path);
                  }}
                >
                  +
                </button>
                <button
                  type="button"
                  className="diff-mini-btn danger"
                  title={t("回滚/删除变更 (Discard)", "Discard changes")}
                  disabled={busyOp}
                  onClick={(e) => {
                    e.stopPropagation();
                    discardFile(f);
                  }}
                >
                  ↺
                </button>
              </>
            )}
            {f.scope === "staged" && (
              <button
                type="button"
                className="diff-mini-btn"
                title={t("取消暂存 (Unstage)", "Unstage file")}
                disabled={busyOp}
                onClick={(e) => {
                  e.stopPropagation();
                  unstageFile(f.path);
                }}
              >
                −
              </button>
            )}
          </div>
        )}
      </div>
    );
  };

  const renderTreeNodes = (nodes: FileTreeEntry<SelectableFile>[], scopePrefix: string, depth = 0, showActions = true) =>
    nodes.map((n) => {
      if (n.isDir) {
        const dKey = `${scopePrefix}:${n.path}`;
        const collapsed = collapsedDirs.has(dKey);
        return (
          <div key={dKey}>
            <button
              type="button"
              className="diff-dir-row"
              style={{ paddingLeft: `${8 + depth * 13}px` }}
              onClick={() =>
                setCollapsedDirs((prev) => {
                  const next = new Set(prev);
                  if (next.has(dKey)) next.delete(dKey);
                  else next.add(dKey);
                  return next;
                })
              }
            >
              <span className="diff-caret">{collapsed ? "▸" : "▾"}</span>
              <KenseIcons.folder size={13} className="text-fg-subtle flex-none" />
              <span className="truncate">{n.name}</span>
            </button>
            {!collapsed && n.children && renderTreeNodes(n.children, scopePrefix, depth + 1, showActions)}
          </div>
        );
      }
      return n.item ? renderFileRow(n.item, depth, showActions) : null;
    });

  const renderSection = (
    title: string,
    scopePrefix: string,
    items: SelectableFile[],
    tone: "success" | "warning" | "danger" | "neutral",
    bulkAction?: { label: string; onClick: () => void },
  ) => {
    if (items.length === 0) return null;
    const tree = treeMode ? buildFileTree(items) : null;
    return (
      <div className="diff-section">
        <div className="diff-section-hdr">
          <div className="flex items-center gap-1.5">
            <span className="font-semibold text-label text-fg-default">{title}</span>
            <Badge variant="solid" size="sm" status={tone}>{items.length}</Badge>
          </div>
          {bulkAction && (
            <button type="button" className="diff-sec-btn" disabled={busyOp} onClick={bulkAction.onClick}>
              {bulkAction.label}
            </button>
          )}
        </div>
        <div className="flex flex-col">
          {tree ? renderTreeNodes(tree, scopePrefix, 0, true) : items.map((f) => renderFileRow(f, 0, true))}
        </div>
      </div>
    );
  };

  const canPatchActive =
    viewerMode === "diff" &&
    activeFile !== null &&
    (activeFile.scope === "unstaged" || activeFile.scope === "staged");

  const renderUnifiedHunkLines = (hunk: DiffHunk) => {
    const lines = hunk.lines;
    const wordMap = new Map<number, WordSegment[]>();
    let idx = 0;
    while (idx < lines.length) {
      if (lines[idx].kind !== "del") {
        idx++;
        continue;
      }
      const dStart = idx;
      while (idx < lines.length && lines[idx].kind === "del") idx++;
      const aStart = idx;
      while (idx < lines.length && lines[idx].kind === "add") idx++;
      const pairs = Math.min(aStart - dStart, idx - aStart);
      for (let k = 0; k < pairs; k++) {
        const { oldSegs, newSegs } = computeWordDiff(lines[dStart + k].text, lines[aStart + k].text);
        wordMap.set(dStart + k, oldSegs);
        wordMap.set(aStart + k, newSegs);
      }
    }

    return lines.map((ln, i) => {
      const segs = wordMap.get(i);
      const selectable = canPatchActive && (ln.kind === "add" || ln.kind === "del");
      const selected = selHunkId === hunk.id && selLineIdxs.has(i);
      const cls =
        `${ln.kind === "add" ? "diff-line diff-line-add" : ln.kind === "del" ? "diff-line diff-line-del" : ln.kind === "meta" ? "diff-line diff-line-meta" : "diff-line"}${selected ? " diff-line-sel" : ""}`;
      const sig = ln.kind === "add" ? "+" : ln.kind === "del" ? "-" : " ";
      return (
        <div key={`u-${hunk.id}-${i}`} className={cls}>
          <span
            className={`diff-ln${selectable ? " selectable" : ""}`}
            title={selectable ? t("点击选择单行（Shift 连续选择）以局部暂存/回滚", "Click (or Shift+click) to select lines for partial stage/discard") : undefined}
            onClick={(e) => selectable && handleToggleLineSelect(hunk.id, i, ln.kind, e.shiftKey)}
          >
            {ln.oldLine ?? ""}
          </span>
          <span
            className={`diff-ln${selectable ? " selectable" : ""}`}
            onClick={(e) => selectable && handleToggleLineSelect(hunk.id, i, ln.kind, e.shiftKey)}
          >
            {ln.newLine ?? ""}
          </span>
          <span className="diff-sig">{sig}</span>
          <span className={`diff-code-cell${wrapLines ? " wrap" : ""}`}>
            {segs && (ln.kind === "add" || ln.kind === "del")
              ? renderWordSegments(segs, ln.kind, lang, findQuery.trim(), `u-${hunk.id}-${i}`)
              : renderHighlightedText(ln.text, lang, findQuery.trim(), `u-${hunk.id}-${i}`)}
          </span>
        </div>
      );
    });
  };

  const renderSplitHunkLines = (hunk: DiffHunk) => {
    // Track original hunk line indices for line-level selection in Split view too
    const lineIdxMap = new Map<DiffLine, number>();
    hunk.lines.forEach((l, idx) => lineIdxMap.set(l, idx));
    const rows = buildSplitRows(hunk.lines);

    return rows.map((row, i) => {
      let leftSegs: WordSegment[] | null = null;
      let rightSegs: WordSegment[] | null = null;
      if (row.paired && row.left && row.right) {
        const wd = computeWordDiff(row.left.text, row.right.text);
        leftSegs = wd.oldSegs;
        rightSegs = wd.newSegs;
      }
      const lIdx = row.left ? lineIdxMap.get(row.left) ?? -1 : -1;
      const rIdx = row.right ? lineIdxMap.get(row.right) ?? -1 : -1;
      const lSel = lIdx >= 0 && selHunkId === hunk.id && selLineIdxs.has(lIdx);
      const rSel = rIdx >= 0 && selHunkId === hunk.id && selLineIdxs.has(rIdx);
      const lCan = canPatchActive && row.left?.kind === "del";
      const rCan = canPatchActive && row.right?.kind === "add";

      const leftCls = `${!row.left ? "diff-split-side diff-line-empty" : row.left.kind === "del" ? "diff-split-side diff-line-del" : row.left.kind === "meta" ? "diff-split-side diff-line-meta" : "diff-split-side"}${lSel ? " diff-line-sel" : ""}`;
      const rightCls = `${!row.right ? "diff-split-side diff-line-empty" : row.right.kind === "add" ? "diff-split-side diff-line-add" : row.right.kind === "meta" ? "diff-split-side diff-line-meta" : "diff-split-side"}${rSel ? " diff-line-sel" : ""}`;

      return (
        <div key={`s-${hunk.id}-${i}`} className="diff-split-row">
          <div className={leftCls}>
            <span
              className={`diff-ln${lCan ? " selectable" : ""}`}
              title={lCan ? t("点击选择此删除行", "Click to select this deleted line") : undefined}
              onClick={(e) => lCan && lIdx >= 0 && handleToggleLineSelect(hunk.id, lIdx, "del", e.shiftKey)}
            >
              {row.left?.oldLine ?? ""}
            </span>
            <span className="diff-sig">{row.left?.kind === "del" ? "-" : " "}</span>
            <span className={`diff-code-cell${wrapLines ? " wrap" : ""}`}>
              {row.left
                ? leftSegs
                  ? renderWordSegments(leftSegs, "del", lang, findQuery.trim(), `sl-${hunk.id}-${i}`)
                  : renderHighlightedText(row.left.text, lang, findQuery.trim(), `sl-${hunk.id}-${i}`)
                : ""}
            </span>
          </div>
          <div className={rightCls}>
            <span
              className={`diff-ln${rCan ? " selectable" : ""}`}
              title={rCan ? t("点击选择此新增行", "Click to select this added line") : undefined}
              onClick={(e) => rCan && rIdx >= 0 && handleToggleLineSelect(hunk.id, rIdx, "add", e.shiftKey)}
            >
              {row.right?.newLine ?? ""}
            </span>
            <span className="diff-sig">{row.right?.kind === "add" ? "+" : " "}</span>
            <span className={`diff-code-cell${wrapLines ? " wrap" : ""}`}>
              {row.right
                ? rightSegs
                  ? renderWordSegments(rightSegs, "add", lang, findQuery.trim(), `sr-${hunk.id}-${i}`)
                  : renderHighlightedText(row.right.text, lang, findQuery.trim(), `sr-${hunk.id}-${i}`)
                : ""}
            </span>
          </div>
        </div>
      );
    });
  };

  const sum = status?.summary;
  const activeIsImage = activeFile ? isImagePath(activeFile.path) : false;
  const activeIsMarkdown = activeFile ? isMarkdownPath(activeFile.path) : false;
  const allRefNames = useMemo(() => {
    const out: string[] = [];
    for (const b of refs?.branches || []) out.push(b.name);
    for (const r of refs?.remotes || []) out.push(r.name);
    for (const tg of refs?.tags || []) out.push(tg.name);
    return Array.from(new Set(out));
  }, [refs]);

  return (
    <div className="diff-page">
      {/* Top Repository & DiffCode Toolbar */}
      <div className="diff-top-bar">
        <div className="flex flex-wrap items-center gap-2 min-w-0 flex-1">
          <div className="w-40 flex-none">
            <Select
              size="sm"
              value={customDir ? DEFAULT_WORKSPACE_SENTINEL : selectedProject}
              onValueChange={(v) => {
                setSelectedProject(v);
                setCustomDir("");
                setActiveFile(null);
                setActiveCommitSha("");
                setCommitDetail(null);
                lastFingerprintRef.current = "";
              }}
            >
              <SelectTrigger className="w-full bg-surface-floating" />
              <SelectContent>
                <SelectItem value={DEFAULT_WORKSPACE_SENTINEL}>{t("当前工作区", "Current Workspace")}</SelectItem>
                {projects.map((p) => (
                  <SelectItem key={p.name} value={p.name}>{p.name}</SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
          <form
            className="flex items-center gap-1.5 flex-1 min-w-[180px] max-w-[340px]"
            onSubmit={(e) => {
              e.preventDefault();
              setCustomDir(dirInput.trim());
              setSelectedProject(DEFAULT_WORKSPACE_SENTINEL);
              setActiveFile(null);
              lastFingerprintRef.current = "";
            }}
          >
            <Input
              size="sm"
              className="font-mono text-label"
              placeholder={t("本地 Git 仓库路径…", "Local Git repo path…")}
              value={dirInput}
              onChange={(e) => setDirInput(e.target.value)}
            />
            <Button type="submit" variant="tertiary" size="sm">{t("打开", "Open")}</Button>
          </form>

          {status?.isGitRepo && (
            <div className="flex items-center gap-1.5 flex-wrap">
              <button
                type="button"
                className="diff-branch-pill cursor-pointer"
                title={t("点击打开 Git 分支图谱与分支管理", "Click to open Git Graph & branch switcher")}
                onClick={() => setPanelMode("graph")}
              >
                <KenseIcons.gitBranch size={13} />
                <span className="font-semibold">{status.branch}</span>
                {status.headSha && <span className="text-fg-subtle">@{status.headSha}</span>}
                {(status.ahead || 0) > 0 && <span className="diff-stat-add">↑{status.ahead}</span>}
                {(status.behind || 0) > 0 && <span className="diff-stat-del">↓{status.behind}</span>}
              </button>
              <Badge variant="soft" size="sm" status="success" title={t("所有读取操作启用 --no-optional-locks，绝不竞争 index.lock", "All reads use --no-optional-locks (zero index.lock contention)")}>
                {t("零锁只读", "Lock-free")}
              </Badge>
              {sum && (
                <span className="font-mono text-label text-fg-subtle px-1">
                  {sum.totalFiles} {t("文件", "files")} ·{" "}
                  <span className="diff-stat-add">+{sum.additions}</span>{" "}
                  <span className="diff-stat-del">-{sum.deletions}</span>
                </span>
              )}
            </div>
          )}
        </div>

        {/* Mode & Viewer Controls */}
        <div className="flex flex-wrap items-center gap-1.5">
          <div className="diff-seg">
            <button type="button" className={`diff-seg-btn${panelMode === "working" ? " active" : ""}`} onClick={() => setPanelMode("working")}>
              {t("工作区", "Working")}{sum && sum.totalFiles > 0 ? ` (${sum.totalFiles})` : ""}
            </button>
            <button type="button" className={`diff-seg-btn${panelMode === "compare" ? " active" : ""}`} onClick={() => setPanelMode("compare")}>
              {t("分支对比", "Compare")}
            </button>
            <button type="button" className={`diff-seg-btn${panelMode === "graph" ? " active" : ""}`} onClick={() => setPanelMode("graph")}>
              {t("提交图谱", "Git Graph")}
            </button>
            <button type="button" className={`diff-seg-btn${panelMode === "stashes" ? " active" : ""}`} onClick={() => setPanelMode("stashes")}>
              {t("暂存栈", "Stashes")}{stashes.length > 0 ? ` (${stashes.length})` : ""}
            </button>
          </div>

          <div className="diff-seg">
            <button type="button" className={`diff-seg-btn${layout === "split" ? " active" : ""}`} onClick={() => setLayout("split")}>
              {t("分栏", "Split")}
            </button>
            <button type="button" className={`diff-seg-btn${layout === "unified" ? " active" : ""}`} onClick={() => setLayout("unified")}>
              {t("统一", "Unified")}
            </button>
          </div>

          <Tooltip content={t("忽略空白 (-w)", "Ignore whitespace (-w)")}>
            <Button variant={ignoreWs ? "primary" : "tertiary"} size="xs" onClick={() => setIgnoreWs((v) => !v)}>-w</Button>
          </Tooltip>
          <Tooltip content={t("展开全文或 3 行紧凑上下文", "Toggle full context vs 3-line hunks")}>
            <Button variant={fullContext ? "primary" : "tertiary"} size="xs" onClick={() => setFullContext((v) => !v)}>
              {fullContext ? t("全文", "Full") : t("紧凑", "Compact")}
            </Button>
          </Tooltip>
          <Tooltip content={t("软换行", "Wrap lines")}>
            <Button variant={wrapLines ? "primary" : "tertiary"} size="xs" onClick={() => setWrapLines((v) => !v)}>
              {t("换行", "Wrap")}
            </Button>
          </Tooltip>
          <Tooltip content={t("全文搜索 (⌘⇧F)", "Global search (⌘⇧F)")}>
            <Button variant={showGlobalSearch ? "primary" : "tertiary"} size="xs" iconOnly aria-label="Global search" onClick={() => setShowGlobalSearch((v) => !v)}>
              <KenseIcons.search size={13} />
            </Button>
          </Tooltip>
          <Tooltip content={t("2.5s 自动无锁刷新", "2.5s lock-free auto-refresh")}>
            <Button variant={autoRefresh ? "secondary" : "tertiary"} size="xs" onClick={() => setAutoRefresh((v) => !v)}>
              {autoRefresh ? t("实时", "Live") : t("暂停", "Paused")}
            </Button>
          </Tooltip>
          <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.refresh} disabled={statusLoading || logLoading} onClick={() => void refreshAll(true)}>
            {t("刷新", "Refresh")}
          </Button>
        </div>
      </div>

      {showGlobalSearch && (
        <GlobalSearchPanel
          query={globalQuery}
          scope={globalScope}
          matches={globalMatches}
          loading={globalLoading}
          onQueryChange={setGlobalQuery}
          onScopeChange={setGlobalScope}
          onSearch={() => void runGlobalSearch()}
          onSelectMatch={(m) => {
            setShowGlobalSearch(false);
            const hit = workingItems.visible.find((f) => f.path === m.path);
            if (hit) {
              openFile(hit);
              setShowFind(true);
              setFindQuery(globalQuery.trim());
            } else {
              // Open blame view on any repo file cleanly
              setActiveFile({
                key: `repo:${m.path}`,
                path: m.path,
                oldPath: "",
                scope: "unstaged",
                code: "M",
                additions: 0,
                deletions: 0,
                binary: false,
              });
              setViewerMode("blame");
            }
          }}
          onClose={() => setShowGlobalSearch(false)}
          t={t}
        />
      )}

      {statusErr && (
        <Alert status="danger">
          <AlertIcon><KenseIcons.alert /></AlertIcon>
          <AlertTitle>{statusErr}</AlertTitle>
        </Alert>
      )}

      {status && !status.isGitRepo ? (
        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardContent className="py-12">
            <Empty>
              <EmptyHeader>
                <EmptyMedia><KenseIcons.gitBranch size={28} /></EmptyMedia>
                <EmptyTitle>{t("当前目录不是 Git 仓库", "Not a Git repository")}</EmptyTitle>
                <EmptyDescription>
                  {t(`路径 ${status.repoRoot} 未检测到 .git 仓库，请选择其他项目或输入本地 Git 目录。`, `No Git repository at ${status.repoRoot}. Select another project or enter a local Git directory.`)}
                </EmptyDescription>
              </EmptyHeader>
            </Empty>
          </CardContent>
        </Card>
      ) : (
        <div className={`diff-workspace${panelMode === "graph" ? " graph-3col" : ""}`}>
          {/* Extra Left Rail in Git Graph Mode: Branches, Remotes, Tags */}
          {panelMode === "graph" && (
            <aside className="diff-refs-rail">
              <div className="diff-sidebar-top">
                <div className="text-label font-semibold mb-1.5">{t("分支与标签", "Branches & Tags")}</div>
                <form
                  className="flex items-center gap-1"
                  onSubmit={(e) => {
                    e.preventDefault();
                    handleCheckout(newBranchName, true);
                  }}
                >
                  <Input
                    size="sm"
                    placeholder={t("新建分支名…", "New branch…")}
                    value={newBranchName}
                    onChange={(e) => setNewBranchName(e.target.value)}
                  />
                  <Button type="submit" variant="tertiary" size="xs" disabled={busyOp || !newBranchName.trim()}>+</Button>
                </form>
              </div>
              <div className="diff-sidebar-body">
                <button
                  type="button"
                  className={`diff-ref-row${graphBranchFilter === "__all__" ? " active" : ""}`}
                  onClick={() => setGraphBranchFilter("__all__")}
                >
                  <KenseIcons.gitMerge size={13} />
                  <span className="truncate font-semibold">{t("所有分支 (--all)", "All Branches (--all)")}</span>
                </button>
                <div className="diff-ref-group">{t("本地分支", "Local Branches")} ({refs?.branches.length || 0})</div>
                {(refs?.branches || []).map((b) => (
                  <div key={b.name} className={`diff-ref-item${graphBranchFilter === b.name ? " active" : ""}`}>
                    <button type="button" className="diff-ref-main" onClick={() => setGraphBranchFilter(b.name)}>
                      <KenseIcons.gitBranch size={12} className={b.current ? "text-fg-success" : "text-fg-subtle"} />
                      <span className="truncate">{b.name}</span>
                      {b.current && <Badge variant="dot" size="sm" status="success">HEAD</Badge>}
                    </button>
                    <div className="diff-ref-acts">
                      {!b.current && (
                        <button
                          type="button"
                          className="diff-mini-btn"
                          title={t("签出分支 (Checkout)", "Checkout branch")}
                          disabled={busyOp}
                          onClick={() => handleCheckout(b.name, false)}
                        >
                          ✓
                        </button>
                      )}
                      <button
                        type="button"
                        className="diff-mini-btn"
                        title={t("与当前工作区对比 (Compare)", "Compare with working tree")}
                        onClick={() => {
                          setCompareBase(b.name);
                          setPanelMode("compare");
                        }}
                      >
                        ⇄
                      </button>
                    </div>
                  </div>
                ))}
                {(refs?.tags.length || 0) > 0 && (
                  <>
                    <div className="diff-ref-group">{t("标签 Tags", "Tags")} ({refs?.tags.length})</div>
                    {(refs?.tags || []).slice(0, 25).map((tg) => (
                      <div key={tg.name} className={`diff-ref-item${graphBranchFilter === tg.name ? " active" : ""}`}>
                        <button type="button" className="diff-ref-main" onClick={() => setGraphBranchFilter(tg.name)}>
                          <span className="text-fg-warning">#</span>
                          <span className="truncate">{tg.name}</span>
                        </button>
                        <button
                          type="button"
                          className="diff-mini-btn"
                          title={t("与此 Tag 对比", "Compare with tag")}
                          onClick={() => {
                            setCompareBase(tg.name);
                            setPanelMode("compare");
                          }}
                        >
                          ⇄
                        </button>
                      </div>
                    ))}
                  </>
                )}
                {(refs?.remotes.length || 0) > 0 && (
                  <>
                    <div className="diff-ref-group">{t("远程分支", "Remotes")} ({refs?.remotes.length})</div>
                    {(refs?.remotes || []).slice(0, 25).map((rm) => (
                      <div key={rm.name} className={`diff-ref-item${graphBranchFilter === rm.name ? " active" : ""}`}>
                        <button type="button" className="diff-ref-main" onClick={() => setGraphBranchFilter(rm.name)}>
                          <KenseIcons.cloud size={12} className="text-fg-subtle" />
                          <span className="truncate">{rm.name}</span>
                        </button>
                      </div>
                    ))}
                  </>
                )}
              </div>
            </aside>
          )}

          {/* Primary Sidebar: Working Tree + Commit Box / Branch Compare / Commit Graph / Stashes */}
          <aside className="diff-sidebar">
            {panelMode === "working" && (
              <>
                <div className="diff-sidebar-top">
                  <div className="flex items-center gap-1.5">
                    <Input size="sm" placeholder={t("过滤文件路径…", "Filter files…")} value={fileQuery} onChange={(e) => setFileQuery(e.target.value)} />
                    <Tooltip content={treeMode ? t("平铺列表", "Flat list") : t("目录树", "Tree view")}>
                      <Button variant="tertiary" size="sm" iconOnly aria-label="Toggle tree" onClick={() => setTreeMode((v) => !v)}>
                        {treeMode ? <KenseIcons.hierarchy size={14} /> : <KenseIcons.layers size={14} />}
                      </Button>
                    </Tooltip>
                  </div>
                  <div className="flex flex-wrap items-center gap-1 mt-2">
                    {(
                      [
                        ["all", t("全部", "All"), sum?.totalFiles || 0],
                        ["staged", t("暂存", "Staged"), sum?.staged || 0],
                        ["unstaged", t("未暂存", "Unstaged"), sum?.unstaged || 0],
                        ["untracked", t("未跟踪", "Untracked"), sum?.untracked || 0],
                      ] as Array<[ScopeFilter, string, number]>
                    ).map(([k, lbl, cnt]) => (
                      <button key={k} type="button" className={`diff-chip${scopeFilter === k ? " active" : ""}`} onClick={() => setScopeFilter(k)}>
                        {lbl} <span className="font-mono opacity-75">{cnt}</span>
                      </button>
                    ))}
                  </div>
                </div>
                <div className="diff-sidebar-body">
                  {workingItems.visible.length === 0 ? (
                    <div className="py-10 px-4 text-center text-label text-fg-subtle">
                      {status?.files?.length ? t("无匹配文件", "No matching files") : t("工作区干净", "Working tree is clean")}
                    </div>
                  ) : (
                    <>
                      {(scopeFilter === "all" || scopeFilter === "conflict") &&
                        renderSection(t("合并冲突", "Conflicts"), "conflict", workingItems.conflicts, "danger")}
                      {(scopeFilter === "all" || scopeFilter === "staged") &&
                        renderSection(t("已暂存变更", "Staged Changes"), "staged", workingItems.staged, "success", {
                          label: t("全部取消", "Unstage All"),
                          onClick: () => void runMutation("/api/diff/unstage", { all: true }, t("已取消暂存全部文件", "Unstaged all files")),
                        })}
                      {(scopeFilter === "all" || scopeFilter === "unstaged") &&
                        renderSection(t("未暂存变更", "Unstaged Changes"), "unstaged", workingItems.unstaged, "warning", {
                          label: t("全部暂存", "Stage All"),
                          onClick: () => void runMutation("/api/diff/stage", { all: true }, t("已暂存全部变更", "Staged all changes")),
                        })}
                      {(scopeFilter === "all" || scopeFilter === "untracked") &&
                        renderSection(t("未跟踪文件", "Untracked Files"), "untracked", workingItems.untracked, "neutral", {
                          label: t("全部追踪", "Stage All"),
                          onClick: () => void runMutation("/api/diff/stage", { paths: workingItems.untracked.map((u) => u.path) }, t("已暂存全部未跟踪文件", "Staged untracked files")),
                        })}
                    </>
                  )}
                </div>

                {/* Docked DiffCode Commit & Amend Panel */}
                <div className="diff-commit-dock">
                  <textarea
                    className="diff-commit-textarea"
                    rows={3}
                    placeholder={t("输入提交说明… (⌘↵ 提交已暂存变更)", "Commit message… (⌘↵ to commit staged)")}
                    value={commitMsg}
                    onChange={(e) => setCommitMsg(e.target.value)}
                    onKeyDown={(e) => {
                      if ((e.metaKey || e.ctrlKey) && e.key === "Enter") {
                        e.preventDefault();
                        handleCommit();
                      }
                    }}
                  />
                  <div className="flex items-center justify-between gap-2 mt-1.5">
                    <label className="inline-flex items-center gap-1.5 text-[11.5px] text-fg-muted cursor-pointer select-none">
                      <input
                        type="checkbox"
                        checked={amendMode}
                        onChange={(e) => {
                          const on = e.target.checked;
                          setAmendMode(on);
                          if (on && !commitMsg.trim() && status?.lastCommitMessage) {
                            setCommitMsg(status.lastCommitMessage);
                          }
                        }}
                      />
                      <span>Amend</span>
                    </label>
                    <div className="flex items-center gap-1">
                      <Tooltip content={t("撤销最近一次提交 (git reset --soft HEAD~1)", "Undo last commit (soft reset)")}>
                        <Button variant="ghost" size="xs" disabled={busyOp || !status?.headSha} onClick={handleUndoLastCommit}>
                          ↺ {t("撤销", "Undo")}
                        </Button>
                      </Tooltip>
                      <Button
                        variant="primary"
                        size="xs"
                        disabled={busyOp || !commitMsg.trim() || (!amendMode && (sum?.staged || 0) === 0)}
                        onClick={handleCommit}
                      >
                        {amendMode
                          ? t("修正提交", "Amend")
                          : t(`提交 (${sum?.staged || 0})`, `Commit (${sum?.staged || 0})`)}
                      </Button>
                    </div>
                  </div>
                </div>
              </>
            )}

            {panelMode === "compare" && (
              <>
                <div className="diff-sidebar-top flex flex-col gap-2">
                  <div className="text-label font-semibold">{t("与基准分支对比 (Compare)", "Compare with Branch / Tag")}</div>
                  <Select size="sm" value={compareBase} onValueChange={setCompareBase}>
                    <SelectTrigger className="w-full bg-surface-floating" />
                    <SelectContent>
                      {allRefNames.map((rn) => (
                        <SelectItem key={rn} value={rn}>{rn}</SelectItem>
                      ))}
                    </SelectContent>
                  </Select>
                  <Input size="sm" placeholder={t("过滤变更文件…", "Filter changed files…")} value={fileQuery} onChange={(e) => setFileQuery(e.target.value)} />
                  {compareData && (
                    <div className="flex items-center justify-between text-[11px] font-mono text-fg-subtle">
                      <span>{compareData.summary.totalFiles} {t("文件", "files")}</span>
                      <span>
                        <span className="diff-stat-add">+{compareData.summary.additions}</span>{" "}
                        <span className="diff-stat-del">-{compareData.summary.deletions}</span>
                      </span>
                    </div>
                  )}
                </div>
                <div className="diff-sidebar-body">
                  {compareLoading ? (
                    <div className="py-8 text-center text-label text-fg-subtle">{t("正在计算分支差异…", "Computing branch diff…")}</div>
                  ) : compareFiles.length === 0 ? (
                    <div className="py-8 text-center text-label text-fg-subtle">{t("与基准分支无差异", "No differences vs selected base")}</div>
                  ) : (
                    compareFiles.map((f) => renderFileRow(f, 0, false))
                  )}
                </div>
              </>
            )}

            {panelMode === "graph" && (
              <>
                <div className="diff-sidebar-top">
                  <Input
                    size="sm"
                    placeholder={t("搜索提交信息、SHA 或作者…", "Search commits, SHA, author…")}
                    value={commitQuery}
                    onChange={(e) => setCommitQuery(e.target.value)}
                  />
                </div>
                <div className="diff-sidebar-body">
                  {logLoading && commits.length === 0 ? (
                    <div className="py-8 text-center text-label text-fg-subtle">{t("正在构建 Git 图谱…", "Building Git graph…")}</div>
                  ) : filteredCommits.length === 0 ? (
                    <div className="py-8 text-center text-label text-fg-subtle">{t("暂无提交记录", "No commits found")}</div>
                  ) : (
                    <CommitGraphList
                      commits={filteredCommits}
                      activeSha={activeCommitSha}
                      commitFiles={commitDetail?.files || []}
                      commitLoading={commitLoading}
                      activeFileKey={activeFile?.key || ""}
                      en={en}
                      onSelectCommit={(sha) => setActiveCommitSha(sha)}
                      onSelectFile={(sha, cf) =>
                        openFile({
                          key: `commit:${sha}:${cf.path}`,
                          path: cf.path,
                          oldPath: cf.oldPath || "",
                          scope: "commit",
                          code: cf.status || "M",
                          additions: cf.additions,
                          deletions: cf.deletions,
                          binary: cf.binary,
                          commit: sha,
                        })
                      }
                      t={t}
                    />
                  )}
                </div>
              </>
            )}

            {panelMode === "stashes" && (
              <>
                <div className="diff-sidebar-top flex flex-col gap-2">
                  <div className="text-label font-semibold">{t("新建暂存栈 (Git Stash)", "Save to Stash")}</div>
                  <Input
                    size="sm"
                    placeholder={t("可选备注说明…", "Optional stash message…")}
                    value={stashMsg}
                    onChange={(e) => setStashMsg(e.target.value)}
                  />
                  <div className="flex items-center justify-between gap-2">
                    <label className="inline-flex items-center gap-1.5 text-[11px] text-fg-muted cursor-pointer">
                      <input type="checkbox" checked={stashUntracked} onChange={(e) => setStashUntracked(e.target.checked)} />
                      <span>{t("含未跟踪 (-u)", "Include untracked")}</span>
                    </label>
                    <Button variant="primary" size="xs" disabled={busyOp} onClick={() => handleStashAction("push")}>
                      {t("暂存当前工作区", "Stash Push")}
                    </Button>
                  </div>
                </div>
                <div className="diff-sidebar-body">
                  {stashes.length === 0 ? (
                    <div className="py-10 px-4 text-center text-label text-fg-subtle">{t("暂无 Stash 记录", "No stashes saved")}</div>
                  ) : (
                    stashes.map((s) => {
                      const sel = s.ref === activeStashRef;
                      return (
                        <div key={s.ref} className={`diff-commit-block${sel ? " active" : ""}`}>
                          <div className="p-2.5 flex flex-col gap-1">
                            <button
                              type="button"
                              className="text-left w-full"
                              onClick={() => {
                                setActiveStashRef(s.ref);
                                void fetchStashShow(s.ref);
                              }}
                            >
                              <div className="flex items-center justify-between gap-2">
                                <span className="font-mono text-[11.5px] font-semibold text-fg-brand">{s.ref}</span>
                                <span className="text-[11px] text-fg-subtle">{fmtRelTime(s.timestamp, en)}</span>
                              </div>
                              <div className="text-label text-fg-default truncate mt-0.5">{s.message}</div>
                            </button>
                            <div className="flex items-center gap-1 mt-1">
                              <Button variant="tertiary" size="xs" disabled={busyOp} onClick={() => handleStashAction("apply", s.ref)}>
                                {t("应用", "Apply")}
                              </Button>
                              <Button variant="tertiary" size="xs" disabled={busyOp} onClick={() => handleStashAction("pop", s.ref)}>
                                {t("弹出", "Pop")}
                              </Button>
                              <Button variant="ghost" size="xs" disabled={busyOp} onClick={() => handleStashAction("drop", s.ref)}>
                                {t("删除", "Drop")}
                              </Button>
                            </div>
                          </div>
                          {sel && stashFiles.length > 0 && (
                            <div className="diff-commit-files">
                              {stashFiles.map((sf) => renderFileRow(sf, 0, false))}
                            </div>
                          )}
                        </div>
                      );
                    })
                  )}
                </div>
              </>
            )}
          </aside>

          {/* Right Pane: Diff / Blame / File History / Image Diff / Markdown Preview */}
          <section className="diff-viewer">
            {panelMode === "graph" && commitDetail?.commit && (
              <div className="diff-commit-banner">
                <div className="flex items-center justify-between gap-2 flex-wrap">
                  <div className="flex items-center gap-2 min-w-0">
                    <span className="font-mono text-label font-semibold text-fg-brand">{commitDetail.commit.shortSha}</span>
                    <span className="text-body font-semibold truncate">{commitDetail.commit.subject}</span>
                  </div>
                  <div className="flex items-center gap-2 text-label text-fg-subtle font-mono">
                    <span>{commitDetail.commit.author}</span>
                    <span>·</span>
                    <span>{fmtRelTime(commitDetail.commit.timestamp, en)}</span>
                    <span>·</span>
                    <span className="diff-stat-add">+{commitDetail.summary.additions}</span>
                    <span className="diff-stat-del">-{commitDetail.summary.deletions}</span>
                    <Button variant="ghost" size="xs" iconOnly aria-label="Copy SHA" onClick={() => copyText(commitDetail.commit.sha, "SHA")}>
                      <KenseIcons.copy size={13} />
                    </Button>
                  </div>
                </div>
                {commitDetail.commit.body && (
                  <pre className="mt-1 text-label text-fg-subtle whitespace-pre-wrap font-mono">{commitDetail.commit.body}</pre>
                )}
              </div>
            )}

            {activeFile ? (
              <>
                {/* Sticky File Header + Sub-View Tabs */}
                <div className="diff-file-hdr">
                  <div className="flex items-center gap-2 min-w-0 flex-1">
                    <span className={codeBadgeClass(activeFile.code)}>{activeFile.code}</span>
                    <span className="font-mono text-label font-semibold truncate" title={activeFile.path}>
                      {activeFile.oldPath ? `${activeFile.oldPath} → ${activeFile.path}` : activeFile.path}
                    </span>
                    <Badge
                      variant="soft"
                      size="sm"
                      status={
                        activeFile.scope === "staged"
                          ? "success"
                          : activeFile.scope === "untracked"
                            ? "neutral"
                            : activeFile.scope === "commit" || activeFile.scope === "branch"
                              ? "info"
                              : "warning"
                      }
                    >
                      {activeFile.scope === "staged"
                        ? t("已暂存", "Staged")
                        : activeFile.scope === "untracked"
                          ? t("未跟踪", "Untracked")
                          : activeFile.scope === "commit"
                            ? (activeFile.commit || "").slice(0, 7)
                            : activeFile.scope === "branch"
                              ? `vs ${activeFile.baseRef}`
                              : activeFile.scope === "stash"
                                ? activeFile.stashRef || "stash"
                                : t("未暂存", "Unstaged")}
                    </Badge>
                    {viewerMode === "diff" && diffData && !diffData.binary && (
                      <span className="font-mono text-label flex items-center gap-1.5">
                        <span className="diff-stat-add">+{diffData.additions}</span>
                        <span className="diff-stat-del">-{diffData.deletions}</span>
                      </span>
                    )}
                  </div>

                  <div className="flex items-center gap-1 flex-wrap flex-none">
                    {/* Sub-view switcher: Diff / Image / Markdown / Blame / File History */}
                    <div className="diff-seg">
                      <button type="button" className={`diff-seg-btn${viewerMode === "diff" ? " active" : ""}`} onClick={() => setViewerMode("diff")}>
                        Diff
                      </button>
                      {activeIsImage && (
                        <button type="button" className={`diff-seg-btn${viewerMode === "image" ? " active" : ""}`} onClick={() => setViewerMode("image")}>
                          {t("图片", "Image")}
                        </button>
                      )}
                      {activeIsMarkdown && (
                        <button type="button" className={`diff-seg-btn${viewerMode === "markdown" ? " active" : ""}`} onClick={() => setViewerMode("markdown")}>
                          {t("预览", "Preview")}
                        </button>
                      )}
                      {activeFile.scope !== "untracked" && (
                        <>
                          <button type="button" className={`diff-seg-btn${viewerMode === "blame" ? " active" : ""}`} onClick={() => setViewerMode("blame")}>
                            Blame
                          </button>
                          <button type="button" className={`diff-seg-btn${viewerMode === "fileHistory" ? " active" : ""}`} onClick={() => setViewerMode("fileHistory")}>
                            {t("历史", "History")}
                          </button>
                        </>
                      )}
                    </div>

                    {/* Quick File Stage / Unstage / Discard in Header */}
                    {panelMode === "working" && (activeFile.scope === "unstaged" || activeFile.scope === "untracked") && (
                      <>
                        <Button variant="tertiary" size="xs" disabled={busyOp} onClick={() => stageFile(activeFile.path)}>
                          + {t("暂存", "Stage")}
                        </Button>
                        <Button variant="ghost" size="xs" disabled={busyOp} onClick={() => discardFile(activeFile)}>
                          ↺ {t("回滚", "Discard")}
                        </Button>
                      </>
                    )}
                    {panelMode === "working" && activeFile.scope === "staged" && (
                      <Button variant="tertiary" size="xs" disabled={busyOp} onClick={() => unstageFile(activeFile.path)}>
                        − {t("取消暂存", "Unstage")}
                      </Button>
                    )}

                    <Tooltip content={t("文件内查找 (⌘F)", "Find in file (⌘F)")}>
                      <Button variant={showFind ? "primary" : "ghost"} size="xs" iconOnly aria-label="Find in file" onClick={() => setShowFind((v) => !v)}>
                        <KenseIcons.search size={13} />
                      </Button>
                    </Tooltip>
                    <Tooltip content={t("复制路径", "Copy path")}>
                      <Button variant="ghost" size="xs" iconOnly aria-label="Copy path" onClick={() => copyText(activeFile.path, t("路径", "path"))}>
                        <KenseIcons.copy size={13} />
                      </Button>
                    </Tooltip>
                    {viewerMode === "diff" && parsed.hunks.length > 0 && (
                      <>
                        <Button variant="tertiary" size="xs" onClick={() => jumpToHunk(-1)} disabled={activeHunkIdx <= 0}>↑</Button>
                        <span className="font-mono text-[11px] text-fg-subtle px-0.5">{activeHunkIdx + 1}/{parsed.hunks.length}</span>
                        <Button variant="tertiary" size="xs" onClick={() => jumpToHunk(1)} disabled={activeHunkIdx >= parsed.hunks.length - 1}>↓</Button>
                      </>
                    )}
                    <Button variant="ghost" size="xs" iconOnly aria-label="Prev file" onClick={() => stepFile(-1)}>
                      <KenseIcons.arrowLeft size={13} />
                    </Button>
                    <Button variant="ghost" size="xs" iconOnly aria-label="Next file" onClick={() => stepFile(1)}>
                      <KenseIcons.arrowRight size={13} />
                    </Button>
                  </div>
                </div>

                {/* In-File Find Bar (⌘F) */}
                {showFind && (
                  <div className="diff-find-bar">
                    <KenseIcons.search size={13} className="text-fg-subtle" />
                    <input
                      autoFocus
                      className="diff-find-input"
                      placeholder={t("在当前差异中查找…", "Find in current diff…")}
                      value={findQuery}
                      onChange={(e) => setFindQuery(e.target.value)}
                    />
                    <span className="font-mono text-[11px] text-fg-subtle">
                      {findQuery.trim() ? `${findHitCount} ${t("匹配", "matches")}` : ""}
                    </span>
                    <Button variant="ghost" size="xs" iconOnly aria-label="Close find" onClick={() => { setShowFind(false); setFindQuery(""); }}>
                      <KenseIcons.close size={12} />
                    </Button>
                  </div>
                )}

                {/* Selected Lines Floating Action Bar (Line-level Stage / Unstage / Discard / Copy for Agent) */}
                {canPatchActive && selLineIdxs.size > 0 && (
                  <div className="diff-sel-bar">
                    <span className="text-label font-semibold">
                      {t(`已选 ${selLineIdxs.size} 行变更`, `${selLineIdxs.size} changed line(s) selected`)}
                    </span>
                    <div className="flex items-center gap-1.5">
                      {activeFile.scope === "unstaged" && (
                        <>
                          <Button variant="primary" size="xs" disabled={busyOp} onClick={() => applySelectedLinesAction("stage")}>
                            + {t("暂存选中行", "Stage Selected Lines")}
                          </Button>
                          <Button variant="tertiary" size="xs" disabled={busyOp} onClick={() => applySelectedLinesAction("discard")}>
                            ↺ {t("回滚选中行", "Discard Selected Lines")}
                          </Button>
                        </>
                      )}
                      {activeFile.scope === "staged" && (
                        <Button variant="primary" size="xs" disabled={busyOp} onClick={() => applySelectedLinesAction("unstage")}>
                          − {t("取消暂存选中行", "Unstage Selected Lines")}
                        </Button>
                      )}
                      <Button variant="tertiary" size="xs" onClick={copySelectedAgentRef}>
                        {t("复制行号给 Agent", "Copy path:L1-L2")}
                      </Button>
                      <Button variant="ghost" size="xs" onClick={clearLineSelection}>{t("清除", "Clear")}</Button>
                    </div>
                  </div>
                )}

                {/* File History Sub-strip */}
                {viewerMode === "fileHistory" && (
                  <div className="diff-file-hist-bar">
                    {fileHistLoading ? (
                      <span className="text-label text-fg-subtle px-2">{t("加载文件提交历史…", "Loading file history…")}</span>
                    ) : fileHist.length === 0 ? (
                      <span className="text-label text-fg-subtle px-2">{t("该文件暂无提交历史", "No commit history for this file")}</span>
                    ) : (
                      fileHist.map((c) => (
                        <button
                          key={c.sha}
                          type="button"
                          className={`diff-hist-pill${fileHistSha === c.sha ? " active" : ""}`}
                          title={`${c.shortSha} · ${c.author} · ${c.subject}`}
                          onClick={() => setFileHistSha(c.sha)}
                        >
                          <span className="font-mono font-semibold text-fg-brand">{c.shortSha}</span>
                          <span className="truncate max-w-[180px]">{c.subject}</span>
                          <span className="text-fg-subtle">{fmtRelTime(c.timestamp, en)}</span>
                        </button>
                      ))
                    )}
                  </div>
                )}

                {/* Main Viewer Scroll Area */}
                <div ref={diffScrollRef} className="diff-scroll">
                  {viewerMode === "image" ? (
                    <ImageDiffPanel before={imgBefore} after={imgAfter} loading={imgLoading} t={t} />
                  ) : viewerMode === "markdown" ? (
                    <MarkdownPreviewPanel
                      text={mdText}
                      loading={mdLoading}
                      revLabel={activeFile.scope === "staged" ? "INDEX" : activeFile.commit ? activeFile.commit.slice(0, 7) : "WORKTREE"}
                      t={t}
                    />
                  ) : viewerMode === "blame" ? (
                    <BlamePanel
                      path={activeFile.path}
                      lines={blameData?.lines || []}
                      truncated={Boolean(blameData?.truncated)}
                      loading={blameLoading}
                      error={blameErr}
                      en={en}
                      onOpenCommit={(sha) => {
                        setPanelMode("graph");
                        setActiveCommitSha(sha);
                        setViewerMode("diff");
                      }}
                      t={t}
                    />
                  ) : diffLoading && !activeDiffText ? (
                    <div className="py-12 text-center text-label text-fg-subtle">{t("正在解析文件差异…", "Loading diff…")}</div>
                  ) : diffErr ? (
                    <div className="p-4">
                      <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{diffErr}</AlertTitle></Alert>
                    </div>
                  ) : diffData?.binary && viewerMode === "diff" ? (
                    <div className="py-14 text-center flex flex-col items-center gap-2 text-fg-subtle">
                      <KenseIcons.file size={26} />
                      <div className="text-body font-medium text-fg-default">{t("二进制文件变更", "Binary file changed")}</div>
                      <div className="font-mono text-label">{diffData.diff.trim() || activeFile.path}</div>
                      {activeIsImage && (
                        <Button variant="primary" size="xs" onClick={() => setViewerMode("image")}>
                          {t("打开图片对比视图", "Open Image Diff")}
                        </Button>
                      )}
                    </div>
                  ) : parsed.hunks.length === 0 ? (
                    <div className="py-14 text-center text-label text-fg-subtle">
                      {ignoreWs
                        ? t("忽略空白后无文本差异（可关闭 -w 查看空白变更）", "No textual diff when ignoring whitespace")
                        : t("无文本差异（权限变更、纯重命名或空文件）", "No textual diff (mode-only, rename, or empty)")}
                    </div>
                  ) : (
                    <>
                      {diffData?.truncated && (
                        <div className="p-2.5 border-b border-border-subtle">
                          <Alert status="warning">
                            <AlertIcon><KenseIcons.alert /></AlertIcon>
                            <AlertTitle>{t("差异超过预览上限，已截断以保持极速渲染。", "Diff truncated at preview cap for smooth rendering.")}</AlertTitle>
                          </Alert>
                        </div>
                      )}
                      {parsed.hunks.map((hunk) => (
                        <div
                          key={hunk.id}
                          ref={(el) => {
                            if (el) hunkRefs.current.set(hunk.id, el);
                            else hunkRefs.current.delete(hunk.id);
                          }}
                          className="diff-hunk"
                        >
                          <div className="diff-hunk-hdr">
                            <div className="flex items-center gap-2 min-w-0 flex-1">
                              <span className="font-mono">
                                @@ -{hunk.oldStart},{hunk.oldCount} +{hunk.newStart},{hunk.newCount} @@
                              </span>
                              {hunk.section && <span className="diff-hunk-sec">{hunk.section}</span>}
                            </div>
                            {canPatchActive && (
                              <div className="flex items-center gap-1 flex-none">
                                {activeFile.scope === "unstaged" && (
                                  <>
                                    <button
                                      type="button"
                                      className="diff-hunk-btn"
                                      disabled={busyOp}
                                      onClick={() => applyHunkAction(hunk, "stage")}
                                    >
                                      + {t("暂存块", "Stage Hunk")}
                                    </button>
                                    <button
                                      type="button"
                                      className="diff-hunk-btn danger"
                                      disabled={busyOp}
                                      onClick={() => applyHunkAction(hunk, "discard")}
                                    >
                                      ↺ {t("回滚块", "Discard Hunk")}
                                    </button>
                                  </>
                                )}
                                {activeFile.scope === "staged" && (
                                  <button
                                    type="button"
                                    className="diff-hunk-btn"
                                    disabled={busyOp}
                                    onClick={() => applyHunkAction(hunk, "unstage")}
                                  >
                                    − {t("取消暂存块", "Unstage Hunk")}
                                  </button>
                                )}
                              </div>
                            )}
                          </div>
                          {layout === "split" ? renderSplitHunkLines(hunk) : renderUnifiedHunkLines(hunk)}
                        </div>
                      ))}
                    </>
                  )}
                </div>
              </>
            ) : (
              <div className="flex-1 flex items-center justify-center p-8">
                <Empty>
                  <EmptyHeader>
                    <EmptyMedia><KenseIcons.checkCircle size={28} /></EmptyMedia>
                    <EmptyTitle>
                      {panelMode === "working"
                        ? t("工作区很干净", "Working tree is clean")
                        : panelMode === "compare"
                          ? t("与基准分支一致", "No differences vs base branch")
                          : panelMode === "stashes"
                            ? t("选择一个 Stash 查看内容", "Select a stash to inspect")
                            : t("选择一次提交查看变更", "Select a commit to inspect")}
                    </EmptyTitle>
                    <EmptyDescription>
                      {t(
                        "支持零锁实时追踪本地/AI Agent 修改、Hunk/单行级暂存与回滚、Commit/Amend、Git 分支图谱、分支对比、Blame、文件历史、Stash、图片对比与 Markdown 预览。",
                        "Lock-free live change tracking, hunk & line-level stage/discard, Commit/Amend, Git Graph, Compare with Branch, Blame, File History, Stashes, Image Diff & Markdown Preview.",
                      )}
                    </EmptyDescription>
                  </EmptyHeader>
                </Empty>
              </div>
            )}
          </section>
        </div>
      )}
      <Dialog open={Boolean(confirmDlg)} onOpenChange={(o) => !o && setConfirmDlg(null)}>
        <DialogContent className="max-w-md" aria-label={confirmDlg?.title || "Confirm"}>
          <DialogHeader>
            <DialogTitle>{confirmDlg?.title || ""}</DialogTitle>
            <DialogDescription>{confirmDlg?.desc || ""}</DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button variant="tertiary" onClick={() => setConfirmDlg(null)}>
              {t("取消", "Cancel")}
            </Button>
            <Button
              variant="destructive"
              onClick={() => {
                const fn = confirmDlg?.onConfirm;
                setConfirmDlg(null);
                fn?.();
              }}
            >
              {confirmDlg?.okLabel || t("确认", "Confirm")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
