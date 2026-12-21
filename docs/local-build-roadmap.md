# kact 本地跨平台构建系统：分阶段实施路线图与任务清单

> **实施原则**：按 **P0（核心闭环）→ P1（可视化与提速）→ P2（生态全面接入与验证）** 渐进演进；每阶段必须有独立可交付成果、自动化回归测试与不破坏现有 `kact` CLI / KStudio / KCode 发布能力的保证。

---

## 1. 阶段依赖关系总览

```mermaid
flowchart LR
    P0["Phase 0 [P0]\n架构审计与基线"] --> P1["Phase 1 [P0]\n统一 Runner/Executor\n& 持久 build.db"]
    P1 --> P2["Phase 2 [P0]\nQEMU 生命周期\n与模板管理"]
    P2 --> P3["Phase 3 [P0]\n跨平台矩阵与\n32GiB 内存调度"]
    P3 --> P4["Phase 4 [P1]\n构建中心与\n实时日志页面"]
    P2 --> P5["Phase 5 [P1]\n虚拟机与环境\n管理页面"]
    P3 --> P6["Phase 6 [P1]\n缓存与交叉编译\n专项优化"]
    P3 --> P7["Phase 7 [P1]\n构建产物与两阶段\n发布管理"]
    P4 & P5 & P6 & P7 --> P8["Phase 8 [P1]\nKStudio 构建流程\n无痛迁移"]
    P8 --> P9["Phase 9 [P2]\nKCode 及其他\nKense 项目接入"]
    P9 --> P10["Phase 10 [P2]\n全链路真实 E2E\n与形式化验证"]
```

---

## 2. 分阶段详细实施清单（Phase 0 – Phase 10）

### Phase 0：现有架构审计、状态库分离与性能基线 `[P0]`

- **目标**：建立可重复的性能基准线，修复 `dev_state.db` 重启清库隐患，完成 `k.kcl` 依赖治理计划（不新增 `vendor/`）。
- **具体任务**：
  1. 固化本机 4 台 VM 与 KStudio/KCode `v0.3.32` 基准脚本（B1–B4），输出基线 JSON。
  2. 将 `ci_runs` / `ci_run_logs` 迁移至独立持久化库 `$HOME/.kact/build.db`，解除 `cli_router.k:L398` 清库影响。
  3. 制定 `kact/k.kcl` 中 `kboot_ddd`、`kboot_orm`、`kcli` 从 `vendor/` 切换为 GitHub K 包依赖的验证计划（确保 `k lock && k audit` 全绿）。
- **涉及源码文件**：`src/interfaces/cli_router.k`、`src/infrastructure/state_store.k`、`k.kcl`、`Makefile`
- **新增模块**：`src/infrastructure/build_store.k`、`scripts/bench_local_build.sh`
- **数据结构**：`BuildRunRecord`、`BuildJobRecord`、`BuildStepRecord`、`BuildLogRow`（单行放宽至 4096 B）
- **前置依赖**：无
- **工作量估算**：2–3 人日
- **风险**：历史 `dev_state.db` 单元测试假设每次空库启动 → 测试用例传入 `:memory:` 或临时 `KACT_BUILD_DB` 隔离。
- **验收标准**：`kact up` 重启后历史 CI 运行记录 100% 保留；`make test` 全通过；产出基线报告。
- **可独立交付成果**：持久化 `build.db` + 可复现性能基准套件。

---

### Phase 1：统一 Runner / Executor 接口与多标签路由 `[P0]`

