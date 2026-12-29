# KAct VM-as-Code：用 Git 管理 100% Pure-K Zero-QEMU 构建虚拟机

> 将跨平台构建所需的本地虚拟机声明为 Git 可版本化、可 Code Review、可漂移检测、可毫秒级重置与快照热恢复的基础设施代码（VM-as-Code），底层 100% 基于纯 K `kvmm` + `knix`/`kx86` + `krun`（**零 QEMU / 零 `qemu-img` / 零 `swtpm`**）。

---

## 1. Git 边界划分

| 层级 | 文件 / 资产 | 是否进 Git | 存放位置 |
|---|---|---|---|
| **声明式蓝图** | `.kact/vms.kcl` | ✅ 进 Git | 仓库根目录 `.kact/` |
| **幂等初始化脚本** | `.kact/provision/*.sh`, `*.ps1`, `win11-autounattend.xml.tmpl` | ✅ 进 Git | 仓库根目录 `.kact/provision/` |
| **内容寻址锁文件** | `.kact/vms.lock` | ✅ 进 Git | 仓库根目录 `.kact/`（由 `kact vm lock` 生成） |
| **只读三层 `raw-cow` 模板** | `os-<name>-<h0>.raw` (RO), `tpl-<name>-<h1>.raw` (RO) | ❌ 不进 Git | `$KACT_VM_ROOT/{images,templates}/` |
| **运行态、快照与机密** | `overlay.raw`、`snapshots/*.kvms`、持久化 `caches/*.raw`、`seed.iso`、`vars.fd`、`vtpm2.state`、密钥 | ❌ 严禁进 Git | `$KACT_VM_ROOT/vms/` & `~/.kact/` |

`vm_spec_ctx::validate_git_hygiene` 在 `kact vm lock` / `kact vm up` / `kact vm export-spec` 时强制拒绝宿主机绝对路径（`/Volumes/`、`/Users/`）、私钥块（`BEGIN ... PRIVATE KEY`）、Token（`ghp_`、`AKIA`）与非模板明文密码。

---

## 2. 三层 `raw-cow` 分层缓存 + 独立持久化缓存盘（Zero `qemu-img`）

全部磁盘操作由纯 K **`kvmm img`**（APFS `clonefile` / Linux `FICLONE` 原生文件系统写时复制 + 纯 K 只读 QCOW2 导入器 + 纯 K GPT/ext4 内核提取器）完成：

```text
Layer 0 [OS Base, chmod 0444 只读]       $VM_ROOT/templates/os-<name>-<os_hash8>.raw
   ▲  (kvmm img clone-cow, <10ms APFS/FICLONE CoW)
Layer 1 [Toolchain, chmod 0444 只读]     $VM_ROOT/templates/tpl-<name>-<tools_hash8>.raw
   ▲  (kvmm img clone-cow, <10ms APFS/FICLONE CoW)
Layer 2 [Instance Overlay, 可写]         $VM_ROOT/vms/<name>/overlay.raw
   +  [KVMS v2 Live Snapshot]            $VM_ROOT/vms/<name>/snapshots/warm.{kvms,mem,disk.raw}

Detached Persistent Cache Volume         $VM_ROOT/caches/<volume>.raw      (重置与重烘焙永不清空)
```

- 修改 `layer = "tools"` 脚本时，`os_layer_hash` 保持不变，`kact vm diff` 精准识别为 `rebuild_layer1`，仅重烘焙 Layer 1。
- `kact vm reset <name>` 毫秒级重建 Layer 2 增量盘，严格拒绝存在活跃构建租约（`active_leases > 0`）或运行中的 VM（HTTP 409），永不触碰独立缓存盘。
- Windows 11 ARM64（及 Prism x64）通过独立 BSD TianoCore `AAVMF_CODE.fd`（自动检索 `KACT_UEFI_CODE` → `~/.kact/firmware/AAVMF_CODE.fd` → `kvmm/build/AAVMF_CODE.fd`）+ 进程内纯 K vTPM 2.0 CRB 启动，完全不依赖 QEMU 安装包。
- Linux x64 节点自动开启 `kvmm --tso`（Apple Silicon 硬件 TSO），并支持通过 `x64_compat = "auto" | "kx86" | "fex" | "box64"`（默认纯 K `kx86-linux-arm64` + `binfmt_misc`）透明执行 `x86_64` ELF64 二进制。

---

## 3. CLI 与 REST API 一览

