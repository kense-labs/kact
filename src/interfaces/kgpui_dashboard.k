// Interface Layer: Native GPU KGPUI Unified Dashboard Host (Metal / D3D12 / Vulkan / Offscreen PNG).
// Strictly ONE single Dashboard for `kact dev`, `kact diff`, and `kact ui` — zero Web / zero browser.

namespace kgpui_dashboard;

import std;
import os;
import gfx;
import kgpui;
import kgpui.desktop;
import kboot_ddd;
import src.domain.dashboard_nav_ctx;
import src.infrastructure.png_encoder;
import src.presentation.dashboard_model;
import src.presentation.dashboard_view;
import src.application.agent_runtime_service;

fn try_read_first_font(paths: const u8[:][:], out: u8[>..]&) -> bool {
    out.clear();
    for i in paths.len {
        if file_exists(paths[i]) && read_file(paths[i], out) && out.len > 1024 {
            return true;
        }
    }
    return false;
}

fn load_system_font_bytes(ui_bytes: u8[>..]&, mono_bytes: u8[>..]&, cjk_bytes: u8[>..]&) {
    // Cross-platform static TrueType fonts (macOS / Linux / Windows) to avoid variable-font distortion.
    let ui_paths: const u8[:][7] = [
        "/System/Library/Fonts/HelveticaNeue.ttc",
        "/System/Library/Fonts/Supplemental/Arial.ttf",
        "C:/Windows/Fonts/segoeui.ttf",
        "C:/Windows/Fonts/arial.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
    ];
    let mono_paths: const u8[:][7] = [
        "/System/Library/Fonts/SFNSMono.ttf",
        "/System/Library/Fonts/Menlo.ttc",
        "C:/Windows/Fonts/consola.ttf",
        "C:/Windows/Fonts/lucon.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
        "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
    ];
    let cjk_paths: const u8[:][7] = [
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
        "C:/Windows/Fonts/msyh.ttc",
        "C:/Windows/Fonts/simhei.ttf",
        "/System/Library/Fonts/STHeiti Light.ttc",
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    ];
    let _ = try_read_first_font(ui_paths[..], ui_bytes);
    let _ = try_read_first_font(mono_paths[..], mono_bytes);
    let _ = try_read_first_font(cjk_paths[..], cjk_bytes);
}

fn build_font_faces(primary_bytes: const u8[:], cjk_bytes: const u8[:], load_bold_slot: bool,
                    out_faces: kgpui::TrueTypeFace[>..]&) {
    out_faces.clear();
    if primary_bytes.len > 0 {
        let f0, ok0 = kgpui::truetype(primary_bytes, 0);
        if ok0 { out_faces.push(f0); }
        if load_bold_slot {
            // HelveticaNeue.ttc index 1 is Bold; load for true weight_rank matching in kgpui.
            let fb, okb = kgpui::truetype(primary_bytes, 1);
            if okb { out_faces.push(fb); }
        }
    }
    if cjk_bytes.len > 0 {
        let fc, okc = kgpui::truetype(cjk_bytes, 0);
        if okc { out_faces.push(fc); }
    }
}

fn render_host_frame(host: desktop::Host&, tree: kgpui::Tree&, elements: kgpui::Elements&,
                     m: const dashboard_model::DashboardModel&,
                     log_list: kgpui::ListState&, log_heights: kgpui::Heights&,
                     fonts: desktop::Fonts) -> bool {
    let sz = gfx::screen_size();
    let vp = kgpui::Rect { 0.0, 0.0, sz.x, sz.y };
    return host.render_view(tree, elements, fonts) { draft =>
        dashboard_view::render_dashboard_tree(draft, m, log_list, log_heights, vp);
    };
}

fn paint_host_scene(elements: kgpui::Elements&, tree: kgpui::Tree&, state: kgpui::State,
                    scene: kgpui::Scene&, m: const dashboard_model::DashboardModel&) -> bool {
    return elements.paint_elements_with(tree, state, scene) { c, idx, n =>
        dashboard_view::paint_diff_canvas(c, elements.element_canvas_tag(idx), n, m);
        true
    };
}

