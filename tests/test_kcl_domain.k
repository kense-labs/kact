// Pure-K Domain Unit Tests (ZERO I/O): KCL parser, DevWorkspace invariants,
// Scheduler LiveUpdate/Rebuild policy, and Session state machine.

import std;
import kboot_ddd;
import kact from "..";
import kact.src.domain.kcl_ctx;
import kact.src.domain.workspace_ctx;
import kact.src.domain.scheduler_ctx;
import kact.src.domain.session_ctx;

fn assert_true(cond: bool, msg: const u8[:]) {
    if !cond {
        print("ASSERT FAILED: ", msg);
        abort(msg);
    }
}

fn test_kcl_parse_and_compile() {
    var src: u8[>..] = [];
    src.append("// Sample kact.kcl\n");
    src.append("workspace {\n");
    src.append("    name = \"shop-dev\"\n");
    src.append("    kubeconfig = \"./k3s-data/kubeconfig.yaml\"\n");
    src.append("    allow_k8s_contexts = [\"k3s-local\", \"dev\"]\n");
    src.append("    ignore = [\".git\", \"**/*_test.go\"]\n");
    src.append("}\n");
    src.append("settings { max_parallel_updates = 2, ci_timeout_sec = 120 }\n");
    src.append("args {\n");
    src.append("    env = { type = \"string\", default = \"dev\" }\n");
    src.append("    seed = { type = \"bool\", default = false }\n");
    src.append("}\n");
    src.append("image \"api\" {\n");
    src.append("    ref = \"shop/api\"\n");
    src.append("    context = \"./services/api\"\n");
    src.append("    dockerfile = \"./services/api/Dockerfile\"\n");
    src.append("    build_args = { APP_ENV = \"${arg.env}\", SECRET_MODE = \"${env.MODE}\" }\n");
    src.append("    live_update {\n");
    src.append("        fall_back_on = [\"services/api/Dockerfile\", \"services/api/go.mod\"]\n");
    src.append("        sync = [\n");
    src.append("            { src = \"./services/api/static\", dst = \"/app/static\" },\n");
    src.append("            { src = \"./services/api/src\", dst = \"/app/src\" }\n");
    src.append("        ]\n");
    src.append("        run = [{ cmd = \"kill -HUP 1\", triggers = [\"./services/api/src\"] }]\n");
    src.append("    }\n");
    src.append("}\n");
    src.append("k8s_source \"manifests\" { yaml = [\"./deploy/db.yaml\", \"./deploy/api.yaml\"] }\n");
    src.append("k8s_resource \"db\" { workload = \"postgres\", namespace = \"default\", port_forwards = [\"5432:5432\"] }\n");
    src.append("k8s_resource \"api\" {\n");
    src.append("    workload = \"api\", namespace = \"default\", image = \"shop/api\"\n");
    src.append("    port_forwards = [\"8080:8080\"], resource_deps = [\"db\"], labels = [\"backend\"]\n");
    src.append("    trigger_mode = \"auto\"\n");
    src.append("    links = [{ name = \"Health\", url = \"http://127.0.0.1:8080/healthz\" }]\n");
    src.append("}\n");
    src.append("local_resource \"migrate\" {\n");
    src.append("    cmd_timeout_sec = 420\n");
    src.append("    cmd = \"echo migrated\", deps = [\"./migrations\"], resource_deps = [\"db\"]\n");
    src.append("    trigger_mode = \"manual\", auto_init = \"${arg.seed}\"\n");
    src.append("}\n");
    src.append("kgpui_app \"studio-ui\" {\n");
    src.append("    entry = \"apps/studio/main.k\", deps = [\"./apps/studio\"]\n");
    src.append("}\n");

    var doc = kcl_ctx::KclDoc { .. };
    let perr = kcl_ctx::parse(src[..], doc);
    assert_true(!kboot_ddd::is_err(perr), str("parse failed: ", perr.message[..])[..]);

    var ek: u8[..63][>..] = ["MODE"];
    var ev: u8[..255][>..] = ["strict"];
    var ak: u8[..63][>..] = ["env"];
    var av: u8[..255][>..] = ["staging"];
    var ws = workspace_ctx::DevWorkspace { .. };
    let cerr = workspace_ctx::compile_kcl_doc(doc, ek[..], ev[..], ak[..], av[..], ws);
    assert_true(!kboot_ddd::is_err(cerr), str("compile failed: ", cerr.message[..])[..]);

    assert_true(ws.name[..] == "shop-dev", "workspace name");
    assert_true(ws.kubeconfig[..] == "./k3s-data/kubeconfig.yaml", "kubeconfig");
    assert_true(workspace_ctx::is_context_allowed(ws, "k3s-local"), "allowed ctx");
    assert_true(!workspace_ctx::is_context_allowed(ws, "prod-us-east"), "blocked prod ctx");
    assert_true(ws.settings.max_parallel_updates == 2, "max_parallel_updates");
    assert_true(ws.images.len == 1, "1 image");
    assert_true(ws.images[0].build_arg_vals[0][..] == "staging", "CLI arg override");
    assert_true(ws.images[0].build_arg_vals[1][..] == "strict", "env expansion");
    assert_true(ws.images[0].live_update.syncs.len == 2, "2 sync rules");
    assert_true(ws.images[0].live_update.runs.len == 1, "1 run rule");
    assert_true(ws.resources.len == 4, "4 resources");
    assert_true(ws.resources[1].image_idx == 0, "api linked to image 0");
    assert_true(ws.resources[2].cmd_timeout_sec == 420, "migrate timeout parsed");
    assert_true(ws.resources[2].auto_init == false, "migrate auto_init=false from default arg");
    assert_true(ws.resources[3].name[..] == "studio-ui" && ws.resources[3].kind == workspace_ctx::RES_LOCAL, "kgpui_app compiled as local resource");
    assert_true(find(ws.resources[3].cmd[..], "k build --locked apps/studio/main.k") >= 0, "kgpui_app derived build cmd");
    assert_true(ws.resources[3].labels.len == 1 && ws.resources[3].labels[0][..] == "kgpui", "kgpui_app auto-tagged kgpui");

    // YAML image rewrite check
    let raw_yaml = "apiVersion: apps/v1\nkind: Deployment\nspec:\n  template:\n    spec:\n      containers:\n      - name: api\n        image: shop/api:latest\n";
    var refs: u8[..255][>..] = ["shop/api"];
    var tags: u8[..255][>..] = ["shop/api:kact-abc123"];
    var out_yaml: u8[>..] = [];
    var rcnt: i32 = 0;
    workspace_ctx::rewrite_yaml_images(raw_yaml, refs[..], tags[..], out_yaml, rcnt);
    assert_true(rcnt == 1, "expected 1 image rewrite");
    assert_true(find(out_yaml[..], "image: shop/api:kact-abc123") >= 0, "rewritten image tag");
}

