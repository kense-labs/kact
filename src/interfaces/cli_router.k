// Interfaces Layer: Unified Dual-Mode CLI Router powered by declarative `kcli`
// - Declarative compile-time `@kcli::Command` subcommands for KCL dev orchestration & control plane:
//     up, ci, down, trigger, logs, get, describe, enable, disable, wait, shell, args, docker-prune, doctor, dump
//     + built-in `help`, `completion bash|zsh|fish`, and `__complete`
// - 100% transparent backward compatibility for GitHub Actions invocations
//     (`kact push`, `kact -l`, `kact -W ...`, `kact --validate`, `kact --list-options`, `kact --man-page`, etc.)

namespace cli_router;

import std;
import os;
import kboot_ddd;
import kboot_orm;
import kcli;
import src.cli;
import src.krun_rt;
import src.domain.workspace_ctx;
import src.domain.dashboard_nav_ctx;
import src.presentation.dashboard_model;
import src.application.agent_runtime_service;
import src.application.gate_service;
import .kgpui_dashboard;
import .ktui_dashboard;
import .agent_mcp;
import src.infrastructure.kcl_loader;
import src.infrastructure.state_store;
import src.infrastructure.build_store;
import src.infrastructure.vm_runtime;
import src.infrastructure.vm_iac;
import src.infrastructure.env_manager;
import src.infrastructure.github_release;
import src.infrastructure.git_diff;
import src.infrastructure.executor;
import src.infrastructure.krun_builder;
import src.infrastructure.k8s_adapter;
import src.infrastructure.process_guard;
import src.infrastructure.mobile_studio_bridge;
import src.application.dev_engine_service;
import src.application.actions_service;
import src.application.build_orchestrator;
import .control_api;
import .remote_client;
import .stack_cli;
import .cloud_deploy_api;
import .hypervisor_cli;
import .mobile_cli;
import .simulator_sample;
import .unified_mcp_gateway;
import src.application.fleet.fleet_service;
import src.application.test_loop.ai_dev_test_loop_service;
import src.domain.fleet.unified_device;

// Shared option structs registered per subcommand scope (no flag leakage across unrelated commands).
struct DevWorkspaceFlags {
    @kcli::Flag("file", "Path to kact.kcl file")
    @kcli::Short('f')
    @kcli::ValueName("PATH")
    file: u8[..255] = "",

    @kcli::Flag("dir", "Workspace working directory")
    @kcli::Short('C')
    @kcli::ValueName("DIR")
    dir: u8[..255] = ".",

    @kcli::Flag("host", "Control API bind/connect host")
    @kcli::ValueName("HOST")
    @kcli::Env("KACT_HOST")
    host: u8[..63] = "127.0.0.1",

    @kcli::Flag("port", "Control API & Web Dashboard port")
    @kcli::ValueName("PORT")
    @kcli::Env("KACT_PORT")
    port: i32 = 10350,

    @kcli::Flag("krun-socket", "KRun CRI v1 Unix socket override")
    @kcli::ValueName("PATH")
    @kcli::Env("KRUN_SOCKET")
    krun_socket: u8[..255] = "",
}

struct DevConnFlags {
    @kcli::Flag("host", "Control API connect host")
    @kcli::ValueName("HOST")
    @kcli::Env("KACT_HOST")
    host: u8[..63] = "127.0.0.1",

    @kcli::Flag("port", "Control API & Web Dashboard port")
    @kcli::ValueName("PORT")
    @kcli::Env("KACT_PORT")
    port: i32 = 10350,
}

struct DevRuntimeFlags {
    @kcli::Flag("krun-socket", "KRun CRI v1 Unix socket override")
    @kcli::ValueName("PATH")
    @kcli::Env("KRUN_SOCKET")
    krun_socket: u8[..255] = "",
}

@kcli::Command("up", "Start continuous KCL dev loop with file watch, KRun Live Update, PortForward & :10350 Web UI.")
struct UpArgs {
    @kcli::Flag("no-stream", "Disable colored stdout log streaming")
    no_stream: bool = false,

    @kcli::Flag("poll-ms", "File watch & reconciler poll interval (ms)")
    @kcli::ValueName("MS")
    poll_ms: i32 = 300,

    @kcli::Flag("arg", "KCL arg overrides (key=val,key2=val2)")
    @kcli::ValueName("KV")
    arg: u8[..255] = "",
}

@kcli::Command("ci", "Build & deploy kact.kcl resources once until all Ready (or fail/timeout).")
struct CiArgs {
    @kcli::Flag("no-stream", "Disable colored stdout log streaming")
    no_stream: bool = false,

    @kcli::Flag("timeout", "Timeout in seconds")
    @kcli::ValueName("SEC")
    timeout: i32 = 0,

    @kcli::Flag("poll-ms", "File watch & reconciler poll interval (ms)")
    @kcli::ValueName("MS")
    poll_ms: i32 = 300,

    @kcli::Flag("arg", "KCL arg overrides (key=val,key2=val2)")
    @kcli::ValueName("KV")
    arg: u8[..255] = "",
}

@kcli::Command("down", "Stop dev session and delete Kubernetes resources declared in kact.kcl.")
struct DownArgs {
    @kcli::Flag("arg", "KCL arg overrides (key=val,key2=val2)")
    @kcli::ValueName("KV")
    arg: u8[..255] = "",
}

@kcli::Command("trigger", "Trigger an immediate update or full rebuild (--force) for a resource.")
struct TriggerArgs {
    @kcli::Positional("RESOURCE", "Resource name to trigger")
    @kcli::Required
    resource: u8[..127] = "",

    @kcli::Flag("force", "Force full rebuild on trigger")
    force: bool = false,
}

@kcli::Command("logs", "Fetch or follow (-F) logs from the running kact dev session.")
struct LogsArgs {
    @kcli::Positional("RESOURCE", "Optional resource name filter")
    resource: u8[..127] = "",

    @kcli::Flag("follow", "Follow live log stream")
    @kcli::Short('F')
    follow: bool = false,
}

@kcli::Command("get", "List UIResources or UISessions (table or -o json).")
struct GetArgs {
    @kcli::Positional("KIND", "Resource kind (uiresources | uisessions)")
    kind: u8[..63] = "",

    @kcli::Positional("NAME", "Optional resource name")
    name: u8[..127] = "",

    @kcli::Flag("output", "Output format")
    @kcli::Short('o')
    @kcli::ValueName("FMT")
    @kcli::Choices("table|json")
    output: u8[..15] = "table",
}

@kcli::Command("describe", "Show full JSON status for a resource.")
struct DescribeArgs {
    @kcli::Positional("TARGET", "Resource kind or name")
    target: u8[..127] = "",

    @kcli::Positional("NAME", "Resource name when kind is given first")
    name: u8[..127] = "",
}

@kcli::Command("enable", "Re-enable a disabled resource in the running session.")
struct EnableArgs {
    @kcli::Positional("RESOURCE", "Resource name to enable")
    @kcli::Required
    resource: u8[..127] = "",
}

@kcli::Command("disable", "Disable a resource and clean up its live workload & port-forwards.")
struct DisableArgs {
    @kcli::Positional("RESOURCE", "Resource name to disable")
    @kcli::Required
    resource: u8[..127] = "",
}

@kcli::Command("wait", "Wait until all (or one named) resources reach Ready.")
struct WaitArgs {
    @kcli::Positional("RESOURCE", "Optional resource name to wait for")
    resource: u8[..127] = "",

    @kcli::Flag("timeout", "Timeout in seconds (default 120)")
    @kcli::ValueName("SEC")
    timeout: i32 = 0,
}

@kcli::Command("shell", "Execute a command inside a running resource's KRun container.")
struct ShellArgs {
    @kcli::Positional("RESOURCE", "Target resource name")
    resource: u8[..127] = "",

    @kcli::Flag("cmd", "Command to execute inside container")
    @kcli::Short('c')
    @kcli::ValueName("CMD")
    cmd: u8[..255] = "",
}

@kcli::Command("args", "Hot-reload kact.kcl with new arg overrides (key=val ...).")
struct ArgsCmd {
    @kcli::Positional("KV", "KCL key=val pairs")
    @kcli::Variadic
    kv: u8[..127] = "",
}

@kcli::Command("docker-prune", "Prune dangling images from KRun CRI runtime.")
struct DockerPruneArgs {
    @kcli::Skip
    _unused: bool = false,
}

@kcli::Command("doctor", "Inspect kact.kcl, KRun CRI socket, kubectl, and local K3s readiness.")
struct DoctorArgs {
    @kcli::Flag("arg", "KCL arg overrides (key=val,key2=val2)")
    @kcli::ValueName("KV")
    arg: u8[..255] = "",
}

@kcli::Command("dump", "Dump full JSON snapshot of session, resources, and logs.")
struct DumpArgs {
    @kcli::Skip
    _unused: bool = false,
}

@kcli::Command("stack", "Manage KStack environments, compute, deployments and services. See kact stack --help.")
struct StackArgs {
    @kcli::Skip
    _unused: bool = false,
}

@kcli::Command("runner", "Connect this host to a KHub cloud runner pool (`kact runner connect ...`).")
struct RunnerArgs {
    @kcli::Positional("ACTION", "Runner action (connect)")
    action: u8[..31] = "connect",

    @kcli::Flag("server", "KHub server URL (e.g. http://127.0.0.1:8090)")
    @kcli::ValueName("URL")
    @kcli::Env("KHUB_SERVER")
    server: u8[..255] = "http://127.0.0.1:8090",

    @kcli::Flag("org", "Target KHub organization slug")
    @kcli::ValueName("ORG")
    @kcli::Env("KHUB_ORG")
    org: u8[..63] = "kense",

    @kcli::Flag("token", "KHub PAT token (khb_...)")
    @kcli::ValueName("TOKEN")
    @kcli::Env("KHUB_TOKEN")
    token: u8[..255] = "khb_local_dev_token",

    @kcli::Flag("name", "Runner display name")
    @kcli::ValueName("NAME")
    name: u8[..63] = "local-kact-runner",

    @kcli::Flag("labels", "Comma-separated runner capability labels")
    @kcli::ValueName("CSV")
    labels: u8[..127] = "self-hosted,linux",

    @kcli::Flag("once", "Claim and execute at most one job then exit")
    once: bool = false,
}

@kcli::Command("ui", "Start the persistent Local Cross-Platform Build Control Plane & Web Console (:10350).")
struct UiArgs {
    @kcli::Flag("host", "Bind host")
    @kcli::ValueName("HOST")
    @kcli::Env("KACT_HOST")
    host: u8[..63] = "127.0.0.1",