fn sw_clamp_i32(v: f32, lo: i32, hi: i32) -> i32 {
    let iv = v as! i32;
    if iv < lo { return lo; }
    if iv > hi { return hi; }
    return iv;
}

fn sw_blend_rect(rgba: u8[>..]&, width: i32, height: i32, clip: kgpui::Rect, rect: kgpui::Rect,
                 c: kgpui::Color, opacity: f32) {
    if rect.w <= 0.0 || rect.h <= 0.0 || clip.w <= 0.0 || clip.h <= 0.0 || opacity <= 0.0 { return; }
    let ax = if opacity >= 1.0 { 255 } else { (opacity * 255.0) as! i32 };
    if ax <= 0 { return; }
    let x0 = sw_clamp_i32(if rect.x > clip.x { rect.x } else { clip.x }, 0, width);
    let y0 = sw_clamp_i32(if rect.y > clip.y { rect.y } else { clip.y }, 0, height);
    let rx1 = rect.x + rect.w;
    let cx1 = clip.x + clip.w;
    let ry1 = rect.y + rect.h;
    let cy1 = clip.y + clip.h;
    let x1 = sw_clamp_i32(if rx1 < cx1 { rx1 } else { cx1 }, 0, width);
    let y1 = sw_clamp_i32(if ry1 < cy1 { ry1 } else { cy1 }, 0, height);
    if x1 <= x0 || y1 <= y0 { return; }
    let inv = 255 - ax;
    let cr: i32 = c.r;
    let cg: i32 = c.g;
    let cb: i32 = c.b;
    let stride: i64 = (width as i64) * 4;
    var y = y0;
    while y < y1 {
        let row_off: i64 = y * stride;
        var x = x0;
        while x < x1 {
            let off: i64 = row_off + (x as i64) * 4;
            if ax >= 255 {
                rgba[off] = c.r;
                rgba[off + 1] = c.g;
                rgba[off + 2] = c.b;
                rgba[off + 3] = 255;
            } else {
                let dr: i32 = rgba[off];
                let dg: i32 = rgba[off + 1];
                let db: i32 = rgba[off + 2];
                rgba[off] = ((cr * ax + dr * inv) / 255) as u8;
                rgba[off + 1] = ((cg * ax + dg * inv) / 255) as u8;
                rgba[off + 2] = ((cb * ax + db * inv) / 255) as u8;
                rgba[off + 3] = 255;
            }
            x += 1;
        }
        y += 1;
    }
}

