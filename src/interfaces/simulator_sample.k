// The built-in KUI app serves the scaffold's frame IPC on its own main thread.
// Its KUI tree, theme and input state cannot leak to a sibling device.
namespace studio_sample;

import std;
import os;
import hex;
import text.unicode;
import src.domain.mobile.device;
import src.infrastructure.mobile.frame_stream;
import src.presentation.mobile.kui_mobile_runtime;

fn next_number(line: const u8[:], position: i64&) -> i32 {
    while position < line.len && line[position] == ' ' { position += 1; }
    let start = position;
    while position < line.len && line[position] != ' ' { position += 1; }
    let n, ok = parse_int(line[start..position]);
    if !ok || n < 0 || n > 1114111 { return 0; }
    return n as! i32;
}

fn run() -> i32 {
    var app = kui_mobile_runtime::MobileAppSession { .. };
    var raw: u8[>..] = [];
    var down_x: i32 = -1; var down_y: i32 = -1;
    var moved = false;
    while read_line(raw) {
        let line = trim(raw[..]);
        if line == "QUIT" { break; }
        var pos = find(line, " ");
        if pos < 0 { pos = line.len; }
        let command = line[..pos];
        if command == "PROFILE" {
            app.device_idx = mobile_device_ctx::clamp_device_idx(next_number(line, pos));
        } else if command == "VIEWPORT" {
            let w = next_number(line, pos); let h = next_number(line, pos);
            let _ = next_number(line, pos); let _ = next_number(line, pos); let _ = next_number(line, pos);
            app.orientation = if w > h { 1 } else { 0 };
            app.dark_mode = next_number(line, pos) != 0;
        } else if command == "TOUCH" {
            let phase = next_number(line, pos); let x = next_number(line, pos); let y = next_number(line, pos);
            if phase == 0 { down_x = x; down_y = y; moved = false; }
            if phase == 1 { moved = true; }
            if phase == 2 && down_x >= 0 {
                if moved { kui_mobile_runtime::dispatch_touch_swipe(app, down_x, down_y, x, y, 8); }
                else { kui_mobile_runtime::dispatch_touch_tap(app, x, y); }
                down_x = -1;
            }
        } else if command == "PINCH" {
            let x = next_number(line, pos); let y = next_number(line, pos); let scale = next_number(line, pos);
            kui_mobile_runtime::dispatch_touch_pinch(app, x, y, scale);
        } else if command == "DEEP_LINK" && pos < line.len && line.len - pos <= 128 {
            app.deep_link.clear(); app.deep_link.append(line[pos+1..]); app.search_text.clear();
        } else if command == "HOME" {
            app.keyboard_open = false; app.active_tab = 0; app.scroll_y = 0;
        } else if command == "KEY" {
            let cp = next_number(line, pos);
            if next_number(line, pos) != 0 {
                while app.search_text.len > 0 {
                    let c = app.search_text.pop();
                    if (c & 192) != 128 { break; }
                }
            } else if cp == 13 || cp == 27 { app.keyboard_open = false; }
            else if cp >= 32 && unicode::is_valid_scalar(cp as! u32) {
                var text: u8[>..] = []; push_utf8(text, cp);
                if text.len + app.search_text.len <= 95 {
                    app.search_text.append(text[..]); app.keyboard_open = true;
                }
            }
        } else if command == "RENDER" {
            kui_mobile_runtime::refresh_kui_frame(app);
            let _ = kui_mobile_runtime::step_mobile_frame(app, 16, false);
            var bytes: u8[>..] = []; var reply: u8[>..] = [];
            mobile_frame_stream::build_session_kmob_bytes(app, bytes);
            reply.append("FRAME "); hex::encode(reply, bytes[..]); reply.push('\n');
            write_stdout(reply[..]); flush_stdout();
        }
        raw.clear();
    }
    return 0;
}
