// Optional lightweight UTF-8 display-width aligned table renderer.
namespace kcli;

import std;

// Approximate UTF-8 display width (ASCII=1, CJK/wide=2, combining/ctrl=0).
fn utf8_display_width(s: const u8[:]) -> i64 {
    var w: i64 = 0;
    var i: i64 = 0;
    while i < s.len {
        let b0 = s[i];
        if b0 < 0x80 {
            if b0 >= 32 && b0 != 127 { w += 1; }
            i += 1;
        } else if (b0 & 0xE0) == 0xC0 && i + 1 < s.len {
            w += 1;
            i += 2;
        } else if (b0 & 0xF0) == 0xE0 && i + 2 < s.len {
            let cp: u32 = (((b0 & 0x0F) as u32) << 12) |
                          (((s[i + 1] & 0x3F) as u32) << 6) |
                          (s[i + 2] & 0x3F);
            // Common CJK Unified Ideographs / Fullwidth forms.
            let wide = (cp >= 0x1100 && cp <= 0x115F) ||
                       (cp >= 0x2E80 && cp <= 0x9FFF) ||
                       (cp >= 0xAC00 && cp <= 0xD7A3) ||
                       (cp >= 0xF900 && cp <= 0xFAFF) ||
                       (cp >= 0xFE10 && cp <= 0xFE6F) ||
                       (cp >= 0xFF01 && cp <= 0xFF60);
            w += if wide { 2 } else { 1 };
            i += 3;
        } else if (b0 & 0xF8) == 0xF0 && i + 3 < s.len {
            w += 2;
            i += 4;
        } else {
            i += 1;
        }
    }
    return w;
}

root struct Table {
    ncols:   i64         = 0,
    headers: Span[>..]   = [],
    cells:   Span[>..]   = [],
    pool:    u8[>..]     = [],
}

fn table_init(t: Table&, headers: const (const u8[:])[:]) {
    t.ncols = headers.len;
    t.headers.clear();
    t.cells.clear();
    t.pool.clear();
    for h in headers {
        t.headers.push(pool_push(t.pool, h));
    }
}

fn table_add_row(t: Table&, row: const (const u8[:])[:]) {
    for i in t.ncols {
        let cell: const u8[:] = if i < row.len { row[i] } else { "" };
        t.cells.push(pool_push(t.pool, cell));
    }
}

fn table_render(t: const Table&, ctx: Context&) {
    if t.ncols <= 0 { return; }
    var widths: i64[>..] = [];
    for i in t.ncols {
        widths.push(utf8_display_width(pool_get(t.pool[..], t.headers[i])));
    }
    let nrows = t.cells.len / t.ncols;
    for r in nrows {
        for c in t.ncols {
            let w = utf8_display_width(pool_get(t.pool[..], t.cells[r * t.ncols + c]));
            if w > widths[c] { widths[c] = w; }
        }
    }

    var out: u8[>..] = [];
    // Header row.
    for c in t.ncols {
        if c > 0 { out.append("  "); }
        let h = pool_get(t.pool[..], t.headers[c]);
        style_bold(out, ctx.color_out, h);
        if c + 1 < t.ncols {
            let spaces = widths[c] - utf8_display_width(h);
            for _ in spaces { out.push(' '); }
        }
    }
    out.push('\n');

    // Separator line.
    for c in t.ncols {
        if c > 0 { out.append("  "); }
        for _ in widths[c] { out.push('-'); }
    }
    out.push('\n');

    // Data rows.
    for r in nrows {
        for c in t.ncols {
            if c > 0 { out.append("  "); }
            let cell = pool_get(t.pool[..], t.cells[r * t.ncols + c]);
            out.append(cell);
            if c + 1 < t.ncols {
                let spaces = widths[c] - utf8_display_width(cell);
                for _ in spaces { out.push(' '); }
            }
        }
        out.push('\n');
    }

    ctx_write_out(ctx, out[..]);
}
