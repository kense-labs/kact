// Presentation Layer: Real Pure-K KUI + KGPUI Mobile App Live Runtime & DrawList-to-Scene Renderer.
// Runs REAL `kui::` components + `kui_ui::Ui` / `kui_ui::DrawList` + `kgpui::Touches` multi-touch gestures
// inside the Mobile Studio device frame, headless MCP sessions, and native GPU PNG snapshots!

namespace kui_mobile_runtime;

import std;
import math;
import kgpui;
import kui;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.wire;
import src.domain.mobile.frame_clock;
import src.domain.mobile.sideload;

struct MobileSemanticItem {
    id: u8[..47] = "",
    role: u8[..23] = "button",
    label: u8[..63] = "",
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
}

struct MobileDrawQuad {
    x: f32 = 0.0,
    y: f32 = 0.0,
    w: f32 = 0.0,
    h: f32 = 0.0,
    radius: f32 = 0.0,
    fill_r: u8 = 0, fill_g: u8 = 0, fill_b: u8 = 0, fill_a: f32 = 0.0,
    border_w: f32 = 0.0,
    border_r: u8 = 0, border_g: u8 = 0, border_b: u8 = 0, border_a: f32 = 0.0,
}

struct MobileDrawText {
    x: f32 = 0.0,
    y: f32 = 0.0,
    max_w: f32 = 0.0,
    size: f32 = 12.0,
    line_h: f32 = 16.0,
    weight: i64 = 400,
    align: i32 = 0, // 0=left, 1=center, 2=right
    r: u8 = 255, g: u8 = 255, b: u8 = 255,
    text: u8[..127] = "",
}

struct MobileDrawRef {
    kind: i32 = 0, // 0=quad, 1=text
    idx: i32 = 0,
}

struct MobileAppSession {
    app_name: u8[..63] = "KUI Notes Mobile",
    bundle_id: u8[..127] = "dev.kense.notes",
    entry_path: u8[..127] = "app.k",
    device_idx: i32 = 0,          // mobile_device_ctx::DEVICE_*
    orientation: i32 = 0,         // ORIENT_PORTRAIT / ORIENT_LANDSCAPE
    app_state: i32 = 2,           // APP_RUNNING
    dark_mode: bool = true,
    keyboard_open: bool = false,
    keyboard_height: i32 = 260,
    active_tab: i32 = 0,          // 0=Feed, 1=Components, 2=Settings
    counter: i32 = 3,
    notify_enabled: bool = true,
    haptics_enabled: bool = true,
    pinch_scale_milli: i32 = 1000, // 250..4000 (1000 = 1.00x)
    scroll_y: i32 = 0,
    reload_gen: i64 = 1,
    deep_link: u8[..127] = "kact://feed/featured",
    search_text: u8[..95] = "",
    last_gesture: u8[..63] = "ready",
    last_touch_x: i32 = -1,
    last_touch_y: i32 = -1,
    last_draw_ops: i32 = 0,
    last_node_count: i32 = 0,
    external_bin: u8[..255] = "",
    external_probe_json: u8[..511] = "",
    gesture_log: mobile_device_ctx::TouchGestureEvent[..32] = [],
    semantics: MobileSemanticItem[..128] = [],
    host_devices: mobile_device_ctx::HostMobileDevice[..24] = [],
    host_ios_note: u8[..95] = "",
    host_android_note: u8[..95] = "",
    draw_ops: MobileDrawRef[..2048] = [],
    draw_quads: MobileDrawQuad[..1024] = [],
    draw_texts: MobileDrawText[..1024] = [],
    live_clear_rgba: i64 = 0,
    live_user_mode: bool = false,
    watch_enabled: bool = true,
    last_build_error: u8[..255] = "",
    last_build_target: u8[..31] = "native",
    last_build_artifact: u8[..255] = "",
    doctor_json: u8[..511] = "",
    doctor_pct: i32 = 0,
    doctor_k_ver: u8[..31] = "",
    doctor_has_ios_sdk: bool = false,
    doctor_has_sim_rt: bool = false,
    doctor_has_ndk: bool = false,
    doctor_has_zig: bool = false,
    doctor_has_adb: bool = false,
    inspector_tab: i32 = 0,       // 0=Semantics & Gestures, 1=Device Logs, 2=Toolchain Doctor
    device_logs: u8[..127][..32] = [],
    clock: mobile_frame_clock_ctx::MobileFrameClock = mobile_frame_clock_ctx::MobileFrameClock { .. },
    scroll_vel: i32 = 0,
    spring_zoom_milli: i32 = 1000,
    spring_zoom_vel: i32 = 0,
    sideload_apps: mobile_sideload_ctx::SideloadAppEntry[..32] = [],
    sideload_sources: mobile_sideload_ctx::SideloadSourceEntry[..12] = [],
    sideload_certs: mobile_sideload_ctx::SigningCertInfo[..8] = [],
    sideload_usbmuxd: bool = false,
    sideload_active_apps: i32 = 1,
    sideload_app_ids_7d: i32 = 2,
    sideload_paid_acct: bool = false,
    sideload_step: i32 = 0,
    sideload_status_msg: u8[..127] = "",
    sideload_err_advice: u8[..159] = "",
    sideload_usbmux_buid: u8[..47] = "",
    sideload_usb_count: i32 = 0,
    sideload_account_email: u8[..63] = "",
    matrix_verified_count: i32 = 0,
    live_frame_bytes: u8[>..] = [],
}

// Compute a deterministic structural digest of current DrawList/state for Zero-GPU Idle Skip.
fn session_frame_digest(s: const MobileAppSession&) -> i64 {
    if s.live_user_mode && s.live_frame_bytes.len >= mobile_wire_ctx::KMOB_HEADER_BYTES {
        return mobile_wire_ctx::compute_kmob_frame_hash(s.live_frame_bytes[..]);
    }
    var h: i64 = 2166136261;
    h = ((h ^ (s.device_idx + 1)) * 16777619) & 4294967295;
    h = ((h ^ (s.orientation + 7)) * 16777619) & 4294967295;
    h = ((h ^ (if s.dark_mode { 11 } else { 13 })) * 16777619) & 4294967295;
    h = ((h ^ (if s.keyboard_open { 17 } else { 19 })) * 16777619) & 4294967295;
    h = ((h ^ (s.active_tab + 23)) * 16777619) & 4294967295;
    h = ((h ^ (s.counter + 29)) * 16777619) & 4294967295;
    h = ((h ^ (s.scroll_y + 31)) * 16777619) & 4294967295;
    h = ((h ^ (s.spring_zoom_milli + 37)) * 16777619) & 4294967295;
    h = ((h ^ (s.reload_gen + 41)) * 16777619) & 4294967295;
    h = ((h ^ (s.app_state + 43)) * 16777619) & 4294967295;
    return if h == 0 { 1 } else { h };
}

