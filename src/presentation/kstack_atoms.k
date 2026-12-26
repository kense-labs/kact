// Presentation Layer: Shared KStack / @kense/ui Zeron Palette & Reusable Pure-K KGPUI Atoms.

namespace kstack_atoms;

import std;
import kgpui;

const CANVAS_DIFF_GUTTER: i64 = 101;
const CANVAS_DIFF_MINIMAP: i64 = 102;
const CANVAS_MOBILE_SCREEN: i64 = 103;
const CANVAS_DEV_DAG: i64 = 104;
const CANVAS_BUILD_DAG: i64 = 105;
const CANVAS_GIT_GRAPH: i64 = 106;
const CANVAS_CHECK: i64 = 107;
const CANVAS_CHEVRON_DOWN: i64 = 108;
const CANVAS_WARN_ICON: i64 = 109;
const CANVAS_ICON_BASE: i64 = 200; // 200..214 views, 220..227 chrome icons

struct Palette {
    dark: bool,
    bg_shell: kgpui::Rgba,
    bg_sheet: kgpui::Rgba,
    bg_base: kgpui::Rgba,
    bg_surface: kgpui::Rgba,
    bg_raised: kgpui::Rgba,
    bg_active: kgpui::Rgba,
    bg_editor: kgpui::Rgba,
    border: kgpui::Rgba,
    fg_default: kgpui::Color,
    fg_muted: kgpui::Color,
    fg_subtle: kgpui::Color,
    brand: kgpui::Rgba,
    brand_fg: kgpui::Color,
    ok_bg: kgpui::Rgba,
    ok_fg: kgpui::Color,
    err_bg: kgpui::Rgba,
    err_fg: kgpui::Color,
    warn_bg: kgpui::Rgba,
    warn_fg: kgpui::Color,
    add_bg: kgpui::Rgba,
    add_edge: kgpui::Rgba,
    mod_bg: kgpui::Rgba,
    mod_inline: kgpui::Rgba,
    mod_edge: kgpui::Rgba,
    del_bg: kgpui::Rgba,
    del_edge: kgpui::Rgba,
    hunk_bg: kgpui::Rgba,
    syn_kw: kgpui::Color,
    syn_type: kgpui::Color,
    syn_str: kgpui::Color,
    syn_num: kgpui::Color,
    syn_cmt: kgpui::Color,
    syn_code: kgpui::Color,
    tree_sel: kgpui::Rgba,
    chk_bg: kgpui::Rgba,
    badge_m: kgpui::Color,
    badge_u: kgpui::Color,
}

