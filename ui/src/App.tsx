import "./zeron.css";
import { createRoot } from "react-dom/client";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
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
  resEndpoints,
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

function KenseMark() {
  return (
    <svg viewBox="0 0 100 100" fill="currentColor" aria-hidden="true">
      <path d="M33.8 14.6V46.7L47.0 35.8L52.2 41.3L38.0 54.0H57.4L85.8 86.4H57.3L34.0 61.2V72.5L17.6 86.8H14.2V34.0Z" />
      <path d="M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4ZM55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5ZM71.8 12.8H84.1L76.5 18.9L71.8 12.8Z" />
    </svg>
  );
}

function App() {
  const [en, setEn] = useState(() => {
    try {
      const s = localStorage.getItem("kact-lang") || localStorage.getItem("kauth.locale");
      if (s === "en") return true;
      if (s === "zh" || s === "zh-CN") return false;
    } catch {}
    return !(navigator.language || "").toLowerCase().startsWith("zh");
  });
  const [dark, setDark] = useState(() => {
    try {
      return (localStorage.getItem("kense.theme") || localStorage.getItem("kact-theme")) === "dark";
    } catch {
      return false;
    }
  });
  const [collapsed, setCollapsed] = useState(() => {
    try {
      return localStorage.getItem("kact.navCollapsed") === "1";
    } catch {
      return false;
    }
  });

  const t = useCallback((zh: string, english: string) => (en ? english : zh), [en]);

  const [snap, setSnap] = useState<ViewSnapshot>({});
  const [loaded, setLoaded] = useState(false);
  const [online, setOnline] = useState(true);
  const [logs, setLogs] = useState<LogEntry[]>([]);
  const lastSeqRef = useRef(0);
  const inFlightRef = useRef(false);

  // Navigation & filters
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

  // Logs toolbar state
  const [logFilter, setLogFilter] = useState("");
  const [useRegex, setUseRegex] = useState(false);
  const [levelF, setLevelF] = useState<LevelFilter>("all");
  const [follow, setFollow] = useState(true);
  const [wrap, setWrap] = useState(true);
  const [showTs, setShowTs] = useState(true);
  const logsRef = useRef<HTMLDivElement>(null);
  const filterRef = useRef<HTMLInputElement>(null);

  // Modals & Toast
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
    document.documentElement.classList.toggle("dark", dark);
    document.documentElement.setAttribute("data-theme", dark ? "dark" : "light");
    try {
      localStorage.setItem("kense.theme", dark ? "dark" : "light");
      localStorage.setItem("kact-theme", dark ? "dark" : "light");
    } catch {}
  }, [dark]);

  useEffect(() => {
    document.documentElement.lang = en ? "en" : "zh-CN";
    try {
      localStorage.setItem("kact-lang", en ? "en" : "zh");
    } catch {}
  }, [en]);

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

  // Preserve smoke.cjs:222 contract: document.title includes `${ok}/${total}`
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

  // Command palette items
  const cmdkItems = useMemo(() => {
    const items: Array<{ grp: string; lbl: string; hint: string; run: () => void }> = [];
    for (const r of resources) {
      items.push({ grp: t("资源", "Resources"), lbl: r.name, hint: statusLabel(r), run: () => setSel(r.name) });
    }
    for (const r of resources) {
      items.push({
        grp: t("操作", "Actions"),
        lbl: `${t("触发", "Trigger")} ${r.name}`,
        hint: "POST /trigger",
        run: () => {
          setSel(r.name);
          runAction("trigger", r.name);
        },
      });
    }
    items.push({ grp: t("快捷", "System"), lbl: t("切换明暗主题", "Toggle theme"), hint: dark ? "Light" : "Dark", run: () => setDark((d) => !d) });
    items.push({ grp: t("快捷", "System"), lbl: t("切换中英文", "Switch language"), hint: "EN / 中文", run: () => setEn((v) => !v) });
    const q = cmdkQ.trim().toLowerCase();
    return (q ? items.filter((i) => `${i.lbl} ${i.hint} ${i.grp}`.toLowerCase().includes(q)) : items).slice(0, 24);
  }, [cmdkQ, dark, resources, runAction, statusLabel, t]);

  // Keyboard shortcuts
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
        if (modal) setModal("");
        else if (inInput) (e.target as HTMLElement).blur();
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
    <div id="dev-shell" className="app-shell">
      <header className="app-header">
        <div className="app-header-start">
          <div className="app-brand">
            <KenseMark />
            <span>KAct</span>
          </div>
          <span className="z-chip">{session.workspace || "kact"}</span>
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
          <button
            type="button"
            className="z-btn sm"
            onClick={() => {
              setCmdkQ("");
              setCmdkIdx(0);
              setModal("cmdk");
            }}
          >
            <span>{t("快速跳转", "Quick jump")}</span>
            <span className="kbd">⌘K</span>
          </button>
          <button type="button" className="z-btn ghost sm" onClick={() => setModal("keys")} aria-label="Shortcuts">
            ?
          </button>
          <button type="button" className="z-btn ghost sm" onClick={() => setEn((v) => !v)}>
            {en ? "中文" : "EN"}
          </button>
          <button type="button" className="z-btn ghost sm" onClick={() => setDark((d) => !d)}>
            {dark ? t("浅色", "Light") : t("深色", "Dark")}
          </button>
          <button
            type="button"
            className="z-btn ghost sm"
            onClick={() => {
              setModalErr("");
              setModal("args");
            }}
          >
            Args
          </button>
          <button
            type="button"
            className="z-btn danger sm"
            onClick={() => {
              setModalErr("");
              setModal("stop");
            }}
          >
            {t("停止", "Stop")}
          </button>
        </div>
      </header>

      {!online && (
        <div className="banner-err">
          <span>{t("控制面连接已断开，正在重连…", "Control API disconnected — retrying...")}</span>
          <button type="button" className="z-btn sm" onClick={() => void refresh()}>
            {t("立即重试", "Retry")}
          </button>
        </div>
      )}
      {session.kclError && <div className="banner-err">KCL Error: {session.kclError}</div>}

      <div className="app-body">
        <aside className={"app-sidebar" + (collapsed ? " collapsed" : "")} data-state={collapsed ? "collapsed" : "expanded"}>
          <div className="sb-tools">
            <div className="z-row" style={{ gap: 6, flexWrap: "nowrap" }}>
              <input
                ref={filterRef}
                id="filter"
                className="z-input"
                style={{ flex: 1 }}
                placeholder={t("筛选资源 (/)", "Filter resources (/)")}
                value={resFilter}
                onChange={(e) => setResFilter(e.target.value)}
              />
              <button
                type="button"
                className="z-btn sm"
                title={t("触发全部资源", "Trigger all")}
                onClick={() => void ctrl("trigger-all", "", { force: false }, t("已触发全部资源", "Triggered all resources"))}
              >
                ▶
              </button>
            </div>
            <div className="z-tabs" style={{ width: "100%", justifyContent: "space-between" }}>
              {(
                [
                  ["all", t("全部", "All"), scopedCounts.all],
                  ["ok", t("就绪", "Ready"), scopedCounts.ok],
                  ["pending", t("运行", "Run"), scopedCounts.pending],
                  ["error", t("异常", "Err"), scopedCounts.error],
                ] as const
              ).map(([k, lb, cnt]) => (
                <button
                  key={k}
                  type="button"
                  className={"z-tab" + (statusF === k ? " active" : "")}
                  style={{ flex: 1, justifyContent: "center", padding: "0 4px" }}
                  onClick={() => setStatusF(k)}
                >
                  <span>{lb}</span>
                  <span className="muted" style={{ fontSize: 10.5 }}>
                    {cnt}
                  </span>
                </button>
              ))}
            </div>
            {(allLabels.length > 0 || sidebarAll.some(isTask)) && (
              <div className="z-row" style={{ gap: 6, flexWrap: "nowrap" }}>
                <select
                  className="z-select"
                  style={{ flex: 1, height: 26, fontSize: 12 }}
                  value={groupBy}
                  aria-label="Group mode"
                  onChange={(e) => setGroupBy(e.target.value as "stage" | "label")}
                >
                  <option value="stage">{t("按阶段分组", "By Stage")}</option>
                  <option value="label">{t("按标签分组", "By Label")}</option>
                </select>
                {allLabels.length > 0 && (
                  <select
                    className="z-select"
                    style={{ flex: 1, height: 26, fontSize: 12 }}
                    value={labelF}
                    aria-label="Label filter"
                    onChange={(e) => setLabelF(e.target.value)}
                  >
                    <option value="">{t("全部标签", "All Labels")}</option>
                    {allLabels.map(([lb, cnt]) => (
                      <option key={lb} value={lb}>
                        {lb} ({cnt})
                      </option>
                    ))}
                  </select>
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
                {!collapsed && <span className="r-name">{t("全部资源日志", "All Resources")}</span>}
              </div>
              {!collapsed && <span className="r-dur">{resources.length}</span>}
            </div>

            {!loaded ? (
              <div className="z-empty">{t("加载中…", "Loading…")}</div>
            ) : !groups.length ? (
              <div className="z-empty">{t("没有匹配的资源", "No resources")}</div>
            ) : (
              groups.map((g) => {
                const open = !folded.has(g.key) || !!resFilter || !!labelF || statusF !== "all";
                return (
                  <section key={g.key} className="stage-sec">
                    {!collapsed && (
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
                        <span className="stage-chev">▸</span>
                        <span>{g.label}</span>
                        <span className="stage-cnt">
                          {g.errors ? `${g.errors} err · ` : ""}
                          {g.ready}/{g.rows.length}
                        </span>
                      </button>
                    )}
                    {(collapsed || open) &&
                      g.rows.map((r) => {
                        const st = resState(r);
                        const active = sel === r.name;
                        return (
                          <div
                            key={r.name}
                            data-res={r.name}
                            className={"rcard" + (active ? " active" : "") + (r.disabled ? " disabled" : "")}
                            title={collapsed ? `${r.name} · ${statusLabel(r)}` : undefined}
                          >
                            <button type="button" className="r-main" aria-pressed={active} onClick={() => setSel(r.name)}>
                              <span className={"sdot " + st} />
                              {!collapsed && <span className="r-name">{r.name}</span>}
                            </button>
                            {!collapsed && (
                              <div className="r-right">
                                <div className="r-qacts">
                                  <button
                                    type="button"
                                    className="z-btn ghost sm icon"
                                    title={t("触发", "Trigger")}
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      runAction("trigger", r.name);
                                    }}
                                  >
                                    ▶
                                  </button>
                                  <button
                                    type="button"
                                    className="z-btn ghost sm icon"
                                    title={t("强制重建", "Rebuild")}
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      runAction("rebuild", r.name);
                                    }}
                                  >
                                    ↻
                                  </button>
                                </div>
                                <span className="r-dur">{st === "ok" ? fmtDur(r.lastDurationMs) : statusLabel(r)}</span>
                              </div>
                            )}
                          </div>
                        );
                      })}
                  </section>
                );
              })
            )}
          </div>

          <div className="sb-footer">
            <button
              type="button"
              className="z-btn ghost sm"
              style={{ width: "100%", justifyContent: collapsed ? "center" : "flex-start" }}
              aria-expanded={!collapsed}
              onClick={() => {
                setCollapsed((v) => {
                  const nx = !v;
                  try {
                    localStorage.setItem("kact.navCollapsed", nx ? "1" : "0");
                  } catch {}
                  return nx;
                });
              }}
            >
              <span>{collapsed ? "»" : `« ${t("收起菜单", "Collapse")}`}</span>
            </button>
          </div>
        </aside>

        <main className="app-content">
          <div className="panel-head">
            <div className="z-row">
              <h1 className="page-header-title">
                {currentRes ? currentRes.name : t("全部资源", "All Resources")}
              </h1>
              {currentRes ? (
                <>
                  <span className={"z-chip " + (resState(currentRes) === "ok" ? "ok" : resState(currentRes) === "error" ? "err" : "warn")}>
                    {statusLabel(currentRes)}
                  </span>
                  <span className="z-chip">{currentRes.kind === "local" ? t("本地进程", "Local") : "K8s"}</span>
                </>
              ) : (
                <span className="z-chip">{resources.length}</span>
              )}
              {topLinks.map((lk) => (
                <a key={lk.url} className="ep-chip" href={lk.url} target="_blank" rel="noopener noreferrer">
                  {lk.lbl} ↗
                </a>
              ))}
            </div>
            <div className="z-row">
              {currentRes && (
                <>
                  <button type="button" className="z-btn sm primary" onClick={() => runAction("trigger", currentRes.name)}>
                    {t("触发", "Trigger")}
                  </button>
                  <button type="button" className="z-btn sm" onClick={() => runAction("rebuild", currentRes.name)}>
                    {t("强制重建", "Rebuild")}
                  </button>
                  <button
                    type="button"
                    className="z-btn sm"
                    onClick={() => runAction(currentRes.disabled ? "enable" : "disable", currentRes.name)}
                  >
                    {currentRes.disabled ? t("启用", "Enable") : t("停用", "Disable")}
                  </button>
                </>
              )}
            </div>
          </div>

          <div className="panel-bar">
            <div className="z-tabs" role="tablist">
              {(
                [
                  ["logs", t("日志", "Logs")],
                  ["overview", t("概览", "Overview")],
                  ["config", t("配置", "Config")],
                  ["dag", t("依赖图 DAG", "DAG")],
                ] as const
              ).map(([k, lb]) => (
                <button
                  key={k}
                  type="button"
                  role="tab"
                  aria-selected={tab === k}
                  className={"z-tab" + (tab === k ? " active" : "")}
                  onClick={() => setTab(k)}
                >
                  {lb}
                </button>
              ))}
            </div>
            <div className="z-row">
              {currentRes && (
                <button type="button" className="z-btn ghost sm" onClick={() => setSel("")}>
                  {t("查看全部", "Show all")}
                </button>
              )}
              <span className="muted mono" style={{ fontSize: 11.5 }}>
                {t(`共 ${filteredLogs.length}/${logs.length} 行日志`, `${filteredLogs.length}/${logs.length} log lines`)}
              </span>
            </div>
          </div>

          {/* Tab: Logs */}
          {tab === "logs" && (
            <div className="panel-body logs-mode">
              <div className="logs-toolbar">
                <div className="z-row">
                  <input
                    className={"z-input" + (logRegex.bad ? " bad" : "")}
                    style={{ width: 220 }}
                    placeholder={t("搜索日志…", "Search logs…")}
                    value={logFilter}
                    onChange={(e) => setLogFilter(e.target.value)}
                  />
                  <button
                    type="button"
                    className="z-btn sm mono"
                    aria-pressed={useRegex}
                    title="Regex"
                    onClick={() => setUseRegex((v) => !v)}
                  >
                    .*
                  </button>
                  <div className="z-tabs">
                    {(
                      [
                        ["all", t("全部", "All")],
                        ["error", `${t("错误", "Err")}${errLogCount ? ` (${errLogCount})` : ""}`],
                        ["ok", "OK"],
                        ["live", "Live"],
                      ] as const
                    ).map(([k, lb]) => (
                      <button key={k} type="button" className={"z-tab" + (levelF === k ? " active" : "")} onClick={() => setLevelF(k)}>
                        {lb}
                      </button>
                    ))}
                  </div>
                </div>
                <div className="z-row">
                  <button type="button" className="z-btn sm" aria-pressed={showTs} onClick={() => setShowTs((v) => !v)}>
                    {t("时间", "Time")}
                  </button>
                  <button type="button" className="z-btn sm" aria-pressed={follow} onClick={() => setFollow((v) => !v)}>
                    {t("跟随", "Follow")}
                  </button>
                  <button type="button" className="z-btn sm" aria-pressed={wrap} onClick={() => setWrap((v) => !v)}>
                    {t("换行", "Wrap")}
                  </button>
                  <button
                    type="button"
                    className="z-btn sm"
                    onClick={() =>
                      copyText(
                        filteredLogs.map((l) => `${fmtTs(l.tsMs)} [${l.resource}] ${stripAnsi(l.line)}`).join("\n"),
                        t(`已复制 ${filteredLogs.length} 行`, `Copied ${filteredLogs.length} lines`),
                      )
                    }
                  >
                    {t("复制", "Copy")}
                  </button>
                  <button
                    type="button"
                    className="z-btn sm"
                    onClick={() =>
                      downloadText(
                        `${sel || "kact-all"}.log`,
                        filteredLogs.map((l) => `${fmtTs(l.tsMs)} [${l.resource}] ${stripAnsi(l.line)}`).join("\n"),
                      )
                    }
                  >
                    {t("导出", "Download")}
                  </button>
                  <button type="button" className="z-btn sm" onClick={() => setLogs([])}>
                    {t("清空", "Clear")}
                  </button>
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
                  <div className="z-empty">{t("暂无日志输出", "No log output yet")}</div>
                ) : (
                  shownLogs.map((l) => {
                    const clean = stripAnsi(l.line);
                    const err = isErrLog(l);
                    return (
                      <div key={l.seq} className={"ll lv-" + (l.level || "info")} data-err={err ? "1" : undefined}>
                        <span className="ll-ts">{fmtTs(l.tsMs)}</span>
                        <button type="button" className="ll-res" onClick={() => setSel(l.resource)}>
                          {l.resource}
                        </button>
                        <span className="ll-msg">{clean}</span>
                        <button type="button" className="ll-cp" title={t("复制", "Copy")} onClick={() => copyText(clean)}>
                          ⧉
                        </button>
                      </div>
                    );
                  })
                )}
              </div>
            </div>
          )}

          {/* Tab: Overview */}
          {tab === "overview" && (
            <div className="panel-body">
              {!currentRes ? (
                <div className="z-card">
                  <table className="z-tbl">
                    <thead>
                      <tr>
                        <th>{t("名称", "Name")}</th>
                        <th>{t("状态", "Status")}</th>
                        <th>{t("类型", "Kind")}</th>
                        <th>{t("耗时", "Duration")}</th>
                        <th>{t("访问入口", "Endpoints")}</th>
                      </tr>
                    </thead>
                    <tbody>
                      {resources.map((r) => {
                        const st = resState(r);
                        const eps = resEndpoints(r);
                        return (
                          <tr key={r.name}>
                            <td>
                              <button type="button" className="z-btn ghost sm" onClick={() => setSel(r.name)}>
                                <span className={"sdot " + st} />
                                <b>{r.name}</b>
                              </button>
                            </td>
                            <td>
                              <span className={"z-chip " + (st === "ok" ? "ok" : st === "error" ? "err" : "warn")}>
                                {statusLabel(r)}
                              </span>
                            </td>
                            <td className="mono">{r.kind === "local" ? t("本地进程", "Local") : "K8s"}</td>
                            <td className="mono muted">{fmtDur(r.lastDurationMs)}</td>
                            <td>
                              <div className="z-row">
                                {eps.length ? eps.slice(0, 2).map((e) => (
                                  <a key={e.url} className="ep-chip" href={e.url} target="_blank" rel="noopener noreferrer">
                                    {e.lbl} ↗
                                  </a>
                                )) : "--"}
                              </div>
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              ) : (
                <>
                  {currentRes.holdReason && <div className="banner-err">{currentRes.holdReason}</div>}
                  {currentRes.lastError && <div className="banner-err">{currentRes.lastError}</div>}
                  <div className="z-card">
                    <div className="z-card-h">
                      <span>
                        {currentRes.name} · {t("概览", "Overview")}
                      </span>
                      <span className="muted mono" style={{ fontSize: 11.5 }}>
                        gen {currentRes.completedGen || 0}/{currentRes.pendingGen || 0}
                      </span>
                    </div>
                    <div className="z-card-b" style={{ display: "flex", flexDirection: "column", gap: 12 }}>
                      <div className="insp-grid">
                        <div className="kv">
                          <div className="kv-k">{t("访问入口", "Endpoints")}</div>
                          <div className="kv-v">
                            {resEndpoints(currentRes).length ? (
                              resEndpoints(currentRes).map((e) => (
                                <a key={e.url} className="ep-chip" href={e.url} target="_blank" rel="noopener noreferrer">
                                  {e.lbl} ↗
                                </a>
                              ))
                            ) : (
                              <span className="muted">{t("无声明入口", "None")}</span>
                            )}
                          </div>
                        </div>
                        <div className="kv">
                          <div className="kv-k">{t("状态与耗时", "Status & Duration")}</div>
                          <div className="kv-v">
                            {statusLabel(currentRes)} · {fmtDur(currentRes.lastDurationMs)}
                          </div>
                        </div>
                        <div className="kv">
                          <div className="kv-k">{t("构建 / 热更新", "Builds / Live Updates")}</div>
                          <div className="kv-v mono">
                            {currentRes.buildCount || 0} builds · {currentRes.liveUpdateCount || 0} live
                          </div>
                        </div>
                        <div className="kv">
                          <div className="kv-k">{t("上下游依赖", "Dependencies")}</div>
                          <div className="kv-v">
                            {(graph.needs.get(currentRes.name) || []).map((dep) => (
                              <button key={dep} type="button" className="z-btn sm" onClick={() => setSel(dep)}>
                                ← {dep}
                              </button>
                            ))}
                            {(graph.children.get(currentRes.name) || []).map((ch) => (
                              <button key={ch} type="button" className="z-btn sm" onClick={() => setSel(ch)}>
                                → {ch}
                              </button>
                            ))}
                            {!(graph.needs.get(currentRes.name) || []).length && !(graph.children.get(currentRes.name) || []).length && (
                              <span className="muted">{t("无依赖", "None")}</span>
                            )}
                          </div>
                        </div>
                      </div>
                      {currentRes.spec?.watchPaths && currentRes.spec.watchPaths.length > 0 && (
                        <div>
                          <div className="kv-k">{t("监听路径", "Watch Paths")}</div>
                          <div className="z-row">
                            {currentRes.spec.watchPaths.map((w) => (
                              <span key={w} className="z-chip mono">
                                {w}
                              </span>
                            ))}
                          </div>
                        </div>
                      )}
                    </div>
                  </div>
                </>
              )}
            </div>
          )}

          {/* Tab: Config */}
          {tab === "config" && (
            <div className="panel-body">
              {!currentRes ? (
                <div className="z-card">
                  <div className="z-empty">{t("请在左侧选择一个资源以查看其声明配置", "Select a resource to inspect its configuration")}</div>
                </div>
              ) : (
                <div className="z-card">
                  <div className="z-card-h">
                    <span>{currentRes.name} · Spec</span>
                    <div className="z-row">
                      <button type="button" className="z-btn sm" onClick={() => copyText(JSON.stringify(currentRes.spec || {}, null, 2))}>
                        {t("复制", "Copy")}
                      </button>
                      <button
                        type="button"
                        className="z-btn sm"
                        onClick={() => downloadText(`${currentRes.name}.spec.json`, JSON.stringify(currentRes.spec || {}, null, 2))}
                      >
                        {t("下载", "Download")}
                      </button>
                    </div>
                  </div>
                  <pre className="code-pre" dangerouslySetInnerHTML={{ __html: hlJson(JSON.stringify(currentRes.spec || {}, null, 2)) }} />
                </div>
              )}
            </div>
          )}

          {/* Tab: DAG */}
          {tab === "dag" && (
            <div className="panel-body">
              <DagView graph={graph} selected={sel} onSelect={(nm) => setSel(nm)} statusLabel={statusLabel} t={t} />
            </div>
          )}
        </main>
      </div>

      {/* Modal: Command Palette (Cmd+K) */}
      {modal === "cmdk" && (
        <div className="z-modal-bd" onClick={(e) => e.target === e.currentTarget && setModal("")}>
          <div className="z-modal" role="dialog" aria-label="Quick Jump">
            <input
              autoFocus
              className="z-input"
              style={{ height: 36 }}
              placeholder={t("搜索资源或操作…", "Search resources or actions…")}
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
            <div style={{ maxHeight: "48vh", overflow: "auto", display: "flex", flexDirection: "column", gap: 2 }}>
              {cmdkItems.length ? (
                cmdkItems.map((it, i) => (
                  <button
                    key={it.grp + it.lbl + i}
                    type="button"
                    className={"cmdk-item" + (i === cmdkIdx ? " active" : "")}
                    onClick={() => {
                      setModal("");
                      it.run();
                    }}
                  >
                    <span>{it.lbl}</span>
                    <span className="muted" style={{ fontSize: 11.5 }}>
                      {it.hint}
                    </span>
                  </button>
                ))
              ) : (
                <div className="z-empty">{t("无匹配项", "No matches")}</div>
              )}
            </div>
          </div>
        </div>
      )}

      {/* Modal: Args */}
      {modal === "args" && (
        <div className="z-modal-bd" onClick={(e) => e.target === e.currentTarget && setModal("")}>
          <div className="z-modal" role="dialog" aria-label="Workspace Args">
            <div className="z-modal-h">
              <span>{t("运行时参数 (Args)", "Runtime Arguments")}</span>
              <button type="button" className="z-btn ghost sm icon" onClick={() => setModal("")}>
                ×
              </button>
            </div>
            {session.argDefs?.length ? (
              session.argDefs.map((a) => (
                <label key={a.name} style={{ display: "flex", flexDirection: "column", gap: 4, fontSize: 12.5 }}>
                  <span className="mono">
                    <b>{a.name}</b> {a.usage && <span className="muted">· {a.usage}</span>}
                  </span>
                  <input
                    className="z-input"
                    value={argsMap[a.name] ?? a.default ?? ""}
                    onChange={(e) => setArgsMap((m) => ({ ...m, [a.name]: e.target.value }))}
                  />
                </label>
              ))
            ) : (
              <input
                className="z-input"
                placeholder="key=value,key2=value2"
                value={rawArgs}
                onChange={(e) => setRawArgs(e.target.value)}
              />
            )}
            {modalErr && <div className="banner-err">{modalErr}</div>}
            <div className="z-modal-f">
              <button type="button" className="z-btn" onClick={() => setModal("")}>
                {t("取消", "Cancel")}
              </button>
              <button
                type="button"
                className="z-btn primary"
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
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Modal: Shortcuts */}
      {modal === "keys" && (
        <div className="z-modal-bd" onClick={(e) => e.target === e.currentTarget && setModal("")}>
          <div className="z-modal" role="dialog" aria-label="Keyboard Shortcuts">
            <div className="z-modal-h">
              <span>{t("键盘快捷键", "Keyboard Shortcuts")}</span>
              <button type="button" className="z-btn ghost sm icon" onClick={() => setModal("")}>
                ×
              </button>
            </div>
            {[
              ["⌘K / Ctrl+K", t("快速跳转命令面板", "Quick jump palette")],
              ["/", t("聚焦资源搜索", "Focus resource filter")],
              ["j / k", t("切换上/下一个资源", "Next / previous resource")],
              ["r", t("触发当前选中资源", "Trigger selected resource")],
              ["?", t("打开快捷键说明", "Show shortcuts")],
              ["Esc", t("关闭弹窗", "Close modal")],
            ].map(([k, desc]) => (
              <div key={k} className="z-row" style={{ justifyContent: "space-between", padding: "4px 0" }}>
                <span>{desc}</span>
                <span className="kbd">{k}</span>
              </div>
            ))}
            <div className="z-modal-f">
              <button type="button" className="z-btn primary" onClick={() => setModal("")}>
                {t("关闭", "Close")}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* Modal: Stop */}
      {modal === "stop" && (
        <div className="z-modal-bd" onClick={(e) => e.target === e.currentTarget && setModal("")}>
          <div className="z-modal" role="alertdialog" aria-label="Stop KAct">
            <div className="z-modal-h">
              <span>{t("停止本地开发环境", "Stop KAct Session")}</span>
            </div>
            <div className="muted">
              {t("将按依赖逆序优雅停止所有托管服务进程并关闭 KAct 控制面。", "All managed processes will be gracefully stopped and KAct will exit.")}
            </div>
            {modalErr && <div className="banner-err">{modalErr}</div>}
            <div className="z-modal-f">
              <button type="button" className="z-btn" onClick={() => setModal("")}>
                {t("取消", "Cancel")}
              </button>
              <button
                type="button"
                className="z-btn danger"
                onClick={async () => {
                  const r = await ctrl("down", "", {}, t("正在停止服务…", "Stopping session…"));
                  if (r.ok) setModal("");
                  else setModalErr(r.error);
                }}
              >
                {t("确认停止", "Stop Session")}
              </button>
            </div>
          </div>
        </div>
      )}

      {toastMsg && <div className="z-toast">{toastMsg}</div>}
    </div>
  );
}

createRoot(document.getElementById("root")!).render(<App />);