fn test_dag_cycle_and_syntax_errors() {
    let cyclic = "k8s_resource \"a\" { resource_deps = [\"b\"] }\nk8s_resource \"b\" { resource_deps = [\"a\"] }\n";
    var doc = kcl_ctx::KclDoc { .. };
    assert_true(!kboot_ddd::is_err(kcl_ctx::parse(cyclic, doc)), "parse cyclic");
    var ek: u8[..63][>..] = []; var ev: u8[..255][>..] = [];
    var ws = workspace_ctx::DevWorkspace { .. };
    let cerr = workspace_ctx::compile_kcl_doc(doc, ek[..], ev[..], ek[..], ev[..], ws);
    assert_true(kboot_ddd::is_err(cerr), "cycle must be rejected");
    assert_true(cerr.code[..] == "dag_cycle", "expected dag_cycle code");

    let bad = "workspace { name = \"unterminated\n }";
    var doc2 = kcl_ctx::KclDoc { .. };
    let berr = kcl_ctx::parse(bad, doc2);
    assert_true(kboot_ddd::is_err(berr), "syntax error must fail");
    assert_true(find(berr.message[..], "line 1") >= 0, "diagnostic includes line number");
}

fn reject_cmd_timeout(source: const u8[:]) {
    var doc = kcl_ctx::KclDoc { .. };
    assert_true(!kboot_ddd::is_err(kcl_ctx::parse(source, doc)), "valid KCL syntax");
    var keys: u8[..63][>..] = []; var vals: u8[..255][>..] = [];
    var ws = workspace_ctx::DevWorkspace { .. };
    let err = workspace_ctx::compile_kcl_doc(doc, keys[..], vals[..], keys[..], vals[..], ws);
    assert_true(kboot_ddd::is_err(err) && err.field[..] == "cmd_timeout_sec", "invalid command timeout rejected");
}

