// Four-layer precedence merge (CLI > Env > Config > Default), source tracking, and constraint checks.
namespace kcli;

import std;

struct ConfigEntry {
    key: const u8[:] = "",
    val: const u8[:] = "",
}

// Pure precedence selector (CLI > Env > Config > Default).
// Anchored to TLA+ MergePrecedence.tla and verified for monotonicity.
fn select_winning_layer(has_cli: bool, has_env: bool, has_cfg: bool, has_def: bool) -> i64 {
    if has_cli { return SRC_CLI; }
    if has_env { return SRC_ENV; }
    if has_cfg { return SRC_CONFIG; }
    if has_def { return SRC_DEFAULT; }
    return SRC_NONE;
}

fn lookup_config_entry(config: const ConfigEntry[:], key: const u8[:]) -> i64 {
    if key.len == 0 { return -1; }
    var idx: i64 = -1;
    for i in config.len {
        if config[i].key == key && config[i].val.len > 0 { idx = i; }
    }
    return idx;
}

fn switch_is_enabled(raw: const u8[:]) -> bool {
    var b = false;
    return strict_parse_bool(raw, b) && b;
}

fn resolve_and_check(app: const AppSpec&, ctx: const Context&, config: const ConfigEntry[:],
                     inv: Invocation&) -> bool {
    inv.resolved.clear();
    if inv.action != ACTION_EXECUTE { return true; }

    // Layer 1..4 resolution per flag.
    for i in app.flags.len {
        let f = app.flags[i];
        var r = ResolvedFlag { flag: i, source: SRC_NONE, count: 0, present: false, active: false, span: Span { .. } };
        if !flag_visible(app, inv.command, f) {
            inv.resolved.push(r);
            continue;
        }

        // Check CLI occurrences (for @Count switches, true/1 increments and false/0 resets to 0).
        var cli_seen: i64 = 0;
        var cli_eff_count: i64 = 0;
        var cli_last = Span { .. };
        for v in inv.values {
            if v.flag == i {
                cli_seen += 1;
                cli_last = v.span;
                if f.is_count {
                    if switch_is_enabled(pool_get(inv.pool[..], v.span)) {
                        cli_eff_count += 1;
                    } else {
                        cli_eff_count = 0;
                    }
                } else {
                    cli_eff_count += 1;
                }
            }
        }
        let has_cli = cli_seen > 0;

        // Check Env layer (non-empty value).
        var env_buf: u8[>..] = [];
        let has_env = f.env_var.len > 0 && ctx_get_env(ctx, f.env_var[..], env_buf) && env_buf.len > 0;

        // Check Config layer (symmetric with Env: non-empty value).
        let ckey: const u8[:] = if f.config_key.len > 0 { f.config_key[..] } else { f.name[..] };
        let cfg_idx = lookup_config_entry(config, ckey);
        let has_cfg = cfg_idx >= 0;

        let has_def = f.has_default;
        let winner = select_winning_layer(has_cli, has_env, has_cfg, has_def);

        if winner == SRC_CLI {
            r.source = SRC_CLI;
            r.count = cli_eff_count;
            r.present = true;
            r.span = cli_last;
            r.active = if f.kind == KIND_SWITCH {
                if f.is_count { cli_eff_count > 0 } else { switch_is_enabled(pool_get(inv.pool[..], cli_last)) }
            } else { true };
        } else if winner == SRC_ENV {
            if !flag_value_valid(f, env_buf[..]) {
                return set_diag(inv, "invalid_env_value",
                                str("invalid environment value in ", f.env_var[..], " for"),
                                str("--", f.name[..]));
            }
            r.source = SRC_ENV;
            let enabled = switch_is_enabled(env_buf[..]);
            r.count = if f.is_count && !enabled { 0 } else { 1 };
            r.present = true;
            r.active = if f.kind == KIND_SWITCH { enabled } else { true };
            r.span = pool_push(inv.pool, env_buf[..]);
        } else if winner == SRC_CONFIG {
            let cv = config[cfg_idx].val;
            if !flag_value_valid(f, cv) {
                return set_diag(inv, "invalid_config_value",
                                str("invalid config value in key ", ckey, " for"),
                                str("--", f.name[..]));
            }
            r.source = SRC_CONFIG;
            let enabled = switch_is_enabled(cv);
            r.count = if f.is_count && !enabled { 0 } else { 1 };
            r.present = true;
            r.active = if f.kind == KIND_SWITCH { enabled } else { true };
            r.span = pool_push(inv.pool, cv);
        } else if winner == SRC_DEFAULT {
            r.source = SRC_DEFAULT;
            r.count = 0;
            r.present = false;
            r.active = false;
            r.span = pool_push(inv.pool, f.default_value[..]);
        }
        inv.resolved.push(r);
    }

    // Constraint checks: Required (present), Conflicts & Requires (active — disabled switches do NOT trigger).
    for i in app.flags.len {
        let f = app.flags[i];
        if !flag_visible(app, inv.command, f) { continue; }
        let r = inv.resolved[i];

        if f.required && !r.present {
            return set_diag(inv, "missing_required", "missing required option", str("--", f.name[..]));
        }

        if r.active && f.conflicts_with.len > 0 {
            for target in split(f.conflicts_with[..], '|') {
                let other_idx = find_flag_by_name(app, inv.command, target);
                if other_idx >= 0 && inv.resolved[other_idx].active {
                    return set_diag(inv, "conflicting_options",
                                    str("option --", f.name[..], " conflicts with"),
                                    str("--", app.flags[other_idx].name[..]));
                }
            }
        }

        if r.active && f.requires_flag.len > 0 {
            for target in split(f.requires_flag[..], '|') {
                let req_idx = find_flag_by_name(app, inv.command, target);
                if req_idx < 0 || !inv.resolved[req_idx].active {
                    return set_diag(inv, "missing_dependency",
                                    str("option --", f.name[..], " requires"),
                                    str("--", target));
                }
            }
        }
    }

    return true;
}

