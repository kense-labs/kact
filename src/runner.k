namespace runner;

import std;
import os;
import .val;
import .yaml;
import .tar;
import .model;
import .planner;
import .expr;
import .krun_rt;
import .infrastructure.krun_builder;
import .git_repo;
import .logger;
import .commands;
import .runner_env;

let STAGE_PRE: i32  = 0;
let STAGE_MAIN: i32 = 1;
let STAGE_POST: i32 = 2;

let TRAMPOLINE_JS = "const { spawnSync } = require('child_process')\nconst spawnArguments = {\n  cwd: process.env.INPUT_CWD,\n  stdio: [process.stdin, process.stdout, process.stderr]\n}\nconst child = spawnSync('/bin/sh', ['-c'].concat(process.env.INPUT_COMMAND), spawnArguments)\nprocess.exit(child.status)\n";

fn stage_name(st: i32) -> const u8[:] {
    if st == STAGE_PRE { return "Pre"; }
    if st == STAGE_POST { return "Post"; }
    return "Main";
}

// Initialize RunnerState from Config (reads event.json or builds from inputs, registers secret masks).
fn prepare_runner_state(p: val::Pool&, cfg: const runner_env::Config&, lg: logger::Logger&, rs: runner_env::RunnerState&) -> u8[>..] {
    rs.event_json.clear();
    if cfg.event_path.len > 0 {
        if !read_file(cfg.event_path, rs.event_json) {
            return str("unable to read event file: ", cfg.event_path);
        }
    } else if cfg.inputs_obj >= 0 && p.vals[cfg.inputs_obj].count > 0 {
        let wrap = val::new_obj(p);
        val::obj_set(p, wrap, "inputs", val::clone(p, cfg.inputs_obj));
        val::to_json(p, wrap, rs.event_json, 0, false);
    } else {
        rs.event_json.append("{}");
    }

    let ev_obj, jerr = val::parse_json(p, rs.event_json);
    if jerr.len > 0 { return str("invalid event JSON: ", jerr); }
    if ev_obj < 0 || p.vals[ev_obj].kind != val::KIND_OBJ {
        return str("invalid event JSON: expected an object");
    }
    rs.event_obj = ev_obj;

    // Register secret values for log masking
    if !cfg.insecure_secrets && cfg.secrets_obj >= 0 && p.vals[cfg.secrets_obj].kind == val::KIND_OBJ {
        var cur = p.vals[cfg.secrets_obj].first;
        while cur >= 0 {
            let v = val::as_str(p, p.entries[cur].val);
            if v.len > 0 { logger::add_mask(lg, v); }
            cur = p.entries[cur].next;
        }
    }
    if !cfg.insecure_secrets && cfg.token.len > 0 {
        logger::add_mask(lg, cfg.token);
    }
    return str("");
}

// Parse `<org>/<repo>[/<subpath>]@<ref>` into (org, repo, subpath, ref, ok)
fn parse_remote_uses(uses: const u8[:]) -> u8[>..], u8[>..], u8[>..], u8[>..], bool {
    let at = find(uses, "@");
    if at <= 0 || at + 1 >= uses.len { return str(""), str(""), str(""), str(""), false; }
    let left = uses[..at];
    let ref_s = uses[at + 1..];
    let s1 = find(left, "/");
    if s1 <= 0 || s1 + 1 >= left.len { return str(""), str(""), str(""), str(""), false; }
    let org = left[..s1];
    let rest = left[s1 + 1..];
    let s2 = find(rest, "/");
    let repo = if s2 < 0 { rest } else { rest[..s2] };
    let subpath = if s2 >= 0 && s2 + 1 < rest.len { rest[s2 + 1..] } else { "" };
    if org.len == 0 || repo.len == 0 || ref_s.len == 0 {
        return str(""), str(""), str(""), str(""), false;
    }
    return str(org), str(repo), str(subpath), str(ref_s), true;
}

fn safe_cache_name(s: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    for c in s {
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' {
            out.push(c);
        } else {
            out.push('-');
        }
    }
    return out;
}

fn is_local_checkout_step(p: const val::Pool&, cfg: const runner_env::Config&, gh_obj: i64, step: model::Step) -> bool {
    if cfg.no_skip_checkout { return false; }
    if model::step_type(p, step) != model::STEP_USES_ACTION_REMOTE { return false; }
    let uses = val::sget(p, step.uses);
    let org, repo, subpath, _, ok = parse_remote_uses(uses);
    if !ok { return false; }
    if !(org == "actions" && repo == "checkout" && subpath.len == 0) { return false; }
    if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
        let wrepo = val::obj_get_str(p, step.raw_with, "repository");
        if wrepo.len > 0 && wrepo != val::obj_get_str(p, gh_obj, "repository") { return false; }
        let wref = val::obj_get_str(p, step.raw_with, "ref");
        if wref.len > 0 && wref != val::obj_get_str(p, gh_obj, "ref") { return false; }
    }
    return true;
}

// Compute container-side action directory path and logical action name.
fn get_container_action_paths(p: const val::Pool&, cfg: const runner_env::Config&, rs: const runner_env::RunnerState&,
                              ctx_id: i64, step: model::Step, host_action_loc: const u8[:]) -> u8[>..], u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let ee = rs.envs[rc.env_id];
    let stype = model::step_type(p, step);
    if stype != model::STEP_USES_ACTION_REMOTE {
        let wd = val::path_clean(cfg.workdir);
        let loc = val::path_clean(host_action_loc);
        var rel: u8[>..] = [];
        if loc == wd {
            rel.append("");
        } else if starts_with(loc, str(wd, "/")) {
            rel.append(loc[wd.len + 1..]);
        } else {
            rel.append(loc);
        }
        let ews = val::sget(p, ee.workspace_path);
        let cdir = if rel.len > 0 { val::path_join(ews, rel) } else { str(ews) };
        let aname = if rel.len > 0 { str("./", rel) } else { str("./") };
        return aname, cdir;
    }
    let cache_dir = val::path_clean(runner_env::resolve_action_cache_dir(cfg));
    let loc = val::path_clean(host_action_loc);
    var rel: u8[>..] = [];
    if starts_with(loc, str(cache_dir, "/")) {
        rel.append(loc[cache_dir.len + 1..]);
    } else {
        rel.append(safe_cache_name(val::sget(p, step.uses)));
    }
    let cdir = val::path_join(val::path_join(val::sget(p, ee.act_path), "actions"), rel);
    return rel, cdir;
}

// Resolve local action directory relative to workdir without escaping workdir.
fn resolve_local_action_dir(workdir: const u8[:], uses: const u8[:]) -> u8[>..], u8[>..] {
    var rel = uses;
    if starts_with(rel, "./") { rel = rel[2..]; }
    let joined = if rel.len == 0 { val::path_clean(workdir) } else { val::path_clean(val::path_join(workdir, rel)) };
    let cwd = val::path_clean(workdir);
    if joined != cwd && !starts_with(joined, str(cwd, "/")) {
        return str(""), str("local action path escapes workspace: ", uses);
    }
    return joined, str("");
}

// Read action.yml / action.yaml / Dockerfile / synthetic trampoline from local container or remote host cache dir.
fn read_action_model(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, rs: const runner_env::RunnerState&,
                     ctx_id: i64, step: model::Step, is_local: bool, host_base_dir: const u8[:], subpath: const u8[:]) -> i64, u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let ee = rs.envs[rc.env_id];

    let full_host_dir = if subpath.len > 0 { val::path_join(host_base_dir, subpath) } else { str(host_base_dir) };
    let _, cont_dir = get_container_action_paths(p, cfg, rs, ctx_id, step, full_host_dir);

    var yaml_bytes: u8[>..] = [];
    var found_yaml = false;
    var found_dockerfile = false;

    if is_local {
        // Read from container first (handles dynamically generated action.yml inside job container!)
        if runner_env::read_file_from_env(p, ee, val::path_join(cont_dir, "action.yml"), yaml_bytes) {
            found_yaml = true;
        } else if runner_env::read_file_from_env(p, ee, val::path_join(cont_dir, "action.yaml"), yaml_bytes) {
            found_yaml = true;
        } else {
            var df_tmp: u8[>..] = [];
            if runner_env::read_file_from_env(p, ee, val::path_join(cont_dir, "Dockerfile"), df_tmp) {
                found_dockerfile = true;
            }
        }
        // Fallback to host workdir if workspace wasn't copied yet (e.g. step runs without checkout)
        if !found_yaml && !found_dockerfile {
            if read_file(val::path_join(full_host_dir, "action.yml"), yaml_bytes) {
                found_yaml = true;
            } else if read_file(val::path_join(full_host_dir, "action.yaml"), yaml_bytes) {
                found_yaml = true;
            } else if file_exists(val::path_join(full_host_dir, "Dockerfile")) {
                found_dockerfile = true;
            }
        }
    } else {
        if read_file(val::path_join(full_host_dir, "action.yml"), yaml_bytes) {
            found_yaml = true;
        } else if read_file(val::path_join(full_host_dir, "action.yaml"), yaml_bytes) {
            found_yaml = true;
        } else if file_exists(val::path_join(full_host_dir, "Dockerfile")) {
            found_dockerfile = true;
        }
    }

    if found_yaml {
        let root, yerr = yaml::parse(p, yaml_bytes);
        if yerr.len > 0 {
            return -1, str("failed to parse action yaml for '", val::sget(p, step.uses), "': ", yerr);
        }
        let aid, merr = model::load_action(p, ms, root);
        if merr.len > 0 {
            return -1, str("invalid action '", val::sget(p, step.uses), "': ", merr);
        }
        return aid, str("");
    }

    if found_dockerfile {
        let aid = ms.actions.len;
        ms.actions.push(model::Action {
            name: val::intern(p, "(Synthetic)"),
            using_kind: model::USING_DOCKER,
            using_str: val::intern(p, "docker"),
            image: val::intern(p, "Dockerfile"),
            ..
        });
        return aid, str("");
    }

    // Synthetic trampoline.js if `with.args` is present
    if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
        let args_v = val::obj_get_str(p, step.raw_with, "args");
        if args_v.len > 0 {
            let _ = runner_env::copy_file_to_env(p, ee, cont_dir, "trampoline.js", 420, TRAMPOLINE_JS);
            let inputs_obj = val::new_obj(p);
            let inp_cwd = val::new_obj(p);
            val::obj_set_str(p, inp_cwd, "default", cont_dir);
            val::obj_set(p, inputs_obj, "cwd", inp_cwd);
            let inp_cmd = val::new_obj(p);
            val::obj_set_str(p, inp_cmd, "default", args_v);
            val::obj_set(p, inputs_obj, "command", inp_cmd);
            let aid = ms.actions.len;
            ms.actions.push(model::Action {
                name: val::intern(p, "(Synthetic)"),
                using_kind: model::USING_NODE12,
                using_str: val::intern(p, "node12"),
                raw_inputs: inputs_obj,
                main_entry: val::intern(p, "trampoline.js"),
                ..
            });
            return aid, str("");
        }
    }

    return -1, str("failed to read 'action.yml' from action '", val::sget(p, step.uses), "': file does not exist");
}

// Prepare remote or local action for step `si` in `ctx_id`.
fn prepare_step_action(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                       rs: runner_env::RunnerState&, ctx_id: i64, si: i64) -> u8[>..] {
    let rt_i = rs.ctxs[ctx_id].step_rt_start + si;
    if rs.step_rts[rt_i].action_id >= 0 || rs.step_rts[rt_i].is_checkout {
        return str("");
    }
    let step = ms.steps[rs.ctxs[ctx_id].step_models_start + si];
    let stype = model::step_type(p, step);
    if stype != model::STEP_USES_ACTION_LOCAL && stype != model::STEP_USES_ACTION_REMOTE {
        return str("");
    }
    let uses = str(val::sget(p, step.uses));

    if stype == model::STEP_USES_ACTION_LOCAL {
        let adir, derr = resolve_local_action_dir(cfg.workdir, uses);
        if derr.len > 0 { return derr; }
        let aid, aerr = read_action_model(p, ms, cfg, rs, ctx_id, step, true, adir, "");
        if aerr.len > 0 { return aerr; }
        rs.step_rts[rt_i].action_id = aid;
        rs.step_rts[rt_i].action_dir = val::intern(p, adir);
        rs.step_rts[rt_i].action_subpath = val::intern(p, "");
        return str("");
    }

    // Remote action
    let ra_org, ra_repo, ra_subpath, ra_ref, ra_ok = parse_remote_uses(uses);
    if !ra_ok {
        return str("Expected format {org}/{repo}[/path]@ref. Actual '", uses, "' Input string was not in a correct format");
    }
    let gh = runner_env::build_github_ctx(p, ms, cfg, rs, ctx_id, "", "");
    if is_local_checkout_step(p, cfg, gh, step) {
        rs.step_rts[rt_i].is_checkout = true;
        return str("");
    }

    let slug = str(ra_org, "/", ra_repo);
    rs.step_rts[rt_i].action_repo = val::intern(p, slug);
    rs.step_rts[rt_i].action_ref = val::intern(p, ra_ref);

    var server_url = str(val::obj_get_str(p, gh, "server_url"));
    var tok = str(val::obj_get_str(p, gh, "token"));
    // Check replace-ghe-action-with-github-com
    if cfg.replace_ghe_arr >= 0 {
        var cur = p.vals[cfg.replace_ghe_arr].first;
        while cur >= 0 {
            if val::eq_fold(val::as_str(p, p.entries[cur].val), slug) {
                server_url = str("https://github.com");
                tok = str(cfg.replace_ghe_token);
                break;
            }
            cur = p.entries[cur].next;
        }
    }

    // Check --local-repository override (`https://github.com/org/repo@ref` or `org/repo@ref`)
    let key_full = str(server_url, "/", slug, "@", ra_ref);
    let key_short = str(slug, "@", ra_ref);
    var local_ov = str(val::obj_get_str(p, cfg.local_repos_obj, key_full));
    if local_ov.len == 0 { local_ov = str(val::obj_get_str(p, cfg.local_repos_obj, key_short)); }

    var action_dir: u8[>..] = [];
    if local_ov.len > 0 {
        if starts_with(local_ov, "/") {
            action_dir.append(local_ov);
        } else {
            action_dir.append(val::path_abs(local_ov));
        }
    } else {
        let cache_dir = runner_env::resolve_action_cache_dir(cfg);
        let clone_url = str(server_url, "/", slug);
        logger::debug(lg, str("Fetching remote action ", clone_url, "@", ra_ref));
        let dest_dir, ferr = git_repo::fetch_remote_action(cache_dir, clone_url, ra_ref, tok, cfg.action_offline_mode);
        if ferr.len > 0 {
            return str("failed to fetch \"", clone_url, "\" version \"", ra_ref, "\": ", ferr);
        }
        action_dir = copy(dest_dir);
    }

    let aid, aerr = read_action_model(p, ms, cfg, rs, ctx_id, step, false, action_dir, ra_subpath);
    if aerr.len > 0 { return aerr; }
    rs.step_rts[rt_i].action_id = aid;
    rs.step_rts[rt_i].action_dir = val::intern(p, action_dir);
    rs.step_rts[rt_i].action_subpath = val::intern(p, ra_subpath);
    return str("");
}

