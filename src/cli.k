namespace cli;

import std;
import os;
import net;
import .val;
import .crypto;
import .glob;
import .model;
import .planner;
import .schema;
import .docker;
import .docker_auth;
import .logger;
import .artifacts;
import .artifactcache;
import .runner_env;
import .runner;

let VERSION = "0.2.84-kact";

// Expand $VAR / ${VAR} in a string using process environment.
fn expand_env_vars(s: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '$' && i + 1 < s.len {
            if s[i + 1] == '{' {
                let end = find(s[i + 2..], "}");
                if end >= 0 {
                    let vname = s[i + 2..i + 2 + end];
                    var val_b: u8[>..] = [];
                    if env(vname, val_b) { out.append(val_b); }
                    i = i + 2 + end + 1;
                    continue;
                }
            } else {
                var j = i + 1;
                while j < s.len && ((s[j] >= 'a' && s[j] <= 'z') || (s[j] >= 'A' && s[j] <= 'Z') || (s[j] >= '0' && s[j] <= '9') || s[j] == '_') {
                    j += 1;
                }
                if j > i + 1 {
                    var val_b: u8[>..] = [];
                    if env(s[i + 1..j], val_b) { out.append(val_b); }
                    i = j;
                    continue;
                }
            }
        }
        out.push(s[i]);
        i += 1;
    }
}

// Parse godotenv-compatible files (.env, .secrets, .vars, .input) including multiline quoted values & `export`.
fn read_dotenv_file(p: val::Pool&, path: const u8[:], target_obj: i64, uppercase_keys: bool) -> bool {
    var data: u8[>..] = [];
    if !read_file(path, data) { return false; }
    var i: i64 = 0;
    while i < data.len {
        // Skip whitespace and empty/comment lines
        while i < data.len && (data[i] == ' ' || data[i] == '\t' || data[i] == '\r' || data[i] == '\n') { i += 1; }
        if i >= data.len { break; }
        if data[i] == '#' {
            while i < data.len && data[i] != '\n' { i += 1; }
            continue;
        }
        // Optional `export `
        if starts_with(data[i..], "export ") || starts_with(data[i..], "export\t") {
            i += 7;
            while i < data.len && (data[i] == ' ' || data[i] == '\t') { i += 1; }
        }
        // Key up to '=' or ':'
        let ks = i;
        while i < data.len && data[i] != '=' && data[i] != ':' && data[i] != '\n' { i += 1; }
        if i >= data.len || data[i] == '\n' { i += 1; continue; }
        let raw_k = trim(data[ks..i]);
        let sep = data[i];
        i += 1;
        while i < data.len && (data[i] == ' ' || data[i] == '\t') { i += 1; }

        var val_b: u8[>..] = [];
        if i < data.len && (data[i] == '"' || data[i] == '\'') {
            let q = data[i];
            i += 1;
            while i < data.len && data[i] != q {
                if q == '"' && data[i] == '\\' && i + 1 < data.len {
                    let nx = data[i + 1];
                    if nx == 'n' { val_b.push('\n'); i += 2; }
                    else if nx == 'r' { val_b.push('\r'); i += 2; }
                    else if nx == 't' { val_b.push('\t'); i += 2; }
                    else if nx == '"' || nx == '\\' || nx == '$' { val_b.push(nx); i += 2; }
                    else { val_b.push(data[i]); i += 1; }
                } else {
                    val_b.push(data[i]);
                    i += 1;
                }
            }
            if i < data.len && data[i] == q { i += 1; }
            while i < data.len && data[i] != '\n' { i += 1; }
        } else {
            let vs = i;
            while i < data.len && data[i] != '\n' { i += 1; }
            var vline = data[vs..i];
            if vline.len > 0 && vline[vline.len - 1] == '\r' { vline = vline[..vline.len - 1]; }
            // Strip inline comment preceded by space
            let hpos = find(vline, " #");
            if hpos >= 0 { vline = vline[..hpos]; }
            val_b.append(trim(vline));
        }
        let _ = sep;
        if raw_k.len > 0 {
            if uppercase_keys {
                var uk: u8[>..] = [];
                for c in raw_k {
                    if c >= 'a' && c <= 'z' { uk.push(c - 32); }
                    else { uk.push(c); }
                }
                val::obj_set_str(p, target_obj, uk, val_b);
            } else {
                val::obj_set_str(p, target_obj, raw_k, val_b);
            }
        }
    }
    return true;
}

// Read .actrc file lines into ValPool array of tokens.
fn read_actrc_file(p: val::Pool&, path: const u8[:], expand_env: bool, out_arr: i64) {
    var data: u8[>..] = [];
    if !read_file(path, data) { return; }
    var pos: i64 = 0;
    while pos < data.len {
        var nl = pos;
        while nl < data.len && data[nl] != '\n' { nl += 1; }
        var line = trim(data[pos..nl]);
        pos = nl + 1;
        if line.len == 0 || line[0] == '#' { continue; }
        var expanded: u8[>..] = [];
        if expand_env {
            expand_env_vars(line, expanded);
        } else {
            expanded.append(line);
        }
        let words = docker::split_shell_words(p, expanded);
        let n = val::arr_len(p, words);
        for i in n {
            val::arr_push(p, out_arr, val::arr_get(p, words, i));
        }
    }
}

// Check if `path` lexically inside `workdir` resolves via symlinks to a location outside `workdir`
// (exact parity with upstream-act/cmd/project_files.go escapesWorkdir).
fn escapes_workdir(workdir: const u8[:], path: const u8[:]) -> bool {
    if path.len == 0 { return false; }
    let abs_wd = val::path_abs(workdir);
    let abs_p = val::path_abs(path);
    if abs_p != abs_wd && !starts_with(abs_p, str(abs_wd, "/")) {
        return false; // Explicitly outside workdir -> trusted as given
    }
    var real_p: u8[>..] = [];
    if !realpath(abs_p, real_p) { return false; }
    var real_wd: u8[>..] = [];
    if !realpath(abs_wd, real_wd) { return true; }
    let rwd = val::path_clean(real_wd);
    let rp = val::path_clean(real_p);
    return rp != rwd && !starts_with(rp, str(rwd, "/"));
}

fn read_project_dotenv_file(p: val::Pool&, workdir: const u8[:], path: const u8[:], target_obj: i64, uppercase_keys: bool) -> bool {
    if escapes_workdir(workdir, path) {
        write_stderr(str("WARN Ignoring ", path, ": it links to a file outside ", workdir, "\n"));
        return false;
    }
    return read_dotenv_file(p, path, target_obj, uppercase_keys);
}

// Short flag classification matching nektos/act Cobra/pflag definitions.
fn is_short_bool_flag(c: u8) -> bool {
    return c == 'l' || c == 'g' || c == 'h' || c == 'b' || c == 'r' ||
           c == 'p' || c == 'n' || c == 'v' || c == 'q' || c == 'w';
}

fn is_short_value_flag(c: u8) -> bool {
    return c == 'a' || c == 'C' || c == 'e' || c == 'j' || c == 'P' || c == 's' || c == 'W';
}

