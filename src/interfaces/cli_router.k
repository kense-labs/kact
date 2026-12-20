// Interfaces Layer: Unified Dual-Mode CLI Router
// - Full Tilt-equivalent subcommands powered by declarative `cordis_cli` (`kact.kcl`, ZERO Tiltfile naming):
//     dev, up, ci, down, trigger, logs, get, describe, enable, disable, wait, shell, args, docker-prune, doctor, dump
// - 100% transparent backward compatibility for original `kact` GitHub Actions invocations
//     (`kact push`, `kact -l`, `kact -W ...`, `kact --validate`, `kact --version`, `kact --help`, etc.)

namespace cli_router;

import std;
import os;
import kboot_ddd;
import kboot_orm;
import cordis_cli;
import src.kiri;
import src.domain.workspace_ctx;
import src.infrastructure.kcl_loader;
import src.infrastructure.state_store;
import src.infrastructure.kiri_builder;
import src.infrastructure.k8s_adapter;
import src.infrastructure.process_guard;
import src.application.dev_engine_service;
import src.application.actions_service;
import .control_api;
import .remote_client;

let DEV_VERSION: const u8[:] = "0.4.0 (100% Pure-K KBoot 4-Layer DDD · Dev + K3s Control Plane + CI Scheduler)";

// Command IDs
let CMD_ROOT: i64         = 0;
let CMD_UP: i64           = 1;
let CMD_CI: i64           = 2;
let CMD_DOWN: i64         = 3;
let CMD_TRIGGER: i64      = 4;
let CMD_LOGS: i64         = 5;
let CMD_GET: i64          = 6;
let CMD_DESCRIBE: i64     = 7;
let CMD_ENABLE: i64       = 8;
let CMD_DISABLE: i64      = 9;
let CMD_WAIT: i64         = 10;
let CMD_SHELL: i64        = 11;
let CMD_ARGS: i64         = 12;
let CMD_DOCKER_PRUNE: i64 = 13;
let CMD_DOCTOR: i64       = 14;
let CMD_DUMP: i64         = 15;
let CMD_DEV: i64          = 16;

// Flag IDs
let F_FILE: i64        = 0;
let F_DIR: i64         = 1;
let F_HOST: i64        = 2;
let F_PORT: i64        = 3;
let F_KIRI_SOCK: i64   = 4;
let F_STREAM: i64      = 5;
let F_TIMEOUT: i64     = 6;
let F_FOLLOW: i64      = 7;
let F_OUTPUT: i64      = 8;
let F_FORCE: i64       = 9;
let F_CMD: i64         = 10;
let F_POLL_MS: i64     = 11;
let F_ARG: i64         = 12;
let F_NO_OPEN: i64     = 13;

let DEV_FLAGS: const cordis_cli::Flag[14] = [
    cordis_cli::Flag { name: "file", short: 'f', kind: cordis_cli::TEXT, value_name: "PATH", inherit: true, summary: "Path to kact.kcl file" },
    cordis_cli::Flag { name: "dir", short: 'C', kind: cordis_cli::TEXT, value_name: "DIR", default_value: ".", has_default: true, inherit: true, summary: "Workspace working directory" },
    cordis_cli::Flag { name: "host", kind: cordis_cli::TEXT, value_name: "HOST", default_value: "127.0.0.1", has_default: true, inherit: true, summary: "Control API bind/connect host" },
    cordis_cli::Flag { name: "port", kind: cordis_cli::INTEGER, value_name: "PORT", default_value: "10350", has_default: true, inherit: true, summary: "Control API & Web Dashboard port" },
    cordis_cli::Flag { name: "kiri-socket", kind: cordis_cli::TEXT, value_name: "PATH", inherit: true, summary: "Kiri / Docker runtime Unix socket override" },
    cordis_cli::Flag { name: "no-stream", inherit: true, summary: "Disable colored stdout log streaming" },
    cordis_cli::Flag { name: "timeout", kind: cordis_cli::INTEGER, value_name: "SEC", default_value: "0", has_default: true, inherit: true, summary: "Timeout in seconds (for ci / wait)" },
    cordis_cli::Flag { name: "follow", short: 'F', inherit: true, summary: "Follow live log stream" },
    cordis_cli::Flag { name: "output", short: 'o', kind: cordis_cli::TEXT, value_name: "FMT", default_value: "table", has_default: true, inherit: true, summary: "Output format: table | json" },
    cordis_cli::Flag { name: "force", inherit: true, summary: "Force full rebuild on trigger" },
    cordis_cli::Flag { name: "cmd", short: 'c', kind: cordis_cli::TEXT, value_name: "CMD", inherit: true, summary: "Command to execute in `kact shell`" },
    cordis_cli::Flag { name: "poll-ms", kind: cordis_cli::INTEGER, value_name: "MS", default_value: "300", has_default: true, inherit: true, summary: "File watch & reconciler poll interval (ms)" },
    cordis_cli::Flag { name: "arg", kind: cordis_cli::TEXT, value_name: "KV", inherit: true, summary: "KCL arg overrides (key=val,key2=val2)" },
    cordis_cli::Flag { name: "no-open", inherit: true, summary: "Do not auto-open browser dashboard on `kact dev`" },
];

