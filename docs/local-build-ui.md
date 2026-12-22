# kact 本地跨平台构建系统：可视化控制台与交互架构

> **当前实现**：基于 **React 19 + Tailwind CSS v4 + `@kense/ui` Zeron 设计系统** 构建的单文件嵌入式 Web 控制台，通过 `node ui/build.mjs` 编译内联为纯 K 模块 `src/interfaces/web_build_console.k`（供 `kact ui` 直接服务）与 `src/interfaces/web_dashboard.k`（供 `kact up` 的 Dev / Cluster / CI 工作台服务，顶部一键跳转 `/build`）。运行时 **零 Node / 外部静态文件依赖**，单二进制纯 K 直接提供全部 HTTP + SSE 交互能力。
> **静态设计原型**：同目录 [`local-build-prototype.html`](./local-build-prototype.html) 保留早期高保真交互参考。

---

## 1. UI 载体架构（已落地）

`kact` 内置纯 K HTTP Control API（`src/interfaces/control_api.k`，默认 `:10350`）同时托管两个入口，共享同一套 CSRF / Host / Origin 安全防护与 SQLite WAL 持久化存储：

| 入口 | 启动命令 | 内嵌源码模块 | 定位 |
|------|---------|-------------|------|
| **Build Console (`/build` 或 `kact ui` 根路径 `/`)** | `kact ui [--port 10350]` | `ui/src/build/*` → `src/interfaces/web_build_console.k` | 12 视图全局跨平台构建控制台：6 架构构建中心、交叉编译 DAG、实时 SSE 日志、VM 驾驶舱、Git VM-as-Code、工具链 Profile 探针、产物与 PE 预检、三段式发布门禁 |
| **Dev / K3s / CI Dashboard (`/` in `kact up`)** | `kact up [--port 10350]` | `ui/src/App.tsx` → `src/interfaces/web_dashboard.k` | 本地 `kact.kcl` 多服务与同捆 `./k3s` 集群开发控制台，顶栏内置 **「构建控制台 (/build)」** 快捷跳转 |
| **KCode / KStudio 集成** | 内置面板直连 `http://127.0.0.1:10350` | 复用同源 Web UI | 无需用 Rust/GPUI 重复造轮子，CLI / 浏览器 / IDE Webview 体验完全一致 |

---

## 2. 信息架构与 12 个核心视图

采用左侧导航栏（`KenseAppShell`）+ 顶部 44px 粘性顶栏（压力感知宿主机 RAM / Reclaimable 实时胶囊 + 全局 `Cmd+K` 快速跳转面板 + 中/英双语 + 浅色/深色主题 + 外置 NVMe 安全弹出状态指示）：

```text
kact Build Console (:10350)
├── 概览 Dashboard          [P0] KPI 指标、32 GiB 压力感知内存条（实占/可回收缓存/7G 保底/压力等级）、最近构建与快捷操作
├── 项目 Projects           [P1] 多项目自动发现与注册（KStudio / KCode / KAct / KRun）、build.kcl 与 GHA 状态
├── 工作流 Workflows        [P1] 标准 .github/workflows/*.yml 浏览与触发
├── 构建中心 Builds         [P0 · 核心] 6 架构目标卡片、candidate/signed/release 模式、并发滑块与 7G 保底内存估算
├── 任务详情 Detail         [P0 · 核心] SVG Bezier 交叉编译 DAG、Job/Step 树、SSE 实时日志、节点重试、等效 CLI 命令
├── 构建节点 Runners        [P1] Local Native / HVF / TCG / SSH 节点池、加速等级与租约状态
├── 虚拟机 Virtual Machines [P0] 运行实例（卡片/列表、一键复制 kact vm ssh、L1 哈希、调配启动/429 降配、SSH/日志、模板 GC、Windows 向导、Win PE 预检）+ Git 代码化蓝图（Up/重烘焙 L1/重置/导出 .kbox）
├── 构建环境 Environments   [P1] default / rust-cross / tauri-cross 三 Profile 切换、rustup vs Homebrew PATH 冲突告警、cargo-xwin/LLVM/NSIS 探测
├── 构建产物 Artifacts      [P1] 六架构产物表、SHA-256 一键复制、签名状态、Windows 产物一键触发 Tier-1 PE 预检
├── 发布管理 Releases       [P1] 6 平台×5 维完整性矩阵、三段式发布门禁校验与公开回读
├── 缓存管理 Cache          [P2] Cargo / sccache / xwin / Bun 缓存统计
└── 设置 Settings           [P2] 32 GiB 压力感知红线、可回收缓存与 vm_pressure_level 实时遥测、内存预算策略参数
```

