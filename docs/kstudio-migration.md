# KStudio 现有构建流程迁移与兼容方案

> **核心承诺**：采用**绞杀者（Strangler Fig）双轨迁移策略**——在新的 `kact` 统一跨平台流程完成真实 6 架构 Draft Release 对等验收前，**完整保留 KStudio 现有全部脚本（`port/tools/qemu-*`、`macos-release`）且不修改、不删除 `<vm-root>` 任何现有虚拟机**。

---

## 1. KStudio 现有构建资产全景审计

经源码核查，KStudio v0.3.32 的六架构构建与发布（共 32 个 GitHub Release 资产）由以下脚本驱动：

| 现有脚本 / 文件 | 当前职责 | 现存痛点 | 迁移归属 |
|-----------------|---------|---------|---------|
| `port/tools/kact-macos.yml` (8 行) | 单步壳调用 `bash port/tools/macos-release` | 仅做 shell 包装，无矩阵/DAG/日志结构化 | **替换为**标准 `.github/workflows/cross-build.yml` 的 `build-macos` Job |
| `port/tools/kact-qemu.yml` (7 行) | 单步壳调用 `bash port/tools/qemu-package` | 每次只能跑 1 个架构，全靠 `--env` 传参 | **替换为**标准 `cross-build.yml` 的 Linux/Windows 矩阵 Job |
| `port/tools/qemu-package` (46 行) | SSH 调度、校验 `127.0.0.1`、跨 VM 管道传二进制、回传校验 SHA256 与 Feed | 编排/传输/校验全混在业务仓库；`gzip -1` 经宿主机双跳 | **通用编排与传输迁入 `kact`**（Executor + Artifact v4）；KStudio 仅保留产物校验钩子 |
| `port/tools/qemu-linux` (39 行) | 在 Linux VM 内校验版本、编译 Rust、跑 `build-exthost`、`package-linux`、`smoke`、AppImage 校验 | 每次独立跑 `build-exthost`；硬编码 `CARGO_BUILD_JOBS=3` | **拆分为纯业务脚本** `port/tools/ci/build-linux.sh`，移除路径/SSH 假设，接入 `kact` 持久化 `CARGO_TARGET_DIR` |
| `port/tools/qemu-cross-linux` (20 行) | 在 ARM64 Linux 上生成 `x64cc`/`x64cxx` 包装并交叉编译 `x86_64-unknown-linux-gnu` | 每次运行时重写 `~/tools/bin/x64cc`；路径硬编码 `$HOME/sysroot` | `x64cc` + `sysroot` 环境变量封装为 `kact` **`linux-x64-cross` 工具链环境**；KStudio 只跑 `cargo gc build --target x86_64-unknown-linux-gnu` |
| `port/tools/qemu-win-stage` (39 行) | 在 ARM64 Linux 用 `cargo-xwin` 编 Windows 目标、查 COFF 导入、打便携 ZIP | **已证实 Bug（L23）**：单架构构建却同时编译 `x86_64` + `aarch64` 两个 MSVC 目标！ | **立即修复 L23** 改为单目标 `--target "$triple"`（或接入 `kact` `batch_targets` 合并一次编出两份 Artifact）；`fxc-cache` 校验保留在 KStudio |
| `port/tools/windows/qemu-media` (56 行) & `qemu-install.ps1` (76 行) | 手工制作 1 GiB FAT32 虚拟 USB 盘，经 `monitor.sock` 挂载进 Windows VM，手工在 GUI 会话执行 `pkg.ps1` 跑 `ISCC.exe` + 冒烟 + 卸载 | 高度依赖人工插拔盘与交互登录；20 分钟 GUI 超时风险 | **演进为自动 SSH + PowerShell**（参考 `kcode/scripts/qemu-windows-guest.ps1`）由 `kact QemuExecutor` 自动触发；保留 `qemu-media` 为离线回退通道 |
| `port/tools/qemu-windows` (37 行) | 旧版在 Windows VM 内原生用 Git Bash 全量编译路径 | TCG 下全量编 Rust 极慢，实际已被 `qemu-win-stage` 替代 | 标记为 `@legacy`，保留供未来原生 Windows 物理/ARM64-HVF 机器使用 |
| `port/tools/macos-release` (186 行) | 同步 KCode 版本、编译 `arm64`/`x64`、Developer ID 签名公证、验包、Git Tag 推送、两阶段 GitHub Release 上传与回读校验 | 优秀的发布安全逻辑被锁死在 KStudio 单个 bash 文件里，KCode 无法直接复用 | **发布编排（Tag/上传/重试/两阶段 Feed/回读/备份回滚）沉入 `kact Release Manager`**；KStudio 仅保留 `package-app`、`package-installer`、`app-smoke` 与 `sync-kcode-version.ts` |
| `<vm-root>/{vm,winvm,monitor,fat,verify}` | 手工启停 4 台 VM、HMP 发键、建 FAT 盘、校验连通 | 完全脱离 `kact` 调度，无法感知 32 GiB 内存压力 | **由 `kact vm` 全面接管**（通过 `kact vm import` 零破坏导入） |