fn palette_for(dark: bool) -> Palette {
    if dark {
        return Palette {
            dark: true,
            bg_shell: kgpui::rgb(0x111111),
            bg_sheet: kgpui::rgb(0x161616),
            bg_base: kgpui::rgb(0x121212),
            bg_surface: kgpui::rgb(0x1b1b1b),
            bg_raised: kgpui::rgb(0x242424),
            bg_active: kgpui::rgb(0x2a2a2a),
            bg_editor: kgpui::rgb(0x141414),
            border: kgpui::rgb(0x2a2a2a),
            fg_default: kgpui::rgb(0xf4f4f5).ink,
            fg_muted: kgpui::rgb(0xa1a1aa).ink,
            fg_subtle: kgpui::rgb(0x71717a).ink,
            brand: kgpui::rgb(0xf4f4f5),
            brand_fg: kgpui::rgb(0x111111).ink,
            ok_bg: kgpui::rgb(0x13261b),
            ok_fg: kgpui::rgb(0x4ade80).ink,
            err_bg: kgpui::rgb(0x2e1518),
            err_fg: kgpui::rgb(0xf87171).ink,
            warn_bg: kgpui::rgb(0x2c2010),
            warn_fg: kgpui::rgb(0xfbbf24).ink,
            add_bg: kgpui::rgb(0x15271d),
            add_edge: kgpui::rgb(0x22c55e),
            mod_bg: kgpui::rgb(0x18253a),
            mod_inline: kgpui::rgb(0x2c4875),
            mod_edge: kgpui::rgb(0x3b82f6),
            del_bg: kgpui::rgb(0x2e171a),
            del_edge: kgpui::rgb(0xdc2626),
            hunk_bg: kgpui::rgb(0x1f1f22),
            syn_kw: kgpui::rgb(0xea9a70).ink,
            syn_type: kgpui::rgb(0x72c2d4).ink,
            syn_str: kgpui::rgb(0x73c987).ink,
            syn_num: kgpui::rgb(0x47c2cf).ink,
            syn_cmt: kgpui::rgb(0x71717a).ink,
            syn_code: kgpui::rgb(0xd4d4d8).ink,
            tree_sel: kgpui::rgb(0x27272a),
            chk_bg: kgpui::rgb(0x3b82f6),
            badge_m: kgpui::rgb(0x60a5fa).ink,
            badge_u: kgpui::rgb(0xf59e0b).ink,
        };
    }
    return Palette {
        dark: false,
        bg_shell: kgpui::rgb(0xf5f5f5),
        bg_sheet: kgpui::rgb(0xffffff),
        bg_base: kgpui::rgb(0xf8f8fa),
        bg_surface: kgpui::rgb(0xffffff),
        bg_raised: kgpui::rgb(0xf4f4f5),
        bg_active: kgpui::rgb(0xeaecef),
        bg_editor: kgpui::rgb(0xffffff),
        border: kgpui::rgb(0xe4e4e7),
        fg_default: kgpui::rgb(0x18181b).ink,
        fg_muted: kgpui::rgb(0x52525b).ink,
        fg_subtle: kgpui::rgb(0x71717a).ink,
        brand: kgpui::rgb(0x18181b),
        brand_fg: kgpui::rgb(0xffffff).ink,
        ok_bg: kgpui::rgb(0xecfdf5),
        ok_fg: kgpui::rgb(0x15803d).ink,
        err_bg: kgpui::rgb(0xfef2f2),
        err_fg: kgpui::rgb(0xdc2626).ink,
        warn_bg: kgpui::rgb(0xfffbeb),
        warn_fg: kgpui::rgb(0xb45309).ink,
        add_bg: kgpui::rgb(0xecfdf5),
        add_edge: kgpui::rgb(0x22c55e),
        mod_bg: kgpui::rgb(0xeff6ff),
        mod_inline: kgpui::rgb(0xbfdbfe),
        mod_edge: kgpui::rgb(0x2563eb),
        del_bg: kgpui::rgb(0xfef2f2),
        del_edge: kgpui::rgb(0xdc2626),
        hunk_bg: kgpui::rgb(0xf4f4f5),
        syn_kw: kgpui::rgb(0x9a3412).ink,
        syn_type: kgpui::rgb(0x0369a1).ink,
        syn_str: kgpui::rgb(0x15803d).ink,
        syn_num: kgpui::rgb(0x0e7490).ink,
        syn_cmt: kgpui::rgb(0x71717a).ink,
        syn_code: kgpui::rgb(0x18181b).ink,
        tree_sel: kgpui::rgb(0xf4f4f5),
        chk_bg: kgpui::rgb(0x18181b),
        badge_m: kgpui::rgb(0x2563eb).ink,
        badge_u: kgpui::rgb(0xb45309).ink,
    };
}

fn tr(en: bool, zh: const u8[:], english: const u8[:]) -> const u8[:] {
    return if en { english } else { zh };
}

fn safe_utf8_clip(s: const u8[:], max_bytes: i64) -> const u8[:] {
    if s.len <= max_bytes { return s; }
    var n = max_bytes;
    while n > 0 && (s[n] & 0xc0) == 0x80 { n -= 1; }
    return s[..n];
}

// Clean UTF-8-safe truncation with "..." ellipsis so strings never hard-cut mid-word.
fn ellipsis_clip(s: const u8[:], max_bytes: i64, out: u8[>..]&) {
    out.clear();
    if s.len <= max_bytes {
        out.append(s);
        return;
    }
    let body_lim = if max_bytes > 3 { max_bytes - 3 } else { max_bytes };
    var n = body_lim;
    while n > 0 && (s[n] & 0xc0) == 0x80 { n -= 1; }
    // Trim trailing spaces/commas before ellipsis
    while n > 1 && (s[n - 1] == ' ' || s[n - 1] == ',') { n -= 1; }
    out.append(s[..n]);
    if max_bytes > 3 { out.append("..."); }
}

