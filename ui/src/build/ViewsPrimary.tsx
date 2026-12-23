import { useEffect, useMemo, useState } from "react";
import {
  Alert,
  AlertIcon,
  AlertTitle,
  Badge,
  Button,
  Card,
  CardAction,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  Input,
  KenseIcons,
  KensePageHeader,
  MetricCard,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  Switch,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@kense/ui";
import {
  apiGet,
  apiPost,
  fmtDur,
  hlJson,
  hlYaml,
  OsGlyph,
  statusLabel,
  statusToBadge,
  TARGETS,
  type HostTelemetry,
  type OverviewData,
  type ProjectInfo,
  type QemuVm,
  type ViewId,
  type WorkflowInfo,
} from "./types";

/* ---- Page 1: Dashboard Overview ---- */
interface DashboardViewProps {
  overview: OverviewData | null;
  host: HostTelemetry | null;
  vms: QemuVm[];
  onNavigate: (v: ViewId) => void;
  onOpenRun: (id: number) => void;
  onOpenCreateVm: () => void;
  t: (zh: string, en: string) => string;
}

export function DashboardView({ overview, host, vms, onNavigate, onOpenRun, onOpenCreateVm, t }: DashboardViewProps) {
  const stats = overview?.stats || { running: 0, succeeded: 0, failed: 0, totalRuns: 0, vms: 0, projects: 0 };
  const runs = overview?.runs || [];
  const releases = overview?.releases || [];

  const successRate = stats.totalRuns > 0 ? Math.round((stats.succeeded * 100) / stats.totalRuns) : 100;
  const avgDurMs = useMemo(() => {
    const done = runs.filter((r) => r.finishedAtMs > r.startedAtMs);
    if (!done.length) return 0;
    return Math.round(done.reduce((acc, r) => acc + (r.finishedAtMs - r.startedAtMs), 0) / done.length);
  }, [runs]);

  const activeVms = vms.filter((v) => v.state === "ready" || v.state === "busy" || v.state === "starting").length;
  const ramUsedGb = host ? (host.usedRamMb / 1024).toFixed(1) : "—";
  const ramTotalGb = host ? Math.round(host.totalRamMb / 1024) : 32;

  return (
    <div className="flex flex-col gap-5">
      <KensePageHeader
        title={t("本地跨平台构建概览", "Local Cross-Platform Build Overview")}
        description={t(
          "单台 Apple Silicon 宿主机统一编排 6 种目标架构构建、QEMU 虚拟机调度与 GitHub Releases 发布门禁。",
          "Orchestrate 6 target architectures, local QEMU VM scheduling, and two-phase GitHub Releases from one Apple Silicon Mac.",
        )}
        extra={
          <div className="flex items-center gap-2 flex-wrap">
            <Button variant="primary" size="sm" leadingIcon={KenseIcons.play} onClick={() => onNavigate("builds")}>
              {t("新建跨平台构建", "New Cross Build")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.workflow} onClick={() => onNavigate("workflows")}>
              {t("运行工作流", "Workflows")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.add} onClick={onOpenCreateVm}>
              {t("创建虚拟机", "Create VM")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.rocket} onClick={() => onNavigate("releases")}>
              {t("发布版本", "Releases")}
            </Button>
          </div>
        }
      />

      <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
        <MetricCard
          label={t("运行中 / 总任务", "Running / Total Runs")}
          value={stats.running}
          unit={`/ ${stats.totalRuns}`}
          tone={stats.running > 0 ? "warning" : "default"}
          meta={t(`失败 ${stats.failed} 次`, `${stats.failed} failed`)}
          leading={<KenseIcons.activity size={16} />}
          onClick={() => onNavigate("builds")}
        />
        <MetricCard
          label={t("构建成功率", "Success Rate")}
          value={`${successRate}%`}
          tone={successRate >= 80 ? "positive" : "warning"}
          meta={t(`平均耗时 ${fmtDur(avgDurMs)}`, `Avg duration ${fmtDur(avgDurMs)}`)}
          leading={<KenseIcons.checkCircle size={16} />}
          onClick={() => onNavigate("builds")}
        />
        <MetricCard
          label={t("活跃 Runner 与虚拟机", "Active Runners & VMs")}
          value={1 + activeVms}
          unit={`/ ${1 + vms.length}`}
          tone={activeVms > 0 ? "positive" : "default"}
          meta={t(`本机原生 + ${vms.length} 台 QEMU VM`, `Native + ${vms.length} QEMU VMs`)}
          leading={<KenseIcons.server size={16} />}
          onClick={() => onNavigate("vms")}
        />
        <MetricCard
          label={t("宿主机内存 / 可回收缓存", "Host RAM / Reclaimable")}
          value={`${ramUsedGb}`}
          unit={`/ ${ramTotalGb}G`}
          tone={
            host && ((host.vmPressureLevel || 1) >= 4 || host.swapUsedMb >= (host.policy?.swapPauseMb || 4096))
              ? "critical"
              : host && (host.vmPressureLevel || 1) === 2
                ? "warning"
                : "default"
          }
          meta={
            host
              ? `${t("可回收", "Reclaim")} ${((host.reclaimableRamMb || 0) / 1024).toFixed(1)}G · Swap ${(host.swapUsedMb / 1024).toFixed(1)}G · ${host.vmPressureLevel === 4 ? "CRIT" : host.vmPressureLevel === 2 ? "WARN" : "NORMAL"}`
              : t("采样中…", "Sampling…")
          }
          leading={<KenseIcons.layers size={16} />}
          onClick={() => onNavigate("settings")}
        />
      </div>

      <div className="grid grid-cols-1 lg:grid-cols-3 gap-4">
        {/* Recent Build Runs */}
        <Card className="lg:col-span-2 border border-border rounded-xl overflow-hidden bg-surface-floating">
          <CardHeader className="border-b border-border-subtle px-4 py-3">
            <div>
              <CardTitle className="text-body font-semibold">{t("最近构建记录", "Recent Build Runs")}</CardTitle>
              <CardDescription className="text-label">{t("点击任意记录查看跨平台 DAG 与实时日志", "Click any run to inspect DAG and live SSE logs")}</CardDescription>
            </div>
            <CardAction>
              <Button variant="ghost" size="sm" onClick={() => onNavigate("builds")}>{t("全部", "All")}</Button>
            </CardAction>
          </CardHeader>
          <CardContent className="p-0">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>#</TableHead>
                  <TableHead>{t("项目 / 版本", "Project / Version")}</TableHead>
                  <TableHead>{t("目标架构", "Targets")}</TableHead>
                  <TableHead>{t("状态", "Status")}</TableHead>
                  <TableHead>{t("耗时", "Duration")}</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {runs.length === 0 ? (
                  <TableRow>
                    <TableCell colSpan={5} className="text-center py-8 text-fg-subtle">
                      {t("尚无构建记录，前往构建中心一键启动 6 架构构建", "No runs yet — launch a 6-arch build from Build Center")}
                    </TableCell>
                  </TableRow>
                ) : (
                  runs.slice(0, 6).map((r, idx) => (
                    <TableRow key={r.id} index={idx} className="cursor-pointer" onClick={() => onOpenRun(r.id)}>
                      <TableCell className="font-mono text-label">#{r.id}</TableCell>
                      <TableCell>
                        <div className="font-medium">{r.project}</div>
                        <div className="font-mono text-label text-fg-subtle">{r.version} · {r.gitRef}</div>
                      </TableCell>
                      <TableCell className="font-mono text-label max-w-[200px] truncate" title={r.targets}>
                        {r.targets.split(",").map((x) => x.trim()).filter(Boolean).join(", ")}
                      </TableCell>
                      <TableCell>
                        <Badge variant="dot" size="sm" status={statusToBadge(r.status)}>{statusLabel(r.status, t)}</Badge>
                      </TableCell>
                      <TableCell className="font-mono text-label text-fg-subtle">
                        {fmtDur(r.finishedAtMs > r.startedAtMs ? r.finishedAtMs - r.startedAtMs : 0)}
                      </TableCell>
                    </TableRow>
                  ))
                )}
              </TableBody>
            </Table>
          </CardContent>
        </Card>

        {/* 6-Arch Fleet & Releases */}
        <div className="flex flex-col gap-4">
          <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
            <CardHeader className="border-b border-border-subtle px-4 py-3">
              <CardTitle className="text-body font-semibold">{t("6 架构目标就绪状态", "6-Arch Fleet Readiness")}</CardTitle>
            </CardHeader>
            <CardContent className="p-3 flex flex-col gap-1.5">
              {TARGETS.map((tg) => {
                const vm = tg.vmHint ? vms.find((v) => v.name.includes(tg.vmHint!) || (v.os === tg.os && v.arch === tg.arch.toLowerCase())) : undefined;
                const badgeStatus = tg.os === "macos" ? "success" : vm ? statusToBadge(vm.state) : "neutral";
                return (
                  <div key={tg.id} className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-lg bg-surface-base border border-border-subtle">
                    <div className="flex items-center gap-2 min-w-0">
                      <OsGlyph os={tg.os} size={15} />
                      <span className="text-label font-medium whitespace-nowrap">{t(tg.titleZh, tg.titleEn)}</span>
                    </div>
                    <Badge variant="dot" size="sm" status={badgeStatus} className="flex-none">
                      {tg.os === "macos" ? tg.accel : vm ? statusLabel(vm.state, t) : t("待导入", "Missing")}
                    </Badge>
                  </div>
                );
              })}
            </CardContent>
          </Card>

          <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
            <CardHeader className="border-b border-border-subtle px-4 py-3">
              <CardTitle className="text-body font-semibold">{t("最近发布", "Recent Releases")}</CardTitle>
              <CardAction>
                <Button variant="ghost" size="xs" onClick={() => onNavigate("releases")}>{t("管理", "Manage")}</Button>
              </CardAction>
            </CardHeader>
            <CardContent className="p-3 flex flex-col gap-2">
              {releases.length === 0 ? (
                <div className="text-label text-fg-subtle py-2">
                  {t("参考基线：KStudio v0.3.32（可在发布管理页实时探测）", "Reference: KStudio v0.3.32 (probe live in Releases)")}
                </div>
              ) : (
                releases.slice(0, 4).map((rel) => (
                  <div key={`${rel.project}-${rel.tag}`} className="flex items-center justify-between text-label">
                    <span className="font-medium">{rel.project} <span className="font-mono text-fg-subtle">{rel.tag}</span></span>
                    <Badge variant="dot" size="sm" status={statusToBadge(rel.status)}>{rel.status}</Badge>
                  </div>
                ))
              )}
            </CardContent>
          </Card>
        </div>
      </div>
    </div>
  );
}

/* ---- Page 2: Cross-Platform Build Center ---- */
interface BuildCenterViewProps {
  projects: ProjectInfo[];
  vms: QemuVm[];
  host: HostTelemetry | null;
  overview: OverviewData | null;
  prefillProject?: string;
  prefillTargets?: string[];
  onRunStarted: (runId: number) => void;
  onOpenRun: (runId: number) => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}

export function BuildCenterView({
  projects,
  vms,
  host,
  overview,
  prefillProject,
  prefillTargets,
  onRunStarted,
  onOpenRun,
  toast,
  t,
}: BuildCenterViewProps) {
  const [project, setProject] = useState(prefillProject || projects[0]?.name || "kstudio");
  const [gitRef, setGitRef] = useState("main");
  const [version, setVersion] = useState("0.3.33-dev");
  const [mode, setMode] = useState("candidate");
  const [concurrency, setConcurrency] = useState("2");
  const [runTests, setRunTests] = useState(true);
  const [codeSign, setCodeSign] = useState(false);
  const [autoRelease, setAutoRelease] = useState(false);
  const [dryRun, setDryRun] = useState(true);
  const [selected, setSelected] = useState<string[]>(
    prefillTargets && prefillTargets.length > 0 ? prefillTargets : TARGETS.map((x) => x.id),
  );
  const [submitting, setSubmitting] = useState(false);

  useEffect(() => {
    if (prefillProject) setProject(prefillProject);
  }, [prefillProject]);

  useEffect(() => {
    if (prefillTargets && prefillTargets.length > 0) setSelected(prefillTargets);
  }, [prefillTargets]);

  const toggleTarget = (id: string) => {
    setSelected((prev) => (prev.includes(id) ? prev.filter((x) => x !== id) : [...prev, id]));
  };

  const totalRamMb = host?.totalRamMb || 32768;
  const hostUsedMb = host?.usedRamMb || 10240;
  const reserveRamMb = host?.policy?.reserveHostRamMb || 7168;
  const reclaimableMb = host?.reclaimableRamMb || 0;
  const maxGuestMb = host?.policy?.maxGuestRamMb || 13312;
  const concNum = Math.max(1, Number(concurrency) || 2);

  // Estimate peak guest RAM for selected QEMU targets given concurrency
  const selectedVmRams = selected
    .map((id) => TARGETS.find((x) => x.id === id)?.ramMb || 0)
    .filter((mb) => mb > 0)
    .sort((a, b) => b - a);
  const peakGuestMb = selectedVmRams.slice(0, concNum).reduce((a, b) => a + b, 0);
  const willClamp = peakGuestMb > maxGuestMb || hostUsedMb + peakGuestMb + reserveRamMb > totalRamMb;

  const hostPct = Math.min(100, Math.round((hostUsedMb / totalRamMb) * 100));
  const safeGuestMb = Math.max(0, Math.min(peakGuestMb, maxGuestMb, totalRamMb - hostUsedMb - reserveRamMb));
  const guestPct = Math.min(100 - hostPct, Math.round((safeGuestMb / totalRamMb) * 100));
  const overPct = willClamp ? Math.max(4, Math.min(100 - hostPct - guestPct, Math.round((Math.max(peakGuestMb - safeGuestMb, 1024) / totalRamMb) * 100))) : 0;

  const lastRunByTarget = useMemo(() => {
    const m = new Map<string, string>();
    for (const r of overview?.runs || []) {
      for (const tg of (r.targets || "").split(",")) {
        const k = tg.trim();
        if (k && !m.has(k)) m.set(k, r.status);
      }
    }
    return m;
  }, [overview]);

  const handleStart = async () => {
    if (selected.length === 0) return;
    setSubmitting(true);
    try {
      const res = await apiPost<{ ok?: boolean; runId?: number }>("/api/build/start", {
        project,
        version: version.trim() || "0.0.0-dev",
        gitRef: gitRef.trim() || "main",
        mode,
        targets: selected.join(","),
        concurrency: concNum,
        runTests,
        codeSign,
        autoRelease,
        dryRun,
      });
      toast(t(`已启动 ${selected.length} 架构构建任务 #${res.runId ?? ""}`, `Started ${selected.length}-target build #${res.runId ?? ""}`));
      if (res.runId) onRunStarted(res.runId);
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    } finally {
      setSubmitting(false);
    }
  };

  const projectNames = Array.from(new Set([project, "kstudio", "kcode", "kact", ...projects.map((p) => p.name)]));

  return (
    <div className="flex flex-col gap-5">
      <KensePageHeader
        title={t("跨平台构建中心", "Cross-Platform Build Center")}
        description={t(
          "一台 Apple Silicon Mac 一键勾选 6 种目标架构，按 32 GiB 内存预算自动波次调度本机与 QEMU 虚拟机。",
          "Select up to 6 target architectures on one Apple Silicon Mac with automatic 32 GiB RAM-budgeted wave scheduling.",
        )}
        extra={
          <div className="flex items-center gap-2">
            <Button variant="tertiary" size="sm" onClick={() => setSelected(TARGETS.map((x) => x.id))}>
              {t("全选 6 架构", "Select All 6")}
            </Button>
            <Button variant="tertiary" size="sm" onClick={() => setSelected(["darwin-arm64", "darwin-x64"])}>
              macOS
            </Button>
            <Button variant="tertiary" size="sm" onClick={() => setSelected(["linux-arm64", "linux-x64"])}>
              Linux
            </Button>
            <Button variant="tertiary" size="sm" onClick={() => setSelected(["win32-arm64", "win32-x64"])}>
              Windows
            </Button>
            <Button variant="tertiary" size="sm" onClick={() => setSelected([])}>
              {t("清空", "Clear")}
            </Button>
            <Button
              variant="primary"
              size="sm"
              leadingIcon={KenseIcons.play}
              disabled={submitting || selected.length === 0}
              onClick={() => void handleStart()}
            >
              {submitting
                ? t("启动中…", "Starting…")
                : t(`启动构建 (${selected.length}/6)`, `Start Build (${selected.length}/6)`)}
            </Button>
          </div>
        }
      />

      {/* Build Parameters Card */}
      <Card className="border border-border rounded-xl bg-surface-floating">
        <CardContent className="p-4 flex flex-col gap-4">
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3">
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("项目", "Project")}
              <Select size="sm" value={project} onValueChange={setProject}>
                <SelectTrigger className="w-full bg-surface-floating" />
                <SelectContent>
                  {projectNames.map((pn) => (
                    <SelectItem key={pn} value={pn}>{pn}</SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </label>
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("分支 / Tag / Commit", "Branch / Tag / Commit")}
              <Input size="sm" value={gitRef} onChange={(e) => setGitRef(e.target.value)} />
            </label>
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("构建版本号", "Build Version")}
              <Input size="sm" value={version} onChange={(e) => setVersion(e.target.value)} />
            </label>
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("构建模式", "Build Mode")}
              <Select size="sm" value={mode} onValueChange={setMode}>
                <SelectTrigger className="w-full bg-surface-floating" />
                <SelectContent>
                  <SelectItem value="candidate">candidate ({t("候选构建", "Candidate")})</SelectItem>
                  <SelectItem value="signed">signed ({t("签名公证", "Signed & Notarized")})</SelectItem>
                  <SelectItem value="release">release ({t("正式发布", "Full Release")})</SelectItem>
                </SelectContent>
              </Select>
            </label>
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("最大并发度", "Max Concurrency")}
              <Select size="sm" value={concurrency} onValueChange={setConcurrency}>
                <SelectTrigger className="w-full bg-surface-floating" />
                <SelectContent>
                  <SelectItem value="1">1 ({t("保守 / 单 VM", "Conservative")})</SelectItem>
                  <SelectItem value="2">2 ({t("推荐 / 32 GiB 平衡", "Recommended 32 GiB")})</SelectItem>
                  <SelectItem value="3">3 ({t("高并发 / 自动限流", "High / Auto-Clamp")})</SelectItem>
                </SelectContent>
              </Select>
            </label>
          </div>

          <div className="flex flex-wrap items-center gap-4 pt-1 border-t border-border-subtle">
            <Switch checked={runTests} onCheckedChange={setRunTests} label={t("执行原生测试", "Run Native Tests")} />
            <Switch checked={codeSign} onCheckedChange={setCodeSign} label={t("代码签名与公证", "Code Sign & Notarize")} />
            <Switch checked={autoRelease} onCheckedChange={setAutoRelease} label={t("构建后自动入库发布", "Auto Stage Release")} />
            <Switch checked={dryRun} onCheckedChange={setDryRun} label={t("Dry-Run 演练模式（校验 DAG 与租约）", "Dry-Run (Verify DAG & Leases)")} />
          </div>

          {/* 32 GiB Live RAM Budget Bar */}
          <div className="flex flex-col gap-1.5">
            <div className="flex items-center justify-between text-label">
              <span className="text-fg-muted">
                {t("宿主机 32 GiB 内存预算（TLA+ 形式化验证上限 13 GiB Guest）", "Host 32 GiB RAM Budget (TLA+ verified 13 GiB guest cap)")}
              </span>
              <span className="font-mono text-fg-default">
                Host {(hostUsedMb / 1024).toFixed(1)}G + Guest {(peakGuestMb / 1024).toFixed(1)}G + Reserve {(reserveRamMb / 1024).toFixed(0)}G / {(totalRamMb / 1024).toFixed(0)}G
                {reclaimableMb > 0 ? ` (${t("可回收", "Reclaim")} ${(reclaimableMb / 1024).toFixed(1)}G)` : ""}
              </span>
            </div>
            <div className="budget-bar">
              <div className="budget-seg-host" style={{ width: `${hostPct}%` }} />
              <div className="budget-seg-guest" style={{ width: `${guestPct}%` }} />
              {overPct > 0 && <div className="budget-seg-over" style={{ width: `${overPct}%` }} />}
            </div>
            {willClamp && (
              <Alert status="warning" className="mt-1">
                <AlertIcon><KenseIcons.alert /></AlertIcon>
                <AlertTitle>
                  {peakGuestMb > maxGuestMb
                    ? t(
                        `所选目标峰值 Guest 内存 ${(peakGuestMb / 1024).toFixed(1)} GiB 超出 ${(maxGuestMb / 1024).toFixed(0)} GiB Guest 预算上限，调度器将自动拆分为串行波次。`,
                        `Peak guest RAM (${(peakGuestMb / 1024).toFixed(1)} GiB) exceeds ${(maxGuestMb / 1024).toFixed(0)} GiB guest cap — scheduler will serialize QEMU waves.`,
                      )
                    : t(
                        `宿主机已用 ${(hostUsedMb / 1024).toFixed(1)} GiB + 峰值 Guest ${(peakGuestMb / 1024).toFixed(1)} GiB 共 ${((hostUsedMb + peakGuestMb) / 1024).toFixed(1)} GiB 超出 ${(totalRamMb / 1024).toFixed(0)} GiB 物理内存，调度器将按内存压力自动限流波次以避免 Swap 抖动。`,
                        `Host ${(hostUsedMb / 1024).toFixed(1)} GiB + Peak Guest ${(peakGuestMb / 1024).toFixed(1)} GiB (${((hostUsedMb + peakGuestMb) / 1024).toFixed(1)} GiB total) exceeds ${(totalRamMb / 1024).toFixed(0)} GiB physical RAM — scheduler will throttle QEMU waves.`,
                      )}
                </AlertTitle>
              </Alert>
            )}
          </div>
        </CardContent>
      </Card>

      {/* 2x3 Selectable 6-Architecture Cards */}
      <div className="target-grid" data-testid="target-matrix">
        {TARGETS.map((tg) => {
          const isSel = selected.includes(tg.id);
          const vm = tg.vmHint ? vms.find((v) => v.name.includes(tg.vmHint!) || (v.os === tg.os && v.arch === tg.arch.toLowerCase())) : undefined;
          const badgeSt = tg.os === "macos" ? "success" : vm ? statusToBadge(vm.state) : "warning";
          const lastSt = lastRunByTarget.get(tg.id);
          return (
            <button
              key={tg.id}
              type="button"
              data-target-card={tg.id}
              aria-pressed={isSel}
              className={`target-card${isSel ? " selected" : ""}`}
              onClick={() => toggleTarget(tg.id)}
            >
              <div className="flex items-start justify-between gap-3">
                <div className="flex items-center gap-3 min-w-0">
                  <span className="os-glyph"><OsGlyph os={tg.os} size={18} /></span>
                  <div className="min-w-0">
                    <div className="flex items-center gap-2">
                      <span className="text-body font-semibold text-fg-default">{t(tg.titleZh, tg.titleEn)}</span>
                      <Badge variant="solid" size="sm" status={tg.accelTone}>{tg.accel}</Badge>
                    </div>
                    <div className="text-label text-fg-muted truncate">{t(tg.execZh, tg.execEn)}</div>
                  </div>
                </div>
                <span className="target-check" aria-hidden="true">
                  {isSel && <KenseIcons.check size={12} />}
                </span>
              </div>

              <div className="flex items-center justify-between gap-2 pt-2 border-t border-border-subtle text-label">
                <div className="flex items-center gap-2 flex-wrap">
                  <Badge variant="dot" size="sm" status={badgeSt}>
                    {tg.os === "macos" ? t("环境就绪", "Ready") : vm ? `VM: ${statusLabel(vm.state, t)}` : t("未注册 VM", "VM Needed")}
                  </Badge>
                  <span className="font-mono text-fg-subtle">{tg.artifacts}</span>
                </div>
                <div className="flex items-center gap-2 font-mono text-fg-subtle">
                  {lastSt && <Badge variant="dot" size="sm" status={statusToBadge(lastSt)}>{statusLabel(lastSt, t)}</Badge>}
                  <span>{tg.estMin}</span>
                </div>
              </div>
            </button>
          );
        })}
      </div>

      {/* Recent Runs History */}
      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <CardHeader className="border-b border-border-subtle px-4 py-3">
          <CardTitle className="text-body font-semibold">{t("构建任务历史", "Recent Build Runs")}</CardTitle>
        </CardHeader>
        <CardContent className="p-0">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>#</TableHead>
                <TableHead>{t("项目", "Project")}</TableHead>
                <TableHead>{t("版本 / 引用", "Version / Ref")}</TableHead>
                <TableHead>{t("架构矩阵", "Targets")}</TableHead>
                <TableHead>{t("状态", "Status")}</TableHead>
                <TableHead>{t("耗时", "Duration")}</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(overview?.runs || []).length === 0 ? (
                <TableRow>
                  <TableCell colSpan={6} className="text-center py-8 text-fg-subtle">
                    {t("暂无构建任务，点击右上角“启动构建”开始", "No runs yet — click Start Build above")}
                  </TableCell>
                </TableRow>
              ) : (
                (overview?.runs || []).slice(0, 12).map((r, idx) => (
                  <TableRow key={r.id} index={idx} className="cursor-pointer" onClick={() => onOpenRun(r.id)}>
                    <TableCell className="font-mono text-label">#{r.id}</TableCell>
                    <TableCell className="font-medium">{r.project}</TableCell>
                    <TableCell className="font-mono text-label text-fg-subtle">{r.version} · {r.gitRef}</TableCell>
                    <TableCell className="font-mono text-label max-w-[240px] truncate" title={r.targets}>
                      {r.targets.split(",").map((x) => x.trim()).filter(Boolean).join(", ")}
                    </TableCell>
                    <TableCell><Badge variant="dot" size="sm" status={statusToBadge(r.status)}>{statusLabel(r.status, t)}</Badge></TableCell>
                    <TableCell className="font-mono text-label text-fg-subtle">
                      {fmtDur(r.finishedAtMs > r.startedAtMs ? r.finishedAtMs - r.startedAtMs : 0)}
                    </TableCell>
                  </TableRow>
                ))
              )}
            </TableBody>
          </Table>
        </CardContent>
      </Card>
    </div>
  );
}

