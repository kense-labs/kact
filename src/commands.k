namespace commands;

import std;
import .val;
import .logger;

fn is_blocked_env_name(name: const u8[:]) -> bool {
    return val::eq_fold(name, "NODE_OPTIONS") ||
           val::eq_fold(name, "LD_PRELOAD") ||
           val::eq_fold(name, "DYLD_INSERT_LIBRARIES") ||
           val::eq_fold(name, "BASH_ENV") ||
           val::eq_fold(name, "ENV");
}

fn unescape_cmd_data(s: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '%' && i + 2 < s.len {
            let sub = s[i..i + 3];
            if val::eq_fold(sub, "%25") { out.push('%'); i += 3; continue; }
            if val::eq_fold(sub, "%0D") { out.push('\r'); i += 3; continue; }
            if val::eq_fold(sub, "%0A") { out.push('\n'); i += 3; continue; }
        }
        out.push(s[i]);
        i += 1;
    }
}

fn unescape_cmd_prop(s: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '%' && i + 2 < s.len {
            let sub = s[i..i + 3];
            if val::eq_fold(sub, "%25") { out.push('%'); i += 3; continue; }
            if val::eq_fold(sub, "%0D") { out.push('\r'); i += 3; continue; }
            if val::eq_fold(sub, "%0A") { out.push('\n'); i += 3; continue; }
            if val::eq_fold(sub, "%3A") { out.push(':'); i += 3; continue; }
            if val::eq_fold(sub, "%2C") { out.push(','); i += 3; continue; }
        }
        out.push(s[i]);
        i += 1;
    }
}

// Parse key=value pairs separated by `sep` (',' for ::cmd::, ';' for ##[cmd]) into ValPool obj.
fn parse_kv_pairs(p: val::Pool&, raw: const u8[:], sep: u8) -> i64 {
    let obj = val::new_obj(p);
    var pos: i64 = 0;
    while pos <= raw.len {
        var next = pos;
        while next < raw.len && raw[next] != sep { next += 1; }
        let part = raw[pos..next];
        let eq = find(part, "=");
        if eq > 0 {
            let k = trim(part[..eq]);
            var v: u8[>..] = [];
            unescape_cmd_prop(part[eq + 1..], v);
            val::obj_set_str(p, obj, k, v);
        }
        pos = next + 1;
    }
    return obj;
}

struct ParsedCommand {
    ok: bool = false,
    cmd: val::Str = val::Str { .. },
    kv_obj: i64 = -1,
    arg: val::Str = val::Str { .. },
}

// Try parsing `::cmd k=v::arg` or `##[cmd k=v]arg` from a single line (without trailing \r\n).
fn parse_line(p: val::Pool&, raw_line: const u8[:]) -> ParsedCommand {
    var line = raw_line;
    while line.len > 0 && (line[line.len - 1] == '\n' || line[line.len - 1] == '\r') {
        line = line[..line.len - 1];
    }
    // Strip leading spaces/tabs (GitHub Actions trims leading spaces before ::)
    let trimmed = trim_start(line);

    if starts_with(trimmed, "::") {
        let rest = trimmed[2..];
        let end_hdr = find(rest, "::");
        if end_hdr > 0 {
            let hdr = rest[..end_hdr];
            let arg_raw = rest[end_hdr + 2..];
            let sp = find(hdr, " ");
            let cmd_s = if sp < 0 { hdr } else { hdr[..sp] };
            let kv_raw = if sp < 0 { "" } else { trim(hdr[sp + 1..]) };
            if cmd_s.len > 0 {
                var arg_dec: u8[>..] = [];
                unescape_cmd_data(arg_raw, arg_dec);
                let kv = if kv_raw.len > 0 { parse_kv_pairs(p, kv_raw, ',') } else { val::new_obj(p) };
                return ParsedCommand {
                    ok: true,
                    cmd: val::intern(p, cmd_s),
                    kv_obj: kv,
                    arg: val::intern(p, arg_dec),
                };
            }
        }
    }

    if starts_with(trimmed, "##[") {
        let rest = trimmed[3..];
        let end_hdr = find(rest, "]");
        if end_hdr > 0 {
            let hdr = rest[..end_hdr];
            let arg_raw = rest[end_hdr + 1..];
            let sp = find(hdr, " ");
            let cmd_s = if sp < 0 { hdr } else { hdr[..sp] };
            let kv_raw = if sp < 0 { "" } else { trim(hdr[sp + 1..]) };
            if cmd_s.len > 0 {
                var arg_dec: u8[>..] = [];
                unescape_cmd_data(arg_raw, arg_dec);
                let kv = if kv_raw.len > 0 { parse_kv_pairs(p, kv_raw, ';') } else { val::new_obj(p) };
                return ParsedCommand {
                    ok: true,
                    cmd: val::intern(p, cmd_s),
                    kv_obj: kv,
                    arg: val::intern(p, arg_dec),
                };
            }
        }
    }

    return ParsedCommand { .. };
}

