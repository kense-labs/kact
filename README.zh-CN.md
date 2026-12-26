# kact

[English](README.md) | 简体中文 · [产品官网与文档](https://kense-labs.github.io/kact/) · [GitHub Actions](https://github.com/kense-labs/kact/actions/workflows/release.yml) · [Releases](https://github.com/kense-labs/kact/releases/latest)

kact 是基于 **KBoot 四层 DDD 架构**、**100% 纯 K 语言（`KGPUI 1.1.2`，Dashboard 零 WebView/HTML/JS、0 OpenSSL）**打造的原生 GPU 开发工作台与本地跨平台 CI/CD 单文件引擎，聚焦三大核心能力：
1. **纯 K 原生 GPU 统一工作台（`kact dev` / `kact diff` / `kact ui`）**：基于 Metal/Vulkan 原生渲染，顶栏三支柱（**开发运行 | 代码变更 | 构建与系统**）零刷新切换 14 个视图，内置 JetBrains 风格 Split DiffCode、10 万行 O(1) 虚拟滚动日志、Obsidian Dark / Studio Light 双主题与 5 原语确定性 **Agent MCP**（`kact mcp`）。
2. **声明式 KCL（`kact.kcl`）本地与 Kubernetes 开发编排引擎（`kact dev` / `kact up`）**：基于纯 K **KRun CRI v1** 运行时与原生 OCI 构建器，内置同捆 [`k3s v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7)、毫秒级 Live Update 热更新、纯 K TCP 端口转发与本机多服务 DAG 编排。
3. **6 架构本地交叉构建、Git 代码化虚拟机与本地 GHA Runner（`kact build` / `kact vm` / `kact push`）**：单台 Apple Silicon Mac 在 32 GiB 内存波次防卡死门禁下编出 **macOS / Windows / Linux（ARM64 + x64）** 全部 6 种安装包，`.kact/vms.kcl` 实现 `<0.1s` CoW 重置，零云端 Runner 成本本地跑 `.github/workflows/*.yml`。

> **纯 K iOS & Android 移动端工作台（`KMOB v2`）与侧载商店已独立至 `kmobile` 项目（`../kmobile`）。**

## 快速安装

```sh
# 一键 SHA-256 校验安装（支持 macOS arm64、Linux x64/arm64，自动解出 kact 与同捆 k3s）
curl -fsSL https://raw.githubusercontent.com/kense-labs/kact/main/scripts/install.sh | sh

# Homebrew Tap
brew install kense-labs/tap/kact
```

## 纯 K KGPUI 原生单一工作台（`kact dev` · `kact diff` · `kact ui`）

`kact` 全仓严格只维护**唯一一套**纯 K 原生 GPU 桌面工作台（`KGPUI 1.1.2`，零 WebView / 零 HTML / 零 JS）。Ctrl+C 彻底清理整棵进程树、零僵尸残留。

通过顶栏三支柱切换器（**开发运行 | 代码变更 | 构建与系统**）与左侧导航，可在 14 个视图之间零刷新切换 —— 完整双主题交互式指南见：[KAct 全页面图文教程 (HTML)](docs/kact-tutorial.html) · [控制台架构文档](docs/local-build-ui.md)。

```sh
kact dev                                 # 启动本地开发编排并打开纯 K KGPUI 统一工作台
kact diff                                # 直接以 JetBrains 风格 Split DiffCode 打开统一工作台
kact ui                                  # 直接以 6 架构跨平台构建总览打开统一工作台
kact mcp --dir . --view dev              # 启动 5 原语确定性 Agent MCP 服务（stdio JSON-RPC）
```

### 开发运行工作台与资源依赖 DAG（`kact dev`）

![KAct 开发运行工作台：纯 K KGPUI 三支柱切换器与虚拟化实时日志](docs/screenshots/dev-logs.png)

![KAct 开发运行工作台：kact.kcl 资源依赖拓扑 DAG](docs/screenshots/dev-dag.png)

### DiffCode 本地代码变更与 Git 分支图谱（`kact diff`）

![KAct DiffCode：JetBrains 风格分栏差异审阅、Hunk 暂存与提交面板](docs/screenshots/diff-split.png)

![KAct DiffCode Git 提交图谱：多分支轨道与合并提交浏览](docs/screenshots/diff-graph.png)

### 6 架构跨平台构建中心与双主题预览

![KAct 跨平台构建中心：6 架构目标矩阵与 32 GiB 内存预算门禁](docs/screenshots/builds.png)

![KAct 统一工作台：Studio Light 亮色主题预览](docs/screenshots/dark-dev.png)

## 管理多个 KStack 环境

通过密钥管理工具将各环境的管理 API 令牌注入对应环境变量。服务地址仅填写协议、主机和端口。使用私有 CA 时，可为 HTTPS 地址添加 `--ca-file` 和 PEM 文件绝对路径。HTTP 仅允许 127.0.0.1。

```sh
kact stack context set dev --server http://127.0.0.1:8080 --token-env KSTACK_DEV_TOKEN
kact stack context set prod --server https://stack.example.org --token-env KSTACK_PROD_TOKEN
kact stack context use dev
kact stack context list
kact stack whoami
kact stack nodes list --query page=1 --query page_size=10
kact stack deployments list --context prod
kact stack api GET networks --context dev
kact stack networks create --file network.json --context dev --confirm dev
kact stack --help
```

配置目录默认为 `~/.config/kact/stacks`，可通过 `KACT_STACK_HOME` 修改。配置文件仅保存服务地址、令牌变量名和可选 CA 路径。查询依次使用 `--context`、`KACT_STACK_CONTEXT` 和已保存的环境。写操作必须显式指定同名环境和确认参数。请求文件须为不超过 1 MiB 的 JSON。通用 API 命令使用相对于 `/api/v1/` 的路径。输出可能含敏感信息。执行 `context remove NAME` 只会移除本地配置，令牌需在 KStack 中另行撤销。

## 本地与 Kubernetes 开发编排模式（`kact.kcl` + `./k3s` / 本地多服务栈 + 热更新）

在项目根目录创建 `kact.kcl`（可同时编排 K8s 微服务与纯本地常驻进程，纯本地项目无需 K8s 或 Docker 即可直接 `kact up` / `kact down`）：

```kcl
args {
    port = "8800"
    ui_port = "5173"
}

workspace {
    name = "demo-dev"
    kubeconfig = "./k3s-data/kubeconfig.yaml"
    allow_k8s_contexts = ["k3s-context", "default"]
    ignore = [".git", ".kact", "node_modules"]
}

# 场景 A：Kubernetes 容器服务（毫秒级 Live Update 热更新 + 纯 K TCP 端口转发）
image "web" {
    ref = "demo/web"
    context = "./app"
    dockerfile = "./app/Dockerfile"
    live_update {
        fall_back_on = ["app/Dockerfile"]
        sync = [{ src = "./app/static", dst = "/app/static" }]
        run  = [{ cmd = "pkill -HUP app || true", triggers = ["./app/static"] }]
    }
}

k8s_source "manifests" { yaml = ["./deploy/web.yaml"] }

k8s_resource "web" {
    workload = "web"
    image = "demo/web"
    port_forwards = ["8080:8080"]
    labels = ["app"]
}

# 场景 B：纯本地多服务栈（DAG 依赖门控 + HTTP readiness_url 探针）
local_resource "api" {
    cmd = "go build -o ./bin/server ./cmd/server"
    serve_cmd = "exec ./bin/server --addr :${arg.port}"
    readiness_url = "http://127.0.0.1:${arg.port}/healthz"
    deps = ["cmd/server", "internal"]
    labels = ["backend"]
}

local_resource "frontend" {
    dir = "./ui"
    serve_cmd = "exec ./node_modules/.bin/vite --port ${arg.ui_port}"
    readiness_url = "http://127.0.0.1:${arg.ui_port}/"
    resource_deps = ["api"]
    labels = ["frontend"]
}
```

侧栏默认按依赖分层，同层按 KCL 声明顺序排列。隐藏资源仍参与依赖计算。切换到「按标签分组」可按 `labels` 中的首个标签对常驻服务分组。没有 `serve_cmd` 的本地资源归入「开发任务」，初始折叠。筛选时自动显示匹配的任务。在资源概览中可以跳转上下游、打开地址或点击标签筛选。比如 `labels = ["backend", "api"]` 归入 backend 组，两个标签都能精确筛选。标签筛选可以和搜索、状态筛选叠加。切换到「按依赖分层」可查看 `resource_deps` 的阶段顺序。

在资源块中设置 `sidebar = false`，可从侧栏列表、筛选、计数和批量触发中排除该资源。调度、日志和完整依赖图仍会保留。

常用开发与远程控制命令（Web Dashboard 默认运行在 `http://127.0.0.1:10350/`）：

```sh
build/kact doctor                      # 检测 kact.kcl、容器套接字、kubectl 与本地 ./k3s
build/kact dev                         # 启动开发闭环（或独立工作台）并自动打开 :10350 统一 Dashboard（--no-open 禁用弹窗）
build/kact up                          # 启动持续开发闭环（文件监听 + 毫秒级热更新 + TCP 端口转发 + serve_cmd + Web UI）
build/kact up --arg port=8802          # 通过命令行覆盖 args 默认值
build/kact wait                        # 等待全部（或指定）资源通过就绪探针 / 达到 Ready
build/kact get                         # 查看资源状态表（支持 -o json）
build/kact describe web                # 查看单个资源完整 JSON 状态
build/kact logs web -F                 # 实时跟踪资源日志
build/kact trigger web --force         # 手动触发更新或强制全量重建
build/kact args port=8804              # 运行时热重载 kact.kcl 参数
build/kact disable web && build/kact enable web
build/kact shell web -c "ls -la /app"  # 直接在运行中的容器内执行命令
build/kact docker-prune                # 清理悬空容器镜像
build/kact dump                        # 导出完整会话、资源与日志 JSON 快照
build/kact ci --timeout 120            # 单次收敛运行（就绪返回 0，错误返回 1，超时返回 124）
build/kact down                        # 优雅停止会话、本地 serve_cmd 进程、端口转发并清理 K8s 资源
```

### 验证门禁与量化证明矩阵

- `make lock audit test`：KBoot 四层 DDD 依赖审计（`src/domain/` 零 I/O、**0 个 `.c`/`.h` 文件**、`1.4 MiB` 单二进制在 macOS 仅链接 `libSystem.B.dylib`）+ `test_kcl_domain` + `test_dev_engine` + 原有 147 项 GitHub Actions 单元测试 + 9/9 Python CLI 回归 + `e2e_harness.py`（`dryrun` 9/9、`host` 6/6）。
- `make e2e-k3s`（`tests/run_k3s_dev_e2e.sh`，完整日志见 `tests/e2e_k3s_runs.txt`）：直连真机纯 K `../k3s/build/k3s`（TLS 1.3）+ `kubectl v1.37.0` + 本地容器运行时的 **14 阶段 × 连续 3 轮隔离运行 = 42/42 全通过（0 抖动）**：
  - 阶段 1–7：纯 K `./k3s` 启动 -> 多文件 `kact.kcl`（`include` + `args` + `ignore` + 多文档 YAML + `serve_cmd` + DAG）-> `allow_k8s_contexts` 安全拦截负向测试 -> `kact doctor` -> `kact up` + `kact wait` -> `:10350` Web Dashboard / `/healthz` / `v1alpha1` API / `get -o json` / `describe` / `dump` -> 纯 K TCP Port-Forward 与本地 `serve_cmd` 实流量验证。
  - 阶段 8–14：同 Pod 毫秒级 Live Update（**210–407 ms**，`kact shell` 验证同步结果）-> 忽略规则（`**/*_test.go`）0 误触发 -> `fall_back_on`（`Dockerfile`）全量重建与滚动更新 -> 远程 `args` 热重载、`trigger --force`、`logs`、`disable`（验证端口转发立即关闭）-> `enable`（验证端口转发自动恢复）-> `docker-prune` -> `kact ci` 正向（`exit 0`）与负向（`exit 1`）-> `kact down`（**0 残留 Pod、0 孤儿 `k3s_*` 容器、0 残留 `serve_cmd` 进程**）。
- `make verify-dev`（`tests/verify_dev_tla.sh`，报告见 `specs/tla/dev_tlc_report.txt`）与 `make verify`：**4 份源码锚定 TLA+ 规约（15/15 不变量、15/15 植入变异体全部击杀、0 逃生舱口）** + **CBMC 6.11.0** 有界模型检测：

| 规约 / 证明目标 | 验证范围 | 不变量数 | 穷举 TLC（基线 / +1 扩容） | 变异体击杀 | 锚点与冻结摘要 |
| --- | --- | --- | --- | --- | --- |
| `specs/tla/DevReconcileLoop.tla` | 脏代数追踪、`fall_back_on`、Live Update vs 全量重建、禁用保护 | 4 | 73 / 141 去重状态（队列清零、死锁检测开启） | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ResourceDagAndDisable.tla` | 上下游 DAG 就绪门控、禁用上游阻断下游、`kact ci` 终态裁决 | 3 | 20 / 20 去重状态（队列清零、死锁检测开启） | 3/3 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ControlPlaneCasAndCleanup.tla` | SQLite WAL 命令至多执行一次、端口转发目标合法性、退出零孤儿 | 4 | 77 / 175 去重状态（队列清零、死锁检测开启） | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/VmLeaseAndBudget.tla` | 32 GiB 宿主机 Guest 内存上限（`<=13 GiB`）、最多 2 台并行 VM、零孤儿 `swtpm`/PID、`ejectSafe` | 5 | 346+ 去重状态（队列清零、死锁检测开启） | 5/5 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ReleaseTwoPhaseGate.tla` | 三段式发版门禁：6 架构产物与 macOS 公证未验证通过前绝不发布更新清单 | 4 | 全状态穷举基线/+1（队列清零、死锁开启） | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/WaveSchedulerDag.tla` | 交叉编译 DAG 依赖拓扑、波次并发上限、上游失败自动跳过下游 | 4 | 全状态穷举基线/+1（队列清零、死锁开启） | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/VmAsCodeCoW.tla` | 租约期间禁止 L2 重置、L0/L1 只读保护、独立缓存盘保留、Windows 导出 403 硬阻断 | 6 | 全状态穷举基线/+1（队列清零、死锁开启） | 6/6 | `ANCHORS OK` / `FROZEN OK` |
| `verification/tla/Stage.tla` | GitHub Actions 矩阵调度与 fail-fast 取消 | 4 | 9,712 / 175,155 去重状态 | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| CBMC 6.11.0 (`crypto.k`, `resource_budget_ctx.k`, `vm_spec_ctx.k`) | 常量时间签名比较 + 32 GiB 内存预算红线 + Windows 403 导出合规证明 | 17 covers / 11 规则 | 全边界验证通过 | 3/3 变异体击杀 | `VERIFIED` |

---

## 六平台本地跨平台构建与 Git 代码化虚拟机（`v0.6.0`）

无需云端托管 Runner，一台 Apple Silicon Mac 即可完成 macOS / Linux / Windows（ARM64 & x64）全部 6 种安装包的编译、测试、打包与发布校验：

```sh
build/kact ui --port 10360                                       # 启动 @kense/ui Web 构建控制台（6 平台矩阵、实时 DAG/日志、VM 管理、发布检查）
build/kact env probe --profile tauri-cross                       # 探测 rustup vs Homebrew PATH 冲突、cargo-xwin、LLVM、makensis 与 xwin 缓存
build/kact build --project kstudio --targets all --wait          # 压力感知 32 GiB 内存预算波次编排 6 平台构建
build/kact vm init && build/kact vm up && build/kact vm diff     # 自动下载校验 cloudimg（支持镜像加速）、生成 SSH 密钥与 seed.iso 并收敛三层 CoW
build/kact vm start dev-lin --ram 2048 --wait                    # 压力感知启动：支持临时 --ram 降配与等待 QMP+SSH+cloud-init 真正就绪
build/kact vm ssh dev-lin "uname -a" && build/kact vm cp a dev-lin:/tmp/  # 免查端口直连 SSH 与双向 SCP 传文件
build/kact vm logs dev-lin --tail 120                            # 查看串口 console.log 尾部输出
build/kact vm reset win11-x64-packager                           # <0.1 秒重置干净临时盘（完整保留独立编译缓存盘）
build/kact vm rm dev-lin --purge && build/kact vm gc --dry-run   # 删除 VM 与回收孤儿模板（修改 ram_mb/vcpus 不再触发模板重建）
build/kact vm init-windows win11-x64 --iso ~/Win11_24H2.iso      # 合规 Windows 11 引导向导（探测 swtpm/EDK2、拉取 virtio-win.iso、OpenSSH+WebView2）
build/kact vm verify-win-pe ./dist/app-setup-x64.exe             # Tier-1 轻量 PE 预检（7z 解包 + llvm-readobj 零 vcruntime140.dll + 可选 Wine 冒烟）
build/kact release verify --project kstudio --tag v0.3.32        # 三段式发布校验：全部安装包验证通过后再解锁更新清单
```

完整架构与设计文档（已同步发布至 [KAct 产品官网与文档站](https://kense-labs.github.io/kact/)）：
- [目标架构与模块设计](docs/local-build-architecture.md) · [Web 构建控制台 UI](docs/local-build-ui.md) · [Git 代码化虚拟机 (VM-as-Code)](docs/vm-as-code.md)
- [虚拟机运行器与生命周期](docs/vm-runner.md) · [声明式配置与 GHA 兼容](docs/local-build-config.md) · [KStudio 六架构实战迁移](docs/kstudio-migration.md)

---

## GitHub Actions 本地运行器模式

原有全部工作流命令（`push`、`pull_request`、`-l`、`-j`、`-W`、`-P`、`--validate`、`--watch` 等）保持 100% 兼容。

## 下载发行版

从 [Releases](https://github.com/kense-labs/kact/releases/latest) 下载适合系统的压缩包和同一版本的 `SHA256SUMS`。macOS 的 Apple 芯片选择 `macos-arm64`，Linux 按架构选择 `linux-x64` 或 `linux-arm64`。Linux x64 需要 glibc 2.34 或更高版本，Linux ARM64 需要 glibc 2.38 或更高版本，macOS 需要 13.3 或更高版本。以下示例在下载目录运行，可根据实际文件名修改第一行。

```sh
(
  set -e
  bundle=kact-v0.7.2-macos-arm64
  grep -F "  $bundle.tar.gz" SHA256SUMS | shasum -a 256 -c -
  tar -xzf "$bundle.tar.gz"
  mkdir -p "$HOME/.local/bin"
  install -m 755 "$bundle/kact" "$bundle/k3s" "$HOME/.local/bin/"
  "$HOME/.local/bin/kact" --version
  "$HOME/.local/bin/k3s" version
)
```

Linux 也可用 `sha256sum -c -` 校验。下文的 `build/kact` 可替换为 `$HOME/.local/bin/kact`。容器作业需要运行本地兼容的 OCI 容器运行时。

> **底层同捆 K3s 控制面**：每个 `kact v0.7.2` 发行包均默认同捆独立发布的 [`kense-labs/k3s` `v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7) 二进制 —— 解压安装后即可在 `http://127.0.0.1:10350/` 开箱使用「**开发运行 / 代码变更 / 跨平台构建 & K3s**」唯一统一 Web Dashboard（本地源码构建可执行 `make bundle` 自动拉取并校验 `k3s`）。

## 构建

准备好 K 编译器（`>= 0.9.3`）、C 工具链和 Make。共享 K 依赖通过 `k.kcl` 与 `k.lock` 声明式管理（`make lock audit`）。在 kact 仓库根目录执行以下命令：

```sh
make
make site              # 构建并校验产品与文档静态官网 -> build/site/
build/kact --help
```

如果只运行本机 Shell 作业或纯本地 `local_resource` 开发栈，无需安装外部容器守护进程。

## 快速上手

在你信任的项目中创建 `.github/workflows/example.yml`。

```yaml
name: Example
on: push
jobs:
  hello:
    runs-on: self-hosted
    steps:
      - run: echo "Hello from $GITHUB_REPOSITORY"
```

回到 kact 仓库根目录，将 `/path/to/project` 替换为目标项目路径。

```sh
# 校验工作流并列出作业
build/kact -C /path/to/project --validate
build/kact -C /path/to/project -l

# 在本机运行 hello 作业
build/kact -C /path/to/project push -j hello -P self-hosted=-self-hosted

# 启动本地容器运行时后，也可以把同一个作业放到容器中运行
build/kact -C /path/to/project push -j hello -P self-hosted=node:24-bookworm-slim
```

| 常用选项 | 用途 |
| --- | --- |
| `-W PATH` | 指定工作流文件或目录 |
| `-e PATH` | 从 JSON 文件读取事件数据 |
| `--watch` | 监听项目变更并重新加载工作流 |
| `--matrix os:ubuntu-latest` | 筛选矩阵中的操作系统 |
| `--concurrent-jobs 2` | 最多同时运行两个作业 |
| `--list-options` | 以机器可读格式列出选项 |
| `--man-page` | 输出 roff 格式的手册页 |

工作流和事件文件的相对路径都以 `-C` 指定的目录为基准。

## 容器运行时

启动本地容器运行时后，运行 `build/kact --bug-report` 查看自动发现的端点和版本信息。可通过 `--container-daemon-socket PATH` 指定自定义 Unix 套接字路径；将路径设为 `-` 可关闭作业容器中的套接字挂载。

现有工作流可以继续使用 `docker://`、`runs.using: docker`、Dockerfile 和 `~/.docker/config.json` 中的镜像仓库凭据。

## 执行权限与凭据

**只运行你信任的工作流和 Action。** 本机作业直接在你的机器上执行。容器作业默认可以通过 `/var/run/docker.sock` 访问容器运行时。如需关闭该挂载并限制工作流可用的容器选项，请同时传入 `--container-daemon-socket=- --container-options-policy=restrict`。

kact 从项目目录读取 `.env`、`.secrets`、`.vars` 和 `.input`，命令行传入的值优先。使用 `-s NAME` 可以从环境变量读取密钥。实际执行时，如果未提供 `GITHUB_TOKEN` 密钥，kact 可能会使用已登录的 GitHub CLI 令牌。传入 `-s GITHUB_TOKEN=` 可关闭此行为。日志脱敏无法阻止工作流读取凭据。

默认执行者为 `kact`。无法从 Git 元数据或 `GITHUB_REPOSITORY` 获取仓库名时，默认使用 `kense-labs/kact`。

用户配置文件为 `$XDG_CONFIG_HOME/act/actrc`（默认 `~/.config/act/actrc`）和 `~/.actrc`。除非显式授予信任，否则启动命令所在目录的 `.actrc` 只能设置部分选项。命令行参数优先级最高。

## 测试

运行 `make test` 执行 K 测试、使用本机回环地址的制品与缓存服务测试，以及 Python 命令行回归测试。需要安装 Git、Python 3 和兼容 POSIX 的 Shell。

集成测试使用仓库自带的工作流样例，拉取基础镜像后运行：

```sh
make integration
```

集成测试覆盖命令行、执行计划、模拟运行、本机作业、容器作业、并行工作流和矩阵作业。`tests/e2e_harness.py` 中的额外用例可能需要其他镜像、网络连接或外部 Action。目前尚未验证所有 GitHub 托管运行器功能的兼容性。

## 形式化验证

- 运行 `make verify-native`（`k v0.9.3 --solver builtin`），一次性证明全部 **9 个纯 K 领域模块 / 141 条 SMT 义务**（含 `git_diff_ctx`、`krun_dockerfile_ctx`、`resource_budget_ctx`、`vm_fsm_ctx`、`release_policy_ctx`、`dashboard_nav_ctx`、`agent_session_ctx`、`gate_plan_ctx`、`split_diff_ctx`，`0` 反例、`0` 空洞、`0` 未知）。
- 运行 `make verify-agent`，执行 KGPUI / Agent MCP 2 个 TLA+ 规约（`AgentSessionProtocol.tla`、`KgpuiDashboardStateMachine.tla` —— **11/11 不变量**、Base + `+1` 扩展、**5/5 变异体击杀**）。
- 运行 `make verify-local-build`，执行跨平台构建与 Git 代码化虚拟机的 19/19 TLA+ 不变量（`VmLeaseAndBudget.tla`、`VmAsCodeCoW.tla`、`ReleaseTwoPhaseGate.tla`、`WaveSchedulerDag.tla`）与 CBMC 6.11 有界模型检查（12/12 覆盖、2/2 变异体击杀）。
- 运行 `make verify-dev`，执行 Dev 引擎 5 阶段 Fail-Closed TLA+ 验证流水线（`DevReconcileLoop.tla`、`ResourceDagAndDisable.tla`、`ControlPlaneCasAndCleanup.tla` —— 18/18 不变量、0 逃生舱口，完整报告见 [`specs/tla/dev_tlc_report.txt`](specs/tla/dev_tlc_report.txt)）。
- 运行 `make verify`，用 TLC 检查 GitHub Actions 矩阵调度规则（`Stage.tla`），用 CBMC 检查编译器生成的签名比较代码（`src/crypto.k`），详见[验证报告](verification/README.md)。

## 发布流程

在 GitHub Actions 的 **Release** 工作流中，默认手动运行只构建并测试三个平台的压缩包。发布前先更新 `src/cli.k` 中的版本号，合入 `main`，再从 `main` 运行工作流并勾选 `publish`。也可以推送与程序版本一致的 `vX.Y.Z` 标签。三个平台全部通过后，工作流会上传压缩包和 `SHA256SUMS` 并公开发行版。

## 许可证

kact 采用 [MIT 许可证](LICENSE)。内嵌的工作流与 Action 模式定义、改编的测试和工作流样例所涉及的授权信息见[第三方声明](THIRD_PARTY_NOTICES)。
