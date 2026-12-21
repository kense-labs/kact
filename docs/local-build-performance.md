# kact 本地跨平台构建系统：性能基线、优化方案与基准测试计划

> **严谨口径说明**：本文严格区分三类数据——**【实测】**（来自 2026-12-20 本机 Apple M6 32 GiB 实际构建目录时间戳、产物大小与源码配置）、**【估算】**（基于架构与工具链行为的工程推算）与**【目标】**（优化落地后的验收基线）。

---

## 1. 现状性能基线（区分实测与估算）

### 1.1 实测数据（2026-12-20 本机实测证据）

| 观测对象 | 目标架构 | 阶段 / 模式 | 实测耗时 / 数值 | 实测依据（源码与本机构建产出） |
|----------|----------|-------------|----------------|-------------------------------|
| **KCode v0.3.32** | `darwin-arm64` | 本地冷构建 + 打包 + 验证 | **~16 min**（13:31 → 13:47） | `kcode/target/macos-0.3.32/candidate.XiWhl8pC` 时间戳 |
| **KCode v0.3.32** | `darwin-x64` | 本地热缓存交叉编译 + Rosetta 验证 | **~4 min**（13:47 → 13:51）；二次温构建 **~1 min**（13:56 → 13:57） | `candidate.XiWhl8pC`、`candidate.nCw68XYf` 时间戳 |
| **KCode v0.3.32** | `darwin-arm64` | 本地温增量构建 + 打包 + 验证 | **~4 min**（13:52 → 13:56） | `candidate.nCw68XYf` 时间戳 |
| **KCode v0.3.32** | `linux-x64` Stage A (Cross) | `krun-arm64` (HVF) 首次冷交叉编译 | **~47 min**（13:26 → 14:13，产出 77 MB `bin.tar.gz`） | `kcode/target/qemu-0.3.32/linux-x64.glr9jG3u` 时间戳 |
| **KCode v0.3.32** | `linux-x64` Stage B (Verify) | `krun-amd64` (TCG) 打包 + 原生冒烟 | **~3 min**（14:13 → 14:16，产出 91.8 MB `.tar.gz`） | `kcode/target/qemu-0.3.32/linux-x64.glr9jG3u` 时间戳（**证明交叉编译 + TCG 极小验证极其高效！**） |
| **KStudio v0.3.32** | `linux-x64` 端到端 | 在 `linux-arm64` 完成后执行交叉编译 + 打包 | **~22 min**（11:53 → 12:15，温 Rust 依赖下） | `kstudio/native/target/qemu-0.3.32/linux-{arm64,x64}` 完成时间戳 |
| **KStudio v0.3.32** | `win32-x64` / `win32-arm64` | Windows TCG GUI 冒烟超时上限 | 脚本必须配置 **20 min** 超时（`WaitForExit(1200000)`） | `kstudio/port/tools/windows/qemu-install.ps1:L65` |
| **KStudio v0.3.32** | 全部 6 架构总产物 | 32 个 Release 资产 | 约 **1.66 GiB**（每架构 240–300 MB） | `gh release view v0.3.32 -R kense-labs/kstudio` 实测 |
| **宿主机内存约束** | 4 台现有 VM | 同时驻留总内存 | `4 × 6 GiB = 24 GiB`（宿主机仅 **32 GiB**） | `sysctl hw.memsize` + `<vm-root>/{vm,winvm}` |

### 1.2 瓶颈诊断（为什么当前慢且重？）

