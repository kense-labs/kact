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
import { apiGet, apiPost, statusToBadge, type QemuVm } from "./types";

export type VmDialogMode =
  | { type: "" }
  | { type: "create" }
  | { type: "import" }
  | { type: "clone"; vm: QemuVm }
  | { type: "snapshot"; vm: QemuVm }
  | { type: "console"; vm: QemuVm }
  | { type: "smoke"; vm: QemuVm }
  | { type: "stop"; vm: QemuVm }
  | { type: "stopAll" };

interface VmDialogsProps {
  dialog: VmDialogMode;
  onClose: () => void;
  onRefresh: () => void;
  toast: (msg: string) => void;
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

export function VmDialogs({ dialog, onClose, onRefresh, toast, t }: VmDialogsProps) {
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

  // Console / Probe / Smoke outputs
  const [probeData, setProbeData] = useState<Record<string, unknown> | null>(null);
  const [consoleData, setConsoleData] = useState<Record<string, unknown> | null>(null);
  const [smokeData, setSmokeData] = useState<Record<string, unknown> | null>(null);

  useEffect(() => {
    setErr("");
    setBusy(false);
    setProbeData(null);
    setConsoleData(null);
    setSmokeData(null);
    if (dialog.type === "create") {
      setStep(0);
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
      const name = encodeURIComponent(dialog.vm.name);
      setBusy(true);
      Promise.all([
        apiGet<Record<string, unknown>>(`/api/vms/probe?name=${name}`).catch((e) => ({ error: String(e) })),
        apiGet<Record<string, unknown>>(`/api/vms/console?name=${name}`).catch((e) => ({ error: String(e) })),
      ]).then(([p, c]) => {
        setProbeData(p);
        setConsoleData(c);
        setBusy(false);
      });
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
                {Boolean(consoleData?.sshHint) && (
                  <div className="flex items-center justify-between gap-2 px-3 py-2 rounded-lg border border-border bg-surface-base font-mono text-label">
                    <span className="truncate">{String(consoleData?.sshHint)}</span>
                    <Button
                      variant="ghost"
                      size="xs"
                      leadingIcon={KenseIcons.copy}
                      onClick={() => {
                        navigator.clipboard?.writeText(String(consoleData?.sshHint || ""));
                        toast(t("已复制 SSH 命令", "Copied SSH command"));
                      }}
                    >
                      {t("复制", "Copy")}
                    </Button>
                  </div>
                )}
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
    </>
  );
}
