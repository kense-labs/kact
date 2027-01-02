// Offscreen KUI screenshots on a device worker. KGPUI supplies the exact same
// scene and font rasterizer as the desktop window, without a GUI main thread.
namespace simulator_screen;

import std;
import kgpui;
import src.presentation.mobile.kui_mobile_runtime;
import src.infrastructure.mobile.system_fonts;
import src.infrastructure.png_encoder;

root struct Cache {
    ui: u8[>..] = [],
    cjk: u8[>..] = [],
    png: u8[>..] = [],
}

fn clip(v: i64, extent: i64) -> i64
    requires pixels: 0 < extent && extent <= 2048
    ensures contained: 0 <= result && result <= extent
    ensures preserves: !(0 <= v && v <= extent) || result == v
    ensures left: v >= 0 || result == 0
    ensures right: v <= extent || result == extent
{
    if v < 0 { return 0; }
    if v > extent { return extent; }
    return v;
}

fn inside(x: i64, y: i64, w: i64, h: i64, radius: i64) -> bool {
    if x < 0 || y < 0 || x >= w || y >= h { return false; }
    if radius <= 0 { return true; }
    let r = min(radius, min(w, h) / 2);
    let dx = max(0, r - min(x + 1, w - x));
    let dy = max(0, r - min(y + 1, h - y));
    return dx * dx + dy * dy <= r * r;
}

fn paint(command: kgpui::Command, bytes: const u8[:], rgba: u8[:], width: i64, height: i64) {
    let r = command.rect;
    let x = (r.x + 0.5) as! i64; let y = (r.y + 0.5) as! i64;
    let w = (r.w + 0.5) as! i64; let h = (r.h + 0.5) as! i64;
    if w <= 0 || h <= 0 { return; }
    let x0 = clip(x, width); let y0 = clip(y, height);
    let x1 = clip(x + w, width); let y1 = clip(y + h, height);
    if x1 <= x0 || y1 <= y0 { return; }
    var radius: i64 = 0; var stroke: i64 = 0;
    match command.paint {
        Fill f => { radius = f.radius as! i64; },
        Stroke s => { radius = s.radius as! i64; stroke = max(1, s.width as! i64); },
        Image img => {
            if img.start < 0 || img.width < w || img.height < h || img.start + img.width * img.height * 4 > bytes.len { return; }
            for row in y0..y1 {
                for col in x0..x1 {
                    let source = img.start + ((row - y) * img.width + col - x) * 4;
                    kgpui::blend_patch(rgba, (row * width + col) * 4, bytes, source, true);
                }
            }
            return;
        },
        _ => { return; },
    }
    let alpha = (command.opacity * 255.0 + 0.5) as! u8;
    let pixel = [command.ink.r, command.ink.g, command.ink.b, alpha];
    for row in y0..y1 {
        for col in x0..x1 {
            if !inside(col-x, row-y, w, h, radius) { continue; }
            if stroke > 0 && inside(col-x-stroke, row-y-stroke, w-stroke*2, h-stroke*2, radius-stroke) { continue; }
            kgpui::blend_patch(rgba, (row * width + col) * 4, pixel[..], 0, true);
        }
    }
}

fn render(cache: Cache&, app: const kui_mobile_runtime::MobileAppSession&, width: i64, height: i64) -> bool {
    if cache.png.len > 0 { return true; }
    if width < 1 || width > 2048 || height < 1 || height > 2048 { return false; }
    if cache.ui.len == 0 { system_fonts::load_system_font_bytes(cache.ui, cache.cjk); }
    var faces: kgpui::TrueTypeFace[>..] = [];
    system_fonts::build_font_faces(cache.ui[..], cache.cjk[..], faces);
    if faces.len == 0 { return false; }
    var rgba: u8[>..] = [];
    rgba.resize(width * height * 4, 0);
    var scene = kgpui::Scene { .. };
    let viewport = kgpui::Rect { 0.0, 0.0, width, height };
    kui_mobile_runtime::paint_screen(scene, viewport, viewport, app, 1.0, 0.0);
    for i in scene.commands.len {
        match scene.commands[i].paint {
            Text => { let _ = kgpui::rasterize_label_fonts(scene, i, faces[..], i+1, 1); },
            _ => {},
        }
        paint(scene.commands[i], scene.bytes[..], rgba[..], width, height);
    }
    return png_encoder::encode_rgba_png(rgba[..], width as! i32, height as! i32, cache.png);
}
