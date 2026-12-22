import { useMemo, useState } from "react";
import {
  Alert,
  AlertAction,
  AlertDescription,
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
  TabItem,
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
  Tabs,
  TabsList,
  Textarea,
  Switch,
} from "@kense/ui";
import {
  ApiError,
  apiGet,
  apiPost,
  fmtBytes,
  hlJson,
  OsGlyph,
  statusLabel,
  statusToBadge,
  type ArtifactInfo,
  type BudgetRejectionPayload,
  type CacheResponse,
  type EnvProbeResponse,
  type EnvProfile,
  type HostTelemetry,
  type QemuVm,
  type ReleaseVerifyResponse,
  type RunnerInfo,
  type VmIacDiffResponse,
} from "./types";
import type { VmDialogMode } from "./VmDialogs";

/* ---- Page 6: Runners ---- */
export function RunnersView({
  runners,
  onRefresh,
  t,
}: {
  runners: RunnerInfo[];
  onRefresh: () => void;
  t: (zh: string, en: string) => string;
}) {
  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("统一构建节点 (Runners)", "Unified Build Runners")}
        description={t("自动按平台、架构、加速等级（Native > HVF > TCG）与标签匹配工作流 Job。", "Automatically matches workflow jobs by OS, architecture, acceleration rank (Native > HVF > TCG), and labels.")}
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
              <TableHead>Runner ID</TableHead>
              <TableHead>{t("类型", "Kind")}</TableHead>
              <TableHead>{t("平台 / 加速", "Platform / Accel")}</TableHead>
              <TableHead>{t("算力", "Resources")}</TableHead>
              <TableHead>{t("状态 / 租约", "State / Leases")}</TableHead>
              <TableHead>{t("能力标签", "Labels")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {runners.map((r, idx) => (
              <TableRow key={r.id} index={idx}>
                <TableCell className="font-mono font-semibold">{r.id}</TableCell>
                <TableCell><Badge variant="solid" size="sm" color="gray">{r.kind}</Badge></TableCell>
                <TableCell>
                  <div className="flex items-center gap-2">
                    <span className="font-mono text-label">{r.os}/{r.arch}</span>
                    <Badge variant="solid" size="sm" status={r.accel === "native" || r.accel === "hvf" ? "success" : "warning"}>
                      {r.accel.toUpperCase()}
                    </Badge>
                  </div>
                </TableCell>
                <TableCell className="font-mono text-label text-fg-subtle">
                  {r.vcpus} vCPU · {(r.ramMb / 1024).toFixed(1)} GiB
                </TableCell>
                <TableCell>
                  <div className="flex items-center gap-2">
                    <Badge variant="dot" size="sm" status={statusToBadge(r.state)}>{r.state}</Badge>
                    <span className="font-mono text-label text-fg-subtle">leases: {r.activeLeases}</span>
                  </div>
                </TableCell>
                <TableCell className="font-mono text-label text-fg-subtle max-w-[260px] truncate" title={r.labels}>
                  {r.labels}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}

/* ---- Page 7: Virtual Machines (Fleet + Vagrant-Style Git VM-as-Code) ---- */
export function VmsView({
  vms,
  ejectSafe,
  iacDiff,
  onOpenDialog,
  onRefresh,
  onRefreshIac,
  toast,
  t,
}: {
  vms: QemuVm[];
  ejectSafe: boolean;
  iacDiff: VmIacDiffResponse | null;
  onOpenDialog: (d: VmDialogMode) => void;
  onRefresh: () => void;
  onRefreshIac: () => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}) {
  const [section, setSection] = useState<"fleet" | "iac">("fleet");
  const [viewMode, setViewMode] = useState<"cards" | "list">("cards");
  const [startingVm, setStartingVm] = useState("");
  const [iacBusy, setIacBusy] = useState("");
  const [iacDryRun, setIacDryRun] = useState(false);
  const [specModal, setSpecModal] = useState<{ title: string; content: string } | null>(null);

  const handleStartVm = async (vm: QemuVm) => {
    setStartingVm(vm.name);
    try {
      await apiPost("/api/vms/start", { name: vm.name });
      toast(t(`已启动虚拟机 ${vm.name}`, `Started VM ${vm.name}`));
      onRefresh();
    } catch (e) {
      if (e instanceof ApiError && e.status === 429 && e.payload && "budget" in e.payload) {
        onOpenDialog({ type: "start", vm, rejection: e.payload as BudgetRejectionPayload });
      } else {
        toast(e instanceof Error ? e.message : String(e), "warn");
      }
    } finally {
      setStartingVm("");
    }
  };

  const handleReapIdle = async () => {
    try {
      const res = await apiPost<{ reaped?: number }>("/api/vms/reap-idle", {});
      toast(t(`已回收 ${res.reaped ?? 0} 台空闲虚拟机`, `Reaped ${res.reaped ?? 0} idle VMs`));
      onRefresh();
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    }
  };

  const openSpecViewer = async () => {
    try {
      const res = await apiGet<{ specKcl?: string; lockKcl?: string }>("/api/vms/iac/spec");
      const combined = `// ===== .kact/vms.kcl =====\n${res.specKcl || "(empty)"}\n\n// ===== .kact/vms.lock =====\n${res.lockKcl || "(not locked yet)"}`;
      setSpecModal({ title: ".kact/vms.kcl & .kact/vms.lock", content: combined });
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    }
  };

  const runIacAction = async (key: string, path: string, body: Record<string, unknown>, okMsg: string) => {
    setIacBusy(key);
    try {
      const res = await apiPost<Record<string, unknown>>(path, body);
      if (path === "/api/vms/iac/box-export" && res.boxFile) {
        toast(`${okMsg}: ${String(res.boxFile)}`, "ok");
      } else {
        toast(okMsg, "ok");
      }
      if (path === "/api/vms/iac/export-spec" && res.kcl) {
        setSpecModal({ title: t("反向生成的 .kact/vms.kcl（无宿主机路径/机密）", "Generated .kact/vms.kcl (Zero host paths/secrets)"), content: String(res.kcl) });
      }
      onRefresh();
      onRefreshIac();
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    } finally {
      setIacBusy("");
    }
  };

  const iacActionBadge = (act: string): { status: "success" | "warning" | "info" | "neutral"; label: string } => {
    if (act === "in_sync") return { status: "success", label: t("已同步", "In Sync") };
    if (act === "lock_stale") return { status: "warning", label: t("锁文件过期", "Lock Stale") };
    if (act === "rebuild_layer1") return { status: "info", label: t("仅重烘焙 L1", "Rebuild L1") };
    if (act === "rebuild_full") return { status: "warning", label: t("需重建 L0+L1", "Rebuild L0+L1") };
    return { status: "neutral", label: t("未物化", "Missing") };
  };

  const iacSum = iacDiff?.summary || { total: 0, inSync: 0, drifted: 0, missing: 0 };

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("QEMU 虚拟机管理", "QEMU Virtual Machines")}
        description={t("全生命周期托管本地 HVF/TCG 虚拟机，支持 Vagrant 风格 Git 代码化蓝图（.kact/vms.kcl + 三层 CoW + 独立缓存盘）。", "Manage local HVF/TCG VMs with Vagrant-style Git VM-as-Code (.kact/vms.kcl, 3-layer CoW backing chain, and detached cache volumes).")}
        extra={
          <div className="flex items-center gap-2 flex-wrap">
            {section === "fleet" && (
              <Tabs variant="segment" color="default" value={viewMode} onValueChange={(v) => setViewMode(v as "cards" | "list")}>
                <TabsList>
                  <TabItem value="cards" label={t("卡片", "Cards")} />
                  <TabItem value="list" label={t("列表", "List")} />
                </TabsList>
              </Tabs>
            )}
            <Button variant="primary" size="sm" leadingIcon={KenseIcons.add} onClick={() => onOpenDialog({ type: "create" })}>
              {t("创建虚拟机", "Create VM")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.shield} onClick={() => onOpenDialog({ type: "initWindows" })}>
              {t("Windows 向导", "Init Windows")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.checkCircle} onClick={() => onOpenDialog({ type: "verifyWinPe" })}>
              {t("Win PE 预检", "Verify Win PE")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.layers} onClick={() => onOpenDialog({ type: "gc" })}>
              {t("模板 GC", "Template GC")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.folder} onClick={() => onOpenDialog({ type: "import" })}>
              {t("导入目录", "Import Root")}
            </Button>
            <Button variant="tertiary" size="sm" onClick={() => void handleReapIdle()}>
              {t("回收空闲", "Reap Idle")}
            </Button>
            <Button variant="destructive" size="sm" leadingIcon={KenseIcons.stop} onClick={() => onOpenDialog({ type: "stopAll" })}>
              {t("停止全部", "Stop All")}
            </Button>
          </div>
        }
        toolbar={
          <Tabs variant="underline" color="brand" value={section} onValueChange={(v) => setSection(v as "fleet" | "iac")}>
            <TabsList>
              <TabItem value="fleet" icon={KenseIcons.container} label={`${t("运行实例", "VM Fleet")} (${vms.length})`} />
              <TabItem value="iac" icon={KenseIcons.gitBranch} label={`${t("Git 代码化蓝图", "Git VM-as-Code")} (${iacSum.total})`} />
            </TabsList>
          </Tabs>
        }
      />

      {section === "iac" ? (
        <div className="flex flex-col gap-4" data-testid="vm-iac-panel">
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-3">
            <MetricCard label={t("Git 声明虚拟机", "Declared VMs")} value={iacSum.total} meta=".kact/vms.kcl" leading={<KenseIcons.file size={16} />} />
            <MetricCard label={t("已与 Git 同步", "In Sync")} value={iacSum.inSync} tone="positive" meta=".kact/vms.lock" leading={<KenseIcons.checkCircle size={16} />} />
            <MetricCard label={t("配置漂移 / 待烘焙", "Drifted / Bake")} value={iacSum.drifted} tone={iacSum.drifted > 0 ? "warning" : "default"} meta={t("支持 L1 快速增量重烘焙", "Fast L1 CoW re-bake")} leading={<KenseIcons.refresh size={16} />} />
            <MetricCard label={t("未物化实例", "Not Provisioned")} value={iacSum.missing} meta={t("点击 Up 一键收敛", "Click Up to converge")} leading={<KenseIcons.layers size={16} />} />
          </div>

          <Alert status={iacDiff?.hygiene.clean === false ? "danger" : "success"}>
            <AlertIcon>{iacDiff?.hygiene.clean === false ? <KenseIcons.alert /> : <KenseIcons.shield />}</AlertIcon>
            <AlertTitle>
              {iacDiff?.hygiene.clean === false
                ? `${t("Git 卫生检查未通过", "Git Hygiene Violation")}: ${iacDiff.hygiene.firstViolation}`
                : t("Git 卫生检查通过：.kact/vms.kcl 与初始化脚本不含宿主机绝对路径、私钥、Token 或明文密码", "Git Hygiene Clean: zero host paths, private keys, tokens, or raw passwords in .kact/vms.kcl")}
            </AlertTitle>
            <AlertAction>
              <div className="flex items-center gap-1.5 flex-wrap">
                <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.file} onClick={() => void openSpecViewer()}>
                  {t("查看 vms.kcl", "View Spec")}
                </Button>
                <Button
                  variant="tertiary"
                  size="xs"
                  disabled={iacBusy === "lock"}
                  onClick={() => void runIacAction("lock", "/api/vms/iac/lock", {}, t("已更新 .kact/vms.lock 内容寻址指纹", "Updated .kact/vms.lock hashes"))}
                >
                  {t("同步 Lock", "Sync Lock")}
                </Button>
                <Button
                  variant="tertiary"
                  size="xs"
                  disabled={iacBusy === "export"}
                  onClick={() => void runIacAction("export", "/api/vms/iac/export-spec", { write: false }, t("已从已注册 VM 反向生成蓝图预览", "Generated .kact/vms.kcl preview"))}
                >
                  {t("反向导出蓝图", "Export Spec")}
                </Button>
              </div>
            </AlertAction>
          </Alert>

          <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
            <CardHeader className="border-b border-border-subtle px-4 py-3">
              <div>
                <CardTitle className="text-body font-semibold">{t("三层 qcow2 CoW 模板与漂移状态", "3-Layer qcow2 CoW Chain & Drift Matrix")}</CardTitle>
                <CardDescription className="text-label">
                  {t(
                    "Layer 0 (cloudimg 自动下载校验只读) → Layer 1 (工具链只读) → Layer 2 (<100ms 增量盘) + 独立缓存盘；修改 ram_mb/vcpus/idle_timeout 不再触发模板重建。",
                    "Layer 0 (auto-downloaded cloudimg RO) → Layer 1 (Tools RO) → Layer 2 (<100ms Overlay) + Detached Cache; runtime ram_mb/vcpus edits never orphan templates.",
                  )}
                </CardDescription>
              </div>
              <CardAction>
                <div className="flex items-center gap-3 flex-wrap">
                  <Switch
                    checked={!iacDryRun}
                    onCheckedChange={(v) => setIacDryRun(!v)}
                    label={t("Up 自动下载 cloudimg 与生成 SSH 密钥", "Real cloudimg download + SSH keygen")}
                  />
                  <Button variant="ghost" size="sm" leadingIcon={KenseIcons.refresh} onClick={onRefreshIac}>{t("刷新 Diff", "Refresh Diff")}</Button>
                </div>
              </CardAction>
            </CardHeader>
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>{t("虚拟机 / 模式", "VM / Mode")}</TableHead>
                  <TableHead>{t("平台 / 加速", "OS / Accel")}</TableHead>
                  <TableHead>{t("L0 → L1 指纹与缓存盘", "L0 → L1 Hashes & Cache")}</TableHead>
                  <TableHead>{t("Git 漂移状态", "Drift Status")}</TableHead>
                  <TableHead>{t("分发合规", "Box Policy")}</TableHead>
                  <TableHead>{t("操作", "Actions")}</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(iacDiff?.vms || []).length === 0 ? (
                  <TableRow>
                    <TableCell colSpan={6} className="text-center py-8 text-fg-subtle">
                      <div className="flex flex-col items-center gap-3">
                        <span>
                          {t("当前目录未发现 .kact/vms.kcl，可一键初始化标准蓝图或从已有虚拟机反向导出", "No .kact/vms.kcl found — bootstrap a clean starter spec or export from registered VMs")}
                        </span>
                        <Button
                          variant="primary"
                          size="xs"
                          disabled={iacBusy === "init"}
                          onClick={() => void runIacAction("init", "/api/vms/iac/init", {}, t("已初始化 .kact/vms.kcl 与 .kact/vms.lock", "Bootstrapped .kact/vms.kcl & .kact/vms.lock"))}
                        >
                          {iacBusy === "init" ? t("初始化中…", "Initializing…") : t("初始化蓝图 (vm init)", "Bootstrap Spec (vm init)")}
                        </Button>
                      </div>
                    </TableCell>
                  </TableRow>
                ) : (
                  (iacDiff?.vms || []).map((entry, idx) => {
                    const st = iacActionBadge(entry.action);
                    return (
                      <TableRow key={entry.name} index={idx}>
                        <TableCell>
                          <div className="font-semibold">{entry.name}</div>
                          <div className="font-mono text-label text-fg-subtle">{entry.mode} · {entry.vcpus}C {(entry.ramMb / 1024).toFixed(0)}G</div>
                        </TableCell>
                        <TableCell className="font-mono text-label">
                          {entry.os}/{entry.arch} ({entry.accel.toUpperCase()})
                        </TableCell>
                        <TableCell>
                          <div className="font-mono text-label">
                            L0:{entry.osLayerHash.slice(0, 8)} → L1:{entry.toolsLayerHash.slice(0, 8)}
                          </div>
                          {entry.cacheVolume && (
                            <div className="font-mono text-label text-fg-subtle">
                              Cache: {entry.cacheVolume} ({entry.cacheMount})
                            </div>
                          )}
                        </TableCell>
                        <TableCell>
                          <Badge variant="dot" size="sm" status={st.status}>{st.label}</Badge>
                        </TableCell>
                        <TableCell>
                          <Badge variant="solid" size="sm" status={entry.exportable ? "success" : "warning"}>
                            {entry.exportable ? t("Linux .kbox 可导出", "Exportable .kbox") : t("授权介质 · 禁导出", "Licensed · Blocked")}
                          </Badge>
                        </TableCell>
                        <TableCell>
                          <div className="flex items-center gap-1 flex-wrap">
                            <Button
                              variant="primary"
                              size="xs"
                              disabled={iacBusy === `up-${entry.name}`}
                              onClick={() =>
                                void runIacAction(
                                  `up-${entry.name}`,
                                  "/api/vms/iac/up",
                                  { name: entry.name, dryRun: iacDryRun },
                                  iacDryRun
                                    ? t(`已 Dry-Run 收敛 ${entry.name} 三层 CoW 与 SSH 密钥`, `Dry-run converged 3-layer CoW + SSH keys for ${entry.name}`)
                                    : t(`已完成 ${entry.name} cloudimg 收敛、SSH 密钥与 seed.iso 注入`, `Converged cloudimg, SSH keypair & seed.iso for ${entry.name}`),
                                )
                              }
                            >
                              {iacBusy === `up-${entry.name}` ? t("收敛中…", "Running…") : iacDryRun ? "Up (Dry)" : "Up"}
                            </Button>
                            <Button
                              variant="tertiary"
                              size="xs"
                              disabled={iacBusy === `prov-${entry.name}`}
                              onClick={() => void runIacAction(`prov-${entry.name}`, "/api/vms/iac/provision", { name: entry.name }, t(`已重烘焙 ${entry.name} Layer 1（保留 L0 与缓存盘）`, `Re-baked Layer 1 for ${entry.name} (L0 & cache preserved)`))}
                            >
                              {t("重烘焙 L1", "Bake L1")}
                            </Button>
                            <Button
                              variant="ghost"
                              size="xs"
                              disabled={!entry.localExists || iacBusy === `rst-${entry.name}`}
                              onClick={() => void runIacAction(`rst-${entry.name}`, "/api/vms/iac/reset", { name: entry.name }, t(`已重置 ${entry.name} Layer 2 增量盘（保留缓存盘）`, `Reset Layer 2 overlay for ${entry.name} (<100ms)`))}
                            >
                              {t("重置", "Reset")}
                            </Button>
                            <Button
                              variant="ghost"
                              size="xs"
                              disabled={!entry.exportable || !entry.localExists || iacBusy === `box-${entry.name}`}
                              title={
                                !entry.exportable
                                  ? t("合规红线：Windows / macOS 授权介质禁止导出 .kbox", "Compliance: Windows / macOS licensed media cannot export .kbox")
                                  : !entry.localExists
                                    ? t("请先执行 Up 收敛本地模板", "Run Up first to materialize local template")
                                    : t("导出可离线分发的 Linux .kbox.tar.zst 压缩包", "Export portable Linux .kbox.tar.zst bundle")
                              }
                              onClick={() => void runIacAction(`box-${entry.name}`, "/api/vms/iac/box-export", { name: entry.name }, t(`已导出 ${entry.name} .kbox 归档`, `Exported ${entry.name} .kbox bundle`))}
                            >
                              {iacBusy === `box-${entry.name}` ? t("导出中…", "Exporting…") : t("导出 .kbox", "Export .kbox")}
                            </Button>
                          </div>
                        </TableCell>
                      </TableRow>
                    );
                  })
                )}
              </TableBody>
            </Table>
          </Card>

          <Dialog open={Boolean(specModal)} onOpenChange={(o) => !o && setSpecModal(null)}>
            <DialogContent size="lg" className="max-w-3xl" aria-label="VM-as-Code Spec">
              <DialogHeader>
                <DialogTitle>{specModal?.title || ""}</DialogTitle>
              </DialogHeader>
              <pre className="code-pre">{specModal?.content || ""}</pre>
              <DialogFooter>
                <Button variant="primary" onClick={() => setSpecModal(null)}>{t("关闭", "Close")}</Button>
              </DialogFooter>
            </DialogContent>
          </Dialog>
        </div>
      ) : (
        <>

      <Alert status={ejectSafe ? "success" : "warning"}>
        <AlertIcon>{ejectSafe ? <KenseIcons.checkCircle /> : <KenseIcons.alert />}</AlertIcon>
        <AlertTitle>
          {ejectSafe
            ? t("外置 NVMe 存储处于安全可弹出状态（无活跃 QEMU 进程持有磁盘句柄）", "External NVMe Eject-Safe (0 live QEMU processes holding disk handles)")
            : t("检测到活跃 QEMU 虚拟机正在读写磁盘，弹出外置盘前请先执行“停止全部”", "Active QEMU VM detected — stop all VMs before ejecting external NVMe")}
        </AlertTitle>
        {!ejectSafe && (
          <AlertAction>
            <Button variant="tertiary" size="xs" onClick={() => onOpenDialog({ type: "stopAll" })}>
              {t("安全关机", "Graceful Stop All")}
            </Button>
          </AlertAction>
        )}
      </Alert>

      {vms.length === 0 ? (
        <Card className="border border-border rounded-xl p-8 text-center bg-surface-floating">
          <div className="text-body font-medium mb-1">{t("尚未注册任何 QEMU 虚拟机", "No QEMU Virtual Machines Registered")}</div>
          <div className="text-label text-fg-subtle mb-4">
            {t("可无损导入 /Volumes/GXF-Q-8T/kact-vms 下的已有虚拟机，或使用 9 步向导新建模板。", "Import existing VMs from /Volumes/GXF-Q-8T/kact-vms or launch the 9-step creation wizard.")}
          </div>
          <div className="flex justify-center gap-2">
            <Button variant="primary" size="sm" onClick={() => onOpenDialog({ type: "import" })}>{t("导入已有虚拟机", "Import Existing")}</Button>
            <Button variant="tertiary" size="sm" onClick={() => onOpenDialog({ type: "create" })}>{t("启动 9 步向导", "9-Step Wizard")}</Button>
          </div>
        </Card>
      ) : viewMode === "cards" ? (
        <div className="grid grid-cols-1 lg:grid-cols-2 gap-3">
          {vms.map((vm) => {
            const running = vm.state === "ready" || vm.state === "busy" || vm.state === "starting";
            const osKind = vm.os === "windows" ? "windows" : vm.os === "macos" ? "macos" : "linux";
            return (
              <Card key={vm.name} className="border border-border rounded-xl bg-surface-floating overflow-hidden">
                <CardHeader className="border-b border-border-subtle px-4 py-3">
                  <div className="flex items-center gap-2.5 min-w-0">
                    <span className="os-glyph"><OsGlyph os={osKind} size={17} /></span>
                    <div className="min-w-0">
                      <CardTitle className="text-body font-semibold truncate">{vm.name}</CardTitle>
                      <CardDescription className="text-label font-mono">
                        {vm.os}/{vm.arch} · {vm.accel.toUpperCase()} · {vm.vcpus} vCPU · {(vm.ramMb / 1024).toFixed(1)} GiB
                      </CardDescription>
                    </div>
                  </div>
                  <CardAction>
                    <Badge variant="dot" size="sm" status={statusToBadge(vm.state)}>{statusLabel(vm.state, t)}</Badge>
                  </CardAction>
                </CardHeader>
                <CardContent className="p-4 flex flex-col gap-3">
                  <div className="grid grid-cols-2 gap-2 text-label font-mono text-fg-muted">
                    <div>SSH: 127.0.0.1:{vm.sshPort}</div>
                    <div>PID: {vm.pid > 0 ? vm.pid : "—"} {vm.tpm ? "· TPM2" : ""}</div>
                    <div>Leases: {vm.activeLeases}</div>
                    <div>Role: {vm.role || "builder"}{vm.toolsLayerHash ? ` · L1:${vm.toolsLayerHash.slice(0, 8)}` : ""}</div>
                  </div>
                  <div className="flex items-center justify-between gap-2 text-label font-mono text-fg-subtle">
                    <span className="truncate" title={vm.diskPath}>{vm.diskPath || vm.vmDir}</span>
                    <Button
                      variant="ghost"
                      size="xs"
                      leadingIcon={KenseIcons.copy}
                      onClick={() => {
                        navigator.clipboard?.writeText(`kact vm ssh ${vm.name}`);
                        toast(t(`已复制: kact vm ssh ${vm.name}`, `Copied: kact vm ssh ${vm.name}`));
                      }}
                    >
                      kact vm ssh
                    </Button>
                  </div>
                  <div className="flex flex-wrap items-center gap-1.5 pt-2 border-t border-border-subtle">
                    {!running ? (
                      <>
                        <Button variant="primary" size="xs" leadingIcon={KenseIcons.play} disabled={startingVm === vm.name} onClick={() => void handleStartVm(vm)}>
                          {startingVm === vm.name ? t("启动中…", "Starting…") : t("启动", "Start")}
                        </Button>
                        <Button variant="tertiary" size="xs" onClick={() => onOpenDialog({ type: "start", vm })}>
                          {t("调配启动", "Start Opts")}
                        </Button>
                      </>
                    ) : (
                      <Button variant="destructive" size="xs" leadingIcon={KenseIcons.stop} onClick={() => onOpenDialog({ type: "stop", vm })}>
                        {t("停止", "Stop")}
                      </Button>
                    )}
                    <Button variant="tertiary" size="xs" leadingIcon={KenseIcons.terminal} onClick={() => onOpenDialog({ type: "console", vm })}>
                      {t("SSH / 日志", "SSH / Logs")}
                    </Button>
                    <Button variant="tertiary" size="xs" onClick={() => onOpenDialog({ type: "smoke", vm })}>
                      {t("SSH 冒烟", "SSH Smoke")}
                    </Button>
                    <Button variant="ghost" size="xs" onClick={() => onOpenDialog({ type: "snapshot", vm })}>
                      {t("快照", "Snapshot")}
                    </Button>
                    <Button variant="ghost" size="xs" onClick={() => onOpenDialog({ type: "clone", vm })}>
                      {t("克隆", "Clone")}
                    </Button>
                    <Button variant="ghost" size="xs" onClick={() => onOpenDialog({ type: "rm", vm })}>
                      {t("删除", "Remove")}
                    </Button>
                  </div>
                </CardContent>
              </Card>
            );
          })}
        </div>
      ) : (
        <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>{t("名称", "Name")}</TableHead>
                <TableHead>{t("系统 / 架构", "OS / Arch")}</TableHead>
                <TableHead>{t("配额", "Quota")}</TableHead>
                <TableHead>SSH / PID</TableHead>
                <TableHead>{t("状态", "State")}</TableHead>
                <TableHead>{t("操作", "Actions")}</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {vms.map((vm, idx) => {
                const running = vm.state === "ready" || vm.state === "busy" || vm.state === "starting";
                return (
                  <TableRow key={vm.name} index={idx}>
                    <TableCell className="font-semibold">{vm.name}</TableCell>
                    <TableCell className="font-mono text-label">{vm.os}/{vm.arch} ({vm.accel.toUpperCase()})</TableCell>
                    <TableCell className="font-mono text-label">{vm.vcpus}C · {(vm.ramMb / 1024).toFixed(1)}G</TableCell>
                    <TableCell className="font-mono text-label text-fg-subtle">:{vm.sshPort} · {vm.pid || "—"}</TableCell>
                    <TableCell><Badge variant="dot" size="sm" status={statusToBadge(vm.state)}>{vm.state}</Badge></TableCell>
                    <TableCell>
                      <div className="flex items-center gap-1 flex-wrap">
                        {!running ? (
                          <>
                            <Button variant="primary" size="xs" onClick={() => void handleStartVm(vm)}>{t("启动", "Start")}</Button>
                            <Button variant="tertiary" size="xs" onClick={() => onOpenDialog({ type: "start", vm })}>{t("调配", "Opts")}</Button>
                          </>
                        ) : (
                          <Button variant="destructive" size="xs" onClick={() => onOpenDialog({ type: "stop", vm })}>{t("停止", "Stop")}</Button>
                        )}
                        <Button variant="tertiary" size="xs" onClick={() => onOpenDialog({ type: "console", vm })}>{t("日志/SSH", "Logs/SSH")}</Button>
                        <Button variant="ghost" size="xs" onClick={() => onOpenDialog({ type: "snapshot", vm })}>{t("快照", "Snap")}</Button>
                        <Button variant="ghost" size="xs" onClick={() => onOpenDialog({ type: "rm", vm })}>{t("删除", "Rm")}</Button>
                      </div>
                    </TableCell>
                  </TableRow>
                );
              })}
            </TableBody>
          </Table>
        </Card>
      )}
        </>
      )}
    </div>
  );
}