// Parse GitHub Actions environment/output/state file (`GITHUB_ENV`, `GITHUB_OUTPUT`, `GITHUB_STATE`)
// into `target_obj` (ValPool KIND_OBJ).
// Supports both `KEY=VALUE` and heredoc `KEY<<DELIMITER\n...\nDELIMITER`!
fn parse_env_file(p: val::Pool&, content: const u8[:], target_obj: i64, block_unsafe: bool) {
    var pos: i64 = 0;
    while pos < content.len {
        var nl = pos;
        while nl < content.len && content[nl] != '\n' { nl += 1; }
        var line = content[pos..nl];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        pos = nl + 1;

        if trim(line).len == 0 { continue; }

        let eq = find(line, "=");
        let heredoc = find(line, "<<");

        // Heredoc comes before '=' (or no '=' present)
        if heredoc > 0 && (eq < 0 || heredoc < eq) {
            let key = trim(line[..heredoc]);
            let delim = line[heredoc + 2..];
            var body: u8[>..] = [];
            var first_line = true;
            var found_delim = false;
            while pos < content.len {
                var nl2 = pos;
                while nl2 < content.len && content[nl2] != '\n' { nl2 += 1; }
                var l2 = content[pos..nl2];
                if l2.len > 0 && l2[l2.len - 1] == '\r' { l2 = l2[..l2.len - 1]; }
                pos = nl2 + 1;
                if l2 == delim {
                    found_delim = true;
                    break;
                }
                if !first_line { body.push('\n'); }
                first_line = false;
                body.append(l2);
            }
            if found_delim && key.len > 0 {
                if !(block_unsafe && is_blocked_env_name(key)) {
                    val::obj_set_str(p, target_obj, key, body);
                }
            }
        } else if eq > 0 {
            let key = trim(line[..eq]);
            let value = line[eq + 1..];
            if key.len > 0 {
                if !(block_unsafe && is_blocked_env_name(key)) {
                    val::obj_set_str(p, target_obj, key, value);
                }
            }
        }
    }
}

// Parse `GITHUB_PATH` file lines and prepend them to `extra_paths` array (ValPool KIND_ARR)
// in file order ahead of previous entries.
fn parse_path_file(p: val::Pool&, content: const u8[:], extra_paths: i64) {
    var new_items: val::Str[>..] = [];
    var pos: i64 = 0;
    while pos < content.len {
        var nl = pos;
        while nl < content.len && content[nl] != '\n' { nl += 1; }
        var line = content[pos..nl];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        if line.len > 0 {
            new_items.push(val::intern(p, line));
        }
        pos = nl + 1;
    }
    if new_items.len == 0 { return; }
    // Collect old items
    var old_items: val::Str[>..] = [];
    var cur = p.vals[extra_paths].first;
    while cur >= 0 {
        let vid = p.entries[cur].val;
        if vid >= 0 && p.vals[vid].kind == val::KIND_STR {
            old_items.push(p.vals[vid].sval);
        }
        cur = p.entries[cur].next;
    }
    // Reset extra_paths and add new_items first, then non-duplicate old_items
    p.vals[extra_paths].first = -1;
    p.vals[extra_paths].last = -1;
    p.vals[extra_paths].count = 0;
    for ni in new_items {
        val::arr_push(p, extra_paths, val::new_str_span(p, ni));
    }
    for oi in old_items {
        let os_s = val::sget(p, oi);
        var dup = false;
        for ni in new_items {
            if val::sget(p, ni) == os_s { dup = true; break; }
        }
        if !dup {
            val::arr_push(p, extra_paths, val::new_str_span(p, oi));
        }
    }
}

// Process stdout/stderr output lines from a step, executing workflow commands and printing non-command lines.
struct CmdState {
    allow_unsecure: bool = false,
    resume_token: u8[..256] = "",
    env_obj: i64 = -1,
    global_env_obj: i64 = -1,
    step_outputs_obj: i64 = -1,
    step_state_obj: i64 = -1,
    extra_paths_arr: i64 = -1,
}