// Pure-K CPU Scene rasterizer fallback when GPU / VK_EXT_headless_surface is unavailable (e.g. headless Linux CI).
fn capture_snapshot_png_software(m: const dashboard_model::DashboardModel&, out_png_path: const u8[:],
                                 width: i32 = 1440, height: i32 = 900) -> bool {
    if width <= 0 || height <= 0 || width > 8192 || height > 8192 { return false; }
    var app = kgpui::App<i64> { .. };
    var driver = kgpui::TestDriver { .. };
    if !kgpui::open_test_driver(driver, app, width, height) { return false; }
    var tree = kgpui::Tree { .. };
    var elements = kgpui::Elements { .. };
    var scene = kgpui::Scene { .. };
    var log_list = kgpui::ListState { .. };
    var log_heights = kgpui::Heights { .. };
    log_list.view.overscan = 2;
    if !dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, m, log_list, log_heights) {
        return false;
    }
    if !paint_host_scene(elements, tree, driver.state, scene, m) { return false; }

    let total: i64 = (width as i64) * height * 4;
    var rgba: u8[>..] = [];
    rgba.resize(total, 255);
    for i in scene.commands.len {
        let cmd = scene.commands[i];
        match cmd.paint {
            Fill _ => sw_blend_rect(rgba, width, height, cmd.clip, cmd.rect, cmd.ink, cmd.opacity),
            Gradient _ => sw_blend_rect(rgba, width, height, cmd.clip, cmd.rect, cmd.ink, cmd.opacity),
            Ellipse => sw_blend_rect(rgba, width, height, cmd.clip, cmd.rect, cmd.ink, cmd.opacity),
            Line _ => sw_blend_rect(rgba, width, height, cmd.clip, cmd.rect, cmd.ink, cmd.opacity),
            Stroke s => {
                let bw: f32 = if s.width > 1.0 { s.width } else { 1.0 };
                let r = cmd.rect;
                sw_blend_rect(rgba, width, height, cmd.clip, kgpui::Rect { r.x, r.y, r.w, bw }, cmd.ink, cmd.opacity);
                sw_blend_rect(rgba, width, height, cmd.clip, kgpui::Rect { r.x, r.y + r.h - bw, r.w, bw }, cmd.ink, cmd.opacity);
                sw_blend_rect(rgba, width, height, cmd.clip, kgpui::Rect { r.x, r.y, bw, r.h }, cmd.ink, cmd.opacity);
                sw_blend_rect(rgba, width, height, cmd.clip, kgpui::Rect { r.x + r.w - bw, r.y, bw, r.h }, cmd.ink, cmd.opacity);
            },
            Text t => {
                if t.length > 0 {
                    let est_w: f32 = t.length * 6.0;
                    let tw: f32 = if est_w < cmd.rect.w { est_w } else { cmd.rect.w };
                    let ty: f32 = cmd.rect.y + (cmd.rect.h * 0.45);
                    sw_blend_rect(rgba, width, height, cmd.clip, kgpui::Rect { cmd.rect.x, ty, tw, 2.0 }, cmd.ink, cmd.opacity * 0.85);
                }
            },
            _ => {},
        }
    }
    var png: u8[>..] = [];
    if !png_encoder::encode_rgba_png(rgba[..], width, height, png) { return false; }
    return write_file(out_png_path, png[..]);
}

fn capture_snapshot_png_gpu(m: const dashboard_model::DashboardModel&, out_png_path: const u8[:],
                            width: i32 = 1440, height: i32 = 900) -> bool {
    var host = desktop::Host { .. };
    if !host.open("KAct Snapshot", width, height, true) { return false; }
    var images = desktop::Images { .. };
    defer host.close(images);

    var ui_bytes: u8[>..] = [];
    var mono_bytes: u8[>..] = [];
    var cjk_bytes: u8[>..] = [];
    load_system_font_bytes(ui_bytes, mono_bytes, cjk_bytes);
    let is_diff = dashboard_nav_ctx::clamp_view(m.nav.active_view) == dashboard_nav_ctx::VIEW_CHANGES;
    var faces: kgpui::TrueTypeFace[>..] = [];
    if is_diff && mono_bytes.len > 0 {
        build_font_faces(mono_bytes[..], cjk_bytes[..], false, faces);
    } else {
        build_font_faces(ui_bytes[..], cjk_bytes[..], true, faces);
    }
    let fonts = desktop::Fonts { faces: faces[..], revision: if is_diff { 2 } else { 1 }, scale: 1, default_size: 12.0 };

    var tree = kgpui::Tree { .. };
    var elements = kgpui::Elements { .. };
    var scene = kgpui::Scene { .. };
    var semantics = kgpui::Semantics { .. };
    var log_list = kgpui::ListState { .. };
    var log_heights = kgpui::Heights { .. };
    log_list.view.overscan = 2;

    if !render_host_frame(host, tree, elements, m, log_list, log_heights, fonts) { return false; }
    let no_bind: kgpui::Binding[0] = [];
    if !host.begin_frame(tree, no_bind[..]) { return false; }
    if !paint_host_scene(elements, tree, host.state, scene, m) { return false; }
    if !elements.describe_elements(tree, host.state, semantics) { return false; }
    if !host.finish_frame(scene, images, 0, fonts) { return false; }

    let pixels = gfx::read_pixels(gfx::screen());
    let sz = gfx::screen_size();
    let pw = sz.x;
    let ph = sz.y;
    var png: u8[>..] = [];
    if !png_encoder::encode_rgba_png(pixels, if pw > 0 { pw } else { width }, if ph > 0 { ph } else { height }, png) { return false; }
    return write_file(out_png_path, png[..]);
}