// Query helpers on a resolved Invocation.
fn resolved_source(inv: const Invocation&, flag_idx: i64) -> i64 {
    if flag_idx < 0 || flag_idx >= inv.resolved.len { return SRC_NONE; }
    return inv.resolved[flag_idx].source;
}

fn resolved_present(inv: const Invocation&, flag_idx: i64) -> bool {
    if flag_idx < 0 || flag_idx >= inv.resolved.len { return false; }
    return inv.resolved[flag_idx].present;
}

fn resolved_active(inv: const Invocation&, flag_idx: i64) -> bool {
    if flag_idx < 0 || flag_idx >= inv.resolved.len { return false; }
    return inv.resolved[flag_idx].active;
}

fn resolved_count(inv: const Invocation&, flag_idx: i64) -> i64 {
    if flag_idx < 0 || flag_idx >= inv.resolved.len { return 0; }
    return inv.resolved[flag_idx].count;
}

fn resolved_text(inv: const Invocation&, flag_idx: i64) -> const u8[:] {
    if flag_idx < 0 || flag_idx >= inv.resolved.len { return ""; }
    if inv.resolved[flag_idx].source == SRC_NONE { return ""; }
    return pool_get(inv.pool[..], inv.resolved[flag_idx].span);
}

fn resolved_occurrence(inv: const Invocation&, flag_idx: i64, occ_index: i64) -> const u8[:] {
    var seen: i64 = 0;
    for v in inv.values {
        if v.flag == flag_idx {
            if seen == occ_index { return pool_get(inv.pool[..], v.span); }
            seen += 1;
        }
    }
    return "";
}

fn positional_text(inv: const Invocation&, idx: i64) -> const u8[:] {
    if idx < 0 || idx >= inv.positionals.len { return ""; }
    return pool_get(inv.pool[..], inv.positionals[idx]);
}

// Format a safe diagnostic summary of resolved flag sources (redacts @Sensitive flags).
fn format_sources_report(app: const AppSpec&, inv: const Invocation&, out: u8[>..]&) {
    for i in app.flags.len {
        let f = app.flags[i];
        if !flag_visible(app, inv.command, f) { continue; }
        let r = inv.resolved[i];
        format(out, "--", f.name[..], "=");
        if f.sensitive {
            out.append(if r.source == SRC_NONE { "<unset>" } else { REDACTED_MARKER });
        } else {
            out.append(resolved_text(inv, i));
        }
        format(out, " [", source_name(r.source), "]\n");
    }
}
