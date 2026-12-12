namespace runner_env;

import std;
import os;
import net;
import base64;
import .val;
import .crypto;
import .tar;
import .model;
import .expr;
import .docker;
import .docker_policy;
import .http;
import .git_repo;
import .logger;
import .commands;
import .artifacts;

let LINUX_ACT_PATH = "/var/run/act";
let LINUX_TOOLCACHE = "/opt/hostedtoolcache";
let LINUX_DEFAULT_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";

root struct Config {
    actor: u8[>..] = [],
    workdir: u8[>..] = [],
    action_cache_dir: u8[>..] = [],
    action_offline_mode: bool = false,
    bind_workdir: bool = false,
    event_name: u8[>..] = [],
    event_path: u8[>..] = [],
    default_branch: u8[>..] = [],
    reuse_containers: bool = false,
    force_pull: bool = false,
    force_rebuild: bool = false,
    dryrun: bool = false,
    json_logger: bool = false,
    verbose: bool = false,
    quiet: bool = false,
    log_output: bool = true,
    log_prefix_job_id: bool = false,
    insecure_secrets: bool = false,
    privileged: bool = false,
    userns_mode: u8[>..] = [],
    container_arch: u8[>..] = [],
    container_daemon_socket: u8[>..] = [],
    container_options: u8[>..] = [],
    container_options_policy: u8[>..] = [],
    use_gitignore: bool = true,
    github_instance: u8[>..] = [],
    auto_remove: bool = true,
    no_skip_checkout: bool = false,
    remote_name: u8[>..] = [],
    token: u8[>..] = [],
    network_mode: u8[>..] = [],
    concurrent_jobs: i32 = 1,

    // Artifact & cache servers
    artifact_server_path: u8[>..] = [],
    artifact_server_addr: u8[>..] = [],
    artifact_server_port: i32 = 0,
    artifact_server_url: u8[>..] = [],
    artifact_auth_key: u8[32] = [0; 32],
    has_artifact_server: bool = false,
    cache_server_url: u8[>..] = [],

    // ValPool object/array handles
    platforms_obj: i64 = -1,
    env_obj: i64 = -1,
    secrets_obj: i64 = -1,
    vars_obj: i64 = -1,
    inputs_obj: i64 = -1,
    matrix_filter_obj: i64 = -1, // key -> obj{ val -> true }
    local_repos_obj: i64 = -1,   // repo@ref -> local_path
    cap_add_arr: i64 = -1,
    cap_drop_arr: i64 = -1,
    replace_ghe_arr: i64 = -1,
    replace_ghe_token: u8[>..] = [],
}

struct ExecEnv {
    active: bool = false,
    is_host: bool = false,
    docker_ep: docker::Endpoint = docker::Endpoint { .. },
    docker_ready: bool = false,
    container_id: val::Str = val::Str { .. },
    container_name: val::Str = val::Str { .. },
    network_name: val::Str = val::Str { .. },
    created_network: bool = false,
    service_cids_arr: i64 = -1,
    services_ctx_obj: i64 = -1, // job.services context object
    act_path: val::Str = val::Str { .. },
    workspace_path: val::Str = val::Str { .. },
    host_misc_dir: val::Str = val::Str { .. },
    host_tmp_dir: val::Str = val::Str { .. },
    host_toolcache: val::Str = val::Str { .. },
    image_env_obj: i64 = -1,
    node_path: val::Str = val::Str { .. },
    runner_arch: val::Str = val::Str { .. },
    runner_os: val::Str = val::Str { .. },
    job_env_vol: val::Str = val::Str { .. },
    job_work_vol: val::Str = val::Str { .. },
}

struct StepRuntime {
    action_id: i64 = -1,
    action_dir: val::Str = val::Str { .. },
    action_subpath: val::Str = val::Str { .. },
    action_repo: val::Str = val::Str { .. },
    action_ref: val::Str = val::Str { .. },
    is_checkout: bool = false,
    comp_ctx: i64 = -1,
    pre_env: i64 = -1,
    main_env: i64 = -1,
    post_env: i64 = -1,
}

struct RunCtx {
    name: val::Str = val::Str { .. },
    job_name: val::Str = val::Str { .. },
    wf_id: i64 = -1,
    job_id: i64 = -1,
    env_id: i64 = -1,
    matrix_obj: i64 = -1,
    env_obj: i64 = -1,
    global_env_obj: i64 = -1,
    extra_paths_arr: i64 = -1,
    step_results_obj: i64 = -1,
    step_state_obj: i64 = -1,
    current_step: val::Str = val::Str { .. },
    action_path: val::Str = val::Str { .. },
    action_repo: val::Str = val::Str { .. },
    action_ref: val::Str = val::Str { .. },
    parent_ctx: i64 = -1,
    caller_ctx: i64 = -1,
    no_secrets: bool = false,
    cancelled: bool = false,
    cancel_slot: i64 = -1,
    job_deadline_ns: i64 = 0,
    job_failed: bool = false,
    job_err: val::Str = val::Str { .. },
    step_models_start: i64 = 0,
    step_models_count: i64 = 0,
    step_rt_start: i64 = 0,
}

root struct RunnerState {
    envs: ExecEnv[>..] = [],
    ctxs: RunCtx[>..] = [],
    step_rts: StepRuntime[>..] = [],
    event_json: u8[>..] = [],
    event_obj: i64 = -1,
    cached_git_repo: u8[>..] = [],
    cached_git_ref: u8[>..] = [],
    cached_git_sha: u8[>..] = [],
    git_probed: bool = false,
}

fn init_config(p: val::Pool&, cfg: Config&) {
    cfg.platforms_obj = val::new_obj(p);
    cfg.env_obj = val::new_obj(p);
    cfg.secrets_obj = val::new_obj(p);
    cfg.vars_obj = val::new_obj(p);
    cfg.inputs_obj = val::new_obj(p);
    cfg.matrix_filter_obj = val::new_obj(p);
    cfg.local_repos_obj = val::new_obj(p);
    cfg.cap_add_arr = val::new_arr(p);
    cfg.cap_drop_arr = val::new_arr(p);
    cfg.replace_ghe_arr = val::new_arr(p);
    cfg.github_instance.append("github.com");
    cfg.actor.append("nektos/act");
    cfg.remote_name.append("origin");
    cfg.event_name.append("push");
    cfg.use_gitignore = true;
    cfg.auto_remove = true;
    cfg.log_output = true;
    cfg.concurrent_jobs = 1;
}

fn resolve_action_cache_dir(cfg: const Config&) -> u8[>..] {
    if cfg.action_cache_dir.len > 0 { return str(cfg.action_cache_dir); }
    var xdg: u8[>..] = [];
    if env("XDG_CACHE_HOME", xdg) && xdg.len > 0 {
        return val::path_join(xdg, "act");
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        return val::path_join(val::path_join(home, ".cache"), "act");
    }
    var td: u8[>..] = [];
    temp_dir(td);
    return val::path_join(td, "act");
}

fn is_host_platform(platform: const u8[:]) -> bool {
    return val::eq_fold(platform, "-self-hosted");
}

fn safe_alnum_dash(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    for c in s {
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
            out.push(c);
        } else {
            out.push('-');
        }
    }
    // Collapse "--" -> "-"
    var col: u8[>..] = [];
    for c in out {
        if c == '-' && col.len > 0 && col[col.len - 1] == '-' { continue; }
        col.push(c);
    }
    return col;
}

fn create_container_name(p1: const u8[:], p2: const u8[:]) -> u8[>..] {
    let joined = if p2.len > 0 { str(p1, "-", p2) } else { str(p1) };
    let clean = safe_alnum_dash(joined);
    let dig = crypto::sha256(clean);
    var hex: u8[>..] = [];
    crypto::hex_encode(dig[..], hex);
    var end = if clean.len > 63 { 63 } else { clean.len };
    var start: i64 = 0;
    while start < end && clean[start] == '-' { start += 1; }
    while end > start && clean[end - 1] == '-' { end -= 1; }
    if end <= start {
        return str("act-", hex);
    }
    return str(clean[start..end], "-", hex);
}

fn normalize_input_env_key(input_id: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    out.append("INPUT_");
    for c in input_id {
        var u = c;
        if u >= 'a' && u <= 'z' { u = u - 32; }
        if (u >= 'A' && u <= 'Z') || (u >= '0' && u <= '9') || u == '-' {
            out.push(u);
        } else {
            out.push('_');
        }
    }
    return out;
}

fn merge_obj_into(p: val::Pool&, dst: i64, src: i64) {
    if dst < 0 || src < 0 || p.vals[src].kind != val::KIND_OBJ { return; }
    var cur = p.vals[src].first;
    while cur >= 0 {
        let ksp = p.entries[cur].key;
        let vid = p.entries[cur].val;
        let nxt = p.entries[cur].next;
        if vid >= 0 {
            var tmp: u8[>..] = [];
            val::scalar_to_str(p, vid, tmp);
            val::obj_set_str(p, dst, val::sget(p, ksp), tmp);
        }
        cur = nxt;
    }
}

fn ensure_docker_ep(cfg: const Config&, ee: ExecEnv&) -> u8[>..] {
    if ee.docker_ready { return str(""); }
    let sock_hint = if cfg.container_daemon_socket.len > 0 && cfg.container_daemon_socket != "-" {
        cfg.container_daemon_socket[..]
    } else {
        ""
    };
    let ep, ok = docker::detect_endpoint(sock_hint);
    if !ok { return str("unable to connect to Docker daemon"); }
    ee.docker_ep = ep;
    ee.docker_ready = true;
    return str("");
}

fn map_arch_to_runner(raw: const u8[:]) -> const u8[:] {
    if raw == "x86_64" || raw == "amd64" || raw == "X64" { return "X64"; }
    if raw == "aarch64" || raw == "arm64" || raw == "ARM64" { return "ARM64"; }
    if raw == "arm" || raw == "armv7l" || raw == "ARM" { return "ARM"; }
    if raw == "i386" || raw == "386" || raw == "x86" { return "X86"; }
    return "X64";
}

fn detect_container_runner_arch(cfg: const Config&, ep: const docker::Endpoint&) -> const u8[:] {
    if cfg.container_arch.len > 0 {
        let sl = find(cfg.container_arch, "/");
        let a = if sl >= 0 { cfg.container_arch[sl + 1..] } else { cfg.container_arch[..] };
        return map_arch_to_runner(a);
    }
    var p = val::Pool { .. };
    let info_obj = docker::info(ep, p);
    if info_obj >= 0 {
        let a = val::obj_get_str(p, info_obj, "Architecture");
        if a.len > 0 { return map_arch_to_runner(a); }
    }
    var ha: u8[>..] = [];
    host_arch(ha);
    return map_arch_to_runner(ha);
}

fn map_host_os_to_runner(raw: const u8[:]) -> const u8[:] {
    if raw == "darwin" { return "macOS"; }
    if raw == "windows" { return "Windows"; }
    return "Linux";
}

fn probe_git_once(cfg: const Config&, rs: RunnerState&) {
    if rs.git_probed { return; }
    rs.git_probed = true;
    let wd = cfg.workdir[..];
    let ginst = if cfg.github_instance.len > 0 { cfg.github_instance[..] } else { "github.com" };
    let rem = if cfg.remote_name.len > 0 { cfg.remote_name[..] } else { "origin" };
    let repo, ok_r = git_repo::find_github_repo(wd, ginst, rem);
    if ok_r && repo.len > 0 { rs.cached_git_repo.append(repo); }
    let gref, ok_ref = git_repo::find_git_ref(wd);
    if ok_ref && gref.len > 0 { rs.cached_git_ref.append(gref); }
    let gsha, ok_sha = git_repo::find_git_sha(wd);
    if ok_sha && gsha.len > 0 { rs.cached_git_sha.append(gsha); }
}

fn rc_full_string(p: const val::Pool&, ms: const model::Store&, rs: const RunnerState&, ctx_id: i64) -> u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let wf_name = if rc.wf_id >= 0 { val::sget(p, ms.workflows[rc.wf_id].name) } else { "" };
    if rc.caller_ctx >= 0 {
        return str(val::sget(p, rs.ctxs[rc.caller_ctx].name), "/", wf_name, "/", val::sget(p, rc.name));
    }
    return str(wf_name, "/", val::sget(p, rc.name));
}

fn rc_job_container_name(p: const val::Pool&, ms: const model::Store&, cfg: const Config&, rs: const RunnerState&, ctx_id: i64) -> u8[>..] {
    // Display names are not unique. Scope jobs, services and volumes to the
    // workflow and job IDs, and isolate concurrent processes unless reusing.
    // Composite steps share the owning job's workspace and environment.
    var owner = ctx_id;
    while rs.ctxs[owner].parent_ctx >= 0 { owner = rs.ctxs[owner].parent_ctx; }
    var scope = str(cfg.workdir);
    if !cfg.reuse_containers { format(scope, "/", getpid()); }
    var id = owner;
    while id >= 0 {
        let rc = rs.ctxs[id];
        if rc.wf_id >= 0 { format(scope, "/", val::sget(p, ms.workflows[rc.wf_id].full_path)); }
        if rc.job_id >= 0 { format(scope, "/", val::sget(p, ms.jobs[rc.job_id].job_id)); }
        format(scope, "/", val::sget(p, rc.name));
        id = rc.caller_ctx;
    }
    let digest = crypto::sha256(scope);
    var hex: u8[>..] = [];
    crypto::hex_encode(digest[..], hex);
    return create_container_name("act", str(rc_full_string(p, ms, rs, owner), "-", hex[..24]));
}

