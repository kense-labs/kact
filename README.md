# kact

English | [简体中文](README.zh-CN.md) · [Website & Docs](https://kense-labs.github.io/kact/en/) · [GitHub Actions](https://github.com/kense-labs/kact/actions/workflows/release.yml) · [Releases](https://github.com/kense-labs/kact/releases/latest)

**100% pure-K** local full-stack dev orchestrator, **6-architecture local cross-platform build system**, **Vagrant-style Git-managed QEMU VM-as-Code**, and **local GitHub Actions runner** in a single native binary (**0 `.c`/`.h` files, 0 OpenSSL**, built on **KBoot 4-Layer DDD**):

1. **Local & Kubernetes Dev Orchestrator (`kact up`)**: Declarative `kact.kcl` (replacing Tilt) with bundled [`k3s v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7), Kiri Live Update, pure-K TCP Port-Forward, `local_resource` `serve_cmd` + HTTP readiness probes, and `:10350` Web Dashboard.
2. **6-Architecture Local Cross-Platform Build & Zeron Console (`kact ui` / `kact build`)**: Build and package **macOS / Windows / Linux (ARM64 & x64)** on a single Apple Silicon Mac under a TLA+/CBMC-verified 32 GiB RAM wave guard (`max_guest_ram = 13 GiB`, `reserve_host = 7 GiB`, `max_parallel_vms = 2`).
3. **Vagrant-Style Git-Managed QEMU VM-as-Code (`kact vm`)**: Version build VMs in Git via `.kact/vms.kcl` + `.kact/vms.lock` with 3-layer `qcow2` CoW (`<100ms` reset), detached persistent compile caches, Linux `.kbox` export/import, and hard `HTTP 403` protection against exporting licensed Windows media.
4. **100% Local GitHub Actions Runner & 3-Stage Release Gate (`kact push` / `kact release`)**: Execute standard `.github/workflows/*.yml` locally with zero cloud runner dependency, and enforce public SHA-256 readback before unlocking update feeds.

## Dev Orchestrator (`kact.kcl` + `./k3s` / Local Stacks + Kiri Live Update)

Define your Kubernetes microservices and/or local multi-process dev stack declaratively in `kact.kcl` (zero Starlark, zero C shims, zero external daemon required for local resources):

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

# Option A: Kubernetes workload with millisecond Kiri Live Update & TCP Port-Forward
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

# Option B: Pure local multi-service stack (DAG-ordered with HTTP readiness_url probes)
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

The sidebar defaults to dependency stages, with KCL declaration order breaking ties. Hidden resources still participate in dependency resolution. Choose **By label** to group services by their first label. Local resources without a `serve_cmd` appear under **Development tasks**, collapsed by default. Filters reveal matching tasks. Open a resource’s overview to follow dependencies, open endpoints, or filter by a tag. For example, `labels = ["backend", "api"]` places a resource in backend and makes it filterable by either label. Combine an exact label with search and status filters. Choose **By stage** to see the order defined by `resource_deps`.

Set `sidebar = false` inside a resource block to exclude it from sidebar lists, filters, counts and bulk triggers. Scheduling, logs and the full dependency graph remain available.

Run and control the live workspace (first-class support for pure-K `./k3s`, any `kubectl`-accessible cluster, or pure local stacks without K8s):

```sh
build/kact doctor                      # Verify kact.kcl, Kiri socket, kubectl & ./k3s kubeconfig
build/kact up                          # Watch files, Kiri build/Live Update, deploy, TCP port-forward, serve_cmd & :10350 Web UI
build/kact up --arg port=8802          # Override `args { ... }` defaults from CLI
build/kact wait                        # Block until all (or one named) resources pass readiness probes / reach Ready
build/kact get                         # List UIResources (table or `-o json`)
build/kact describe web                # Inspect full resource JSON status
build/kact logs web -F                 # Stream logs from Control API
build/kact trigger web --force         # Manual trigger / full rebuild
build/kact args port=8804              # Hot-reload kact.kcl with updated arg overrides
build/kact disable web && build/kact enable web
build/kact shell web -c "ls -la /app"  # Exec directly inside running Kiri container
build/kact docker-prune                # Prune dangling images via Kiri
build/kact dump                        # Dump full JSON snapshot of session, resources & logs
build/kact ci --timeout 120            # One-shot CI convergence (exit 0 on Ready, 1 on error, 124 on timeout)
build/kact down                        # Gracefully stop session, serve_cmd procs, port-forwards & delete K8s manifests
```

### Verification Gates & Quantitative Proof Matrix

- `make lock audit test`: KBoot 4-layer DDD dependency audit (`src/domain/` zero I/O, **0 `.c`/`.h` files**, single `1.4 MiB` release binary linking only `libSystem.B.dylib` on macOS) + `test_kcl_domain` + `test_dev_engine` + original 147 GitHub Actions unit tests + 9/9 Python CLI regressions + `e2e_harness.py` (`dryrun` 9/9, `host` 6/6).
- `make e2e-k3s` (`tests/run_k3s_dev_e2e.sh`, log in `tests/e2e_k3s_runs.txt`): **14-stage × 3 consecutive isolated live runs = 42/42 PASS (0% flake)** against real pure-K `../k3s/build/k3s` (TLS 1.3), `kubectl v1.37.0`, and Kiri/container runtime:
  - Stages 1–7: Pure-K `./k3s` boot -> multi-file `kact.kcl` (`include` + `args` + `ignore` + multi-doc YAML + `serve_cmd` + DAG) -> `allow_k8s_contexts` security rejection -> `kact doctor` -> `kact up` + `kact wait` -> `:10350` Web Dashboard / `/healthz` / `v1alpha1` APIs / `get -o json` / `describe` / `dump` -> Pure-K TCP Port-Forward & live `serve_cmd` traffic.
  - Stages 8–14: Millisecond in-place Live Update (**210–407 ms**, same Pod, `kact shell` verified) -> ignored glob (`**/*_test.go`) 0 spurious builds -> `fall_back_on` (`Dockerfile`) full rebuild & rolling update -> remote `args` hot-reload, `trigger --force`, `logs`, `disable` (Port-Forward closed) -> `enable` (Port-Forward restored) -> `docker-prune` -> `kact ci` positive (`exit 0`) & negative (`exit 1`) -> `kact down` (**0 remaining pods, 0 orphan `k3s_*` containers, 0 lingering `serve_cmd` procs**).
- `make verify-dev` (`tests/verify_dev_tla.sh`, report in `specs/tla/dev_tlc_report.txt`) & `make verify`: **4 code-anchored TLA+ specs (15/15 invariants, 15/15 planted mutants killed, 0 escape hatches)** + **CBMC 6.11.0** bounded model check:

| Spec / Proof Target | Scope | Invariants | Exhaustive TLC (Base / +1) | Mutants Killed | Anchors & Frozen |
| --- | --- | --- | --- | --- | --- |
| `specs/tla/DevReconcileLoop.tla` | Dirty gen tracking, `fall_back_on`, Live Update vs full rebuild, disable | 4 | 73 / 141 distinct states (0 left, deadlock ON) | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ResourceDagAndDisable.tla` | Upstream/downstream DAG gating, disabled dep blocking, `kact ci` verdict | 3 | 20 / 20 distinct states (0 left, deadlock ON) | 3/3 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ControlPlaneCasAndCleanup.tla` | SQLite WAL command queue at-most-once, Port-Forward target validity, 0-orphan shutdown | 4 | 77 / 175 distinct states (0 left, deadlock ON) | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `verification/tla/Stage.tla` | GitHub Actions matrix scheduling & fail-fast cancellation | 4 | 9,712 / 175,155 distinct states | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| CBMC 6.11.0 (`src/crypto.k`) | Constant-time HMAC/signature comparison | 5 covers | All bounds verified | 1/1 (XOR mutant) | `VERIFIED` |

---

## 6-Arch Local Cross-Platform Build & Git QEMU VM-as-Code (`v0.5.0`)

Build macOS (`arm64`/`x64`), Linux (`arm64`/`x64`), and Windows (`arm64`/`x64`) installers directly from one Apple Silicon Mac with zero GitHub-hosted runner cost:

```sh
build/kact ui --port 10360                                     # Launch Zeron Build Console (6-arch matrix, live logs, VM cockpit, releases)
build/kact build --project kstudio --targets all --wait        # Wave-scheduled 6-arch build (32 GiB RAM guard)
build/kact vm init && build/kact vm up --all && build/kact vm diff   # Git-managed QEMU VMs (.kact/vms.kcl + .kact/vms.lock)
build/kact vm reset win11-x64-packager                         # <100ms Layer-2 overlay reset (detached cache preserved)
build/kact release verify --project kstudio --tag v0.3.32      # Stage 1–3 release gate before publishing update feeds
```

Documentation & architecture deep dives (also published on [GitHub Pages](https://kense-labs.github.io/kact/en/)):
- [Target Build Architecture](docs/local-build-architecture.md) · [Zeron Build Console UI](docs/local-build-ui.md) · [Git QEMU VM-as-Code](docs/vm-as-code.md)
- [QEMU Runner Lifecycle](docs/qemu-runner.md) · [Declarative Config & GHA](docs/local-build-config.md) · [Performance & KStudio Migration](docs/kstudio-migration.md)

---

## GitHub Actions Runner Mode

All original `kact` GitHub Actions commands (`push`, `pull_request`, `-l`, `-j`, `-W`, `-P`, `--validate`, `--watch`) remain 100% supported.

## Install a release

Download an archive and its matching `SHA256SUMS` from [Releases](https://github.com/kense-labs/kact/releases/latest). Choose `macos-arm64` for Apple silicon or `linux-x64` or `linux-arm64` for Linux. Linux x64 requires glibc 2.34+, Linux ARM64 requires glibc 2.38+, and macOS requires 13.3 or later. Run the following in the download directory, adjusting the first line to match the archive.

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

On Linux you can also use `sha256sum -c -`. Replace `build/kact` below with `$HOME/.local/bin/kact` when using this installation. Container jobs require a separate running Kiri service.

> **Bundled K3s Control Plane:** Every `kact v0.5.0` release archive bundles the standalone [`kense-labs/k3s` `v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7) binary right beside `kact` — giving you the unified **Dev | Cluster (K3s) | CI** ActivityBar Workbench on `http://127.0.0.1:10350/` out of the box (`make bundle` pulls & SHA-256 verifies `k3s` locally too).

## Build

Use a K compiler (`>= 0.8.3`, tested with K v0.8.3), a C toolchain and Make. Shared K dependencies are declared declaratively in `k.kcl` and locked in `k.lock` (`make lock audit`). Container jobs use [Kiri](https://github.com/kense-labs/kiri). Local shell jobs and `local_resource` dev stacks run without Kiri or Docker.

```sh
make
make site              # Build & link-check the static product & docs website -> build/site/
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

- Run `make verify-local-build` to run the 19/19 TLA+ local-build & VM-as-Code invariants (`VmLeaseAndBudget.tla`, `VmAsCodeCoW.tla`, `ReleaseTwoPhaseGate.tla`, `WaveSchedulerDag.tla`) and CBMC 6.11 bounded model checks (12/12 covers, 2/2 planted mutants killed).
- Run `make verify-dev` to run the 5-stage fail-closed TLA+ verification pipeline (`DevReconcileLoop.tla`, `ResourceDagAndDisable.tla`, `ControlPlaneCasAndCleanup.tla` — 18/18 invariants, 0 escape hatches; full report in [`specs/tla/dev_tlc_report.txt`](specs/tla/dev_tlc_report.txt)).
- Run `make verify` to check GitHub Actions matrix scheduling (`Stage.tla`) with TLC and the compiler-generated signature comparison (`src/crypto.k`) with CBMC. See the [verification report](verification/README.md) for details.

## Publishing

A manual run of the **Release** workflow builds and tests all three archives by default. To publish, update the version in `src/cli.k`, merge to `main`, then run the workflow on `main` with `publish` enabled. Pushing a matching `vX.Y.Z` tag also triggers publication. Once all three builds pass, the workflow uploads the archives and `SHA256SUMS` and publishes the release.

## License

kact is released under the [MIT License](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES) for the embedded schemas, adapted tests and workflow fixtures.