---

## 3. 六大核心页面交互与组件规格

### 页面 1：构建概览（Dashboard）

- **顶部 KPI 条（5 列高密度指标卡）**：运行中任务（含活体呼吸点）、排队等待数、近 30 次构建成功率、平均六架构总耗时、活跃 Runner / 运行中 VM 数（如 `2 / 4 VMs · 12.0 GiB`）。
- **宿主机资源健康带（针对 32 GiB Mac 定制）**：
  - 物理内存分段条（macOS 系统 + Native 编译 + 本地 VM 占用 + 可用余量）+ Swap 告警灯；
  - CPU 12 核利用率 + 外置 NVMe（`<external-nvme>`）与系统盘 `/` 可用空间双进度条。
- **双栏主区**：左栏为「最近构建记录」（状态图标 + 项目 + 版本/Tag + 6 架构迷你状态矩阵点 + 耗时 + 跳转详情）；右栏为「最近发布版本」与「快捷操作面板」（新建六架构构建、运行工作流、创建虚拟机、发布版本、安全停止所有 VM）。

### 页面 2：跨平台构建中心（Builds — 核心页面）

- **顶部配置区（紧凑两行表单，零营销留白）**：
  - 第 1 行：项目选择器（`kstudio` / `kcode` / `kact`）、Git Ref（分支 / Tag / Commit SHA）、构建版本（自动读取 `product.json` / `Cargo.toml`）、构建模式（`candidate` 本地候选 / `signed` 正式签名 / `release` 构建并准备发布）。
  - 第 2 行：并发度滑块（1–4，**实时联动 32 GiB 内存预算计算器**——当用户选择并发 >2 台 VM 时自动弹出琥珀色内存压力提示并建议自动分批调度）、开关组（`执行测试`、`代码签名`、`构建后自动进入发布草稿`）。
- **六架构构建目标选择网格（2×3 高信息密度可选卡片）**：

```text
┌──────────────────────────────┬──────────────────────────────┐
│ [✓] macOS ARM64              │ [✓] macOS Intel (x64)        │
│ Native (Apple Silicon)       │ Cross Compile + Rosetta 2    │
│ 就绪 · 上次 ✓ · 预计 ~4m     │ 就绪 · 上次 ✓ · 预计 ~5m     │
│ [▓▓▓▓▓▓▓▓░░] DMG · ZIP · SBOM│ [▓▓▓▓▓▓▓░░░] DMG · ZIP · SBOM│
├──────────────────────────────┼──────────────────────────────┤
│ [✓] Windows ARM64            │ [✓] Windows x64              │
│ 本地虚拟化 (HVF Cross -> Win VM)   │ 本地虚拟化 (HVF Cross -> TCG VM)   │
│ 就绪 · 上次 ✓ · 预计 ~11m    │ 就绪 · 上次 ✓ · 预计 ~15m    │
│ [▓▓▓▓▓░░░░░] EXE · ZIP       │ [▓▓▓░░░░░░░] EXE · ZIP       │
├──────────────────────────────┼──────────────────────────────┤
│ [✓] Linux ARM64              │ [✓] Linux x64                │
│ 硬件加速虚拟机 (HVF) (krun-arm64)        │ 硬件加速虚拟机 (HVF) Cross -> TCG Verify │
│ 就绪 · 上次 ✓ · 预计 ~6m     │ 就绪 · 上次 ✓ · 预计 ~8m     │
│ [▓▓▓▓▓▓▓▓▓░] AppImage · tgz  │ [▓▓▓▓▓▓░░░░] AppImage · tgz  │
└──────────────────────────────┴──────────────────────────────┘
```

- **卡片交互细节**：
  - 点击卡片切换勾选；支持顶栏「全选 6 架构」「仅 macOS」「仅 Linux」「仅 Windows」「仅失败重试」快捷胶囊。
  - 每卡显示：OS 矢量图标、架构、执行器 + 加速方式徽章（`Native` / `Cross` / `硬件加速虚拟机 (HVF)` / `跨架构模拟虚拟机 (TCG)`）、环境就绪状态点（未就绪时可直接点击诊断）、上次构建结果、预计耗时、当前进度条。
  - 主按钮：**「启动跨平台构建（已选 N 个目标）」** — 点击后校验宿主机磁盘与工具链探针，立即创建持久化 Run 并平滑跳转至构建任务详情页。