// Build the `github` context object for expression evaluation & env generation.
fn build_github_ctx(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64,
                    step_action_repo: const u8[:], step_action_ref: const u8[:]) -> i64 {
    probe_git_once(cfg, rs);
    let rc = rs.ctxs[ctx_id];
    let gh = val::new_obj(p);

    let wf_name = if rc.wf_id >= 0 { val::sget(p, ms.workflows[rc.wf_id].name) } else { "" };
    let jid_s = if rc.job_id >= 0 { val::sget(p, ms.jobs[rc.job_id].job_id) } else { "" };
    let ev_name = cfg.event_name[..];

    // Clone event object so modifications don't corrupt rs.event_obj
    let ev_obj = if rs.event_obj >= 0 { val::clone(p, rs.event_obj) } else { val::new_obj(p) };
    val::obj_set(p, gh, "event", ev_obj);

    let run_id = str(if val::obj_get_str(p, cfg.env_obj, "GITHUB_RUN_ID").len > 0 { val::obj_get_str(p, cfg.env_obj, "GITHUB_RUN_ID") } else { "1" });
    let run_num = str(if val::obj_get_str(p, cfg.env_obj, "GITHUB_RUN_NUMBER").len > 0 { val::obj_get_str(p, cfg.env_obj, "GITHUB_RUN_NUMBER") } else { "1" });
    let run_att = str(if val::obj_get_str(p, cfg.env_obj, "GITHUB_RUN_ATTEMPT").len > 0 { val::obj_get_str(p, cfg.env_obj, "GITHUB_RUN_ATTEMPT") } else { "1" });
    let ret_days = str(if val::obj_get_str(p, cfg.env_obj, "GITHUB_RETENTION_DAYS").len > 0 { val::obj_get_str(p, cfg.env_obj, "GITHUB_RETENTION_DAYS") } else { "0" });
    let perflog = str(if val::obj_get_str(p, cfg.env_obj, "RUNNER_PERFLOG").len > 0 { val::obj_get_str(p, cfg.env_obj, "RUNNER_PERFLOG") } else { "/dev/null" });
    let track_id = str(val::obj_get_str(p, cfg.env_obj, "RUNNER_TRACKING_ID"));
    let actor = if cfg.actor.len > 0 { cfg.actor[..] } else { "nektos/act" };

    // Workspace & event_path
    var ws = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_WORKSPACE"));
    var ev_path: u8[>..] = [];
    if rc.env_id >= 0 && rc.env_id < rs.envs.len {
        let ee = rs.envs[rc.env_id];
        if ee.workspace_path.len > 0 { ws = str(val::sget(p, ee.workspace_path)); }
        if ee.act_path.len > 0 { ev_path = str(val::sget(p, ee.act_path), "/workflow/event.json"); }
    }
    if ws.len == 0 { ws = str(cfg.workdir); }

    // head_ref / base_ref from pull_request event
    var head_ref = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_HEAD_REF"));
    var base_ref = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_BASE_REF"));
    let pr_obj = val::obj_get(p, ev_obj, "pull_request");
    if pr_obj >= 0 && p.vals[pr_obj].kind == val::KIND_OBJ {
        if head_ref.len == 0 {
            let h_obj = val::obj_get(p, pr_obj, "head");
            if h_obj >= 0 && p.vals[h_obj].kind == val::KIND_OBJ {
                head_ref = str(val::obj_get_str(p, h_obj, "ref"));
            }
        }
        if base_ref.len == 0 {
            let b_obj = val::obj_get(p, pr_obj, "base");
            if b_obj >= 0 && p.vals[b_obj].kind == val::KIND_OBJ {
                base_ref = str(val::obj_get_str(p, b_obj, "ref"));
            }
        }
    }

    // Repository & owner
    var repo = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_REPOSITORY"));
    if repo.len == 0 {
        if rs.cached_git_repo.len > 0 {
            repo = str(rs.cached_git_repo);
        } else {
            repo = str("nektos/act");
        }
    }
    var owner = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_REPOSITORY_OWNER"));
    if owner.len == 0 {
        let sl = find(repo, "/");
        owner = if sl > 0 { str(repo[..sl]) } else { str(repo) };
    }

    // Ref
    var gref = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_REF"));
    if gref.len == 0 {
        if ev_name == "pull_request_target" {
            gref = str("refs/heads/", base_ref);
        } else if ev_name == "pull_request" || ev_name == "pull_request_review" || ev_name == "pull_request_review_comment" {
            let num_v = val::obj_get(p, ev_obj, "number");
            if num_v >= 0 && (p.vals[num_v].kind == val::KIND_INT || p.vals[num_v].kind == val::KIND_FLOAT) {
                var num_s: u8[>..] = [];
                val::scalar_to_str(p, num_v, num_s);
                gref = str("refs/pull/", num_s, "/merge");
            } else {
                gref = str("refs/pull/0/merge");
            }
        } else if ev_name == "deployment" || ev_name == "deployment_status" {
            let d = val::obj_get(p, ev_obj, "deployment");
            if d >= 0 && p.vals[d].kind == val::KIND_OBJ { gref = str(val::obj_get_str(p, d, "ref")); }
        } else if ev_name == "release" {
            let rel = val::obj_get(p, ev_obj, "release");
            if rel >= 0 && p.vals[rel].kind == val::KIND_OBJ {
                let tn = val::obj_get_str(p, rel, "tag_name");
                if tn.len > 0 { gref = str("refs/tags/", tn); }
            }
        } else if ev_name == "push" || ev_name == "create" || ev_name == "workflow_dispatch" {
            gref = str(val::obj_get_str(p, ev_obj, "ref"));
        } else {
            let robj = val::obj_get(p, ev_obj, "repository");
            if robj >= 0 && p.vals[robj].kind == val::KIND_OBJ {
                let db = val::obj_get_str(p, robj, "default_branch");
                if db.len > 0 { gref = str("refs/heads/", db); }
            }
        }
        if gref.len == 0 {
            if rs.cached_git_ref.len > 0 {
                gref = str(rs.cached_git_ref);
            }
            var robj = val::obj_get(p, ev_obj, "repository");
            if robj < 0 || p.vals[robj].kind != val::KIND_OBJ {
                robj = val::new_obj(p);
                val::obj_set(p, ev_obj, "repository", robj);
            }
            if val::obj_get(p, robj, "default_branch") < 0 {
                let db = if cfg.default_branch.len > 0 { cfg.default_branch[..] } else { "master" };
                val::obj_set_str(p, robj, "default_branch", db);
            }
            if gref.len == 0 {
                gref = str("refs/heads/", val::obj_get_str(p, robj, "default_branch"));
            }
        }
    }

    // Sha
    var gsha = str(val::obj_get_str(p, cfg.env_obj, "SHA_REF"));
    if gsha.len == 0 {
        if ev_name == "pull_request_target" && pr_obj >= 0 && p.vals[pr_obj].kind == val::KIND_OBJ {
            let b_obj = val::obj_get(p, pr_obj, "base");
            if b_obj >= 0 && p.vals[b_obj].kind == val::KIND_OBJ { gsha = str(val::obj_get_str(p, b_obj, "sha")); }
        } else if ev_name == "deployment" || ev_name == "deployment_status" {
            let d = val::obj_get(p, ev_obj, "deployment");
            if d >= 0 && p.vals[d].kind == val::KIND_OBJ { gsha = str(val::obj_get_str(p, d, "sha")); }
        } else if ev_name == "push" || ev_name == "create" || ev_name == "workflow_dispatch" {
            let del = val::obj_get_bool(p, ev_obj, "deleted", false);
            if !del { gsha = str(val::obj_get_str(p, ev_obj, "after")); }
        }
        if gsha.len == 0 && rs.cached_git_sha.len > 0 {
            gsha = str(rs.cached_git_sha);
        }
    }

    // ref_type & ref_name
    var ref_type = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_REF_TYPE"));
    var ref_name = str(val::obj_get_str(p, cfg.env_obj, "GITHUB_REF_NAME"));
    if starts_with(gref, "refs/tags/") {
        if ref_type.len == 0 { ref_type = str("tag"); }
        if ref_name.len == 0 { ref_name = str(gref[10..]); }
    } else if starts_with(gref, "refs/heads/") {
        if ref_type.len == 0 { ref_type = str("branch"); }
        if ref_name.len == 0 { ref_name = str(gref[11..]); }
    } else if starts_with(gref, "refs/pull/") {
        if ref_name.len == 0 { ref_name = str(gref[10..]); }
    }

    // Server URLs
    let ginst = if cfg.github_instance.len > 0 { cfg.github_instance[..] } else { "github.com" };
    var server_url = if ginst == "github.com" { str("https://github.com") } else { str("https://", ginst) };
    var api_url = if ginst == "github.com" { str("https://api.github.com") } else { str("https://", ginst, "/api/v3") };
    var gql_url = if ginst == "github.com" { str("https://api.github.com/graphql") } else { str("https://", ginst, "/api/graphql") };
    let ov_srv = val::obj_get_str(p, cfg.env_obj, "GITHUB_SERVER_URL");
    if ov_srv.len > 0 { server_url = str(ov_srv); }
    let ov_api = val::obj_get_str(p, cfg.env_obj, "GITHUB_API_URL");
    if ov_api.len > 0 { api_url = str(ov_api); }
    let ov_gql = val::obj_get_str(p, cfg.env_obj, "GITHUB_GRAPHQL_URL");
    if ov_gql.len > 0 { gql_url = str(ov_gql); }

    let tok = if cfg.token.len > 0 { cfg.token[..] } else { val::obj_get_str(p, cfg.secrets_obj, "GITHUB_TOKEN") };
    let act_repo = if step_action_repo.len > 0 {
        step_action_repo
    } else if rc.action_repo.len > 0 {
        val::sget(p, rc.action_repo)
    } else if rc.env_obj >= 0 {
        val::obj_get_str(p, rc.env_obj, "GITHUB_ACTION_REPOSITORY")
    } else { "" };
    let act_ref = if step_action_ref.len > 0 {
        step_action_ref
    } else if rc.action_ref.len > 0 {
        val::sget(p, rc.action_ref)
    } else if rc.env_obj >= 0 {
        val::obj_get_str(p, rc.env_obj, "GITHUB_ACTION_REF")
    } else { "" };

    val::obj_set_str(p, gh, "workflow", wf_name);
    val::obj_set_str(p, gh, "run_attempt", run_att);
    val::obj_set_str(p, gh, "run_id", run_id);
    val::obj_set_str(p, gh, "run_number", run_num);
    val::obj_set_str(p, gh, "actor", actor);
    val::obj_set_str(p, gh, "repository", repo);
    val::obj_set_str(p, gh, "repository_owner", owner);
    val::obj_set_str(p, gh, "repositoryUrl", str(server_url, "/", repo));
    val::obj_set_str(p, gh, "event_name", ev_name);
    val::obj_set_str(p, gh, "event_path", ev_path);
    val::obj_set_str(p, gh, "sha", gsha);
    val::obj_set_str(p, gh, "ref", gref);
    val::obj_set_str(p, gh, "ref_name", ref_name);
    val::obj_set_str(p, gh, "ref_type", ref_type);
    val::obj_set_str(p, gh, "head_ref", head_ref);
    val::obj_set_str(p, gh, "base_ref", base_ref);
    val::obj_set_str(p, gh, "token", tok);
    val::obj_set_str(p, gh, "workspace", ws);
    val::obj_set_str(p, gh, "action", val::sget(p, rc.current_step));
    val::obj_set_str(p, gh, "action_path", val::sget(p, rc.action_path));
    val::obj_set_str(p, gh, "action_repository", act_repo);
    val::obj_set_str(p, gh, "action_ref", act_ref);
    val::obj_set_str(p, gh, "job", jid_s);
    val::obj_set_str(p, gh, "retention_days", ret_days);
    val::obj_set_str(p, gh, "runner_perflog", perflog);
    val::obj_set_str(p, gh, "runner_tracking_id", track_id);
    val::obj_set_str(p, gh, "server_url", server_url);
    val::obj_set_str(p, gh, "api_url", api_url);
    val::obj_set_str(p, gh, "graphql_url", gql_url);
    return gh;
}

