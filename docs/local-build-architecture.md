# kact 本地跨平台构建系统：目标技术架构设计

> **技术约束**：100% 纯 K（`klang >= 0.8.3`，当前实测 `v0.9.3`），沿用 `kact` 现有 **KBoot 4 层 DDD** 架构，零新增 Rust/Go/Node 后端服务，零新增 `vendor/` 副本（新增共享依赖经 `k.kcl` + `k.lock` 声明），**零 QEMU / 零 `swtpm` / 零 OrbStack / 零 GitHub 托管 Runner**——本地虚拟化、沙箱与容器全面由纯 K **`kvmm` + `knix`/`kx86` + `krun`** 承载。

---

## 1. 总体分层架构

新架构不是推倒重写，而是在 `kact` 现有核心引擎之上进行**三项结构性升级**：
1. **打通执行层**：将 `runner_env.k` 中的 `is_host` 二元分支抽象为统一的 **Executor 接口层**，把现有 Host、本地容器运行时、SSH 和新增的 本地虚拟化 / Cross 执行器全部收编到单工作流 DAG 调度之下。
2. **补齐调度与虚拟化底座**：在 `domain/` 层新增零 I/O 的 **资源预算调度策略**（防 32 GiB 宿主机内存抖动）与 **多标签 Runner 匹配器**，在 `infrastructure/` 层新增 **VM Manager**、**Toolchain Env Manager**、**Artifact & Release Manager**。
3. **状态持久化与单一统一控制台**：将 CI/Build/VM/Artifact/Release 状态从临时 `dev_state.db` 剥离至 `$HOME/.kact/build.db`（持久化 WAL），并将前端严格收敛为**唯一一份** `@kense/ui` Zeron 单文件嵌入式控制台（`src/interfaces/web_build_console.k`，统一承载 `kact dev` 开发运行、DiffCode 代码变更审阅与 6 架构构建中心；`kact dev` 默认自动打开浏览器并支持 `--no-open`）。

![KAct 统一 Dashboard · 开发运行与三支柱顶栏切换](screenshots/dev-logs.png)

```mermaid
flowchart TB
    subgraph Interfaces["Interfaces Layer (src/interfaces/)"]
        CLI["cli_router.k (kact dev / diff / build / vm / env / release / ui / up)"]
        API["control_api.k (:10350 HTTP/1.1 + ETag/304 + SSE + CSRF/Host Guard)"]
        UI["web_build_console.k (Single Unified 14-View Dashboard @kense/ui, Light/Dark, EN/ZH)"]
        KHUB["cloud_deploy_api.k (Optional KHub Pool Agent)"]
    end

    subgraph Application["Application Layer (src/application/)"]
        BORD["build_orchestrator.k (Matrix Run / Cross Pipeline / Resume)"]
        DEVAPP["dev_engine_service.k (Existing KCL Dev Loop)"]
    end

    subgraph Domain["Domain Layer — Zero I/O (src/domain/)"]
        RMATCH["runner_match_ctx.k (Multi-label runs-on & Cross-route Resolver)"]
        BUDGET["resource_budget_ctx.k (32GiB Pressure-Aware RAM / Swap Guard)"]
        VMFSM["vm_fsm_ctx.k (VM State Machine & Lease Rules)"]
        VMSPEC["vm_spec_ctx.k (Git Hygiene, 3-Layer CoW Diff & 403 Compliance)"]
        RELPOL["release_policy_ctx.k (6-Arch Completeness & 2-Phase Gate)"]
        EXIST_D["Existing: kcl_ctx / workspace_ctx / session_ctx / scheduler_ctx"]
    end

    subgraph CoreEngine["Workflow Engine Core (src/*.k)"]
        WF["yaml.k -> schema.k -> model.k -> planner.k -> expr.k"]
        RUN["runner.k (DAG Node Queue + Step Checkpoints + Masking)"]
        PROTO["artifacts.k (v4 Twirp/PB) & artifactcache.k (HTTP Range/GC)"]
    end

    subgraph Infrastructure["Infrastructure Layer (src/infrastructure/)"]
        KVMM["vm_runtime.k, kvmm_ctl.k, kvmm_vsock.k & vm_disk.k (Pure-K KVMM + Vsock + raw-cow + in-process vTPM2)"]
        VMIAC["vm_iac.k & vm_spec_store.k (cloudimg Mirrors + seed.iso + 3-Layer raw-cow + GC + Win PE)"]
        EXEC["executor.k (Host Native + KVMM Hybrid-Vsock + Knix Zero-HV + KRun OCI + Remote SSH)"]
        CONT["krun_builder.k (KRun CRI OCI Container Executor)"]
        ENV["env_manager.k (Toolchain Probe Profiles + PATH Conflict + Shared Cache)"]
        STORE["build_store.k (~/.kact/build.db WAL)"]
        METRICS["host_metrics.k (macOS vm_stat Reclaimable + vm_pressure_level + df)"]
        GHREL["github_release.k (gh / REST Upload + Retry + Public Probe)"]
    end

    CLI --> BORD & KVMM & VMIAC & GHREL & DEVAPP
    API --> BORD & KVMM & VMIAC & GHREL & STORE & METRICS
    UI --> API

    BORD --> WF & RUN & EXEC & RMATCH & BUDGET & STORE
    KVMM --> VMFSM & METRICS & STORE
    VMIAC --> VMSPEC & KVMM & STORE
    GHREL --> RELPOL & STORE

    RUN --> EXEC & PROTO
    EXEC --> KVMM & CONT
    BORD --> ENV
```

