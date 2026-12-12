namespace expr;

import std;
import os;
import .val;
import .crypto;
import .glob;
import .docker;
import .tar;

let STATUS_NONE: i32      = 0;
let STATUS_SUCCESS: i32   = 1;
let STATUS_ALWAYS: i32    = 2;
let STATUS_CANCELLED: i32 = 3;
let STATUS_FAILURE: i32   = 4;

// AST node kinds
let N_NULL: i32    = 0;
let N_BOOL: i32    = 1;
let N_INT: i32     = 2;
let N_FLOAT: i32   = 3;
let N_STR: i32     = 4;
let N_VAR: i32     = 5;
let N_NOT: i32     = 6;
let N_AND: i32     = 7;
let N_OR: i32      = 8;
let N_EQ: i32      = 9;
let N_NEQ: i32     = 10;
let N_LT: i32      = 11;
let N_LE: i32      = 12;
let N_GT: i32      = 13;
let N_GE: i32      = 14;
let N_PROP: i32    = 15; // left.prop
let N_DEREF: i32   = 16; // left.*
let N_INDEX: i32   = 17; // left[right]
let N_CALL: i32    = 18; // callee(args...)

struct AstNode {
    kind: i32 = 0,
    bval: bool = false,
    ival: i64 = 0,
    fval: f64 = 0.0,
    sval: val::Str = val::Str { .. },
    left: i64 = -1,
    right: i64 = -1,
    arg_first: i64 = -1,
    arg_count: i64 = 0,
}

struct ArgLink {
    node: i64 = -1,
    next: i64 = -1,
}

root struct ExprParser {
    pos: i64 = 0,
    has_err: bool = false,
    err_msg: val::Str = val::Str { .. },
    nodes: AstNode[>..] = [],
    args: ArgLink[>..] = [],
    has_status_fn: bool = false,
}

struct EvalContext {
    // ValPool object holding contexts: github, env, job, jobs, steps, runner, secrets, vars, strategy, matrix, needs, inputs
    root_obj: i64 = -1,
    has_jobs: bool = false,
    is_step: bool = false,      // false => "job", true => "step"
    job_status: i32 = 1,        // 1=success, 2=failure, 3=cancelled
    needs_all_success: bool = true,
    needs_any_failure: bool = false,
    workdir: val::Str = val::Str { .. },
    docker_cid: val::Str = val::Str { .. },
    docker_node: val::Str = val::Str { .. },
    docker_ep: docker::Endpoint = docker::Endpoint { .. },
    has_err: bool = false,
    err_msg: val::Str = val::Str { .. },
}

fn p_err(p: val::Pool&, ep: ExprParser&, msg: const u8[:]) -> i64 {
    if !ep.has_err {
        ep.has_err = true;
        ep.err_msg = val::intern(p, msg);
    }
    return -1;
}

fn e_err(p: val::Pool&, ctx: EvalContext&, msg: const u8[:]) -> i64 {
    if !ctx.has_err {
        ctx.has_err = true;
        ctx.err_msg = val::intern(p, msg);
    }
    return -1;
}

fn skip_ws(src: const u8[:], ep: ExprParser&) {
    while ep.pos < src.len {
        let c = src[ep.pos];
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' { ep.pos += 1; }
        else { break; }
    }
}

fn is_ident_start(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

fn is_ident_cont(c: u8) -> bool {
    return is_ident_start(c) || (c >= '0' && c <= '9') || c == '-';
}

fn add_node(ep: ExprParser&, n: AstNode) -> i64 {
    let id = ep.nodes.len;
    ep.nodes.push(n);
    return id;
}

recursive fn parse_or(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    var left = parse_and(p, src, ep);
    if left < 0 { return -1; }
    loop {
        skip_ws(src, ep);
        if ep.pos + 1 < src.len && src[ep.pos] == '|' && src[ep.pos + 1] == '|' {
            ep.pos += 2;
            let right = parse_and(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_OR, left: left, right: right, .. });
        } else {
            break;
        }
    }
    return left;
}

recursive fn parse_and(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    var left = parse_eq(p, src, ep);
    if left < 0 { return -1; }
    loop {
        skip_ws(src, ep);
        if ep.pos + 1 < src.len && src[ep.pos] == '&' && src[ep.pos + 1] == '&' {
            ep.pos += 2;
            let right = parse_eq(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_AND, left: left, right: right, .. });
        } else {
            break;
        }
    }
    return left;
}

recursive fn parse_eq(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    var left = parse_cmp(p, src, ep);
    if left < 0 { return -1; }
    loop {
        skip_ws(src, ep);
        if ep.pos + 1 < src.len && src[ep.pos] == '=' && src[ep.pos + 1] == '=' {
            ep.pos += 2;
            let right = parse_cmp(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_EQ, left: left, right: right, .. });
        } else if ep.pos + 1 < src.len && src[ep.pos] == '!' && src[ep.pos + 1] == '=' {
            ep.pos += 2;
            let right = parse_cmp(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_NEQ, left: left, right: right, .. });
        } else {
            break;
        }
    }
    return left;
}

recursive fn parse_cmp(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    var left = parse_unary(p, src, ep);
    if left < 0 { return -1; }
    loop {
        skip_ws(src, ep);
        if ep.pos + 1 < src.len && src[ep.pos] == '<' && src[ep.pos + 1] == '=' {
            ep.pos += 2;
            let right = parse_unary(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_LE, left: left, right: right, .. });
        } else if ep.pos + 1 < src.len && src[ep.pos] == '>' && src[ep.pos + 1] == '=' {
            ep.pos += 2;
            let right = parse_unary(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_GE, left: left, right: right, .. });
        } else if ep.pos < src.len && src[ep.pos] == '<' {
            ep.pos += 1;
            let right = parse_unary(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_LT, left: left, right: right, .. });
        } else if ep.pos < src.len && src[ep.pos] == '>' {
            ep.pos += 1;
            let right = parse_unary(p, src, ep);
            if right < 0 { return -1; }
            left = add_node(ep, AstNode { kind: N_GT, left: left, right: right, .. });
        } else {
            break;
        }
    }
    return left;
}

recursive fn parse_unary(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    skip_ws(src, ep);
    if ep.pos < src.len && src[ep.pos] == '!' {
        ep.pos += 1;
        let op = parse_unary(p, src, ep);
        if op < 0 { return -1; }
        return add_node(ep, AstNode { kind: N_NOT, left: op, .. });
    }
    return parse_postfix(p, src, ep);
}

