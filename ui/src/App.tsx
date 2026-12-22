import "./zeron.css";
import { createRoot } from "react-dom/client";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Alert,
  AlertAction,
  AlertIcon,
  AlertTitle,
  Badge,
  Button,
  Card,
  CardAction,
  CardContent,
  CardHeader,
  CardTitle,
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  Empty,
  EmptyHeader,
  EmptyMedia,
  EmptyTitle,
  Input,
  KenseIcons,
  KenseMark,
  MetricCard,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SurfaceProvider,
  Switch,
  TabItem,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
  Tabs,
  TabsList,
  Tooltip,
  TooltipProvider,
  useKenseLocale,
  useKenseTheme,
} from "@kense/ui";
import { DagView } from "./DagView";
import {
  declaredLinks,
  fmtDur,
  fmtTs,
  hlJson,
  inSidebar,
  isErrLog,
  isTask,
  labelGroups,
  RESOURCE_COLOR_COUNT,
  resEndpoints,
  resourceColorIndex,
  resourceGraph,
  resourceLabels,
  type ResourceItem,
  resState,
  stripAnsi,
  type LogEntry,
  type ViewSnapshot,
} from "./utils";

type DetailTab = "logs" | "overview" | "config" | "dag";
type StatusFilter = "all" | "ok" | "pending" | "error";
type LevelFilter = "all" | "error" | "ok" | "live";

const apiBase = location.pathname.startsWith("/kact/") || location.pathname === "/kact" ? "/kact" : "";
const ALL_LABELS_SENTINEL = "__all__";

function statusToBadge(st: string): "success" | "danger" | "warning" | "neutral" {
  if (st === "ok") return "success";
  if (st === "error") return "danger";
  if (st === "pending") return "warning";
  return "neutral";
}