| CLI 命令 | REST API | 作用 |
|---|---|---|
| `kact vm init [--dir .] [--force]` | `POST /api/vms/iac/init` | 一键初始化 Git 卫生合规的标准 `.kact/vms.kcl`、`.kact/provision/tools.sh` 与 `.kact/vms.lock` |
| `kact vm diff [--dir .]` | `GET /api/vms/iac/diff` | 对比 `.kact/vms.kcl`、`.kact/vms.lock` 与本地模板哈希及 Git 卫生检查 |
| `kact vm lock [--dir .]` | `POST /api/vms/iac/lock` | 计算 L0/L1 SHA-256 指纹并生成确定性 `.kact/vms.lock`（与 `ram_mb`/`vcpus` 解耦） |
| `kact vm export-spec [--write]` | `POST /api/vms/iac/export-spec` | 从本机已注册 VM 无损反向生成干净的 `.kact/vms.kcl` |
| `kact vm up [name] [--vm-root ...]` | `POST /api/vms/iac/up` | 自动校验导入镜像、生成 `seed.iso`、收敛三层 `raw-cow` |
| `kact vm start <name> [--ram MB] [--wait]` | `POST /api/vms/start` | 压力感知内存守卫启动（429 返回明细；支持 `--tso` / `--profile windows` 与 `kvmm.sock` / Vsock 就绪等待） |
| `kact vm exec <name> -- <cmd...>` / `kact vm cp` | `POST /api/vms/exec` | Hybrid-Vsock 直连命令执行与双向文件传输（免 SSH） |
| `kact vm snapshot-live <name>` / `restore-live <name>` | `POST /api/vms/snapshot`, `/restore` | KVMS v2 SHA-256 内存 + GICv3 + SMP vCPU 实时快照与毫秒级 CoW 恢复 |
| `kact vm migrate <name>` | `POST /api/vms/migrate` | 只读无损将历史 `.qcow2` 记录迁移至纯 K `kvmm` `raw-cow`（原文件不动） |
| `kact vm logs <name> [--tail N]` / `console` | `GET /api/vms/logs` | 查看 PL011 串口 `console.log` 尾部输出 |
| `kact vm rm <name> [--purge]` / `kact vm gc` | `POST /api/vms/rm`, `POST /api/vms/gc` | 删除 VM 记录与增量盘，或沿 `kvmm img info` 回收无主孤儿模板 |
| `kact vm provision <name>` / `reset <name>` | `POST /api/vms/iac/provision`, `/reset` | 仅重烘焙 Layer 1 工具层，或毫秒级重置 Layer 2 回到锁定模板 |
| `kact vm box-export` / `box-import` | `POST /api/vms/iac/box-export`, `/box-import` | 导出/导入 **Linux 专用** `.kbox.tar.zst`（Windows / 授权镜像硬阻断 403） |
| `kact vm init-windows <name> --iso <iso>` | `POST /api/vms/init-windows` | 合规 Windows 11 ARM64 引导向导（探测独立 `AAVMF_CODE.fd`、启用进程内 vTPM 2.0 CRB、生成 `autounattend.xml`） |
| `kact vm verify-win-pe <artifact>` | `POST /api/vms/verify-win-pe` | Tier-1 轻量 PE 预检（`7z` 解包 + `llvm-readobj` 零 `vcruntime140.dll` 审计） |
| `kact env probe --profile rust-cross\|tauri-cross` | `GET /api/envs?profile=...` | 检测 KVMM / Knix / KRun、工具链版本与 PATH 冲突 |

---

## 4. 形式化验证与零 QEMU 门禁保证

- **Native K SMT (`make verify-native`)**：11/11 核心领域模块（含 `vm_spec_ctx.k`、`vm_fsm_ctx.k`、`resource_budget_ctx.k`、`runner_match_ctx.k`）全部经 `k verify --solver builtin --stats` 验证通过（0 unknown / 0 counterexamples / 0 vacuous）。
- **Zero-QEMU 静态 CI 门禁 (`make verify-zero-qemu`)**：`tests/check_zero_qemu.py` 扫描全部 84 个纯 K 源文件，硬阻断任何 `qemu-*`、`qmp`、`swtpm`、`edk2-` 或 `qemu-legacy` 残留。
- **TLA+ (`specs/tla/VmAsCodeCoW.tla`)**：穷举验证 6 条核心不变量及 6 个独立变异体击杀证明。
- **CBMC (`bmc/vm_iac_policy.c`)**：对 `src/domain/vm_spec_ctx.k` 进行全符号有界模型检查（6/6 cover 覆盖 + 5/5 规则验证 + 变异体击杀）。