// Peach-style Deterministic Frame Loop step: advances shared frame clock, integrates fixed-point
// spring & scroll momentum physics, and applies Zero-GPU Idle Skip when static.
fn step_mobile_frame(s: MobileAppSession&, delta_ms: i64, force_redraw: bool = false) -> bool {
    var steps: i32 = if delta_ms <= 0 { 1 } else { ((delta_ms + 15) / 16) as! i32 };
    if steps > 64 { steps = 64; }
    var active: i32 = 0;
    for _ in steps {
        if s.scroll_vel != 0 {
            let next_y = mobile_frame_clock_ctx::clamp_scroll_offset(s.scroll_y + s.scroll_vel, 4000);
            s.scroll_y = next_y;
            s.scroll_vel = mobile_frame_clock_ctx::decay_scroll_vel_16ms(s.scroll_vel);
            if s.scroll_y == 0 && s.scroll_vel < 0 { s.scroll_vel = 0; }
            if s.scroll_vel != 0 { active += 1; }
        }
        let tgt = mobile_frame_clock_ctx::clamp_spring_coord(s.pinch_scale_milli);
        let cur = mobile_frame_clock_ctx::clamp_spring_coord(s.spring_zoom_milli);
        let vel = mobile_frame_clock_ctx::clamp_spring_vel(s.spring_zoom_vel);
        if !mobile_frame_clock_ctx::is_spring_settled(cur, vel, tgt) {
            let nv = mobile_frame_clock_ctx::step_spring_vel_16ms(cur, vel, tgt);
            let np = mobile_frame_clock_ctx::step_spring_pos_16ms(cur, nv, tgt);
            s.spring_zoom_vel = nv;
            s.spring_zoom_milli = np;
            if !mobile_frame_clock_ctx::is_spring_settled(np, nv, tgt) { active += 1; }
        } else {
            s.spring_zoom_milli = tgt;
            s.spring_zoom_vel = 0;
        }
    }
    s.clock.active_springs = if active > 64 { 64 } else { active };
    let digest = session_frame_digest(s);
    let need_redraw = mobile_frame_clock_ctx::tick_frame_clock(s.clock, if delta_ms > 0 { delta_ms } else { 16 }, digest, force_redraw);
    if need_redraw {
        refresh_kui_frame(s);
    }
    return need_redraw;
}

// Convert a desktop window pointer coordinate inside the Mobile Studio canvas into logical phone points (0..vw, 0..vh).
fn window_point_to_mobile_pt(s: const MobileAppSession&, canvas_box: kgpui::Rect, wx: f32, wy: f32, mx_out: i32&, my_out: i32&) -> bool {
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw: f32 = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh: f32 = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    if vw <= 0.0 || vh <= 0.0 { return false; }
    let bezel_pad: f32 = 11.0;
    let avail_w = canvas_box.w - bezel_pad * 2.0 - 32.0;
    let avail_h = canvas_box.h - bezel_pad * 2.0 - 36.0;
    if avail_w <= 20.0 || avail_h <= 20.0 { return false; }
    let sx = avail_w / vw;
    let sy = avail_h / vh;
    let scale = if sx < sy { sx } else { sy };
    let sw = vw * scale;
    let sh = vh * scale;
    let ox = canvas_box.x + (canvas_box.w - sw) / 2.0;
    let oy = canvas_box.y + (canvas_box.h - sh) / 2.0;
    if wx < ox || wx > ox + sw || wy < oy || wy > oy + sh { return false; }
    mx_out = ((wx - ox) / scale) as! i32;
    my_out = ((wy - oy) / scale) as! i32;
    return true;
}

fn push_device_log(s: MobileAppSession&, line: const u8[:]) {
    if s.device_logs.len >= 32 {
        var trimmed: u8[..127][>..] = [];
        for i in 1..s.device_logs.len { trimmed.push(s.device_logs[i]); }
        s.device_logs.clear();
        for i in trimmed.len { s.device_logs.push(trimmed[i]); }
    }
    s.device_logs.push(kboot_ddd::clip(line, 127));
}

fn unpack_rgba_r(rgba: i64) -> u8 { return ((rgba >> 24) & 255) as! u8; }
fn unpack_rgba_g(rgba: i64) -> u8 { return ((rgba >> 16) & 255) as! u8; }
fn unpack_rgba_b(rgba: i64) -> u8 { return ((rgba >> 8) & 255) as! u8; }
fn unpack_rgba_a(rgba: i64) -> f32 {
    let a_i: f32 = (rgba & 255) as! i32;
    return a_i / 255.0;
}

// Decode a live binary KMOB v1 frame (produced by a user's compiled `app.k`) into session replay buffers.
fn apply_kmob_frame_to_session(s: MobileAppSession&, bytes: const u8[:]) -> bool {
    var kf = mobile_wire_ctx::KmobFrame { .. };
    if !mobile_wire_ctx::decode_kmob_frame(bytes, kf) { return false; }

    s.live_frame_bytes.clear();
    for bi in bytes.len { s.live_frame_bytes.push(bytes[bi]); }
    s.live_clear_rgba = kf.clear_rgba;

    s.draw_ops.clear();
    s.draw_quads.clear();
    s.draw_texts.clear();
    var tx_stack: i32[16] = [0; 16];
    var ty_stack: i32[16] = [0; 16];
    var alpha_stack: f32[16] = [1.0; 16];
    var sp: i32 = 0;
    for oi in kf.ops.len {
        let op = kf.ops[oi];
        if op.kind == mobile_wire_ctx::OP_LAYER_BEGIN {
            if sp < 15 {
                let next_a: f32 = if op.aux2 > 0 && op.aux2 < 255 {
                    let af: f32 = op.aux2;
                    alpha_stack[sp] * (af / 255.0)
                } else { alpha_stack[sp] };
                sp += 1;
                tx_stack[sp] = tx_stack[sp - 1];
                ty_stack[sp] = ty_stack[sp - 1];
                alpha_stack[sp] = next_a;
            }
            continue;
        }
        if op.kind == mobile_wire_ctx::OP_LAYER_END {
            if sp > 0 { sp -= 1; }
            continue;
        }
        if op.kind == mobile_wire_ctx::OP_LAYER_DELTA {
            tx_stack[sp] = tx_stack[sp] + op.x;
            ty_stack[sp] = ty_stack[sp] + op.y;
            continue;
        }
        let ox_t = tx_stack[sp];
        let oy_t = ty_stack[sp];
        let lay_a = alpha_stack[sp];
        if (op.kind == mobile_wire_ctx::OP_QUAD || op.kind == mobile_wire_ctx::OP_SHADOW || op.kind == mobile_wire_ctx::OP_BACKDROP_BLUR || op.kind == mobile_wire_ctx::OP_IMAGE) && s.draw_quads.len < 1024 && s.draw_ops.len < 2048 {
            let qi = s.draw_quads.len as! i32;
            let xf: f32 = op.x + ox_t; let yf: f32 = op.y + oy_t; let wf: f32 = op.w; let hf: f32 = op.h;
            let rf: f32 = op.radius; let bwf: f32 = op.aux;
            let is_img = op.kind == mobile_wire_ctx::OP_IMAGE;
            s.draw_quads.push(MobileDrawQuad {
                x: xf, y: yf, w: wf, h: hf, radius: rf,
                fill_r: if is_img && op.fill_rgba == 0 { 56 } else { unpack_rgba_r(op.fill_rgba) },
                fill_g: if is_img && op.fill_rgba == 0 { 72 } else { unpack_rgba_g(op.fill_rgba) },
                fill_b: if is_img && op.fill_rgba == 0 { 96 } else { unpack_rgba_b(op.fill_rgba) },
                fill_a: (if is_img && op.fill_rgba == 0 { 1.0 } else { unpack_rgba_a(op.fill_rgba) }) * lay_a,
                border_w: if op.kind == mobile_wire_ctx::OP_QUAD { bwf } else if is_img { 1.0 } else { 0.0 },
                border_r: unpack_rgba_r(op.border_rgba),
                border_g: unpack_rgba_g(op.border_rgba),
                border_b: unpack_rgba_b(op.border_rgba),
                border_a: unpack_rgba_a(op.border_rgba) * lay_a,
            });
            s.draw_ops.push(MobileDrawRef { kind: 0, idx: qi });
        } else if op.kind == mobile_wire_ctx::OP_VEC_LINE && s.draw_quads.len < 1024 && s.draw_ops.len < 2048 {
            let qi = s.draw_quads.len as! i32;
            let x1f: f32 = op.x + ox_t; let y1f: f32 = op.y + oy_t; let x2f: f32 = op.w + ox_t; let y2f: f32 = op.h + oy_t;
            let aux_f: f32 = op.aux;
            let swf: f32 = if op.aux > 0 { aux_f / 10.0 } else { 1.0 };
            let rx = if x1f < x2f { x1f } else { x2f };
            let ry = if y1f < y2f { y1f } else { y2f };
            let rw = if x2f > x1f { x2f - x1f } else { x1f - x2f };
            let rh = if y2f > y1f { y2f - y1f } else { y1f - y2f };
            s.draw_quads.push(MobileDrawQuad {
                x: rx, y: ry,
                w: if rw < swf { swf } else { rw },
                h: if rh < swf { swf } else { rh },
                radius: 0.0,
                fill_r: unpack_rgba_r(op.fill_rgba),
                fill_g: unpack_rgba_g(op.fill_rgba),
                fill_b: unpack_rgba_b(op.fill_rgba),
                fill_a: unpack_rgba_a(op.fill_rgba) * lay_a,
            });
            s.draw_ops.push(MobileDrawRef { kind: 0, idx: qi });
        } else if op.kind == mobile_wire_ctx::OP_TEXT && s.draw_texts.len < 1024 && s.draw_ops.len < 2048 {
            let toff: i64 = op.text_off;
            let tlen: i64 = op.text_len;
            if toff >= 0 && tlen > 0 && toff + tlen <= kf.text_pool.len {
                let ti = s.draw_texts.len as! i32;
                let xf: f32 = op.x + ox_t; let yf: f32 = op.y + oy_t; let mwf: f32 = op.w;
                let aux_f: f32 = op.aux;
                let szf: f32 = if op.aux > 0 { aux_f / 10.0 } else { 12.0 };
                let wt_raw: i32 = op.aux2 & 1023;
                let wt: i64 = if wt_raw >= 700 { 700 } else if wt_raw >= 600 { 600 } else { 400 };
                let al: i32 = (op.aux2 >> 10) & 3;
                s.draw_texts.push(MobileDrawText {
                    x: xf, y: yf, max_w: mwf, size: szf, line_h: szf * 1.4,
                    weight: wt, align: al,
                    r: unpack_rgba_r(op.fill_rgba),
                    g: unpack_rgba_g(op.fill_rgba),
                    b: unpack_rgba_b(op.fill_rgba),
                    text: kboot_ddd::clip(kf.text_pool[toff..toff + tlen], 127),
                });
                s.draw_ops.push(MobileDrawRef { kind: 1, idx: ti });
            }
        }
    }

    s.semantics.clear();
    for si in kf.sems.len {
        if s.semantics.len >= 128 { break; }
        let sm = kf.sems[si];
        let ioff: i64 = sm.id_off; let ilen: i64 = sm.id_len;
        let loff: i64 = sm.lbl_off; let llen: i64 = sm.lbl_len;
        let id_s = if ioff >= 0 && ilen > 0 && ioff + ilen <= kf.text_pool.len { kf.text_pool[ioff..ioff + ilen] } else { "kmob" };
        let lbl_s = if loff >= 0 && llen > 0 && loff + llen <= kf.text_pool.len { kf.text_pool[loff..loff + llen] } else { "" };
        s.semantics.push(MobileSemanticItem {
            id: kboot_ddd::clip(id_s, 47),
            role: kboot_ddd::clip(mobile_wire_ctx::role_name_for_id(sm.role_id), 23),
            label: kboot_ddd::clip(lbl_s, 63),
            x: sm.x, y: sm.y, w: sm.w, h: sm.h,
        });
    }

    s.last_draw_ops = kf.ops.len as! i32;
    s.last_node_count = kf.sems.len as! i32;
    s.counter = kf.counter;
    s.keyboard_open = kf.wants_keyboard;
    s.last_build_error = "";
    s.app_state = mobile_device_ctx::APP_RUNNING;
    return true;
}

