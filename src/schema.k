// Pure K GitHub Actions Workflow & Action Schema Validator.
// Mirrors upstream-act/pkg/schema/schema.go driven by workflow_schema.json & action_schema.json.
namespace schema;

import std;
import .val;
import .expr;
import .yaml;
import .schema_data;

fn parse_func_sig(sig: const u8[:]) -> u8[>..], i64, i64, bool {
    let lp = find(sig, "(");
    if lp <= 0 || !ends_with(sig, ")") { return str(""), 0, 0, false; }
    let inner = sig[lp + 1..sig.len - 1];
    let cm = find(inner, ",");
    if cm <= 0 { return str(""), 0, 0, false; }
    let min_s = inner[..cm];
    let max_s = inner[cm + 1..];
    let min_v, ok1 = parse_int(min_s, 10);
    if !ok1 { return str(""), 0, 0, false; }
    var max_v: i64 = 0;
    if val::eq_fold(max_s, "MAX") {
        max_v = 2147483647;
    } else {
        let mv, ok2 = parse_int(max_s, 10);
        if !ok2 { return str(""), 0, 0, false; }
        max_v = mv;
    }
    return str(sig[..lp]), min_v, max_v, true;
}

fn check_func_allowed(p: const val::Pool&, ctx_arr: i64, callee: const u8[:], argc: i64) -> u8[>..] {
    // Built-in expression functions always available when context is non-empty
    var matched = false;
    var min_a: i64 = 0;
    var max_a: i64 = 0;
    if val::eq_fold(callee, "contains") { matched = true; min_a = 2; max_a = 2; }
    else if val::eq_fold(callee, "endsWith") { matched = true; min_a = 2; max_a = 2; }
    else if val::eq_fold(callee, "format") { matched = true; min_a = 1; max_a = 255; }
    else if val::eq_fold(callee, "join") { matched = true; min_a = 1; max_a = 2; }
    else if val::eq_fold(callee, "startsWith") { matched = true; min_a = 2; max_a = 2; }
    else if val::eq_fold(callee, "toJson") { matched = true; min_a = 1; max_a = 1; }
    else if val::eq_fold(callee, "fromJson") { matched = true; min_a = 1; max_a = 1; }

    if !matched && ctx_arr >= 0 && p.vals[ctx_arr].kind == val::KIND_ARR {
        let n = val::arr_len(p, ctx_arr);
        for i in n {
            let item = val::as_str(p, val::arr_get(p, ctx_arr, i));
            let fn_name, lo, hi, ok = parse_func_sig(item);
            if ok && val::eq_fold(callee, fn_name) {
                matched = true;
                min_a = lo;
                max_a = hi;
                break;
            }
        }
    }
    if !matched {
        return str("Unknown Function Call ", callee);
    }
    if argc < min_a {
        return str("Missing parameters for ", callee, " expected >= ", min_a, " got ", argc);
    }
    if argc > max_a {
        return str("Too many parameters for ", callee, " expected <= ", max_a, " got ", argc);
    }
    return str("");
}

fn check_var_allowed(p: const val::Pool&, ctx_arr: i64, name: const u8[:]) -> bool {
    if ctx_arr < 0 || p.vals[ctx_arr].kind != val::KIND_ARR { return false; }
    let n = val::arr_len(p, ctx_arr);
    for i in n {
        let item = val::as_str(p, val::arr_get(p, ctx_arr, i));
        if find(item, "(") >= 0 { continue; }
        if val::eq_fold(item, name) { return true; }
    }
    return false;
}

fn format_loc(p: const val::Pool&, node_id: i64) -> u8[>..] {
    if node_id < 0 || node_id >= p.vals.len { return str(""); }
    let v = p.vals[node_id];
    if v.line > 0 {
        return str("Line: ", v.line, " Column ", v.col, ": ");
    }
    return str("");
}