/* ---- Page 8: Build Environments ---- */
export function EnvsView({
  envs,
  profile,
  loading,
  onChangeProfile,
  onRefresh,
  t,
}: {
  envs: EnvProbeResponse | null;
  profile: EnvProfile;
  loading?: boolean;
  onChangeProfile: (p: EnvProfile) => void;
  onRefresh: () => void;
  t: (zh: string, en: string) => string;
}) {
  const sum = envs?.summary || { ok: 0, drift: 0, missing: 0 };
  const tools = envs?.tools || [];
  const warnings = envs?.warnings || [];

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("构建环境与工具链探针", "Build Environments & Toolchains")}
        description={t(
          "实时探测宿主机基础工具链、rustup vs Homebrew PATH 冲突、cargo-xwin / LLVM / NSIS 交叉打包护栏与 UTF-8 Locale 状态。",
          "Live probe for host toolchains, rustup vs Homebrew PATH conflicts, cargo-xwin / LLVM / NSIS cross-build guardrails, and UTF-8 locale safety.",
        )}
        extra={
          <Button variant="primary" size="sm" leadingIcon={KenseIcons.refresh} disabled={loading} onClick={onRefresh}>
            {loading ? t("探测中…", "Probing…") : t("重新探测", "Re-Probe Host")}
          </Button>
        }
        toolbar={
          <Tabs variant="segment" color="default" value={profile} onValueChange={(v) => onChangeProfile(v as EnvProfile)}>
            <TabsList>
              <TabItem value="default" label={t("默认宿主机 (default)", "Default Host")} />
              <TabItem value="rust-cross" label={t("Rust 交叉编译 (rust-cross)", "Rust Cross")} />
              <TabItem value="tauri-cross" label={t("Tauri 交叉打包 (tauri-cross)", "Tauri Cross")} />
            </TabsList>
          </Tabs>
        }
      />

      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
        <MetricCard label={t("已就绪 (OK)", "Healthy")} value={sum.ok} tone="positive" leading={<KenseIcons.checkCircle size={16} />} />
        <MetricCard label={t("漂移 / PATH 冲突", "Drift / Conflict")} value={sum.drift} tone={sum.drift > 0 ? "warning" : "default"} leading={<KenseIcons.alert size={16} />} />
        <MetricCard label={t("缺失工具", "Missing")} value={sum.missing} tone={sum.missing > 0 ? "critical" : "default"} leading={<KenseIcons.alertCircle size={16} />} />
      </div>

      {warnings.length > 0 && (
        <div className="flex flex-col gap-2" data-testid="env-warnings">
          {warnings.map((w, idx) => (
            <Alert key={idx} status="warning">
              <AlertIcon><KenseIcons.alert /></AlertIcon>
              <AlertTitle>{w}</AlertTitle>
            </Alert>
          ))}
        </div>
      )}

      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("工具链", "Toolchain")}</TableHead>
              <TableHead>{t("期望锁定版本", "Locked Version")}</TableHead>
              <TableHead>{t("本机实测输出", "Detected Output")}</TableHead>
              <TableHead>{t("健康状态", "Status")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {tools.map((tool, idx) => (
              <TableRow key={tool.name} index={idx}>
                <TableCell className="font-semibold">{tool.name}</TableCell>
                <TableCell className="font-mono text-label text-fg-subtle">{tool.locked}</TableCell>
                <TableCell className="font-mono text-label max-w-[380px] truncate" title={tool.detected}>{tool.detected}</TableCell>
                <TableCell><Badge variant="dot" size="sm" status={statusToBadge(tool.status)}>{tool.status}</Badge></TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}

/* ---- Page 9: Artifacts ---- */
export function ArtifactsView({
  artifacts,
  onRefresh,
  onVerifyPe,
  toast,
  t,
}: {
  artifacts: ArtifactInfo[];
  onRefresh: () => void;
  onVerifyPe: (artifactPath: string) => void;
  toast: (msg: string) => void;
  t: (zh: string, en: string) => string;
}) {
  const [targetFilter, setTargetFilter] = useState("all");
  const filtered = useMemo(
    () => (targetFilter === "all" ? artifacts : artifacts.filter((a) => a.targetId === targetFilter)),
    [artifacts, targetFilter],
  );

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("构建产物与 SHA-256 校验", "Build Artifacts & Checksums")}
        description={t("统一登记六架构安装包、归档、校验和、签名状态，并支持对 Windows 产物一键运行 Tier-1 PE 预检。", "Track multi-arch installers, SHA-256 digests, signing status, and launch Tier-1 PE pre-checks on Windows artifacts.")}
        extra={
          <div className="flex items-center gap-2">
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.shield} onClick={() => onVerifyPe("")}>
              {t("自定义 Win PE 预检", "Verify Win PE")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.refresh} onClick={onRefresh}>
              {t("刷新", "Refresh")}
            </Button>
          </div>
        }
        toolbar={
          <Tabs variant="segment" color="default" value={targetFilter} onValueChange={setTargetFilter}>
            <TabsList>
              <TabItem value="all" label={`${t("全部", "All")} (${artifacts.length})`} />
              <TabItem value="darwin-arm64" label="macOS ARM64" />
              <TabItem value="darwin-x64" label="macOS Intel" />
              <TabItem value="win32-arm64" label="Win ARM64" />
              <TabItem value="win32-x64" label="Win x64" />
              <TabItem value="linux-arm64" label="Linux ARM64" />
              <TabItem value="linux-x64" label="Linux x64" />
            </TabsList>
          </Tabs>
        }
      />

      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("文件名", "Filename")}</TableHead>
              <TableHead>{t("项目 / 版本", "Project / Version")}</TableHead>
              <TableHead>{t("目标架构", "Target")}</TableHead>
              <TableHead>{t("大小", "Size")}</TableHead>
              <TableHead>SHA-256</TableHead>
              <TableHead>{t("签名状态", "Signing")}</TableHead>
              <TableHead>{t("验证", "Verify")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {filtered.length === 0 ? (
              <TableRow>
                <TableCell colSpan={7} className="text-center py-8 text-fg-subtle">
                  {t("暂无已登记产物", "No registered artifacts in this filter")}
                </TableCell>
              </TableRow>
            ) : (
              filtered.map((a, idx) => (
                <TableRow key={a.id} index={idx}>
                  <TableCell className="font-mono text-label font-medium">{a.name}</TableCell>
                  <TableCell className="text-label">{a.project} <span className="font-mono text-fg-subtle">{a.version}</span></TableCell>
                  <TableCell><Badge variant="solid" size="sm" color="gray">{a.targetId}</Badge></TableCell>
                  <TableCell className="font-mono text-label">{fmtBytes(a.sizeBytes)}</TableCell>
                  <TableCell>
                    <Button
                      variant="ghost"
                      size="xs"
                      leadingIcon={KenseIcons.copy}
                      onClick={() => {
                        navigator.clipboard?.writeText(a.sha256);
                        toast(t("已复制 SHA-256", "Copied SHA-256"));
                      }}
                    >
                      <span className="font-mono">{a.sha256.slice(0, 14)}…</span>
                    </Button>
                  </TableCell>
                  <TableCell><Badge variant="dot" size="sm" status={statusToBadge(a.signStatus)}>{a.signStatus}</Badge></TableCell>
                  <TableCell>
                    {(a.targetId.startsWith("win") || a.name.toLowerCase().endsWith(".exe")) ? (
                      <Button variant="tertiary" size="xs" onClick={() => onVerifyPe(a.path)}>
                        {t("PE 预检", "Verify PE")}
                      </Button>
                    ) : (
                      <span className="text-label text-fg-subtle">—</span>
                    )}
                  </TableCell>
                </TableRow>
              ))
            )}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}

/* ---- Page 10: Releases Management ---- */
export function ReleasesView({
  onBackfillTarget,
  toast,
  t,
}: {
  onBackfillTarget: (project: string, targetId: string) => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}) {
  const [project, setProject] = useState("kstudio");
  const [repo, setRepo] = useState("kense-labs/kstudio");
  const [tag, setTag] = useState("v0.3.32");
  const [commit, setCommit] = useState("");
  const [channel, setChannel] = useState("stable");
  const [notes, setNotes] = useState("## Highlights\n- Unified 6-architecture local build verified via KAct\n- Three-stage release barrier enforced before update feeds");
  const [matrix, setMatrix] = useState<ReleaseVerifyResponse | null>(null);
  const [ghProbe, setGhProbe] = useState<Record<string, unknown> | null>(null);
  const [busy, setBusy] = useState(false);

  const localizeReason = (raw?: string) => {
    if (!raw) return "";
    if (raw.includes("expected_commit")) return t("需要 40 位 Git Commit SHA 才能通过一致性门禁", raw);
    if (raw.includes("missing")) return t(`存在缺失的平台产物或签名（${raw}）`, raw);
    return raw;
  };

  const runVerify = async () => {
    setBusy(true);
    try {
      const res = await apiGet<ReleaseVerifyResponse>(
        `/api/releases/verify?project=${encodeURIComponent(project)}&tag=${encodeURIComponent(tag)}&commit=${encodeURIComponent(commit)}`,
      );
      setMatrix(res);
      if (res.phase1Allowed && res.phase2Allowed) {
        toast(t("6 架构发布完整性核验通过", "6-platform release matrix passed all gates"), "ok");
      } else {
        toast(t("核验完成：存在门禁阻断，请补齐缺失平台产物或签名", "Verification complete: release gates blocked — check missing targets"), "warn");
      }
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    } finally {
      setBusy(false);
    }
  };

  const runStageFeeds = async () => {
    setBusy(true);
    try {
      await apiPost("/api/releases/stage-checksums", {
        project,
        tag,
        commit,
        stageDir: `/tmp/kact-release-stage-${project}-${tag}`,
      });
      toast(t("已生成本地 SHA-256 校验和与更新清单暂存目录", "Staged checksums & update feeds locally"));
      await runVerify();
    } catch (e) {
      toast(e instanceof Error ? e.message : String(e), "warn");
    } finally {
      setBusy(false);
    }
  };

  const runProbeGh = async () => {
    setBusy(true);
    try {
      const res = await apiGet<Record<string, unknown>>(
        `/api/releases/probe-gh?repo=${encodeURIComponent(repo)}&tag=${encodeURIComponent(tag)}`,
      );
      setGhProbe(res);
      toast(t(`已只读探测 GitHub Release ${repo}@${tag}`, `Probed GitHub Release ${repo}@${tag}`));
    } catch (e) {
      setGhProbe({ ok: false, error: e instanceof Error ? e.message : String(e) });
      toast(e instanceof Error ? e.message : String(e), "warn");
    } finally {
      setBusy(false);
    }
  };

  const defaultPlatforms = [
    "darwin-arm64",
    "darwin-x64",
    "win32-arm64",
    "win32-x64",
    "linux-arm64",
    "linux-x64",
  ].map((tg) => ({
    target: tg,
    installer: false,
    archive: false,
    checksums: false,
    feed: false,
    testsPassed: false,
    signed: false,
  }));
  const rows = matrix?.platforms || defaultPlatforms;

  return (
    <div className="flex flex-col gap-5">
      <KensePageHeader
        title={t("发布管理与三段式门禁", "Release Management & 3-Stage Gate")}
        description={t("强制保证 6 架构二进制安装包上传并公开下载校验通过后，才允许发布自动更新清单（TLA+ ReleaseTwoPhaseGate 形式化证明）。", "Enforces TLA+-verified release barrier: binaries verified publicly before any update feed is published.")}
        extra={
          <div className="flex items-center gap-2 flex-wrap">
            <Button variant="primary" size="sm" leadingIcon={KenseIcons.shield} disabled={busy} onClick={() => void runVerify()}>
              {t("校验发布矩阵", "Verify Matrix")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.package} disabled={busy} onClick={() => void runStageFeeds()}>
              {t("生成校验和与清单", "Stage Checksums")}
            </Button>
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.globe} disabled={busy} onClick={() => void runProbeGh()}>
              {t("只读探测 GitHub", "Probe GitHub")}
            </Button>
          </div>
        }
      />

      {/* Release Configuration */}
      <Card className="border border-border rounded-xl bg-surface-floating">
        <CardContent className="p-4 grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3">
          <label className="flex flex-col gap-1 text-label text-fg-muted">
            {t("项目", "Project")}
            <Input size="sm" value={project} onChange={(e) => setProject(e.target.value)} />
          </label>
          <label className="flex flex-col gap-1 text-label text-fg-muted">
            {t("GitHub 仓库", "GitHub Repo")}
            <Input size="sm" value={repo} onChange={(e) => setRepo(e.target.value)} />
          </label>
          <label className="flex flex-col gap-1 text-label text-fg-muted">
            {t("发布版本号 / Tag", "Version / Git Tag")}
            <Input size="sm" value={tag} onChange={(e) => setTag(e.target.value)} />
          </label>
          <label className="flex flex-col gap-1 text-label text-fg-muted">
            Commit
            <Input size="sm" value={commit} placeholder={t("40 位 Git Commit SHA", "40-char Git Commit SHA")} onChange={(e) => setCommit(e.target.value)} />
          </label>
          <label className="flex flex-col gap-1 text-label text-fg-muted">
            {t("发布通道", "Channel")}
            <Select size="sm" value={channel} onValueChange={setChannel}>
              <SelectTrigger className="w-full bg-surface-floating" />
              <SelectContent>
                <SelectItem value="stable">Stable Release</SelectItem>
                <SelectItem value="prerelease">Pre-release</SelectItem>
                <SelectItem value="draft">Draft Release</SelectItem>
              </SelectContent>
            </Select>
          </label>
        </CardContent>
      </Card>

      {/* 3-Stage Publish Barrier */}
      <div className="grid grid-cols-1 md:grid-cols-3 gap-3">
        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="px-4 py-3">
            <CardTitle className="text-body font-semibold">1. {t("阶段一：六架构二进制门禁", "Stage 1: Binary Upload Gate")}</CardTitle>
            <CardAction>
              <Badge variant="dot" size="sm" status={matrix ? (matrix.phase1Allowed ? "success" : "danger") : "neutral"}>
                {matrix ? (matrix.phase1Allowed ? t("通过", "PASS") : t("已阻断", "BLOCKED")) : t("待校验", "IDLE")}
              </Badge>
            </CardAction>
          </CardHeader>
          <CardContent className="px-4 pb-3 text-label text-fg-muted">
            {matrix?.phase1Reason ? localizeReason(matrix.phase1Reason) : t("要求 6 架构安装包、测试通过及 macOS 公证签名就绪。", "Requires installers, tests passed, and macOS notarization.")}
          </CardContent>
        </Card>

        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="px-4 py-3">
            <CardTitle className="text-body font-semibold">2. {t("阶段二：公开下载与 SHA-256 校验", "Stage 2: Public Download Verify")}</CardTitle>
            <CardAction>
              <Badge variant="dot" size="sm" status={ghProbe?.ok ? "success" : "neutral"}>
                {ghProbe?.ok ? t("已验证", "VERIFIED") : t("待命", "STANDBY")}
              </Badge>
            </CardAction>
          </CardHeader>
          <CardContent className="px-4 pb-3 text-label text-fg-muted">
            {t("通过只读 gh CLI 验证远端 GitHub Release 资产可下载且哈希一致。", "Validates remote GitHub Release assets via read-only gh probe.")}
          </CardContent>
        </Card>

        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="px-4 py-3">
            <CardTitle className="text-body font-semibold">3. {t("阶段三：更新清单发布门禁", "Stage 3: Update Feed Barrier")}</CardTitle>
            <CardAction>
              <Badge variant="dot" size="sm" status={matrix ? (matrix.phase2Allowed ? "success" : "danger") : "neutral"}>
                {matrix ? (matrix.phase2Allowed ? t("通过", "PASS") : t("已阻断", "BLOCKED")) : t("已锁定", "LOCKED")}
              </Badge>
            </CardAction>
          </CardHeader>
          <CardContent className="px-4 pb-3 text-label text-fg-muted">
            {matrix?.phase2Reason ? localizeReason(matrix.phase2Reason) : t("仅在阶段一与阶段二全部通过后才解锁 latest.json / 更新清单发布。", "Unlocks latest.json / feed publish only after Stage 1 & 2 pass.")}
          </CardContent>
        </Card>
      </div>

      {/* 6-Platform Completeness Matrix */}
      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <CardHeader className="border-b border-border-subtle px-4 py-3">
          <CardTitle className="text-body font-semibold">
            {project} {tag} · {t("六平台产物完整性矩阵", "6-Platform Completeness Matrix")}
          </CardTitle>
        </CardHeader>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("平台架构", "Platform")}</TableHead>
              <TableHead>{t("安装包", "Installer")}</TableHead>
              <TableHead>{t("更新包 / 归档", "Archive")}</TableHead>
              <TableHead>{t("校验和", "Checksums")}</TableHead>
              <TableHead>{t("更新清单", "Feed")}</TableHead>
              <TableHead>{t("测试", "Tests")}</TableHead>
              <TableHead>{t("签名", "Signed")}</TableHead>
              <TableHead>{t("补发", "Backfill")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {rows.map((r, idx) => {
              const mark = (ok: boolean) => (
                <Badge variant="dot" size="sm" status={ok ? "success" : "neutral"}>
                  {ok ? "✓" : "—"}
                </Badge>
              );
              return (
                <TableRow key={r.target} index={idx}>
                  <TableCell className="font-mono font-semibold">{r.target}</TableCell>
                  <TableCell>{mark(r.installer)}</TableCell>
                  <TableCell>{mark(r.archive)}</TableCell>
                  <TableCell>{mark(r.checksums)}</TableCell>
                  <TableCell>{mark(r.feed)}</TableCell>
                  <TableCell>{mark(r.testsPassed)}</TableCell>
                  <TableCell>{mark(r.signed)}</TableCell>
                  <TableCell>
                    <Button variant="tertiary" size="xs" onClick={() => onBackfillTarget(project, r.target)}>
                      {t("补发此架构", "Backfill")}
                    </Button>
                  </TableCell>
                </TableRow>
              );
            })}
          </TableBody>
        </Table>
      </Card>

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="border-b border-border-subtle px-4 py-3">
            <CardTitle className="text-body font-semibold">{t("Release Notes 编辑", "Release Notes")}</CardTitle>
          </CardHeader>
          <CardContent className="p-4">
            <Textarea rows={6} value={notes} onChange={(e) => setNotes(e.target.value)} />
          </CardContent>
        </Card>

        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="border-b border-border-subtle px-4 py-3">
            <CardTitle className="text-body font-semibold">{t("GitHub Release 只读探测结果", "Live GitHub Release Probe")}</CardTitle>
          </CardHeader>
          <CardContent className="p-4">
            {ghProbe ? (
              <pre className="code-pre" dangerouslySetInnerHTML={{ __html: hlJson(ghProbe) }} />
            ) : (
              <div className="py-10 text-center text-label text-fg-subtle">
                {t("点击右上角“只读探测 GitHub”检查远端版本资产列表", "Click Probe GitHub above to inspect live release assets (read-only)")}
              </div>
            )}
          </CardContent>
        </Card>
      </div>
    </div>
  );
}

