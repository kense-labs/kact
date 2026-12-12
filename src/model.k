namespace model;

import std;
import .val;

// Step types
let STEP_RUN: i32                      = 0;
let STEP_USES_DOCKER_URL: i32          = 1;
let STEP_USES_ACTION_LOCAL: i32        = 2;
let STEP_USES_ACTION_REMOTE: i32       = 3;
let STEP_REUSABLE_WORKFLOW_LOCAL: i32  = 4;
let STEP_REUSABLE_WORKFLOW_REMOTE: i32 = 5;
let STEP_INVALID: i32                  = 6;

// Job types
let JOB_DEFAULT: i32                   = 0;
let JOB_REUSABLE_LOCAL: i32            = 1;
let JOB_REUSABLE_REMOTE: i32           = 2;
let JOB_INVALID: i32                   = 3;

// Action runs.using
let USING_INVALID: i32   = 0;
let USING_NODE12: i32    = 1;
let USING_NODE16: i32    = 2;
let USING_NODE20: i32    = 3;
let USING_NODE24: i32    = 4;
let USING_DOCKER: i32    = 5;
let USING_COMPOSITE: i32 = 6;

struct RunDefaults {
    shell: val::Str = val::Str { .. },
    working_dir: val::Str = val::Str { .. },
}

struct Step {
    id: val::Str = val::Str { .. },
    name: val::Str = val::Str { .. },
    uses: val::Str = val::Str { .. },
    run: val::Str = val::Str { .. },
    working_dir: val::Str = val::Str { .. },
    shell: val::Str = val::Str { .. },
    workflow_shell: val::Str = val::Str { .. },
    raw_if: i64 = -1,
    raw_env: i64 = -1,
    raw_with: i64 = -1,
    raw_continue_on_error: i64 = -1,
    timeout_minutes: val::Str = val::Str { .. },
}

struct Job {
    wf_id: i64 = -1,
    job_id: val::Str = val::Str { .. },
    name: val::Str = val::Str { .. },
    raw_needs: i64 = -1,
    raw_runs_on: i64 = -1,
    raw_env: i64 = -1,
    raw_if: i64 = -1,
    raw_container: i64 = -1,
    raw_services: i64 = -1,
    raw_strategy: i64 = -1,
    raw_outputs: i64 = -1,
    raw_with: i64 = -1,
    raw_secrets: i64 = -1,
    uses: val::Str = val::Str { .. },
    timeout_minutes: val::Str = val::Str { .. },
    defaults: RunDefaults = RunDefaults { .. },
    step_start: i64 = 0,
    step_count: i64 = 0,
    // Runtime mutable job result ("", "success", "failure", "skipped", "cancelled")
    result: val::Str = val::Str { .. },
    // Evaluated job outputs ValId (KIND_OBJ)
    outputs_val: i64 = -1,
}

struct Workflow {
    file: val::Str = val::Str { .. },
    full_path: val::Str = val::Str { .. },
    name: val::Str = val::Str { .. },
    raw_root: i64 = -1,
    raw_on: i64 = -1,
    raw_env: i64 = -1,
    defaults: RunDefaults = RunDefaults { .. },
    job_start: i64 = 0,
    job_count: i64 = 0,
}

struct Action {
    name: val::Str = val::Str { .. },
    description: val::Str = val::Str { .. },
    using_kind: i32 = 0,
    using_str: val::Str = val::Str { .. },
    raw_inputs: i64 = -1,
    raw_outputs: i64 = -1,
    raw_env: i64 = -1,
    main_entry: val::Str = val::Str { .. },
    pre_entry: val::Str = val::Str { .. },
    pre_if: val::Str = val::Str { .. },
    post_entry: val::Str = val::Str { .. },
    post_if: val::Str = val::Str { .. },
    image: val::Str = val::Str { .. },
    pre_entrypoint: val::Str = val::Str { .. },
    entrypoint: val::Str = val::Str { .. },
    post_entrypoint: val::Str = val::Str { .. },
    raw_args: i64 = -1,
    step_start: i64 = 0,
    step_count: i64 = 0,
}