- **目标**：消除 `runner_env.k`（仅 Host/Kiri）与 `ssh_runners.k`（整包远端 `kact`）的割裂，实现单工作流内多 Job 异构执行。
- **具体任务**：
  1. 在 `domain/` 新增多标签集合匹配器 `runner_match_ctx.k`（支持 `runs-on: [self-hosted, ${{ matrix.os }}, ${{ matrix.arch }}]` 全标签匹配，兼容旧 `-P` 映射）。
  2. 新增统一 `src/executor.k` 分发层，抽象 `prepare_session` / `upload` / `download` / `exec_step` / `cancel` / `collect_artifacts` / `cleanup_session`。
  3. 封装 `local_executor.k`（含 macOS GUI 会话探针）、重构 `ssh_transport.k`（从 `ssh_runners.k` 拆出步级 SSH + PowerShell UTF-16LE Base64 + `git ls-files` 白名单同步，不再强依赖远端预装 `kact`）。
  4. 将 `artifacts.k` 与 `artifactcache.k` 通过 SSH `-R` 反向隧道透传进远端/VM 执行步骤。
- **涉及源码文件**：`src/runner.k`、`src/runner_env.k`、`src/infrastructure/ssh_runners.k`、`src/artifacts.k`、`src/artifactcache.k`
- **新增模块**：`src/domain/runner_match_ctx.k`、`src/executor.k`、`src/infrastructure/local_executor.k`、`src/infrastructure/ssh_transport.k`
- **接口与数据结构**：`RunnerCapabilities`、`ExecSession`、`ExecStepReq`、`ExecStepRes`、`RunnerMatchResult`
- **前置依赖**：Phase 0
- **工作量估算**：5–6 人日
- **风险**：重构 `runner_env.k` 易破坏原有 147 个 GHA 回归测试 → 保留旧路径全部测试绿灯作为合并门禁。
- **验收标准**：单份标准 GHA YAML 可同时把 Job A 跑在 macOS Host、Job B 跑在 Linux SSH 节点，且 `upload-artifact@v4` / `download-artifact@v4` 跨节点打通；`make test` + `make integration` 100% 通过。
- **可独立交付成果**：支持单工作流异构多节点执行的 `kact` 引擎。

---

### Phase 2：QEMU 生命周期、QMP 与模板管理 `[P0]`

- **目标**：将 `<vm-root>` 全部手工脚本（`vm`/`winvm`/`monitor`/`fat`/`verify`）收编为纯 K `kact vm` 托管基础设施，零破坏接管现有 4 台 VM。
- **具体任务**：
  1. 实现纯 K 零 I/O 状态机 `src/domain/vm_fsm_ctx.k`（`Created`/`Provisioning`/`Stopped`/`Starting`/`Ready`/`Busy`/`Stopping`/`Error` + 租约与空闲回收规则）。
  2. 实现纯 K QMP JSON 客户端 `src/infrastructure/qemu_qmp.k`（Unix Socket 握手、`query-status`、`system_powerdown`、`screendump`、`blockdev-add`）。
  3. 实现 `src/infrastructure/qemu_manager.k` & `src/application/vm_service.k`：统一托管 QEMU、`swtpm` 2.0、UEFI `pflash`、独立 `known_hosts`、`qcow2` 快照与 CoW Overlay 盘、空闲自动关机、外置盘安全停机（`kact vm stop --all`）。
  4. 实现 `kact vm import`（零破坏导入现有 4 台 VM）与 `kact vm create`（Linux `cloud-init` / Windows `autounattend.xml` + `SHA256SUMS` 校验）。
  5. 实现 `QemuExecutor` 接入 `src/executor.k`（含按需自动启动 VM + 归还租约）。
- **涉及源码文件**：`src/executor.k`、`src/interfaces/cli_router.k`、`src/infrastructure/kcl_loader.k`
- **新增模块**：`src/domain/vm_fsm_ctx.k`、`src/infrastructure/qemu_qmp.k`、`src/infrastructure/qemu_manager.k`、`src/application/vm_service.k`、`src/infrastructure/infra_config.k`
- **接口与数据结构**：`VmSpec`、`VmRuntimeState`、`VmLease`、`QmpResponse`、`VmSnapshot`；CLI 子命令 `kact vm list|import|create|start|stop|restart|status|snapshot|restore|console|ssh|stop-all`
- **前置依赖**：Phase 1
- **工作量估算**：6–8 人日
- **风险**：Windows `swtpm` 或 `vars.fd` 异常锁死导致重启失败 → 实现启动前孤儿进程清理 + QMP 超时保护 + `vars.fd` 备份恢复。
- **验收标准**：`kact vm import` 无损接管现有 4 台 VM；`kact vm start/stop/snapshot/restore` 在 Linux 与 Windows VM 上实测 100% 通过；关闭全部 VM 后零残留 `qemu`/`swtpm` 进程。
- **可独立交付成果**：全自动托管 QEMU 虚拟机管理器与 `QemuExecutor`。