    @kcli::Flag("port", "Bind port")
    @kcli::ValueName("PORT")
    @kcli::Env("KACT_PORT")
    port: i32 = 10350,

    @kcli::Flag("dir", "Default project workspace directory")
    @kcli::Short('C')
    @kcli::ValueName("DIR")
    dir: u8[..255] = ".",
}

@kcli::Command("build", "Trigger or resume a cross-platform 6-architecture local build with 32 GiB RAM budget guard.")
struct BuildArgs {
    @kcli::Flag("project", "Project name (e.g. kstudio, kcode, kact)")
    project: u8[..63] = "kstudio",

    @kcli::Flag("release-version", "Target release version")
    version: u8[..31] = "0.0.0-dev",

    @kcli::Flag("ref", "Git branch, tag, or commit")
    git_ref: u8[..127] = "HEAD",

    @kcli::Flag("mode", "Build mode")
    @kcli::Choices("candidate|signed|release")
    mode: u8[..15] = "candidate",

    @kcli::Flag("targets", "Comma-separated target architectures")
    targets: u8[..127] = "darwin-arm64,darwin-x64,win32-arm64,win32-x64,linux-arm64,linux-x64",

    @kcli::Flag("concurrency", "Max concurrent KVMM MicroVMs (clamped by 32 GiB host budget)")
    concurrency: i32 = 2,

    @kcli::Flag("dir", "Project root directory")
    @kcli::Short('C')
    dir: u8[..255] = ".",

    @kcli::Flag("dry-run", "Run DAG planning & host-verified dry-run without booting heavy VMs")
    dry_run: bool = false,

    @kcli::Flag("retry", "Retry/resume failed jobs of an existing run ID")
    retry_id: i64 = 0,

    @kcli::Flag("wait", "Wait until the build run finishes")
    wait: bool = false,
}

@kcli::Command("vm", "Manage Pure-K KVMM MicroVMs, Knix sandboxes, Vsock Exec/CP, Live Snapshots, Migration & Git VM-as-Code (`kact vm <subcmd> --help`).")
struct VmArgs {
    @kcli::Positional("ACTION", "VM subcommand (run `kact vm --help` or `kact vm <subcmd> --help`)")
    action: u8[..31] = "list",

    @kcli::Positional("NAME", "VM name, artifact path, vm_root, or box path")
    target: u8[..255] = "",

    @kcli::Flag("snap", "Snapshot name for snapshot/restore")
    snap: u8[..63] = "clean-base",

    @kcli::Flag("force", "Force stop/rm even with active leases")
    force: bool = false,

    @kcli::Flag("dir", "Project workspace directory containing .kact/vms.kcl")
    dir: u8[..255] = ".",

    @kcli::Flag("vm-root", "Override local KVMM VM storage root directory")
    vm_root: u8[..255] = "",

    @kcli::Flag("out", "Output archive path for box-export")
    out_file: u8[..255] = "",

    @kcli::Flag("write", "Write generated .kact/vms.kcl to disk for export-spec")
    write_disk: bool = false,

    @kcli::Flag("dry-run", "Converge CoW layers, check GC, or preflight without heavy downloads/boot")
    dry_run: bool = false,
}

@kcli::Command("env", "Probe local host build toolchains and cross-compile guardrails (`--profile rust-cross|tauri-cross`).")
struct EnvArgs {
    @kcli::Positional("ACTION", "Action (probe)")
    action: u8[..31] = "probe",

    @kcli::Flag("profile", "Toolchain probe profile")
    @kcli::ValueName("PROFILE")
    @kcli::Choices("default|rust-cross|tauri-cross")
    profile: u8[..31] = "default",
}

@kcli::Command("release", "Verify 6-architecture release completeness and two-phase publish safety gate.")
struct ReleaseArgs {
    @kcli::Positional("ACTION", "Action (verify | probe | stage)")
    action: u8[..31] = "verify",

    @kcli::Flag("project", "Project name")
    project: u8[..63] = "kstudio",

    @kcli::Flag("repo", "GitHub repo (owner/name)")
    repo: u8[..127] = "kense-labs/kstudio",

    @kcli::Flag("tag", "Release tag (e.g. v0.3.32)")
    tag: u8[..63] = "v0.3.32",

    @kcli::Flag("commit", "Expected Git commit SHA")
    commit: u8[..63] = "",

    @kcli::Flag("stage-dir", "Staging directory for SHA256SUMS and update feeds")
    stage_dir: u8[..255] = "/tmp/kact-release-stage",
}

@kcli::Command("diff", "Inspect local Git project changes (DiffCode-style viewer & CLI summary). See kact diff --help.")
struct DiffArgs {
    @kcli::Skip
    _unused: bool = false,
}

struct DevCommandIds {
    up: i64 = -1,
    ci: i64 = -1,
    down: i64 = -1,
    trigger: i64 = -1,
    logs: i64 = -1,
    get: i64 = -1,
    describe: i64 = -1,
    enable: i64 = -1,
    disable: i64 = -1,
    wait: i64 = -1,
    shell: i64 = -1,
    args_cmd: i64 = -1,
    docker_prune: i64 = -1,
    doctor: i64 = -1,
    dump: i64 = -1,
    runner: i64 = -1,
    ui: i64 = -1,
    build: i64 = -1,
    vm: i64 = -1,
    env_cmd: i64 = -1,
    release: i64 = -1,
    diff: i64 = -1,
}

fn build_kact_app(app: kcli::AppSpec&, ids: DevCommandIds&) {
    cli::register_actions_root(app);
    let _ = kcli::ensure_command_path(app, "dev",
        "Start dev mode (kact.kcl KRun/K3s live dev loop, or standalone unified Dev Workbench).",
        "", "  kact dev --port 10350  |  kact dev -f kact.kcl", 0, false);
    ids.up = kcli::register_command<UpArgs>(app, "", "  kact up -f kact.kcl --port 10350");
    kcli::register_fields_of<DevWorkspaceFlags>(app, ids.up, false);

    ids.ci = kcli::register_command<CiArgs>(app, "", "  kact ci -f kact.kcl --timeout 120");
    kcli::register_fields_of<DevWorkspaceFlags>(app, ids.ci, false);

    ids.down = kcli::register_command<DownArgs>(app);
    kcli::register_fields_of<DevWorkspaceFlags>(app, ids.down, false);

    ids.trigger = kcli::register_command<TriggerArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.trigger, false);

    ids.logs = kcli::register_command<LogsArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.logs, false);

    ids.get = kcli::register_command<GetArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.get, false);

    ids.describe = kcli::register_command<DescribeArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.describe, false);

    ids.enable = kcli::register_command<EnableArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.enable, false);

    ids.disable = kcli::register_command<DisableArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.disable, false);

    ids.wait = kcli::register_command<WaitArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.wait, false);

    ids.shell = kcli::register_command<ShellArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.shell, false);
    kcli::register_fields_of<DevRuntimeFlags>(app, ids.shell, false);

    ids.args_cmd = kcli::register_command<ArgsCmd>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.args_cmd, false);

    ids.docker_prune = kcli::register_command<DockerPruneArgs>(app);
    kcli::register_fields_of<DevRuntimeFlags>(app, ids.docker_prune, false);

    ids.doctor = kcli::register_command<DoctorArgs>(app);
    kcli::register_fields_of<DevWorkspaceFlags>(app, ids.doctor, false);

    ids.dump = kcli::register_command<DumpArgs>(app);
    kcli::register_fields_of<DevConnFlags>(app, ids.dump, false);

    let _ = kcli::register_command<StackArgs>(app, "", "  kact stack --help");
    ids.runner = kcli::register_command<RunnerArgs>(app, "", "  kact runner connect --server http://127.0.0.1:8090 --org kense --token khb_local_dev_token --labels self-hosted,linux");
    ids.ui = kcli::register_command<UiArgs>(app, "", "  kact ui --port 10350");
    ids.build = kcli::register_command<BuildArgs>(app, "", "  kact build --project kstudio --release-version 0.3.33 --dry-run --wait");
    ids.vm = kcli::register_command<VmArgs>(app, "", "  kact vm up  |  kact vm start <name> --wait  |  kact vm ssh <name>");
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "wait", kind: kcli::KIND_SWITCH, summary: "Wait for KVMM Vsock / SSH readiness on `vm start`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "timeout", kind: kcli::KIND_INTEGER, value_name: "SEC", summary: "Readiness wait timeout in seconds (default 180)", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "ram", kind: kcli::KIND_TEXT, value_name: "MB|auto", summary: "RAM in MiB (or `auto` to fit current host headroom)", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "purge", kind: kcli::KIND_SWITCH, summary: "Delete VM directory on `vm rm`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "tail", kind: kcli::KIND_INTEGER, value_name: "LINES", summary: "Trailing lines for `vm logs` (default 120)", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "user", kind: kcli::KIND_TEXT, value_name: "USER", summary: "Override SSH username for `vm ssh` / `vm cp`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "iso", kind: kcli::KIND_TEXT, value_name: "PATH", summary: "Path to user-supplied licensed Windows ISO for `vm init-windows`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "vm", kind: kcli::KIND_TEXT, value_name: "NAME", summary: "Running Linux x64 VM name for `vm verify-win-pe`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "cli-cmd", kind: kcli::KIND_TEXT, value_name: "CMD", summary: "Optional Wine CLI/ACP command for `vm verify-win-pe`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "os", kind: kcli::KIND_TEXT, value_name: "OS", summary: "Guest OS for `vm create` (linux|windows, default linux)", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "arch", kind: kcli::KIND_TEXT, value_name: "ARCH", summary: "Guest arch for `vm create` (arm64|x64, default arm64)", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "backend", kind: kcli::KIND_TEXT, value_name: "BACKEND", summary: "VM backend (auto|kvmm|knix|ssh-remote)", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "base", kind: kcli::KIND_TEXT, value_name: "IMG", summary: "Base cloud image (.img/.qcow2/.raw) for `vm create`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "vcpus", kind: kcli::KIND_INTEGER, value_name: "N", summary: "vCPU count (1..8) for `vm create`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "disk-gb", kind: kcli::KIND_INTEGER, value_name: "GB", summary: "Disk size in GiB for `vm create`", .. });
    let _ = kcli::app_add_flag(app, kcli::FlagSpec { command: ids.vm, name: "labels", kind: kcli::KIND_TEXT, value_name: "CSV", summary: "Comma-separated runner labels for `vm create`", .. });
    ids.env_cmd = kcli::register_command<EnvArgs>(app, "", "  kact env probe");
    ids.release = kcli::register_command<ReleaseArgs>(app, "", "  kact release probe --repo kense-labs/kstudio --tag v0.3.32");
    ids.diff = kcli::register_command<DiffArgs>(app, "", "  kact diff . --stat  |  kact diff /path/to/repo --port 10350");
}

