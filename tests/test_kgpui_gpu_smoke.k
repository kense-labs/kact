// Real KGPUI Offscreen GPU / Software RGBA Readback & Native PNG Snapshot E2E Test.
// Proves desktop::Host renders the unified KAct KGPUI Dashboard in Light & Dark themes
// with distinct RGBA pixels and writes valid PNG screenshots via pure-K png_encoder (zero browser!).

import std;
import os;
import gfx;
import kboot_ddd;
import kgpui;
import kgpui.desktop;
import kact from "..";
import kact.src.domain.dashboard_nav_ctx;
import kact.src.presentation.dashboard_model;
import kact.src.interfaces.kgpui_dashboard;

fn main() {
    var m = dashboard_model::DashboardModel { .. };
    m.workspace_name = kboot_ddd::clip("kact-gpu-smoke", 63);
    m.ram_used_mb = 15360;
    m.ram_total_mb = 32768;
    m.dev_resources.push(dashboard_model::DevResRow { name: kboot_ddd::clip("api-server", 63), status: kboot_ddd::clip("ok", 15), stage: 1, duration_ms: 19, .. });
    m.dev_resources.push(dashboard_model::DevResRow { name: kboot_ddd::clip("worker-queue", 63), status: kboot_ddd::clip("ok", 15), stage: 2, duration_ms: 12, .. });
    dashboard_model::recount_dev(m);
    m.dev_logs.push(dashboard_model::DevLogRow { seq: 1, resource: kboot_ddd::clip("api-server", 63), level: kboot_ddd::clip("ok", 15), line: kboot_ddd::clip("listening on :18080", 255) });
    m.diff_files.push(dashboard_model::DiffFileRow { path: kboot_ddd::clip("src/router.k", 127), bucket: 4, added: 6, deleted: 1, status_code: kboot_ddd::clip("M", 3) });
    dashboard_model::recount_diff(m);
    m.diff_lines.push(dashboard_model::DiffLineRow { kind: 1, old_no: 0, new_no: 1, text: kboot_ddd::clip("return 2400;", 255) });

    let light_path = "/tmp/kact_kgpui_smoke_light.png";
    let dark_path = "/tmp/kact_kgpui_smoke_dark.png";
    let diff_path = "/tmp/kact_kgpui_smoke_diff.png";
    let _ = delete_file(light_path);
    let _ = delete_file(dark_path);
    let _ = delete_file(diff_path);

    // 1. Light Dev view offscreen GPU snapshot
    m.nav.theme = dashboard_nav_ctx::THEME_LIGHT;
    dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_DEV);
    assert(kgpui_dashboard::capture_snapshot_png(m, light_path, 960, 600));
    var light_bytes: u8[>..] = [];
    assert(read_file(light_path, light_bytes));
    assert(light_bytes.len > 10000 && light_bytes[0] == 137 && light_bytes[1] == 80 && light_bytes[2] == 78 && light_bytes[3] == 71);

    // 2. Dark Dev view offscreen GPU snapshot
    m.nav.theme = dashboard_nav_ctx::THEME_DARK;
    assert(kgpui_dashboard::capture_snapshot_png(m, dark_path, 960, 600));
    var dark_bytes: u8[>..] = [];
    assert(read_file(dark_path, dark_bytes));
    assert(dark_bytes.len > 10000 && dark_bytes[0] == 137 && dark_bytes[1] == 80 && dark_bytes[2] == 78 && dark_bytes[3] == 71);
    assert(light_bytes[..] != dark_bytes[..]);

    // 3. DiffCode view offscreen GPU snapshot
    m.nav.theme = dashboard_nav_ctx::THEME_LIGHT;
    dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_CHANGES);
    assert(kgpui_dashboard::capture_snapshot_png(m, diff_path, 960, 600));
    var diff_bytes: u8[>..] = [];
    assert(read_file(diff_path, diff_bytes));
    assert(diff_bytes.len > 10000 && diff_bytes[..] != light_bytes[..]);

    let _ = delete_file(light_path);
    let _ = delete_file(dark_path);
    let _ = delete_file(diff_path);

    // 4. Verify Pure-K CPU Scene fallback (used on headless Linux CI without VK_EXT_headless_surface)
    let sw_light = "/tmp/kact_kgpui_sw_light.png";
    let sw_dark = "/tmp/kact_kgpui_sw_dark.png";
    let sw_diff = "/tmp/kact_kgpui_sw_diff.png";
    let _ = delete_file(sw_light);
    let _ = delete_file(sw_dark);
    let _ = delete_file(sw_diff);
    m.nav.theme = dashboard_nav_ctx::THEME_LIGHT;
    dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_DEV);
    assert(kgpui_dashboard::capture_snapshot_png_software(m, sw_light, 960, 600));
    var sw_lb: u8[>..] = [];
    assert(read_file(sw_light, sw_lb));
    assert(sw_lb.len > 10000 && sw_lb[0] == 137 && sw_lb[1] == 80 && sw_lb[2] == 78 && sw_lb[3] == 71);
    m.nav.theme = dashboard_nav_ctx::THEME_DARK;
    assert(kgpui_dashboard::capture_snapshot_png_software(m, sw_dark, 960, 600));
    var sw_db: u8[>..] = [];
    assert(read_file(sw_dark, sw_db));
    assert(sw_db.len > 10000 && sw_db[0] == 137 && sw_db[1] == 80 && sw_db[2] == 78 && sw_db[3] == 71);
    assert(sw_lb[..] != sw_db[..]);
    m.nav.theme = dashboard_nav_ctx::THEME_LIGHT;
    dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_CHANGES);
    assert(kgpui_dashboard::capture_snapshot_png_software(m, sw_diff, 960, 600));
    var sw_dfb: u8[>..] = [];
    assert(read_file(sw_diff, sw_dfb));
    assert(sw_dfb.len > 10000 && sw_dfb[..] != sw_lb[..]);
    let _ = delete_file(sw_light);
    let _ = delete_file(sw_dark);
    let _ = delete_file(sw_diff);
    write_stdout(str("kgpui_gpu_smoke_tests: ALL PASSED (driver=", gfx::driver(), ", 3x 960x600 RGBA->PNG + CPU fallback verified)\n"));
}