/* ---- Page 11: Cache ---- */
export function CacheView({
  cache,
  loading,
  onScan,
  t,
}: {
  cache: CacheResponse | null;
  loading: boolean;
  onScan: (deep: boolean) => void;
  t: (zh: string, en: string) => string;
}) {
  const pools = cache?.pools || [];
  const totalGb = cache ? (cache.totalMb / 1024).toFixed(2) : "0.00";

  return (
    <div className="flex flex-col gap-4">
      <KensePageHeader
        title={t("共享编译缓存池", "Shared Build Cache Pools")}
        description={t("多项目共享 Cargo、Rustup、Bun、Zig、Klang 与 KAct 本地缓存，避免重复下载与编译。", "Reuse Cargo, Rustup, Bun, Zig, Klang, and KAct caches across all Kense repositories.")}
        extra={
          <div className="flex items-center gap-2">
            <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.refresh} disabled={loading} onClick={() => onScan(false)}>
              {t("快速刷新", "Fast Refresh")}
            </Button>
            <Button variant="primary" size="sm" leadingIcon={KenseIcons.search} disabled={loading} onClick={() => onScan(true)}>
              {loading ? t("扫描中…", "Scanning…") : t("深度统计 (du -sk)", "Deep Scan (du -sk)")}
            </Button>
          </div>
        }
      />

      <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
        <MetricCard label={t("已统计缓存总量", "Measured Cache Total")} value={`${totalGb} GB`} leading={<KenseIcons.database size={16} />} />
        <MetricCard label={t("已挂载缓存池", "Active Pools")} value={pools.filter((p) => p.exists).length} unit={`/ ${pools.length}`} leading={<KenseIcons.layers size={16} />} />
        <MetricCard label={t("扫描模式", "Scan Mode")} value={cache?.deep ? "Deep" : "Fast"} leading={<KenseIcons.activity size={16} />} />
      </div>

      <Card className="border border-border rounded-xl overflow-hidden bg-surface-floating">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("缓存池", "Pool")}</TableHead>
              <TableHead>{t("类别", "Kind")}</TableHead>
              <TableHead>{t("共享项目", "Shared Across")}</TableHead>
              <TableHead>{t("状态", "State")}</TableHead>
              <TableHead>{t("占用空间", "Size")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {pools.map((p, idx) => (
              <TableRow key={p.name} index={idx}>
                <TableCell className="font-semibold">{p.name}</TableCell>
                <TableCell><Badge variant="solid" size="sm" color="gray">{p.kind}</Badge></TableCell>
                <TableCell className="font-mono text-label text-fg-subtle">{p.sharedAcross}</TableCell>
                <TableCell>
                  <Badge variant="dot" size="sm" status={p.exists ? "success" : "neutral"}>
                    {p.exists ? t("存在", "Ready") : t("未初始化", "Empty")}
                  </Badge>
                </TableCell>
                <TableCell className="font-mono text-label">
                  {p.measured ? `${p.sizeMb} MB` : t("需深度扫描", "Run deep scan")}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}

/* ---- Page 12: Settings ---- */
export function SettingsView({
  host,
  dark,
  en,
  onToggleTheme,
  onToggleLocale,
  onOpenShortcuts,
  t,
}: {
  host: HostTelemetry | null;
  dark: boolean;
  en: boolean;
  onToggleTheme: () => void;
  onToggleLocale: () => void;
  onOpenShortcuts: () => void;
  t: (zh: string, en: string) => string;
}) {
  const pol = host?.policy || {
    reserveHostRamMb: 7168,
    maxGuestRamMb: 13312,
    maxParallelVms: 2,
    swapPauseMb: 4096,
    minFreeDiskGb: 30,
  };
  const pLvl = host?.vmPressureLevel || 1;
  const pLabel = pLvl >= 4 ? "CRITICAL (4)" : pLvl === 2 ? "WARN (2)" : "NORMAL (1)";

  return (
    <div className="flex flex-col gap-5">
      <KensePageHeader
        title={t("系统设置与安全策略", "Settings & Verified Budget Policy")}
        description={t("宿主机 32 GiB 压力感知内存预算、可回收缓存估算与界面偏好设置。", "Host 32 GiB pressure-aware memory admission policy, reclaimable cache telemetry, and interface preferences.")}
      />

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="border-b border-border-subtle px-4 py-3">
            <div>
              <CardTitle className="text-body font-semibold">{t("32 GiB 宿主机内存与压力感知策略", "32 GiB Host Pressure-Aware Admission Policy")}</CardTitle>
              <CardDescription className="text-label">
                {t("结合 macOS vm_stat 可回收缓存与 kern.memorystatus_vm_pressure_level 实时准入（TLA+ / CBMC 证明）", "Uses macOS vm_stat reclaimable cache + vm_pressure_level under TLA+/CBMC bounds")}
              </CardDescription>
            </div>
            <CardAction>
              <Badge variant="solid" size="sm" status={pLvl >= 4 ? "danger" : pLvl === 2 ? "warning" : "success"}>
                {pLabel}
              </Badge>
            </CardAction>
          </CardHeader>
          <CardContent className="p-4 grid grid-cols-2 gap-3 text-label">
            <div className="p-3 rounded-lg bg-surface-base border border-border-subtle">
              <div className="text-fg-subtle">{t("宿主机预留内存", "Host Reserve")}</div>
              <div className="font-mono text-title font-semibold mt-0.5">{(pol.reserveHostRamMb / 1024).toFixed(0)} GiB</div>
            </div>
            <div className="p-3 rounded-lg bg-surface-base border border-border-subtle">
              <div className="text-fg-subtle">{t("Guest 并发总上限", "Max Guest RAM")}</div>
              <div className="font-mono text-title font-semibold mt-0.5">{(pol.maxGuestRamMb / 1024).toFixed(0)} GiB</div>
            </div>
            <div className="p-3 rounded-lg bg-surface-base border border-border-subtle">
              <div className="text-fg-subtle">{t("可回收缓存 / 可用内存", "Reclaimable / Available")}</div>
              <div className="font-mono text-title font-semibold mt-0.5">
                {host ? `${((host.reclaimableRamMb || 0) / 1024).toFixed(1)}G / ${((host.availableRamMb || 0) / 1024).toFixed(1)}G` : "—"}
              </div>
            </div>
            <div className="p-3 rounded-lg bg-surface-base border border-border-subtle">
              <div className="text-fg-subtle">{t("最大并行 VM / Swap 阈值", "Max VMs / Swap Pause")}</div>
              <div className="font-mono text-title font-semibold mt-0.5">{pol.maxParallelVms} VM · {pol.swapPauseMb} MB</div>
            </div>
          </CardContent>
        </Card>

        <Card className="border border-border rounded-xl bg-surface-floating">
          <CardHeader className="border-b border-border-subtle px-4 py-3">
            <CardTitle className="text-body font-semibold">{t("界面与工作流偏好", "Appearance & Controls")}</CardTitle>
          </CardHeader>
          <CardContent className="p-4 flex flex-col gap-3">
            <div className="flex items-center justify-between py-2 border-b border-border-subtle">
              <div>
                <div className="text-body font-medium">{t("外观主题 (Zeron)", "Theme (Zeron)")}</div>
                <div className="text-label text-fg-subtle">{t("与 KAct Dev Dashboard 和 KStack 共享 kense.theme 持久化", "Synced with KAct Dev Dashboard & KStack via kense.theme")}</div>
              </div>
              <Button variant="tertiary" size="sm" leadingIcon={dark ? KenseIcons.sun : KenseIcons.moon} onClick={onToggleTheme}>
                {dark ? t("切换浅色", "Switch to Light") : t("切换深色", "Switch to Dark")}
              </Button>
            </div>
            <div className="flex items-center justify-between py-2 border-b border-border-subtle">
              <div>
                <div className="text-body font-medium">{t("界面语言", "Interface Language")}</div>
                <div className="text-label text-fg-subtle">{t("即时切换简体中文与英文", "Instant Simplified Chinese / English toggle")}</div>
              </div>
              <Button variant="tertiary" size="sm" leadingIcon={KenseIcons.globe} onClick={onToggleLocale}>
                {en ? "切换为简体中文" : "Switch to English"}
              </Button>
            </div>
            <div className="flex items-center justify-between py-2">
              <div>
                <div className="text-body font-medium">{t("键盘快捷键", "Keyboard Shortcuts")}</div>
                <div className="text-label text-fg-subtle">⌘K {t("快速命令面板", "Command Palette")} · ? {t("快捷键列表", "Shortcuts")}</div>
              </div>
              <Button variant="tertiary" size="sm" onClick={onOpenShortcuts}>
                {t("查看快捷键", "View Shortcuts")}
              </Button>
            </div>
          </CardContent>
        </Card>
      </div>
    </div>
  );
}
