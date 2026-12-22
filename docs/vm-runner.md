# kact 本地虚拟化 虚拟化构建基础设施与生命周期设计

> **实测基线**：macOS Apple Silicon (M6, 12 核, 32 GiB RAM) + 本地虚拟化 **11.1.3** + `swtpm` **0.10.2** + 现有 `<vm-root>`（4 台 VM：127+ GiB 实占存储于外置 7.5 TiB NVMe，系统盘仅剩 85 GiB）。

---

## 1. 设计目标与零破坏导入原则

现有 `<vm-root>` 目录已经运行着四台经过真实发布验证的虚拟机（`krun-arm64`、`krun-amd64`、`win-ARM64`、`win-x64`）。`kact` 的 VM Manager 必须遵循：
1. **零破坏接管**：支持通过 `kact vm import-root <dir>` 直接纳管现有 `disk.qcow2`、`vars.fd`、`tpm/`、`id_ed25519`，不重装、不删除任何现有虚拟机。
2. **协议化控制**：淘汰现有脆弱的 HMP 字符串脚本（`<vm-root>/monitor`），所有由 `kact` 启动的 VM 统一暴露 **QMP（本地虚拟化 Machine Protocol, JSON over Unix Socket）** 通道，实现精确状态查询、优雅关机、快照与热插拔。
3. **诚实的虚拟化加速矩阵**：严禁假设所有目标都能开硬件加速，必须基于 Apple Silicon 平台真实限制制定最优构建路径。

---

## 2. 六种架构的执行与虚拟化技术限制分析

| 目标平台 | 执行路径 | 硬件加速可行性与真实技术限制 | 推荐策略 |
|----------|---------|------------------------------|----------|
| **macOS ARM64** | 宿主机原生 | 原生 Apple Silicon 执行，无虚拟化损耗 | 直接运行 `LocalNativeExecutor` |
| **macOS x64** | 宿主机交叉编译 + Rosetta 2 验证 | `cargo --target x86_64-apple-darwin` 原生编译；最终 `.app`/DMG 冒烟依赖 macOS Rosetta 2 (`arch -x86_64`) | 直接运行 `LocalNativeExecutor` |
| **Linux ARM64** | 本地虚拟化 `aarch64` 虚拟机 | **稳定支持 HVF**（`-machine virt,accel=hvf -cpu host`），已在本机 `krun-arm64` 验证，性能接近宿主机原生 90%+ | **全生态主力算力节点**：承担 Linux ARM64 原生编译 + Linux x64 交叉编译 + Windows x64/ARM64 `cargo-xwin` 交叉编译 |
| **Linux x64** | 混合路径：`krun-arm64` HVF 交叉编译 → `krun-amd64` TCG 打包测试 | Apple Silicon 宿主机**不支持**对 `x86_64` 客户机启用 HVF（ISA 不同），本地虚拟化 只能使用 `-machine q35 -accel tcg,thread=multi`（CPU 密集编译慢 8–15×） | **禁止在 `krun-amd64` 内全量编译 Rust/C++**；仅在其中跑 `node-gyp`、AppImage/tar.gz 打包与 ELF 冒烟（KCode 实测仅需 ~3 分钟！） |
| **Windows ARM64** | 混合路径：`krun-arm64` HVF `cargo-xwin` → `win-ARM64` 打包测试 | **关键技术限制（实测核验）**：虽然宿主机与客户机同为 `arm64`，但截至本机 本地虚拟化 11.1.3，现有 `winvm:L7` 仍使用 `-accel tcg,thread=multi`。原因是 Windows 11 ARM64 内核对 GICv3/虚拟定时器/ACPI/UEFI 特性与 硬件加速虚拟机 (HVF) 的兼容性存在已知边界（部分组合会蓝屏或卡死在启动阶段）。因此 **不可假设 HVF 必然可用**。 | **双轨策略**：① 编译阶段全部前移至 `krun-arm64` HVF（`cargo-xwin --target aarch64-pc-windows-msvc`），彻底绕开 Windows CPU 瓶颈；② 对 `win-ARM64` 实施**受控 HVF 兼容探针**（实验模式开启 `-machine virt,accel=hvf,highmem=on -cpu host`，通过基线启动+ISCC+GUI冒烟后才允许切换，失败自动回退 `tcg,thread=multi`） |
| **Windows x64** | 混合路径：`krun-arm64` HVF `cargo-xwin` → `win-x64` TCG 打包测试 | Apple Silicon **物理上不支持** `x86_64` 硬件虚拟化，必须使用 `-machine q35 -accel tcg,thread=multi`；且 Windows 桌面 GUI 进程在 TCG 下极慢（KStudio 冒烟超时需设至 20 分钟） | **TCG 极小化原则**：Windows x64 VM 绝不运行 Rust/LLVM/Zig 编译，仅执行：① 校验已打包便携 ZIP；② Inno Setup (`ISCC.exe`) 封装；③ 静默安装 + 版本/冒烟测试 + 卸载清理 |