fn hsla_to_kgpui_color(c: kgpui::Hsla) -> kgpui::Color {
    let px = kui_ui::to_u8_rgba(c);
    return kgpui::Color { r: px[0], g: px[1], b: px[2] };
}

fn hsla_alpha(c: kgpui::Hsla, extra: f32) -> f32 {
    var a = c.a * extra;
    if a < 0.0 { a = 0.0; }
    if a > 1.0 { a = 1.0; }
    return a;
}

fn build_kui_mobile_tree(ui: kui_ui::Ui&, s: const MobileAppSession&, w: f32, h: f32) -> kui_ui::El {
    let dark = s.dark_mode;
    // KStack / Zeron Achromatic Neutral Zinc Palette inside the KUI Mobile App
    let bg = if dark { kgpui::hsla(0.0, 0.0, 0.07, 1.0) } else { kgpui::hsla(240.0 / 360.0, 0.06, 0.97, 1.0) };
    let card = if dark { kgpui::hsla(0.0, 0.0, 0.11, 1.0) } else { kgpui::hsla(0.0, 0.0, 1.0, 1.0) };
    let card_hi = if dark { kgpui::hsla(0.0, 0.0, 0.15, 1.0) } else { kgpui::hsla(240.0 / 360.0, 0.05, 0.95, 1.0) };
    let border = if dark { kgpui::hsla(0.0, 0.0, 0.18, 1.0) } else { kgpui::hsla(240.0 / 360.0, 0.06, 0.89, 1.0) };
    let fg = if dark { kgpui::hsla(0.0, 0.0, 0.96, 1.0) } else { kgpui::hsla(240.0 / 360.0, 0.10, 0.10, 1.0) };
    let muted = if dark { kgpui::hsla(0.0, 0.0, 0.64, 1.0) } else { kgpui::hsla(240.0 / 360.0, 0.05, 0.44, 1.0) };
    let accent = if dark { kgpui::hsla(0.0, 0.0, 0.96, 1.0) } else { kgpui::hsla(240.0 / 360.0, 0.10, 0.10, 1.0) };
    let ok = kgpui::hsla(142.0 / 360.0, 0.62, 0.45, 1.0);
    let purple = kgpui::hsla(240.0 / 360.0, 0.05, if dark { 0.82 } else { 0.28 }, 1.0);
    let white = kgpui::hsla(0.0, 0.0, 1.0, 1.0);

    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let safe_t: f32 = if s.orientation == mobile_device_ctx::ORIENT_PORTRAIT { prof.safe_top } else { 14.0 };
    let safe_b: f32 = if s.orientation == mobile_device_ctx::ORIENT_PORTRAIT { prof.safe_bottom } else { 12.0 };
    let kb_h: f32 = if s.keyboard_open {
        mobile_device_ctx::clamp_keyboard_height(s.keyboard_height, h as! i32)
    } else {
        0.0
    };

    // Real KUI interactive buttons mounted inside the mobile screen
    let btn_inc, _ = kui::button("mobile.btn.inc").primary().label(str("+ Increment (", s.counter, ")")[..]).render(ui);
    let btn_reload, _ = kui::button("mobile.btn.reload").secondary().label(str("Hot Reload #", s.reload_gen)[..]).render(ui);

    // Top Navigation Bar
    let nav_bar = kui_ui::div(ui)
        .id("mobile.navbar").w_full().h(46.0).px_pad(16.0).flex_row().items_center().justify_between()
        .border_b_1().border_color(border)
        .child(kui_ui::text_el(ui, s.app_name[..]).text_size(16.0).font_semibold().text_color(fg))
        .child(
            kui_ui::div(ui).px_pad(10.0).py_pad(3.0).rounded(10.0).bg(card_hi)
                .child(kui_ui::text_el(ui, str("KUI #", s.reload_gen)[..]).text_size(10.5).font_semibold().text_color(accent))
        );

    // Deep Link & Search pill
    let search_lbl = if s.search_text.len > 0 { s.search_text[..] } else { s.deep_link[..] };
    let search_bar = kui_ui::div(ui)
        .id("mobile.search").role(kgpui::Role.TextInput).aria_label("Search or Deep Link")
        .w_full().h(36.0).px_pad(14.0).rounded(10.0).bg(card).border_1().border_color(border)
        .flex_row().items_center().justify_between()
        .child(kui_ui::text_el(ui, search_lbl).text_size(12.0).text_color(muted))
        .child(kui_ui::text_el(ui, if s.keyboard_open { "IME ON" } else { "Search" }).text_size(10.5).font_semibold().text_color(accent));

    // Main Content Area varies by active tab (0=Feed, 1=Components, 2=Settings)
    let is_land = s.orientation == mobile_device_ctx::ORIENT_LANDSCAPE;
    var body = kui_ui::div(ui).id("mobile.body").flex_1().w_full().px_pad(14.0).py_pad(if is_land { 6.0 } else { 10.0 }).flex_col().gap(if is_land { 7.0 } else { 8.0 }).overflow_hidden();

    let compact_landscape = is_land && s.keyboard_open;
    if s.active_tab == 0 {
        let zoom_pct = s.pinch_scale_milli / 10;
        let hero_h: f32 = if compact_landscape { 84.0 } else if is_land { 94.0 } else if zoom_pct > 115 { 114.0 } else if zoom_pct < 85 { 84.0 } else { 98.0 };
        let hero = kui_ui::div(ui)
            .id("mobile.hero").role(kgpui::Role.Region).aria_label("Hero Card")
            .w_full().h(hero_h).p(if is_land { 10.0 } else { 12.0 }).rounded(14.0).bg(card_hi).border_1().border_color(accent)
            .flex_col().justify_between()
            .child(
                kui_ui::div(ui).flex_row().items_center().justify_between().w_full()
                    .child(kui_ui::text_el(ui, "KUI + KGPUI Native Mobile").text_size(13.5).font_semibold().text_color(fg))
                    .child(kui_ui::text_el(ui, str(zoom_pct, "%")[..]).text_size(11.0).font_semibold().text_color(accent))
            )
            .child(kui_ui::text_el(ui, str("Device: ", prof.name[..], " (", prof.os_label[..], ")")[..]).text_size(11.0).text_color(muted))
            .child(kui_ui::text_el(ui, str("Gesture: ", s.last_gesture[..], "  |  Scroll: ", s.scroll_y, "pt")[..]).text_size(10.5).text_color(ok));

        if compact_landscape {
            body = body.child(search_bar).child(hero);
        } else {
            let kpi_row = kui_ui::div(ui).w_full().flex_row().gap(8.0)
                .child(
                    kui_ui::div(ui).id("mobile.kpi.counter").flex_1().p(if is_land { 8.0 } else { 10.0 }).rounded(12.0).bg(card).border_1().border_color(border).flex_col().gap(3.0)
                        .child(kui_ui::text_el(ui, "Tap Counter").text_size(10.5).text_color(muted))
                        .child(kui_ui::text_el(ui, str(s.counter)[..]).text_size(if is_land { 18.0 } else { 20.0 }).font_semibold().text_color(fg))
                )
                .child(
                    kui_ui::div(ui).id("mobile.kpi.gen").flex_1().p(if is_land { 8.0 } else { 10.0 }).rounded(12.0).bg(card).border_1().border_color(border).flex_col().gap(3.0)
                        .child(kui_ui::text_el(ui, "Reload Gen").text_size(10.5).text_color(muted))
                        .child(kui_ui::text_el(ui, str("#", s.reload_gen)[..]).text_size(if is_land { 18.0 } else { 20.0 }).font_semibold().text_color(purple))
                );

            let act_row = kui_ui::div(ui).w_full().flex_row().gap(8.0).items_center()
                .child(btn_inc)
                .child(btn_reload);

            if is_land {
                body = body.child(search_bar).child(hero).child(kpi_row).child(act_row);
            } else {
                let feed_card = kui_ui::div(ui)
                    .id("mobile.feed.card1").w_full().p(12.0).rounded(12.0).bg(card).border_1().border_color(border).flex_col().gap(5.0)
                    .child(kui_ui::text_el(ui, "Deterministic Agent Loop").text_size(13.0).font_semibold().text_color(fg))
                    .child(kui_ui::text_el(ui, "MCP 5 primitives + kgpui::Touches + Hot Reload").text_size(11.0).text_color(muted));

                let gpu_card = kui_ui::div(ui)
                    .id("mobile.feed.card2").w_full().p(12.0).rounded(12.0).bg(card).border_1().border_color(border).flex_col().gap(6.0)
                    .child(
                        kui_ui::div(ui).w_full().flex_row().items_center().justify_between()
                            .child(kui_ui::text_el(ui, "Pure-K GPU Pipeline").text_size(12.5).font_semibold().text_color(fg))
                            .child(kui_ui::div(ui).px_pad(9.0).py_pad(2.0).rounded(6.0).bg(card_hi).child(kui_ui::text_el(ui, "120Hz Metal").text_size(10.0).font_semibold().text_color(ok)))
                    )
                    .child(kui_ui::text_el(ui, "Zero WebView · Native SDF Quads · KUI 0.2.0").text_size(11.0).text_color(muted));

                let sync_card = kui_ui::div(ui)
                    .id("mobile.feed.card3").w_full().p(12.0).rounded(12.0).bg(card).border_1().border_color(border).flex_col().gap(6.0)
                    .child(
                        kui_ui::div(ui).w_full().flex_row().items_center().justify_between()
                            .child(kui_ui::text_el(ui, "Live Semantics Probe").text_size(12.5).font_semibold().text_color(fg))
                            .child(kui_ui::div(ui).px_pad(9.0).py_pad(2.0).rounded(6.0).bg(card_hi).child(kui_ui::text_el(ui, "Synced").text_size(10.0).font_semibold().text_color(accent)))
                    )
                    .child(kui_ui::text_el(ui, "Tap, swipe & pinch streamed to KAct Inspector").text_size(11.0).text_color(muted));

                body = body.child(search_bar).child(hero).child(kpi_row).child(act_row).child(feed_card).child(gpu_card).child(sync_card);
            }
        }
    } else if s.active_tab == 1 {
        let comp_card = kui_ui::div(ui)
            .id("mobile.comp.gallery").w_full().p(14.0).rounded(14.0).bg(card).border_1().border_color(border).flex_col().gap(10.0)
            .child(kui_ui::text_el(ui, "KUI Primitives (Zero WebView)").text_size(14.0).font_semibold().text_color(fg))
            .child(kui_ui::text_el(ui, "Native Metal/Vulkan SDF Quads + TrueType Glyphs").text_size(11.5).text_color(muted))
            .child(btn_inc)
            .child(btn_reload);
        let badge_row = kui_ui::div(ui).w_full().flex_row().gap(8.0)
            .child(kui_ui::div(ui).px_pad(10.0).py_pad(5.0).rounded(12.0).bg(accent).child(kui_ui::text_el(ui, "iOS 18").text_size(11.0).font_semibold().text_color(white)))
            .child(kui_ui::div(ui).px_pad(10.0).py_pad(5.0).rounded(12.0).bg(ok).child(kui_ui::text_el(ui, "Android 15").text_size(11.0).font_semibold().text_color(white)))
            .child(kui_ui::div(ui).px_pad(10.0).py_pad(5.0).rounded(12.0).bg(purple).child(kui_ui::text_el(ui, "KUI 0.2").text_size(11.0).font_semibold().text_color(white)));
        body = body.child(search_bar).child(comp_card).child(badge_row);
    } else {
        let set_card = kui_ui::div(ui)
            .id("mobile.settings.card").w_full().p(14.0).rounded(14.0).bg(card).border_1().border_color(border).flex_col().gap(10.0)
            .child(kui_ui::text_el(ui, "Mobile Runtime Settings").text_size(14.0).font_semibold().text_color(fg))
            .child(kui_ui::text_el(ui, str("Bundle ID: ", s.bundle_id[..])[..]).text_size(11.5).text_color(muted))
            .child(kui_ui::text_el(ui, str("Push Alerts: ", if s.notify_enabled { "Enabled" } else { "Muted" })[..]).text_size(12.0).text_color(ok))
            .child(kui_ui::text_el(ui, str("Haptics: ", if s.haptics_enabled { "Enabled" } else { "Off" })[..]).text_size(12.0).text_color(fg))
            .child(kui_ui::text_el(ui, str("Theme: ", if s.dark_mode { "Dark" } else { "Light" })[..]).text_size(12.0).text_color(accent));
        body = body.child(set_card).child(btn_reload);
    }

    // Bottom Native Tab Bar (3 tabs: Feed | Kit | Settings)
    let tab_labels: const u8[:][3] = ["Feed", "KUI Kit", "Settings"];
    let tab_ids: const u8[:][3] = ["mobile.tab.0", "mobile.tab.1", "mobile.tab.2"];
    var tab_bar = kui_ui::div(ui)
        .id("mobile.tabbar").w_full().h(50.0).px_pad(12.0).flex_row().items_center().justify_around()
        .bg(card).border_t_1().border_color(border);
    for ti in 3 {
        let active = s.active_tab == (ti as i32);
        let pill = kui_ui::div(ui)
            .id(tab_ids[ti]).role(kgpui::Role.Tab).aria_label(tab_labels[ti])
            .px_pad(14.0).py_pad(6.0).rounded(10.0)
            .bg(if active { card_hi } else { card })
            .child(kui_ui::text_el(ui, tab_labels[ti]).text_size(11.5).font_semibold().text_color(if active { accent } else { muted }));
        tab_bar = tab_bar.child(pill);
    }

    // Assemble complete mobile screen with real Safe-Area top/bottom insets and real QWERTY Soft Keyboard overlay
    var root = kui_ui::div(ui)
        .id("mobile.root").size_full().flex_col().bg(bg).overflow_hidden()
        .child(
            // Status bar / Safe Area Top
            kui_ui::div(ui).id("mobile.statusbar").w_full().h(safe_t).px_pad(24.0).flex_row().items_center().justify_between()
                .child(kui_ui::text_el(ui, "9:41").text_size(12.0).font_semibold().text_color(fg))
                .child(kui_ui::text_el(ui, "5G  100%").text_size(11.0).text_color(muted))
        )
        .child(nav_bar)
        .child(body);

    // Hide bottom tab bar when soft keyboard is open (matching native iOS/Android IME behavior)
    if kb_h <= 0.0 {
        root = root.child(tab_bar);
    }

    if kb_h > 0.0 {
        let key_bg = if dark { kgpui::hsla(220.0 / 360.0, 0.10, 0.22, 1.0) } else { kgpui::hsla(0.0, 0.0, 1.0, 1.0) };
        let kb_bg = if dark { kgpui::hsla(220.0 / 360.0, 0.12, 0.12, 1.0) } else { kgpui::hsla(220.0 / 360.0, 0.14, 0.88, 1.0) };
        let krow1_keys: const u8[:][10] = ["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"];
        let krow2_keys: const u8[:][9] = ["A", "S", "D", "F", "G", "H", "J", "K", "L"];
        let krow3_keys: const u8[:][9] = ["^", "Z", "X", "C", "V", "B", "N", "M", "<"];
        let key_h: f32 = if kb_h < 180.0 { 28.0 } else { 36.0 };

        var kr1 = kui_ui::div(ui).w_full().flex_row().gap(5.0).justify_center();
        for ki in 10 {
            kr1 = kr1.child(
                kui_ui::div(ui).flex_1().h(key_h).rounded(6.0).bg(key_bg).flex_row().items_center().justify_center()
                    .child(kui_ui::text_el(ui, krow1_keys[ki]).text_size(12.5).font_semibold().text_color(fg))
            );
        }
        var kr2 = kui_ui::div(ui).w_full().px_pad(16.0).flex_row().gap(5.0).justify_center();
        for ki in 9 {
            kr2 = kr2.child(
                kui_ui::div(ui).flex_1().h(key_h).rounded(6.0).bg(key_bg).flex_row().items_center().justify_center()
                    .child(kui_ui::text_el(ui, krow2_keys[ki]).text_size(12.5).font_semibold().text_color(fg))
            );
        }
        var kr3 = kui_ui::div(ui).w_full().px_pad(6.0).flex_row().gap(5.0).justify_center();
        for ki in 9 {
            kr3 = kr3.child(
                kui_ui::div(ui).flex_1().h(key_h).rounded(6.0).bg(key_bg).flex_row().items_center().justify_center()
                    .child(kui_ui::text_el(ui, krow3_keys[ki]).text_size(12.0).font_semibold().text_color(fg))
            );
        }
        let kr4 = kui_ui::div(ui).w_full().flex_row().gap(6.0).justify_center()
            .child(kui_ui::div(ui).w(68.0).h(key_h).rounded(6.0).bg(card).flex_row().items_center().justify_center().child(kui_ui::text_el(ui, "123").text_size(11.5).text_color(muted)))
            .child(kui_ui::div(ui).flex_1().h(key_h).rounded(6.0).bg(key_bg).flex_row().items_center().justify_center().child(kui_ui::text_el(ui, "space").text_size(11.5).text_color(muted)))
            .child(kui_ui::div(ui).w(82.0).h(key_h).rounded(6.0).bg(accent).flex_row().items_center().justify_center().child(kui_ui::text_el(ui, "Done").text_size(11.5).font_semibold().text_color(white)));

        let kb = kui_ui::div(ui)
            .id("mobile.keyboard").role(kgpui::Role.Region).aria_label("Soft Keyboard")
            .w_full().h(kb_h).p(8.0).bg(kb_bg).border_t_1().border_color(border)
            .flex_col().justify_center().gap(6.0)
            .child(kr1).child(kr2).child(kr3).child(kr4);
        root = root.child(kb);
    }

    if safe_b > 0.0 {
        root = root.child(
            kui_ui::div(ui).w_full().h(safe_b).flex_row().items_center().justify_center()
                .child(kui_ui::div(ui).w(120.0).h(4.0).rounded(2.0).bg(muted))
        );
    }
    return root;
}

