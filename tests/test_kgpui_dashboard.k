// Pure-K KGPUI Deterministic Headless TestDriver E2E Suite
// Verifies all 14 unified dashboard views, 3-pillar switcher, 100k-row virtual log list,
// DiffCode styled_text & staging, semantics.k accessibility tree, seekable clock, and PNG encoder.

import std;
import os;
import kboot_ddd;
import kgpui;
import kact from "..";
import kact.src.domain.dashboard_nav_ctx;
import kact.src.domain.agent_session_ctx;
import kact.src.domain.gate_plan_ctx;
import kact.src.domain.split_diff_ctx;
import kact.src.infrastructure.png_encoder;
import kact.src.presentation.dashboard_model;
import kact.src.presentation.dashboard_view;

fn seed_rich_model(m: dashboard_model::DashboardModel&) {
    m.workspace_name = kboot_ddd::clip("kense-kgpui-demo", 63);
    m.repo_dir = kboot_ddd::clip("/tmp/kact-demo", 255);
    m.ram_used_mb = 14336;
    m.ram_total_mb = 32768;
    m.vm_active = 1;
    m.vm_total = 2;
    m.running_builds = 1;
    m.total_builds = 6;
    m.success_rate_pct = 100;

    m.dev_resources.push(dashboard_model::DevResRow { name: kboot_ddd::clip("api-server", 63), status: kboot_ddd::clip("ok", 15), stage: 1, duration_ms: 18, endpoint: kboot_ddd::clip("http://127.0.0.1:18080/healthz", 127), .. });
    m.dev_resources.push(dashboard_model::DevResRow { name: kboot_ddd::clip("web-frontend", 63), status: kboot_ddd::clip("ok", 15), stage: 2, duration_ms: 24, endpoint: kboot_ddd::clip("http://127.0.0.1:5173/", 127), .. });
    m.dev_resources.push(dashboard_model::DevResRow { name: kboot_ddd::clip("worker-queue", 63), status: kboot_ddd::clip("ok", 15), stage: 2, duration_ms: 14, .. });
    dashboard_model::recount_dev(m);

    // 100,000 log lines to prove O(1) KGPUI VirtualList mounting!
    for i in 100000 {
        m.dev_logs.push(dashboard_model::DevLogRow {
            seq: i + 1,
            resource: kboot_ddd::clip(if i % 2 == 0 { "api-server" } else { "worker-queue" }, 63),
            level: kboot_ddd::clip("ok", 15),
            line: kboot_ddd::clip("GET /v1/orders 200 OK (1.2ms)", 255),
        });
    }

    m.diff_branch = kboot_ddd::clip("main", 63);
    m.diff_head_sha = kboot_ddd::clip("a5c84a6", 15);
    m.diff_files.push(dashboard_model::DiffFileRow { path: kboot_ddd::clip("src/router.k", 127), bucket: 4, added: 6, deleted: 1, status_code: kboot_ddd::clip("M", 3) });
    m.diff_files.push(dashboard_model::DiffFileRow { path: kboot_ddd::clip("src/worker.k", 127), bucket: 3, added: 5, deleted: 1, status_code: kboot_ddd::clip("M", 3) });
    m.diff_files.push(dashboard_model::DiffFileRow { path: kboot_ddd::clip("src/health.k", 127), bucket: 1, added: 4, deleted: 0, status_code: kboot_ddd::clip("U", 3) });
    dashboard_model::recount_diff(m);

    let sample_patch = "diff --git a/src/router.k b/src/router.k\n--- a/src/router.k\n+++ b/src/router.k\n@@ -1,6 +1,8 @@\n import std;\n struct NotesState {\n     notes: i32 = 0,\n+    query: u8[..31] = \"\",\n     loading: bool = true,\n }\n-fn rate_limit() -> i32 { return 1200; }\n+fn rate_limit() -> i32 { return 2400; }\n // end\n";
    split_diff_ctx::parse_unified_to_split("src/router.k", sample_patch, false,
                                           m.diff_left_lines, m.diff_right_lines, m.diff_hunks);

    m.diff_lines.push(dashboard_model::DiffLineRow { kind: 3, text: kboot_ddd::clip("@@ -1,4 +1,6 @@", 255), .. });
    m.diff_lines.push(dashboard_model::DiffLineRow { kind: 0, old_no: 1, new_no: 1, text: kboot_ddd::clip("fn rate_limit() -> i32 {", 255) });
    m.diff_lines.push(dashboard_model::DiffLineRow { kind: 2, old_no: 2, new_no: 0, text: kboot_ddd::clip("    return 1200;", 255) });
    m.diff_lines.push(dashboard_model::DiffLineRow { kind: 1, old_no: 0, new_no: 2, text: kboot_ddd::clip("    return 2400;", 255) });

    m.diff_commits.push(dashboard_model::DiffCommitRow { sha: kboot_ddd::clip("a5c84a6", 15), branch: kboot_ddd::clip("main", 63), subject: kboot_ddd::clip("feat(dashboard): pure-K KGPUI single dashboard", 127), author: kboot_ddd::clip("Kense", 63), lane: 0 });
    m.diff_commits.push(dashboard_model::DiffCommitRow { sha: kboot_ddd::clip("9be15e0", 15), branch: kboot_ddd::clip("feat/kgpui", 63), subject: kboot_ddd::clip("feat(agent): strict seq + 5-primitive MCP", 127), author: kboot_ddd::clip("Kense", 63), lane: 1 });

    m.builds.push(dashboard_model::SimpleItemRow { id: 1, col1: kboot_ddd::clip("kact", 63), col2: kboot_ddd::clip("v0.8.0", 63), col3: kboot_ddd::clip("darwin-arm64,linux-x64,linux-arm64", 63), col4: kboot_ddd::clip("succeeded 3.2s", 127), status: kboot_ddd::clip("ok", 15) });
    m.projects.push(dashboard_model::SimpleItemRow { id: 1, col1: kboot_ddd::clip("kact", 63), col2: kboot_ddd::clip("main", 63), col3: kboot_ddd::clip("v0.8.0", 63), col4: kboot_ddd::clip("/tmp/kact-demo", 127), status: kboot_ddd::clip("ok", 15) });
}

