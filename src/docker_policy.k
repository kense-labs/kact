// Pure K Docker Container Options Security Policy & Workflow Volume Restrictions.
// Mirrors upstream-act/pkg/container/docker_options_policy.go & run_context.go.
namespace docker_policy;

import std;
import .val;

let POLICY_AUTO: const u8[:]     = "auto";
let POLICY_RESTRICT: const u8[:] = "restrict";
let POLICY_ALLOW: const u8[:]    = "allow";

let UNSAFE_OPTIONS_HINT: const u8[:] = "pass --container-options-policy=allow to permit unsafe workflow container options";

// Resolve whether container options & host volumes should be restricted.
// Returns (restrict, err).
fn should_restrict(policy: const u8[:], daemon_socket: const u8[:]) -> bool, u8[>..] {
    if policy.len == 0 || policy == POLICY_AUTO {
        return daemon_socket == "-", str("");
    }
    if policy == POLICY_RESTRICT {
        return true, str("");
    }
    if policy == POLICY_ALLOW {
        return false, str("");
    }
    return false, str("unknown container options policy \"", policy, "\", expected auto, restrict or allow");
}

fn is_no_new_privileges(opt: const u8[:]) -> bool {
    var low: u8[>..] = [];
    val::lower_into(trim(opt), low);
    return low == "no-new-privileges" || low == "no-new-privileges=true" || low == "no-new-privileges:true";
}

fn is_host_bind_spec(spec: const u8[:]) -> bool {
    let s = trim(spec);
    let col = find(s, ":");
    if col < 0 { return false; } // anonymous volume
    let src = s[..col];
    if src.len == 0 { return false; }
    // Absolute POSIX path, relative path (./, ../), home path (~/), or Windows drive path (C:\ or C:/)
    if starts_with(src, "/") || starts_with(src, ".") || starts_with(src, "~") {
        return true;
    }
    if src.len >= 2 && src[1] == '\\' { return true; }
    if src.len == 1 && ((src[0] >= 'a' && src[0] <= 'z') || (src[0] >= 'A' && src[0] <= 'Z')) {
        // e.g. C:\foo:/bar -> first colon is drive letter
        return true;
    }
    return false;
}

// Check workflow `container.volumes` or `services.<id>.volumes` when restricted.
fn check_workflow_volumes(key: const u8[:], p: const val::Pool&, vols_arr: i64) -> u8[>..] {
    if vols_arr < 0 || p.vals[vols_arr].kind != val::KIND_ARR { return str(""); }
    let n = val::arr_len(p, vols_arr);
    for i in n {
        let v = val::as_str(p, val::arr_get(p, vols_arr, i));
        if is_host_bind_spec(v) {
            return str(key, ": host path volume \"", v, "\" is not allowed (", UNSAFE_OPTIONS_HINT, ")");
        }
    }
    return str("");
}

fn normalize_cap(c: const u8[:]) -> u8[>..] {
    var src = c;
    if starts_with(src, "CAP_") || starts_with(src, "cap_") {
        src = src[4..];
    }
    var up: u8[>..] = [];
    for b in src {
        if b >= 'a' && b <= 'z' { up.push(b - 32); } else { up.push(b); }
    }
    return up;
}

// Make operator's --container-cap-drop win over workflow --cap-add.
fn keep_operator_cap_drop(p: val::Pool&, hc_obj: i64, op_cap_drop: i64) {
    if op_cap_drop < 0 || p.vals[op_cap_drop].kind != val::KIND_ARR { return; }
    let dn = val::arr_len(p, op_cap_drop);
    if dn == 0 { return; }

    var cur_drop = val::obj_get(p, hc_obj, "CapDrop");
    if cur_drop < 0 || p.vals[cur_drop].kind != val::KIND_ARR {
        cur_drop = val::new_arr(p);
        val::obj_set(p, hc_obj, "CapDrop", cur_drop);
    }
    for i in dn {
        let c = str(val::as_str(p, val::arr_get(p, op_cap_drop, i)));
        var exists = false;
        let cn = val::arr_len(p, cur_drop);
        for j in cn {
            if val::eq_fold(val::as_str(p, val::arr_get(p, cur_drop, j)), c) { exists = true; break; }
        }
        if !exists {
            val::arr_push(p, cur_drop, val::new_str(p, c));
        }
    }

    let cur_add = val::obj_get(p, hc_obj, "CapAdd");
    if cur_add >= 0 && p.vals[cur_add].kind == val::KIND_ARR {
        let filtered = val::new_arr(p);
        let an = val::arr_len(p, cur_add);
        for i in an {
            let a = str(val::as_str(p, val::arr_get(p, cur_add, i)));
            let na = normalize_cap(a);
            var dropped = false;
            for j in dn {
                let d = val::as_str(p, val::arr_get(p, op_cap_drop, j));
                let nd = normalize_cap(d);
                if val::eq_fold(nd, "ALL") || val::eq_fold(na, nd) {
                    dropped = true;
                    break;
                }
            }
            if !dropped {
                val::arr_push(p, filtered, val::new_str(p, a));
            }
        }
        val::obj_set(p, hc_obj, "CapAdd", filtered);
    }
}

