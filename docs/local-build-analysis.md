# kact 本地跨平台构建系统：现有架构与能力差距分析

> **文档状态**：源码审计与规划基线（只读调研，未修改生产构建脚本或虚拟机）。  
> **审计依据**：`kact` v0.4.0 源码（45 个 `.k` 文件，26,838 行）、`kstudio` / `kcode` / `krun` / `kboot` / `kcli` / `kfik` 仓库源码、本机硬件与 本地虚拟化 11.1.3 实测环境、GitHub Release `kense-labs/kstudio@v0.3.32` 实测资产清单。  
> **安全脱敏说明**：文中所有宿主机个人用户名、主机名与私钥路径均已泛化为 `$HOME`、`<vm-root>` 等占位符，不引入任何敏感凭证。

---

## 1. 背景核实与现状纠偏

在开始架构设计前，先对项目背景描述与仓库源码、本机实际环境逐项核对，纠正文档或口头认知中与事实不一致的部分：

| # | 核查项 | 现状描述 / 既有文档 | 源码与本机实测事实 | 证据来源 |
|---|--------|---------------------|--------------------|----------|
| 1 | `kact` 是否已有 Web UI 与 SSH Runner | 背景假设“缺少统一可视化构建管理页面”“未充分利用 GHA 兼容” | `kact` **已经内置** `:10350` 纯 K HTTP Control API（`control_api.k`）和 KUI Web Dashboard（`web_dashboard.k`），且已实现 `ci_scheduler.k`（632 行）、`ssh_runners.k`（832 行，支持直连/跳板机/Windows PowerShell Base64）及 `web_dashboard_ci.k`（520 行）。**但关键偏差**：`web_dashboard.k` 当前仅导入 `web_dashboard_k3s.k`，**并未挂载 `web_dashboard_ci.k`**，打开 `:10350` 直接进入 Dev 工作区，没有 ActivityBar 和 CI/构建管理入口（`README.md:L128` 描述已过时，`scripts/kui_web.md:L3-L4` 才是现行行为）。 | `kact/src/interfaces/web_dashboard.k:L10,L354,L553`、`kact/src/interfaces/control_api.k:L566-L689`、`kact/scripts/kui_web.md:L3-L4` |
| 2 | CI 运行历史持久化 | 假设构建日志与状态可靠持久化 | `cli_router.k:L397-L400` 每次执行 `kact up` / `kact ci` 前**强制删除 `.kact/dev_state.db` 及其 `-wal`/`-shm`**，而 `ci_runs` 和 `ci_run_logs` 表正位于该库中（`state_store.k:L79-L81`）。仅 SSH Runner 注册表独立保存在 `$HOME/.kact/runners.db`（`ssh_runners.k:L122`）。重启即清空所有构建历史。 | `kact/src/interfaces/cli_router.k:L397-L401`、`kact/src/infrastructure/state_store.k:L79-L81` |
| 3 | Windows ARM64 本地虚拟化 加速方式 | 期望 ARM64 Windows 优先使用 HVF | 本机 `<vm-root>/winvm:L6-L7` 中，`win-ARM64` 当前实际使用 **`-accel tcg,thread=multi`**（软件模拟），与 `win-x64` 相同，**并未启用 HVF**；仅 `krun-arm64`（Ubuntu 24.04 ARM64）启用了 `-machine virt,accel=hvf -cpu host`。 | `<vm-root>/winvm:L6-L9`、`<vm-root>/vm:L7-L14` |
| 4 | Windows 虚拟机就绪状态 | `<vm-root>/README.md:L48` 称两台 Windows 安装程序停留在选择语言界面、未装 SSH | 实际磁盘与构建产物证明两台 Windows 11 Pro 虚拟机均已安装完毕并产出真实安装包：`win-ARM64/disk.qcow2`（15 GiB 实占 / 180 GiB 虚拟）、`win-x64/disk.qcow2`（18 GiB 实占 / 180 GiB 虚拟），且 `kstudio/native/target/vm-0.3.32/win32-{arm64,x64}` 与 `kcode/scripts/vm-package.sh` 已完成验证。 | `vm-disk-tool info` 实测、`kstudio/native/target/vm-0.3.32/`、`kcode/scripts/vm-package.sh:L70-L90` |
| 5 | KStudio Windows 构建重复编译双目标 | 怀疑单架构构建时重复编译两个目标 | **100% 证实**：`kstudio/port/tools/vm-win-stage:L23` 硬编码了 `cargo gc xwin build --release --locked -p app --target x86_64-pc-windows-msvc --target aarch64-pc-windows-msvc`，每次单独跑 `win32-x64` 或 `win32-arm64` 都会同时触发两个 MSVC 目标编译。相比之下，较新的 `kcode/scripts/vm-win-stage.sh:L52,L55` 已修正为单目标 `--target "$triple"` 并持久化按目标隔离的 `--target-dir`。 | `kstudio/port/tools/vm-win-stage:L23`、`kcode/scripts/vm-win-stage.sh:L48-L55` |
| 6 | KStudio 如何调用 `kact` | 认为已在使用 `kact` 跨平台能力 | KStudio 的 `port/tools/kact-vm.yml`（7 行）和 `port/tools/kact-macos.yml`（8 行）仅把 `kact` 当作“单步本机 shell 启动器”（`runs-on: self-hosted` + `-P self-hosted=-self-hosted`），完全未用到 `kact` 的 `matrix`、`needs`、表达式求值、并发阶段调度、Artifact v4 Server 和 Cache Server；KCode（`kcode/scripts/kact-{macos,vm}.yml`）原样复制了同一模式。 | `kstudio/port/tools/kact-vm.yml`、`kstudio/port/tools/kact-macos.yml`、`kcode/scripts/kact-vm.yml` |
| 7 | `kact` 的 `vendor/` 历史债务 | 约束要求禁止新增 `vendor/` 副本 | `kact/k.kcl:L7-L11` 当前仍通过 `path = "vendor/..."` 引用了 `kboot_ddd`、`kboot_orm`、`kcli`。后续演进严禁新增任何 `vendor/` 包，并应按工作区 `AGENTS.md` 逐步迁移为 GitHub K 包依赖（`kense-labs/kboot-*`、`kense-labs/kcli`）。 | `kact/k.kcl:L7-L11`、`kact/k.lock`、`AGENTS.md` |
| 8 | KStudio v0.3.32 发布资产完整性 | 已发布六架构安装包至 `v0.3.32` | 经 `gh release view v0.3.32 -R kense-labs/kstudio` 实测确认：共 **32 个资产**，覆盖 `darwin-{arm64,x64}`（DMG + ZIP + `.cdx.json` SBOM + Feed + SHA256SUMS）、`linux-{arm64,x64}`（AppImage + `.tar.gz` + Feed + SHA256SUMS）、`win32-{arm64,x64}`（UserSetup `.exe` + `.zip` + Feed + SHA256SUMS）。 | `gh release view v0.3.32 -R kense-labs/kstudio` |
| 9 | KStudio vs KCode 的 Windows 二阶段传输差异 | 背景仅提及 本地虚拟化 构建 | KStudio 当前使用手工 FAT32 虚拟 USB 盘中转（`port/tools/windows/vm-media prepare/collect` + `<vm-root>/monitor` 挂载 + 交互会话执行 `vm-install.ps1`）；KCode 已演进为全自动 SSH + PowerShell（`kcode/scripts/vm-package.sh:L70-L90` + `vm-windows-guest.ps1`），无需人工插拔虚拟盘。 | `kstudio/port/tools/windows/vm-media`、`kstudio/port/tools/windows/vm-install.ps1`、`kcode/scripts/vm-package.sh:L70-L90` |
| 10 | 十项痛点逐项核实 | 背景列举 10 项问题 | 1–10 项全部属实。其中 #1（脚本分散）在 KStudio 与 KCode 两处已出现明显复制分叉；#6（内存调度缺失）在 32 GiB 宿主机上尤为严峻——4 台 VM 各占 6 GiB（合计 24 GiB），同时启动 ≥3 台加本机编译必然触发严重 swap。 | 综合上述源码与 `sysctl` 硬件实测 |