fn is_kcli_routed_first_arg(s: const u8[:]) -> bool {
    return s == "dev" || s == "up" || s == "ci" || s == "down" || s == "trigger" ||
           s == "logs" || s == "get" || s == "describe" || s == "enable" ||
           s == "disable" || s == "wait" || s == "shell" || s == "args" ||
           s == "docker-prune" || s == "doctor" || s == "dump" || s == "runner" ||
           s == "ui" || s == "build" || s == "vm" || s == "env" || s == "release" ||
           s == "diff" || s == "completion" || s == "help" || s == "__complete";
}

fn build_opts(ws_f: const DevWorkspaceFlags&, mode: const u8[:], stream: bool,
              poll_ms: i32, timeout_sec: i32, arg_raw: const u8[:]) -> dev_engine_service::EngineOptions {
    var opts = dev_engine_service::EngineOptions {
        kcl_file: kboot_ddd::clip(ws_f.file[..], 255),
        work_dir: kboot_ddd::clip(ws_f.dir[..], 255),
        krun_socket: kboot_ddd::clip(ws_f.krun_socket[..], 255),
        host: kboot_ddd::clip(ws_f.host[..], 63),
        port: ws_f.port,
        mode: kboot_ddd::clip(mode, 15),
        stream: stream,
        poll_ms: poll_ms,
        timeout_sec: timeout_sec,
        ..
    };
    if arg_raw.len > 0 {
        dev_engine_service::parse_kv_args_str(arg_raw, opts.arg_keys, opts.arg_vals);
    }
    return opts;
}

fn run_up_or_ci(opts: const dev_engine_service::EngineOptions&) -> i32 {
    install_cancel_handlers();

    var kcl_path: u8[>..] = [];
    if !kcl_loader::resolve_kcl_path(opts.kcl_file[..], opts.work_dir[..], kcl_path) {
        write_stderr("kact: kact.kcl not found (pass -f <path> to specify a KCL workspace file)\n");
        return 1;
    }

    var ws = workspace_ctx::DevWorkspace { .. };
    var loaded_files: u8[..255][>..] = [];
    let lerr = kcl_loader::load_workspace(kcl_path[..], opts.arg_keys[..], opts.arg_vals[..], ws, loaded_files);
    if kboot_ddd::is_err(lerr) {
        write_stderr(str("kact: failed loading ", kcl_path[..], ": ", lerr.message[..], "\n"));
        return 1;
    }

    let base_dir = kcl_loader::path_dirname(kcl_path[..]);
    var kubectl_bin: u8[>..] = [];
    let has_kubectl = k8s_adapter::discover_kubectl(kubectl_bin);
    var kubeconfig: u8[>..] = [];
    let _ = kcl_loader::resolve_kubeconfig(ws, base_dir, kubeconfig);

    // Enforce allow_k8s_contexts fail-closed security policy if any K8s resource or manifest source exists
    var has_k8s_res = ws.k8s_sources.len > 0;
    for i in ws.resources.len {
        if ws.resources[i].kind == workspace_ctx::RES_K8S { has_k8s_res = true; break; }
    }
    if has_k8s_res && ws.allow_k8s_contexts.len > 0 {
        if !has_kubectl {
            write_stderr("kact: kubectl required to verify workspace.allow_k8s_contexts\n");
            return 1;
        }
        var cur_ctx: u8[>..] = [];
        if !k8s_adapter::get_current_context(kubectl_bin[..], kubeconfig[..], cur_ctx) {
            write_stderr("kact: cannot determine current kube context while workspace.allow_k8s_contexts is set\n");
            return 1;
        }
        if !workspace_ctx::is_context_allowed(ws, cur_ctx[..]) {
            write_stderr(str("kact: kube context '", cur_ctx[..], "' is not in workspace.allow_k8s_contexts\n"));
            return 1;
        }
    }

    // Only start/connect KRun CRI when workspace actually declares images, K8s resources, or explicit --krun-socket.
    let need_krun = ws.images.len > 0 || has_k8s_res || opts.krun_socket.len > 0;
    var krun_ep = krun_rt::Endpoint { .. };
    let has_krun = if need_krun { krun_builder::detect_dev_endpoint(opts.krun_socket[..], krun_ep) } else { false };

    // Open ACID SQLite WAL state store under `<base_dir>/.kact/dev_state.db`
    let db_path = kcl_loader::path_join_rel(base_dir, ".kact/dev_state.db");
    let _ = delete_file(db_path[..]);
    let _ = delete_file(str(db_path[..], "-wal")[..]);
    let _ = delete_file(str(db_path[..], "-shm")[..]);
    var db, derr = state_store::open_and_migrate(db_path[..]);
    if kboot_ddd::is_err(derr) {
        write_stderr(str("kact: failed opening SQLite WAL state store: ", derr.message[..], "\n"));
        return 1;
    }
    defer kboot_orm::db_close(db);

    // Start local :10350 Control API & Embedded Web Dashboard thread (with K3s Control Plane management)
    var api_srv = control_api::RunningControlApi { .. };
    let api_ok = control_api::start_with_k3s(opts.host[..], opts.port, db_path[..], base_dir, kubectl_bin[..], kubeconfig[..], api_srv);
    if !api_ok {
        write_stderr(str("kact: warning: failed binding Control API on http://", opts.host[..], ":", opts.port, "\n"));
    }
    defer control_api::stop(api_srv);

    var eff_opts = opts;
    if !api_ok { eff_opts.open_browser = false; }
    return dev_engine_service::run_dev_loop(db, eff_opts, ws, kcl_path[..], base_dir,
                                            kubectl_bin[..], kubeconfig[..], has_krun, krun_ep) as! i32;
}

fn inv_flag_bool(spec: const kcli::AppSpec&, inv: const kcli::Invocation&, name: const u8[:]) -> bool {
    let idx = kcli::find_flag_by_name(spec, inv.command, name);
    if idx < 0 || !inv.resolved[idx].present { return false; }
    let raw = kcli::resolved_text(inv, idx);
    return raw.len == 0 || raw == "true" || raw == "1";
}

fn inv_flag_i32(spec: const kcli::AppSpec&, inv: const kcli::Invocation&, name: const u8[:], fallback: i32) -> i32 {
    let idx = kcli::find_flag_by_name(spec, inv.command, name);
    if idx < 0 || !inv.resolved[idx].present { return fallback; }
    let v, ok = parse_int(kcli::resolved_text(inv, idx));
    return if ok { v as! i32 } else { fallback };
}

fn inv_flag_str(spec: const kcli::AppSpec&, inv: const kcli::Invocation&, name: const u8[:]) -> const u8[:] {
    let idx = kcli::find_flag_by_name(spec, inv.command, name);
    if idx < 0 || !inv.resolved[idx].present { return ""; }
    return kcli::resolved_text(inv, idx);
}

fn standalone_guard_base_dir(out: u8[>..]&) {
    out.clear();
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        out.append(home[..]);
        out.append("/.kact/sessions");
        return;
    }
    out.append("/tmp/kact-sessions");
}