fn format_pill_badge(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    if raw.len <= 24 {
        out.append(raw);
        return;
    }
    var commas: i32 = 0;
    for i in raw.len {
        if raw[i] == ',' { commas += 1; }
    }
    if commas >= 2 {
        out.append(str(commas + 1, " targets")[..]);
        return;
    }
    ellipsis_clip(raw, 24, out);
}

// KStack pill switch toggle (high-contrast track + thumb in both Light and Dark themes)
fn render_switch(draft: kgpui::Elements&, parent: i64, key: const u8[:], label: const u8[:],
                 on: bool, act: i64, pal: Palette) {
    let off_track = if pal.dark { kgpui::rgb(0x3f3f46) } else { kgpui::rgb(0xd4d4d8) };
    let off_thumb = if pal.dark { kgpui::rgb(0xe4e4e7) } else { kgpui::rgb(0xffffff) };
    let row = draft.child(
        parent,
        draft.keyed(parent, key).flex_row().items_center().gap(7).on_click(act),
        "",
    );
    let track = draft.child(
        row,
        draft.keyed(row, "tr").w(30).h(16).p(2).rounded(8).flex_row().items_center()
            .justify_between()
            .bg(if on { pal.brand } else { off_track }).flex_none(),
        "",
    );
    if on {
        let _ = draft.child(track, draft.keyed(track, "sp").w(10).h(12), "");
        let _ = draft.child(track, draft.keyed(track, "th").w(12).h(12).rounded(6).bg(kgpui::rgba(pal.brand_fg)), "");
    } else {
        let _ = draft.child(track, draft.keyed(track, "th").w(12).h(12).rounded(6).bg(off_thumb), "");
        let _ = draft.child(track, draft.keyed(track, "sp").w(10).h(12), "");
    }
    let _ = draft.child(row, draft.keyed(row, "lbl").text_left().text_color(if on { pal.fg_default } else { pal.fg_muted }).text_size(12).line_height(16), label);
}

// KStack labeled form field (shows crisp vector dropdown chevron when clickable)
fn render_form_field(draft: kgpui::Elements&, parent: i64, key: const u8[:], label: const u8[:],
                     val: const u8[:], act: i64, pal: Palette) {
    let col = draft.child(parent, draft.keyed(parent, key).flex_1().flex_col().gap(4), "");
    let _ = draft.child(col, draft.keyed(col, "l").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(15).font_weight(500), label);
    let box_el = if act > 0 {
        draft.keyed(col, "v").w_full().h(32).px(10).gap(6).rounded(8).flex_row().items_center().justify_between()
            .bg(pal.bg_base).border_1().border_color(pal.border).on_click(act)
    } else {
        draft.keyed(col, "v").w_full().h(32).px(10).gap(6).rounded(8).flex_row().items_center().justify_between()
            .bg(pal.bg_base).border_1().border_color(pal.border)
    };
    let b = draft.child(col, box_el, "");
    let _ = draft.child(b, draft.keyed(b, "t").flex_1().text_left().text_color(pal.fg_default).text_size(12).line_height(16), val);
    if act > 0 {
        let _ = draft.child(b, draft.keyed(b, "cv").canvas_tag(CANVAS_CHEVRON_DOWN).w(12).h(12).flex_none(), "");
    }
}

