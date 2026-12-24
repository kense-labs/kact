import "./build-console.css";
import { createRoot } from "react-dom/client";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Alert,
  AlertAction,
  AlertIcon,
  AlertTitle,
  Badge,
  Button,
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  KenseAppShell,
  KenseIcons,
  Tooltip,
  useKenseLocale,
  useKenseTheme,
  type KenseNavGroup,
} from "@kense/ui";
import { BuildDetailView } from "./build/BuildDetailView";
import { DiffView } from "./build/DiffView";
import { VmDialogs, type VmDialogMode } from "./build/VmDialogs";
import { BuildCenterView, DashboardView, ProjectsView, WorkflowsView } from "./build/ViewsPrimary";
import { ArtifactsView, CacheView, EnvsView, ReleasesView, RunnersView, SettingsView, VmsView } from "./build/ViewsInfra";
import { DevWorkspaceView } from "./dev/DevWorkspaceView";
import { inSidebar, resState, type LogEntry, type ViewSnapshot } from "./utils";
import {
  apiGet,
  type ArtifactInfo,
  type CacheResponse,
  type EnvProbeResponse,
  type EnvProfile,
  type HostTelemetry,
  type OverviewData,
  type ProjectInfo,
  type QemuVm,
  type RunnerInfo,
  type ViewId,
  type VmIacDiffResponse,
  type WorkflowInfo,
} from "./build/types";

const VALID_VIEWS: ViewId[] = [
  "dev",
  "overview",
  "changes",
  "projects",
  "workflows",
  "builds",
  "detail",
  "runners",
  "vms",
  "envs",
  "artifacts",
  "releases",
  "cache",
  "settings",
];

function resolveInitialView(): ViewId {
  try {
    const sp = new URLSearchParams(location.search);
    const qv = sp.get("view");
    if (qv === "diff") return "changes";
    if (qv && VALID_VIEWS.includes(qv as ViewId)) return qv as ViewId;
    if (location.pathname === "/diff") return "changes";
    if (location.pathname === "/dev") return "dev";
    if (location.pathname === "/build" || location.pathname === "/ui") return "overview";
    const meta = document.querySelector<HTMLMetaElement>('meta[name="kact-init-mode"]')?.content;
    if (meta && VALID_VIEWS.includes(meta as ViewId)) return meta as ViewId;
  } catch {}
  return "overview";
}

