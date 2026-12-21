// Adaptive Help rendering: column-wrapped, TTY-aware ANSI styling, plain fallback in pipes.
namespace kcli;

import std;

fn append_command_path(app: const AppSpec&, command: i64, out: u8[>..]&) {
    var chain: i64[>..] = [];
    var cur = command;
    while cur >= 0 && cur < app.commands.len {
        chain.push(cur);
        if cur == 0 { break; }
        cur = app.commands[cur].parent;
    }
    var i = chain.len - 1;
    while i >= 0 {
        if i < chain.len - 1 { out.push(' '); }
        out.append(app.commands[chain[i]].name[..]);
        i -= 1;
    }
}

fn help_heading(out: u8[>..]&, color: bool, title: const u8[:]) {
    if color { out.append("\x1b[1;36m"); }
    out.append(title);
    if color { out.append("\x1b[0m"); }
    out.push('\n');
}

fn help_accent(out: u8[>..]&, color: bool, text: const u8[:]) {
    if color { out.append("\x1b[1;32m"); }
    out.append(text);
    if color { out.append("\x1b[0m"); }
}

fn help_dim(out: u8[>..]&, color: bool, text: const u8[:]) {
    if color { out.append("\x1b[2m"); }
    out.append(text);
    if color { out.append("\x1b[0m"); }
}

fn append_wrapped_desc(out: u8[>..]&, text: const u8[:], indent: i64, max_cols: i64) {
    let width = if max_cols > indent + 16 { max_cols - indent } else { 40 };
    var col: i64 = 0;
    var i: i64 = 0;
    while i < text.len {
        while i < text.len && text[i] == ' ' { i += 1; }
        if i >= text.len { break; }
        var j = i;
        if text[i] == '[' {
            // Keep bracketed metadata tags like [env: VAR] atomic when wrapping.
            while j < text.len && text[j] != ']' && text[j] != '\n' { j += 1; }
            if j < text.len && text[j] == ']' { j += 1; }
        } else {
            while j < text.len && text[j] != ' ' && text[j] != '\n' { j += 1; }
        }
        let word = text[i..j];
        if col > 0 && col + 1 + word.len > width {
            out.push('\n');
            for _ in indent { out.push(' '); }
            col = 0;
        } else if col > 0 {
            out.push(' ');
            col += 1;
        }
        out.append(word);
        col += word.len;
        if j < text.len && text[j] == '\n' {
            out.push('\n');
            for _ in indent { out.push(' '); }
            col = 0;
            i = j + 1;
        } else {
            i = j;
        }
    }
}

fn format_flag_label(f: const FlagSpec&, out: u8[>..]&) {
    if f.short != 0 {
        out.push('-');
        out.push(f.short);
        out.append(", ");
    } else {
        out.append("    ");
    }
    out.append("--");
    out.append(f.name[..]);
    if f.kind != KIND_SWITCH {
        out.push(' ');
        if f.value_name.len > 0 {
            out.append(f.value_name[..]);
        } else if f.kind == KIND_INTEGER {
            out.append("<INT>");
        } else if f.kind == KIND_FLOAT {
            out.append("<FLOAT>");
        } else if f.kind == KIND_CHOICE {
            out.append("<CHOICE>");
        } else {
            out.append("<VALUE>");
        }
    }
}