// Expand pflag-compatible bundled/attached short flags (e.g. `-rq` -> `-r`, `-q`;
// `-Pubuntu-latest=node:24` -> `-P`, `ubuntu-latest=node:24`; `-P=foo=bar` -> `-P`, `foo=bar`).
fn expand_short_flag_token(p: val::Pool&, raw: const u8[:], out_arr: i64) {
    if raw.len <= 2 || raw[0] != '-' || raw[1] == '-' {
        val::arr_push(p, out_arr, val::new_str(p, raw));
        return;
    }
    var k: i64 = 1;
    while k < raw.len {
        let ch = raw[k];
        if is_short_bool_flag(ch) {
            var sf: u8[>..] = [];
            sf.push('-'); sf.push(ch);
            if k + 1 < raw.len && raw[k + 1] == '=' {
                sf.append(raw[k + 1..]);
                val::arr_push(p, out_arr, val::new_str(p, sf));
                return;
            }
            val::arr_push(p, out_arr, val::new_str(p, sf));
            k += 1;
        } else if is_short_value_flag(ch) {
            var sf: u8[>..] = [];
            sf.push('-'); sf.push(ch);
            val::arr_push(p, out_arr, val::new_str(p, sf));
            if k + 1 < raw.len {
                let vstart = if raw[k + 1] == '=' { k + 2 } else { k + 1 };
                val::arr_push(p, out_arr, val::new_str(p, raw[vstart..]));
            }
            return;
        } else {
            // Unknown short flag -> pass through verbatim so unknown-flag error triggers
            val::arr_push(p, out_arr, val::new_str(p, raw));
            return;
        }
    }
}

fn is_safe_project_bool_flag(flag: const u8[:]) -> bool {
    return flag == "-r" || flag == "--reuse" || flag == "-v" || flag == "--verbose" ||
           flag == "-q" || flag == "--quiet" || flag == "-n" || flag == "--dryrun" ||
           flag == "--json" || flag == "--no-recurse" || flag == "--strict" ||
           flag == "--detect-event" || flag == "--no-cache-server" || flag == "--use-gitignore" ||
           flag == "--log-prefix-job-id" || flag == "--rm" || flag == "--rebuild" || flag == "-p" || flag == "--pull";
}

fn is_safe_project_actrc_flag(flag: const u8[:], val_s: const u8[:], has_val: bool) -> bool {
    if is_safe_project_bool_flag(flag) {
        return !has_val || val_s == "true" || val_s == "false";
    }
    if flag == "-W" || flag == "--workflows" || flag == "-j" || flag == "--job" ||
       flag == "-a" || flag == "--actor" || flag == "--defaultbranch" ||
       flag == "--remote-name" || flag == "--container-architecture" ||
       flag == "--matrix" || flag == "--github-instance" || flag == "-e" || flag == "--eventpath" ||
       flag == "--concurrent-jobs" {
        return has_val;
    }
    if flag == "-P" || flag == "--platform" {
        if !has_val { return false; }
        let eq = find(val_s, "=");
        let img = if eq >= 0 { trim(val_s[eq + 1..]) } else { trim(val_s) };
        if val::eq_fold(img, "-self-hosted") || find(val_s, "-self-hosted") >= 0 { return false; }
        return true;
    }
    if flag == "--env" || flag == "--var" || flag == "--input" {
        return has_val && find(val_s, "=") > 0;
    }
    if flag == "--secret-file" || flag == "--env-file" || flag == "--var-file" || flag == "--input-file" {
        if !has_val || starts_with(val_s, "/") || find(val_s, "..") >= 0 { return false; }
        return true;
    }
    return false;
}

// Read untrusted project .actrc keeping only allowlisted single-flag lines (including pflag short clusters/attached values).
fn read_untrusted_project_actrc(p: val::Pool&, path: const u8[:], out_arr: i64) {
    var data: u8[>..] = [];
    if !read_file(path, data) { return; }
    var pos: i64 = 0;
    while pos < data.len {
        var nl = pos;
        while nl < data.len && data[nl] != '\n' { nl += 1; }
        var line = trim(data[pos..nl]);
        pos = nl + 1;
        if line.len == 0 || line[0] == '#' { continue; }
        let words = docker::split_shell_words(p, line);
        let wn = val::arr_len(p, words);
        if wn == 0 || wn > 2 { continue; }
        let w0 = str(val::as_str(p, val::arr_get(p, words, 0)));
        if !starts_with(w0, "-") || w0 == "-" { continue; }

        // Handle long flags (--flag / --flag=val)
        if starts_with(w0, "--") {
            let eq = find(w0, "=");
            if wn == 1 {
                if eq > 0 {
                    let fl = w0[..eq];
                    let vl = w0[eq + 1..];
                    if is_safe_project_actrc_flag(fl, vl, true) {
                        val::arr_push(p, out_arr, val::new_str(p, w0));
                    }
                } else {
                    if is_safe_project_bool_flag(w0) {
                        val::arr_push(p, out_arr, val::new_str(p, w0));
                    }
                }
            } else {
                if eq > 0 || is_safe_project_bool_flag(w0) { continue; }
                let w1 = str(val::as_str(p, val::arr_get(p, words, 1)));
                if is_safe_project_actrc_flag(w0, w1, true) {
                    val::arr_push(p, out_arr, val::new_str(p, w0));
                    val::arr_push(p, out_arr, val::new_str(p, w1));
                }
            }
            continue;
        }

        // Handle short flags: single (`-r`, `-P val`, `-P=val`, `-Pval`) or safe bool cluster (`-rq`)
        let expanded = val::new_arr(p);
        expand_short_flag_token(p, w0, expanded);
        let en = val::arr_len(p, expanded);
        if wn == 2 {
            // Only valid if expanded is a single value flag (or safe bools + trailing value flag with no attached val)
            if en == 0 { continue; }
            let last_tok = str(val::as_str(p, val::arr_get(p, expanded, en - 1)));
            if last_tok.len != 2 || last_tok[0] != '-' || !is_short_value_flag(last_tok[1]) { continue; }
            var all_ok = true;
            for ei in en - 1 {
                let bt = val::as_str(p, val::arr_get(p, expanded, ei));
                if !is_safe_project_bool_flag(bt) { all_ok = false; break; }
            }
            let w1 = str(val::as_str(p, val::arr_get(p, words, 1)));
            if !all_ok || !is_safe_project_actrc_flag(last_tok, w1, true) { continue; }
            for ei in en { val::arr_push(p, out_arr, val::arr_get(p, expanded, ei)); }
            val::arr_push(p, out_arr, val::new_str(p, w1));
        } else {
            // wn == 1: either all safe bools (e.g. `-rq`, `-p=false`) or safe bools + value flag with attached value (e.g. `-Pubuntu=img`, `-P=ubuntu=img`)
            var all_ok = en > 0;
            var ei: i64 = 0;
            while ei < en {
                let tok = str(val::as_str(p, val::arr_get(p, expanded, ei)));
                let teq = find(tok, "=");
                if teq > 0 {
                    if !is_safe_project_actrc_flag(tok[..teq], tok[teq + 1..], true) { all_ok = false; break; }
                    ei += 1;
                } else if tok.len == 2 && tok[0] == '-' && is_short_value_flag(tok[1]) {
                    if ei + 1 >= en { all_ok = false; break; }
                    let nxt_v = str(val::as_str(p, val::arr_get(p, expanded, ei + 1)));
                    if !is_safe_project_actrc_flag(tok, nxt_v, true) { all_ok = false; break; }
                    ei += 2;
                } else if is_safe_project_bool_flag(tok) {
                    ei += 1;
                } else {
                    all_ok = false;
                    break;
                }
            }
            if all_ok {
                for fi in en { val::arr_push(p, out_arr, val::arr_get(p, expanded, fi)); }
            }
        }
    }
}