### 页面 3：构建任务详情（Build Detail）

参考 GitHub Actions + Linear 精准工艺，采用「顶部摘要条 + 可折叠交叉编译 DAG 画布 + 左侧 Job/Step 树 + 右侧多标签工作区（实时日志 / 构建时间线 / 资源曲线 / 产物列表 / 测试报告）」：

- **可视化交叉编译 DAG**：
  - 使用 Bezier SVG 连线清晰区分并行车道与跨 VM 依赖边：
    - `cross-linux-x64 [krun-arm64 · HVF]` ──(`zstd bin`)──▶ `package-linux-x64 [krun-amd64 · TCG]`
    - `cross-win-arm64 [krun-arm64 · HVF]` ──(`portable zip`)──▶ `package-win-arm64 [win-ARM64]`
    - `cross-win-x64 [krun-arm64 · HVF]` ──(`portable zip`)──▶ `package-win-x64 [win-x64 · TCG]`
  - 悬停任一节点高亮完整上下游链路；点击节点直接过滤左侧 Step 树与右侧日志。
- **实时终端日志（SSE + 零抖动增量渲染）**：
  - 支持步骤折叠组（`<details>`）、时间戳开关、自动换行、自动跟随底部 + 未读行数悬浮跳转按钮；
  - 关键词搜索 + 高亮、正则模式、**「仅看错误」**一键过滤与**「下一个错误」**跳转；
  - 自动脱敏 `***` 视觉标记与日志导出。
- **精准恢复操作栏**：
  - `取消全部`、`单独重试失败节点`、`从失败步骤恢复（复用前置编译产物）`、`查看等效 CLI 命令`。

### 页面 4：虚拟机管理（Virtual Machines）

- **双子页签**：
  - **运行实例（VM Fleet）**：支持卡片/列表切换；每张卡片展示 OS 图标、HVF/TCG 加速徽章、L1 模板哈希、SSH 端口、PID/TPM2/租约、一键复制 `kact vm ssh <name>`，以及 `启动` / `调配启动 (--ram/--wait)` / `停止` / `SSH / 日志` / `SSH 冒烟` / `快照` / `克隆` / `删除 (--purge)` 全套操作；启动命中 `HTTP 429` 内存预算拒绝时自动弹出含预算明细与一键建议降配值（`--ram`）的调配启动弹窗。
  - **Git 代码化蓝图（Git VM-as-Code）**：实时展示 `.kact/vms.kcl` + `.kact/vms.lock` 的 L0→L1 漂移矩阵与 Git 卫生检查告警，支持 **Up 自动下载 cloudimg 与生成 SSH 密钥** 开关、单机 `Up` / `重烘焙 L1` / `<100ms 重置` / `导出 .kbox`（Windows 授权介质禁用并提示 403 合规红线）、`查看 vms.kcl`、`同步 Lock`、`反向导出蓝图`。
- **顶部工具栏**：「创建虚拟机（9 步向导）」「Windows 向导（`init-windows` 合规向导）」「Win PE 预检（Tier-1）」「模板 GC（孤儿模板扫描与回收）」「导入目录」「回收空闲」「停止全部」。

### 页面 5：构建环境管理（Environments）

- 顶部内置三档 Profile 分段切换器（`default` / `rust-cross` / `tauri-cross`），调用 `GET /api/envs?profile=...` 实时探测宿主机工具链：
  - `default`：QEMU、`qemu-img`、`swtpm`、`zstd`、`7z`、`k`、`bun`、`node`、`cargo`、`rustc`、`zig`、`gh`、`ssh` 等基础工具；
  - `rust-cross` / `tauri-cross`：额外核验 `rustc`（检测 Homebrew 抢占 `rustup` 的 PATH 冲突并输出警告横幅）、`x86_64-pc-windows-msvc` rust-std、`cargo-xwin`、`lld-link` / `llvm-rc` / `clang-cl`、`makensis`（NSIS）、`xwin` CRT 缓存、`llvm-readobj` 与 UTF-8 Locale 护栏。

### 页面 6：发布管理（Releases）

- 顶部版本选择器 + 发布渠道切换（`Draft` / `Stable` / `Pre-release`）+ Git Tag 与 Commit SHA 强绑定展示。
- **6 平台 × 5 维完整性矩阵**（与 KStudio v0.3.32 完全对齐）：
  - 列：平台架构 | 安装包（DMG/EXE/AppImage）| 更新包/便携包（ZIP/tar.gz）| 冒烟测试 | 代码签名/公证 | 发布状态 | 单架构补发操作