---

## 2. 八大核心子系统详细设计

### 2.1 Workflow Engine（工作流引擎）

在复用 `yaml.k`、`schema.k`、`model.k`、`planner.k`、`expr.k`、`runner.k` 基础上，做四项精准演进：

1. **节点级 DAG 就绪队列（替代粗粒度 Stage 屏障）**：
   - 现状 `planner.k` 按拓扑层级 `Stage` 分批，`runner.k:L2394` 必须等整个 Stage 内所有 Job 全部结束才进入下一 Stage。
   - 演进后：`linux-x64-cross` 一旦在 `krun-arm64` 上完成，`linux-x64-package` 立刻进入就绪队列，无需苦等同一层的 `win32-x64` 或 `darwin-x64` 完成，显著缩短关键路径墙钟时间。
2. **多标签 `runs-on` 集合匹配**：
   - 替换 `runner_env.k:L1022` 的“首标签命中”逻辑，改为调用领域层 `runner_match_ctx::match_runner(required_labels, runners)`：要求目标 Runner 标签集合**完全包含** Job `runs-on` 声明的所有标签（例如 `[self-hosted, windows, x64]`）。
3. **步骤级检查点与断点恢复（Resume from Failed Step）**：
   - 每次 Step 开始/结束将状态、耗时、退出码和输出变量快照写入 `build_steps` 表；当 `package` 或 `smoke` 步骤失败时，支持复用已完成的前置 `compile` 产物，从失败节点或失败步骤恢复执行。
4. **`workflow_dispatch` 输入与环境注入**：
   - 解析 `on.workflow_dispatch.inputs`（类型 `string`/`boolean`/`choice`/`environment` 及默认值），CLI（`--input k=v`）与 Web UI 构建中心表单统一绑定，消除目前手工拼 `--env KSTUDIO_TARGET=...` 的脆弱做法。

### 2.2 Build Scheduler（宿主机自适应资源感知调度器）

这是在 **8–16 GiB 轻薄本（如 M5 MacBook Air）至 32–512 GiB 工作站** 上稳定跑通跨平台构建与沙箱的核心模块（纯领域逻辑位于 `src/domain/resource_budget_ctx.k`，已通过 Native K SMT、TLA+ 与 CBMC 形式化验证）：

#### 宿主机物理内存自适应安全预算模型（`policy_for_host`）