fn check_single_expr_str(p: val::Pool&, ctx_arr: i64, expr_src: const u8[:], loc_pfx: const u8[:], errs_arr: i64) {
    let trimmed = trim(expr_src);
    if trimmed.len == 0 {
        val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, "Failed to parse: empty expression")));
        return;
    }
    var ep = expr::ExprParser { .. };
    let root = expr::parse_or(p, trimmed, ep);
    expr::skip_ws(trimmed, ep);
    if ep.has_err || root < 0 {
        val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, "Failed to parse: ", val::sget(p, ep.err_msg))));
        return;
    }
    if ep.pos != trimmed.len {
        val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, "Failed to parse: unexpected token '", trimmed[ep.pos..], "'")));
        return;
    }

    let has_ctx = ctx_arr >= 0 && val::arr_len(p, ctx_arr) > 0;
    if !has_ctx {
        let rk = ep.nodes[root].kind;
        if rk == expr::N_INT || rk == expr::N_FLOAT || rk == expr::N_STR || rk == expr::N_BOOL || rk == expr::N_NULL {
            return;
        }
        val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, "expressions are not allowed here")));
        return;
    }

    for ni in ep.nodes.len {
        let nd = ep.nodes[ni];
        if nd.kind == expr::N_CALL {
            let callee = str(val::sget(p, nd.sval));
            let ferr = check_func_allowed(p, ctx_arr, callee, nd.arg_count);
            if ferr.len > 0 {
                val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, ferr)));
            }
        } else if nd.kind == expr::N_VAR {
            let vname = str(val::sget(p, nd.sval));
            if !check_var_allowed(p, ctx_arr, vname) {
                val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, "Unknown Variable Access ", vname)));
            }
        }
    }
}

// Scan string for `${{ ... }}` sub-expressions (respecting single-quoted literals) and validate each.
// Returns true if at least one `${{ ... }}` was found.
fn check_expressions_in_str(p: val::Pool&, ctx_arr: i64, s: const u8[:], loc_pfx: const u8[:], errs_arr: i64) -> bool {
    if find(s, "${{") < 0 { return false; }
    var pos: i64 = 0;
    var had = false;
    while pos < s.len {
        let rel = find(s[pos..], "${{");
        if rel < 0 { break; }
        had = true;
        var cur = pos + rel + 3;
        let start = cur;
        var in_str = false;
        var found: i64 = -1;
        while cur < s.len {
            if in_str {
                if s[cur] == '\'' {
                    if cur + 1 < s.len && s[cur + 1] == '\'' { cur += 2; continue; }
                    in_str = false;
                }
                cur += 1;
            } else {
                if s[cur] == '\'' { in_str = true; cur += 1; }
                else if cur + 1 < s.len && s[cur] == '}' && s[cur + 1] == '}' { found = cur; break; }
                else { cur += 1; }
            }
        }
        if found < 0 {
            val::arr_push(p, errs_arr, val::new_str(p, str(loc_pfx, "Failed to parse: unclosed ${{ expression")));
            break;
        }
        check_single_expr_str(p, ctx_arr, s[start..found], loc_pfx, errs_arr);
        pos = found + 2;
    }
    return had;
}

fn kind_name(k: i32) -> const u8[:] {
    if k == val::KIND_OBJ { return "mapping"; }
    if k == val::KIND_ARR { return "sequence"; }
    if k == val::KIND_NULL { return "null"; }
    if k == val::KIND_BOOL { return "boolean"; }
    if k == val::KIND_INT || k == val::KIND_FLOAT { return "number"; }
    if k == val::KIND_STR { return "string"; }
    return "unknown";
}

// Merge parent context array with definition's `context` array into a new ValPool array.
fn merge_ctx(p: val::Pool&, parent_ctx: i64, def_obj: i64) -> i64 {
    let out = val::new_arr(p);
    if parent_ctx >= 0 && p.vals[parent_ctx].kind == val::KIND_ARR {
        let n = val::arr_len(p, parent_ctx);
        for i in n {
            val::arr_push(p, out, val::arr_get(p, parent_ctx, i));
        }
    }
    if def_obj >= 0 && p.vals[def_obj].kind == val::KIND_OBJ {
        let dc = val::obj_get(p, def_obj, "context");
        if dc >= 0 && p.vals[dc].kind == val::KIND_ARR {
            let n = val::arr_len(p, dc);
            for i in n {
                val::arr_push(p, out, val::arr_get(p, dc, i));
            }
        }
    }
    return out;
}