fn dispatch_dev(spec: const kcli::AppSpec&, c: kcli::Context&, inv: kcli::Invocation&,
                ids: const DevCommandIds&) -> i32 {
    let cmd = inv.command;
    if cmd == ids.up {
        var ws_f = DevWorkspaceFlags { .. };
        var a = UpArgs { .. };
        if !kcli::bind_struct(spec, inv, ws_f) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        let opts = build_opts(ws_f, "up", !a.no_stream, a.poll_ms, 0, a.arg[..]);
        return run_up_or_ci(opts);
    }
    if cmd == ids.ci {
        var ws_f = DevWorkspaceFlags { .. };
        var a = CiArgs { .. };
        if !kcli::bind_struct(spec, inv, ws_f) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        let opts = build_opts(ws_f, "ci", !a.no_stream, a.poll_ms, a.timeout, a.arg[..]);
        return run_up_or_ci(opts);
    }
    if cmd == ids.down {
        var ws_f = DevWorkspaceFlags { .. };
        var a = DownArgs { .. };
        if !kcli::bind_struct(spec, inv, ws_f) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        // Notify running up session if reachable, wait for graceful process teardown, then clean up K8s manifests
        var dummy: u8[>..] = [];
        let down_sc = remote_client::http_call(ws_f.host[..], ws_f.port, "POST", "/api/control/down", "{}", dummy);
        if down_sc == 200 {
            for _ in 40 {
                sleep_ms(150);
                if remote_client::http_call(ws_f.host[..], ws_f.port, "GET", "/healthz", "", dummy) < 0 { break; }
            }
        }
        let opts = build_opts(ws_f, "down", true, 300, 0, a.arg[..]);
        return dev_engine_service::run_down(opts) as! i32;
    }
    if cmd == ids.doctor {
        var ws_f = DevWorkspaceFlags { .. };
        var a = DoctorArgs { .. };
        if !kcli::bind_struct(spec, inv, ws_f) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        let opts = build_opts(ws_f, "doctor", true, 300, 0, a.arg[..]);
        return dev_engine_service::run_doctor(opts) as! i32;
    }
    if cmd == ids.trigger {
        var cn = DevConnFlags { .. };
        var a = TriggerArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::post_control(cn.host[..], cn.port, "trigger", a.resource[..], a.force, "") as! i32;
    }
    if cmd == ids.enable {
        var cn = DevConnFlags { .. };
        var a = EnableArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::post_control(cn.host[..], cn.port, "enable", a.resource[..], false, "") as! i32;
    }
    if cmd == ids.disable {
        var cn = DevConnFlags { .. };
        var a = DisableArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::post_control(cn.host[..], cn.port, "disable", a.resource[..], false, "") as! i32;
    }
    if cmd == ids.args_cmd {
        var cn = DevConnFlags { .. };
        if !kcli::bind_struct(spec, inv, cn) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        var joined: u8[>..] = [];
        for i in inv.positionals.len {
            if i > 0 { joined.push(' '); }
            joined.append(kcli::positional_text(inv, i));
        }
        return remote_client::post_control(cn.host[..], cn.port, "args", "", false, joined[..]) as! i32;
    }
    if cmd == ids.get {
        var cn = DevConnFlags { .. };
        var a = GetArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_get(c, cn.host[..], cn.port, a.kind[..], a.name[..], a.output[..]);
    }
    if cmd == ids.describe {
        var cn = DevConnFlags { .. };
        var a = DescribeArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        let target: const u8[:] = if a.name.len > 0 { a.name[..] } else { a.target[..] };
        return remote_client::cmd_get(c, cn.host[..], cn.port, "uiresources", target, "json");
    }
    if cmd == ids.logs {
        var cn = DevConnFlags { .. };
        var a = LogsArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_logs(cn.host[..], cn.port, a.resource[..], a.follow) as! i32;
    }
    if cmd == ids.wait {
        var cn = DevConnFlags { .. };
        var a = WaitArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_wait(cn.host[..], cn.port, a.resource[..], a.timeout) as! i32;
    }
    if cmd == ids.dump {
        var cn = DevConnFlags { .. };
        if !kcli::bind_struct(spec, inv, cn) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_dump(cn.host[..], cn.port) as! i32;
    }
    if cmd == ids.docker_prune {
        var rt = DevRuntimeFlags { .. };
        if !kcli::bind_struct(spec, inv, rt) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_docker_prune(rt.krun_socket[..]) as! i32;
    }
    if cmd == ids.shell {
        var cn = DevConnFlags { .. };
        var rt = DevRuntimeFlags { .. };
        var a = ShellArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, rt) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_shell(cn.host[..], cn.port, a.resource[..], a.cmd[..], rt.krun_socket[..]) as! i32;
    }
    if cmd == ids.runner {
        var a = RunnerArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        if a.action.len > 0 && a.action[..] != "connect" {
            write_stderr(str("kact runner: unsupported action '", a.action[..], "' (expected: connect)\n"));
            return kcli::EXIT_USAGE;
        }
        return cloud_deploy_api::run_runner_connect(a.server[..], a.org[..], a.token[..], a.name[..], a.labels[..], a.once);
    }
    if cmd == ids.ui {
        var a = UiArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        install_cancel_handlers();
        var sg_dir: u8[>..] = [];
        standalone_guard_base_dir(sg_dir);
        var sg = process_guard::SessionGuard { .. };
        process_guard::start("", sg_dir[..], sg);
        defer process_guard::stop_clean(sg);
        defer krun_rt::shutdown_managed();
        var api_srv = control_api::RunningControlApi { .. };
        if !control_api::start_build_console(a.host[..], a.port, a.dir[..], api_srv) {
            write_stderr(str("kact ui: failed binding http://", a.host[..], ":", a.port, "\n"));
            return 1;
        }
        defer control_api::stop(api_srv);
        write_stdout(str("kact build console listening on http://", a.host[..], ":", a.port, "/\n"));
        flush_stdout();
        while !is_cancelled() {
            sleep_ms(100);
        }
        return 0;
    }
    if cmd == ids.build {
        var a = BuildArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        var out: u8[>..] = [];
        let sc = if a.retry_id > 0 {
            build_orchestrator::retry_failed_run_json(a.retry_id, a.dir[..], a.dry_run, out)
        } else {
            build_orchestrator::start_cross_build_json(a.project[..], a.version[..], a.git_ref[..],
                a.mode[..], a.targets[..], a.concurrency, true, a.mode[..] != "candidate", false, a.dry_run, a.dir[..], out)
        };
        write_stdout(out[..]); write_stdout("\n");
        if sc != 200 { return 1; }
        if a.wait {
            install_cancel_handlers();
            // Concurrent submissions can change the newest row between POST and wait.
            let target_id = build_orchestrator::submitted_run_id(out[..]);
            if target_id <= 0 {
                write_stderr("kact build: missing submitted run id\n");
                return 1;
            }
            var db, derr = build_store::open_build_db();
            if kboot_ddd::is_err(derr) {
                write_stderr("kact build: cannot open build store to wait\n");
                return 1;
            }
            defer kboot_orm::db_close(db);
            // Poll for up to two hours.
            for _ in 28800 {
                if is_cancelled() {
                    write_stderr("kact build: interrupted while waiting for build run\n");
                    return 130;
                }
                var rec = build_store::BuildRunRecord { .. };
                if !build_store::find_build_run(db, target_id, rec) {
                    write_stderr("kact build: cannot read submitted run\n");
                    return 1;
                }
                if build_orchestrator::run_is_terminal(rec.status[..]) {
                    var djson: u8[>..] = [];
                    let code = build_orchestrator::query_run_detail_json(target_id, 0, djson);
                    write_stdout(djson[..]); write_stdout("\n");
                    return if code == 200 && rec.status[..] == "succeeded" { 0 } else { 1 };
                }
                sleep_ms(250);
            }
            write_stderr("kact build: timed out waiting for build run completion\n");
            return 124;
        }
        return 0;
    }
    if cmd == ids.vm {
        var a = VmArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        let f_wait = inv_flag_bool(spec, inv, "wait");
        let f_timeout = inv_flag_i32(spec, inv, "timeout", 180);
        let f_ram_str = inv_flag_str(spec, inv, "ram");
        var f_ram: i32 = 0;
        if f_ram_str == "auto" {
            f_ram = -1;
        } else if f_ram_str.len > 0 {
            let rv, rok = parse_int(trim(f_ram_str));
            if !rok || rv < 0 || rv > 131072 {
                write_stderr("kact vm: invalid --ram value (expected MiB integer or `auto`)\n");
                return 2;
            }
            f_ram = rv as! i32;
        }
        let f_purge = inv_flag_bool(spec, inv, "purge");
        let f_tail = inv_flag_i32(spec, inv, "tail", 120);
        let f_iso = inv_flag_str(spec, inv, "iso");
        let f_exec_vm = inv_flag_str(spec, inv, "vm");
        let f_cli_cmd = inv_flag_str(spec, inv, "cli-cmd");
        let f_os = inv_flag_str(spec, inv, "os");
        let f_arch = inv_flag_str(spec, inv, "arch");
        let f_backend = inv_flag_str(spec, inv, "backend");
        let f_base = inv_flag_str(spec, inv, "base");
        let f_vcpus = inv_flag_i32(spec, inv, "vcpus", 4);
        let f_disk_gb = inv_flag_i32(spec, inv, "disk-gb", 0);
        let f_labels = inv_flag_str(spec, inv, "labels");

        var db, derr = build_store::open_build_db();
        if kboot_ddd::is_err(derr) { write_stderr("kact vm: failed opening build.db\n"); return 1; }
        defer kboot_orm::db_close(db);
        var out: u8[>..] = [];
        var sc: i32 = 200;
        if a.action[..] == "list" || a.action[..] == "status" {
            vm_runtime::list_vms_json(db, out);
        } else if a.action[..] == "import-root" {
            sc = vm_runtime::import_vm_root_dir(db, a.target[..], out);
        } else if a.action[..] == "create" {
            var r_vr: u8[>..] = [];
            vm_iac::resolve_vm_root(a.dir[..], a.vm_root[..], r_vr);
            sc = vm_runtime::create_vm_json(
                db, a.target[..],
                if f_os.len > 0 { f_os } else { "linux" },
                if f_arch.len > 0 { f_arch } else { "arm64" },
                f_vcpus, if f_ram > 0 { f_ram } else { 0 }, f_disk_gb, 22664,
                f_base, r_vr[..], f_labels, f_backend, out
            );
        } else if a.action[..] == "start" {
            sc = vm_runtime::start_vm_opts(db, a.target[..], f_ram, f_wait, f_timeout, out);
        } else if a.action[..] == "stop" {
            sc = vm_runtime::stop_vm(db, a.target[..], a.force, out);
        } else if a.action[..] == "stop-all" {
            sc = vm_runtime::stop_all_vms(db, a.force, out);
        } else if a.action[..] == "rm" || a.action[..] == "destroy" {
            sc = vm_runtime::rm_vm_json(db, a.target[..], f_purge, a.force, out);
        } else if a.action[..] == "gc" {
            sc = vm_iac::vm_gc_json(a.dir[..], db, a.vm_root[..], a.dry_run, out);
        } else if a.action[..] == "logs" {
            sc = vm_runtime::vm_logs_text(db, a.target[..], f_tail, out);
            write_stdout(out[..]);
            return if sc == 200 { 0 } else { 1 };
        } else if a.action[..] == "snapshot" {
            sc = vm_runtime::snapshot_vm(db, a.target[..], a.snap[..], false, out);
        } else if a.action[..] == "restore" {
            sc = vm_runtime::snapshot_vm(db, a.target[..], a.snap[..], true, out);
        } else if a.action[..] == "snapshot-live" {
            sc = vm_runtime::snapshot_live_vm(db, a.target[..], a.snap[..], out);
        } else if a.action[..] == "restore-live" {
            sc = vm_runtime::restore_live_vm(db, a.target[..], a.snap[..], f_wait, out);
        } else if a.action[..] == "migrate" {
            sc = vm_runtime::migrate_vm_to_kvmm(db, a.target[..], out);
        } else if a.action[..] == "console" {
            sc = vm_runtime::query_vm_console_json(db, a.target[..], out);
        } else if a.action[..] == "probe" {
            sc = vm_runtime::probe_vm_json(db, a.target[..], out);
        } else if a.action[..] == "smoke" {
            sc = executor::exec_vm_readonly_smoke_json(db, a.target[..], out);
        } else if a.action[..] == "reap-idle" {
            sc = vm_runtime::reap_idle_vms_json(db, out);
        } else if a.action[..] == "init" {
            sc = vm_iac::vm_init_json(a.dir[..], a.force, out);
        } else if a.action[..] == "diff" {
            sc = vm_iac::vm_diff_json(a.dir[..], db, out);
        } else if a.action[..] == "lock" {
            sc = vm_iac::vm_lock_json(a.dir[..], out);
        } else if a.action[..] == "export-spec" {
            sc = vm_iac::vm_export_spec_json(a.dir[..], db, a.write_disk, out);
        } else if a.action[..] == "up" {
            sc = vm_iac::vm_up_json(a.dir[..], db, a.target[..], a.vm_root[..], a.dry_run, out);
        } else if a.action[..] == "provision" {
            sc = vm_iac::vm_provision_json(a.dir[..], db, a.target[..], a.vm_root[..], out);
        } else if a.action[..] == "reset" {
            sc = vm_iac::vm_reset_json(a.dir[..], db, a.target[..], a.vm_root[..], out);
        } else if a.action[..] == "box-export" {
            sc = vm_iac::vm_box_export_json(a.dir[..], db, a.target[..], a.vm_root[..], a.out_file[..], out);
        } else if a.action[..] == "box-import" {
            var r_vr: u8[>..] = [];
            vm_iac::resolve_vm_root(a.dir[..], a.vm_root[..], r_vr);
            sc = vm_iac::vm_box_import_json(a.target[..], r_vr[..], db, out);
        } else if a.action[..] == "init-windows" {
            sc = vm_iac::vm_init_windows_json(a.dir[..], db, a.target[..], f_iso, a.vm_root[..], a.dry_run, out);
        } else if a.action[..] == "verify-win-pe" {
            sc = vm_iac::vm_verify_win_pe_json(db, a.target[..], f_exec_vm, f_cli_cmd, out);
        } else {
            write_stderr(str("kact vm: unsupported action '", a.action[..], "' (run `kact vm --help`)\n"));
            return kcli::EXIT_USAGE;
        }
        write_stdout(out[..]); write_stdout("\n");
        return if sc == 200 { 0 } else { 1 };
    }
    if cmd == ids.env_cmd {
        var a = EnvArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        var probes: env_manager::ToolProbe[>..] = [];
        var warns: u8[..255][>..] = [];
        env_manager::probe_toolchains_for_profile(a.profile[..], probes, warns);
        var out: u8[>..] = [];
        env_manager::format_env_probes_with_warnings_json(a.profile[..], probes[..], warns[..], out);
        write_stdout(out[..]); write_stdout("\n");
        return 0;
    }
    if cmd == ids.release {
        var a = ReleaseArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        var out: u8[>..] = [];
        var sc: i32 = 200;
        if a.action[..] == "probe" {
            sc = github_release::probe_github_release_json(a.repo[..], a.tag[..], out);
        } else if a.action[..] == "stage" {
            var db, derr = build_store::open_build_db();
            if kboot_ddd::is_err(derr) { write_stderr("kact release: failed opening build.db\n"); return 1; }
            defer kboot_orm::db_close(db);
            sc = github_release::stage_checksums_and_feeds_json(db, a.project[..], a.tag[..], a.commit[..], a.stage_dir[..], out);
        } else {
            var db, derr = build_store::open_build_db();
            if kboot_ddd::is_err(derr) { write_stderr("kact release: failed opening build.db\n"); return 1; }
            defer kboot_orm::db_close(db);
            sc = github_release::verify_release_matrix_json(db, a.project[..], a.tag[..], a.commit[..], true, false, out);
        }
        write_stdout(out[..]); write_stdout("\n");
        return if sc == 200 { 0 } else { 1 };
    }
    if cmd == ids.diff {
        let empty: const u8[:][0] = [];
        return run_diff_cli(empty[..]);
    }
    return kcli::EXIT_USAGE;
}

