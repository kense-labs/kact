# kact 声明式配置与 GitHub Actions 兼容设计

> **核心原则**：**业务工作流 100% 保持标准 GitHub Actions YAML，零私有语法锁定；本机虚拟化、资源调度、工具链与交叉编译路由全部沉淀在 `kact` 基础设施配置（KCL）中。**

---

## 1. 标准工作流与本机基础设施配置的分层边界

| 维度 | 标准 GitHub Actions YAML（业务仓库） | `kact` 基础设施配置（本机 / 团队） |
|------|--------------------------------------|-----------------------------------|
| 文件位置 | `<repo>/.github/workflows/*.yml` | `~/.kact/infra.kcl`（全局本机基础设施）+ 可选 `<repo>/.kact/build.kcl`（项目构建元信息与发布映射） |
| 语法标准 | 100% 标准 GitHub Actions YAML 1.2（通过 `kact --validate` 内置 Schema 严格校验） | 复用 `kact` 现有纯 K KCL 加载器（`src/infrastructure/kcl_loader.k`） |
| 谁来维护 | 业务项目开发者 | 本机构建机运维 / `kact` Web UI 自动生成 |
| 能否直接跑在 GitHub Actions | **可以**（无缝兼容，无私有关键字污染） | 仅由 `kact` 本机引擎读取，不提交敏感路径/私钥到公开仓库 |
| 声明内容 | `on`、`jobs`、`needs`、`strategy.matrix`、`runs-on` 标签、`steps`、`actions/checkout`、`actions/upload-artifact`、`actions/download-artifact` | QEMU 虚拟机规格、Runner 标签集合、VM 模板、32 GiB 资源预算、工具链版本锁、缓存目录、自动启停策略、交叉编译路由映射 |

---

## 2. 标准 GitHub Actions YAML 兼容修正

### 2.1 对目标示例工作流的真实兼容性核查与修正

背景需求中给出了理想体验示例：
```yaml
runs-on:
  - self-hosted
  - ${{ matrix.os }}
  - ${{ matrix.arch }}
```

对照 `kact` v0.4.0 真实源码（`src/runner_env.k:L1010-L1037`、`src/runner.k:L97-L113`、`src/model.k:L521-L653`）与真实六架构交叉编译实践，需要做出 **4 项关键修正与补齐**：

1. **修正 1：`runs-on` 多标签集合匹配**
   - 现状 `runner_env::get_runs_on_image` 仅匹配第一个出现在 `-P` 中的单标签（导致 `self-hosted` 命中后直接忽略 `matrix.os` 与 `matrix.arch`！）。
   - **修正方案**：`kact` 引擎升级为**全标签子集匹配**（Runner 声明的标签集合必须包含 `runs-on` 数组的全部元素），同时保持对老式 `-P label=image` 的 100% 向后兼容。
2. **修正 2：必须声明 `strategy.fail-fast: false`**
   - 默认 `fail-fast: true` 会导致任一架构（如 Windows TCG 超时）失败时立即取消其余五个正在运行的架构（`runner.k:L2236-L2245`）。六架构跨平台构建必须显式写 `fail-fast: false`，支持失败后单节点重试。
3. **修正 3：显式区分“直接构建”与“两阶段交叉编译 → 原生打包验证”**
   - 如果把 `linux-x64` / `win32-x64` / `win32-arm64` 的编译和打包硬塞进同一个 Job，在标准 GHA 语法下会迫使整个 Job 跑在 TCG VM 里（极慢）。
   - **修正方案（两种完全兼容标准 GHA 的模式）**：
     - **模式 A（推荐，显式 DAG 分阶段）**：工作流用标准 `needs` + `actions/upload-artifact@v4` / `download-artifact@v4` 拆出 `compile`（路由至 `[self-hosted, linux, arm64, hvf]`）和 `package-and-test`（路由至目标 OS/Arch）。不仅在 `kact` DAG 界面上清晰展示交叉编译依赖，而且放到任何标准 GHA 环境也同样成立。
     - **模式 B（零改动兼容单 Job 矩阵）**：对于简单小型项目（如纯 K/Go/轻量 CLI），业务 YAML 只需单 Job 6 矩阵；由 `infra.kcl` 的 `cross_route` 规则在底层透明路由编译与验证，无需改动业务 YAML。
4. **修正 4：`actions/checkout@v4` 本地语义**
   - `runner.k:L97` 的 `is_local_checkout_step` 已经识别 `actions/checkout`。在 Host 模式复用本地工作树；在 QEMU/SSH 模式下，`kact` 执行器拦截 `actions/checkout@v4` 并自动以**白名单 `git archive` / `git ls-files` 快照（校验 SHA-256）**同步到客户机隔离工作目录，完全离线且不触发 GitHub 网络克隆。