fn is_dev_subcommand(s: const u8[:]) -> bool {
    return s == "dev" || s == "up" || s == "ci" || s == "down" || s == "trigger" ||
           s == "logs" || s == "get" || s == "describe" || s == "enable" ||
           s == "disable" || s == "wait" || s == "shell" || s == "args" ||
           s == "docker-prune" || s == "doctor" || s == "dump" || s == "completion";
}

fn build_opts(app: const cordis_cli::App&, inv: const cordis_cli::Invocation&, mode: const u8[:]) -> dev_engine_service::EngineOptions {
    let port_i, _ = cordis_cli::get_int(app, inv, F_PORT);
    let tout_i, _ = cordis_cli::get_int(app, inv, F_TIMEOUT);
    let poll_i, _ = cordis_cli::get_int(app, inv, F_POLL_MS);
    var opts = dev_engine_service::EngineOptions {
        kcl_file: kboot_ddd::clip(cordis_cli::get(app, inv, F_FILE), 255),
        work_dir: kboot_ddd::clip(cordis_cli::get(app, inv, F_DIR), 255),
        kiri_socket: kboot_ddd::clip(cordis_cli::get(app, inv, F_KIRI_SOCK), 255),
        host: kboot_ddd::clip(cordis_cli::get(app, inv, F_HOST), 63),
        port: port_i as! i32,
        mode: kboot_ddd::clip(mode, 15),
        stream: !cordis_cli::get_bool(app, inv, F_STREAM),
        poll_ms: poll_i as! i32,
        timeout_sec: tout_i as! i32,
        ..
    };
    let arg_raw = cordis_cli::get(app, inv, F_ARG);
    if arg_raw.len > 0 {
        dev_engine_service::parse_kv_args_str(arg_raw, opts.arg_keys, opts.arg_vals);
    }
    return opts;
}

fn run_up_or_ci(self_exe: const u8[:], app: const cordis_cli::App&, inv: const cordis_cli::Invocation&, mode: const u8[:], auto_open: bool = false) -> i64 {
    install_cancel_handlers();
    var opts = build_opts(app, inv, mode);
    opts.self_exe = kboot_ddd::clip(self_exe, 255);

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
    opts.open_browser = auto_open && api_ok && !cordis_cli::get_bool(app, inv, F_NO_OPEN);

    let rc = dev_engine_service::run_dev_loop(db, opts, ws, kcl_path[..], base_dir,
                                              kubectl_bin[..], kubeconfig[..], has_kiri, kiri_ep);
    return rc;
}

fn dispatch_dev(self_exe: const u8[:], app: cordis_cli::App&, inv: cordis_cli::Invocation&) -> i64 {
    let cmd = inv.command;
    let host = cordis_cli::get(app, inv, F_HOST);
    let port_i, _ = cordis_cli::get_int(app, inv, F_PORT);
    let port = port_i as! i32;
    let pos0: const u8[:] = if inv.positionals.len > 0 { inv.positionals[0] } else { "" };
    let pos1: const u8[:] = if inv.positionals.len > 1 { inv.positionals[1] } else { "" };

    if cmd == CMD_DEV { return run_up_or_ci(self_exe, app, inv, "up", true); }
    if cmd == CMD_UP { return run_up_or_ci(self_exe, app, inv, "up", false); }
    if cmd == CMD_CI { return run_up_or_ci(self_exe, app, inv, "ci", false); }
    if cmd == CMD_DOWN {
        // Notify running up session if reachable, wait for graceful process teardown, then clean up K8s manifests
        var dummy: u8[>..] = [];
        let down_sc = remote_client::http_call(host, port, "POST", "/api/control/down", "{}", dummy);
        if down_sc == 200 {
            for _ in 100 {
                sleep_ms(150);
                if remote_client::http_call(host, port, "GET", "/healthz", "", dummy) < 0 { break; }
            }
        }
        let opts = build_opts(app, inv, "down");
        return dev_engine_service::run_down(opts);
    }
    if cmd == CMD_DOCTOR {
        let opts = build_opts(app, inv, "doctor");
        return dev_engine_service::run_doctor(opts);
    }
    if cmd == CMD_TRIGGER {
        if pos0.len == 0 { write_stderr("kact trigger: resource name required\n"); return cordis_cli::USAGE_ERROR; }
        return remote_client::post_control(host, port, "trigger", pos0, cordis_cli::get_bool(app, inv, F_FORCE), "");
    }
    if cmd == CMD_ENABLE {
        if pos0.len == 0 { write_stderr("kact enable: resource name required\n"); return cordis_cli::USAGE_ERROR; }
        return remote_client::post_control(host, port, "enable", pos0, false, "");
    }
    if cmd == CMD_DISABLE {
        if pos0.len == 0 { write_stderr("kact disable: resource name required\n"); return cordis_cli::USAGE_ERROR; }
        return remote_client::post_control(host, port, "disable", pos0, false, "");
    }
    if cmd == CMD_ARGS {
        var joined: u8[>..] = [];
        for i in inv.positionals.len {
            if i > 0 { joined.push(' '); }
            joined.append(inv.positionals[i]);
        }
        return remote_client::post_control(host, port, "args", "", false, joined[..]);
    }
    if cmd == CMD_GET {
        let out_fmt = cordis_cli::get(app, inv, F_OUTPUT);
        return remote_client::cmd_get(host, port, pos0, pos1, out_fmt);
    }
    if cmd == CMD_DESCRIBE {
        let target = if pos1.len > 0 { pos1 } else { pos0 };
        return remote_client::cmd_get(host, port, "uiresources", target, "json");
    }
    if cmd == CMD_LOGS {
        return remote_client::cmd_logs(host, port, pos0, cordis_cli::get_bool(app, inv, F_FOLLOW));
    }
    if cmd == CMD_WAIT {
        let tout, _ = cordis_cli::get_int(app, inv, F_TIMEOUT);
        return remote_client::cmd_wait(host, port, pos0, tout as! i32);
    }
    if cmd == CMD_DUMP {
        return remote_client::cmd_dump(host, port);
    }
    if cmd == CMD_DOCKER_PRUNE {
        return remote_client::cmd_docker_prune(cordis_cli::get(app, inv, F_KIRI_SOCK));
    }
    if cmd == CMD_SHELL {
        return remote_client::cmd_shell(host, port, pos0, cordis_cli::get(app, inv, F_CMD), cordis_cli::get(app, inv, F_KIRI_SOCK));
    }
    return cordis_cli::USAGE_ERROR;
}

