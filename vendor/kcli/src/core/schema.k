// Core CLI schema, value sources, strict numeric parsers, and spelling hints.
namespace kcli;

import std;

const API_VERSION: i64 = 1;

const KIND_SWITCH:  i64 = 0;
const KIND_TEXT:    i64 = 1;
const KIND_INTEGER: i64 = 2;
const KIND_FLOAT:   i64 = 3;
const KIND_CHOICE:  i64 = 4;

const ACTION_EXECUTE:    i64 = 0;
const ACTION_HELP:       i64 = 1;
const ACTION_VERSION:    i64 = 2;
const ACTION_COMPLETION: i64 = 3;
const ACTION_COMPLETE:   i64 = 4;

const SRC_NONE:    i64 = 0;
const SRC_DEFAULT: i64 = 1;
const SRC_CONFIG:  i64 = 2;
const SRC_ENV:     i64 = 3;
const SRC_CLI:     i64 = 4;

const REDACTED_MARKER: const u8[:] = "<redacted>";

fn source_name(src: i64) -> const u8[:] {
    if src == SRC_CLI { return "cli"; }
    if src == SRC_ENV { return "env"; }
    if src == SRC_CONFIG { return "config"; }
    if src == SRC_DEFAULT { return "default"; }
    return "none";
}

struct Span {
    off: i64 = 0,
    len: i64 = 0,
}

fn pool_push(pool: u8[>..]&, s: const u8[:]) -> Span {
    let off = pool.len;
    pool.append(s);
    return Span { off: off, len: s.len };
}

fn pool_get(pool: const u8[:], sp: Span) -> const u8[:] {
    if sp.off < 0 || sp.len < 0 || sp.off + sp.len > pool.len { return ""; }
    return pool[sp.off..sp.off + sp.len];
}

struct CommandSpec {
    name:               u8[..63]  = "",
    alias:              u8[..63]  = "",
    parent:             i64       = 0,
    summary:            u8[..191] = "",
    arguments:          u8[..127] = "",
    examples:           u8[..255] = "",
    min_args:           i64       = 0,
    max_args:           i64       = 0, // -1 allows unlimited
    require_subcommand: bool      = false,
    passthrough:        bool      = false,
    passthrough_after:  i64       = 1,
    option_scope:       i64       = -1,
    hidden:             bool      = false,
}

struct FlagSpec {
    command:          i64       = 0,
    name:              u8[..63]  = "",
    alias:             u8[..63]  = "",
    short:             u8        = 0,
    kind:              i64       = KIND_SWITCH,
    value_name:        u8[..31]  = "",
    summary:           u8[..191] = "",
    choices:           u8[..255] = "", // pipe-separated tokens
    env_var:           u8[..63]  = "",
    config_key:        u8[..63]  = "",
    default_value:     u8[..255] = "",
    implicit_value:    u8[..63]  = "",
    arity:             i64       = 1,
    has_default:       bool      = false,
    repeatable:       bool      = false,
    is_count:         bool      = false,
    required:         bool      = false,
    inherit:          bool      = false,
    sensitive:        bool      = false,
    allow_dash_value: bool      = false,
    conflicts_with:    u8[..127] = "",
    requires_flag:     u8[..127] = "",
    deprecated_reason: u8[..127] = "",
}

struct PositionalSpec {
    command:       i64       = 0,
    name:          u8[..63]  = "",
    summary:       u8[..191] = "",
    required:      bool      = false,
    variadic:      bool      = false,
    default_value: u8[..255] = "",
    has_default:   bool      = false,
}

root struct AppSpec {
    commands:               CommandSpec[>..]    = [],
    flags:                  FlagSpec[>..]       = [],
    positionals:            PositionalSpec[>..] = [],
    version:                u8[..63]            = "",
    allow_dash_positionals: bool                = false,
}

struct ParsedOccurrence {
    flag: i64  = -1,
    span: Span = Span { .. },
}

struct ResolvedFlag {
    flag:    i64  = -1,
    source:  i64  = SRC_NONE,
    count:   i64  = 0,
    present: bool = false,
    active:  bool = false,
    span:    Span = Span { .. },
}

root struct Invocation {
    command:     i64                    = 0,
    action:      i64                    = ACTION_EXECUTE,
    pending:     i64                    = -1,
    literal:     bool                   = false,
    code:        u8[..31]               = "",
    error:       u8[>..]                = [],
    pool:        u8[>..]                = [],
    values:      ParsedOccurrence[>..]  = [],
    positionals: Span[>..]              = [],
    resolved:    ResolvedFlag[>..]      = [],
}