---

## 2. 必须立刻落地的 P0 修复：消除 `qemu-win-stage:L23` 双目标重复编译

源码 `kstudio/port/tools/qemu-win-stage:L23` 当前为：
```bash
# 当前代码（问题：无论 KSTUDIO_TARGET=win32-x64 还是 win32-arm64，每次都编两个目标！）
(cd native && cargo gc xwin build --release --locked -p app --target x86_64-pc-windows-msvc --target aarch64-pc-windows-msvc)
```

迁移修复提供两种清晰模式（优先模式 2，单目标重跑走模式 1）：
1. **单架构精准编译（修复单目标浪费）**：
   ```bash
   (cd native && cargo gc xwin build --release --locked -p app --target "$triple")
   ```
   单次重跑 `win32-x64` 或 `win32-arm64` 立省 ~50% 编译时间。
2. **双目标一次出包（全量六架构发布最优解）**：
   当 `kact` 同时勾选 `win32-arm64` 与 `win32-x64` 时，在 `krun-arm64` 上执行一次共享前置的 `cross-windows-both`（仅执行一次 `fetch-ghostty-zig-packages`、一次 `build-exthost`、一次 proc-macro 构建），分别输出 `stage-win32-arm64` 和 `stage-win32-x64` 两份独立 Artifact，随即分发给两台 Windows VM。

---

## 3. 四步无痛迁移路径（零中断）

### Step 1：无损纳管现有 VM（不改 KStudio 任何代码）
```sh
# 在本机导入现有 <vm-root> 四台虚拟机，生成 ~/.kact/infra.kcl
kact vm import "$KACT_VM_ROOT/krun-arm64" --name krun-arm64 --os linux --arch arm64 --accel hvf --port 22464
kact vm import "$KACT_VM_ROOT/krun-amd64" --name krun-amd64 --os linux --arch x64   --accel tcg --port 22864
kact vm import "$KACT_VM_ROOT/win-ARM64"  --name win-arm64  --os windows --arch arm64 --accel tcg --port 22564 --tpm
kact vm import "$KACT_VM_ROOT/win-x64"    --name win-x64    --os windows --arch x64   --accel tcg --port 22964 --tpm
kact env probe --all
```
- **验证**：`kact vm status` 绿色在线，原有 `./vm` 与 `./winvm` 仍可随时使用（只要不同时双启同一台 VM）。