// Execute a real KUI + KGPUI layout & DrawList frame and extract live semantic nodes!
fn refresh_kui_frame(s: MobileAppSession&) {
    if s.live_user_mode && s.live_frame_bytes.len >= mobile_wire_ctx::KMOB_HEADER_BYTES {
        var tmp_bytes: u8[>..] = [];
        for bi in s.live_frame_bytes.len { tmp_bytes.push(s.live_frame_bytes[bi]); }
        if apply_kmob_frame_to_session(s, tmp_bytes[..]) {
            return;
        }
    }
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw: f32 = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh: f32 = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    let sc: f32 = prof.scale_x;

    var ui = kui_ui::Ui { .. };
    var dl = kui_ui::DrawList { .. };
    kui::init(ui);
    kui::set_mode(kui::theme_global_mut(), if s.dark_mode { kui::ThemeMode.Dark } else { kui::ThemeMode.Light });
    kui::sync_theme_to_ui(ui);

    ui.begin_frame(vw, vh, sc);
    let root = build_kui_mobile_tree(ui, s, vw, vh);
    kui_ui::finish_frame(ui, dl, root.idx);

    s.last_draw_ops = dl.ops.len as! i32;
    s.last_node_count = ui.nodes.len as! i32;

    // Snapshot platform-neutral KUI DrawList commands into self-contained session replay buffers
    s.draw_ops.clear();
    s.draw_quads.clear();
    s.draw_texts.clear();
    for oi in dl.ops.len {
        let op = dl.ops[oi];
        if op.kind == kui_ui::DrawOpKind.Quad && op.index >= 0 && op.index < dl.quads.len && s.draw_quads.len < 160 && s.draw_ops.len < 320 {
            let q = dl.quads[op.index];
            let fc = hsla_to_kgpui_color(q.fill);
            let bc = hsla_to_kgpui_color(q.border_color);
            let qi = s.draw_quads.len as! i32;
            s.draw_quads.push(MobileDrawQuad {
                x: q.rect.origin.x, y: q.rect.origin.y,
                w: q.rect.size.width, h: q.rect.size.height,
                radius: q.corners.top_left,
                fill_r: fc.r, fill_g: fc.g, fill_b: fc.b, fill_a: hsla_alpha(q.fill, q.opacity),
                border_w: q.border_widths.top,
                border_r: bc.r, border_g: bc.g, border_b: bc.b, border_a: hsla_alpha(q.border_color, q.opacity),
            });
            s.draw_ops.push(MobileDrawRef { kind: 0, idx: qi });
        } else if op.kind == kui_ui::DrawOpKind.Text && op.index >= 0 && op.index < dl.texts.len && s.draw_texts.len < 160 && s.draw_ops.len < 320 {
            let tc = dl.texts[op.index];
            let txt = dl.text_slice(tc);
            if txt.len == 0 { continue; }
            let col = hsla_to_kgpui_color(tc.color);
            let wt: i64 = if tc.weight == kui_ui::FontWeight.Bold { 700 } else if tc.weight == kui_ui::FontWeight.SemiBold { 600 } else { 400 };
            let al: i32 = if tc.align == kui_ui::TextAlign.Center { 1 } else if tc.align == kui_ui::TextAlign.Right { 2 } else { 0 };
            let ti = s.draw_texts.len as! i32;
            s.draw_texts.push(MobileDrawText {
                x: tc.x, y: tc.y, max_w: tc.max_width, size: tc.size, line_h: tc.line_height,
                weight: wt, align: al, r: col.r, g: col.g, b: col.b,
                text: kboot_ddd::clip(txt, 127),
            });
            s.draw_ops.push(MobileDrawRef { kind: 1, idx: ti });
        }
    }

    // Extract ONLY meaningful interactive/named semantic nodes (skip unnamed layout containers!)
    s.semantics.clear();
    for i in ui.nodes.len {
        let nd = ui.nodes[i];
        if nd.eid == 0 && nd.aria_len == 0 { continue; }
        if s.semantics.len >= 32 { break; }
        let has_role = nd.style.role == kgpui::Role.Button || nd.style.role == kgpui::Role.Tab ||
                       nd.style.role == kgpui::Role.TextInput || nd.style.role == kgpui::Role.Region;
        if !has_role && nd.aria_len == 0 { continue; }
        let lbl = if nd.aria_len > 0 {
            ui.node_str(nd.aria_offset, nd.aria_len)
        } else if nd.payload == kui_ui::NodePayloadKind.Text && nd.data_len > 0 {
            ui.node_str(nd.data_offset, nd.data_len)
        } else {
            ""
        };
        if lbl.len == 0 { continue; }
        let rname = if nd.style.role == kgpui::Role.Button { "button" }
                    else if nd.style.role == kgpui::Role.Tab { "tab" }
                    else if nd.style.role == kgpui::Role.TextInput { "textbox" }
                    else if nd.style.role == kgpui::Role.Region { "region" }
                    else { "control" };
        let b = ui.bounds_of(nd.eid);
        s.semantics.push(MobileSemanticItem {
            id: kboot_ddd::clip(str("kui#", i)[..], 47),
            role: kboot_ddd::clip(rname, 23),
            label: kboot_ddd::clip(lbl, 63),
            x: b.origin.x as! i32,
            y: b.origin.y as! i32,
            w: b.size.width as! i32,
            h: b.size.height as! i32,
        });
    }
}