| 宿主机档位 | OS 保留水位 | 客户机总上限 | 默认单机 RAM | 最大并发 VM | 最低磁盘余量 |
|------------|-------------|--------------|--------------|-------------|--------------|
| **16 GiB（如 M5 MacBook Air）** | **3.0 GiB** | **10.0 GiB** | **2.0 GiB**（支持 `--ram auto`） | **4**（+ 零虚拟化 `knix` 沙箱不占 VM 槽） | 15 GiB |
| **24 GiB** | **4.0 GiB** | **16.0 GiB** | **4.0 GiB** | **4** | 20 GiB |
| **32 GiB** | **6.0 GiB** | **20.0 GiB** | **4.0 GiB** | **4** | 25 GiB |
| **64–512 GiB** | **8.0 GiB** | `Total - 12 GiB` | **6.0 GiB** | `clamp(cores/2, 4, 32)` | 30 GiB |

- 支持环境变量覆写：`KACT_RESERVE_RAM_MB`、`KACT_MAX_GUEST_RAM_MB`、`KACT_MAX_PARALLEL_VMS`、`KACT_SWAP_PAUSE_MB`、`KACT_MIN_FREE_DISK_GB`。
- `knix` 零虚拟化沙箱（~32–256 MiB）不占用 VM 并发槽位与客户机 RAM 配额；KVMS v2 `MAP_PRIVATE` CoW 快照恢复享受共享页 50% 折扣。

#### 调度决策算法

1. **资源预留（Admission Control）**：
   - 每个待调度 Job 携带资源画像：`ResourceClaim { cpu_cores, ram_mb, is_vm, is_knix_sandbox, cow_shared_ram_mb }`。
   - 调度器在派发前实时查询 `host_metrics::sample_host()`（macOS `vm_stat` + `sysctl vm.swapusage` + `df` 可用空间）并结合 `resolve_host_policy()` 自适应准入，支持 `kact vm start <name> --ram auto` 自动贴合当前可用水位。
2. **亲和性与 VM 复用（VM Lease & Warm Reuse）**：
   - 同一物理 VM 被多个阶段复用时，调度器通过 **VM Lease 计数** 保持其热态运行，避免反复冷启动；Linux x64 自动启用 `kvmm --tso` 硬件 TSO + `binfmt_misc`（零 TCG），Windows x64 复用原生 HVF Windows 11 ARM64 + Prism，用完进入空闲倒计时关机释放内存。
3. **交叉编译路径自动改写（Cross-Route Planner）**：
   - 当某目标（如 `linux-x64`、`win32-x64`、`win32-arm64`）在 `infra.kcl` 中配置了 `cross_route`，调度器自动将其逻辑构建拆分为 **Stage A（HVF 交叉编译）→ Artifact 传输 → Stage B（目标 VM 原生打包/验证）**，并在 DAG 中可视化两个子节点的依赖边。

### 2.3 Unified Runner / Executor（统一执行器接口）

以纯 K 静态分发（Tagged Struct + Dispatch Table，零虚表/GC 开销）统一五类执行器，放置在 `src/executor.k`：

```k
// 核心类型设计（纯 K，零外部 C / QEMU 依赖）
let EXEC_LOCAL_NATIVE: i32 = 1;  // 本机 macOS/Linux/Windows 原生进程（默认注入 UTF-8 Locale）
let EXEC_KVMM_VM: i32      = 2;  // 本机托管纯 K KVMM 虚拟机（HVF + kvmm.sock + Hybrid-Vsock + --tso / --profile windows）
let EXEC_SSH_REMOTE: i32   = 3;  // 外部或跳板 SSH 构建节点（复用 ssh_runners.k）
let EXEC_CONTAINER: i32    = 4;  // 本地 KRun OCI 容器（复用 krun_builder.k）
let EXEC_CROSS_BRIDGE: i32 = 5;  // 组合执行器：Stage A 交叉编译节点 + Stage B 目标验证节点
let EXEC_KNIX_SANDBOX: i32 = 6;  // 纯 K Knix / kx86 Zero-HV 进程级沙箱与 x86_64 转译执行器

struct RunnerCapabilities {
    id: u8[..63] = "",
    kind: i32 = 0,
    os: u8[..15] = "",           // macos | linux | windows
    arch: u8[..15] = "",         // arm64 | x64
    accel: u8[..15] = "",        // native | hvf | knix | container | cross
    labels: u8[..255] = "",      // CSV: self-hosted,linux,arm64,vm,hvf,kvmm
    max_cpus: i32 = 4,
    ram_mb: i32 = 6144,
    supports_gui: bool = false,  // macOS 登录态签名 / Windows 桌面冒烟
    supports_artifact_http: bool = true,
}

struct ExecStepReq {
    run_id: i64 = 0,
    job_key: u8[..63] = "",
    step_idx: i32 = 0,
    shell: u8[..31] = "bash",    // bash | sh | pwsh | powershell | cmd
    workdir: u8[..255] = "",
    script: u8[>..] = [],
    env_kv_json: u8[>..] = [],
    timeout_sec: i32 = 3600,
    cancel_slot: i64 = -1,
}

struct ExecStepRes {
    exit_code: i32 = 0,
    timed_out: bool = false,
    cancelled: bool = false,
    duration_ms: i64 = 0,
    err_msg: u8[..255] = "",
}
```

