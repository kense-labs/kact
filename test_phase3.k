import std;
import os;
import src.val;
import src.yaml;
import src.expr;
import src.model;
import src.planner;

fn test_expr() {
    var p = val::Pool { .. };
    let root = val::new_obj(p);
    let gh = val::new_obj(p);
    val::obj_set_str(p, gh, "event_name", "push");
    val::obj_set_str(p, gh, "actor", "nektos/act");
    val::obj_set(p, root, "github", gh);

    let env_obj = val::new_obj(p);
    val::obj_set_str(p, env_obj, "FOO", "Bar");
    val::obj_set_str(p, env_obj, "JSON_ARR", "[\"a\", \"b\", \"c\"]");
    val::obj_set_str(p, env_obj, "JSON_OBJ", "{\"x\": 10, \"y\": 20}");
    val::obj_set(p, root, "env", env_obj);

    let items = val::new_arr(p);
    let it0 = val::new_obj(p); val::obj_set_str(p, it0, "name", "alpha"); val::arr_push(p, items, it0);
    let it1 = val::new_obj(p); val::obj_set_str(p, it1, "name", "beta");  val::arr_push(p, items, it1);
    let matrix = val::new_obj(p);
    val::obj_set(p, matrix, "items", items);
    val::obj_set_int(p, matrix, "num", 16);
    val::obj_set(p, root, "matrix", matrix);

    var ctx = expr::EvalContext { root_obj: root, is_step: true, job_status: 1, .. };

    // Comparisons & case-insensitivity
    let b1, e1 = expr::eval_bool(p, ctx, "github.event_name == 'PUSH'", expr::STATUS_NONE);
    assert(e1.len == 0 && b1);
    let b2, e2 = expr::eval_bool(p, ctx, "env.foo == 'bar' && matrix.num >= 16", expr::STATUS_NONE);
    assert(e2.len == 0 && b2);
    let b3, e3 = expr::eval_bool(p, ctx, "'' == 0 && false == 0 && null == 0", expr::STATUS_NONE);
    assert(e3.len == 0 && b3);

    // Functions
    let b4, e4 = expr::eval_bool(p, ctx, "contains('Hello World', 'world')", expr::STATUS_NONE);
    assert(e4.len == 0 && b4);
    let b5, e5 = expr::eval_bool(p, ctx, "startsWith('Hello', 'he') && endsWith('Hello', 'LO')", expr::STATUS_NONE);
    assert(e5.len == 0 && b5);
    let s1, e6 = expr::interpolate(p, ctx, "val=${{ format('{0}-{1}-{{ok}}', github.event_name, matrix.num) }}");
    assert(e6.len == 0 && s1 == "val=push-16-{ok}");
    let s2, e7 = expr::interpolate(p, ctx, "${{ join(matrix.items.*.name, '|') }}");
    assert(e7.len == 0 && s2 == "alpha|beta");
    let b6, e8 = expr::eval_bool(p, ctx, "contains(fromJSON(env.JSON_ARR), 'B')", expr::STATUS_NONE);
    assert(e8.len == 0 && b6);

    // Quote with '}}' inside ${{ ... }}
    let s3, e9 = expr::interpolate(p, ctx, "pre-${{ 'a}}b' }}-post");
    assert(e9.len == 0 && s3 == "pre-a}}b-post");

    // Default status check wrapping
    ctx.job_status = 2; // failure
    let b7, e10 = expr::eval_bool(p, ctx, "true", expr::STATUS_SUCCESS);
    assert(e10.len == 0 && !b7);
    let b8, e11 = expr::eval_bool(p, ctx, "always()", expr::STATUS_SUCCESS);
    assert(e11.len == 0 && b8);
    let b9, e12 = expr::eval_bool(p, ctx, "failure()", expr::STATUS_SUCCESS);
    assert(e12.len == 0 && b9);

    // EvaluateYamlNode: ${{ insert }} map merge & array splice
    ctx.job_status = 1;
    let ysrc = "a:\n  ${{ insert }}: ${{ fromJSON(env.JSON_OBJ) }}\n  z: 30\nb:\n  - first\n  - ${{ fromJSON(env.JSON_ARR) }}\n  - last\n";
    let yn, yerr = yaml::parse(p, ysrc);
    assert(yerr.len == 0);
    let evn = expr::eval_val_node(p, ctx, yn);
    assert(!ctx.has_err && evn >= 0);
    let aobj = val::obj_get(p, evn, "a");
    assert(val::obj_get_int(p, aobj, "x", -1) == 10);
    assert(val::obj_get_int(p, aobj, "y", -1) == 20);
    assert(val::obj_get_int(p, aobj, "z", -1) == 30);
    let barr = val::obj_get(p, evn, "b");
    assert(val::arr_len(p, barr) == 5);
    assert(val::as_str(p, val::arr_get(p, barr, 0)) == "first");
    assert(val::as_str(p, val::arr_get(p, barr, 2)) == "b");
    assert(val::as_str(p, val::arr_get(p, barr, 4)) == "last");
    print("  [ok] expr (lexer, parser, eval, functions, insert/splice)");
}