root struct Store {
    workflows: Workflow[>..] = [],
    jobs: Job[>..] = [],
    steps: Step[>..] = [],
    actions: Action[>..] = [],
}

fn scalar_str(p: val::Pool&, id: i64) -> val::Str {
    if id < 0 || id >= p.vals.len { return val::Str { .. }; }
    let v = p.vals[id];
    if v.kind == val::KIND_STR { return v.sval; }
    if v.kind == val::KIND_NULL { return val::Str { .. }; }
    var tmp: u8[>..] = [];
    val::scalar_to_str(p, id, tmp);
    return val::intern(p, tmp);
}

fn parse_run_defaults(p: val::Pool&, obj_id: i64) -> RunDefaults {
    var d = RunDefaults { .. };
    if obj_id < 0 || p.vals[obj_id].kind != val::KIND_OBJ { return d; }
    let def_obj = val::obj_get(p, obj_id, "defaults");
    if def_obj < 0 || p.vals[def_obj].kind != val::KIND_OBJ { return d; }
    let run_obj = val::obj_get(p, def_obj, "run");
    if run_obj < 0 || p.vals[run_obj].kind != val::KIND_OBJ { return d; }
    d.shell = scalar_str(p, val::obj_get(p, run_obj, "shell"));
    d.working_dir = scalar_str(p, val::obj_get(p, run_obj, "working-directory"));
    return d;
}

fn parse_step_node(p: val::Pool&, node_id: i64) -> Step, u8[>..] {
    var s = Step { .. };
    if node_id < 0 || p.vals[node_id].kind != val::KIND_OBJ {
        return s, str("step must be a mapping");
    }
    s.id = scalar_str(p, val::obj_get(p, node_id, "id"));
    s.name = scalar_str(p, val::obj_get(p, node_id, "name"));
    s.uses = scalar_str(p, val::obj_get(p, node_id, "uses"));
    s.run = scalar_str(p, val::obj_get(p, node_id, "run"));
    s.working_dir = scalar_str(p, val::obj_get(p, node_id, "working-directory"));
    s.shell = scalar_str(p, val::obj_get(p, node_id, "shell"));
    s.workflow_shell = s.shell;
    s.raw_if = val::obj_get(p, node_id, "if");
    s.raw_env = val::obj_get(p, node_id, "env");
    s.raw_with = val::obj_get(p, node_id, "with");
    s.raw_continue_on_error = val::obj_get(p, node_id, "continue-on-error");
    s.timeout_minutes = scalar_str(p, val::obj_get(p, node_id, "timeout-minutes"));
    return s, str("");
}

fn is_valid_job_id(name: const u8[:]) -> bool {
    if name.len == 0 { return false; }
    let c0 = name[0];
    if !((c0 >= 'a' && c0 <= 'z') || (c0 >= 'A' && c0 <= 'Z') || c0 == '_') { return false; }
    for i in 1..name.len {
        let c = name[i];
        if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-') {
            return false;
        }
    }
    return true;
}