function App() {
  const { theme, toggleTheme } = useKenseTheme("kense.theme");
  const { locale, toggleLocale } = useKenseLocale("kact-lang", "zh");
  const en = locale === "en";
  const dark = theme === "dark";
  const t = useCallback((zh: string, english: string) => (en ? english : zh), [en]);

  const [snap, setSnap] = useState<ViewSnapshot>({});
  const [loaded, setLoaded] = useState(false);
  const [online, setOnline] = useState(true);
  const [logs, setLogs] = useState<LogEntry[]>([]);
  const lastSeqRef = useRef(0);
  const inFlightRef = useRef(false);

  const [sel, setSel] = useState("");
  const [tab, setTab] = useState<DetailTab>(() => {
    try {
      const saved = localStorage.getItem("kact-dev-tab") as DetailTab | null;
      if (saved && ["logs", "overview", "config", "dag"].includes(saved)) return saved;
    } catch {}
    return "logs";
  });
  const [resFilter, setResFilter] = useState("");
  const [statusF, setStatusF] = useState<StatusFilter>("all");
  const [groupBy, setGroupBy] = useState<"stage" | "label">("stage");
  const [labelF, setLabelF] = useState("");
  const [folded, setFolded] = useState<Set<string>>(() => new Set(["tasks"]));

  const [logFilter, setLogFilter] = useState("");
  const [useRegex, setUseRegex] = useState(false);
  const [levelF, setLevelF] = useState<LevelFilter>("all");
  const [follow, setFollow] = useState(true);
  const [wrap, setWrap] = useState(true);
  const [showTs, setShowTs] = useState(true);
  const logsRef = useRef<HTMLDivElement>(null);
  const filterRef = useRef<HTMLInputElement>(null);
  const cmdkListRef = useRef<HTMLDivElement>(null);

  const [modal, setModal] = useState<"" | "cmdk" | "args" | "keys" | "stop">("");
  const [cmdkQ, setCmdkQ] = useState("");
  const [cmdkIdx, setCmdkIdx] = useState(0);
  const [argsMap, setArgsMap] = useState<Record<string, string>>({});
  const [rawArgs, setRawArgs] = useState("");
  const [modalErr, setModalErr] = useState("");
  const [toastMsg, setToastMsg] = useState("");
  const toastTimer = useRef<number | undefined>(undefined);

  const toast = useCallback((msg: string) => {
    setToastMsg(msg);
    window.clearTimeout(toastTimer.current);
    toastTimer.current = window.setTimeout(() => setToastMsg(""), 2400);
  }, []);

  useEffect(() => {
    try {
      localStorage.setItem("kact-dev-tab", tab);
    } catch {}
  }, [tab]);

  const refresh = useCallback(async () => {
    if (inFlightRef.current) return;
    inFlightRef.current = true;
    try {
      const r = await fetch(`${apiBase}/api/v1alpha1/view?after=${lastSeqRef.current}`, { cache: "no-store" });
      if (!r.ok) throw new Error(String(r.status));
      const d: ViewSnapshot = await r.json();
      setOnline(true);
      setLoaded(true);
      setSnap(d);
      if (d.logs?.length) {
        const added: LogEntry[] = [];
        for (const l of d.logs) {
          if (l.seq > lastSeqRef.current) {
            lastSeqRef.current = l.seq;
            added.push(l);
          }
        }
        if (added.length) {
          setLogs((prev) => {
            const next = prev.concat(added);
            return next.length > 1500 ? next.slice(-1000) : next;
          });
        }
      }
    } catch {
      setOnline(false);
    } finally {
      inFlightRef.current = false;
    }
  }, []);

  useEffect(() => {
    void refresh();
    const timer = window.setInterval(() => {
      if (!document.hidden) void refresh();
    }, 1000);
    return () => window.clearInterval(timer);
  }, [refresh]);

  const resources = snap.resources || [];
  const session = snap.session || {};
  const graph = useMemo(() => resourceGraph(resources), [resources]);
  const resColorMap = useMemo(() => {
    const m = new Map<string, number>();
    resources.forEach((r, i) => m.set(r.name, i % RESOURCE_COLOR_COUNT));
    return m;
  }, [resources]);

  const statusLabel = useCallback(
    (r: ResourceItem) => {
      if (r.disabled) return t("已停用", "Disabled");
      const st = resState(r);
      if (st === "ok") return isTask(r) ? t("已完成", "Done") : t("就绪", "Ready");
      if (st === "error") return t("异常", "Error");
      return t("运行中", "Pending");
    },
    [t],
  );

  const summary = useMemo(() => {
    let ok = 0;
    let pending = 0;
    let error = 0;
    for (const r of resources) {
      const st = resState(r);
      if (st === "ok") ok++;
      else if (st === "pending") pending++;
      else if (st === "error") error++;
    }
    return { ok, pending, error, total: resources.length };
  }, [resources]);

  // Preserve smoke.cjs:222 contract: document.title includes `${ok}/${total}`.
  useEffect(() => {
    const ws = session.workspace || "KAct";
    const errPrefix = summary.error ? `⚠ ${summary.error} · ` : "";
    const countSuffix = summary.total ? ` (${summary.ok}/${summary.total})` : "";
    document.title = `${errPrefix}${ws}${countSuffix} · KAct`;
  }, [session.workspace, summary.error, summary.ok, summary.total]);

  const ctrl = useCallback(
    async (action: string, name: string, extra?: Record<string, unknown>, successMsg?: string) => {
      try {
        const r = await fetch(`${apiBase}/api/control/${action}`, {
          method: "POST",
          headers: { "Content-Type": "application/json", "X-Kact-Control": "1" },
          body: JSON.stringify({ name, ...(extra || {}) }),
        });
        if (r.ok) {
          if (successMsg) toast(successMsg);
          setTimeout(() => void refresh(), 150);
          return { ok: true, error: "" };
        }
        let err = "";
        try {
          err = (await r.json()).error || "";
        } catch {}
        const msg = err || `HTTP ${r.status}`;
        toast(msg);
        return { ok: false, error: msg };
      } catch {
        const msg = t("无法连接控制面", "Control API unavailable");
        toast(msg);
        return { ok: false, error: msg };
      }
    },
    [refresh, t, toast],
  );

  const runAction = useCallback(
    (act: "trigger" | "rebuild" | "enable" | "disable", name: string) => {
      if (act === "trigger") void ctrl("trigger", name, { force: false }, t(`已触发 ${name}`, `Triggered ${name}`));
      else if (act === "rebuild") void ctrl("trigger", name, { force: true }, t(`正在重建 ${name}`, `Rebuilding ${name}`));
      else if (act === "enable") void ctrl("enable", name, {}, t(`已启用 ${name}`, `Enabled ${name}`));
      else void ctrl("disable", name, {}, t(`已停用 ${name}`, `Disabled ${name}`));
    },
    [ctrl, t],
  );

  const sidebarAll = useMemo(() => resources.filter(inSidebar), [resources]);
  const allLabels = useMemo(() => {
    const counts = new Map<string, number>();
    for (const r of sidebarAll) {
      for (const l of resourceLabels(r)) counts.set(l, (counts.get(l) || 0) + 1);
    }
    return [...counts.entries()].sort((a, b) => a[0].localeCompare(b[0]));
  }, [sidebarAll]);

  const scopedResources = useMemo(() => {
    const f = resFilter.trim().toLowerCase();
    return sidebarAll.filter((r) => {
      if (labelF && !resourceLabels(r).includes(labelF)) return false;
      if (f) {
        const hay = [r.name, r.kind, r.podName, r.lastError, resourceLabels(r).join(" ")].filter(Boolean).join(" ").toLowerCase();
        if (!hay.includes(f)) return false;
      }
      return true;
    });
  }, [labelF, resFilter, sidebarAll]);

  const scopedCounts = useMemo(() => {
    const c = { all: scopedResources.length, ok: 0, pending: 0, error: 0 };
    for (const r of scopedResources) {
      const st = resState(r);
      if (st === "ok") c.ok++;
      else if (st === "pending") c.pending++;
      else if (st === "error") c.error++;
    }
    return c;
  }, [scopedResources]);

  const visibleSet = useMemo(() => {
    return new Set(scopedResources.filter((r) => statusF === "all" || resState(r) === statusF).map((r) => r.name));
  }, [scopedResources, statusF]);

  const groups = useMemo(() => {
    const raw = groupBy === "label" ? labelGroups(graph) : graph.stages.filter((stage) => stage.some(inSidebar));
    return raw
      .map((stage, i) => {
        const rows = stage.filter((r) => visibleSet.has(r.name));
        if (!rows.length) return null;
        const first = rows[0];
        const key = groupBy === "label" && isTask(first) ? "tasks" : groupBy === "label" ? `label:${resourceLabels(first)[0] || ""}` : `stage:${i}`;
        const label =
          key === "tasks"
            ? t("启动任务", "Tasks")
            : groupBy === "label"
              ? resourceLabels(first)[0] || t("未分组", "Other")
              : stage === graph.blocked
                ? t("未解析依赖", "Unresolved")
                : t(`阶段 ${i + 1}`, `Stage ${i + 1}`);
        const errors = rows.filter((r) => resState(r) === "error").length;
        const ready = rows.filter((r) => resState(r) === "ok").length;
        return { key, label, rows, errors, ready };
      })
      .filter((x): x is NonNullable<typeof x> => x !== null);
  }, [graph, groupBy, t, visibleSet]);

  const flatVisible = useMemo(() => {
    const out: ResourceItem[] = [];
    for (const g of groups) {
      if (!folded.has(g.key) || resFilter || labelF || statusF !== "all") out.push(...g.rows);
    }
    return out;
  }, [folded, groups, labelF, resFilter, statusF]);

  const currentRes = useMemo(() => resources.find((r) => r.name === sel) || null, [resources, sel]);

  const logRegex = useMemo(() => {
    const q = logFilter.trim();
    if (!q) return { re: null as RegExp | null, bad: false };
    try {
      return { re: new RegExp(useRegex ? q : q.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"), "i"), bad: false };
    } catch {
      return { re: null as RegExp | null, bad: true };
    }
  }, [logFilter, useRegex]);

  const filteredLogs = useMemo(() => {
    const q = logFilter.trim().toLowerCase();
    return logs.filter((l) => {
      if (sel && l.resource !== sel) return false;
      if (levelF === "error" && !isErrLog(l)) return false;
      if (levelF !== "all" && levelF !== "error" && l.level !== levelF) return false;
      if (!q) return true;
      const text = stripAnsi(l.line);
      if (useRegex) return logRegex.re ? logRegex.re.test(text) || logRegex.re.test(l.resource) : false;
      return text.toLowerCase().includes(q) || l.resource.toLowerCase().includes(q);
    });
  }, [levelF, logFilter, logRegex.re, logs, sel, useRegex]);

  const shownLogs = useMemo(() => filteredLogs.slice(-300), [filteredLogs]);
  const errLogCount = useMemo(() => logs.filter((l) => (!sel || l.resource === sel) && isErrLog(l)).length, [logs, sel]);

  useEffect(() => {
    if (follow && tab === "logs" && logsRef.current) {
      logsRef.current.scrollTop = logsRef.current.scrollHeight;
    }
  }, [follow, shownLogs.length, tab]);

  const cmdkItems = useMemo(() => {
    const items: Array<{
      grp: string;
      kind: "resource" | "action" | "system";
      lbl: string;
      hint: string;
      state?: string;
      sysIcon?: "theme" | "lang";
      run: () => void;
    }> = [];
    for (const r of resources) {
      items.push({
        grp: t("资源", "Resources"),
        kind: "resource",
        lbl: r.name,
        hint: statusLabel(r),
        state: resState(r),
        run: () => setSel(r.name),
      });
    }
    for (const r of resources) {
      items.push({
        grp: t("操作", "Actions"),
        kind: "action",
        lbl: `${t("触发", "Trigger")} ${r.name}`,
        hint: "POST /trigger",
        run: () => {
          setSel(r.name);
          runAction("trigger", r.name);
        },
      });
    }
    items.push({ grp: t("快捷", "System"), kind: "system", sysIcon: "theme", lbl: t("切换明暗主题", "Toggle theme"), hint: dark ? "Light" : "Dark", run: toggleTheme });
    items.push({ grp: t("快捷", "System"), kind: "system", sysIcon: "lang", lbl: t("切换中英文", "Switch language"), hint: "EN / 中文", run: toggleLocale });
    const q = cmdkQ.trim().toLowerCase();
    return (q ? items.filter((i) => `${i.lbl} ${i.hint} ${i.grp}`.toLowerCase().includes(q)) : items).slice(0, 30);
  }, [cmdkQ, dark, resources, runAction, statusLabel, t, toggleLocale, toggleTheme]);

  const cmdkGroups = useMemo(() => {
    const groups: Array<{ grp: string; items: Array<{ item: (typeof cmdkItems)[number]; idx: number }> }> = [];
    const byName = new Map<string, (typeof groups)[number]>();
    cmdkItems.forEach((item, idx) => {
      let g = byName.get(item.grp);
      if (!g) {
        g = { grp: item.grp, items: [] };
        byName.set(item.grp, g);
        groups.push(g);
      }
      g.items.push({ item, idx });
    });
    return groups;
  }, [cmdkItems]);

  useEffect(() => {
    if (modal !== "cmdk") return;
    cmdkListRef.current?.querySelector<HTMLElement>('[data-active="true"]')?.scrollIntoView({ block: "nearest" });
  }, [cmdkIdx, modal]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const tg = (e.target as HTMLElement | null)?.tagName || "";
      const inInput = tg === "INPUT" || tg === "TEXTAREA" || tg === "SELECT";
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setCmdkQ("");
        setCmdkIdx(0);
        setModal((m) => (m === "cmdk" ? "" : "cmdk"));
        return;
      }
      if (e.key === "Escape") {
        if (modal) {
          setModal("");
          if (document.activeElement instanceof HTMLElement) document.activeElement.blur();
        } else if (inInput) (e.target as HTMLElement).blur();
        return;
      }
      if (inInput || modal) return;
      if (e.key === "?") {
        e.preventDefault();
        setModal("keys");
      } else if (e.key === "/") {
        e.preventDefault();
        filterRef.current?.focus();
      } else if (e.key === "r" && sel) {
        runAction("trigger", sel);
      } else if (e.key === "j" || e.key === "k") {
        if (!flatVisible.length) return;
        const idx = flatVisible.findIndex((r) => r.name === sel);
        const next = e.key === "j" ? (idx + 1) % flatVisible.length : (idx <= 0 ? flatVisible.length : idx) - 1;
        setSel(flatVisible[next].name);
      }
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, [flatVisible, modal, runAction, sel]);

  const copyText = (txt: string, msg?: string) => {
    if (navigator.clipboard) navigator.clipboard.writeText(txt).then(() => toast(msg || t("已复制", "Copied")));
  };

  const downloadText = (filename: string, content: string) => {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([content], { type: "text/plain;charset=utf-8" }));
    a.download = filename;
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  };

  const topLinks = currentRes ? declaredLinks([currentRes]) : declaredLinks(resources);

  return (
    <SurfaceProvider role="base">
      <TooltipProvider>
        <div id="dev-shell" className="kact-shell">
          <header className="app-header">
            <div className="app-header-start">
              <div className="app-brand">
                <KenseMark size={20} />
                <span>KAct</span>
              </div>
              <Badge variant="solid" size="sm" color="gray">
                {session.workspace || "kact"}
              </Badge>
              <div className="ready-pill" title={t("资源就绪进度", "Ready resources")}>
                <span className={"conn-dot" + (!online || session.shuttingDown ? " offline" : "")} />
                <span className="meter-track">
                  <span className="meter-fill" style={{ width: `${summary.total ? Math.round((summary.ok * 100) / summary.total) : 0}%` }} />
                </span>
                <span>
                  {summary.ok}/{summary.total}
                </span>
              </div>
            </div>
            <div className="app-header-actions">
              <Button
                variant="tertiary"
                size="sm"
                leadingIcon={KenseIcons.search}
                onClick={() => {
                  setCmdkQ("");
                  setCmdkIdx(0);
                  setModal("cmdk");
                }}
              >
                <span className="inline-flex items-center gap-1.5">
                  <span>{t("快速跳转", "Quick jump")}</span>
                  <span className="kbd">⌘K</span>
                </span>
              </Button>
              <Tooltip content={t("快捷键 (?)", "Shortcuts (?)")}>
                <Button variant="ghost" size="sm" iconOnly aria-label="Shortcuts" onClick={() => setModal("keys")}>
                  <KenseIcons.info />
                </Button>
              </Tooltip>
              <Button
                variant="ghost"
                size="sm"
                leadingIcon={KenseIcons.layers}
                onClick={() => {
                  location.href = `${apiBase}/build`;
                }}
              >
                {t("构建控制台", "Build Console")}
              </Button>
              <Button variant="ghost" size="sm" leadingIcon={KenseIcons.globe} onClick={toggleLocale}>
                {en ? "中文" : "EN"}
              </Button>
              <Button variant="ghost" size="sm" leadingIcon={dark ? KenseIcons.sun : KenseIcons.moon} onClick={toggleTheme}>
                {dark ? t("浅色", "Light") : t("深色", "Dark")}
              </Button>
              <Button
                variant="ghost"
                size="sm"
                leadingIcon={KenseIcons.settings}
                onClick={() => {
                  setModalErr("");
                  setModal("args");
                }}
              >
                Args
              </Button>
              <Button
                variant="destructive"
                size="sm"
                leadingIcon={KenseIcons.stop}
                onClick={() => {
                  setModalErr("");
                  setModal("stop");
                }}
              >
                {t("停止", "Stop")}
              </Button>
            </div>
          </header>

          {!online && (
            <div className="px-3 pb-2">
              <Alert status="danger">
                <AlertIcon>
                  <KenseIcons.alert />
                </AlertIcon>
                <AlertTitle>{t("控制面连接已断开，正在重连…", "Control API disconnected — retrying...")}</AlertTitle>
                <AlertAction>
                  <Button variant="tertiary" size="xs" onClick={() => void refresh()}>
                    {t("立即重试", "Retry")}
                  </Button>
                </AlertAction>
              </Alert>
            </div>
          )}
          {session.kclError && (
            <div className="px-3 pb-2">
              <Alert status="danger">
                <AlertIcon>
                  <KenseIcons.alertCircle />
                </AlertIcon>
                <AlertTitle>KCL Error: {session.kclError}</AlertTitle>
              </Alert>
            </div>
          )}

          <div className="kact-body">
            <aside className="kact-sidebar">
              <div className="sb-tools">
                <div className="flex items-center gap-1.5 min-w-0">
                  <Input
                    ref={filterRef}
                    id="filter"
                    size="sm"
                    variant="outline"
                    className="flex-1 min-w-0 bg-surface-floating"
                    placeholder={t("筛选资源 (/)", "Filter resources (/)")}
                    value={resFilter}
                    onChange={(e) => setResFilter(e.target.value)}
                  />
                  <Tooltip content={t("触发全部资源", "Trigger all resources")}>
                    <Button
                      variant="tertiary"
                      size="sm"
                      iconOnly
                      aria-label={t("触发全部资源", "Trigger all")}
                      onClick={() => void ctrl("trigger-all", "", { force: false }, t("已触发全部资源", "Triggered all resources"))}
                    >
                      <KenseIcons.play />
                    </Button>
                  </Tooltip>
                </div>

                <Tabs variant="segment" color="default" value={statusF} onValueChange={(v) => setStatusF(v as StatusFilter)}>
                  <TabsList className="w-full grid grid-cols-4">
                    <TabItem value="all" label={`${t("全部", "All")} ${scopedCounts.all}`} className="min-w-0 px-1 text-label justify-center whitespace-nowrap" />
                    <TabItem value="ok" label={`${t("就绪", "OK")} ${scopedCounts.ok}`} className="min-w-0 px-1 text-label justify-center whitespace-nowrap" />
                    <TabItem value="pending" label={`${t("运行", "Run")} ${scopedCounts.pending}`} className="min-w-0 px-1 text-label justify-center whitespace-nowrap" />
                    <TabItem value="error" label={`${t("异常", "Err")} ${scopedCounts.error}`} className="min-w-0 px-1 text-label justify-center whitespace-nowrap" />
                  </TabsList>
                </Tabs>

                {(allLabels.length > 0 || sidebarAll.some(isTask)) && (
                  <div className={"grid gap-1.5 min-w-0 " + (allLabels.length > 0 ? "grid-cols-2" : "grid-cols-1")}>
                    <Select size="sm" value={groupBy} onValueChange={(v) => setGroupBy(v as "stage" | "label")}>
                      <SelectTrigger
                        aria-label="Group mode"
                        wrapperClassName="min-w-0 w-full"
                        className="w-full min-w-0 bg-surface-floating"
                      />
                      <SelectContent align="start" className="min-w-[132px]">
                        <SelectItem value="stage">{t("按阶段分组", "By Stage")}</SelectItem>
                        <SelectItem value="label">{t("按标签分组", "By Label")}</SelectItem>
                      </SelectContent>
                    </Select>
                    {allLabels.length > 0 && (
                      <Select
                        size="sm"
                        value={labelF || ALL_LABELS_SENTINEL}
                        onValueChange={(v) => setLabelF(v === ALL_LABELS_SENTINEL ? "" : v)}
                      >
                        <SelectTrigger
                          aria-label="Label filter"
                          wrapperClassName="min-w-0 w-full"
                          className="w-full min-w-0 bg-surface-floating"
                        />
                        <SelectContent align="end" className="min-w-[152px] max-h-72 overflow-y-auto">
                          <SelectItem value={ALL_LABELS_SENTINEL}>{t("全部标签", "All Labels")}</SelectItem>
                          {allLabels.map(([lb, cnt]) => (
                            <SelectItem key={lb} value={lb}>
                              {lb} ({cnt})
                            </SelectItem>
                          ))}
                        </SelectContent>
                      </Select>
                    )}
                  </div>
                )}
              </div>

              <div className="sb-list" id="resources" aria-label={t("资源列表", "Resources")}>
                <div
                  className={"rcard" + (sel === "" ? " active" : "")}
                  role="button"
                  tabIndex={0}
                  data-res=""
                  onClick={() => setSel("")}
                  onKeyDown={(e) => e.key === "Enter" && setSel("")}
                >
                  <div className="r-main">
                    <span className="sdot ok" />
                    <span className="r-name">{t("全部资源日志", "All Resources")}</span>
                  </div>
                  <span className="r-dur">{resources.length}</span>
                </div>

                {!loaded ? (
                  <div className="py-8 text-center text-label text-fg-subtle">{t("加载中…", "Loading…")}</div>
                ) : !groups.length ? (
                  <div className="py-8 text-center text-label text-fg-subtle">{t("没有匹配的资源", "No resources")}</div>
                ) : (
                  groups.map((g) => {
                    const open = !folded.has(g.key) || !!resFilter || !!labelF || statusF !== "all";
                    return (
                      <section key={g.key} className="stage-sec">
                        <button
                          type="button"
                          className={"stage-btn" + (g.errors ? " err" : "")}
                          aria-expanded={open}
                          onClick={() => {
                            setFolded((prev) => {
                              const next = new Set(prev);
                              if (next.has(g.key)) next.delete(g.key);
                              else next.add(g.key);
                              return next;
                            });
                          }}
                        >
                          {open ? <KenseIcons.arrowDown size={12} /> : <KenseIcons.arrowRight size={12} />}
                          <span>{g.label}</span>
                          <span className="stage-cnt">
                            {g.errors ? `${g.errors} err · ` : ""}
                            {g.ready}/{g.rows.length}
                          </span>
                        </button>
                        {open &&
                          g.rows.map((r) => {
                            const st = resState(r);
                            const active = sel === r.name;
                            return (
                              <div
                                key={r.name}
                                data-res={r.name}
                                className={"rcard" + (active ? " active" : "") + (r.disabled ? " disabled" : "")}
                              >
                                <button type="button" className="r-main" aria-pressed={active} onClick={() => setSel(r.name)}>
                                  <span className={"sdot " + st} />
                                  <span className="r-name">{r.name}</span>
                                </button>
                                <div className="r-right">
                                  <div className="r-qacts">
                                    <Button
                                      variant="ghost"
                                      size="xs"
                                      iconOnly
                                      title={t("触发", "Trigger")}
                                      onClick={(e) => {
                                        e.stopPropagation();
                                        runAction("trigger", r.name);
                                      }}
                                    >
                                      <KenseIcons.play />
                                    </Button>
                                    <Button
                                      variant="ghost"
                                      size="xs"
                                      iconOnly
                                      title={t("强制重建", "Rebuild")}
                                      onClick={(e) => {
                                        e.stopPropagation();
                                        runAction("rebuild", r.name);
                                      }}
                                    >
                                      <KenseIcons.refresh />
                                    </Button>
                                  </div>
                                  <span className="r-dur">{st === "ok" ? fmtDur(r.lastDurationMs) : statusLabel(r)}</span>
                                </div>
                              </div>
                            );
                          })}
                      </section>
                    );
                  })
                )}
              </div>
            </aside>

            <main className="kact-content app-content">
              <SurfaceProvider role="floating">
                <div className="panel-head">
                  <div className="flex flex-wrap items-center gap-2 min-w-0">
                    <h1 className="page-header-title">
                      {currentRes ? currentRes.name : t("全部资源", "All Resources")}
                    </h1>
                    {currentRes ? (
                      <>
                        <Badge variant="dot" size="sm" status={statusToBadge(resState(currentRes))}>
                          {statusLabel(currentRes)}
                        </Badge>
                        <Badge variant="solid" size="sm" color="gray">
                          {currentRes.kind === "local" ? t("本地进程", "Local") : "K8s"}
                        </Badge>
                      </>
                    ) : (
                      <Badge variant="solid" size="sm" color="gray">
                        {resources.length}
                      </Badge>
                    )}
                    {topLinks.map((lk) => (
                      <a key={lk.url} className="ep-chip" href={lk.url} target="_blank" rel="noopener noreferrer">
                        <span>{lk.lbl}</span>
                        <KenseIcons.external size={12} />
                      </a>
                    ))}
                  </div>
                  <div className="flex items-center gap-2">
                    {currentRes && (
                      <>
                        <Button variant="primary" size="sm" leadingIcon={KenseIcons.play} onClick={() => runAction("trigger", currentRes.name)}>
                          {t("触发", "Trigger")}
                        </Button>
                        <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.refresh} onClick={() => runAction("rebuild", currentRes.name)}>
                          {t("强制重建", "Rebuild")}
                        </Button>
                        <Button
                          variant="tertiary"
                          size="sm"
                          onClick={() => runAction(currentRes.disabled ? "enable" : "disable", currentRes.name)}
                        >
                          {currentRes.disabled ? t("启用", "Enable") : t("停用", "Disable")}
                        </Button>
                      </>
                    )}
                  </div>
                </div>

                <div className="panel-bar">
                  <Tabs variant="underline" color="brand" value={tab} onValueChange={(v) => setTab(v as DetailTab)}>
                    <TabsList>
                      <TabItem value="logs" icon={KenseIcons.terminal} label={t("日志", "Logs")} />
                      <TabItem value="overview" icon={KenseIcons.dashboard} label={t("概览", "Overview")} />
                      <TabItem value="config" icon={KenseIcons.file} label={t("配置", "Config")} />
                      <TabItem value="dag" icon={KenseIcons.flow} label={t("依赖图 DAG", "DAG")} />
                    </TabsList>
                  </Tabs>
                  <div className="flex items-center gap-2">
                    {currentRes && (
                      <Button variant="ghost" size="sm" onClick={() => setSel("")}>
                        {t("查看全部", "Show all")}
                      </Button>
                    )}
                    <span className="text-label text-fg-subtle font-mono">
                      {t(`共 ${filteredLogs.length}/${logs.length} 行日志`, `${filteredLogs.length}/${logs.length} log lines`)}
                    </span>
                  </div>
                </div>

                {tab === "logs" && (
                  <div className="panel-body logs-mode">
                    <div className="logs-toolbar">
                      <div className="flex flex-wrap items-center gap-2">
                        <Input
                          size="sm"
                          variant="outline"
                          aria-invalid={logRegex.bad}
                          className="w-56 bg-surface-floating"
                          placeholder={t("搜索日志…", "Search logs…")}
                          value={logFilter}
                          onChange={(e) => setLogFilter(e.target.value)}
                        />
                        <Button
                          variant="tertiary"
                          size="sm"
                          active={useRegex}
                          aria-pressed={useRegex}
                          className="font-mono"
                          title="Regex"
                          onClick={() => setUseRegex((v) => !v)}
                        >
                          .*
                        </Button>
                        <Tabs variant="segment" color="default" value={levelF} onValueChange={(v) => setLevelF(v as LevelFilter)}>
                          <TabsList>
                            <TabItem value="all" label={t("全部", "All")} />
                            <TabItem value="error" label={t("错误", "Err")} badge={errLogCount || undefined} />
                            <TabItem value="ok" label="OK" />
                            <TabItem value="live" label="Live" />
                          </TabsList>
                        </Tabs>
                      </div>
                      <div className="flex flex-wrap items-center gap-1.5">
                        <div className="flex items-center gap-1 mr-1">
                          <Switch checked={showTs} onCheckedChange={setShowTs} label={t("时间", "Time")} className="px-1.5 py-1 gap-1.5" />
                          <Switch checked={follow} onCheckedChange={setFollow} label={t("跟随", "Follow")} className="px-1.5 py-1 gap-1.5" />
                          <Switch checked={wrap} onCheckedChange={setWrap} label={t("换行", "Wrap")} className="px-1.5 py-1 gap-1.5" />
                        </div>
                        <Button
                          variant="tertiary"
                          size="sm"
                          leadingIcon={KenseIcons.copy}
                          onClick={() =>
                            copyText(
                              filteredLogs.map((l) => `${fmtTs(l.tsMs)} [${l.resource}] ${stripAnsi(l.line)}`).join("\n"),
                              t(`已复制 ${filteredLogs.length} 行`, `Copied ${filteredLogs.length} lines`),
                            )
                          }
                        >
                          {t("复制", "Copy")}
                        </Button>
                        <Button
                          variant="tertiary"
                          size="sm"
                          leadingIcon={KenseIcons.download}
                          onClick={() =>
                            downloadText(
                              `${sel || "kact-all"}.log`,
                              filteredLogs.map((l) => `${fmtTs(l.tsMs)} [${l.resource}] ${stripAnsi(l.line)}`).join("\n"),
                            )
                          }
                        >
                          {t("导出", "Download")}
                        </Button>
                        <Button variant="ghost" size="sm" leadingIcon={KenseIcons.delete} onClick={() => setLogs([])}>
                          {t("清空", "Clear")}
                        </Button>
                      </div>
                    </div>
                    <div
                      ref={logsRef}
                      id="logs"
                      className={"logs-scroll" + (!wrap ? " nowrap" : "") + (!showTs ? " no-ts" : "")}
                      onScroll={(e) => {
                        const el = e.currentTarget;
                        const near = el.scrollHeight - el.scrollTop - el.clientHeight < 36;
                        if (!near && follow) setFollow(false);
                      }}
                    >
                      {!shownLogs.length ? (
                        <Empty reason="no-data" scope="section">
                          <EmptyMedia variant="icon">
                            <KenseIcons.terminal />
                          </EmptyMedia>
                          <EmptyHeader>
                            <EmptyTitle>{t("暂无日志输出", "No log output yet")}</EmptyTitle>
                          </EmptyHeader>
                        </Empty>
                      ) : (
                        shownLogs.map((l) => {
                          const clean = stripAnsi(l.line);
                          const err = isErrLog(l);
                          const rc = resourceColorIndex(l.resource, resColorMap);
                          return (
                            <div
                              key={l.seq}
                              className={"ll lv-" + (l.level || "info")}
                              data-err={err ? "1" : undefined}
                              data-rcolor={rc}
                            >
                              <span className="ll-ts">{fmtTs(l.tsMs)}</span>
                              <button type="button" className="ll-res" onClick={() => setSel(l.resource)}>
                                {l.resource}
                              </button>
                              <span className="ll-msg">{clean}</span>
                              <button type="button" className="ll-cp" title={t("复制", "Copy")} onClick={() => copyText(clean)}>
                                <KenseIcons.copy size={13} />
                              </button>
                            </div>
                          );
                        })
                      )}
                    </div>
                  </div>
                )}

                {tab === "overview" && (
                  <div className="panel-body">
                    {!currentRes ? (
                      <>
                        <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
                          <MetricCard
                            label={t("托管资源", "Managed Resources")}
                            value={summary.total}
                            meta={t("点击查看全部", "Click to show all")}
                            leading={<KenseIcons.layers size={16} />}
                            onClick={() => setStatusF("all")}
                          />
                          <MetricCard
                            label={t("已就绪", "Ready")}
                            value={summary.ok}
                            unit={`/ ${summary.total}`}
                            tone={summary.ok === summary.total && summary.total > 0 ? "positive" : "default"}
                            meta={summary.total ? `${Math.round((summary.ok * 100) / summary.total)}%` : "0%"}
                            leading={<KenseIcons.checkCircle size={16} />}
                            onClick={() => setStatusF("ok")}
                          />
                          <MetricCard
                            label={t("运行 / 启动中", "Pending")}
                            value={summary.pending}
                            tone={summary.pending > 0 ? "warning" : "default"}
                            meta={t("本地与集群资源", "Local & cluster")}
                            leading={<KenseIcons.activity size={16} />}
                            onClick={() => setStatusF("pending")}
                          />
                          <MetricCard
                            label={t("异常", "Errors")}
                            value={summary.error}
                            tone={summary.error > 0 ? "critical" : "default"}
                            meta={errLogCount ? t(`${errLogCount} 条错误日志`, `${errLogCount} error logs`) : t("运行正常", "All healthy")}
                            leading={<KenseIcons.alertCircle size={16} />}
                            onClick={() => setStatusF("error")}
                          />
                        </div>
                        <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
                        <Table>
                          <TableHeader>
                            <TableRow>
                              <TableHead>{t("名称", "Name")}</TableHead>
                              <TableHead>{t("状态", "Status")}</TableHead>
                              <TableHead>{t("类型", "Kind")}</TableHead>
                              <TableHead>{t("耗时", "Duration")}</TableHead>
                              <TableHead>{t("访问入口", "Endpoints")}</TableHead>
                            </TableRow>
                          </TableHeader>
                          <TableBody>
                            {resources.map((r, idx) => {
                              const st = resState(r);
                              const eps = resEndpoints(r);
                              return (
                                <TableRow key={r.name} index={idx}>
                                  <TableCell>
                                    <Button variant="ghost" size="sm" onClick={() => setSel(r.name)}>
                                      <span className="inline-flex items-center gap-2">
                                        <span className={"sdot " + st} />
                                        <span className="font-medium">{r.name}</span>
                                      </span>
                                    </Button>
                                  </TableCell>
                                  <TableCell>
                                    <Badge variant="dot" size="sm" status={statusToBadge(st)}>
                                      {statusLabel(r)}
                                    </Badge>
                                  </TableCell>
                                  <TableCell className="font-mono text-label">
                                    {r.kind === "local" ? t("本地进程", "Local") : "K8s"}
                                  </TableCell>
                                  <TableCell className="font-mono text-label text-fg-subtle">{fmtDur(r.lastDurationMs)}</TableCell>
                                  <TableCell>
                                    <div className="flex flex-wrap items-center gap-1.5">
                                      {eps.length
                                        ? eps.slice(0, 2).map((e) => (
                                            <a key={e.url} className="ep-chip" href={e.url} target="_blank" rel="noopener noreferrer">
                                              <span>{e.lbl}</span>
                                              <KenseIcons.external size={12} />
                                            </a>
                                          ))
                                        : "--"}
                                    </div>
                                  </TableCell>
                                </TableRow>
                              );
                            })}
                          </TableBody>
                        </Table>
                      </Card>
                      </>
                    ) : (
                      <>
                        {currentRes.holdReason && (
                          <Alert status="warning">
                            <AlertIcon>
                              <KenseIcons.alert />
                            </AlertIcon>
                            <AlertTitle>{currentRes.holdReason}</AlertTitle>
                          </Alert>
                        )}
                        {currentRes.lastError && (
                          <Alert status="danger">
                            <AlertIcon>
                              <KenseIcons.alertCircle />
                            </AlertIcon>
                            <AlertTitle>{currentRes.lastError}</AlertTitle>
                          </Alert>
                        )}
                        <Card className="border border-border rounded-xl bg-surface-floating">
                          <CardHeader className="border-b border-border-subtle px-5 py-3.5">
                            <CardTitle className="text-body font-semibold">
                              {currentRes.name} · {t("概览", "Overview")}
                            </CardTitle>
                            <CardAction>
                              <Badge variant="solid" size="sm" color="gray" className="font-mono">
                                gen {currentRes.completedGen || 0}/{currentRes.pendingGen || 0}
                              </Badge>
                            </CardAction>
                          </CardHeader>
                          <CardContent className="p-5 flex flex-col gap-4">
                            <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
                              <div className="rounded-lg border border-border-subtle bg-surface-base p-3.5">
                                <div className="text-label text-fg-subtle mb-1.5">{t("访问入口", "Endpoints")}</div>
                                <div className="flex flex-wrap gap-1.5">
                                  {resEndpoints(currentRes).length ? (
                                    resEndpoints(currentRes).map((e) => (
                                      <a key={e.url} className="ep-chip" href={e.url} target="_blank" rel="noopener noreferrer">
                                        <span>{e.lbl}</span>
                                        <KenseIcons.external size={12} />
                                      </a>
                                    ))
                                  ) : (
                                    <span className="text-label text-fg-subtle">{t("无声明入口", "None")}</span>
                                  )}
                                </div>
                              </div>
                              <div className="rounded-lg border border-border-subtle bg-surface-base p-3.5">
                                <div className="text-label text-fg-subtle mb-1.5">{t("状态与耗时", "Status & Duration")}</div>
                                <div className="flex items-center gap-2 text-body font-medium">
                                  <Badge variant="dot" size="sm" status={statusToBadge(resState(currentRes))}>
                                    {statusLabel(currentRes)}
                                  </Badge>
                                  <span className="font-mono text-label text-fg-muted">{fmtDur(currentRes.lastDurationMs)}</span>
                                </div>
                              </div>
                              <div className="rounded-lg border border-border-subtle bg-surface-base p-3.5">
                                <div className="text-label text-fg-subtle mb-1.5">{t("构建 / 热更新", "Builds / Live Updates")}</div>
                                <div className="font-mono text-body">
                                  {currentRes.buildCount || 0} builds · {currentRes.liveUpdateCount || 0} live
                                </div>
                              </div>
                              <div className="rounded-lg border border-border-subtle bg-surface-base p-3.5">
                                <div className="text-label text-fg-subtle mb-1.5">{t("上下游依赖", "Dependencies")}</div>
                                <div className="flex flex-wrap gap-1.5">
                                  {(graph.needs.get(currentRes.name) || []).map((dep) => (
                                    <Button key={dep} variant="tertiary" size="xs" leadingIcon={KenseIcons.arrowLeft} onClick={() => setSel(dep)}>
                                      {dep}
                                    </Button>
                                  ))}
                                  {(graph.children.get(currentRes.name) || []).map((ch) => (
                                    <Button key={ch} variant="tertiary" size="xs" trailingIcon={KenseIcons.arrowRight} onClick={() => setSel(ch)}>
                                      {ch}
                                    </Button>
                                  ))}
                                  {!(graph.needs.get(currentRes.name) || []).length && !(graph.children.get(currentRes.name) || []).length && (
                                    <span className="text-label text-fg-subtle">{t("无依赖", "None")}</span>
                                  )}
                                </div>
                              </div>
                            </div>
                            {currentRes.spec?.watchPaths && currentRes.spec.watchPaths.length > 0 && (
                              <div>
                                <div className="text-label text-fg-subtle mb-1.5">{t("监听路径", "Watch Paths")}</div>
                                <div className="flex flex-wrap gap-1.5">
                                  {currentRes.spec.watchPaths.map((w) => (
                                    <Badge key={w} variant="solid" size="sm" color="gray" className="font-mono">
                                      {w}
                                    </Badge>
                                  ))}
                                </div>
                              </div>
                            )}
                          </CardContent>
                        </Card>
                      </>
                    )}
                  </div>
                )}

                {tab === "config" && (
                  <div className="panel-body">
                    {!currentRes ? (
                      <Card className="border border-border rounded-xl bg-surface-floating">
                        <Empty reason="informational" scope="section">
                          <EmptyMedia variant="icon">
                            <KenseIcons.file />
                          </EmptyMedia>
                          <EmptyHeader>
                            <EmptyTitle>{t("请在左侧选择一个资源以查看其声明配置", "Select a resource to inspect its configuration")}</EmptyTitle>
                          </EmptyHeader>
                        </Empty>
                      </Card>
                    ) : (
                      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
                        <CardHeader className="border-b border-border-subtle px-5 py-3">
                          <CardTitle className="text-body font-semibold">{currentRes.name} · Spec</CardTitle>
                          <CardAction className="flex items-center gap-2">
                            <Button
                              variant="tertiary"
                              size="sm"
                              leadingIcon={KenseIcons.copy}
                              onClick={() => copyText(JSON.stringify(currentRes.spec || {}, null, 2))}
                            >
                              {t("复制", "Copy")}
                            </Button>
                            <Button
                              variant="tertiary"
                              size="sm"
                              leadingIcon={KenseIcons.download}
                              onClick={() => downloadText(`${currentRes.name}.spec.json`, JSON.stringify(currentRes.spec || {}, null, 2))}
                            >
                              {t("下载", "Download")}
                            </Button>
                          </CardAction>
                        </CardHeader>
                        <pre className="code-pre" dangerouslySetInnerHTML={{ __html: hlJson(JSON.stringify(currentRes.spec || {}, null, 2)) }} />
                      </Card>
                    )}
                  </div>
                )}

                {tab === "dag" && (
                  <div className="panel-body">
                    <DagView graph={graph} selected={sel} onSelect={(nm) => setSel(nm)} statusLabel={statusLabel} t={t} />
                  </div>
                )}
              </SurfaceProvider>
            </main>
          </div>

          <Dialog open={modal === "cmdk"} onOpenChange={(o) => !o && setModal("")}>
            <DialogContent
              aria-label={t("快速跳转", "Quick Jump")}
              size="lg"
              showCloseButton={false}
              className="cmdk-dialog p-0 overflow-hidden"
            >
              <DialogTitle className="sr-only">{t("快速跳转", "Quick Jump")}</DialogTitle>
              <div className="cmdk-bar">
                <KenseIcons.search className="cmdk-search-ico" />
                <input
                  autoFocus
                  role="combobox"
                  aria-expanded={true}
                  aria-controls="kact-cmdk-list"
                  className="cmdk-input"
                  placeholder={t("搜索资源、触发操作或快捷命令…", "Search resources, actions, or commands…")}
                  value={cmdkQ}
                  onChange={(e) => {
                    setCmdkQ(e.target.value);
                    setCmdkIdx(0);
                  }}
                  onKeyDown={(e) => {
                    if (e.key === "ArrowDown" && cmdkItems.length) {
                      e.preventDefault();
                      setCmdkIdx((i) => (i + 1) % cmdkItems.length);
                    } else if (e.key === "ArrowUp" && cmdkItems.length) {
                      e.preventDefault();
                      setCmdkIdx((i) => (i - 1 + cmdkItems.length) % cmdkItems.length);
                    } else if (e.key === "Enter" && cmdkItems[cmdkIdx]) {
                      e.preventDefault();
                      const item = cmdkItems[cmdkIdx];
                      setModal("");
                      item.run();
                    }
                  }}
                />
                {cmdkQ && (
                  <button
                    type="button"
                    className="cmdk-clear"
                    aria-label={t("清空搜索", "Clear search")}
                    onClick={() => {
                      setCmdkQ("");
                      setCmdkIdx(0);
                    }}
                  >
                    <KenseIcons.close className="w-3.5 h-3.5" />
                  </button>
                )}
                <button type="button" className="kbd cmdk-esc" onClick={() => setModal("")}>
                  ESC
                </button>
              </div>
              <div id="kact-cmdk-list" ref={cmdkListRef} role="listbox" className="cmdk-list">
                {cmdkGroups.length ? (
                  cmdkGroups.map((g) => (
                    <div key={g.grp} className="cmdk-group">
                      <div className="cmdk-group-label">{g.grp}</div>
                      {g.items.map(({ item: it, idx }) => {
                        const active = idx === cmdkIdx;
                        const SysIcon = it.sysIcon === "theme" ? (dark ? KenseIcons.sun : KenseIcons.moon) : KenseIcons.globe;
                        return (
                          <button
                            key={`${it.grp}-${it.lbl}-${idx}`}
                            type="button"
                            role="option"
                            aria-selected={active}
                            data-active={active ? "true" : undefined}
                            className={`cmdk-item${active ? " active" : ""}`}
                            onMouseEnter={() => setCmdkIdx(idx)}
                            onClick={() => {
                              setModal("");
                              it.run();
                            }}
                          >
                            <span className="cmdk-item-l">
                              {it.kind === "resource" ? (
                                <span className={`sdot ${it.state || ""}`} />
                              ) : it.kind === "action" ? (
                                <KenseIcons.refresh className="cmdk-item-ico" />
                              ) : (
                                <SysIcon className="cmdk-item-ico" />
                              )}
                              <span className={`cmdk-item-name${it.kind === "resource" ? " font-mono" : ""}`}>{it.lbl}</span>
                            </span>
                            <span className="cmdk-item-r">
                              {it.kind === "resource" ? (
                                <Badge variant="dot" size="sm" status={statusToBadge(it.state || "")}>
                                  {it.hint}
                                </Badge>
                              ) : (
                                <span className="cmdk-item-hint">{it.hint}</span>
                              )}
                              {active && <kbd className="kbd cmdk-enter">↵</kbd>}
                            </span>
                          </button>
                        );
                      })}
                    </div>
                  ))
                ) : (
                  <div className="cmdk-empty">
                    <KenseIcons.search className="w-5 h-5 text-fg-subtle" />
                    <span>{t("无匹配项", "No matching commands")}</span>
                  </div>
                )}
              </div>
              <div className="cmdk-foot">
                <div className="cmdk-foot-keys">
                  <span>
                    <kbd className="kbd">↑</kbd>
                    <kbd className="kbd">↓</kbd> {t("选择", "Navigate")}
                  </span>
                  <span>
                    <kbd className="kbd">↵</kbd> {t("执行", "Select")}
                  </span>
                  <span>
                    <kbd className="kbd">Esc</kbd> {t("关闭", "Close")}
                  </span>
                </div>
                <span className="cmdk-foot-cnt">{t(`共 ${cmdkItems.length} 项`, `${cmdkItems.length} results`)}</span>
              </div>
            </DialogContent>
          </Dialog>

          <Dialog open={modal === "args"} onOpenChange={(o) => !o && setModal("")}>
            <DialogContent aria-label="Workspace Args" className="max-w-lg">
              <DialogHeader>
                <DialogTitle>{t("运行时参数 (Args)", "Runtime Arguments")}</DialogTitle>
              </DialogHeader>
              <div className="flex flex-col gap-3">
                {session.argDefs?.length ? (
                  session.argDefs.map((a) => (
                    <label key={a.name} className="flex flex-col gap-1.5 text-label">
                      <span className="font-mono">
                        <b>{a.name}</b> {a.usage && <span className="text-fg-subtle">· {a.usage}</span>}
                      </span>
                      <Input
                        size="md"
                        value={argsMap[a.name] ?? a.default ?? ""}
                        onChange={(e) => setArgsMap((m) => ({ ...m, [a.name]: e.target.value }))}
                      />
                    </label>
                  ))
                ) : (
                  <Input size="md" placeholder="key=value,key2=value2" value={rawArgs} onChange={(e) => setRawArgs(e.target.value)} />
                )}
                {modalErr && (
                  <Alert status="danger">
                    <AlertTitle>{modalErr}</AlertTitle>
                  </Alert>
                )}
              </div>
              <DialogFooter>
                <Button variant="tertiary" onClick={() => setModal("")}>
                  {t("取消", "Cancel")}
                </Button>
                <Button
                  variant="primary"
                  onClick={async () => {
                    const v = session.argDefs?.length
                      ? session.argDefs.map((a) => `${a.name}=${(argsMap[a.name] ?? a.default ?? "").trim()}`).join(",")
                      : rawArgs.trim();
                    const r = await ctrl("args", "", { args: v }, t("参数已更新并重载", "Args reloaded"));
                    if (r.ok) setModal("");
                    else setModalErr(r.error);
                  }}
                >
                  {t("应用并重载", "Apply & Reload")}
                </Button>
              </DialogFooter>
            </DialogContent>
          </Dialog>

          <Dialog open={modal === "keys"} onOpenChange={(o) => !o && setModal("")}>
            <DialogContent aria-label="Keyboard Shortcuts" className="max-w-md">
              <DialogHeader>
                <DialogTitle>{t("键盘快捷键", "Keyboard Shortcuts")}</DialogTitle>
              </DialogHeader>
              <div className="flex flex-col gap-2">
                {[
                  ["⌘K / Ctrl+K", t("快速跳转命令面板", "Quick jump palette")],
                  ["/", t("聚焦资源搜索", "Focus resource filter")],
                  ["j / k", t("切换上/下一个资源", "Next / previous resource")],
                  ["r", t("触发当前选中资源", "Trigger selected resource")],
                  ["?", t("打开快捷键说明", "Show shortcuts")],
                  ["Esc", t("关闭弹窗", "Close modal")],
                ].map(([k, desc]) => (
                  <div key={k} className="flex items-center justify-between py-1 text-body">
                    <span>{desc}</span>
                    <span className="kbd">{k}</span>
                  </div>
                ))}
              </div>
              <DialogFooter>
                <Button variant="primary" onClick={() => setModal("")}>
                  {t("关闭", "Close")}
                </Button>
              </DialogFooter>
            </DialogContent>
          </Dialog>

          <Dialog open={modal === "stop"} onOpenChange={(o) => !o && setModal("")}>
            <DialogContent aria-label="Stop KAct" className="max-w-md">
              <DialogHeader>
                <DialogTitle>{t("停止本地开发环境", "Stop KAct Session")}</DialogTitle>
                <DialogDescription>
                  {t("将按依赖逆序优雅停止所有托管服务进程并关闭 KAct 控制面。", "All managed processes will be gracefully stopped and KAct will exit.")}
                </DialogDescription>
              </DialogHeader>
              {modalErr && (
                <Alert status="danger">
                  <AlertTitle>{modalErr}</AlertTitle>
                </Alert>
              )}
              <DialogFooter>
                <Button variant="tertiary" onClick={() => setModal("")}>
                  {t("取消", "Cancel")}
                </Button>
                <Button
                  variant="destructive"
                  onClick={async () => {
                    const r = await ctrl("down", "", {}, t("正在停止服务…", "Stopping session…"));
                    if (r.ok) setModal("");
                    else setModalErr(r.error);
                  }}
                >
                  {t("确认停止", "Stop Session")}
                </Button>
              </DialogFooter>
            </DialogContent>
          </Dialog>

          {toastMsg && (
            <div className="kact-toast inline-flex items-center gap-2" role="status">
              <KenseIcons.checkCircle size={15} />
              <span>{toastMsg}</span>
            </div>
          )}
        </div>
      </TooltipProvider>
    </SurfaceProvider>
  );
}

createRoot(document.getElementById("root")!).render(<App />);