fn push_gesture_event(s: MobileAppSession&, kind: const u8[:], x1: i32, y1: i32, x2: i32, y2: i32, scale_milli: i32, detail: const u8[:]) {
    let seq = s.gesture_log.len + 1;
    if s.gesture_log.len >= 32 {
        // Keep bounded ring of recent gestures
        var trimmed: mobile_device_ctx::TouchGestureEvent[>..] = [];
        for i in 1..s.gesture_log.len { trimmed.push(s.gesture_log[i]); }
        s.gesture_log.clear();
        for i in trimmed.len { s.gesture_log.push(trimmed[i]); }
    }
    s.gesture_log.push(mobile_device_ctx::TouchGestureEvent {
        seq: seq,
        kind: kboot_ddd::clip(kind, 15),
        x1: x1, y1: y1, x2: x2, y2: y2,
        scale_milli: scale_milli,
        detail: kboot_ddd::clip(detail, 95),
        ok: true,
    });
    s.last_gesture = kboot_ddd::clip(detail, 63);
}

// Dispatch a REAL `kgpui::Touches` tap gesture into the mobile app session!
fn dispatch_touch_tap(s: MobileAppSession&, raw_x: i32, raw_y: i32) {
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    let x = mobile_device_ctx::clamp_touch_coord(raw_x, vw);
    let y = mobile_device_ctx::clamp_touch_coord(raw_y, vh);

    // Exercise real `kgpui::Touches` touch recognizer (Begin -> End)
    var touches = kgpui::Touches { .. };
    var tree = kgpui::Tree { .. };
    var st = kgpui::State { .. };
    let xf: f32 = x; let yf: f32 = y;
    let _ = touches.touch(tree, st, kgpui::TouchPhase.Begin, kgpui::Contact { 1, 1, xf, yf });
    let _ = touches.touch(tree, st, kgpui::TouchPhase.End, kgpui::Contact { 1, 1, xf, yf });

    s.last_touch_x = x;
    s.last_touch_y = y;

    // Route tap to live KUI mobile controls (tab bar / counter / search bar)
    let tab_y_start = vh - prof.safe_bottom - (if s.keyboard_open { mobile_device_ctx::clamp_keyboard_height(s.keyboard_height, vh) } else { 0 }) - 56;
    if y >= tab_y_start && y <= tab_y_start + 56 {
        let third = vw / 3;
        if x < third { s.active_tab = 0; }
        else if x < third * 2 { s.active_tab = 1; }
        else { s.active_tab = 2; }
        push_gesture_event(s, "tap", x, y, x, y, 1000, str("tap tab#", s.active_tab, " (", x, ",", y, ")")[..]);
    } else if y < prof.safe_top + 96 {
        s.keyboard_open = !s.keyboard_open;
        push_gesture_event(s, "tap", x, y, x, y, 1000, str("tap search kb=", if s.keyboard_open { "on" } else { "off" })[..]);
    } else {
        s.counter += 1;
        push_gesture_event(s, "tap", x, y, x, y, 1000, str("tap (", x, ",", y, ") count=", s.counter)[..]);
    }
    refresh_kui_frame(s);
}