// Parse a YAML ValPool root node into a Workflow in Store.
fn load_workflow(p: val::Pool&, st: Store&, root_id: i64, file_name: const u8[:], full_path: const u8[:], strict: bool) -> i64, u8[>..] {
    let _ = strict;
    if root_id < 0 || p.vals[root_id].kind != val::KIND_OBJ {
        return -1, str("workflow root must be a YAML mapping");
    }
    let wf_id = st.workflows.len;
    var wf = Workflow { .. };
    wf.file = val::intern(p, file_name);
    wf.full_path = val::intern(p, full_path);
    wf.raw_root = root_id;
    let raw_name = scalar_str(p, val::obj_get(p, root_id, "name"));
    wf.name = if raw_name.len > 0 { raw_name } else { wf.file };
    // Support YAML 1.1 quirk if someone somehow quoted "on" or plain "on"
    wf.raw_on = val::obj_get(p, root_id, "on");
    if wf.raw_on < 0 { wf.raw_on = val::obj_get(p, root_id, "true"); }
    wf.raw_env = val::obj_get(p, root_id, "env");
    wf.defaults = parse_run_defaults(p, root_id);

    let jobs_node = val::obj_get(p, root_id, "jobs");
    wf.job_start = st.jobs.len;
    wf.job_count = 0;

    if jobs_node >= 0 {
        if p.vals[jobs_node].kind != val::KIND_OBJ {
            return -1, str("workflow 'jobs' must be a mapping");
        }
        var cur = p.vals[jobs_node].first;
        while cur >= 0 {
            let jid_sp = p.entries[cur].key;
            let jnode = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            let jid_s = val::sget(p, jid_sp);
            if !is_valid_job_id(jid_s) {
                return -1, str("workflow is not valid. '", val::sget(p, wf.name), "': Job name '", jid_s, "' is invalid");
            }
            if jnode < 0 || p.vals[jnode].kind != val::KIND_OBJ {
                return -1, str("job '", jid_s, "' must be a mapping");
            }
            var job = Job { .. };
            job.wf_id = wf_id;
            job.job_id = jid_sp;
            let jname = scalar_str(p, val::obj_get(p, jnode, "name"));
            job.name = if jname.len > 0 { jname } else { jid_sp };
            job.raw_needs = val::obj_get(p, jnode, "needs");
            job.raw_runs_on = val::obj_get(p, jnode, "runs-on");
            job.raw_env = val::obj_get(p, jnode, "env");
            job.raw_if = val::obj_get(p, jnode, "if");
            job.raw_container = val::obj_get(p, jnode, "container");
            job.raw_services = val::obj_get(p, jnode, "services");
            job.raw_strategy = val::obj_get(p, jnode, "strategy");
            job.raw_outputs = val::obj_get(p, jnode, "outputs");
            job.raw_with = val::obj_get(p, jnode, "with");
            job.raw_secrets = val::obj_get(p, jnode, "secrets");
            job.uses = scalar_str(p, val::obj_get(p, jnode, "uses"));
            job.timeout_minutes = scalar_str(p, val::obj_get(p, jnode, "timeout-minutes"));
            job.defaults = parse_run_defaults(p, jnode);
            job.outputs_val = val::new_obj(p);

            job.step_start = st.steps.len;
            job.step_count = 0;
            let steps_node = val::obj_get(p, jnode, "steps");
            if steps_node >= 0 && p.vals[steps_node].kind != val::KIND_NULL {
                if p.vals[steps_node].kind != val::KIND_ARR {
                    return -1, str("job '", jid_s, "' steps must be a sequence");
                }
                var sc = p.vals[steps_node].first;
                while sc >= 0 {
                    let sn = p.entries[sc].val;
                    let snxt = p.entries[sc].next;
                    let step, serr = parse_step_node(p, sn);
                    if serr.len > 0 { return -1, serr; }
                    st.steps.push(step);
                    job.step_count += 1;
                    sc = snxt;
                }
            }
            st.jobs.push(job);
            wf.job_count += 1;
            cur = nxt;
        }
    }

    st.workflows.push(wf);
    return wf_id, str("");
}