fn print_vm_subcommand_help(sub: const u8[:]) {
    if sub.len == 0 || sub == "--help" || sub == "-h" || sub == "help" {
        write_stdout(str(
            "Usage: kact vm <subcommand> [args] [options]\n\n",
            "VM Lifecycle:\n",
            "  list | status        List registered VMs and live PID/KVMM status\n",
            "  start <name>         Start VM (supports --ram <MB>, --wait, --timeout <SEC>)\n",
            "  stop <name>          Graceful KVMM/ACPI shutdown (--force to override leases)\n",
            "  stop-all             Stop all running VMs and report ejectSafe status\n",
            "  ssh <name> [cmd...]  Open interactive SSH or run a command inside a VM\n",
            "  cp <src> <dst>       Copy files (<local> <vm>:<remote> or <vm>:<remote> <local>)\n",
            "  logs <name>          Print serial console.log tail (--tail <LINES>)\n",
            "  rm <name>            Remove VM record + overlay (--purge removes vm_dir, --force stops first)\n",
            "  gc                   Reclaim unreferenced orphan Layer 0/1 templates (--vm-root, --dry-run)\n",
            "  probe / smoke        Probe KVMM/Vsock readiness / run read-only smoke\n",
            "  create <name>        Create a zero-QEMU Pure-K KVMM raw-cow VM (--base, --ram, --vcpus, --backend)\n",
            "  exec <name> [-- cmd] Execute command directly inside KVMM guest via Hybrid-Vsock (zero SSH)\n",
            "  snapshot-live / restore-live  KVMS v2 SHA-256 live RAM+GICv3 snapshot & <300ms CoW restore (--snap)\n",
            "  migrate <name>       Non-destructively migrate legacy Linux qcow2 VM -> KVMM raw-cow (keeps original)\n",
            "  snapshot / restore   Create or restore CoW disk snapshot (--snap <name>)\n",
            "  console / reap-idle  JSON console snapshot / stop idle VMs past idle_timeout_sec\n\n",
            "Git VM-as-Code (3-Layer CoW):\n",
            "  init                 Bootstrap Git-safe .kact/vms.kcl, starter provision script & .kact/vms.lock\n",
            "  up [name]            Download+verify cloudimg, generate SSH key & seed.iso, converge CoW layers\n",
            "  diff                 Compute minimal Layer 0 / Layer 1 / lock drift against .kact/vms.kcl\n",
            "  lock                 Write deterministic .kact/vms.lock\n",
            "  provision <name>     Fast Layer 1 toolchain CoW re-bake (preserves Layer 0 & cache disk)\n",
            "  reset <name>         <100ms Layer 2 overlay reset (preserves Layer 0/1 & cache disk)\n",
            "  export-spec          Reverse-generate Git-safe .kact/vms.kcl (--write)\n",
            "  box-export/import    Export/import Linux-only .kbox.tar.zst (blocks Windows/licensed)\n",
            "  import-root <dir>    Import existing VM directories into build.db\n\n",
            "Windows Acceptance & Cross Pre-Check:\n",
            "  init-windows <name>  Guided local-licensed-iso Windows 11 ARM64 KVMM setup (in-process vTPM2 + NVMe + autounattend)\n",
            "  verify-win-pe <file> Tier-1 PE pre-check (7z NSIS extract, COFF zero-vcruntime140, optional wine)\n\n",
            "Run `kact vm <subcommand> --help` for subcommand-specific flags and examples.\n"
        ));
        return;
    }
    if sub == "init" {
        write_stdout(str(
            "Usage: kact vm init [--dir DIR] [--force]\n\n",
            "Bootstraps a clean, Git-hygiene-passing starter .kact/vms.kcl, .kact/provision/tools.sh,\n",
            "and .kact/vms.lock in the target workspace directory.\n",
            "  --dir <DIR>  Target workspace directory (default: .)\n",
            "  --force      Overwrite existing .kact/vms.kcl\n"
        ));
        return;
    }
    if sub == "up" {
        write_stdout(str(
            "Usage: kact vm up [name] [--dir DIR] [--vm-root DIR] [--dry-run]\n\n",
            "Converges VM(s) declared in .kact/vms.kcl into a 3-layer CoW chain:\n",
            "  - Non-dry-run cloudimg: downloads base_image.url (trying KACT_IMAGE_MIRROR and mirrors=[...]),\n",
            "    verifies SHA-256, converts & resizes into read-only Layer 0.\n",
            "  - Auto-generates per-VM Ed25519 SSH keypair and injects default sudo user + key + optional\n",
            "    APT mirror (apt_mirror / KACT_APT_MIRROR) into seed.iso.\n\n",
            "Examples:\n",
            "  KACT_IMAGE_MIRROR=https://mirrors.tuna.tsinghua.edu.cn/ubuntu-cloud-images kact vm up\n",
            "  kact vm up lin-dev --vm-root /Volumes/NVMe/kact-vms --dry-run\n"
        ));
        return;
    }
    if sub == "start" {
        write_stdout(str(
            "Usage: kact vm start <name> [--ram MB|auto] [--wait] [--timeout SEC]\n\n",
            "Starts a registered Pure-K KVMM MicroVM under the host-RAM-adaptive memory-pressure budget guard.\n",
            "  --ram <MB|auto>  Temporary RAM override in MiB, or `auto` to fit current host headroom\n",
            "  --wait           Wait for KVMM control socket + Hybrid-Vsock guest-agent (auto-enables x64 binfmt_misc)\n",
            "  --timeout <SEC>  Maximum wait time in seconds (default: 180)\n"
        ));
        return;
    }
    if sub == "ssh" {
        write_stdout(str(
            "Usage: kact vm ssh <name> [--user USER] [cmd...]\n\n",
            "Connects directly to a running VM over its local forwarded SSH port using its managed keypair.\n",
            "All arguments after <name> are forwarded verbatim as the remote command.\n\n",
            "Examples:\n",
            "  kact vm ssh lin-dev\n",
            "  kact vm ssh lin-dev uname -a\n"
        ));
        return;
    }
    if sub == "cp" {
        write_stdout(str(
            "Usage: kact vm cp [--user USER] <local> <vm>:<remote>\n",
            "       kact vm cp [--user USER] <vm>:<remote> <local>\n\n",
            "Recursively copies files or directories to/from a running VM over SCP.\n"
        ));
        return;
    }
    if sub == "rm" || sub == "destroy" {
        write_stdout(str(
            "Usage: kact vm rm <name> [--purge] [--force]\n\n",
            "Removes a VM record from build.db and deletes its writable Layer 2 overlay.\n",
            "  --purge   Also delete the VM directory (seed.iso, logs, keys, vars.fd)\n",
            "  --force   Force-stop a running/leased VM before removing it\n",
            "Note: Shared templates are reclaimed separately via `kact vm gc`; cache disks are preserved.\n"
        ));
        return;
    }
    if sub == "gc" {
        write_stdout(str(
            "Usage: kact vm gc [--dir DIR] [--vm-root DIR] [--dry-run]\n\n",
            "Scans $VM_ROOT/templates/ and removes orphan os-*.qcow2 / tpl-*.qcow2 files not referenced\n",
            "by any registered VM or active qcow2 backing chain.\n"
        ));
        return;
    }
    if sub == "logs" {
        write_stdout(str(
            "Usage: kact vm logs <name> [--tail LINES]\n\n",
            "Prints the trailing lines of `<vm_dir>/console.log` (default: 120 lines).\n"
        ));
        return;
    }
    if sub == "init-windows" {
        write_stdout(str(
            "Usage: kact vm init-windows <name> --iso <win11.iso> [--vm-root DIR] [--dry-run]\n\n",
            "Guided local-licensed-iso Windows 11 VM setup:\n",
            "  - Probes Pure-K KVMM, in-process vTPM 2.0 CRB, NVMe 1.4, and standalone UEFI firmware\n",
            "  - Downloads official virtio-win.iso (override via KACT_VIRTIO_WIN_URL)\n",
            "  - Generates autounattend.xml (OpenSSH Server + VirtIO + WebView2 Runtime) & seed.iso\n",
            "  - Registers VM in build.db ready for `kact vm start <name>`\n"
        ));
        return;
    }
    if sub == "verify-win-pe" {
        write_stdout(str(
            "Usage: kact vm verify-win-pe <artifact> [--vm <linux-x64-vm>] [--cli-cmd CMD]\n\n",
            "Tier-1 Cross-Platform Windows PE Pre-Check (distinct from native Windows GUI acceptance):\n",
            "  - Extracts NSIS installer or ZIP via 7z/7zz and hashes extracted PE binaries\n",
            "  - Audits COFF import tables via llvm-readobj for zero vcruntime140.dll dependency\n",
            "  - Optionally runs a CLI/ACP smoke command under Wine (locally or inside --vm)\n"
        ));
        return;
    }
    format_vm_generic_help(sub);
}