| 瓶颈 | 根因（源码级证实） | 影响程度 |
|------|-------------------|----------|
| **1. KStudio Windows 双目标重复编译（严重 Bug）** | `kstudio/port/tools/qemu-win-stage:L23` 硬编码 `--target x86_64-pc-windows-msvc --target aarch64-pc-windows-msvc`。分别跑 `win32-x64` 和 `win32-arm64` 时，每次都重复编译两个架构的完整 Release + LTO/codegen！ | **P0（直接浪费 ~50% Windows 编译时间）** |
| **2. Windows TCG 阶段人工摩擦与重型操作** | KStudio Windows Stage B 依赖人工 FAT32 虚拟盘（`qemu-media` + `monitor.sock`）+ 交互登录；`win-ARM64` 尚未启用 HVF；`win-ARM64` 使用慢速 `usb-net`（`winvm:L7`）；`qemu-install.ps1` 每次从头解压 60k 文件的便携 ZIP。 | **P0（显著拉长 Windows 端到端耗时）** |
| **3. 缺少跨项目 `sccache` 与独立缓存盘** | Rust / C++ / Zig / LLVM 编译中间产物分散在各项目 `target` 目录中，无跨项目共享编译缓存；KStudio 与 KCode 共享大量上游 Rust 依赖（GPUI/Tokio/Serde/Rayon 等）却各自重复编译。 | **P1（温构建与切分支回退慢）** |
| **4. 源码与大产物双跳 `scp` / `gzip -1`** | `qemu-package:L30-L31` 用 `gzip -1` 经宿主机中转 `krun-arm64 -> macOS -> krun-amd64`；`ssh_runners.k:L598-L704` 每次重打整包 `.tar.gz` 全量上传，无增量同步。 | **P1（每次增加 1–3 分钟 I/O）** |
| **5. 无内存感知并发调度** | 人工并行启动多台 6 GiB VM + 本机 Rust 链接，容易触发 macOS 压缩内存与外置/系统盘 Swap 抖动，反而比受控 2 路并行更慢。 | **P0（稳定性与尾延迟杀手）** |

---

## 2. 十五项性能优化专项方案