// Parse an action.yml / action.yaml node into Store.actions.
fn load_action(p: val::Pool&, st: Store&, root_id: i64) -> i64, u8[>..] {
    if root_id < 0 || p.vals[root_id].kind != val::KIND_OBJ {
        return -1, str("action.yml root must be a mapping");
    }
    let runs_node = val::obj_get(p, root_id, "runs");
    if runs_node < 0 || p.vals[runs_node].kind != val::KIND_OBJ {
        return -1, str("action.yml missing 'runs' mapping");
    }
    let using_sp = scalar_str(p, val::obj_get(p, runs_node, "using"));
    let using_s = val::sget(p, using_sp);
    var uk: i32 = USING_INVALID;
    if val::eq_fold(using_s, "node12") { uk = USING_NODE12; }
    else if val::eq_fold(using_s, "node16") { uk = USING_NODE16; }
    else if val::eq_fold(using_s, "node20") { uk = USING_NODE20; }
    else if val::eq_fold(using_s, "node24") { uk = USING_NODE24; }
    else if val::eq_fold(using_s, "docker") { uk = USING_DOCKER; }
    else if val::eq_fold(using_s, "composite") { uk = USING_COMPOSITE; }
    else {
        return -1, str("The runs.using key in action.yml must be one of: composite, docker, node12, node16, node20, node24; got ", using_s);
    }

    var a = Action { .. };
    a.name = scalar_str(p, val::obj_get(p, root_id, "name"));
    a.description = scalar_str(p, val::obj_get(p, root_id, "description"));
    a.using_kind = uk;
    a.using_str = using_sp;
    a.raw_inputs = val::obj_get(p, root_id, "inputs");
    a.raw_outputs = val::obj_get(p, root_id, "outputs");
    a.raw_env = val::obj_get(p, runs_node, "env");
    a.main_entry = scalar_str(p, val::obj_get(p, runs_node, "main"));
    a.pre_entry = scalar_str(p, val::obj_get(p, runs_node, "pre"));
    let pre_if = scalar_str(p, val::obj_get(p, runs_node, "pre-if"));
    a.pre_if = if pre_if.len > 0 { pre_if } else { val::intern(p, "always()") };
    a.post_entry = scalar_str(p, val::obj_get(p, runs_node, "post"));
    let post_if = scalar_str(p, val::obj_get(p, runs_node, "post-if"));
    a.post_if = if post_if.len > 0 { post_if } else { val::intern(p, "always()") };
    a.image = scalar_str(p, val::obj_get(p, runs_node, "image"));
    a.pre_entrypoint = scalar_str(p, val::obj_get(p, runs_node, "pre-entrypoint"));
    a.entrypoint = scalar_str(p, val::obj_get(p, runs_node, "entrypoint"));
    a.post_entrypoint = scalar_str(p, val::obj_get(p, runs_node, "post-entrypoint"));
    a.raw_args = val::obj_get(p, runs_node, "args");

    a.step_start = st.steps.len;
    a.step_count = 0;
    if uk == USING_COMPOSITE {
        let steps_node = val::obj_get(p, runs_node, "steps");
        if steps_node < 0 || p.vals[steps_node].kind != val::KIND_ARR {
            return -1, str("composite action missing valid 'runs.steps' sequence");
        }
        var sc = p.vals[steps_node].first;
        while sc >= 0 {
            let sn = p.entries[sc].val;
            let snxt = p.entries[sc].next;
            let step, serr = parse_step_node(p, sn);
            if serr.len > 0 { return -1, serr; }
            // Composite run steps require shell (validated cleanly without panic)
            if step.run.len > 0 && step.uses.len > 0 {
                return -1, str("composite step cannot specify both 'run' and 'uses'");
            }
            if step.run.len == 0 && step.uses.len == 0 {
                return -1, str("composite step must specify either 'run' or 'uses'");
            }
            if step.run.len > 0 && step.shell.len == 0 {
                return -1, str("composite run step is missing required 'shell' property");
            }
            st.steps.push(step);
            a.step_count += 1;
            sc = snxt;
        }
    }

    let aid = st.actions.len;
    st.actions.push(a);
    return aid, str("");
}

// ---- Model queries ----

fn workflow_events(p: const val::Pool&, wf: Workflow) -> val::Str[>..] {
    var out: val::Str[>..] = [];
    if wf.raw_on < 0 || wf.raw_on >= p.vals.len { return out; }
    let v = p.vals[wf.raw_on];
    if v.kind == val::KIND_STR {
        if v.sval.len > 0 { out.push(v.sval); }
    } else if v.kind == val::KIND_ARR {
        var cur = v.first;
        while cur >= 0 {
            let e = p.entries[cur].val;
            if e >= 0 && p.vals[e].kind == val::KIND_STR {
                out.push(p.vals[e].sval);
            }
            cur = p.entries[cur].next;
        }
    } else if v.kind == val::KIND_OBJ {
        var cur = v.first;
        while cur >= 0 {
            out.push(p.entries[cur].key);
            cur = p.entries[cur].next;
        }
    }
    return out;
}