fn parse_kv_arg(p: val::Pool&, target_obj: i64, raw: const u8[:], fallback_from_env: bool, is_secret: bool) {
    let eq = find(raw, "=");
    if eq > 0 {
        var k: u8[>..] = [];
        if is_secret {
            for c in raw[..eq] {
                if c >= 'a' && c <= 'z' { k.push(c - 32); } else { k.push(c); }
            }
        } else {
            k.append(raw[..eq]);
        }
        val::obj_set_str(p, target_obj, k, raw[eq + 1..]);
    } else if raw.len > 0 && fallback_from_env {
        var k: u8[>..] = [];
        if is_secret {
            for c in raw {
                if c >= 'a' && c <= 'z' { k.push(c - 32); } else { k.push(c); }
            }
        } else {
            k.append(raw);
        }
        var ev: u8[>..] = [];
        if env(k, ev) && ev.len > 0 {
            val::obj_set_str(p, target_obj, k, ev);
        } else if is_secret && is_tty(0) {
            write_stdout(str("Provide value for '", k, "': "));
            flush_stdout();
            var pw: u8[>..] = [];
            if read_line_noecho(pw) {
                write_stdout("\n");
                val::obj_set_str(p, target_obj, k, trim(pw));
            }
        }
    }
}

// Compute a deterministic SHA-256 fingerprint of all non-ignored files in `workdir` (for `--watch`).
fn compute_workspace_fingerprint(workdir: const u8[:], use_gitignore: bool) -> u8[>..] {
    var gi: u8[>..] = [];
    if use_gitignore {
        let _ = read_file(val::path_join(workdir, ".gitignore"), gi);
    }
    var rel_buf: u8[>..] = [];
    var s_off: i64[>..<] = [];
    var s_len: i64[>..<] = [];
    s_off.push(0); s_len.push(0);

    var rec_buf: u8[>..] = [];
    var rec_off: i64[>..] = [];
    var rec_len: i64[>..] = [];

    while s_off.len > 0 {
        let o = s_off.pop();
        let l = s_len.pop();
        let rel = rel_buf[o..o + l];
        let full = if rel.len == 0 { str(workdir) } else { val::path_join(workdir, rel) };
        var listing: u8[>..] = [];
        if !list_dir(full, listing) { continue; }
        var pos: i64 = 0;
        while pos < listing.len {
            var nl = pos;
            while nl < listing.len && listing[nl] != '\n' { nl += 1; }
            if nl > pos {
                let nm = listing[pos..nl];
                if nm == ".git" { pos = nl + 1; continue; }
                let crel = if rel.len == 0 { str(nm) } else { str(rel, "/", nm) };
                let cfull = val::path_join(workdir, crel);
                let ck = stat_kind(cfull, false);
                if gi.len > 0 && glob::gitignore_match_lines(gi, crel, ck == 2) {
                    pos = nl + 1;
                    continue;
                }
                if ck == 2 {
                    let co = rel_buf.len;
                    rel_buf.append(crel);
                    s_off.push(co); s_len.push(crel.len);
                } else if ck == 1 {
                    let sz = stat_size(cfull, false);
                    let mt = stat_mtime(cfull, false);
                    let ro = rec_buf.len;
                    format(rec_buf, crel, "\0", sz, "\0", mt, "\n");
                    rec_off.push(ro);
                    rec_len.push(rec_buf.len - ro);
                }
            }
            pos = nl + 1;
        }
    }

    var ord: i64[>..] = [];
    for i in rec_off.len { ord.push(i); }
    sort(ord) { a, b =>
        compare(rec_buf[rec_off[a]..rec_off[a] + rec_len[a]],
                rec_buf[rec_off[b]..rec_off[b] + rec_len[b]]) < 0
    };
    var hasher = crypto::sha256_init();
    for idx in ord {
        crypto::sha256_update(hasher, rec_buf[rec_off[idx]..rec_off[idx] + rec_len[idx]]);
    }
    let dig = crypto::sha256_final(hasher);
    var hex: u8[>..] = [];
    crypto::hex_encode(dig[..], hex);
    return hex;
}

// Interactive first-run default image prompt (matching upstream-act/cmd/root.go:753).
fn prompt_default_image_if_needed(p: val::Pool&, cfg: runner_env::Config&, actrc_path: const u8[:]) {
    if !is_tty(0) || actrc_path.len == 0 { return; }
    write_stdout("? Please choose the default image you want to use with act:\n");
    write_stdout("  1) Micro  - node:16-buster-slim (~200MB)\n");
    write_stdout("  2) Medium - catthehacker/ubuntu:act-latest (~500MB) [default]\n");
    write_stdout("  3) Large  - catthehacker/ubuntu:full-latest (~17GB)\n");
    write_stdout("Enter choice [1-3] (default 2): ");
    flush_stdout();
    var line: u8[>..] = [];
    let _ = read_line(line);
    let ch = trim(line);
    var img = "catthehacker/ubuntu:act-latest";
    var img22 = "catthehacker/ubuntu:act-22.04";
    if ch == "1" || val::eq_fold(ch, "micro") {
        img = "node:16-buster-slim";
        img22 = "node:16-bullseye-slim";
    } else if ch == "3" || val::eq_fold(ch, "large") {
        img = "catthehacker/ubuntu:full-latest";
        img22 = "catthehacker/ubuntu:full-22.04";
    }
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-latest", img);
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-22.04", img22);
    let _ = val::mkdir_all(val::path_dir(actrc_path));
    let saved = str("-P ubuntu-latest=", img, "\n-P ubuntu-22.04=", img22, "\n");
    let _ = write_file(actrc_path, saved);
}

fn print_man_page() {
    var m: u8[>..] = [];
    m.append(".TH KACT 1 \"\" \"kact ");
    m.append(VERSION);
    m.append("\" \"User Commands\"\n");
    m.append(".SH NAME\nkact \\- Run GitHub Actions locally (pure K implementation of nektos/act)\n");
    m.append(".SH SYNOPSIS\n.B kact\n[\\fIEVENT\\fR] [\\fIFLAGS\\fR]\n");
    m.append(".SH DESCRIPTION\nRun GitHub Actions locally by specifying the event name (e.g. \\fBpush\\fR) or a job filter with \\fB\\-j\\fR.\n");
    m.append(".SH OPTIONS\n");
    print_options(m, "man");
    m.append(".SH SEE ALSO\n.BR docker (1), git (1)\n");
    write_stdout(m);
}

fn print_help() {
    var out = str("Run GitHub Actions locally.\n\nUsage:\n  kact [event] [flags]\n\nFlags:\n");
    print_options(out, "help");
    write_stdout(out);
}

fn print_list_options() {
    var out = str("[");
    print_options(out, "json");
    out.append("]\n");
    write_stdout(out);
}

