import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Alert,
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
  EmptyDescription,
  EmptyHeader,
  EmptyMedia,
  EmptyTitle,
  Input,
  KenseIcons,
  MetricCard,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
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
} from "@kense/ui";
import { DagView } from "../DagView";
import { apiPost, type ViewId } from "../build/types";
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
} from "../utils";

type DetailTab = "logs" | "overview" | "config" | "dag";
type StatusFilter = "all" | "ok" | "pending" | "error";
type LevelFilter = "all" | "error" | "ok" | "live";

const ALL_LABELS_SENTINEL = "__all__";

function statusToBadge(st: string): "success" | "danger" | "warning" | "neutral" {
  if (st === "ok") return "success";
  if (st === "error") return "danger";
  if (st === "pending") return "warning";
  return "neutral";
}

export interface DevWorkspaceViewProps {
  snap: ViewSnapshot;
  logs: LogEntry[];
  online: boolean;
  diffChangeCount: number;
  onRefresh: () => void;
  onClearLogs: () => void;
  onNavigate: (v: ViewId) => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}

export function DevWorkspaceView({
  snap,
  logs,
  online,
  diffChangeCount,
  onRefresh,
  onClearLogs,
  onNavigate,
  toast,
  t,
}: DevWorkspaceViewProps) {
  const [sel, setSel] = useState("");
  const [tab, setTab] = useState<DetailTab>("logs");
  const [resFilter, setResFilter] = useState("");
  const [statusF, setStatusF] = useState<StatusFilter>("all");
  const [groupBy, setGroupBy] = useState<"stage" | "label">("stage");
  const [labelF, setLabelF] = useState("");
  const [folded, setFolded] = useState<Set<string>>(() => new Set());

  const [logFilter, setLogFilter] = useState("");
  const [useRegex, setUseRegex] = useState(false);
  const [levelF, setLevelF] = useState<LevelFilter>("all");
  const [follow, setFollow] = useState(true);
  const [wrap, setWrap] = useState(true);
  const [showTs, setShowTs] = useState(true);
  const logsRef = useRef<HTMLDivElement>(null);
  const filterRef = useRef<HTMLInputElement>(null);

  const [modal, setModal] = useState<"" | "args" | "stop">("");
  const [argsMap, setArgsMap] = useState<Record<string, string>>({});
  const [rawArgs, setRawArgs] = useState("");
  const [modalErr, setModalErr] = useState("");

  const resources = snap.resources || [];
  const session = snap.session || {};
  const hasActiveSession = resources.length > 0 || Boolean(session.workspace);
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

  const ctrl = useCallback(
    async (action: string, name: string, extra: Record<string, unknown>, okMsg: string) => {
      try {
        await apiPost(`/api/control/${action}`, { name, ...extra });
        toast(okMsg);
        onRefresh();
        return { ok: true, error: "" };
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e);
        toast(msg, "warn");
        return { ok: false, error: msg };
      }
    },
    [onRefresh, toast],
  );

  const runAction = useCallback(
    (action: "trigger" | "rebuild" | "enable" | "disable", name: string) => {
      if (action === "trigger") {
        void ctrl("trigger", name, { force: false }, t(`已触发 ${name}`, `Triggered ${name}`));
      } else if (action === "rebuild") {
        void ctrl("trigger", name, { force: true }, t(`已强制重建 ${name}`, `Rebuilding ${name}`));
      } else if (action === "enable") {
        void ctrl("enable", name, {}, t(`已启用 ${name}`, `Enabled ${name}`));
      } else {
        void ctrl("disable", name, {}, t(`已停用 ${name}`, `Disabled ${name}`));
      }
    },
    [ctrl, t],
  );

  const sidebarResources = useMemo(() => resources.filter(inSidebar), [resources]);
  const allLabels = useMemo(() => {
    const s = new Set<string>();
    for (const r of sidebarResources) for (const l of resourceLabels(r)) s.add(l);
    return Array.from(s).sort();
  }, [sidebarResources]);

  const summary = useMemo(() => {
    let ok = 0;
    let err = 0;
    let pend = 0;
    for (const r of sidebarResources) {
      if (r.disabled) continue;
      const st = resState(r);
      if (st === "ok") ok++;
      else if (st === "error") err++;
      else pend++;
    }
    return { ok, err, pend, total: sidebarResources.filter((r) => !r.disabled).length };
  }, [sidebarResources]);

  const visibleResources = useMemo(() => {
    const q = resFilter.trim().toLowerCase();
    return sidebarResources.filter((r) => {
      if (statusF !== "all" && resState(r) !== statusF) return false;
      if (labelF && !resourceLabels(r).includes(labelF)) return false;
      if (q && !r.name.toLowerCase().includes(q) && !resourceLabels(r).some((l) => l.toLowerCase().includes(q))) {
        return false;
      }
      return true;
    });
  }, [sidebarResources, statusF, labelF, resFilter]);

  const groups = useMemo(() => {
    const services = visibleResources.filter((r) => !isTask(r));
    const tasks = visibleResources.filter(isTask);
    const out: Array<{ key: string; title: string; items: ResourceItem[]; hasErr: boolean }> = [];
    if (groupBy === "label") {
      const visibleSet = new Set(services.map((r) => r.name));
      for (const grp of labelGroups(graph)) {
        const items = grp.filter((r) => visibleSet.has(r.name));
        if (items.length === 0) continue;
        const lbl = resourceLabels(items[0])[0] || "";
        out.push({
          key: `lbl:${lbl || "other"}`,
          title: lbl || t("未分组", "Other"),
          items,
          hasErr: items.some((r) => resState(r) === "error"),
        });
      }
    } else {
      const stageIndexByName = new Map<string, number>();
      graph.stages.forEach((stgItems, idx) => {
        for (const r of stgItems) stageIndexByName.set(r.name, idx);
      });
      const stageMap = new Map<number, ResourceItem[]>();
      for (const r of services) {
        const stg = stageIndexByName.get(r.name) ?? 0;
        const arr = stageMap.get(stg) || [];
        arr.push(r);
        stageMap.set(stg, arr);
      }
      const keys = Array.from(stageMap.keys()).sort((a, b) => a - b);
      for (const stg of keys) {
        const items = stageMap.get(stg) || [];
        out.push({
          key: `stg:${stg}`,
          title: `${t("阶段", "Stage")} ${stg + 1}`,
          items,
          hasErr: items.some((r) => resState(r) === "error"),
        });
      }
    }
    if (tasks.length > 0) {
      out.push({
        key: "tasks",
        title: t("开发任务", "Development tasks"),
        items: tasks,
        hasErr: tasks.some((r) => resState(r) === "error"),
      });
    }
    return out;
  }, [visibleResources, groupBy, graph, t]);

  const currentRes = useMemo(() => resources.find((r) => r.name === sel) || null, [resources, sel]);
  const logRegex = useMemo(() => {
    if (!useRegex || !logFilter.trim()) return { re: null as RegExp | null, bad: false };
    try {
      return { re: new RegExp(logFilter, "i"), bad: false };
    } catch {
      return { re: null, bad: true };
    }
  }, [useRegex, logFilter]);

  const filteredLogs = useMemo(() => {
    const q = logFilter.trim().toLowerCase();
    return logs.filter((l) => {
      if (sel && l.resource !== sel) return false;
      if (levelF === "error" && !isErrLog(l)) return false;
      if (levelF === "ok" && l.level !== "ok") return false;
      if (levelF === "live" && l.level !== "live") return false;
      if (q) {
        const plain = stripAnsi(l.line);
        if (useRegex) {
          if (logRegex.re && !logRegex.re.test(plain) && !logRegex.re.test(l.resource)) return false;
        } else if (!plain.toLowerCase().includes(q) && !l.resource.toLowerCase().includes(q)) {
          return false;
        }
      }
      return true;
    });
  }, [logs, sel, levelF, logFilter, useRegex, logRegex.re]);

  useEffect(() => {
    if (follow && tab === "logs" && logsRef.current) {
      logsRef.current.scrollTop = logsRef.current.scrollHeight;
    }
  }, [filteredLogs.length, follow, tab]);

  const copyText = (txt: string) => {
    navigator.clipboard?.writeText(txt).then(() => toast(t("已复制", "Copied")));
  };

  useEffect(() => {
    const previous = document.title;
    const active = resources.filter((r) => !r.disabled);
    const ready = active.filter((r) => resState(r) === "ok").length;
    document.title = `KAct · ${ready}/${active.length}${online ? "" : " · Offline"}`;
    return () => { document.title = previous; };
  }, [resources, online]);

  if (!hasActiveSession) {
    return (
      <div id="dev-shell" className="flex flex-col gap-4">
        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardContent className="py-12">
            <Empty>
              <EmptyHeader>
                <EmptyMedia><KenseIcons.terminal size={28} /></EmptyMedia>
                <EmptyTitle>{t("当前未检测到运行中的 kact dev 本地开发会话", "No active kact dev session")}</EmptyTitle>
                <EmptyDescription>
                  {t(
                    "使用 kact dev（或 kact up）启动声明式 kact.kcl 服务编排后，实时资源状态、多进程日志、热同步与 DAG 将自动呈现于此。你现在可以直接使用代码变更审阅或跨平台构建能力。",
                    "Run `kact dev` (or `kact up`) in a workspace with `kact.kcl` to stream live local services, K8s workloads, Live Update & DAG here. You can jump straight to Code Changes or Build Center right now.",
                  )}
                </EmptyDescription>
              </EmptyHeader>
              <div className="flex flex-wrap items-center justify-center gap-2 mt-4">
                <Button variant="primary" size="sm" leadingIcon={KenseIcons.gitPr} onClick={() => onNavigate("changes")}>
                  {t("打开代码变更 (DiffCode)", "Open Code Changes (Diff)")}
                </Button>
                <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.layers} onClick={() => onNavigate("builds")}>
                  {t("打开跨平台构建中心", "Open Build Center")}
                </Button>
                <Button variant="ghost" size="sm" leadingIcon={KenseIcons.refresh} onClick={onRefresh}>
                  {t("重新检测", "Re-check")}
                </Button>
              </div>
            </Empty>
          </CardContent>
        </Card>
      </div>
    );
  }

  const topLinks = currentRes ? declaredLinks([currentRes]) : declaredLinks(resources);

  return (
    <div id="dev-shell" className="dev-ws-shell">
      {!online && (
        <div role="alert" className="p-2 text-sm">
          {t("控制面连接已断开，正在重连…", "Control API disconnected. Reconnecting…")}
        </div>
      )}
      <div className="dev-ws-bar">
        <div className="flex flex-wrap items-center gap-2">
          <Badge variant="solid" size="sm" color="gray">{session.workspace || "kact"}</Badge>
          <div className="ready-pill" title={t("资源就绪进度", "Ready resources")}>
            <span className={`conn-dot${!online || session.shuttingDown ? " offline" : ""}`} />
            <span className="meter-track">
              <span className="meter-fill" style={{ width: `${summary.total ? Math.round((summary.ok * 100) / summary.total) : 0}%` }} />
            </span>
            <span>{summary.ok}/{summary.total}</span>
          </div>
          {session.kclError && (
            <Badge variant="soft" size="sm" status="danger">KCL Error: {session.kclError}</Badge>
          )}
          {topLinks.slice(0, 3).map((lk) => (
            <a key={lk.url} href={lk.url} target="_blank" rel="noreferrer" className="ep-chip">
              <KenseIcons.external size={12} />
              <span>{lk.lbl}</span>
            </a>
          ))}
        </div>
        <div className="flex items-center gap-1.5">
          <Button
            variant="tertiary"
            size="xs"
            leadingIcon={KenseIcons.gitPr}
            onClick={() => onNavigate("changes")}
          >
            <span className="inline-flex items-center gap-1.5">
              <span>{t("代码变更", "Diff")}</span>
              {diffChangeCount > 0 && <span className="mode-switch-cnt">{diffChangeCount}</span>}
            </span>
          </Button>
          <Button
            variant="tertiary"
            size="xs"
            leadingIcon={KenseIcons.play}
            onClick={() => void ctrl("trigger-all", "", { force: false }, t("已触发全部资源", "Triggered all resources"))}
          >
            {t("触发全部", "Trigger All")}
          </Button>
          <Button
            variant="tertiary"
            size="xs"
            leadingIcon={KenseIcons.settings}
            onClick={() => { setModalErr(""); setModal("args"); }}
          >
            Args
          </Button>
          <Button
            variant="destructive"
            size="xs"
            leadingIcon={KenseIcons.stop}
            onClick={() => { setModalErr(""); setModal("stop"); }}
          >
            {t("停止会话", "Stop")}
          </Button>
        </div>
      </div>

      {session.kclError && (
        <Alert status="danger">
          <AlertIcon><KenseIcons.alertCircle /></AlertIcon>
          <AlertTitle>KCL Error: {session.kclError}</AlertTitle>
        </Alert>
      )}

      {/* Main 2-Pane Dev Workspace */}
      <div className="dev-ws-body">
        <aside className="dev-ws-sidebar">
          <Input
            ref={filterRef}
            size="sm"
            placeholder={t("筛选资源…", "Filter resources…")}
            value={resFilter}
            onChange={(e) => setResFilter(e.target.value)}
          />
          <Tabs variant="underline" color="brand" value={statusF} onValueChange={(value) => setStatusF(value as StatusFilter)}>
            <TabsList aria-label={t("资源状态", "Resource status")}>
            {(
              [
                ["all", t("全部", "All"), sidebarResources.length],
                ["ok", t("就绪", "OK"), summary.ok],
                ["pending", t("运行", "Run"), summary.pend],
                ["error", t("异常", "Err"), summary.err],
              ] as Array<[StatusFilter, string, number]>
            ).map(([k, lbl, cnt]) => (
              <TabItem key={k} value={k} label={`${lbl} ${cnt}`} />
            ))}
            </TabsList>
          </Tabs>
          {allLabels.length > 0 && (
            <div className="flex items-center gap-1.5">
              <Select size="sm" value={groupBy} onValueChange={(v) => setGroupBy(v as "stage" | "label")}>
                <SelectTrigger className="w-24 bg-surface-base" />
                <SelectContent>
                  <SelectItem value="stage">{t("按阶段", "Stage")}</SelectItem>
                  <SelectItem value="label">{t("按标签", "Label")}</SelectItem>
                </SelectContent>
              </Select>
              <Select
                size="sm"
                value={labelF || ALL_LABELS_SENTINEL}
                onValueChange={(v) => setLabelF(v === ALL_LABELS_SENTINEL ? "" : v)}
              >
                <SelectTrigger className="flex-1 bg-surface-base" />
                <SelectContent>
                  <SelectItem value={ALL_LABELS_SENTINEL}>{t("全部标签", "All labels")}</SelectItem>
                  {allLabels.map((l) => (
                    <SelectItem key={l} value={l}>{l}</SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          )}

          <div id="resources" className="dev-sb-list">
            <div className={`rcard${sel === "" ? " active" : ""}`} onClick={() => setSel("")}>
              <span className="r-main">
                <KenseIcons.layers size={14} />
                <span className="r-name">{t("全部资源日志", "All Resources")}</span>
              </span>
              <span className="r-dur">{sidebarResources.length}</span>
            </div>
            {groups.map((g) => {
              const isFolded = folded.has(g.key) && !resFilter.trim() && statusF === "all" && !labelF;
              return (
                <div key={g.key} className="stage-sec">
                  <button
                    type="button"
                    aria-expanded={!isFolded}
                    className={`stage-btn${g.hasErr ? " err" : ""}`}
                    onClick={() =>
                      setFolded((prev) => {
                        const next = new Set(prev);
                        if (next.has(g.key)) next.delete(g.key);
                        else next.add(g.key);
                        return next;
                      })
                    }
                  >
                    <span>{isFolded ? "▸" : "▾"}</span>
                    <span>{g.title}</span>
                    <span className="stage-cnt">{g.items.length}</span>
                  </button>
                  {!isFolded &&
                    g.items.map((r) => {
                      const st = resState(r);
                      return (
                        <div key={r.name} data-res={r.name} className={`rcard${sel === r.name ? " active" : ""}${r.disabled ? " disabled" : ""}`}>
                          <button type="button" className="r-main" onClick={() => setSel(r.name)}>
                            <span className={`sdot ${r.disabled ? "disabled" : st}`} />
                            <span className="r-name font-mono">{r.name}</span>
                          </button>
                          <div className="r-right">
                            <span className="r-dur">{fmtDur(r.lastDurationMs)}</span>
                            <span className="r-qacts">
                              <Tooltip content={t("触发", "Trigger")}>
                                <button type="button" className="diff-mini-btn" onClick={() => runAction("trigger", r.name)}>▶</button>
                              </Tooltip>
                              <Tooltip content={t("强制重建", "Rebuild")}>
                                <button type="button" className="diff-mini-btn" onClick={() => runAction("rebuild", r.name)}>↻</button>
                              </Tooltip>
                            </span>
                          </div>
                        </div>
                      );
                    })}
                </div>
              );
            })}
          </div>
        </aside>

        <section className="dev-ws-main">
          <div className="panel-head">
            <div className="flex items-center gap-2 min-w-0 flex-wrap">
              <span className="text-body font-semibold font-mono">{currentRes ? currentRes.name : t("全部资源", "All Resources")}</span>
              {currentRes && (
                <>
                  <Badge variant="dot" size="sm" status={statusToBadge(resState(currentRes))}>
                    {statusLabel(currentRes)}
                  </Badge>
                  {resEndpoints(currentRes).map((ep) => (
                    <a key={ep.url} href={ep.url} target="_blank" rel="noreferrer" className="ep-chip">
                      <KenseIcons.external size={11} />
                      <span>{ep.lbl}</span>
                    </a>
                  ))}
                </>
              )}
            </div>
            <div className="flex items-center gap-1.5">
              {currentRes && (
                <>
                  <Button variant="primary" size="xs" leadingIcon={KenseIcons.play} onClick={() => runAction("trigger", currentRes.name)}>
                    {t("触发", "Trigger")}
                  </Button>
                  <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.refresh} onClick={() => runAction("rebuild", currentRes.name)}>
                    {t("重建", "Rebuild")}
                  </Button>
                  <Button variant="tertiary" size="xs" onClick={() => runAction(currentRes.disabled ? "enable" : "disable", currentRes.name)}>
                    {currentRes.disabled ? t("启用", "Enable") : t("停用", "Disable")}
                  </Button>
                </>
              )}
            </div>
          </div>

          <div className="panel-bar">
            <Tabs
              variant="underline"
              color="brand"
              value={tab}
              onValueChange={(v) => {
                if (v === "diff") {
                  onNavigate("changes");
                  return;
                }
                setTab(v as DetailTab);
              }}
            >
              <TabsList>
                <TabItem value="logs" icon={KenseIcons.terminal} label={t("日志", "Logs")} />
                <TabItem value="overview" icon={KenseIcons.dashboard} label={t("概览", "Overview")} />
                <TabItem value="config" icon={KenseIcons.file} label={t("配置", "Config")} />
                <TabItem value="dag" icon={KenseIcons.flow} label={t("依赖图 DAG", "DAG")} />
                <TabItem
                  value="diff"
                  icon={KenseIcons.gitPr}
                  label={diffChangeCount > 0 ? `${t("代码变更", "Diff")} (${diffChangeCount})` : t("代码变更", "Diff")}
                />
              </TabsList>
            </Tabs>
            <span className="text-label text-fg-subtle font-mono">
              {t(`共 ${filteredLogs.length}/${logs.length} 行日志`, `${filteredLogs.length}/${logs.length} log lines`)}
            </span>
          </div>

          {tab === "logs" && (
            <div className="panel-body logs-mode">
              <div className="logs-toolbar">
                <div className="flex flex-wrap items-center gap-1.5">
                  <Input
                    size="sm"
                    aria-invalid={logRegex.bad}
                    className="w-48 bg-surface-floating"
                    placeholder={t("搜索日志…", "Search logs…")}
                    value={logFilter}
                    onChange={(e) => setLogFilter(e.target.value)}
                  />
                  <Button variant={useRegex ? "primary" : "tertiary"} size="xs" className="font-mono" onClick={() => setUseRegex((v) => !v)}>
                    .*
                  </Button>
                  {(
                    [
                      ["all", t("全部", "All")],
                      ["error", t("错误", "Err")],
                      ["ok", "OK"],
                      ["live", "Live"],
                    ] as Array<[LevelFilter, string]>
                  ).map(([lv, lbl]) => (
                    <button key={lv} type="button" className={`diff-chip${levelF === lv ? " active" : ""}`} onClick={() => setLevelF(lv)}>
                      {lbl}
                    </button>
                  ))}
                </div>
                <div className="flex items-center gap-2 flex-wrap">
                  <Switch checked={showTs} onCheckedChange={setShowTs} label={t("时间", "Time")} />
                  <Switch checked={follow} onCheckedChange={setFollow} label={t("跟随", "Follow")} />
                  <Switch checked={wrap} onCheckedChange={setWrap} label={t("换行", "Wrap")} />
                  <Button variant="ghost" size="xs" onClick={onClearLogs}>{t("清空", "Clear")}</Button>
                </div>
              </div>
              <div ref={logsRef} className={`logs-scroll${wrap ? "" : " nowrap"}${showTs ? "" : " no-ts"}`}>
                {filteredLogs.length === 0 ? (
                  <div className="py-12 text-center text-label text-fg-subtle">{t("暂无日志输出", "No log output yet")}</div>
                ) : (
                  filteredLogs.map((l) => {
                    const ci = resourceColorIndex(l.resource, resColorMap);
                    const err = isErrLog(l);
                    return (
                      <div key={l.seq} className={`ll${err ? " lv-error" : l.level === "ok" ? " lv-ok" : ""}`} data-rcolor={ci}>
                        <span className="ll-ts">{fmtTs(l.tsMs)}</span>
                        <button type="button" className="ll-res" onClick={() => setSel(l.resource)}>{l.resource}</button>
                        <span className="ll-msg">{stripAnsi(l.line)}</span>
                      </div>
                    );
                  })
                )}
              </div>
            </div>
          )}

          {tab === "overview" && (
            <div className="panel-body">
              <div className="grid grid-cols-2 lg:grid-cols-4 gap-3">
                <MetricCard label={t("就绪资源", "Ready")} value={`${summary.ok}/${summary.total}`} />
                <MetricCard label={t("运行中", "Pending")} value={String(summary.pend)} />
                <MetricCard label={t("异常", "Errors")} value={String(summary.err)} />
                <MetricCard label={t("日志行数", "Log Lines")} value={String(logs.length)} />
              </div>
              <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>{t("资源", "Resource")}</TableHead>
                      <TableHead>{t("类型", "Kind")}</TableHead>
                      <TableHead>{t("状态", "Status")}</TableHead>
                      <TableHead>{t("构建次数", "Builds")}</TableHead>
                      <TableHead>{t("耗时", "Duration")}</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {resources.map((r, idx) => (
                      <TableRow key={r.name} index={idx} className="cursor-pointer" onClick={() => setSel(r.name)}>
                        <TableCell className="font-mono font-medium">{r.name}</TableCell>
                        <TableCell className="font-mono text-label text-fg-subtle">{r.kind}</TableCell>
                        <TableCell>
                          <Badge variant="dot" size="sm" status={statusToBadge(resState(r))}>{statusLabel(r)}</Badge>
                        </TableCell>
                        <TableCell className="font-mono text-label">{r.buildCount || 0} (LU {r.liveUpdateCount || 0})</TableCell>
                        <TableCell className="font-mono text-label text-fg-subtle">{fmtDur(r.lastDurationMs)}</TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </Card>
            </div>
          )}

          {tab === "config" && (
            <div className="panel-body">
              {!currentRes ? (
                <div className="py-12 text-center text-label text-fg-subtle">
                  {t("请在左侧选择一个资源以查看其声明配置", "Select a resource on the left to inspect its spec")}
                </div>
              ) : (
                <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
                  <CardHeader className="border-b border-border-subtle px-4 py-3">
                    <CardTitle className="text-body font-semibold">{currentRes.name} · Spec</CardTitle>
                    <CardAction>
                      <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.copy} onClick={() => copyText(JSON.stringify(currentRes.spec || {}, null, 2))}>
                        {t("复制", "Copy")}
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
        </section>
      </div>

      {/* Runtime Args Dialog */}
      <Dialog open={modal === "args"} onOpenChange={(o) => !o && setModal("")}>
        <DialogContent aria-label="Workspace Args" className="max-w-lg">
          <DialogHeader>
            <DialogTitle>{t("运行时参数 (Args)", "Runtime Arguments")}</DialogTitle>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            {session.argDefs?.length ? (
              session.argDefs.map((a) => (
                <label key={a.name} className="flex flex-col gap-1 text-label">
                  <span className="font-mono"><b>{a.name}</b> {a.usage && <span className="text-fg-subtle">· {a.usage}</span>}</span>
                  <Input
                    size="sm"
                    value={argsMap[a.name] ?? a.default ?? ""}
                    onChange={(e) => setArgsMap((m) => ({ ...m, [a.name]: e.target.value }))}
                  />
                </label>
              ))
            ) : (
              <Input size="sm" placeholder="key=value,key2=value2" value={rawArgs} onChange={(e) => setRawArgs(e.target.value)} />
            )}
            {modalErr && <Alert status="danger"><AlertTitle>{modalErr}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={() => setModal("")}>{t("取消", "Cancel")}</Button>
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

      {/* Stop Session Dialog */}
      <Dialog open={modal === "stop"} onOpenChange={(o) => !o && setModal("")}>
        <DialogContent aria-label="Stop KAct" className="max-w-md">
          <DialogHeader>
            <DialogTitle>{t("停止本地开发环境", "Stop KAct Session")}</DialogTitle>
            <DialogDescription>
              {t("将按依赖逆序优雅停止所有托管服务进程并关闭 KAct 控制面。", "All managed processes will be gracefully stopped and KAct will exit.")}
            </DialogDescription>
          </DialogHeader>
          {modalErr && <Alert status="danger"><AlertTitle>{modalErr}</AlertTitle></Alert>}
          <DialogFooter>
            <Button variant="tertiary" onClick={() => setModal("")}>{t("取消", "Cancel")}</Button>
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
    </div>
  );
}