recursive fn parse_postfix(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    var node = parse_primary(p, src, ep);
    if node < 0 { return -1; }
    loop {
        skip_ws(src, ep);
        if ep.pos >= src.len { break; }
        if src[ep.pos] == '.' {
            ep.pos += 1;
            skip_ws(src, ep);
            if ep.pos < src.len && src[ep.pos] == '*' {
                ep.pos += 1;
                node = add_node(ep, AstNode { kind: N_DEREF, left: node, .. });
            } else if ep.pos < src.len && is_ident_start(src[ep.pos]) {
                let st = ep.pos;
                while ep.pos < src.len && is_ident_cont(src[ep.pos]) { ep.pos += 1; }
                let prop = val::intern(p, src[st..ep.pos]);
                node = add_node(ep, AstNode { kind: N_PROP, left: node, sval: prop, .. });
            } else {
                return p_err(p, ep, "expected property name or '*' after '.'");
            }
        } else if src[ep.pos] == '[' {
            ep.pos += 1;
            let idx = parse_or(p, src, ep);
            if idx < 0 { return -1; }
            skip_ws(src, ep);
            if ep.pos >= src.len || src[ep.pos] != ']' {
                return p_err(p, ep, "expected ']'");
            }
            ep.pos += 1;
            node = add_node(ep, AstNode { kind: N_INDEX, left: node, right: idx, .. });
        } else {
            break;
        }
    }
    return node;
}

recursive fn parse_primary(p: val::Pool&, src: const u8[:], ep: ExprParser&) -> i64 {
    skip_ws(src, ep);
    if ep.pos >= src.len { return p_err(p, ep, "unexpected end of expression"); }
    let c = src[ep.pos];

    // Parenthesized expression
    if c == '(' {
        ep.pos += 1;
        let inner = parse_or(p, src, ep);
        if inner < 0 { return -1; }
        skip_ws(src, ep);
        if ep.pos >= src.len || src[ep.pos] != ')' {
            return p_err(p, ep, "expected ')'");
        }
        ep.pos += 1;
        return inner;
    }

    // Single-quoted string literal ('...' with '' escaping ')
    if c == '\'' {
        ep.pos += 1;
        let start = p.buf.len;
        while ep.pos < src.len {
            let ch = src[ep.pos];
            ep.pos += 1;
            if ch == '\'' {
                if ep.pos < src.len && src[ep.pos] == '\'' {
                    ep.pos += 1;
                    p.buf.push('\'');
                } else {
                    let sp = val::Str { off: start, len: p.buf.len - start };
                    return add_node(ep, AstNode { kind: N_STR, sval: sp, .. });
                }
            } else {
                p.buf.push(ch);
            }
        }
        return p_err(p, ep, "unterminated string literal");
    }

    // Number literal (optional leading '-' or '+', hex 0x..., int, float, scientific)
    if (c >= '0' && c <= '9') ||
       ((c == '-' || c == '+') && ep.pos + 1 < src.len && ((src[ep.pos + 1] >= '0' && src[ep.pos + 1] <= '9') || src[ep.pos + 1] == '.')) ||
       (c == '.' && ep.pos + 1 < src.len && src[ep.pos + 1] >= '0' && src[ep.pos + 1] <= '9') {
        let st = ep.pos;
        if src[ep.pos] == '-' || src[ep.pos] == '+' { ep.pos += 1; }
        if ep.pos + 2 <= src.len && src[ep.pos] == '0' && (src[ep.pos + 1] == 'x' || src[ep.pos + 1] == 'X') {
            ep.pos += 2;
            let hs = ep.pos;
            while ep.pos < src.len && ((src[ep.pos] >= '0' && src[ep.pos] <= '9') ||
                  (src[ep.pos] >= 'a' && src[ep.pos] <= 'f') || (src[ep.pos] >= 'A' && src[ep.pos] <= 'F')) {
                ep.pos += 1;
            }
            let hv, ok = parse_int(src[hs..ep.pos], 16);
            if !ok { return p_err(p, ep, "invalid hex integer"); }
            let val_i = if src[st] == '-' { -hv } else { hv };
            return add_node(ep, AstNode { kind: N_INT, ival: val_i, fval: val_i, .. });
        }
        var is_flt = false;
        while ep.pos < src.len && src[ep.pos] >= '0' && src[ep.pos] <= '9' { ep.pos += 1; }
        if ep.pos < src.len && src[ep.pos] == '.' {
            is_flt = true;
            ep.pos += 1;
            while ep.pos < src.len && src[ep.pos] >= '0' && src[ep.pos] <= '9' { ep.pos += 1; }
        }
        if ep.pos < src.len && (src[ep.pos] == 'e' || src[ep.pos] == 'E') {
            is_flt = true;
            ep.pos += 1;
            if ep.pos < src.len && (src[ep.pos] == '+' || src[ep.pos] == '-') { ep.pos += 1; }
            while ep.pos < src.len && src[ep.pos] >= '0' && src[ep.pos] <= '9' { ep.pos += 1; }
        }
        let tok = src[st..ep.pos];
        if is_flt {
            let fv, ok = parse_flt(tok);
            if !ok { return p_err(p, ep, "invalid float literal"); }
            return add_node(ep, AstNode { kind: N_FLOAT, fval: fv, .. });
        } else {
            let iv, ok = parse_int(tok, 10);
            if !ok {
                let fv, fok = parse_flt(tok);
                if !fok { return p_err(p, ep, "invalid integer literal"); }
                return add_node(ep, AstNode { kind: N_FLOAT, fval: fv, .. });
            }
            return add_node(ep, AstNode { kind: N_INT, ival: iv, fval: iv, .. });
        }
    }

    // Identifier, keyword (true, false, null, NaN, Infinity), or function call
    if is_ident_start(c) {
        let st = ep.pos;
        while ep.pos < src.len && is_ident_cont(src[ep.pos]) { ep.pos += 1; }
        let ident = src[st..ep.pos];
        skip_ws(src, ep);
        if ep.pos < src.len && src[ep.pos] == '(' {
            ep.pos += 1;
            if val::eq_fold(ident, "success") || val::eq_fold(ident, "always") ||
               val::eq_fold(ident, "cancelled") || val::eq_fold(ident, "failure") {
                ep.has_status_fn = true;
            }
            let callee_sp = val::intern(p, ident);
            var first_arg: i64 = -1;
            var last_arg: i64 = -1;
            var argc: i64 = 0;
            skip_ws(src, ep);
            if ep.pos < src.len && src[ep.pos] == ')' {
                ep.pos += 1;
            } else {
                loop {
                    let arg = parse_or(p, src, ep);
                    if arg < 0 { return -1; }
                    let al_id = ep.args.len;
                    ep.args.push(ArgLink { node: arg, next: -1 });
                    if first_arg < 0 { first_arg = al_id; last_arg = al_id; }
                    else { ep.args[last_arg].next = al_id; last_arg = al_id; }
                    argc += 1;
                    skip_ws(src, ep);
                    if ep.pos >= src.len { return p_err(p, ep, "expected ',' or ')' in call"); }
                    if src[ep.pos] == ')' { ep.pos += 1; break; }
                    if src[ep.pos] != ',' { return p_err(p, ep, "expected ',' or ')' in call"); }
                    ep.pos += 1;
                }
            }
            return add_node(ep, AstNode { kind: N_CALL, sval: callee_sp, arg_first: first_arg, arg_count: argc, .. });
        }
        if val::eq_fold(ident, "true") { return add_node(ep, AstNode { kind: N_BOOL, bval: true, .. }); }
        if val::eq_fold(ident, "false") { return add_node(ep, AstNode { kind: N_BOOL, bval: false, .. }); }
        if val::eq_fold(ident, "null") { return add_node(ep, AstNode { kind: N_NULL, .. }); }
        if val::eq_fold(ident, "infinity") { return add_node(ep, AstNode { kind: N_FLOAT, fval: 1.0 / 0.0, .. }); }
        if val::eq_fold(ident, "nan") { return add_node(ep, AstNode { kind: N_FLOAT, fval: 0.0 / 0.0, .. }); }
        let vsp = val::intern(p, ident);
        return add_node(ep, AstNode { kind: N_VAR, sval: vsp, .. });
    }

    return p_err(p, ep, "unexpected token in expression");
}