// Dispatch a REAL multi-step interpolated `kgpui::Touches` swipe gesture!
fn dispatch_touch_swipe(s: MobileAppSession&, raw_x1: i32, raw_y1: i32, raw_x2: i32, raw_y2: i32, raw_steps: i32) {
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    let x1 = mobile_device_ctx::clamp_touch_coord(raw_x1, vw);
    let y1 = mobile_device_ctx::clamp_touch_coord(raw_y1, vh);
    let x2 = mobile_device_ctx::clamp_touch_coord(raw_x2, vw);
    let y2 = mobile_device_ctx::clamp_touch_coord(raw_y2, vh);
    let steps = mobile_device_ctx::clamp_gesture_steps(raw_steps);

    var touches = kgpui::Touches { .. };
    var tree = kgpui::Tree { .. };
    var st = kgpui::State { .. };
    let x1f: f32 = x1; let y1f: f32 = y1;
    let x2f: f32 = x2; let y2f: f32 = y2;
    let _ = touches.touch(tree, st, kgpui::TouchPhase.Begin, kgpui::Contact { 1, 1, x1f, y1f });
    let sf: f32 = steps;
    for k in 1..steps {
        let kf: f32 = k;
        let t = kf / sf;
        let _ = touches.touch(tree, st, kgpui::TouchPhase.Move, kgpui::Contact { 1, 1, x1f + (x2f - x1f) * t, y1f + (y2f - y1f) * t });
    }
    let _ = touches.touch(tree, st, kgpui::TouchPhase.End, kgpui::Contact { 1, 1, x2f, y2f });

    let dir = mobile_device_ctx::classify_swipe_dir(x2 - x1, y2 - y1, 24);
    if dir == mobile_device_ctx::SWIPE_UP {
        s.scroll_y += 120;
    } else if dir == mobile_device_ctx::SWIPE_DOWN {
        s.scroll_y = if s.scroll_y > 120 { s.scroll_y - 120 } else { 0 };
    } else if dir == mobile_device_ctx::SWIPE_LEFT {
        if s.active_tab < 2 { s.active_tab += 1; }
    } else if dir == mobile_device_ctx::SWIPE_RIGHT {
        if s.active_tab > 0 { s.active_tab -= 1; }
    }
    s.last_touch_x = x2;
    s.last_touch_y = y2;
    push_gesture_event(s, "swipe", x1, y1, x2, y2, 1000, str("swipe ", mobile_device_ctx::swipe_dir_name(dir), " (", steps, " steps)")[..]);
    refresh_kui_frame(s);
}

