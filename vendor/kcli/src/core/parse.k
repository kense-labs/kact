// Pure argv parser without I/O or process exits.
namespace kcli;

import std;

fn set_diag(inv: Invocation&, code: const u8[:], message: const u8[:],
            token: const u8[:] = "", hint: const u8[:] = "", sensitive: bool = false) -> bool {
    inv.code = clip_str(code, 31);
    inv.error.clear();
    inv.error.append(message);
    if token.len > 0 {
        inv.error.append(" '");
        if sensitive {
            inv.error.append(REDACTED_MARKER);
        } else {
            let lim = if token.len > 80 { 80 } else { token.len };
            for b in token[..lim] {
                inv.error.push(if b < 32 || b == 127 { '?' } else { b });
            }
            if token.len > 80 { inv.error.append("..."); }
        }
        inv.error.push('\'');
    }
    if hint.len > 0 {
        format(inv.error, ". Did you mean '", hint, "'?");
    }
    return false;
}

fn command_hint(app: const AppSpec&, parent: i64, word: const u8[:]) -> const u8[:] {
    for i in 1..app.commands.len {
        if app.commands[i].parent == parent && !app.commands[i].hidden &&
           close_spelling(word, app.commands[i].name[..]) {
            return app.commands[i].name[..];
        }
    }
    return "";
}

fn flag_hint(app: const AppSpec&, command: i64, word: const u8[:]) -> const u8[:] {
    for i in app.flags.len {
        if flag_visible(app, command, app.flags[i]) && close_spelling(word, app.flags[i].name[..]) {
            return app.flags[i].name[..];
        }
    }
    return "";
}

fn raw_occurrence_count(inv: const Invocation&, flag_idx: i64) -> i64 {
    var n: i64 = 0;
    for v in inv.values {
        if v.flag == flag_idx { n += 1; }
    }
    return n;
}

fn push_parsed_single(app: const AppSpec&, inv: Invocation&, idx: i64, value: const u8[:]) -> bool {
    let f = app.flags[idx];
    if !flag_value_valid(f, value) {
        let opt = str("--", f.name[..]);
        if f.kind == KIND_INTEGER {
            return set_diag(inv, "invalid_value", "expected a signed 64-bit integer for", opt);
        }
        if f.kind == KIND_FLOAT {
            return set_diag(inv, "invalid_value", "expected a finite floating-point number for", opt);
        }
        if f.kind == KIND_SWITCH {
            return set_diag(inv, "invalid_value", "expected true or false for", opt);
        }
        let _ = set_diag(inv, "invalid_value", "invalid value for", opt);
        format(inv.error, ". Choose one of: ", f.choices[..]);
        return false;
    }
    let sp = pool_push(inv.pool, value);
    inv.values.push(ParsedOccurrence { flag: idx, span: sp });
    return true;
}

fn push_parsed_value(app: const AppSpec&, inv: Invocation&, idx: i64, value: const u8[:]) -> bool {
    let f = app.flags[idx];
    if !f.repeatable && raw_occurrence_count(inv, idx) > 0 {
        return set_diag(inv, "duplicate_option", "option can only be used once", str("--", f.name[..]));
    }
    return push_parsed_single(app, inv, idx, value);
}

