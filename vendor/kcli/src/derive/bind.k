// Compile-time schema derivation, typed struct binding, explicit router, and command execution.
namespace kcli;

import std;

// Compile-time kind inference via function overloading.
fn infer_flag_kind(v: bool) -> i64 { let _ = v; return KIND_SWITCH; }
fn infer_flag_kind(v: i64) -> i64 { let _ = v; return KIND_INTEGER; }
fn infer_flag_kind(v: i32) -> i64 { let _ = v; return KIND_INTEGER; }
fn infer_flag_kind(v: f64) -> i64 { let _ = v; return KIND_FLOAT; }
fn infer_flag_kind(v: const i64[>..]&) -> i64 { let _ = v; return KIND_INTEGER; }
fn infer_flag_kind(v: const (u8[..63])[>..]&) -> i64 { let _ = v; return KIND_TEXT; }
fn infer_flag_kind(v: const (u8[..255])[>..]&) -> i64 { let _ = v; return KIND_TEXT; }
fn infer_flag_kind(v: const u8[>..]&) -> i64 { let _ = v; return KIND_TEXT; }
fn infer_flag_kind<Buf>(v: const Buf&) -> i64 { let _ = v; return KIND_TEXT; }

// Compile-time default value formatting via function overloading.
fn format_default_val(v: bool, out: u8[>..]&) -> bool {
    out.append(if v { "true" } else { "false" });
    return true;
}
fn format_default_val(v: i64, out: u8[>..]&) -> bool {
    format(out, v);
    return true;
}
fn format_default_val(v: i32, out: u8[>..]&) -> bool {
    format(out, v);
    return true;
}
fn format_default_val(v: f64, out: u8[>..]&) -> bool {
    format(out, v);
    return true;
}
fn format_default_val(v: const i64[>..]&, out: u8[>..]&) -> bool {
    let _ = v; let _ = out;
    return false;
}
fn format_default_val(v: const (u8[..63])[>..]&, out: u8[>..]&) -> bool {
    let _ = v; let _ = out;
    return false;
}
fn format_default_val(v: const (u8[..255])[>..]&, out: u8[>..]&) -> bool {
    let _ = v; let _ = out;
    return false;
}
fn format_default_val(v: const u8[>..]&, out: u8[>..]&) -> bool {
    out.append(v[..]);
    return v.len > 0;
}
fn format_default_val<Buf>(v: const Buf&, out: u8[>..]&) -> bool {
    out.append(v[..]);
    return v.len > 0;
}

// Compile-time typed field binder via concrete overloads + generic u8[..N] fallback.
// Sensitive fields never echo raw input in error messages.
fn bind_field(dst: bool&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count; let _ = sensitive;
    var b = false;
    if !strict_parse_bool(raw, b) {
        format(err, "expected true or false for ", label);
        return false;
    }
    dst = b;
    return true;
}

fn bind_field(dst: i64&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = sensitive;
    if is_count {
        dst = count;
        return true;
    }
    var n: i64 = 0;
    if !strict_parse_i64(raw, n) {
        format(err, "expected signed 64-bit integer for ", label);
        return false;
    }
    dst = n;
    return true;
}

fn bind_field(dst: i32&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = sensitive;
    if is_count {
        if count > 2147483647 {
            format(err, "count overflow for ", label);
            return false;
        }
        dst = count as! i32;
        return true;
    }
    var n: i64 = 0;
    if !strict_parse_i64(raw, n) || n < -2147483648 || n > 2147483647 {
        format(err, "expected signed 32-bit integer for ", label);
        return false;
    }
    dst = n as! i32;
    return true;
}

fn bind_field(dst: f64&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count; let _ = sensitive;
    var f: f64 = 0.0;
    if !strict_parse_f64(raw, f) {
        format(err, "expected finite floating-point number for ", label);
        return false;
    }
    dst = f;
    return true;
}

fn bind_field(dst: i64[>..]&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count; let _ = sensitive;
    var n: i64 = 0;
    if !strict_parse_i64(raw, n) {
        format(err, "expected signed 64-bit integer for ", label);
        return false;
    }
    dst.push(n);
    return true;
}