// Dispatch a REAL 2-finger `kgpui::Touches` pinch gesture!
fn dispatch_touch_pinch(s: MobileAppSession&, raw_cx: i32, raw_cy: i32, raw_scale_milli: i32) {
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    let cx = mobile_device_ctx::clamp_touch_coord(raw_cx, vw);
    let cy = mobile_device_ctx::clamp_touch_coord(raw_cy, vh);
    let sc = mobile_device_ctx::clamp_pinch_scale(raw_scale_milli);

    var touches = kgpui::Touches { .. };
    var tree = kgpui::Tree { .. };
    var st = kgpui::State { .. };
    let cxf: f32 = cx; let cyf: f32 = cy;
    let scf: f32 = sc;
    let spread = 40.0 * (scf / 1000.0);
    let _ = touches.touch(tree, st, kgpui::TouchPhase.Begin, kgpui::Contact { 1, 10, cxf - 40.0, cyf });
    let _ = touches.touch(tree, st, kgpui::TouchPhase.Begin, kgpui::Contact { 1, 11, cxf + 40.0, cyf });
    let _ = touches.touch(tree, st, kgpui::TouchPhase.Move, kgpui::Contact { 1, 10, cxf - spread, cyf });
    let _ = touches.touch(tree, st, kgpui::TouchPhase.Move, kgpui::Contact { 1, 11, cxf + spread, cyf });
    let _ = touches.touch(tree, st, kgpui::TouchPhase.End, kgpui::Contact { 1, 10, cxf - spread, cyf });
    let _ = touches.touch(tree, st, kgpui::TouchPhase.End, kgpui::Contact { 1, 11, cxf + spread, cyf });

    s.pinch_scale_milli = sc;
    s.last_touch_x = cx;
    s.last_touch_y = cy;
    push_gesture_event(s, "pinch", cx, cy, cx, cy, sc, str("pinch ", sc / 10, "% @ (", cx, ",", cy, ")")[..]);
    refresh_kui_frame(s);
}

fn dispatch_hot_reload(s: MobileAppSession&) {
    if mobile_device_ctx::can_app_transition(s.app_state, mobile_device_ctx::APP_RELOADING) {
        s.app_state = mobile_device_ctx::APP_RELOADING;
    }
    s.reload_gen = mobile_device_ctx::next_reload_gen(s.reload_gen);
    s.app_state = mobile_device_ctx::APP_RUNNING;
    push_gesture_event(s, "reload", 0, 0, 0, 0, 1000, str("hot reload gen #", s.reload_gen, " (state preserved)")[..]);
    refresh_kui_frame(s);
}

// Paint the live `kui_ui::DrawList` directly onto a `kgpui::Scene` inside the Mobile Studio device bezel!
fn paint_kui_device_canvas(scene: kgpui::Scene&, mask: kgpui::Rect, box: kgpui::Rect, s: const MobileAppSession&) {
    if box.w <= 16.0 || box.h <= 16.0 { return; }
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw: f32 = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh: f32 = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    if vw <= 0.0 || vh <= 0.0 { return; }

    // Fit device bezel cleanly inside `box` with generous vertical breathing room
    let bezel_pad: f32 = 11.0;
    let avail_w = box.w - bezel_pad * 2.0 - 32.0;
    let avail_h = box.h - bezel_pad * 2.0 - 36.0;
    if avail_w <= 20.0 || avail_h <= 20.0 { return; }
    let sx = avail_w / vw;
    let sy = avail_h / vh;
    let scale = if sx < sy { sx } else { sy };
    let sw = vw * scale;
    let sh = vh * scale;
    let ox = box.x + (box.w - sw) / 2.0;
    let oy = box.y + (box.h - sh) / 2.0;

    // Subtle concentric elevation shadow tuned for both Obsidian Dark and Studio Light canvases
    let cr: f32 = prof.corner_radius * scale;
    let outer_r: f32 = cr + bezel_pad;
    let a1: f32 = if s.dark_mode { 0.22 } else { 0.06 };
    let a2: f32 = if s.dark_mode { 0.34 } else { 0.10 };
    let sh1 = kgpui::Rect { ox - bezel_pad - 5.0, oy - bezel_pad + 6.0, sw + bezel_pad * 2.0 + 10.0, sh + bezel_pad * 2.0 + 6.0 };
    scene.draw(mask, sh1, kgpui::rgb(0x000000).ink, kgpui::Paint.Fill { outer_r + 5.0 }, a1);
    let sh2 = kgpui::Rect { ox - bezel_pad - 2.0, oy - bezel_pad + 3.0, sw + bezel_pad * 2.0 + 4.0, sh + bezel_pad * 2.0 + 3.0 };
    scene.draw(mask, sh2, kgpui::rgb(0x000000).ink, kgpui::Paint.Fill { outer_r + 2.0 }, a2);

    // Hardware side buttons (volume left + power right)
    if s.orientation == mobile_device_ctx::ORIENT_PORTRAIT {
        let btn_col = if s.dark_mode { kgpui::rgb(0x525866).ink } else { kgpui::rgb(0x8a92a4).ink };
        let pwr = kgpui::Rect { ox + sw + bezel_pad, oy + sh * 0.26, 3.0, 46.0 * scale };
        let vol1 = kgpui::Rect { ox - bezel_pad - 3.0, oy + sh * 0.20, 3.0, 30.0 * scale };
        let vol2 = kgpui::Rect { ox - bezel_pad - 3.0, oy + sh * 0.27, 3.0, 30.0 * scale };
        scene.draw(mask, pwr, btn_col, kgpui::Paint.Fill { 1.5 });
        scene.draw(mask, vol1, btn_col, kgpui::Paint.Fill { 1.5 });
        scene.draw(mask, vol2, btn_col, kgpui::Paint.Fill { 1.5 });
    }

    // Outer realistic brushed-titanium device chassis + metallic rim + inner screen hairline
    let bezel_r = kgpui::Rect { ox - bezel_pad, oy - bezel_pad, sw + bezel_pad * 2.0, sh + bezel_pad * 2.0 };
    scene.draw(mask, bezel_r, kgpui::rgb(0x0c0e12).ink, kgpui::Paint.Fill { outer_r });
    scene.draw(mask, bezel_r, if s.dark_mode { kgpui::rgb(0x525866).ink } else { kgpui::rgb(0x949cad).ink }, kgpui::Paint.Stroke { outer_r, 2.0 });
    let inner_rim = kgpui::Rect { ox - 1.5, oy - 1.5, sw + 3.0, sh + 3.0 };
    scene.draw(mask, inner_rim, kgpui::rgb(0x232730).ink, kgpui::Paint.Stroke { cr + 1.5, 1.0 });

    let screen_r = kgpui::Rect { ox, oy, sw, sh };
    paint_screen(scene, mask, screen_r, s, scale, cr);
}