fn take_flag_value<Word>(app: const AppSpec&, inv: Invocation&, idx: i64, attached: bool,
                         tail: const u8[:], argv: const Word[:], at: i64&, partial: bool) -> bool {
    let f = app.flags[idx];
    if f.arity == 2 {
        if attached {
            return set_diag(inv, "missing_value", "option requires two values", str("--", f.name[..]));
        }
        if !f.repeatable && raw_occurrence_count(inv, idx) > 0 {
            return set_diag(inv, "duplicate_option", "option can only be used once", str("--", f.name[..]));
        }
        if at + 1 >= argv.len {
            if partial { inv.pending = idx; return true; }
            return set_diag(inv, "missing_value", "option requires two values", str("--", f.name[..]));
        }
        let v1: const u8[:] = argv[at][..];
        let v2: const u8[:] = argv[at + 1][..];
        if v1 == "--" || v2 == "--" {
            return set_diag(inv, "missing_value", "option requires two values", str("--", f.name[..]));
        }
        at += 2;
        return push_parsed_single(app, inv, idx, v1) && push_parsed_single(app, inv, idx, v2);
    }
    if attached { return push_parsed_value(app, inv, idx, tail); }
    if f.kind == KIND_SWITCH { return push_parsed_value(app, inv, idx, "true"); }
    if at == argv.len && partial {
        inv.pending = idx;
        return true;
    }
    if at >= argv.len {
        if f.implicit_value.len > 0 {
            return push_parsed_value(app, inv, idx, f.implicit_value[..]);
        }
        return set_diag(inv, "missing_value", "option needs a value", str("--", f.name[..]));
    }
    let next_tok: const u8[:] = argv[at][..];
    let neg_num = next_tok.len > 1 && next_tok[0] == '-' &&
        ((f.kind == KIND_INTEGER && is_ascii_digit(next_tok[1])) ||
         (f.kind == KIND_FLOAT && (is_ascii_digit(next_tok[1]) || (next_tok[1] == '.' && next_tok.len > 2 && is_ascii_digit(next_tok[2])))));
    let looks_like_flag = next_tok.len > 1 && next_tok[0] == '-' &&
        !neg_num &&
        !(f.allow_dash_value && next_tok[1] != '-');
    if looks_like_flag {
        if f.implicit_value.len > 0 {
            return push_parsed_value(app, inv, idx, f.implicit_value[..]);
        }
        return set_diag(inv, "missing_value", "option needs a value", str("--", f.name[..]));
    }
    at += 1;
    return push_parsed_value(app, inv, idx, next_tok);
}

fn parse_long_opt<Word>(app: const AppSpec&, inv: Invocation&, word: const u8[:],
                        argv: const Word[:], at: i64&, partial: bool) -> bool {
    let name, val, attached = split_once(word[2..], '=');
    if !attached && name == "help" { inv.action = ACTION_HELP; return true; }
    if !attached && name == "version" && app.version.len > 0 { inv.action = ACTION_VERSION; return true; }
    let idx = find_flag_by_name(app, inv.command, name);
    if idx >= 0 {
        return take_flag_value(app, inv, idx, attached, val, argv, at, partial);
    }
    let hint = flag_hint(app, inv.command, name);
    if hint.len > 0 {
        return set_diag(inv, "unknown_option", "unknown option", str("--", name), str("--", hint));
    }
    return set_diag(inv, "unknown_option", "unknown option", str("--", name));
}

fn parse_short_opt<Word>(app: const AppSpec&, inv: Invocation&, word: const u8[:],
                         argv: const Word[:], at: i64&, partial: bool) -> bool {
    var p: i64 = 1;
    while p < word.len {
        let ch = word[p];
        p += 1;
        if ch == 'h' { inv.action = ACTION_HELP; return true; }
        let idx = find_flag_by_short(app, inv.command, ch);
        if idx < 0 {
            var label: u8[2] = ['-', ch];
            return set_diag(inv, "unknown_option", "unknown option", label[..]);
        }
        let tail = word[p..];
        if tail.len > 0 && tail[0] == '=' {
            return push_parsed_value(app, inv, idx, tail[1..]);
        }
        if app.flags[idx].kind != KIND_SWITCH {
            return take_flag_value(app, inv, idx, tail.len > 0, tail, argv, at, partial);
        }
        if !push_parsed_value(app, inv, idx, "true") { return false; }
    }
    return true;
}

fn find_non_inherited_flag(app: const AppSpec&, inv: const Invocation&, child_id: i64) -> i64 {
    for entry in inv.values {
        if !flag_visible(app, child_id, app.flags[entry.flag]) {
            return entry.flag;
        }
    }
    return -1;
}

