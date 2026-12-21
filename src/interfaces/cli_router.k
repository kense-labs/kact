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
import src.kiri;
import src.domain.workspace_ctx;
import src.infrastructure.kcl_loader;
import src.infrastructure.state_store;
import src.infrastructure.build_store;
import src.infrastructure.qemu_manager;
import src.infrastructure.vm_iac;
import src.infrastructure.env_manager;
import src.infrastructure.github_release;
import src.infrastructure.executor;
import src.infrastructure.kiri_builder;
import src.infrastructure.k8s_adapter;
import src.application.dev_engine_service;
import src.application.actions_service;
import src.application.build_orchestrator;
import .control_api;
import .remote_client;
import .cloud_deploy_api;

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

    @kcli::Flag("kiri-socket", "Kiri / Docker runtime Unix socket override")
    @kcli::ValueName("PATH")
    @kcli::Env("KIRI_SOCKET")
    kiri_socket: u8[..255] = "",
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
    @kcli::Flag("kiri-socket", "Kiri / Docker runtime Unix socket override")
    @kcli::ValueName("PATH")
    @kcli::Env("KIRI_SOCKET")
    kiri_socket: u8[..255] = "",
}

@kcli::Command("up", "Start continuous KCL dev loop with file watch, Kiri Live Update, PortForward & :10350 Web UI.")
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

@kcli::Command("shell", "Execute a command inside a running resource's Kiri container.")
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

@kcli::Command("docker-prune", "Prune dangling images from Kiri / Docker runtime.")
struct DockerPruneArgs {
    @kcli::Skip
    _unused: bool = false,
}

@kcli::Command("doctor", "Inspect kact.kcl, Kiri socket, kubectl, and local K3s readiness.")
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

    @kcli::Flag("concurrency", "Max concurrent QEMU VMs (clamped by 32 GiB host budget)")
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

@kcli::Command("vm", "Manage local QEMU build VMs & Git VM-as-Code (list | import-root | start | stop | stop-all | snapshot | restore | console | diff | lock | export-spec | up | provision | reset | box-export | box-import).")
struct VmArgs {
    @kcli::Positional("ACTION", "VM action")
    action: u8[..31] = "list",

    @kcli::Positional("NAME", "VM name, vm_root, or box path")
    target: u8[..255] = "",

    @kcli::Flag("snap", "Snapshot name for snapshot/restore")
    snap: u8[..63] = "clean-base",

    @kcli::Flag("force", "Force stop even with active leases")
    force: bool = false,

    @kcli::Flag("dir", "Project workspace directory containing .kact/vms.kcl")
    dir: u8[..255] = ".",

    @kcli::Flag("vm-root", "Override local QEMU VM storage root directory")
    vm_root: u8[..255] = "",

    @kcli::Flag("out", "Output archive path for box-export")
    out_file: u8[..255] = "",

    @kcli::Flag("write", "Write generated .kact/vms.kcl to disk for export-spec")
    write_disk: bool = false,

    @kcli::Flag("dry-run", "Converge CoW layers and lock without booting live QEMU")
    dry_run: bool = false,
}

@kcli::Command("env", "Probe local host build toolchains and detect version drift.")
struct EnvArgs {
    @kcli::Positional("ACTION", "Action (probe)")
    action: u8[..31] = "probe",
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
}

fn build_kact_app(app: kcli::AppSpec&, ids: DevCommandIds&) {
    cli::register_actions_root(app);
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

    ids.runner = kcli::register_command<RunnerArgs>(app, "", "  kact runner connect --server http://127.0.0.1:8090 --org kense --token khb_local_dev_token --labels self-hosted,linux");
    ids.ui = kcli::register_command<UiArgs>(app, "", "  kact ui --port 10350");
    ids.build = kcli::register_command<BuildArgs>(app, "", "  kact build --project kstudio --release-version 0.3.33 --dry-run --wait");
    ids.vm = kcli::register_command<VmArgs>(app, "", "  kact vm import-root /Volumes/<nvme>/kact-vms");
    ids.env_cmd = kcli::register_command<EnvArgs>(app, "", "  kact env probe");
    ids.release = kcli::register_command<ReleaseArgs>(app, "", "  kact release probe --repo kense-labs/kstudio --tag v0.3.32");
}

fn is_kcli_routed_first_arg(s: const u8[:]) -> bool {
    return s == "up" || s == "ci" || s == "down" || s == "trigger" ||
           s == "logs" || s == "get" || s == "describe" || s == "enable" ||
           s == "disable" || s == "wait" || s == "shell" || s == "args" ||
           s == "docker-prune" || s == "doctor" || s == "dump" || s == "runner" ||
           s == "ui" || s == "build" || s == "vm" || s == "env" || s == "release" ||
           s == "completion" || s == "help" || s == "__complete";
}