fn option(out: u8[>..]&, mode: const u8[:], short: const u8[:], name: const u8[:],
          kind: const u8[:], initial: const u8[:], description: const u8[:]) {
    if mode == "bool" {
        if kind == "bool" {
            format(out, " --", name, " ");
            if short.len > 0 { format(out, short, " "); }
        }
        return;
    }
    if mode == "json" {
        if out.len > 1 { out.push(','); }
        format(out, "{\"name\":\"", name, "\",\"default\":\"", initial, "\",\"type\":\"", kind, "\"}");
        return;
    }
    var label: u8[>..] = [];
    if short.len > 0 { format(label, short, ", "); }
    else if mode == "help" { label.append("    "); }
    format(label, "--", name);
    if kind != "bool" { format(label, " ", kind); }
    if mode == "man" {
        out.append(".TP\n.B ");
        val::replace_all(label, "-", "\\-", out);
        out.push('\n');
    } else {
        format(out, "  ", label);
        if label.len >= 39 { out.append("\n  "); label.clear(); }
        for i in label.len..40 { out.push(' '); }
    }
    out.append(description);
    if initial.len > 0 && initial != "false" && initial != "[]" {
        format(out, " (default ", initial, ")");
    }
    out.push('\n');
}

fn print_options(out: u8[>..]&, mode: const u8[:]) {
    option(out, mode, "", "action-cache-path", "string", "", "Directory for downloaded actions");
    option(out, mode, "", "action-offline-mode", "bool", "false", "Prefer cached actions and images");
    option(out, mode, "-a", "actor", "string", "nektos/act", "user that triggered the event");
    option(out, mode, "", "artifact-server-addr", "string", "", "Address for the artifact server");
    option(out, mode, "", "artifact-server-path", "string", "", "Enable artifact storage in this directory");
    option(out, mode, "", "artifact-server-port", "int", "34567", "Port for the artifact server");
    option(out, mode, "-b", "bind", "bool", "false", "bind working directory to container, rather than copy");
    option(out, mode, "", "bug-report", "bool", "false", "Display system information for bug report");
    option(out, mode, "", "cache-server-addr", "string", "", "Address for the cache server");
    option(out, mode, "", "cache-server-external-url", "string", "", "Cache URL advertised to jobs");
    option(out, mode, "", "cache-server-path", "string", "", "Directory for cached files");
    option(out, mode, "", "cache-server-port", "int", "0", "Port for the cache server");
    let hw = hardware_threads();
    option(out, mode, "", "concurrent-jobs", "int", str(if hw < 1 { 1 } else if hw > 8 { 8 } else { hw }), "Limit simultaneous jobs and matrix entries");
    option(out, mode, "", "container-architecture", "string", "", "Docker platform such as linux/amd64");
    option(out, mode, "", "container-cap-add", "stringArray", "[]", "Add a container capability");
    option(out, mode, "", "container-cap-drop", "stringArray", "[]", "Drop a container capability");
    option(out, mode, "", "container-daemon-socket", "string", "", "Docker socket path or - to disable mounting");
    option(out, mode, "", "container-options", "string", "", "Extra Docker options");
    option(out, mode, "", "container-options-policy", "string", "auto", "Workflow container policy (auto, restrict, allow)");
    option(out, mode, "", "defaultbranch", "string", "", "Default Git branch");
    option(out, mode, "", "detect-event", "bool", "false", "Select the first available workflow event");
    option(out, mode, "-C", "directory", "string", ".", "working directory");
    option(out, mode, "-n", "dryrun", "bool", "false", "disable container creation, validates only workflow correctness");
    option(out, mode, "", "env", "stringArray", "[]", "env to make available to actions (e.g. --env myenv=foo)");
    option(out, mode, "", "env-file", "string", ".env", "environment file to read");
    option(out, mode, "-e", "eventpath", "string", "", "path to event JSON file");
    option(out, mode, "", "github-instance", "string", "github.com", "GitHub hostname");
    option(out, mode, "-g", "graph", "bool", "false", "draw workflows");
    option(out, mode, "-h", "help", "bool", "false", "Show this help");
    option(out, mode, "", "input", "stringArray", "[]", "action input to make available (e.g. --input myinput=foo)");
    option(out, mode, "", "input-file", "string", ".input", "input file to read");
    option(out, mode, "", "insecure-secrets", "bool", "false", "Disable log masking and expose secret values");
    option(out, mode, "-j", "job", "string", "", "Run a job and its dependencies");
    option(out, mode, "", "json", "bool", "false", "Output logs in json format");
    option(out, mode, "-l", "list", "bool", "false", "list workflows");
    option(out, mode, "", "list-options", "bool", "false", "Print a json structure of compatible options");
    option(out, mode, "", "local-repository", "stringArray", "[]", "Replace repository@ref with local folder");
    option(out, mode, "", "log-prefix-job-id", "bool", "false", "Prefix logs with the job ID");
    option(out, mode, "", "man-page", "bool", "false", "Print a generated manual page to stdout");
    option(out, mode, "", "matrix", "stringArray", "[]", "Select matrix entries (KEY:VALUE)");
    option(out, mode, "", "network", "string", "host", "Sets a docker network name");
    option(out, mode, "", "no-cache-server", "bool", "false", "Disable cache server");
    option(out, mode, "", "no-recurse", "bool", "false", "Disable recursive workflow discovery");
    option(out, mode, "", "no-skip-checkout", "bool", "false", "Use actions/checkout instead of local copy");
    option(out, mode, "-P", "platform", "stringArray", "[]", "Map a runner label to an image (LABEL=IMAGE)");
    option(out, mode, "", "privileged", "bool", "false", "use privileged mode");
    option(out, mode, "-p", "pull", "bool", "true", "pull docker image(s) even if already present");
    option(out, mode, "-q", "quiet", "bool", "false", "disable logging of output from steps");
    option(out, mode, "", "rebuild", "bool", "true", "rebuild local action docker image(s)");
    option(out, mode, "", "remote-name", "string", "origin", "Git remote used to determine the repository");
    option(out, mode, "", "replace-ghe-action-token-with-github-com", "string", "", "Token for replacement actions");
    option(out, mode, "", "replace-ghe-action-with-github-com", "stringArray", "[]", "Fetch this enterprise action from github.com");
    option(out, mode, "-r", "reuse", "bool", "false", "don't remove container(s) on completed workflow(s)");
    option(out, mode, "", "rm", "bool", "false", "automatically remove container(s)/volume(s) after failure");
    option(out, mode, "-s", "secret", "stringArray", "[]", "Supply a secret (KEY or KEY=VALUE)");
    option(out, mode, "", "secret-file", "string", ".secrets", "file with list of secrets");
    option(out, mode, "", "strict", "bool", "false", "Enforce workflow schema validation before running");
    option(out, mode, "", "trust-project-actrc", "bool", "false", "Allow all flags from the project .actrc");
    option(out, mode, "", "use-gitignore", "bool", "true", "Respect .gitignore when copying and watching");
    option(out, mode, "", "use-new-action-cache", "bool", "false", "Compatibility flag for the built-in action cache");
    option(out, mode, "", "userns", "string", "", "Docker user namespace mode");
    option(out, mode, "", "validate", "bool", "false", "Check workflow schemas and exit");
    option(out, mode, "", "var", "stringArray", "[]", "variable to make available to actions");
    option(out, mode, "", "var-file", "string", ".vars", "file with list of vars");
    option(out, mode, "-v", "verbose", "bool", "false", "verbose output");
    option(out, mode, "", "version", "bool", "false", "version for kact");
    option(out, mode, "-w", "watch", "bool", "false", "Reload workflows on workspace changes");
    option(out, mode, "-W", "workflows", "string", "./.github/workflows/", "path to workflow file(s)");
}