fn is_ascii_letter(b: u8) -> bool {
    return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z');
}

fn is_ascii_digit(b: u8) -> bool {
    return b >= '0' && b <= '9';
}

fn valid_ident_name(name: const u8[:]) -> bool {
    if name.len == 0 || !is_ascii_letter(name[0]) { return false; }
    for b in name {
        if !is_ascii_letter(b) && !is_ascii_digit(b) && b != '-' && b != '_' { return false; }
    }
    return true;
}

fn valid_command_name(name: const u8[:]) -> bool {
    if name.len == 0 || !is_ascii_letter(name[0]) { return false; }
    for b in name {
        if !is_ascii_letter(b) && !is_ascii_digit(b) && b != '-' && b != '_' && b != ':' { return false; }
    }
    return true;
}

fn is_reserved_command(name: const u8[:]) -> bool {
    return name == "help" || name == "completion" || name == "__complete";
}

// Strict signed 64-bit decimal parser (no leading/trailing whitespace, overflow-checked).
// Also targeted by CBMC formal verification.
fn strict_parse_i64(s: const u8[:], out: i64&) -> bool {
    if s.len == 0 { return false; }
    var neg = false;
    var i: i64 = 0;
    if s[0] == '-' {
        neg = true;
        i = 1;
    } else if s[0] == '+' {
        i = 1;
    }
    if i >= s.len { return false; }
    var acc: u64 = 0;
    let limit: u64 = if neg { 9223372036854775808 } else { 9223372036854775807 };
    while i < s.len {
        let ch = s[i];
        if ch < '0' || ch > '9' { return false; }
        let d: u64 = ch - '0';
        if acc > (limit - d) / 10 { return false; }
        acc = acc * 10 + d;
        i += 1;
    }
    if neg {
        if acc == 9223372036854775808 {
            out = (-9223372036854775807) - 1;
        } else {
            out = -(acc as! i64);
        }
    } else {
        out = acc as! i64;
    }
    return true;
}

fn strict_parse_f64(s: const u8[:], out: f64&) -> bool {
    if s.len == 0 { return false; }
    for b in s {
        if b <= 32 || b == 127 { return false; }
    }
    let v, ok = parse_flt(s);
    if !ok || v - v != 0.0 { return false; }
    out = v;
    return true;
}

fn strict_parse_bool(s: const u8[:], out: bool&) -> bool {
    if s == "true" || s == "1" { out = true; return true; }
    if s == "false" || s == "0" { out = false; return true; }
    return false;
}

fn choice_contains(choices: const u8[:], value: const u8[:]) -> bool {
    if choices.len == 0 { return false; }
    for item in split(choices, '|') {
        if item == value { return true; }
    }
    return false;
}

fn flag_value_valid(flag: const FlagSpec&, value: const u8[:]) -> bool {
    if flag.kind == KIND_SWITCH {
        var b = false;
        return strict_parse_bool(value, b);
    }
    if flag.kind == KIND_INTEGER {
        var n: i64 = 0;
        return strict_parse_i64(value, n);
    }
    if flag.kind == KIND_FLOAT {
        var f: f64 = 0.0;
        return strict_parse_f64(value, f);
    }
    if flag.kind == KIND_CHOICE {
        return choice_contains(flag.choices[..], value);
    }
    return true;
}

// Damerau-Levenshtein distance == 1 check (insert, delete, substitute, adjacent transpose).
// Also targeted by CBMC formal verification.
fn close_spelling(a: const u8[:], b: const u8[:]) -> bool {
    if a.len < 2 || b.len < 2 { return false; }
    let diff = if a.len >= b.len { a.len - b.len } else { b.len - a.len };
    if diff > 1 { return false; }
    let min_len = if a.len < b.len { a.len } else { b.len };
    var i: i64 = 0;
    while i < min_len && a[i] == b[i] { i += 1; }
    if i == a.len && i == b.len { return false; }
    if a.len < b.len {
        var j = i;
        while j < a.len {
            if a[j] != b[j + 1] { return false; }
            j += 1;
        }
        return true;
    }
    if a.len > b.len {
        var j = i;
        while j < b.len {
            if a[j + 1] != b[j] { return false; }
            j += 1;
        }
        return true;
    }
    // Equal length: check single substitution or adjacent transposition.
    var sub_ok = true;
    var j = i + 1;
    while j < a.len {
        if a[j] != b[j] { sub_ok = false; break; }
        j += 1;
    }
    if sub_ok { return true; }
    if i + 1 < a.len && a[i] == b[i + 1] && a[i + 1] == b[i] {
        var k = i + 2;
        while k < a.len {
            if a[k] != b[k] { return false; }
            k += 1;
        }
        return true;
    }
    return false;
}