---

## 3. 本地虚拟机生命周期状态机

该状态机设计为纯领域模块 `src/domain/vm_fsm_ctx.k`（零 I/O，可做 TLA+ 验证）：

```mermaid
stateDiagram-v2
    [*] --> Created: kact vm create / import
    Created --> Provisioning: cloud-init / autounattend 首次装机
    Provisioning --> Stopped: 初始化与健康检查通过
    Provisioning --> Error: 超时或校验失败

    Stopped --> Starting: 手动启动 / 调度器按需拉起 (Lease > 0)
    Starting --> Ready: QMP 就绪 + SSH/Guest 探针通过
    Starting --> Error: 虚拟机/swtpm 启动失败或 SSH 超时

    Ready --> Busy: 分配构建租约 (Lease 绑定 run_id)
    Busy --> Ready: 任务完成 / 清理工作目录 (Lease 归零)
    Busy --> Error: 虚拟机进程意外退出 / OOM / 失联

    Ready --> Stopping: 空闲超时 (idle_timeout_sec) / 手动停止 / 内存回收
    Stopping --> Stopped: QMP system_powerdown 成功 (超时后 quit)
    Stopped --> Snapshotting: vm-disk-tool snapshot / 创建 CoW Overlay
    Snapshotting --> Stopped: 快照落盘

    Error --> Stopped: 自动清理孤儿 swtpm/PID/Socket + 恢复基线快照
    Stopped --> [*]: kact vm rm <name> [--purge] (删除记录与增量盘)
```

### 关键生命周期不变量与压力感知内存守卫

1. **进程、TPM 与 Socket 绑定清理**：Windows VM 启动前拉起 `swtpm socket --tpm2`，无论正常关机还是异常崩溃，`stop_vm` 在 `Stopped`/`Error` 转换中确保 `swtpm` 进程和 `qemu.pid` / `qmp.sock` / `tpm.pid` / `tpm.sock` 同步回收，零孤儿进程与残留套接字。
2. **外置盘安全卸载守卫（`kact vm stop-all`）**：因 VM 镜像存放于外置 NVMe（`<external-nvme>`），一键优雅停止所有 VM、等待全部 `qemu.pid` 消失并返回 `ejectSafe: true`，防止直接弹出外置盘损坏 `qcow2`。
3. **macOS 压力感知 32 GiB 内存守卫（`host_metrics.k` + `resource_budget_ctx.k`）**：结合 `vm_stat`（区分 `free` / `speculative` / `purgeable` / `inactive` 文件缓存）与 `kern.memorystatus_vm_pressure_level` 计算真实可用内存，并在 `NORMAL` 压力下对冷历史 Swap 折半计入；若仍触发硬预算拒绝（HTTP 429），返回完整明细（`usedRamMb` / `reclaimableRamMb` / `reserveRamMb` / `requestedRamMb` / `maxAdmissibleRamMb`）并支持 `kact vm start <name> --ram 2048 --wait` 临时降配启动与就绪等待。
4. **空闲自动关机（`kact vm reap-idle`）与孤儿模板回收（`kact vm gc`）**：当 `active_leases == 0` 持续超过 `idle_timeout_sec` 自动 QMP 关机释放 RAM；调整 `ram_mb` / `vcpus` / `idle_timeout_sec` 与 L0/L1 模板哈希解耦，且 `kact vm gc [--dry-run]` 沿 `qemu-img info --backing-chain` 安全清理无主旧模板。
5. **免手配 SSH 与 Windows 双轨验收**：`kact vm up` 自动下载校验 cloudimg（支持 `mirrors` / `KACT_IMAGE_MIRROR`）、生成独立 Ed25519 密钥对与 `seed.iso`；日常直接用 `kact vm ssh <name> [cmd]`、`kact vm cp`、`kact vm logs <name>` 交互；Windows 场景提供 `kact vm init-windows --iso <win11.iso>` 合规引导与 `kact vm verify-win-pe <artifact>` Tier-1 轻量 PE 预检。

---

## 4. QMP 协议控制与硬件配置标准

### 4.1 QMP（替代现有 HMP `monitor.sock`）

