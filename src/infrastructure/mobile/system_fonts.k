// Share the same host font selection across GPU and headless KUI rendering.
namespace system_fonts;

import std;
import os;
import kgpui;

fn try_read_first_font(paths: const u8[:][:], out: u8[>..]&) -> bool {
    out.clear();
    for i in paths.len {
        if file_exists(paths[i]) && read_file(paths[i], out) && out.len > 1000 {
            return true;
        }
    }
    return false;
}

fn load_system_font_bytes(ui_bytes: u8[>..]&, cjk_bytes: u8[>..]&) {
    let ui_paths: const u8[:][6] = [
        "/System/Library/Fonts/HelveticaNeue.ttc",
        "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/SFNS.ttf",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
    ];
    let cjk_paths: const u8[:][5] = [
        "/System/Library/Fonts/PingFang.ttc",
        "/System/Library/Fonts/STHeiti Medium.ttc",
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
        "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    ];
    let _ = try_read_first_font(ui_paths[..], ui_bytes);
    let _ = try_read_first_font(cjk_paths[..], cjk_bytes);
}

fn build_font_faces(primary_bytes: const u8[:], cjk_bytes: const u8[:], out_faces: kgpui::TrueTypeFace[>..]&) {
    out_faces.clear();
    if primary_bytes.len > 0 {
        let f0, ok0 = kgpui::truetype(primary_bytes, 0);
        if ok0 { out_faces.push(f0); }
        let fb, okb = kgpui::truetype(primary_bytes, 1);
        if okb { out_faces.push(fb); }
    }
    if cjk_bytes.len > 0 {
        let fc, okc = kgpui::truetype(cjk_bytes, 0);
        if okc { out_faces.push(fc); }
    }
}