### 2.2 推荐的标准六架构业务工作流模板（零私有语法）

新项目（或迁移后的 KStudio / KCode）仅需如下标准 `.github/workflows/cross-build.yml` 即可接入全部六架构：

```yaml
name: Cross Platform Build

on:
  workflow_dispatch:
    inputs:
      version:
        description: "Release version (e.g. 0.3.33; empty = read from manifest)"
        type: string
        default: ""
      mode:
        description: "Build mode"
        type: choice
        default: candidate
        options: [candidate, signed, release]
      run_tests:
        description: "Run target-native smoke & installer tests"
        type: boolean
        default: true

jobs:
  # 1) macOS 原生 + 交叉编译（直接在本机 Apple Silicon 运行）
  build-macos:
    name: macOS (${{ matrix.arch }})
    strategy:
      fail-fast: false
      max-parallel: 1
      matrix:
        arch: [arm64, x64]
    runs-on: [self-hosted, macos, arm64]
    steps:
      - uses: actions/checkout@v4
      - name: Build, Sign & Package
        env:
          TARGET_ARCH: ${{ matrix.arch }}
          BUILD_MODE: ${{ inputs.mode }}
          RUN_TESTS: ${{ inputs.run_tests }}
        run: ./scripts/ci/build-macos.sh
      - uses: actions/upload-artifact@v4
        with:
          name: dist-darwin-${{ matrix.arch }}
          path: dist/darwin-${{ matrix.arch }}/**

  # 2) Linux ARM64 原生构建（QEMU HVF）
  build-linux-arm64:
    name: Linux (arm64)
    runs-on: [self-hosted, linux, arm64]
    steps:
      - uses: actions/checkout@v4
      - name: Build, Package & Smoke Test
        run: ./scripts/ci/build-linux.sh arm64
      - uses: actions/upload-artifact@v4
        with:
          name: dist-linux-arm64
          path: dist/linux-arm64/**

  # 3) Linux x64 两阶段：Stage A 在 Linux ARM64 HVF 交叉编译 -> Stage B 在 Linux x64 TCG 打包验证
  cross-linux-x64:
    name: Linux (x64 · Cross Compile)
    runs-on: [self-hosted, linux, arm64, cross-linux-x64]
    steps:
      - uses: actions/checkout@v4
      - name: Cross Compile x86_64 Binary
        run: ./scripts/ci/cross-linux-x64.sh
      - uses: actions/upload-artifact@v4
        with:
          name: stage-linux-x64-bin
          path: dist/stage-linux-x64/**

  package-linux-x64:
    name: Linux (x64 · Package & Smoke)
    needs: [cross-linux-x64]
    runs-on: [self-hosted, linux, x64]
    steps:
      - uses: actions/checkout@v4
      - uses: actions/download-artifact@v4
        with:
          name: stage-linux-x64-bin
          path: dist/stage-linux-x64
      - name: Package & Native Smoke Test
        run: ./scripts/ci/package-linux.sh x64
      - uses: actions/upload-artifact@v4
        with:
          name: dist-linux-x64
          path: dist/linux-x64/**

  # 4) Windows x64 / ARM64 两阶段：Stage A 单目标 cargo-xwin（彻底消除双目标重复编译）-> Stage B 目标 Windows VM 封装与验证
  cross-windows:
    name: Windows (${{ matrix.arch }} · Cross Stage)
    strategy:
      fail-fast: false
      max-parallel: 1
      matrix:
        arch: [arm64, x64]
    runs-on: [self-hosted, linux, arm64, cross-windows-msvc]
    steps:
      - uses: actions/checkout@v4
      - name: Cross Compile Single MSVC Target
        run: ./scripts/ci/stage-windows.sh ${{ matrix.arch }}
      - uses: actions/upload-artifact@v4
        with:
          name: stage-win32-${{ matrix.arch }}
          path: dist/stage-win32-${{ matrix.arch }}/**

  package-windows:
    name: Windows (${{ matrix.arch }} · Installer & Smoke)
    needs: [cross-windows]
    strategy:
      fail-fast: false
      max-parallel: 1
      matrix:
        arch: [arm64, x64]
    runs-on: [self-hosted, windows, ${{ matrix.arch }}]
    steps:
      - uses: actions/checkout@v4
      - uses: actions/download-artifact@v4
        with:
          name: stage-win32-${{ matrix.arch }}
          path: dist/stage-win32-${{ matrix.arch }}
      - name: Build Inno Installer & Run Native Smoke
        shell: pwsh
        run: ./scripts/ci/verify-windows.ps1 -Arch ${{ matrix.arch }}
      - uses: actions/upload-artifact@v4
        with:
          name: dist-win32-${{ matrix.arch }}
          path: dist/win32-${{ matrix.arch }}/**
```