fn bind_field(dst: (u8[..63])[>..]&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count;
    if raw.len > 63 {
        if sensitive {
            format(err, "value for ", label, " (", REDACTED_MARKER, ") exceeds maximum length 63");
        } else {
            format(err, "value for ", label, " exceeds maximum length 63");
        }
        return false;
    }
    var item: u8[..63] = "";
    item.append(raw);
    dst.push(item);
    return true;
}

fn bind_field(dst: (u8[..255])[>..]&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count;
    if raw.len > 255 {
        if sensitive {
            format(err, "value for ", label, " (", REDACTED_MARKER, ") exceeds maximum length 255");
        } else {
            format(err, "value for ", label, " exceeds maximum length 255");
        }
        return false;
    }
    var item: u8[..255] = "";
    item.append(raw);
    dst.push(item);
    return true;
}

fn bind_field(dst: u8[>..]&, raw: const u8[:], count: i64, is_count: bool,
              label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count; let _ = label; let _ = sensitive; let _ = err;
    dst.clear();
    dst.append(raw);
    return true;
}

fn is_list_field(v: const i64[>..]&) -> bool { let _ = v; return true; }
fn is_list_field(v: const (u8[..63])[>..]&) -> bool { let _ = v; return true; }
fn is_list_field(v: const (u8[..255])[>..]&) -> bool { let _ = v; return true; }
fn is_list_field<Other>(v: const Other&) -> bool { let _ = v; return false; }

fn clear_list_field(v: i64[>..]&) { v.clear(); }
fn clear_list_field(v: (u8[..63])[>..]&) { v.clear(); }
fn clear_list_field(v: (u8[..255])[>..]&) { v.clear(); }
fn clear_list_field<Other>(v: Other&) { let _ = v; }

fn bind_field<Buf>(dst: Buf&, raw: const u8[:], count: i64, is_count: bool,
                   label: const u8[:], sensitive: bool, err: u8[>..]&) -> bool {
    let _ = count; let _ = is_count;
    if raw.len > dst.cap {
        if sensitive {
            format(err, "value for ", label, " (", REDACTED_MARKER, ") exceeds maximum length ", dst.cap);
        } else {
            format(err, "value for ", label, " exceeds maximum length ", dst.cap);
        }
        return false;
    }
    dst.clear();
    dst.append(raw);
    return true;
}