每个执行器统一实现 9 个标准原语（由 `executor::dispatch_*` 路由）：
1. `capabilities(runner_id) -> RunnerCapabilities`（能力与平台架构声明）
2. `health_check(runner_id) -> HealthStatus`（QMP 存活 + SSH 连通 + 磁盘余量 + 工具链探针）
3. `prepare_session(runner_id, run_id, lease) -> SessionHandle`（必要时自动启动 本地 VM、恢复干净快照、注入反向 Artifact/Cache 隧道）
4. `upload(session, local_path, remote_path, mode)`（支持 git-archive / zstd 流 / virtiofs / SFTP）
5. `download(session, remote_path, local_path)`（产物与测试报告拉取 + SHA-256 即时校验）
6. `exec_step(session, req, log_sink) -> ExecStepRes`（流式 stdout/stderr 实时脱敏写入 SQLite + SSE 推送，支持 Windows UTF-16LE Base64 PowerShell）
7. `cancel(session)`（POSIX `SIGTERM`/`SIGKILL` 进程组，Windows `taskkill /T /F`，本地虚拟化 必要时 QMP reset）
8. `collect_artifacts(session, globs, artifact_store)`（对接 `artifacts.k` 登记 SHA-256 与元数据）
9. `cleanup_session(session, keep_warm)`（清理临时工作目录、归还 VM Lease、触发空闲关机计时器）

### 2.4 VM Manager（100% Pure-K Zero-QEMU 虚拟化管理）

详细设计见独立文档 [`vm-runner.md`](./vm-runner.md)。核心职责：
- 零破坏纳管历史 `<vm-root>` 虚拟机并通过纯 K `kact vm migrate` 只读转换为 `kvmm` `raw-cow`（零 `qemu-img`）。
- 统一采用 **`kvmm.sock` 零握手 JSON-RPC** 控制面与 **Hybrid-Vsock** 直连执行/传输通道，彻底移除 QMP、HMP、外部 `swtpm` 与 QEMU 依赖（由 `tests/check_zero_qemu.py` 强制门禁）。
- 原生支持 Linux ARM64 HVF、Linux x64（`kvmm --tso` 硬件 TSO + 纯 K `kx86-linux-arm64` `binfmt_misc`）、Windows 11 ARM64 + Prism x64（`kvmm --profile windows` 原生 HVF + 纯 K PCIe NVMe 1.4 + 进程内 vTPM 2.0 CRB + ACPI 6.4 + 独立 `AAVMF_CODE.fd`）。

### 2.5 Build Environment Manager（构建环境管理）

解决当前“宿主机工具版本（`zig 0.16.0` / `bun 1.4.2`）与项目锁定版本（`zig 0.17.1` / `bun 1.4.5`）漂移”及“VM 内手动装依赖易出错”的问题：

- **声明式环境画像（`ToolchainProfile`）**：覆盖 Rust (`rust-toolchain.toml`)、K/Klang (`>=0.8.3`)、LLVM/Clang 20、Zig、Node.js、Bun、Windows SDK + `cargo-xwin`、MSVC Build Tools、Inno Setup 6、Linux x64 `sysroot`、macOS SDK / Xcode Metal、代码签名/公证工具（`codesign`/`notarytool`）。
- **一致性巡检（`kact env check`）**：在构建启动前自动对选中目标执行只读探针（版本匹配、`rustup target`、sysroot 头库、`fxc-cache` 完整性、登录态签名证书与 `notarytool` profile 可用性），在 UI 卡片上直接显示“就绪 / 缺依赖 / 版本漂移”。
- **跨项目共享缓存池**：宿主机与 VM 内将 `CARGO_HOME`、`SCCACHE_DIR`、`XWIN_CACHE_DIR`、`BUN_INSTALL_CACHE_DIR`、Node-gyp headers、Linux x64 sysroot 统一映射到持久化命名目录，KStudio、KCode 等多项目共享编译与 SDK 缓存。

