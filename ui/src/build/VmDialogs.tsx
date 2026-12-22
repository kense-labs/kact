import { useEffect, useState } from "react";
import {
  Alert,
  AlertDescription,
  AlertIcon,
  AlertTitle,
  Badge,
  Button,
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  Input,
  KenseIcons,
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  Switch,
} from "@kense/ui";
import {
  ApiError,
  apiGet,
  apiPost,
  fmtBytes,
  statusToBadge,
  type BudgetRejectionPayload,
  type QemuVm,
  type VmGcResponse,
  type WinInitResponse,
  type WinPeVerifyResponse,
} from "./types";

export type VmDialogMode =
  | { type: "" }
  | { type: "create" }
  | { type: "import" }
  | { type: "start"; vm: QemuVm; rejection?: BudgetRejectionPayload }
  | { type: "rm"; vm: QemuVm }
  | { type: "gc" }
  | { type: "initWindows" }
  | { type: "verifyWinPe"; artifactPath?: string }
  | { type: "clone"; vm: QemuVm }
  | { type: "snapshot"; vm: QemuVm }
  | { type: "console"; vm: QemuVm }
  | { type: "smoke"; vm: QemuVm }
  | { type: "stop"; vm: QemuVm }
  | { type: "stopAll" };

interface VmDialogsProps {
  dialog: VmDialogMode;
  vms: QemuVm[];
  onClose: () => void;
  onRefresh: () => void;
  toast: (msg: string, tone?: "ok" | "warn") => void;
  t: (zh: string, en: string) => string;
}

const WIZ_STEPS: Array<{ zh: string; en: string }> = [
  { zh: "1 系统", en: "1 OS" },
  { zh: "2 架构", en: "2 Arch" },
  { zh: "3 镜像", en: "3 Image" },
  { zh: "4 硬件", en: "4 Hardware" },
  { zh: "5 网络", en: "5 Network" },
  { zh: "6 工具链", en: "6 Toolchain" },
  { zh: "7 初始化", en: "7 Init" },
  { zh: "8 体检", en: "8 Health" },
  { zh: "9 模板", en: "9 Template" },
];