// Register all @Flag / @Positional fields of struct T onto command `cmd_idx` in `app`.
// If `force_global` is true, every registered flag has inherit = true.
fn register_fields_of<T>(app: AppSpec&, cmd_idx: i64, force_global: bool = false) {
    let sample = T { .. };
    var min_pos: i64 = 0;
    var max_pos: i64 = 0;
    var has_variadic = false;
    var args_usage: u8[>..] = [];

    const for <N, A> in fields<T> {
        var skip_field = false;
        const for <SKN, SKA, SKM> in decorated<Skip, T> {
            const if SKN == N { skip_field = true; }
        }
        if !skip_field {
        var is_pos = false;
        var pos_label: const u8[:] = N;
        var pos_summary: const u8[:] = "";
        const for <PN, PA, PM> in decorated<Positional, T> {
            const if PN == N {
                is_pos = true;
                if PM.label.len > 0 { pos_label = PM.label; }
                pos_summary = PM.summary;
            }
        }

        var is_req = false;
        const for <RN, RA, RM> in decorated<Required, T> {
            const if RN == N { is_req = true; }
        }

        var is_var = false;
        const for <VN, VA, VM> in decorated<Variadic, T> {
            const if VN == N { is_var = true; }
        }

        var def_buf: u8[>..] = [];
        let has_def = format_default_val(sample.A, def_buf);

        if is_pos {
            var ps = PositionalSpec { command: cmd_idx, required: is_req, variadic: is_var, .. };
            ps.name = clip_str(pos_label, 63);
            ps.summary = clip_str(pos_summary, 191);
            if !is_req && has_def {
                ps.default_value = clip_str(def_buf[..], 255);
                ps.has_default = true;
            }
            let _ = app_add_positional(app, ps);

            if args_usage.len > 0 { args_usage.push(' '); }
            if is_req {
                format(args_usage, "<", pos_label, if is_var { "...>" } else { ">" });
                min_pos += 1;
            } else {
                format(args_usage, "[", pos_label, if is_var { "...]" } else { "]" });
            }
            if is_var { has_variadic = true; }
            else { max_pos += 1; }
        } else {
            var flag_name: const u8[:] = N;
            var flag_summary: const u8[:] = "";
            const for <FN, FA, FM> in decorated<Flag, T> {
                const if FN == N {
                    if FM.name.len > 0 { flag_name = FM.name; }
                    flag_summary = FM.summary;
                }
            }

            var flag_alias: const u8[:] = "";
            const for <FAN, FAA, FAM> in decorated<FlagAlias, T> {
                const if FAN == N { flag_alias = FAM.name; }
            }

            var short_ch: u8 = 0;
            const for <SN, SA, SM> in decorated<Short, T> {
                const if SN == N { short_ch = SM.ch; }
            }

            var impl_val: const u8[:] = "";
            const for <IVN, IVA, IVM> in decorated<ImplicitValue, T> {
                const if IVN == N { impl_val = IVM.val; }
            }

            var val_name: const u8[:] = "";
            const for <VN2, VA2, VM2> in decorated<ValueName, T> {
                const if VN2 == N { val_name = VM2.label; }
            }

            var env_name: const u8[:] = "";
            const for <EN, EA, EM> in decorated<Env, T> {
                const if EN == N { env_name = EM.var_name; }
            }

            var cfg_key: const u8[:] = "";
            const for <CN, CA, CM> in decorated<ConfigKey, T> {
                const if CN == N { cfg_key = CM.key; }
            }

            var choices_str: const u8[:] = "";
            const for <CHN, CHA, CHM> in decorated<Choices, T> {
                const if CHN == N { choices_str = CHM.pipe_list; }
            }

            var is_rep = false;
            const for <RPN, RPA, RPM> in decorated<Repeatable, T> {
                const if RPN == N { is_rep = true; }
            }

            var is_cnt = false;
            const for <CTN, CTA, CTM> in decorated<Count, T> {
                const if CTN == N { is_cnt = true; is_rep = true; }
            }

            var is_sens = false;
            const for <SSN, SSA, SSM> in decorated<Sensitive, T> {
                const if SSN == N { is_sens = true; }
            }

            var is_glob = force_global;
            const for <GN, GA, GM> in decorated<Global, T> {
                const if GN == N { is_glob = true; }
            }

            var allow_dash = false;
            const for <ADN, ADA, ADM> in decorated<AllowDash, T> {
                const if ADN == N { allow_dash = true; }
            }

            var conflicts_str: const u8[:] = "";
            const for <CFN, CFA, CFM> in decorated<Conflicts, T> {
                const if CFN == N { conflicts_str = CFM.other_flags; }
            }

            var requires_str: const u8[:] = "";
            const for <RQN, RQA, RQM> in decorated<Requires, T> {
                const if RQN == N { requires_str = RQM.other_flags; }
            }

            var dep_str: const u8[:] = "";
            const for <DPN, DPA, DPM> in decorated<Deprecated, T> {
                const if DPN == N { dep_str = DPM.reason; }
            }

            var kind = infer_flag_kind(sample.A);
            if is_cnt { kind = KIND_SWITCH; }
            else if choices_str.len > 0 { kind = KIND_CHOICE; }

            var fs = FlagSpec {
                command: cmd_idx,
                short: short_ch,
                kind: kind,
                repeatable: is_rep || is_list_field(sample.A),
                is_count: is_cnt,
                required: is_req,
                inherit: is_glob,
                sensitive: is_sens,
                allow_dash_value: allow_dash,
                ..
            };
            fs.name = clip_str(flag_name, 63);
            fs.alias = clip_str(flag_alias, 63);
            fs.summary = clip_str(flag_summary, 191);
            fs.value_name = clip_str(val_name, 31);
            fs.env_var = clip_str(env_name, 63);
            fs.config_key = clip_str(cfg_key, 63);
            fs.choices = clip_str(choices_str, 255);
            fs.implicit_value = clip_str(impl_val, 63);
            fs.conflicts_with = clip_str(conflicts_str, 127);
            fs.requires_flag = clip_str(requires_str, 127);
            fs.deprecated_reason = clip_str(dep_str, 127);

            if !is_req && has_def && !is_cnt {
                fs.default_value = clip_str(def_buf[..], 255);
                fs.has_default = true;
            }
            let _ = app_add_flag(app, fs);
        }
        }
    }

    if min_pos > 0 || max_pos > 0 || has_variadic {
        app.commands[cmd_idx].min_args = min_pos;
        app.commands[cmd_idx].max_args = if has_variadic { -1 } else { max_pos };
        if app.commands[cmd_idx].arguments.len == 0 && args_usage.len > 0 {
            app.commands[cmd_idx].arguments = clip_str(args_usage[..], 127);
        }
    }
}