---

### Phase 3：跨平台矩阵构建、节点级 DAG 与 32 GiB 资源调度 `[P0]`

- **目标**：实现 32 GiB 宿主机安全内存调度、节点级 DAG 流式派发、交叉编译自动路由与失败步骤断点恢复。
- **具体任务**：
  1. 实现宿主机遥测采集 `src/infrastructure/host_metrics.k`（macOS `vm_stat`/`sysctl`/`df`/活跃 QEMU RSS）。
  2. 实现领域层 `src/domain/resource_budget_ctx.k`（32 GiB RAM/Swap/磁盘硬预算准入、VM Lease 复用优先级、波次排程）。
  3. 改造 `runner.k` 从 Stage 屏障改为**节点级就绪队列** + `build_steps` 持久化检查点 + `kact build --resume <run_id>` 断点恢复。
  4. 支持 `~/.kact/infra.kcl` 的 `cross_route` 声明与 `kact build` 一键多架构触发。
- **涉及源码文件**：`src/runner.k`、`src/planner.k`、`src/interfaces/cli_router.k`
- **新增模块**：`src/domain/resource_budget_ctx.k`、`src/infrastructure/host_metrics.k`、`src/application/build_orchestrator.k`
- **接口与数据结构**：`HostMetrics`、`ResourceClaim`、`ScheduleDecision`、`StepCheckpoint`
- **前置依赖**：Phase 2
- **工作量估算**：5–6 人日
- **风险**：并发调度引入竞态或死锁 → 为 `resource_budget_ctx.k` 编写配套 TLA+ 规约（延续 `kact` 形式化验证传统）。
- **验收标准**：32 GiB 本机一键跑 6 架构矩阵时并发 VM 自动受限于内存红线（≤2 台 6 GiB VM），零 OOM、Swap 增量可控；单节点失败后可仅重试该节点并复用前置交叉编译产物。
- **可独立交付成果**：命令行一键安全跑通六架构矩阵构建引擎（`kact build --all`）。

---

### Phase 4：构建中心、任务详情与实时日志页面 `[P1]`

- **目标**：上线 `kact ui` 全局控制台，交付概览、6 架构构建中心与 DAG + SSE 实时日志详情页。
- **具体任务**：
  1. 新增 `kact ui [--host 127.0.0.1] [--port 10350]` 启动全局构建控制面（无需依赖单仓库 `kact.kcl`）。
  2. 在 `control_api.k` 新增 `/api/build/*`、`/api/projects/*`、`/api/metrics/host` 及 **HTTP SSE 日志流** `/api/build/runs/:id/stream`。
  3. 重构并重新挂载 `web_dashboard.k` + `web_dashboard_ci.k`，引入 11 项左侧导航，实现：概览 Dashboard、跨平台 6 架构构建中心（联动 32 GiB 内存预算提示）、构建详情（交叉编译 DAG + Step 树 + SSE 实时日志搜索/错误高亮 + 节点重试/恢复）。