// KStack callout banner (tone: 0=green safe, 1=amber warn, 2=red err)
fn render_callout(draft: kgpui::Elements&, parent: i64, key: const u8[:], tone: i32,
                  text: const u8[:], pal: Palette) {
    let bg = if tone == 0 { pal.ok_bg } else if tone == 1 { pal.warn_bg } else { pal.err_bg };
    let fg = if tone == 0 { pal.ok_fg } else if tone == 1 { pal.warn_fg } else { pal.err_fg };
    let dot = if tone == 0 { pal.add_edge } else if tone == 1 { kgpui::rgb(0xf59e0b) } else { pal.del_edge };
    let bar = draft.child(
        parent,
        draft.keyed(parent, key).w_full().px(12).py(8).gap(8).rounded(9).flex_row().items_center()
            .bg(bg).border_1().border_color(pal.border).flex_none(),
        "",
    );
    if tone == 1 {
        let _ = draft.child(bar, draft.keyed(bar, "wi").canvas_tag(CANVAS_WARN_ICON).w(15).h(15).flex_none(), "");
    } else {
        let _ = draft.child(bar, draft.keyed(bar, "d").w(7).h(7).rounded(4).bg(dot).flex_none(), "");
    }
    let _ = draft.child(bar, draft.keyed(bar, "t").flex_1().text_left().text_color(fg).text_size(11.5).line_height(16).font_weight(500), text);
}

