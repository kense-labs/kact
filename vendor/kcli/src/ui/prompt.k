// Optional lightweight prompts (confirm, ask, ask_secret) writing prompts to stderr.
namespace kcli;

import std;

fn prompt_ask(ctx: Context&, message: const u8[:], fallback: const u8[:],
              max_len: i64, out: u8[>..]&) -> bool {
    out.clear();
    if message.len > 0 {
        ctx_write_err(ctx, message);
        if fallback.len > 0 {
            ctx_write_err(ctx, str(" [", fallback, "]"));
        }
        ctx_write_err(ctx, ": ");
        ctx_flush(ctx);
    }
    var line: u8[>..] = [];
    let got = ctx_read_line(ctx, line, false);
    if !got || line.len == 0 {
        if fallback.len == 0 && !got { return false; }
        if fallback.len > max_len { return false; }
        out.append(fallback);
        return true;
    }
    if line.len > max_len || contains(line[..], 0) { return false; }
    out.append(line[..]);
    return true;
}

fn prompt_ask_secret(ctx: Context&, message: const u8[:], max_len: i64, out: u8[>..]&) -> bool {
    out.clear();
    if message.len > 0 {
        ctx_write_err(ctx, message);
        ctx_write_err(ctx, ": ");
        ctx_flush(ctx);
    }
    var line: u8[>..] = [];
    if !ctx_read_line(ctx, line, true) { return false; }
    if ctx.stderr_tty { ctx_write_err(ctx, "\n"); }
    if line.len == 0 || line.len > max_len || contains(line[..], 0) { return false; }
    out.append(line[..]);
    return true;
}

fn prompt_confirm(ctx: Context&, message: const u8[:], default_yes: bool, result: bool&) -> bool {
    if message.len > 0 {
        ctx_write_err(ctx, message);
        ctx_write_err(ctx, if default_yes { " [Y/n]: " } else { " [y/N]: " });
        ctx_flush(ctx);
    }
    var line: u8[>..] = [];
    if !ctx_read_line(ctx, line, false) {
        result = default_yes;
        return true;
    }
    let s = trim(line[..]);
    if s.len == 0 {
        result = default_yes;
        return true;
    }
    if s == "y" || s == "Y" || s == "yes" || s == "YES" || s == "Yes" {
        result = true;
        return true;
    }
    if s == "n" || s == "N" || s == "no" || s == "NO" || s == "No" {
        result = false;
        return true;
    }
    return false;
}