| # | 优化方向 | 具体落地方案 | 预期收益【估算】 | 优先级 |
|---|----------|-------------|------------------|--------|
| **1** | **消除 Windows 双目标重复编译** | ① 立即把 `qemu-win-stage:L23` 改为单目标 `--target "$triple"`（对齐 `kcode/scripts/qemu-win-stage.sh:L52`）；② 更优架构：在 `kact` 交叉编译调度中提供可选 `batch_targets` 合并任务——**单次 `krun-arm64` 作业同时编出 `win32-x64` 与 `win32-arm64` 两个二进制并分别产出两份 Artifact**（共享 proc-macro 与 build-script 编译开销！），再并发/顺序送入两台 Windows VM。 | Windows 编译阶段 **-45% ~ -55%** | **P0** |
| **2** | **QEMU HVF 硬件加速最大化** | ① 所有 Linux ARM64、Linux x64 交叉编译、Windows x64/ARM64 `cargo-xwin` 统一收口到 `krun-arm64` HVF（可按内存预算在无 TCG 并行时动态给到 6 vCPU / 8 GiB）；② 对 `win-ARM64` 建立受控 **QEMU 11.1.3 HVF 兼容探针**，若在最新 EDK2/virt 配置下稳定通过启动 + ISCC + 冒烟，Windows ARM64 阶段可提速 4–6×（探针不通过则自动保持 TCG，绝不强行假设）。 | Linux/Win 编译接近原生；Win-ARM64 若 HVF 过检提速 **4–6×** | **P0** |
| **3** | **Windows TCG 模拟执行极小化** | ① 彻底杜绝在 Windows VM 内运行 Rust/Zig/Node-gyp 编译；② 迁移 KStudio Stage B 到全自动 OpenSSH + PowerShell（对齐 KCode）；③ 预装 Inno Setup 6、MinGit 与 VirtIO-Win 驱动（`usb-net` → `virtio-net-pci`，`nvme`/`virtio-scsi`）；④ Inno Setup 压缩级别在 `candidate` 模式降为 `lzma2/fast`（发布模式保持 `lzma2/ultra64`）；⑤ 将重型 GUI 冒烟拆分为快速探针（`--version` + PE/依赖检查 + 启动握手，~1–2 min）与完整 E2E 冒烟（发布门禁必跑）。 | Windows TCG 候选验证 **-50% ~ -65%** | **P0** |
| **4** | **ARM64 → x64 交叉编译通用化** | 把 `qemu-cross-linux`（Clang + LLD + 抽取的 x64 `sysroot`）与 `cargo-xwin` 封装为 `kact` 标准 `ToolchainProfile`，避免在 `krun-amd64` TCG 中编译任何 Rust/C++ 代码（实测 KCode TCG 仅需 3 分钟打包验证）。 | Linux x64 端到端 **-75% ~ -85%**（对比纯 TCG 编译） | **P0** |
| **5** | **Rust Cargo 增量与持久化 target-dir** | 按 `(project, target_triple)` 在独立持久化缓存盘（`/mnt/kact-cache/cargo-target/<project>/<triple>`）持久化 `CARGO_TARGET_DIR`（参考 KCode 实践），避免每次新建临时目录触发全量依赖重编；设置 `CARGO_BUILD_JOBS` 匹配 VM vCPU（`vcpus - 1` 防 OOM）。 | 温构建编译耗时 **-65% ~ -85%** | **P0** |
| **6** | **`sccache` 跨项目共享编译缓存** | 在宿主机与 `krun-arm64` 部署共享 `sccache`（后端指向外置 NVMe 缓存盘或本机 HTTP/Unix 缓存服务），KStudio、KCode 及其他 Rust/C/C++ 项目共享第三方 crate 编译产物。 | 切分支/跨项目冷构建 **-30% ~ -50%** | **P1** |
| **7** | **Node 与 Bun 依赖缓存** | 持久化 `BUN_INSTALL_CACHE_DIR`、`PNPM_STORE_DIR` 与 `node-gyp` 头文件缓存（如 Node 24.24.0 headers），并在缓存键绑定 `pnpm-lock.yaml` / `bun.lock` 哈希；跳过无变更的 `build-exthost`。 | JS/扩展打包步骤 **-40% ~ -70%** | **P1** |
| **8** | **Zig 与 LLVM 缓存** | 持久化 `ZIG_GLOBAL_CACHE_DIR` 与 Ghostty Zig 包缓存目录，离线校验命中后零重复下载与重编。 | Zig/Ghostty 编译 **-50%+** | **P1** |
| **9** | **Windows SDK & `fxc` 着色器缓存** | 在 `krun-arm64` 持久化 `XWIN_CACHE_DIR`（CRT + Windows SDK 仅拉取一次，跨 KStudio/KCode 共享）；将 `fxc-cache` 纳入 `kact env` 受检缓存资产，自动校验 `shader.hlsl` 哈希一致性。 | 消除每次 1.5+ GiB SDK 下载与重新编译 | **P1** |
| **10** | **虚拟机预热（VM Pre-Warming）** | 启动 6 架构构建时，在 Stage A 编译接近完成前 90 秒（通过历史 ETA 预测），调度器提前预热启动下一阶段的 `krun-amd64` 或 `win-x64` VM（前提是当前内存预算允许），隐藏 30–90 秒 Windows/TCG 冷启动延迟。 | 减少阶段切换空等 **1–2 min / 台** | **P1** |
| **11** | **`qcow2` 基础镜像 + CoW 增量磁盘** | 将“纯净系统 + Inno Setup + OpenSSH + VirtIO 驱动”固化为只读 `qcow2` 模板，验证任务秒级派生 CoW 增量盘（<100ms），避免大盘拷贝与环境清理耗时。 | 环境重置时间从分钟级降至 **<1s** | **P1** |
| **12** | **构建目录增量同步 / 共享** | Linux 客户机引入 `rsync` / `git bundle` 增量同步（仅传变更 diff，替代每次全量 `tar.gz` 25–100 MB）；评估 QEMU `virtio-fs`（只读挂载单个只读源码快照目录，严禁挂 `$HOME`）。 | 源码同步时间 **-70% ~ -90%** | **P1** |
| **13** | **构建产物高速传输** | ① 用 `zstd -3` 替代 `gzip -1`（压缩更快、体积更小）；② 客户机通过 QEMU `10.0.2.2` / SSH `-R` 直传宿主机 `artifacts.k` HTTP 服务（流式分块），消除“客户机 → 临时文件 → 宿主机 scp → 再 scp 到目标机”的双重落盘。 | 150 MB 产物传输 **-40% ~ -60%** | **P1** |
| **14** | **32 GiB 内存压力感知调度** | 实时监控 macOS `vm_stat` + Swap；规划最优六架构流水线编排波次： | 彻底消除 OOM 与 Swap 抖动（尾延迟抖动 **-80%**） | **P0** |
| **15** | **避免同源码多目标重复预处理 + 多项目共享工具链** | 将架构无关步骤（`build-exthost`、扩展编译、前端 bundle、license/SBOM 清单扫描）抽为**单次前置 Job**，产物通过本地 Artifact Server 分发给全部 6 个架构复用，不再 6 边各跑一遍；Rust/Zig/Bun/LLVM 工具链在宿主机和 VM 统一集中安装供所有 Kense 项目共享。 | 消除 5× 重复前端/扩展构建，节省磁盘 **30–50 GiB** | **P1** |

### 32 GiB 宿主机最优六架构波次编排示意（内存峰值 ≤ 20 GiB）

