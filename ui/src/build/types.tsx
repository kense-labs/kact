import type { ReactNode } from "react";

export type ViewId =
  | "dev"
  | "overview"
  | "changes"
  | "projects"
  | "workflows"
  | "builds"
  | "detail"
  | "runners"
  | "vms"
  | "envs"
  | "artifacts"
  | "releases"
  | "cache"
  | "settings";

export interface HostTelemetry {
  ok?: boolean;
  cpuCores: number;
  totalRamMb: number;
  usedRamMb: number;
  reclaimableRamMb?: number;
  availableRamMb?: number;
  vmPressureLevel?: number;
  swapUsedMb: number;
  sysDiskFreeGb: number;
  dataDiskFreeGb: number;
  activeQemuProcs: number;
  activeQemuRssMb: number;
  sampledAtMs: number;
  policy: {
    reserveHostRamMb: number;
    maxGuestRamMb: number;
    maxParallelVms: number;
    swapPauseMb: number;
    minFreeDiskGb: number;
  };
}

export interface BudgetRejectionPayload {
  ok?: boolean;
  error?: string;
  reason?: string;
  hint?: string;
  budget?: {
    totalRamMb: number;
    usedRamMb: number;
    reclaimableRamMb: number;
    availableRamMb: number;
    reserveRamMb: number;
    requestedRamMb: number;
    maxAdmissibleRamMb: number;
    projectedRamMb: number;
    activeGuestRamMb: number;
    maxGuestRamMb: number;
    swapUsedMb: number;
    swapPauseMb: number;
    vmPressureLevel: number;
    freeDiskGb: number;
  };
}

export interface VmGcResponse {
  ok?: boolean;
  vmRoot: string;
  dryRun: boolean;
  removed: Array<{ file: string; bytes: number }>;
  removedCount?: number;
  kept: number;
  reclaimedBytes: number;
}

export interface WinInitResponse {
  ok?: boolean;
  name: string;
  compliance: string;
  dryRun: boolean;
  isoPath: string;
  isoFound: boolean;
  prereqs: {
    swtpm: boolean;
    qemuX86_64: boolean;
    qemuImg: boolean;
    edk2Firmware: boolean;
    virtioWinIso: boolean;
  };
  virtioWinPath?: string;
  virtioWarning?: string;
  autounattend?: string;
  seedIso?: string;
  sshKey?: string;
  registered?: boolean;
  installHints?: string[];
  nextStep?: string;
}

export interface WinPeVerifyResponse {
  ok?: boolean;
  tier: string;
  disclaimer: string;
  executorVm?: string;
  artifact: string;
  sha256: string;
  sizeBytes: number;
  tools?: {
    sevenZip: boolean;
    llvmReadobj: boolean;
    wine: boolean;
  };
  nsisExtracted?: boolean;
  zeroVcruntime140: boolean;
  peFiles?: Array<{
    path: string;
    bytes: number;
    sha256: string;
    coffInspected: boolean;
    importsVcruntime140: boolean;
  }>;
  wineCheck?: {
    ran: boolean;
    exitCode: number;
    output: string;
  };
  exitCode?: number;
  output?: string;
}

export interface BuildRun {
  id: number;
  project: string;
  version: string;
  gitRef: string;
  mode: string;
  targets: string;
  concurrency: number;
  runTests: boolean;
  codeSign: boolean;
  autoRelease: boolean;
  status: string;
  exitCode: number;
  startedAtMs: number;
  finishedAtMs: number;
}

export interface BuildJob {
  id: number;
  runId: number;
  jobKey: string;
  targetId: string;
  stage: number;
  runnerId: string;
  needs: string;
  status: string;
  exitCode: number;
  lastStepIdx: number;
  startedAtMs: number;
  finishedAtMs: number;
}

export interface BuildLogLine {
  seq: number;
  tsMs: number;
  job: string;
  step: string;
  level: string;
  line: string;
}

export interface OverviewData {
  ok?: boolean;
  stats: {
    running: number;
    succeeded: number;
    failed: number;
    totalRuns: number;
    vms: number;
    projects: number;
  };
  runs: BuildRun[];
  projects: Array<{ name: string; repo: string; rootDir: string; workflow: string; version: string }>;
  releases: Array<{ project: string; tag: string; commit: string; channel: string; status: string; phase: number }>;
}

export interface ProjectInfo {
  name: string;
  repo: string;
  rootDir: string;
  workflow: string;
  versionSource?: string;
  hasBuildKcl: boolean;
  hasWorkflow: boolean;
}

export interface WorkflowInfo {
  project: string;
  file: string;
  path: string;
  standardGha: boolean;
  crossBuild: boolean;
}