### 2.6 Artifact Manager（构建产物管理）

在复用 `src/artifacts.k`（v4 Twirp+Protobuf+HS256）的基础上，升级为**持久化产物仓库**（默认路径 `$KACT_DATA_DIR/artifacts`，可配置至外置 NVMe）：

- **客户机直连通道**：启动构建时，`artifacts.k` 绑定 `127.0.0.1:<port>`，并通过 本地虚拟化 SSH Reverse Forward (`-R 127.0.0.1:<port>:127.0.0.1:<port>`) 注入到 Linux/Windows 客户机环境中的 `ACTIONS_RUNTIME_URL` 和 `ACTIONS_RUNTIME_TOKEN`，使标准 `actions/upload-artifact@v4` 与 `download-artifact@v4` 在 VM 内原样工作。
- **结构化元数据索引（`build.db` `artifacts` 表）**：记录 `run_id`、`project`、`git_sha`、`version`、`os`、`arch`、`kind`（`installer` / `archive` / `update_feed` / `sbom` / `checksums` / `test_report` / `log`）、`sha256`、`size_bytes`、`sign_status`（`unsigned` / `adhoc` / `developer_id` / `notarized` / `authenticode`）、`verified`、`retention_days`、`storage_path`。
- **自动校验与保留策略**：入库即计算并持久化 SHA-256；支持按“保留最近 N 次构建 / 永久保留已发布 Release 资产”自动 GC 清理。

### 2.7 Release Manager（发布管理）

将 KStudio `macos-release` 中已验证的高安全性发布实践沉淀为 `kact` 通用能力（`src/application/release_service.k` + `src/infrastructure/github_release.k`）：

```mermaid
sequenceDiagram
    participant UI as kact Release UI / CLI
    participant Pol as release_policy_ctx.k (Domain)
    participant Art as Artifact Store
    participant GH as GitHub Releases API (gh)

    UI->>Pol: 1. 发起发布 (project, tag=v0.3.33, channel=stable/prerelease)
    Pol->>Art: 2. 校验 6 架构完整性矩阵 (commit一致 + SHA256 + 测试通过 + macOS已签名公证)
    Pol-->>UI: 缺项拦截 / 展示发布前差异预览与审批确认
    UI->>GH: 3. 精确推送 Git Tag (git push origin <sha>:refs/tags/<tag>) 并校验远端 SHA
    Note over UI,GH: 阶段一（二进制资产先行）：未全部上传校验前绝不发布更新清单
    UI->>GH: 4. 上传/补发 6 架构 DMG/ZIP/EXE/AppImage/tar.gz/SBOM/SHA256SUMS (失败指数退避重试)
    UI->>GH: 5. 校验远端 Release 资产列表与字节数/摘要一致
    Note over UI,GH: 阶段二（更新清单原子生效）：确保客户端不会读到指向 404 的 Feed
    UI->>GH: 6. 上传各平台 <target>.json 与 rolling pre-release Feed
    UI->>GH: 7. 公开 HTTPS 回读验证 (curl latest/download/<target>.json 逐字节比对)
    GH-->>UI: 8. 标记 Release = Published & Verified（保留备份支持一键回滚）
```

核心保障机制：
- **两阶段发布屏障**：强制先上传安装包并验证远端可达，再上传更新清单（`*.json`），彻底杜绝自动更新客户端拿到“清单已更新但安装包 404”的断链事故。
- **补发与回滚**：支持单架构补发（例如 macOS 已发，后续补传 Windows/Linux 资产并追加对应平台 Feed）与备份回滚（参考 `kstudio/port/tools/macos-release:L110-L118` 自动备份旧 Release JSON 与资产摘要）。