// Look up a schema definition by name (handles built-in primitive definition names too).
fn lookup_def(p: val::Pool&, defs_obj: i64, name: const u8[:]) -> i64, i32 {
    // Returns (def_obj_id, builtin_kind):
    // builtin_kind: 0=from defs_obj, 1=any, 2=sequence, 3=mapping, 4=number, 5=boolean, 6=string, 7=null
    if defs_obj >= 0 && p.vals[defs_obj].kind == val::KIND_OBJ {
        let d = val::obj_get(p, defs_obj, name);
        if d >= 0 && p.vals[d].kind == val::KIND_OBJ {
            return d, 0;
        }
    }
    if name == "any" { return -1, 1; }
    if name == "sequence" { return -1, 2; }
    if name == "mapping" { return -1, 3; }
    if name == "number" { return -1, 4; }
    if name == "boolean" { return -1, 5; }
    if name == "string" { return -1, 6; }
    if name == "null" { return -1, 7; }
    return -1, -1;
}

// Recursive schema validation. All parameters are fixed-size i64 handles (§7.8).
recursive fn validate_node(p: val::Pool&, defs_obj: i64, def_name_id: i64, ctx_arr: i64, node_id: i64, errs_arr: i64) -> bool {
    if node_id < 0 || node_id >= p.vals.len { return true; }
    let start_errs = val::arr_len(p, errs_arr);

    var def_obj: i64 = -1;
    var bkind: i32 = -1;
    var eff_ctx: i64 = ctx_arr;
    {
        let dname = str(val::as_str(p, def_name_id));
        let dobj, bk = lookup_def(p, defs_obj, dname);
        def_obj = dobj;
        bkind = bk;
        if eff_ctx < 0 {
            eff_ctx = merge_ctx(p, -1, def_obj);
        }
    }

    // Check scalar `${{ ... }}` expression first
    let nk = p.vals[node_id].kind;
    if nk == val::KIND_STR {
        var had_expr = false;
        {
            let s = str(val::sget(p, p.vals[node_id].sval));
            let loc = format_loc(p, node_id);
            had_expr = check_expressions_in_str(p, eff_ctx, s, loc, errs_arr);
        }
        if had_expr {
            return val::arr_len(p, errs_arr) == start_errs;
        }
    }

    // Built-in primitive types
    if bkind == 1 { return true; } // any
    if bkind == 2 {
        if nk != val::KIND_ARR {
            val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a sequence got ", kind_name(nk))));
            return false;
        }
        return true;
    }
    if bkind == 3 {
        if nk != val::KIND_OBJ {
            val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a mapping got ", kind_name(nk))));
            return false;
        }
        return true;
    }
    if bkind == 4 {
        if nk == val::KIND_INT || nk == val::KIND_FLOAT { return true; }
        if nk == val::KIND_STR {
            let _, ok = parse_flt(val::sget(p, p.vals[node_id].sval));
            if ok { return true; }
        }
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a number got ", kind_name(nk))));
        return false;
    }
    if bkind == 5 {
        if nk == val::KIND_BOOL { return true; }
        if nk == val::KIND_STR {
            let s = val::sget(p, p.vals[node_id].sval);
            if s == "true" || s == "false" { return true; }
        }
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a boolean got ", kind_name(nk))));
        return false;
    }
    if bkind == 6 {
        if nk == val::KIND_OBJ || nk == val::KIND_ARR {
            val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a scalar got ", kind_name(nk))));
            return false;
        }
        return true;
    }
    if bkind == 7 {
        if nk == val::KIND_NULL { return true; }
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected null got ", kind_name(nk))));
        return false;
    }
    if def_obj < 0 {
        return true;
    }

    // 1. Mapping definition
    let map_def = val::obj_get(p, def_obj, "mapping");
    if map_def >= 0 && p.vals[map_def].kind == val::KIND_OBJ {
        if nk != val::KIND_OBJ {
            val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a mapping got ", kind_name(nk))));
            return false;
        }
        let props = val::obj_get(p, map_def, "properties");
        let loose_vt = val::obj_get(p, map_def, "loose-value-type");
        var cur = p.vals[node_id].first;
        while cur >= 0 {
            let ksp = p.entries[cur].key;
            let child_id = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            var skip_entry = false;
            var child_type_id: i64 = -1;
            var child_ctx: i64 = -1;
            {
                let ks = str(val::sget(p, ksp));
                let loc = format_loc(p, node_id);
                if expr::is_insert_directive(ks) {
                    if val::arr_len(p, eff_ctx) == 0 {
                        val::arr_push(p, errs_arr, val::new_str(p, str(loc, "insert is not allowed here")));
                    }
                    skip_entry = true;
                } else if check_expressions_in_str(p, eff_ctx, ks, loc, errs_arr) {
                    skip_entry = true;
                } else {
                    var vdef: i64 = -1;
                    if props >= 0 && p.vals[props].kind == val::KIND_OBJ {
                        vdef = val::obj_get(p, props, ks);
                    }
                    var tname: u8[>..] = [];
                    if vdef >= 0 {
                        if p.vals[vdef].kind == val::KIND_STR {
                            tname = str(val::sget(p, p.vals[vdef].sval));
                        } else if p.vals[vdef].kind == val::KIND_OBJ {
                            tname = str(val::obj_get_str(p, vdef, "type"));
                        }
                    } else if loose_vt >= 0 && p.vals[loose_vt].kind == val::KIND_STR {
                        tname = str(val::sget(p, p.vals[loose_vt].sval));
                    } else {
                        val::arr_push(p, errs_arr, val::new_str(p, str(loc, "Unknown Property ", ks)));
                        skip_entry = true;
                    }
                    if !skip_entry && tname.len > 0 {
                        let sub_def, _ = lookup_def(p, defs_obj, tname);
                        child_type_id = val::new_str(p, tname);
                        child_ctx = merge_ctx(p, eff_ctx, sub_def);
                    } else {
                        skip_entry = true;
                    }
                }
            }
            if !skip_entry && child_type_id >= 0 {
                let _ = validate_node(p, defs_obj, child_type_id, child_ctx, child_id, errs_arr);
            }
            cur = nxt;
        }
        return val::arr_len(p, errs_arr) == start_errs;
    }

    // 2. Sequence definition
    let seq_def = val::obj_get(p, def_obj, "sequence");
    if seq_def >= 0 && p.vals[seq_def].kind == val::KIND_OBJ {
        if nk != val::KIND_ARR {
            val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a sequence got ", kind_name(nk))));
            return false;
        }
        var item_type_id: i64 = -1;
        var item_ctx: i64 = -1;
        {
            let it = str(val::obj_get_str(p, seq_def, "item-type"));
            let sub_def, _ = lookup_def(p, defs_obj, it);
            item_type_id = val::new_str(p, it);
            item_ctx = merge_ctx(p, eff_ctx, sub_def);
        }
        let n = val::arr_len(p, node_id);
        for i in n {
            let elem = val::arr_get(p, node_id, i);
            let _ = validate_node(p, defs_obj, item_type_id, item_ctx, elem, errs_arr);
        }
        return val::arr_len(p, errs_arr) == start_errs;
    }

    // 3. OneOf definition
    let one_of = val::obj_get(p, def_obj, "one-of");
    if one_of >= 0 && p.vals[one_of].kind == val::KIND_ARR {
        let sub_errs = val::new_arr(p);
        let n = val::arr_len(p, one_of);
        var matched = false;
        for i in n {
            let cand_id = val::arr_get(p, one_of, i);
            var cand_ctx: i64 = -1;
            {
                let cname = str(val::as_str(p, cand_id));
                let cdef, _ = lookup_def(p, defs_obj, cname);
                cand_ctx = merge_ctx(p, eff_ctx, cdef);
            }
            let tmp_errs = val::new_arr(p);
            if validate_node(p, defs_obj, cand_id, cand_ctx, node_id, tmp_errs) {
                matched = true;
                break;
            }
            let en = val::arr_len(p, tmp_errs);
            for j in en {
                val::arr_push(p, sub_errs, val::arr_get(p, tmp_errs, j));
            }
        }
        if !matched {
            let en = val::arr_len(p, sub_errs);
            if en > 0 {
                for ei in en {
                    val::arr_push(p, errs_arr, val::arr_get(p, sub_errs, ei));
                }
            } else {
                val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Failed to match one-of schema")));
            }
            return false;
        }
        return true;
    }

    // Scalar checks
    if nk == val::KIND_OBJ || nk == val::KIND_ARR {
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a scalar got ", kind_name(nk))));
        return false;
    }

    // 4. String definition
    let str_def = val::obj_get(p, def_obj, "string");
    if str_def >= 0 && p.vals[str_def].kind == val::KIND_OBJ {
        {
            var sv: u8[>..] = [];
            val::scalar_to_str(p, node_id, sv);
            let loc = format_loc(p, node_id);
            let cval = val::obj_get_str(p, str_def, "constant");
            if cval.len > 0 && sv != cval {
                val::arr_push(p, errs_arr, val::new_str(p, str(loc, "Expected ", cval, " got ", sv)));
                return false;
            }
            if val::obj_get_bool(p, str_def, "is-expression", false) {
                check_single_expr_str(p, eff_ctx, sv, loc, errs_arr);
            }
        }
        return val::arr_len(p, errs_arr) == start_errs;
    }

    // 5. AllowedValues definition
    let allowed = val::obj_get(p, def_obj, "allowed-values");
    if allowed >= 0 && p.vals[allowed].kind == val::KIND_ARR {
        {
            var sv: u8[>..] = [];
            val::scalar_to_str(p, node_id, sv);
            let n = val::arr_len(p, allowed);
            var ok = false;
            var joined: u8[>..] = [];
            for i in n {
                let av = val::as_str(p, val::arr_get(p, allowed, i));
                if i > 0 { joined.push(','); }
                joined.append(av);
                if sv == av { ok = true; break; }
            }
            if !ok {
                val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected one of ", joined, " got ", sv)));
                return false;
            }
        }
        return true;
    }

    // 6. Number / Boolean / Null definitions
    if val::obj_get(p, def_obj, "number") >= 0 {
        if nk == val::KIND_INT || nk == val::KIND_FLOAT { return true; }
        if nk == val::KIND_STR {
            let _, ok = parse_flt(val::sget(p, p.vals[node_id].sval));
            if ok { return true; }
        }
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a number got ", kind_name(nk))));
        return false;
    }
    if val::obj_get(p, def_obj, "boolean") >= 0 {
        if nk == val::KIND_BOOL { return true; }
        if nk == val::KIND_STR {
            let s = val::sget(p, p.vals[node_id].sval);
            if s == "true" || s == "false" { return true; }
        }
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected a boolean got ", kind_name(nk))));
        return false;
    }
    if val::obj_get(p, def_obj, "null") >= 0 {
        if nk == val::KIND_NULL { return true; }
        val::arr_push(p, errs_arr, val::new_str(p, str(format_loc(p, node_id), "Expected null got ", kind_name(nk))));
        return false;
    }
    return true;
}