fn test_live_update_policy_and_session_state() {
    var src: u8[>..] = [];
    src.append("workspace { name = \"lu-test\", ignore = [\"**/*_test.go\"] }\n");
    src.append("image \"api\" {\n");
    src.append("    ref = \"shop/api\", context = \"./services/api\"\n");
    src.append("    live_update {\n");
    src.append("        fall_back_on = [\"services/api/Dockerfile\"]\n");
    src.append("        sync = [{ src = \"./services/api/static\", dst = \"/app/static\" }, { src = \"./services/api/src\", dst = \"/app/src\" }]\n");
    src.append("        run = [{ cmd = \"reload\", triggers = [\"./services/api/src\"] }]\n");
    src.append("    }\n");
    src.append("}\n");
    src.append("k8s_resource \"db\" { workload = \"db\" }\n");
    src.append("k8s_resource \"api\" { workload = \"api\", image = \"shop/api\", resource_deps = [\"db\"] }\n");

    var doc = kcl_ctx::KclDoc { .. };
    assert_true(!kboot_ddd::is_err(kcl_ctx::parse(src[..], doc)), "parse lu-test");
    var ek: u8[..63][>..] = []; var ev: u8[..255][>..] = [];
    var ws = workspace_ctx::DevWorkspace { .. };
    assert_true(!kboot_ddd::is_err(workspace_ctx::compile_kcl_doc(doc, ek[..], ev[..], ek[..], ev[..], ws)), "compile lu-test");

    var dec = scheduler_ctx::UpdateDecision { .. };
    // 1. Static file change -> LiveUpdate without run trigger
    var ch1: u8[..255][>..] = ["services/api/static/index.html"];
    scheduler_ctx::classify_image_changes(ws, ws.images[0], ch1[..], true, true, false, dec);
    assert_true(dec.mode == scheduler_ctx::DECISION_LIVE_UPDATE, "static -> live_update");
    assert_true(dec.matched_sync_indices.len == 1 && dec.matched_sync_indices[0] == 0, "sync[0]");
    assert_true(dec.triggered_run_indices.len == 0, "no run for static");

    // 2. Source file change -> LiveUpdate WITH run trigger
    var ch2: u8[..255][>..] = ["services/api/src/app.k"];
    scheduler_ctx::classify_image_changes(ws, ws.images[0], ch2[..], true, true, false, dec);
    assert_true(dec.mode == scheduler_ctx::DECISION_LIVE_UPDATE, "src -> live_update");
    assert_true(dec.triggered_run_indices.len == 1 && dec.triggered_run_indices[0] == 0, "run[0] triggered");

    // 3. Dockerfile change -> fall_back_on -> FullRebuild
    var ch3: u8[..255][>..] = ["services/api/Dockerfile"];
    scheduler_ctx::classify_image_changes(ws, ws.images[0], ch3[..], true, true, false, dec);
    assert_true(dec.mode == scheduler_ctx::DECISION_FULL_REBUILD, "Dockerfile -> full rebuild");

    // 4. Ignored test file -> DECISION_NONE
    var ch4: u8[..255][>..] = ["services/api/src/app_test.go"];
    scheduler_ctx::classify_image_changes(ws, ws.images[0], ch4[..], true, true, false, dec);
    assert_true(dec.mode == scheduler_ctx::DECISION_NONE, "ignored test -> none");

    // 5. Session state machine: DAG gating + mid-build dirty requeue + disable + CI verdict
    var states: session_ctx::ResourceState[>..] = [];
    session_ctx::init_resource_states(ws, states);
    var hold: u8[>..] = [];
    assert_true(scheduler_ctx::check_resource_runnable(ws, states[..], 0, 0, hold), "db runnable");
    assert_true(!scheduler_ctx::check_resource_runnable(ws, states[..], 1, 0, hold), "api gated on db");

    // Build db & mark Ready
    session_ctx::begin_build(states[0], 100);
    let rq0 = session_ctx::finish_build(states[0], true, false, "", 200);
    assert_true(!rq0, "db no requeue");
    states[0].runtime_status = session_ctx::RT_OK;
    assert_true(scheduler_ctx::check_resource_runnable(ws, states[..], 1, 0, hold), "api unblocked once db OK");

    // Build api while a newer file change (gen=2) arrives mid-build -> must requeue!
    session_ctx::begin_build(states[1], 210);
    session_ctx::mark_dirty(states[1], 2, false);
    let rq1 = session_ctx::finish_build(states[1], true, false, "", 300);
    assert_true(rq1 && states[1].update_status == session_ctx::UPD_PENDING, "mid-build dirty triggers requeue");

    // Second build completes cleanly -> CI PASS
    session_ctx::begin_build(states[1], 310);
    let rq2 = session_ctx::finish_build(states[1], true, true, "", 350);
    assert_true(!rq2 && states[1].live_update_count == 1, "live update counted");
    states[1].runtime_status = session_ctx::RT_OK;
    assert_true(session_ctx::local_budget_ms(false, 0, 0, 420) == 420000, "cold build timeout");
    assert_true(session_ctx::local_budget_ms(true, 0, 600000, 420) == 420000, "CI uses command cap");
    assert_true(session_ctx::local_budget_ms(true, 599000, 600000, 420) == 1000, "command cannot extend CI");
    assert_true(session_ctx::local_budget_ms(false, 123, 600000) == 120000, "dev command timeout");
    assert_true(session_ctx::local_budget_ms(true, 7000, 600000) == 593000, "CI remaining time");
    assert_true(session_ctx::local_budget_ms(true, 9900, 10000) == 100, "CI short deadline");
    assert_true(session_ctx::local_budget_ms(true, 10000, 10000) == 0, "CI deadline reached");
    assert_true(session_ctx::local_budget_ms(true, 10001, 10000) == 0, "CI deadline expired");
    // Overflow & boundary regression tests for local_budget_ms + scheduler/kcl domain guards
    assert_true(session_ctx::local_budget_ms(false, 0, 0, 2147483647) == 2147483647, "large command_sec clamps without i32 overflow");
    assert_true(session_ctx::local_budget_ms(false, 0, 0, 3000000) == 2147483647, "over-i32-ms command_sec clamps safely");
    assert_true(session_ctx::local_budget_ms(false, 0, 0, -5) == 120000, "negative command_sec falls back to default");
    assert_true(scheduler_ctx::should_live_update(true, false, true, true, true, false, true) == scheduler_ctx::DECISION_LIVE_UPDATE, "should_live_update fast path");
    assert_true(scheduler_ctx::should_live_update(true, false, true, true, true, true, true) == scheduler_ctx::DECISION_FULL_REBUILD, "should_live_update fallback forces full");
    assert_true(!scheduler_ctx::can_launch_slot(true, session_ctx::UPD_PENDING, 0, 4), "disabled slot cannot launch");
    assert_true(!scheduler_ctx::can_launch_slot(false, session_ctx::UPD_PENDING, 4, 4), "full parallel cap blocks launch");
    assert_true(kcl_ctx::can_accept_source_len(1048576) && !kcl_ctx::can_accept_source_len(1048577), "kcl 1 MiB source limit");
    assert_true(session_ctx::evaluate_ci_verdict(ws, states[..], 350, 10000) == session_ctx::CI_PASS, "CI PASS");

    // Disable api -> trigger must return conflict
    session_ctx::apply_disable(states[1], true, 3);
    let terr = session_ctx::apply_trigger(states[1], 4, false);
    assert_true(kboot_ddd::is_err(terr), "trigger on disabled must fail");
}

fn main() {
    assert_true(workspace_ctx::accepts_pod_route(true, true, 32, 81), "complete sandbox route");
    assert_true(!workspace_ctx::accepts_pod_route(false, true, 32, 81), "reused pod IP");
    assert_true(!workspace_ctx::accepts_pod_route(true, false, 32, 81), "stale pod IP");
    assert_true(!workspace_ctx::accepts_pod_route(true, true, 33, 81), "oversize sandbox ID");
    assert_true(!workspace_ctx::accepts_pod_route(true, true, 32, 80), "truncated socket metadata");
    test_kcl_parse_and_compile();
    test_dag_cycle_and_syntax_errors();
    reject_cmd_timeout("local_resource \"a\" { cmd_timeout_sec = 0 }");
    reject_cmd_timeout("local_resource \"a\" { cmd_timeout_sec = 2147484 }");
    reject_cmd_timeout("local_resource \"a\" { cmd_timeout_sec = \"30\" }");
    reject_cmd_timeout("k8s_resource \"a\" { cmd_timeout_sec = 30 }");
    test_live_update_policy_and_session_state();
    print("kcl_domain_tests: ALL PASSED");
}