// Ensure a space-separated command path (e.g. "server start") exists in `app`,
// creating intermediate parent groups with require_subcommand=true automatically.
fn ensure_command_path(app: AppSpec&, path: const u8[:], summary: const u8[:],
                       alias: const u8[:] = "", examples: const u8[:] = "",
                       passthrough_after: i64 = 0, hidden: bool = false) -> i64 {
    if path.len == 0 {
        if summary.len > 0 { app.commands[0].summary = clip_str(summary, 191); }
        if examples.len > 0 { app.commands[0].examples = clip_str(examples, 255); }
        if passthrough_after > 0 {
            app.commands[0].passthrough = true;
            app.commands[0].passthrough_after = passthrough_after;
            app.commands[0].max_args = -1;
        }
        return 0;
    }
    var segs: Span[>..] = [];
    var seg_pool: u8[>..] = [];
    for tok in split(path, ' ') {
        if tok.len > 0 { segs.push(pool_push(seg_pool, tok)); }
    }
    if segs.len == 0 { return 0; }
    var parent: i64 = 0;
    for i in segs.len {
        let seg = pool_get(seg_pool[..], segs[i]);
        let is_last = i + 1 == segs.len;
        let existing = find_child_command(app, parent, seg);
        if existing >= 0 {
            parent = existing;
            if is_last {
                if summary.len > 0 { app.commands[parent].summary = clip_str(summary, 191); }
                if alias.len > 0 { app.commands[parent].alias = clip_str(alias, 63); }
                if examples.len > 0 { app.commands[parent].examples = clip_str(examples, 255); }
                if passthrough_after > 0 {
                    app.commands[parent].passthrough = true;
                    app.commands[parent].passthrough_after = passthrough_after;
                    app.commands[parent].max_args = -1;
                }
                if hidden { app.commands[parent].hidden = true; }
                app.commands[parent].require_subcommand = false;
            }
        } else {
            var c = CommandSpec { parent: parent, require_subcommand: !is_last, .. };
            c.name = clip_str(seg, 63);
            if is_last {
                c.summary = clip_str(summary, 191);
                c.alias = clip_str(alias, 63);
                c.examples = clip_str(examples, 255);
                if passthrough_after > 0 {
                    c.passthrough = true;
                    c.passthrough_after = passthrough_after;
                    c.max_args = -1;
                }
                c.hidden = hidden;
            } else {
                c.summary = clip_str(str("Manage ", seg, " commands"), 191);
            }
            parent = app_add_command(app, c);
        }
    }
    return parent;
}

// Register a struct T decorated with @Command directly using its compile-time decorator metadata.
fn register_command<T>(app: AppSpec&, alias: const u8[:] = "", examples: const u8[:] = "",
                       passthrough_after: i64 = 0, hidden: bool = false) -> i64 {
    let meta = decorator_metadata<Command, T>();
    let idx = ensure_command_path(app, meta.path, meta.summary, alias, examples, passthrough_after, hidden);
    register_fields_of<T>(app, idx, false);
    return idx;
}

// Register a struct T with explicit command path & metadata onto `app`. Returns the registered command index.
fn register_command_struct<T>(app: AppSpec&, path: const u8[:], summary: const u8[:],
                              alias: const u8[:] = "", examples: const u8[:] = "",
                              passthrough_after: i64 = 0, hidden: bool = false) -> i64 {
    let idx = ensure_command_path(app, path, summary, alias, examples, passthrough_after, hidden);
    register_fields_of<T>(app, idx, false);
    return idx;
}