// The device screen is also rendered without the desktop bezel in browser Studio.
fn paint_screen(scene: kgpui::Scene&, mask: kgpui::Rect, screen_r: kgpui::Rect,
                s: const MobileAppSession&, scale: f32, cr: f32) {
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let ox = screen_r.x; let oy = screen_r.y;
    let sw = screen_r.w; let sh = screen_r.h;
    let sclip = kgpui::intersection(mask, screen_r);
    if sclip.w <= 0.0 || sclip.h <= 0.0 { return; }
    let screen_bg = if s.live_user_mode && s.live_clear_rgba != 0 {
        kgpui::Color { r: unpack_rgba_r(s.live_clear_rgba), g: unpack_rgba_g(s.live_clear_rgba), b: unpack_rgba_b(s.live_clear_rgba) }
    } else if s.dark_mode { kgpui::rgb(0x0d1016).ink } else { kgpui::rgb(0xf6f7fa).ink };
    scene.draw(sclip, screen_r, screen_bg, kgpui::Paint.Fill { cr });

    // Replay EVERY real `kui_ui::DrawList` operation (Quads, Borders, Texts) scaled into `screen_r`!
    for oi in s.draw_ops.len {
        let dr = s.draw_ops[oi];
        if dr.kind == 0 && dr.idx >= 0 && dr.idx < s.draw_quads.len {
            let q = s.draw_quads[dr.idx];
            let qr = kgpui::Rect {
                ox + q.x * scale,
                oy + q.y * scale,
                q.w * scale,
                q.h * scale,
            };
            let rad = q.radius * scale;
            if q.fill_a > 0.01 {
                scene.draw(sclip, qr, kgpui::Color { r: q.fill_r, g: q.fill_g, b: q.fill_b }, kgpui::Paint.Fill { rad }, q.fill_a);
            }
            if q.border_w > 0.0 && q.border_a > 0.01 {
                let sw_b = if q.border_w * scale < 1.0 { 1.0 } else { q.border_w * scale };
                scene.draw(sclip, qr, kgpui::Color { r: q.border_r, g: q.border_g, b: q.border_b }, kgpui::Paint.Stroke { rad, sw_b }, q.border_a);
            }
        } else if dr.kind == 1 && dr.idx >= 0 && dr.idx < s.draw_texts.len {
            let tc = s.draw_texts[dr.idx];
            if tc.text.len == 0 { continue; }
            let tx = ox + tc.x * scale;
            let ty = oy + tc.y * scale;
            let orig_w = if tc.max_w > 0.0 { tc.max_w * scale } else { sw - (tc.x * scale) };
            // Crisp proportional SF Pro scaling inside KUI layout boxes
            let fsz = tc.size * scale * 0.94;
            let eff_sz = if fsz < 6.8 { 6.8 } else { fsz };
            let tlen_f: f32 = tc.text.len as! i32;
            let est_w = tlen_f * eff_sz * 0.58 + 8.0;
            let safe_w = if est_w > orig_w { est_w } else { orig_w };
            let lh = if tc.line_h > 0.0 { tc.line_h * scale } else { eff_sz * 1.45 };
            let eff_h = if lh > eff_sz + 5.0 { lh } else { eff_sz + 5.0 };
            var adj_x = tx;
            if tc.align == 1 && safe_w > orig_w {
                adj_x = tx - (safe_w - orig_w) / 2.0;
            } else if tc.align == 2 && safe_w > orig_w {
                adj_x = tx - (safe_w - orig_w);
            }
            if adj_x < ox + 4.0 { adj_x = ox + 4.0; }
            let max_rem = ox + sw - adj_x - 8.0 * scale;
            let final_w = if safe_w > max_rem && max_rem > 12.0 { max_rem } else if safe_w > 12.0 { safe_w } else { 12.0 };
            let tr = kgpui::Rect { adj_x, ty, final_w, eff_h };
            let is_left = tc.align == 0;
            let is_right = tc.align == 2;
            scene.label(sclip, tr, kgpui::Color { r: tc.r, g: tc.g, b: tc.b }, tc.text[..], eff_sz, is_left, is_right, false, tc.weight, false);
        }
    }

    // Dynamic Island hardware pill overlay on iPhone 16 Pro (Portrait)
    if prof.has_dynamic_island && s.orientation == mobile_device_ctx::ORIENT_PORTRAIT {
        let iw = 104.0 * scale;
        let ih = 26.0 * scale;
        let island = kgpui::Rect { ox + (sw - iw) / 2.0, oy + 10.0 * scale, iw, ih };
        scene.draw(sclip, island, kgpui::rgb(0x050608).ink, kgpui::Paint.Fill { ih / 2.0 });
    }

    // Live visual touch/gesture indicator ring when a touch was injected!
    if s.last_touch_x >= 0 && s.last_touch_y >= 0 {
        let tx_f: f32 = s.last_touch_x;
        let ty_f: f32 = s.last_touch_y;
        let dot_r = 14.0 * scale;
        let ring = kgpui::Rect { ox + tx_f * scale - dot_r, oy + ty_f * scale - dot_r, dot_r * 2.0, dot_r * 2.0 };
        scene.draw(sclip, ring, kgpui::rgb(0x3b82f6).ink, kgpui::Paint.Fill { dot_r }, 0.28);
        scene.draw(sclip, ring, kgpui::rgb(0x60a5fa).ink, kgpui::Paint.Stroke { dot_r, 1.5 }, 0.9);
    }

    // Native Pure-K Compile Error Overlay Card (preserves last-good rendered frame underneath!)
    if s.app_state == mobile_device_ctx::APP_ERROR && s.last_build_error.len > 0 {
        let card_pad = 12.0 * scale;
        let card_h = 112.0 * scale;
        let card_r = kgpui::Rect { ox + card_pad, oy + sh - card_h - 24.0 * scale, sw - card_pad * 2.0, card_h };
        scene.draw(sclip, card_r, kgpui::rgb(0x2a0f12).ink, kgpui::Paint.Fill { 12.0 * scale }, 0.95);
        scene.draw(sclip, card_r, kgpui::rgb(0xef4444).ink, kgpui::Paint.Stroke { 12.0 * scale, 1.5 }, 1.0);
        let hdr_r = kgpui::Rect { card_r.x + 12.0 * scale, card_r.y + 10.0 * scale, card_r.w - 24.0 * scale, 20.0 * scale };
        let hdr_sz = if 11.5 * scale < 9.5 { 9.5 } else { 11.5 * scale };
        scene.label(sclip, hdr_r, kgpui::rgb(0xfca5a5).ink, str("Build Error — Preserving Gen #", s.reload_gen)[..], hdr_sz, true, false, false, 700, false);
        let msg_r = kgpui::Rect { card_r.x + 12.0 * scale, card_r.y + 34.0 * scale, card_r.w - 24.0 * scale, 64.0 * scale };
        let msg_sz = if 10.0 * scale < 8.5 { 8.5 } else { 10.0 * scale };
        let clipped_err = kboot_ddd::clip(s.last_build_error[..], 92);
        scene.label(sclip, msg_r, kgpui::rgb(0xfee2e2).ink, clipped_err[..], msg_sz, true, false, false, 400, false);
    }
}