fn workflow_find_job(p: const val::Pool&, st: const Store&, wf_id: i64, job_id: const u8[:]) -> i64 {
    let wf = st.workflows[wf_id];
    for i in wf.job_start..wf.job_start + wf.job_count {
        if val::sget(p, st.jobs[i].job_id) == job_id { return i; }
    }
    return -1;
}

fn job_needs(p: const val::Pool&, job: Job) -> val::Str[>..] {
    var out: val::Str[>..] = [];
    if job.raw_needs < 0 || job.raw_needs >= p.vals.len { return out; }
    let v = p.vals[job.raw_needs];
    if v.kind == val::KIND_STR {
        if v.sval.len > 0 { out.push(v.sval); }
    } else if v.kind == val::KIND_ARR {
        var cur = v.first;
        while cur >= 0 {
            let e = p.entries[cur].val;
            if e >= 0 && p.vals[e].kind == val::KIND_STR {
                out.push(p.vals[e].sval);
            }
            cur = p.entries[cur].next;
        }
    }
    return out;
}

fn node_as_strings(p: val::Pool&, node_id: i64) -> val::Str[>..] {
    var out: val::Str[>..] = [];
    if node_id < 0 || node_id >= p.vals.len { return out; }
    let v = p.vals[node_id];
    if v.kind == val::KIND_STR {
        if v.sval.len > 0 { out.push(v.sval); }
    } else if v.kind == val::KIND_INT || v.kind == val::KIND_FLOAT || v.kind == val::KIND_BOOL {
        out.push(scalar_str(p, node_id));
    } else if v.kind == val::KIND_ARR {
        var cur = v.first;
        while cur >= 0 {
            let e = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            let s = scalar_str(p, e);
            if s.len > 0 { out.push(s); }
            cur = nxt;
        }
    }
    return out;
}

fn job_runs_on(p: val::Pool&, raw_runs_on: i64) -> val::Str[>..] {
    var out: val::Str[>..] = [];
    if raw_runs_on < 0 || raw_runs_on >= p.vals.len { return out; }
    if p.vals[raw_runs_on].kind == val::KIND_OBJ {
        let labels = val::obj_get(p, raw_runs_on, "labels");
        let ls = node_as_strings(p, labels);
        for s in ls { out.push(s); }
        let grp = val::obj_get(p, raw_runs_on, "group");
        let gs = scalar_str(p, grp);
        if gs.len > 0 { out.push(gs); }
        return out;
    }
    return node_as_strings(p, raw_runs_on);
}

fn job_type(p: const val::Pool&, job: Job) -> i32, u8[>..] {
    if job.uses.len == 0 { return JOB_DEFAULT, str(""); }
    let u = val::sget(p, job.uses);
    let is_yml = ends_with(u, ".yml") || ends_with(u, ".yaml") ||
                 find(u, ".yml@") >= 0 || find(u, ".yaml@") >= 0;
    if is_yml {
        if starts_with(u, "./") { return JOB_REUSABLE_LOCAL, str(""); }
        // Remote: <org>/<repo>/.../*.yml@<ref>
        let at = find(u, "@");
        if at > 0 && !starts_with(u, ".") {
            let before = u[..at];
            let s1 = find(before, "/");
            if s1 > 0 && find(before[s1 + 1..], "/") > 0 {
                return JOB_REUSABLE_REMOTE, str("");
            }
        }
    }
    return JOB_INVALID, str("`uses` key references invalid workflow path '", u, "'");
}

