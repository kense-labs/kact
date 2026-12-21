// Optional lightweight progress bar (TTY live \r refresh vs non-TTY final-only line on stderr).
namespace kcli;

import std;

struct ProgressBar {
    total:   i64      = 100,
    width:   i64      = 24,
    current: i64      = 0,
    done:    bool     = false,
    label:   u8[..63] = "",
}

fn progress_new(total: i64, label: const u8[:] = "", width: i64 = 24) -> ProgressBar {
    var w = width;
    if w < 4 { w = 4; }
    if w > 120 { w = 120; }
    var pb = ProgressBar {
        total: if total > 0 { total } else { 1 },
        width: w,
        ..
    };
    pb.label = clip_str(label, 63);
    return pb;
}

fn progress_update(pb: ProgressBar&, value: i64, ctx: Context&) -> bool {
    if pb.done || value < pb.current || value > pb.total { return false; }
    pb.current = value;
    pb.done = value == pb.total;
    if ctx.quiet { return true; }

    // Write progress exclusively to stderr; non-TTY emits only the final line.
    if !ctx.stderr_tty && !pb.done { return true; }

    var line: u8[>..] = [];
    if ctx.stderr_tty { line.push('\r'); }
    if pb.label.len > 0 {
        line.append(pb.label[..]);
        line.push(' ');
    }
    line.push('[');
    let filled = (value * pb.width) / pb.total;
    for i in pb.width {
        line.push(if i < filled { '#' } else { '-' });
    }
    let pct = (value * 100) / pb.total;
    format(line, "] ", value, "/", pb.total, " (", pct, "%)");
    if pb.done { line.push('\n'); }
    ctx_write_err(ctx, line[..]);
    return true;
}