- **涉及源码文件**：`src/interfaces/control_api.k`、`src/interfaces/web_dashboard.k`、`src/interfaces/web_dashboard_ci.k`、`src/interfaces/cli_router.k`
- **新增模块**：`src/interfaces/web_build_center.k`、`src/interfaces/web_build_detail.k`
- **接口与数据结构**：REST/SSE 契约见 [`local-build-ui.md`](./local-build-ui.md) 第 4 节。
- **前置依赖**：Phase 3
- **工作量估算**：6–7 人日
- **风险**：单线程 `control_api.k` 处理长连接 SSE 可能阻塞其他 HTTP 请求 → SSE 连接移交独立轻线程或复用非阻塞事件循环写缓冲。
- **验收标准**：浏览器打开 `:10350` 可一键勾选 6 架构启动真实构建，实时观看 DAG 状态与流式日志，支持浅/深色主题与中英切换。
- **可独立交付成果**：可用的一键六架构可视化构建中心与实时日志控制台。

---

### Phase 5：虚拟机管理与构建环境管理页面 `[P1]`

- **目标**：将 QEMU 虚拟机生命周期、9 步创建向导与跨节点工具链环境治理全面可视化。
- **具体任务**：
  1. 新增 `src/infrastructure/env_manager.k`（探测 Rust/K/LLVM/Zig/Bun/Node/xwin/Inno/sysroot/macOS SDK 版本、生成环境锁文件与漂移报告）。
  2. 在 `control_api.k` 新增 `/api/vms/*` 与 `/api/envs/*` 路由。
  3. 实现 UI「虚拟机管理」（卡片/列表、启停/快照/克隆/控制台/SSH/外置盘安全停机 + 9 步创建向导）与「构建环境管理」（版本矩阵、漂移高亮、一键巡检与初始化日志）。
- **涉及源码文件**：`src/interfaces/control_api.k`、`src/interfaces/web_dashboard.k`
- **新增模块**：`src/infrastructure/env_manager.k`、`src/interfaces/web_vm_console.k`、`src/interfaces/web_env_console.k`
- **接口与数据结构**：`ToolchainProbeResult`、`EnvDriftItem`、`VmWizardDraft`
- **前置依赖**：Phase 2、Phase 4
- **工作量估算**：5–6 人日
- **风险**：9 步向导中的 Windows 首次安装耗时较长且依赖交互反馈 → 提供 QMP `screendump` 定时缩略图与实时串口日志，支持后台异步安装。
- **验收标准**：可通过 Web 页面完成 1 台 Ubuntu ARM64/x64 VM 的向导创建、快照、回滚与环境巡检。
- **可独立交付成果**：可视化虚拟机与工具链环境管理平台。

---

### Phase 6：构建缓存与交叉编译专项优化 `[P1]`

- **目标**：落地 [`local-build-performance.md`](./local-build-performance.md) 中的核心提速项，大幅缩短 Windows 与 Linux x64 构建耗时。
- **具体任务**：
  1. 启用独立持久化缓存盘（`cargo-xwin-cache.qcow2`）与跨项目 `sccache` 共享服务。
  2. 支持 `batch_targets` 合并单次 `krun-arm64` 作业（共享 proc-macro 编译），同时修复 KStudio 双目标重复编译。
  3. 引入 `zstd -3` 产物压缩传输、增量源码同步（`rsync`/`git bundle`）、VM 提前 90s 预热、VirtIO-Net Windows 驱动模板升级与 `win-ARM64` 受控 HVF 探针测试。
  4. 新增 UI「缓存管理」页面与 `kact cache stats/prune`。
- **涉及源码文件**：`src/artifactcache.k`、`src/infrastructure/qemu_manager.k`、`src/infrastructure/ssh_transport.k`、`src/application/build_orchestrator.k`
- **新增模块**：`src/infrastructure/cache_pool.k`、`src/interfaces/web_cache_console.k`
- **前置依赖**：Phase 3、Phase 5
- **工作量估算**：5–7 人日
- **风险**：不可信分支写缓存污染主干 → 强制 `pr_readonly = true` 隔离缓存作用域。
- **验收标准**：重新运行 B1–B4 基准套件，Windows 编译耗时降低 ≥45%，6 架构温构建总墙钟时间 ≤35 min，Swap 增量 <2 GiB。
- **可独立交付成果**：跨项目共享缓存池 + 实测提速基准对比报告。

---

### Phase 7：构建产物与两阶段发布管理 `[P1]`

