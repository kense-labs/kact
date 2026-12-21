# kact 本地跨平台构建系统：可视化管理页面与交互设计

> **设计依据**：深度对齐 `kact/src/interfaces/web_dashboard.k` 现有 **KUI 设计系统**（纯黑白极简工业铬风格、Geist + Geist Mono 字体、8px 圆角、浅色/深色主题、中英双语、零前端构建链）以及 `KCode` / `KStudio` 的高密度开发者工具视觉语言。  
> **高保真交互原型**：见同目录 [`local-build-prototype.html`](./local-build-prototype.html)（可直接双击或用浏览器打开交互，所有模拟数据均显式标注）。

---

## 1. UI 载体技术选型评估

鉴于 `kact` 已内置纯 K HTTP Control API（`control_api.k`，`:10350`）与嵌入式 KUI Web Dashboard（`web_dashboard.k`、`web_dashboard_ci.k`），对三种形态做工程评估：

| 方案 | 架构方式 | 优势 | 劣势 | 结论 |
|------|---------|------|------|------|
| **方案 A：独立嵌入式 Web UI（`kact ui` / `:10350`）** | 延续 `web_dashboard.k` 架构，单二进制纯 K 内嵌静态 HTML/CSS/JS（无 Node/React 运行时），新增 `kact ui` 常驻模式直接服务全局构建控制面 | ① **零依赖**，延续 `1.4 MiB` 单二进制纯 K 约束；② 100% 复用现有 `control_api.k` CSRF/Host 防护、KUI Token、DAG 渲染器与日志引擎；③ **浏览器 & KCode/KStudio Webview 通用**；④ 支持远程局域网安全隧道访问 | 需注意纯 K 字符串模板维护性（建议 Phase 4 引入编译期资源嵌入或分模块 `web_build_*.k`） | **首选推荐（P0 主形态）** |
| **方案 B：直接嵌入 KCode 原生 UI** | 用 Rust/GPUI 在 KCode 中重写构建管理界面 | 与 KCode 原生窗口体验融为一体 | ① 违反纯 K 优先与单二进制解耦原则；② 绑定 KCode 版本周期，独立 CLI 用户、KStudio 用户或无头构建机无法使用 | **作为轻量集成形态**：KCode/KStudio 通过内置面板或 Webview 直连 `http://127.0.0.1:10350`（无需重写 UI） |
| **方案 C：独立桌面客户端（GPUI / Tauri / Electron）** | 新建独立桌面 App 工程 | 可拥有原生系统托盘和菜单栏 | ① 引入 Rust/WebKit 维护重担与跨平台打包成本；② 重复建设严重 | **不推荐**（长期如确需菜单栏快捷状态，可在 Phase 10 后做一个 <500 行的极薄托盘壳直连 `:10350`） |

> **关键整改**：立即修复当前 `web_dashboard.k` 与 `web_dashboard_ci.k` 割裂的问题，新增 `kact ui [--port 10350]` 命令直接启动不依赖特定 `kact.kcl` 的全局跨平台构建控制台，同时在 `kact up` 中保留 Dev Workspace 模式无缝切换。

---

## 2. 信息架构与导航结构

采用左侧窄导航栏（216px，可折叠）+ 顶部 48px KUI 精准 Chrome Bar（宿主机内存/CPU 实时胶囊 + 全局 `Cmd+K` 命令面板 + 语言/主题切换 + 安全弹出外置盘指示）：