// Setup step environment matching step.go `setupEnv` + `mergeEnv`.
fn setup_step_env(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&, rs: runner_env::RunnerState&,
                  ctx_id: i64, si: i64) -> i64 {
    let rc = rs.ctxs[ctx_id];
    let rt = rs.step_rts[rc.step_rt_start + si];
    let step = ms.steps[rc.step_models_start + si];
    let senv = val::new_obj(p);

    // 1. Job / RunContext env
    runner_env::merge_obj_into(p, senv, rc.env_obj);
    // 2. Job container.env if present
    if rc.job_id >= 0 {
        let cnode = ms.jobs[rc.job_id].raw_container;
        if cnode >= 0 && p.vals[cnode].kind == val::KIND_OBJ {
            runner_env::merge_obj_into(p, senv, val::obj_get(p, cnode, "env"));
        }
    }
    // 3. GitHub standard env vars
    let arepo = str(val::sget(p, rt.action_repo));
    let aref = str(val::sget(p, rt.action_ref));
    let gh = runner_env::build_github_ctx(p, ms, cfg, rs, ctx_id, arepo, aref);
    runner_env::apply_github_env(p, ms, cfg, rs, ctx_id, gh, senv);

    // 4. For `uses:` steps, strip inherited INPUT_* keys to prevent input pollution
    if step.uses.len > 0 {
        var cleaned = val::new_obj(p);
        var cur = p.vals[senv].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            let vid = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            if find(k, "INPUT_") < 0 {
                val::obj_set(p, cleaned, k, vid);
            }
            cur = nxt;
        }
        // Copy cleaned back into senv
        p.vals[senv].first = p.vals[cleaned].first;
        p.vals[senv].last = p.vals[cleaned].last;
        p.vals[senv].count = p.vals[cleaned].count;
    }

    // 5. Merge step.env and step.with (as INPUT_<KEY>)
    runner_env::merge_obj_into(p, senv, step.raw_env);
    if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
        var wc = p.vals[step.raw_with].first;
        while wc >= 0 {
            let wk = str(val::sget(p, p.entries[wc].key));
            var wv: u8[>..] = [];
            val::scalar_to_str(p, p.entries[wc].val, wv);
            let ikey = runner_env::normalize_input_env_key(wk);
            val::obj_set_str(p, senv, ikey, wv);
            wc = p.entries[wc].next;
        }
    }

    // 6. Interpolate non-INPUT_* first with job-level evaluator
    let ec1 = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, arepo, aref);
    {
        var cur = p.vals[senv].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            let vid = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            if !starts_with(k, "INPUT_") {
                var vs: u8[>..] = [];
                val::scalar_to_str(p, vid, vs);
                if find(vs, "${{") >= 0 {
                    let interp, _ = expr::interpolate(p, ec1, vs);
                    val::obj_set_str(p, senv, k, interp);
                }
            }
            cur = nxt;
        }
    }

    // 7. Interpolate INPUT_* with step-level env evaluator (so `with:` can reference step `env:`)
    let ec2 = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, false, arepo, aref);
    {
        var cur = p.vals[senv].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            let vid = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            if starts_with(k, "INPUT_") {
                var vs: u8[>..] = [];
                val::scalar_to_str(p, vid, vs);
                if find(vs, "${{") >= 0 {
                    let interp, _ = expr::interpolate(p, ec2, vs);
                    val::obj_set_str(p, senv, k, interp);
                }
            }
            cur = nxt;
        }
    }

    return senv;
}

// Populate STATE_<k> from saved intra-action state and default INPUT_<k> from action.yml.
fn populate_action_state_and_defaults(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&,
                                      rs: runner_env::RunnerState&, ctx_id: i64, si: i64, senv: i64, aid: i64) {
    let rc = rs.ctxs[ctx_id];
    let step = ms.steps[rc.step_models_start + si];
    let sid = str(val::sget(p, step.id));
    if rc.step_state_obj >= 0 {
        let st_map = val::obj_get(p, rc.step_state_obj, sid);
        if st_map >= 0 && p.vals[st_map].kind == val::KIND_OBJ {
            var cur = p.vals[st_map].first;
            while cur >= 0 {
                let k = str(val::sget(p, p.entries[cur].key));
                let v = str(val::as_str(p, p.entries[cur].val));
                val::obj_set_str(p, senv, str("STATE_", k), v);
                cur = p.entries[cur].next;
            }
        }
    }
    if aid >= 0 {
        let action = ms.actions[aid];
        if action.raw_inputs >= 0 && p.vals[action.raw_inputs].kind == val::KIND_OBJ {
            let ec = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
            var cur = p.vals[action.raw_inputs].first;
            while cur >= 0 {
                let iid = str(val::sget(p, p.entries[cur].key));
                let spec = p.entries[cur].val;
                let nxt = p.entries[cur].next;
                let ikey = runner_env::normalize_input_env_key(iid);
                if !val::obj_has(p, senv, ikey) {
                    var def_s: u8[>..] = [];
                    if spec >= 0 && p.vals[spec].kind == val::KIND_OBJ {
                        let dv = val::obj_get(p, spec, "default");
                        if dv >= 0 { val::scalar_to_str(p, dv, def_s); }
                    }
                    let interp, _ = expr::interpolate(p, ec, def_s);
                    val::obj_set_str(p, senv, ikey, interp);
                }
                cur = nxt;
            }
        }
    }
}

// Compute unique script name (matching step_run.go getScriptName)
fn get_script_name(p: const val::Pool&, rs: const runner_env::RunnerState&, ctx_id: i64, step_id: const u8[:]) -> u8[>..] {
    var sname = str(step_id);
    var c = ctx_id;
    while c >= 0 && rs.ctxs[c].parent_ctx >= 0 {
        let par = rs.ctxs[c].parent_ctx;
        let next_s = str(val::sget(p, rs.ctxs[par].current_step), "-composite-", sname);
        sname.clear();
        sname.append(next_s);
        c = par;
    }
    return str("workflow/", sname);
}

// Evaluate a timeout-minutes string (supporting integers, floats, and `${{ ... }}` expressions) into nanoseconds.
fn eval_timeout_ns(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&,
                   rs: runner_env::RunnerState&, ctx_id: i64, raw_timeout: const u8[:], senv: i64) -> i64 {
    if raw_timeout.len == 0 { return 0; }
    let ec = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, senv >= 0, false, "", "");
    let interp, _ = expr::interpolate(p, ec, raw_timeout);
    let t = trim(interp);
    if t.len == 0 { return 0; }
    let mins, ok = parse_flt(t);
    if !ok || mins <= 0.0 { return 0; }
    return (mins * 60000000000.0) as! i64;
}

// Compute effective deadline_ns for a step (minimum of step timeout and job timeout; 30s grace for cleanup/Post steps).
fn compute_step_deadline_ns(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&,
                            rs: runner_env::RunnerState&, ctx_id: i64, raw_step_timeout: const u8[:],
                            senv: i64, is_cleanup: bool) -> i64 {
    let now = clock_ns();
    let step_dur = eval_timeout_ns(p, ms, cfg, rs, ctx_id, raw_step_timeout, senv);
    let step_dl = if step_dur > 0 { now + step_dur } else { 0 };
    if is_cleanup {
        return if step_dl > 0 { step_dl } else { now + 30000000000 };
    }
    let job_dl = rs.ctxs[ctx_id].job_deadline_ns;
    if step_dl > 0 && job_dl > 0 {
        return if step_dl < job_dl { step_dl } else { job_dl };
    }
    if step_dl > 0 { return step_dl; }
    return job_dl;
}

// Execute a `run:` shell step.
fn exec_step_run(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                 rs: runner_env::RunnerState&, ctx_id: i64, si: i64, senv: i64,
                 deadline_ns: i64 = 0, ignore_cancel: bool = false) -> u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let ee = rs.envs[rc.env_id];
    let step = ms.steps[rc.step_models_start + si];
    let ec_job = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
    let ec_step = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, true, "", "");

    // Resolve shell
    var wf_shell = str(val::sget(p, step.shell));
    if wf_shell.len == 0 && rc.job_id >= 0 {
        wf_shell = str(val::sget(p, ms.jobs[rc.job_id].defaults.shell));
    }
    if wf_shell.len > 0 {
        let is, _ = expr::interpolate(p, ec_job, wf_shell);
        wf_shell = copy(is);
    }
    if wf_shell.len == 0 && rc.wf_id >= 0 {
        wf_shell = str(val::sget(p, ms.workflows[rc.wf_id].defaults.shell));
    }
    var eff_shell = str(wf_shell);
    if eff_shell.len == 0 {
        if ee.is_host {
            eff_shell = str("bash");
        } else {
            let cimg = runner_env::get_container_image(p, ms, cfg, rs, ctx_id);
            if cimg.len > 0 { eff_shell = str("sh"); }
            else { eff_shell = str("bash"); }
        }
    }

    // Resolve working-directory
    var wd_rel = str(val::sget(p, step.working_dir));
    if wd_rel.len == 0 && rc.job_id >= 0 {
        wd_rel = str(val::sget(p, ms.jobs[rc.job_id].defaults.working_dir));
    }
    if wd_rel.len > 0 {
        let iw, _ = expr::interpolate(p, ec_job, wd_rel);
        wd_rel = copy(iw);
    }
    if wd_rel.len == 0 && rc.wf_id >= 0 {
        wd_rel = str(val::sget(p, ms.workflows[rc.wf_id].defaults.working_dir));
    }

    // Interpolate script body
    let raw_run = str(val::sget(p, step.run));
    let interp_run, _ = expr::interpolate(p, ec_step, raw_run);
    var sname = get_script_name(p, rs, ctx_id, val::sget(p, step.id));
    var prepend: u8[>..] = [];
    var append_s: u8[>..] = [];
    if eff_shell == "bash" || eff_shell == "sh" {
        sname.append(".sh");
    } else if eff_shell == "pwsh" || eff_shell == "powershell" {
        sname.append(".ps1");
        prepend.append("$ErrorActionPreference = 'stop'");
        append_s.append("if ((Test-Path -LiteralPath variable:/LASTEXITCODE)) { exit $LASTEXITCODE }");
    } else if eff_shell == "cmd" {
        sname.append(".cmd");
        prepend.append("@echo off");
    } else if eff_shell == "python" {
        sname.append(".py");
    }

    var script: u8[>..] = [];
    format(script, prepend, "\n", interp_run, "\n", append_s);
    if cfg.dryrun { return str(""); }

    let ee_ap = str(val::sget(p, ee.act_path));
    let cerr = runner_env::copy_file_to_env(p, ee, ee_ap, sname, 493, script); // 0755
    if cerr.len > 0 { return cerr; }

    let script_path = str(ee_ap, "/", sname);
    let def_shell = if wf_shell.len == 0 && ee.is_host && val::sget(p, ee.runner_os) == "Windows" { "pwsh" } else { wf_shell[..] };
    let shell_tmpl = model::step_shell_command(eff_shell, def_shell);
    var cmdline: u8[>..] = [];
    val::replace_all(shell_tmpl, "{0}", script_path, cmdline);
    let cmd_arr = krun_rt::split_shell_words(p, cmdline);

    runner_env::apply_extra_path(p, rs, ctx_id, senv);

    // Prepare command state BEFORE execution so stdout/stderr stream live line-by-line!
    let allow_unsec = val::obj_get_str(p, senv, "ACTIONS_ALLOW_UNSECURE_COMMANDS") == "true";
    let step_id = str(val::sget(p, step.id));
    let sr = val::obj_get(p, rc.step_results_obj, step_id);
    let out_obj = if sr >= 0 { val::obj_get(p, sr, "outputs") } else { -1 };
    var st_obj = val::obj_get(p, rc.step_state_obj, step_id);
    if st_obj < 0 { st_obj = val::new_obj(p); val::obj_set(p, rc.step_state_obj, step_id, st_obj); }
    var cstate = commands::CmdState {
        allow_unsecure: allow_unsec,
        env_obj: rc.env_obj,
        global_env_obj: rc.global_env_obj,
        step_outputs_obj: out_obj,
        step_state_obj: st_obj,
        extra_paths_arr: rc.extra_paths_arr,
        ..
    };
    let ec, xerr = runner_env::exec_in_env_stream(p, rs, ctx_id, cmd_arr, senv, wd_rel, lg, cstate, deadline_ns, ignore_cancel);

    if xerr.len > 0 { return xerr; }
    if ec != 0 { return str("exit with `FAILURE`: ", ec); }
    return str("");
}

// Execute `uses: docker://<image>` step.
fn exec_step_docker_url(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                        rs: runner_env::RunnerState&, ctx_id: i64, si: i64, senv: i64,
                        deadline_ns: i64 = 0, ignore_cancel: bool = false) -> u8[>..] {
    if cfg.dryrun { return str(""); }
    let rc = rs.ctxs[ctx_id];
    let step = ms.steps[rc.step_models_start + si];
    let uses = val::sget(p, step.uses);
    let image = str(uses[9..]); // strip "docker://"
    let ec_eval = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");

    var cmd_arr: i64 = -1;
    var ep_arr: i64 = -1;
    if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
        let raw_args = str(val::obj_get_str(p, step.raw_with, "args"));
        if raw_args.len > 0 {
            let ia, _ = expr::interpolate(p, ec_eval, raw_args);
            cmd_arr = krun_rt::split_shell_words(p, ia);
        }
        let raw_ep = str(val::obj_get_str(p, step.raw_with, "entrypoint"));
        if raw_ep.len > 0 {
            let iep, _ = expr::interpolate(p, ec_eval, raw_ep);
            if iep.len > 0 {
                ep_arr = val::new_arr(p);
                val::arr_push(p, ep_arr, val::new_str(p, iep));
            }
        }
    }

    let sid = str(val::sget(p, step.id));
    let allow_unsec = val::obj_get_str(p, senv, "ACTIONS_ALLOW_UNSECURE_COMMANDS") == "true";
    let sr = val::obj_get(p, rc.step_results_obj, sid);
    let out_obj = if sr >= 0 { val::obj_get(p, sr, "outputs") } else { -1 };
    var st_obj = val::obj_get(p, rc.step_state_obj, sid);
    if st_obj < 0 { st_obj = val::new_obj(p); val::obj_set(p, rc.step_state_obj, sid, st_obj); }
    var cstate = commands::CmdState {
        allow_unsecure: allow_unsec,
        env_obj: rc.env_obj,
        global_env_obj: rc.global_env_obj,
        step_outputs_obj: out_obj,
        step_state_obj: st_obj,
        extra_paths_arr: rc.extra_paths_arr,
        ..
    };
    let ec, xerr = runner_env::exec_docker_step_container_stream(p, ms, cfg, lg, rs, ctx_id, sid, image, cmd_arr, ep_arr, senv, cfg.force_pull, cstate, deadline_ns, ignore_cancel);

    if xerr.len > 0 { return xerr; }
    if ec != 0 { return str("exit with `FAILURE`: ", ec); }
    return str("");
}