fn process_output(p: val::Pool&, lg: logger::Logger&, st: CmdState&, raw: const u8[:]) {
    var pos: i64 = 0;
    while pos < raw.len {
        var nl = pos;
        while nl < raw.len && raw[nl] != '\n' { nl += 1; }
        var line = raw[pos..nl];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        pos = nl + 1;

        let pc = parse_line(p, line);
        if !pc.ok {
            logger::info(lg, str("  | ", line));
            continue;
        }
        let cmd = str(val::sget(p, pc.cmd));
        let arg = str(val::sget(p, pc.arg));

        if st.resume_token.len > 0 {
            if cmd == st.resume_token[..] {
                st.resume_token.clear();
                logger::info(lg, str("  ⚙  ", line));
            } else {
                logger::info(lg, str("  | ", line));
            }
            continue;
        }

        if cmd == "stop-commands" {
            st.resume_token.clear();
            if arg.len <= 256 { st.resume_token.append(arg); }
            logger::info(lg, str("  ⚙  ", line));
        } else if cmd == "add-mask" {
            logger::add_mask(lg, arg);
            logger::info(lg, "  ⚙  ***");
        } else if cmd == "set-env" {
            if !st.allow_unsecure {
                logger::err(lg, "The `set-env` command is disabled. Set ACTIONS_ALLOW_UNSECURE_COMMANDS=true to opt in.");
            } else {
                let name = str(val::obj_get_str(p, pc.kv_obj, "name"));
                if is_blocked_env_name(name) {
                    logger::err(lg, str("Can't store ", name, " using set-env"));
                } else if name.len > 0 {
                    if st.env_obj >= 0 { val::obj_set_str(p, st.env_obj, name, arg); }
                    if st.global_env_obj >= 0 { val::obj_set_str(p, st.global_env_obj, name, arg); }
                    logger::info(lg, str("  ⚙  ::set-env:: ", name, "=", arg));
                }
            }
        } else if cmd == "set-output" {
            let name = str(val::obj_get_str(p, pc.kv_obj, "name"));
            if name.len > 0 && st.step_outputs_obj >= 0 {
                val::obj_set_str(p, st.step_outputs_obj, name, arg);
            }
            logger::info(lg, str("  ⚙  ::set-output:: ", name, "=", arg));
        } else if cmd == "add-path" {
            if !st.allow_unsecure {
                logger::err(lg, "The `add-path` command is disabled. Set ACTIONS_ALLOW_UNSECURE_COMMANDS=true to opt in.");
            } else if arg.len > 0 && st.extra_paths_arr >= 0 {
                parse_path_file(p, str(arg, "\n"), st.extra_paths_arr);
                logger::info(lg, str("  ⚙  ::add-path:: ", arg));
            }
        } else if cmd == "save-state" {
            let name = str(val::obj_get_str(p, pc.kv_obj, "name"));
            if name.len > 0 && st.step_state_obj >= 0 {
                val::obj_set_str(p, st.step_state_obj, name, arg);
            }
            logger::debug(lg, str("  ::save-state:: ", name, "=", arg));
        } else if cmd == "debug" {
            logger::debug(lg, str("  ", arg));
        } else if cmd == "warning" {
            logger::warn(lg, str("  ", arg));
        } else if cmd == "error" {
            logger::err(lg, str("  ", arg));
        } else if cmd == "notice" {
            logger::info(lg, str("  ", arg));
        } else if cmd == "group" || cmd == "endgroup" {
            logger::debug(lg, str("  ", line));
        } else {
            logger::info(lg, str("  ", line));
        }
    }
}

// Incrementally feed streaming bytes into a line buffer, processing every complete line immediately.
fn feed_stream_lines(p: val::Pool&, lg: logger::Logger&, st: CmdState&, line_buf: u8[>..]&, chunk: const u8[:]) {
    if chunk.len == 0 { return; }
    line_buf.append(chunk);
    var last_nl: i64 = -1;
    var i = line_buf.len - 1;
    while i >= 0 {
        if line_buf[i] == '\n' { last_nl = i; break; }
        i -= 1;
    }
    if last_nl >= 0 {
        let ready = str(line_buf[..last_nl + 1]);
        let rem = str(line_buf[last_nl + 1..]);
        line_buf.clear();
        line_buf.append(rem);
        process_output(p, lg, st, ready);
    }
}

// Flush any trailing partial line without a final newline when the stream closes.
fn flush_stream_lines(p: val::Pool&, lg: logger::Logger&, st: CmdState&, line_buf: u8[>..]&) {
    if line_buf.len == 0 { return; }
    let rem = str(line_buf);
    line_buf.clear();
    process_output(p, lg, st, rem);
}