// ---- Value coercion & comparison (exact GitHub Actions / nektos/act semantics) ----

fn is_nan(x: f64) -> bool { return x != x; }
fn is_pos_inf(x: f64) -> bool { return x > 1.7976931348623157e308; }
fn is_neg_inf(x: f64) -> bool { return x < -1.7976931348623157e308; }

fn is_truthy(p: const val::Pool&, id: i64) -> bool {
    if id < 0 || id >= p.vals.len { return false; }
    let v = p.vals[id];
    if v.kind == val::KIND_NULL { return false; }
    if v.kind == val::KIND_BOOL { return v.bval; }
    if v.kind == val::KIND_INT { return v.ival != 0; }
    if v.kind == val::KIND_FLOAT { return !is_nan(v.fval) && v.fval != 0.0; }
    if v.kind == val::KIND_STR { return v.sval.len > 0; }
    if v.kind == val::KIND_ARR || v.kind == val::KIND_OBJ { return true; }
    return false;
}

fn coerce_to_string_into(p: const val::Pool&, id: i64, out: u8[>..]&) {
    if id < 0 || id >= p.vals.len { return; }
    let v = p.vals[id];
    if v.kind == val::KIND_NULL { return; }
    if v.kind == val::KIND_BOOL { out.append(if v.bval { "true" } else { "false" }); return; }
    if v.kind == val::KIND_INT { format(out, v.ival); return; }
    if v.kind == val::KIND_FLOAT {
        if is_nan(v.fval) { out.append("NaN"); return; }
        if is_pos_inf(v.fval) { out.append("Infinity"); return; }
        if is_neg_inf(v.fval) { out.append("-Infinity"); return; }
        let iv = v.fval as! i64;
        if iv == v.fval && v.fval > -1e15 && v.fval < 1e15 {
            format(out, iv);
        } else {
            format(out, v.fval);
        }
        return;
    }
    if v.kind == val::KIND_STR { out.append(val::sget(p, v.sval)); return; }
    if v.kind == val::KIND_ARR { out.append("Array"); return; }
    if v.kind == val::KIND_OBJ { out.append("Object"); return; }
}

fn coerce_to_string(p: const val::Pool&, id: i64) -> u8[>..] {
    var out: u8[>..] = [];
    coerce_to_string_into(p, id, out);
    return out;
}

fn parse_number_string(s: const u8[:]) -> f64 {
    let t = trim(s);
    if t.len == 0 { return 0.0; }
    if val::eq_fold(t, "infinity") || val::eq_fold(t, "+infinity") { return 1.0 / 0.0; }
    if val::eq_fold(t, "-infinity") { return -1.0 / 0.0; }
    if val::eq_fold(t, "nan") { return 0.0 / 0.0; }
    if t.len > 2 && t[0] == '0' && (t[1] == 'x' || t[1] == 'X') {
        let iv, ok = parse_int(t[2..], 16);
        if ok { return iv; }
        return 0.0 / 0.0;
    }
    let iv, iok = parse_int(t, 10);
    if iok { return iv; }
    let fv, fok = parse_flt(t);
    if fok { return fv; }
    return 0.0 / 0.0;
}

fn coerce_to_number(p: const val::Pool&, id: i64) -> f64 {
    if id < 0 || id >= p.vals.len { return 0.0; }
    let v = p.vals[id];
    if v.kind == val::KIND_NULL { return 0.0; }
    if v.kind == val::KIND_BOOL { return if v.bval { 1.0 } else { 0.0 }; }
    if v.kind == val::KIND_INT { return v.ival; }
    if v.kind == val::KIND_FLOAT { return v.fval; }
    if v.kind == val::KIND_STR { return parse_number_string(val::sget(p, v.sval)); }
    return 0.0 / 0.0;
}

fn is_numeric_kind(k: i32) -> bool {
    return k == val::KIND_INT || k == val::KIND_FLOAT;
}

fn compare_nums(a: f64, b: f64, op: i32) -> bool {
    if op == N_EQ { return a == b; }
    if op == N_NEQ { return a != b; }
    if op == N_LT { return a < b; }
    if op == N_LE { return a <= b; }
    if op == N_GT { return a > b; }
    if op == N_GE { return a >= b; }
    return false;
}