- **右侧/底部两阶段发布检视器**：
  - Release Notes Markdown 编辑器；
  - 明确可视化 **Phase 1（上传并校验二进制资产 + SHA256SUMS）→ Phase 2（原子发布更新清单 `*.json`）→ Phase 3（公开 HTTPS 回读比对）** 门禁状态；
  - 任一前置检查未过（如 macOS 未公证或某架构 SHA-256 缺失）时自动阻断发布，并支持「补发缺失架构」与「从备份回滚上一版本」。

---

## 4. 前后端 API 契约（挂载于 `src/interfaces/control_api.k`）

在保留现有 `/api/v1alpha1/*`、`/api/control/*`、`/api/k3s/*`、`/api/ci/*` 的基础上，统一提供构建控制面 REST + SSE 路由（全量沿用 `is_control_post_authorized` 同源/CSRF 防护）：

| 路由组 | 端点 | 用途 |
|--------|------|------|
| **Build Center** | `GET /api/build/overview`、`POST /api/build/start`、`GET /api/build/runs`、`GET /api/build/run?id=N`、`GET /api/build/stream?id=N` (SSE)、`POST /api/build/retry`、`POST /api/build/cancel` | 六架构矩阵触发、DAG 状态、实时日志流、节点重试与取消 |
| **Projects & Workflows** | `GET /api/projects`、`POST /api/projects/discover`、`GET /api/workflows`、`GET /api/runners` | 多项目自动发现、GHA 工作流列表与 Runner 节点池 |
| **Virtual Machines** | `GET /api/vms`、`POST /api/vms/create`、`POST /api/vms/import`、`POST /api/vms/{start,stop,stop-all,reap-idle,snapshot,clone,smoke,rm,gc,init-windows,verify-win-pe}`、`GET /api/vms/console?name=...`、`GET /api/vms/logs?name=...&tail=N` | VM 全生命周期、`--ram/--wait` 启动与 429 预算明细、串口日志、孤儿模板 GC、Windows 合规向导与 Tier-1 PE 预检 |
| **Git VM-as-Code** | `GET /api/vms/iac/diff`、`GET /api/vms/iac/spec`、`POST /api/vms/iac/{up,lock,provision,reset,export-spec,box-export,box-import}` | `.kact/vms.kcl` 漂移检测、三层 CoW 收敛/重烘焙/重置与 `.kbox` 合规导出导入 |
| **Environments** | `GET /api/envs?profile=default\|rust-cross\|tauri-cross` | 宿主机工具链与交叉编译 Profile 探测及 PATH 冲突警告 |
| **Artifacts & Releases** | `GET /api/artifacts`、`POST /api/artifacts/register`、`GET /api/releases`、`POST /api/releases/verify-matrix` | 产物索引与 SHA-256、6×5 发布完整性校验 |
| **Observability** | `GET /api/metrics/host` | 宿主机 CPU、32 GiB 压力感知 RAM（`usedRamMb`/`reclaimableRamMb`/`availableRamMb`/`vmPressureLevel`）、Swap、磁盘与活跃 VM 遥测 |

---

## 5. 视觉一致性规范（`@kense/ui` Zeron 设计系统）

前端位于 `ui/src/build/`，使用 `@kense/ui` 官方组件库与 Tailwind CSS v4 Token，由 `node ui/build.mjs` 打包内联进纯 K 单二进制：
- **色彩**：遵循 Zeron 浅色/深色语义 Token（`bg-surface-base` / `bg-surface-floating` / `border-border` / `text-fg-subtle`），状态色严格克制用于 Badge 与 Alert（`success` / `warning` / `danger` / `info`）。
- **排版**：正文字号 `13px–13.5px`，版本号/耗时/内存/SHA-256/日志统一使用 `font-mono tabular-nums`。
- **端到端验证**：`tests/verify_ui_chrome.mjs` 通过原生 Headless Chrome CDP 在 `1440×900` 下自动遍历全部 12 视图、6 目标卡、SVG Bezier DAG、9 步向导、Git VM-as-Code、SSH/日志、模板 GC、Windows 向导、Win PE 预检、Envs `tauri-cross`、`Cmd+K`、浅/深色与中/英切换，断言 **0 控制台错误、0 横向溢出**。