fn print_bug_report(p: val::Pool&) {
    var hos: u8[>..] = [];
    var harch: u8[>..] = [];
    host_os(hos);
    host_arch(harch);
    var out: u8[>..] = [];
    format(out, "act version:            ", VERSION, "\n");
    format(out, "GOOS:                   ", hos, "\n");
    format(out, "GOARCH:                 ", harch, "\n");
    var dh: u8[>..] = [];
    if env("DOCKER_HOST", dh) && dh.len > 0 {
        format(out, "Docker host:            ", dh, "\n");
    } else {
        out.append("Docker host:            DOCKER_HOST environment variable is not set\n");
    }
    let ep, ok = docker::detect_endpoint("");
    if ok {
        let info = docker::info(ep, p);
        if info >= 0 {
            out.append("Docker Engine:\n");
            format(out, "\tEngine version:         ", val::obj_get_str(p, info, "ServerVersion"), "\n");
            format(out, "\tOS:                     ", val::obj_get_str(p, info, "OperatingSystem"), "\n");
            format(out, "\tOS arch:                ", val::obj_get_str(p, info, "Architecture"), "\n");
        }
    }
    write_stdout(out);
}

fn print_list_plan(p: const val::Pool&, ms: const model::Store&, plan: const planner::Plan&) {
    var out: u8[>..] = [];
    out.append("Stage  Job ID                Job name              Workflow name         Workflow file         Events\n");
    for s_idx in plan.stages.len {
        let st = plan.stages[s_idx];
        for r_off in st.run_count {
            let r = plan.runs[st.run_start + r_off];
            let wf = ms.workflows[r.wf_id];
            let job = ms.jobs[r.job_id];
            let evs = model::workflow_events(p, wf);
            var ev_s: u8[>..] = [];
            for ei in evs.len {
                if ei > 0 { ev_s.push(','); }
                ev_s.append(val::sget(p, evs[ei]));
            }
            format(out, s_idx, "      ", val::sget(p, job.job_id), "  ", val::sget(p, job.name), "  ",
                   val::sget(p, wf.name), "  ", val::sget(p, wf.file), "  ", ev_s, "\n");
        }
    }
    write_stdout(out);
}

fn print_graph_plan(p: const val::Pool&, ms: const model::Store&, plan: const planner::Plan&) {
    var out: u8[>..] = [];
    for s_idx in plan.stages.len {
        if s_idx > 0 {
            out.append("        |\n        v\n");
        }
        let st = plan.stages[s_idx];
        for r_off in st.run_count {
            let r = plan.runs[st.run_start + r_off];
            let job = ms.jobs[r.job_id];
            let jn = val::sget(p, job.name);
            out.append("+----------------------+\n");
            format(out, "| ", jn, " |\n");
            out.append("+----------------------+\n");
        }
    }
    write_stdout(out);
}

fn parse_bool_val(s: const u8[:]) -> bool {
    return val::eq_fold(s, "true") || s == "1" || val::eq_fold(s, "yes") || val::eq_fold(s, "t");
}

// During the trust scan, a value such as "--trust-project-actrc" must
// remain an argument to the preceding option, even in a short flag cluster.
fn takes_next_value(arg: const u8[:], bools: const u8[:]) -> bool {
    if !starts_with(arg, "-") || find(arg, "=") >= 0 { return false; }
    if starts_with(arg, "--") { return find(bools, str(" ", arg, " ")) < 0; }
    for i in 1..arg.len {
        if is_short_value_flag(arg[i]) { return i + 1 == arg.len; }
        if !is_short_bool_flag(arg[i]) { break; }
    }
    return false;
}

// Main CLI entrypoint. Returns process exit code.
fn run_cli(raw_args: u8[:][:]) -> i32 {
    install_cancel_handlers();
    while !is_cancelled() {
        // Each pass owns its pool, model and servers. Reload config, workflow
        // definitions and the dependency plan together, even after a parse error.
        var watch = WatchState { .. };
        let code = run_once(raw_args, watch);
        if watch.directory.len == 0 { return code; }
        while !is_cancelled() {
            sleep_ms(200);
            if is_cancelled() { break; }
            if compute_workspace_fingerprint(watch.directory, watch.use_gitignore) != watch.fingerprint {
                write_stderr("Change detected, re-running workflows...\n");
                break;
            }
        }
    }
    return 130;
}

root struct WatchState {
    directory: u8[>..] = [],
    fingerprint: u8[>..] = [],
    use_gitignore: bool = true,
}