fn format_vm_generic_help(sub: const u8[:]) {
    write_stdout(str("Usage: kact vm ", sub, " [name/target] [options]\nRun `kact vm --help` to see all VM subcommands and global flags.\n"));
}

fn handle_vm_passthrough(argv: const u8[:][:]) -> i32 {
    if argv.len == 2 { return -1; }
    let sub = argv[2];
    if sub == "--help" || sub == "-h" {
        print_vm_subcommand_help("");
        return 0;
    }
    if sub == "help" {
        print_vm_subcommand_help(if argv.len >= 4 { argv[3] } else { "" });
        return 0;
    }
    for i in 3..argv.len {
        if (argv[i] == "--help" || argv[i] == "-h") && sub != "ssh" && sub != "exec" {
            print_vm_subcommand_help(sub);
            return 0;
        }
        if (sub == "ssh" || sub == "exec") && i == 3 && (argv[i] == "--help" || argv[i] == "-h") {
            print_vm_subcommand_help(sub);
            return 0;
        }
    }

    if sub == "ssh" || sub == "exec" {
        var user_ov: u8[>..] = [];
        var vm_name: u8[>..] = [];
        var cmd_start: i64 = argv.len;
        var idx: i64 = 3;
        while idx < argv.len {
            if argv[idx] == "--user" && idx + 1 < argv.len && vm_name.len == 0 {
                user_ov.clear(); user_ov.append(argv[idx + 1]);
                idx += 2;
                continue;
            }
            if vm_name.len == 0 {
                vm_name.append(argv[idx]);
                cmd_start = idx + 1;
                if cmd_start < argv.len && argv[cmd_start] == "--" { cmd_start += 1; }
                break;
            }
            idx += 1;
        }
        if vm_name.len == 0 {
            print_vm_subcommand_help(sub);
            return kcli::EXIT_USAGE;
        }
        var db, derr = build_store::open_build_db();
        if kboot_ddd::is_err(derr) { write_stderr("kact vm exec: failed opening build.db\n"); return 1; }
        defer kboot_orm::db_close(db);
        return vm_runtime::vm_ssh_exec(db, vm_name[..], user_ov[..], argv[cmd_start..]);
    }

    if sub == "cp" {
        var user_ov: u8[>..] = [];
        var src: u8[>..] = [];
        var dst: u8[>..] = [];
        var idx: i64 = 3;
        while idx < argv.len {
            if argv[idx] == "--user" && idx + 1 < argv.len {
                user_ov.clear(); user_ov.append(argv[idx + 1]);
                idx += 2;
                continue;
            }
            if src.len == 0 { src.append(argv[idx]); }
            else if dst.len == 0 { dst.append(argv[idx]); }
            idx += 1;
        }
        if src.len == 0 || dst.len == 0 {
            print_vm_subcommand_help("cp");
            return kcli::EXIT_USAGE;
        }
        var db, derr = build_store::open_build_db();
        if kboot_ddd::is_err(derr) { write_stderr("kact vm cp: failed opening build.db\n"); return 1; }
        defer kboot_orm::db_close(db);
        return vm_runtime::vm_cp_exec(db, src[..], dst[..], user_ov[..]);
    }
    return -1;
}

fn run_diff_cli(args: const u8[:][:]) -> i32 {
    var path: u8[>..] = [];
    path.append(".");
    var host: u8[>..] = [];
    var env_host: u8[>..] = [];
    if env("KACT_HOST", env_host) && env_host.len > 0 { host.append(env_host[..]); }
    else { host.append("127.0.0.1"); }
    var port: i32 = 10350;
    var env_port: u8[>..] = [];
    if env("KACT_PORT", env_port) && env_port.len > 0 {
        let pv, pok = parse_int(env_port[..]);
        if pok && pv > 0 && pv <= 65535 { port = pv as! i32; }
    }
    var stat_mode = false;
    var as_json = false;
    var show_log = false;
    var limit: i32 = 15;
    var has_path = false;

    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Inspect local Git project changes (DiffCode-style viewer & CLI summary).\n\n");
            write_stdout("Usage:\n  kact diff [OPTIONS] [PATH]\n\n");
            write_stdout("Options:\n");
            write_stdout("      --host HOST  Web UI bind host [env: KACT_HOST] [default: 127.0.0.1]\n");
            write_stdout("      --port PORT  Web UI bind port [env: KACT_PORT] [default: 10350]\n");
            write_stdout("      --stat       Print read-only working tree change summary to stdout and exit\n");
            write_stdout("      --json       Print machine-readable JSON status to stdout and exit\n");
            write_stdout("      --log        Include recent commit history (with --stat or --json)\n");
            write_stdout("      --limit N    Recent commit count when --log is set (1-100) [default: 15]\n");
            write_stdout("  -h, --help       Show this help message\n\n");
            write_stdout("Examples:\n  kact diff . --stat  |  kact diff /path/to/repo --port 10350\n");
            return 0;
        }
        if a == "--host" && i + 1 < args.len {
            host.clear(); host.append(args[i + 1]);
            i += 2;
            continue;
        }
        if starts_with(a, "--host=") {
            host.clear(); host.append(a[7..]);
            i += 1;
            continue;
        }
        if a == "--port" && i + 1 < args.len {
            let pv, pok = parse_int(args[i + 1]);
            if !pok || pv <= 0 || pv > 65535 {
                write_stderr(str("kact diff: invalid --port value: ", args[i + 1], "\n"));
                return kcli::EXIT_USAGE;
            }
            port = pv as! i32;
            i += 2;
            continue;
        }
        if starts_with(a, "--port=") {
            let pv, pok = parse_int(a[7..]);
            if !pok || pv <= 0 || pv > 65535 {
                write_stderr(str("kact diff: invalid --port value: ", a[7..], "\n"));
                return kcli::EXIT_USAGE;
            }
            port = pv as! i32;
            i += 1;
            continue;
        }
        if a == "--stat" { stat_mode = true; i += 1; continue; }
        if a == "--json" { as_json = true; i += 1; continue; }
        if a == "--log" { show_log = true; i += 1; continue; }
        if a == "--limit" && i + 1 < args.len {
            let lv, lok = parse_int(args[i + 1]);
            if !lok || lv < 1 || lv > 200 {
                write_stderr(str("kact diff: invalid --limit value: ", args[i + 1], "\n"));
                return kcli::EXIT_USAGE;
            }
            limit = lv as! i32;
            i += 2;
            continue;
        }
        if starts_with(a, "--limit=") {
            let lv, lok = parse_int(a[8..]);
            if !lok || lv < 1 || lv > 200 {
                write_stderr(str("kact diff: invalid --limit value: ", a[8..], "\n"));
                return kcli::EXIT_USAGE;
            }
            limit = lv as! i32;
            i += 1;
            continue;
        }
        if starts_with(a, "-") {
            write_stderr(str("kact diff: unknown option: ", a, "\n"));
            return kcli::EXIT_USAGE;
        }
        if !has_path {
            path.clear(); path.append(a);
            has_path = true;
        }
        i += 1;
    }

    if as_json || stat_mode {
        var db, derr = build_store::open_build_db();
        if kboot_ddd::is_err(derr) {
            write_stderr("kact diff: failed opening build.db\n");
            return 1;
        }
        defer kboot_orm::db_close(db);
        var out: u8[>..] = [];
        if as_json {
            let sc = git_diff::query_diff_status_json(db, "", path[..], ".", out);
            if show_log && sc == 200 {
                var log_out: u8[>..] = [];
                let _ = git_diff::query_diff_log_json(db, "", path[..], ".", limit, "", "", log_out);
                write_stdout("{\"status\":");
                write_stdout(out[..]);
                write_stdout(",\"log\":");
                write_stdout(log_out[..]);
                write_stdout("}\n");
            } else {
                write_stdout(out[..]);
                write_stdout("\n");
            }
            return if sc == 200 { 0 } else { 1 };
        }
        let rc = git_diff::format_cli_stat(db, path[..], show_log, limit, out);
        write_stdout(out[..]);
        return rc;
    }

    install_cancel_handlers();
    var sg_dir: u8[>..] = [];
    standalone_guard_base_dir(sg_dir);
    var sg = process_guard::SessionGuard { .. };
    process_guard::start("", sg_dir[..], sg);
    defer process_guard::stop_clean(sg);
    defer krun_rt::shutdown_managed();
    var api_srv = control_api::RunningControlApi { .. };
    if !control_api::start_diff_console(host[..], port, path[..], api_srv) {
        write_stderr(str("kact diff: failed binding http://", host[..], ":", port, "\n"));
        return 1;
    }
    defer control_api::stop(api_srv);
    write_stdout(str("kact diff viewer listening on http://", host[..], ":", port, "/ (repo: ", path[..], ")\n"));
    flush_stdout();
    while !is_cancelled() {
        sleep_ms(100);
    }
    return 0;
}