fn compare_vals(p: const val::Pool&, lid: i64, rid: i64, op: i32) -> bool {
    let lk = if lid >= 0 && lid < p.vals.len { p.vals[lid].kind } else { val::KIND_NULL };
    let rk = if rid >= 0 && rid < p.vals.len { p.vals[rid].kind } else { val::KIND_NULL };
    if lk == val::KIND_NULL && rk == val::KIND_NULL {
        return op == N_EQ || op == N_LE || op == N_GE;
    }
    if lk == val::KIND_STR && rk == val::KIND_STR {
        let c = val::cmp_fold(val::sget(p, p.vals[lid].sval), val::sget(p, p.vals[rid].sval));
        if op == N_EQ { return c == 0; }
        if op == N_NEQ { return c != 0; }
        if op == N_LT { return c < 0; }
        if op == N_LE { return c <= 0; }
        if op == N_GT { return c > 0; }
        if op == N_GE { return c >= 0; }
        return false;
    }
    if (lk == val::KIND_ARR || lk == val::KIND_OBJ) && (rk == val::KIND_ARR || rk == val::KIND_OBJ) {
        let eq = lid == rid;
        if op == N_EQ { return eq; }
        if op == N_NEQ { return !eq; }
        return false;
    }
    let a = coerce_to_number(p, lid);
    let b = coerce_to_number(p, rid);
    return compare_nums(a, b, op);
}

// ---- Property lookup & dereference ----

recursive fn get_prop(p: val::Pool&, obj_id: i64, prop: const u8[:]) -> i64 {
    if obj_id < 0 || obj_id >= p.vals.len { return val::new_null(p); }
    let v = p.vals[obj_id];
    if v.kind == val::KIND_OBJ {
        let found = val::obj_get_ci(p, obj_id, prop);
        if found >= 0 { return found; }
        return val::new_null(p);
    }
    if v.kind == val::KIND_ARR {
        let res = val::new_arr(p);
        var cur = v.first;
        while cur >= 0 {
            let elem = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            let pv = get_prop(p, elem, prop);
            val::arr_push(p, res, pv);
            cur = nxt;
        }
        return res;
    }
    return val::new_null(p);
}

fn deref_all(p: val::Pool&, id: i64) -> i64 {
    if id < 0 || id >= p.vals.len { return val::new_arr(p); }
    let v = p.vals[id];
    if v.kind == val::KIND_ARR {
        return id;
    }
    if v.kind == val::KIND_OBJ {
        let res = val::new_arr(p);
        var cur = v.first;
        while cur >= 0 {
            let elem = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            val::arr_push(p, res, elem);
            cur = nxt;
        }
        return res;
    }
    return val::new_arr(p);
}

// ---- Builtin functions ----

fn fn_format(p: val::Pool&, ctx: EvalContext&, arg_ids: i64[:]) -> i64 {
    if arg_ids.len == 0 { return e_err(p, ctx, "format requires at least 1 argument"); }
    let fmt = coerce_to_string(p, arg_ids[0]);
    var out: u8[>..] = [];
    var state: i32 = 0; // 0=normal, 1=open {, 2=close }
    var idx_start: i64 = 0;
    for i in fmt.len {
        let c = fmt[i];
        if state == 0 {
            if c == '{' { state = 1; idx_start = i + 1; }
            else if c == '}' { state = 2; }
            else { out.push(c); }
        } else if state == 1 {
            if c == '{' && i == idx_start {
                out.push('{');
                state = 0;
            } else if c == '}' {
                let idx_s = fmt[idx_start..i];
                let idx, ok = parse_int(idx_s, 10);
                if !ok || idx < 0 {
                    return e_err(p, ctx, "invalid format placeholder");
                }
                if idx + 1 >= arg_ids.len {
                    return e_err(p, ctx, "format placeholder index out of range");
                }
                coerce_to_string_into(p, arg_ids[idx + 1], out);
                state = 0;
            }
        } else {
            if c == '}' {
                out.push('}');
                state = 0;
            } else {
                return e_err(p, ctx, "unmatched '}' in format string");
            }
        }
    }
    if state != 0 { return e_err(p, ctx, "unclosed brace in format string"); }
    return val::new_str(p, out);
}