// Paint crisp font-independent vector atoms (checkmark, dropdown caret, warn triangle, monochrome chrome icons)
fn paint_atom_canvas(scene: kgpui::Scene&, tag: i64, mask: kgpui::Rect, box: kgpui::Rect, dark: bool, pal: Palette) -> bool {
    if tag == CANVAS_CHECK {
        let pts = [
            kgpui::Point { -3.5, 0.2 },
            kgpui::Point { -1.0, 2.8 },
            kgpui::Point { 3.8, -2.8 },
        ];
        scene.path(mask, box, pal.brand_fg, pts[..], 1.8);
        return true;
    }
    if tag == CANVAS_CHEVRON_DOWN {
        let pts = [
            kgpui::Point { -3.2, -1.5 },
            kgpui::Point { 0.0, 2.0 },
            kgpui::Point { 3.2, -1.5 },
        ];
        scene.path(mask, box, pal.fg_subtle, pts[..], 1.4);
        return true;
    }
    if tag == CANVAS_WARN_ICON {
        let ink = pal.warn_fg;
        let tri = [
            kgpui::Point { 0.0, -5.5 },
            kgpui::Point { 5.8, 4.8 },
            kgpui::Point { -5.8, 4.8 },
            kgpui::Point { 0.0, -5.5 },
        ];
        scene.path(mask, box, ink, tri[..], 1.4);
        let stem = [kgpui::Point { 0.0, -2.0 }, kgpui::Point { 0.0, 1.4 }];
        scene.path(mask, box, ink, stem[..], 1.4);
        scene.draw(mask, kgpui::Rect { box.x + box.w / 2.0 - 0.8, box.y + box.h / 2.0 + 2.4, 1.6, 1.6 }, ink, kgpui::Paint.Fill { 0.8 });
        return true;
    }
    if tag >= CANVAS_ICON_BASE && tag < CANVAS_ICON_BASE + 40 {
        let id = (tag - CANVAS_ICON_BASE) as! i32;
        let ink = if dark { kgpui::rgb(0xa1a1aa).ink } else { kgpui::rgb(0x52525b).ink };
        let cx = box.x + box.w / 2.0;
        let cy = box.y + box.h / 2.0;
        if id == 0 || id == 20 {
            // Terminal / Dev (>_)
            let p1 = [kgpui::Point { -4.2, -2.8 }, kgpui::Point { -1.2, 0.0 }, kgpui::Point { -4.2, 2.8 }];
            let p2 = [kgpui::Point { 0.5, 2.8 }, kgpui::Point { 4.2, 2.8 }];
            scene.path(mask, box, ink, p1[..], 1.3);
            scene.path(mask, box, ink, p2[..], 1.3);
        } else if id == 14 || id == 21 {
            // Smartphone bezel (Mobile)
            scene.draw(mask, kgpui::Rect { cx - 3.8, cy - 5.5, 7.6, 11.0 }, ink, kgpui::Paint.Stroke { 1.8, 1.2 });
            scene.draw(mask, kgpui::Rect { cx - 1.2, cy + 3.2, 2.4, 1.0 }, ink, kgpui::Paint.Fill { 0.5 });
        } else if id == 1 || id == 22 {
            // Git branch / Diff
            scene.draw(mask, kgpui::Rect { cx - 4.0, cy - 4.8, 2.8, 2.8 }, ink, kgpui::Paint.Stroke { 1.4, 1.2 });
            scene.draw(mask, kgpui::Rect { cx - 4.0, cy + 2.0, 2.8, 2.8 }, ink, kgpui::Paint.Stroke { 1.4, 1.2 });
            scene.draw(mask, kgpui::Rect { cx + 1.8, cy - 1.4, 2.8, 2.8 }, ink, kgpui::Paint.Stroke { 1.4, 1.2 });
            let l1 = [kgpui::Point { -2.6, -2.0 }, kgpui::Point { -2.6, 2.0 }];
            let l2 = [kgpui::Point { -2.6, 0.0 }, kgpui::Point { 1.8, 0.0 }];
            scene.path(mask, box, ink, l1[..], 1.2);
            scene.path(mask, box, ink, l2[..], 1.2);
        } else if id == 2 || id == 23 {
            // 2x2 Grid (Overview / Build Pillar)
            scene.draw(mask, kgpui::Rect { cx - 4.5, cy - 4.5, 3.8, 3.8 }, ink, kgpui::Paint.Stroke { 1.0, 1.2 });
            scene.draw(mask, kgpui::Rect { cx + 0.7, cy - 4.5, 3.8, 3.8 }, ink, kgpui::Paint.Stroke { 1.0, 1.2 });
            scene.draw(mask, kgpui::Rect { cx - 4.5, cy + 0.7, 3.8, 3.8 }, ink, kgpui::Paint.Stroke { 1.0, 1.2 });
            scene.draw(mask, kgpui::Rect { cx + 0.7, cy + 0.7, 3.8, 3.8 }, ink, kgpui::Paint.Stroke { 1.0, 1.2 });
        } else if id == 3 {
            // Folder (Projects)
            scene.draw(mask, kgpui::Rect { cx - 5.0, cy - 3.5, 10.0, 7.5 }, ink, kgpui::Paint.Stroke { 1.5, 1.2 });
            let tab = [kgpui::Point { -5.0, -3.5 }, kgpui::Point { -4.0, -5.0 }, kgpui::Point { -0.8, -5.0 }, kgpui::Point { 0.2, -3.5 }];
            scene.path(mask, box, ink, tab[..], 1.2);
        } else if id == 4 {
            // Play / Workflow
            let tri = [kgpui::Point { -3.0, -4.2 }, kgpui::Point { 4.2, 0.0 }, kgpui::Point { -3.0, 4.2 }, kgpui::Point { -3.0, -4.2 }];
            scene.path(mask, box, ink, tri[..], 1.2);
        } else if id == 5 || id == 6 {
            // Stacked layers / Builds & Detail
            let l1 = [kgpui::Point { -5.0, -1.5 }, kgpui::Point { 0.0, -4.2 }, kgpui::Point { 5.0, -1.5 }, kgpui::Point { 0.0, 1.2 }, kgpui::Point { -5.0, -1.5 }];
            let l2 = [kgpui::Point { -5.0, 1.8 }, kgpui::Point { 0.0, 4.5 }, kgpui::Point { 5.0, 1.8 }];
            scene.path(mask, box, ink, l1[..], 1.2);
            scene.path(mask, box, ink, l2[..], 1.2);
        } else if id == 7 || id == 8 {
            // Server / VM box
            scene.draw(mask, kgpui::Rect { cx - 5.0, cy - 4.2, 10.0, 3.8 }, ink, kgpui::Paint.Stroke { 1.2, 1.2 });
            scene.draw(mask, kgpui::Rect { cx - 5.0, cy + 0.6, 10.0, 3.8 }, ink, kgpui::Paint.Stroke { 1.2, 1.2 });
        } else if id == 9 || id == 10 {
            // Package / Cube (Envs / Artifacts)
            scene.draw(mask, kgpui::Rect { cx - 4.5, cy - 4.5, 9.0, 9.0 }, ink, kgpui::Paint.Stroke { 2.0, 1.2 });
            let mid = [kgpui::Point { -4.5, 0.0 }, kgpui::Point { 4.5, 0.0 }];
            scene.path(mask, box, ink, mid[..], 1.1);
        } else if id == 11 {
            // Tag / Release
            let p = [kgpui::Point { -4.5, -4.5 }, kgpui::Point { 0.5, -4.5 }, kgpui::Point { 4.8, 0.0 }, kgpui::Point { 0.0, 4.8 }, kgpui::Point { -4.5, 0.5 }, kgpui::Point { -4.5, -4.5 }];
            scene.path(mask, box, ink, p[..], 1.2);
        } else if id == 12 {
            // Database / Cache cylinder
            scene.draw(mask, kgpui::Rect { cx - 4.5, cy - 4.5, 9.0, 3.0 }, ink, kgpui::Paint.Stroke { 1.5, 1.2 });
            scene.draw(mask, kgpui::Rect { cx - 4.5, cy - 1.5, 9.0, 6.0 }, ink, kgpui::Paint.Stroke { 1.5, 1.2 });
        } else if id == 24 {
            // Search magnifier (Cmd+K)
            scene.draw(mask, kgpui::Rect { cx - 4.5, cy - 4.5, 6.8, 6.8 }, ink, kgpui::Paint.Stroke { 3.4, 1.2 });
            let h = [kgpui::Point { 1.5, 1.5 }, kgpui::Point { 4.5, 4.5 }];
            scene.path(mask, box, ink, h[..], 1.4);
        } else if id == 25 {
            // Theme sun/moon circle
            scene.draw(mask, kgpui::Rect { cx - 4.0, cy - 4.0, 8.0, 8.0 }, ink, kgpui::Paint.Stroke { 4.0, 1.3 });
            if dark {
                scene.draw(mask, kgpui::Rect { cx - 1.5, cy - 1.5, 3.0, 3.0 }, ink, kgpui::Paint.Fill { 1.5 });
            }
        } else {
            // Settings gear ring / default
            scene.draw(mask, kgpui::Rect { cx - 4.2, cy - 4.2, 8.4, 8.4 }, ink, kgpui::Paint.Stroke { 4.2, 1.2 });
            scene.draw(mask, kgpui::Rect { cx - 1.6, cy - 1.6, 3.2, 3.2 }, ink, kgpui::Paint.Stroke { 1.6, 1.2 });
        }
        return true;
    }
    return false;
}