```text
时间轴 ────────────────────────────────────────────────────────────────────────▶
[波次 1 · ~19 GiB]  Host Native: darwin-arm64 ──▶ darwin-x64
                    krun-arm64 (HVF, 6G): build-exthost ─▶ linux-arm64 ─▶ cross-linux-x64 ─▶ cross-win(arm64,x64)

[波次 2 · ~18 GiB]  krun-arm64 休眠释放或继续跑 cross-win
                    krun-amd64 (TCG, 4G): package & smoke linux-x64 (仅 ~3m，完即停)
                    win-ARM64  (6G):      ISCC & smoke win32-arm64 (完即停)

[波次 3 · ~14 GiB]  win-x64    (TCG, 6G): ISCC & smoke win32-x64 (完即停)
                    Host: 6 架构汇总校验 + 2-Phase Release 准备
```
> 任何时刻最多仅 **2 台 VM** 并发（或 **1 台 VM + 1 个 Host 编译**），宿主机始终保有 **≥10 GiB** 缓冲内存，零 Swap 抖动。

---

## 3. 性能目标对照表（明确标注实测 / 估算 / 目标）

| 构建场景 | 当前基线 | 优化后目标（温构建 / 发布构建） | 核心驱动优化 |
|----------|----------|-------------------------------|--------------|
| macOS ARM64 + x64 双架构（KCode/KStudio） | 温构建 ~5m（KCode 实测）；冷构建 ~20m（实测） | 温构建 **≤ 4m**；冷构建 **≤ 15m** | 共享 `sccache` + 架构无关前置缓存 |
| Linux ARM64 (HVF) | ~6–12m（估算/KStudio 实测区间） | 温构建 **≤ 4m** | 持久化 `target-dir` + `sccache` + `zstd` |
| Linux x64 (Cross + TCG) | 冷 50m（KCode 实测：47m Cross + 3m TCG）；温 ~22m（KStudio 实测） | 温构建 **≤ 6m**（Cross ≤3m + TCG ≤3m） | 持久化 `target-dir` + 共享 `build-exthost` + `zstd` |
| Windows ARM64 + x64（Cross 阶段） | 单架构跑两次双目标编译（存在 2× 浪费，源码证实） | 单次温交叉编译两目标合计 **≤ 8m**（减少 ~50%+） | 修复 `qemu-win-stage:L23` + 共享 `xwin`/`sccache` |
| Windows ARM64 + x64（VM 封装与冒烟） | 手工插拔 FAT32 盘 + TCG 慢速 IO + 20m 超时上限 | 全自动 SSH Stage B：**candidate ≤ 6m/架构，release 完整冒烟 ≤ 12m/架构** | 自动 SSH + VirtIO-Net + CoW 模板 + 预热 |
| **六架构全量一键发布总墙钟时间** | 需人工分步值守，估算 **70–110+ min**（含等待与重复编译） | **全自动无人值守 ≤ 28–35 min（温构建目标）** | 波次并行 + 消除重复编译 + 节点级 DAG 派发 |

---

## 4. 标准化基准测试计划（Benchmark Protocol）

在 Phase 0 与 Phase 6 各执行一轮严格可复现的基准测试，报告输出至 `kact/docs/benchmarks/YYYY-MM-DD.json`：

1. **环境锁定**：记录宿主机 macOS 版本、QEMU 版本、内存初始空余、外置 NVMe 剩余空间、测试提交 SHA（固定 `kstudio@v0.3.32` 与 `kcode@v0.3.32`）。
2. **四类标准测试集**：
   - **B1 — 冷构建基线（Cold）**：清空项目 `target-dir` 与 `sccache`，记录单架构与 6 架构端到端耗时。
   - **B2 — 典型增量构建（Warm Incremental）**：修改 1 个 Rust 业务源文件（模拟日常迭代），测量 6 架构端到端墙钟时间。
   - **B3 — Windows Stage A 单目标 vs 双目标对比**：直接对比修复 `qemu-win-stage:L23` 前后的精确编译秒数与 CPU 占用。
   - **B4 — 32 GiB 内存压力稳定性测试**：连续跑 3 轮 6 架构全量构建，采样宿主机峰值 RSS、`vm.swapusage` 增量、QEMU 异常退出次数（验收标准：**0 OOM、0 孤儿进程、Swap 增量 < 2 GiB**）。
3. **自动指标采集**：每轮记录 `queue_ms`、`vm_boot_ms`、`sync_ms`、`compile_ms`、`package_ms`、`smoke_ms`、`artifact_upload_ms`、`cache_hit_ratio`、`peak_ram_mb`、`peak_swap_mb`。