- **目标**：实现结构化产物库（SHA-256 / SBOM / 签名状态）与高安全两阶段 GitHub Releases 发布管理页面。
- **具体任务**：
  1. 升级 `artifacts.k` 接入 `build_store.k` 的 `artifacts` 表（记录 SHA-256、CycloneDX `.cdx.json`、签名/公证状态、测试报告、保留 GC）。
  2. 实现领域策略 `src/domain/release_policy_ctx.k`（6 架构完整性校验、commit 一致性、禁止未签名 macOS 发布正式版、两阶段屏障规则）。
  3. 实现 `src/infrastructure/github_release.k` & `src/application/release_service.k`（精确 Tag 推送、带指数退避重试的资产上传、两阶段 Feed 发布、公开 HTTPS 回读校验、自动备份与回滚）。
  4. 实现 UI「构建产物」与「发布管理」（6 平台×5 维完整性矩阵、Release Notes 编辑、补发缺失架构、回滚）。
- **涉及源码文件**：`src/artifacts.k`、`src/interfaces/control_api.k`、`src/interfaces/cli_router.k`
- **新增模块**：`src/domain/release_policy_ctx.k`、`src/infrastructure/github_release.k`、`src/application/release_service.k`、`src/interfaces/web_release_console.k`
- **接口与数据结构**：`ArtifactRecord`、`ReleaseMatrix`、`ReleasePlatformCell`、`PublishPlan`
- **前置依赖**：Phase 3、Phase 4
- **工作量估算**：5–6 人日
- **风险**：GitHub API 瞬时限流或大文件上传中断 → 实现分资产幂等重试 + 仅在全部二进制资产校验通过后才上传 Feed。
- **验收标准**：针对测试仓库完成 Draft → Stable 全流程两阶段发布、故意制造缺项被门禁拦截、公开 URL 回读校验与一键回滚实测通过。
- **可独立交付成果**：完整产物仓库 + 6 架构两阶段发布管理器。

---

### Phase 8：KStudio 现有构建流程迁移 `[P1]`

- **目标**：按 [`kstudio-migration.md`](./kstudio-migration.md) 将 KStudio 6 架构构建与发布平稳迁移到 `kact` 统一平台，且保留旧脚本作为回退直至正式版验证通过。
- **具体任务**：
  1. 修复 `kstudio/port/tools/qemu-win-stage:L23` 双目标重复编译 Bug。
  2. 新增标准 `.github/workflows/cross-build.yml` 与可选 `.kact/build.kcl`。
  3. 将 KStudio Windows Stage B 从手工 FAT32 USB 盘迁移至自动 SSH + PowerShell（保留 `qemu-media` 作为离线兜底）。
  4. 跑通 KStudio 全部 6 架构候选构建、macOS Developer ID 签名公证与 Draft Release 验收。
- **涉及源码文件**：`kstudio/port/tools/qemu-win-stage`、`kstudio/.github/workflows/cross-build.yml`（新增）、`kstudio/.kact/build.kcl`（新增）
- **前置依赖**：Phase 4、Phase 5、Phase 6、Phase 7
- **工作量估算**：4–5 人日
- **风险**：macOS 签名钥匙串在后台线程锁定 → 使用 `local_executor.k` GUI 会话桥接并严格校验 `codesign --verify --deep --strict` + `spctl`。
- **验收标准**：通过 `kact` Web UI 一键触发 KStudio 6 架构构建，产出 32 项完整资产并与 `v0.3.32` 发布规格 100% 对等。
- **可独立交付成果**：KStudio 全自动六架构本地构建与发布流水线。

---

### Phase 9：KCode 及其他 Kense 项目接入 `[P2]`