fn validate_against(p: val::Pool&, schema_json: const u8[:], root_def: const u8[:], doc_id: i64) -> u8[>..] {
    let sroot, serr = val::parse_json(p, schema_json);
    if serr.len > 0 || sroot < 0 {
        return str("internal schema parse error: ", serr);
    }
    let defs = val::obj_get(p, sroot, "definitions");
    if defs < 0 {
        return str("internal schema missing definitions");
    }
    let errs = val::new_arr(p);
    let rname = val::new_str(p, root_def);
    let _ = validate_node(p, defs, rname, -1, doc_id, errs);
    let n = val::arr_len(p, errs);
    if n == 0 { return str(""); }
    var out: u8[>..] = [];
    for i in n {
        if i > 0 { out.push('\n'); }
        out.append(val::as_str(p, val::arr_get(p, errs, i)));
    }
    return out;
}

// Validate a parsed workflow YAML ValPool node (`strict` uses `workflow-root-strict`).
fn validate_workflow_node(p: val::Pool&, doc_id: i64, strict: bool) -> u8[>..] {
    let sj = schema_data::workflow_schema_json();
    let root_def = if strict { "workflow-root-strict" } else { "workflow-root" };
    return validate_against(p, sj, root_def, doc_id);
}

// Validate a workflow YAML string directly.
fn validate_workflow_yaml(yaml_text: const u8[:], strict: bool) -> u8[>..] {
    var p = val::Pool { .. };
    let doc, perr = yaml::parse(p, yaml_text);
    if perr.len > 0 { return perr; }
    return validate_workflow_node(p, doc, strict);
}

// Validate a parsed action.yml ValPool node.
fn validate_action_node(p: val::Pool&, doc_id: i64) -> u8[>..] {
    let sj = schema_data::action_schema_json();
    return validate_against(p, sj, "action-root", doc_id);
}

// Validate an action.yml string directly.
fn validate_action_yaml(yaml_text: const u8[:]) -> u8[>..] {
    var p = val::Pool { .. };
    let doc, perr = yaml::parse(p, yaml_text);
    if perr.len > 0 { return perr; }
    return validate_action_node(p, doc);
}