export interface DiffStatusFile {
  path: string;
  oldPath: string;
  xy: string;
  stagedStatus: string;
  unstagedStatus: string;
  staged: boolean;
  unstaged: boolean;
  untracked: boolean;
  conflict: boolean;
  additions: number;
  deletions: number;
  stagedAdditions: number;
  stagedDeletions: number;
  binary: boolean;
}

export interface DiffStatusResponse {
  ok?: boolean;
  isGitRepo: boolean;
  readOnly?: boolean;
  repoRoot: string;
  repoName?: string;
  branch?: string;
  headSha?: string;
  lastCommitMessage?: string;
  ahead?: number;
  behind?: number;
  fingerprint?: string;
  error?: string;
  summary?: {
    staged: number;
    unstaged: number;
    untracked: number;
    conflicts: number;
    totalFiles: number;
    additions: number;
    deletions: number;
  };
  files: DiffStatusFile[];
}

export interface DiffFileResponse {
  ok?: boolean;
  repoRoot: string;
  path: string;
  scope: string;
  commit: string;
  ignoreWs: boolean;
  context: number;
  fullContext: boolean;
  binary: boolean;
  truncated: boolean;
  additions: number;
  deletions: number;
  diff: string;
  error?: string;
}

export interface DiffLogEntry {
  sha: string;
  shortSha: string;
  parents?: string[];
  author: string;
  timestamp: number;
  refs: string;
  subject: string;
}

export interface DiffLogResponse {
  ok?: boolean;
  repoRoot: string;
  commits: DiffLogEntry[];
  error?: string;
}

export interface DiffCommitFile {
  status: string;
  path: string;
  oldPath: string;
  additions: number;
  deletions: number;
  binary: boolean;
}

export interface DiffCommitDetailResponse {
  ok?: boolean;
  repoRoot: string;
  commit: {
    sha: string;
    shortSha: string;
    author: string;
    email: string;
    timestamp: number;
    refs: string;
    subject: string;
    body: string;
  };
  summary: {
    totalFiles: number;
    additions: number;
    deletions: number;
  };
  files: DiffCommitFile[];
}

export interface DiffBranchItem {
  name: string;
  current?: boolean;
  sha: string;
  upstream?: string;
  timestamp: number;
  subject: string;
}

export interface DiffRefsResponse {
  ok?: boolean;
  repoRoot: string;
  branches: DiffBranchItem[];
  remotes: DiffBranchItem[];
  tags: DiffBranchItem[];
  error?: string;
}

export interface DiffCompareResponse {
  ok?: boolean;
  repoRoot: string;
  base: string;
  mergeBase: string;
  summary: {
    totalFiles: number;
    additions: number;
    deletions: number;
  };
  files: DiffCommitFile[];
  error?: string;
}

export interface DiffBlameLine {
  line: number;
  sha: string;
  shortSha: string;
  author: string;
  timestamp: number;
  summary: string;
  text: string;
}

export interface DiffBlameResponse {
  ok?: boolean;
  repoRoot: string;
  path: string;
  truncated: boolean;
  totalLines: number;
  lines: DiffBlameLine[];
  error?: string;
}

export interface DiffStashEntry {
  ref: string;
  sha: string;
  shortSha: string;
  timestamp: number;
  message: string;
}

export interface DiffStashesResponse {
  ok?: boolean;
  repoRoot: string;
  stashes: DiffStashEntry[];
  error?: string;
}

export interface DiffStashShowResponse {
  ok?: boolean;
  repoRoot: string;
  ref: string;
  path: string;
  additions?: number;
  deletions?: number;
  binary?: boolean;
  files: DiffCommitFile[];
  diff: string;
  error?: string;
}

export interface DiffBlobResponse {
  ok?: boolean;
  exists: boolean;
  path: string;
  rev: string;
  mime: string;
  encoding: "base64" | "utf8" | "none" | string;
  binary?: boolean;
  bytes: number;
  truncated?: boolean;
  data: string;
  error?: string;
}

export interface DiffSearchMatch {
  path: string;
  line: number;
  text: string;
}

export interface DiffSearchResponse {
  ok?: boolean;
  repoRoot: string;
  query: string;
  scope: string;
  matches: DiffSearchMatch[];
  error?: string;
}

export interface RunnerInfo {
  id: string;
  kind: string;
  os: string;
  arch: string;
  accel: string;
  accelRank: number;
  vcpus: number;
  ramMb: number;
  state: string;
  healthy: boolean;
  activeLeases: number;
  sshPort?: number;
  labels: string;
}