---

## 2. 本机实测构建环境基线

以下数据均通过本机只读探测实测取得（2026-12-20）：

### 2.1 宿主机硬件与存储

| 指标 | 实测值 | 对架构设计的约束 |
|------|--------|------------------|
| CPU | Apple Silicon M6，12 核（`arm64`） | 本机可原生高速编译 `darwin-arm64` 与交叉编译 `darwin-x64`；同时运行多台 4 vCPU TCG VM 会迅速打满 CPU |
| 内存 | **32 GiB**（`34,359,738,368` B） | **硬瓶颈**：macOS 系统 + IDE 约占 6–8 GiB，原生 Rust/LLVM 编译峰值 6–10 GiB，因此**同时运行的 6 GiB 本地 VM 不应超过 2 台**（安全上限 ≤12 GiB 客户机内存） |
| 操作系统 | macOS Darwin 27.2.0 (`arm64`) | 支持 Hypervisor.framework（HVF）硬件虚拟化与 Rosetta 2 (`arch -x86_64`) |
| 系统盘 `/` | 460 GiB 总容量，**85 GiB 可用** | 空间紧张，严禁将 VM 镜像、大型 Artifact 或 `cargo` 缓存默认放在 `$HOME` 下 |
| 外置盘 `<external-nvme>` | 7.5 TiB 总容量，**6.6 TiB 可用** | 现有 `<vm-root>` 位于此卷；需提供“安全卸载外置盘前自动关闭全部 VM”守护机制 |

### 2.2 宿主机已安装核心工具