fn step_type(p: const val::Pool&, step: Step) -> i32 {
    let has_run = step.run.len > 0;
    let has_uses = step.uses.len > 0;
    if !has_run && !has_uses { return STEP_INVALID; }
    if has_run {
        if has_uses { return STEP_INVALID; }
        return STEP_RUN;
    }
    let u = val::sget(p, step.uses);
    if starts_with(u, "docker://") { return STEP_USES_DOCKER_URL; }
    if starts_with(u, "./.github/workflows") && (ends_with(u, ".yml") || ends_with(u, ".yaml")) {
        return STEP_REUSABLE_WORKFLOW_LOCAL;
    }
    if !starts_with(u, "./") && find(u, ".github/workflows") >= 0 &&
       (find(u, ".yml@") >= 0 || find(u, ".yaml@") >= 0) {
        return STEP_REUSABLE_WORKFLOW_REMOTE;
    }
    if starts_with(u, "./") { return STEP_USES_ACTION_LOCAL; }
    return STEP_USES_ACTION_REMOTE;
}

fn step_shell_command(shell: const u8[:], workflow_shell: const u8[:]) -> u8[>..] {
    if shell.len == 0 { return str("bash -e {0}"); }
    if shell == "bash" {
        if workflow_shell.len == 0 { return str("bash -e {0}"); }
        return str("bash --noprofile --norc -e -o pipefail {0}");
    }
    if shell == "pwsh" { return str("pwsh -command . '{0}'"); }
    if shell == "python" { return str("python {0}"); }
    if shell == "sh" { return str("sh -e {0}"); }
    if shell == "cmd" { return str("cmd /D /E:ON /V:OFF /S /C \"CALL \"{0}\"\""); }
    if shell == "powershell" { return str("powershell -command . '{0}'"); }
    return str(shell);
}

fn step_display_name(p: const val::Pool&, step: Step) -> const u8[:] {
    if step.name.len > 0 { return val::sget(p, step.name); }
    if step.uses.len > 0 { return val::sget(p, step.uses); }
    if step.run.len > 0 { return val::sget(p, step.run); }
    return val::sget(p, step.id);
}

fn is_node_using(uk: i32) -> bool {
    return uk == USING_NODE12 || uk == USING_NODE16 || uk == USING_NODE20 || uk == USING_NODE24;
}

// ---- Matrix Cartesian product + include/exclude (exact nektos/act GetMatrixes) ----

fn matrix_common_match(p: const val::Pool&, a: i64, b: i64) -> bool {
    var cur = p.vals[a].first;
    while cur >= 0 {
        let k = val::sget(p, p.entries[cur].key);
        let av = p.entries[cur].val;
        let bv = val::obj_get(p, b, k);
        if bv >= 0 && !val::deep_equal(p, av, bv) { return false; }
        cur = p.entries[cur].next;
    }
    return true;
}

fn matrix_common_match_keys(p: const val::Pool&, a: i64, b: i64, dim_obj: i64) -> bool {
    var cur = p.vals[a].first;
    while cur >= 0 {
        let k = val::sget(p, p.entries[cur].key);
        let av = p.entries[cur].val;
        if val::obj_has(p, dim_obj, k) {
            let bv = val::obj_get(p, b, k);
            if bv >= 0 && !val::deep_equal(p, av, bv) { return false; }
        }
        cur = p.entries[cur].next;
    }
    return true;
}