// Bind a resolved Invocation directly into a strongly-typed struct T (works for both struct and root struct).
fn bind_struct<T>(app: const AppSpec&, inv: Invocation&, out: T&) -> bool {
    var pos_cursor: i64 = 0;

    const for <N, A> in fields<T> {
        var skip_field = false;
        const for <SKN, SKA, SKM> in decorated<Skip, T> {
            const if SKN == N { skip_field = true; }
        }
        if !skip_field {
        var is_pos = false;
        var pos_label: const u8[:] = N;
        const for <PN, PA, PM> in decorated<Positional, T> {
            const if PN == N {
                is_pos = true;
                if PM.label.len > 0 { pos_label = PM.label; }
            }
        }

        var is_var = false;
        const for <VN, VA, VM> in decorated<Variadic, T> {
            const if VN == N { is_var = true; }
        }

        var is_sens = false;
        const for <SSN, SSA, SSM> in decorated<Sensitive, T> {
            const if SSN == N { is_sens = true; }
        }

        if is_pos {
            if is_var && is_list_field(out.A) {
                clear_list_field(out.A);
                while pos_cursor < inv.positionals.len {
                    let raw = positional_text(inv, pos_cursor);
                    pos_cursor += 1;
                    var berr: u8[>..] = [];
                    if !bind_field(out.A, raw, 1, false, pos_label, is_sens, berr) {
                        inv.code = "bind_error";
                        inv.error.clear();
                        inv.error.append(berr[..]);
                        return false;
                    }
                }
            } else if pos_cursor < inv.positionals.len {
                let raw = positional_text(inv, pos_cursor);
                pos_cursor += 1;
                var berr: u8[>..] = [];
                if !bind_field(out.A, raw, 1, false, pos_label, is_sens, berr) {
                    inv.code = "bind_error";
                    inv.error.clear();
                    inv.error.append(berr[..]);
                    return false;
                }
            }
        } else {
            var flag_name: const u8[:] = N;
            const for <FN, FA, FM> in decorated<Flag, T> {
                const if FN == N {
                    if FM.name.len > 0 { flag_name = FM.name; }
                }
            }

            var is_cnt = false;
            const for <CTN, CTA, CTM> in decorated<Count, T> {
                const if CTN == N { is_cnt = true; }
            }

            let idx = find_flag_by_name(app, inv.command, flag_name);
            if idx >= 0 {
                let r = inv.resolved[idx];
                if r.present || (is_cnt && r.count > 0) {
                    let lbl = str("--", flag_name);
                    if is_list_field(out.A) {
                        clear_list_field(out.A);
                        if r.source == SRC_CLI {
                            for occ in inv.values {
                                if occ.flag == idx {
                                    var berr: u8[>..] = [];
                                    if !bind_field(out.A, pool_get(inv.pool[..], occ.span), 1, false, lbl[..], is_sens, berr) {
                                        inv.code = "bind_error";
                                        inv.error.clear();
                                        inv.error.append(berr[..]);
                                        return false;
                                    }
                                }
                            }
                        } else {
                            var berr: u8[>..] = [];
                            if !bind_field(out.A, resolved_text(inv, idx), 1, false, lbl[..], is_sens, berr) {
                                inv.code = "bind_error";
                                inv.error.clear();
                                inv.error.append(berr[..]);
                                return false;
                            }
                        }
                    } else {
                        let raw = resolved_text(inv, idx);
                        var berr: u8[>..] = [];
                        if !bind_field(out.A, raw, r.count, is_cnt, lbl[..], is_sens, berr) {
                            inv.code = "bind_error";
                            inv.error.clear();
                            inv.error.append(berr[..]);
                            return false;
                        }
                    }
                }
            }
        }
        }
    }

    return true;
}

