# kact 100% Pure-K Zero-QEMU 虚拟化构建基础设施与生命周期设计

> **实测基线**：macOS Apple Silicon (M6, 12 核, 32 GiB RAM) + **100% 纯 K 栈**（`kvmm v0.3.0` + `knix` / `kx86` + `krun` + `kact`，`klang v0.9.3`），**零 QEMU**（无 `qemu-system-*`、无 `qemu-img`、无 `swtpm`、无 QMP，由 `tests/check_zero_qemu.py` 静态 CI 门禁强制保障）。

---

## 1. 设计目标与零破坏迁移原则

现有 `<vm-root>` 目录中的历史镜像（`krun-arm64`、`krun-amd64`、`win-ARM64`、`win-x64`）遵循：
1. **零破坏只读迁移**：通过 `kact vm import-root <dir>` 纳管已有记录，并通过纯 K `kact vm migrate <name>`（底层调用 `kvmm img import-qcow2`）将历史 `.qcow2` 只读转换为 APFS `clonefile` / Linux `FICLONE` 零拷贝 `raw-cow` 磁盘，**原 `.qcow2` 文件逐字节不变**。
2. **直连控制面与免 SSH 通道**：淘汰传统 QMP/HMP 与端口转发 SSH，全部由 `kvmm` 原生提供零握手 JSON-RPC 控制面 **`kvmm.sock`**（`query-status` / `pause` / `resume` / `snapshot-save` / `system-powerdown` / `quit` / `screendump`）与 **Hybrid-Vsock**（`kvmm-agent`，直连 `exec` / `cp` / `probe`）。
3. **全平台 100% 硬件加速（Zero-TCG）**：不再使用低效软件仿真（TCG），Linux/Windows ARM64 与 x64 全部运行于 Apple Silicon HVF 硬件虚拟化之上。

---

## 2. 六种架构的 100% Pure-K Zero-QEMU 执行矩阵

| 目标平台 | 执行路径 | 底层引擎与加速机制 | 推荐策略 |
|----------|---------|-------------------|----------|
| **macOS ARM64** | 宿主机原生 | 原生 Apple Silicon 执行，无虚拟化损耗 | 直接运行 `LocalNativeExecutor` |
| **macOS x64** | 宿主机交叉编译 + Rosetta 2 验证 | `cargo --target x86_64-apple-darwin` 原生编译；最终 `.app`/DMG 冒烟使用 macOS Rosetta 2 | 直接运行 `LocalNativeExecutor` |
| **Linux ARM64** | 纯 K `kvmm` HVF + `knix` / `krun` | 原生 Apple Silicon HVF（4-vCPU SMP，冷启 ~6s，KVMS v2 `MAP_PRIVATE` CoW 内存快照恢复 **<20ms**），零开销 Hybrid-Vsock 执行 | **全生态主力算力节点**：承担 Linux ARM64 原生编译、Linux x64 交叉编译及 Windows `cargo-xwin` 交叉编译；轻量任务可走 `knix`（Zero-HV）与 `krun`（OCI） |
| **Linux x64** | 纯 K `kvmm --tso` + `kx86-linux-arm64`（`binfmt_misc`） | Apple Silicon **硬件 TSO**（`HV_SYS_REG_ACTLR_EL1.EnTSO=1`，`kvmm.sock` 实测 `tso_active: true`）+ 内核 `binfmt_misc` 透明调度纯 K `kx86-linux-arm64`（可选挂载 FEX/Box64），**零 `qemu-x86_64` / 零 TCG** | Stage A 在 ARM64 HVF 交叉编译；Stage B 直接在 `kvmm --tso` 客户机内透明执行 `x86_64` ELF 冒烟与打包 |
| **Windows 11 ARM64** | 纯 K `kvmm --profile windows` 原生 HVF | 40-bit 4 KiB IPA + 硬件 GICv3 MSI Frame + PCIe ECAM + 纯 K **NVMe 1.4** + **xHCI USB 3.0** + **Virtio-PCI** + PFlash CFI + `fw_cfg` DMA + **ACPI 6.4** + GOP `ramfb` PNG 截屏 + 进程内纯 K **vTPM 2.0 CRB**（零 `swtpm`）+ 独立 BSD TianoCore `AAVMF_CODE.fd`（`~/.kact/firmware/AAVMF_CODE.fd`） | Stage A 交叉编译；Stage B 在原生 HVF Windows 11 ARM64（4/4 SMP ~7s 启动）内运行打包、安装与冒烟验证 |
| **Windows 11 x64** | 纯 K `kvmm --profile windows` + Windows 11 原生 **Prism x64** | 复用原生 HVF Windows 11 ARM64 客户机内置的微软 **Prism** 二进制转译器直接执行 `x86_64` 安装包（ISCC / MSI / EXE）与冒烟验证，彻底消灭 Windows x64 TCG 慢速虚拟机 | Stage A `cargo-xwin --target x86_64-pc-windows-msvc`；Stage B 在 HVF Windows 11 ARM64 内经 Prism 静默安装/冒烟/卸载 |