| 工具 | 实测版本 / 状态 | 备注 |
|------|-----------------|------|
| `k` (`klang`) | **v0.8.5** (`runtime 05df1a2ae2ee`) | 满足 `>= 0.8.3` 约束 |
| `local-vm-runtime` / `local-vm-runtime` / `vm-disk-tool` | **本地虚拟化 11.1.3** | Homebrew 安装，支持 HVF、多线程 TCG、QMP、qcow2 v1.1 |
| `swtpm` | **0.10.2** | TPM 2.0 软件模拟器，Windows 11 启动必需 |
| `zig` / `bun` / `node` | `zig 0.16.0` / `bun 1.4.2` / `node v26.13.1` | 注意 KStudio 锁定的版本（`zig 0.17.1`、`bun 1.4.5`）位于项目 `dev-tools` 或 VM `~/tools/bin`，宿主机全局版本与项目锁定版本存在差异，印证了“构建环境管理器”的必要性 |
| Rust Targets (宿主机) | `aarch64-apple-darwin`、`x86_64-apple-darwin` | 位于 `~/.cargo/bin` / `/opt/homebrew/opt/rustup/bin`（非交互 shell 默认 PATH 未包含，执行器必须显式注入工具链 PATH） |
| macOS 发布工具 | `gh`、`hdiutil`、`codesign`、`xcrun`（含 `notarytool` / `stapler` / `metal`） | 签名与公证依赖登录态 GUI 会话钥匙串（Login Keychain） |

### 2.3 现有 本地虚拟机资产（`<vm-root>`）

| 虚拟机目录 | 目标系统与架构 | 加速模式 | 配置 (vCPU / RAM) | 磁盘实占 / 虚拟大小 | SSH 映射 | 其他状态文件 |
|------------|---------------|---------|-------------------|---------------------|----------|--------------|
| `krun-arm64` | Ubuntu 24.04 `aarch64` | **HVF** (`-machine virt,accel=hvf -cpu host`) | 4 vCPU / 6 GiB | 61.8 GiB / 160 GiB (`qcow2`) | `127.0.0.1:22464` | `vars.fd`、`seed.iso`、`id_ed25519`；承载 Linux ARM64 构建、Linux x64 交叉编译、Windows x64/ARM64 `cargo-xwin` 交叉编译 |
| `krun-amd64` | Ubuntu 24.04 `x86_64` | **TCG** (`-machine q35 -accel tcg,thread=multi`) | 4 vCPU / 6 GiB | 15.2 GiB / 160 GiB (`qcow2`) | `127.0.0.1:22864` | `seed.iso`、`id_ed25519`；承载 Linux x64 打包、原生 `.node` 重建与冒烟测试 |
| `win-ARM64` | Windows 11 Pro `ARM64` | **TCG** (`-machine virt,highmem=on -accel tcg,thread=multi`) | 4 vCPU / 6 GiB | 15 GiB / 180 GiB (`qcow2`)，目录合计 27 GiB（含 6.0 GiB ISO） | `127.0.0.1:22564` | `tpm/` (`swtpm`)、`vars.fd`、`monitor.sock` (HMP)、`seed.iso`、`windows.iso` |
| `win-x64` | Windows 11 Pro `x64` | **TCG** (`-machine q35 -accel tcg,thread=multi`) | 4 vCPU / 6 GiB | 18 GiB / 180 GiB (`qcow2`)，目录合计 30 GiB（含 6.1 GiB ISO） | `127.0.0.1:22964` | `tpm/` (`swtpm`)、`vars.fd`、`monitor.sock` (HMP)、`seed.iso`、`windows.iso` |
| `images/` | 基础镜像库 | — | — | 9.7 GiB | — | `noble-server-cloudimg-{arm64,amd64}.img`、`{ARM64,x64}.esd`、`SHA256SUMS` |

---

## 3. 五类核心能力边界澄清

为了保证平台长期解耦且不产生对 GitHub 云端托管资源的隐性依赖，必须明确区分以下五类能力：

| # | 能力层 | 职责边界 | 在本机离线/无托管模式下是否可用 | 归属组件 |
|---|--------|----------|--------------------------------|----------|
| 1 | **GitHub Actions 工作流格式兼容** | 解析标准 `.github/workflows/*.yml`（`on`、`jobs`、`needs`、`strategy.matrix`、`${{ }}` 表达式、`steps`、`uses`、`outputs`、`env`/`secrets`） | **完全可用**（纯本地静态解析与 Schema 校验） | `kact` Workflow Engine |
| 2 | **本地工作流执行引擎** | DAG 拓扑分阶段、矩阵展开、并发调度、fail-fast、Artifact v4 协议、Cache 协议、日志流与脱敏 | **完全可用**（100% 本机纯 K 进程执行） | `kact` Engine + Scheduler |
| 3 | **本地虚拟化构建基础设施** | 本地虚拟机生命周期、QMP/swtpm/UEFI、qcow2 快照、SSH/本地/本地容器运行时 执行器、工具链模板、32 GiB 内存调度 | **完全可用**（Apple Silicon Mac + 外置 NVMe，不依赖 OrbStack） | `kact` VM Manager + Runners |
| 4 | **GitHub Releases 发布服务** | Tag 校验、多架构产物上传、两阶段更新清单发布、公开下载回读校验、回滚（仅调用 GitHub API / `gh`） | **按需启用**（仅在最终发布阶段联网调用 GitHub Releases API，完全不触发 GitHub Actions 计费 Runner） | `kact` Release Manager |
| 5 | **GitHub 托管 Runner** | GitHub 云端 `macos-26` / `ubuntu-24.04` / `windows-2022` 托管机器 | **默认不启用**（仅保留为业务仓库紧急手工兜底路径） | 外部（GitHub） |

