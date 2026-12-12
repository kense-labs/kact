namespace logger;

import std;
import os;
import .val;

let LVL_ERROR: i32 = 0;
let LVL_WARN: i32  = 1;
let LVL_INFO: i32  = 2;
let LVL_DEBUG: i32 = 3;

root struct Logger {
    level: i32 = 2,
    json_mode: bool = false,
    quiet: bool = false,
    insecure_secrets: bool = false,
    prefix: u8[>..] = [],
    mask_buf: u8[>..] = [],
    mask_off: i64[>..] = [],
    mask_len: i64[>..] = [],
}

fn add_mask(lg: Logger&, secret: const u8[:]) {
    if secret.len == 0 { return; }
    // Split multiline secrets so each non-empty line is masked too (matching GitHub Actions / act)
    var pos: i64 = 0;
    while pos <= secret.len {
        var nl = pos;
        while nl < secret.len && secret[nl] != '\n' { nl += 1; }
        var line = secret[pos..nl];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        if line.len > 0 {
            var dup = false;
            for i in lg.mask_off.len {
                if lg.mask_buf[lg.mask_off[i]..lg.mask_off[i] + lg.mask_len[i]] == line {
                    dup = true;
                    break;
                }
            }
            if !dup {
                let o = lg.mask_buf.len;
                lg.mask_buf.append(line);
                lg.mask_off.push(o);
                lg.mask_len.push(line.len);
            }
        }
        pos = nl + 1;
    }
}

fn mask_text(lg: const Logger&, input: const u8[:], out: u8[>..]&) {
    if lg.insecure_secrets || lg.mask_off.len == 0 {
        out.append(input);
        return;
    }
    var cur = str(input);
    // Replace longest secrets first so substrings don't break longer matches
    var order: i64[>..] = [];
    for i in lg.mask_off.len { order.push(i); }
    sort(order) { a, b => lg.mask_len[a] > lg.mask_len[b] };
    for idx in order {
        let m = lg.mask_buf[lg.mask_off[idx]..lg.mask_off[idx] + lg.mask_len[idx]];
        if m.len == 0 { continue; }
        if find(cur, m) >= 0 {
            var next: u8[>..] = [];
            val::replace_all(cur, m, "***", next);
            cur.clear();
            cur.append(next);
        }
    }
    out.append(cur);
}

fn level_name(lvl: i32) -> const u8[:] {
    if lvl == LVL_ERROR { return "error"; }
    if lvl == LVL_WARN { return "warning"; }
    if lvl == LVL_DEBUG { return "debug"; }
    return "info";
}

fn log_line(lg: const Logger&, lvl: i32, msg: const u8[:], extra_key: const u8[:] = "", extra_val: const u8[:] = "") {
    if lg.quiet && lvl > LVL_ERROR { return; }
    if lvl > lg.level { return; }
    var masked: u8[>..] = [];
    mask_text(lg, msg, masked);
    var line: u8[>..] = [];
    if lg.json_mode {
        var p = val::Pool { .. };
        let obj = val::new_obj(p);
        val::obj_set_str(p, obj, "level", level_name(lvl));
        val::obj_set_str(p, obj, "msg", masked);
        if lg.prefix.len > 0 { val::obj_set_str(p, obj, "job", lg.prefix); }
        if extra_key.len > 0 { val::obj_set_str(p, obj, extra_key, extra_val); }
        val::to_json(p, obj, line, 0, false);
        line.push('\n');
    } else {
        if lg.prefix.len > 0 {
            format(line, "[", lg.prefix, "] ");
        }
        line.append(masked);
        line.push('\n');
    }
    stdout_lock();
    write_stdout(line);
    flush_stdout();
    stdout_unlock();
}

fn info(lg: const Logger&, msg: const u8[:]) { log_line(lg, LVL_INFO, msg); }
fn debug(lg: const Logger&, msg: const u8[:]) { log_line(lg, LVL_DEBUG, msg); }
fn warn(lg: const Logger&, msg: const u8[:]) { log_line(lg, LVL_WARN, msg); }
fn err(lg: const Logger&, msg: const u8[:]) { log_line(lg, LVL_ERROR, msg); }

fn log_step_result(lg: const Logger&, step_name: const u8[:], res: const u8[:]) {
    let icon = if res == "success" { "  ✅  Success - " } else { "  ❌  Failure - " };
    log_line(lg, LVL_INFO, str(icon, step_name), "stepResult", res);
}

fn log_job_result(lg: const Logger&, job_name: const u8[:], res: const u8[:]) {
    let icon = if res == "success" { "🏁  Job succeeded" } else if res == "cancelled" { "🛑  Job cancelled" } else { "🏁  Job failed" };
    let _ = job_name;
    log_line(lg, LVL_INFO, icon, "jobResult", res);
}