---

## 3. `kact` 本机构建基础设施配置（`~/.kact/infra.kcl`）

复用 `kact` 已有 KCL 解析引擎（`src/domain/kcl_ctx.k` + `src/infrastructure/kcl_loader.k`），声明本机硬件预算、QEMU 虚拟机、Runner 标签、工具链锁与缓存策略（**绝不包含任何密码、私钥内容或 Token**）：

```kcl
# ~/.kact/infra.kcl — 本机构建基础设施声明（由 CLI / Web UI 共同读写，不提交至业务仓库）

host {
    data_dir = "${env.KACT_DATA_DIR}"          # 例: /Volumes/<nvme>/kact-data
    vm_root  = "${env.KACT_VM_ROOT}"           # 兼容导入现有 /Volumes/<nvme>/kact-vms
    reserve_host_ram_mb = 7168                 # 为 macOS + 桌面常驻保留 7 GiB
    max_guest_ram_mb    = 13312                # 32 GiB 宿主机下最多并发 2 台 6 GiB VM
    max_parallel_native = 1                    # 本机 Native 编译槽位上限
    swap_pressure_pause_mb = 4096              # Swap 超 4 GiB 时暂停新派发重型任务
    min_free_disk_gb = 30                      # 外置卷低于 30 GiB 拒绝启动新构建
}

cache_pool "shared-toolchains" {
    root = "${host.data_dir}/cache"
    cargo_home  = "${host.data_dir}/cache/cargo"
    sccache_dir = "${host.data_dir}/cache/sccache"
    xwin_dir    = "${host.data_dir}/cache/cargo-xwin"
    bun_cache   = "${host.data_dir}/cache/bun"
    max_size_gb = 120
    pr_readonly = true                         # 不可信 PR 仅可读主干缓存，禁止污染回写
}

toolchain "kense-desktop-2026" {
    rust = "from:rust-toolchain.toml"
    klang = ">=0.8.5"
    llvm = "20"
    zig  = "0.17.1"
    bun  = "1.4.5"
    node = "24.24.0"
    inno_setup = "6"
}

# ---- 1. 本机 Apple Silicon Runner ----
runner "macos-local" {
    kind = "local_native"
    os = "macos"
    arch = "arm64"
    accel = "native"
    labels = ["self-hosted", "macos", "arm64", "x64-cross", "gui-sign"]
    ram_claim_mb = 6144
    cpu_claim = 6
    supports_gui = true
    env_probe = ["xcrun metal --version", "arch -x86_64 /usr/bin/true"]
}

# ---- 2. QEMU Linux ARM64 (HVF 主力编译与交叉编译机) ----
vm "krun-arm64" {
    os = "linux"
    arch = "arm64"
    accel = "hvf"
    machine = "virt"
    cpu = "host"
    vcpus = 4
    ram_mb = 6144
    disk = "${host.vm_root}/krun-arm64/disk.qcow2"
    disk_mode = "persistent"
    cache_disk = "${host.data_dir}/caches/cargo-xwin-cache.qcow2"
    uefi_code = "/opt/homebrew/share/qemu/edk2-aarch64-code.fd"
    uefi_vars = "${host.vm_root}/krun-arm64/vars.fd"
    ssh_port = 22464
    ssh_key = "${host.vm_root}/krun-arm64/id_ed25519"
    qmp_sock = "${host.vm_root}/krun-arm64/qmp.sock"
    auto_start = true
    idle_shutdown_sec = 900
    labels = ["self-hosted", "linux", "arm64", "qemu", "hvf", "cross-linux-x64", "cross-windows-msvc"]
}

# ---- 3. QEMU Linux x64 (TCG 轻量打包与原生冒烟机) ----
vm "krun-amd64" {
    os = "linux"
    arch = "x64"
    accel = "tcg"
    machine = "q35"
    cpu = "max"
    vcpus = 4
    ram_mb = 4096
    disk = "${host.vm_root}/krun-amd64/disk.qcow2"
    disk_mode = "ephemeral_cow"                # 每次任务基于模板创建 CoW 盘，保证纯净
    base_template = "${host.data_dir}/templates/ubuntu-2404-amd64-pkg.qcow2"
    ssh_port = 22864
    ssh_key = "${host.vm_root}/krun-amd64/id_ed25519"
    qmp_sock = "${host.vm_root}/krun-amd64/qmp.sock"
    auto_start = true
    idle_shutdown_sec = 300
    labels = ["self-hosted", "linux", "x64", "qemu", "tcg"]
}

# ---- 4. QEMU Windows ARM64 ----
vm "win-arm64" {
    os = "windows"
    arch = "arm64"
    accel = "tcg"                              # 经 HVF 探针验证通过后可手动切为 "hvf_experimental"
    machine = "virt,highmem=on"
    cpu = "max"
    vcpus = 4
    ram_mb = 6144
    tpm = true
    disk = "${host.vm_root}/win-ARM64/disk.qcow2"
    disk_mode = "ephemeral_cow"
    uefi_code = "/opt/homebrew/share/qemu/edk2-aarch64-code.fd"
    uefi_vars = "${host.vm_root}/win-ARM64/vars.fd"
    ssh_port = 22564
    ssh_key = "${host.vm_root}/win-ARM64/id_ed25519"
    qmp_sock = "${host.vm_root}/win-ARM64/qmp.sock"
    transport = "ssh_ps"                       # 默认自动 SSH+PowerShell，可选 "fat32_usb" 隔离回退
    auto_start = true
    idle_shutdown_sec = 300
    labels = ["self-hosted", "windows", "arm64", "qemu", "inno"]
}

# ---- 5. QEMU Windows x64 ----
vm "win-x64" {
    os = "windows"
    arch = "x64"
    accel = "tcg"
    machine = "q35"
    cpu = "max"
    vcpus = 4
    ram_mb = 6144
    tpm = true
    disk = "${host.vm_root}/win-x64/disk.qcow2"
    disk_mode = "ephemeral_cow"
    uefi_code = "/opt/homebrew/share/qemu/edk2-x86_64-code.fd"
    uefi_vars = "${host.vm_root}/win-x64/vars.fd"
    ssh_port = 22964
    ssh_key = "${host.vm_root}/win-x64/id_ed25519"
    qmp_sock = "${host.vm_root}/win-x64/qmp.sock"
    transport = "ssh_ps"
    auto_start = true
    idle_shutdown_sec = 300
    labels = ["self-hosted", "windows", "x64", "qemu", "tcg", "inno"]
}

# ---- 6. 交叉编译路由表（供单 Job 矩阵模式与 UI 卡片展示加速路径） ----
cross_route "linux-x64" {
    compile_runner = "krun-arm64"
    verify_runner  = "krun-amd64"
    artifact_glob  = "dist/stage-linux-x64/*"
}

cross_route "win32-arm64" {
    compile_runner = "krun-arm64"
    verify_runner  = "win-arm64"
    artifact_glob  = "dist/stage-win32-arm64/*"
}

cross_route "win32-x64" {
    compile_runner = "krun-arm64"
    verify_runner  = "win-x64"
    artifact_glob  = "dist/stage-win32-x64/*"
}
```