> **架构铁律**：能力 **1 + 2 + 3 + 4** 必须构成完整闭环，在完全关闭能力 **5**（甚至未在仓库启用 GitHub Actions）的前提下，一台 Apple Silicon Mac 即可完成六架构编译、测试、签名/打包、校验与正式发布。

---

## 4. kact 现有技术架构深度分析（源码级）

`kact` v0.4.0 是一个 **26,838 行纯 K 代码**、单二进制 **1.4 MiB**、零 `.c/.h`、零外部运行时的项目，采用 **双模式合并架构**：
- **模式 A（经典 GitHub Actions 引擎）**：位于 `src/*.k`（约 15,700 行），完整复刻并超越 `nektos/act`。
- **模式 B（KBoot 4 层 DDD Dev + K3s + CI 控制面）**：位于 `src/{domain,application,infrastructure,interfaces}/*.k`（约 11,100 行）。

### 4.1 十个核心架构问题逐项解答

#### Q1. `kact` 当前有哪些核心模块？

| 层级 | 文件路径 | 行数 | 核心职责与关键符号 |
|------|---------|------|--------------------|
| **入口** | `kact.k` | 15 | 调用 `cli_router::run_main(argv)` |
| **GHA 解析与模型** | `src/val.k`、`src/yaml.k`、`src/schema.k`、`src/schema_data.k`、`src/model.k` | 3,333 | Arena `val::Pool`、YAML 1.2 解析、内置 GHA JSON Schema 严格校验、`model::Store`（`Workflow`/`Job`/`Step`/`Action`、`expand_matrix`） |
| **GHA 规划与表达式** | `src/planner.k`、`src/expr.k`、`src/glob.k` | 1,697 | `planner::create_stages_for_workflow`（DAG 拓扑分层）、`expr::evaluate`/`interpolate`/`eval_val_node` |
| **GHA 执行引擎** | `src/runner.k`、`src/runner_env.k`、`src/cli.k`、`src/commands.k`、`src/logger.k`、`src/git_repo.k` | 6,702 | `runner::run_plan`、`execute_stage_parallel`、`exec_job_ctx`；`runner_env::start_env`/`exec_in_env_stream`/`stop_env`；`logger::add_mask`/`mask_text` |
| **本地协议服务** | `src/artifacts.k`、`src/artifactcache.k`、`src/http.k`、`src/crypto.k`、`src/tar.k` | 2,709 | 纯 K Artifact v4 Twirp+Protobuf+HS256 JWT 服务、Actions Cache 分块上传+HTTP Range+GC 服务、CBMC 验证常量时间比较 |
| **容器运行时适配** | `src/container-runtime.k`、`src/docker_auth.k`、`src/docker_policy.k` | 1,726 | 本地容器运行时 Unix Socket / Forge / tar-build API 客户端、容器安全策略限制 |
| **DDD 领域层（零 I/O）** | `src/domain/{kcl_ctx,workspace_ctx,session_ctx,scheduler_ctx}.k` | 1,753 | KCL 语法解析、`DevWorkspace` 聚合、资源 DAG 环检测、Live Update 分类决策（TLA+ 形式化验证） |
| **应用层** | `src/application/{dev_engine_service,actions_service}.k` | 735 | `dev_engine_service::run_dev_loop`；`actions_service::run_actions_cli` |
| **基础设施层** | `src/infrastructure/{state_store,ci_scheduler,ssh_runners,k3s_admin,k8s_adapter,container_builder,kcl_loader,local_process,file_watcher}.k` | 4,051 | SQLite WAL 状态存储、CI 后台调度器、持久化多跳 SSH Runner 执行器、K3s 管理、本地子进程管理 |
| **接口与 UI 层** | `src/interfaces/{cli_router,control_api,web_dashboard,web_dashboard_k3s,web_dashboard_ci,kui_web,remote_client,cloud_deploy_api}.k` | 3,727 | `kcli` 双模式命令路由、`:10350` 纯 K HTTP Control API（含 CSRF/DNS-rebinding 防护）、单文件嵌入式 KUI Web Dashboard、`kact runner connect` KHub 接入 |

#### Q2 & Q3. GitHub Actions YAML 支持到什么程度？`jobs`/`steps`/`needs`/`matrix`/`expressions` 覆盖情况