fn fn_hash_files(p: val::Pool&, ctx: EvalContext&, arg_ids: i64[:]) -> i64 {
    let workdir = val::sget(p, ctx.workdir);
    if workdir.len == 0 { return val::new_str(p, ""); }

    var patterns_text: u8[>..] = [];
    var follow_symlinks = false;
    for i in arg_ids.len {
        let s = coerce_to_string(p, arg_ids[i]);
        if i == 0 && starts_with(s, "--") {
            if val::eq_fold(s, "--follow-symbolic-links") {
                follow_symlinks = true;
                continue;
            }
            return e_err(p, ctx, "invalid hashFiles option");
        }
        // Split multiline pattern arguments
        var pos: i64 = 0;
        while pos <= s.len {
            var nl = pos;
            while nl < s.len && s[nl] != '\n' { nl += 1; }
            var line = trim(s[pos..nl]);
            if line.len > 0 {
                if starts_with(line, "./") { line = line[2..]; }
                else if starts_with(line, "!./") {
                    patterns_text.push('!');
                    line = line[3..];
                }
                patterns_text.append(line);
                patterns_text.push('\n');
            }
            pos = nl + 1;
        }
    }
    if patterns_text.len == 0 { return val::new_str(p, ""); }

    // Container-side hashFiles when executing inside an active Docker container (mirrors upstream expression.go)
    if ctx.docker_cid.len > 0 {
        let cid = str(val::sget(p, ctx.docker_cid));
        let wd = str(workdir);
        let node_bin = if ctx.docker_node.len > 0 { str(val::sget(p, ctx.docker_node)) } else { str("node") };
        var script: u8[>..] = [];
        script.append("const fs=require('fs'),path=require('path'),crypto=require('crypto');");
        script.append("const pats=(process.env.patterns||'').split('\\n').map(s=>s.trim()).filter(Boolean);");
        script.append("const follow=process.env.followSymbolicLinks==='true';");
        script.append("function g2r(g){let r='^',i=0;while(i<g.length){const c=g[i];");
        script.append("if(c==='*'&&g[i+1]==='*'){if(g[i+2]==='/'){r+='(?:.*/)?';i+=3;}else{r+='.*';i+=2;}}");
        script.append("else if(c==='*'){r+='[^/]*';i++;}else if(c==='?'){r+='[^/]';i++;}");
        script.append("else{r+=c.replace(/[.+^${}()|[\\]\\\\]/g,'\\\\$&');i++;}}return new RegExp(r+'$');}");
        script.append("const rules=pats.map(p=>p.startsWith('!')?{neg:true,re:g2r(p.slice(1))}:{neg:false,re:g2r(p)});");
        script.append("function match(rel){let m=false;for(const r of rules){if(r.re.test(rel))m=!r.neg;}return m;}");
        script.append("const files=[];function walk(d,rel){let ents;try{ents=fs.readdirSync(d,{withFileTypes:true});}catch{return;}");
        script.append("for(const e of ents){const r=rel?rel+'/'+e.name:e.name,f=path.join(d,e.name);");
        script.append("let st;try{st=follow?fs.statSync(f):fs.lstatSync(f);}catch{continue;}");
        script.append("if(st.isDirectory())walk(f,r);else if(st.isFile()&&match(r))files.push(r);}}");
        script.append("walk(process.cwd(),'');files.sort();");
        script.append("if(!files.length){console.log('__OUTPUT____OUTPUT__');process.exit(0);}");
        script.append("const h=crypto.createHash('sha256');for(const r of files){h.update(crypto.createHash('sha256').update(fs.readFileSync(r)).digest());}");
        script.append("console.log('__OUTPUT__'+h.digest('hex')+'__OUTPUT__');");
        var tp = val::Pool { .. };
        let cmd_arr = val::new_arr(tp);
        val::arr_push(tp, cmd_arr, val::new_str(tp, node_bin));
        val::arr_push(tp, cmd_arr, val::new_str(tp, "-e"));
        val::arr_push(tp, cmd_arr, val::new_str(tp, script));
        let env_arr = val::new_arr(tp);
        val::arr_push(tp, env_arr, val::new_str(tp, str("patterns=", patterns_text)));
        val::arr_push(tp, env_arr, val::new_str(tp, str("followSymbolicLinks=", if follow_symlinks { "true" } else { "false" })));
        var so: u8[>..] = [];
        var se: u8[>..] = [];
        let ec, xerr = docker::exec_run(ctx.docker_ep, cid, cmd_arr, env_arr, tp, wd, "", so, se);
        if xerr.len == 0 && ec == 0 {
            let marker = "__OUTPUT__";
            let i1 = find(so, marker);
            if i1 >= 0 {
                let rest = so[i1 + marker.len..];
                let i2 = find(rest, marker);
                if i2 >= 0 {
                    return val::new_str(p, rest[..i2]);
                }
            }
        }
        // Pure-K fallback when container lacks `node`: inspect workspace tar archive from Docker!
        var archive: u8[>..] = [];
        let aerr = docker::container_get_archive(ctx.docker_ep, cid, wd, archive);
        if aerr.len == 0 && archive.len > 0 {
            var ap = val::Pool { .. };
            var entries: tar::TarEntry[>..] = [];
            if tar::parse_entries(archive, ap, entries) {
                var m_idx: i64[>..] = [];
                var m_rel_buf: u8[>..] = [];
                var m_rel_off: i64[>..] = [];
                var m_rel_len: i64[>..] = [];
                for ei in entries.len {
                    let e = entries[ei];
                    if e.typeflag != tar::TYPE_REG { continue; }
                    let raw_n = val::sget(ap, e.name);
                    // Docker GET /archive prefixes entries with basename(wd)/
                    let sl = find(raw_n, "/");
                    let rel = if sl >= 0 { raw_n[sl + 1..] } else { raw_n };
                    if rel.len > 0 && glob::gitignore_match_lines(patterns_text, rel, false) {
                        let mo = m_rel_buf.len;
                        m_rel_buf.append(rel);
                        m_rel_off.push(mo);
                        m_rel_len.push(rel.len);
                        m_idx.push(ei);
                    }
                }
                if m_idx.len == 0 { return val::new_str(p, ""); }
                var ord: i64[>..] = [];
                for i in m_idx.len { ord.push(i); }
                sort(ord) { a, b =>
                    compare(m_rel_buf[m_rel_off[a]..m_rel_off[a] + m_rel_len[a]],
                            m_rel_buf[m_rel_off[b]..m_rel_off[b] + m_rel_len[b]]) < 0
                };
                var chasher = crypto::sha256_init();
                for oi in ord {
                    let e = entries[m_idx[oi]];
                    let fbytes = archive[e.data_off..e.data_off + e.data_len];
                    let fh = crypto::sha256(fbytes);
                    crypto::sha256_update(chasher, fh[..]);
                }
                let fin = crypto::sha256_final(chasher);
                var hex_out: u8[>..] = [];
                crypto::hex_encode(fin[..], hex_out);
                return val::new_str(p, hex_out);
            }
        }
    }

    // Walk workdir iteratively, collect matching relative file paths, sort, hash each file
    var rel_buf: u8[>..] = [];
    var stack_off: i64[>..<] = [];
    var stack_len: i64[>..<] = [];
    stack_off.push(0);
    stack_len.push(0);

    var match_buf: u8[>..] = [];
    var match_off: i64[>..] = [];
    var match_len: i64[>..] = [];

    while stack_off.len > 0 {
        let off = stack_off.pop();
        let len = stack_len.pop();
        let rel = rel_buf[off..off + len];
        let full = if rel.len == 0 { str(workdir) } else { val::path_join(workdir, rel) };
        var listing: u8[>..] = [];
        if !list_dir(full, listing) { continue; }
        var pos: i64 = 0;
        while pos < listing.len {
            var nl = pos;
            while nl < listing.len && listing[nl] != '\n' { nl += 1; }
            if nl > pos {
                let name = listing[pos..nl];
                let child_rel = if rel.len == 0 { str(name) } else { str(rel, "/", name) };
                let child_full = val::path_join(workdir, child_rel);
                let kind = stat_kind(child_full, follow_symlinks);
                if kind == 2 {
                    let co = rel_buf.len;
                    rel_buf.append(child_rel);
                    stack_off.push(co);
                    stack_len.push(child_rel.len);
                } else if kind == 1 {
                    if glob::gitignore_match_lines(patterns_text, child_rel, false) {
                        let mo = match_buf.len;
                        match_buf.append(child_rel);
                        match_off.push(mo);
                        match_len.push(child_rel.len);
                    }
                }
            }
            pos = nl + 1;
        }
    }

    if match_off.len == 0 { return val::new_str(p, ""); }

    // Sort indices by relative path (GitHub Actions hashes each file's sha256 digest into outer sha256,
    // while nektos/act pkg/exprparser/functions.go hashes concatenated file bytes in filepath.Walk lexical order!)
    var order: i64[>..] = [];
    for i in match_off.len { order.push(i); }
    sort(order) { a, b =>
        compare(match_buf[match_off[a]..match_off[a] + match_len[a]],
                match_buf[match_off[b]..match_off[b] + match_len[b]]) < 0
    };

    var hasher = crypto::sha256_init();
    for idx in order {
        let rel = match_buf[match_off[idx]..match_off[idx] + match_len[idx]];
        let full = val::path_join(workdir, rel);
        var fdata: u8[>..] = [];
        if read_file(full, fdata) {
            // Note: GitHub Actions hashFiles hashes SHA-256 of each file then hashes those digests;
            // act's runner uses hashfiles/index.js in container which hashes each file's digest into outer sha256.
            let fh = crypto::sha256(fdata);
            crypto::sha256_update(hasher, fh[..]);
        }
    }
    let final_hash = crypto::sha256_final(hasher);
    var hex_out: u8[>..] = [];
    crypto::hex_encode(final_hash[..], hex_out);
    return val::new_str(p, hex_out);
}