- **目标**：验证平台通用性，将 KCode 与纯 K 生态项目（`kact` 自身、`krun`、`kfik`、`kchat`）以极简配置接入。
- **具体任务**：
  1. 迁移 `kcode/scripts/kact-{macos,qemu}.yml` 与 `qemu-package.sh` 至标准 `cross-build.yml`，与 KStudio 共享同一套 `krun-arm64`/`krun-amd64`/`win-*` VM 与 `sccache` 缓存池。
  2. 为 `kact`、`krun`、`kfik` 提供 <30 行纯 K 跨平台构建模板，替代手工发版。
  3. 在 KCode 中增加轻量“打开 kact 构建控制台”入口（内嵌 Webview 指向 `:10350`）。
- **涉及源码文件**：`kcode/.github/workflows/cross-build.yml`、`kact/.github/workflows/local-release.yml`
- **前置依赖**：Phase 8
- **工作量估算**：4–5 人日
- **验收标准**：至少 3 个 Kense 项目（KStudio、KCode、KAct 自身）在同一个 `kact` 控制台中并存管理、共享缓存、互不干扰。
- **可独立交付成果**：多项目 Kense 统一本地构建中心。

---

### Phase 10：完整真实端到端测试与形式化验证 `[P2]`

- **目标**：执行全链路真实 E2E 回归（遵循 `AGENTS.md` 真实端到端验证准则）与核心状态机形式化证明。
- **具体任务**：
  1. 编写 TLA+ 模型验证 `vm_fsm_ctx.k`（租约/关机/崩溃回收）与 `resource_budget_ctx.k`（32 GiB 内存上限/防死锁），要求 100% 不变量通过 + 全部变异体击杀。
  2. 执行 3 轮连续隔离 6 架构端到端真实构建测试（包含人工注入故障：单节点失败恢复、构建取消、VM 异常退出自愈、宿主机进程重启接管、外置盘安全停机、Draft Release 两阶段发布与回滚）。
  3. 安全审计：验证零敏感信息泄漏（日志脱敏、仓库扫描、SSH `StrictHostKeyChecking=yes`、CSRF 阻断）。
- **新增模块**：`specs/tla/VmLeaseAndBudget.tla`、`tests/run_local_build_e2e.sh`
- **前置依赖**：Phase 8、Phase 9
- **工作量估算**：4–5 人日
- **验收标准**：3/3 连续六架构 E2E 全通过（0% flake）；TLA+ 全部不变量与变异体通过；安全审计零高危项。
- **可独立交付成果**：生产就绪的 `kact v1.0` 本地跨平台构建平台。

---

## 3. 优先级汇总与推荐的第一阶段启动包

| 优先级 | 包含阶段 | 预估总工期 | 核心里程碑 |
|--------|----------|-----------|------------|
| **P0（立即可动）** | Phase 0、1、2、3 | ~18–23 人日 | `build.db` 持久化 + 统一 Executor + 托管 QEMU（零破坏接管 4 VM）+ 32 GiB 内存感知六架构 CLI 构建 |
| **P1（产品化闭环）** | Phase 4、5、6、7、8 | ~25–31 人日 | `:10350` 完整可视化构建中心 + VM/环境/发布页面 + 缓存提速 + KStudio 正式迁移 |
| **P2（生态扩张与加固）** | Phase 9、10 | ~8–10 人日 | KCode / KAct / KRun / KFik 接入 + 真实 E2E 3 轮压测 + TLA+ 验证 |

### 推荐立刻启动的第一阶段任务（Week 1 最小高价值切片）

1. **P0-1（1 天）**：在 KStudio 中先行修复 `kstudio/port/tools/qemu-win-stage:L23` 的双目标重复编译 Bug（最小 1 行改动，立省 ~50% Windows 编译耗时）。
2. **P0-2（2 天）**：在 `kact` 中拆分持久化 `build_store.k`（`$HOME/.kact/build.db`），彻底解决 `kact up` 重启清空 CI 运行历史与日志的问题。
3. **P0-3（3 天）**：在 `kact` 中实现 `src/domain/runner_match_ctx.k`（`runs-on` 多标签集合匹配）与 `src/executor.k` 统一执行器骨架，打通 Host + SSH 步级异构执行与 Artifact v4 反向隧道。
