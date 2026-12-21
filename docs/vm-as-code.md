# KAct VM-as-Code：像 Vagrant 一样用 Git 管理 本地虚拟化 构建虚拟机

> 将跨平台构建所需的 本地虚拟机声明为 Git 可版本化、可 Code Review、可漂移检测、可秒级重置的基础设施代码（VM-as-Code），同时严守 Apple Silicon 硬件虚拟化边界与 Windows 介质合规红线。

---

## 1. Git 边界划分

| 层级 | 文件 / 资产 | 是否进 Git | 存放位置 |
|---|---|---|---|
| **声明式蓝图** | `.kact/vms.kcl` | ✅ 进 Git | 仓库根目录 `.kact/` |
| **幂等初始化脚本** | `.kact/provision/*.sh`, `*.ps1`, `win11-autounattend.xml.tmpl` | ✅ 进 Git | 仓库根目录 `.kact/provision/` |
| **内容寻址锁文件** | `.kact/vms.lock` | ✅ 进 Git | 仓库根目录 `.kact/`（由 `kact vm lock` 生成） |
| **只读三层模板与基础镜像** | `os-<name>-<h0>.qcow2` (RO), `tpl-<name>-<h1>.qcow2` (RO) | ❌ 不进 Git | `$KACT_VM_ROOT/{images,templates}/` |
| **运行态与机密** | `overlay.qcow2`、独立持久化 `caches/*.qcow2`、`seed.iso`、`vars.fd`、`tpm/`、SSH 私钥、本地端口 | ❌ 严禁进 Git | `$KACT_VM_ROOT/vms/` & `~/.kact/` |

`vm_spec_ctx::validate_git_hygiene` 在 `kact vm lock` / `kact vm up` / `kact vm export-spec` 时强制拒绝宿主机绝对路径（`/Volumes/`、`/Users/`）、私钥块（`BEGIN ... PRIVATE KEY`）、Token（`ghp_`、`AKIA`）与非模板明文密码。

---

## 2. 三层 `qcow2` CoW 分层缓存 + 独立持久化缓存盘

为避免修改工具链脚本就重装 30–45 分钟的 Windows TCG 系统，同时避免重置系统丢弃 40 GiB Cargo/`cargo-xwin` 缓存：

```text
Layer 0 [OS Base, chmod 0444 只读]       $VM_ROOT/templates/os-<name>-<os_hash8>.qcow2
   ▲  (vm-disk-tool backing file)
Layer 1 [Toolchain, chmod 0444 只读]     $VM_ROOT/templates/tpl-<name>-<tools_hash8>.qcow2
   ▲  (vm-disk-tool backing file)
Layer 2 [Instance Overlay, 可写]         $VM_ROOT/vms/<name>/overlay.qcow2   (<100ms 重置)

Detached Persistent Cache Volume         $VM_ROOT/caches/<volume>.qcow2      (重置与重烘焙永不清空)
```

- 修改 `layer = "tools"` 脚本（如升级 `ZIG_VER` 或 `INNO_VER`）时，`os_layer_hash` 保持不变，`kact vm diff` 精准识别为 `rebuild_layer1`，仅重烘焙 Layer 1，不触碰 Layer 0。
- `kact vm reset <name>` 在 `<100ms` 内重建 Layer 2 增量盘，严格拒绝存在活跃构建租约（`active_leases > 0`）或运行中的 VM（HTTP 409），且永不触碰独立缓存盘。

---

## 3. CLI 与 REST API 一览

| CLI 命令 | REST API | 作用 |
|---|---|---|
| `kact vm init [--dir .] [--force]` | `POST /api/vms/iac/init` | 一键初始化 Git 卫生合规的标准 `.kact/vms.kcl`、`.kact/provision/tools.sh` 与 `.kact/vms.lock` |
| `kact vm diff [--dir .]` | `GET /api/vms/iac/diff` | 对比 `.kact/vms.kcl`、`.kact/vms.lock` 与本地模板哈希及 Git 卫生检查 |
| `kact vm lock [--dir .]` | `POST /api/vms/iac/lock` | 计算 L0/L1 SHA-256 指纹并生成确定性 `.kact/vms.lock`（与 `ram_mb`/`vcpus` 解耦） |
| `kact vm export-spec [--write]` | `POST /api/vms/iac/export-spec` | 从本机已注册 VM 无损反向生成干净的 `.kact/vms.kcl` |
| `kact vm up [name] [--vm-root ...]` | `POST /api/vms/iac/up` | 自动下载校验 cloudimg（支持 `KACT_IMAGE_MIRROR` / `mirrors`）、生成独立 SSH 密钥与 `seed.iso`、收敛三层 CoW |
| `kact vm start <name> [--ram MB] [--wait]` | `POST /api/vms/start` | 压力感知内存守卫启动（429 返回完整预算明细；支持临时降配与等待 QMP+SSH+cloud-init 就绪） |
| `kact vm ssh <name> [cmd...]` / `kact vm cp` | — | 免手拼端口直接 SSH 登录/执行命令与双向 SCP 文件传输 |
| `kact vm logs <name> [--tail N]` | `GET /api/vms/logs` | 查看串口 `console.log` 尾部输出 |
| `kact vm rm <name> [--purge]` / `kact vm gc` | `POST /api/vms/rm`, `POST /api/vms/gc` | 删除 VM 记录与增量盘，或沿 backing-chain 回收无主孤儿模板 |
| `kact vm provision <name>` | `POST /api/vms/iac/provision` | 仅重烘焙 Layer 1 工具层（保留 Layer 0 与独立缓存盘） |
| `kact vm reset <name>` | `POST /api/vms/iac/reset` | `<100ms` 丢弃 Layer 2 回到锁定模板（运行/租约中返回 409 拒绝） |
| `kact vm box-export <name> --out <file>` | `POST /api/vms/iac/box-export` | 导出 **Linux 专用** `.kbox.tar.zst`（Windows / `local-licensed-iso` 硬阻断 403） |
| `kact vm box-import <file>` | `POST /api/vms/iac/box-import` | 校验 `SHA256SUMS` 并导入 `.kbox.tar.zst` 至本地只读模板池 |
| `kact vm init-windows <name> --iso <iso>` | `POST /api/vms/init-windows` | 合规 Windows 11 引导向导（探测 `swtpm`/EDK2、拉取 `virtio-win.iso`、生成含 OpenSSH+WebView2 的 `autounattend.xml`） |
| `kact vm verify-win-pe <artifact>` | `POST /api/vms/verify-win-pe` | Tier-1 轻量 PE 预检（`7z` 解包 + `llvm-readobj` 零 `vcruntime140.dll` 审计 + 可选 Wine 冒烟） |
| `kact env probe --profile rust-cross\|tauri-cross` | `GET /api/envs?profile=...` | 检测 `rustup` vs Homebrew `rustc` PATH 冲突、`cargo-xwin`、LLVM、`makensis`、xwin 缓存与 Locale |

---

## 4. 形式化验证保证

- **TLA+ (`specs/tla/VmAsCodeCoW.tla`)**：穷举验证 6 条核心不变量（`NoResetWhileLeased`、`BackingFilesAlwaysReadOnly`、`CacheVolumePreserved`、`LicensedImageNeverExported`、`InSyncImpliesHashMatch`、`Layer1RebuildPreservesLayer0`）及 6 个独立变异体击杀证明。
- **CBMC (`bmc/vm_iac_policy.c`)**：对 `src/domain/vm_spec_ctx.k` 进行全符号有界模型检查（6/6 cover 覆盖 + 5/5 规则验证 + 变异体击杀）。