```text
kact Console (:10350)
├── 概览 Dashboard          [P0] 运行中/排队任务、成功率、宿主机 32GiB 内存/磁盘水位、快捷操作
├── 项目 Projects           [P1] 多项目注册（KStudio / KCode / KAct / KRun...）、分支与版本同步
├── 工作流 Workflows        [P1] 标准 .github/workflows/*.yml 浏览、Schema 校验、DAG 预览
├── 构建中心 Builds         [P0 · 核心] 6 架构目标选择卡片、并发与内存预算守卫、一键六架构启动 & 历史
│   └── 构建任务详情 Detail  [P0 · 核心] 可视化交叉编译 DAG、Job/Step 树、SSE 实时日志、时间线、资源曲线、节点重试/断点恢复
├── 构建节点 Runners        [P1] Local Native / 本地虚拟化 / SSH / 本地容器运行时 统一节点池、标签与健康探针
├── 虚拟机 Virtual Machines [P0] 卡片/列表视图、启停/快照/克隆/控制台/SSH、9 步创建向导、外置盘安全卸载
├── 构建环境 Environments   [P1] 工具链版本锁、SDK/sysroot/xwin/fxc 状态、环境漂移比对、初始化日志
├── 构建产物 Artifacts      [P1] 产物索引、SHA-256、CycloneDX SBOM、签名状态、保留清理、下载
├── 发布管理 Releases       [P1] 6 平台×5 维完整性矩阵、两阶段发布门禁、回读校验、补发缺失架构、回滚
├── 缓存管理 Cache          [P2] Actions Cache / Cargo / sccache / xwin / Bun 命中率与空间清理
└── 设置 Settings           [P2] infra.kcl 可视化编辑、32GiB 内存红线、签名 Profile 名称、安全策略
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

- **视图切换**：卡片视图（含 CPU/RAM 实时条、盘容、加速徽章、快照数）与紧凑表格视图。
- **单机全功能操作**：启动 / 优雅关机（QMP）/ 重启 / 克隆 / 创建快照 / 恢复快照 / 打开控制台（串口日志 + QMP 截图预览）/ 复制 SSH 命令或 Web 诊断执行 / 查看系统信息与磁盘 CoW 链路 / 设为只读构建模板。
- **顶部工具栏**：「创建虚拟机（9 步向导）」「导入已有 VM（一键接管 `kact-vms`）」「停止全部 VM（安全卸载外置盘）」。
- **9 步创建向导 Modal**：左侧 9 步进度轨 + 右侧表单区，实时校验镜像 SHA-256 与 32 GiB 宿主机内存影响。

### 页面 5：构建环境管理（Environments）

- 按节点（Host + 各 本地 VM）与工具链维度展示矩阵表：Rust、K/Klang、LLVM 20、Zig、Bun、Node、`cargo-xwin`、Inno Setup 6、Linux x64 `sysroot`、macOS SDK、签名证书状态。
- 自动高亮**版本漂移**（例如宿主机 `bun 1.4.2` vs 锁定 `1.4.5`），支持「一键巡检全部环境」「锁定当前版本清单」「查看初始化日志」「应用更新脚本」。

### 页面 6：发布管理（Releases）

- 顶部版本选择器 + 发布渠道切换（`Draft` / `Stable` / `Pre-release`）+ Git Tag 与 Commit SHA 强绑定展示。
- **6 平台 × 5 维完整性矩阵**（与 KStudio v0.3.32 完全对齐）：
  - 列：平台架构 | 安装包（DMG/EXE/AppImage）| 更新包/便携包（ZIP/tar.gz）| 冒烟测试 | 代码签名/公证 | 发布状态 | 单架构补发操作
- **右侧/底部两阶段发布检视器**：
  - Release Notes Markdown 编辑器；
  - 明确可视化 **Phase 1（上传并校验二进制资产 + SHA256SUMS）→ Phase 2（原子发布更新清单 `*.json`）→ Phase 3（公开 HTTPS 回读比对）** 门禁状态；
  - 任一前置检查未过（如 macOS 未公证或某架构 SHA-256 缺失）时自动阻断发布，并支持「补发缺失架构」与「从备份回滚上一版本」。

---

## 4. 前后端 API 契约扩展（挂载于现有 `control_api.k`）

在保留现有 `/api/v1alpha1/*`、`/api/control/*`、`/api/k3s/*`、`/api/ci/*` 的基础上，新增统一 REST + SSE 路由（全量沿用 `is_control_post_authorized` 防护）：

| 路由组 | 端点 | 用途 |
|--------|------|------|
| **Build Center** | `GET /api/build/overview`、`POST /api/build/start`、`GET /api/build/runs/:id`、`GET /api/build/runs/:id/stream` (SSE)、`POST /api/build/runs/:id/retry`、`POST /api/build/runs/:id/resume`、`POST /api/build/runs/:id/cancel` | 六架构矩阵触发、DAG 状态、实时日志流、单节点重试与断点恢复 |
| **Projects** | `GET /api/projects`、`POST /api/projects/register`、`POST /api/projects/:id/sync-version` | 多项目纳管与版本探测 |
| **Virtual Machines** | `GET /api/vms`、`POST /api/vms/create`、`POST /api/vms/import`、`POST /api/vms/:id/{start,stop,restart,clone,snapshot,restore,set-template}`、`GET /api/vms/:id/console`、`POST /api/vms/stop-all` | 本地虚拟化 全生命周期、QMP 状态与外置盘安全停机 |
| **Environments** | `GET /api/envs`、`POST /api/envs/probe`、`POST /api/envs/lock` | 工具链探测、漂移比对与版本锁 |
| **Artifacts & Cache** | `GET /api/artifacts`、`GET /api/artifacts/:id/download`、`POST /api/artifacts/gc`、`GET /api/cache/stats`、`POST /api/cache/prune` | 产物索引下载、SHA-256/SBOM 查看与缓存清理 |
| **Releases** | `GET /api/releases`、`POST /api/releases/verify-matrix`、`POST /api/releases/publish`、`POST /api/releases/backfill`、`POST /api/releases/rollback` | 6×5 完整性校验、两阶段发布与回滚 |
| **Observability** | `GET /api/metrics/host` | 宿主机 CPU、32 GiB RAM 分段、Swap、磁盘与活跃 VM 遥测 |

---

## 5. 视觉一致性规范（复用 `kact` KUI Token）

完全沿用 `kact/src/interfaces/web_dashboard.k:L14-L45` 的设计词表，确保与 KCode / KStudio 高度一致：
- **色彩**：浅色 `--bg:#f8f8f8` / `--surface:#ffffff` / `--ink:#09090b`；深色 `--bg:#0e0e10` / `--surface:#161619` / `--ink:#fafafa`；语义色严格克制，仅用于状态徽章（`--success` / `--warning` / `--danger` / `--info`）。
- **排版**：正文字号 `13px–13.5px` (`Geist Variable` / `Inter` / `PingFang SC`)，数据/版本号/耗时/SHA/日志全部使用 `tabular-nums` 等宽字体 (`Geist Mono`)。
- **信息密度**：卡片 padding 12–16px，表格行高 36–40px，禁止营销大头图、无意义渐变和浮夸阴影。
