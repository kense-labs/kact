// Optional lightweight ANSI style helpers respecting Context.color_out / color_err.
namespace kcli;

import std;

fn style_wrap(out: u8[>..]&, enabled: bool, code: const u8[:], text: const u8[:]) {
    if enabled {
        out.append("\x1b[");
        out.append(code);
        out.push('m');
    }
    out.append(text);
    if enabled { out.append("\x1b[0m"); }
}

fn style_bold(out: u8[>..]&, enabled: bool, text: const u8[:]) { style_wrap(out, enabled, "1", text); }
fn style_dim(out: u8[>..]&, enabled: bool, text: const u8[:]) { style_wrap(out, enabled, "2", text); }
fn style_red(out: u8[>..]&, enabled: bool, text: const u8[:]) { style_wrap(out, enabled, "31", text); }
fn style_green(out: u8[>..]&, enabled: bool, text: const u8[:]) { style_wrap(out, enabled, "32", text); }
fn style_yellow(out: u8[>..]&, enabled: bool, text: const u8[:]) { style_wrap(out, enabled, "33", text); }
fn style_cyan(out: u8[>..]&, enabled: bool, text: const u8[:]) { style_wrap(out, enabled, "36", text); }