fn run_once(raw_args: u8[:][:], watch: WatchState&) -> i32 {
    var p = val::Pool { .. };
    var ms = model::Store { .. };
    var cfg = runner_env::Config { .. };
    runner_env::init_config(p, cfg);

    // Defaults matching nektos/act CLI
    cfg.force_pull = true;
    cfg.force_rebuild = true;
    cfg.auto_remove = false;
    cfg.network_mode.append("host");
    let hw = hardware_threads();
    cfg.concurrent_jobs = if hw > 0 && hw <= 8 { hw as! i32 } else if hw > 8 { 8 } else { 1 };

    // Default platform mappings (can be overridden by .actrc or -P)
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-latest", "catthehacker/ubuntu:act-latest");
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-22.04", "catthehacker/ubuntu:act-22.04");
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-20.04", "catthehacker/ubuntu:act-20.04");
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-18.04", "catthehacker/ubuntu:act-18.04");
    val::obj_set_str(p, cfg.platforms_obj, "self-hosted", "-self-hosted");

    // Check early if --help / -h / --version / --trust-project-actrc passed on CLI
    var trust_project_actrc = false;
    var cli_trust_set = false;
    var bools: u8[>..] = [];
    print_options(bools, "bool");
    var skip_value = false;
    for i in 1..raw_args.len {
        let a = raw_args[i];
        if skip_value { skip_value = false; continue; }
        if a == "--" { break; }
        skip_value = takes_next_value(a, bools);
        if a == "-h" || a == "--help" { print_help(); return 0; }
        if a == "--version" { write_stdout(str("kact version ", VERSION, "\n")); return 0; }
        if a == "--trust-project-actrc" { trust_project_actrc = true; cli_trust_set = true; }
        else if starts_with(a, "--trust-project-actrc=") {
            trust_project_actrc = parse_bool_val(a[22..]);
            cli_trust_set = true;
        }
    }

    // Build combined arg list: user .actrc -> project .actrc -> CLI args
    let all_args = val::new_arr(p);
    var home_dir: u8[>..] = [];
    let has_home = env("HOME", home_dir) && home_dir.len > 0;
    var xdg_cfg: u8[>..] = [];
    let has_xdg = env("XDG_CONFIG_HOME", xdg_cfg) && xdg_cfg.len > 0;

    // 1. User config files
    var had_user_actrc = false;
    var default_actrc_path: u8[>..] = [];
    if has_xdg {
        let xp = val::path_join(xdg_cfg, "act/actrc");
        default_actrc_path = copy(xp);
        if file_exists(xp) { had_user_actrc = true; }
        read_actrc_file(p, xp, true, all_args);
    }
    if has_home {
        let hp = val::path_join(home_dir, ".actrc");
        if default_actrc_path.len == 0 { default_actrc_path = val::path_join(home_dir, ".config/act/actrc"); }
        if file_exists(hp) || file_exists(default_actrc_path) { had_user_actrc = true; }
        if !has_xdg { read_actrc_file(p, default_actrc_path, true, all_args); }
        read_actrc_file(p, hp, true, all_args);
    }
    // Check if user config enabled --trust-project-actrc
    if !cli_trust_set {
        let un = val::arr_len(p, all_args);
        skip_value = false;
        for ui in un {
            let ua = val::as_str(p, val::arr_get(p, all_args, ui));
            if skip_value { skip_value = false; continue; }
            if ua == "--" { break; }
            skip_value = takes_next_value(ua, bools);
            if ua == "--trust-project-actrc" { trust_project_actrc = true; }
            else if starts_with(ua, "--trust-project-actrc=") { trust_project_actrc = parse_bool_val(ua[22..]); }
        }
    }

    // 2. Project ./.actrc (unless same file as ~/.actrc or symlink escaping workdir)
    var cur_wd: u8[>..] = [];
    cwd(cur_wd);
    let proj_actrc = val::path_join(cur_wd, ".actrc");
    let home_actrc = if has_home { val::path_join(home_dir, ".actrc") } else { str("") };
    if proj_actrc != home_actrc && file_exists(proj_actrc) && !escapes_workdir(cur_wd, proj_actrc) {
        if trust_project_actrc {
            read_actrc_file(p, proj_actrc, true, all_args);
        } else {
            read_untrusted_project_actrc(p, proj_actrc, all_args);
        }
    }

    // 3. CLI arguments (override .actrc)
    for i in 1..raw_args.len {
        val::arr_push(p, all_args, val::new_str(p, raw_args[i]));
    }

    // CLI option variables
    var workdir = str(".");
    var wf_path = str("./.github/workflows/");
    var job_filter: u8[>..] = [];
    var event_arg: u8[>..] = [];
    var flag_list = false;
    var flag_graph = false;
    var flag_validate = false;
    var flag_strict = false;
    var flag_bug_report = false;
    var flag_man_page = false;
    var flag_list_options = false;
    var flag_no_recurse = false;
    var flag_detect_event = false;
    var flag_no_cache_server = false;
    var flag_watch = false;
    var had_platform_flag = false;
    var env_file = str(".env");
    var secret_file = str(".secrets");
    var var_file = str(".vars");
    var input_file = str(".input");
    var explicit_env_file = false;
    var explicit_secret_file = false;
    var explicit_var_file = false;
    var explicit_input_file = false;
    var art_addr_explicit = false;
    var art_port_i: i32 = 34567;
    var cache_path: u8[>..] = [];
    var cache_addr: u8[>..] = [];
    var cache_port: i32 = 0;
    var cache_ext_url: u8[>..] = [];

    // Deferred CLI kv lists (so env_file/secret_file load first, then CLI flags override!)
    let cli_envs = val::new_arr(p);
    let cli_secrets = val::new_arr(p);
    let cli_vars = val::new_arr(p);
    let cli_inputs = val::new_arr(p);

    let total_args = val::arr_len(p, all_args);
    let pending_short = val::new_arr(p);
    var pend_i: i64 = 0;
    var ai: i64 = 0;
    while pend_i < val::arr_len(p, pending_short) || ai < total_args {
        var raw: u8[>..] = [];
        let from_pending = pend_i < val::arr_len(p, pending_short);
        if from_pending {
            raw = str(val::as_str(p, val::arr_get(p, pending_short, pend_i)));
            pend_i += 1;
        } else {
            raw = str(val::as_str(p, val::arr_get(p, all_args, ai)));
            ai += 1;
        }

        if raw == "--" {
            while ai < total_args {
                if event_arg.len == 0 { event_arg = str(val::as_str(p, val::arr_get(p, all_args, ai))); }
                ai += 1;
            }
            break;
        }

        if !starts_with(raw, "-") || raw == "-" {
            if event_arg.len == 0 {
                event_arg = copy(raw);
            }
            continue;
        }

        // Expand bundled/attached short flags ONLY when in flag position (never touches flag values!)
        if !from_pending && !starts_with(raw, "--") && raw.len > 2 {
            let before_len = val::arr_len(p, pending_short);
            expand_short_flag_token(p, raw, pending_short);
            if val::arr_len(p, pending_short) > before_len + 1 ||
               val::as_str(p, val::arr_get(p, pending_short, before_len)) != raw {
                continue;
            }
            // Unknown short flag returned verbatim -> pop it and fall through to unknown-flag error
            pend_i += 1;
        }

        var flag = str(raw);
        var fval: u8[>..] = [];
        var has_eq = false;
        let eq = find(raw, "=");
        if eq > 0 {
            flag = str(raw[..eq]);
            fval = str(raw[eq + 1..]);
            has_eq = true;
        }

        if flag == "-h" || flag == "--help" { print_help(); return 0; }
        if has_eq && find(bools, str(" ", flag, " ")) >= 0 &&
           !parse_bool_val(fval) && !val::eq_fold(fval, "false") && !val::eq_fold(fval, "no") &&
           !val::eq_fold(fval, "f") && fval != "0" {
            write_stderr(str("Error: invalid boolean for ", flag, "\n"));
            return 1;
        }
        // Boolean flags
        if flag == "-l" || flag == "--list" { flag_list = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-g" || flag == "--graph" { flag_graph = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--validate" { flag_validate = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--strict" { flag_strict = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--bug-report" { flag_bug_report = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--man-page" { flag_man_page = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--list-options" { flag_list_options = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--no-recurse" { flag_no_recurse = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--detect-event" { flag_detect_event = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-b" || flag == "--bind" { cfg.bind_workdir = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-r" || flag == "--reuse" { cfg.reuse_containers = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-p" || flag == "--pull" { cfg.force_pull = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--rebuild" { cfg.force_rebuild = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-n" || flag == "--dryrun" { cfg.dryrun = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-v" || flag == "--verbose" { cfg.verbose = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "-q" || flag == "--quiet" { cfg.quiet = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--json" { cfg.json_logger = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--log-prefix-job-id" { cfg.log_prefix_job_id = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--insecure-secrets" { cfg.insecure_secrets = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--privileged" { cfg.privileged = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--use-gitignore" { cfg.use_gitignore = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--rm" { cfg.auto_remove = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--no-skip-checkout" { cfg.no_skip_checkout = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--no-cache-server" { flag_no_cache_server = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--action-offline-mode" {
            cfg.action_offline_mode = if has_eq { parse_bool_val(fval) } else { true };
            if cfg.action_offline_mode { cfg.force_pull = false; }
            continue;
        }
        if flag == "-w" || flag == "--watch" { flag_watch = if has_eq { parse_bool_val(fval) } else { true }; continue; }
        if flag == "--use-new-action-cache" || flag == "--trust-project-actrc" {
            continue;
        }

        // Value flags
        if !has_eq {
            if pend_i < val::arr_len(p, pending_short) {
                fval = str(val::as_str(p, val::arr_get(p, pending_short, pend_i)));
                pend_i += 1;
            } else if ai < total_args {
                fval = str(val::as_str(p, val::arr_get(p, all_args, ai)));
                ai += 1;
            } else {
                write_stderr(str("Error: flag needs an argument: ", flag, "\n"));
                return 1;
            }
        }

        if flag == "-C" || flag == "--directory" { workdir = copy(fval); }
        else if flag == "-W" || flag == "--workflows" { wf_path = copy(fval); }
        else if flag == "-j" || flag == "--job" { job_filter = copy(fval); }
        else if flag == "-e" || flag == "--eventpath" { cfg.event_path.clear(); cfg.event_path.append(fval); }
        else if flag == "-a" || flag == "--actor" { cfg.actor.clear(); cfg.actor.append(fval); }
        else if flag == "--defaultbranch" { cfg.default_branch.clear(); cfg.default_branch.append(fval); }
        else if flag == "--remote-name" { cfg.remote_name.clear(); cfg.remote_name.append(fval); }
        else if flag == "--github-instance" { cfg.github_instance.clear(); cfg.github_instance.append(fval); }
        else if flag == "--userns" { cfg.userns_mode.clear(); cfg.userns_mode.append(fval); }
        else if flag == "--container-architecture" { cfg.container_arch.clear(); cfg.container_arch.append(fval); }
        else if flag == "--container-daemon-socket" { cfg.container_daemon_socket.clear(); cfg.container_daemon_socket.append(fval); }
        else if flag == "--container-options" { cfg.container_options.clear(); cfg.container_options.append(fval); }
        else if flag == "--container-options-policy" { cfg.container_options_policy.clear(); cfg.container_options_policy.append(fval); }
        else if flag == "--network" { cfg.network_mode.clear(); cfg.network_mode.append(fval); }
        else if flag == "--action-cache-path" { cfg.action_cache_dir.clear(); cfg.action_cache_dir.append(fval); }
        else if flag == "--artifact-server-path" { cfg.artifact_server_path.clear(); cfg.artifact_server_path.append(fval); }
        else if flag == "--artifact-server-addr" { cfg.artifact_server_addr.clear(); cfg.artifact_server_addr.append(fval); art_addr_explicit = true; }
        else if flag == "--artifact-server-port" {
            let pn, ok = parse_int(fval, 10);
            if !ok || pn < 0 || pn > 65535 {
                write_stderr("Error: --artifact-server-port must be in 0..65535\n");
                return 1;
            }
            art_port_i = pn as! i32;
        }
        else if flag == "--cache-server-path" { cache_path = copy(fval); }
        else if flag == "--cache-server-addr" { cache_addr = copy(fval); }
        else if flag == "--cache-server-external-url" { cache_ext_url = copy(fval); }
        else if flag == "--cache-server-port" {
            let pn, ok = parse_int(fval, 10);
            if !ok || pn < 0 || pn > 65535 {
                write_stderr("Error: --cache-server-port must be in 0..65535\n");
                return 1;
            }
            cache_port = pn as! i32;
        }
        else if flag == "--env-file" { env_file = copy(fval); explicit_env_file = true; }
        else if flag == "--secret-file" { secret_file = copy(fval); explicit_secret_file = true; }
        else if flag == "--var-file" { var_file = copy(fval); explicit_var_file = true; }
        else if flag == "--input-file" { input_file = copy(fval); explicit_input_file = true; }
        else if flag == "--env" { val::arr_push(p, cli_envs, val::new_str(p, fval)); }
        else if flag == "-s" || flag == "--secret" { val::arr_push(p, cli_secrets, val::new_str(p, fval)); }
        else if flag == "--var" { val::arr_push(p, cli_vars, val::new_str(p, fval)); }
        else if flag == "--input" { val::arr_push(p, cli_inputs, val::new_str(p, fval)); }
        else if flag == "-P" || flag == "--platform" {
            had_platform_flag = true;
            let peq = find(fval, "=");
            if peq <= 0 || peq + 1 == fval.len {
                write_stderr("Error: --platform requires LABEL=IMAGE\n");
                return 1;
            } else {
                var lowk: u8[>..] = [];
                val::lower_into(fval[..peq], lowk);
                val::obj_set_str(p, cfg.platforms_obj, lowk, fval[peq + 1..]);
            }
        }
        else if flag == "--matrix" {
            let col = find(fval, ":");
            if col <= 0 || col + 1 == fval.len {
                write_stderr("Error: --matrix requires KEY:VALUE\n");
                return 1;
            } else {
                let mk = fval[..col];
                let mv = fval[col + 1..];
                var mset = val::obj_get(p, cfg.matrix_filter_obj, mk);
                if mset < 0 { mset = val::new_obj(p); val::obj_set(p, cfg.matrix_filter_obj, mk, mset); }
                val::obj_set_bool(p, mset, mv, true);
            }
        }
        else if flag == "--local-repository" {
            let leq = find(fval, "=");
            if leq <= 0 || leq + 1 == fval.len {
                write_stderr("Error: --local-repository requires REPOSITORY@REF=PATH\n");
                return 1;
            } else {
                val::obj_set_str(p, cfg.local_repos_obj, fval[..leq], fval[leq + 1..]);
            }
        }
        else if flag == "--container-cap-add" { val::arr_push(p, cfg.cap_add_arr, val::new_str(p, fval)); }
        else if flag == "--container-cap-drop" { val::arr_push(p, cfg.cap_drop_arr, val::new_str(p, fval)); }
        else if flag == "--replace-ghe-action-with-github-com" { val::arr_push(p, cfg.replace_ghe_arr, val::new_str(p, fval)); }
        else if flag == "--replace-ghe-action-token-with-github-com" { cfg.replace_ghe_token.clear(); cfg.replace_ghe_token.append(fval); }
        else if flag == "--concurrent-jobs" {
            let cj, ok = parse_int(fval, 10);
            if !ok || cj < 1 || cj > 2147483647 {
                write_stderr("Error: --concurrent-jobs requires a positive 32-bit integer\n");
                return 1;
            }
            cfg.concurrent_jobs = cj as! i32;
        }
        else {
            write_stderr(str("Error: unknown flag: ", flag, "\n"));
            return 1;
        }
    }

    // Immediate info flags
    if flag_list_options { print_list_options(); return 0; }
    if flag_bug_report { print_bug_report(p); return 0; }
    if flag_man_page { print_man_page(); return 0; }

    // Resolve workdir & paths
    let abs_wd = val::path_abs(workdir);
    cfg.workdir.clear();
    cfg.workdir.append(abs_wd);

    if cfg.event_path.len > 0 && !starts_with(cfg.event_path, "/") {
        let event_file = val::path_join(abs_wd, cfg.event_path);
        cfg.event_path.clear();
        cfg.event_path.append(event_file);
    }

    let full_wf_path = if starts_with(wf_path, "/") { str(wf_path) } else { val::path_join(abs_wd, wf_path) };

    if flag_watch && !flag_validate && !flag_list && !flag_graph {
        watch.directory.append(abs_wd);
        watch.use_gitignore = cfg.use_gitignore;
        watch.fingerprint = compute_workspace_fingerprint(abs_wd, cfg.use_gitignore);
    }

    // Load env / secret / var / input files (relative to workdir if not absolute; reject symlink escapes!)
    let p_env: u8[>..] = if starts_with(env_file, "/") { str(env_file) } else { val::path_join(abs_wd, env_file) };
    let p_sec: u8[>..] = if starts_with(secret_file, "/") { str(secret_file) } else { val::path_join(abs_wd, secret_file) };
    let p_var: u8[>..] = if starts_with(var_file, "/") { str(var_file) } else { val::path_join(abs_wd, var_file) };
    let p_inp: u8[>..] = if starts_with(input_file, "/") { str(input_file) } else { val::path_join(abs_wd, input_file) };
    if !read_project_dotenv_file(p, abs_wd, p_env, cfg.env_obj, false) && explicit_env_file {
        write_stderr(str("Error: cannot read --env-file ", p_env, "\n"));
        return 1;
    }
    if !read_project_dotenv_file(p, abs_wd, p_sec, cfg.secrets_obj, true) && explicit_secret_file {
        write_stderr(str("Error: cannot read --secret-file ", p_sec, "\n"));
        return 1;
    }
    if !read_project_dotenv_file(p, abs_wd, p_var, cfg.vars_obj, false) && explicit_var_file {
        write_stderr(str("Error: cannot read --var-file ", p_var, "\n"));
        return 1;
    }
    if !read_project_dotenv_file(p, abs_wd, p_inp, cfg.inputs_obj, false) && explicit_input_file {
        write_stderr(str("Error: cannot read --input-file ", p_inp, "\n"));
        return 1;
    }

    // Apply CLI overrides for env / secret / var / input
    for i in val::arr_len(p, cli_envs) { parse_kv_arg(p, cfg.env_obj, val::as_str(p, val::arr_get(p, cli_envs, i)), true, false); }
    for i in val::arr_len(p, cli_secrets) { parse_kv_arg(p, cfg.secrets_obj, val::as_str(p, val::arr_get(p, cli_secrets, i)), true, true); }
    for i in val::arr_len(p, cli_vars) { parse_kv_arg(p, cfg.vars_obj, val::as_str(p, val::arr_get(p, cli_vars, i)), true, false); }
    for i in val::arr_len(p, cli_inputs) { parse_kv_arg(p, cfg.inputs_obj, val::as_str(p, val::arr_get(p, cli_inputs, i)), false, false); }

    // Fallback GITHUB_TOKEN via `gh auth token` when running real workflows (matching upstream cmd/root.go:437)
    if !val::obj_has(p, cfg.secrets_obj, "GITHUB_TOKEN") && !flag_list && !flag_graph && !flag_validate && !cfg.dryrun {
        let ght, ok_gh = docker_auth::get_gh_cli_token(abs_wd);
        if ok_gh && ght.len > 0 {
            val::obj_set_str(p, cfg.secrets_obj, "GITHUB_TOKEN", ght);
        }
    }
    let ghtok = val::obj_get_str(p, cfg.secrets_obj, "GITHUB_TOKEN");
    if ghtok.len > 0 { cfg.token.append(ghtok); }

    // Load workflows & build plan (--validate enforces full strict workflow schema validation!)
    let wf_ids, lerr = planner::load_workflows_from_path(p, ms, full_wf_path, flag_no_recurse, flag_strict || flag_validate);
    if lerr.len > 0 {
        write_stderr(str("Error: ", lerr, "\n"));
        return 1;
    }

    if flag_validate {
        write_stdout("Workflows validated successfully.\n");
        return 0;
    }

    // Determine event name
    var ev_name = str(event_arg);
    if ev_name.len == 0 && !flag_list && !flag_graph && job_filter.len == 0 {
        let all_evs = planner::get_all_events(p, ms, wf_ids);
        if all_evs.len == 1 || (flag_detect_event && all_evs.len > 0) {
            ev_name = str(val::sget(p, all_evs[0]));
        } else {
            ev_name = str("push");
        }
    }
    cfg.event_name.clear();
    cfg.event_name.append(if ev_name.len > 0 { ev_name[..] } else { "push" });

    var plan = planner::Plan { .. };
    var perr: u8[>..] = [];
    if job_filter.len > 0 {
        perr = planner::plan_job(p, ms, wf_ids, job_filter, plan);
    } else if event_arg.len > 0 || (!flag_list && !flag_graph) {
        perr = planner::plan_event(p, ms, wf_ids, cfg.event_name, plan);
    } else {
        perr = planner::plan_all(p, ms, wf_ids, plan);
    }
    if perr.len > 0 {
        write_stderr(str("Error: ", perr, "\n"));
        return 1;
    }

    if flag_list {
        print_list_plan(p, ms, plan);
        return 0;
    }
    if flag_graph {
        print_graph_plan(p, ms, plan);
        return 0;
    }

    // Start Artifact Server if --artifact-server-path specified
    var art_srv = artifacts::RunningServer { .. };
    if cfg.artifact_server_path.len > 0 && !cfg.dryrun {
        var hos: u8[>..] = [];
        host_os(hos);
        var bind_addr = if art_addr_explicit { str(cfg.artifact_server_addr) } else if hos == "darwin" { str("0.0.0.0") } else { str("127.0.0.1") };
        var container_host = if art_addr_explicit { str(cfg.artifact_server_addr) } else if hos == "darwin" { str("host.docker.internal") } else { str("127.0.0.1") };
        art_srv = artifacts::start(cfg.artifact_server_path, bind_addr, art_port_i, "");
        if !art_srv.active {
            write_stderr("Error: failed to start artifact server\n");
            return 1;
        }
        cfg.has_artifact_server = true;
        cfg.artifact_server_port = art_srv.port;
        cfg.artifact_auth_key = art_srv.auth_key;
        cfg.artifact_server_url.clear();
        format(cfg.artifact_server_url, "http://", container_host, ":", art_srv.port, "/");
    }

    // Start Cache Server unless --no-cache-server or dryrun
    var cache_srv = artifactcache::RunningCache { .. };
    if !flag_no_cache_server && !cfg.dryrun {
        let cdir = if cache_path.len > 0 { str(cache_path) } else { val::path_join(runner_env::resolve_action_cache_dir(cfg), "actcache") };
        var hos: u8[>..] = [];
        host_os(hos);
        var cbind = if cache_addr.len > 0 { str(cache_addr) } else if hos == "darwin" { str("0.0.0.0") } else { str("") };
        cache_srv = artifactcache::start(cdir, cbind, cache_port, cache_ext_url);
        if cache_srv.active {
            var ext = str(cache_srv.external_url[..]);
            if hos == "darwin" && cache_ext_url.len == 0 && starts_with(ext, "http://0.0.0.0:") {
                let fixed_ext = str("http://host.docker.internal:", ext[15..]);
                ext.clear();
                ext.append(fixed_ext);
            }
            cfg.cache_server_url.clear();
            cfg.cache_server_url.append(ext);
        }
    }

    if !had_platform_flag && !had_user_actrc && !cfg.dryrun {
        prompt_default_image_if_needed(p, cfg, default_actrc_path);
    }

    var lg = logger::Logger {
        level: if cfg.verbose { logger::LVL_DEBUG } else { logger::LVL_INFO },
        json_mode: cfg.json_logger,
        quiet: cfg.quiet,
        insecure_secrets: cfg.insecure_secrets,
        ..
    };

    var exit_code: i32 = 0;
    if flag_watch { logger::info(lg, str("Watching ", abs_wd, " for changes...")); }
    let rerr = runner::run_plan(p, ms, cfg, lg, plan);
    if is_cancelled() {
        exit_code = 130;
    } else if rerr.len > 0 {
        write_stderr(str("Error: ", rerr, "\n"));
        exit_code = 1;
    }

    if art_srv.active { artifacts::stop(art_srv); }
    if cache_srv.active { artifactcache::stop(cache_srv); }
    return exit_code;
}