### 2.8 Observability（可观测性）

- **实时日志流**：Control API 新增 `GET /api/build/runs/:id/stream`（HTTP SSE 推送），前端断线可凭 `Last-Event-ID`（SQLite `seq`）无缝续传，消除纯轮询延迟。
- **结构化指标采集**：`host_metrics.k` 每 2 秒采样宿主机 CPU 负载、物理内存（Active/Wired/Compressed/Free）、Swap 使用量、系统盘与外置盘余量、活跃 虚拟机进程 RSS 与 QMP 状态、缓存命中率。
- **耗时分析与错误定位**：自动记录每个 Job/Step 的排队时间、VM 预热时间、传输时间、编译时间、测试时间；日志索引自动标注 `error:` / `FAILED` / `panic` 行号，支持一键跳转下一个错误。

---

## 3. 持久化数据存储架构（修复重启丢失痛点）

将状态库明确划分为**两层隔离**：

| 数据库 / 目录 | 路径 | 生命周期 | 核心表 / 内容 |
|---------------|------|----------|---------------|
| **全局持久控制面库** | `$HOME/.kact/build.db`（或 `$KACT_DATA_DIR/build.db`） | **永久持久**（绝不随 `kact up` 删除） | `projects`、`build_runs`、`build_jobs`、`build_steps`、`build_logs`（单行放宽至 4096B + 分块溢出）、`artifacts`、`releases`、`release_assets`、`cache_stats`、`audit_events` |
| **基础设施注册表** | `$HOME/.kact/runners.db`（已有） + `$HOME/.kact/vms.db`（新增） | **永久持久** | 兼容现有 `ssh_runners` 表；新增 `vm_vms`、`vm_snapshots`、`vm_leases`、`toolchain_probes` |
| **大体积二进制数据** | `<external-nvme>/kact-data/`（可配置） | **按保留策略 GC** | `vms/`（指向或兼容现有 `kact-vms`）、`artifacts/`、`cache/`（Actions Cache + sccache + xwin） |
| **Dev 临时会话库** | `<workspace>/.kact/dev_state.db` | 仅限 `kact up` 期间（保持现有行为） | `dev_session`、`dev_resources`、`dev_logs`、`dev_commands` |

---

## 4. 跨平台六架构构建数据流

```mermaid
flowchart LR
    SRC["Git Commit Snapshot (Source Tar / Worktree)"]

    SRC --> M1["macOS ARM64\nNative Host (M6)\nBuild -> Sign/Notarize -> Smoke"]
    SRC --> M2["macOS x64\nHost Cross (--target x86_64)\nBuild -> Sign/Notarize -> Rosetta Smoke"]

    SRC --> L1["Linux ARM64\nPure-K kvmm (HVF)\nBuild -> Package -> Smoke"]
    SRC --> L2A["Linux x64 [Stage A]\nPure-K kvmm (HVF)\nClang+Sysroot Cross Compile"]
    L2A -->|"zstd binary (~70MB)"| L2B["Linux x64 [Stage B]\nPure-K kvmm --tso + kx86\nbinfmt_misc Transparent x64 Smoke"]

    SRC --> W1A["Windows ARM64 [Stage A]\nPure-K kvmm (HVF)\ncargo-xwin aarch64-msvc"]
    W1A -->|"portable ZIP + SHA256"| W1B["Windows ARM64 [Stage B]\nPure-K kvmm --profile windows (HVF)\nNVMe + vTPM2 -> ISCC -> Smoke"]

    SRC --> W2A["Windows x64 [Stage A]\nPure-K kvmm (HVF)\ncargo-xwin x86_64-msvc"]
    W2A -->|"portable ZIP + SHA256"| W2B["Windows x64 [Stage B]\nPure-K kvmm Windows 11 + Prism x64\nNative HVF -> ISCC -> Smoke"]

    M1 & M2 & L1 & L2B & W1B & W2B --> ART["Local Artifact Store\nSHA-256 + SBOM + Reports"]
    ART --> REL["2-Phase Release Manager\nBinaries -> Verify -> Feeds -> Public Probe"]
```

---