// ---- Recursive AST Evaluator ----

recursive fn eval_node(p: val::Pool&, ep: const ExprParser&, ctx: EvalContext&, nid: i64) -> i64 {
    if ctx.has_err || nid < 0 || nid >= ep.nodes.len { return -1; }
    let n = ep.nodes[nid];
    if n.kind == N_NULL { return val::new_null(p); }
    if n.kind == N_BOOL { return val::new_bool(p, n.bval); }
    if n.kind == N_INT { return val::new_int(p, n.ival); }
    if n.kind == N_FLOAT { return val::new_float(p, n.fval); }
    if n.kind == N_STR { return val::new_str_span(p, n.sval, val::STYLE_SINGLE); }
    if n.kind == N_VAR {
        let name = val::sget(p, n.sval);
        if val::eq_fold(name, "jobs") && !ctx.has_jobs {
            return e_err(p, ctx, "Unavailable context: jobs");
        }
        let v = val::obj_get_ci(p, ctx.root_obj, name);
        if v >= 0 { return v; }
        // Check known context names that may be empty objects
        if val::eq_fold(name, "github") || val::eq_fold(name, "env") || val::eq_fold(name, "job") ||
           val::eq_fold(name, "steps") || val::eq_fold(name, "runner") || val::eq_fold(name, "secrets") ||
           val::eq_fold(name, "vars") || val::eq_fold(name, "strategy") || val::eq_fold(name, "matrix") ||
           val::eq_fold(name, "needs") || val::eq_fold(name, "inputs") {
            return val::new_obj(p);
        }
        return e_err(p, ctx, "Unavailable context");
    }
    if n.kind == N_NOT {
        let op = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        return val::new_bool(p, !is_truthy(p, op));
    }
    if n.kind == N_AND {
        let lv = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        if !is_truthy(p, lv) { return lv; }
        return eval_node(p, ep, ctx, n.right);
    }
    if n.kind == N_OR {
        let lv = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        if is_truthy(p, lv) { return lv; }
        return eval_node(p, ep, ctx, n.right);
    }
    if n.kind >= N_EQ && n.kind <= N_GE {
        let lv = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        let rv = eval_node(p, ep, ctx, n.right);
        if ctx.has_err { return -1; }
        return val::new_bool(p, compare_vals(p, lv, rv, n.kind));
    }
    if n.kind == N_PROP {
        let lv = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        let prop = val::sget(p, n.sval);
        return get_prop(p, lv, prop);
    }
    if n.kind == N_DEREF {
        let lv = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        return deref_all(p, lv);
    }
    if n.kind == N_INDEX {
        let lv = eval_node(p, ep, ctx, n.left);
        if ctx.has_err { return -1; }
        let rv = eval_node(p, ep, ctx, n.right);
        if ctx.has_err { return -1; }
        if rv < 0 || rv >= p.vals.len { return val::new_null(p); }
        let rval = p.vals[rv];
        if rval.kind == val::KIND_STR {
            return get_prop(p, lv, val::sget(p, rval.sval));
        }
        if rval.kind == val::KIND_INT {
            if lv >= 0 && lv < p.vals.len && p.vals[lv].kind == val::KIND_ARR {
                let elem = val::arr_get(p, lv, rval.ival);
                if elem >= 0 { return elem; }
            }
            return val::new_null(p);
        }
        return val::new_null(p);
    }
    if n.kind == N_CALL {
        // Evaluate arguments into a val::KIND_ARR inside p so no growable local crosses recursion!
        let arg_arr = val::new_arr(p);
        var cur = n.arg_first;
        while cur >= 0 {
            let av = eval_node(p, ep, ctx, ep.args[cur].node);
            if ctx.has_err { return -1; }
            val::arr_push(p, arg_arr, av);
            cur = ep.args[cur].next;
        }
        return dispatch_call(p, ctx, n.sval, arg_arr);
    }
    return e_err(p, ctx, "unknown expression node");
}

