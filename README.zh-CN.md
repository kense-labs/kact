# kact

[English](README.md) | 简体中文 · [产品官网与文档](https://kense-labs.github.io/kact/) · [GitHub Actions](https://github.com/kense-labs/kact/actions/workflows/release.yml) · [Releases](https://github.com/kense-labs/kact/releases/latest)

kact 是基于 **KBoot 四层 DDD 架构**、**100% 纯 K 语言（0 个 `.c`/`.h` 文件、0 OpenSSL）**打造的本地开发编排与跨平台 CI/CD 单文件平台，完整集成四大能力：
1. **声明式 KCL（`kact.kcl`）本地与 Kubernetes 开发编排引擎（`kact up`）**：内置同捆 [`k3s v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7)、毫秒级 Kiri Live Update 热更新、纯 K TCP 端口转发、本机多服务 DAG 编排与 `:10350` Web Dashboard。
2. **一台 Mac 打包 6 种平台的本地构建系统与 Zeron 控制台（`kact ui` / `kact build`）**：在单台 Apple Silicon Mac 上编出 **macOS / Windows / Linux（ARM64 + x64）** 全部 6 种安装包，内置 32 GiB 内存防卡死波次调度（最多 2 台并行 VM、Guest 总上限 13 GiB、宿主机保底 7 GiB）。
3. **Vagrant 风格 Git 代码化 QEMU 虚拟机（`kact vm`）**：通过 `.kact/vms.kcl` + `.kact/vms.lock` 将编译虚拟机纳入 Git 版本管理；三层 `qcow2` CoW 实现 `<0.1 秒` 干净重置并完整保留 40+ GiB 独立编译缓存盘，Linux 支持 `.kbox` 团队分发，Windows 授权介质硬阻断导出（`HTTP 403`）。
4. **100% 本地兼容 GitHub Actions 与防 404 安全发版（`kact push` / `kact release`）**：零修改运行仓库现有的 `.github/workflows/*.yml`，零云端 Runner 成本，发版前自动执行 6 平台公网下载与 SHA-256 校验门禁。

## 本地与 Kubernetes 开发编排模式（`kact.kcl` + `./k3s` / 本地多服务栈 + Kiri Live Update）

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

# 场景 A：Kubernetes 容器服务（毫秒级 Kiri Live Update + 纯 K TCP 端口转发）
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
build/kact doctor                      # 检测 kact.kcl、Kiri 套接字、kubectl 与本地 ./k3s
build/kact up                          # 启动持续开发闭环（文件监听 + Kiri 热更新 + TCP 端口转发 + serve_cmd + Web UI）
build/kact up --arg port=8802          # 通过命令行覆盖 args 默认值
build/kact wait                        # 等待全部（或指定）资源通过就绪探针 / 达到 Ready
build/kact get                         # 查看资源状态表（支持 -o json）
build/kact describe web                # 查看单个资源完整 JSON 状态
build/kact logs web -F                 # 实时跟踪资源日志
build/kact trigger web --force         # 手动触发更新或强制全量重建
build/kact args port=8804              # 运行时热重载 kact.kcl 参数
build/kact disable web && build/kact enable web
build/kact shell web -c "ls -la /app"  # 直接在运行中的 Kiri 容器内执行命令
build/kact docker-prune                # 通过 Kiri 清理悬空镜像
build/kact dump                        # 导出完整会话、资源与日志 JSON 快照
build/kact ci --timeout 120            # 单次收敛运行（就绪返回 0，错误返回 1，超时返回 124）
build/kact down                        # 优雅停止会话、本地 serve_cmd 进程、端口转发并清理 K8s 资源
```

### 验证门禁与量化证明矩阵

- `make lock audit test`：KBoot 四层 DDD 依赖审计（`src/domain/` 零 I/O、**0 个 `.c`/`.h` 文件**、`1.4 MiB` 单二进制在 macOS 仅链接 `libSystem.B.dylib`）+ `test_kcl_domain` + `test_dev_engine` + 原有 147 项 GitHub Actions 单元测试 + 9/9 Python CLI 回归 + `e2e_harness.py`（`dryrun` 9/9、`host` 6/6）。
- `make e2e-k3s`（`tests/run_k3s_dev_e2e.sh`，完整日志见 `tests/e2e_k3s_runs.txt`）：直连真机纯 K `../k3s/build/k3s`（TLS 1.3）+ `kubectl v1.37.0` + Kiri/容器运行时的 **14 阶段 × 连续 3 轮隔离运行 = 42/42 全通过（0 抖动）**：
  - 阶段 1–7：纯 K `./k3s` 启动 -> 多文件 `kact.kcl`（`include` + `args` + `ignore` + 多文档 YAML + `serve_cmd` + DAG）-> `allow_k8s_contexts` 安全拦截负向测试 -> `kact doctor` -> `kact up` + `kact wait` -> `:10350` Web Dashboard / `/healthz` / `v1alpha1` API / `get -o json` / `describe` / `dump` -> 纯 K TCP Port-Forward 与本地 `serve_cmd` 实流量验证。
  - 阶段 8–14：同 Pod 毫秒级 Live Update（**210–407 ms**，`kact shell` 验证同步结果）-> 忽略规则（`**/*_test.go`）0 误触发 -> `fall_back_on`（`Dockerfile`）全量重建与滚动更新 -> 远程 `args` 热重载、`trigger --force`、`logs`、`disable`（验证端口转发立即关闭）-> `enable`（验证端口转发自动恢复）-> `docker-prune` -> `kact ci` 正向（`exit 0`）与负向（`exit 1`）-> `kact down`（**0 残留 Pod、0 孤儿 `k3s_*` 容器、0 残留 `serve_cmd` 进程**）。
- `make verify-dev`（`tests/verify_dev_tla.sh`，报告见 `specs/tla/dev_tlc_report.txt`）与 `make verify`：**4 份源码锚定 TLA+ 规约（15/15 不变量、15/15 植入变异体全部击杀、0 逃生舱口）** + **CBMC 6.11.0** 有界模型检测：

| 规约 / 证明目标 | 验证范围 | 不变量数 | 穷举 TLC（基线 / +1 扩容） | 变异体击杀 | 锚点与冻结摘要 |
| --- | --- | --- | --- | --- | --- |
| `specs/tla/DevReconcileLoop.tla` | 脏代数追踪、`fall_back_on`、Live Update vs 全量重建、禁用保护 | 4 | 73 / 141 去重状态（队列清零、死锁检测开启） | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ResourceDagAndDisable.tla` | 上下游 DAG 就绪门控、禁用上游阻断下游、`kact ci` 终态裁决 | 3 | 20 / 20 去重状态（队列清零、死锁检测开启） | 3/3 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ControlPlaneCasAndCleanup.tla` | SQLite WAL 命令至多执行一次、端口转发目标合法性、退出零孤儿 | 4 | 77 / 175 去重状态（队列清零、死锁检测开启） | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `verification/tla/Stage.tla` | GitHub Actions 矩阵调度与 fail-fast 取消 | 4 | 9,712 / 175,155 去重状态 | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| CBMC 6.11.0 (`src/crypto.k`) | 常量时间 HMAC/签名比较 | 5 covers | 全边界验证通过 | 1/1 (XOR 变异) | `VERIFIED` |

---

## 六平台本地跨平台构建与 Git 代码化 QEMU（`v0.5.0`）

无需云端托管 Runner，一台 Apple Silicon Mac 即可完成 macOS / Linux / Windows（ARM64 & x64）全部 6 种安装包的编译、测试、打包与发布校验：

```sh
build/kact ui --port 10360                                     # 启动 Zeron 本地构建控制台（6 平台矩阵、实时日志、VM 管理、发布检查）
build/kact build --project kstudio --targets all --wait        # 按内存预算波次编排 6 平台构建（32 GiB 防卡死守卫）
build/kact vm init && build/kact vm up --all && build/kact vm diff   # Git 代码化管理 QEMU 虚拟机（.kact/vms.kcl + .kact/vms.lock）
build/kact vm reset win11-x64-packager                         # <0.1 秒重置干净临时盘（完整保留独立编译缓存盘）
build/kact release verify --project kstudio --tag v0.3.32      # 三段式发布校验：全部安装包验证通过后再解锁更新清单
```

完整架构与设计文档（已同步发布至 [KAct 产品官网与文档站](https://kense-labs.github.io/kact/)）：
- [目标架构与模块设计](docs/local-build-architecture.md) · [Zeron 构建控制台 UI](docs/local-build-ui.md) · [Git 代码化 QEMU (VM-as-Code)](docs/vm-as-code.md)
- [QEMU Runner 与生命周期](docs/qemu-runner.md) · [声明式配置与 GHA 兼容](docs/local-build-config.md) · [KStudio 六架构实战迁移](docs/kstudio-migration.md)

---

## GitHub Actions 本地运行器模式

原有全部工作流命令（`push`、`pull_request`、`-l`、`-j`、`-W`、`-P`、`--validate`、`--watch` 等）保持 100% 兼容。

## 下载发行版

从 [Releases](https://github.com/kense-labs/kact/releases/latest) 下载适合系统的压缩包和同一版本的 `SHA256SUMS`。macOS 的 Apple 芯片选择 `macos-arm64`，Linux 按架构选择 `linux-x64` 或 `linux-arm64`。Linux x64 需要 glibc 2.34 或更高版本，Linux ARM64 需要 glibc 2.38 或更高版本，macOS 需要 13.3 或更高版本。以下示例在下载目录运行，可根据实际文件名修改第一行。

```sh
(
  set -e
  bundle=kact-v0.5.0-macos-arm64
  grep -F "  $bundle.tar.gz" SHA256SUMS | shasum -a 256 -c -
  tar -xzf "$bundle.tar.gz"
  mkdir -p "$HOME/.local/bin"
  install -m 755 "$bundle/kact" "$bundle/k3s" "$HOME/.local/bin/"
  "$HOME/.local/bin/kact" --version
  "$HOME/.local/bin/k3s" version
)
```

Linux 也可用 `sha256sum -c -` 校验。下文的 `build/kact` 可替换为 `$HOME/.local/bin/kact`。容器作业需要另外安装并启动 Kiri。

> **底层同捆 K3s 控制面**：每个 `kact v0.5.0` 发行包均默认同捆独立发布的 [`kense-labs/k3s` `v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7) 二进制 —— 解压安装后即可在 `http://127.0.0.1:10350/` 开箱使用「**开发 / 集群 / CI**」一体化 ActivityBar 工作台（本地源码构建可执行 `make bundle` 自动拉取并校验 `k3s`）。

## 构建

准备好 K 编译器（`>= 0.8.3`）、C 工具链和 Make。共享 K 依赖通过 `k.kcl` 与 `k.lock` 声明式管理（`make lock audit`）。在 kact 仓库根目录执行以下命令：

```sh
make
make site              # 构建并校验产品与文档静态官网 -> build/site/
build/kact --help
```

如果只运行本机 Shell 作业或纯本地 `local_resource` 开发栈，无需安装 Kiri 或 Docker。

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

# 启动 Kiri 后，也可以把同一个作业放到容器中运行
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

## 连接 Kiri

启动 Kiri 后，运行 `build/kact --bug-report` 查看连接端点和 Kiri 版本。执行容器作业前，kact 会检查 `/version` 返回的 `KiriVersion` 字段。集成测试使用 Kiri 0.3.2。

| 平台 | 默认连接端点 |
| --- | --- |
| macOS | `~/.kiri/run/docker.sock` |
| Linux | 先尝试 `/run/kiri/docker.sock`，再尝试 `~/.kiri/run/docker.sock` |
| Windows | `\\.\pipe\kiri`，可通过 `KIRI_PIPE` 修改 |

用 `KIRI_SOCKET` 指定自定义套接字路径或 WSL 转发路径。命令行参数 `--container-daemon-socket PATH` 优先于环境变量。将路径设为 `-` 会关闭作业容器中的套接字挂载，kact 仍会自动查找 Kiri 服务。

kact 直接连接 Kiri，无需安装 Docker Desktop、dockerd 或 Docker CLI，也不会读取 `DOCKER_HOST` 或 Docker 上下文。现有工作流可以继续使用 `docker://`、`runs.using: docker`、Dockerfile 和 `~/.docker/config.json` 中的镜像仓库凭据。

在 Unix 系统上，使用 `--pull=false` 时，本地构建会优先尝试用 Kiri Forge 处理作业的构建上下文。如果需要强制刷新基础镜像、构建上下文不受支持或 Forge 已禁用，kact 会改用 Kiri 的 tar 构建接口。首次使用时，Kiri 可能需要下载构建器。

## 执行权限与凭据

**只运行你信任的工作流和 Action。** 本机作业直接在你的机器上执行。容器作业默认可以通过 `/var/run/docker.sock` 访问 Kiri。如需关闭该挂载并限制工作流可用的容器选项，请同时传入 `--container-daemon-socket=- --container-options-policy=restrict`。

kact 从项目目录读取 `.env`、`.secrets`、`.vars` 和 `.input`，命令行传入的值优先。使用 `-s NAME` 可以从环境变量读取密钥。实际执行时，如果未提供 `GITHUB_TOKEN` 密钥，kact 可能会使用已登录的 GitHub CLI 令牌。传入 `-s GITHUB_TOKEN=` 可关闭此行为。日志脱敏无法阻止工作流读取凭据。

默认执行者为 `kact`。无法从 Git 元数据或 `GITHUB_REPOSITORY` 获取仓库名时，默认使用 `kense-labs/kact`。

用户配置文件为 `$XDG_CONFIG_HOME/act/actrc`（默认 `~/.config/act/actrc`）和 `~/.actrc`。除非显式授予信任，否则启动命令所在目录的 `.actrc` 只能设置部分选项。命令行参数优先级最高。

## 测试

运行 `make test` 执行 K 测试、使用本机回环地址的制品与缓存服务测试，以及 Python 命令行回归测试。需要安装 Git、Python 3 和兼容 POSIX 的 Shell。

集成测试使用仓库自带的工作流样例。启动 Kiri 后，首次运行前先拉取镜像。

```sh
kiri pull ubuntu:24.04
kiri pull node:24-bookworm-slim
make integration
```

集成测试覆盖命令行、执行计划、模拟运行、本机作业、Kiri 容器、并行工作流和矩阵作业。`tests/e2e_harness.py` 中的额外用例可能需要其他镜像、网络连接或外部 Action。目前尚未验证所有 GitHub 托管运行器功能的兼容性。

## 形式化验证

- 运行 `make verify-local-build`，执行跨平台构建与 Git 代码化 QEMU 的 19/19 TLA+ 不变量（`VmLeaseAndBudget.tla`、`VmAsCodeCoW.tla`、`ReleaseTwoPhaseGate.tla`、`WaveSchedulerDag.tla`）与 CBMC 6.11 有界模型检查（12/12 覆盖、2/2 变异体击杀）。
- 运行 `make verify-dev`，执行 Dev 引擎 5 阶段 Fail-Closed TLA+ 验证流水线（`DevReconcileLoop.tla`、`ResourceDagAndDisable.tla`、`ControlPlaneCasAndCleanup.tla` —— 18/18 不变量、0 逃生舱口，完整报告见 [`specs/tla/dev_tlc_report.txt`](specs/tla/dev_tlc_report.txt)）。
- 运行 `make verify`，用 TLC 检查 GitHub Actions 矩阵调度规则（`Stage.tla`），用 CBMC 检查编译器生成的签名比较代码（`src/crypto.k`），详见[验证报告](verification/README.md)。

## 发布流程

在 GitHub Actions 的 **Release** 工作流中，默认手动运行只构建并测试三个平台的压缩包。发布前先更新 `src/cli.k` 中的版本号，合入 `main`，再从 `main` 运行工作流并勾选 `publish`。也可以推送与程序版本一致的 `vX.Y.Z` 标签。三个平台全部通过后，工作流会上传压缩包和 `SHA256SUMS` 并公开发行版。

## 许可证

kact 采用 [MIT 许可证](LICENSE)。内嵌的工作流与 Action 模式定义、改编的测试和工作流样例所涉及的授权信息见[第三方声明](THIRD_PARTY_NOTICES)。