fn test_matrix_and_planner() {
    var p = val::Pool { .. };
    let msrc = "os: [ubuntu, macos]\nnode: [18, 20]\nexclude:\n  - os: macos\n    node: 18\ninclude:\n  - os: ubuntu\n    node: 20\n    extra: yes_val\n  - os: windows\n    node: 22\n";
    let mnode, merr = yaml::parse(p, msrc);
    assert(merr.len == 0);
    let mats, err = model::expand_matrix(p, mnode);
    assert(err.len == 0);
    // 2*2 - 1 excluded + 1 extra include = 4 combinations
    assert(mats.len == 4);
    var saw_extra = false;
    var saw_win = false;
    for m in mats {
        if val::obj_get_str(p, m, "os") == "ubuntu" && val::obj_get_int(p, m, "node", 0) == 20 {
            assert(val::obj_get_str(p, m, "extra") == "yes_val");
            saw_extra = true;
        }
        if val::obj_get_str(p, m, "os") == "windows" { saw_win = true; }
        assert(!(val::obj_get_str(p, m, "os") == "macos" && val::obj_get_int(p, m, "node", 0) == 18));
    }
    assert(saw_extra && saw_win);

    // Invalid exclude key must return error
    let bad_m, _ = yaml::parse(p, "os: [ubuntu]\nexclude:\n  - missing: 1\n");
    let _, berr = model::expand_matrix(p, bad_m);
    assert(berr.len > 0);

    // Planner on upstream-act/pkg/runner/testdata/basic
    var st = model::Store { .. };
    let wfs, lerr = planner::load_workflows_from_path(p, st, "upstream-act/pkg/runner/testdata/basic", true, false);
    assert(lerr.len == 0 && wfs.len == 1);
    var pl = planner::Plan { .. };
    let perr = planner::plan_event(p, st, wfs[..], "push", pl);
    assert(perr.len == 0);
    assert(pl.stages.len == 3);
    assert(val::sget(p, st.jobs[pl.runs[pl.stages[0].run_start].job_id].job_id) == "check");
    assert(val::sget(p, st.jobs[pl.runs[pl.stages[1].run_start].job_id].job_id) == "build");
    assert(val::sget(p, st.jobs[pl.runs[pl.stages[2].run_start].job_id].job_id) == "test");

    // Planner on issue-1595/missing.yml -> dependency graph error
    var st2 = model::Store { .. };
    let wfs2, lerr2 = planner::load_workflows_from_path(p, st2, "upstream-act/pkg/runner/testdata/issue-1595/missing.yml", true, false);
    assert(lerr2.len == 0);
    var pl2 = planner::Plan { .. };
    let perr2 = planner::plan_event(p, st2, wfs2[..], "push", pl2);
    assert(find(perr2, "unable to build dependency graph") >= 0);

    print("  [ok] model & planner (matrix, include/exclude, topological stages)");
}

fn main() {
    print("Running Phase 3 tests...");
    test_expr();
    test_matrix_and_planner();
    print("PHASE 3 ALL PASSED");
}