function BuildConsoleApp() {
  const { theme, toggleTheme } = useKenseTheme("kense.theme");
  const { locale, toggleLocale } = useKenseLocale("kact-lang", "zh");
  const dark = theme === "dark";
  const en = locale === "en";
  const t = useCallback((zh: string, english: string) => (en ? english : zh), [en]);

  const [view, setView] = useState<ViewId>(resolveInitialView);
  const [online, setOnline] = useState(true);
  const [activeRunId, setActiveRunId] = useState<number | null>(null);
  const [prefillProject, setPrefillProject] = useState<string | undefined>(undefined);
  const [prefillTargets, setPrefillTargets] = useState<string[] | undefined>(undefined);
  const [diffProject, setDiffProject] = useState<string | undefined>(() => {
    try {
      return new URLSearchParams(location.search).get("project") || undefined;
    } catch {
      return undefined;
    }
  });
  const [diffDir, setDiffDir] = useState<string | undefined>(() => {
    try {
      return new URLSearchParams(location.search).get("dir") || undefined;
    } catch {
      return undefined;
    }
  });

  // Unified Dev Workspace (`kact up`) live session + log buffer preserved across view switches
  const [devSnap, setDevSnap] = useState<ViewSnapshot>({});
  const [devLogs, setDevLogs] = useState<LogEntry[]>([]);
  const [devOnline, setDevOnline] = useState(true);
  const devLastSeq = useRef(0);
  const [diffChangeCount, setDiffChangeCount] = useState(0);

  // Live API states
  const [host, setHost] = useState<HostTelemetry | null>(null);
  const [ramHistory, setRamHistory] = useState<Array<{ ts: number; usedMb: number; swapMb: number }>>([]);
  const [overview, setOverview] = useState<OverviewData | null>(null);
  const [projects, setProjects] = useState<ProjectInfo[]>([]);
  const [workflows, setWorkflows] = useState<WorkflowInfo[]>([]);
  const [runners, setRunners] = useState<RunnerInfo[]>([]);
  const [vms, setVms] = useState<QemuVm[]>([]);
  const [ejectSafe, setEjectSafe] = useState(true);
  const [iacDiff, setIacDiff] = useState<VmIacDiffResponse | null>(null);
  const [envProfile, setEnvProfile] = useState<EnvProfile>("default");
  const [envs, setEnvs] = useState<EnvProbeResponse | null>(null);
  const [envLoading, setEnvLoading] = useState(false);
  const envReqSeq = useRef(0);
  const [artifacts, setArtifacts] = useState<ArtifactInfo[]>([]);
  const [cache, setCache] = useState<CacheResponse | null>(null);
  const [cacheLoading, setCacheLoading] = useState(false);

  // Modals & Toast
  const [vmDialog, setVmDialog] = useState<VmDialogMode>({ type: "" });
  const [modal, setModal] = useState<"" | "cmdk" | "keys">("");
  const [cmdkQ, setCmdkQ] = useState("");
  const [cmdkIdx, setCmdkIdx] = useState(0);
  const [toastMsg, setToastMsg] = useState<{ msg: string; tone: "ok" | "warn" } | null>(null);
  const toastTimer = useRef<number | undefined>(undefined);

  const toast = useCallback((msg: string, tone: "ok" | "warn" = "ok") => {
    setToastMsg({ msg, tone });
    window.clearTimeout(toastTimer.current);
    toastTimer.current = window.setTimeout(() => setToastMsg(null), 2800);
  }, []);

  const refreshCore = useCallback(async () => {
    try {
      const [h, ov, vmRes] = await Promise.all([
        apiGet<HostTelemetry>("/api/metrics/host"),
        apiGet<OverviewData>("/api/build/overview"),
        apiGet<{ vms?: QemuVm[]; ejectSafe?: boolean }>("/api/vms"),
      ]);
      setOnline(true);
      setHost(h);
      setRamHistory((prev) => {
        const next = prev.concat({ ts: Date.now(), usedMb: h.usedRamMb, swapMb: h.swapUsedMb });
        return next.length > 48 ? next.slice(-48) : next;
      });
      setOverview(ov);
      setVms(vmRes.vms || []);
      setEjectSafe(vmRes.ejectSafe !== false);
      if (ov.runs && ov.runs.length > 0) {
        setActiveRunId((cur) => cur ?? ov.runs[0].id);
      }
    } catch {
      setOnline(false);
    }
  }, []);

  const refreshProjects = useCallback(async () => {
    try {
      const res = await apiGet<{ projects?: ProjectInfo[] }>("/api/projects");
      setProjects(res.projects || []);
    } catch {}
  }, []);

  const refreshWorkflows = useCallback(async () => {
    try {
      const res = await apiGet<{ workflows?: WorkflowInfo[] }>("/api/workflows");
      setWorkflows(res.workflows || []);
    } catch {}
  }, []);

  const refreshRunners = useCallback(async () => {
    try {
      const res = await apiGet<{ runners?: RunnerInfo[] }>("/api/runners");
      setRunners(res.runners || []);
    } catch {}
  }, []);

  const refreshIac = useCallback(async () => {
    try {
      const res = await apiGet<VmIacDiffResponse>("/api/vms/iac/diff");
      setIacDiff(res);
    } catch {}
  }, []);

  const refreshEnvs = useCallback(async (prof?: EnvProfile) => {
    const p = prof || envProfile;
    const seq = ++envReqSeq.current;
    setEnvLoading(true);
    try {
      const qs = p && p !== "default" ? `?profile=${encodeURIComponent(p)}` : "";
      const res = await apiGet<EnvProbeResponse>(`/api/envs${qs}`);
      if (seq === envReqSeq.current) setEnvs(res);
    } catch {
    } finally {
      if (seq === envReqSeq.current) setEnvLoading(false);
    }
  }, [envProfile]);

  const refreshArtifacts = useCallback(async () => {
    try {
      const res = await apiGet<{ artifacts?: ArtifactInfo[] }>("/api/artifacts");
      setArtifacts(res.artifacts || []);
    } catch {}
  }, []);

  const refreshCache = useCallback(async (deep = false) => {
    setCacheLoading(true);
    try {
      const res = await apiGet<CacheResponse>(`/api/cache?deep=${deep ? "1" : "0"}`);
      setCache(res);
    } catch {
    } finally {
      setCacheLoading(false);
    }
  }, []);

  const refreshDev = useCallback(async () => {
    try {
      const d = await apiGet<ViewSnapshot>(`/api/v1alpha1/view?after=${devLastSeq.current}`);
      setDevOnline(true);
      setDevSnap(d);
      if (d.logs && d.logs.length > 0) {
        const nextSeq = d.logs[d.logs.length - 1].seq;
        if (nextSeq > devLastSeq.current) {
          devLastSeq.current = nextSeq;
          setDevLogs((prev) => {
            const seen = new Set(prev.map((x) => x.seq));
            const fresh = d.logs!.filter((x) => !seen.has(x.seq));
            if (fresh.length === 0) return prev;
            const merged = prev.concat(fresh);
            return merged.length > 5000 ? merged.slice(-5000) : merged;
          });
        }
      }
    } catch {
      setDevOnline(false);
    }
  }, []);

  const refreshDiffBadge = useCallback(async () => {
    try {
      const qs = diffProject
        ? `?project=${encodeURIComponent(diffProject)}`
        : diffDir
          ? `?dir=${encodeURIComponent(diffDir)}`
          : "";
      const res = await apiGet<{ isGitRepo?: boolean; summary?: { totalFiles?: number } }>(`/api/diff/status${qs}`);
      setDiffChangeCount(res.isGitRepo ? res.summary?.totalFiles || 0 : 0);
    } catch {}
  }, [diffProject, diffDir]);

  const clearDevLogs = useCallback(() => {
    setDevLogs([]);
  }, []);

  useEffect(() => {
    void refreshCore();
    void refreshProjects();
    void refreshDev();
    void refreshDiffBadge();
    const coreTimer = window.setInterval(() => {
      if (!document.hidden) void refreshCore();
    }, 3000);
    const diffTimer = window.setInterval(() => {
      if (!document.hidden) void refreshDiffBadge();
    }, 6000);
    return () => {
      window.clearInterval(coreTimer);
      window.clearInterval(diffTimer);
    };
  }, [refreshCore, refreshProjects, refreshDev, refreshDiffBadge]);

  const devResourceCount = (devSnap.resources || []).length;
  useEffect(() => {
    if (view !== "dev" && devResourceCount === 0) return;
    if (view === "dev") void refreshDev();
    const timer = window.setInterval(() => {
      if (!document.hidden) void refreshDev();
    }, 1000);
    return () => window.clearInterval(timer);
  }, [view, devResourceCount, refreshDev]);

  useEffect(() => {
    if (view === "projects") void refreshProjects();
    else if (view === "workflows") void refreshWorkflows();
    else if (view === "runners") void refreshRunners();
    else if (view === "vms") void refreshIac();
    else if (view === "envs") void refreshEnvs();
    else if (view === "artifacts") void refreshArtifacts();
    else if (view === "cache" && !cache) void refreshCache(false);
    else if (view === "changes") void refreshDiffBadge();
  }, [view, cache, refreshProjects, refreshWorkflows, refreshRunners, refreshIac, refreshEnvs, refreshArtifacts, refreshCache, refreshDiffBadge]);

  // Global keyboard shortcuts (Cmd+K, ?, Escape)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement | null)?.tagName || "";
      const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setCmdkQ("");
        setCmdkIdx(0);
        setModal((m) => (m === "cmdk" ? "" : "cmdk"));
      } else if (!typing && e.key === "?") {
        e.preventDefault();
        setModal((m) => (m === "keys" ? "" : "keys"));
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const runningCount = overview?.stats.running || 0;
  const activeVmCount = vms.filter((v) => v.state === "ready" || v.state === "busy" || v.state === "starting").length;
  const devSidebarResources = useMemo(() => (devSnap.resources || []).filter(inSidebar), [devSnap.resources]);
  const devOkCount = useMemo(() => devSidebarResources.filter((r) => resState(r) === "ok").length, [devSidebarResources]);
  const devErrCount = useMemo(() => devSidebarResources.filter((r) => resState(r) === "error").length, [devSidebarResources]);

  const navGroups: KenseNavGroup[] = useMemo(
    () => [
      {
        id: "develop",
        label: t("开发与审阅", "Develop & Review"),
        items: [
          {
            key: "dev",
            label: t("开发运行", "Dev Workspace"),
            icon: <KenseIcons.terminal size={16} />,
            dataTab: "dev",
            badge:
              devSidebarResources.length > 0 ? (
                <Badge variant="solid" size="sm" status={devErrCount > 0 ? "danger" : devOkCount === devSidebarResources.length ? "success" : "warning"}>
                  {devOkCount}/{devSidebarResources.length}
                </Badge>
              ) : undefined,
          },
          {
            key: "changes",
            label: t("代码变更", "Changes"),
            icon: <KenseIcons.gitPr size={16} />,
            dataTab: "changes",
            badge: diffChangeCount > 0 ? <Badge variant="solid" size="sm" color="gray">{diffChangeCount}</Badge> : undefined,
          },
          { key: "overview", label: t("总览", "Overview"), icon: <KenseIcons.dashboard size={16} />, dataTab: "overview" },
        ],
      },
      {
        id: "workspace",
        label: t("构建与流水线", "Build & Pipelines"),
        items: [
          { key: "projects", label: t("项目", "Projects"), icon: <KenseIcons.folder size={16} />, dataTab: "projects" },
          { key: "workflows", label: t("工作流", "Workflows"), icon: <KenseIcons.workflow size={16} />, dataTab: "workflows" },
          {
            key: "builds",
            label: t("构建中心", "Build Center"),
            icon: <KenseIcons.layers size={16} />,
            dataTab: "builds",
            badge: runningCount > 0 ? <Badge variant="solid" size="sm" status="warning">{runningCount}</Badge> : undefined,
          },
          { key: "detail", label: t("任务详情", "Task Detail"), icon: <KenseIcons.gitBranch size={16} />, dataTab: "detail" },
        ],
      },
      {
        id: "infra",
        label: t("本机虚拟化基础设施", "Local Infrastructure"),
        items: [
          { key: "runners", label: t("构建节点", "Runners"), icon: <KenseIcons.server size={16} />, dataTab: "runners" },
          {
            key: "vms",
            label: t("虚拟机", "QEMU VMs"),
            icon: <KenseIcons.container size={16} />,
            dataTab: "vms",
            badge: vms.length > 0 ? <Badge variant="solid" size="sm" color="gray">{activeVmCount}/{vms.length}</Badge> : undefined,
          },
          { key: "envs", label: t("构建环境", "Environments"), icon: <KenseIcons.activity size={16} />, dataTab: "envs" },
        ],
      },
      {
        id: "delivery",
        label: t("产物与发布", "Delivery & System"),
        items: [
          { key: "artifacts", label: t("构建产物", "Artifacts"), icon: <KenseIcons.package size={16} />, dataTab: "artifacts" },
          { key: "releases", label: t("发布管理", "Releases"), icon: <KenseIcons.rocket size={16} />, dataTab: "releases" },
          { key: "cache", label: t("缓存管理", "Cache"), icon: <KenseIcons.database size={16} />, dataTab: "cache" },
          { key: "settings", label: t("设置", "Settings"), icon: <KenseIcons.settings size={16} />, dataTab: "settings" },
        ],
      },
    ],
    [t, runningCount, vms.length, activeVmCount, devSidebarResources.length, devOkCount, devErrCount, diffChangeCount],
  );

  const cmdkItems = useMemo(() => {
    const base: Array<{ id: string; label: string; hint: string; action: () => void }> = [
      { id: "v-dev", label: t("跳转到：开发运行 Dev Workspace (kact up)", "Go to: Dev Workspace (kact up)"), hint: "dev", action: () => setView("dev") },
      { id: "v-changes", label: t("跳转到：代码变更 DiffCode", "Go to: Code Changes (Diff)"), hint: "diff", action: () => setView("changes") },
      { id: "v-overview", label: t("跳转到：概览 Dashboard", "Go to: Dashboard"), hint: "view", action: () => setView("overview") },
      { id: "v-builds", label: t("跳转到：跨平台构建中心 (6 架构)", "Go to: Cross-Platform Build Center"), hint: "view", action: () => setView("builds") },
      { id: "v-detail", label: t("跳转到：构建任务详情 & DAG", "Go to: Build Task Detail & DAG"), hint: "view", action: () => setView("detail") },
      { id: "v-projects", label: t("跳转到：项目 Projects", "Go to: Projects"), hint: "view", action: () => setView("projects") },
      { id: "v-workflows", label: t("跳转到：工作流 Workflows", "Go to: Workflows"), hint: "view", action: () => setView("workflows") },
      { id: "v-runners", label: t("跳转到：构建节点 Runners", "Go to: Runners"), hint: "view", action: () => setView("runners") },
      { id: "v-vms", label: t("跳转到：QEMU 虚拟机管理", "Go to: QEMU Virtual Machines"), hint: "view", action: () => setView("vms") },
      { id: "v-envs", label: t("跳转到：构建环境 Environments", "Go to: Environments"), hint: "view", action: () => setView("envs") },
      { id: "v-artifacts", label: t("跳转到：构建产物 Artifacts", "Go to: Artifacts"), hint: "view", action: () => setView("artifacts") },
      { id: "v-releases", label: t("跳转到：发布管理 Releases", "Go to: Releases"), hint: "view", action: () => setView("releases") },
      { id: "v-cache", label: t("跳转到：缓存管理 Cache", "Go to: Cache"), hint: "view", action: () => setView("cache") },
      { id: "v-settings", label: t("跳转到：设置 Settings", "Go to: Settings"), hint: "view", action: () => setView("settings") },
      { id: "a-create-vm", label: t("操作：启动 9 步虚拟机创建向导", "Action: Launch 9-Step VM Wizard"), hint: "vm", action: () => { setView("vms"); setVmDialog({ type: "create" }); } },
      { id: "a-import-vm", label: t("操作：导入已有 QEMU 虚拟机目录", "Action: Import Existing QEMU VMs"), hint: "vm", action: () => { setView("vms"); setVmDialog({ type: "import" }); } },
      { id: "a-init-win", label: t("操作：Windows 11 合规向导 (local-licensed-iso)", "Action: Windows 11 Compliance Wizard"), hint: "vm", action: () => { setView("vms"); setVmDialog({ type: "initWindows" }); } },
      { id: "a-verify-pe", label: t("操作：Windows PE 轻量交叉预检 (Tier-1)", "Action: Tier-1 Windows PE Pre-Check"), hint: "pe", action: () => { setView("vms"); setVmDialog({ type: "verifyWinPe" }); } },
      { id: "a-vm-gc", label: t("操作：清理孤儿 VM 模板盘 (vm gc)", "Action: Reclaim Orphan VM Templates (GC)"), hint: "vm", action: () => { setView("vms"); setVmDialog({ type: "gc" }); } },
      { id: "a-env-rust", label: t("操作：探测 Rust / Tauri 交叉编译工具链", "Action: Probe Rust / Tauri Cross Toolchain"), hint: "env", action: () => { setEnvProfile("tauri-cross"); setView("envs"); } },
      { id: "a-theme", label: t("操作：切换浅色 / 深色主题", "Action: Toggle Light / Dark Theme"), hint: "ui", action: toggleTheme },
      { id: "a-lang", label: t("操作：切换中文 / English", "Action: Toggle Chinese / English"), hint: "ui", action: toggleLocale },
    ];
    const q = cmdkQ.trim().toLowerCase();
    return q ? base.filter((x) => x.label.toLowerCase().includes(q) || x.hint.includes(q)) : base;
  }, [t, cmdkQ, toggleTheme, toggleLocale]);

  const ramPct = host && host.totalRamMb > 0 ? Math.min(100, Math.round((host.usedRamMb * 100) / host.totalRamMb)) : 0;
  const pressureLvl = host?.vmPressureLevel || 1;
  const pressureTag = pressureLvl >= 4 ? "CRIT" : pressureLvl === 2 ? "WARN" : "OK";

  return (
    <div id="build-console-shell">
      <KenseAppShell
        appName="KAct"
        sidebarWidth="220px"
        sidebarPersistenceKey="kact-build-sidebar"
        navGroups={navGroups}
        activeNavKey={view}
        onSelectNav={(k) => setView(k as ViewId)}
        collapseLabel={t("收起菜单", "Collapse")}
        expandLabel={t("展开菜单", "Expand")}
        navAriaLabel={t("KAct 统一工作台导航", "KAct Unified Workbench Navigation")}
        headerStart={
          <div className="flex items-center gap-2.5 flex-wrap">
            <div className="mode-switch" role="tablist" aria-label={t("KAct 统一工作台主视图", "KAct Unified Dashboard Primary Views")}>
              <button
                type="button"
                role="tab"
                aria-selected={view === "dev"}
                data-primary-mode="dev"
                className={`mode-switch-btn${view === "dev" ? " active" : ""}`}
                onClick={() => setView("dev")}
              >
                <KenseIcons.terminal size={13} />
                <span>{t("开发运行", "Dev")}</span>
                {devSidebarResources.length > 0 && (
                  <span className="mode-switch-cnt">{devOkCount}/{devSidebarResources.length}</span>
                )}
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={view === "changes"}
                data-primary-mode="changes"
                className={`mode-switch-btn${view === "changes" ? " active" : ""}`}
                onClick={() => setView("changes")}
              >
                <KenseIcons.gitPr size={13} />
                <span>{t("代码变更", "Diff")}</span>
                {diffChangeCount > 0 && <span className="mode-switch-cnt">{diffChangeCount}</span>}
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={view !== "dev" && view !== "changes"}
                data-primary-mode="build"
                className={`mode-switch-btn${view !== "dev" && view !== "changes" ? " active" : ""}`}
                onClick={() => setView(view === "dev" || view === "changes" ? "overview" : view)}
              >
                <KenseIcons.layers size={13} />
                <span>{t("构建与系统", "Build")}</span>
                {runningCount > 0 && <span className="mode-switch-cnt">{runningCount}</span>}
              </button>
            </div>
            <div
              className="ready-pill"
              title={
                host
                  ? t(
                      `硬占用 ${(host.usedRamMb / 1024).toFixed(1)}G · 可回收缓存 ${((host.reclaimableRamMb || 0) / 1024).toFixed(1)}G · 可用 ${((host.availableRamMb || 0) / 1024).toFixed(1)}G · 压力等级 ${pressureTag}`,
                      `Used ${(host.usedRamMb / 1024).toFixed(1)}G · Reclaimable ${((host.reclaimableRamMb || 0) / 1024).toFixed(1)}G · Available ${((host.availableRamMb || 0) / 1024).toFixed(1)}G · Pressure ${pressureTag}`,
                    )
                  : t("宿主机内存与 QEMU 进程状态", "Host RAM & QEMU VM telemetry")
              }
            >
              <span className={`conn-dot${!online ? " offline" : pressureLvl >= 2 || ramPct > 85 ? " warn" : ""}`} />
              <span className="meter-track">
                <span className={`meter-fill${pressureLvl >= 4 || ramPct > 85 ? " danger" : pressureLvl === 2 || ramPct > 70 ? " warn" : ""}`} style={{ width: `${ramPct}%` }} />
              </span>
              <span>
                {host ? `${(host.usedRamMb / 1024).toFixed(1)}/${Math.round(host.totalRamMb / 1024)}G` : "—"} · VM {activeVmCount}/{vms.length}
              </span>
            </div>
          </div>
        }
        headerActions={
          <div className="flex items-center gap-1.5">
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
            <Button variant="ghost" size="sm" leadingIcon={KenseIcons.globe} onClick={toggleLocale}>
              {en ? "中文" : "EN"}
            </Button>
            <Button variant="ghost" size="sm" leadingIcon={dark ? KenseIcons.sun : KenseIcons.moon} onClick={toggleTheme}>
              {dark ? t("浅色", "Light") : t("深色", "Dark")}
            </Button>
          </div>
        }
      >
        {!online && (
          <div className="mb-4">
            <Alert status="danger">
              <AlertIcon><KenseIcons.alert /></AlertIcon>
              <AlertTitle>{t("KAct 本地控制面连接已断开，正在自动重连…", "KAct local control plane disconnected — retrying…")}</AlertTitle>
              <AlertAction>
                <Button variant="tertiary" size="xs" onClick={() => void refreshCore()}>{t("立即重试", "Retry")}</Button>
              </AlertAction>
            </Alert>
          </div>
        )}

        {view === "dev" && (
          <DevWorkspaceView
            snap={devSnap}
            logs={devLogs}
            online={devOnline}
            diffChangeCount={diffChangeCount}
            onRefresh={() => void refreshDev()}
            onClearLogs={clearDevLogs}
            onNavigate={setView}
            toast={toast}
            t={t}
          />
        )}

        {view === "overview" && (
          <DashboardView
            overview={overview}
            host={host}
            vms={vms}
            onNavigate={setView}
            onOpenRun={(id) => {
              setActiveRunId(id);
              setView("detail");
            }}
            onOpenCreateVm={() => {
              setView("vms");
              setVmDialog({ type: "create" });
            }}
            t={t}
          />
        )}

        {view === "changes" && (
          <DiffView
            projects={projects}
            initialProject={diffProject}
            initialDir={diffDir}
            en={en}
            toast={toast}
            t={t}
          />
        )}

        {view === "builds" && (
          <BuildCenterView
            projects={projects}
            vms={vms}
            host={host}
            overview={overview}
            prefillProject={prefillProject}
            prefillTargets={prefillTargets}
            onRunStarted={(id) => {
              setActiveRunId(id);
              void refreshCore();
              setView("detail");
            }}
            onOpenRun={(id) => {
              setActiveRunId(id);
              setView("detail");
            }}
            toast={toast}
            t={t}
          />
        )}

        {view === "detail" && (
          <BuildDetailView
            runId={activeRunId}
            ramHistory={ramHistory}
            onBack={() => setView("builds")}
            onSelectRun={(id) => setActiveRunId(id)}
            toast={toast}
            t={t}
          />
        )}

        {view === "projects" && (
          <ProjectsView
            projects={projects}
            onRefresh={() => void refreshProjects()}
            onBuildProject={(name) => {
              setPrefillProject(name);
              setPrefillTargets(undefined);
              setView("builds");
            }}
            onInspectDiff={(name) => {
              setDiffProject(name);
              setDiffDir(undefined);
              setView("changes");
            }}
            toast={toast}
            t={t}
          />
        )}

        {view === "workflows" && (
          <WorkflowsView
            workflows={workflows}
            onRefresh={() => void refreshWorkflows()}
            onRunProject={(project) => {
              setPrefillProject(project);
              setView("builds");
            }}
            toast={toast}
            t={t}
          />
        )}

        {view === "runners" && <RunnersView runners={runners} onRefresh={() => void refreshRunners()} t={t} />}

        {view === "vms" && (
          <VmsView
            vms={vms}
            ejectSafe={ejectSafe}
            iacDiff={iacDiff}
            onOpenDialog={setVmDialog}
            onRefresh={() => void refreshCore()}
            onRefreshIac={() => void refreshIac()}
            toast={toast}
            t={t}
          />
        )}

        {view === "envs" && (
          <EnvsView
            envs={envs}
            profile={envProfile}
            loading={envLoading}
            onChangeProfile={(p) => setEnvProfile(p)}
            onRefresh={() => void refreshEnvs(envProfile)}
            t={t}
          />
        )}

        {view === "artifacts" && (
          <ArtifactsView
            artifacts={artifacts}
            onRefresh={() => void refreshArtifacts()}
            onVerifyPe={(artifactPath) => setVmDialog({ type: "verifyWinPe", artifactPath })}
            toast={toast}
            t={t}
          />
        )}

        {view === "releases" && (
          <ReleasesView
            onBackfillTarget={(project, targetId) => {
              setPrefillProject(project);
              setPrefillTargets([targetId]);
              setView("builds");
              toast(t(`已为 ${project} 预选补发目标：${targetId}`, `Pre-selected backfill target ${targetId} for ${project}`));
            }}
            toast={toast}
            t={t}
          />
        )}

        {view === "cache" && (
          <CacheView cache={cache} loading={cacheLoading} onScan={(deep) => void refreshCache(deep)} t={t} />
        )}

        {view === "settings" && (
          <SettingsView
            host={host}
            dark={dark}
            en={en}
            onToggleTheme={toggleTheme}
            onToggleLocale={toggleLocale}
            onOpenShortcuts={() => setModal("keys")}
            t={t}
          />
        )}
      </KenseAppShell>

      <VmDialogs
        dialog={vmDialog}
        vms={vms}
        onClose={() => setVmDialog({ type: "" })}
        onRefresh={() => {
          void refreshCore();
          void refreshIac();
        }}
        toast={toast}
        t={t}
      />

      {/* Command Palette (⌘K) */}
      <Dialog open={modal === "cmdk"} onOpenChange={(o) => !o && setModal("")}>
        <DialogContent size="lg" className="cmdk-dialog p-0 overflow-hidden" aria-label={t("快速命令面板", "Command Palette")}>
          <DialogTitle className="sr-only">{t("快速命令面板", "Command Palette")}</DialogTitle>
          <div className="cmdk-bar">
            <KenseIcons.search size={16} className="text-fg-subtle flex-none" />
            <input
              autoFocus
              className="cmdk-input"
              placeholder={t("搜索页面、虚拟机或操作…", "Jump to view, VM, or action…")}
              value={cmdkQ}
              onChange={(e) => {
                setCmdkQ(e.target.value);
                setCmdkIdx(0);
              }}
              onKeyDown={(e) => {
                if (e.key === "ArrowDown") {
                  e.preventDefault();
                  setCmdkIdx((i) => Math.min(cmdkItems.length - 1, i + 1));
                } else if (e.key === "ArrowUp") {
                  e.preventDefault();
                  setCmdkIdx((i) => Math.max(0, i - 1));
                } else if (e.key === "Enter" && cmdkItems[cmdkIdx]) {
                  e.preventDefault();
                  cmdkItems[cmdkIdx].action();
                  setModal("");
                }
              }}
            />
            <span className="kbd">ESC</span>
          </div>
          <div className="cmdk-list">
            {cmdkItems.length === 0 ? (
              <div className="py-8 text-center text-label text-fg-subtle">{t("无匹配命令", "No matching commands")}</div>
            ) : (
              cmdkItems.map((item, idx) => (
                <button
                  key={item.id}
                  type="button"
                  className={`cmdk-item${idx === cmdkIdx ? " active" : ""}`}
                  onMouseEnter={() => setCmdkIdx(idx)}
                  onClick={() => {
                    item.action();
                    setModal("");
                  }}
                >
                  <span>{item.label}</span>
                  <span className="font-mono text-label text-fg-subtle">{item.hint}</span>
                </button>
              ))
            )}
          </div>
          <div className="cmdk-foot">
            <span>↑↓ {t("选择", "Select")} · ↵ {t("执行", "Run")} · ESC {t("关闭", "Close")}</span>
            <span className="font-mono">{cmdkItems.length}</span>
          </div>
        </DialogContent>
      </Dialog>

      {/* Shortcuts Dialog */}
      <Dialog open={modal === "keys"} onOpenChange={(o) => !o && setModal("")}>
        <DialogContent className="max-w-md" aria-label={t("键盘快捷键", "Keyboard Shortcuts")}>
          <DialogHeader>
            <DialogTitle>{t("键盘快捷键", "Keyboard Shortcuts")}</DialogTitle>
          </DialogHeader>
          <div className="flex flex-col gap-2 text-label">
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("打开快速命令面板", "Open Command Palette")}</span>
              <span className="kbd">⌘K / Ctrl+K</span>
            </div>
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("查看快捷键帮助", "Show Keyboard Shortcuts")}</span>
              <span className="kbd">?</span>
            </div>
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("代码变更：上 / 下一个 Hunk", "Changes: Previous / Next Hunk")}</span>
              <span className="kbd">[ / ] · ⇧F7 / F7</span>
            </div>
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("代码变更：文件内查找 / 全文搜索", "Changes: Find in File / Global Search")}</span>
              <span className="kbd">⌘F · ⌘⇧F</span>
            </div>
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("代码变更：切换分栏 / 统一视图", "Changes: Toggle Split / Unified")}</span>
              <span className="kbd">⌥V</span>
            </div>
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("代码变更：上 / 下一个文件", "Changes: Previous / Next File")}</span>
              <span className="kbd">Alt+↑ / ↓</span>
            </div>
            <div className="flex items-center justify-between py-1.5 border-b border-border-subtle">
              <span>{t("代码变更：提交已暂存更改（提交框内）", "Changes: Commit Staged (in message box)")}</span>
              <span className="kbd">⌘↵</span>
            </div>
            <div className="flex items-center justify-between py-1.5">
              <span>{t("关闭当前弹窗", "Close Active Dialog")}</span>
              <span className="kbd">ESC</span>
            </div>
          </div>
          <DialogFooter>
            <Button variant="primary" onClick={() => setModal("")}>{t("知道了", "Got it")}</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {toastMsg && (
        <div className="kact-toast" role="status" aria-live="polite">
          {toastMsg.tone === "warn" ? <KenseIcons.alert size={15} /> : <KenseIcons.checkCircle size={15} />}
          <span>{toastMsg.msg}</span>
        </div>
      )}
    </div>
  );
}

const rootEl = document.getElementById("root");
if (rootEl) {
  createRoot(rootEl).render(<BuildConsoleApp />);
}
