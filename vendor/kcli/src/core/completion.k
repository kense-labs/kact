// Shell completion scripts (bash, zsh, fish) and dynamic __complete candidate protocol.
namespace kcli;

import std;

fn push_unique_candidate(candidates: u8[>..]&, cand: const u8[:]) {
    if cand.len == 0 { return; }
    // Check if cand already exists as a complete line in candidates.
    var pos: i64 = 0;
    while pos < candidates.len {
        var end = pos;
        while end < candidates.len && candidates[end] != '\n' { end += 1; }
        if candidates[pos..end] == cand { return; }
        pos = end + 1;
    }
    candidates.append(cand);
    candidates.push('\n');
}

fn suggest_if_prefix(candidates: u8[>..]&, cand: const u8[:], prefix: const u8[:]) {
    if starts_with(cand, prefix) {
        push_unique_candidate(candidates, cand);
    }
}

fn complete_choice_values(f: const FlagSpec&, prefix: const u8[:], head: const u8[:], out: u8[>..]&) {
    if f.kind != KIND_CHOICE { return; }
    for item in split(f.choices[..], '|') {
        if starts_with(item, prefix) {
            if head.len > 0 {
                push_unique_candidate(out, str(head, item));
            } else {
                push_unique_candidate(out, item);
            }
        }
    }
}

fn complete_words_with<Provider, Word>(app: const AppSpec&, words: const Word[:], out: u8[>..]&) {
    out.clear();
    var check_err: u8[>..] = [];
    if !validate_app(app, check_err) { return; }

    let cur: const u8[:] = if words.len > 0 { words[words.len - 1][..] } else { "" };
    let prefix_count = if words.len > 0 { words.len - 1 } else { 0 };

    // Built-in completion for `completion <shell>` and `help <subcommand...>`.
    let has_builtin_subcmds = app.commands.len > 1 || app.commands[0].max_args == 0;
    if has_builtin_subcmds && prefix_count >= 1 {
        let first: const u8[:] = words[0][..];
        if first == "completion" {
            if prefix_count == 1 {
                suggest_if_prefix(out, "bash", cur);
                suggest_if_prefix(out, "zsh", cur);
                suggest_if_prefix(out, "fish", cur);
            }
            return;
        }
        if first == "help" {
            var cmd_id: i64 = 0;
            for i in 1..prefix_count {
                let next_id = find_child_command(app, cmd_id, words[i][..]);
                if next_id < 0 { return; }
                cmd_id = next_id;
            }
            for i in 1..app.commands.len {
                let sub = app.commands[i];
                if sub.parent == cmd_id && !sub.hidden {
                    suggest_if_prefix(out, sub.name[..], cur);
                }
            }
            return;
        }
    }

    var inv = Invocation { .. };
    if !parse_argv_impl(app, words[..prefix_count], inv, true) { return; }
    if inv.action != ACTION_EXECUTE { return; }

    // Pending value for previous flag?
    if inv.pending >= 0 {
        let pf = app.flags[inv.pending];
        if pf.kind == KIND_CHOICE {
            complete_choice_values(pf, cur, "", out);
        } else {
            Provider(inv.command, pf.name[..], cur, "", out);
        }
        return;
    }

    // Inline --flag=prefix completion?
    if !inv.literal && starts_with(cur, "--") {
        let name, val, attached = split_once(cur[2..], '=');
        if attached {
            let idx = find_flag_by_name(app, inv.command, name);
            if idx >= 0 {
                let head = str("--", name, "=");
                if app.flags[idx].kind == KIND_CHOICE {
                    complete_choice_values(app.flags[idx], val, head[..], out);
                } else {
                    Provider(inv.command, name, val, head[..], out);
                }
            }
            return;
        }
        // Complete long option names.
        for f in app.flags {
            if flag_visible(app, inv.command, f) {
                suggest_if_prefix(out, str("--", f.name[..]), cur);
            }
        }
        suggest_if_prefix(out, "--help", cur);
        if app.version.len > 0 { suggest_if_prefix(out, "--version", cur); }
        return;
    }

    if !inv.literal && starts_with(cur, "-") {
        for f in app.flags {
            if flag_visible(app, inv.command, f) {
                suggest_if_prefix(out, str("--", f.name[..]), cur);
                if f.short != 0 {
                    var sh: u8[2] = ['-', f.short];
                    suggest_if_prefix(out, sh[..], cur);
                }
            }
        }
        suggest_if_prefix(out, "-h", cur);
        return;
    }

    // Complete subcommands when no positionals yet.
    if inv.positionals.len == 0 {
        for i in 1..app.commands.len {
            let sub = app.commands[i];
            if sub.parent == inv.command && !sub.hidden {
                suggest_if_prefix(out, sub.name[..], cur);
            }
        }
        if inv.command == 0 && has_builtin_subcmds {
            suggest_if_prefix(out, "help", cur);
            suggest_if_prefix(out, "completion", cur);
        }
    }
    // Allow dynamic runtime positional suggestions as well.
    Provider(inv.command, "", cur, "", out);
}

fn complete_words<Word>(app: const AppSpec&, words: const Word[:], out: u8[>..]&) {
    complete_words_with(app, words, out) { cmd, flag, prefix, head, buf =>
        let _ = cmd; let _ = flag; let _ = prefix; let _ = head; let _ = buf;
    };
}

fn generate_completion_script(app: const AppSpec&, shell: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if app.commands.len == 0 || !valid_ident_name(app.commands[0].name[..]) { return false; }
    let prog = app.commands[0].name[..];
    var fn_name: u8[>..] = [];
    fn_name.append("_kcli_");
    for b in prog {
        fn_name.push(if is_ascii_letter(b) || is_ascii_digit(b) { b } else { '_' });
    }
    if shell == "bash" {
        format(out,
            fn_name[..], "() {\n",
            "  local IFS=$'\\n'\n",
            "  local words=(\"${COMP_WORDS[@]:1:COMP_CWORD}\")\n",
            "  COMPREPLY=($(\"", prog, "\" __complete \"${words[@]}\"))\n",
            "}\n",
            "complete -o default -F ", fn_name[..], " ", prog, "\n");
        return true;
    }
    if shell == "zsh" {
        format(out,
            "#compdef ", prog, "\n",
            fn_name[..], "() {\n",
            "  local -a completions\n",
            "  completions=(${(f)\"$(\"", prog, "\" __complete \"${words[@]:1:$((CURRENT-1))}\")\"})\n",
            "  compadd -a completions\n",
            "}\n",
            "compdef ", fn_name[..], " ", prog, "\n");
        return true;
    }
    if shell == "fish" {
        format(out,
            "function ", fn_name[..], "\n",
            "  set -l tokens (commandline -opc)\n",
            "  set -l cur (commandline -ct)\n",
            "  set -e tokens[1]\n",
            "  \"", prog, "\" __complete $tokens $cur\n",
            "end\n",
            "complete -c ", prog, " -f -a '(", fn_name[..], ")'\n");
        return true;
    }
    return false;
}