---

## 4. 项目级最小接入配置（`<repo>/.kact/build.kcl`，可选）

新项目只需 **15 行可选配置**，即可让 `kact` 可视化构建中心与发布管理自动识别版本号、6 架构产物规则和两阶段发布策略（即使不写此文件，也能直接运行 `.github/workflows/*.yml`）：

```kcl
# <repo>/.kact/build.kcl（可选，用于增强 UI 构建中心与 Release Manager）
project {
    name = "kstudio"
    repo = "kense-labs/kstudio"
    workflow = ".github/workflows/cross-build.yml"
    version_source = "json:port/product.json:.studioVersion"
    toolchain = "kense-desktop-2026"
}

release_policy {
    required_targets = ["darwin-arm64", "darwin-x64", "win32-arm64", "win32-x64", "linux-arm64", "linux-x64"]
    require_signed = ["darwin-arm64", "darwin-x64"]
    two_phase_feeds = true
    feed_glob = "*-prerelease.json,darwin-*.json,linux-*.json,win32-*.json"
    rolling_prerelease_tag = "pre-release"
}
```

### 新项目 3 步零摩擦接入流程

1. 在项目仓库添加 `.github/workflows/cross-build.yml`（标准 GHA YAML，复用上文模板）；
2. （可选）添加 15 行 `.kact/build.kcl` 声明版本源与发布策略；
3. 在 `kact` UI「项目 Projects」点击导入目录或运行 `kact project add .`，立即获得六架构一键构建、实时日志、产物校验与 GitHub Releases 两阶段发布能力。