| GHA 特性 | 当前支持状态 | 源码实证 | 差距 / 限制 |
|----------|--------------|---------|------------|
| `on` 事件触发 | **完整支持**（单字符串、数组、对象映射、`workflow_dispatch`、`workflow_call`） | `model.k:L337-L361`、`planner.k:L216-L240` | `workflow_dispatch.inputs` 的默认值与类型强校验需在 Web UI 触发器中补齐 |
| `jobs` & `needs` DAG | **完整支持**（拓扑分层、传递依赖闭包、循环依赖拒绝、`needs.<id>.outputs` & `.result`） | `planner.k:L118-L188`、`runner.k:L1825-L1839` | 按 Stage 屏障同步（同一 Stage 全部完成才进下一 Stage），尚未做细粒度节点级就绪流式派发 |
| `strategy.matrix` | **完整支持**（笛卡尔积、`include`、`exclude`、动态表达式 `${{ fromJSON(...) }}`、`${{ insert }}`、`fail-fast`、`max-parallel`、`--matrix` CLI 过滤，且经 `Stage.tla` 模型检验） | `model.k:L521-L653`、`runner.k:L2180-L2498` | 并发仅受整数 `--concurrent-jobs` 控制，无宿主机 CPU/RAM 资源预算感知 |
| `expressions` (`${{ }}`) | **高度完整**（AST 递归下降求值、`contains`/`startsWith`/`endsWith`/`format`/`join`/`toJSON`/`fromJSON`/`hashFiles`/`always`/`success`/`failure`/`cancelled`、多级上下文 `github`/`env`/`vars`/`secrets`/`inputs`/`matrix`/`needs`/`steps`/`runner`/`strategy`/`job`） | `expr.k:L920-L1225` | 满足 95%+ 标准构建工作流 |
| `runs-on` 标签路由 | **部分支持（关键短板）** | `runner_env.k:L1010-L1037` | `get_runs_on_labels` 已能求值 `[self-hosted, ${{ matrix.os }}, ${{ matrix.arch }}]`，但 `get_runs_on_image` 仅查找**第一个命中 `-P` 映射表的单标签**，不支持多标签集合交集匹配（例如同时要求 `self-hosted` + `linux` + `x64`） |
| `steps`（`run` / `uses`） | **高度完整**（`pre`/`main`/`post` 生命周期、Composite Action、Node12–24、Docker Action、Local Action、Reusable Workflow、`continue-on-error`、`timeout-minutes`、`GITHUB_ENV`/`GITHUB_OUTPUT`/`GITHUB_PATH`/`GITHUB_STATE`） | `model.k:L35-L107`、`runner.k:L1789-L1821` | `exec_in_env_stream` 仅支持 Host 进程和 本地容器，尚未适配 本地虚拟化 / SSH 远程步级执行 |
| `actions/upload-artifact` & `cache` | **内置协议服务端** | `artifacts.k` (v4 Twirp+Protobuf)、`artifactcache.k` (Range+GC) | 当前仅绑定临时 loopback 端口给本机/容器使用，未持久化到全局产物库，且未暴露给 本地虚拟化 客户机（`10.0.2.2` / 反向隧道） |
| `concurrency` / `environment` / 审批 | **缺失** | `schema.k` 仅放行语法，执行器未实现 | 正式发布审批门禁与并发组互斥待新增 |

#### Q4. Runner 和 Executor 如何实现？

`kact` 当前存在**两套割裂的执行路径**，这是架构演进必须统一的核心矛盾：
1. **引擎内执行器（`src/runner_env.k`）**：
   - 结构体 `ExecEnv` 仅用布尔字段 `is_host: bool` 区分 **Host 本机进程**（`-self-hosted`）和 **本地容器**（`container-runtime.k`）。
   - 生命周期钩子为 `start_env`（`L1321`）→ `exec_in_env_stream`（`L1919`）→ `stop_env`（`L1842`）。
   - **局限**：无法将同一工作流中的不同 Job 分别路由到 macOS 本机、Linux ARM64 本地虚拟化、Windows x64 本地虚拟化。
2. **控制面外围执行器（`src/infrastructure/ci_scheduler.k` + `ssh_runners.k`）**：
   - `ci_scheduler::ci_run_worker`（`L397`）根据单一 `backend` 参数（`host` / `container-runtime` / `k3s-pod` / `ssh:<name>`）拉起整个子进程或整个 SSH 远端运行。
   - `ssh_runners::execute_remote_ssh_run`（`L568-L788`）将整个工作区打包为 `/tmp/kact_ssh_sync_*.tar.gz`，通过 `scp`（支持直连、`ProxyJump` 或二级 `nested` 跳板机）传到目标机，再要求目标机上**预先安装 `kact` 二进制**执行整个工作流。
   - **局限**：无法支持“Job A 在 ARM64 Linux 交叉编译 → 产物传给 Job B 在 x64 Windows 原生测试”的跨节点单工作流 DAG 编排。

#### Q5. 是否已有 SSH、容器、虚拟机相关能力？

- **容器**：已有完整纯 K **本地容器运行时 客户端**（`src/container-runtime.k`，1,251 行）+ K3s 临时 Pod 调度（`ci_scheduler.k:L323`）。
- **SSH**：已有成熟的多操作系统 **SSH Runner 注册表与执行器**（`src/infrastructure/ssh_runners.k`，832 行），已内置 `~/.ssh/config` 自动发现、Windows PowerShell `-EncodedCommand` UTF-16LE Base64 编码（免疫转义注入）、实时流式 stdout/stderr 采集与取消、以及 `$HOME/.kact/runners.db` 持久化。
- **虚拟机（本地虚拟化）**：**完全缺失**。`kact` 源码中零 本地虚拟化 管理代码，所有 本地虚拟化 启动/停止/监控/FAT32 盘管理全散落在 `<vm-root>/{vm,winvm,monitor,fat,verify}` 与 KStudio/KCode 业务脚本中。