## 5. 安全与可靠性架构

| 风险域 | 防护机制 | 实现锚点 |
|--------|----------|----------|
| **不可信工作流隔离** | 默认策略：非信任仓库或含 `pull_request` 的工作流禁止运行在 Host Native Runner，强制路由至隔离 本地虚拟化 CoW 快照盘或 本地容器运行时 限制容器（`--container-options-policy=restrict --container-daemon-socket=-`）。 | `docker_policy.k` + `runner_match_ctx.k` |
| **VM 与宿主机文件边界** | **禁止**把宿主机 `$HOME` 或 `/` 挂载进 VM；仅传递白名单源码包（类似 `kcode/scripts/vm-package.sh:L54` 的 `git ls-files` 白名单）或单一隔离构建目录；SSH 端口严格绑定 `127.0.0.1` 并禁用端口转发（`-o ClearAllForwardings=yes`）。 | `vm_manager.k` + `ssh_transport.k` |
| **SSH 密钥与主机指纹管理** | 每台 VM 生成独立 Ed25519 密钥对（`0600` 权限，位于 `<vm-dir>/id_ed25519`）与独立 `known_hosts`；执行器强制 `StrictHostKeyChecking=yes` + 校验解析地址为 `127.0.0.1`（防 DNS/别名劫持）。 | `ssh_transport.k` |
| **GitHub Token 管理** | 优先读取运行时环境变量或 `gh auth token`（经 macOS Keychain），绝不写入 `build.db`、日志或工作流文件；发布权限仅在 Release 阶段按需注入，构建步骤默认最小只读权限或无 Token。 | `cli.k` + `github_release.k` |
| **macOS 签名证书与 GUI 钥匙串** | 登录态钥匙串在纯后台/SSH 会话中处于锁定状态（`kstudio/docs/packaging.md:L66`）。`local_executor.k` 仅接受证书名 `IDENTITY` 与 `NOTARY_PROFILE` 名称，签名私钥永不导出；当检测到非 GUI 会话时自动阻断签名并提示用户或通过显式授权的 GUI 桥接执行。 | `local_executor.k` + `env_manager.k` |
| **Windows 签名证书** | 区分“开发/测试无签名构建”与“正式发布 Authenticode 签名”；正式发布阶段支持在宿主机（`osslsigncode` / HSM / 云 KMS）或受控 Windows 签名 VM 内注入短期凭证，私钥不落盘到测试 VM 镜像中。 | `release_service.k` |
| **日志敏感信息脱敏** | 复用 `logger::add_mask` + `mask_text`（长串优先替换，防子串逃逸），并扩展到 `build_store::append_log` 写入前与 SSE 输出前双道脱敏，自动注册 `GITHUB_TOKEN`、所有 `.secrets`、Apple App-Specific Password 及私钥头特征。 | `logger.k` + `build_store.k` |
| **构建缓存污染防护** | 缓存 Key 强制绑定 `(project, target_triple, rust_toolchain, lockfile_sha256, trust_tier)`；不可信 PR 分支仅可读主干缓存（Read-Only），禁止回写公共缓存池。 | `artifactcache.k` + `env_manager.k` |
| **镜像来源与完整性校验** | 所有 Ubuntu Cloud Image、Windows ESD/ISO、OVMF 固件与工具链下载均须通过 `SHA256SUMS` 校验（拒绝无校验和来源）；公开仓库绝不提交主机名、绝对路径、密码、密钥或 TPM 状态。 | `vm_manager.k` |
| **中断恢复与宿主机重启自愈** | `kact` 启动时扫描 `build.db` 中处于 `running` 的历史任务与 `vms.db` 中记录的 本地虚拟化 PID：存活 PID 重新接管监控，已消失 PID 标记为 `interrupted`（可一键“从中断步骤恢复”），并自动回收孤儿 `swtpm` 与残留租约。 | `build_orchestrator.k` + `vm_service.k` |
| **控制面网络安全** | 沿用 `control_api.k:L176-L221` 的本地 loopback 绑定、Host 头白名单、Origin 校验、`X-Kact-Control: 1` 头强制要求；发布等高危变更操作增加显式二次确认令牌。 | `control_api.k` |