### Step 2：补齐 Windows VM 自动化通道（对齐 KCode 实践）
- 为 `win-arm64` / `win-x64` 创建 `qcow2` 基线快照 `pre-kact-migration`（随时可 1 秒回滚）。
- 确认 OpenSSH Server 与专用 `id_ed25519` 已就绪（监听 `127.0.0.1:22564` / `22964`），并在模板中预装 VirtIO-Win 驱动与 Inno Setup 6。
- 在 KStudio 新增 `port/tools/windows/qemu-verify-ssh.ps1`（复用 `qemu-install.ps1` 全部校验逻辑：PE 校验 → ISCC → 静默安装 → `--version` → Git/Emmet/Save 冒烟 → 静默卸载 → SHA-256），改从参数目录读取 Artifact 而非写死 `D:\` 盘符。

### Step 3：接入标准工作流与双轨并行验收
- 在 KStudio 仓库新增 `.github/workflows/cross-build.yml`（标准 GHA 语法，不触发 GitHub 托管 Runner，仅 `on: workflow_dispatch`）及可选 `.kact/build.kcl`。
- 保留 `.github/workflows/release.yml` 作为紧急手工云端兜底（与 `kstudio/docs/packaging.md:L109` 现有定位一致）。
- 通过 `kact ui`「跨平台构建中心」一键选择 6 架构，针对某个候选版本（如 `v0.3.33-rc.1`）执行完整构建，并比对所有 32 项产物：
  - `darwin-{arm64,x64}`：`codesign --verify --deep --strict`、`xcrun stapler validate`、`spctl --assess`、`.cdx.json` SBOM、`app-smoke` 全部通过；
  - `linux-{arm64,x64}`：ELF 架构零混杂、AppImage `--appimage-extract-and-run --version` 与 `linux/smoke` 通过；
  - `win32-{arm64,x64}`：`llvm-readobj --coff-imports` 零 `vcruntime`/`msvcp` 动态依赖、PE machine 匹配、Inno Setup 安装/冒烟/卸载通过。

### Step 4：切换正式发布到 `kact Release Manager` 并精简旧脚本
- 连续 2 个正式版本通过 `kact Release Manager`（两阶段发布 + 公开 HTTPS 回读校验）顺利发布后：
  - 保留 `port/tools/package-app`、`package-installer`、`package-linux`、`package-windows`、`app-files.ts`、`windows/code.iss`、`windows/fxc-cache`、`windows/build-addons`（纯业务打包核心）；
  - 归档/移除冗余的 `port/tools/qemu-package`、`kact-qemu.yml`、`kact-macos.yml` 及外部手工 `<vm-root>/{vm,winvm,monitor}` 脚本。

---

## 4. 关键兼容性与回退保障

| 敏感环节 | 兼容保障措施 | 回退方案 |
|----------|-------------|---------|
| **macOS Developer ID 签名与公证** | 保持 `kstudio/docs/packaging.md:L66` 的 GUI 会话约束：`kact` 检测到登录态 GUI 会话时直接传 `DIRECT_SIGN=1` + `NOTARY_PROFILE` 名称（私钥绝不离开 macOS Login Keychain）；无 GUI 时清晰报错阻断。 | 随时可直接运行现有 `kact workflow_dispatch -W port/tools/kact-macos.yml -P self-hosted=-self-hosted --env KSTUDIO_TASK=signed ...` |
| **KStudio 自动更新客户端（`update.rs`）** | 严格保持现有 32 项资产命名规范（`KStudio-<ver>-<target>.<ext>`、`KStudio-Installer-<ver>-darwin-<arch>.dmg`、`KStudioUserSetup-<arch>-<ver>.exe`、`<target>.json`、`<target>-prerelease.json`）及 rolling `pre-release` Tag 资产完全不变。 | `kact Release Manager` 每次发布前自动备份上一版 Release JSON 与资产摘要，一键回滚 |
| **KCode 同步演进** | KCode 已经使用 `kcode/scripts/qemu-package.sh` + `qemu-win-stage.sh`（单目标）+ `qemu-windows-guest.ps1`（自动 SSH），与 KStudio 迁移后的形态高度同构，可直接复用同一套 `kact` 基础设施与 `infra.kcl`。 | KCode 现有 `scripts/macos-release.sh` 与 `scripts/qemu-package.sh` 在 Phase 9 验收前保持不动 |