// Execute a Docker action (`using: docker`, either `docker://...` or Dockerfile build).
fn exec_action_as_docker(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                         rs: runner_env::RunnerState&, ctx_id: i64, si: i64, senv: i64, aid: i64, ep_kind: i32,
                         deadline_ns: i64 = 0, ignore_cancel: bool = false) -> u8[>..] {
    if cfg.dryrun { return str(""); }
    let rc = rs.ctxs[ctx_id];
    let rt = rs.step_rts[rc.step_rt_start + si];
    let step = ms.steps[rc.step_models_start + si];
    let action = ms.actions[aid];
    let is_local = model::step_type(p, step) == model::STEP_USES_ACTION_LOCAL;
    let base_dir = str(val::sget(p, rt.action_dir));
    let subpath = str(val::sget(p, rt.action_subpath));
    let full_loc = if subpath.len > 0 { val::path_join(base_dir, subpath) } else { str(base_dir) };
    let aname, cont_dir = get_container_action_paths(p, cfg, rs, ctx_id, step, full_loc);

    let act_img = str(val::sget(p, action.image));
    var image: u8[>..] = [];
    var force_pull_img = false;

    if starts_with(act_img, "docker://") {
        image.append(act_img[9..]);
        force_pull_img = cfg.force_pull;
    } else {
        // Build from Dockerfile
        let derr = runner_env::ensure_krun_ep(cfg, rs.envs[rc.env_id]);
        if derr.len > 0 { return derr; }
        let dep = rs.envs[rc.env_id].krun_ep;

        // Image tag matching act: `act-<sanitized>-dockeraction:latest`
        var san: u8[>..] = [];
        for c in aname {
            if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
                if c >= 'A' && c <= 'Z' { san.push(c + 32); }
                else { san.push(c); }
            } else {
                san.push('-');
            }
        }
        var sstart: i64 = 0;
        while sstart < san.len && san[sstart] == '-' { sstart += 1; }
        image = str("act-", san[sstart..], "-dockeraction:latest");

        // Resolve dockerfile path & context dir
        let ctx_dir_rel = val::path_dir(act_img);
        let df_name = val::path_base(act_img);
        let host_ctx = if ctx_dir_rel == "." || ctx_dir_rel.len == 0 { str(full_loc) } else { val::path_join(full_loc, ctx_dir_rel) };
        let cont_ctx = if ctx_dir_rel == "." || ctx_dir_rel.len == 0 { str(cont_dir) } else { val::path_join(cont_dir, ctx_dir_rel) };

        let any_ex = krun_rt::image_exists(dep, image, "any");
        let arch_ex = krun_rt::image_exists(dep, image, cfg.container_arch);
        if any_ex && !arch_ex {
            let _ = krun_rt::image_remove(dep, image, true);
        }
        if !arch_ex || cfg.force_rebuild {
            logger::info(lg, str("  🐳  krun build -t ", image, " ", host_ctx));
            var build_tar: u8[>..] = [];
            if is_local && !rs.envs[rc.env_id].is_host {
                let gerr = krun_rt::container_get_archive(dep, val::sget(p, rs.envs[rc.env_id].container_id), str(cont_ctx, "/."), build_tar);
                if gerr.len > 0 {
                    // Fallback to packing host directory if workspace not copied yet
                    build_tar.clear();
                    if !tar::pack_dir(host_ctx, "", false, false, build_tar) {
                        return str("failed to pack krun build context: ", host_ctx);
                    }
                }
            } else {
                if !tar::pack_dir(host_ctx, "", false, false, build_tar) {
                    return str("failed to pack krun build context: ", host_ctx);
                }
            }
            let berr = krun_builder::image_build_oci(dep, build_tar, image, df_name, cfg.container_arch, cfg.force_pull);
            if berr.len > 0 { return berr; }
        }
    }

    // Evaluate cmd args & entrypoint (matching action.go evalDockerArgs)
    let ec_eval = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, true, "", "");
    var cmd_arr: i64 = -1;
    if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
        let wargs = str(val::obj_get_str(p, step.raw_with, "args"));
        if wargs.len > 0 {
            let ia, _ = expr::interpolate(p, ec_eval, wargs);
            cmd_arr = krun_rt::split_shell_words(p, ia);
        }
    }
    if cmd_arr < 0 && action.raw_args >= 0 && p.vals[action.raw_args].kind == val::KIND_ARR {
        // Populate action inputs into eval env for docker args
        if action.raw_inputs >= 0 && p.vals[action.raw_inputs].kind == val::KIND_OBJ {
            let ec_j = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
            var ic = p.vals[action.raw_inputs].first;
            while ic >= 0 {
                let ik = str(val::sget(p, p.entries[ic].key));
                let ispec = p.entries[ic].val;
                var iv: u8[>..] = [];
                if step.raw_with >= 0 && val::obj_has(p, step.raw_with, ik) {
                    val::scalar_to_str(p, val::obj_get(p, step.raw_with, ik), iv);
                } else if ispec >= 0 && p.vals[ispec].kind == val::KIND_OBJ {
                    let dv = val::obj_get(p, ispec, "default");
                    if dv >= 0 { val::scalar_to_str(p, dv, iv); }
                }
                let iiv, _ = expr::interpolate(p, ec_j, iv);
                val::obj_set_str(p, senv, ik, iiv);
                ic = p.entries[ic].next;
            }
        }
        let ec_a = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, true, "", "");
        cmd_arr = val::new_arr(p);
        var ac = p.vals[action.raw_args].first;
        while ac >= 0 {
            var as_s: u8[>..] = [];
            val::scalar_to_str(p, p.entries[ac].val, as_s);
            let ias, _ = expr::interpolate(p, ec_a, as_s);
            val::arr_push(p, cmd_arr, val::new_str(p, ias));
            ac = p.entries[ac].next;
        }
    }
    // Merge action.runs.env and interpolate
    if action.raw_env >= 0 && p.vals[action.raw_env].kind == val::KIND_OBJ {
        runner_env::merge_obj_into(p, senv, action.raw_env);
        let ec_e = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, true, "", "");
        var cur = p.vals[senv].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            var vs: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, vs);
            if find(vs, "${{") >= 0 {
                let iv, _ = expr::interpolate(p, ec_e, vs);
                val::obj_set_str(p, senv, k, iv);
            }
            cur = p.entries[cur].next;
        }
    }

    // Entrypoint
    var ep_arr: i64 = -1;
    let ep_key = if ep_kind == STAGE_PRE { "pre-entrypoint" } else if ep_kind == STAGE_POST { "post-entrypoint" } else { "entrypoint" };
    if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
        let wep = str(val::obj_get_str(p, step.raw_with, ep_key));
        if wep.len > 0 {
            let iep, _ = expr::interpolate(p, ec_eval, wep);
            ep_arr = krun_rt::split_shell_words(p, iep);
        }
    }
    if ep_arr < 0 {
        let aep = if ep_kind == STAGE_PRE { val::sget(p, action.pre_entrypoint) }
                  else if ep_kind == STAGE_POST { val::sget(p, action.post_entrypoint) }
                  else { val::sget(p, action.entrypoint) };
        if aep.len > 0 {
            ep_arr = krun_rt::split_shell_words(p, aep);
        }
    }

    let sid = str(val::sget(p, step.id));
    let allow_unsec = val::obj_get_str(p, senv, "ACTIONS_ALLOW_UNSECURE_COMMANDS") == "true";
    let sr = val::obj_get(p, rc.step_results_obj, sid);
    let out_obj = if sr >= 0 { val::obj_get(p, sr, "outputs") } else { -1 };
    var st_obj = val::obj_get(p, rc.step_state_obj, sid);
    if st_obj < 0 { st_obj = val::new_obj(p); val::obj_set(p, rc.step_state_obj, sid, st_obj); }
    var cstate = commands::CmdState {
        allow_unsecure: allow_unsec,
        env_obj: rc.env_obj,
        global_env_obj: rc.global_env_obj,
        step_outputs_obj: out_obj,
        step_state_obj: st_obj,
        extra_paths_arr: rc.extra_paths_arr,
        ..
    };
    let ec, xerr = runner_env::exec_docker_step_container_stream(p, ms, cfg, lg, rs, ctx_id, sid, image, cmd_arr, ep_arr, senv, force_pull_img, cstate, deadline_ns, ignore_cancel);

    if xerr.len > 0 { return xerr; }
    if ec != 0 { return str("exit with `FAILURE`: ", ec); }
    return str("");
}

// Copy a remote action directory into container's `/var/run/act/actions/<name>` if needed.
fn copy_remote_action_to_env(p: const val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&,
                             rs: const runner_env::RunnerState&, ctx_id: i64, si: i64) -> u8[>..] {
    let rc = rs.ctxs[ctx_id];
    let rt = rs.step_rts[rc.step_rt_start + si];
    let step = ms.steps[rc.step_models_start + si];
    if model::step_type(p, step) != model::STEP_USES_ACTION_REMOTE { return str(""); }
    let ee = rs.envs[rc.env_id];
    let base_dir = str(val::sget(p, rt.action_dir));
    let subpath = str(val::sget(p, rt.action_subpath));
    let full_loc = if subpath.len > 0 { val::path_join(base_dir, subpath) } else { str(base_dir) };
    let _, cont_dir = get_container_action_paths(p, cfg, rs, ctx_id, step, full_loc);
    var dest = str(cont_dir);
    if subpath.len > 0 && ends_with(dest, str("/", subpath)) {
        let trimmed = str(dest[..dest.len - subpath.len - 1]);
        dest.clear();
        dest.append(trimmed);
    }
    // Never ignore node_modules in remote actions (use_gitignore = false)
    return runner_env::copy_dir_to_env(p, ee, base_dir, dest, false);
}

// Execute a Node JS action entry file (pre / main / post).
fn exec_action_as_node(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                       rs: runner_env::RunnerState&, ctx_id: i64, si: i64, senv: i64, aid: i64, stage: i32,
                       deadline_ns: i64 = 0, ignore_cancel: bool = false) -> u8[>..] {
    if cfg.dryrun { return str(""); }
    let rc = rs.ctxs[ctx_id];
    let rt = rs.step_rts[rc.step_rt_start + si];
    let ee = rs.envs[rc.env_id];
    let step = ms.steps[rc.step_models_start + si];
    let action = ms.actions[aid];

    let entry = if stage == STAGE_PRE { val::sget(p, action.pre_entry) }
                else if stage == STAGE_POST { val::sget(p, action.post_entry) }
                else { val::sget(p, action.main_entry) };
    if entry.len == 0 { return str(""); }

    if stage == STAGE_PRE || stage == STAGE_MAIN {
        let cerr = copy_remote_action_to_env(p, ms, cfg, rs, ctx_id, si);
        if cerr.len > 0 { return cerr; }
    }

    let base_dir = str(val::sget(p, rt.action_dir));
    let subpath = str(val::sget(p, rt.action_subpath));
    let full_loc = if subpath.len > 0 { val::path_join(base_dir, subpath) } else { str(base_dir) };
    let _, cont_dir = get_container_action_paths(p, cfg, rs, ctx_id, step, full_loc);
    let script_path = val::path_join(cont_dir, entry);

    let node_bin = if ee.node_path.len > 0 { val::sget(p, ee.node_path) } else { "node" };
    let cmd_arr = val::new_arr(p);
    val::arr_push(p, cmd_arr, val::new_str(p, node_bin));
    val::arr_push(p, cmd_arr, val::new_str(p, script_path));

    runner_env::apply_extra_path(p, rs, ctx_id, senv);

    let allow_unsec = val::obj_get_str(p, senv, "ACTIONS_ALLOW_UNSECURE_COMMANDS") == "true";
    let sid = str(val::sget(p, step.id));
    let sr = val::obj_get(p, rc.step_results_obj, sid);
    let out_obj = if sr >= 0 { val::obj_get(p, sr, "outputs") } else { -1 };
    var st_obj = val::obj_get(p, rc.step_state_obj, sid);
    if st_obj < 0 { st_obj = val::new_obj(p); val::obj_set(p, rc.step_state_obj, sid, st_obj); }
    var cstate = commands::CmdState {
        allow_unsecure: allow_unsec,
        env_obj: rc.env_obj,
        global_env_obj: rc.global_env_obj,
        step_outputs_obj: out_obj,
        step_state_obj: st_obj,
        extra_paths_arr: rc.extra_paths_arr,
        ..
    };
    let ec, xerr = runner_env::exec_in_env_stream(p, rs, ctx_id, cmd_arr, senv, "", lg, cstate, deadline_ns, ignore_cancel);

    if xerr.len > 0 { return xerr; }
    if ec != 0 { return str("exit with `FAILURE`: ", ec); }
    return str("");
}