#### Q6. 是否存在 Web 服务、管理页面或桌面 UI？

- **有 Web 服务**：`src/interfaces/control_api.k`（877 行）在后台 OS 线程运行纯 K HTTP/1.1 服务（默认 `127.0.0.1:10350`），已具备 Host 白名单、Origin 校验、`X-Kact-Control: 1` CSRF 防护、非阻塞连接队列（防止浏览器预连接队头阻塞）。
- **有嵌入式 Web UI**：`src/interfaces/web_dashboard.k`（1,038 行）+ `web_dashboard_k3s.k`（180 行）+ `kui_web.k`（KUI 控件前缀生成），遵循 KUI 纯黑白高密度开发者风格，支持浅色/深色主题、中英双语、`Cmd+K` 命令面板、DAG 连线图、实时日志高亮/正则搜索。
- **有但未挂载的 CI/Runners UI**：`src/interfaces/web_dashboard_ci.k`（520 行，113 KB）已实现 Actions 工作流列表、Run 详情、步骤折叠日志、Job DAG 和 SSH Runner 管理弹窗，但目前未在 `web_dashboard.k` 中导入渲染。
- **无独立桌面 UI**：当前为纯浏览器访问（或可内嵌至 KCode/KStudio Webview）。

#### Q7. 构建状态、任务日志、缓存和产物如何存储？

| 数据类别 | 当前存储位置与机制 | 现状问题 |
|----------|-------------------|----------|
| Dev 会话、资源状态、CI Run 与日志 | `<workspace>/.kact/dev_state.db`（SQLite WAL，`state_store.k`） | **`cli_router.k:L398` 每次 `kact up` 启动直接删除该库**；仅单项目视角，跨项目无法聚合；日志行宽被截断至 511 字节（`CiRunLog.line: u8[..511]`） |
| SSH Runner 配置 | `$HOME/.kact/runners.db`（SQLite WAL，`ssh_runners.k`） | 持久化良好，但与虚拟机元数据、主机资源配置分离 |
| Actions Artifact | `--artifact-server-path` 临时目录（`artifacts.k`） | 无 SQLite 索引、无 SHA-256/SBOM/签名元数据、无保留策略、Web UI 不可见 |
| Actions Cache | `artifactcache.k` 本地目录 + `index.json`（7天未用/30天已用 GC） | 无 Web UI 统计与清理入口；未与 Cargo/sccache/Bun/Zig/xwin 工具链缓存打通 |

#### Q8–Q10. 直接复用、需扩展与重复建设风险评估

| 分类 | 具体模块 / 能力 | 决策与理由 |
|------|----------------|------------|
| **直接复用（不重写）** | `yaml.k` / `val.k` / `schema.k` / `model.k` / `planner.k` / `expr.k` / `logger.k` / `crypto.k` / `artifacts.k` / `artifactcache.k` / `kcl_loader.k` / `control_api.k` 安全中间件 / KUI 样式体系（`web_dashboard.k`） | 已通过 147 项单测 + E2E + TLA+ / CBMC 形式化验证，是 `kact` 最稳固的核心资产 |
| **重点扩展（核心演进）** | 1. `runner_env.k` → 抽象统一 `Executor` 分发层（接入 本地虚拟化/SSH/Cross）<br>2. `runner.k` → 步级状态回写 SQLite + 节点重试/断点恢复 + 资源预算并发调度<br>3. `ssh_runners.k` → 拆出轻量 SSH 步级执行通道（不再强依赖远端预装 `kact`）<br>4. `state_store.k` → 拆分为全局持久 `build.db`（不随 `kact up` 删除）<br>5. `web_dashboard.k` + `web_dashboard_ci.k` → 升级为统一跨平台构建控制台 | 最小化改造成本，保持单二进制纯 K 架构 |
| **重复建设风险（必须规避）** | 1. **禁止**新起 Rust/Go/Node 后端服务替代 `control_api.k`<br>2. **禁止**在 KStudio / KCode / 其他仓库继续复制 `vm-package`、`vm-cross-linux`、`vm-win-stage`、`vm`/`winvm`<br>3. **禁止**重造一套脱离 GHA YAML 的私有流水线 DSL<br>4. **禁止**重复造 `krun` 的微虚拟机/OCI 沙箱（`krun`/`knix` 聚焦 Agent 轻沙箱，而跨平台完整 OS 构建与 GUI 安装包验证属于 `kact` 的 本地虚拟化 完整虚拟机领域） | 明确生态分工：`kact` 管 CI/CD 与完整 OS 构建 VM，`krun` 管轻量代码沙箱，`container-runtime` 管容器构建 |

---

## 5. 当前架构图、模块依赖图与执行时序图

### 5.1 `kact` v0.4.0 当前架构图