/* ---- Page 4: Projects ---- */
interface ProjectsViewProps {
  projects: ProjectInfo[];
  onRefresh: () => void;
  onBuildProject: (name: string) => void;
  onInspectDiff: (name: string) => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}

export function ProjectsView({ projects, onRefresh, onBuildProject, onInspectDiff, toast, t }: ProjectsViewProps) {
  const [cfgModal, setCfgModal] = useState<{ project: string; data: unknown } | null>(null);
  const [discovering, setDiscovering] = useState(false);

  const handleDiscover = async () => {
    setDiscovering(true);
    try {
      await apiPost("/api/projects/discover", {});
      toast(t("已重新扫描工作区项目", "Re-discovered workspace projects"));
      onRefresh();
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    } finally {
      setDiscovering(false);
    }
  };

  const inspectConfig = async (name: string) => {
    try {
      const data = await apiGet<unknown>(`/api/projects/config?project=${encodeURIComponent(name)}`);
      setCfgModal({ project: name, data });
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    }
  };

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("工作区项目", "Projects")}
        description={t("自动发现 Kense 生态项目（KStudio、KCode、KAct 等）并解析 .kact/build.kcl 与标准工作流。", "Auto-discover Kense ecosystem repositories and inspect .kact/build.kcl and GHA workflows.")}
        extra={
          <Button variant="primary" size="sm" leadingIcon={KenseIcons.refresh} disabled={discovering} onClick={() => void handleDiscover()}>
            {discovering ? t("扫描中…", "Scanning…") : t("扫描项目", "Discover Projects")}
          </Button>
        }
      />

      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("项目", "Project")}</TableHead>
              <TableHead>{t("仓库", "Repository")}</TableHead>
              <TableHead>.kact/build.kcl</TableHead>
              <TableHead>{t("工作流", "Workflow")}</TableHead>
              <TableHead>{t("操作", "Actions")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {projects.map((p, idx) => (
              <TableRow key={p.name} index={idx}>
                <TableCell className="font-semibold">{p.name}</TableCell>
                <TableCell className="font-mono text-label text-fg-subtle">{p.repo || p.rootDir}</TableCell>
                <TableCell>
                  <Badge variant="dot" size="sm" status={p.hasBuildKcl ? "success" : "neutral"}>
                    {p.hasBuildKcl ? t("已配置", "Present") : t("默认", "Default")}
                  </Badge>
                </TableCell>
                <TableCell>
                  <Badge variant="dot" size="sm" status={p.hasWorkflow ? "success" : "neutral"}>
                    {p.workflow || "cross-build.yml"}
                  </Badge>
                </TableCell>
                <TableCell>
                  <div className="flex items-center gap-1.5">
                    <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.gitPr} onClick={() => onInspectDiff(p.name)}>
                      {t("变更", "Diff")}
                    </Button>
                    <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.file} onClick={() => void inspectConfig(p.name)}>
                      {t("配置", "Inspect KCL")}
                    </Button>
                    <Button variant="primary" size="xs" leadingIcon={KenseIcons.play} onClick={() => onBuildProject(p.name)}>
                      {t("构建", "Build")}
                    </Button>
                  </div>
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>

      <Dialog open={Boolean(cfgModal)} onOpenChange={(o) => !o && setCfgModal(null)}>
        <DialogContent size="lg" className="max-w-2xl" aria-label=".kact/build.kcl">
          <DialogHeader>
            <DialogTitle>{cfgModal ? `${cfgModal.project} · .kact/build.kcl` : ""}</DialogTitle>
          </DialogHeader>
          <pre
            className="code-pre"
            dangerouslySetInnerHTML={{ __html: cfgModal ? hlJson(cfgModal.data) : "" }}
          />
          <DialogFooter>
            <Button variant="primary" onClick={() => setCfgModal(null)}>{t("关闭", "Close")}</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

/* ---- Page 5: Workflows ---- */
interface WorkflowsViewProps {
  workflows: WorkflowInfo[];
  onRefresh: () => void;
  onRunProject: (project: string) => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}

export function WorkflowsView({ workflows, onRefresh, onRunProject, toast, t }: WorkflowsViewProps) {
  const [yamlModal, setYamlModal] = useState<{ project: string; file: string; yaml: string } | null>(null);

  const openYaml = async (w: WorkflowInfo) => {
    try {
      const res = await apiGet<{ yaml?: string }>(
        `/api/workflows/yaml?project=${encodeURIComponent(w.project)}&file=${encodeURIComponent(w.file)}`,
      );
      setYamlModal({ project: w.project, file: w.file, yaml: res.yaml || "" });
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    }
  };

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("GitHub Actions 工作流", "GitHub Actions Workflows")}
        description={t("完全复用标准 .github/workflows/*.yml 语法，本地执行无需依赖 GitHub 托管 Runner。", "Reuse standard .github/workflows/*.yml files locally without GitHub-hosted runners.")}
        extra={
          <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.refresh} onClick={onRefresh}>
            {t("刷新", "Refresh")}
          </Button>
        }
      />

      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("项目", "Project")}</TableHead>
              <TableHead>{t("工作流文件", "Workflow File")}</TableHead>
              <TableHead>{t("兼容性", "Compatibility")}</TableHead>
              <TableHead>{t("操作", "Actions")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {workflows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={4} className="text-center py-8 text-fg-subtle">
                  {t("未发现工作流文件", "No workflow YAML files discovered")}
                </TableCell>
              </TableRow>
            ) : (
              workflows.map((w, idx) => (
                <TableRow key={`${w.project}-${w.file}`} index={idx}>
                  <TableCell className="font-medium">{w.project}</TableCell>
                  <TableCell className="font-mono text-label">{w.path}</TableCell>
                  <TableCell>
                    <div className="flex items-center gap-1.5">
                      <Badge variant="solid" size="sm" status="success">Standard GHA</Badge>
                      {w.crossBuild && <Badge variant="solid" size="sm" status="info">6-Arch Matrix</Badge>}
                    </div>
                  </TableCell>
                  <TableCell>
                    <div className="flex items-center gap-1.5">
                      <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.file} onClick={() => void openYaml(w)}>
                        {t("查看 YAML", "View YAML")}
                      </Button>
                      <Button variant="primary" size="xs" leadingIcon={KenseIcons.play} onClick={() => onRunProject(w.project)}>
                        {t("运行", "Run")}
                      </Button>
                    </div>
                  </TableCell>
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </Card>

      <Dialog open={Boolean(yamlModal)} onOpenChange={(o) => !o && setYamlModal(null)}>
        <DialogContent size="lg" className="max-w-3xl" aria-label="Workflow YAML">
          <DialogHeader>
            <DialogTitle>{yamlModal ? `${yamlModal.project} · .github/workflows/${yamlModal.file}` : ""}</DialogTitle>
          </DialogHeader>
          <pre
            className="code-pre"
            dangerouslySetInnerHTML={{ __html: yamlModal ? hlYaml(yamlModal.yaml) : "" }}
          />
          <DialogFooter>
            <Button variant="primary" onClick={() => setYamlModal(null)}>{t("关闭", "Close")}</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