fn run_main(argv: const u8[:][:]) -> i32 {
    // 0. Internal fate-sharing watchdog (spawned by `kact dev` / `kact up` / `kact ci`)
    if argv.len == 5 && argv[1] == "__watchdog" {
        return process_guard::run_watchdog(argv[2], argv[3], argv[4]);
    }
    let self_exe: const u8[:] = if argv.len > 0 { argv[0] } else { "kact" };

    // 1. If first arg is a Tilt-replacement dev subcommand -> route to Cordis CLI + KBoot DDD Dev Engine
    if argv.len >= 2 && is_dev_subcommand(argv[1]) {
        let commands = [
            cordis_cli::Command { name: "kact", summary: "Pure-K Dev Orchestrator (kact.kcl + K3s/Kiri Live Update) & GitHub Actions Runner.", require_subcommand: true },
            cordis_cli::Command { name: "up", summary: "Start continuous KCL dev loop with file watch, Kiri Live Update, PortForward & :10350 Web UI." },
            cordis_cli::Command { name: "ci", summary: "Build & deploy kact.kcl resources once until all Ready (or fail/timeout)." },
            cordis_cli::Command { name: "down", summary: "Stop dev session and delete Kubernetes resources declared in kact.kcl." },
            cordis_cli::Command { name: "trigger", summary: "Trigger an immediate update or full rebuild (--force) for a resource.", max_args: 2 },
            cordis_cli::Command { name: "logs", summary: "Fetch or follow (-F) logs from the running kact dev session.", max_args: 1 },
            cordis_cli::Command { name: "get", summary: "List UIResources or UISessions (table or -o json).", max_args: 2 },
            cordis_cli::Command { name: "describe", summary: "Show full JSON status for a resource.", max_args: 2 },
            cordis_cli::Command { name: "enable", summary: "Re-enable a disabled resource in the running session.", max_args: 1 },
            cordis_cli::Command { name: "disable", summary: "Disable a resource and clean up its live workload & port-forwards.", max_args: 1 },
            cordis_cli::Command { name: "wait", summary: "Wait until all (or one named) resources reach Ready.", max_args: 1 },
            cordis_cli::Command { name: "shell", summary: "Execute a command inside a running resource's Kiri container.", max_args: 2 },
            cordis_cli::Command { name: "args", summary: "Hot-reload kact.kcl with new arg overrides (key=val ...).", max_args: -1 },
            cordis_cli::Command { name: "docker-prune", summary: "Prune dangling images from Kiri / Docker runtime." },
            cordis_cli::Command { name: "doctor", summary: "Inspect kact.kcl, Kiri socket, kubectl, and local K3s readiness." },
            cordis_cli::Command { name: "dump", summary: "Dump full JSON snapshot of session, resources, and logs." },
            cordis_cli::Command { name: "dev", summary: "Alias for `up`: start continuous KCL dev loop with file watch, live reload & Web UI." },
        ];
        var app = cordis_cli::App { commands: commands[..], flags: DEV_FLAGS[..], version: DEV_VERSION };
        var inv = cordis_cli::Invocation {};
        if !cordis_cli::parse(app, argv[1..], inv) {
            return cordis_cli::report(app, inv) as! i32;
        }
        if inv.action != cordis_cli::EXECUTE {
            return cordis_cli::render_action(app, inv) as! i32;
        }
        return dispatch_dev(self_exe, app, inv) as! i32;
    }

    // 2. Otherwise -> 100% transparent passthrough to original kact GitHub Actions runner!
    return actions_service::run_actions_cli(argv);
}