fn split_shell_tokens(s: const u8[:], p: val::Pool&) -> i64 {
    let arr = val::new_arr(p);
    var i: i64 = 0;
    while i < s.len {
        while i < s.len && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r') { i += 1; }
        if i >= s.len { break; }
        var tok: u8[>..] = [];
        var quote: u8 = 0;
        while i < s.len {
            let c = s[i];
            if quote != 0 {
                if c == quote { quote = 0; i += 1; }
                else if c == '\\' && quote == '"' && i + 1 < s.len { tok.push(s[i + 1]); i += 2; }
                else { tok.push(c); i += 1; }
            } else {
                if c == ' ' || c == '\t' || c == '\n' || c == '\r' { break; }
                if c == '\'' || c == '"' { quote = c; i += 1; }
                else if c == '\\' && i + 1 < s.len { tok.push(s[i + 1]); i += 2; }
                else { tok.push(c); i += 1; }
            }
        }
        val::arr_push(p, arr, val::new_str(p, tok));
    }
    return arr;
}

fn append_err(errs: u8[>..]&, msg: const u8[:]) {
    if errs.len > 0 { errs.append("; "); }
    errs.append(msg);
}

// Inspect a raw Docker CLI `options:` string under restricted policy.
// Rejects all options that access host files, weaken isolation, or escape container namespaces.
fn check_restricted_options_str(opts: const u8[:], chosen_network: const u8[:]) -> u8[>..] {
    if trim(opts).len == 0 { return str(""); }
    var p = val::Pool { .. };
    let toks = split_shell_tokens(opts, p);
    let n = val::arr_len(p, toks);
    var errs: u8[>..] = [];

    var i: i64 = 0;
    while i < n {
        let tok = str(val::as_str(p, val::arr_get(p, toks, i)));
        var flag: u8[>..] = [];
        var fval: u8[>..] = [];
        var has_eq = false;
        let eq = find(tok, "=");
        if eq > 0 && starts_with(tok, "-") {
            flag = str(tok[..eq]);
            fval = str(tok[eq + 1..]);
            has_eq = true;
        } else {
            flag = str(tok);
        }

        // Helper to peek next token if flag takes an argument and wasn't `--flag=val`
        let next_tok = if !has_eq && i + 1 < n { str(val::as_str(p, val::arr_get(p, toks, i + 1))) } else { str("") };

        if flag == "--privileged" {
            if !has_eq || (fval != "false" && fval != "0") {
                append_err(errs, "--privileged");
            }
        } else if flag == "--env-file" {
            append_err(errs, "--env-file reads a file on the host");
            if !has_eq && i + 1 < n { i += 1; }
        } else if flag == "--label-file" {
            append_err(errs, "--label-file reads a file on the host");
            if !has_eq && i + 1 < n { i += 1; }
        } else if flag == "--security-opt" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if starts_with(v, "systempaths=") {
                append_err(errs, "--security-opt systempaths");
            } else if !is_no_new_privileges(v) {
                append_err(errs, str("--security-opt \"", v, "\" weakens container isolation"));
            }
        } else if flag == "--cap-add" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            append_err(errs, str("--cap-add ", v));
        } else if flag == "--pid" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v.len > 0 { append_err(errs, str("--pid ", v)); }
        } else if flag == "--ipc" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v.len > 0 && v != "private" && v != "shareable" && v != "none" {
                append_err(errs, str("--ipc ", v));
            }
        } else if flag == "--uts" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v.len > 0 { append_err(errs, str("--uts ", v)); }
        } else if flag == "--userns" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v.len > 0 { append_err(errs, str("--userns ", v)); }
        } else if flag == "--cgroupns" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v == "host" { append_err(errs, "--cgroupns host"); }
        } else if flag == "--cgroup-parent" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v.len > 0 { append_err(errs, str("--cgroup-parent ", v)); }
        } else if flag == "--device" {
            if !has_eq && i + 1 < n { i += 1; }
            append_err(errs, "--device");
        } else if flag == "--device-cgroup-rule" {
            if !has_eq && i + 1 < n { i += 1; }
            append_err(errs, "--device-cgroup-rule");
        } else if flag == "--gpus" {
            if !has_eq && i + 1 < n { i += 1; }
            append_err(errs, "--gpus");
        } else if flag == "--volumes-from" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            append_err(errs, str("--volumes-from ", v));
        } else if flag == "--network" || flag == "--net" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if v.len > 0 && v != chosen_network && (v == "host" || starts_with(v, "container:")) {
                append_err(errs, str("--network ", v));
            }
        } else if flag == "-v" || flag == "--volume" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            if is_host_bind_spec(v) {
                append_err(errs, str("host bind mount \"", v, "\""));
            }
        } else if flag == "--mount" {
            let v = if has_eq { fval[..] } else { next_tok[..] };
            if !has_eq && i + 1 < n { i += 1; }
            var low: u8[>..] = [];
            val::lower_into(v, low);
            if find(low, "type=bind") >= 0 {
                append_err(errs, str("--mount ", v));
            } else if find(low, "type=volume") >= 0 && (find(low, "volume-driver=") >= 0 || find(low, "volume-opt=") >= 0) {
                append_err(errs, str("--mount volume driver options: ", v));
            }
        }
        i += 1;
    }

    if errs.len > 0 {
        return str("restricted container options rejected: ", errs, " (", UNSAFE_OPTIONS_HINT, ")");
    }
    return str("");
}