fn apply_github_env(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: const RunnerState&, ctx_id: i64, gh_obj: i64, env_obj: i64) {
    val::obj_set_str(p, env_obj, "CI", "true");
    val::obj_set_str(p, env_obj, "ACT", "true");
    val::obj_set_str(p, env_obj, "GITHUB_ACTIONS", "true");
    val::obj_set_str(p, env_obj, "GITHUB_WORKFLOW", val::obj_get_str(p, gh_obj, "workflow"));
    val::obj_set_str(p, env_obj, "GITHUB_RUN_ATTEMPT", val::obj_get_str(p, gh_obj, "run_attempt"));
    val::obj_set_str(p, env_obj, "GITHUB_RUN_ID", val::obj_get_str(p, gh_obj, "run_id"));
    val::obj_set_str(p, env_obj, "GITHUB_RUN_NUMBER", val::obj_get_str(p, gh_obj, "run_number"));
    val::obj_set_str(p, env_obj, "GITHUB_ACTION", val::obj_get_str(p, gh_obj, "action"));
    val::obj_set_str(p, env_obj, "GITHUB_ACTION_PATH", val::obj_get_str(p, gh_obj, "action_path"));
    val::obj_set_str(p, env_obj, "GITHUB_ACTION_REPOSITORY", val::obj_get_str(p, gh_obj, "action_repository"));
    val::obj_set_str(p, env_obj, "GITHUB_ACTION_REF", val::obj_get_str(p, gh_obj, "action_ref"));
    val::obj_set_str(p, env_obj, "GITHUB_ACTOR", val::obj_get_str(p, gh_obj, "actor"));
    val::obj_set_str(p, env_obj, "GITHUB_REPOSITORY", val::obj_get_str(p, gh_obj, "repository"));
    val::obj_set_str(p, env_obj, "GITHUB_REPOSITORY_OWNER", val::obj_get_str(p, gh_obj, "repository_owner"));
    val::obj_set_str(p, env_obj, "GITHUB_EVENT_NAME", val::obj_get_str(p, gh_obj, "event_name"));
    val::obj_set_str(p, env_obj, "GITHUB_EVENT_PATH", val::obj_get_str(p, gh_obj, "event_path"));
    val::obj_set_str(p, env_obj, "GITHUB_WORKSPACE", val::obj_get_str(p, gh_obj, "workspace"));
    val::obj_set_str(p, env_obj, "GITHUB_SHA", val::obj_get_str(p, gh_obj, "sha"));
    val::obj_set_str(p, env_obj, "GITHUB_REF", val::obj_get_str(p, gh_obj, "ref"));
    val::obj_set_str(p, env_obj, "GITHUB_REF_NAME", val::obj_get_str(p, gh_obj, "ref_name"));
    val::obj_set_str(p, env_obj, "GITHUB_REF_TYPE", val::obj_get_str(p, gh_obj, "ref_type"));
    val::obj_set_str(p, env_obj, "GITHUB_JOB", val::obj_get_str(p, gh_obj, "job"));
    val::obj_set_str(p, env_obj, "GITHUB_RETENTION_DAYS", val::obj_get_str(p, gh_obj, "retention_days"));
    val::obj_set_str(p, env_obj, "RUNNER_PERFLOG", val::obj_get_str(p, gh_obj, "runner_perflog"));
    val::obj_set_str(p, env_obj, "RUNNER_TRACKING_ID", val::obj_get_str(p, gh_obj, "runner_tracking_id"));
    val::obj_set_str(p, env_obj, "GITHUB_BASE_REF", val::obj_get_str(p, gh_obj, "base_ref"));
    val::obj_set_str(p, env_obj, "GITHUB_HEAD_REF", val::obj_get_str(p, gh_obj, "head_ref"));
    val::obj_set_str(p, env_obj, "GITHUB_SERVER_URL", val::obj_get_str(p, gh_obj, "server_url"));
    val::obj_set_str(p, env_obj, "GITHUB_API_URL", val::obj_get_str(p, gh_obj, "api_url"));
    val::obj_set_str(p, env_obj, "GITHUB_GRAPHQL_URL", val::obj_get_str(p, gh_obj, "graphql_url"));

    // Artifact server env vars
    if cfg.has_artifact_server {
        var rurl: u8[>..] = [];
        if env("ACTIONS_RUNTIME_URL", rurl) && rurl.len > 0 {
            // keep from env
        } else if cfg.artifact_server_url.len > 0 {
            rurl.append(cfg.artifact_server_url);
        } else {
            format(rurl, "http://", cfg.artifact_server_addr, ":", cfg.artifact_server_port, "/");
        }
        val::obj_set_str(p, env_obj, "ACTIONS_RUNTIME_URL", rurl);
        val::obj_set_str(p, env_obj, "ACTIONS_RESULTS_URL", rurl);
        var rtok: u8[>..] = [];
        if !env("ACTIONS_RUNTIME_TOKEN", rtok) || rtok.len == 0 {
            let rid_s = val::obj_get_str(p, gh_obj, "run_id");
            let rid, ok = parse_int(rid_s, 10);
            let run_n = if ok { rid } else { 1 };
            rtok = artifacts::create_auth_token(cfg.artifact_auth_key[..], run_n, run_n, run_n);
        }
        val::obj_set_str(p, env_obj, "ACTIONS_RUNTIME_TOKEN", rtok);
    }

    // Cache server env var
    if cfg.cache_server_url.len > 0 {
        val::obj_set_str(p, env_obj, "ACTIONS_CACHE_URL", str(cfg.cache_server_url, "/"));
    }

    // ImageOS
    let rc = rs.ctxs[ctx_id];
    if rc.job_id >= 0 {
        let labels = model::job_runs_on(p, ms.jobs[rc.job_id].raw_runs_on);
        for l in labels {
            let ls = val::sget(p, l);
            if ls == "ubuntu-latest" {
                val::obj_set_str(p, env_obj, "ImageOS", "ubuntu20");
            } else if ls.len > 0 {
                var img_os: u8[>..] = [];
                var removed_dash = false;
                for c in ls {
                    if c == '.' { break; }
                    if c == '-' && !removed_dash { removed_dash = true; continue; }
                    img_os.push(c);
                }
                val::obj_set_str(p, env_obj, "ImageOS", img_os);
            }
        }
    }
}

fn build_runner_ctx(p: val::Pool&, rs: const RunnerState&, ctx_id: i64) -> i64 {
    let r = val::new_obj(p);
    let rc = rs.ctxs[ctx_id];
    if rc.env_id >= 0 && rc.env_id < rs.envs.len {
        let ee = rs.envs[rc.env_id];
        val::obj_set_str(p, r, "os", val::sget(p, ee.runner_os));
        val::obj_set_str(p, r, "arch", val::sget(p, ee.runner_arch));
        val::obj_set_str(p, r, "temp", if ee.is_host { val::sget(p, ee.host_tmp_dir) } else { "/tmp" });
        val::obj_set_str(p, r, "tool_cache", if ee.is_host { val::sget(p, ee.host_toolcache) } else { LINUX_TOOLCACHE });
    } else {
        val::obj_set_str(p, r, "os", "Linux");
        val::obj_set_str(p, r, "arch", "ARM64");
        val::obj_set_str(p, r, "temp", "/tmp");
        val::obj_set_str(p, r, "tool_cache", LINUX_TOOLCACHE);
    }
    return r;
}

// Compute workflow/step `inputs` context matching nektos/act getEvaluatorInputs.
fn build_inputs_ctx(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64,
                    gh_obj: i64, env_obj: i64, include_step_inputs: bool) -> i64 {
    let inputs = val::new_obj(p);
    let rc = rs.ctxs[ctx_id];

    // 1. workflow_call caller `with` + called workflow defaults
    if rc.caller_ctx >= 0 && rc.wf_id >= 0 {
        let caller = rs.ctxs[rc.caller_ctx];
        let caller_with = if caller.job_id >= 0 { ms.jobs[caller.job_id].raw_with } else { -1 };
        let on_node = ms.workflows[rc.wf_id].raw_on;
        var wc_inputs: i64 = -1;
        if on_node >= 0 && p.vals[on_node].kind == val::KIND_OBJ {
            let wc = val::obj_get(p, on_node, "workflow_call");
            if wc >= 0 && p.vals[wc].kind == val::KIND_OBJ {
                wc_inputs = val::obj_get(p, wc, "inputs");
            }
        }
        if wc_inputs >= 0 && p.vals[wc_inputs].kind == val::KIND_OBJ {
            var cur = p.vals[wc_inputs].first;
            while cur >= 0 {
                let ksp = p.entries[cur].key;
                let spec = p.entries[cur].val;
                let nxt = p.entries[cur].next;
                let k = str(val::sget(p, ksp));
                var v_id: i64 = -1;
                if caller_with >= 0 && p.vals[caller_with].kind == val::KIND_OBJ {
                    let cw = val::obj_get(p, caller_with, k);
                    if cw >= 0 {
                        // Evaluate using caller context
                        var caller_eval = build_eval_ctx_base(p, ms, cfg, rs, rc.caller_ctx, -1, false, "", "");
                        let ev_cw = expr::eval_val_node(p, caller_eval, cw);
                        v_id = if ev_cw >= 0 && !caller_eval.has_err { ev_cw } else { val::clone(p, cw) };
                    }
                }
                if v_id < 0 && spec >= 0 && p.vals[spec].kind == val::KIND_OBJ {
                    let def_v = val::obj_get(p, spec, "default");
                    if def_v >= 0 {
                        var def_eval = build_eval_ctx_base(p, ms, cfg, rs, ctx_id, -1, false, "", "");
                        let ev_def = expr::eval_val_node(p, def_eval, def_v);
                        v_id = if ev_def >= 0 && !def_eval.has_err { ev_def } else { val::clone(p, def_v) };
                    }
                }
                if v_id >= 0 {
                    val::obj_set(p, inputs, k, v_id);
                }
                cur = nxt;
            }
        }
    }

    // 2. INPUT_* from env_obj (for composite actions / step expressions)
    let src_env = if include_step_inputs && env_obj >= 0 { env_obj } else { rc.env_obj };
    if src_env >= 0 && p.vals[src_env].kind == val::KIND_OBJ {
        var cur = p.vals[src_env].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            let vid = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            if starts_with(k, "INPUT_") {
                var low: u8[>..] = [];
                val::lower_into(k[6..], low);
                val::obj_set(p, inputs, low, val::clone(p, vid));
            }
            cur = nxt;
        }
    }

    // 3. workflow_dispatch / direct workflow_call event.inputs + schema defaults
    let ev_name = val::obj_get_str(p, gh_obj, "event_name");
    let ev_obj = val::obj_get(p, gh_obj, "event");
    let ev_inputs = if ev_obj >= 0 && p.vals[ev_obj].kind == val::KIND_OBJ { val::obj_get(p, ev_obj, "inputs") } else { -1 };

    if rc.wf_id >= 0 && (ev_name == "workflow_dispatch" || ev_name == "workflow_call") {
        let on_node = ms.workflows[rc.wf_id].raw_on;
        var cfg_inputs: i64 = -1;
        if on_node >= 0 && p.vals[on_node].kind == val::KIND_OBJ {
            let trig = val::obj_get(p, on_node, ev_name);
            if trig >= 0 && p.vals[trig].kind == val::KIND_OBJ {
                cfg_inputs = val::obj_get(p, trig, "inputs");
            }
        }
        if cfg_inputs >= 0 && p.vals[cfg_inputs].kind == val::KIND_OBJ && (rc.caller_ctx < 0 || ev_name == "workflow_call") {
            var cur = p.vals[cfg_inputs].first;
            while cur >= 0 {
                let k = str(val::sget(p, p.entries[cur].key));
                let spec = p.entries[cur].val;
                let nxt = p.entries[cur].next;
                // Only fill if not already provided by caller
                if rc.caller_ctx < 0 || val::obj_get(p, inputs, k) < 0 {
                    var found_v: i64 = -1;
                    if ev_inputs >= 0 && p.vals[ev_inputs].kind == val::KIND_OBJ {
                        found_v = val::obj_get(p, ev_inputs, k);
                    }
                    var def_v: i64 = -1;
                    var typ_s: u8[>..] = [];
                    if spec >= 0 && p.vals[spec].kind == val::KIND_OBJ {
                        let raw_def = val::obj_get(p, spec, "default");
                        if raw_def >= 0 {
                            var def_eval = build_eval_ctx_base(p, ms, cfg, rs, ctx_id, -1, false, "", "");
                            let ev_def = expr::eval_val_node(p, def_eval, raw_def);
                            def_v = if ev_def >= 0 && !def_eval.has_err { ev_def } else { raw_def };
                        }
                        typ_s = str(val::obj_get_str(p, spec, "type"));
                    }
                    let chosen = if found_v >= 0 { found_v } else { def_v };
                    if chosen >= 0 {
                        if typ_s == "boolean" {
                            var s_val: u8[>..] = [];
                            val::scalar_to_str(p, chosen, s_val);
                            val::obj_set_bool(p, inputs, k, s_val == "true");
                        } else {
                            val::obj_set(p, inputs, k, val::clone(p, chosen));
                        }
                    } else if typ_s == "boolean" {
                        val::obj_set_bool(p, inputs, k, false);
                    } else {
                        val::obj_set_str(p, inputs, k, "");
                    }
                }
                cur = nxt;
            }
        } else if ev_inputs >= 0 && p.vals[ev_inputs].kind == val::KIND_OBJ && rc.caller_ctx < 0 {
            merge_obj_into(p, inputs, ev_inputs);
        }
    }

    return inputs;
}