fn main() {
    var m = dashboard_model::DashboardModel { .. };
    seed_rich_model(m);

    var app = kgpui::App<i64> { .. };
    var driver = kgpui::TestDriver { .. };
    assert(kgpui::open_test_driver(driver, app, 1440.0, 900.0));
    var tree = kgpui::Tree { .. };
    var elements = kgpui::Elements { .. };
    var scene = kgpui::Scene { .. };
    var semantics = kgpui::Semantics { .. };
    var log_list = kgpui::ListState { .. };
    var log_heights = kgpui::Heights { .. };
    log_list.view.overscan = 2;

    // 1. Render ALL 14 unified views in Light & Dark themes and verify semantics + bounded virtual_list!
    for theme in 2 {
        m.nav.theme = theme as i32;
        for v in dashboard_nav_ctx::VIEW_COUNT {
            dashboard_nav_ctx::nav_select_view(m.nav, v);
            let ok = dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, m, log_list, log_heights);
            assert(ok);
            assert(elements.paint_elements_with(tree, driver.state, scene) { c, idx, n =>
                dashboard_view::paint_diff_canvas(c, elements.element_canvas_tag(idx), n, m);
                true
            });
            assert(elements.describe_elements(tree, driver.state, semantics));
            assert(semantics.nodes.len > 15);
            if v == dashboard_nav_ctx::VIEW_DEV {
                // Proof that 100,000 log lines mount only O(viewport) nodes (< 320 total tree nodes)!
                assert(tree.nodes.len < 320);
            }
        }
    }

    // 2. Verify top-bar 3-pillar switching preserves live logs and build-view memory
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_BUILDS));
    assert(m.nav.active_view == dashboard_nav_ctx::VIEW_BUILDS);
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + dashboard_nav_ctx::PILLAR_DEV));
    assert(m.nav.active_view == dashboard_nav_ctx::VIEW_DEV);
    assert(m.dev_logs.len == 100000);
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + dashboard_nav_ctx::PILLAR_CHANGES));
    assert(m.nav.active_view == dashboard_nav_ctx::VIEW_CHANGES);
    // Stage selected file in DiffCode & verify recount
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_DIFF_STAGE_FILE));
    assert(m.diff_staged_count == 2);
    // Switching back to Pillar Build restores VIEW_BUILDS!
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + dashboard_nav_ctx::PILLAR_BUILD));
    assert(m.nav.active_view == dashboard_nav_ctx::VIEW_BUILDS);

    // 3. Verify Dev DAG tab, DiffCode Graph tab, and Cmd+K deferred overlay
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + dashboard_nav_ctx::PILLAR_DEV));
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_DEV_TAB_BASE + dashboard_nav_ctx::DEV_TAB_DAG));
    assert(dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, m, log_list, log_heights));
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + dashboard_nav_ctx::PILLAR_CHANGES));
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_DIFF_SUBTAB_BASE + 2));
    assert(dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, m, log_list, log_heights));
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_OPEN_CMDK));
    assert(m.nav.cmdk_open);
    assert(dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, m, log_list, log_heights));

    // 4. Verify Seekable Deterministic Clock (TestDriver + agent_session_ctx)
    var gate = agent_session_ctx::SessionGateState { .. };
    assert(agent_session_ctx::gate_accept_seq(gate, 1));
    assert(!agent_session_ctx::gate_accept_seq(gate, 1)); // replay rejected!
    assert(!agent_session_ctx::gate_accept_seq(gate, 3)); // gap rejected!
    assert(agent_session_ctx::gate_accept_seq(gate, 2));
    let h = agent_session_ctx::hash_op_bytes("diff.stage", "src/router.k");
    let cp_before = gate.checkpoint;
    let nonce = agent_session_ctx::gate_dry_run(gate, h);
    assert(nonce > 0 && gate.checkpoint == cp_before); // dry_run pure!
    assert(agent_session_ctx::gate_invoke(gate, nonce, h + 1) == agent_session_ctx::DENY_HASH_MISMATCH);
    assert(agent_session_ctx::gate_invoke(gate, nonce, h) == agent_session_ctx::DENY_NONE);
    assert(gate.checkpoint == cp_before + 1);
    assert(agent_session_ctx::gate_invoke(gate, nonce, h) == agent_session_ctx::DENY_INVALID_NONCE); // single-use!
    let t1 = kgpui::advance_ms(driver, 60000);
    let t2 = agent_session_ctx::gate_advance_clock(gate, 60000);
    assert(t1 == 60000 && t2 == 60000);

    // 5. Verify Pure-K PNG Encoder on synthetic 32x16 RGBA frame
    var rgba: u8[>..] = [];
    for _ in 32 * 16 {
        rgba.push(37); rgba.push(99); rgba.push(235); rgba.push(255);
    }
    var png: u8[>..] = [];
    assert(png_encoder::encode_rgba_png(rgba[..], 32, 16, png));
    assert(png.len > 64 && png[0] == 137 && png[1] == 80 && png[2] == 78 && png[3] == 71);

    // 6. Verify fail-closed gate_plan_ctx verdict & JetBrains split_diff_ctx geometry
    assert(!gate_plan_ctx::gate_verdict_pass(0, 0, 0, 0, 0, 0, 0));
    assert(!gate_plan_ctx::gate_verdict_pass(5, 0, 1, 0, 0, 0, 0));
    assert(gate_plan_ctx::gate_verdict_pass(5, 0, 0, 0, 0, 0, 0));
    assert(m.diff_hunks.len == 2);
    assert(m.diff_hunks[0].kind == split_diff_ctx::HUNK_INSERT);
    assert(m.diff_hunks[1].kind == split_diff_ctx::HUNK_MODIFY);
    assert(m.diff_tree.len >= 5); // Changes + src + 2 files + Untracked + src + 1 file
    // Verify per-hunk stage toggle and directory collapse
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_DIFF_HUNK_STAGE_BASE + 0));
    assert(m.diff_hunks[0].staged);
    assert(dashboard_model::apply_action(m, dashboard_model::ACT_DIFF_TREE_TOGGLE_BASE + 1));

    write_stdout("kgpui_dashboard_headless_tests: ALL PASSED (14/14 views x Light/Dark, 100k virtual_list, JetBrains SplitDiff, SessionGate, PNG)\n");
}