// Create child RunCtx for a composite action step `si` (lazy initialized once per step).
fn ensure_composite_ctx(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&,
                        rs: runner_env::RunnerState&, ctx_id: i64, si: i64, senv: i64, aid: i64) -> i64 {
    let rt_i = rs.ctxs[ctx_id].step_rt_start + si;
    if rs.step_rts[rt_i].comp_ctx >= 0 {
        return rs.step_rts[rt_i].comp_ctx;
    }
    let parent = rs.ctxs[ctx_id];
    let prt = rs.step_rts[rt_i];
    let step = ms.steps[parent.step_models_start + si];
    let action = ms.actions[aid];

    let base_dir = str(val::sget(p, prt.action_dir));
    let subpath = str(val::sget(p, prt.action_subpath));
    let full_loc = if subpath.len > 0 { val::path_join(base_dir, subpath) } else { str(base_dir) };
    let _, cont_dir = get_container_action_paths(p, cfg, rs, ctx_id, step, full_loc);

    // Evaluate composite env (strip parent INPUT_*, apply defined with or action input defaults)
    let cenv = val::new_obj(p);
    if senv >= 0 && p.vals[senv].kind == val::KIND_OBJ {
        var cur = p.vals[senv].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            let vid = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            if !starts_with(k, "INPUT_") {
                val::obj_set(p, cenv, k, val::clone(p, vid));
            }
            cur = nxt;
        }
    }
    if action.raw_inputs >= 0 && p.vals[action.raw_inputs].kind == val::KIND_OBJ {
        let arepo = str(val::sget(p, prt.action_repo));
        let aref = str(val::sget(p, prt.action_ref));
        let ec = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, false, arepo, aref);
        var cur = p.vals[action.raw_inputs].first;
        while cur >= 0 {
            let iid = str(val::sget(p, p.entries[cur].key));
            let ispec = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            let ikey = runner_env::normalize_input_env_key(iid);
            var defined = false;
            if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
                if val::obj_has(p, step.raw_with, iid) || val::obj_get_ci(p, step.raw_with, iid) >= 0 {
                    defined = true;
                }
            }
            if defined && val::obj_has(p, senv, ikey) {
                val::obj_set_str(p, cenv, ikey, val::obj_get_str(p, senv, ikey));
            } else {
                var def_s: u8[>..] = [];
                if ispec >= 0 && p.vals[ispec].kind == val::KIND_OBJ {
                    let dv = val::obj_get(p, ispec, "default");
                    if dv >= 0 { val::scalar_to_str(p, dv, def_s); }
                }
                let interp, _ = expr::interpolate(p, ec, def_s);
                val::obj_set_str(p, cenv, ikey, interp);
            }
            cur = nxt;
        }
    }
    val::obj_set_str(p, cenv, "GITHUB_ACTION_REPOSITORY", val::sget(p, prt.action_repo));
    val::obj_set_str(p, cenv, "GITHUB_ACTION_REF", val::sget(p, prt.action_ref));

    // Copy composite steps into ms.steps so IDs can be assigned per invocation
    let c_step_start = ms.steps.len;
    for j in action.step_count {
        var st_copy = ms.steps[action.step_start + j];
        if st_copy.id.len == 0 {
            st_copy.id = val::intern(p, str(j));
        }
        ms.steps.push(st_copy);
    }

    let rt_start = rs.step_rts.len;
    for j in action.step_count {
        rs.step_rts.push(runner_env::StepRuntime { .. });
    }
    let child_id = rs.ctxs.len;
    let crc = runner_env::RunCtx {
        name: parent.name,
        job_name: parent.job_name,
        wf_id: parent.wf_id,
        job_id: -1,
        env_id: parent.env_id,
        matrix_obj: parent.matrix_obj,
        env_obj: cenv,
        global_env_obj: val::new_obj(p),
        extra_paths_arr: parent.extra_paths_arr,
        step_results_obj: val::new_obj(p),
        step_state_obj: val::new_obj(p),
        action_path: val::intern(p, cont_dir),
        action_repo: prt.action_repo,
        action_ref: prt.action_ref,
        parent_ctx: ctx_id,
        caller_ctx: -1,
        no_secrets: true,
        cancelled: parent.cancelled,
        cancel_slot: parent.cancel_slot,
        job_deadline_ns: parent.job_deadline_ns,
        step_models_start: c_step_start,
        step_models_count: action.step_count,
        step_rt_start: rt_start,
        ..
    };
    rs.ctxs.push(crc);
    rs.step_rts[rt_i].comp_ctx = child_id;
    return child_id;
}

// Execute a single step stage (PRE, MAIN, or POST) wrapped with `if`, file commands, outcome/conclusion, and logging.
recursive fn run_step_stage(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                            rs: runner_env::RunnerState&, ctx_id: i64, si: i64, stage: i32) -> val::Str {
    let rt_i = rs.ctxs[ctx_id].step_rt_start + si;
    let step = ms.steps[rs.ctxs[ctx_id].step_models_start + si];
    let stype = model::step_type(p, step);

    // Prepare action if remote (in Pre or Main)
    if stype == model::STEP_USES_ACTION_REMOTE && (stage == STAGE_PRE || stage == STAGE_MAIN) {
        let perr = prepare_step_action(p, ms, cfg, lg, rs, ctx_id, si);
        if perr.len > 0 { return val::intern(p, perr); }
    }

    // For PRE / POST: check if step actually has a pre/post action to run
    if stage == STAGE_PRE {
        if stype != model::STEP_USES_ACTION_REMOTE { return val::Str { .. }; }
        if rs.step_rts[rt_i].is_checkout { return val::Str { .. }; }
        let aid = rs.step_rts[rt_i].action_id;
        if aid < 0 { return val::Str { .. }; }
        let act = ms.actions[aid];
        let has_pre = act.using_kind == model::USING_COMPOSITE ||
                      (model::is_node_using(act.using_kind) && act.pre_entry.len > 0) ||
                      (act.using_kind == model::USING_DOCKER && act.pre_entrypoint.len > 0);
        if !has_pre { return val::Str { .. }; }
    }
    if stage == STAGE_POST {
        if stype != model::STEP_USES_ACTION_LOCAL && stype != model::STEP_USES_ACTION_REMOTE { return val::Str { .. }; }
        if rs.step_rts[rt_i].is_checkout { return val::Str { .. }; }
        let aid = rs.step_rts[rt_i].action_id;
        if aid < 0 { return val::Str { .. }; }
        let sr_chk = val::obj_get(p, rs.ctxs[ctx_id].step_results_obj, val::sget(p, step.id));
        if sr_chk < 0 || val::obj_get_str(p, sr_chk, "conclusion") == "skipped" { return val::Str { .. }; }
        let act = ms.actions[aid];
        let has_post = act.using_kind == model::USING_COMPOSITE ||
                       (model::is_node_using(act.using_kind) && act.post_entry.len > 0) ||
                       (act.using_kind == model::USING_DOCKER && act.post_entrypoint.len > 0);
        if !has_post { return val::Str { .. }; }
    }

    // Set current_step and create step_result for MAIN
    rs.ctxs[ctx_id].current_step = step.id;
    let sr_obj = val::new_obj(p);
    val::obj_set_str(p, sr_obj, "outcome", "success");
    val::obj_set_str(p, sr_obj, "conclusion", "success");
    val::obj_set(p, sr_obj, "outputs", val::new_obj(p));
    if stage == STAGE_MAIN {
        val::obj_set(p, rs.ctxs[ctx_id].step_results_obj, val::sget(p, step.id), sr_obj);
    }

    // Setup step env
    let senv = setup_step_env(p, ms, cfg, rs, ctx_id, si);
    if stage == STAGE_PRE { rs.step_rts[rt_i].pre_env = senv; }
    else if stage == STAGE_MAIN { rs.step_rts[rt_i].main_env = senv; }
    else { rs.step_rts[rt_i].post_env = senv; }

    // Reflect any asynchronous SIGINT/SIGTERM or fail-fast cancel before evaluating step `if:`
    if !rs.ctxs[ctx_id].cancelled {
        let cslot = rs.ctxs[ctx_id].cancel_slot;
        if is_cancelled() || (cslot >= 0 && cancel_slot_get(cslot)) {
            rs.ctxs[ctx_id].cancelled = true;
        }
    }
    let was_cancelled = rs.ctxs[ctx_id].cancelled;
    let job_timed_out_already = rs.ctxs[ctx_id].job_deadline_ns > 0 && clock_ns() >= rs.ctxs[ctx_id].job_deadline_ns;
    let is_cleanup = was_cancelled || job_timed_out_already || stage == STAGE_POST;

    // Evaluate `if` expression (scoped so no growable locals live across recursive calls)
    {
        var if_expr: u8[>..] = [];
        if stage == STAGE_MAIN {
            if step.raw_if >= 0 { val::scalar_to_str(p, step.raw_if, if_expr); }
        } else if stage == STAGE_PRE {
            let aid = rs.step_rts[rt_i].action_id;
            if aid >= 0 { if_expr.append(val::sget(p, ms.actions[aid].pre_if)); }
        } else {
            let aid = rs.step_rts[rt_i].action_id;
            if aid >= 0 { if_expr.append(val::sget(p, ms.actions[aid].post_if)); }
        }
        let def_status = if stage == STAGE_POST { expr::STATUS_ALWAYS } else { expr::STATUS_SUCCESS };
        let arepo = str(val::sget(p, rs.step_rts[rt_i].action_repo));
        let aref = str(val::sget(p, rs.step_rts[rt_i].action_ref));
        let ec_if = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, stage != STAGE_MAIN, arepo, aref);
        let enabled, if_err = expr::eval_bool(p, ec_if, if_expr, def_status);
        if if_err.len > 0 {
            val::obj_set_str(p, sr_obj, "outcome", "failure");
            val::obj_set_str(p, sr_obj, "conclusion", "failure");
            return val::intern(p, str("  ❌  Error in if-expression: \"if: ", if_expr, "\" (", if_err, ")"));
        }
        if !enabled {
            val::obj_set_str(p, sr_obj, "outcome", "skipped");
            val::obj_set_str(p, sr_obj, "conclusion", "skipped");
            return val::Str { .. };
        }
    }

    // Log step start & compute display name (interned fixed-size val::Str!)
    var disp_sp = val::Str { .. };
    {
        let ec_disp = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
        let disp_raw = model::step_display_name(p, step);
        var disp, _ = expr::interpolate(p, ec_disp, disp_raw);
        if find(disp, "::add-mask::") >= 0 { disp = str("add-mask command"); }
        logger::info(lg, str("⭐ Run ", stage_name(stage), " ", disp));
        disp_sp = val::intern(p, disp);
    }

    // Prepare runner file command paths (interned fixed-size val::Str!) & clean 0666 files
    let ee = rs.envs[rs.ctxs[ctx_id].env_id];
    var out_f_sp = val::Str { .. };
    var st_f_sp = val::Str { .. };
    var path_f_sp = val::Str { .. };
    var env_f_sp = val::Str { .. };
    var sum_f_sp = val::Str { .. };
    {
        let ee_ap = str(val::sget(p, ee.act_path));
        out_f_sp = val::intern(p, str(ee_ap, "/workflow/outputcmd.txt"));
        st_f_sp = val::intern(p, str(ee_ap, "/workflow/statecmd.txt"));
        path_f_sp = val::intern(p, str(ee_ap, "/workflow/pathcmd.txt"));
        env_f_sp = val::intern(p, str(ee_ap, "/workflow/envs.txt"));
        sum_f_sp = val::intern(p, str(ee_ap, "/workflow/SUMMARY.md"));
        val::obj_set_str(p, senv, "GITHUB_OUTPUT", val::sget(p, out_f_sp));
        val::obj_set_str(p, senv, "GITHUB_STATE", val::sget(p, st_f_sp));
        val::obj_set_str(p, senv, "GITHUB_PATH", val::sget(p, path_f_sp));
        val::obj_set_str(p, senv, "GITHUB_ENV", val::sget(p, env_f_sp));
        val::obj_set_str(p, senv, "GITHUB_STEP_SUMMARY", val::sget(p, sum_f_sp));
        if !cfg.dryrun {
            let _ = runner_env::copy_workflow_cmd_files(p, ee);
        }
    }

    // Compute effective step/job deadline (fixed-size i64!)
    var step_deadline: i64 = 0;
    if !cfg.dryrun {
        step_deadline = compute_step_deadline_ns(p, ms, cfg, rs, ctx_id, val::sget(p, step.timeout_minutes), senv, is_cleanup);
    }

    // Dispatch actual step execution (fixed-size val::Str step_err_sp!)
    var step_err_sp = val::Str { .. };
    if stype == model::STEP_INVALID {
        step_err_sp = val::intern(p, "invalid step: must specify either 'run' or 'uses'");
    } else if stype == model::STEP_RUN {
        let e = exec_step_run(p, ms, cfg, lg, rs, ctx_id, si, senv, step_deadline, is_cleanup);
        if e.len > 0 { step_err_sp = val::intern(p, e); }
    } else if stype == model::STEP_USES_DOCKER_URL {
        let e = exec_step_docker_url(p, ms, cfg, lg, rs, ctx_id, si, senv, step_deadline, is_cleanup);
        if e.len > 0 { step_err_sp = val::intern(p, e); }
    } else if stype == model::STEP_USES_ACTION_LOCAL || stype == model::STEP_USES_ACTION_REMOTE {
        if stage == STAGE_MAIN && rs.step_rts[rt_i].is_checkout {
            if !cfg.dryrun && !cfg.bind_workdir {
                let ec_co = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
                var co_path: u8[>..] = [];
                if step.raw_with >= 0 && p.vals[step.raw_with].kind == val::KIND_OBJ {
                    let wp = str(val::obj_get_str(p, step.raw_with, "path"));
                    if wp.len > 0 {
                        let iv, _ = expr::interpolate(p, ec_co, wp);
                        co_path = copy(iv);
                    }
                }
                let ee_ws = str(val::sget(p, ee.workspace_path));
                let dest = if co_path.len > 0 { val::path_join(ee_ws, co_path) } else { str(ee_ws) };
                let e = runner_env::copy_dir_to_env(p, ee, cfg.workdir, dest, cfg.use_gitignore);
                if e.len > 0 { step_err_sp = val::intern(p, e); }
            }
        } else {
            if stage == STAGE_MAIN && stype == model::STEP_USES_ACTION_LOCAL {
                if !cfg.dryrun {
                    let e = prepare_step_action(p, ms, cfg, lg, rs, ctx_id, si);
                    if e.len > 0 { step_err_sp = val::intern(p, e); }
                }
            }
            if step_err_sp.len == 0 && !cfg.dryrun {
                let aid = rs.step_rts[rt_i].action_id;
                if aid >= 0 {
                    populate_action_state_and_defaults(p, ms, cfg, rs, ctx_id, si, senv, aid);
                    let uk = ms.actions[aid].using_kind;
                    if model::is_node_using(uk) {
                        let e = exec_action_as_node(p, ms, cfg, lg, rs, ctx_id, si, senv, aid, stage, step_deadline, is_cleanup);
                        if e.len > 0 { step_err_sp = val::intern(p, e); }
                    } else if uk == model::USING_DOCKER {
                        let e = exec_action_as_docker(p, ms, cfg, lg, rs, ctx_id, si, senv, aid, stage, step_deadline, is_cleanup);
                        if e.len > 0 { step_err_sp = val::intern(p, e); }
                    } else if uk == model::USING_COMPOSITE {
                        if stage == STAGE_PRE || stage == STAGE_MAIN {
                            let cerr = copy_remote_action_to_env(p, ms, cfg, rs, ctx_id, si);
                            if cerr.len > 0 { step_err_sp = val::intern(p, cerr); }
                        }
                        if step_err_sp.len == 0 {
                            let child_ctx = ensure_composite_ctx(p, ms, cfg, rs, ctx_id, si, senv, aid);
                            step_err_sp = exec_composite_stage(p, ms, cfg, lg, rs, ctx_id, si, child_ctx, aid, stage);
                        }
                    } else {
                        step_err_sp = val::intern(p, str("unsupported runs.using value: ", val::sget(p, ms.actions[aid].using_str)));
                    }
                }
            }
        }
    }

    // Handle failure, timeout, cancellation & continue-on-error
    if step_err_sp.len == 0 {
        logger::log_step_result(lg, str(stage_name(stage), " ", val::sget(p, disp_sp)), "success");
    } else if val::sget(p, step_err_sp) == "cancelled" {
        rs.ctxs[ctx_id].cancelled = true;
        val::obj_set_str(p, sr_obj, "outcome", "cancelled");
        val::obj_set_str(p, sr_obj, "conclusion", "cancelled");
        logger::log_step_result(lg, str(stage_name(stage), " ", val::sget(p, disp_sp)), "cancelled");
    } else {
        if val::sget(p, step_err_sp) == "step timed out" {
            let jdl = rs.ctxs[ctx_id].job_deadline_ns;
            if jdl > 0 && clock_ns() >= jdl {
                logger::err(lg, "The job has exceeded the maximum execution time");
                step_err_sp = val::intern(p, "job timed out");
            } else {
                logger::err(lg, "The step has exceeded the maximum execution time");
            }
        }
        val::obj_set_str(p, sr_obj, "outcome", "failure");
        var cont_on_err = false;
        if step.raw_continue_on_error >= 0 && val::sget(p, step_err_sp) != "job timed out" {
            var coe_s: u8[>..] = [];
            val::scalar_to_str(p, step.raw_continue_on_error, coe_s);
            if trim(coe_s).len > 0 {
                let arepo = str(val::sget(p, rs.step_rts[rt_i].action_repo));
                let aref = str(val::sget(p, rs.step_rts[rt_i].action_ref));
                let ec_c = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, senv, true, true, arepo, aref);
                let cb, cerr = expr::eval_bool(p, ec_c, coe_s, expr::STATUS_NONE);
                if cerr.len > 0 {
                    val::obj_set_str(p, sr_obj, "conclusion", "failure");
                    return val::intern(p, str("  ❌  Error in continue-on-error-expression: \"continue-on-error: ", coe_s, "\" (", cerr, ")"));
                }
                cont_on_err = cb;
            }
        }
        if cont_on_err {
            logger::info(lg, "Failed but continue next step");
            val::obj_set_str(p, sr_obj, "conclusion", "success");
            step_err_sp = val::Str { .. };
        } else {
            val::obj_set_str(p, sr_obj, "conclusion", "failure");
        }
        logger::log_step_result(lg, str(stage_name(stage), " ", val::sget(p, disp_sp)), "failure");
    }

    // Read back runner file commands (GITHUB_ENV, GITHUB_STATE, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY, GITHUB_PATH)
    if !cfg.dryrun {
        var env_data: u8[>..] = [];
        if runner_env::read_file_from_env(p, ee, val::sget(p, env_f_sp), env_data) && env_data.len > 0 {
            let tmp_env = val::new_obj(p);
            commands::parse_env_file(p, env_data, tmp_env, false);
            var cur = p.vals[tmp_env].first;
            while cur >= 0 {
                let k = str(val::sget(p, p.entries[cur].key));
                let v = str(val::as_str(p, p.entries[cur].val));
                if val::eq_fold(k, "NODE_OPTIONS") {
                    if step_err_sp.len == 0 {
                        step_err_sp = val::intern(p, str("Can't store ", k, " output parameter using '$GITHUB_ENV' command"));
                    }
                } else {
                    val::obj_set_str(p, rs.ctxs[ctx_id].env_obj, k, v);
                    val::obj_set_str(p, rs.ctxs[ctx_id].global_env_obj, k, v);
                }
                cur = p.entries[cur].next;
            }
        }

        var st_data: u8[>..] = [];
        if runner_env::read_file_from_env(p, ee, val::sget(p, st_f_sp), st_data) && st_data.len > 0 {
            let sid = str(val::sget(p, step.id));
            var smap = val::obj_get(p, rs.ctxs[ctx_id].step_state_obj, sid);
            if smap < 0 { smap = val::new_obj(p); val::obj_set(p, rs.ctxs[ctx_id].step_state_obj, sid, smap); }
            commands::parse_env_file(p, st_data, smap, false);
        }

        var out_data: u8[>..] = [];
        if runner_env::read_file_from_env(p, ee, val::sget(p, out_f_sp), out_data) && out_data.len > 0 {
            let out_map = val::obj_get(p, sr_obj, "outputs");
            if out_map >= 0 {
                commands::parse_env_file(p, out_data, out_map, false);
            }
        }

        var sum_data: u8[>..] = [];
        if runner_env::read_file_from_env(p, ee, val::sget(p, sum_f_sp), sum_data) && sum_data.len > 0 {
            logger::info(lg, str("  ⚙  Summary - ", sum_data));
        }

        var path_data: u8[>..] = [];
        if runner_env::read_file_from_env(p, ee, val::sget(p, path_f_sp), path_data) && path_data.len > 0 {
            var pview = path_data[..];
            if pview.len >= 3 && pview[0] == 239 && pview[1] == 187 && pview[2] == 191 {
                pview = pview[3..];
            }
            commands::parse_path_file(p, pview, rs.ctxs[ctx_id].extra_paths_arr);
        }
    }

    return step_err_sp;
}