```mermaid
flowchart TB
    CLI["kact CLI (kact.k -> cli_router.k)"]
    CLI -->|"up / ci / down / doctor / ..."| DEV["Dev Engine (dev_engine_service.k)"]
    CLI -->|"push / workflow_dispatch / -W / -j"| ACT["Actions CLI (actions_service.k -> cli.k)"]
    CLI -->|"runner connect"| KHUB["KHub Runner Agent (cloud_deploy_api.k)"]

    DEV --> KCL["kcl_loader.k + domain/*"]
    DEV --> DB["Ephemeral .kact/dev_state.db (WIPED on kact up)"]
    DEV --> API["Control API :10350 (control_api.k)"]

    API --> UI["web_dashboard.k + web_dashboard_k3s.k (Dev only)"]
    UI -. "unmounted / orphaned" .-> CIUI["web_dashboard_ci.k"]
    API --> CIS["ci_scheduler.k (/api/ci/*)"]
    CIS -->|"spawn child kact"| ACT
    CIS -->|"tar+scp+remote kact"| SSH["ssh_runners.k (~/.kact/runners.db)"]
    CIS --> K3S["k3s_admin.k (Ephemeral Pod)"]

    ACT --> PARSE["yaml.k -> schema.k -> model.k -> planner.k"]
    PARSE --> RUN["runner.k (Stage Parallel + expr.k)"]
    RUN --> RENV["runner_env.k (Host / 本地容器运行时 only)"]
    RUN --> ART["artifacts.k & artifactcache.k (loopback)"]
    RENV --> HOST["Host /bin/sh"]
    RENV --> CONT["container-runtime.k (Container)"]

    subgraph ExternalAdHoc["项目外置手工脚本（当前未纳入 kact）"]
        VMS["kact-vms: vm / winvm / monitor / fat"]
        KS["KStudio port/tools/vm-* & macos-release"]
        KC["KCode scripts/vm-* & macos-release.sh"]
    end
    HOST -. "1-step shell wrapper" .-> KS
    HOST -. "1-step shell wrapper" .-> KC
    KS -. "manual SSH / FAT32 USB" .-> VMS
    KC -. "manual SSH" .-> VMS
```

### 5.2 模块依赖图（当前 DDD 边界）

```mermaid
graph LR
    subgraph Interfaces["src/interfaces"]
        cli_router
        control_api
        web_dashboard
        web_dashboard_k3s
        web_dashboard_ci
        remote_client
        cloud_deploy_api
    end
    subgraph Application["src/application"]
        dev_engine_service
        actions_service
    end
    subgraph Infrastructure["src/infrastructure"]
        ci_scheduler
        ssh_runners
        state_store
        k3s_admin
        k8s_adapter
        container_builder
        kcl_loader
        local_process
        file_watcher
    end
    subgraph Domain["src/domain (Zero I/O)"]
        kcl_ctx
        workspace_ctx
        session_ctx
        scheduler_ctx
    end
    subgraph CoreGHA["src/*.k (GHA Engine)"]
        cli --> runner --> runner_env
        runner --> expr
        runner --> planner --> model --> yaml --> val
        planner --> schema
        runner_env --> container-runtime
        runner_env --> artifacts
        runner_env --> artifactcache
    end

    cli_router --> dev_engine_service
    cli_router --> actions_service
    cli_router --> control_api
    control_api --> web_dashboard
    control_api --> ci_scheduler
    control_api --> ssh_runners
    web_dashboard --> web_dashboard_k3s
    ci_scheduler --> ssh_runners
    ci_scheduler --> state_store
    ci_scheduler --> planner
    dev_engine_service --> state_store
    dev_engine_service --> scheduler_ctx
    actions_service --> cli
    scheduler_ctx --> workspace_ctx
    scheduler_ctx --> session_ctx
    workspace_ctx --> kcl_ctx
```

### 5.3 当前工作流执行时序图（以 KStudio 本地虚拟化 构建为例）

```mermaid
sequenceDiagram
    actor Dev as 开发者
    participant VM as 手工脚本 (vm/winvm)
    participant CLI as kact CLI
    participant Eng as runner.k + runner_env.k
    participant Sh as KStudio vm-package
    participant LARM as 本地虚拟化 krun-arm64 (HVF)
    participant Win as 本地虚拟化 win-x64 (TCG)
    participant GH as GitHub Releases

    Dev->>VM: 手动启动 ./vm start arm64 与 ./winvm x64
    Dev->>CLI: kact workflow_dispatch -W port/tools/kact-vm.yml -P self-hosted=-self-hosted --env KSTUDIO_WIN_STAGE=1 ...
    CLI->>Eng: 解析 7 行 YAML -> 仅 1 个 Job / 1 个 Step
    Eng->>Sh: 本机 /bin/sh 执行 bash port/tools/vm-package
    Sh->>LARM: SSH 执行 vm-win-stage（重复编译 x64+arm64 双目标！）
    LARM-->>Sh: scp 回传便携 ZIP + JSON + SHA256SUMS
    Dev->>Sh: 手动执行 vm-media prepare 生成 1GiB FAT32 盘
    Dev->>Win: 通过 monitor.sock 挂载虚拟盘，在 GUI 运行 pkg.ps1（ISCC + 冒烟）
    Dev->>Sh: 手动卸载盘并执行 vm-media collect 校验 EXE
    Dev->>GH: 另行手工执行 gh release upload 上传资产并更新 Feed
```

---

## 6. 现有能力与目标能力差距总表

