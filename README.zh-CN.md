# kact

[English](README.md) | 简体中文 · [GitHub Actions](https://github.com/kense-labs/kact/actions/workflows/release.yml) · [Releases](https://github.com/kense-labs/kact/releases/latest)

kact 是用 [K](https://github.com/kense-labs/klang) 编写的命令行工具，可在本地校验和运行 GitHub Actions 工作流。你可以直接在本机执行 Shell 步骤，也可以通过 [Kiri](https://github.com/kense-labs/kiri) 在容器中运行作业。

## 下载发行版

从 [Releases](https://github.com/kense-labs/kact/releases/latest) 下载适合系统的压缩包和同一版本的 `SHA256SUMS`。macOS 的 Apple 芯片选择 `macos-arm64`，Linux 按架构选择 `linux-x64` 或 `linux-arm64`。Linux x64 需要 glibc 2.34 或更高版本，Linux ARM64 需要 glibc 2.38 或更高版本，macOS 需要 13.3 或更高版本。以下示例在下载目录运行，可根据实际文件名修改第一行。

```sh
(
  set -e
  bundle=kact-v0.2.85-macos-arm64
  grep -F "  $bundle.tar.gz" SHA256SUMS | shasum -a 256 -c -
  tar -xzf "$bundle.tar.gz"
  mkdir -p "$HOME/.local/bin"
  install -m 755 "$bundle/kact" "$HOME/.local/bin/kact"
  "$HOME/.local/bin/kact" --version
)
```

Linux 也可用 `sha256sum -c -` 校验。下文的 `build/kact` 可替换为 `$HOME/.local/bin/kact`。容器作业需要另外安装并启动 Kiri。

## 构建

准备好 K 编译器及配套标准库、C 工具链和 Make。在 kact 仓库根目录执行以下命令。

```sh
make
build/kact --help
```

开发环境为 macOS arm64，使用 K 0.2.2 本地开发版。如果只运行本机 Shell 作业，可以跳过 Kiri 的安装。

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

运行 `make verify`，用 TLC 检查矩阵作业的调度规则，用 CBMC 检查编译器生成的签名比较代码。工具版本、模型假设、输入边界和变异测试结果见[验证报告](verification/README.md)。

## 发布流程

在 GitHub Actions 的 **Release** 工作流中，默认手动运行只构建并测试三个平台的压缩包。发布前先更新 `src/cli.k` 中的版本号，合入 `main`，再从 `main` 运行工作流并勾选 `publish`。也可以推送与程序版本一致的 `vX.Y.Z` 标签。三个平台全部通过后，工作流会上传压缩包和 `SHA256SUMS` 并公开发行版。

## 许可证

kact 采用 [MIT 许可证](LICENSE)。内嵌的工作流与 Action 模式定义、改编的测试和工作流样例所涉及的授权信息见[第三方声明](THIRD_PARTY_NOTICES)。