// Compute matrix combinations from an already-evaluated `matrix_obj` (ValId of KIND_OBJ).
// Returns array of ValIds (each a KIND_OBJ) and error string.
fn expand_matrix(p: val::Pool&, matrix_obj: i64) -> i64[>..], u8[>..] {
    var result: i64[>..] = [];
    if matrix_obj < 0 || p.vals[matrix_obj].kind != val::KIND_OBJ {
        result.push(val::new_obj(p));
        return result, str("");
    }

    // Separate dimensions, include, exclude
    let dim_obj = val::new_obj(p);
    var includes: i64[>..] = [];
    var excludes: i64[>..] = [];

    var cur = p.vals[matrix_obj].first;
    while cur >= 0 {
        let ksp = p.entries[cur].key;
        let vid = p.entries[cur].val;
        let nxt = p.entries[cur].next;
        let ks = val::sget(p, ksp);
        if ks == "include" {
            if vid >= 0 && p.vals[vid].kind == val::KIND_ARR {
                var ic = p.vals[vid].first;
                while ic >= 0 {
                    let elem = p.entries[ic].val;
                    let inxt = p.entries[ic].next;
                    if elem >= 0 && p.vals[elem].kind == val::KIND_ARR {
                        var sub = p.vals[elem].first;
                        while sub >= 0 {
                            let se = p.entries[sub].val;
                            if se >= 0 && p.vals[se].kind == val::KIND_OBJ { includes.push(se); }
                            sub = p.entries[sub].next;
                        }
                    } else if elem >= 0 && p.vals[elem].kind == val::KIND_OBJ {
                        includes.push(elem);
                    }
                    ic = inxt;
                }
            }
        } else if ks == "exclude" {
            if vid >= 0 && p.vals[vid].kind == val::KIND_ARR {
                var ec = p.vals[vid].first;
                while ec >= 0 {
                    let elem = p.entries[ec].val;
                    if elem >= 0 && p.vals[elem].kind == val::KIND_OBJ { excludes.push(elem); }
                    ec = p.entries[ec].next;
                }
            }
        } else {
            val::obj_set_span(p, dim_obj, ksp, vid);
        }
        cur = nxt;
    }

    // Validate exclude keys exist in dim_obj
    for ex in excludes {
        var xc = p.vals[ex].first;
        while xc >= 0 {
            let xk = val::sget(p, p.entries[xc].key);
            if !val::obj_has(p, dim_obj, xk) {
                return result, str("the workflow is not valid. Matrix exclude key \"", xk, "\" does not match any key within the matrix");
            }
            xc = p.entries[xc].next;
        }
    }

    // Cartesian product of dim_obj keys
    var product: i64[>..] = [];
    if p.vals[dim_obj].count > 0 {
        product.push(val::new_obj(p));
        var dc = p.vals[dim_obj].first;
        while dc >= 0 {
            let dk = p.entries[dc].key;
            let dvals = p.entries[dc].val;
            let dnxt = p.entries[dc].next;
            var next_prod: i64[>..] = [];
            if dvals >= 0 && p.vals[dvals].kind == val::KIND_ARR {
                var vc = p.vals[dvals].first;
                while vc >= 0 {
                    let vitem = p.entries[vc].val;
                    let vnxt = p.entries[vc].next;
                    for base in product {
                        let copy_obj = val::clone(p, base);
                        val::obj_set_span(p, copy_obj, dk, val::clone(p, vitem));
                        next_prod.push(copy_obj);
                    }
                    vc = vnxt;
                }
            }
            product.clear();
            for item in next_prod { product.push(item); }
            dc = dnxt;
        }
    }

    // Filter out excludes
    for m in product {
        var excluded = false;
        for ex in excludes {
            if matrix_common_match(p, m, ex) {
                excluded = true;
                break;
            }
        }
        if !excluded { result.push(m); }
    }

    // Apply includes
    var extra_includes: i64[>..] = [];
    for inc in includes {
        var matched = false;
        for m in result {
            if matrix_common_match_keys(p, m, inc, dim_obj) {
                matched = true;
                var ic = p.vals[inc].first;
                while ic >= 0 {
                    let ik = p.entries[ic].key;
                    let iv = p.entries[ic].val;
                    let inxt = p.entries[ic].next;
                    val::obj_set_span(p, m, ik, val::clone(p, iv));
                    ic = inxt;
                }
            }
        }
        if !matched {
            extra_includes.push(val::clone(p, inc));
        }
    }
    for exi in extra_includes { result.push(exi); }

    if result.len == 0 {
        result.push(val::new_obj(p));
    }
    return result, str("");
}
