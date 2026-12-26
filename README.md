# kact

English | [简体中文](README.zh-CN.md) · [Website & Docs](https://kense-labs.github.io/kact/en/) · [GitHub Actions](https://github.com/kense-labs/kact/actions/workflows/release.yml) · [Releases](https://github.com/kense-labs/kact/releases/latest)

**100% pure-K** native GPU workbench (`KGPUI 1.1.2`), local full-stack dev orchestrator, **6-architecture local cross-platform build system**, **Vagrant-style Git-managed VM-as-Code**, and **local GitHub Actions runner** in a single native binary (**0 HTML/JS/WebView in Dashboard, 0 OpenSSL**, built on **KBoot 4-Layer DDD**):

1. **Pure-K KGPUI Single Native Dashboard (`kact dev` / `kact diff` / `kact ui`)**: Native Metal/Vulkan GPU UI with 3-pillar switching (**Dev | Diff | Build**) across 14 unified views, JetBrains-style Split DiffCode (`kact diff`), 100k-line O(1) virtualized log streaming, Obsidian Dark & Studio Light themes, and a 5-primitive deterministic **Agent MCP** server (`kact mcp`: `describe`, `probe`, `dry_run`, `invoke`, `query`).
2. **Local & Kubernetes Dev Orchestrator (`kact dev` / `kact up`)**: Declarative `kact.kcl` (replacing Tilt) with pure-K **KRun CRI v1** runtime + native OCI builder, bundled [`k3s v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7), Live Update hot-sync, pure-K TCP Port-Forward, and `local_resource` `serve_cmd` + HTTP readiness probes.
3. **6-Architecture Local Cross-Platform Build, Git VM-as-Code & Local GHA Runner (`kact build` / `kact vm` / `kact push`)**: Build **macOS / Windows / Linux (ARM64 & x64)** under a TLA+/CBMC-verified 32 GiB RAM wave guard, version build VMs via `.kact/vms.kcl` + `.kact/vms.lock` with `<100ms` CoW reset, and run `.github/workflows/*.yml` locally with 3-stage SHA-256 release verification.

> **Looking for Pure-K iOS & Android Mobile Studio (`KMOB v2`) & Native Sideload Store?** Mobile development and sideloading live in the dedicated sibling project **`kmobile`** (`../kmobile`).

## Install

```sh
# One-line SHA-256 verified install (macOS arm64, Linux x64/arm64)
curl -fsSL https://raw.githubusercontent.com/kense-labs/kact/main/scripts/install.sh | sh

# Homebrew Tap
brew install kense-labs/tap/kact
```

## Unified Pure-K KGPUI Native Dashboard (`kact dev` · `kact diff` · `kact ui`)

`kact` ships **one single Pure-K KGPUI native GPU workbench** (Metal/Vulkan, zero WebView/HTML/JS) shared across every mode. Ctrl+C cleanly reaps the entire process tree with zero zombie processes.

Use the top-bar 3-pillar switcher (**Dev | Diff | Build**) or sidebar navigation to switch zero-reload across all 14 views — full interactive guide: [Unified KGPUI Tutorial (HTML)](docs/kact-tutorial.html) · [Dashboard Architecture](docs/local-build-ui.md).

```sh
kact dev                                 # Start local dev loop & open native KGPUI Dashboard
kact diff                                # Open native JetBrains-style Split DiffCode & Git Graph
kact ui                                  # Open 6-Arch Cross-Platform Build Overview
kact mcp --dir . --view dev              # Start 5-primitive deterministic Agent MCP server over stdio
```

### Dev Workspace & Dependency DAG (`kact dev`)

![KAct Dev Workspace — Pure-K KGPUI 3-pillar switcher & virtualized live logs](docs/screenshots/dev-logs.png)

![KAct Dev Workspace — Resource Dependency Topology DAG](docs/screenshots/dev-dag.png)

### DiffCode Local Git Review & Commit Graph (`kact diff`)

![KAct DiffCode — JetBrains-style Split Diff, hunk staging & commit panel](docs/screenshots/diff-split.png)

![KAct DiffCode — Multi-branch Git commit graph](docs/screenshots/diff-graph.png)

### 6-Arch Cross-Platform Build Center & Studio Light / Obsidian Dark Themes

![KAct Cross-Platform Build Center — 6-architecture matrix & 32 GiB RAM budget guard](docs/screenshots/builds.png)

![KAct Unified Dashboard — Studio Light Theme](docs/screenshots/dark-dev.png)

## Manage KStack environments

Set each platform management token in the indicated environment variable using your secret manager. Configure the management API origin without a path. Use HTTPS with an optional absolute `--ca-file` PEM path for a private CA. HTTP requires the loopback address 127.0.0.1.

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

The profile stores the origin, variable name and optional CA path under `$KACT_STACK_HOME` or `~/.config/kact/stacks`. A read uses `--context`, then `KACT_STACK_CONTEXT`, then the saved context. Writes require both matching options. Provide JSON files up to 1 MiB. The generic API command accepts paths relative to `/api/v1/`. Treat command output as sensitive. Use `context remove NAME` to forget a local profile and revoke the token separately on KStack.

## Dev Orchestrator (`kact.kcl` + `./k3s` / Local Stacks + Live Update)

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

# Option A: Kubernetes workload with millisecond Live Update & TCP Port-Forward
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
build/kact doctor                      # Verify kact.kcl, container socket, kubectl & ./k3s kubeconfig
build/kact dev                         # Start dev loop (or standalone workbench) & auto-open :10350 Unified Dashboard (`--no-open` disables)
build/kact up                          # Watch files, Live Update hot-sync, deploy, TCP port-forward, serve_cmd & :10350 Web UI
build/kact up --arg port=8802          # Override `args { ... }` defaults from CLI
build/kact wait                        # Block until all (or one named) resources pass readiness probes / reach Ready
build/kact get                         # List UIResources (table or `-o json`)
build/kact describe web                # Inspect full resource JSON status
build/kact logs web -F                 # Stream logs from Control API
build/kact trigger web --force         # Manual trigger / full rebuild
build/kact args port=8804              # Hot-reload kact.kcl with updated arg overrides
build/kact disable web && build/kact enable web
build/kact shell web -c "ls -la /app"  # Exec directly inside running container
build/kact docker-prune                # Prune dangling images via local container runtime
build/kact dump                        # Dump full JSON snapshot of session, resources & logs
build/kact ci --timeout 120            # One-shot CI convergence (exit 0 on Ready, 1 on error, 124 on timeout)
build/kact down                        # Gracefully stop session, serve_cmd procs, port-forwards & delete K8s manifests
```

### Verification Gates & Quantitative Proof Matrix

- `make lock audit test`: KBoot 4-layer DDD dependency audit (`src/domain/` zero I/O, **0 `.c`/`.h` files**, single `1.4 MiB` release binary linking only `libSystem.B.dylib` on macOS) + `test_kcl_domain` + `test_dev_engine` + original 147 GitHub Actions unit tests + 9/9 Python CLI regressions + `e2e_harness.py` (`dryrun` 9/9, `host` 6/6).
- `make e2e-k3s` (`tests/run_k3s_dev_e2e.sh`, log in `tests/e2e_k3s_runs.txt`): **14-stage × 3 consecutive isolated live runs = 42/42 PASS (0% flake)** against real pure-K `../k3s/build/k3s` (TLS 1.3), `kubectl v1.37.0`, and the local container runtime:
  - Stages 1–7: Pure-K `./k3s` boot -> multi-file `kact.kcl` (`include` + `args` + `ignore` + multi-doc YAML + `serve_cmd` + DAG) -> `allow_k8s_contexts` security rejection -> `kact doctor` -> `kact up` + `kact wait` -> `:10350` Web Dashboard / `/healthz` / `v1alpha1` APIs / `get -o json` / `describe` / `dump` -> Pure-K TCP Port-Forward & live `serve_cmd` traffic.
  - Stages 8–14: Millisecond in-place Live Update (**210–407 ms**, same Pod, `kact shell` verified) -> ignored glob (`**/*_test.go`) 0 spurious builds -> `fall_back_on` (`Dockerfile`) full rebuild & rolling update -> remote `args` hot-reload, `trigger --force`, `logs`, `disable` (Port-Forward closed) -> `enable` (Port-Forward restored) -> `docker-prune` -> `kact ci` positive (`exit 0`) & negative (`exit 1`) -> `kact down` (**0 remaining pods, 0 orphan `k3s_*` containers, 0 lingering `serve_cmd` procs**).
- `make verify-dev` (`tests/verify_dev_tla.sh`, report in `specs/tla/dev_tlc_report.txt`) & `make verify`: **4 code-anchored TLA+ specs (15/15 invariants, 15/15 planted mutants killed, 0 escape hatches)** + **CBMC 6.11.0** bounded model check:

| Spec / Proof Target | Scope | Invariants | Exhaustive TLC (Base / +1) | Mutants Killed | Anchors & Frozen |
| --- | --- | --- | --- | --- | --- |
| `specs/tla/DevReconcileLoop.tla` | Dirty gen tracking, `fall_back_on`, Live Update vs full rebuild, disable | 4 | 73 / 141 distinct states (0 left, deadlock ON) | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ResourceDagAndDisable.tla` | Upstream/downstream DAG gating, disabled dep blocking, `kact ci` verdict | 3 | 20 / 20 distinct states (0 left, deadlock ON) | 3/3 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ControlPlaneCasAndCleanup.tla` | SQLite WAL command queue at-most-once, Port-Forward target validity, 0-orphan shutdown | 4 | 77 / 175 distinct states (0 left, deadlock ON) | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/VmLeaseAndBudget.tla` | 32 GiB guest RAM cap (`<=13 GiB`), `<=2` parallel VMs, 0 orphan `swtpm`/PID, `ejectSafe` | 5 | 346+ distinct states (0 left, deadlock ON) | 5/5 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/ReleaseTwoPhaseGate.tla` | 3-stage release barrier: no update feed before 6-arch binary & notarization verification | 4 | Exhaustive base/+1 (0 left, deadlock ON) | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/WaveSchedulerDag.tla` | Cross-compile DAG dependency order, wave concurrency cap, upstream failure propagation | 4 | Exhaustive base/+1 (0 left, deadlock ON) | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| `specs/tla/VmAsCodeCoW.tla` | Lease-guarded L2 reset, RO L0/L1 CoW chain, cache preservation, Windows 403 export block | 6 | Exhaustive base/+1 (0 left, deadlock ON) | 6/6 | `ANCHORS OK` / `FROZEN OK` |
| `verification/tla/Stage.tla` | GitHub Actions matrix scheduling & fail-fast cancellation | 4 | 9,712 / 175,155 distinct states | 4/4 | `ANCHORS OK` / `FROZEN OK` |
| CBMC 6.11.0 (`crypto.k`, `resource_budget_ctx.k`, `vm_spec_ctx.k`) | Constant-time HMAC/sig compare + 32 GiB RAM guard + Windows 403 export compliance | 17 covers / 11 rules | All bounds verified | 3/3 mutants caught | `VERIFIED` |

---

## 6-Arch Local Cross-Platform Build & Git VM-as-Code (`v0.6.0`)

Build macOS (`arm64`/`x64`), Linux (`arm64`/`x64`), and Windows (`arm64`/`x64`) installers directly from one Apple Silicon Mac with zero GitHub-hosted runner cost:

```sh
build/kact ui --port 10360                                       # Launch @kense/ui Web Build Console (6-arch matrix, live DAG/logs, VM cockpit, releases)
build/kact env probe --profile tauri-cross                       # Detect rustup vs Homebrew PATH conflicts, cargo-xwin, LLVM, makensis & xwin cache
build/kact build --project kstudio --targets all --wait          # Wave-scheduled 6-arch build (pressure-aware 32 GiB RAM guard)
build/kact vm init && build/kact vm up && build/kact vm diff     # Auto-download & SHA-256 verify cloudimg (mirrors supported), generate SSH key/seed.iso & 3-layer CoW
build/kact vm start dev-lin --ram 2048 --wait                    # Pressure-aware start with optional --ram override & QMP+SSH+cloud-init readiness wait
build/kact vm ssh dev-lin "uname -a" && build/kact vm cp a dev-lin:/tmp/  # Zero-config SSH & bidirectional SCP (no manual port lookup)
build/kact vm logs dev-lin --tail 120                            # Tail serial console.log
build/kact vm reset win11-x64-packager                           # <100ms Layer-2 overlay reset (detached cache preserved)
build/kact vm rm dev-lin --purge && build/kact vm gc --dry-run   # Remove VM & reclaim orphan L0/L1 templates (runtime ram_mb/vcpus edits never orphan templates)
build/kact vm init-windows win11-x64 --iso ~/Win11_24H2.iso      # Compliance-gated Windows 11 wizard (swtpm/EDK2 probe, virtio-win.iso, OpenSSH+WebView2 autounattend)
build/kact vm verify-win-pe ./dist/app-setup-x64.exe             # Tier-1 PE pre-check (7z unpack + llvm-readobj zero vcruntime140.dll + optional Wine smoke)
build/kact release verify --project kstudio --tag v0.3.32        # Stage 1–3 release gate before publishing update feeds
```

Documentation & architecture deep dives (also published on [GitHub Pages](https://kense-labs.github.io/kact/en/)):
- [Target Build Architecture](docs/local-build-architecture.md) · [Web Build Console UI](docs/local-build-ui.md) · [Git VM-as-Code](docs/vm-as-code.md)
- [VM Runner Lifecycle](docs/vm-runner.md) · [Declarative Config & GHA](docs/local-build-config.md) · [Performance & KStudio Migration](docs/kstudio-migration.md)

---

## GitHub Actions Runner Mode

All original `kact` GitHub Actions commands (`push`, `pull_request`, `-l`, `-j`, `-W`, `-P`, `--validate`, `--watch`) remain 100% supported.

## Install a release

Download an archive and its matching `SHA256SUMS` from [Releases](https://github.com/kense-labs/kact/releases/latest). Choose `macos-arm64` for Apple silicon or `linux-x64` or `linux-arm64` for Linux. Linux x64 requires glibc 2.34+, Linux ARM64 requires glibc 2.38+, and macOS requires 13.3 or later. Run the following in the download directory, adjusting the first line to match the archive.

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

On Linux you can also use `sha256sum -c -`. Replace `build/kact` below with `$HOME/.local/bin/kact` when using this installation. Container jobs require a running local OCI container runtime.

> **Bundled K3s Control Plane:** Every `kact v0.7.2` release archive bundles the standalone [`kense-labs/k3s` `v1.37.7`](https://github.com/kense-labs/k3s/releases/tag/v1.37.7) binary right beside `kact` — giving you the unified **Dev | DiffCode | Build & K3s** Dashboard on `http://127.0.0.1:10350/` out of the box (`make bundle` pulls & SHA-256 verifies `k3s` locally too).

## Build

Use a K compiler (`>= 0.9.3`, tested with K v0.9.3), a C toolchain and Make. Shared K dependencies are declared declaratively in `k.kcl` and locked in `k.lock` (`make lock audit`). Local shell jobs and `local_resource` dev stacks run without any external container daemon.

```sh
make
make site              # Build & link-check the static product & docs website -> build/site/
build/kact --help
```

## Container Runtime

Start your local container runtime and run `build/kact --bug-report` to see the detected endpoint and runtime version. Pass `--container-daemon-socket PATH` to point `kact` at a custom Unix socket, or `-` to disable mounting the socket into jobs.

Existing workflows can keep `docker://`, `runs.using: docker`, Dockerfiles and registry credentials in `~/.docker/config.json`. With `--pull=false`, local Unix builds use the local build context directly and fall back to the tar-based build API when forced refresh is requested.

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

Only execute workflows and actions you trust. Host jobs execute directly on your machine. Container jobs can access the container runtime through the compatibility socket at `/var/run/docker.sock` by default. To disable that mount and restrict workflow container options, pass `--container-daemon-socket=- --container-options-policy=restrict`.

kact loads `.env`, `.secrets`, `.vars` and `.input` from the project. CLI values override file entries. Use `-s NAME` to read a secret from your environment. For real runs kact can use the signed-in GitHub CLI token when no `GITHUB_TOKEN` secret was supplied. Pass `-s GITHUB_TOKEN=` to disable that fallback. Log masking cannot prevent a workflow from reading credentials.

The default actor is `kact`. When Git metadata and `GITHUB_REPOSITORY` are unavailable, the repository defaults to `kense-labs/kact`.

User options come from `$XDG_CONFIG_HOME/act/actrc` (default `~/.config/act/actrc`) and `~/.actrc`. The invocation directory's `.actrc` accepts a limited set of options unless explicitly trusted. CLI flags have final precedence.

## Tests

`make test` runs local K tests, loopback artifact and cache server tests, and Python CLI regressions. It needs Git, Python 3 and a POSIX shell. For the container integration suite, pull the base images once and run:

```sh
make integration
```

The integration target covers CLI, planning, dry runs, host jobs, container jobs, parallel workflow and matrix cases. Additional cases under `tests/e2e_harness.py` can require other images, network access and external actions. Compatibility with every hosted runner feature is unverified.

## Formal verification

- Run `make verify-native` (`k v0.9.3 --solver builtin`) to verify all **9 pure-K domain modules / 141 SMT obligations** (`git_diff_ctx`, `krun_dockerfile_ctx`, `resource_budget_ctx`, `vm_fsm_ctx`, `release_policy_ctx`, `dashboard_nav_ctx`, `agent_session_ctx`, `gate_plan_ctx`, `split_diff_ctx` — `0` counterexamples, `0` vacuous, `0` unknown).
- Run `make verify-agent` to verify the 2 KGPUI / Agent MCP TLA+ specs (`AgentSessionProtocol.tla`, `KgpuiDashboardStateMachine.tla` — **11/11 invariants**, base + `+1` scaled, **5/5 planted mutants killed**).
- Run `make verify-local-build` to run the 19/19 TLA+ local-build & VM-as-Code invariants (`VmLeaseAndBudget.tla`, `VmAsCodeCoW.tla`, `ReleaseTwoPhaseGate.tla`, `WaveSchedulerDag.tla`) and CBMC 6.11 bounded model checks (12/12 covers, 2/2 planted mutants killed).
- Run `make verify-dev` to run the 5-stage fail-closed TLA+ verification pipeline (`DevReconcileLoop.tla`, `ResourceDagAndDisable.tla`, `ControlPlaneCasAndCleanup.tla` — 18/18 invariants, 0 escape hatches; full report in [`specs/tla/dev_tlc_report.txt`](specs/tla/dev_tlc_report.txt)).
- Run `make verify` to check GitHub Actions matrix scheduling (`Stage.tla`) with TLC and the compiler-generated signature comparison (`src/crypto.k`) with CBMC. See the [verification report](verification/README.md) for details.

## Publishing

A manual run of the **Release** workflow builds and tests all three archives by default. To publish, update the version in `src/cli.k`, merge to `main`, then run the workflow on `main` with `publish` enabled. Pushing a matching `vX.Y.Z` tag also triggers publication. Once all three builds pass, the workflow uploads the archives and `SHA256SUMS` and publishes the release.

## License

kact is released under the [MIT License](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES) for the embedded schemas, adapted tests and workflow fixtures.