fn build_opts(ws_f: const DevWorkspaceFlags&, mode: const u8[:], stream: bool,
              poll_ms: i32, timeout_sec: i32, arg_raw: const u8[:]) -> dev_engine_service::EngineOptions {
    var opts = dev_engine_service::EngineOptions {
        kcl_file: kboot_ddd::clip(ws_f.file[..], 255),
        work_dir: kboot_ddd::clip(ws_f.dir[..], 255),
        kiri_socket: kboot_ddd::clip(ws_f.kiri_socket[..], 255),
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

    var kiri_ep = kiri::Endpoint { .. };
    let has_kiri = kiri_builder::detect_dev_endpoint(opts.kiri_socket[..], kiri_ep);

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

    return dev_engine_service::run_dev_loop(db, opts, ws, kcl_path[..], base_dir,
                                            kubectl_bin[..], kubeconfig[..], has_kiri, kiri_ep) as! i32;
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
        return remote_client::cmd_docker_prune(rt.kiri_socket[..]) as! i32;
    }
    if cmd == ids.shell {
        var cn = DevConnFlags { .. };
        var rt = DevRuntimeFlags { .. };
        var a = ShellArgs { .. };
        if !kcli::bind_struct(spec, inv, cn) || !kcli::bind_struct(spec, inv, rt) || !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        return remote_client::cmd_shell(cn.host[..], cn.port, a.resource[..], a.cmd[..], rt.kiri_socket[..]) as! i32;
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
            var db, derr = build_store::open_build_db();
            if !kboot_ddd::is_err(derr) {
                defer kboot_orm::db_close(db);
                var runs: build_store::BuildRunRecord[>..] = [];
                build_store::list_build_runs(db, 1, runs);
                let target_id = if a.retry_id > 0 { a.retry_id } else if runs.len > 0 { runs[0].id } else { 0 };
                if target_id > 0 {
                    for _ in 600 {
                        var rec = build_store::BuildRunRecord { .. };
                        if build_store::find_build_run(db, target_id, rec) && rec.status[..] != "running" && rec.status[..] != "queued" {
                            var djson: u8[>..] = [];
                            let _ = build_orchestrator::query_run_detail_json(target_id, 0, djson);
                            write_stdout(djson[..]); write_stdout("\n");
                            return if rec.status[..] == "succeeded" { 0 } else { 1 };
                        }
                        sleep_ms(100);
                    }
                }
            }
        }
        return 0;
    }
    if cmd == ids.vm {
        var a = VmArgs { .. };
        if !kcli::bind_struct(spec, inv, a) {
            return kcli::handle_builtin_or_error(spec, c, inv, false);
        }
        var db, derr = build_store::open_build_db();
        if kboot_ddd::is_err(derr) { write_stderr("kact vm: failed opening build.db\n"); return 1; }
        defer kboot_orm::db_close(db);
        var out: u8[>..] = [];
        var sc: i32 = 200;
        if a.action[..] == "list" || a.action[..] == "status" {
            qemu_manager::list_vms_json(db, out);
        } else if a.action[..] == "import-root" {
            sc = qemu_manager::import_vm_root_dir(db, a.target[..], out);
        } else if a.action[..] == "start" {
            sc = qemu_manager::start_vm(db, a.target[..], out);
        } else if a.action[..] == "stop" {
            sc = qemu_manager::stop_vm(db, a.target[..], a.force, out);
        } else if a.action[..] == "stop-all" {
            sc = qemu_manager::stop_all_vms(db, a.force, out);
        } else if a.action[..] == "snapshot" {
            sc = qemu_manager::snapshot_vm(db, a.target[..], a.snap[..], false, out);
        } else if a.action[..] == "restore" {
            sc = qemu_manager::snapshot_vm(db, a.target[..], a.snap[..], true, out);
        } else if a.action[..] == "console" {
            sc = qemu_manager::query_vm_console_json(db, a.target[..], out);
        } else if a.action[..] == "probe" {
            sc = qemu_manager::probe_vm_json(db, a.target[..], out);
        } else if a.action[..] == "smoke" {
            sc = executor::exec_vm_readonly_smoke_json(db, a.target[..], out);
        } else if a.action[..] == "reap-idle" {
            sc = qemu_manager::reap_idle_vms_json(db, out);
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
        } else {
            write_stderr(str("kact vm: unsupported action '", a.action[..], "'\n"));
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
        env_manager::probe_host_toolchains(probes);
        var out: u8[>..] = [];
        env_manager::format_env_probes_json(probes[..], out);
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
    return kcli::EXIT_USAGE;
}

fn run_main(argv: const u8[:][:]) -> i32 {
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