export function VmDialogs({ dialog, vms, onClose, onRefresh, toast, t }: VmDialogsProps) {
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");

  // 9-Step Wizard state
  const [step, setStep] = useState(0);
  const [wizOs, setWizOs] = useState<"linux" | "windows">("linux");
  const [wizArch, setWizArch] = useState<"arm64" | "x64">("arm64");
  const [wizName, setWizName] = useState("linux-arm64-builder");
  const [wizBase, setWizBase] = useState("ubuntu-24.04-cloudimg");
  const [wizDir, setWizDir] = useState("/Volumes/GXF-Q-8T/kact-vms");
  const [wizVcpus, setWizVcpus] = useState(6);
  const [wizRam, setWizRam] = useState(6144);
  const [wizDisk, setWizDisk] = useState(40);
  const [wizTpm, setWizTpm] = useState(false);
  const [wizSshPort, setWizSshPort] = useState(22680);
  const [wizToolchain, setWizToolchain] = useState("rust+zig+k+bun");
  const [wizInitMode, setWizInitMode] = useState("cloud-init");
  const [wizRole, setWizRole] = useState("template-builder");

  // Import root state
  const [vmRoot, setVmRoot] = useState("/Volumes/GXF-Q-8T/kact-vms");

  // Clone state
  const [cloneName, setCloneName] = useState("");
  const [clonePort, setClonePort] = useState(22699);
  const [cloneDir, setCloneDir] = useState("");

  // Snapshot state
  const [snapName, setSnapName] = useState("clean-base");
  const [snapRestore, setSnapRestore] = useState(false);

  // Stop state
  const [forceStop, setForceStop] = useState(false);

  // Start options + 429 budget breakdown state
  const [startRamMb, setStartRamMb] = useState(4096);
  const [startWait, setStartWait] = useState(true);
  const [startTimeout, setStartTimeout] = useState(180);
  const [budgetRej, setBudgetRej] = useState<BudgetRejectionPayload | null>(null);

  // Remove VM state
  const [rmPurge, setRmPurge] = useState(false);
  const [rmForce, setRmForce] = useState(false);

  // Template GC state
  const [gcVmRoot, setGcVmRoot] = useState("");
  const [gcData, setGcData] = useState<VmGcResponse | null>(null);

  // Init Windows Wizard state
  const [winName, setWinName] = useState("win11-x64");
  const [winIso, setWinIso] = useState("");
  const [winRoot, setWinRoot] = useState("");
  const [winDryRun, setWinDryRun] = useState(true);
  const [winRes, setWinRes] = useState<WinInitResponse | null>(null);

  // Verify Win PE (Tier-1) state
  const [pePath, setPePath] = useState("");
  const [peVm, setPeVm] = useState("");
  const [peCliCmd, setPeCliCmd] = useState("");
  const [peRes, setPeRes] = useState<WinPeVerifyResponse | null>(null);

  // Console / Probe / Smoke outputs
  const [probeData, setProbeData] = useState<Record<string, unknown> | null>(null);
  const [consoleData, setConsoleData] = useState<Record<string, unknown> | null>(null);
  const [consoleTailLines, setConsoleTailLines] = useState(120);
  const [smokeData, setSmokeData] = useState<Record<string, unknown> | null>(null);

  const loadConsoleAndLogs = async (vmName: string, tail: number) => {
    const enc = encodeURIComponent(vmName);
    setBusy(true);
    const [p, c, l] = await Promise.all([
      apiGet<Record<string, unknown>>(`/api/vms/probe?name=${enc}`).catch((e) => ({ error: String(e) })),
      apiGet<Record<string, unknown>>(`/api/vms/console?name=${enc}`).catch((e) => ({ error: String(e) })),
      apiGet<{ ok?: boolean; logs?: string }>(`/api/vms/logs?name=${enc}&tail=${tail}`).catch(() => ({ ok: false, logs: "" })),
    ]);
    setProbeData(p);
    setConsoleData({ ...c, consoleTail: l.ok && l.logs ? l.logs : c.consoleTail });
    setBusy(false);
  };

  useEffect(() => {
    setErr("");
    setBusy(false);
    setProbeData(null);
    setConsoleData(null);
    setSmokeData(null);
    setBudgetRej(null);
    setGcData(null);
    setWinRes(null);
    setPeRes(null);
    if (dialog.type === "create") {
      setStep(0);
    } else if (dialog.type === "start") {
      const sug = dialog.rejection?.budget?.maxAdmissibleRamMb;
      setStartRamMb(sug && sug >= 1024 && sug < dialog.vm.ramMb ? Math.floor(sug / 512) * 512 : dialog.vm.ramMb || 4096);
      setStartWait(true);
      setStartTimeout(180);
      setBudgetRej(dialog.rejection || null);
      if (dialog.rejection?.error) setErr(dialog.rejection.error);
    } else if (dialog.type === "rm") {
      setRmPurge(false);
      setRmForce(false);
    } else if (dialog.type === "gc") {
      setBusy(true);
      apiPost<VmGcResponse>("/api/vms/gc", { vmRoot: gcVmRoot.trim(), dryRun: true })
        .then((res) => {
          setGcData(res);
          setBusy(false);
        })
        .catch((e) => {
          setErr(e instanceof Error ? e.message : String(e));
          setBusy(false);
        });
    } else if (dialog.type === "initWindows") {
      setWinDryRun(true);
    } else if (dialog.type === "verifyWinPe") {
      setPePath(dialog.artifactPath || "");
    } else if (dialog.type === "clone") {
      setCloneName(`${dialog.vm.name}-clone`);
      setClonePort((dialog.vm.sshPort || 22600) + 10);
      setCloneDir(dialog.vm.vmDir ? `${dialog.vm.vmDir}-clone` : "");
    } else if (dialog.type === "snapshot") {
      setSnapName("clean-base");
      setSnapRestore(false);
    } else if (dialog.type === "stop" || dialog.type === "stopAll") {
      setForceStop(false);
    } else if (dialog.type === "console") {
      setConsoleTailLines(120);
      void loadConsoleAndLogs(dialog.vm.name, 120);
    } else if (dialog.type === "smoke") {
      setBusy(true);
      apiPost<Record<string, unknown>>("/api/vms/exec-smoke", { name: dialog.vm.name })
        .then((res) => {
          setSmokeData(res);
          setBusy(false);
        })
        .catch((e) => {
          setErr(e instanceof Error ? e.message : String(e));
          setBusy(false);
        });
    }
  }, [dialog]);

  const wizAccel = wizOs === "linux" && wizArch === "arm64" ? "hvf" : "tcg";

  const handleCreateVm = async () => {
    setBusy(true);
    setErr("");
    try {
      await apiPost("/api/vms/create", {
        name: wizName.trim(),
        os: wizOs,
        arch: wizArch,
        accel: wizAccel,
        vcpus: Number(wizVcpus) || 4,
        ramMb: Number(wizRam) || 6144,
        diskGb: Number(wizDisk) || 40,
        sshPort: Number(wizSshPort) || 22680,
        tpm: wizTpm,
        vmDir: `${wizDir.replace(/\/$/, "")}/${wizName.trim()}`,
        baseTemplate: `${wizBase} [${wizToolchain} · ${wizInitMode}]`,
        role: wizRole.trim() || "template-builder",
      });
      toast(t(`已创建并注册虚拟机模板：${wizName}`, `Created VM template: ${wizName}`));
      onRefresh();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleImport = async () => {
    setBusy(true);
    setErr("");
    try {
      const res = await apiPost<{ imported?: number }>("/api/vms/import-root", { vmRoot: vmRoot.trim() });
      toast(t(`已导入 ${res.imported ?? 0} 台已有虚拟机`, `Imported ${res.imported ?? 0} existing VMs`));
      onRefresh();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleClone = async () => {
    if (dialog.type !== "clone") return;
    setBusy(true);
    setErr("");
    try {
      await apiPost("/api/vms/clone", {
        source: dialog.vm.name,
        name: cloneName.trim(),
        sshPort: Number(clonePort) || 22699,
        vmDir: cloneDir.trim(),
      });
      toast(t(`已 CoW 克隆虚拟机：${cloneName}`, `Cloned CoW VM: ${cloneName}`));
      onRefresh();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleSnapshot = async () => {
    if (dialog.type !== "snapshot") return;
    setBusy(true);
    setErr("");
    try {
      const endpoint = snapRestore ? "/api/vms/restore" : "/api/vms/snapshot";
      await apiPost(endpoint, { name: dialog.vm.name, snapshot: snapName.trim() });
      toast(
        snapRestore
          ? t(`已恢复快照 ${snapName}`, `Restored snapshot ${snapName}`)
          : t(`已创建快照 ${snapName}`, `Created snapshot ${snapName}`),
      );
      onRefresh();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleStop = async () => {
    setBusy(true);
    setErr("");
    try {
      if (dialog.type === "stop") {
        await apiPost("/api/vms/stop", { name: dialog.vm.name, force: forceStop });
        toast(t(`已发送停止指令：${dialog.vm.name}`, `Stop requested: ${dialog.vm.name}`));
      } else if (dialog.type === "stopAll") {
        await apiPost("/api/vms/stop-all", { force: forceStop });
        toast(t("已停止全部 QEMU 虚拟机，外置盘可安全弹出", "Stopped all QEMU VMs — external NVMe eject-safe"));
      }
      onRefresh();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleStartWithOpts = async (overrideRam?: number) => {
    if (dialog.type !== "start") return;
    const effRam = overrideRam ?? startRamMb;
    setBusy(true);
    setErr("");
    setBudgetRej(null);
    try {
      const res = await apiPost<{ ready?: boolean; waitedMs?: number; effectiveRamMb?: number }>("/api/vms/start", {
        name: dialog.vm.name,
        ramMb: Number(effRam) || 0,
        wait: startWait,
        timeoutSec: Number(startTimeout) || 180,
      });
      toast(
        res.ready
          ? t(`虚拟机 ${dialog.vm.name} 已就绪（SSH + cloud-init，耗时 ${Math.round((res.waitedMs || 0) / 1000)}s）`, `VM ${dialog.vm.name} ready (SSH + cloud-init in ${Math.round((res.waitedMs || 0) / 1000)}s)`)
          : t(`已按 ${res.effectiveRamMb || effRam} MiB 启动 ${dialog.vm.name}`, `Started ${dialog.vm.name} with ${res.effectiveRamMb || effRam} MiB RAM`),
      );
      onRefresh();
      onClose();
    } catch (e) {
      if (e instanceof ApiError && e.status === 429 && e.payload && "budget" in e.payload) {
        setBudgetRej(e.payload as BudgetRejectionPayload);
      }
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleRmVm = async () => {
    if (dialog.type !== "rm") return;
    setBusy(true);
    setErr("");
    try {
      await apiPost("/api/vms/rm", { name: dialog.vm.name, purge: rmPurge, force: rmForce });
      toast(t(`已删除虚拟机 ${dialog.vm.name}（缓存盘与共享模板已保留）`, `Removed VM ${dialog.vm.name} (cache & templates preserved)`));
      onRefresh();
      onClose();
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleRunGc = async (dryRun: boolean) => {
    setBusy(true);
    setErr("");
    try {
      const res = await apiPost<VmGcResponse>("/api/vms/gc", { vmRoot: gcVmRoot.trim(), dryRun });
      setGcData(res);
      if (!dryRun) {
        toast(t(`已回收 ${res.removed?.length || 0} 个孤儿模板（释放 ${fmtBytes(res.reclaimedBytes)}）`, `Reclaimed ${res.removed?.length || 0} orphan template(s) (${fmtBytes(res.reclaimedBytes)})`));
        onRefresh();
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleInitWindows = async () => {
    setBusy(true);
    setErr("");
    try {
      const res = await apiPost<WinInitResponse>("/api/vms/init-windows", {
        name: winName.trim() || "win11-x64",
        isoPath: winIso.trim(),
        vmRoot: winRoot.trim(),
        dryRun: winDryRun,
      });
      setWinRes(res);
      if (!winDryRun && res.registered) {
        toast(t(`已初始化并注册 Windows 11 虚拟机：${res.name}`, `Initialized Windows 11 VM: ${res.name}`));
        onRefresh();
      }
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  };

  const handleVerifyWinPe = async () => {
    setBusy(true);
    setErr("");
    try {
      const res = await apiPost<WinPeVerifyResponse>("/api/vms/verify-win-pe", {
        artifactPath: pePath.trim(),
        execVm: peVm,
        cliCmd: peCliCmd.trim(),
      });
      setPeRes(res);
      toast(t("Tier-1 Windows PE 预检通过（零 vcruntime140.dll）", "Tier-1 Windows PE pre-check passed (zero vcruntime140.dll)"));
    } catch (e) {
      if (e instanceof ApiError && e.status === 422 && e.payload && "tier" in e.payload) {
        setPeRes(e.payload as unknown as WinPeVerifyResponse);
        setErr(t("PE 预检发现异常：检测到 vcruntime140.dll 依赖或 Wine 执行失败", "PE pre-check failed: vcruntime140.dll import detected or Wine smoke failed"));
      } else {
        setErr(e instanceof Error ? e.message : String(e));
      }
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      {/* 1. 9-Step Interactive VM Creation Wizard */}
      <Dialog open={dialog.type === "create"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent size="lg" className="max-w-3xl" aria-label={t("创建虚拟机向导", "Create VM Wizard")}>
          <DialogHeader>
            <DialogTitle>{t("创建 QEMU 虚拟机向导（9 步）", "QEMU VM Creation Wizard (9 Steps)")}</DialogTitle>
            <DialogDescription>
              {t(
                "按步骤配置系统、架构、镜像、虚拟硬件与工具链，生成可复用的 qcow2 增量模板并自动注册到 SQLite 控制面。",
                "Configure OS, architecture, image, virtual hardware, and toolchain to provision a reusable qcow2 build template.",
              )}
            </DialogDescription>
          </DialogHeader>

          <div className="flex flex-col gap-4">
            <div className="wiz-steps" role="tablist" aria-label="Wizard steps">
              {WIZ_STEPS.map((st, idx) => (
                <button
                  key={st.en}
                  type="button"
                  data-wiz-step={idx + 1}
                  className={`wiz-step${step === idx ? " active" : step > idx ? " done" : ""}`}
                  onClick={() => setStep(idx)}
                >
                  <span>{t(st.zh, st.en)}</span>
                </button>
              ))}
            </div>

            <div className="rounded-xl border border-border bg-surface-base p-4 min-h-[188px] flex flex-col gap-3">
              {step === 0 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 1/9 · 选择操作系统", "Step 1/9 · Choose Operating System")}</div>
                  <div className="grid grid-cols-2 gap-3">
                    {(["linux", "windows"] as const).map((osKey) => (
                      <button
                        key={osKey}
                        type="button"
                        className={`target-card${wizOs === osKey ? " selected" : ""}`}
                        onClick={() => {
                          setWizOs(osKey);
                          setWizTpm(osKey === "windows");
                          setWizInitMode(osKey === "windows" ? "autounattend.xml" : "cloud-init");
                          setWizBase(osKey === "windows" ? "win11-24h2-eval.iso" : "ubuntu-24.04-cloudimg");
                          setWizName(osKey === "windows" ? `win11-${wizArch}-builder` : `linux-${wizArch}-builder`);
                        }}
                      >
                        <div className="flex items-center justify-between">
                          <span className="font-semibold">{osKey === "linux" ? "Linux (Ubuntu / Debian)" : "Windows 11 (24H2)"}</span>
                          <Badge variant="solid" size="sm" status={osKey === "linux" ? "success" : "warning"}>
                            {osKey === "linux" ? "HVF / TCG" : "TCG + TPM2"}
                          </Badge>
                        </div>
                        <span className="text-label text-fg-muted">
                          {osKey === "linux"
                            ? t("支持 ARM64 HVF 硬件加速与交叉编译 MSVC/x64", "Supports ARM64 HVF acceleration & cross-compilation")
                            : t("合法安装介质 + swtpm 2.0 + 原生 Inno Setup 打包", "Licensed media + swtpm 2.0 + native Inno Setup packaging")}
                        </span>
                      </button>
                    ))}
                  </div>
                </>
              )}

              {step === 1 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 2/9 · 选择 CPU 架构与加速模式", "Step 2/9 · CPU Architecture & Acceleration")}</div>
                  <div className="grid grid-cols-2 gap-3">
                    {(["arm64", "x64"] as const).map((archKey) => {
                      const acc = wizOs === "linux" && archKey === "arm64" ? "HVF (Hardware)" : "TCG (Emulated)";
                      return (
                        <button
                          key={archKey}
                          type="button"
                          className={`target-card${wizArch === archKey ? " selected" : ""}`}
                          onClick={() => {
                            setWizArch(archKey);
                            setWizName(`${wizOs === "windows" ? "win11" : "linux"}-${archKey}-builder`);
                          }}
                        >
                          <div className="flex items-center justify-between">
                            <span className="font-semibold font-mono">{archKey.toUpperCase()}</span>
                            <Badge variant="dot" size="sm" status={acc.startsWith("HVF") ? "success" : "warning"}>
                              {acc}
                            </Badge>
                          </div>
                          <span className="text-label text-fg-muted">
                            {archKey === "arm64"
                              ? t("Apple Silicon 同架构，Linux 可直通 HVF；Windows 当前采用 TCG", "Same ISA as Apple Silicon; Linux uses HVF, Windows uses TCG")
                              : t("x86_64 模拟执行，配合 ARM64 交叉编译缩短模拟阶段耗时", "x86_64 TCG emulation; pair with ARM64 cross-compile to minimize time")}
                          </span>
                        </button>
                      );
                    })}
                  </div>
                </>
              )}

              {step === 2 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 3/9 · 选择基础镜像与存储目录", "Step 3/9 · Base Image & Storage Directory")}</div>
                  <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                    <label className="flex flex-col gap-1 text-label text-fg-muted">
                      {t("虚拟机名称", "VM Name")}
                      <Input size="sm" value={wizName} onChange={(e) => setWizName(e.target.value)} />
                    </label>
                    <label className="flex flex-col gap-1 text-label text-fg-muted">
                      {t("镜像源 / 基础模板", "Image / Base Template")}
                      <Input size="sm" value={wizBase} onChange={(e) => setWizBase(e.target.value)} />
                    </label>
                    <label className="flex flex-col gap-1 text-label text-fg-muted sm:col-span-2">
                      {t("外置 NVMe 存储根目录", "External NVMe Storage Root")}
                      <Input size="sm" value={wizDir} onChange={(e) => setWizDir(e.target.value)} />
                    </label>
                  </div>
                </>
              )}

              {step === 3 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 4/9 · 配置虚拟硬件与内存预算", "Step 4/9 · Virtual Hardware & RAM Budget")}</div>
                  <div className="grid grid-cols-3 gap-3">
                    <label className="flex flex-col gap-1 text-label text-fg-muted">
                      vCPU
                      <Input size="sm" type="number" value={wizVcpus} onChange={(e) => setWizVcpus(Number(e.target.value))} />
                    </label>
                    <label className="flex flex-col gap-1 text-label text-fg-muted">
                      RAM (MB)
                      <Input size="sm" type="number" value={wizRam} onChange={(e) => setWizRam(Number(e.target.value))} />
                    </label>
                    <label className="flex flex-col gap-1 text-label text-fg-muted">
                      {t("磁盘 (GB)", "Disk (GB)")}
                      <Input size="sm" type="number" value={wizDisk} onChange={(e) => setWizDisk(Number(e.target.value))} />
                    </label>
                  </div>
                  <div className="flex items-center justify-between pt-1">
                    <Switch checked={wizTpm} onCheckedChange={setWizTpm} label={t("启用 UEFI + swtpm 2.0 (Windows 11 必需)", "Enable UEFI + swtpm 2.0 (required for Win11)")} />
                    <Badge variant="solid" size="sm" status={wizRam <= 8192 ? "success" : "warning"}>
                      {t("32 GiB 上限约束：单机建议 ≤ 8 GiB", "32 GiB host cap: ≤ 8 GiB recommended")}
                    </Badge>
                  </div>
                </>
              )}

              {step === 4 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 5/9 · 配置网络与 SSH 端口映射", "Step 5/9 · Network & SSH Port Forwarding")}</div>
                  <div className="grid grid-cols-2 gap-3">
                    <label className="flex flex-col gap-1 text-label text-fg-muted">
                      {t("本地回环 SSH 映射端口 (127.0.0.1)", "Loopback SSH Port (127.0.0.1)")}
                      <Input size="sm" type="number" value={wizSshPort} onChange={(e) => setWizSshPort(Number(e.target.value))} />
                    </label>
                    <div className="flex flex-col gap-1 text-label text-fg-muted">
                      {t("QMP 控制通道", "QMP Control Socket")}
                      <div className="h-control-sm px-3 rounded-md border border-border bg-surface-floating flex items-center font-mono text-label text-fg-default truncate">
                        {wizDir}/{wizName}/qmp.sock
                      </div>
                    </div>
                  </div>
                </>
              )}

              {step === 5 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 6/9 · 选择预装构建工具链", "Step 6/9 · Select Build Toolchain Preset")}</div>
                  <Select size="sm" value={wizToolchain} onValueChange={setWizToolchain}>
                    <SelectTrigger className="w-full bg-surface-floating" />
                    <SelectContent>
                      <SelectItem value="rust+zig+k+bun">Rust + Zig + Klang + Bun + Node.js (Kense Full)</SelectItem>
                      <SelectItem value="rust+cargo-xwin+msvc">Rust + cargo-xwin + Windows SDK (Cross MSVC)</SelectItem>
                      <SelectItem value="win-inno+webview2">Windows Inno Setup + PowerShell Smoke Test</SelectItem>
                      <SelectItem value="minimal-ssh">Minimal SSH + rsync + zstd</SelectItem>
                    </SelectContent>
                  </Select>
                </>
              )}

              {step === 6 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 7/9 · 自动化初始化策略", "Step 7/9 · Automated Provisioning Strategy")}</div>
                  <Select size="sm" value={wizInitMode} onValueChange={setWizInitMode}>
                    <SelectTrigger className="w-full bg-surface-floating" />
                    <SelectContent>
                      <SelectItem value="cloud-init">Linux cloud-init + SSH key injection (NoCloud seed)</SelectItem>
                      <SelectItem value="autounattend.xml">Windows autounattend.xml + OpenSSH Server</SelectItem>
                      <SelectItem value="existing-qcow2">Attach pre-built qcow2 backing file (CoW overlay)</SelectItem>
                    </SelectContent>
                  </Select>
                </>
              )}

              {step === 7 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 8/9 · 健康检查与资源策略核验", "Step 8/9 · Health Check & Policy Verification")}</div>
                  <div className="grid grid-cols-2 gap-2 text-label">
                    <div className="p-2.5 rounded-lg border border-border-subtle bg-surface-floating flex items-center justify-between">
                      <span>{t("架构 / 加速", "ISA / Accel")}</span>
                      <span className="font-mono font-semibold">{wizOs}/{wizArch} ({wizAccel.toUpperCase()})</span>
                    </div>
                    <div className="p-2.5 rounded-lg border border-border-subtle bg-surface-floating flex items-center justify-between">
                      <span>{t("硬件配额", "Quota")}</span>
                      <span className="font-mono font-semibold">{wizVcpus} vCPU · {wizRam} MB · {wizDisk} GB</span>
                    </div>
                    <div className="p-2.5 rounded-lg border border-border-subtle bg-surface-floating flex items-center justify-between">
                      <span>{t("SSH / QMP", "SSH / QMP")}</span>
                      <span className="font-mono font-semibold">127.0.0.1:{wizSshPort}</span>
                    </div>
                    <div className="p-2.5 rounded-lg border border-border-subtle bg-surface-floating flex items-center justify-between">
                      <span>{t("磁盘安全", "Disk Safety")}</span>
                      <Badge variant="dot" size="sm" status="success">qcow2 CoW</Badge>
                    </div>
                  </div>
                </>
              )}

              {step === 8 && (
                <>
                  <div className="text-body font-semibold">{t("步骤 9/9 · 保存为可复用构建模板", "Step 9/9 · Save as Reusable Build Template")}</div>
                  <label className="flex flex-col gap-1 text-label text-fg-muted">
                    {t("模板角色 / 标签", "Template Role / Tag")}
                    <Input size="sm" value={wizRole} onChange={(e) => setWizRole(e.target.value)} />
                  </label>
                  <Alert status="info">
                    <AlertIcon><KenseIcons.info /></AlertIcon>
                    <AlertTitle>{t("将通过 qemu-img 创建真实稀疏 qcow2 磁盘并写入 build.db", "Creates a real sparse qcow2 disk via qemu-img and registers in build.db")}</AlertTitle>
                  </Alert>
                </>
              )}
            </div>

            {err && (
              <Alert status="danger">
                <AlertIcon><KenseIcons.alert /></AlertIcon>
                <AlertTitle>{err}</AlertTitle>
              </Alert>
            )}
          </div>

          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            <div className="flex items-center gap-2">
              {step > 0 && (
                <Button variant="tertiary" onClick={() => setStep((s) => s - 1)}>
                  {t("上一步", "Previous")}
                </Button>
              )}
              {step < WIZ_STEPS.length - 1 ? (
                <Button variant="primary" onClick={() => setStep((s) => s + 1)}>
                  {t("下一步", "Next")}
                </Button>
              ) : (
                <Button variant="primary" disabled={busy || !wizName.trim()} onClick={() => void handleCreateVm()}>
                  {busy ? t("创建中…", "Creating…") : t("创建并注册模板", "Create & Register")}
                </Button>
              )}
            </div>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 2. Import Existing VM Root */}
      <Dialog open={dialog.type === "import"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-md" aria-label={t("导入已有虚拟机", "Import VMs")}>
          <DialogHeader>
            <DialogTitle>{t("导入本机已有 QEMU 虚拟机目录", "Import Existing QEMU VM Directory")}</DialogTitle>
            <DialogDescription>
              {t("无损扫描并导入已有虚拟机（不会修改或重启运行中的 VM）。", "Non-destructively scans and registers existing VMs without touching live instances.")}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <Input size="sm" value={vmRoot} onChange={(e) => setVmRoot(e.target.value)} placeholder="/Volumes/GXF-Q-8T/kact-vms" />
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            <Button variant="primary" disabled={busy} onClick={() => void handleImport()}>
              {busy ? t("扫描中…", "Scanning…") : t("导入虚拟机", "Import VMs")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 3. CoW Clone VM */}
      <Dialog open={dialog.type === "clone"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-md" aria-label={t("克隆虚拟机", "Clone VM")}>
          <DialogHeader>
            <DialogTitle>{t("CoW 增量克隆虚拟机", "CoW Overlay Clone VM")}</DialogTitle>
            <DialogDescription>
              {dialog.type === "clone" && t(`基于 ${dialog.vm.name} 的只读 backing file 创建增量磁盘`, `Create a qcow2 CoW overlay backed by ${dialog.vm.name}`)}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("新虚拟机名称", "New VM Name")}
              <Input size="sm" value={cloneName} onChange={(e) => setCloneName(e.target.value)} />
            </label>
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("SSH 端口", "SSH Port")}
              <Input size="sm" type="number" value={clonePort} onChange={(e) => setClonePort(Number(e.target.value))} />
            </label>
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("目标目录", "Target Directory")}
              <Input size="sm" value={cloneDir} onChange={(e) => setCloneDir(e.target.value)} />
            </label>
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            <Button variant="primary" disabled={busy || !cloneName.trim()} onClick={() => void handleClone()}>
              {busy ? t("克隆中…", "Cloning…") : t("创建 CoW 克隆", "Create Clone")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 4. Snapshot / Restore */}
      <Dialog open={dialog.type === "snapshot"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-md" aria-label={t("快照管理", "Snapshot Manager")}>
          <DialogHeader>
            <DialogTitle>{t("qcow2 快照与恢复", "qcow2 Snapshot & Restore")}</DialogTitle>
            <DialogDescription>
              {dialog.type === "snapshot" && `${dialog.vm.name} · ${dialog.vm.diskPath || "qcow2"}`}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <label className="flex flex-col gap-1 text-label text-fg-muted">
              {t("快照名称", "Snapshot Name")}
              <Input size="sm" value={snapName} onChange={(e) => setSnapName(e.target.value)} />
            </label>
            <Switch checked={snapRestore} onCheckedChange={setSnapRestore} label={t("恢复到该快照（取消勾选则为创建新快照）", "Restore this snapshot (uncheck to create)")} />
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            <Button variant={snapRestore ? "destructive" : "primary"} disabled={busy || !snapName.trim()} onClick={() => void handleSnapshot()}>
              {busy ? t("执行中…", "Running…") : snapRestore ? t("恢复快照", "Restore") : t("创建快照", "Create Snapshot")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 5. Probe & Console */}
      <Dialog open={dialog.type === "console"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent size="lg" className="max-w-2xl" aria-label={t("控制台与探针", "VM Probe & Console")}>
          <DialogHeader>
            <DialogTitle>
              {dialog.type === "console" ? `${dialog.vm.name} · ${t("QMP 探针与串口控制台", "QMP Probe & Serial Console")}` : ""}
            </DialogTitle>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            {busy ? (
              <div className="py-8 text-center text-label text-fg-subtle">{t("正在探测 QMP 与 SSH 端口…", "Probing QMP and SSH banner…")}</div>
            ) : (
              <>
                <div className="flex flex-wrap gap-2">
                  <Badge variant="dot" size="sm" status={statusToBadge(String(probeData?.state || "stopped"))}>
                    State: {String(probeData?.state || "stopped")}
                  </Badge>
                  <Badge variant="solid" size="sm" status={probeData?.qmpReachable ? "success" : "neutral"}>
                    QMP: {String(probeData?.qmpStatus || "offline")}
                  </Badge>
                  <Badge variant="solid" size="sm" status={probeData?.sshTcpReachable ? "success" : "neutral"}>
                    SSH TCP: {probeData?.sshTcpReachable ? "reachable" : "closed"}
                  </Badge>
                </div>
                {Boolean(consoleData?.kactSshHint) && (
                  <div className="flex flex-col gap-1.5">
                    <div className="flex items-center justify-between gap-2 px-3 py-2 rounded-lg border border-border bg-surface-base font-mono text-label">
                      <span className="truncate">{String(consoleData?.kactSshHint)}</span>
                      <Button
                        variant="ghost"
                        size="xs"
                        leadingIcon={KenseIcons.copy}
                        onClick={() => {
                          navigator.clipboard?.writeText(String(consoleData?.kactSshHint || ""));
                          toast(t("已复制 kact vm ssh 命令", "Copied kact vm ssh command"));
                        }}
                      >
                        {t("复制 SSH", "Copy SSH")}
                      </Button>
                    </div>
                    {Boolean(consoleData?.kactCpHint) && (
                      <div className="flex items-center justify-between gap-2 px-3 py-1.5 rounded-lg border border-border-subtle bg-surface-base font-mono text-label text-fg-subtle">
                        <span className="truncate">{String(consoleData?.kactCpHint)}</span>
                        <Button
                          variant="ghost"
                          size="xs"
                          leadingIcon={KenseIcons.copy}
                          onClick={() => {
                            navigator.clipboard?.writeText(String(consoleData?.kactCpHint || ""));
                            toast(t("已复制 kact vm cp 命令", "Copied kact vm cp command"));
                          }}
                        >
                          {t("复制 CP", "Copy CP")}
                        </Button>
                      </div>
                    )}
                  </div>
                )}
                {Boolean(consoleData?.sshHint) && (
                  <div className="flex items-center justify-between gap-2 px-3 py-1.5 rounded-lg border border-border-subtle bg-surface-base font-mono text-label text-fg-subtle">
                    <span className="truncate">{String(consoleData?.sshHint)}</span>
                    <Button
                      variant="ghost"
                      size="xs"
                      leadingIcon={KenseIcons.copy}
                      onClick={() => {
                        navigator.clipboard?.writeText(String(consoleData?.sshHint || ""));
                        toast(t("已复制原始 SSH 命令", "Copied raw SSH command"));
                      }}
                    >
                      {t("原始 SSH", "Raw SSH")}
                    </Button>
                  </div>
                )}
                <div className="flex items-center justify-between gap-2">
                  <span className="text-label text-fg-subtle font-mono">console.log (tail {consoleTailLines})</span>
                  <div className="flex items-center gap-1.5">
                    <Button
                      variant="ghost"
                      size="xs"
                      onClick={() => {
                        const next = consoleTailLines === 120 ? 500 : 120;
                        setConsoleTailLines(next);
                        if (dialog.type === "console") void loadConsoleAndLogs(dialog.vm.name, next);
                      }}
                    >
                      {consoleTailLines === 120 ? "500 lines" : "120 lines"}
                    </Button>
                    <Button
                      variant="tertiary"
                      size="xs"
                      leadingIcon={KenseIcons.refresh}
                      onClick={() => {
                        if (dialog.type === "console") void loadConsoleAndLogs(dialog.vm.name, consoleTailLines);
                      }}
                    >
                      {t("刷新日志", "Refresh")}
                    </Button>
                  </div>
                </div>
                <pre className="code-pre">
                  {String(consoleData?.consoleTail || t("(暂无串口输出日志)", "(No serial console output yet)"))}
                </pre>
              </>
            )}
          </div>
          <DialogFooter>
            <Button variant="primary" onClick={onClose}>{t("关闭", "Close")}</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 6. Read-only SSH Smoke */}
      <Dialog open={dialog.type === "smoke"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-lg" aria-label={t("只读 SSH 冒烟测试", "Read-Only SSH Smoke")}>
          <DialogHeader>
            <DialogTitle>{dialog.type === "smoke" ? `${dialog.vm.name} · ${t("只读 SSH 连通性测试", "Read-Only SSH Smoke Check")}` : ""}</DialogTitle>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            {busy ? (
              <div className="py-6 text-center text-label text-fg-subtle">{t("正在执行只读 uname / 磁盘检查…", "Running read-only uname / disk check…")}</div>
            ) : err ? (
              <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>
            ) : (
              <pre className="code-pre">{JSON.stringify(smokeData, null, 2)}</pre>
            )}
          </div>
          <DialogFooter>
            <Button variant="primary" onClick={onClose}>{t("关闭", "Close")}</Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 7. Stop / Stop All Danger Confirmation */}
      <Dialog open={dialog.type === "stop" || dialog.type === "stopAll"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-md" aria-label={t("停止虚拟机确认", "Stop VM Confirmation")}>
          <DialogHeader>
            <DialogTitle>
              {dialog.type === "stopAll"
                ? t("停止全部 QEMU 虚拟机", "Stop All QEMU Virtual Machines")
                : dialog.type === "stop"
                  ? t(`停止虚拟机 ${dialog.vm.name}`, `Stop VM ${dialog.vm.name}`)
                  : ""}
            </DialogTitle>
            <DialogDescription>
              {t(
                "默认优先通过 QMP 发送 ACPI 优雅关机信号以保护 qcow2 文件系统一致性。",
                "Uses QMP graceful ACPI powerdown by default to preserve qcow2 filesystem integrity.",
              )}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <Switch checked={forceStop} onCheckedChange={setForceStop} label={t("强制关闭 (SIGKILL / QMP quit)", "Force terminate (SIGKILL / QMP quit)")} />
            {err && (
              <Alert status="danger">
                <AlertIcon><KenseIcons.alert /></AlertIcon>
                <AlertTitle>{err}</AlertTitle>
                <AlertDescription>{t("请检查是否存在未释放的活跃构建租约。", "Verify no active build leases hold this VM.")}</AlertDescription>
              </Alert>
            )}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            <Button variant="destructive" disabled={busy} onClick={() => void handleStop()}>
              {busy ? t("停止中…", "Stopping…") : t("确认停止", "Confirm Stop")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 8. Start VM Options (--ram override + --wait readiness + 429 Budget Breakdown) */}
      <Dialog open={dialog.type === "start"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-lg" aria-label={t("启动参数与内存预算", "Start VM Options & Budget")}>
          <DialogHeader>
            <DialogTitle>
              {dialog.type === "start" ? `${t("调配启动", "Start Options")} · ${dialog.vm.name}` : ""}
            </DialogTitle>
            <DialogDescription>
              {t(
                "支持本次启动临时覆盖内存 (--ram) 以及等待 QMP + SSH + cloud-init 真正就绪 (--wait)。",
                "Override RAM temporarily (--ram) or wait for QMP + SSH + cloud-init readiness (--wait).",
              )}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            {budgetRej?.budget && (
              <Alert status="warning">
                <AlertIcon><KenseIcons.alert /></AlertIcon>
                <AlertTitle>{t(`内存准入拒绝 (${budgetRej.reason || "host_ram_limit"})`, `Budget Rejected (${budgetRej.reason || "host_ram_limit"})`)}</AlertTitle>
                <AlertDescription>
                  <div className="grid grid-cols-2 gap-1.5 mt-2 font-mono text-label">
                    <div>{t("硬占用", "Used")}: {budgetRej.budget.usedRamMb} MiB</div>
                    <div>{t("可回收缓存", "Reclaimable")}: {budgetRej.budget.reclaimableRamMb} MiB</div>
                    <div>{t("宿主机预留", "Reserve")}: {budgetRej.budget.reserveRamMb} MiB</div>
                    <div>{t("请求内存", "Requested")}: {budgetRej.budget.requestedRamMb} MiB</div>
                    <div>{t("最大可放行", "Max Admissible")}: {budgetRej.budget.maxAdmissibleRamMb} MiB</div>
                    <div>{t("压力等级", "Pressure")}: L{budgetRej.budget.vmPressureLevel}</div>
                  </div>
                </AlertDescription>
              </Alert>
            )}
            <div className="flex flex-col gap-1.5">
              <label className="text-label text-fg-muted">{t("本次启动内存 (MiB)", "Boot RAM Override (MiB)")}</label>
              <div className="flex items-center gap-2">
                <Input size="sm" type="number" value={startRamMb} onChange={(e) => setStartRamMb(Number(e.target.value))} />
                {[2048, 4096, 6144].map((mb) => (
                  <Button key={mb} variant={startRamMb === mb ? "primary" : "tertiary"} size="xs" onClick={() => setStartRamMb(mb)}>
                    {mb / 1024}G
                  </Button>
                ))}
              </div>
            </div>
            <div className="flex items-center justify-between gap-3">
              <Switch checked={startWait} onCheckedChange={setStartWait} label={t("等待 QMP + SSH + cloud-init 就绪 (--wait)", "Wait for QMP + SSH + cloud-init ready (--wait)")} />
              {startWait && (
                <Input size="sm" className="w-24" type="number" value={startTimeout} onChange={(e) => setStartTimeout(Number(e.target.value))} />
              )}
            </div>
            {err && !budgetRej?.budget && (
              <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>
            )}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            {budgetRej?.budget && budgetRej.budget.maxAdmissibleRamMb >= 1024 && (
              <Button
                variant="tertiary"
                disabled={busy}
                onClick={() => {
                  const safeMb = Math.max(1024, Math.floor((budgetRej.budget?.maxAdmissibleRamMb || 2048) / 512) * 512);
                  setStartRamMb(safeMb);
                  void handleStartWithOpts(safeMb);
                }}
              >
                {t(`按 ${Math.max(1024, Math.floor((budgetRej.budget.maxAdmissibleRamMb || 2048) / 512) * 512)} MiB 降配重试`, `Retry at ${Math.max(1024, Math.floor((budgetRej.budget.maxAdmissibleRamMb || 2048) / 512) * 512)} MiB`)}
              </Button>
            )}
            <Button variant="primary" disabled={busy} onClick={() => void handleStartWithOpts()}>
              {busy ? (startWait ? t("等待 SSH 就绪…", "Waiting for SSH…") : t("启动中…", "Starting…")) : t("立即启动", "Start VM")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 9. Remove VM Dialog (rm --purge --force) */}
      <Dialog open={dialog.type === "rm"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent className="max-w-md" aria-label={t("删除虚拟机", "Remove VM")}>
          <DialogHeader>
            <DialogTitle>{dialog.type === "rm" ? `${t("删除虚拟机", "Remove VM")} · ${dialog.vm.name}` : ""}</DialogTitle>
            <DialogDescription>
              {t("删除 build.db 注册记录与可写 Layer 2 增量盘。独立缓存盘与共享模板盘不会被删除。", "Deletes build.db record and writable Layer 2 overlay. Shared templates and detached cache volumes are preserved.")}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <Switch checked={rmPurge} onCheckedChange={setRmPurge} label={t("同时清理整个 VM 目录（--purge：删除 seed.iso、密钥、日志、vars.fd）", "Purge entire VM directory (--purge: seed.iso, keys, logs, vars.fd)")} />
            <Switch checked={rmForce} onCheckedChange={setRmForce} label={t("若正在运行或持有租约，先强制关机 (--force)", "Force-stop first if running or leased (--force)")} />
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("取消", "Cancel")}</Button>
            <Button variant="destructive" disabled={busy} onClick={() => void handleRmVm()}>
              {busy ? t("删除中…", "Removing…") : t("确认删除", "Confirm Remove")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 10. Orphan Template GC Dialog */}
      <Dialog open={dialog.type === "gc"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent size="lg" className="max-w-2xl" aria-label={t("孤儿模板回收", "VM Template GC")}>
          <DialogHeader>
            <DialogTitle>{t("孤儿模板磁盘回收 (kact vm gc)", "Orphan Template Garbage Collection")}</DialogTitle>
            <DialogDescription>
              {t("自动沿 qemu-img backing-chain 追踪所有活跃虚拟机引用，仅清理无主的 os-*.qcow2 / tpl-*.qcow2。", "Traces active qemu-img backing chains and reclaims only unreferenced os-*.qcow2 / tpl-*.qcow2 templates.")}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <div className="flex items-center gap-2">
              <Input size="sm" value={gcVmRoot} onChange={(e) => setGcVmRoot(e.target.value)} placeholder={t("可选：覆盖 VM_ROOT 路径（留空使用默认）", "Optional: override VM_ROOT path")} />
              <Button variant="tertiary" size="sm" disabled={busy} onClick={() => void handleRunGc(true)}>
                {t("预检扫描", "Scan Dry-Run")}
              </Button>
            </div>
            {gcData && (
              <div className="flex flex-col gap-2">
                <div className="flex flex-wrap items-center gap-2 text-label font-mono">
                  <Badge variant="solid" size="sm" color="gray">Root: {gcData.vmRoot}</Badge>
                  <Badge variant="solid" size="sm" status="success">{t("保留活跃模板", "Kept")}: {gcData.kept}</Badge>
                  <Badge variant="solid" size="sm" status={(gcData.removed?.length || 0) > 0 ? "warning" : "neutral"}>
                    {gcData.dryRun ? t("待回收孤儿", "Orphans") : t("已回收", "Removed")}: {gcData.removed?.length || 0} ({fmtBytes(gcData.reclaimedBytes)})
                  </Badge>
                </div>
                {(gcData.removed || []).length > 0 ? (
                  <pre className="code-pre">
                    {gcData.removed.map((r) => `${r.file}  (${fmtBytes(r.bytes)})`).join("\n")}
                  </pre>
                ) : (
                  <div className="py-4 text-center text-label text-fg-subtle border border-border-subtle rounded-lg">
                    {t("未发现无主孤儿模板文件，磁盘干净。", "No unreferenced orphan templates found.")}
                  </div>
                )}
              </div>
            )}
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("关闭", "Close")}</Button>
            <Button variant="destructive" disabled={busy || !gcData || (gcData.removed?.length || 0) === 0 || !gcData.dryRun} onClick={() => void handleRunGc(false)}>
              {busy ? t("清理中…", "Reclaiming…") : t("确认回收孤儿模板", "Reclaim Orphans")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 11. Windows 11 Compliance Wizard (init-windows) */}
      <Dialog open={dialog.type === "initWindows"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent size="lg" className="max-w-2xl" aria-label={t("Windows 11 合规向导", "Windows 11 Compliance Wizard")}>
          <DialogHeader>
            <DialogTitle>{t("Windows 11 合规一键引导向导", "Windows 11 Licensed-ISO Setup Wizard")}</DialogTitle>
            <DialogDescription>
              {t(
                "严守 local-licensed-iso 合规红线（绝不盗链微软 ISO），自动探测 swtpm/EDK2、拉取官方 virtio-win.iso 并生成含 OpenSSH + WebView2 Runtime 的 autounattend.xml 与 seed.iso。",
                "Enforces local-licensed-iso compliance, probes swtpm/EDK2, fetches official virtio-win.iso, and builds autounattend.xml (OpenSSH + WebView2) + seed.iso.",
              )}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <label className="flex flex-col gap-1 text-label text-fg-muted">
                {t("虚拟机名称", "VM Name")}
                <Input size="sm" value={winName} onChange={(e) => setWinName(e.target.value)} placeholder="win11-x64" />
              </label>
              <label className="flex flex-col gap-1 text-label text-fg-muted">
                {t("VM 存储根目录（可选）", "VM Root Override (optional)")}
                <Input size="sm" value={winRoot} onChange={(e) => setWinRoot(e.target.value)} placeholder="/Volumes/NVMe/kact-vms" />
              </label>
              <label className="flex flex-col gap-1 text-label text-fg-muted sm:col-span-2">
                {t("本机正版 Windows 11 ISO 路径（必填）", "Local Licensed Windows 11 ISO Path (required)")}
                <Input size="sm" value={winIso} onChange={(e) => setWinIso(e.target.value)} placeholder="~/Downloads/Win11_24H2_x64.iso" />
              </label>
            </div>
            <Switch checked={winDryRun} onCheckedChange={setWinDryRun} label={t("仅预检依赖与路径（取消勾选将下载 virtio-win.iso、生成 seed.iso 并注册 VM）", "Dry-run preflight only (uncheck to fetch virtio-win.iso, build seed.iso & register VM)")} />
            {winRes && (
              <div className="flex flex-col gap-2 p-3 rounded-lg border border-border bg-surface-base">
                <div className="flex flex-wrap gap-1.5">
                  <Badge variant="solid" size="sm" status="info">{winRes.compliance}</Badge>
                  <Badge variant="dot" size="sm" status={winRes.isoFound ? "success" : "warning"}>ISO: {winRes.isoFound ? "found" : "missing"}</Badge>
                  <Badge variant="dot" size="sm" status={winRes.prereqs.swtpm ? "success" : "danger"}>swtpm</Badge>
                  <Badge variant="dot" size="sm" status={winRes.prereqs.qemuX86_64 ? "success" : "danger"}>qemu-x86_64</Badge>
                  <Badge variant="dot" size="sm" status={winRes.prereqs.edk2Firmware ? "success" : "warning"}>EDK2 UEFI</Badge>
                  <Badge variant="dot" size="sm" status={winRes.prereqs.virtioWinIso ? "success" : "neutral"}>virtio-win.iso</Badge>
                </div>
                {winRes.installHints && winRes.installHints.length > 0 && (
                  <div className="font-mono text-label text-fg-muted">Install: {winRes.installHints.join(" && ")}</div>
                )}
                {winRes.nextStep && (
                  <div className="font-mono text-label text-fg-subtle">Next: {winRes.nextStep}</div>
                )}
              </div>
            )}
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("关闭", "Close")}</Button>
            <Button variant="primary" disabled={busy || !winIso.trim()} onClick={() => void handleInitWindows()}>
              {busy ? t("执行中…", "Running…") : winDryRun ? t("运行预检", "Run Preflight") : t("生成并注册 Windows VM", "Initialize & Register")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>

      {/* 12. Tier-1 Cross-Platform Windows PE Pre-Check Dialog (verify-win-pe) */}
      <Dialog open={dialog.type === "verifyWinPe"} onOpenChange={(o) => !o && onClose()}>
        <DialogContent size="lg" className="max-w-3xl" aria-label={t("Windows PE 轻量交叉预检", "Tier-1 Windows PE Pre-Check")}>
          <DialogHeader>
            <DialogTitle>{t("Windows PE 轻量交叉预检（Tier-1）", "Tier-1 Cross-Platform Windows PE Pre-Check")}</DialogTitle>
            <DialogDescription>
              {t(
                "基于 7z + llvm-readobj + 可选 Wine 完成 NSIS 解包字节核对与 COFF 零 vcruntime140.dll 审计（明确区分于原生 Windows GUI 验收）。",
                "Uses 7z + llvm-readobj + optional Wine for NSIS unpack hashing and zero-vcruntime140.dll COFF import audit (distinct from native Windows GUI acceptance).",
              )}
            </DialogDescription>
          </DialogHeader>
          <div className="flex flex-col gap-3">
            <Alert status="info">
              <AlertIcon><KenseIcons.info /></AlertIcon>
              <AlertTitle>{t("Tier-1 交叉预检层：无 Windows ISO 时可先行拦截 CRT 依赖与打包损坏，不能替代原生 Windows GUI 验收。", "Tier-1 Cross Pre-Check: catches CRT & packaging regressions without a Windows ISO; distinct from native Windows GUI sign-off.")}</AlertTitle>
            </Alert>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <label className="flex flex-col gap-1 text-label text-fg-muted sm:col-span-2">
                {t("Windows 安装包或 PE 二进制路径 (.exe / .zip)", "Windows Installer or PE Binary Path (.exe / .zip)")}
                <Input size="sm" value={pePath} onChange={(e) => setPePath(e.target.value)} placeholder="/path/to/app-setup-x64.exe" />
              </label>
              <label className="flex flex-col gap-1 text-label text-fg-muted">
                {t("执行环境（默认本机，或选择运行中的 Linux VM）", "Executor (Local Host or Running Linux VM)")}
                <Select size="sm" value={peVm || "__local__"} onValueChange={(v) => setPeVm(v === "__local__" ? "" : v)}>
                  <SelectTrigger className="w-full bg-surface-floating" />
                  <SelectContent>
                    <SelectItem value="__local__">{t("本机宿主机 (7z + llvm-readobj)", "Local Host (7z + llvm-readobj)")}</SelectItem>
                    {vms
                      .filter((v) => v.os === "linux")
                      .map((v) => (
                        <SelectItem key={v.name} value={v.name}>
                          VM: {v.name} ({v.arch} · {v.state})
                        </SelectItem>
                      ))}
                  </SelectContent>
                </Select>
              </label>
              <label className="flex flex-col gap-1 text-label text-fg-muted">
                {t("可选 Wine CLI/ACP 回归命令", "Optional Wine CLI/ACP Smoke Command")}
                <Input size="sm" value={peCliCmd} onChange={(e) => setPeCliCmd(e.target.value)} placeholder="app.exe --version" />
              </label>
            </div>
            {peRes && (
              <div className="flex flex-col gap-2 p-3 rounded-lg border border-border bg-surface-base">
                <div className="flex flex-wrap items-center gap-2">
                  <Badge variant="solid" size="sm" status="info">{peRes.tier}</Badge>
                  <Badge variant="solid" size="sm" status={peRes.zeroVcruntime140 ? "success" : "danger"}>
                    {peRes.zeroVcruntime140 ? t("零 vcruntime140.dll ✓", "Zero vcruntime140.dll ✓") : t("检测到 vcruntime140.dll ✗", "vcruntime140.dll Found ✗")}
                  </Badge>
                  {peRes.tools && (
                    <>
                      <Badge variant="dot" size="sm" status={peRes.tools.sevenZip ? "success" : "neutral"}>7z</Badge>
                      <Badge variant="dot" size="sm" status={peRes.tools.llvmReadobj ? "success" : "neutral"}>llvm-readobj</Badge>
                      <Badge variant="dot" size="sm" status={peRes.tools.wine ? "success" : "neutral"}>wine</Badge>
                    </>
                  )}
                  <span className="font-mono text-label text-fg-subtle">{fmtBytes(peRes.sizeBytes)} · {peRes.sha256.slice(0, 12)}…</span>
                </div>
                <pre className="code-pre">{JSON.stringify(peRes, null, 2)}</pre>
              </div>
            )}
            {err && <Alert status="danger"><AlertIcon><KenseIcons.alert /></AlertIcon><AlertTitle>{err}</AlertTitle></Alert>}
          </div>
          <DialogFooter>
            <Button variant="tertiary" onClick={onClose}>{t("关闭", "Close")}</Button>
            <Button variant="primary" disabled={busy || !pePath.trim()} onClick={() => void handleVerifyWinPe()}>
              {busy ? t("预检中…", "Verifying…") : t("运行 Tier-1 PE 预检", "Run Tier-1 Pre-Check")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </>
  );
}