fn flag_visible(app: const AppSpec&, command: i64, flag: const FlagSpec&) -> bool {
    if command < 0 || command >= app.commands.len { return false; }
    if command == flag.command || app.commands[command].option_scope == flag.command { return true; }
    if !flag.inherit { return false; }
    var parent = command;
    while parent > 0 {
        parent = app.commands[parent].parent;
        if parent == flag.command || app.commands[parent].option_scope == flag.command { return true; }
    }
    return false;
}

fn find_child_command(app: const AppSpec&, parent: i64, word: const u8[:]) -> i64 {
    if word.len == 0 { return -1; }
    for i in 1..app.commands.len {
        let cmd = app.commands[i];
        if cmd.parent == parent && (cmd.name[..] == word || (cmd.alias.len > 0 && cmd.alias[..] == word)) {
            return i;
        }
    }
    return -1;
}

fn find_flag_by_name(app: const AppSpec&, command: i64, name: const u8[:]) -> i64 {
    for i in app.flags.len {
        let f = app.flags[i];
        if flag_visible(app, command, f) && (f.name[..] == name || (f.alias.len > 0 && f.alias[..] == name)) { return i; }
    }
    return -1;
}

fn find_flag_by_short(app: const AppSpec&, command: i64, ch: u8) -> i64 {
    if ch == 0 { return -1; }
    for i in app.flags.len {
        let f = app.flags[i];
        if flag_visible(app, command, f) && f.short == ch { return i; }
    }
    return -1;
}