export interface QemuVm {
  name: string;
  os: string;
  osVer: string;
  arch: string;
  accel: string;
  machine: string;
  vcpus: number;
  ramMb: number;
  tpm: boolean;
  sshPort: number;
  state: string;
  pid: number;
  swtpmPid: number;
  activeLeases: number;
  diskPath: string;
  vmDir: string;
  labels: string;
  role: string;
  specHash?: string;
  osLayerHash?: string;
  toolsLayerHash?: string;
  cacheDiskPath?: string;
  vmMode?: string;
  idleTimeoutSec: number;
}

export interface VmIacEntry {
  name: string;
  os: string;
  arch: string;
  accel: string;
  mode: string;
  vcpus: number;
  ramMb: number;
  diskGb: number;
  baseKind: string;
  cacheVolume: string;
  cacheMount: string;
  specHash: string;
  osLayerHash: string;
  toolsLayerHash: string;
  localOsHash: string;
  localToolsHash: string;
  lockHash: string;
  action: "in_sync" | "lock_stale" | "rebuild_layer1" | "rebuild_full" | "missing_vm" | string;
  reason: string;
  needsLayer0: boolean;
  needsLayer1: boolean;
  lockDrifted: boolean;
  exportable: boolean;
  localExists: boolean;
  localState: string;
  activeLeases: number;
  provisionCount: number;
  verifyCount: number;
}

export interface VmIacDiffResponse {
  ok?: boolean;
  hasSpec: boolean;
  hasLock: boolean;
  hygiene: { clean: boolean; violations: number; firstViolation: string };
  vms: VmIacEntry[];
  summary: { total: number; inSync: number; drifted: number; missing: number };
}

export interface ToolProbe {
  name: string;
  locked: string;
  detected: string;
  status: "ok" | "drift" | "missing" | string;
}

export type EnvProfile = "default" | "rust-cross" | "tauri-cross";

export interface EnvProbeResponse {
  ok?: boolean;
  profile?: EnvProfile | string;
  summary: { ok: number; drift: number; missing: number };
  tools: ToolProbe[];
  warnings?: string[];
}

export interface ArtifactInfo {
  id: number;
  runId: number;
  project: string;
  version: string;
  targetId: string;
  kind: string;
  name: string;
  path: string;
  sha256: string;
  sizeBytes: number;
  signStatus: string;
  verified: boolean;
}

export interface ReleaseVerifyResponse {
  ok?: boolean;
  project: string;
  tag: string;
  commit: string;
  phase1Allowed: boolean;
  phase1Reason: string;
  phase2Allowed: boolean;
  phase2Reason: string;
  platforms: Array<{
    target: string;
    installer: boolean;
    archive: boolean;
    checksums: boolean;
    feed: boolean;
    testsPassed: boolean;
    signed: boolean;
  }>;
}

export interface CacheResponse {
  ok?: boolean;
  deep: boolean;
  pools: Array<{
    name: string;
    kind: string;
    path: string;
    sharedAcross: string;
    exists: boolean;
    measured: boolean;
    sizeMb: number;
  }>;
  totalMb: number;
}

export interface TargetSpec {
  id: string;
  os: "macos" | "windows" | "linux";
  titleZh: string;
  titleEn: string;
  arch: "ARM64" | "x64";
  execZh: string;
  execEn: string;
  accel: string;
  accelTone: "success" | "info" | "warning";
  artifacts: string;
  estMin: string;
  ramMb: number;
  vmHint?: string;
}