fn run_dev_cli(args: const u8[:][:]) -> i32 {
    var ws_f = DevWorkspaceFlags { .. };
    var env_v: u8[>..] = [];
    if env("KACT_HOST", env_v) && env_v.len > 0 { ws_f.host = kboot_ddd::clip(env_v[..], 63); }
    env_v.clear();
    if env("KACT_PORT", env_v) && env_v.len > 0 {
        let pv, pok = parse_int(env_v[..]);
        if pok && pv > 0 && pv <= 65535 { ws_f.port = pv as! i32; }
    }
    env_v.clear();
    if env("KRUN_SOCKET", env_v) && env_v.len > 0 { ws_f.krun_socket = kboot_ddd::clip(env_v[..], 255); }

    var no_stream = false;
    var no_open = false;
    var use_tui = false;
    var headless = false;
    var poll_ms: i32 = 300;
    var arg_kv: u8[>..] = [];
    var has_dir_pos = false;

    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Start dev mode (kact.kcl KRun/K3s live dev loop, or standalone unified Dev Workbench).\n\n");
            write_stdout("Usage:\n  kact dev [OPTIONS] [DIR]\n\n");
            write_stdout("Options:\n");
            write_stdout("  -f, --file PATH         Path to kact.kcl file\n");
            write_stdout("  -C, --dir DIR           Workspace working directory [default: .]\n");
            write_stdout("      --host HOST         Control API & Web UI bind host [env: KACT_HOST] [default: 127.0.0.1]\n");
            write_stdout("      --port PORT         Control API & Web UI bind port [env: KACT_PORT] [default: 10350]\n");
            write_stdout("      --krun-socket PATH  KRun CRI v1 Unix socket override [env: KRUN_SOCKET]\n");
            write_stdout("      --no-stream         Disable colored stdout log streaming\n");
            write_stdout("      --no-open           Do not open native KGPUI desktop window (headless control plane)\n");
            write_stdout("      --headless          Run headless JSON control plane without GUI window\n");
            write_stdout("      --tui               Launch pure-K ktui terminal dashboard fallback\n");
            write_stdout("      --poll-ms MS        File watch & reconciler poll interval (ms) [default: 300]\n");
            write_stdout("      --arg KV            KCL arg overrides (key=val,key2=val2)\n");
            write_stdout("  -h, --help              Show this help message\n\n");
            write_stdout("Examples:\n  kact dev --port 10350\n  kact dev -f kact.kcl --arg env=dev\n");
            return 0;
        }
        if (a == "-f" || a == "--file") && i + 1 < args.len {
            ws_f.file = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        if starts_with(a, "--file=") {
            ws_f.file = kboot_ddd::clip(a[7..], 255);
            i += 1; continue;
        }
        if (a == "-C" || a == "--dir") && i + 1 < args.len {
            ws_f.dir = kboot_ddd::clip(args[i + 1], 255);
            has_dir_pos = true;
            i += 2; continue;
        }
        if starts_with(a, "--dir=") {
            ws_f.dir = kboot_ddd::clip(a[6..], 255);
            has_dir_pos = true;
            i += 1; continue;
        }
        if a == "--host" && i + 1 < args.len {
            ws_f.host = kboot_ddd::clip(args[i + 1], 63);
            i += 2; continue;
        }
        if starts_with(a, "--host=") {
            ws_f.host = kboot_ddd::clip(a[7..], 63);
            i += 1; continue;
        }
        if a == "--port" && i + 1 < args.len {
            let pv, pok = parse_int(args[i + 1]);
            if !pok || pv <= 0 || pv > 65535 {
                write_stderr(str("kact dev: invalid --port value: ", args[i + 1], "\n"));
                return kcli::EXIT_USAGE;
            }
            ws_f.port = pv as! i32;
            i += 2; continue;
        }
        if starts_with(a, "--port=") {
            let pv, pok = parse_int(a[7..]);
            if !pok || pv <= 0 || pv > 65535 {
                write_stderr(str("kact dev: invalid --port value: ", a[7..], "\n"));
                return kcli::EXIT_USAGE;
            }
            ws_f.port = pv as! i32;
            i += 1; continue;
        }
        if a == "--krun-socket" && i + 1 < args.len {
            ws_f.krun_socket = kboot_ddd::clip(args[i + 1], 255);
            i += 2; continue;
        }
        if starts_with(a, "--krun-socket=") {
            ws_f.krun_socket = kboot_ddd::clip(a[14..], 255);
            i += 1; continue;
        }
        if a == "--no-stream" { no_stream = true; i += 1; continue; }
        if a == "--no-open" { no_open = true; headless = true; i += 1; continue; }
        if a == "--headless" || a == "--no-gui" { headless = true; i += 1; continue; }
        if a == "--tui" { use_tui = true; i += 1; continue; }
        if a == "--poll-ms" && i + 1 < args.len {
            let mv, mok = parse_int(args[i + 1]);
            if !mok || mv < 50 || mv > 60000 {
                write_stderr(str("kact dev: invalid --poll-ms value: ", args[i + 1], "\n"));
                return kcli::EXIT_USAGE;
            }
            poll_ms = mv as! i32;
            i += 2; continue;
        }
        if starts_with(a, "--poll-ms=") {
            let mv, mok = parse_int(a[10..]);
            if !mok || mv < 50 || mv > 60000 {
                write_stderr(str("kact dev: invalid --poll-ms value: ", a[10..], "\n"));
                return kcli::EXIT_USAGE;
            }
            poll_ms = mv as! i32;
            i += 1; continue;
        }
        if a == "--arg" && i + 1 < args.len {
            if arg_kv.len > 0 { arg_kv.push(','); }
            arg_kv.append(args[i + 1]);
            i += 2; continue;
        }
        if starts_with(a, "--arg=") {
            if arg_kv.len > 0 { arg_kv.push(','); }
            arg_kv.append(a[6..]);
            i += 1; continue;
        }
        if starts_with(a, "-") {
            write_stderr(str("kact dev: unknown option: ", a, "\n"));
            return kcli::EXIT_USAGE;
        }
        if !has_dir_pos {
            ws_f.dir = kboot_ddd::clip(a, 255);
            has_dir_pos = true;
            i += 1; continue;
        }
        write_stderr(str("kact dev: unexpected argument: ", a, "\n"));
        return kcli::EXIT_USAGE;
    }

    // If a kact.kcl workspace exists (or -f was explicitly given), start the full KCL dev loop (`kact up`).
    var kcl_path: u8[>..] = [];
    if ws_f.file.len > 0 || kcl_loader::resolve_kcl_path("", ws_f.dir[..], kcl_path) {
        var opts = build_opts(ws_f, "up", !no_stream, poll_ms, 0, arg_kv[..]);
        opts.open_browser = !no_open;
        return run_up_or_ci(opts);
    }

    // Otherwise start the standalone Unified Dev Workbench (Dev / DiffCode / Build Console) without triggering CI.
    install_cancel_handlers();
    var sg_dir: u8[>..] = [];
    standalone_guard_base_dir(sg_dir);
    var sg = process_guard::SessionGuard { .. };
    process_guard::start("", sg_dir[..], sg);
    defer process_guard::stop_clean(sg);
    defer krun_rt::shutdown_managed();
    var api_srv = control_api::RunningControlApi { .. };
    if !control_api::start_dev_console(ws_f.host[..], ws_f.port, ws_f.dir[..], api_srv) {
        write_stderr(str("kact dev: failed binding http://", ws_f.host[..], ":", ws_f.port, "\n"));
        return 1;
    }
    defer control_api::stop(api_srv);
    write_stdout(str("kact dev workbench listening on http://", ws_f.host[..], ":", ws_f.port, "/ (engine: kgpui, dir: ", ws_f.dir[..], ")\n"));
    flush_stdout();
    var ci_v: u8[>..] = [];
    let in_ci = env("CI", ci_v) && ci_v.len > 0;
    var hl_v: u8[>..] = [];
    let env_hl = env("KACT_HEADLESS", hl_v) && hl_v.len > 0;
    if use_tui {
        return ktui_dashboard::run_tui(dashboard_nav_ctx::VIEW_DEV, ws_f.dir[..], "");
    }
    if !headless && !no_open && !in_ci && !env_hl {
        return kgpui_dashboard::run_interactive(dashboard_nav_ctx::VIEW_DEV, ws_f.dir[..], "");
    }
    while !is_cancelled() {
        sleep_ms(100);
    }
    return 0;
}

fn run_mcp_cli(args: const u8[:][:], exe_path: const u8[:]) -> i32 {
    var dir: u8[..255] = ".";
    var view_id: i32 = dashboard_nav_ctx::VIEW_DEV;
    var budget: i64 = 500;
    var dev_db: u8[..255] = "";
    var unified = false;
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Start pure-K Agent MCP server over stdio.\nUsage:\n  kact mcp [--unified] [--dir DIR] [--view VIEW] [--budget N] [--dev-db PATH]\n");
            return 0;
        }
        if a == "--unified" || a == "--fleet" { unified = true; i += 1; continue; }
        if (a == "-C" || a == "--dir") && i + 1 < args.len { dir = kboot_ddd::clip(args[i + 1], 255); i += 2; continue; }
        if a == "--view" && i + 1 < args.len {
            let v = dashboard_nav_ctx::view_from_name(args[i + 1]);
            if v >= 0 { view_id = v; }
            i += 2; continue;
        }
        if a == "--budget" && i + 1 < args.len {
            let b, ok = parse_int(args[i + 1]);
            if ok && b > 0 { budget = b; }
            i += 2; continue;
        }
        if a == "--dev-db" && i + 1 < args.len { dev_db = kboot_ddd::clip(args[i + 1], 255); i += 2; continue; }
        i += 1;
    }
    if unified {
        return unified_mcp_gateway::run_unified_stdio_server(dir[..], exe_path);
    }
    install_cancel_handlers();
    return agent_mcp::run_stdio_server(dir[..], view_id, budget, dev_db[..]);
}