// Draw subtle KStack dotted grid + smooth directional cubic-Bezier arrow on any vector DAG canvas
fn paint_dotted_grid(scene: kgpui::Scene&, mask: kgpui::Rect, box: kgpui::Rect, dark: bool) {
    let ink = if dark { kgpui::rgb(0x2e2e32).ink } else { kgpui::rgb(0xd4d4d8).ink };
    var y = box.y + 14.0;
    while y < box.y + box.h - 6.0 {
        var x = box.x + 14.0;
        while x < box.x + box.w - 6.0 {
            scene.draw(mask, kgpui::Rect { x, y, 2.0, 2.0 }, ink, kgpui::Paint.Fill { 1.0 }, 0.65);
            x += 22.0;
        }
        y += 22.0;
    }
}

fn paint_bezier_arrow(scene: kgpui::Scene&, mask: kgpui::Rect, box: kgpui::Rect,
                      x0: f32, y0: f32, x1: f32, y1: f32, ink: kgpui::Color) {
    let cx = box.x + box.w / 2.0;
    let cy = box.y + box.h / 2.0;
    var pts: kgpui::Point[>..] = [];
    for i in 15 {
        let t: f32 = i / 14.0;
        let s = t * t * (3.0 - 2.0 * t);
        let px = x0 + (x1 - x0) * t - cx;
        let py = y0 + (y1 - y0) * s - cy;
        pts.push(kgpui::Point { px, py });
    }
    scene.path(mask, box, ink, pts[..], 1.6);
    // Arrowhead at (x1, y1)
    let ax = x1 - cx;
    let ay = y1 - cy;
    let head = [
        kgpui::Point { ax - 6.0, ay - 3.5 },
        kgpui::Point { ax, ay },
        kgpui::Point { ax - 6.0, ay + 3.5 },
    ];
    scene.path(mask, box, ink, head[..], 1.6);
}