fn dispatch_call(p: val::Pool&, ctx: EvalContext&, callee_sp: val::Str, arg_arr: i64) -> i64 {
    let argc = val::arr_len(p, arg_arr);
    var arg_ids: i64[>..] = [];
    for i in argc { arg_ids.push(val::arr_get(p, arg_arr, i)); }
    let callee = val::sget(p, callee_sp);

    if val::eq_fold(callee, "contains") {
        if argc != 2 { return e_err(p, ctx, "contains expects 2 arguments"); }
        let a0 = arg_ids[0];
        let a1 = arg_ids[1];
        if a0 >= 0 && p.vals[a0].kind == val::KIND_ARR {
            var cur = p.vals[a0].first;
            while cur >= 0 {
                if compare_vals(p, p.entries[cur].val, a1, N_EQ) {
                    return val::new_bool(p, true);
                }
                cur = p.entries[cur].next;
            }
            return val::new_bool(p, false);
        }
        let s0 = coerce_to_string(p, a0);
        let s1 = coerce_to_string(p, a1);
        return val::new_bool(p, val::find_fold(s0, s1) >= 0);
    }
    if val::eq_fold(callee, "startswith") {
        if argc != 2 { return e_err(p, ctx, "startsWith expects 2 arguments"); }
        let s0 = coerce_to_string(p, arg_ids[0]);
        let s1 = coerce_to_string(p, arg_ids[1]);
        return val::new_bool(p, val::starts_with_fold(s0, s1));
    }
    if val::eq_fold(callee, "endswith") {
        if argc != 2 { return e_err(p, ctx, "endsWith expects 2 arguments"); }
        let s0 = coerce_to_string(p, arg_ids[0]);
        let s1 = coerce_to_string(p, arg_ids[1]);
        return val::new_bool(p, val::ends_with_fold(s0, s1));
    }
    if val::eq_fold(callee, "format") {
        return fn_format(p, ctx, arg_ids[..]);
    }
    if val::eq_fold(callee, "join") {
        if argc < 1 || argc > 2 { return e_err(p, ctx, "join expects 1 or 2 arguments"); }
        let sep = if argc == 2 { coerce_to_string(p, arg_ids[1]) } else { str(",") };
        let a0 = arg_ids[0];
        var out: u8[>..] = [];
        if a0 >= 0 && p.vals[a0].kind == val::KIND_ARR {
            var cur = p.vals[a0].first;
            var first = true;
            while cur >= 0 {
                if !first { out.append(sep); }
                first = false;
                coerce_to_string_into(p, p.entries[cur].val, out);
                cur = p.entries[cur].next;
            }
        } else {
            coerce_to_string_into(p, a0, out);
        }
        return val::new_str(p, out);
    }
    if val::eq_fold(callee, "tojson") {
        if argc != 1 { return e_err(p, ctx, "toJSON expects 1 argument"); }
        var out: u8[>..] = [];
        val::to_json(p, arg_ids[0], out, 2, true);
        return val::new_str(p, out);
    }
    if val::eq_fold(callee, "fromjson") {
        if argc != 1 { return e_err(p, ctx, "fromJSON expects 1 argument"); }
        let a0 = arg_ids[0];
        if a0 < 0 || p.vals[a0].kind != val::KIND_STR {
            return e_err(p, ctx, "fromJSON expects a string");
        }
        let s = str(val::sget(p, p.vals[a0].sval));
        let parsed, jerr = val::parse_json(p, s);
        if jerr.len > 0 { return e_err(p, ctx, jerr); }
        return parsed;
    }
    if val::eq_fold(callee, "hashfiles") {
        return fn_hash_files(p, ctx, arg_ids[..]);
    }
    if val::eq_fold(callee, "always") {
        return val::new_bool(p, true);
    }
    if val::eq_fold(callee, "success") {
        if ctx.is_step {
            return val::new_bool(p, ctx.job_status == 1);
        }
        return val::new_bool(p, ctx.needs_all_success);
    }
    if val::eq_fold(callee, "failure") {
        if ctx.is_step {
            return val::new_bool(p, ctx.job_status == 2);
        }
        return val::new_bool(p, ctx.needs_any_failure);
    }
    if val::eq_fold(callee, "cancelled") {
        return val::new_bool(p, ctx.job_status == 3);
    }
    return e_err(p, ctx, "unknown expression function");
}

// ---- Sub-expression rewriting & high-level API ----

fn escape_format_lit(s: const u8[:], out: u8[>..]&) {
    for c in s {
        if c == '{' { out.append("{{"); }
        else if c == '}' { out.append("}}"); }
        else if c == '\'' { out.append("''"); }
        else { out.push(c); }
    }
}

// Rewrite a string containing zero or more `${{ ... }}` templates.
// Returns (rewritten_expr, had_expr, err).
fn rewrite_sub_expr(input: const u8[:], force_format: bool) -> u8[>..], bool, u8[>..] {
    if find(input, "${{") < 0 || find(input, "}}") < 0 {
        return str(input), false, str("");
    }
    var fmt_str: u8[>..] = [];
    var exprs_buf: u8[>..] = [];
    var expr_off: i64[>..] = [];
    var expr_len: i64[>..] = [];

    var pos: i64 = 0;
    while pos < input.len {
        let open_rel = find(input[pos..], "${{");
        if open_rel < 0 {
            escape_format_lit(input[pos..], fmt_str);
            break;
        }
        escape_format_lit(input[pos..pos + open_rel], fmt_str);
        var cur = pos + open_rel + 3;
        let expr_start = cur;
        var in_str = false;
        var found_end: i64 = -1;
        while cur < input.len {
            if in_str {
                if input[cur] == '\'' {
                    if cur + 1 < input.len && input[cur + 1] == '\'' {
                        cur += 2;
                        continue;
                    }
                    in_str = false;
                }
                cur += 1;
            } else {
                if input[cur] == '\'' {
                    in_str = true;
                    cur += 1;
                } else if cur + 1 < input.len && input[cur] == '}' && input[cur + 1] == '}' {
                    found_end = cur;
                    break;
                } else {
                    cur += 1;
                }
            }
        }
        if found_end < 0 {
            return str(""), true, str("unclosed ${{ expression");
        }
        let raw_expr = trim(input[expr_start..found_end]);
        format(fmt_str, "{", expr_off.len, "}");
        let eo = exprs_buf.len;
        exprs_buf.append(raw_expr);
        expr_off.push(eo);
        expr_len.push(raw_expr.len);
        pos = found_end + 2;
    }

    if expr_off.len == 1 && fmt_str == "{0}" && !force_format {
        return str(exprs_buf[expr_off[0]..expr_off[0] + expr_len[0]]), true, str("");
    }

    var out: u8[>..] = [];
    out.append("format('");
    out.append(fmt_str);
    out.push('\'');
    for i in expr_off.len {
        out.append(", ");
        out.append(exprs_buf[expr_off[i]..expr_off[i] + expr_len[i]]);
    }
    out.push(')');
    return out, true, str("");
}