所有 `kact` 管理的 VM 启动参数统一附加：
```text
-qmp unix:<vm-dir>/qmp.sock,server=on,wait=off
```
`src/infrastructure/vm_qmp.k`（纯 K Unix Domain Socket + `json` 标准库）实现轻量 QMP 客户端：
- 握手：`{"execute":"qmp_capabilities"}`
- 存活与状态：`{"execute":"query-status"}`（区分 `running` / `paused` / `shutdown` / `internal-error`）
- 内存气球/状态探测：`{"execute":"query-balloon"}` / 宿主机 `ps -o rss=`
- 优雅关机：`{"execute":"system_powerdown"}`（等待 45s 后再发 `quit` 兜底）
- 热插拔 USB/VirtIO 介质（保留给 Windows 隔离模式）：`blockdev-add` + `device_add` / `device_del`
- 控制台截图诊断（排障 Windows 启动卡死）：`screendump`

### 4.2 推荐标准虚拟硬件配置矩阵

| 配置项 | Linux ARM64 (HVF) | Linux x64 (TCG) | Windows ARM64 (TCG / 实验 HVF) | Windows x64 (TCG) |
|--------|-------------------|-----------------|--------------------------------|-------------------|
| 二进制 | `local-vm-runtime` | `local-vm-runtime` | `local-vm-runtime` | `local-vm-runtime` |
| Machine | `virt,accel=hvf` | `q35` | `virt,highmem=on` | `q35` |
| CPU | `-cpu host -smp 4` | `-accel tcg,thread=multi -cpu max -smp 4` | `-accel tcg,thread=multi -cpu max -smp 4`（实验门控 HVF） | `-accel tcg,thread=multi -cpu max -smp 4` |
| 内存 | `6144 MiB`（可配 8192 MiB） | `4096–6144 MiB`（仅打包验证可降配省内存） | `6144 MiB` | `6144 MiB` |
| 固件 | `edk2-aarch64-code.fd` + `vars.fd` | SeaBIOS 或 `edk2-x86_64-code.fd` | `edk2-aarch64-code.fd` + `vars.fd` | `edk2-x86_64-code.fd` + `vars.fd` |
| TPM 2.0 | 不需要 | 不需要 | `swtpm` + `tpm-tis-device` | `swtpm` + `tpm-tis` |
| 存储 | `virtio-blk`, `qcow2`, `discard=unmap` | `virtio-blk`, `qcow2`, `discard=unmap` | `nvme` (或 VirtIO-SCSI), `qcow2`, `discard=unmap` | `nvme` (或 VirtIO-SCSI), `qcow2`, `discard=unmap` |
| 网络 | `user`, `hostfwd=tcp:127.0.0.1:<port>-:22` | `user`, `hostfwd=tcp:127.0.0.1:<port>-:22` | `user` + `usb-net` / `virtio-net` (装驱动后) | `user` + `e1000e` / `virtio-net` |
| 端口池 | 保留 `22464`（可自动分配 `22400–22999`） | 保留 `22864` | 保留 `22564` | 保留 `22964` |

> **网络传输加速提示**：现有 `win-ARM64` 使用 `usb-net`（`winvm:L7`），吞吐远低于 `virtio-net-pci`。在 Windows 模板初始化阶段预装官方 VirtIO-Win 签名驱动后切换至 `virtio-net-pci` + `virtio-scsi`，可显著提升 150 MB+ 安装包传输和磁盘 I/O 速度。

---

## 5. `qcow2` 基础模板、快照与增量磁盘设计

解决当前 4 台 VM 裸盘膨胀（`krun-arm64` 单盘已达 61.8 GiB）和构建环境易被污染的问题：

```
<vm-root>/
├── images/                     # 只读原始 OS 镜像 + SHA256SUMS（已验证来源）
│   ├── noble-server-cloudimg-arm64.img
│   ├── noble-server-cloudimg-amd64.img
│   └── windows-11-{arm64,x64}.iso (用户自行提供合法介质)
├── templates/                  # 只读黄金构建模板（基础系统 + 工具链 + SSH 就绪）
│   ├── ubuntu-2404-arm64-rust-xwin.qcow2   (chmod 444 只读 backing file)
│   ├── ubuntu-2404-amd64-pkg.qcow2
│   ├── win11-arm64-inno.qcow2
│   └── win11-x64-inno.qcow2
├── vms/                        # 运行实例（采用 CoW 增量盘，秒级创建与重置）
│   ├── krun-arm64/             # 持久化缓存型实例（保留编译缓存，另挂独立 cache.qcow2）
│   ├── win-x64-ephemeral-01/   # 一次性纯净实例：overlay.qcow2 (-b templates/win11-x64-inno.qcow2)
│   └── ...
└── caches/                     # 独立持久化虚拟缓存盘（与系统盘分离，重置系统不丢缓存！）
    ├── cargo-xwin-cache.qcow2  # 挂在 /mnt/kact-cache，容纳 Cargo/sccache/xwin/sysroot
    └── bun-node-cache.qcow2
```