// Compute workflow secrets (respecting composite no_secrets and reusable workflow secrets / inherit)
fn build_secrets_ctx(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> i64 {
    let rc = rs.ctxs[ctx_id];
    if rc.no_secrets { return val::new_obj(p); }
    if rc.caller_ctx >= 0 {
        let caller = rs.ctxs[rc.caller_ctx];
        let raw_sec = if caller.job_id >= 0 { ms.jobs[caller.job_id].raw_secrets } else { -1 };
        if raw_sec >= 0 && p.vals[raw_sec].kind == val::KIND_STR {
            if val::sget(p, p.vals[raw_sec].sval) == "inherit" {
                return val::clone(p, cfg.secrets_obj);
            }
            return val::new_obj(p);
        }
        if raw_sec >= 0 && p.vals[raw_sec].kind == val::KIND_OBJ {
            let out = val::new_obj(p);
            let caller_eval = build_eval_ctx_base(p, ms, cfg, rs, rc.caller_ctx, -1, false, "", "");
            var cur = p.vals[raw_sec].first;
            while cur >= 0 {
                let k = str(val::sget(p, p.entries[cur].key));
                let vid = p.entries[cur].val;
                let nxt = p.entries[cur].next;
                var vs: u8[>..] = [];
                val::scalar_to_str(p, vid, vs);
                let interp, _ = expr::interpolate(p, caller_eval, vs);
                val::obj_set_str(p, out, k, interp);
                cur = nxt;
            }
            return out;
        }
        return val::new_obj(p);
    }
    return if cfg.secrets_obj >= 0 { val::clone(p, cfg.secrets_obj) } else { val::new_obj(p) };
}

// Build base expr::EvalContext without caller recursion issues (helper for build_inputs_ctx / build_secrets_ctx)
fn build_eval_ctx_base(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64,
                       override_env: i64, is_step: bool, step_action_repo: const u8[:], step_action_ref: const u8[:]) -> expr::EvalContext {
    let rc = rs.ctxs[ctx_id];
    let root = val::new_obj(p);
    let gh = build_github_ctx(p, ms, cfg, rs, ctx_id, step_action_repo, step_action_ref);
    val::obj_set(p, root, "github", gh);

    let use_env = if override_env >= 0 { override_env } else if rc.env_obj >= 0 { rc.env_obj } else { val::new_obj(p) };
    val::obj_set(p, root, "env", use_env);

    // job context: status + services
    var job_st: i32 = 1; // success
    var job_st_s = "success";
    if rc.cancelled {
        job_st = 3;
        job_st_s = "cancelled";
    } else if rc.step_results_obj >= 0 {
        var sc = p.vals[rc.step_results_obj].first;
        while sc >= 0 {
            let sr = p.entries[sc].val;
            if val::obj_get_str(p, sr, "conclusion") == "failure" {
                job_st = 2;
                job_st_s = "failure";
                break;
            }
            sc = p.entries[sc].next;
        }
    }
    let job_ctx = val::new_obj(p);
    val::obj_set_str(p, job_ctx, "status", job_st_s);
    if rc.env_id >= 0 && rc.env_id < rs.envs.len && rs.envs[rc.env_id].services_ctx_obj >= 0 {
        val::obj_set(p, job_ctx, "services", rs.envs[rc.env_id].services_ctx_obj);
    }
    val::obj_set(p, root, "job", job_ctx);

    val::obj_set(p, root, "steps", if rc.step_results_obj >= 0 { rc.step_results_obj } else { val::new_obj(p) });
    val::obj_set(p, root, "runner", build_runner_ctx(p, rs, ctx_id));
    val::obj_set(p, root, "vars", if cfg.vars_obj >= 0 { cfg.vars_obj } else { val::new_obj(p) });
    val::obj_set(p, root, "matrix", if rc.matrix_obj >= 0 { rc.matrix_obj } else { val::new_obj(p) });

    // strategy context
    let strat_ctx = val::new_obj(p);
    if rc.job_id >= 0 {
        let rs_node = ms.jobs[rc.job_id].raw_strategy;
        if rs_node >= 0 && p.vals[rs_node].kind == val::KIND_OBJ {
            val::obj_set_bool(p, strat_ctx, "fail-fast", val::obj_get_bool(p, rs_node, "fail-fast", true));
            val::obj_set_int(p, strat_ctx, "max-parallel", val::obj_get_int(p, rs_node, "max-parallel", 4));
        }
    }
    val::obj_set(p, root, "strategy", strat_ctx);

    // needs context (direct needs exposed in `needs.*`; transitive needs determine jobSuccess/jobFailure)
    let needs_ctx = val::new_obj(p);
    var needs_all_ok = true;
    var needs_any_fail = false;
    if rc.wf_id >= 0 && rc.job_id >= 0 {
        let deps = model::job_needs(p, ms.jobs[rc.job_id]);
        var queue: i64[>..] = [];
        var visited: i64[>..] = [];
        for d in deps {
            let dname = str(val::sget(p, d));
            let djid = model::workflow_find_job(p, ms, rc.wf_id, dname);
            if djid >= 0 {
                let djob = ms.jobs[djid];
                let dres = str(val::sget(p, djob.result));
                let item = val::new_obj(p);
                val::obj_set_str(p, item, "result", dres);
                val::obj_set(p, item, "outputs", if djob.outputs_val >= 0 { djob.outputs_val } else { val::new_obj(p) });
                val::obj_set(p, needs_ctx, dname, item);
                queue.push(djid);
                visited.push(djid);
            }
        }
        var qi: i64 = 0;
        while qi < queue.len {
            let cur_jid = queue[qi];
            qi += 1;
            let cjob = ms.jobs[cur_jid];
            let cres = val::sget(p, cjob.result);
            if cres != "success" {
                needs_all_ok = false;
            }
            if cres == "failure" {
                needs_any_fail = true;
            }
            let pdeps = model::job_needs(p, cjob);
            for pd in pdeps {
                let pjid = model::workflow_find_job(p, ms, rc.wf_id, val::sget(p, pd));
                if pjid >= 0 {
                    var seen = false;
                    for vj in visited {
                        if vj == pjid { seen = true; break; }
                    }
                    if !seen {
                        visited.push(pjid);
                        queue.push(pjid);
                    }
                }
            }
        }
    }
    val::obj_set(p, root, "needs", needs_ctx);

    // jobs context (only for reusable workflow_call output mapping)
    var has_jobs = false;
    if rc.caller_ctx >= 0 && rc.wf_id >= 0 {
        has_jobs = true;
        let wf = ms.workflows[rc.wf_id];
        let jobs_ctx = val::new_obj(p);
        for j in wf.job_start..wf.job_start + wf.job_count {
            let jname = str(val::sget(p, ms.jobs[j].job_id));
            let jitem = val::new_obj(p);
            val::obj_set(p, jitem, "outputs", if ms.jobs[j].outputs_val >= 0 { ms.jobs[j].outputs_val } else { val::new_obj(p) });
            val::obj_set(p, jobs_ctx, jname, jitem);
        }
        val::obj_set(p, root, "jobs", jobs_ctx);
    }

    // Secrets (non-recursive fast path: if no_secrets empty, else cfg.secrets_obj)
    val::obj_set(p, root, "secrets", if rc.no_secrets { val::new_obj(p) } else if cfg.secrets_obj >= 0 { cfg.secrets_obj } else { val::new_obj(p) });

    var d_cid = val::Str { .. };
    var d_node = val::Str { .. };
    var d_ep = docker::Endpoint { .. };
    if rc.env_id >= 0 && rc.env_id < rs.envs.len {
        let ee = rs.envs[rc.env_id];
        if !ee.is_host && ee.active && ee.container_id.len > 0 {
            d_cid = ee.container_id;
            d_node = ee.node_path;
            d_ep = ee.docker_ep;
        }
    }

    return expr::EvalContext {
        root_obj: root,
        has_jobs: has_jobs,
        is_step: is_step,
        job_status: job_st,
        needs_all_success: needs_all_ok,
        needs_any_failure: needs_any_fail,
        workdir: val::intern(p, cfg.workdir),
        docker_cid: d_cid,
        docker_node: d_node,
        docker_ep: d_ep,
        ..
    };
}

// Full expression evaluation context (with full workflow_call inputs & secrets).
fn build_eval_ctx(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64,
                  override_env: i64, is_step: bool, include_step_inputs: bool,
                  step_action_repo: const u8[:], step_action_ref: const u8[:]) -> expr::EvalContext {
    var ec = build_eval_ctx_base(p, ms, cfg, rs, ctx_id, override_env, is_step, step_action_repo, step_action_ref);
    let gh = val::obj_get(p, ec.root_obj, "github");
    let use_env = val::obj_get(p, ec.root_obj, "env");
    let inputs = build_inputs_ctx(p, ms, cfg, rs, ctx_id, gh, use_env, include_step_inputs);
    val::obj_set(p, ec.root_obj, "inputs", inputs);
    let secrets = build_secrets_ctx(p, ms, cfg, rs, ctx_id);
    val::obj_set(p, ec.root_obj, "secrets", secrets);
    return ec;
}

// Container & credentials helpers
fn get_job_container_spec(p: const val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> i64 {
    let rc = rs.ctxs[ctx_id];
    if rc.job_id < 0 { return -1; }
    return ms.jobs[rc.job_id].raw_container;
}

fn get_container_image(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> u8[>..] {
    let cnode = get_job_container_spec(p, ms, cfg, rs, ctx_id);
    if cnode < 0 { return str(""); }
    let ec = build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
    if p.vals[cnode].kind == val::KIND_STR {
        let out, _ = expr::interpolate(p, ec, val::sget(p, p.vals[cnode].sval));
        return out;
    }
    if p.vals[cnode].kind == val::KIND_OBJ {
        let img = val::obj_get_str(p, cnode, "image");
        let out, _ = expr::interpolate(p, ec, img);
        return out;
    }
    return str("");
}

fn get_runs_on_labels(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> val::Str[>..] {
    var out: val::Str[>..] = [];
    let rc = rs.ctxs[ctx_id];
    if rc.job_id < 0 { return out; }
    let raw = ms.jobs[rc.job_id].raw_runs_on;
    if raw < 0 { return out; }
    var ec = build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
    let ev = expr::eval_val_node(p, ec, raw);
    let node = if ev >= 0 && !ec.has_err { ev } else { raw };
    return model::job_runs_on(p, node);
}

fn get_runs_on_image(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> u8[>..] {
    let labels = get_runs_on_labels(p, ms, cfg, rs, ctx_id);
    for l in labels {
        var low: u8[>..] = [];
        val::lower_into(val::sget(p, l), low);
        let img = val::obj_get_str(p, cfg.platforms_obj, low);
        if img.len > 0 { return str(img); }
    }
    return str("");
}

fn get_platform_image(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> u8[>..] {
    let ci = get_container_image(p, ms, cfg, rs, ctx_id);
    if ci.len > 0 { return ci; }
    return get_runs_on_image(p, ms, cfg, rs, ctx_id);
}

fn is_job_host_env(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64) -> bool {
    let ci = get_container_image(p, ms, cfg, rs, ctx_id);
    if ci.len > 0 { return false; }
    let plat = get_runs_on_image(p, ms, cfg, rs, ctx_id);
    return is_host_platform(plat);
}

fn handle_credentials(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: RunnerState&, ctx_id: i64,
                      creds_obj: i64, is_service: bool) -> u8[>..], u8[>..], u8[>..] {
    var user = str(if !is_service { val::obj_get_str(p, cfg.secrets_obj, "DOCKER_USERNAME") } else { "" });
    var pass = str(if !is_service { val::obj_get_str(p, cfg.secrets_obj, "DOCKER_PASSWORD") } else { "" });
    if creds_obj < 0 || p.vals[creds_obj].kind != val::KIND_OBJ {
        return user, pass, str("");
    }
    if p.vals[creds_obj].count != 2 {
        return str(""), str(""), str("invalid property count for key 'credentials:'");
    }
    let raw_u = str(val::obj_get_str(p, creds_obj, "username"));
    let raw_p = str(val::obj_get_str(p, creds_obj, "password"));
    let ec = build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
    let iu, _ = expr::interpolate(p, ec, raw_u);
    if iu.len == 0 {
        let pfx = if is_service { "failed to interpolate credentials.username" } else { "failed to interpolate container.credentials.username" };
        return str(""), str(""), str(pfx);
    }
    let ip, _ = expr::interpolate(p, ec, raw_p);
    if ip.len == 0 {
        let pfx = if is_service { "failed to interpolate credentials.password" } else { "failed to interpolate container.credentials.password" };
        return str(""), str(""), str(pfx);
    }
    return iu, ip, str("");
}

// Parse port spec like "8080:80", "127.0.0.1:8080:80/tcp", "5432" into ExposedPorts + PortBindings.
fn add_port_spec(p: val::Pool&, exposed_obj: i64, bindings_obj: i64, raw_spec: const u8[:]) {
    var spec = trim(raw_spec);
    if spec.len == 0 { return; }
    let sl = find(spec, "/");
    let proto = if sl >= 0 { spec[sl + 1..] } else { "tcp" };
    if sl >= 0 { spec = spec[..sl]; }
    // Split by ':'
    var host_ip: u8[>..] = [];
    var host_port: u8[>..] = [];
    var cont_port: u8[>..] = [];
    let c1 = find(spec, ":");
    if c1 < 0 {
        cont_port.append(spec);
    } else {
        let rest = spec[c1 + 1..];
        let c2 = find(rest, ":");
        if c2 < 0 {
            host_port.append(spec[..c1]);
            cont_port.append(rest);
        } else {
            host_ip.append(spec[..c1]);
            host_port.append(rest[..c2]);
            cont_port.append(rest[c2 + 1..]);
        }
    }
    let key = str(cont_port, "/", proto);
    val::obj_set(p, exposed_obj, key, val::new_obj(p));
    var arr = val::obj_get(p, bindings_obj, key);
    if arr < 0 { arr = val::new_arr(p); val::obj_set(p, bindings_obj, key, arr); }
    let bind_item = val::new_obj(p);
    val::obj_set_str(p, bind_item, "HostIp", host_ip);
    val::obj_set_str(p, bind_item, "HostPort", host_port);
    val::arr_push(p, arr, bind_item);
}

fn docker_socket_mount_path(sock: const u8[:]) -> u8[>..] {
    if sock.len == 0 { return str("/var/run/docker.sock"); }
    let idx = find(sock, "://");
    if idx >= 0 {
        let scheme = sock[..idx];
        if val::eq_fold(scheme, "unix") { return str(sock[idx + 3..]); }
        return str("/var/run/docker.sock");
    }
    return str(sock);
}

fn add_binds_and_mounts(p: val::Pool&, ms: const model::Store&, cfg: const Config&, rs: const RunnerState&, ctx_id: i64,
                        binds_arr: i64, mounts_arr: i64, include_job_vols: bool) {
    let rc = rs.ctxs[ctx_id];
    let cname = rc_job_container_name(p, ms, cfg, rs, ctx_id);

    // Mount docker socket unless disabled with "-"
    if cfg.container_daemon_socket != "-" {
        let dpath = docker_socket_mount_path(cfg.container_daemon_socket);
        val::arr_push(p, binds_arr, val::new_str(p, str(dpath, ":/var/run/docker.sock")));
    }

    if rc.env_id >= 0 && rc.env_id < rs.envs.len && rs.envs[rc.env_id].is_host {
        let ee = rs.envs[rc.env_id];
        val::arr_push(p, binds_arr, val::new_str(p, str(val::sget(p, ee.act_path), ":", LINUX_ACT_PATH)));
        val::arr_push(p, binds_arr, val::new_str(p, str(cfg.workdir, ":", cfg.workdir)));
        return;
    }

    // Named volumes: act-toolcache, <name>-env
    let m1 = val::new_obj(p);
    val::obj_set_str(p, m1, "Type", "volume");
    val::obj_set_str(p, m1, "Source", "act-toolcache");
    val::obj_set_str(p, m1, "Target", LINUX_TOOLCACHE);
    val::arr_push(p, mounts_arr, m1);

    let m2 = val::new_obj(p);
    val::obj_set_str(p, m2, "Type", "volume");
    val::obj_set_str(p, m2, "Source", str(cname, "-env"));
    val::obj_set_str(p, m2, "Target", LINUX_ACT_PATH);
    val::arr_push(p, mounts_arr, m2);

    // Job container.volumes
    if include_job_vols && rc.job_id >= 0 {
        let cnode = ms.jobs[rc.job_id].raw_container;
        if cnode >= 0 && p.vals[cnode].kind == val::KIND_OBJ {
            let vols = val::obj_get(p, cnode, "volumes");
            if vols >= 0 && p.vals[vols].kind == val::KIND_ARR {
                var vc = p.vals[vols].first;
                while vc >= 0 {
                    let vs = str(val::as_str(p, p.entries[vc].val));
                    let nxt = p.entries[vc].next;
                    let col = find(vs, ":");
                    if col < 0 || starts_with(vs, "/") {
                        val::arr_push(p, binds_arr, val::new_str(p, vs));
                    } else {
                        let mv = val::new_obj(p);
                        val::obj_set_str(p, mv, "Type", "volume");
                        val::obj_set_str(p, mv, "Source", vs[..col]);
                        val::obj_set_str(p, mv, "Target", vs[col + 1..]);
                        val::arr_push(p, mounts_arr, mv);
                    }
                    vc = nxt;
                }
            }
        }
    }

    // Workspace bind or named volume
    if cfg.bind_workdir {
        val::arr_push(p, binds_arr, val::new_str(p, str(cfg.workdir, ":", cfg.workdir)));
    } else {
        let m3 = val::new_obj(p);
        val::obj_set_str(p, m3, "Type", "volume");
        val::obj_set_str(p, m3, "Source", cname);
        val::obj_set_str(p, m3, "Target", cfg.workdir);
        val::arr_push(p, mounts_arr, m3);
    }
}

// Copy a single file into either Host act_path/dir or Docker container dir.
fn copy_file_to_env(p: const val::Pool&, ee: const ExecEnv&, dir: const u8[:], rel_name: const u8[:], mode: i32, content: const u8[:]) -> u8[>..] {
    if ee.is_host {
        let full = val::path_join(dir, rel_name);
        let _ = val::mkdir_all(val::path_dir(full));
        if !write_file(full, content) {
            return str("failed to write host file: ", full);
        }
        let _ = chmod(full, mode);
        return str("");
    }
    var archive: u8[>..] = [];
    // Ensure parent dir inside tar has permissive mode 0777 so non-root users can access/write
    let rel_dir = val::path_dir(rel_name);
    if rel_dir.len > 0 && rel_dir != "." {
        tar::append_dir_entry(archive, rel_dir, 511); // 0777
    }
    tar::append_file_bytes(archive, rel_name, mode, content);
    tar::finish(archive);
    let cid = val::sget(p, ee.container_id);
    let err = docker::container_put_archive(ee.docker_ep, cid, dir, archive);
    if err.len > 0 && find(err, "read-only") >= 0 {
        // Fallback for --read-only containers writing into a writable mounted volume (e.g. /var/run/act)
        let full_dst = val::path_join(dir, rel_name);
        let parent_d = val::path_dir(full_dst);
        var b64: u8[>..] = [];
        base64::encode(b64, content);
        var tp = val::Pool { .. };
        let cmd = val::new_arr(tp);
        val::arr_push(tp, cmd, val::new_str(tp, "sh"));
        val::arr_push(tp, cmd, val::new_str(tp, "-c"));
        let script = if content.len == 0 {
            str("mkdir -p '", parent_d, "' && : > '", full_dst, "' && chmod ", if mode == 493 { "0755" } else if mode == 438 { "0666" } else { "0644" }, " '", full_dst, "'")
        } else {
            str("mkdir -p '", parent_d, "' && printf '%s' '", b64, "' | base64 -d > '", full_dst, "' && chmod ", if mode == 493 { "0755" } else if mode == 438 { "0666" } else { "0644" }, " '", full_dst, "'")
        };
        val::arr_push(tp, cmd, val::new_str(tp, script));
        var so: u8[>..] = [];
        var se: u8[>..] = [];
        let ec, xerr = docker::exec_run(ee.docker_ep, cid, cmd, -1, tp, "", "0", so, se);
        if xerr.len == 0 && ec == 0 { return str(""); }
    }
    return err;
}

// Copy multiple empty/text files into act_path in a single tar PUT (or host writes).
fn copy_workflow_cmd_files(p: const val::Pool&, ee: const ExecEnv&) -> u8[>..] {
    let files: (const u8[:])[5] = [
        "workflow/outputcmd.txt",
        "workflow/statecmd.txt",
        "workflow/pathcmd.txt",
        "workflow/envs.txt",
        "workflow/SUMMARY.md",
    ];
    let ap = val::sget(p, ee.act_path);
    if ee.is_host {
        let wf_dir = val::path_join(ap, "workflow");
        let _ = val::mkdir_all(wf_dir);
        for f in files {
            let full = val::path_join(ap, f);
            let _ = write_file(full, "");
            let _ = chmod(full, 438); // 0666
        }
        return str("");
    }
    var archive: u8[>..] = [];
    tar::append_dir_entry(archive, "workflow", 511); // 0777
    for f in files {
        tar::append_file_bytes(archive, f, 438, ""); // 0666
    }
    tar::finish(archive);
    let cid = val::sget(p, ee.container_id);
    let err = docker::container_put_archive(ee.docker_ep, cid, ap, archive);
    if err.len > 0 && find(err, "read-only") >= 0 {
        var tp = val::Pool { .. };
        let cmd = val::new_arr(tp);
        val::arr_push(tp, cmd, val::new_str(tp, "sh"));
        val::arr_push(tp, cmd, val::new_str(tp, "-c"));
        let sc = str("mkdir -p '", ap, "/workflow' && chmod 0777 '", ap, "/workflow' && for f in outputcmd.txt statecmd.txt pathcmd.txt envs.txt SUMMARY.md; do : > '", ap, "/workflow/'\"$f\" && chmod 0666 '", ap, "/workflow/'\"$f\"; done");
        val::arr_push(tp, cmd, val::new_str(tp, sc));
        var so: u8[>..] = [];
        var se: u8[>..] = [];
        let ec, xerr = docker::exec_run(ee.docker_ep, cid, cmd, -1, tp, "", "0", so, se);
        if xerr.len == 0 && ec == 0 { return str(""); }
    }
    return err;
}

fn read_file_from_env(p: const val::Pool&, ee: const ExecEnv&, full_path: const u8[:], out: u8[>..]&) -> bool {
    if ee.is_host {
        return read_file(full_path, out);
    }
    return docker::read_file_from_container(ee.docker_ep, val::sget(p, ee.container_id), full_path, out);
}

fn copy_dir_to_env(p: const val::Pool&, ee: const ExecEnv&, host_src_dir: const u8[:], dest_dir: const u8[:], use_gitignore: bool) -> u8[>..] {
    if ee.is_host {
        // On host env, if dest_dir == host_src_dir, nothing to copy!
        if val::path_clean(host_src_dir) == val::path_clean(dest_dir) {
            return str("");
        }
        var archive: u8[>..] = [];
        if !tar::pack_dir(host_src_dir, "", use_gitignore, false, archive) {
            return str("failed to pack directory: ", host_src_dir);
        }
        let _ = val::mkdir_all(dest_dir);
        if !tar::extract_to_dir(archive, dest_dir) {
            return str("failed to extract directory to: ", dest_dir);
        }
        return str("");
    }
    let cid = val::sget(p, ee.container_id);
    // Ensure destination directory exists inside container
    var tp = val::Pool { .. };
    let cmd = val::new_arr(tp);
    val::arr_push(tp, cmd, val::new_str(tp, "mkdir"));
    val::arr_push(tp, cmd, val::new_str(tp, "-p"));
    val::arr_push(tp, cmd, val::new_str(tp, dest_dir));
    var so: u8[>..] = [];
    var se: u8[>..] = [];
    let _, _ = docker::exec_run(ee.docker_ep, cid, cmd, -1, tp, "", "0", so, se);

    var archive: u8[>..] = [];
    if !tar::pack_dir(host_src_dir, "", use_gitignore, false, archive) {
        return str("failed to pack directory: ", host_src_dir);
    }
    return docker::container_put_archive(ee.docker_ep, cid, dest_dir, archive);
}

fn encode_registry_auth(u: const u8[:], pw: const u8[:]) -> u8[>..] {
    if u.len == 0 && pw.len == 0 { return str(""); }
    var p = val::Pool { .. };
    let obj = val::new_obj(p);
    val::obj_set_str(p, obj, "username", u);
    val::obj_set_str(p, obj, "password", pw);
    var j: u8[>..] = [];
    val::to_json(p, obj, j, 0, false);
    var b64: u8[>..] = [];
    crypto::b64url_encode(j, b64);
    return b64;
}

// Start either HostEnvironment or Docker job container + service containers.
fn start_env(p: val::Pool&, ms: const model::Store&, cfg: const Config&, lg: logger::Logger&, rs: RunnerState&, ctx_id: i64) -> u8[>..] {
    let is_host = is_job_host_env(p, ms, cfg, rs, ctx_id);
    let env_id = rs.envs.len;
    rs.envs.push(ExecEnv { is_host: is_host, service_cids_arr: val::new_arr(p), .. });
    rs.ctxs[ctx_id].env_id = env_id;

    if cfg.dryrun {
        rs.envs[env_id].active = true;
        rs.envs[env_id].act_path = val::intern(p, LINUX_ACT_PATH);
        rs.envs[env_id].workspace_path = val::intern(p, cfg.workdir);
        rs.envs[env_id].runner_os = val::intern(p, "Linux");
        rs.envs[env_id].runner_arch = val::intern(p, "ARM64");
        return str("");
    }

    if is_host {
        let cache_dir = resolve_action_cache_dir(cfg);
        var rb: u8[8] = [0; 8];
        let _ = random_bytes(rb[..]);
        var rhex: u8[>..] = [];
        crypto::hex_encode(rb[..], rhex);
        let misc = val::path_join(cache_dir, rhex);
        let act_p = val::path_join(misc, "act");
        let tmp_p = val::path_join(misc, "tmp");
        let tc_p = val::path_join(cache_dir, "tool_cache");
        let _ = val::mkdir_all(act_p);
        let _ = val::mkdir_all(tmp_p);
        let _ = val::mkdir_all(tc_p);

        var hos: u8[>..] = [];
        var harch: u8[>..] = [];
        host_os(hos);
        host_arch(harch);

        rs.envs[env_id].active = true;
        rs.envs[env_id].host_misc_dir = val::intern(p, misc);
        rs.envs[env_id].host_tmp_dir = val::intern(p, tmp_p);
        rs.envs[env_id].host_toolcache = val::intern(p, tc_p);
        rs.envs[env_id].act_path = val::intern(p, act_p);
        rs.envs[env_id].workspace_path = val::intern(p, cfg.workdir);
        rs.envs[env_id].runner_os = val::intern(p, map_host_os_to_runner(hos));
        rs.envs[env_id].runner_arch = val::intern(p, map_arch_to_runner(harch));
        rs.envs[env_id].node_path = val::intern(p, "node");

        // Populate RUNNER_* and inherit host process env without overriding rc.env_obj
        let env_obj = rs.ctxs[ctx_id].env_obj;
        val::obj_set_str(p, env_obj, "RUNNER_OS", val::sget(p, rs.envs[env_id].runner_os));
        val::obj_set_str(p, env_obj, "RUNNER_ARCH", val::sget(p, rs.envs[env_id].runner_arch));
        val::obj_set_str(p, env_obj, "RUNNER_TEMP", tmp_p);
        val::obj_set_str(p, env_obj, "RUNNER_TOOL_CACHE", tc_p);

        var all_env: u8[>..] = [];
        env_all(all_env);
        var pos: i64 = 0;
        while pos < all_env.len {
            var nl = pos;
            while nl < all_env.len && all_env[nl] != 0 { nl += 1; }
            let line = all_env[pos..nl];
            let eq = find(line, "=");
            if eq > 0 {
                let k = line[..eq];
                let v = line[eq + 1..];
                if !val::obj_has(p, env_obj, k) {
                    val::obj_set_str(p, env_obj, k, v);
                }
            }
            pos = nl + 1;
        }

        let cerr = copy_file_to_env(p, rs.envs[env_id], act_p, "workflow/event.json", 420, rs.event_json);
        if cerr.len > 0 { return cerr; }
        let _ = copy_file_to_env(p, rs.envs[env_id], act_p, "workflow/envs.txt", 438, "");
        return str("");
    }

    // ---- Docker Container Mode ----
    {
        let derr = ensure_docker_ep(cfg, rs.envs[env_id]);
        if derr.len > 0 { return str(derr); }
    }

    let image = get_platform_image(p, ms, cfg, rs, ctx_id);
    if image.len == 0 {
        return str("no container image found for platform");
    }

    // Validate & interpolate container credentials
    let cnode = get_job_container_spec(p, ms, cfg, rs, ctx_id);
    let c_creds = if cnode >= 0 && p.vals[cnode].kind == val::KIND_OBJ { val::obj_get(p, cnode, "credentials") } else { -1 };
    let c_user, c_pass, cred_err = handle_credentials(p, ms, cfg, rs, ctx_id, c_creds, false);
    if cred_err.len > 0 {
        return str("failed to handle credentials: ", cred_err);
    }

    logger::info(lg, str("🚀  Start image=", image));

    let cname = rc_job_container_name(p, ms, cfg, rs, ctx_id);
    rs.envs[env_id].container_name = val::intern(p, cname);
    rs.envs[env_id].act_path = val::intern(p, LINUX_ACT_PATH);
    rs.envs[env_id].workspace_path = val::intern(p, cfg.workdir);
    rs.envs[env_id].runner_os = val::intern(p, "Linux");
    let rarch = detect_container_runner_arch(cfg, rs.envs[env_id].docker_ep);
    rs.envs[env_id].runner_arch = val::intern(p, rarch);
    rs.envs[env_id].job_env_vol = val::intern(p, str(cname, "-env"));
    rs.envs[env_id].job_work_vol = val::intern(p, cname);
    rs.envs[env_id].services_ctx_obj = val::new_obj(p);

    let rc = rs.ctxs[ctx_id];
    let raw_services = if rc.job_id >= 0 { ms.jobs[rc.job_id].raw_services } else { -1 };
    let has_services = raw_services >= 0 && p.vals[raw_services].kind == val::KIND_OBJ && p.vals[raw_services].count > 0;

    // Network name
    var net_name = if cfg.network_mode.len > 0 { str(cfg.network_mode) } else { str("host") };
    var create_net = false;
    if has_services {
        let jid_s = val::sget(p, ms.jobs[rc.job_id].job_id);
        net_name = str(cname, "-", jid_s, "-network");
        create_net = true;
    }
    rs.envs[env_id].network_name = val::intern(p, net_name);
    rs.envs[env_id].created_network = create_net;

    // Enforce --container-options-policy for workflow container & services
    let restrict_opts, pol_err = docker_policy::should_restrict(cfg.container_options_policy, cfg.container_daemon_socket);
    if pol_err.len > 0 { return pol_err; }
    if restrict_opts && cnode >= 0 && p.vals[cnode].kind == val::KIND_OBJ {
        let cvols = val::obj_get(p, cnode, "volumes");
        let verr = docker_policy::check_workflow_volumes("container.volumes", p, cvols);
        if verr.len > 0 { return verr; }
    }

    // 1. Pull job image if needed
    let has_img = docker::image_exists(rs.envs[env_id].docker_ep, image, cfg.container_arch);
    if cfg.force_pull || !has_img {
        logger::info(lg, str("  🐳  docker pull image=", image));
        let perr = docker::image_pull(rs.envs[env_id].docker_ep, image, cfg.container_arch, encode_registry_auth(c_user, c_pass));
        if perr.len > 0 { return perr; }
    }

    // 2. Create job bridge network if services exist
    if create_net {
        let nerr = docker::network_ensure(rs.envs[env_id].docker_ep, net_name);
        if nerr.len > 0 { return nerr; }
    }

    // 3. Start service containers
    if has_services {
        let ec_svc = build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
        var sc = p.vals[raw_services].first;
        while sc >= 0 {
            let sid = str(val::sget(p, p.entries[sc].key));
            let spec = p.entries[sc].val;
            let nxt = p.entries[sc].next;
            if spec >= 0 && p.vals[spec].kind == val::KIND_OBJ {
                let raw_simg = str(val::obj_get_str(p, spec, "image"));
                let simg, _ = expr::interpolate(p, ec_svc, raw_simg);
                if simg.len == 0 {
                    logger::info(lg, str("The service '", sid, "' will not be started because the container definition has an empty image."));
                    sc = nxt;
                    continue;
                }
                let s_creds = val::obj_get(p, spec, "credentials");
                let su, sp, serr = handle_credentials(p, ms, cfg, rs, ctx_id, s_creds, true);
                if serr.len > 0 { return str("failed to handle service ", sid, " credentials: ", serr); }

                let shas = docker::image_exists(rs.envs[env_id].docker_ep, simg, cfg.container_arch);
                if cfg.force_pull || !shas {
                    logger::info(lg, str("  🐳  docker pull service image=", simg));
                    let perr = docker::image_pull(rs.envs[env_id].docker_ep, simg, cfg.container_arch, encode_registry_auth(su, sp));
                    if perr.len > 0 { return perr; }
                }

                let svc_cname = create_container_name(cname, sid);
                docker::container_remove(rs.envs[env_id].docker_ep, svc_cname, true, true);

                let scfg = val::new_obj(p);
                let shc = val::new_obj(p);
                let senv = val::new_arr(p);
                let sbinds = val::new_arr(p);
                let smounts = val::new_arr(p);
                let sexposed = val::new_obj(p);
                let sportb = val::new_obj(p);

                val::obj_set_str(p, scfg, "Image", simg);
                val::obj_set_str(p, scfg, "WorkingDir", cfg.workdir);

                // Service env
                let se_obj = val::obj_get(p, spec, "env");
                if se_obj >= 0 && p.vals[se_obj].kind == val::KIND_OBJ {
                    var ec2 = p.vals[se_obj].first;
                    while ec2 >= 0 {
                        let ek = str(val::sget(p, p.entries[ec2].key));
                        var evs: u8[>..] = [];
                        val::scalar_to_str(p, p.entries[ec2].val, evs);
                        let einterp, _ = expr::interpolate(p, ec_svc, evs);
                        val::arr_push(p, senv, val::new_str(p, str(ek, "=", einterp)));
                        ec2 = p.entries[ec2].next;
                    }
                }

                // Service volumes
                let svols = val::obj_get(p, spec, "volumes");
                if svols >= 0 && p.vals[svols].kind == val::KIND_ARR {
                    let interp_svols = val::new_arr(p);
                    var vc = p.vals[svols].first;
                    while vc >= 0 {
                        var vs: u8[>..] = [];
                        val::scalar_to_str(p, p.entries[vc].val, vs);
                        let iv, _ = expr::interpolate(p, ec_svc, vs);
                        val::arr_push(p, interp_svols, val::new_str(p, iv));
                        let col = find(iv, ":");
                        if col < 0 || starts_with(iv, "/") {
                            val::arr_push(p, sbinds, val::new_str(p, iv));
                        } else {
                            let mv = val::new_obj(p);
                            val::obj_set_str(p, mv, "Type", "volume");
                            val::obj_set_str(p, mv, "Source", iv[..col]);
                            val::obj_set_str(p, mv, "Target", iv[col + 1..]);
                            val::arr_push(p, smounts, mv);
                        }
                        vc = p.entries[vc].next;
                    }
                    if restrict_opts {
                        let sverr = docker_policy::check_workflow_volumes(str("services.", sid, ".volumes"), p, interp_svols);
                        if sverr.len > 0 { return sverr; }
                    }
                }

                // Service ports
                let sports = val::obj_get(p, spec, "ports");
                let svc_ports_ctx = val::new_obj(p);
                if sports >= 0 && p.vals[sports].kind == val::KIND_ARR {
                    var pc = p.vals[sports].first;
                    while pc >= 0 {
                        var ps: u8[>..] = [];
                        val::scalar_to_str(p, p.entries[pc].val, ps);
                        let ip, _ = expr::interpolate(p, ec_svc, ps);
                        add_port_spec(p, sexposed, sportb, ip);
                        let col = find(ip, ":");
                        if col > 0 {
                            val::obj_set_str(p, svc_ports_ctx, ip[col + 1..], ip[..col]);
                        }
                        pc = p.entries[pc].next;
                    }
                }

                // Service options
                let raw_sopts = str(val::obj_get_str(p, spec, "options"));
                if raw_sopts.len > 0 {
                    let sopts, _ = expr::interpolate(p, ec_svc, raw_sopts);
                    if restrict_opts {
                        let oerr = docker_policy::check_restricted_options_str(sopts, net_name);
                        if oerr.len > 0 { return oerr; }
                    }
                    docker::apply_container_options(p, scfg, shc, senv, sbinds, sopts, smounts);
                }
                docker_policy::keep_operator_cap_drop(p, shc, cfg.cap_drop_arr);

                val::obj_set(p, scfg, "Env", senv);
                val::obj_set(p, scfg, "ExposedPorts", sexposed);
                val::obj_set(p, shc, "Binds", sbinds);
                if val::arr_len(p, smounts) > 0 { val::obj_set(p, shc, "Mounts", smounts); }
                val::obj_set(p, shc, "PortBindings", sportb);
                if val::obj_get(p, shc, "NetworkMode") < 0 {
                    val::obj_set_str(p, shc, "NetworkMode", net_name);
                }
                if cfg.privileged { val::obj_set_bool(p, shc, "Privileged", true); }
                val::obj_set(p, scfg, "HostConfig", shc);

                // Network alias = sid
                let net_cfg = val::new_obj(p);
                let eps_cfg = val::new_obj(p);
                let ep_item = val::new_obj(p);
                let aliases = val::new_arr(p);
                val::arr_push(p, aliases, val::new_str(p, sid));
                val::obj_set(p, ep_item, "Aliases", aliases);
                val::obj_set(p, eps_cfg, net_name, ep_item);
                val::obj_set(p, net_cfg, "EndpointsConfig", eps_cfg);
                val::obj_set(p, scfg, "NetworkingConfig", net_cfg);

                var sjson: u8[>..] = [];
                val::to_json(p, scfg, sjson, 0, false);
                let scid, cerr = docker::container_create(rs.envs[env_id].docker_ep, svc_cname, sjson, cfg.container_arch);
                if cerr.len > 0 { return cerr; }
                let st_err = docker::container_start(rs.envs[env_id].docker_ep, scid);
                if st_err.len > 0 {
                    docker::container_remove(rs.envs[env_id].docker_ep, scid, true, true);
                    return st_err;
                }
                val::arr_push(p, rs.envs[env_id].service_cids_arr, val::new_str(p, scid));

                let sctx = val::new_obj(p);
                val::obj_set_str(p, sctx, "id", scid);
                val::obj_set_str(p, sctx, "network", net_name);
                val::obj_set(p, sctx, "ports", svc_ports_ctx);
                val::obj_set(p, rs.envs[env_id].services_ctx_obj, sid, sctx);
            }
            sc = nxt;
        }
    }

    // 4. Create & start job container (reuse existing if reuse_containers)
    var cid: u8[>..] = [];
    if cfg.reuse_containers {
        let existing = docker::container_find_by_name(rs.envs[env_id].docker_ep, cname);
        if existing.len > 0 { cid.append(existing); }
    } else {
        docker::container_remove(rs.envs[env_id].docker_ep, cname, true, true);
        docker::volume_remove(rs.envs[env_id].docker_ep, str(cname, "-env"));
        if !cfg.bind_workdir {
            docker::volume_remove(rs.envs[env_id].docker_ep, cname);
        }
    }

    if cid.len == 0 {
        let jcfg = val::new_obj(p);
        let jhc = val::new_obj(p);
        let jenv = val::new_arr(p);
        let jbinds = val::new_arr(p);
        let jmounts = val::new_arr(p);

        val::obj_set_str(p, jcfg, "Image", image);
        val::obj_set_str(p, jcfg, "WorkingDir", cfg.workdir);
        let ep_arr = val::new_arr(p);
        val::arr_push(p, ep_arr, val::new_str(p, "tail"));
        val::arr_push(p, ep_arr, val::new_str(p, "-f"));
        val::arr_push(p, ep_arr, val::new_str(p, "/dev/null"));
        val::obj_set(p, jcfg, "Entrypoint", ep_arr);

        val::arr_push(p, jenv, val::new_str(p, str("RUNNER_TOOL_CACHE=", LINUX_TOOLCACHE)));
        val::arr_push(p, jenv, val::new_str(p, "RUNNER_OS=Linux"));
        val::arr_push(p, jenv, val::new_str(p, str("RUNNER_ARCH=", rarch)));
        val::arr_push(p, jenv, val::new_str(p, "RUNNER_TEMP=/tmp"));
        val::arr_push(p, jenv, val::new_str(p, "LANG=C.UTF-8"));

        add_binds_and_mounts(p, ms, cfg, rs, ctx_id, jbinds, jmounts, true);

        // Network mode for job container:
        // If job has container:, join networkName (services network if services exist, else cfg.network_mode or host).
        // If job has NO container:, use cfg.network_mode (default "host") so published service ports are reachable on localhost!
        let has_job_c = get_container_image(p, ms, cfg, rs, ctx_id).len > 0;
        let job_net = if has_job_c {
            str(net_name)
        } else if cfg.network_mode.len > 0 {
            str(cfg.network_mode)
        } else {
            str("host")
        };

        val::obj_set_str(p, jhc, "NetworkMode", job_net);
        if cfg.privileged { val::obj_set_bool(p, jhc, "Privileged", true); }
        if cfg.userns_mode.len > 0 { val::obj_set_str(p, jhc, "UsernsMode", cfg.userns_mode); }
        if val::arr_len(p, cfg.cap_add_arr) > 0 { val::obj_set(p, jhc, "CapAdd", val::clone(p, cfg.cap_add_arr)); }
        if val::arr_len(p, cfg.cap_drop_arr) > 0 { val::obj_set(p, jhc, "CapDrop", val::clone(p, cfg.cap_drop_arr)); }

        // Apply container.options or --container-options
        var raw_opts = str(cfg.container_options);
        var from_workflow = false;
        if cnode >= 0 && p.vals[cnode].kind == val::KIND_OBJ {
            let copts = val::obj_get_str(p, cnode, "options");
            if copts.len > 0 {
                let ec_o = build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
                let io, _ = expr::interpolate(p, ec_o, copts);
                raw_opts = copy(io);
                from_workflow = true;
            }
            // Also container.ports
            let cports = val::obj_get(p, cnode, "ports");
            if cports >= 0 && p.vals[cports].kind == val::KIND_ARR {
                let cexp = val::new_obj(p);
                let cpb = val::new_obj(p);
                var pc = p.vals[cports].first;
                while pc >= 0 {
                    var ps: u8[>..] = [];
                    val::scalar_to_str(p, p.entries[pc].val, ps);
                    add_port_spec(p, cexp, cpb, ps);
                    pc = p.entries[pc].next;
                }
                val::obj_set(p, jcfg, "ExposedPorts", cexp);
                val::obj_set(p, jhc, "PortBindings", cpb);
            }
        }
        if raw_opts.len > 0 {
            if from_workflow && restrict_opts {
                let oerr = docker_policy::check_restricted_options_str(raw_opts, job_net);
                if oerr.len > 0 { return oerr; }
            }
            docker::apply_container_options(p, jcfg, jhc, jenv, jbinds, raw_opts, jmounts);
        }
        docker_policy::keep_operator_cap_drop(p, jhc, cfg.cap_drop_arr);

        val::obj_set(p, jcfg, "Env", jenv);
        val::obj_set(p, jhc, "Binds", jbinds);
        if val::arr_len(p, jmounts) > 0 { val::obj_set(p, jhc, "Mounts", jmounts); }
        val::obj_set(p, jcfg, "HostConfig", jhc);

        // If user-defined network (not host/bridge/none/default), attach alias
        let final_net = str(val::obj_get_str(p, jhc, "NetworkMode"));
        if final_net.len > 0 && final_net != "host" && final_net != "bridge" && final_net != "none" && final_net != "default" && !starts_with(final_net, "container:") {
            let ncfg = val::new_obj(p);
            let eps = val::new_obj(p);
            let epi = val::new_obj(p);
            let als = val::new_arr(p);
            val::arr_push(p, als, val::new_str(p, val::sget(p, rc.name)));
            val::obj_set(p, epi, "Aliases", als);
            val::obj_set(p, eps, final_net, epi);
            val::obj_set(p, ncfg, "EndpointsConfig", eps);
            val::obj_set(p, jcfg, "NetworkingConfig", ncfg);
        }

        var jjson: u8[>..] = [];
        val::to_json(p, jcfg, jjson, 0, false);
        let new_cid, cerr = docker::container_create(rs.envs[env_id].docker_ep, cname, jjson, cfg.container_arch);
        if cerr.len > 0 { return cerr; }
        cid.append(new_cid);
    }

    {
        let serr = docker::container_start(rs.envs[env_id].docker_ep, cid);
        if serr.len > 0 { return str(serr); }
    }
    rs.envs[env_id].container_id = val::intern(p, cid);
    rs.envs[env_id].active = true;

    // 5. Inspect job container for image ENV (PATH etc.)
    rs.envs[env_id].image_env_obj = val::new_obj(p);
    let insp, ierr = docker::container_inspect(rs.envs[env_id].docker_ep, cid, p);
    if ierr.len == 0 && insp >= 0 {
        let icfg = val::obj_get(p, insp, "Config");
        if icfg >= 0 && p.vals[icfg].kind == val::KIND_OBJ {
            let ienv = val::obj_get(p, icfg, "Env");
            if ienv >= 0 && p.vals[ienv].kind == val::KIND_ARR {
                var ec3 = p.vals[ienv].first;
                while ec3 >= 0 {
                    let s = val::as_str(p, p.entries[ec3].val);
                    let eq = find(s, "=");
                    if eq > 0 {
                        val::obj_set_str(p, rs.envs[env_id].image_env_obj, s[..eq], s[eq + 1..]);
                    }
                    ec3 = p.entries[ec3].next;
                }
            }
        }
    }

    // Ensure /var/run/act is writable by non-root container users if needed, and copy event.json + envs.txt
    {
        let chmod_cmd = val::new_arr(p);
        val::arr_push(p, chmod_cmd, val::new_str(p, "sh"));
        val::arr_push(p, chmod_cmd, val::new_str(p, "-c"));
        val::arr_push(p, chmod_cmd, val::new_str(p, str("mkdir -p ", LINUX_ACT_PATH, "/workflow && chmod 0777 ", LINUX_ACT_PATH, " ", LINUX_ACT_PATH, "/workflow")));
        var so: u8[>..] = [];
        var se: u8[>..] = [];
        let _, _ = docker::exec_run(rs.envs[env_id].docker_ep, cid, chmod_cmd, -1, p, "", "0", so, se);
    }

    let werr = copy_file_to_env(p, rs.envs[env_id], LINUX_ACT_PATH, "workflow/event.json", 420, rs.event_json);
    if werr.len > 0 { return werr; }
    let _ = copy_file_to_env(p, rs.envs[env_id], LINUX_ACT_PATH, "workflow/envs.txt", 438, "");

    // Detect full path to node inside container (non-fatal)
    {
        let ncmd = val::new_arr(p);
        val::arr_push(p, ncmd, val::new_str(p, "node"));
        val::arr_push(p, ncmd, val::new_str(p, "--no-warnings"));
        val::arr_push(p, ncmd, val::new_str(p, "-e"));
        val::arr_push(p, ncmd, val::new_str(p, "console.log(process.execPath)"));
        var so: u8[>..] = [];
        var se: u8[>..] = [];
        let nec, nerr = docker::exec_run(rs.envs[env_id].docker_ep, cid, ncmd, -1, p, "", "", so, se);
        let tso = trim(so);
        if nerr.len == 0 && nec == 0 && tso.len > 0 && find(tso, "\n") < 0 {
            rs.envs[env_id].node_path = val::intern(p, tso);
        } else {
            rs.envs[env_id].node_path = val::intern(p, "node");
        }
    }

    // 6. Wait for service containers' health checks
    let sc_arr = rs.envs[env_id].service_cids_arr;
    let sc_n = if sc_arr >= 0 { val::arr_len(p, sc_arr) } else { 0 };
    for i in sc_n {
        let scid = str(val::as_str(p, val::arr_get(p, sc_arr, i)));
        var delay_ms: i64 = 1000;
        var healthy = false;
        for attempt in 40 {
            let sinsp, sierr = docker::container_inspect(rs.envs[env_id].docker_ep, scid, p);
            if sierr.len > 0 || sinsp < 0 { break; }
            let st_obj = val::obj_get(p, sinsp, "State");
            if st_obj < 0 { healthy = true; break; }
            let h_obj = val::obj_get(p, st_obj, "Health");
            if h_obj < 0 || p.vals[h_obj].kind != val::KIND_OBJ {
                // No healthcheck configured -> healthy as soon as running
                healthy = true;
                break;
            }
            let hstatus = val::obj_get_str(p, h_obj, "Status");
            if hstatus == "healthy" || hstatus.len == 0 {
                healthy = true;
                break;
            }
            if hstatus == "unhealthy" {
                healthy = false;
                break;
            }
            if is_cancelled() || (rs.ctxs[ctx_id].cancel_slot >= 0 && cancel_slot_get(rs.ctxs[ctx_id].cancel_slot)) {
                return str("cancelled");
            }
            sleep_ms(delay_ms);
            delay_ms *= 2;
            if delay_ms > 5000 { delay_ms = 5000; }
        }
        if !healthy {
            return str("service container failed to start");
        }
    }

    return str("");
}

// Stop and clean up environment (container, volumes, services, network, or host temp dir).
fn stop_env(p: const val::Pool&, cfg: const Config&, lg: logger::Logger&, rs: RunnerState&, ctx_id: i64, job_failed: bool) {
    let rc = rs.ctxs[ctx_id];
    if rc.env_id < 0 || rc.env_id >= rs.envs.len { return; }
    let ee = rs.envs[rc.env_id];
    if !ee.active || cfg.dryrun { return; }

    if ee.is_host {
        if ee.host_misc_dir.len > 0 {
            let _ = val::remove_all(val::sget(p, ee.host_misc_dir));
        }
        rs.envs[rc.env_id].active = false;
        return;
    }

    if !cfg.reuse_containers {
        logger::info(lg, str("Cleaning up container for job ", val::sget(p, rc.job_name)));
        if ee.container_id.len > 0 {
            docker::container_remove(ee.docker_ep, val::sget(p, ee.container_id), true, true);
        }
        if ee.job_env_vol.len > 0 {
            docker::volume_remove(ee.docker_ep, val::sget(p, ee.job_env_vol));
        }
        if !cfg.bind_workdir && ee.job_work_vol.len > 0 {
            docker::volume_remove(ee.docker_ep, val::sget(p, ee.job_work_vol));
        }
        if ee.service_cids_arr >= 0 {
            let sn = val::arr_len(p, ee.service_cids_arr);
            for i in sn {
                let scid = val::as_str(p, val::arr_get(p, ee.service_cids_arr, i));
                docker::container_remove(ee.docker_ep, scid, true, true);
            }
        }
        if ee.created_network && ee.network_name.len > 0 {
            docker::network_remove_if_empty(ee.docker_ep, val::sget(p, ee.network_name));
        }
    }
    rs.envs[rc.env_id].active = false;
}

// Apply rc.extra_paths_arr (prepended) onto env_obj["PATH"].
fn apply_extra_path(p: val::Pool&, rs: const RunnerState&, ctx_id: i64, env_obj: i64) {
    let rc = rs.ctxs[ctx_id];
    if rc.extra_paths_arr < 0 || val::arr_len(p, rc.extra_paths_arr) == 0 { return; }
    var base_path = str(val::obj_get_str(p, env_obj, "PATH"));
    if base_path.len == 0 && rc.env_id >= 0 && rc.env_id < rs.envs.len {
        let ee = rs.envs[rc.env_id];
        if !ee.is_host && ee.image_env_obj >= 0 {
            base_path = str(val::obj_get_str(p, ee.image_env_obj, "PATH"));
        }
        if base_path.len == 0 {
            if ee.is_host {
                let _ = env("PATH", base_path);
            }
            if base_path.len == 0 {
                base_path.append(LINUX_DEFAULT_PATH);
            }
        }
    }
    var joined: u8[>..] = [];
    var cur = p.vals[rc.extra_paths_arr].first;
    while cur >= 0 {
        let s = val::as_str(p, p.entries[cur].val);
        if s.len > 0 {
            if joined.len > 0 { joined.push(':'); }
            joined.append(s);
        }
        cur = p.entries[cur].next;
    }
    if base_path.len > 0 {
        if joined.len > 0 { joined.push(':'); }
        joined.append(base_path);
    }
    val::obj_set_str(p, env_obj, "PATH", joined);
}

// Execute a command argv inside Host or Docker ExecEnv with LIVE line-by-line streaming to `lg` + `cstate`,
// plus cooperative deadline (`deadline_ns`) and cancellation (`SIGINT`/`SIGTERM` or matrix `fail-fast` slot).
fn exec_in_env_stream(p: val::Pool&, rs: const RunnerState&, ctx_id: i64, cmd_arr: i64, env_obj: i64,
                      workdir_rel: const u8[:], lg: logger::Logger&, cstate: commands::CmdState&,
                      deadline_ns: i64 = 0, ignore_cancel: bool = false) -> i64, u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let ee = rs.envs[rc.env_id];

    if !ignore_cancel && (is_cancelled() || (rc.cancel_slot >= 0 && cancel_slot_get(rc.cancel_slot))) {
        return -1, str("cancelled");
    }
    if deadline_ns > 0 && clock_ns() >= deadline_ns {
        return -1, str("step timed out");
    }

    let ee_ws = val::sget(p, ee.workspace_path);
    var wd = str(ee_ws);
    if workdir_rel.len > 0 {
        if starts_with(workdir_rel, "/") {
            wd = str(workdir_rel);
        } else {
            wd = val::path_join(ee_ws, workdir_rel);
        }
    }

    var out_lbuf: u8[>..] = [];
    var err_lbuf: u8[>..] = [];

    if ee.is_host {
        var argv_buf: u8[>..] = [];
        let n = val::arr_len(p, cmd_arr);
        for i in n {
            argv_buf.append(val::as_str(p, val::arr_get(p, cmd_arr, i)));
            argv_buf.push(0);
        }
        argv_buf.push(0);
        var env_buf: u8[>..] = [];
        if env_obj >= 0 && p.vals[env_obj].kind == val::KIND_OBJ {
            var cur = p.vals[env_obj].first;
            while cur >= 0 {
                let k = val::sget(p, p.entries[cur].key);
                var vs: u8[>..] = [];
                val::scalar_to_str(p, p.entries[cur].val, vs);
                format(env_buf, k, "=", vs);
                env_buf.push(0);
                cur = p.entries[cur].next;
            }
        }
        env_buf.push(0);
        let h = proc_spawn_ex(argv_buf, wd, env_buf, false, "", true, true);
        if h <= 0 {
            return -1, str("failed to spawn host process");
        }
        var out_done = false;
        var err_done = false;
        var tmp: u8[>..] = [];
        var abort_reason: u8[>..] = [];
        while !out_done || !err_done {
            let _ = proc_poll(h, 25);
            if !out_done {
                tmp.clear();
                let r1 = proc_read_out(h, tmp, 16384);
                if r1 > 0 { commands::feed_stream_lines(p, lg, cstate, out_lbuf, tmp); }
                else if r1 == 0 || r1 == -1 { out_done = true; }
            }
            if !err_done {
                tmp.clear();
                let r2 = proc_read_err(h, tmp, 16384);
                if r2 > 0 { commands::feed_stream_lines(p, lg, cstate, err_lbuf, tmp); }
                else if r2 == 0 || r2 == -1 { err_done = true; }
            }
            if !out_done || !err_done {
                if !ignore_cancel && (is_cancelled() || (rc.cancel_slot >= 0 && cancel_slot_get(rc.cancel_slot))) {
                    abort_reason.append("cancelled");
                    let _ = proc_kill(h, 15);
                    sleep_ms(50);
                    let _ = proc_kill(h, 9);
                    break;
                }
                if deadline_ns > 0 && clock_ns() >= deadline_ns {
                    abort_reason.append("step timed out");
                    let _ = proc_kill(h, 15);
                    sleep_ms(50);
                    let _ = proc_kill(h, 9);
                    break;
                }
            }
        }
        commands::flush_stream_lines(p, lg, cstate, out_lbuf);
        commands::flush_stream_lines(p, lg, cstate, err_lbuf);
        let ec = proc_wait(h);
        proc_close(h);
        if abort_reason.len > 0 { return -1, abort_reason; }
        return ec, str("");
    }

    // Docker exec with real-time live stream demuxing + poll-based cancel/deadline check
    let env_arr = val::new_arr(p);
    if env_obj >= 0 && p.vals[env_obj].kind == val::KIND_OBJ {
        var cur = p.vals[env_obj].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            var vs: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, vs);
            val::arr_push(p, env_arr, val::new_str(p, str(k, "=", vs)));
            cur = p.entries[cur].next;
        }
    }
    let cid = str(val::sget(p, ee.container_id));
    var dst = http::DockerStream { .. };
    let eid, sock, oerr = docker::exec_open_stream(ee.docker_ep, cid, cmd_arr, env_arr, p, wd, "", dst);
    if oerr.len > 0 || sock <= 0 {
        return -1, oerr;
    }
    var oc: u8[>..] = [];
    var ec_chunk: u8[>..] = [];
    var abort_reason: u8[>..] = [];
    loop {
        let st = http::read_docker_stream_poll(dst, oc, ec_chunk, 50);
        if st == 1 {
            if oc.len > 0 { commands::feed_stream_lines(p, lg, cstate, out_lbuf, oc); }
            if ec_chunk.len > 0 { commands::feed_stream_lines(p, lg, cstate, err_lbuf, ec_chunk); }
        } else if st == 0 {
            break;
        }
        if !ignore_cancel && (is_cancelled() || (rc.cancel_slot >= 0 && cancel_slot_get(rc.cancel_slot))) {
            abort_reason.append("cancelled");
            break;
        }
        if deadline_ns > 0 && clock_ns() >= deadline_ns {
            abort_reason.append("step timed out");
            break;
        }
    }
    net::close(sock);
    commands::flush_stream_lines(p, lg, cstate, out_lbuf);
    commands::flush_stream_lines(p, lg, cstate, err_lbuf);
    if abort_reason.len > 0 {
        docker::exec_kill_process(ee.docker_ep, cid, eid);
        return -1, str(abort_reason);
    }
    let ec_d, derr = docker::exec_inspect_exit_code(ee.docker_ep, eid, p);
    return ec_d, str(derr);
}

// Execute a command argv inside Host or Docker ExecEnv, returning (exit_code, stdout, stderr, err_msg).
fn exec_in_env(p: val::Pool&, rs: const RunnerState&, ctx_id: i64, cmd_arr: i64, env_obj: i64,
               workdir_rel: const u8[:], out_stdout: u8[>..]&, out_stderr: u8[>..]&) -> i64, u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let ee = rs.envs[rc.env_id];

    // Resolve workdir (relative to workspace_path if non-empty and not absolute)
    let ee_ws = val::sget(p, ee.workspace_path);
    var wd = str(ee_ws);
    if workdir_rel.len > 0 {
        if starts_with(workdir_rel, "/") {
            wd = str(workdir_rel);
        } else {
            wd = val::path_join(ee_ws, workdir_rel);
        }
    }

    if ee.is_host {
        // Build NUL-terminated argv & env strings for proc_spawn_ex
        var argv_buf: u8[>..] = [];
        let n = val::arr_len(p, cmd_arr);
        for i in n {
            argv_buf.append(val::as_str(p, val::arr_get(p, cmd_arr, i)));
            argv_buf.push(0);
        }
        argv_buf.push(0);
        var env_buf: u8[>..] = [];
        if env_obj >= 0 && p.vals[env_obj].kind == val::KIND_OBJ {
            var cur = p.vals[env_obj].first;
            while cur >= 0 {
                let k = val::sget(p, p.entries[cur].key);
                var vs: u8[>..] = [];
                val::scalar_to_str(p, p.entries[cur].val, vs);
                format(env_buf, k, "=", vs);
                env_buf.push(0);
                cur = p.entries[cur].next;
            }
        }
        env_buf.push(0);
        let h = proc_spawn_ex(argv_buf, wd, env_buf, false, "", true, true);
        if h <= 0 {
            return -1, str("failed to spawn host process");
        }
        var out_done = false;
        var err_done = false;
        while !out_done || !err_done {
            let _ = proc_poll(h, 50);
            if !out_done {
                let r1 = proc_read_out(h, out_stdout, 65536);
                if r1 == 0 || r1 == -1 { out_done = true; }
            }
            if !err_done {
                let r2 = proc_read_err(h, out_stderr, 65536);
                if r2 == 0 || r2 == -1 { err_done = true; }
            }
        }
        let ec = proc_wait(h);
        proc_close(h);
        return ec, str("");
    }

    // Docker exec
    let env_arr = val::new_arr(p);
    if env_obj >= 0 && p.vals[env_obj].kind == val::KIND_OBJ {
        var cur = p.vals[env_obj].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            var vs: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, vs);
            val::arr_push(p, env_arr, val::new_str(p, str(k, "=", vs)));
            cur = p.entries[cur].next;
        }
    }
    let cid = str(val::sget(p, ee.container_id));
    return docker::exec_run(ee.docker_ep, cid, cmd_arr, env_arr, p, wd, "", out_stdout, out_stderr);
}