fn render_help(app: const AppSpec&, command: i64, cols: i64, color: bool, out: u8[>..]&) {
    if command < 0 || command >= app.commands.len { return; }
    let cmd = app.commands[command];
    let max_cols = if cols >= 40 { cols } else { 80 };

    if cmd.summary.len > 0 {
        out.append(cmd.summary[..]);
        out.append("\n\n");
    }

    // Usage line.
    help_heading(out, color, "Usage:");
    out.append("  ");
    var path_buf: u8[>..] = [];
    append_command_path(app, command, path_buf);
    help_accent(out, color, path_buf[..]);

    var has_children = false;
    for i in 1..app.commands.len {
        if app.commands[i].parent == command && !app.commands[i].hidden {
            has_children = true;
            break;
        }
    }
    out.append(" [OPTIONS]");
    if has_children {
        out.append(if cmd.require_subcommand { " <COMMAND>" } else { " [COMMAND]" });
    }
    if cmd.arguments.len > 0 {
        out.push(' ');
        out.append(cmd.arguments[..]);
    }
    out.push('\n');

    // Subcommands section.
    if has_children {
        out.push('\n');
        help_heading(out, color, "Commands:");
        var width: i64 = 0;
        for i in 1..app.commands.len {
            let sub = app.commands[i];
            if sub.parent != command || sub.hidden { continue; }
            var l = sub.name.len;
            if sub.alias.len > 0 { l += sub.alias.len + 2; }
            if l > width { width = l; }
        }
        if command == 0 {
            if 4 > width { width = 4; } // help
            if 10 > width { width = 10; } // completion
        }
        for i in 1..app.commands.len {
            let sub = app.commands[i];
            if sub.parent != command || sub.hidden { continue; }
            var label: u8[>..] = [];
            label.append(sub.name[..]);
            if sub.alias.len > 0 { format(label, ", ", sub.alias[..]); }
            out.append("  ");
            help_accent(out, color, label[..]);
            let spaces = width - label.len + 2;
            for _ in spaces { out.push(' '); }
            append_wrapped_desc(out, sub.summary[..], width + 4, max_cols);
            out.push('\n');
        }
        if command == 0 {
            out.append("  ");
            help_accent(out, color, "completion");
            for _ in width - 10 + 2 { out.push(' '); }
            out.append("Generate shell completion script (bash, zsh, fish)\n");
            out.append("  ");
            help_accent(out, color, "help");
            for _ in width - 4 + 2 { out.push(' '); }
            out.append("Show help for a command\n");
        }
    }

    // Arguments section (when declared via PositionalSpec).
    var has_pos = false;
    var pos_width: i64 = 0;
    for p in app.positionals {
        if p.command == command {
            has_pos = true;
            if p.name.len > pos_width { pos_width = p.name.len; }
        }
    }
    if has_pos {
        out.push('\n');
        help_heading(out, color, "Arguments:");
        for p in app.positionals {
            if p.command != command { continue; }
            out.append("  ");
            help_accent(out, color, p.name[..]);
            for _ in pos_width - p.name.len + 2 { out.push(' '); }
            var desc: u8[>..] = [];
            desc.append(p.summary[..]);
            if p.required { desc.append(" [required]"); }
            else if p.has_default { format(desc, " [default: ", p.default_value[..], "]"); }
            append_wrapped_desc(out, desc[..], pos_width + 4, max_cols);
            out.push('\n');
        }
    }

    // Options section.
    out.push('\n');
    help_heading(out, color, "Options:");
    var opt_width: i64 = 10; // "-h, --help"
    if app.version.len > 0 && 13 > opt_width { opt_width = 13; } // "    --version"
    for f in app.flags {
        if !flag_visible(app, command, f) { continue; }
        var lbl: u8[>..] = [];
        format_flag_label(f, lbl);
        if lbl.len > opt_width { opt_width = lbl.len; }
    }
    for f in app.flags {
        if !flag_visible(app, command, f) { continue; }
        var lbl: u8[>..] = [];
        format_flag_label(f, lbl);
        out.append("  ");
        help_accent(out, color, lbl[..]);
        let spaces = opt_width - lbl.len + 2;
        for _ in spaces { out.push(' '); }
        var desc: u8[>..] = [];
        if f.summary.len > 0 { desc.append(f.summary[..]); }
        if f.choices.len > 0 {
            if desc.len > 0 { desc.push(' '); }
            format(desc, "[choices: ", f.choices[..], "]");
        }
        if f.env_var.len > 0 {
            if desc.len > 0 { desc.push(' '); }
            format(desc, "[env: ", f.env_var[..], "]");
        }
        if f.required {
            if desc.len > 0 { desc.push(' '); }
            desc.append("[required]");
        } else if f.has_default && (f.kind != KIND_SWITCH || f.default_value[..] == "true") {
            if desc.len > 0 { desc.push(' '); }
            if f.sensitive {
                format(desc, "[default: ", REDACTED_MARKER, "]");
            } else {
                format(desc, "[default: ", f.default_value[..], "]");
            }
        }
        if f.deprecated_reason.len > 0 {
            if desc.len > 0 { desc.push(' '); }
            format(desc, "[deprecated: ", f.deprecated_reason[..], "]");
        }
        append_wrapped_desc(out, desc[..], opt_width + 4, max_cols);
        out.push('\n');
    }
    out.append("  ");
    help_accent(out, color, "-h, --help");
    for _ in opt_width - 10 + 2 { out.push(' '); }
    out.append("Show this help message\n");
    if app.version.len > 0 {
        out.append("  ");
        help_accent(out, color, "    --version");
        for _ in opt_width - 13 + 2 { out.push(' '); }
        out.append("Print version information\n");
    }

    if cmd.examples.len > 0 {
        out.push('\n');
        help_heading(out, color, "Examples:");
        help_dim(out, color, cmd.examples[..]);
        if cmd.examples[cmd.examples.len - 1] != '\n' { out.push('\n'); }
    }
}