// Capture a deterministic native PNG screenshot of any KGPUI Dashboard view in ~10ms (zero browser!).
// Falls back to Pure-K CPU Scene rasterization if any GPU / headless surface step is unavailable.
fn capture_snapshot_png(m: const dashboard_model::DashboardModel&, out_png_path: const u8[:],
                        width: i32 = 1440, height: i32 = 900) -> bool {
    if capture_snapshot_png_gpu(m, out_png_path, width, height) { return true; }
    return capture_snapshot_png_software(m, out_png_path, width, height);
}

// Detect host OS/POSIX locale (LC_ALL -> LC_MESSAGES -> LANG) for interactive dashboard startup.
fn detect_host_locale() -> i32 {
    var tag: u8[>..] = [];
    if env("LC_ALL", tag) && tag.len >= 2 { return dashboard_nav_ctx::detect_locale_from_env_tag(tag[..]); }
    tag.clear();
    if env("LC_MESSAGES", tag) && tag.len >= 2 { return dashboard_nav_ctx::detect_locale_from_env_tag(tag[..]); }
    tag.clear();
    if env("LANG", tag) && tag.len >= 2 { return dashboard_nav_ctx::detect_locale_from_env_tag(tag[..]); }
    return dashboard_nav_ctx::LOCALE_EN;
}