export const TARGETS: TargetSpec[] = [
  {
    id: "darwin-arm64",
    os: "macos",
    titleZh: "macOS ARM64",
    titleEn: "macOS ARM64",
    arch: "ARM64",
    execZh: "本机原生 (Apple Silicon)",
    execEn: "Local Native (Apple Silicon)",
    accel: "Native",
    accelTone: "success",
    artifacts: "DMG · ZIP",
    estMin: "~4m",
    ramMb: 0,
  },
  {
    id: "darwin-x64",
    os: "macos",
    titleZh: "macOS Intel",
    titleEn: "macOS Intel",
    arch: "x64",
    execZh: "本机交叉编译 (Rosetta / x86_64)",
    execEn: "Local Cross Compile (x86_64)",
    accel: "Cross Compile",
    accelTone: "info",
    artifacts: "DMG · ZIP",
    estMin: "~5m",
    ramMb: 0,
  },
  {
    id: "win32-arm64",
    os: "windows",
    titleZh: "Windows ARM64",
    titleEn: "Windows ARM64",
    arch: "ARM64",
    execZh: "Linux HVF 交叉编译 → Win QEMU 打包",
    execEn: "Linux HVF Cross → Win QEMU Package",
    accel: "QEMU HVF/TCG",
    accelTone: "warning",
    artifacts: "EXE · ZIP",
    estMin: "~9m",
    ramMb: 6144,
    vmHint: "win11-arm64",
  },
  {
    id: "win32-x64",
    os: "windows",
    titleZh: "Windows x64",
    titleEn: "Windows x64",
    arch: "x64",
    execZh: "Linux HVF 交叉编译 → Win x64 TCG 打包",
    execEn: "Linux HVF Cross → Win x64 TCG Package",
    accel: "QEMU TCG",
    accelTone: "warning",
    artifacts: "EXE · ZIP",
    estMin: "~14m",
    ramMb: 6144,
    vmHint: "win11-x64",
  },
  {
    id: "linux-arm64",
    os: "linux",
    titleZh: "Linux ARM64",
    titleEn: "Linux ARM64",
    arch: "ARM64",
    execZh: "本机 QEMU HVF 硬件虚拟化",
    execEn: "Local QEMU HVF Accelerated",
    accel: "QEMU HVF",
    accelTone: "success",
    artifacts: "AppImage · tar.gz",
    estMin: "~5m",
    ramMb: 6144,
    vmHint: "krun-arm64",
  },
  {
    id: "linux-x64",
    os: "linux",
    titleZh: "Linux x64",
    titleEn: "Linux x64",
    arch: "x64",
    execZh: "ARM64 HVF 交叉编译 → x64 TCG 打包验证",
    execEn: "ARM64 HVF Cross → x64 TCG Verify",
    accel: "QEMU TCG",
    accelTone: "warning",
    artifacts: "AppImage · tar.gz",
    estMin: "~8m",
    ramMb: 4096,
    vmHint: "linux-x64",
  },
];

export function OsGlyph({ os, size = 18 }: { os: "macos" | "windows" | "linux"; size?: number }): ReactNode {
  if (os === "macos") {
    return (
      <svg width={size} height={size} viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
        <path d="M18.71 19.5c-.83 1.24-1.71 2.45-3.05 2.47-1.34.03-1.77-.79-3.29-.79-1.53 0-2 .77-3.27.82-1.31.05-2.3-1.32-3.14-2.53C4.25 17 2.94 12.45 4.7 9.39c.87-1.52 2.43-2.48 4.12-2.51 1.28-.02 2.5.87 3.29.87.78 0 2.26-1.07 3.81-.91.65.03 2.47.26 3.64 1.98-.09.06-2.17 1.28-2.15 3.81.03 3.02 2.65 4.03 2.68 4.04-.03.07-.42 1.44-1.38 2.83M15.97 6.33c.64-.78 1.08-1.86.96-2.94-.93.04-2.06.62-2.72 1.4-.58.68-1.1 1.79-.96 2.84 1.04.08 2.08-.52 2.72-1.3" />
      </svg>
    );
  }
  if (os === "windows") {
    return (
      <svg width={size} height={size} viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
        <path d="M3 5.55 10.35 4.5v7.1H3V5.55Zm8.25-1.18L21 3v8.6h-9.75V4.37ZM3 12.4h7.35v7.1L3 18.45V12.4Zm8.25 0H21V21l-9.75-1.37V12.4Z" />
      </svg>
    );
  }
  return (
    <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <rect x="3" y="4" width="18" height="14" rx="2" />
      <path d="m7 9 3 2.5L7 14" />
      <path d="M12.5 14H17" />
      <path d="M8 21h8" />
      <path d="M12 18v3" />
    </svg>
  );
}

export function fmtDur(ms?: number): string {
  if (!ms || ms <= 0) return "—";
  if (ms < 1000) return `${ms}ms`;
  const s = Math.round(ms / 1000);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  const rem = s % 60;
  return `${m}m ${rem}s`;
}