fn parse_argv_impl<Word>(app: const AppSpec&, argv: const Word[:], inv: Invocation&, partial: bool) -> bool {
    inv.command = 0;
    inv.action = ACTION_EXECUTE;
    inv.pending = -1;
    inv.literal = false;
    inv.code = "";
    inv.error.clear();
    inv.pool.clear();
    inv.values.clear();
    inv.positionals.clear();
    inv.resolved.clear();

    if !validate_app(app, inv.error) {
        inv.code = "invalid_schema";
        return false;
    }

    var at: i64 = 0;
    let has_builtin_subcmds = app.commands.len > 1 || app.commands[0].max_args == 0;
    if !partial && argv.len > 0 && argv[0][..] == "__complete" {
        inv.action = ACTION_COMPLETE;
        for i in 1..argv.len {
            inv.positionals.push(pool_push(inv.pool, argv[i][..]));
        }
        return true;
    }

    while at < argv.len {
        let word: const u8[:] = argv[at][..];
        // If --help was already seen (e.g. `app --help server start`), allow following subcommand tokens to refine target command.
        if inv.action == ACTION_HELP {
            let child_id = find_child_command(app, inv.command, word);
            if child_id >= 0 {
                inv.command = child_id;
                at += 1;
                continue;
            }
            return true;
        }
        let cmd = app.commands[inv.command];
        let forwarding = cmd.passthrough && inv.positionals.len >= cmd.passthrough_after;
        if inv.literal || forwarding {
            inv.positionals.push(pool_push(inv.pool, word));
            at += 1;
            continue;
        }
        if word == "--" {
            inv.literal = true;
            at += 1;
            continue;
        }
        if word.len >= 2 && word[0] == '-' && word[1] == '-' {
            at += 1;
            if !parse_long_opt(app, inv, word, argv, at, partial) { return false; }
            if inv.action == ACTION_VERSION { return true; }
            continue;
        }
        if word.len >= 2 && word[0] == '-' {
            let allow_dash = app.allow_dash_positionals && word[1] != 'h' &&
                             find_flag_by_short(app, inv.command, word[1]) < 0;
            if !allow_dash {
                at += 1;
                if !parse_short_opt(app, inv, word, argv, at, partial) { return false; }
                if inv.action == ACTION_VERSION { return true; }
                continue;
            }
        }
        // Built-in `completion` and `help` subcommands at root (allowed after global flags; never hijacks single-cmd positionals).
        if !partial && inv.command == 0 && inv.positionals.len == 0 && has_builtin_subcmds {
            if word == "completion" {
                inv.action = ACTION_COMPLETION;
                for i in at + 1..argv.len {
                    inv.positionals.push(pool_push(inv.pool, argv[i][..]));
                }
                if inv.positionals.len != 1 {
                    return set_diag(inv, "missing_argument", "completion expects bash, zsh, or fish");
                }
                let sh = pool_get(inv.pool[..], inv.positionals[0]);
                if sh != "bash" && sh != "zsh" && sh != "fish" {
                    return set_diag(inv, "unknown_shell", "unsupported shell", sh);
                }
                return true;
            }
            if word == "help" {
                inv.action = ACTION_HELP;
                for i in at + 1..argv.len {
                    let tok: const u8[:] = argv[i][..];
                    let child_id = find_child_command(app, inv.command, tok);
                    if child_id < 0 {
                        return set_diag(inv, "unknown_command", "unknown command", tok,
                                        command_hint(app, inv.command, tok));
                    }
                    inv.command = child_id;
                }
                return true;
            }
        }
        if inv.positionals.len == 0 {
            let child_id = find_child_command(app, inv.command, word);
            if child_id >= 0 {
                let bad = find_non_inherited_flag(app, inv, child_id);
                if bad >= 0 {
                    return set_diag(inv, "local_option", "parent option is local to its command",
                                    str("--", app.flags[bad].name[..]));
                }
                inv.command = child_id;
                at += 1;
                continue;
            }
            if cmd.require_subcommand && !partial {
                return set_diag(inv, "unknown_command", "unknown command", word,
                                command_hint(app, inv.command, word));
            }
        }
        inv.positionals.push(pool_push(inv.pool, word));
        at += 1;
    }

    if partial || inv.action != ACTION_EXECUTE { return true; }

    let final_cmd = app.commands[inv.command];
    if final_cmd.require_subcommand {
        return set_diag(inv, "missing_command", "command requires a subcommand", final_cmd.name[..]);
    }
    if inv.positionals.len < final_cmd.min_args {
        return set_diag(inv, "missing_argument", "missing required argument for", final_cmd.name[..]);
    }
    if final_cmd.max_args >= 0 && inv.positionals.len > final_cmd.max_args {
        return set_diag(inv, "unexpected_argument", "unexpected argument",
                        pool_get(inv.pool[..], inv.positionals[final_cmd.max_args]));
    }
    return true;
}

fn parse_argv<Word>(app: const AppSpec&, argv: const Word[:], inv: Invocation&) -> bool {
    return parse_argv_impl(app, argv, inv, false);
}