// Run composite action stage (Pre forward, Main forward + map outputs + merge GlobalEnv, Post reverse).
recursive fn exec_composite_stage(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                                  rs: runner_env::RunnerState&, parent_ctx: i64, parent_si: i64, child_ctx: i64,
                                  aid: i64, stage: i32) -> val::Str {
    let cnt = rs.ctxs[child_ctx].step_models_count;
    var first_err = val::Str { .. };

    if stage == STAGE_PRE {
        for j in cnt {
            let e = run_step_stage(p, ms, cfg, lg, rs, child_ctx, j, STAGE_PRE);
            if e.len > 0 {
                logger::err(lg, val::sget(p, e));
                if first_err.len == 0 { first_err = e; }
            }
        }
        return first_err;
    }

    if stage == STAGE_POST {
        var j = cnt - 1;
        while j >= 0 {
            let e = run_step_stage(p, ms, cfg, lg, rs, child_ctx, j, STAGE_POST);
            if e.len > 0 {
                logger::err(lg, val::sget(p, e));
                if first_err.len == 0 { first_err = e; }
            }
            j -= 1;
        }
        return first_err;
    }

    let parent_step = ms.steps[rs.ctxs[parent_ctx].step_models_start + parent_si];
    if model::step_type(p, parent_step) == model::STEP_USES_ACTION_LOCAL {
        for j in cnt {
            let e = run_step_stage(p, ms, cfg, lg, rs, child_ctx, j, STAGE_PRE);
            if e.len > 0 {
                logger::err(lg, val::sget(p, e));
                if first_err.len == 0 { first_err = e; }
            }
        }
    }

    for j in cnt {
        let e = run_step_stage(p, ms, cfg, lg, rs, child_ctx, j, STAGE_MAIN);
        if e.len > 0 {
            logger::err(lg, val::sget(p, e));
            if first_err.len == 0 { first_err = e; }
        }
    }

    // Always map composite outputs back to parent step outputs (even if a step failed -> composite-fail-with-output!)
    let action = ms.actions[aid];
    if action.raw_outputs >= 0 && p.vals[action.raw_outputs].kind == val::KIND_OBJ {
        let ec_out = runner_env::build_eval_ctx(p, ms, cfg, rs, child_ctx, -1, false, true, "", "");
        let p_sid = str(val::sget(p, parent_step.id));
        let p_sr = val::obj_get(p, rs.ctxs[parent_ctx].step_results_obj, p_sid);
        let p_out = if p_sr >= 0 { val::obj_get(p, p_sr, "outputs") } else { -1 };
        if p_out >= 0 {
            var cur = p.vals[action.raw_outputs].first;
            while cur >= 0 {
                let oname = str(val::sget(p, p.entries[cur].key));
                let ospec = p.entries[cur].val;
                let nxt = p.entries[cur].next;
                if ospec >= 0 && p.vals[ospec].kind == val::KIND_OBJ {
                    var val_raw: u8[>..] = [];
                    let vv = val::obj_get(p, ospec, "value");
                    if vv >= 0 { val::scalar_to_str(p, vv, val_raw); }
                    let oval, _ = expr::interpolate(p, ec_out, val_raw);
                    val::obj_set_str(p, p_out, oname, oval);
                }
                cur = nxt;
            }
        }
    }

    runner_env::merge_obj_into(p, rs.ctxs[parent_ctx].global_env_obj, rs.ctxs[child_ctx].global_env_obj);
    runner_env::merge_obj_into(p, rs.ctxs[parent_ctx].env_obj, rs.ctxs[child_ctx].global_env_obj);

    return first_err;
}

// Parse remote reusable workflow `<org>/<repo>/.github/workflows/<file>@<ref>`
fn parse_remote_reusable_wf(uses: const u8[:]) -> u8[>..], u8[>..], u8[>..], u8[>..], bool {
    let at = find(uses, "@");
    if at <= 0 || at + 1 >= uses.len { return str(""), str(""), str(""), str(""), false; }
    let left = uses[..at];
    let ref_s = uses[at + 1..];
    let marker = "/.github/workflows/";
    let mi = find(left, marker);
    if mi <= 0 { return str(""), str(""), str(""), str(""), false; }
    let org_repo = left[..mi];
    let fname = left[mi + marker.len..];
    let sl = find(org_repo, "/");
    if sl <= 0 || sl + 1 >= org_repo.len || fname.len == 0 {
        return str(""), str(""), str(""), str(""), false;
    }
    return str(org_repo[..sl]), str(org_repo[sl + 1..]), str(fname), str(ref_s), true;
}

// Filter matrix combinations by CLI `--matrix k:v` filter map.
fn select_matrixes(p: const val::Pool&, mats: i64[:], filter_obj: i64) -> i64[>..] {
    var out: i64[>..] = [];
    if filter_obj < 0 || p.vals[filter_obj].count == 0 {
        for m in mats { out.push(m); }
        return out;
    }
    for m in mats {
        var keep = true;
        var cur = p.vals[m].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            let allowed = val::obj_get(p, filter_obj, k);
            if allowed >= 0 && p.vals[allowed].kind == val::KIND_OBJ {
                var vs: u8[>..] = [];
                val::scalar_to_str(p, p.entries[cur].val, vs);
                if !val::obj_has(p, allowed, vs) {
                    keep = false;
                    break;
                }
            }
            cur = p.entries[cur].next;
        }
        if keep { out.push(m); }
    }
    return out;
}

// Allocate and initialize a job-level RunCtx.
fn create_job_ctx(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, rs: runner_env::RunnerState&,
                  wf_id: i64, job_id: i64, matrix_obj: i64, caller_ctx: i64, suffix_idx: i64) -> i64 {
    let wf = ms.workflows[wf_id];
    let job = ms.jobs[job_id];

    // Copy job steps so auto-assigned numeric IDs don't conflict across matrix runs
    let sstart = ms.steps.len;
    for i in job.step_count {
        var st = ms.steps[job.step_start + i];
        if st.id.len == 0 { st.id = val::intern(p, str(i)); }
        ms.steps.push(st);
    }

    // Build initial env: workflow.env -> job.env -> config.env + ACT=true
    let env_obj = val::new_obj(p);
    runner_env::merge_obj_into(p, env_obj, wf.raw_env);
    runner_env::merge_obj_into(p, env_obj, job.raw_env);
    runner_env::merge_obj_into(p, env_obj, cfg.env_obj);
    val::obj_set_str(p, env_obj, "ACT", "true");

    let rt_start = rs.step_rts.len;
    for i in job.step_count {
        rs.step_rts.push(runner_env::StepRuntime { .. });
    }
    let cid = rs.ctxs.len;
    let rc = runner_env::RunCtx {
        name: job.name,
        job_name: job.name,
        wf_id: wf_id,
        job_id: job_id,
        env_id: -1,
        matrix_obj: matrix_obj,
        env_obj: env_obj,
        global_env_obj: val::new_obj(p),
        extra_paths_arr: val::new_arr(p),
        step_results_obj: val::new_obj(p),
        step_state_obj: val::new_obj(p),
        parent_ctx: -1,
        caller_ctx: caller_ctx,
        step_models_start: sstart,
        step_models_count: job.step_count,
        step_rt_start: rt_start,
        ..
    };
    rs.ctxs.push(rc);

    // Interpolate job display name
    let ec = runner_env::build_eval_ctx(p, ms, cfg, rs, cid, -1, false, false, "", "");
    let interp_name, _ = expr::interpolate(p, ec, val::sget(p, job.name));
    rs.ctxs[cid].job_name = val::intern(p, interp_name);
    if suffix_idx > 0 {
        rs.ctxs[cid].name = val::intern(p, str(interp_name, "-", suffix_idx));
    } else {
        rs.ctxs[cid].name = val::intern(p, interp_name);
    }
    return cid;
}

fn encode_plan_val(p: val::Pool&, plan: const planner::Plan&) -> i64 {
    let stages_arr = val::new_arr(p);
    for s_idx in plan.stages.len {
        let st = plan.stages[s_idx];
        let s_arr = val::new_arr(p);
        for r_off in st.run_count {
            let run = plan.runs[st.run_start + r_off];
            let r_obj = val::new_obj(p);
            val::obj_set_int(p, r_obj, "w", run.wf_id);
            val::obj_set_int(p, r_obj, "j", run.job_id);
            val::arr_push(p, s_arr, r_obj);
        }
        val::arr_push(p, stages_arr, s_arr);
    }
    return stages_arr;
}