fn run_snap_cli(args: const u8[:][:]) -> i32 {
    var dir: u8[..255] = ".";
    var out_path: u8[..255] = "/tmp/kact-snap.png";
    var view_id: i32 = dashboard_nav_ctx::VIEW_DEV;
    var dark = true;
    var en = true;
    var w: i32 = 1440;
    var h: i32 = 900;
    var dev_tab: i32 = 0;
    var diff_tab: i32 = 0;
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Capture native offscreen KGPUI PNG snapshot (zero browser).\nUsage:\n  kact snap [--dir DIR] [--view VIEW] [--dev-tab logs|dag] [--diff-tab workspace|graph] [--dark|--light] [--en|--zh] [--out FILE.png] [--width W] [--height H]\n");
            return 0;
        }
        if (a == "-C" || a == "--dir") && i + 1 < args.len { dir = kboot_ddd::clip(args[i + 1], 255); i += 2; continue; }
        if (a == "-o" || a == "--out") && i + 1 < args.len { out_path = kboot_ddd::clip(args[i + 1], 255); i += 2; continue; }
        if a == "--view" && i + 1 < args.len {
            let v = dashboard_nav_ctx::view_from_name(args[i + 1]);
            if v >= 0 { view_id = v; }
            i += 2; continue;
        }
        if a == "--dev-tab" && i + 1 < args.len {
            let t = args[i + 1];
            if t == "dag" { dev_tab = dashboard_nav_ctx::DEV_TAB_DAG; }
            else if t == "overview" { dev_tab = dashboard_nav_ctx::DEV_TAB_OVERVIEW; }
            else if t == "config" { dev_tab = dashboard_nav_ctx::DEV_TAB_CONFIG; }
            else { dev_tab = dashboard_nav_ctx::DEV_TAB_LOGS; }
            i += 2; continue;
        }
        if a == "--diff-tab" && i + 1 < args.len {
            let t = args[i + 1];
            if t == "graph" { diff_tab = 2; }
            else if t == "compare" { diff_tab = 1; }
            else if t == "stashes" { diff_tab = 3; }
            else { diff_tab = 0; }
            i += 2; continue;
        }
        if a == "--dark" { dark = true; i += 1; continue; }
        if a == "--light" { dark = false; i += 1; continue; }
        if a == "--en" { en = true; i += 1; continue; }
        if a == "--zh" { en = false; i += 1; continue; }
        if a == "--width" && i + 1 < args.len { let v, ok = parse_int(args[i + 1]); if ok && v >= 320 { w = v as! i32; } i += 2; continue; }
        if a == "--height" && i + 1 < args.len { let v, ok = parse_int(args[i + 1]); if ok && v >= 200 { h = v as! i32; } i += 2; continue; }
        i += 1;
    }
    var m = dashboard_model::DashboardModel { .. };
    m.repo_dir = dir;
    dashboard_nav_ctx::nav_select_view(m.nav, view_id);
    m.nav.dev_tab = dev_tab;
    m.diff_subtab = diff_tab;
    m.nav.theme = if dark { dashboard_nav_ctx::THEME_DARK } else { dashboard_nav_ctx::THEME_LIGHT };
    m.nav.locale = if en { dashboard_nav_ctx::LOCALE_EN } else { dashboard_nav_ctx::LOCALE_ZH };
    // Only run heavy host toolchain / cache disk scans when snapping Envs or Cache views!
    m.envs_probed = view_id != dashboard_nav_ctx::VIEW_ENVS;
    m.cache_probed = view_id != dashboard_nav_ctx::VIEW_CACHE;
    var seq: i64 = 0;
    agent_runtime_service::refresh_host_and_builds(m);
    agent_runtime_service::refresh_dev_from_db(m, str(dir[..], "/.kact/dev_state.db")[..], seq);
    agent_runtime_service::refresh_diff_from_repo(m);
    if !kgpui_dashboard::capture_snapshot_png(m, out_path[..], w, h) {
        write_stderr(str("kact snap: failed rendering ", out_path[..], "\n"));
        return 1;
    }
    write_stdout(str("{\"ok\":true,\"engine\":\"kgpui\",\"view\":\"", dashboard_nav_ctx::view_to_name(view_id),
                     "\",\"out\":\"", out_path[..], "\",\"width\":", w, ",\"height\":", h, "}\n"));
    return 0;
}

fn run_ui_tree_cli(args: const u8[:][:]) -> i32 {
    var dir: u8[..255] = ".";
    var view_id: i32 = dashboard_nav_ctx::VIEW_DEV;
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if (a == "-C" || a == "--dir") && i + 1 < args.len { dir = kboot_ddd::clip(args[i + 1], 255); i += 2; continue; }
        if a == "--view" && i + 1 < args.len {
            let v = dashboard_nav_ctx::view_from_name(args[i + 1]);
            if v >= 0 { view_id = v; }
            i += 2; continue;
        }
        i += 1;
    }
    var out: u8[>..] = [];
    if !agent_mcp::dump_ui_tree_json(dir[..], view_id, str(dir[..], "/.kact/dev_state.db")[..], out) {
        return 1;
    }
    write_stdout(out[..]);
    write_stdout("\n");
    return 0;
}

fn run_gate_cli(args: const u8[:][:], default_changed_only: bool) -> i32 {
    var dir: u8[..255] = ".";
    var changed_only = default_changed_only;
    var as_json = false;
    var i: i64 = 0;
    while i < args.len {
        let a = args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Run fail-closed change-aware verification gate (k lock/audit + native SMT + KGPUI headless).\nUsage:\n  kact gate [--dir DIR] [--changed-only] [--json]\n");
            return 0;
        }
        if (a == "-C" || a == "--dir") && i + 1 < args.len { dir = kboot_ddd::clip(args[i + 1], 255); i += 2; continue; }
        if a == "--changed-only" { changed_only = true; i += 1; continue; }
        if a == "--json" { as_json = true; i += 1; continue; }
        i += 1;
    }
    return gate_service::run_gate(dir[..], changed_only, as_json);
}

fn run_test_loop_cli(sub_args: const u8[:][:]) -> i32 {
    var target: u8[..48] = "kui-ios";
    var os_id: i32 = unified_device::OS_IOS;
    var max_steps: i64 = 32;
    var fault_inj = false;
    var i: i64 = 0;
    while i < sub_args.len {
        let a = sub_args[i];
        if a == "-h" || a == "--help" {
            write_stdout("Run cross-6-OS Bombadil LTL AI Dev & Test Loop.\nUsage:\n  kact test-loop [--target NAME] [--os windows|macos|linux|openkylin|android|ios] [--steps N] [--fault-inject]\n");
            return 0;
        }
        if a == "--target" && i + 1 < sub_args.len { target = kboot_ddd::clip(sub_args[i + 1], 48); i += 2; continue; }
        if a == "--os" && i + 1 < sub_args.len {
            let parsed = unified_device::parse_os_name(sub_args[i + 1]);
            if parsed >= 0 { os_id = parsed; }
            i += 2; continue;
        }
        if a == "--steps" && i + 1 < sub_args.len {
            let v, ok = parse_int(sub_args[i + 1]);
            if ok && v >= 1 && v <= 100000 { max_steps = v; }
            i += 2; continue;
        }
        if a == "--fault-inject" { fault_inj = true; i += 1; continue; }
        i += 1;
    }
    var cfg = ai_dev_test_loop_service::TestLoopConfig {
        target_device: target,
        os_family: os_id,
        max_steps: max_steps,
        enable_fault_injection: fault_inj,
        ..
    };
    var rep = ai_dev_test_loop_service::TestLoopReport { .. };
    let ok = ai_dev_test_loop_service::run_exploration_loop(cfg, rep);
    var out: u8[>..] = [];
    ai_dev_test_loop_service::format_report_json(cfg, rep, out);
    out.push('\n');
    write_stdout(out[..]);
    return if ok { 0 } else { 1 };
}

fn run_fleet_cli(sub_args: const u8[:][:]) -> i32 {
    let _ = sub_args;
    var fs = fleet_service::FleetState { .. };
    fleet_service::init_fleet(fs, 32768);
    var out: u8[>..] = [];
    fleet_service::format_fleet_json(fs, out);
    out.push('\n');
    write_stdout(out[..]);
    return 0;
}

fn run_os_main() -> i32 {
    let raw = args();
    let is_kact_ipc = raw.len >= 2 && raw[1] == "--kact-ipc";
    let is_mobile = raw.len >= 2 && (raw[1] == "mobile" || raw[1] == "device");
    let is_scenario = raw.len >= 2 && raw[1] == "scenario";
    let is_studio = raw.len >= 2 && raw[1] == "studio";
    if is_kact_ipc || is_mobile || is_scenario || is_studio {
        var owned: u8[..512][>..] = [];
        for i in raw.len {
            owned.push(kboot_ddd::clip(raw[i], 512));
        }
        if is_kact_ipc { return studio_sample::run(); }
        if is_studio { return mobile_cli::launch_kstudio_kact_panel("."); }
        let start_idx: i64 = if is_scenario { 1 } else { 2 };
        return mobile_cli::dispatch_owned(owned[..], start_idx);
    }
    return run_main(raw);
}

fn run_main(argv: const u8[:][:]) -> i32 {
    if argv.len >= 5 && argv[1] == "__watchdog" {
        return process_guard::run_watchdog(argv[2], argv[3], argv[4]);
    }
    if argv.len >= 2 && argv[1] == "stack" { return stack_cli::run(argv[2..]); }
    if argv.len >= 2 && argv[1] == "diff" { return run_diff_cli(argv[2..]); }
    if argv.len >= 2 && argv[1] == "dev" { return run_dev_cli(argv[2..]); }
    if argv.len >= 2 && argv[1] == "test-loop" { return run_test_loop_cli(argv[2..]); }
    if argv.len >= 2 && argv[1] == "fleet" { return run_fleet_cli(argv[2..]); }
    if argv.len >= 2 && argv[1] == "mcp" { return run_mcp_cli(argv[2..], argv[0]); }
    if argv.len >= 2 && argv[1] == "snap" { return run_snap_cli(argv[2..]); }
    if argv.len >= 2 && argv[1] == "ui-tree" { return run_ui_tree_cli(argv[2..]); }
    if argv.len >= 2 && argv[1] == "check" { return run_gate_cli(argv[2..], true); }
    if argv.len >= 2 && argv[1] == "gate" { return run_gate_cli(argv[2..], false); }
    // 0. Intercept direct hypervisor engine commands (`kact vm boot|run|restore|doctor|img|_worker`)
    //    plus `kact vm --help`, `kact vm <subcmd> --help`, `kact vm ssh ...`, and `kact vm cp ...`
    if argv.len >= 3 && argv[1] == "vm" {
        if hypervisor_cli::is_direct_hv_subcmd(argv[2]) {
            return hypervisor_cli::dispatch(argv[2..]);
        }
        let pt = handle_vm_passthrough(argv);
        if pt >= 0 { return pt; }
    }

    // 1. Dev subcommands, built-ins (help, completion, __complete), or standalone --help/-h/--version
    //    route through the unified kcli AppSpec so users get full command + Actions help & completions.
    let top_builtin = argv.len == 2 && (argv[1] == "-h" || argv[1] == "--help" || argv[1] == "--version");
    if argv.len >= 2 && (is_kcli_routed_first_arg(argv[1]) || top_builtin) {
        var app = kcli::AppSpec { .. };
        var ids = DevCommandIds { .. };
        build_kact_app(app, ids);
        var ctx = kcli::Context { .. };
        kcli::ctx_init_stdio(ctx);
        let empty_cfg: kcli::ConfigEntry[0] = [];
        return kcli::run_app(app, ctx, argv[1..], empty_cfg[..]) { spec, c, inv =>
            dispatch_dev(spec, c, inv, ids)
        };
    }

    // 2. Otherwise -> GitHub Actions runner CLI (also powered by kcli ActionsFlags + .actrc merge).
    return actions_service::run_actions_cli(argv);
}