| 能力维度 | 当前状态（`kact` v0.4.0） | 目标状态（统一本地跨平台构建平台） | 差距等级 |
|----------|--------------------------|------------------------------------|----------|
| **工作流解析与矩阵** | 已支持 YAML 1.2、DAG、Matrix、`${{ }}`、Schema 校验 | 补齐 `runs-on` 多标签交集匹配、`workflow_dispatch` 动态表单、节点级流式调度、失败步骤恢复 | **中** |
| **执行器抽象** | 仅 Host 与 本地容器内置；SSH 仅整包外挂调用远端 `kact` | 统一 `Executor` 接口（Local Native / 本地虚拟化 / SSH / Container / Cross），单工作流多 Job 异构派发 | **高 (P0)** |
| **虚拟机生命周期** | 0%（全在外部 bash 脚本手动执行） | 原生 本地虚拟化 管理器：创建向导、镜像校验、QMP JSON、swtpm、UEFI、qcow2 快照/CoW、空闲自动关机、外置盘安全卸载 | **高 (P0)** |
| **宿主机资源调度** | 仅固定整数 `--concurrent-jobs` | 32 GiB 内存预算感知调度器（实时读 macOS 内存压力 + VM RAM 预留，防 OOM/Swap 抖动） | **高 (P0)** |
| **交叉编译编排** | 硬编码在 KStudio/KCode 脚本中且存在双目标重复编译 | 声明式 `cross_route` 映射 + 共享编译产物传递，消除双目标重复编译，最小化 TCG 阶段 | **高 (P0)** |
| **构建环境与缓存** | 仅有通用 Actions Cache，与工具链脱节 | 统一工具链环境健康检测/版本锁定 + 跨项目 `sccache`/Cargo/Bun/Zig/xwin/SDK 持久化缓存池 | **中 (P1)** |
| **持久化状态与产物** | `dev_state.db` 每次重启被删；Artifact 无索引 | 全局持久化 `~/.kact/build.db` + 结构化 Artifact 仓库（SHA-256、SBOM、签名、测试报告、保留策略） | **高 (P0)** |
| **发布管理** | 缺失（散落在 `macos-release` 与人工 `gh` 命令） | 内置 Release Manager：6 架构完整性矩阵、两阶段发布门禁（先传校验后更 Feed）、公开回读验证、一键回滚 | **中 (P1)** |
| **可视化管理页面** | 仅有 Dev 视图；`web_dashboard_ci.k` 未挂载 | 完整 11 导航开发者控制台（概览、6 架构构建中心、DAG+实时日志、VM 管理+创建向导、环境、产物、发布、缓存） | **高 (P1)** |

---

## 7. 平台与业务边界划分：哪些属于 `kact`，哪些留在业务项目？

为防止“把业务构建逻辑硬编码进 CI 平台”或“通用基础设施继续散落各业务仓库”，确立以下清晰边界：

| 归属 | 应纳入的职责 | 具体示例 |
|------|--------------|----------|
| **归属 `kact`（通用平台能力）** | 1. 工作流解析、矩阵展开、DAG 调度、断点恢复<br>2. 宿主机资源预算与并发排队（CPU/RAM/磁盘/外置卷检测）<br>3. 本地 VM 全生命周期（创建、镜像校验、启停、QMP、swtpm、qcow2 快照、空闲休眠）<br>4. 统一 Executor（本机 / 本地虚拟化 / SSH / 本地容器运行时 / Cross）与高速文件传输<br>5. 全局缓存与产物存储（Artifact v4、Cache、SHA-256、保留清理）<br>6. 通用环境探针与工具链模板管理（Rust/K/Zig/Bun/Node/LLVM/xwin/Inno）<br>7. GitHub Releases 通用两阶段发布引擎（上传、重试、校验、回读、回滚）<br>8. 统一 Web 控制台与 CLI 控制面 | `kact build`、`kact vm start/stop/snapshot`、`kact release publish`、`:10350` 可视化构建中心 |
| **留在业务项目（KStudio / KCode / 其他）** | 1. 产品专属编译命令与 Cargo features / 构建标志<br>2. 产品专属打包布局（如 KStudio 的 `app-files.ts` / `code.iss` / `product.json` / `fxc-cache`；KCode 的 `package-manifest.json` / `kcode.iss`）<br>3. 产品专属冒烟测试与 E2E 夹具（`app-smoke`、`linux/smoke`、`test-windows-installer.ps1`）<br>4. 产品专属更新清单 Schema（如 VS Code 兼容 `darwin-arm64.json` vs `kcode-update.json`）与版本号同步逻辑<br>5. 标准 `.github/workflows/build.yml` 声明文件 | `kstudio/port/tools/package-app`、`kstudio/port/tools/package-windows`、`kcode/scripts/package-linux.sh` |

> **关键设计收益**：未来接入任何新的 Kense 项目（如 `kchat`、`kfik`、`krun`、`kbase` 或新桌面应用）时，业务项目只需提供 1 份标准 GitHub Actions YAML（<40 行）和自身的 `build`/`test`/`package` 脚本，**零需编写一行 本地虚拟化、SSH、内存调度或 GitHub Release 重试脚本**。