// Execute a single RunCtx (either default job or reusable workflow call).
recursive fn exec_job_ctx(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                          rs: runner_env::RunnerState&, ctx_id: i64) -> val::Str {
    let job_id = rs.ctxs[ctx_id].job_id;
    var jtype: i32 = 0;
    {
        let jt, jterr = model::job_type(p, ms.jobs[job_id]);
        if jt == model::JOB_INVALID {
            ms.jobs[job_id].result = val::intern(p, "failure");
            return val::intern(p, jterr);
        }
        jtype = jt;
    }

    // Set logger prefix for this job (save fixed-size interned span)
    let prev_prefix = val::intern(p, lg.prefix);
    lg.prefix.clear();
    if cfg.log_prefix_job_id {
        lg.prefix.append(val::sget(p, ms.jobs[job_id].job_id));
    } else {
        lg.prefix.append(runner_env::rc_full_string(p, ms, rs, ctx_id));
    }

    // Evaluate job `if:` expression (scoped so no growable locals stay live)
    {
        var job_if: u8[>..] = [];
        if ms.jobs[job_id].raw_if >= 0 {
            val::scalar_to_str(p, ms.jobs[job_id].raw_if, job_if);
        }
        let ec_if = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
        let enabled, if_err = expr::eval_bool(p, ec_if, job_if, expr::STATUS_SUCCESS);
        if if_err.len > 0 {
            ms.jobs[job_id].result = val::intern(p, "failure");
            logger::log_job_result(lg, val::sget(p, rs.ctxs[ctx_id].name), "failure");
            lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
            return val::intern(p, str("  ❌  Error in if-expression: \"if: ", job_if, "\" (", if_err, ")"));
        }
        if !enabled {
            if val::sget(p, ms.jobs[job_id].result).len == 0 {
                ms.jobs[job_id].result = val::intern(p, "skipped");
            }
            logger::debug(lg, str("Skipping job '", val::sget(p, ms.jobs[job_id].name), "' due to '", job_if, "'"));
            lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
            return val::Str { .. };
        }
    }

    // Reusable workflow job
    if jtype == model::JOB_REUSABLE_LOCAL || jtype == model::JOB_REUSABLE_REMOTE {
        var child_wf: i64 = -1;
        var sub_plan_val: i64 = -1;
        {
            let uses = str(val::sget(p, ms.jobs[job_id].uses));
            var wf_path: u8[>..] = [];
            if jtype == model::JOB_REUSABLE_LOCAL {
                let rel = if starts_with(uses, "./") { uses[2..] } else { uses[..] };
                wf_path = val::path_join(cfg.workdir, rel);
            } else {
                let org, repo, fname, ref_s, ok = parse_remote_reusable_wf(uses);
                if !ok {
                    ms.jobs[job_id].result = val::intern(p, "failure");
                    lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
                    return val::intern(p, str("expected format {owner}/{repo}/.github/workflows/{filename}@{ref}. Actual '", uses, "'"));
                }
                let gh = runner_env::build_github_ctx(p, ms, cfg, rs, ctx_id, "", "");
                var srv_url = str(val::obj_get_str(p, gh, "server_url"));
                var tok = str(val::obj_get_str(p, gh, "token"));
                let slug = str(org, "/", repo);
                if cfg.replace_ghe_arr >= 0 {
                    var rcur = p.vals[cfg.replace_ghe_arr].first;
                    while rcur >= 0 {
                        if val::eq_fold(val::as_str(p, p.entries[rcur].val), slug) {
                            srv_url = str("https://github.com");
                            tok = str(cfg.replace_ghe_token);
                            break;
                        }
                        rcur = p.entries[rcur].next;
                    }
                }
                let key_full = str(srv_url, "/", slug, "@", ref_s);
                let key_short = str(slug, "@", ref_s);
                var repo_dir = str(val::obj_get_str(p, cfg.local_repos_obj, key_full));
                if repo_dir.len == 0 { repo_dir = str(val::obj_get_str(p, cfg.local_repos_obj, key_short)); }
                if repo_dir.len == 0 {
                    let cache_dir = runner_env::resolve_action_cache_dir(cfg);
                    let dest_dir, ferr = git_repo::fetch_remote_action(cache_dir, str(srv_url, "/", slug), ref_s, tok, cfg.action_offline_mode);
                    if ferr.len > 0 {
                        ms.jobs[job_id].result = val::intern(p, "failure");
                        lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
                        return val::intern(p, ferr);
                    }
                    repo_dir = copy(dest_dir);
                }
                wf_path = val::path_join(val::path_join(repo_dir, ".github/workflows"), fname);
            }

            let wf_ids, lerr = planner::load_workflows_from_path(p, ms, wf_path, true, false);
            if lerr.len > 0 || wf_ids.len == 0 {
                ms.jobs[job_id].result = val::intern(p, "failure");
                lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
                let em = if lerr.len > 0 { str(lerr) } else { str("reusable workflow not found: ", wf_path) };
                return val::intern(p, em);
            }
            child_wf = wf_ids[0];
            var sub_plan = planner::Plan { .. };
            let perr = planner::plan_event(p, ms, wf_ids, "workflow_call", sub_plan);
            if perr.len > 0 {
                ms.jobs[job_id].result = val::intern(p, "failure");
                lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
                return val::intern(p, perr);
            }
            sub_plan_val = encode_plan_val(p, sub_plan);
        }

        let rerr = run_plan_internal(p, ms, cfg, lg, rs, sub_plan_val, ctx_id);

        // Map called workflow's `on.workflow_call.outputs` back to caller job outputs!
        let on_node = ms.workflows[child_wf].raw_on;
        if on_node >= 0 && p.vals[on_node].kind == val::KIND_OBJ {
            let wc = val::obj_get(p, on_node, "workflow_call");
            if wc >= 0 && p.vals[wc].kind == val::KIND_OBJ {
                let wcout = val::obj_get(p, wc, "outputs");
                if wcout >= 0 && p.vals[wcout].kind == val::KIND_OBJ {
                    let tmp_ctx = rs.ctxs.len;
                    rs.ctxs.push(runner_env::RunCtx {
                        wf_id: child_wf,
                        env_obj: val::new_obj(p),
                        step_results_obj: val::new_obj(p),
                        caller_ctx: ctx_id,
                        ..
                    });
                    let ec_wc = runner_env::build_eval_ctx(p, ms, cfg, rs, tmp_ctx, -1, false, false, "", "");
                    let mapped = val::new_obj(p);
                    var cur = p.vals[wcout].first;
                    while cur >= 0 {
                        let ok_name = str(val::sget(p, p.entries[cur].key));
                        let ospec = p.entries[cur].val;
                        let nxt = p.entries[cur].next;
                        if ospec >= 0 && p.vals[ospec].kind == val::KIND_OBJ {
                            var raw_v: u8[>..] = [];
                            let vv = val::obj_get(p, ospec, "value");
                            if vv >= 0 { val::scalar_to_str(p, vv, raw_v); }
                            let v1, _ = expr::interpolate(p, ec_wc, raw_v);
                            let v2, _ = expr::interpolate(p, ec_wc, v1);
                            val::obj_set_str(p, mapped, ok_name, v2);
                        }
                        cur = nxt;
                    }
                    ms.jobs[job_id].outputs_val = mapped;
                }
            }
        }

        if rerr.len > 0 {
            ms.jobs[job_id].result = val::intern(p, "failure");
        } else if val::sget(p, ms.jobs[job_id].result) != "failure" {
            ms.jobs[job_id].result = val::intern(p, "success");
        }
        lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
        return rerr;
    }

    // Default job: check platform image exists (scoped!)
    {
        let plat_img = runner_env::get_platform_image(p, ms, cfg, rs, ctx_id);
        if plat_img.len == 0 {
            let labels = runner_env::get_runs_on_labels(p, ms, cfg, rs, ctx_id);
            for l in labels {
                logger::info(lg, str("🚧  Skipping unsupported platform -- Try running with `-P ", val::sget(p, l), "=...`"));
            }
            lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
            return val::Str { .. };
        }
    }

    let step_cnt = rs.ctxs[ctx_id].step_models_count;
    if step_cnt == 0 {
        if val::sget(p, ms.jobs[job_id].result) != "failure" {
            ms.jobs[job_id].result = val::intern(p, "success");
        }
        lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
        return val::Str { .. };
    }

    // Early abort if already cancelled before starting job container
    if is_cancelled() || (rs.ctxs[ctx_id].cancel_slot >= 0 && cancel_slot_get(rs.ctxs[ctx_id].cancel_slot)) {
        rs.ctxs[ctx_id].cancelled = true;
        if val::sget(p, ms.jobs[job_id].result) != "failure" {
            ms.jobs[job_id].result = val::intern(p, "cancelled");
        }
        logger::log_job_result(lg, val::sget(p, rs.ctxs[ctx_id].name), "cancelled");
        lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
        return val::intern(p, "cancelled");
    }

    // Evaluate job-level `timeout-minutes` (default 360 min = 6h, matching GitHub Actions)
    if !cfg.dryrun {
        let jdur = eval_timeout_ns(p, ms, cfg, rs, ctx_id, val::sget(p, ms.jobs[job_id].timeout_minutes), -1);
        if jdur > 0 {
            rs.ctxs[ctx_id].job_deadline_ns = clock_ns() + jdur;
        } else {
            rs.ctxs[ctx_id].job_deadline_ns = clock_ns() + 21600000000000;
        }
    }

    // ---- Set up job (scoped!) ----
    {
        logger::info(lg, "⭐ Run Set up job");
        let setup_err = runner_env::start_env(p, ms, cfg, lg, rs, ctx_id);
        if setup_err.len > 0 {
            logger::err(lg, setup_err);
            logger::log_step_result(lg, "Set up job", "failure");
            ms.jobs[job_id].result = val::intern(p, "failure");
            logger::log_job_result(lg, val::sget(p, rs.ctxs[ctx_id].name), "failure");
            lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
            return val::intern(p, setup_err);
        }
        logger::log_step_result(lg, "Set up job", "success");
    }

    // Interpolate job-level rc.env_obj now that container/env is initialized
    {
        let ec_e = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
        let eobj = rs.ctxs[ctx_id].env_obj;
        var cur = p.vals[eobj].first;
        while cur >= 0 {
            let k = str(val::sget(p, p.entries[cur].key));
            var vs: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, vs);
            if find(vs, "${{") >= 0 {
                let iv, _ = expr::interpolate(p, ec_e, vs);
                val::obj_set_str(p, eobj, k, iv);
            }
            cur = p.entries[cur].next;
        }
    }

    var job_err = val::Str { .. };

    // ---- Pre steps (forward) ----
    for i in step_cnt {
        let e = run_step_stage(p, ms, cfg, lg, rs, ctx_id, i, STAGE_PRE);
        if e.len > 0 {
            logger::err(lg, val::sget(p, e));
            if job_err.len == 0 { job_err = e; }
            break;
        }
    }

    // ---- Main steps (forward) ----
    if job_err.len == 0 {
        for i in step_cnt {
            let e = run_step_stage(p, ms, cfg, lg, rs, ctx_id, i, STAGE_MAIN);
            if e.len > 0 {
                logger::err(lg, val::sget(p, e));
                if job_err.len == 0 { job_err = e; }
            }
        }
    }

    // ---- Post steps (reverse, always run even if a main step failed!) ----
    {
        var i = step_cnt - 1;
        while i >= 0 {
            let e = run_step_stage(p, ms, cfg, lg, rs, ctx_id, i, STAGE_POST);
            if e.len > 0 {
                logger::err(lg, val::sget(p, e));
                if job_err.len == 0 { job_err = e; }
            }
            i -= 1;
        }
    }

    // ---- Complete job: interpolate job outputs & stop container ----
    logger::info(lg, "⭐ Run Complete job");
    if ms.jobs[job_id].raw_outputs >= 0 && p.vals[ms.jobs[job_id].raw_outputs].kind == val::KIND_OBJ {
        let ec_o = runner_env::build_eval_ctx(p, ms, cfg, rs, ctx_id, -1, false, false, "", "");
        let out_map = val::new_obj(p);
        let ro = ms.jobs[job_id].raw_outputs;
        var cur = p.vals[ro].first;
        while cur >= 0 {
            let ok_name = str(val::sget(p, p.entries[cur].key));
            var raw_v: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, raw_v);
            let iv, _ = expr::interpolate(p, ec_o, raw_v);
            val::obj_set_str(p, out_map, ok_name, iv);
            cur = p.entries[cur].next;
        }
        ms.jobs[job_id].outputs_val = out_map;
    }
    runner_env::stop_env(p, cfg, lg, rs, ctx_id, job_err.len > 0);
    logger::log_step_result(lg, "Complete job", "success");

    // Set final job result (sticky "failure" across matrix legs; distinguish "cancelled")
    var final_res = "success";
    let prev_res = val::sget(p, ms.jobs[job_id].result);
    if prev_res == "failure" {
        final_res = "failure";
    } else if rs.ctxs[ctx_id].cancelled && (job_err.len == 0 || val::sget(p, job_err) == "cancelled") {
        final_res = "cancelled";
    } else if job_err.len > 0 {
        final_res = "failure";
    }
    // Preserve "failure" across matrix combinations for the same job_id (matching upstream job_executor.go:163)
    if val::sget(p, ms.jobs[job_id].result) != "failure" {
        ms.jobs[job_id].result = val::intern(p, final_res);
    }
    logger::log_job_result(lg, val::sget(p, rs.ctxs[ctx_id].name), final_res);

    lg.prefix.clear(); lg.prefix.append(val::sget(p, prev_prefix));
    return job_err;
}

// ---- Multi-threaded Parallel Job & Matrix Execution (`thread_fn` + typed queues §11.2) ----

struct WorkerResult {
    task_idx: i64,
    job_id: i64,
    result_code: i32,  // 0=success, 1=failure, 2=skipped, 3=cancelled
    payload: u8[>..],  // JSON {"outputs": {...}, "err": "..."}
}

fn encode_worker_task(p: val::Pool&, ms: const model::Store&, cfg: const runner_env::Config&,
                      lg: const logger::Logger&, rs: const runner_env::RunnerState&,
                      wf_id: i64, job_id: i64, mat_obj: i64, suffix: i64, cancel_slot: i64) -> u8[>..] {
    let root = val::new_obj(p);
    val::obj_set_str(p, root, "wf_file", val::sget(p, ms.workflows[wf_id].file));
    val::obj_set_str(p, root, "wf_path", val::sget(p, ms.workflows[wf_id].full_path));
    val::obj_set_str(p, root, "job_key", val::sget(p, ms.jobs[job_id].job_id));
    val::obj_set(p, root, "matrix", if mat_obj >= 0 { val::clone(p, mat_obj) } else { val::new_obj(p) });
    val::obj_set_int(p, root, "suffix", suffix);
    val::obj_set_int(p, root, "cancel_slot", cancel_slot);
    val::obj_set_str(p, root, "event_json", rs.event_json);

    // Serialize completed job results & outputs in this workflow for `needs` + transitive status
    let wf = ms.workflows[wf_id];
    let jstate = val::new_obj(p);
    for j in wf.job_start..wf.job_start + wf.job_count {
        let jk = str(val::sget(p, ms.jobs[j].job_id));
        let item = val::new_obj(p);
        val::obj_set_str(p, item, "result", val::sget(p, ms.jobs[j].result));
        if ms.jobs[j].outputs_val >= 0 {
            val::obj_set(p, item, "outputs", val::clone(p, ms.jobs[j].outputs_val));
        }
        val::obj_set(p, jstate, jk, item);
    }
    val::obj_set(p, root, "jobs_state", jstate);

    // Serialize Config
    let co = val::new_obj(p);
    val::obj_set_str(p, co, "actor", cfg.actor);
    val::obj_set_str(p, co, "workdir", cfg.workdir);
    val::obj_set_str(p, co, "action_cache_dir", cfg.action_cache_dir);
    val::obj_set_bool(p, co, "action_offline_mode", cfg.action_offline_mode);
    val::obj_set_bool(p, co, "bind_workdir", cfg.bind_workdir);
    val::obj_set_str(p, co, "event_name", cfg.event_name);
    val::obj_set_str(p, co, "event_path", cfg.event_path);
    val::obj_set_str(p, co, "default_branch", cfg.default_branch);
    val::obj_set_bool(p, co, "reuse_containers", cfg.reuse_containers);
    val::obj_set_bool(p, co, "force_pull", cfg.force_pull);
    val::obj_set_bool(p, co, "force_rebuild", cfg.force_rebuild);
    val::obj_set_bool(p, co, "dryrun", cfg.dryrun);
    val::obj_set_bool(p, co, "json_logger", cfg.json_logger);
    val::obj_set_bool(p, co, "verbose", cfg.verbose);
    val::obj_set_bool(p, co, "quiet", cfg.quiet);
    val::obj_set_bool(p, co, "log_output", cfg.log_output);
    val::obj_set_bool(p, co, "log_prefix_job_id", cfg.log_prefix_job_id);
    val::obj_set_bool(p, co, "insecure_secrets", cfg.insecure_secrets);
    val::obj_set_bool(p, co, "privileged", cfg.privileged);
    val::obj_set_str(p, co, "userns_mode", cfg.userns_mode);
    val::obj_set_str(p, co, "container_arch", cfg.container_arch);
    val::obj_set_str(p, co, "container_daemon_socket", cfg.container_daemon_socket);
    val::obj_set_str(p, co, "container_options", cfg.container_options);
    val::obj_set_str(p, co, "container_options_policy", cfg.container_options_policy);
    val::obj_set_bool(p, co, "use_gitignore", cfg.use_gitignore);
    val::obj_set_str(p, co, "github_instance", cfg.github_instance);
    val::obj_set_bool(p, co, "auto_remove", cfg.auto_remove);
    val::obj_set_bool(p, co, "no_skip_checkout", cfg.no_skip_checkout);
    val::obj_set_str(p, co, "remote_name", cfg.remote_name);
    val::obj_set_str(p, co, "token", cfg.token);
    val::obj_set_str(p, co, "network_mode", cfg.network_mode);
    val::obj_set_str(p, co, "artifact_server_path", cfg.artifact_server_path);
    val::obj_set_str(p, co, "artifact_server_url", cfg.artifact_server_url);
    val::obj_set_bool(p, co, "has_artifact_server", cfg.has_artifact_server);
    var akey_hex: u8[>..] = [];
    kact_crypto::hex_encode(cfg.artifact_auth_key[..], akey_hex);
    val::obj_set_str(p, co, "artifact_auth_key_hex", akey_hex);
    val::obj_set_str(p, co, "cache_server_url", cfg.cache_server_url);
    val::obj_set_str(p, co, "replace_ghe_token", cfg.replace_ghe_token);

    if cfg.platforms_obj >= 0 { val::obj_set(p, co, "platforms", val::clone(p, cfg.platforms_obj)); }
    if cfg.env_obj >= 0 { val::obj_set(p, co, "env", val::clone(p, cfg.env_obj)); }
    if cfg.secrets_obj >= 0 { val::obj_set(p, co, "secrets", val::clone(p, cfg.secrets_obj)); }
    if cfg.vars_obj >= 0 { val::obj_set(p, co, "vars", val::clone(p, cfg.vars_obj)); }
    if cfg.inputs_obj >= 0 { val::obj_set(p, co, "inputs", val::clone(p, cfg.inputs_obj)); }
    if cfg.local_repos_obj >= 0 { val::obj_set(p, co, "local_repos", val::clone(p, cfg.local_repos_obj)); }
    if cfg.cap_add_arr >= 0 { val::obj_set(p, co, "cap_add", val::clone(p, cfg.cap_add_arr)); }
    if cfg.cap_drop_arr >= 0 { val::obj_set(p, co, "cap_drop", val::clone(p, cfg.cap_drop_arr)); }
    if cfg.replace_ghe_arr >= 0 { val::obj_set(p, co, "replace_ghe", val::clone(p, cfg.replace_ghe_arr)); }
    val::obj_set(p, root, "cfg", co);

    // Serialize logger masks
    let masks = val::new_arr(p);
    for i in lg.mask_off.len {
        val::arr_push(p, masks, val::new_str(p, lg.mask_buf[lg.mask_off[i]..lg.mask_off[i] + lg.mask_len[i]]));
    }
    val::obj_set(p, root, "masks", masks);

    var out: u8[>..] = [];
    val::to_json(p, root, out, 0, false);
    return out;
}