// Run a dedicated Docker step container (used for `uses: docker://...` and `using: docker` / Dockerfile actions).
// Works in BOTH Docker job container mode AND Host `-self-hosted` mode!
fn exec_docker_step_container(p: val::Pool&, ms: const model::Store&, cfg: const Config&, lg: logger::Logger&,
                              rs: RunnerState&, ctx_id: i64, step_id: const u8[:],
                              image: const u8[:], cmd_arr: i64, ep_arr: i64, env_obj: i64,
                              force_pull_img: bool, out_stdout: u8[>..]&, out_stderr: u8[>..]&) -> i64, u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let env_id = rc.env_id;
    {
        let derr = ensure_docker_ep(cfg, rs.envs[env_id]);
        if derr.len > 0 { return -1, str(derr); }
    }
    let ep = rs.envs[env_id].docker_ep;

    // Pull if missing or force_pull
    let has_img = docker::image_exists(ep, image, cfg.container_arch);
    if force_pull_img || !has_img {
        logger::info(lg, str("  🐳  docker pull image=", image));
        let u = val::obj_get_str(p, cfg.secrets_obj, "DOCKER_USERNAME");
        let pw = val::obj_get_str(p, cfg.secrets_obj, "DOCKER_PASSWORD");
        let perr = docker::image_pull(ep, image, cfg.container_arch, encode_registry_auth(u, pw));
        if perr.len > 0 { return -1, perr; }
    }

    let jc_name = rc_job_container_name(p, ms, cfg, rs, ctx_id);
    let sc_name = create_container_name(jc_name, step_id);
    if !cfg.reuse_containers {
        docker::container_remove(ep, sc_name, true, true);
    }

    let cobj = val::new_obj(p);
    let hc = val::new_obj(p);
    let earr = val::new_arr(p);
    let binds = val::new_arr(p);
    let mounts = val::new_arr(p);

    val::obj_set_str(p, cobj, "Image", image);
    val::obj_set_str(p, cobj, "WorkingDir", cfg.workdir);
    if cmd_arr >= 0 && val::arr_len(p, cmd_arr) > 0 {
        val::obj_set(p, cobj, "Cmd", cmd_arr);
    }
    if ep_arr >= 0 && val::arr_len(p, ep_arr) > 0 {
        val::obj_set(p, cobj, "Entrypoint", ep_arr);
    }

    let rarch = detect_container_runner_arch(cfg, ep);
    if env_obj >= 0 && p.vals[env_obj].kind == val::KIND_OBJ {
        var cur = p.vals[env_obj].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            var vs: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, vs);
            // In host mode, remap host act_path to /var/run/act inside the docker action container!
            let hap = val::sget(p, rs.envs[env_id].act_path);
            if rs.envs[env_id].is_host && starts_with(vs, hap) {
                let remapped = str(LINUX_ACT_PATH, vs[hap.len..]);
                val::arr_push(p, earr, val::new_str(p, str(k, "=", remapped)));
            } else {
                val::arr_push(p, earr, val::new_str(p, str(k, "=", vs)));
            }
            cur = p.entries[cur].next;
        }
    }
    val::arr_push(p, earr, val::new_str(p, str("RUNNER_TOOL_CACHE=", LINUX_TOOLCACHE)));
    val::arr_push(p, earr, val::new_str(p, "RUNNER_OS=Linux"));
    val::arr_push(p, earr, val::new_str(p, str("RUNNER_ARCH=", rarch)));
    val::arr_push(p, earr, val::new_str(p, "RUNNER_TEMP=/tmp"));

    add_binds_and_mounts(p, ms, cfg, rs, ctx_id, binds, mounts, true);

    let net_mode = if rs.envs[env_id].is_host {
        str("default")
    } else {
        str("container:", jc_name)
    };
    val::obj_set_str(p, hc, "NetworkMode", net_mode);
    if cfg.privileged { val::obj_set_bool(p, hc, "Privileged", true); }
    if cfg.userns_mode.len > 0 { val::obj_set_str(p, hc, "UsernsMode", cfg.userns_mode); }
    if val::arr_len(p, cfg.cap_add_arr) > 0 { val::obj_set(p, hc, "CapAdd", val::clone(p, cfg.cap_add_arr)); }
    if val::arr_len(p, cfg.cap_drop_arr) > 0 { val::obj_set(p, hc, "CapDrop", val::clone(p, cfg.cap_drop_arr)); }
    if cfg.container_options.len > 0 {
        docker::apply_container_options(p, cobj, hc, earr, binds, cfg.container_options, mounts);
    }

    val::obj_set(p, cobj, "Env", earr);
    val::obj_set(p, hc, "Binds", binds);
    if val::arr_len(p, mounts) > 0 { val::obj_set(p, hc, "Mounts", mounts); }
    val::obj_set(p, cobj, "HostConfig", hc);

    var jjson: u8[>..] = [];
    val::to_json(p, cobj, jjson, 0, false);
    let cid, cerr = docker::container_create(ep, sc_name, jjson, cfg.container_arch);
    if cerr.len > 0 { return -1, cerr; }

    let st_err = docker::container_start(ep, cid);
    if st_err.len > 0 {
        if !cfg.reuse_containers { docker::container_remove(ep, cid, true, true); }
        return -1, st_err;
    }

    let ec, werr = docker::container_wait(ep, cid);
    let _ = docker::container_logs(ep, cid, out_stdout, out_stderr);
    if !cfg.reuse_containers {
        docker::container_remove(ep, cid, true, true);
    }
    if werr.len > 0 { return -1, werr; }
    return ec, str("");
}

