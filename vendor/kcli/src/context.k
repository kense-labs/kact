// Execution context: injectable stdio, env, TTY/width/color detection, and signal cancellation.
namespace kcli;

import std;
import os;

const EXIT_OK: i32       = 0;
const EXIT_ERR: i32      = 1;
const EXIT_USAGE: i32    = 2;
const EXIT_CANCELED: i32 = 130;

struct EnvSpan {
    key: Span = Span { .. },
    val: Span = Span { .. },
}

root struct Context {
    use_os:         bool          = true,
    stdout_tty:     bool          = false,
    stderr_tty:     bool          = false,
    stdin_tty:      bool          = false,
    cols:           i64           = 80,
    color_out:      bool          = false,
    color_err:      bool          = false,
    json_mode:      bool          = false,
    verbosity:      i64           = 0,
    quiet:          bool          = false,
    mock_canceled:  bool          = false,
    mock_env:       EnvSpan[>..]  = [],
    mock_env_pool:  u8[>..]       = [],
    mock_stdin:     u8[>..]       = [],
    mock_stdin_pos: i64           = 0,
    out_buf:        u8[>..]       = [],
    err_buf:        u8[>..]       = [],
}

fn clip_str(s: const u8[:], max_len: i64) -> const u8[:] {
    return if s.len > max_len { s[..max_len] } else { s };
}

fn ctx_get_env(ctx: const Context&, name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if !ctx.use_os {
        // Last mock entry wins so tests can override easily without length truncation.
        var idx: i64 = -1;
        for i in ctx.mock_env.len {
            if pool_get(ctx.mock_env_pool[..], ctx.mock_env[i].key) == name { idx = i; }
        }
        if idx < 0 { return false; }
        out.append(pool_get(ctx.mock_env_pool[..], ctx.mock_env[idx].val));
        return true;
    }
    return env(name, out);
}

fn ctx_compute_color(ctx: const Context&, is_tty_fd: bool) -> bool {
    var v: u8[>..] = [];
    if ctx_get_env(ctx, "NO_COLOR", v) && v.len > 0 { return false; }
    if ctx_get_env(ctx, "CLICOLOR_FORCE", v) && v.len > 0 && v[..] != "0" { return true; }
    if ctx_get_env(ctx, "FORCE_COLOR", v) && v.len > 0 && v[..] != "0" { return true; }
    if ctx_get_env(ctx, "TERM", v) && v[..] == "dumb" { return false; }
    return is_tty_fd;
}

fn ctx_init_stdio(ctx: Context&) {
    install_cancel_handlers();
    let out_tty = is_tty(1);
    let err_tty = is_tty(2);
    let in_tty = is_tty(0);
    if out_tty { let _ = enable_vt(1); }
    if err_tty { let _ = enable_vt(2); }
    var c: i64 = tty_cols(1);
    if c <= 0 { c = tty_cols(2); }
    if c < 40 { c = 80; }
    ctx.use_os = true;
    ctx.stdout_tty = out_tty;
    ctx.stderr_tty = err_tty;
    ctx.stdin_tty = in_tty;
    ctx.cols = c;
    ctx.json_mode = false;
    ctx.verbosity = 0;
    ctx.quiet = false;
    ctx.mock_canceled = false;
    ctx.mock_env.clear();
    ctx.mock_env_pool.clear();
    ctx.mock_stdin.clear();
    ctx.mock_stdin_pos = 0;
    ctx.out_buf.clear();
    ctx.err_buf.clear();
    ctx.color_out = ctx_compute_color(ctx, out_tty);
    ctx.color_err = ctx_compute_color(ctx, err_tty);
}

fn ctx_init_memory(ctx: Context&, tty: bool = false, cols: i64 = 80) {
    var c = cols;
    if c < 20 { c = 80; }
    ctx.use_os = false;
    ctx.stdout_tty = tty;
    ctx.stderr_tty = tty;
    ctx.stdin_tty = tty;
    ctx.cols = c;
    ctx.json_mode = false;
    ctx.verbosity = 0;
    ctx.quiet = false;
    ctx.mock_canceled = false;
    ctx.mock_env.clear();
    ctx.mock_env_pool.clear();
    ctx.mock_stdin.clear();
    ctx.mock_stdin_pos = 0;
    ctx.out_buf.clear();
    ctx.err_buf.clear();
    ctx.color_out = ctx_compute_color(ctx, tty);
    ctx.color_err = ctx_compute_color(ctx, tty);
}

fn ctx_set_env(ctx: Context&, key: const u8[:], val: const u8[:]) {
    let ks = pool_push(ctx.mock_env_pool, key);
    let vs = pool_push(ctx.mock_env_pool, val);
    ctx.mock_env.push(EnvSpan { key: ks, val: vs });
    ctx.color_out = ctx_compute_color(ctx, ctx.stdout_tty);
    ctx.color_err = ctx_compute_color(ctx, ctx.stderr_tty);
}

fn ctx_set_stdin(ctx: Context&, data: const u8[:]) {
    ctx.mock_stdin.clear();
    ctx.mock_stdin.append(data);
    ctx.mock_stdin_pos = 0;
}

fn ctx_write_out(ctx: Context&, s: const u8[:]) {
    if ctx.use_os {
        stdout_lock();
        defer stdout_unlock();
        write_stdout(s);
    } else {
        ctx.out_buf.append(s);
    }
}

fn ctx_write_err(ctx: Context&, s: const u8[:]) {
    if ctx.use_os {
        write_stderr(s);
    } else {
        ctx.err_buf.append(s);
    }
}

fn ctx_flush(ctx: Context&) {
    if ctx.use_os {
        flush_stdout();
        flush_stderr();
    }
}

fn ctx_read_line(ctx: Context&, out: u8[>..]&, noecho: bool = false) -> bool {
    out.clear();
    if ctx.use_os {
        if noecho { return read_line_noecho(out); }
        return read_line(out);
    }
    if ctx.mock_stdin_pos >= ctx.mock_stdin.len { return false; }
    var i = ctx.mock_stdin_pos;
    while i < ctx.mock_stdin.len && ctx.mock_stdin[i] != '\n' {
        i += 1;
    }
    var end = i;
    if end > ctx.mock_stdin_pos && ctx.mock_stdin[end - 1] == '\r' { end -= 1; }
    out.append(ctx.mock_stdin[ctx.mock_stdin_pos..end]);
    ctx.mock_stdin_pos = if i < ctx.mock_stdin.len { i + 1 } else { i };
    return true;
}

fn ctx_cancelled(ctx: const Context&) -> bool {
    if ctx.use_os { return is_cancelled(); }
    return ctx.mock_canceled;
}