fn hex_nibble(c: u8) -> u8 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return c - 'a' + 10; }
    if c >= 'A' && c <= 'F' { return c - 'A' + 10; }
    return 0;
}

thread_fn parallel_job_worker(task_idx: i64, orig_job_id: i64, task_json: u8[>..]) {
    var p = val::Pool { .. };
    var ms = model::Store { .. };
    var cfg = runner_env::Config { .. };
    var lg = logger::Logger { .. };
    var rs = runner_env::RunnerState { .. };

    let root, jerr = val::parse_json(p, task_json);
    if jerr.len > 0 || root < 0 {
        var pe: u8[>..] = [];
        format(pe, "{\"err\":\"worker failed to parse task json\"}");
        qput(WorkerResult { task_idx: task_idx, job_id: orig_job_id, result_code: 1, payload: copy(pe) });
        return;
    }

    let co = val::obj_get(p, root, "cfg");
    if co >= 0 && p.vals[co].kind == val::KIND_OBJ {
        cfg.actor.append(val::obj_get_str(p, co, "actor"));
        cfg.workdir.append(val::obj_get_str(p, co, "workdir"));
        cfg.action_cache_dir.append(val::obj_get_str(p, co, "action_cache_dir"));
        cfg.action_offline_mode = val::obj_get_bool(p, co, "action_offline_mode", false);
        cfg.bind_workdir = val::obj_get_bool(p, co, "bind_workdir", false);
        cfg.event_name.append(val::obj_get_str(p, co, "event_name"));
        cfg.event_path.append(val::obj_get_str(p, co, "event_path"));
        cfg.default_branch.append(val::obj_get_str(p, co, "default_branch"));
        cfg.reuse_containers = val::obj_get_bool(p, co, "reuse_containers", false);
        cfg.force_pull = val::obj_get_bool(p, co, "force_pull", false);
        cfg.force_rebuild = val::obj_get_bool(p, co, "force_rebuild", false);
        cfg.dryrun = val::obj_get_bool(p, co, "dryrun", false);
        cfg.json_logger = val::obj_get_bool(p, co, "json_logger", false);
        cfg.verbose = val::obj_get_bool(p, co, "verbose", false);
        cfg.quiet = val::obj_get_bool(p, co, "quiet", false);
        cfg.log_output = val::obj_get_bool(p, co, "log_output", true);
        cfg.log_prefix_job_id = val::obj_get_bool(p, co, "log_prefix_job_id", false);
        cfg.insecure_secrets = val::obj_get_bool(p, co, "insecure_secrets", false);
        cfg.privileged = val::obj_get_bool(p, co, "privileged", false);
        cfg.userns_mode.append(val::obj_get_str(p, co, "userns_mode"));
        cfg.container_arch.append(val::obj_get_str(p, co, "container_arch"));
        cfg.container_daemon_socket.append(val::obj_get_str(p, co, "container_daemon_socket"));
        cfg.container_options.append(val::obj_get_str(p, co, "container_options"));
        cfg.container_options_policy.append(val::obj_get_str(p, co, "container_options_policy"));
        cfg.use_gitignore = val::obj_get_bool(p, co, "use_gitignore", true);
        cfg.github_instance.append(val::obj_get_str(p, co, "github_instance"));
        cfg.auto_remove = val::obj_get_bool(p, co, "auto_remove", true);
        cfg.no_skip_checkout = val::obj_get_bool(p, co, "no_skip_checkout", false);
        cfg.remote_name.append(val::obj_get_str(p, co, "remote_name"));
        cfg.token.append(val::obj_get_str(p, co, "token"));
        cfg.network_mode.append(val::obj_get_str(p, co, "network_mode"));
        cfg.concurrent_jobs = 1; // avoid oversubscription inside nested reusable workflow calls
        cfg.artifact_server_path.append(val::obj_get_str(p, co, "artifact_server_path"));
        cfg.artifact_server_url.append(val::obj_get_str(p, co, "artifact_server_url"));
        cfg.has_artifact_server = val::obj_get_bool(p, co, "has_artifact_server", false);
        let ahex = val::obj_get_str(p, co, "artifact_auth_key_hex");
        if ahex.len == 64 {
            for bi in 32 {
                cfg.artifact_auth_key[bi] = (hex_nibble(ahex[bi * 2]) << 4) | hex_nibble(ahex[bi * 2 + 1]);
            }
        }
        cfg.cache_server_url.append(val::obj_get_str(p, co, "cache_server_url"));
        cfg.replace_ghe_token.append(val::obj_get_str(p, co, "replace_ghe_token"));

        cfg.platforms_obj = val::obj_get(p, co, "platforms");
        cfg.env_obj = val::obj_get(p, co, "env");
        cfg.secrets_obj = val::obj_get(p, co, "secrets");
        cfg.vars_obj = val::obj_get(p, co, "vars");
        cfg.inputs_obj = val::obj_get(p, co, "inputs");
        cfg.local_repos_obj = val::obj_get(p, co, "local_repos");
        cfg.cap_add_arr = val::obj_get(p, co, "cap_add");
        cfg.cap_drop_arr = val::obj_get(p, co, "cap_drop");
        cfg.replace_ghe_arr = val::obj_get(p, co, "replace_ghe");
    }

    lg.json_mode = cfg.json_logger;
    lg.quiet = cfg.quiet;
    lg.insecure_secrets = cfg.insecure_secrets;
    lg.level = if cfg.verbose { logger::LVL_DEBUG } else { logger::LVL_INFO };
    let masks = val::obj_get(p, root, "masks");
    if !cfg.insecure_secrets && masks >= 0 && p.vals[masks].kind == val::KIND_ARR {
        let mn = val::arr_len(p, masks);
        for i in mn { logger::add_mask(lg, val::as_str(p, val::arr_get(p, masks, i))); }
    }

    let wf_file = str(val::obj_get_str(p, root, "wf_file"));
    let wf_path = str(val::obj_get_str(p, root, "wf_path"));
    let job_key = str(val::obj_get_str(p, root, "job_key"));
    let mat_obj = val::obj_get(p, root, "matrix");
    let suffix = val::obj_get_int(p, root, "suffix", 0);
    let cslot = val::obj_get_int(p, root, "cancel_slot", -1);
    rs.event_json.append(val::obj_get_str(p, root, "event_json"));

    var wf_text: u8[>..] = [];
    if !read_file(wf_path, wf_text) {
        let res_obj = val::new_obj(p);
        val::obj_set_str(p, res_obj, "err", str("worker failed reading workflow: ", wf_path));
        var po: u8[>..] = [];
        val::to_json(p, res_obj, po, 0, false);
        qput(WorkerResult { task_idx: task_idx, job_id: orig_job_id, result_code: 1, payload: copy(po) });
        return;
    }
    let wf_doc, yerr = yaml::parse(p, wf_text);
    if yerr.len > 0 || wf_doc < 0 {
        let res_obj = val::new_obj(p);
        val::obj_set_str(p, res_obj, "err", yerr);
        var po: u8[>..] = [];
        val::to_json(p, res_obj, po, 0, false);
        qput(WorkerResult { task_idx: task_idx, job_id: orig_job_id, result_code: 1, payload: copy(po) });
        return;
    }
    let wf_id, lerr = model::load_workflow(p, ms, wf_doc, wf_file, wf_path, false);
    if lerr.len > 0 || wf_id < 0 {
        let res_obj = val::new_obj(p);
        val::obj_set_str(p, res_obj, "err", lerr);
        var po: u8[>..] = [];
        val::to_json(p, res_obj, po, 0, false);
        qput(WorkerResult { task_idx: task_idx, job_id: orig_job_id, result_code: 1, payload: copy(po) });
        return;
    }

    // Restore completed needs job results & outputs
    let jstate = val::obj_get(p, root, "jobs_state");
    if jstate >= 0 && p.vals[jstate].kind == val::KIND_OBJ {
        let wf = ms.workflows[wf_id];
        for j in wf.job_start..wf.job_start + wf.job_count {
            let jk = str(val::sget(p, ms.jobs[j].job_id));
            let st_item = val::obj_get(p, jstate, jk);
            if st_item >= 0 && p.vals[st_item].kind == val::KIND_OBJ {
                let r_s = val::obj_get_str(p, st_item, "result");
                if r_s.len > 0 { ms.jobs[j].result = val::intern(p, r_s); }
                let ov = val::obj_get(p, st_item, "outputs");
                if ov >= 0 { ms.jobs[j].outputs_val = val::clone(p, ov); }
            }
        }
    }

    let local_jid = model::workflow_find_job(p, ms, wf_id, job_key);
    if local_jid < 0 {
        let res_obj = val::new_obj(p);
        val::obj_set_str(p, res_obj, "err", str("worker job not found: ", job_key));
        var po: u8[>..] = [];
        val::to_json(p, res_obj, po, 0, false);
        qput(WorkerResult { task_idx: task_idx, job_id: orig_job_id, result_code: 1, payload: copy(po) });
        return;
    }

    let ctx_id = create_job_ctx(p, ms, cfg, rs, wf_id, local_jid, if mat_obj >= 0 { mat_obj } else { val::new_obj(p) }, -1, suffix);
    rs.ctxs[ctx_id].cancel_slot = cslot;
    let jerr = exec_job_ctx(p, ms, cfg, lg, rs, ctx_id);

    let res_s = val::sget(p, ms.jobs[local_jid].result);
    let rcode: i32 = if res_s == "cancelled" { 3 }
                     else if res_s == "failure" || jerr.len > 0 { 1 }
                     else if res_s == "skipped" { 2 }
                     else { 0 };
    let res_obj = val::new_obj(p);
    if jerr.len > 0 { val::obj_set_str(p, res_obj, "err", val::sget(p, jerr)); }
    if ms.jobs[local_jid].outputs_val >= 0 {
        val::obj_set(p, res_obj, "outputs", val::clone(p, ms.jobs[local_jid].outputs_val));
    }
    var po: u8[>..] = [];
    val::to_json(p, res_obj, po, 0, false);
    qput(WorkerResult { task_idx: task_idx, job_id: orig_job_id, result_code: rcode, payload: copy(po) });
}

struct StageTaskMeta {
    wf_id: i64 = -1,
    job_id: i64 = -1,
    mat_obj: i64 = -1,
    suffix: i64 = 0,
    max_parallel: i64 = 4,
    fail_fast: bool = true,
    cancel_slot: i64 = -1,
    state: i32 = 0, // 0=pending, 1=running, 2=done, 3=cancelled
    tid: i64 = -1,
}