// Live-streaming variant of exec_docker_step_container (streams container stdout/stderr in real time
// with deadline & cancellation support).
fn exec_docker_step_container_stream(p: val::Pool&, ms: const model::Store&, cfg: const Config&, lg: logger::Logger&,
                                     rs: RunnerState&, ctx_id: i64, step_id: const u8[:],
                                     image: const u8[:], cmd_arr: i64, ep_arr: i64, env_obj: i64,
                                     force_pull_img: bool, cstate: commands::CmdState&,
                                     deadline_ns: i64 = 0, ignore_cancel: bool = false) -> i64, u8[>..] {
    let rc = rs.ctxs[ctx_id];
    if !ignore_cancel && (is_cancelled() || (rc.cancel_slot >= 0 && cancel_slot_get(rc.cancel_slot))) {
        return -1, str("cancelled");
    }
    if deadline_ns > 0 && clock_ns() >= deadline_ns {
        return -1, str("step timed out");
    }
    let env_id = rc.env_id;
    {
        let derr = ensure_docker_ep(cfg, rs.envs[env_id]);
        if derr.len > 0 { return -1, str(derr); }
    }
    let ep = rs.envs[env_id].docker_ep;

    let has_img = docker::image_exists(ep, image, cfg.container_arch);
    if force_pull_img || !has_img {
        logger::info(lg, str("  🐳  docker pull image=", image));
        let u = val::obj_get_str(p, cfg.secrets_obj, "DOCKER_USERNAME");
        let pw = val::obj_get_str(p, cfg.secrets_obj, "DOCKER_PASSWORD");
        let perr = docker::image_pull(ep, image, cfg.container_arch, encode_registry_auth(u, pw));
        if perr.len > 0 { return -1, perr; }
    }

    let jc_name = rc_job_container_name(p, ms, cfg, rs, ctx_id);
    let sc_name = create_container_name(jc_name, step_id);
    if !cfg.reuse_containers {
        docker::container_remove(ep, sc_name, true, true);
    }

    let cobj = val::new_obj(p);
    let hc = val::new_obj(p);
    let earr = val::new_arr(p);
    let binds = val::new_arr(p);
    let mounts = val::new_arr(p);

    val::obj_set_str(p, cobj, "Image", image);
    val::obj_set_str(p, cobj, "WorkingDir", cfg.workdir);
    if cmd_arr >= 0 && val::arr_len(p, cmd_arr) > 0 { val::obj_set(p, cobj, "Cmd", val::clone(p, cmd_arr)); }
    if ep_arr >= 0 && val::arr_len(p, ep_arr) > 0 { val::obj_set(p, cobj, "Entrypoint", val::clone(p, ep_arr)); }

    if env_obj >= 0 && p.vals[env_obj].kind == val::KIND_OBJ {
        var cur = p.vals[env_obj].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            var vs: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, vs);
            val::arr_push(p, earr, val::new_str(p, str(k, "=", vs)));
            cur = p.entries[cur].next;
        }
    }

    add_binds_and_mounts(p, ms, cfg, rs, ctx_id, binds, mounts, false);

    let net_mode = if !rs.envs[env_id].is_host && rs.envs[env_id].container_id.len > 0 {
        str("container:", val::sget(p, rs.envs[env_id].container_id))
    } else if cfg.network_mode.len > 0 {
        str(cfg.network_mode)
    } else {
        str("default")
    };
    val::obj_set_str(p, hc, "NetworkMode", net_mode);
    if cfg.privileged { val::obj_set_bool(p, hc, "Privileged", true); }
    if cfg.userns_mode.len > 0 { val::obj_set_str(p, hc, "UsernsMode", cfg.userns_mode); }
    if val::arr_len(p, cfg.cap_add_arr) > 0 { val::obj_set(p, hc, "CapAdd", val::clone(p, cfg.cap_add_arr)); }
    if val::arr_len(p, cfg.cap_drop_arr) > 0 { val::obj_set(p, hc, "CapDrop", val::clone(p, cfg.cap_drop_arr)); }
    if cfg.container_options.len > 0 {
        docker::apply_container_options(p, cobj, hc, earr, binds, cfg.container_options, mounts);
    }
    docker_policy::keep_operator_cap_drop(p, hc, cfg.cap_drop_arr);

    val::obj_set(p, cobj, "Env", earr);
    val::obj_set(p, hc, "Binds", binds);
    if val::arr_len(p, mounts) > 0 { val::obj_set(p, hc, "Mounts", mounts); }
    val::obj_set(p, cobj, "HostConfig", hc);

    var jjson: u8[>..] = [];
    val::to_json(p, cobj, jjson, 0, false);
    let cid, cerr = docker::container_create(ep, sc_name, jjson, cfg.container_arch);
    if cerr.len > 0 { return -1, cerr; }

    {
        let st_err = docker::container_start(ep, cid);
        if st_err.len > 0 {
            if !cfg.reuse_containers { docker::container_remove(ep, cid, true, true); }
            return -1, str(st_err);
        }
    }

    // Stream live container logs while running (poll-based deadline & cancel check)
    var dst = http::DockerStream { .. };
    let lsock, lerr = docker::container_open_logs_stream(ep, cid, dst);
    var abort_reason: u8[>..] = [];
    if lerr.len == 0 && lsock > 0 {
        var out_lbuf: u8[>..] = [];
        var err_lbuf: u8[>..] = [];
        var oc: u8[>..] = [];
        var ec_chunk: u8[>..] = [];
        loop {
            let st = http::read_docker_stream_poll(dst, oc, ec_chunk, 50);
            if st == 1 {
                if oc.len > 0 { commands::feed_stream_lines(p, lg, cstate, out_lbuf, oc); }
                if ec_chunk.len > 0 { commands::feed_stream_lines(p, lg, cstate, err_lbuf, ec_chunk); }
            } else if st == 0 {
                break;
            }
            if !ignore_cancel && (is_cancelled() || (rc.cancel_slot >= 0 && cancel_slot_get(rc.cancel_slot))) {
                abort_reason.append("cancelled");
                break;
            }
            if deadline_ns > 0 && clock_ns() >= deadline_ns {
                abort_reason.append("step timed out");
                break;
            }
        }
        net::close(lsock);
        commands::flush_stream_lines(p, lg, cstate, out_lbuf);
        commands::flush_stream_lines(p, lg, cstate, err_lbuf);
    }

    if abort_reason.len > 0 {
        docker::container_stop(ep, cid, 1);
        if !cfg.reuse_containers {
            docker::container_remove(ep, cid, true, true);
        }
        return -1, abort_reason;
    }

    let ec, werr = docker::container_wait(ep, cid);
    if lerr.len > 0 {
        var so: u8[>..] = [];
        var se: u8[>..] = [];
        let _ = docker::container_logs(ep, cid, so, se);
        if so.len > 0 { commands::process_output(p, lg, cstate, so); }
        if se.len > 0 { commands::process_output(p, lg, cstate, se); }
    }
    if !cfg.reuse_containers {
        docker::container_remove(ep, cid, true, true);
    }
    if werr.len > 0 { return -1, werr; }
    return ec, str("");
}