// Render built-in actions (HELP, VERSION, COMPLETION, COMPLETE) or error diagnostics to Context.
fn handle_builtin_or_error(app: const AppSpec&, ctx: Context&, inv: const Invocation&, ok: bool) -> i32 {
    if !ok {
        if inv.code[..] == "invalid_schema" {
            ctx_write_err(ctx, "kcli internal schema error: ");
            ctx_write_err(ctx, inv.error[..]);
            ctx_write_err(ctx, "\n");
            ctx_flush(ctx);
            return EXIT_ERR;
        }
        if ctx.color_err { ctx_write_err(ctx, "\x1b[1;31merror:\x1b[0m "); }
        else { ctx_write_err(ctx, "error: "); }
        ctx_write_err(ctx, inv.error[..]);
        ctx_write_err(ctx, "\n");
        var prog: u8[>..] = [];
        append_command_path(app, inv.command, prog);
        ctx_write_err(ctx, str("Run '", prog[..], " --help' for usage.\n"));
        ctx_flush(ctx);
        return EXIT_USAGE;
    }

    if inv.action == ACTION_HELP {
        var out: u8[>..] = [];
        render_help(app, inv.command, ctx.cols, ctx.color_out, out);
        ctx_write_out(ctx, out[..]);
        ctx_flush(ctx);
        return EXIT_OK;
    }

    if inv.action == ACTION_VERSION {
        let line = str(app.commands[0].name[..], " ", app.version[..], "\n");
        ctx_write_out(ctx, line[..]);
        ctx_flush(ctx);
        return EXIT_OK;
    }

    if inv.action == ACTION_COMPLETION {
        var script: u8[>..] = [];
        let sh = positional_text(inv, 0);
        if !generate_completion_script(app, sh, script) {
            ctx_write_err(ctx, "error: failed to generate completion script\n");
            ctx_flush(ctx);
            return EXIT_USAGE;
        }
        ctx_write_out(ctx, script[..]);
        ctx_flush(ctx);
        return EXIT_OK;
    }

    if inv.action == ACTION_COMPLETE {
        var words: (const u8[:])[>..] = [];
        for i in inv.positionals.len {
            words.push(positional_text(inv, i));
        }
        var cands: u8[>..] = [];
        complete_words(app, words[..], cands);
        ctx_write_out(ctx, cands[..]);
        ctx_flush(ctx);
        return EXIT_OK;
    }

    return -1; // caller should execute command handler
}

// Emit non-fatal deprecation warnings to stderr for any explicitly supplied @Deprecated flag.
fn warn_deprecated_flags(app: const AppSpec&, ctx: Context&, inv: const Invocation&) {
    if ctx.quiet || inv.action != ACTION_EXECUTE { return; }
    for i in app.flags.len {
        let f = app.flags[i];
        if f.deprecated_reason.len == 0 || !flag_visible(app, inv.command, f) { continue; }
        if i < inv.resolved.len && inv.resolved[i].present {
            if ctx.color_err { ctx_write_err(ctx, "\x1b[1;33mwarning:\x1b[0m "); }
            else { ctx_write_err(ctx, "warning: "); }
            ctx_write_err(ctx, str("option '--", f.name[..], "' is deprecated: ", f.deprecated_reason[..], "\n"));
            ctx_flush(ctx);
        }
    }
}

// High-level one-shot helper for single-command struct CLI (zero boilerplate, test-isolated).
fn run_single<T, Handler, Word>(name: const u8[:], version: const u8[:], summary: const u8[:],
                                ctx: Context&, argv: const Word[:], config: const ConfigEntry[:]) -> i32 {
    var app = AppSpec { .. };
    app_init(app, name, version, summary);
    register_fields_of<T>(app, 0, false);
    var inv = Invocation { .. };
    var ok = parse_argv(app, argv, inv);
    if ok && inv.action == ACTION_EXECUTE {
        ok = resolve_and_check(app, ctx, config, inv);
    }
    let builtin_rc = handle_builtin_or_error(app, ctx, inv, ok);
    if builtin_rc >= 0 { return builtin_rc; }
    warn_deprecated_flags(app, ctx, inv);

    var args = T { .. };
    if !bind_struct(app, inv, args) {
        return handle_builtin_or_error(app, ctx, inv, false);
    }
    if ctx_cancelled(ctx) { return EXIT_CANCELED; }
    return Handler(ctx, args, inv);
}

// High-level runner for an explicit multi-command AppSpec with trailing block dispatcher.
fn run_app<Dispatcher, Word>(app: const AppSpec&, ctx: Context&, argv: const Word[:],
                             config: const ConfigEntry[:]) -> i32 {
    var inv = Invocation { .. };
    var ok = parse_argv(app, argv, inv);
    if ok && inv.action == ACTION_EXECUTE {
        ok = resolve_and_check(app, ctx, config, inv);
    }
    let builtin_rc = handle_builtin_or_error(app, ctx, inv, ok);
    if builtin_rc >= 0 { return builtin_rc; }
    warn_deprecated_flags(app, ctx, inv);
    if ctx_cancelled(ctx) { return EXIT_CANCELED; }
    return Dispatcher(app, ctx, inv);
}