// Execute a single stage's expanded tasks (encoded in ValPool array `stage_tasks_val`) using K OS worker threads
// with bounded concurrency, per-job `strategy.max-parallel`, stage-level `--concurrent-jobs`, and active `strategy.fail-fast` cancellation.
fn execute_stage_parallel(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                          rs: runner_env::RunnerState&, stage_tasks_val: i64, stage_conc: i64) -> val::Str {
    var tasks: StageTaskMeta[>..] = [];
    var slot_jids: i64[>..] = [];
    var slot_ids: i64[>..] = [];
    let nt = val::arr_len(p, stage_tasks_val);
    for ti in nt {
        let to = val::arr_get(p, stage_tasks_val, ti);
        let jid = val::obj_get_int(p, to, "j", -1);
        let ff = val::obj_get_bool(p, to, "ff", true);
        var cslot: i64 = -1;
        if ff {
            for si in slot_jids.len {
                if slot_jids[si] == jid { cslot = slot_ids[si]; break; }
            }
            if cslot < 0 {
                cslot = cancel_slot_alloc();
                if cslot >= 0 {
                    slot_jids.push(jid);
                    slot_ids.push(cslot);
                }
            }
        }
        tasks.push(StageTaskMeta {
            wf_id: val::obj_get_int(p, to, "w", -1),
            job_id: jid,
            mat_obj: val::obj_get_int(p, to, "m", -1),
            suffix: val::obj_get_int(p, to, "s", 0),
            max_parallel: val::obj_get_int(p, to, "mp", 4),
            fail_fast: ff,
            cancel_slot: cslot,
            ..
        });
    }
    var first_err = val::Str { .. };
    var in_flight: i64 = 0;

    loop {
        // Spawn as many pending tasks as concurrency limits allow (unless globally cancelled)
        if !is_cancelled() {
            for ti in tasks.len {
                if in_flight >= stage_conc { break; }
                if tasks[ti].state != 0 { continue; }
                // Check per-job max_parallel
                let jid = tasks[ti].job_id;
                var job_running: i64 = 0;
                for oi in tasks.len {
                    if tasks[oi].job_id == jid && tasks[oi].state == 1 { job_running += 1; }
                }
                if job_running >= tasks[ti].max_parallel { continue; }

                let tjson = encode_worker_task(p, ms, cfg, lg, rs, tasks[ti].wf_id, jid, tasks[ti].mat_obj, tasks[ti].suffix, tasks[ti].cancel_slot);
                let tid = thread_spawn(parallel_job_worker, ti, jid, copy(tjson));
                tasks[ti].tid = tid;
                tasks[ti].state = 1;
                in_flight += 1;
            }
        }

        if in_flight == 0 { break; }

        // Wait for next completed worker result
        let wr = qget<WorkerResult>();
        in_flight -= 1;
        let ti = wr.task_idx;
        if ti >= 0 && ti < tasks.len {
            tasks[ti].state = 2;
            if tasks[ti].tid > 0 {
                let _ = thread_wait(tasks[ti].tid);
                tasks[ti].tid = -1;
            }
        }

        let jid = wr.job_id;
        let rp, rperr = val::parse_json(p, wr.payload);
        var err_s: u8[>..] = [];
        if rperr.len == 0 && rp >= 0 && p.vals[rp].kind == val::KIND_OBJ {
            err_s = str(val::obj_get_str(p, rp, "err"));
            let outs = val::obj_get(p, rp, "outputs");
            if outs >= 0 && p.vals[outs].kind == val::KIND_OBJ {
                if ms.jobs[jid].outputs_val < 0 { ms.jobs[jid].outputs_val = val::new_obj(p); }
                runner_env::merge_obj_into(p, ms.jobs[jid].outputs_val, outs);
            }
        }

        if wr.result_code == 1 {
            ms.jobs[jid].result = val::intern(p, "failure");
            if err_s.len > 0 && first_err.len == 0 { first_err = val::intern(p, err_s); }
            // Apply strategy.fail-fast: cancel BOTH pending AND currently-running matrix siblings of this job!
            if ti >= 0 && ti < tasks.len && tasks[ti].fail_fast {
                if tasks[ti].cancel_slot >= 0 {
                    cancel_slot_set(tasks[ti].cancel_slot);
                }
                for oi in tasks.len {
                    if tasks[oi].job_id == jid && tasks[oi].state == 0 {
                        tasks[oi].state = 3;
                    }
                }
            }
        } else if wr.result_code == 3 {
            if val::sget(p, ms.jobs[jid].result) != "failure" {
                ms.jobs[jid].result = val::intern(p, "cancelled");
            }
            if err_s.len > 0 && first_err.len == 0 { first_err = val::intern(p, err_s); }
        } else if wr.result_code == 2 {
            if val::sget(p, ms.jobs[jid].result).len == 0 {
                ms.jobs[jid].result = val::intern(p, "skipped");
            }
        } else {
            if val::sget(p, ms.jobs[jid].result) != "failure" {
                ms.jobs[jid].result = val::intern(p, "success");
            }
        }
    }

    for slot in slot_ids {
        cancel_slot_free(slot);
    }

    return first_err;
}

// Execute all stages and jobs in a Plan (reusable workflow nested call path — always sequential inside caller/worker).
recursive fn run_plan_internal(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&,
                               rs: runner_env::RunnerState&, plan_val: i64, caller_ctx: i64) -> val::Str {
    var first_err = val::Str { .. };
    let n_stages = val::arr_len(p, plan_val);

    for s_idx in n_stages {
        if is_cancelled() {
            if first_err.len == 0 { first_err = val::intern(p, "cancelled"); }
            break;
        }
        let s_arr = val::arr_get(p, plan_val, s_idx);
        let n_runs = val::arr_len(p, s_arr);

        let stage_tasks_val = val::new_arr(p);
        {
            for r_off in n_runs {
                let r_obj = val::arr_get(p, s_arr, r_off);
                let wf_id = val::obj_get_int(p, r_obj, "w", -1);
                let job_id = val::obj_get_int(p, r_obj, "j", -1);

                let mat_arr = val::new_arr(p);
                var mat_failed = false;
                var fail_fast = true;
                let raw_strat = ms.jobs[job_id].raw_strategy;
                if raw_strat >= 0 && p.vals[raw_strat].kind == val::KIND_OBJ {
                    fail_fast = val::obj_get_bool(p, raw_strat, "fail-fast", true);
                    let raw_mat = val::obj_get(p, raw_strat, "matrix");
                    if raw_mat >= 0 {
                        let strat_ctx = create_job_ctx(p, ms, cfg, rs, wf_id, job_id, val::new_obj(p), caller_ctx, 0);
                        var ec_m = runner_env::build_eval_ctx(p, ms, cfg, rs, strat_ctx, -1, false, false, "", "");
                        let eval_mat = expr::eval_val_node(p, ec_m, raw_mat);
                        if ec_m.has_err {
                            let merr = val::sget(p, ec_m.err_msg);
                            logger::err(lg, str("Error while evaluating matrix: ", merr));
                            ms.jobs[job_id].result = val::intern(p, "failure");
                            if first_err.len == 0 { first_err = ec_m.err_msg; }
                            mat_failed = true;
                        } else {
                            let mat_node = if eval_mat >= 0 { eval_mat } else { raw_mat };
                            let expanded, xerr = model::expand_matrix(p, mat_node);
                            if xerr.len > 0 {
                                logger::err(lg, xerr);
                                ms.jobs[job_id].result = val::intern(p, "failure");
                                if first_err.len == 0 { first_err = val::intern(p, xerr); }
                                mat_failed = true;
                            } else {
                                let filtered = select_matrixes(p, expanded, cfg.matrix_filter_obj);
                                for m in filtered { val::arr_push(p, mat_arr, m); }
                            }
                        }
                    } else {
                        val::arr_push(p, mat_arr, val::new_obj(p));
                    }
                } else {
                    val::arr_push(p, mat_arr, val::new_obj(p));
                }
                if mat_failed { continue; }

                let mcount = val::arr_len(p, mat_arr);
                for mi in mcount {
                    let suffix = if mcount > 1 { mi + 1 } else { 0 };
                    let m_obj = val::arr_get(p, mat_arr, mi);
                    let to = val::new_obj(p);
                    val::obj_set_int(p, to, "w", wf_id);
                    val::obj_set_int(p, to, "j", job_id);
                    val::obj_set_int(p, to, "m", m_obj);
                    val::obj_set_int(p, to, "s", suffix);
                    val::obj_set_bool(p, to, "ff", fail_fast);
                    val::arr_push(p, stage_tasks_val, to);
                }
            }
        }

        let nt = val::arr_len(p, stage_tasks_val);
        for ti in nt {
            if is_cancelled() { break; }
            let to = val::arr_get(p, stage_tasks_val, ti);
            let wf_id = val::obj_get_int(p, to, "w", -1);
            let job_id = val::obj_get_int(p, to, "j", -1);
            let m_obj = val::obj_get_int(p, to, "m", -1);
            let suffix = val::obj_get_int(p, to, "s", 0);
            let fail_fast = val::obj_get_bool(p, to, "ff", true);
            if fail_fast && suffix > 1 && val::sget(p, ms.jobs[job_id].result) == "failure" {
                continue;
            }
            let ctx_id = create_job_ctx(p, ms, cfg, rs, wf_id, job_id, m_obj, caller_ctx, suffix);
            let jerr = exec_job_ctx(p, ms, cfg, lg, rs, ctx_id);
            if jerr.len > 0 && first_err.len == 0 {
                first_err = jerr;
            }
        }
    }

    // Check handleFailure across all jobs in plan
    for s_idx in n_stages {
        let s_arr = val::arr_get(p, plan_val, s_idx);
        let n_runs = val::arr_len(p, s_arr);
        for r_off in n_runs {
            let r_obj = val::arr_get(p, s_arr, r_off);
            let job_id = val::obj_get_int(p, r_obj, "j", -1);
            let job = ms.jobs[job_id];
            if val::sget(p, job.result) == "failure" {
                let jname = val::sget(p, job.name);
                if first_err.len > 0 {
                    return val::intern(p, str("Job '", jname, "' failed: ", val::sget(p, first_err)));
                }
                return val::intern(p, str("Job '", jname, "' failed"));
            }
        }
    }
    return first_err;
}

// Top-level entry point to execute a Plan with Config (supports multi-threaded parallel stages & matrixes!).
fn run_plan(p: val::Pool&, ms: model::Store&, cfg: const runner_env::Config&, lg: logger::Logger&, plan: const planner::Plan&) -> u8[>..] {
    var rs = runner_env::RunnerState { .. };
    let perr = prepare_runner_state(p, cfg, lg, rs);
    if perr.len > 0 { return perr; }
    let plan_val = encode_plan_val(p, plan);

    var first_err = val::Str { .. };
    let n_stages = val::arr_len(p, plan_val);
    let stage_conc: i64 = if cfg.concurrent_jobs > 0 { cfg.concurrent_jobs } else { 1 };

    for s_idx in n_stages {
        if is_cancelled() {
            if first_err.len == 0 { first_err = val::intern(p, "cancelled"); }
            break;
        }
        let s_arr = val::arr_get(p, plan_val, s_idx);
        let n_runs = val::arr_len(p, s_arr);
        let stage_tasks_val = val::new_arr(p);
        var can_parallel = false;

        for r_off in n_runs {
            let r_obj = val::arr_get(p, s_arr, r_off);
            let wf_id = val::obj_get_int(p, r_obj, "w", -1);
            let job_id = val::obj_get_int(p, r_obj, "j", -1);

            let mat_arr = val::new_arr(p);
            var mat_failed = false;
            var fail_fast = true;
            var max_par: i64 = 0;
            let raw_strat = ms.jobs[job_id].raw_strategy;
            if raw_strat >= 0 && p.vals[raw_strat].kind == val::KIND_OBJ {
                fail_fast = val::obj_get_bool(p, raw_strat, "fail-fast", true);
                max_par = val::obj_get_int(p, raw_strat, "max-parallel", 0);
                let raw_mat = val::obj_get(p, raw_strat, "matrix");
                if raw_mat >= 0 {
                    let strat_ctx = create_job_ctx(p, ms, cfg, rs, wf_id, job_id, val::new_obj(p), -1, 0);
                    var ec_m = runner_env::build_eval_ctx(p, ms, cfg, rs, strat_ctx, -1, false, false, "", "");
                    let eval_mat = expr::eval_val_node(p, ec_m, raw_mat);
                    if ec_m.has_err {
                        let merr = val::sget(p, ec_m.err_msg);
                        logger::err(lg, str("Error while evaluating matrix: ", merr));
                        ms.jobs[job_id].result = val::intern(p, "failure");
                        if first_err.len == 0 { first_err = ec_m.err_msg; }
                        mat_failed = true;
                    } else {
                        let mat_node = if eval_mat >= 0 { eval_mat } else { raw_mat };
                        let expanded, xerr = model::expand_matrix(p, mat_node);
                        if xerr.len > 0 {
                            logger::err(lg, xerr);
                            ms.jobs[job_id].result = val::intern(p, "failure");
                            if first_err.len == 0 { first_err = val::intern(p, xerr); }
                            mat_failed = true;
                        } else {
                            let filtered = select_matrixes(p, expanded, cfg.matrix_filter_obj);
                            for m in filtered { val::arr_push(p, mat_arr, m); }
                        }
                    }
                } else {
                    val::arr_push(p, mat_arr, val::new_obj(p));
                }
            } else {
                val::arr_push(p, mat_arr, val::new_obj(p));
            }
            if mat_failed { continue; }

            let mcount = val::arr_len(p, mat_arr);
            let eff_mp = if max_par > 0 { max_par } else { if mcount > 0 { mcount } else { 1 } };
            for mi in mcount {
                let suffix = if mcount > 1 { mi + 1 } else { 0 };
                let m_obj = val::arr_get(p, mat_arr, mi);
                let to = val::new_obj(p);
                val::obj_set_int(p, to, "w", wf_id);
                val::obj_set_int(p, to, "j", job_id);
                val::obj_set_int(p, to, "m", m_obj);
                val::obj_set_int(p, to, "s", suffix);
                val::obj_set_bool(p, to, "ff", fail_fast);
                val::obj_set_int(p, to, "mp", eff_mp);
                val::arr_push(p, stage_tasks_val, to);
            }
        }

        let nt_stage = val::arr_len(p, stage_tasks_val);
        if !cfg.dryrun && nt_stage > 1 && stage_conc > 1 {
            can_parallel = true;
            for ti in nt_stage {
                let to = val::arr_get(p, stage_tasks_val, ti);
                let wid = val::obj_get_int(p, to, "w", -1);
                let wp = val::sget(p, ms.workflows[wid].full_path);
                if wp.len == 0 || !file_exists(wp) { can_parallel = false; break; }
            }
        }

        if can_parallel {
            let par_err = execute_stage_parallel(p, ms, cfg, lg, rs, stage_tasks_val, stage_conc);
            if par_err.len > 0 && first_err.len == 0 { first_err = par_err; }
        } else {
            for ti in nt_stage {
                if is_cancelled() { break; }
                let to = val::arr_get(p, stage_tasks_val, ti);
                let wf_id = val::obj_get_int(p, to, "w", -1);
                let job_id = val::obj_get_int(p, to, "j", -1);
                let m_obj = val::obj_get_int(p, to, "m", -1);
                let suffix = val::obj_get_int(p, to, "s", 0);
                let fail_fast = val::obj_get_bool(p, to, "ff", true);
                if fail_fast && suffix > 1 && val::sget(p, ms.jobs[job_id].result) == "failure" {
                    continue;
                }
                let ctx_id = create_job_ctx(p, ms, cfg, rs, wf_id, job_id, m_obj, -1, suffix);
                let jerr = exec_job_ctx(p, ms, cfg, lg, rs, ctx_id);
                if jerr.len > 0 && first_err.len == 0 {
                    first_err = jerr;
                }
            }
        }
    }

    // Check handleFailure across all jobs in plan
    for s_idx in n_stages {
        let s_arr = val::arr_get(p, plan_val, s_idx);
        let n_runs = val::arr_len(p, s_arr);
        for r_off in n_runs {
            let r_obj = val::arr_get(p, s_arr, r_off);
            let job_id = val::obj_get_int(p, r_obj, "j", -1);
            let job = ms.jobs[job_id];
            if val::sget(p, job.result) == "failure" {
                let jname = val::sget(p, job.name);
                if first_err.len > 0 {
                    return str("Job '", jname, "' failed: ", val::sget(p, first_err));
                }
                return str("Job '", jname, "' failed");
            }
        }
    }
    return str(val::sget(p, first_err));
}