---

## 3. 本地虚拟机生命周期状态机

纯领域模块 `src/domain/vm_fsm_ctx.k`（零 I/O，已通过 `k verify` 原生 SMT 与 TLA+ 验证）：

```mermaid
stateDiagram-v2
    [*] --> Created: kact vm create / import-root
    Created --> Provisioning: cloud-init / autounattend 首次装机
    Provisioning --> Stopped: 初始化与健康检查通过
    Provisioning --> Error: 超时或校验失败

    Stopped --> Starting: 手动启动 / 调度器按需拉起 (Lease > 0)
    Starting --> Ready: kvmm.sock + Hybrid-Vsock 就绪 (冷启 / KVMS v2 快照恢复)
    Starting --> Error: kvmm 启动失败或就绪超时

    Ready --> Busy: 分配构建租约 (Lease 绑定 run_id)
    Busy --> Ready: 任务完成 / 清理工作目录 (Lease 归零)
    Busy --> Error: 虚拟机进程意外退出 / OOM / 失联

    Ready --> Stopping: 空闲超时 (idle_timeout_sec) / 手动停止 / 内存回收
    Stopping --> Stopped: kvmm.sock system-powerdown 成功 (超时后 quit)
    Stopped --> Snapshotting: kvmm img clone-cow / KVMS v2 内存快照
    Snapshotting --> Stopped: 快照落盘

    Error --> Stopped: 自动清理孤儿 PID/Socket + 恢复基线快照
    Stopped --> [*]: kact vm rm <name> [--purge] (删除记录与增量盘)
```

### 关键生命周期不变量与压力感知内存守卫

1. **进程内 vTPM 2.0 与零孤儿清理**：Windows VM 的 TPM 2.0 CRB（`0x0C00_0000`）完全由 `kvmm` 进程内纯 K 模块（`vtpm2_crb.k`，持久化至 `<vm-dir>/vtpm2.state`）承载，彻底移除外部 `swtpm` 守护进程与 `tpm.pid`/`tpm.sock` 孤儿风险。
2. **外置盘安全卸载守卫（`kact vm stop-all`）**：一键优雅停止全部 `kvmm` 进程、等待全部 `kvmm.pid` 消失并返回 `ejectSafe: true`，确保外置 NVMe 安全弹出。
3. **宿主机内存自适应守卫（`host_metrics.k` + `resource_budget_ctx.k`）**：取消旧版写死 `32 GiB / 保留 7 GiB / 单机 6 GiB` 的硬编码，由 SMT + CBMC 验证的 `policy_for_host(total_ram_mb, cpu_cores)` 按实测物理内存自动标定（支持 `KACT_RESERVE_RAM_MB` / `KACT_MAX_GUEST_RAM_MB` / `KACT_MAX_PARALLEL_VMS` 覆写与 `kact vm start <name> --ram auto` 自动适配当前空闲水位）：
   - **16 GiB 宿主机（如 M5 MacBook Air）**：保留 **3 GiB**、客户机上限 **10 GiB**、默认单机 **2 GiB**、最高 **4 并发**轻型 MicroVM（或 **2× 4 GiB**）+ 零虚拟化 `knix`/`krun` 沙箱（仅 ~32–256 MiB，不占 VM 槽位）。
   - **24 GiB / 32 GiB 宿主机**：保留 **4 GiB / 6 GiB**、客户机上限 **16 GiB / 20 GiB**、默认单机 **4 GiB**、最高 **4 并发**。
   - **64–512 GiB 工作站/服务器**：保留 **8 GiB**、客户机上限 `total - 12 GiB`、默认单机 **6 GiB**、并发按 `cpu_cores / 2` 自动扩展至最高 32 台。
   - 同步提供 `MAP_PRIVATE` CoW 快照恢复的共享页 50% 折扣与按宿主机内存比例标定的冷 Swap 豁免阈值（16 GiB 机为 4 GiB，避免历史冷 Swap 误伤）。
