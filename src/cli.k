namespace cli;

import std;
import os;
import net;
import kcli;
import .val;
import .crypto;
import .glob;
import .model;
import .planner;
import .schema;
import .kiri;
import .docker_auth;
import .logger;
import .artifacts;
import .artifactcache;
import .runner_env;
import .runner;

let VERSION = "0.5.0";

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
        let words = kiri::split_shell_words(p, expanded);
        let n = val::arr_len(p, words);
        for i in n {
            val::arr_push(p, out_arr, val::arr_get(p, words, i));
        }
    }
}

// Check if `path` lexically inside `workdir` resolves via symlinks to a location outside `workdir`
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

// Short flag classification.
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
        let words = kiri::split_shell_words(p, line);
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
    var hasher = kact_crypto::sha256_init();
    for idx in ord {
        kact_crypto::sha256_update(hasher, rec_buf[rec_off[idx]..rec_off[idx] + rec_len[idx]]);
    }
    let dig = kact_crypto::sha256_final(hasher);
    var hex: u8[>..] = [];
    kact_crypto::hex_encode(dig[..], hex);
    return hex;
}

// Interactive first-run default image prompt.
fn prompt_default_image_if_needed(p: val::Pool&, cfg: runner_env::Config&, actrc_path: const u8[:]) {
    if !is_tty(0) || actrc_path.len == 0 { return; }
    write_stdout("Choose a default image for kact\n");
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

fn default_concurrent_jobs() -> i64 {
    let hw = hardware_threads();
    return if hw < 1 { 1 } else if hw > 8 { 8 } else { hw };
}

fn is_array_action_option(name: const u8[:]) -> bool {
    return name == "container-cap-add" || name == "container-cap-drop" ||
           name == "env" || name == "input" || name == "local-repository" ||
           name == "matrix" || name == "platform" ||
           name == "replace-ghe-action-with-github-com" || name == "secret" || name == "var";
}

fn add_act_flag(app: kcli::AppSpec&, short_ch: u8, name: const u8[:], kind: i64,
                val_name: const u8[:], def_val: const u8[:], has_def: bool,
                summary: const u8[:], sensitive: bool = false) {
    var f = kcli::FlagSpec {
        command: 0,
        short: short_ch,
        kind: kind,
        has_default: has_def,
        repeatable: true,
        sensitive: sensitive,
        ..
    };
    f.name = kcli::clip_str(name, 63);
    f.value_name = kcli::clip_str(val_name, 31);
    if has_def { f.default_value = kcli::clip_str(def_val, 255); }
    f.summary = kcli::clip_str(summary, 191);
    let _ = kcli::app_add_flag(app, f);
}

fn register_actions_root(app: kcli::AppSpec&) {
    kcli::app_init(app, "kact", VERSION,
                   "Pure-K Dev Orchestrator (kact.kcl + K3s/Kiri Live Update) & Local GitHub Actions Runner.");
    app.commands[0].min_args = 0;
    app.commands[0].max_args = -1;
    app.commands[0].arguments = "[EVENT]";
    var ev_pos = kcli::PositionalSpec { command: 0, required: false, variadic: true, .. };
    ev_pos.name = "EVENT";
    ev_pos.summary = "GitHub Actions event name (e.g. push, pull_request)";
    let _ = kcli::app_add_positional(app, ev_pos);

    let S = kcli::KIND_SWITCH;
    let T = kcli::KIND_TEXT;
    let I = kcli::KIND_INTEGER;
    let cj_def = str(default_concurrent_jobs());

    add_act_flag(app, 0,   "action-cache-path",                        T, "PATH",   "",                     false, "Directory for downloaded actions");
    add_act_flag(app, 0,   "action-offline-mode",                      S, "",       "false",                true,  "Prefer cached actions and images");
    add_act_flag(app, 'a', "actor",                                    T, "USER",   runner_env::DEFAULT_ACTOR, true, "User that triggered the event");
    add_act_flag(app, 0,   "artifact-server-addr",                     T, "ADDR",   "",                     false, "Address for the artifact server");
    add_act_flag(app, 0,   "artifact-server-path",                     T, "PATH",   "",                     false, "Enable artifact storage in this directory");
    add_act_flag(app, 0,   "artifact-server-port",                     I, "PORT",   "34567",                true,  "Port for the artifact server");
    add_act_flag(app, 'b', "bind",                                     S, "",       "false",                true,  "Bind working directory to container, rather than copy");
    add_act_flag(app, 0,   "bug-report",                               S, "",       "false",                true,  "Display system information for bug report");
    add_act_flag(app, 0,   "cache-server-addr",                        T, "ADDR",   "",                     false, "Address for the cache server");
    add_act_flag(app, 0,   "cache-server-external-url",                T, "URL",    "",                     false, "Cache URL advertised to jobs");
    add_act_flag(app, 0,   "cache-server-path",                        T, "PATH",   "",                     false, "Directory for cached files");
    add_act_flag(app, 0,   "cache-server-port",                        I, "PORT",   "0",                    true,  "Port for the cache server");
    add_act_flag(app, 0,   "concurrent-jobs",                          I, "N",      cj_def[..],             true,  "Limit simultaneous jobs and matrix entries");
    add_act_flag(app, 0,   "container-architecture",                   T, "ARCH",   "",                     false, "Image platform such as linux/amd64");
    add_act_flag(app, 0,   "container-cap-add",                        T, "CAP",    "",                     false, "Add a container capability");
    add_act_flag(app, 0,   "container-cap-drop",                       T, "CAP",    "",                     false, "Drop a container capability");
    add_act_flag(app, 0,   "container-daemon-socket",                  T, "PATH",   "",                     false, "Kiri socket path or - to disable mounting");
    add_act_flag(app, 0,   "container-options",                        T, "OPTS",   "",                     false, "Extra Kiri container options");
    add_act_flag(app, 0,   "container-options-policy",                 T, "POLICY", "auto",                 true,  "Workflow container policy (auto, restrict, allow)");
    add_act_flag(app, 0,   "defaultbranch",                            T, "BRANCH", "",                     false, "Default Git branch");
    add_act_flag(app, 0,   "detect-event",                             S, "",       "false",                true,  "Select the first available workflow event");
    add_act_flag(app, 'C', "directory",                                T, "DIR",    ".",                    true,  "Working directory");
    add_act_flag(app, 'n', "dryrun",                                   S, "",       "false",                true,  "Disable container creation, validates only workflow correctness");
    add_act_flag(app, 0,   "env",                                      T, "KV",     "",                     false, "Env to make available to actions (e.g. --env myenv=foo)");
    add_act_flag(app, 0,   "env-file",                                 T, "PATH",   ".env",                 true,  "Environment file to read");
    add_act_flag(app, 'e', "eventpath",                                T, "PATH",   "",                     false, "Path to event JSON file");
    add_act_flag(app, 0,   "github-instance",                          T, "HOST",   "github.com",           true,  "GitHub hostname");
    add_act_flag(app, 'g', "graph",                                    S, "",       "false",                true,  "Draw workflows");
    add_act_flag(app, 0,   "input",                                    T, "KV",     "",                     false, "Action input to make available (e.g. --input myinput=foo)");
    add_act_flag(app, 0,   "input-file",                               T, "PATH",   ".input",               true,  "Input file to read");
    add_act_flag(app, 0,   "insecure-secrets",                         S, "",       "false",                true,  "Disable log masking and expose secret values");
    add_act_flag(app, 'j', "job",                                      T, "JOB",    "",                     false, "Run a job and its dependencies");
    add_act_flag(app, 0,   "json",                                     S, "",       "false",                true,  "Output logs in json format");
    add_act_flag(app, 'l', "list",                                     S, "",       "false",                true,  "List workflows");
    add_act_flag(app, 0,   "list-options",                             S, "",       "false",                true,  "Print a json structure of compatible options");
    add_act_flag(app, 0,   "local-repository",                         T, "SPEC",   "",                     false, "Replace repository@ref with local folder");
    add_act_flag(app, 0,   "log-prefix-job-id",                        S, "",       "false",                true,  "Prefix logs with the job ID");
    add_act_flag(app, 0,   "man-page",                                 S, "",       "false",                true,  "Print a generated manual page to stdout");
    add_act_flag(app, 0,   "matrix",                                   T, "KV",     "",                     false, "Select matrix entries (KEY:VALUE)");
    add_act_flag(app, 0,   "network",                                  T, "NET",    "host",                 true,  "Sets a Kiri network name");
    add_act_flag(app, 0,   "no-cache-server",                          S, "",       "false",                true,  "Disable cache server");
    add_act_flag(app, 0,   "no-recurse",                               S, "",       "false",                true,  "Disable recursive workflow discovery");
    add_act_flag(app, 0,   "no-skip-checkout",                         S, "",       "false",                true,  "Use actions/checkout instead of local copy");
    add_act_flag(app, 'P', "platform",                                 T, "SPEC",   "",                     false, "Map a runner label to an image (LABEL=IMAGE)");
    add_act_flag(app, 0,   "privileged",                               S, "",       "false",                true,  "Use privileged mode");
    add_act_flag(app, 'p', "pull",                                     S, "",       "true",                 true,  "Pull container image(s) even if already present");
    add_act_flag(app, 'q', "quiet",                                    S, "",       "false",                true,  "Disable logging of output from steps");
    add_act_flag(app, 0,   "rebuild",                                  S, "",       "true",                 true,  "Rebuild local action container image(s)");
    add_act_flag(app, 0,   "remote-name",                              T, "NAME",   "origin",               true,  "Git remote used to determine the repository");
    add_act_flag(app, 0,   "replace-ghe-action-token-with-github-com", T, "TOKEN",  "",                     false, "Token for replacement actions", true);
    add_act_flag(app, 0,   "replace-ghe-action-with-github-com",       T, "SPEC",   "",                     false, "Fetch this enterprise action from github.com");
    add_act_flag(app, 'r', "reuse",                                    S, "",       "false",                true,  "Don't remove container(s) on completed workflow(s)");
    add_act_flag(app, 0,   "rm",                                       S, "",       "false",                true,  "Automatically remove container(s)/volume(s) after failure");
    add_act_flag(app, 's', "secret",                                   T, "KV",     "",                     false, "Supply a secret (KEY or KEY=VALUE)", true);
    add_act_flag(app, 0,   "secret-file",                              T, "PATH",   ".secrets",             true,  "File with list of secrets");
    add_act_flag(app, 0,   "strict",                                   S, "",       "false",                true,  "Enforce workflow schema validation before running");
    add_act_flag(app, 0,   "trust-project-actrc",                      S, "",       "false",                true,  "Allow all flags from the project .actrc");
    add_act_flag(app, 0,   "use-gitignore",                            S, "",       "true",                 true,  "Respect .gitignore when copying and watching");
    add_act_flag(app, 0,   "use-new-action-cache",                     S, "",       "false",                true,  "Compatibility flag for the built-in action cache");
    add_act_flag(app, 0,   "userns",                                   T, "MODE",   "",                     false, "Container user namespace mode");
    add_act_flag(app, 0,   "validate",                                 S, "",       "false",                true,  "Check workflow schemas and exit");
    add_act_flag(app, 0,   "var",                                      T, "KV",     "",                     false, "Variable to make available to actions");
    add_act_flag(app, 0,   "var-file",                                 T, "PATH",   ".vars",                true,  "File with list of vars");
    add_act_flag(app, 'v', "verbose",                                  S, "",       "false",                true,  "Verbose output");
    add_act_flag(app, 'w', "watch",                                    S, "",       "false",                true,  "Reload workflows on workspace changes");
    add_act_flag(app, 'W', "workflows",                                T, "PATH",   "./.github/workflows/", true,  "Path to workflow file(s)");
}

fn opt_str(app: const kcli::AppSpec&, inv: const kcli::Invocation&, name: const u8[:]) -> const u8[:] {
    let idx = kcli::find_flag_by_name(app, 0, name);
    return kcli::resolved_text(inv, idx);
}

fn opt_bool(app: const kcli::AppSpec&, inv: const kcli::Invocation&, name: const u8[:], def_val: bool) -> bool {
    let idx = kcli::find_flag_by_name(app, 0, name);
    if !kcli::resolved_present(inv, idx) { return def_val; }
    return kcli::resolved_active(inv, idx);
}

fn opt_int(app: const kcli::AppSpec&, inv: const kcli::Invocation&, name: const u8[:], def_val: i64) -> i64 {
    let idx = kcli::find_flag_by_name(app, 0, name);
    let raw = kcli::resolved_text(inv, idx);
    var n: i64 = def_val;
    if raw.len > 0 && kcli::strict_parse_i64(raw, n) { return n; }
    return def_val;
}

fn format_option_entry(out: u8[>..]&, mode: const u8[:], short_ch: u8, name: const u8[:],
                       kind: const u8[:], initial: const u8[:], description: const u8[:]) {
    if mode == "json" {
        if out.len > 1 { out.push(','); }
        format(out, "{\"name\":\"", name, "\",\"default\":\"", initial, "\",\"type\":\"", kind, "\"}");
        return;
    }
    var label: u8[>..] = [];
    if short_ch != 0 {
        label.push('-');
        label.push(short_ch);
        label.append(", ");
    }
    format(label, "--", name);
    if kind != "bool" { format(label, " ", kind); }
    out.append(".TP\n.B ");
    val::replace_all(label, "-", "\\-", out);
    out.push('\n');
    out.append(description);
    if initial.len > 0 && initial != "false" && initial != "[]" {
        format(out, " (default ", initial, ")");
    }
    out.push('\n');
}

fn render_schema_options(app: const kcli::AppSpec&, out: u8[>..]&, mode: const u8[:]) {
    for f in app.flags {
        if f.command != 0 { continue; }
        let kind: const u8[:] = if is_array_action_option(f.name[..]) {
            "stringArray"
        } else if f.kind == kcli::KIND_SWITCH {
            "bool"
        } else if f.kind == kcli::KIND_INTEGER {
            "int"
        } else {
            "string"
        };
        let initial: const u8[:] = if is_array_action_option(f.name[..]) {
            "[]"
        } else if f.has_default {
            f.default_value[..]
        } else {
            ""
        };
        format_option_entry(out, mode, f.short, f.name[..], kind, initial, f.summary[..]);
    }
    // Include kcli built-ins so --list-options, --help, and --man-page stay 100% consistent.
    format_option_entry(out, mode, 'h', "help", "bool", "false", "Show this help message");
    format_option_entry(out, mode, 0, "version", "bool", "false", "Print version information");
}

fn print_man_page(app: const kcli::AppSpec&, ctx: kcli::Context&) {
    var m: u8[>..] = [];
    m.append(".TH KACT 1 \"\" \"kact ");
    m.append(VERSION);
    m.append("\" \"User Commands\"\n");
    m.append(".SH NAME\nkact \\- Run GitHub Actions locally and orchestrate KCL dev stacks\n");
    m.append(".SH SYNOPSIS\n.B kact\n[\\fICOMMAND\\fR | \\fIEVENT\\fR] [\\fIFLAGS\\fR]\n");
    m.append(".SH DESCRIPTION\nRun GitHub Actions locally by specifying an event name (e.g. \\fBpush\\fR) or job filter (\\fB\\-j\\fR), or manage a KCL dev stack with subcommands like \\fBup\\fR, \\fBci\\fR, \\fBdown\\fR, \\fBget\\fR, and \\fBdoctor\\fR.\n");
    m.append(".SH OPTIONS\n");
    render_schema_options(app, m, "man");
    m.append(".SH SEE ALSO\n.BR kiri (1), git (1)\n");
    kcli::ctx_write_out(ctx, m[..]);
    kcli::ctx_flush(ctx);
}

fn print_list_options(app: const kcli::AppSpec&, ctx: kcli::Context&) {
    var out = str("[");
    render_schema_options(app, out, "json");
    out.append("]\n");
    kcli::ctx_write_out(ctx, out[..]);
    kcli::ctx_flush(ctx);
}

fn print_bug_report(p: val::Pool&, override_uri: const u8[:]) {
    var hos: u8[>..] = [];
    var harch: u8[>..] = [];
    host_os(hos);
    host_arch(harch);
    var out: u8[>..] = [];
    format(out, "kact version: ", VERSION, "\nHost: ", hos, "/", harch, "\n");
    let ep, ok = kiri::detect_endpoint(override_uri);
    if ok {
        format(out, "Kiri endpoint: ", ep.raw_uri[..], "\n");
        let version, err = kiri::engine_version(ep);
        if err.len > 0 {
            format(out, "Kiri error: ", err, "\n");
        } else {
            format(out, "Kiri version: ", version, "\n");
            let info = kiri::info(ep, p);
            if info >= 0 {
                format(out, "Guest: ", val::obj_get_str(p, info, "OSType"), "/", val::obj_get_str(p, info, "Architecture"), "\n");
            }
        }
    } else {
        out.append("Invalid Kiri endpoint. Check KIRI_SOCKET or --container-daemon-socket.\n");
    }
    write_stdout(out);
}

fn print_list_plan(ctx: kcli::Context&, p: const val::Pool&, ms: const model::Store&, plan: const planner::Plan&) {
    var t = kcli::Table { .. };
    let hdrs: (const u8[:])[6] = ["Stage", "Job ID", "Job name", "Workflow name", "Workflow file", "Events"];
    kcli::table_init(t, hdrs[..]);
    for s_idx in plan.stages.len {
        let st = plan.stages[s_idx];
        let s_str = str(s_idx);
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
            let row: (const u8[:])[6] = [
                s_str[..],
                val::sget(p, job.job_id),
                val::sget(p, job.name),
                val::sget(p, wf.name),
                val::sget(p, wf.file),
                ev_s[..],
            ];
            kcli::table_add_row(t, row[..]);
        }
    }
    kcli::table_render(t, ctx);
    kcli::ctx_flush(ctx);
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

// Query the kcli AppSpec to determine whether `arg` expects its value in the following token.
fn takes_next_value(app: const kcli::AppSpec&, arg: const u8[:]) -> bool {
    if !starts_with(arg, "-") || arg == "-" || find(arg, "=") >= 0 { return false; }
    if starts_with(arg, "--") {
        let idx = kcli::find_flag_by_name(app, 0, arg[2..]);
        return idx >= 0 && app.flags[idx].kind != kcli::KIND_SWITCH;
    }
    for i in 1..arg.len {
        let idx = kcli::find_flag_by_short(app, 0, arg[i]);
        if idx < 0 { return false; }
        if app.flags[idx].kind != kcli::KIND_SWITCH {
            return i + 1 == arg.len;
        }
    }
    return false;
}

// Attach `=` when a value-taking flag is followed by a dash-prefixed value (e.g. `-a --trust-project-actrc`
// or `--container-options --privileged`) so pflag-style values pass cleanly through kcli without losing validation.
fn build_normalized_argv(app: const kcli::AppSpec&, p: const val::Pool&, all_args: i64,
                         pool_out: u8[>..]&, spans_out: kcli::Span[>..]&) {
    pool_out.clear();
    spans_out.clear();
    let n = val::arr_len(p, all_args);
    var literal = false;
    var i: i64 = 0;
    while i < n {
        let tok = val::as_str(p, val::arr_get(p, all_args, i));
        if literal {
            spans_out.push(kcli::pool_push(pool_out, tok));
            i += 1;
            continue;
        }
        if tok == "--" {
            literal = true;
            spans_out.push(kcli::pool_push(pool_out, tok));
            i += 1;
            continue;
        }
        if i + 1 < n && takes_next_value(app, tok) {
            let nxt = val::as_str(p, val::arr_get(p, all_args, i + 1));
            if nxt.len > 1 && nxt[0] == '-' {
                let merged = str(tok, "=", nxt);
                spans_out.push(kcli::pool_push(pool_out, merged[..]));
                i += 2;
                continue;
            }
        }
        spans_out.push(kcli::pool_push(pool_out, tok));
        i += 1;
    }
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
    return kcli::EXIT_CANCELED;
}

root struct WatchState {
    directory: u8[>..] = [],
    fingerprint: u8[>..] = [],
    use_gitignore: bool = true,
}

fn run_once(raw_args: u8[:][:], watch: WatchState&) -> i32 {
    var app = kcli::AppSpec { .. };
    register_actions_root(app);
    var ctx = kcli::Context { .. };
    kcli::ctx_init_stdio(ctx);

    var p = val::Pool { .. };
    var ms = model::Store { .. };
    var cfg = runner_env::Config { .. };
    runner_env::init_config(p, cfg);

    // Defaults for local runs
    cfg.force_pull = true;
    cfg.force_rebuild = true;
    cfg.auto_remove = false;
    cfg.network_mode.append("host");
    cfg.concurrent_jobs = default_concurrent_jobs() as! i32;

    // Default platform mappings (can be overridden by .actrc or -P)
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-latest", "catthehacker/ubuntu:act-latest");
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-22.04", "catthehacker/ubuntu:act-22.04");
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-20.04", "catthehacker/ubuntu:act-20.04");
    val::obj_set_str(p, cfg.platforms_obj, "ubuntu-18.04", "catthehacker/ubuntu:act-18.04");
    val::obj_set_str(p, cfg.platforms_obj, "self-hosted", "-self-hosted");

    // Check early if --help / -h / --version / --trust-project-actrc passed on CLI
    var trust_project_actrc = false;
    var cli_trust_set = false;
    var skip_value = false;
    for i in 1..raw_args.len {
        let a = raw_args[i];
        if skip_value { skip_value = false; continue; }
        if a == "--" { break; }
        skip_value = takes_next_value(app, a);
        if a == "-h" || a == "--help" {
            var hbuf: u8[>..] = [];
            kcli::render_help(app, 0, ctx.cols, ctx.color_out, hbuf);
            kcli::ctx_write_out(ctx, hbuf[..]);
            kcli::ctx_flush(ctx);
            return 0;
        }
        if a == "--version" {
            kcli::ctx_write_out(ctx, str("kact ", VERSION, "\n"));
            kcli::ctx_flush(ctx);
            return 0;
        }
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
            skip_value = takes_next_value(app, ua);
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

    // 4. Parse & bind combined arguments via kcli
    var norm_pool: u8[>..] = [];
    var norm_spans: kcli::Span[>..] = [];
    build_normalized_argv(app, p, all_args, norm_pool, norm_spans);
    var norm_words: (const u8[:])[>..] = [];
    for sp in norm_spans {
        norm_words.push(kcli::pool_get(norm_pool[..], sp));
    }

    let empty_cfg: kcli::ConfigEntry[0] = [];
    var inv = kcli::Invocation { .. };
    var ok = kcli::parse_argv(app, norm_words[..], inv);
    if ok && inv.action == kcli::ACTION_EXECUTE {
        ok = kcli::resolve_and_check(app, ctx, empty_cfg[..], inv);
    }
    let brc = kcli::handle_builtin_or_error(app, ctx, inv, ok);
    if brc >= 0 {
        return if brc == kcli::EXIT_USAGE { 1 } else { brc };
    }

    // Validate numeric ranges
    let art_port_64 = opt_int(app, inv, "artifact-server-port", 34567);
    if art_port_64 < 0 || art_port_64 > 65535 {
        write_stderr("Error: --artifact-server-port must be in 0..65535\n");
        return 1;
    }
    let cache_port_64 = opt_int(app, inv, "cache-server-port", 0);
    if cache_port_64 < 0 || cache_port_64 > 65535 {
        write_stderr("Error: --cache-server-port must be in 0..65535\n");
        return 1;
    }
    let idx_cj = kcli::find_flag_by_name(app, 0, "concurrent-jobs");
    if kcli::resolved_present(inv, idx_cj) {
        let cj_val = opt_int(app, inv, "concurrent-jobs", 0);
        if cj_val < 1 || cj_val > 2147483647 {
            write_stderr("Error: --concurrent-jobs requires a positive 32-bit integer\n");
            return 1;
        }
        cfg.concurrent_jobs = cj_val as! i32;
    }

    // Apply resolved kcli flags onto Runner Config
    cfg.bind_workdir = opt_bool(app, inv, "bind", false);
    cfg.reuse_containers = opt_bool(app, inv, "reuse", false);
    cfg.force_pull = opt_bool(app, inv, "pull", true);
    cfg.force_rebuild = opt_bool(app, inv, "rebuild", true);
    cfg.dryrun = opt_bool(app, inv, "dryrun", false);
    cfg.verbose = opt_bool(app, inv, "verbose", false);
    cfg.quiet = opt_bool(app, inv, "quiet", false);
    cfg.json_logger = opt_bool(app, inv, "json", false);
    cfg.log_prefix_job_id = opt_bool(app, inv, "log-prefix-job-id", false);
    cfg.insecure_secrets = opt_bool(app, inv, "insecure-secrets", false);
    cfg.privileged = opt_bool(app, inv, "privileged", false);
    cfg.use_gitignore = opt_bool(app, inv, "use-gitignore", true);
    cfg.auto_remove = opt_bool(app, inv, "rm", false);
    cfg.no_skip_checkout = opt_bool(app, inv, "no-skip-checkout", false);
    cfg.action_offline_mode = opt_bool(app, inv, "action-offline-mode", false);
    if cfg.action_offline_mode { cfg.force_pull = false; }

    let ev_p = opt_str(app, inv, "eventpath");
    if ev_p.len > 0 { cfg.event_path.clear(); cfg.event_path.append(ev_p); }
    cfg.actor.clear(); cfg.actor.append(opt_str(app, inv, "actor"));
    let def_br = opt_str(app, inv, "defaultbranch");
    if def_br.len > 0 { cfg.default_branch.clear(); cfg.default_branch.append(def_br); }
    cfg.remote_name.clear(); cfg.remote_name.append(opt_str(app, inv, "remote-name"));
    cfg.github_instance.clear(); cfg.github_instance.append(opt_str(app, inv, "github-instance"));
    let u_ns = opt_str(app, inv, "userns");
    if u_ns.len > 0 { cfg.userns_mode.clear(); cfg.userns_mode.append(u_ns); }
    let c_arch = opt_str(app, inv, "container-architecture");
    if c_arch.len > 0 { cfg.container_arch.clear(); cfg.container_arch.append(c_arch); }
    let c_sock = opt_str(app, inv, "container-daemon-socket");
    if c_sock.len > 0 { cfg.container_daemon_socket.clear(); cfg.container_daemon_socket.append(c_sock); }
    let c_opts = opt_str(app, inv, "container-options");
    if c_opts.len > 0 { cfg.container_options.clear(); cfg.container_options.append(c_opts); }
    cfg.container_options_policy.clear(); cfg.container_options_policy.append(opt_str(app, inv, "container-options-policy"));
    cfg.network_mode.clear(); cfg.network_mode.append(opt_str(app, inv, "network"));
    let ac_p = opt_str(app, inv, "action-cache-path");
    if ac_p.len > 0 { cfg.action_cache_dir.clear(); cfg.action_cache_dir.append(ac_p); }
    let as_p = opt_str(app, inv, "artifact-server-path");
    if as_p.len > 0 { cfg.artifact_server_path.clear(); cfg.artifact_server_path.append(as_p); }
    let as_a = opt_str(app, inv, "artifact-server-addr");
    if as_a.len > 0 { cfg.artifact_server_addr.clear(); cfg.artifact_server_addr.append(as_a); }
    let rg_t = opt_str(app, inv, "replace-ghe-action-token-with-github-com");
    if rg_t.len > 0 { cfg.replace_ghe_token.clear(); cfg.replace_ghe_token.append(rg_t); }

    // Apply repeatable array occurrences in exact CLI order (unlimited value length via inv.pool)
    let idx_env = kcli::find_flag_by_name(app, 0, "env");
    let idx_sec = kcli::find_flag_by_name(app, 0, "secret");
    let idx_var = kcli::find_flag_by_name(app, 0, "var");
    let idx_inp = kcli::find_flag_by_name(app, 0, "input");
    let idx_plat = kcli::find_flag_by_name(app, 0, "platform");
    let idx_mat = kcli::find_flag_by_name(app, 0, "matrix");
    let idx_lrepo = kcli::find_flag_by_name(app, 0, "local-repository");
    let idx_cadd = kcli::find_flag_by_name(app, 0, "container-cap-add");
    let idx_cdrop = kcli::find_flag_by_name(app, 0, "container-cap-drop");
    let idx_rghe = kcli::find_flag_by_name(app, 0, "replace-ghe-action-with-github-com");

    let cli_envs = val::new_arr(p);
    let cli_secrets = val::new_arr(p);
    let cli_vars = val::new_arr(p);
    let cli_inputs = val::new_arr(p);
    var had_platform_flag = false;

    for occ in inv.values {
        let fval = kcli::pool_get(inv.pool[..], occ.span);
        if occ.flag == idx_env {
            val::arr_push(p, cli_envs, val::new_str(p, fval));
        } else if occ.flag == idx_sec {
            val::arr_push(p, cli_secrets, val::new_str(p, fval));
        } else if occ.flag == idx_var {
            val::arr_push(p, cli_vars, val::new_str(p, fval));
        } else if occ.flag == idx_inp {
            val::arr_push(p, cli_inputs, val::new_str(p, fval));
        } else if occ.flag == idx_plat {
            had_platform_flag = true;
            let peq = find(fval, "=");
            if peq <= 0 || peq + 1 == fval.len {
                write_stderr("Error: --platform requires LABEL=IMAGE\n");
                return 1;
            }
            var lowk: u8[>..] = [];
            val::lower_into(fval[..peq], lowk);
            val::obj_set_str(p, cfg.platforms_obj, lowk, fval[peq + 1..]);
        } else if occ.flag == idx_mat {
            let col = find(fval, ":");
            if col <= 0 || col + 1 == fval.len {
                write_stderr("Error: --matrix requires KEY:VALUE\n");
                return 1;
            }
            let mk = fval[..col];
            let mv = fval[col + 1..];
            var mset = val::obj_get(p, cfg.matrix_filter_obj, mk);
            if mset < 0 { mset = val::new_obj(p); val::obj_set(p, cfg.matrix_filter_obj, mk, mset); }
            val::obj_set_bool(p, mset, mv, true);
        } else if occ.flag == idx_lrepo {
            let leq = find(fval, "=");
            if leq <= 0 || leq + 1 == fval.len {
                write_stderr("Error: --local-repository requires REPOSITORY@REF=PATH\n");
                return 1;
            }
            val::obj_set_str(p, cfg.local_repos_obj, fval[..leq], fval[leq + 1..]);
        } else if occ.flag == idx_cadd {
            val::arr_push(p, cfg.cap_add_arr, val::new_str(p, fval));
        } else if occ.flag == idx_cdrop {
            val::arr_push(p, cfg.cap_drop_arr, val::new_str(p, fval));
        } else if occ.flag == idx_rghe {
            val::arr_push(p, cfg.replace_ghe_arr, val::new_str(p, fval));
        }
    }

    let workdir = opt_str(app, inv, "directory");
    let wf_path = opt_str(app, inv, "workflows");
    let job_filter = opt_str(app, inv, "job");
    let event_arg: const u8[:] = if inv.positionals.len > 0 { kcli::positional_text(inv, 0) } else { "" };
    let flag_list = opt_bool(app, inv, "list", false);
    let flag_graph = opt_bool(app, inv, "graph", false);
    let flag_validate = opt_bool(app, inv, "validate", false);
    let flag_strict = opt_bool(app, inv, "strict", false);
    let flag_bug_report = opt_bool(app, inv, "bug-report", false);
    let flag_man_page = opt_bool(app, inv, "man-page", false);
    let flag_list_options = opt_bool(app, inv, "list-options", false);
    let flag_no_recurse = opt_bool(app, inv, "no-recurse", false);
    let flag_detect_event = opt_bool(app, inv, "detect-event", false);
    let flag_no_cache_server = opt_bool(app, inv, "no-cache-server", false);
    let flag_watch = opt_bool(app, inv, "watch", false);
    let env_file = opt_str(app, inv, "env-file");
    let secret_file = opt_str(app, inv, "secret-file");
    let var_file = opt_str(app, inv, "var-file");
    let input_file = opt_str(app, inv, "input-file");
    let explicit_env_file = kcli::resolved_present(inv, kcli::find_flag_by_name(app, 0, "env-file"));
    let explicit_secret_file = kcli::resolved_present(inv, kcli::find_flag_by_name(app, 0, "secret-file"));
    let explicit_var_file = kcli::resolved_present(inv, kcli::find_flag_by_name(app, 0, "var-file"));
    let explicit_input_file = kcli::resolved_present(inv, kcli::find_flag_by_name(app, 0, "input-file"));
    let art_addr_explicit = kcli::resolved_present(inv, kcli::find_flag_by_name(app, 0, "artifact-server-addr"));
    let art_port_i: i32 = art_port_64 as! i32;
    let cache_path = opt_str(app, inv, "cache-server-path");
    let cache_addr = opt_str(app, inv, "cache-server-addr");
    let cache_port: i32 = cache_port_64 as! i32;
    let cache_ext_url = opt_str(app, inv, "cache-server-external-url");

    // Immediate info flags
    if flag_list_options { print_list_options(app, ctx); return 0; }
    if flag_bug_report { print_bug_report(p, cfg.container_daemon_socket); return 0; }
    if flag_man_page { print_man_page(app, ctx); return 0; }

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

    // Fallback GITHUB_TOKEN via `gh auth token` when running real workflows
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
        print_list_plan(ctx, p, ms, plan);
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
        var container_host = if art_addr_explicit { str(cfg.artifact_server_addr) } else if hos == "darwin" { str("host.kiri.internal") } else { str("127.0.0.1") };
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
                let fixed_ext = str("http://host.kiri.internal:", ext[15..]);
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