// Launch interactive native KGPUI GPU window for the unified KAct Dashboard.
fn run_interactive(initial_view: i32, repo_dir: const u8[:], dev_db_path: const u8[:]) -> i32 {
    var m = dashboard_model::DashboardModel { .. };
    m.repo_dir = kboot_ddd::clip(repo_dir, 255);
    m.nav.locale = detect_host_locale();
    dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::clamp_view(initial_view));
    var last_log_seq: i64 = 0;

    agent_runtime_service::refresh_host_and_builds(m);
    agent_runtime_service::refresh_dev_from_db(m, dev_db_path, last_log_seq);
    agent_runtime_service::refresh_diff_from_repo(m);

    var host = desktop::Host { .. };
    if !host.open("KAct Unified Dashboard", 1440, 900, false) {
        write_stderr("kact: failed opening native KGPUI GPU window (use --tui or --headless on non-GUI hosts)\n");
        return 1;
    }
    var images = desktop::Images { .. };
    defer host.close(images);

    var ui_bytes: u8[>..] = [];
    var mono_bytes: u8[>..] = [];
    var cjk_bytes: u8[>..] = [];
    load_system_font_bytes(ui_bytes, mono_bytes, cjk_bytes);
    var ui_faces: kgpui::TrueTypeFace[>..] = [];
    var mono_faces: kgpui::TrueTypeFace[>..] = [];
    build_font_faces(ui_bytes[..], cjk_bytes[..], true, ui_faces);
    build_font_faces(if mono_bytes.len > 0 { mono_bytes[..] } else { ui_bytes[..] }, cjk_bytes[..], false, mono_faces);
    let ui_fonts = desktop::Fonts { faces: ui_faces[..], revision: 1, scale: 1, default_size: 12.0 };
    let mono_fonts = desktop::Fonts { faces: mono_faces[..], revision: 2, scale: 1, default_size: 12.0 };
    var active_fonts = if dashboard_nav_ctx::clamp_view(m.nav.active_view) == dashboard_nav_ctx::VIEW_CHANGES { mono_fonts } else { ui_fonts };

    var tree = kgpui::Tree { .. };
    var elements = kgpui::Elements { .. };
    var scene = kgpui::Scene { .. };
    var semantics = kgpui::Semantics { .. };
    var log_list = kgpui::ListState { .. };
    var log_heights = kgpui::Heights { .. };
    log_list.view.overscan = 2;

    let _ = render_host_frame(host, tree, elements, m, log_list, log_heights, active_fonts);
    let _ = paint_host_scene(elements, tree, host.state, scene, m);
    let _ = elements.describe_elements(tree, host.state, semantics);

    let bindings = [
        kgpui::Binding { 1, gfx::scancode("1"), 0, dashboard_model::ACT_PILLAR_BASE + 0 },
        kgpui::Binding { 1, gfx::scancode("2"), 0, dashboard_model::ACT_PILLAR_BASE + 1 },
        kgpui::Binding { 1, gfx::scancode("3"), 0, dashboard_model::ACT_PILLAR_BASE + 2 },
        kgpui::Binding { 1, gfx::scancode("K"), 4, dashboard_model::ACT_OPEN_CMDK },
        kgpui::Binding { 1, gfx::scancode("Escape"), 0, dashboard_model::ACT_CLOSE_CMDK },
    ];

    var active_editor = kgpui::Editor { .. };
    var editor_slot: i32 = 0;
    var last_poll_ms = kboot_ddd::now_ms();
    while !is_cancelled() && !m.quit_requested && host.begin_frame(tree, bindings) {
        var changed = false;
        for id in host.actions {
            let act = elements.element_action(tree, id);
            let eff = if act > 0 { act } else { id };
            if dashboard_model::apply_action(m, eff) { changed = true; }
        }
        // Sync focused text input with native KGPUI Editor (supports UTF-8, IME, Cmd+C/V/X/Z/A)
        if m.focused_input != editor_slot {
            editor_slot = m.focused_input;
            let init_txt = if editor_slot == 1 { m.dev_search_text[..] }
                           else if editor_slot == 2 { m.diff_filter_text[..] }
                           else if editor_slot == 3 { m.diff_commit_msg[..] }
                           else if editor_slot == 4 { m.cmdk_query[..] }
                           else { "" };
            let _ = active_editor.load_text(init_txt);
        }
        if editor_slot > 0 {
            let evs = gfx::events();
            if desktop::edit_batch(active_editor, evs, true) {
                if editor_slot == 1 { m.dev_search_text = kboot_ddd::clip(active_editor.text[..], 127); }
                else if editor_slot == 2 { m.diff_filter_text = kboot_ddd::clip(active_editor.text[..], 127); }
                else if editor_slot == 3 { m.diff_commit_msg = kboot_ddd::clip(active_editor.text[..], 255); }
                else if editor_slot == 4 { m.cmdk_query = kboot_ddd::clip(active_editor.text[..], 63); }
                changed = true;
            }
        }
        if agent_runtime_service::drain_pending_cmd(m, dev_db_path) { changed = true; }

        let now = kboot_ddd::now_ms();
        if now - last_poll_ms >= 800 {
            last_poll_ms = now;
            agent_runtime_service::refresh_dev_from_db(m, dev_db_path, last_log_seq);
            agent_runtime_service::refresh_diff_from_repo(m);
            agent_runtime_service::refresh_host_and_builds(m);
            changed = true;
        }

        let want_diff = dashboard_nav_ctx::clamp_view(m.nav.active_view) == dashboard_nav_ctx::VIEW_CHANGES;
        active_fonts = if want_diff { mono_fonts } else { ui_fonts };
        if host.dirty || changed {
            let _ = render_host_frame(host, tree, elements, m, log_list, log_heights, active_fonts);
            let _ = paint_host_scene(elements, tree, host.state, scene, m);
            let _ = elements.describe_elements(tree, host.state, semantics);
        }
        if !host.finish_frame(scene, images, 0, active_fonts) { break; }
    }
    return 0;
}