// Evaluate an already-rewritten GitHub Actions expression directly (no `${{ }}` rewriting).
fn evaluate_direct(p: val::Pool&, ctx: EvalContext&, raw_expr: const u8[:], default_status: i32) -> i64, u8[>..] {
    let trimmed = trim(raw_expr);
    let to_parse = if trimmed.len == 0 && default_status != STATUS_NONE { "success()" } else { trimmed };

    var ep = ExprParser { .. };
    var root = parse_or(p, to_parse, ep);
    skip_ws(to_parse, ep);
    if ep.has_err || root < 0 {
        return -1, str("expr parse error: ", val::sget(p, ep.err_msg));
    }
    if ep.pos != to_parse.len {
        return -1, str("unexpected trailing tokens in expression: ", to_parse[ep.pos..]);
    }
    if default_status != STATUS_NONE && !ep.has_status_fn {
        let sfn_name = if default_status == STATUS_ALWAYS { "always" }
                       else if default_status == STATUS_FAILURE { "failure" }
                       else if default_status == STATUS_CANCELLED { "cancelled" }
                       else { "success" };
        let fn_node = add_node(ep, AstNode { kind: N_CALL, sval: val::intern(p, sfn_name), .. });
        root = add_node(ep, AstNode { kind: N_AND, left: fn_node, right: root, .. });
    }
    ctx.has_err = false;
    let res = eval_node(p, ep, ctx, root);
    if ctx.has_err || res < 0 {
        return -1, str(val::sget(p, ctx.err_msg));
    }
    return res, str("");
}

// Evaluate a raw GitHub Actions expression (without `${{ }}` or with `${{ ... }}`).
fn evaluate(p: val::Pool&, ctx: EvalContext&, raw_input: const u8[:], default_status: i32) -> i64, u8[>..] {
    let trimmed = trim(raw_input);
    let src = if trimmed.len == 0 && default_status != STATUS_NONE { "success()" } else { trimmed };
    let rw, had, rerr = rewrite_sub_expr(src, false);
    if rerr.len > 0 { return -1, rerr; }
    let to_parse = if had { rw[..] } else { src };
    return evaluate_direct(p, ctx, to_parse, default_status);
}

// Interpolate any `${{ ... }}` expressions inside `input` into a string.
fn interpolate(p: val::Pool&, ctx: EvalContext&, input: const u8[:]) -> u8[>..], u8[>..] {
    if find(input, "${{") < 0 || find(input, "}}") < 0 {
        return str(input), str("");
    }
    let rw, had, rerr = rewrite_sub_expr(input, true);
    if rerr.len > 0 { return str(""), rerr; }
    if !had { return str(input), str(""); }
    let res, eerr = evaluate_direct(p, ctx, rw, STATUS_NONE);
    if eerr.len > 0 { return str(""), eerr; }
    return coerce_to_string(p, res), str("");
}

fn eval_bool(p: val::Pool&, ctx: EvalContext&, input: const u8[:], default_status: i32) -> bool, u8[>..] {
    let res, err = evaluate(p, ctx, input, default_status);
    if err.len > 0 { return false, err; }
    return is_truthy(p, res), str("");
}

fn is_insert_directive(s: const u8[:]) -> bool {
    let t = trim(s);
    if !starts_with(t, "${{") || !ends_with(t, "}}") { return false; }
    let inner = trim(t[3..t.len - 2]);
    return inner == "insert";
}

// Evaluate a ValPool node recursively (supporting `${{ insert }}` map merge and sequence splicing,
// matching nektos/act EvaluateYamlNode). Returns the new ValId (or -1 on error, storing error in ctx).
recursive fn eval_val_node(p: val::Pool&, ctx: EvalContext&, id: i64) -> i64 {
    if id < 0 || id >= p.vals.len || ctx.has_err { return -1; }
    let v = p.vals[id];
    if v.kind == val::KIND_STR {
        // Check if string has ${{ ... }}
        let s = val::sget(p, v.sval);
        if find(s, "${{") < 0 || find(s, "}}") < 0 {
            return id;
        }
        // Copy string bytes out of p.buf before mutating p.buf inside evaluate!
        var res_id: i64 = -1;
        {
            let scopy = str(s);
            let rw, had, rerr = rewrite_sub_expr(scopy, false);
            if rerr.len > 0 { return e_err(p, ctx, rerr); }
            if !had { return id; }
            let ev, eerr = evaluate_direct(p, ctx, rw, STATUS_NONE);
            if eerr.len > 0 { return e_err(p, ctx, eerr); }
            res_id = ev;
        }
        return res_id;
    }
    if v.kind == val::KIND_ARR {
        let out = val::new_arr(p);
        var cur = v.first;
        while cur >= 0 {
            let child = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            let was_arr = child >= 0 && p.vals[child].kind == val::KIND_ARR;
            let ev = eval_val_node(p, ctx, child);
            if ctx.has_err || ev < 0 { return -1; }
            if !was_arr && p.vals[ev].kind == val::KIND_ARR {
                // Splice array elements (evalmatrix-merge-array)
                var ec = p.vals[ev].first;
                while ec >= 0 {
                    let en = p.entries[ec].next;
                    val::arr_push(p, out, p.entries[ec].val);
                    ec = en;
                }
            } else {
                val::arr_push(p, out, ev);
            }
            cur = nxt;
        }
        return out;
    }
    if v.kind == val::KIND_OBJ {
        let out = val::new_obj(p);
        var cur = v.first;
        while cur >= 0 {
            let ksp = p.entries[cur].key;
            let child = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            let ev = eval_val_node(p, ctx, child);
            if ctx.has_err || ev < 0 { return -1; }
            if is_insert_directive(val::sget(p, ksp)) {
                if p.vals[ev].kind != val::KIND_OBJ {
                    return e_err(p, ctx, "insert directive value must be a mapping");
                }
                var mc = p.vals[ev].first;
                while mc >= 0 {
                    let mk = p.entries[mc].key;
                    let mv = p.entries[mc].val;
                    let mn = p.entries[mc].next;
                    val::obj_set_span(p, out, mk, mv);
                    mc = mn;
                }
            } else {
                // Interpolate key if it contains ${{ ... }}
                var new_ksp = ksp;
                let ks = val::sget(p, ksp);
                if find(ks, "${{") >= 0 && find(ks, "}}") >= 0 {
                    let kcopy = str(ks);
                    let ik, ierr = interpolate(p, ctx, kcopy);
                    if ierr.len > 0 { return e_err(p, ctx, ierr); }
                    new_ksp = val::intern(p, ik);
                }
                val::obj_set_span(p, out, new_ksp, ev);
            }
            cur = nxt;
        }
        return out;
    }
    return id;
}