### 两种 VM 运行模式

1. **持久化构建型（Persistent + 独立缓存盘）**：适用于 `krun-arm64`（HVF 编译主力），将系统盘与缓存盘（`/mnt/kact-cache`）分离；系统更新或出错可回滚系统快照，而不丢失数十 GiB 的 Cargo / `cargo-xwin` / `sysroot` 缓存。
2. **一次性纯净验证型（Ephemeral CoW Overlay）**：适用于 `win-x64`、`win-ARM64`、`krun-amd64` 的安装包静默安装/卸载测试。每次构建前通过 `vm-disk-tool create -f qcow2 -F qcow2 -b <template> overlay.qcow2` 在 **<100ms** 内生成干净测试盘，确保“无残留旧版本、无注册表污染”，任务完成后自动销毁增量盘（失败时可选择保留现场供排查）。

---

## 6. 自动化初始化与 9 步创建向导

### 6.1 Linux 自动化初始化（`cloud-init`）

`kact` 自动生成 `user-data` + `meta-data` 并打包为 `seed.iso`（无需外部手工编辑）：
- 注入本 VM 专用 `id_ed25519.pub`、禁用密码登录、配置 `sudo` 最小权限；
- 自动安装基础依赖与选定 `ToolchainProfile`（Rust、Zig、Bun、Node、Clang/LLD、`cargo-xwin`、AppImage 工具）；
- 完成后写入 `/var/lib/kact-provisioned.json`（含工具版本号清单），触发宿主机健康探测通过并标记为模板。

### 6.2 Windows 自动化初始化与合规边界

> **合规与授权红线**：
> 1. 仅使用用户合法获取的微软官方 Windows 安装介质（ESD/ISO），并在导入前强制校验 `SHA256SUMS`。
> 2. **严格区分“部署测试环境”与“正式构建/签名环境”**：测试 VM 仅用于无签名安装/冒烟/卸载验证且使用一次性测试账户，不存放任何企业代码签名证书或授权密钥；正式签名与发布遵循合法授权与受控证书管理。
> 3. `password`、私钥、`tpm/` 状态与授权信息严禁提交至任何 Git 仓库。

初始化流程：
- 自动生成 `seed.iso`（包含 `autounattend.xml` + OpenSSH Server 离线包 + VirtIO-Win 驱动 + Inno Setup 6 安装包 + `provision.ps1`）。
- 首次启动完成 OOBE 后自动启用 `sshd` 服务并写入专用 `administrators_authorized_keys`（仅监听 `127.0.0.1:<port>` 转发），使后续 Stage B 打包与验证默认走 **全自动 SSH + PowerShell**（对齐 KCode 已验证路径），同时保留 FAT32 虚拟盘（`vm-media` 模式）作为离线/无网络排障兜底。

### 6.3 9 步虚拟机创建向导（CLI & Web UI 统一模型）

1. **选择操作系统**：Ubuntu 24.04 LTS / Debian 12 / Windows 11 Pro（后续可扩展 macOS 虚拟化或其他 Linux）
2. **选择 CPU 架构**：`arm64` (`aarch64`) / `x64` (`x86_64`)，自动提示加速模式（HVF vs TCG）与推荐用途
3. **选择/验证镜像**：从 `<vm-root>/images/` 选取或导入本地 ISO/Cloud Image，自动校验 SHA-256
4. **配置虚拟硬件**：vCPU、RAM（联动 32 GiB 宿主机预算提示）、系统盘大小、是否挂载独立持久化缓存盘、UEFI/TPM 开关
5. **配置网络与端口**：自动分配 loopback SSH 端口（避开已占用端口）、生成独立 Ed25519 密钥对、可选只读代理/离线模式
6. **选择构建工具链模板**：勾选预装包（`rust-native` / `rust-xwin` / `linux-x64-sysroot` / `bun-node` / `zig` / `inno-setup` / `klang`）
7. **自动安装与初始化**：拉起 VM 并实时流式展示 `console.log` / `cloud-init` / `provision.ps1` 日志（Windows 阶段支持内嵌 VNC/截图预览）
8. **健康检查与工具链验证**：自动运行架构核验、SSH 连通性、磁盘读写、工具版本锁定比对
9. **保存为可复用构建模板**：优雅关机并锁定只读 `qcow2` 模板，自动注册 Runner 标签（如 `self-hosted,linux,arm64,vm,hvf`）