4. **Linux x86_64 零 TCG 透明自动加速（`kvmm --tso` + 自动 `binfmt_misc`）**：`kact vm start` 启动 Linux `x64` 节点时自动开启 Apple Silicon **硬件 TSO**（`HV_SYS_REG_ACTLR_EL1.EnTSO=1`），并在客户机就绪后自动通过 Hybrid-Vsock 探测并注册 `binfmt_misc`（`x64_compat="auto"` 优先复用客户机内已装的硬件 TSO JIT `FEXInterpreter`/`box64`，未安装时自动下发纯 K 静态 `kx86-linux-arm64`），彻底告别 8–15× TCG 软件模拟。
5. **热快照恢复与孤儿回收**：`kact vm snapshot-live` 保存 SHA-256 校验的 KVMS v2 内存 + GICv3 + SMP vCPU 状态及 APFS CoW 磁盘快照，`kact vm restore-live --wait` 毫秒级热恢复；`kact vm gc [--dry-run]` 沿纯 K `kvmm img info` 安全清理无主模板。

---

## 4. `kvmm.sock` 协议与标准虚拟硬件矩阵

### 4.1 `kvmm.sock`（零握手 JSON-RPC over Unix Socket）

所有 `kact` 管理的 `kvmm` 实例暴露 `<vm-dir>/kvmm.sock`（macOS 路径超长自动降级至 `/tmp/kvmm-<hash>.sock`），由 `src/infrastructure/kvmm_ctl.k` 直连：
- 状态与指标：`{"execute":"query-status"}`（返回 `status`、`vcpus`、`online_mask`、`exits`、`nvme_cmds`、`vtpm_cmds`、`ramfb_ready`、`tso_active`）
- 暂停/恢复：`{"execute":"pause"}` / `{"execute":"resume"}`
- 实时快照：`{"execute":"snapshot-save","prefix":"<path>"}`（KVMS v2 + SHA-256）
- 优雅关机/退出：`{"execute":"system-powerdown"}` / `{"execute":"quit"}`
- 图形帧缓冲截图：`{"execute":"screendump","path":"<out.png>"}`（纯 K RFC 2083 PNG 编码，排查 UEFI/Windows 启动）

### 4.2 标准虚拟硬件配置矩阵（100% Pure-K `kvmm`）

| 配置项 | Linux ARM64 (HVF) | Linux x64 (`--tso` + `kx86`) | Windows 11 ARM64 + Prism x64 (HVF) |
|--------|-------------------|------------------------------|------------------------------------|
| 引擎 | `kvmm run` (Apple HVF) | `kvmm run --tso` + `kx86-linux-arm64` | `kvmm run --profile windows` (Apple HVF) |
| CPU / 内存模型 | 4-vCPU SMP, 64-bit ARM64 | 4-vCPU SMP + 硬件 `ACTLR_EL1.EnTSO=1` | 4-vCPU SMP + PMUv3 (`PMCCNTR_EL0`) + 40-bit 4KB IPA |
| 中断控制器 | 硬件 GICv3 | 硬件 GICv3 | 硬件 GICv3 + GICv3 MSI Frame (`0x0802_0000`) |
| 引导方式 | 直接 Linux 内核 + `kvmm-agent` initrd | 直接 Linux 内核 + `kvmm-agent` initrd | 独立 BSD TianoCore `AAVMF_CODE.fd` + PFlash CFI + ACPI 6.4 |
| TPM 2.0 | 不需要 | 不需要 | 进程内纯 K vTPM 2.0 CRB (`0x0C00_0000`, `vtpm2.state`) |
| 存储 | `virtio-blk`, `raw-cow` (`clonefile`/`FICLONE`) | `virtio-blk`, `raw-cow` | 纯 K PCIe NVMe 1.4 (`stornvme.sys`) + `raw-cow` |
| 控制/交互 | `kvmm.sock` + Hybrid-Vsock (`exec`/`cp`) | `kvmm.sock` + Hybrid-Vsock + `binfmt_misc` | `kvmm.sock` (`screendump`) + xHCI USB 3.0 + Virtio-PCI |

---

## 5. `raw-cow` 基础模板、快照与合规边界

```text
<vm-root>/
├── images/                     # 只读原始 OS 镜像 + SHA256SUMS
├── templates/                  # 只读三层 raw-cow 黄金模板 (chmod 0444)
│   ├── os-<name>-<h0>.raw
│   └── tpl-<name>-<h1>.raw
├── vms/                        # 实例运行目录 (APFS clonefile / FICLONE <10ms 生成)
│   ├── <name>/overlay.raw
│   ├── <name>/snapshots/warm.{kvms,mem,disk.raw}
│   └── <name>/{vars.fd,vtpm2.state,kvmm.sock,vsock.sock,console.log}
└── caches/                     # 独立持久化缓存盘（重置系统永不清空）
```

> **Windows 合规红线**：仅使用用户合法获取的微软官方 Windows 安装介质（校验 `SHA256SUMS`）；严禁将 Windows 镜像导出为 `.kbox.tar.zst`（`vm_spec_ctx` 硬阻断 HTTP 403）；私钥、密码与 `vtpm2.state` 严禁提交至 Git。