export function fmtBytes(bytes?: number): string {
  if (!bytes || bytes <= 0) return "0 B";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

export function fmtTs(ms?: number): string {
  if (!ms) return "--:--:--";
  const d = new Date(ms);
  const p = (n: number) => String(n).padStart(2, "0");
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

export function statusToBadge(st: string): "success" | "danger" | "warning" | "info" | "neutral" {
  const s = (st || "").toLowerCase();
  if (s === "succeeded" || s === "ready" || s === "ok" || s === "published" || s === "signed") return "success";
  if (s === "failed" || s === "error" || s === "missing" || s === "interrupted") return "danger";
  if (s === "running" || s === "starting" || s === "stopping" || s === "busy" || s === "drift" || s === "pending" || s === "queued") return "warning";
  if (s === "cancelled" || s === "stopped" || s === "unsigned" || s === "draft") return "neutral";
  return "info";
}

export function statusDotClass(st: string): "ok" | "error" | "pending" | "neutral" {
  const b = statusToBadge(st);
  if (b === "success") return "ok";
  if (b === "danger") return "error";
  if (b === "warning") return "pending";
  return "neutral";
}

export function statusLabel(st: string, t: (zh: string, en: string) => string): string {
  const s = (st || "").toLowerCase();
  if (s === "succeeded") return t("成功", "succeeded");
  if (s === "running") return t("运行中", "running");
  if (s === "pending" || s === "queued") return t("排队中", s);
  if (s === "failed") return t("失败", "failed");
  if (s === "cancelled") return t("已取消", "cancelled");
  if (s === "interrupted") return t("已中断", "interrupted");
  if (s === "skipped") return t("已跳过", "skipped");
  if (s === "ready") return t("就绪", "ready");
  if (s === "busy") return t("繁忙", "busy");
  if (s === "starting") return t("启动中", "starting");
  if (s === "stopping") return t("停止中", "stopping");
  if (s === "stopped") return t("已停止", "stopped");
  if (s === "ok") return t("正常", "ok");
  if (s === "drift") return t("版本漂移", "drift");
  if (s === "missing") return t("缺失", "missing");
  if (s === "signed") return t("已签名", "signed");
  if (s === "unsigned") return t("未签名", "unsigned");
  return st || "—";
}

export function escapeHtml(s: string): string {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

export function hlJson(v: unknown): string {
  const txt = typeof v === "string" ? v : JSON.stringify(v, null, 2);
  return escapeHtml(txt).replace(
    /("(\\u[a-zA-Z0-9]{4}|\\[^u]|[^\\"])*"(\s*:)?|\b(true|false|null)\b|-?\d+(?:\.\d*)?(?:[eE][+-]?\d+)?)/g,
    (m) => {
      if (m.startsWith('"')) {
        return m.endsWith(":") ? `<span class="jk">${m}</span>` : `<span class="js">${m}</span>`;
      }
      if (m === "true" || m === "false" || m === "null") return `<span class="jb">${m}</span>`;
      return `<span class="jn">${m}</span>`;
    },
  );
}

export function hlYaml(raw: string): string {
  return raw
    .split("\n")
    .map((line) => {
      const esc = escapeHtml(line);
      if (/^\s*#/.test(esc)) return `<span class="jc">${esc}</span>`;
      const m = esc.match(/^(\s*-?\s*)([A-Za-z0-9_.-]+)(\s*:\s*)(.*)$/);
      if (m) {
        const val = m[4];
        const styledVal =
          val === "true" || val === "false"
            ? `<span class="jb">${val}</span>`
            : /^\d+(\.\d+)?$/.test(val)
              ? `<span class="jn">${val}</span>`
              : val
                ? `<span class="js">${val}</span>`
                : "";
        return `${m[1]}<span class="jk">${m[2]}</span>${m[3]}${styledVal}`;
      }
      return esc;
    })
    .join("\n");
}

export class ApiError extends Error {
  status: number;
  payload: Record<string, unknown>;
  constructor(message: string, status: number, payload: Record<string, unknown>) {
    super(message);
    this.status = status;
    this.payload = payload;
  }
}

function resolveApiPath(path: string): string {
  if (typeof location === "undefined") return path;
  const base = location.pathname.startsWith("/kact/") || location.pathname === "/kact" ? "/kact" : "";
  return base && path.startsWith("/") && !path.startsWith(`${base}/`) ? `${base}${path}` : path;
}

export async function apiGet<T>(path: string): Promise<T> {
  const res = await fetch(resolveApiPath(path), { cache: "no-store" });
  const data = await res.json();
  if (!res.ok && data && typeof data === "object" && "error" in data) {
    throw new ApiError(String((data as { error: unknown }).error), res.status, data as Record<string, unknown>);
  }
  if (!res.ok) throw new ApiError(`HTTP ${res.status}`, res.status, {});
  return data as T;
}

export async function apiPost<T>(path: string, body: Record<string, unknown> = {}): Promise<T> {
  const res = await fetch(resolveApiPath(path), {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Kact-Control": "1",
    },
    body: JSON.stringify(body),
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = data && typeof data === "object" && "error" in data ? String((data as { error: unknown }).error) : `HTTP ${res.status}`;
    throw new ApiError(err, res.status, (data && typeof data === "object" ? data : {}) as Record<string, unknown>);
  }
  return data as T;
}