fn validate_app(app: const AppSpec&, err: u8[>..]&) -> bool {
    err.clear();
    if app.commands.len == 0 {
        err.append("app schema requires a root command");
        return false;
    }
    for i in app.commands.len {
        let c = app.commands[i];
        if !valid_command_name(c.name[..]) {
            format(err, "invalid command name at index ", i);
            return false;
        }
        if i > 0 && (c.parent < 0 || c.parent >= i) {
            format(err, "invalid parent index for command ", c.name[..]);
            return false;
        }
        if c.min_args < 0 || c.max_args < -1 || (c.max_args >= 0 && c.min_args > c.max_args) {
            format(err, "invalid positional bounds for command ", c.name[..]);
            return false;
        }
        if c.passthrough && (c.passthrough_after < 1 || (c.max_args >= 0 && c.passthrough_after > c.max_args)) {
            format(err, "invalid passthrough bounds for command ", c.name[..]);
            return false;
        }
        if c.option_scope < -1 || (c.option_scope >= 0 &&
           (c.option_scope == 0 || c.option_scope >= i || app.commands[c.option_scope].parent != c.parent)) {
            format(err, "invalid option_scope for command ", c.name[..]);
            return false;
        }
        if c.alias.len > 0 && (!valid_command_name(c.alias[..]) || c.alias[..] == c.name[..]) {
            format(err, "invalid alias for command ", c.name[..]);
            return false;
        }
        if i > 0 && c.parent == 0 && (is_reserved_command(c.name[..]) || (c.alias.len > 0 && is_reserved_command(c.alias[..]))) {
            format(err, "reserved top-level command name ", c.name[..]);
            return false;
        }
        if i > 0 {
            for j in 1..i {
                let prev = app.commands[j];
                if prev.parent == c.parent {
                    if prev.name[..] == c.name[..] ||
                       (c.alias.len > 0 && prev.name[..] == c.alias[..]) ||
                       (prev.alias.len > 0 && (prev.alias[..] == c.name[..] || (c.alias.len > 0 && prev.alias[..] == c.alias[..]))) {
                        format(err, "duplicate sibling command or alias ", c.name[..]);
                        return false;
                    }
                }
            }
        }
    }
    for i in app.flags.len {
        let f = app.flags[i];
        if f.command < 0 || f.command >= app.commands.len {
            format(err, "flag command index out of range for --", f.name[..]);
            return false;
        }
        if !valid_ident_name(f.name[..]) || f.name[..] == "help" || f.name[..] == "version" {
            format(err, "invalid or reserved flag name --", f.name[..]);
            return false;
        }
        if f.alias.len > 0 && (!valid_ident_name(f.alias[..]) || f.alias[..] == "help" || f.alias[..] == "version" || f.alias[..] == f.name[..]) {
            format(err, "invalid flag alias --", f.alias[..]);
            return false;
        }
        if f.short != 0 && (f.short == 'h' || (!is_ascii_letter(f.short) && !is_ascii_digit(f.short))) {
            format(err, "invalid or reserved short flag for --", f.name[..]);
            return false;
        }
        if f.kind < KIND_SWITCH || f.kind > KIND_CHOICE {
            format(err, "invalid kind for --", f.name[..]);
            return false;
        }
        if f.kind == KIND_CHOICE && f.choices.len == 0 {
            format(err, "choice flag missing choices: --", f.name[..]);
            return false;
        }
        if f.arity != 1 && f.arity != 2 {
            format(err, "invalid arity for --", f.name[..]);
            return false;
        }
        if f.arity == 2 && (f.kind == KIND_SWITCH || f.implicit_value.len > 0) {
            format(err, "invalid 2-arity configuration for --", f.name[..]);
            return false;
        }
        if f.implicit_value.len > 0 && (f.kind == KIND_SWITCH || !flag_value_valid(f, f.implicit_value[..])) {
            format(err, "invalid implicit_value for --", f.name[..]);
            return false;
        }
        if f.has_default && !flag_value_valid(f, f.default_value[..]) {
            format(err, "invalid default value for --", f.name[..]);
            return false;
        }
        // Check duplicate long/short in any overlapping command visibility.
        for j in 0..i {
            let prev = app.flags[j];
            for cmd in app.commands.len {
                if flag_visible(app, cmd, f) && flag_visible(app, cmd, prev) {
                    if prev.name[..] == f.name[..] ||
                       (f.alias.len > 0 && prev.name[..] == f.alias[..]) ||
                       (prev.alias.len > 0 && (prev.alias[..] == f.name[..] || (f.alias.len > 0 && prev.alias[..] == f.alias[..]))) {
                        format(err, "duplicate flag --", f.name[..]);
                        return false;
                    }
                    if f.short != 0 && prev.short == f.short {
                        format(err, "duplicate short flag for --", f.name[..]);
                        return false;
                    }
                }
            }
        }
    }
    // Validate conflicts_with and requires_flag references (no typos, no self-reference).
    for i in app.flags.len {
        let f = app.flags[i];
        if f.conflicts_with.len > 0 {
            for target in split(f.conflicts_with[..], '|') {
                if target.len == 0 || target == f.name[..] || find_flag_by_name(app, f.command, target) < 0 {
                    format(err, "invalid conflicts_with target '", target, "' on --", f.name[..]);
                    return false;
                }
            }
        }
        if f.requires_flag.len > 0 {
            for target in split(f.requires_flag[..], '|') {
                if target.len == 0 || target == f.name[..] || find_flag_by_name(app, f.command, target) < 0 {
                    format(err, "invalid requires_flag target '", target, "' on --", f.name[..]);
                    return false;
                }
            }
        }
    }
    // Validate positional ordering per command: required before optional, variadic only last.
    for cmd_i in app.commands.len {
        var seen_optional = false;
        var seen_variadic = false;
        for p in app.positionals {
            if p.command != cmd_i { continue; }
            if seen_variadic {
                format(err, "variadic positional must be last on command ", app.commands[cmd_i].name[..]);
                return false;
            }
            if p.required && seen_optional {
                format(err, "required positional cannot follow optional positional on command ", app.commands[cmd_i].name[..]);
                return false;
            }
            if !p.required { seen_optional = true; }
            if p.variadic { seen_variadic = true; }
        }
    }
    return true;
}

// Helper initializers for building AppSpec imperatively or from derive.
fn app_init(app: AppSpec&, name: const u8[:], version: const u8[:] = "", summary: const u8[:] = "") {
    app.commands.clear();
    app.flags.clear();
    app.positionals.clear();
    app.version = clip_str(version, 63);
    app.allow_dash_positionals = false;
    var root_cmd = CommandSpec { .. };
    root_cmd.name = clip_str(name, 63);
    root_cmd.summary = clip_str(summary, 191);
    app.commands.push(root_cmd);
}

fn app_add_command(app: AppSpec&, cmd: CommandSpec) -> i64 {
    let idx = app.commands.len;
    app.commands.push(cmd);
    return idx;
}

fn app_add_flag(app: AppSpec&, flag: FlagSpec) -> i64 {
    let idx = app.flags.len;
    app.flags.push(flag);
    return idx;
}

fn app_add_positional(app: AppSpec&, pos: PositionalSpec) -> i64 {
    let idx = app.positionals.len;
    app.positionals.push(pos);
    return idx;
}
