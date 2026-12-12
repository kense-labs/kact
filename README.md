# kact

English | [简体中文](README.zh-CN.md) · [GitHub Actions](https://github.com/kense-labs/kact/actions/workflows/release.yml) · [Releases](https://github.com/kense-labs/kact/releases/latest)

Run GitHub Actions workflows locally with a native CLI written in [K](https://github.com/kense-labs/klang).

## Install a release

Download an archive and its matching `SHA256SUMS` from [Releases](https://github.com/kense-labs/kact/releases/latest). Choose `macos-arm64` for Apple silicon or `linux-x64` or `linux-arm64` for Linux. Linux x64 requires glibc 2.34+, Linux ARM64 requires glibc 2.38+, and macOS requires 13.3 or later. Run the following in the download directory, adjusting the first line to match the archive.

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

On Linux you can also use `sha256sum -c -`. Replace `build/kact` below with `$HOME/.local/bin/kact` when using this installation. Container jobs require a separate running Kiri service.

## Build

Use a K compiler with the matching standard library, a C toolchain and Make. Development was tested on macOS arm64 with a local K 0.2.2 development build. Container jobs use [Kiri](https://github.com/kense-labs/kiri). kact connects directly to the running Kiri service. Docker Desktop, dockerd and the Docker CLI are unnecessary. Local shell jobs can run without Kiri.

```sh
make
build/kact --help
```

## Connect to Kiri

Start Kiri and run `build/kact --bug-report` to see the selected endpoint and Kiri version. The client checks `KiriVersion` on `/version` before running a container job. Integration tests use Kiri 0.3.2.

| Platform | Default endpoint |
| --- | --- |
| macOS | `~/.kiri/run/docker.sock` |
| Linux | `/run/kiri/docker.sock`, then the user socket at `~/.kiri/run/docker.sock` |
| Windows | `\\.\pipe\kiri` (override with `KIRI_PIPE`) |

Use `KIRI_SOCKET` for a custom socket path, including WSL forwarding paths. An explicit `--container-daemon-socket PATH` overrides the environment. The value `-` disables mounting the socket into jobs while keeping Kiri endpoint discovery active. kact ignores `DOCKER_HOST` and Docker contexts.

Existing workflows can keep `docker://`, `runs.using: docker`, Dockerfiles and registry credentials in `~/.docker/config.json`. With `--pull=false`, local Unix builds try Kiri Forge using the job's build context. For forced parent refresh, unsupported contexts or disabled Forge, kact uses Kiri's tar-based build API. Kiri may download its managed builder on first use.

## Try a workflow

Save this file as `.github/workflows/example.yml` in a trusted project.

```yaml
name: Example
on: push
jobs:
  hello:
    runs-on: self-hosted
    steps:
      - run: echo "Hello from $GITHUB_REPOSITORY"
```

Run these commands from the kact checkout, replacing the project path.

```sh
build/kact -C /path/to/project --validate
build/kact -C /path/to/project -l
build/kact -C /path/to/project push -j hello -P self-hosted=-self-hosted
build/kact -C /path/to/project push -j hello -P self-hosted=node:24-bookworm-slim
```

Use `-W` to select a workflow file or directory, `-e` for a JSON event object, and `--watch` to reload after project changes. Relative workflow and event paths resolve under `-C`. Use `--matrix os:ubuntu-latest` to select a matrix value and `--concurrent-jobs 2` to limit parallel jobs. Run `--list-options` for machine-readable options or `--man-page` for roff output.

## Execution and credentials

Only execute workflows and actions you trust. Host jobs execute directly on your machine. Container jobs can access Kiri through the compatibility socket at `/var/run/docker.sock` by default. To disable that mount and restrict workflow container options, pass `--container-daemon-socket=- --container-options-policy=restrict`.

kact loads `.env`, `.secrets`, `.vars` and `.input` from the project. CLI values override file entries. Use `-s NAME` to read a secret from your environment. For real runs kact can use the signed-in GitHub CLI token when no `GITHUB_TOKEN` secret was supplied. Pass `-s GITHUB_TOKEN=` to disable that fallback. Log masking cannot prevent a workflow from reading credentials.

The default actor is `kact`. When Git metadata and `GITHUB_REPOSITORY` are unavailable, the repository defaults to `kense-labs/kact`.

User options come from `$XDG_CONFIG_HOME/act/actrc` (default `~/.config/act/actrc`) and `~/.actrc`. The invocation directory's `.actrc` accepts a limited set of options unless explicitly trusted. CLI flags have final precedence.

## Tests

`make test` runs local K tests, loopback artifact and cache server tests, and Python CLI regressions. It needs Git, Python 3 and a POSIX shell. For the integration suite, use the bundled workflow fixtures and pull the Kiri images once.

```sh
kiri pull ubuntu:24.04
kiri pull node:24-bookworm-slim
make integration
```

The integration target covers CLI, planning, dry runs, host jobs, Kiri, parallel workflow and matrix cases. Additional cases under `tests/e2e_harness.py` can require other images, network access and external actions. Compatibility with every hosted runner feature is unverified.

## Formal verification

Run `make verify` to check matrix scheduling with TLC and the compiler-generated signature comparison with CBMC. See the [verification report](verification/README.md) for tool versions, model assumptions, input bounds and mutation results.

## Publishing

A manual run of the **Release** workflow builds and tests all three archives by default. To publish, update the version in `src/cli.k`, merge to `main`, then run the workflow on `main` with `publish` enabled. Pushing a matching `vX.Y.Z` tag also triggers publication. Once all three builds pass, the workflow uploads the archives and `SHA256SUMS` and publishes the release.

## License

kact is released under the [MIT License](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES) for the embedded schemas, adapted tests and workflow fixtures.
