// Domain Layer (ZERO I/O): Pure-K Declarative KCL Parser & AST for kact.kcl
// Supports:
//   - Top-level & nested blocks: `workspace { ... }`, `image "api" { live_update { ... } }`
//   - Key-value attributes: `key = value` (optional `,` or `;` separators)
//   - Value types: string (with escapes), int, bool, list `[...]`, map `{ k = v, ... }`
//   - Comments: `// ...` and `# ...`
//   - Explicit `${env.VAR}` and `${arg.NAME}` expansion using pure caller-supplied maps (zero OS I/O)

namespace kcl_ctx;

import std;
import kboot_ddd;

let KCL_NULL: i32  = 0;
let KCL_STR: i32   = 1;
let KCL_INT: i32   = 2;
let KCL_BOOL: i32  = 3;
let KCL_LIST: i32  = 4;
let KCL_MAP: i32   = 5;
let KCL_BLOCK: i32 = 6;

struct KclNode {
    kind: i32 = 0,
    line: i32 = 1,
    // Byte spans into KclDoc.text_pool
    key_off: i64 = 0,
    key_len: i64 = 0,
    label_off: i64 = 0,
    label_len: i64 = 0,
    str_off: i64 = 0,
    str_len: i64 = 0,
    int_val: i64 = 0,
    bool_val: bool = false,
    // Linked-list children (for LIST / MAP / BLOCK)
    first_child: i64 = -1,
    last_child: i64 = -1,
    next_sibling: i64 = -1,
}

root struct KclDoc {
    nodes: KclNode[>..] = [],
    text: u8[>..] = [],
    root: i64 = -1,
}

struct KclParser {
    pos: i64 = 0,
    line: i32 = 1,
    err_line: i32 = 0,
    err_msg: u8[..255] = "",
}

fn push_text(doc: KclDoc&, s: const u8[:]) -> i64, i64 {
    let off = doc.text.len;
    doc.text.append(s);
    return off, s.len;
}

fn node_key(doc: const KclDoc&, id: i64) -> const u8[:] {
    if id < 0 || id >= doc.nodes.len { return ""; }
    let n = doc.nodes[id];
    if n.key_len == 0 { return ""; }
    return doc.text[n.key_off..n.key_off + n.key_len];
}

fn node_label(doc: const KclDoc&, id: i64) -> const u8[:] {
    if id < 0 || id >= doc.nodes.len { return ""; }
    let n = doc.nodes[id];
    if n.label_len == 0 { return ""; }
    return doc.text[n.label_off..n.label_off + n.label_len];
}

fn node_str(doc: const KclDoc&, id: i64) -> const u8[:] {
    if id < 0 || id >= doc.nodes.len { return ""; }
    let n = doc.nodes[id];
    if n.str_len == 0 { return ""; }
    return doc.text[n.str_off..n.str_off + n.str_len];
}

fn new_node(doc: KclDoc&, kind: i32, line: i32) -> i64 {
    let id = doc.nodes.len;
    doc.nodes.push(KclNode { kind: kind, line: line, .. });
    return id;
}

fn append_child(doc: KclDoc&, parent: i64, child: i64) {
    if parent < 0 || child < 0 { return; }
    if doc.nodes[parent].first_child < 0 {
        doc.nodes[parent].first_child = child;
        doc.nodes[parent].last_child = child;
    } else {
        let prev = doc.nodes[parent].last_child;
        doc.nodes[prev].next_sibling = child;
        doc.nodes[parent].last_child = child;
    }
}

fn set_err(ps: KclParser&, msg: const u8[:]) {
    if ps.err_msg.len == 0 {
        ps.err_line = ps.line;
        ps.err_msg = kboot_ddd::clip(msg, 255);
    }
}

fn is_ident_start(c: u8) -> bool
    ensures ascii_alpha_or_underscore: result == ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_')
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

fn is_ident_char(c: u8) -> bool
    ensures rejects_control_and_space: !(c <= ' ') || !result
    ensures exact_ident_char: result == ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (c >= '0' && c <= '9') || c == '-' || c == '.')
{
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (c >= '0' && c <= '9') || c == '-' || c == '.';
}

fn skip_ws_comments(src: const u8[:], ps: KclParser&) {
    while ps.pos < src.len {
        let c = src[ps.pos];
        if c == ' ' || c == '\t' || c == '\r' || c == ',' || c == ';' {
            ps.pos += 1;
        } else if c == '\n' {
            ps.pos += 1;
            ps.line += 1;
        } else if c == '#' {
            while ps.pos < src.len && src[ps.pos] != '\n' { ps.pos += 1; }
        } else if c == '/' && ps.pos + 1 < src.len && src[ps.pos + 1] == '/' {
            while ps.pos < src.len && src[ps.pos] != '\n' { ps.pos += 1; }
        } else {
            break;
        }
    }
}

fn parse_string_lit(src: const u8[:], ps: KclParser&, out: u8[>..]&) -> bool {
    out.clear();
    if ps.pos >= src.len || src[ps.pos] != '"' {
        set_err(ps, "expected '\"' starting string literal");
        return false;
    }
    ps.pos += 1;
    while ps.pos < src.len {
        let c = src[ps.pos];
        if c == '"' {
            ps.pos += 1;
            return true;
        }
        if c == '\n' {
            set_err(ps, "unterminated string literal");
            return false;
        }
        if c == '\\' && ps.pos + 1 < src.len {
            let nx = src[ps.pos + 1];
            if nx == 'n' { out.push('\n'); ps.pos += 2; continue; }
            if nx == 'r' { out.push('\r'); ps.pos += 2; continue; }
            if nx == 't' { out.push('\t'); ps.pos += 2; continue; }
            if nx == '"' { out.push('"'); ps.pos += 2; continue; }
            if nx == '\\' { out.push('\\'); ps.pos += 2; continue; }
        }
        out.push(c);
        ps.pos += 1;
    }
    set_err(ps, "unterminated string literal at EOF");
    return false;
}

fn parse_ident(src: const u8[:], ps: KclParser&) -> const u8[:] {
    let start = ps.pos;
    if ps.pos < src.len && is_ident_start(src[ps.pos]) {
        ps.pos += 1;
        while ps.pos < src.len && is_ident_char(src[ps.pos]) {
            ps.pos += 1;
        }
    }
    return src[start..ps.pos];
}

fn parse_key_span(src: const u8[:], ps: KclParser&, doc: KclDoc&) -> i64, i64, bool {
    var kb: u8[>..] = [];
    if ps.pos < src.len && src[ps.pos] == '"' {
        if !parse_string_lit(src, ps, kb) { return 0, 0, false; }
    } else {
        let idt = parse_ident(src, ps);
        if idt.len == 0 {
            set_err(ps, "expected identifier or key");
            return 0, 0, false;
        }
        kb.append(idt);
    }
    let ko, kl = push_text(doc, kb[..]);
    return ko, kl, true;
}

fn parse_str_span(src: const u8[:], ps: KclParser&, doc: KclDoc&) -> i64, i64, bool {
    var sb: u8[>..] = [];
    if !parse_string_lit(src, ps, sb) { return 0, 0, false; }
    let so, sl = push_text(doc, sb[..]);
    return so, sl, true;
}

recursive fn parse_value(src: const u8[:], ps: KclParser&, doc: KclDoc&, depth: i32) -> i64 {
    if depth > 32 {
        set_err(ps, "KCL nesting depth exceeded limit (32)");
        return -1;
    }
    skip_ws_comments(src, ps);
    if ps.pos >= src.len {
        set_err(ps, "unexpected EOF while parsing value");
        return -1;
    }
    let ln = ps.line;
    let c = src[ps.pos];

    // String
    if c == '"' {
        let off, sl, ok = parse_str_span(src, ps, doc);
        if !ok { return -1; }
        let id = new_node(doc, KCL_STR, ln);
        doc.nodes[id].str_off = off;
        doc.nodes[id].str_len = sl;
        return id;
    }

    // List: [ v1, v2, ... ]
    if c == '[' {
        ps.pos += 1;
        let id = new_node(doc, KCL_LIST, ln);
        while true {
            skip_ws_comments(src, ps);
            if ps.pos >= src.len { set_err(ps, "unterminated '[' list"); return -1; }
            if src[ps.pos] == ']' { ps.pos += 1; break; }
            let elem = parse_value(src, ps, doc, depth + 1);
            if elem < 0 { return -1; }
            append_child(doc, id, elem);
        }
        return id;
    }

    // Inline Map: { k = v, "k2" = v2 }
    if c == '{' {
        ps.pos += 1;
        let id = new_node(doc, KCL_MAP, ln);
        while true {
            skip_ws_comments(src, ps);
            if ps.pos >= src.len { set_err(ps, "unterminated '{' map"); return -1; }
            if src[ps.pos] == '}' { ps.pos += 1; break; }
            let ko, kl, kok = parse_key_span(src, ps, doc);
            if !kok { return -1; }
            skip_ws_comments(src, ps);
            if ps.pos >= src.len || (src[ps.pos] != '=' && src[ps.pos] != ':') {
                set_err(ps, "expected '=' or ':' after map key");
                return -1;
            }
            ps.pos += 1;
            let val_id = parse_value(src, ps, doc, depth + 1);
            if val_id < 0 { return -1; }
            doc.nodes[val_id].key_off = ko;
            doc.nodes[val_id].key_len = kl;
            append_child(doc, id, val_id);
        }
        return id;
    }

    // Integer (optional leading '-')
    if (c >= '0' && c <= '9') || (c == '-' && ps.pos + 1 < src.len && src[ps.pos + 1] >= '0' && src[ps.pos + 1] <= '9') {
        var neg = false;
        if c == '-' { neg = true; ps.pos += 1; }
        var acc: i64 = 0;
        while ps.pos < src.len && src[ps.pos] >= '0' && src[ps.pos] <= '9' {
            acc = acc * 10 + (src[ps.pos] - '0');
            ps.pos += 1;
        }
        let id = new_node(doc, KCL_INT, ln);
        doc.nodes[id].int_val = if neg { -acc } else { acc };
        return id;
    }

    // Boolean or bare identifier
    let word = parse_ident(src, ps);
    if word == "true" {
        let id = new_node(doc, KCL_BOOL, ln);
        doc.nodes[id].bool_val = true;
        return id;
    }
    if word == "false" {
        let id = new_node(doc, KCL_BOOL, ln);
        doc.nodes[id].bool_val = false;
        return id;
    }
    if word == "null" {
        return new_node(doc, KCL_NULL, ln);
    }
    set_err(ps, "unexpected token in value");
    return -1;
}

recursive fn parse_block_body(src: const u8[:], ps: KclParser&, doc: KclDoc&, parent: i64, expect_brace: bool, depth: i32) -> bool {
    if depth > 32 {
        set_err(ps, "KCL block nesting depth exceeded limit (32)");
        return false;
    }
    while true {
        skip_ws_comments(src, ps);
        if ps.pos >= src.len {
            if expect_brace {
                set_err(ps, "unterminated '{' block at EOF");
                return false;
            }
            return true;
        }
        if src[ps.pos] == '}' {
            if !expect_brace {
                set_err(ps, "unexpected '}' at top level");
                return false;
            }
            ps.pos += 1;
            return true;
        }
        let ln = ps.line;
        let ko, kl, kok = parse_key_span(src, ps, doc);
        if !kok { return false; }

        skip_ws_comments(src, ps);
        if ps.pos >= src.len {
            set_err(ps, "unexpected EOF after key");
            return false;
        }

        // Case 1: Attribute assignment `key = value`
        if src[ps.pos] == '=' {
            ps.pos += 1;
            let vid = parse_value(src, ps, doc, depth + 1);
            if vid < 0 { return false; }
            doc.nodes[vid].key_off = ko;
            doc.nodes[vid].key_len = kl;
            append_child(doc, parent, vid);
            continue;
        }

        // Case 2: Labeled block `kind "label" { ... }`
        var lo: i64 = 0;
        var ll: i64 = 0;
        if src[ps.pos] == '"' {
            let so, sl, sok = parse_str_span(src, ps, doc);
            if !sok { return false; }
            lo = so;
            ll = sl;
            skip_ws_comments(src, ps);
        }

        // Case 3: Block `{ ... }`
        if ps.pos < src.len && src[ps.pos] == '{' {
            ps.pos += 1;
            let bid = new_node(doc, KCL_BLOCK, ln);
            doc.nodes[bid].key_off = ko;
            doc.nodes[bid].key_len = kl;
            doc.nodes[bid].label_off = lo;
            doc.nodes[bid].label_len = ll;
            append_child(doc, parent, bid);
            if !parse_block_body(src, ps, doc, bid, true, depth + 1) { return false; }
            continue;
        }

        set_err(ps, "expected '=', '\"label\"', or '{' after key");
        return false;
    }
    return true;
}

fn can_accept_source_len(len: i64) -> bool
    ensures bounded_1mib: result == (len >= 0 && len <= 1048576)
{
    return len >= 0 && len <= 1048576;
}

fn parse(src: const u8[:], doc: KclDoc&) -> kboot_ddd::DomainError {
    doc.nodes.clear();
    doc.text.clear();
    if !can_accept_source_len(src.len) {
        return kboot_ddd::err_validation("kcl", "KCL file exceeds 1 MiB safety limit");
    }
    doc.root = new_node(doc, KCL_BLOCK, 1);
    var ps = KclParser { .. };
    if !parse_block_body(src, ps, doc, doc.root, false, 0) {
        var msg: u8[>..] = [];
        format(msg, "kcl line ", ps.err_line, ": ", ps.err_msg[..]);
        return kboot_ddd::err_validation("kcl_syntax", msg[..]);
    }
    return kboot_ddd::ok_err();
}

// Lookup child node by key inside a BLOCK or MAP node
fn find_child(doc: const KclDoc&, parent: i64, key: const u8[:]) -> i64 {
    if parent < 0 || parent >= doc.nodes.len { return -1; }
    var cur = doc.nodes[parent].first_child;
    while cur >= 0 {
        if node_key(doc, cur) == key { return cur; }
        cur = doc.nodes[cur].next_sibling;
    }
    return -1;
}

// Pure template substitution for `${env.KEY}` and `${arg.NAME}` (ZERO OS I/O)
fn expand_template(raw: const u8[:], env_keys: const u8[..63][:], env_vals: const u8[..255][:],
                   arg_keys: const u8[..63][:], arg_vals: const u8[..255][:], out: u8[>..]&) {
    out.clear();
    var i: i64 = 0;
    while i < raw.len {
        if raw[i] == '$' && i + 2 < raw.len && raw[i + 1] == '{' {
            let end = find(raw[i + 2..], "}");
            if end > 0 {
                let expr = raw[i + 2..i + 2 + end];
                var replaced = false;
                if starts_with(expr, "env.") {
                    let k = expr[4..];
                    for j in env_keys.len {
                        if env_keys[j][..] == k {
                            out.append(env_vals[j][..]);
                            replaced = true;
                            break;
                        }
                    }
                    if !replaced { replaced = true; } // unset env -> empty string
                } else if starts_with(expr, "arg.") {
                    let k = expr[4..];
                    for j in arg_keys.len {
                        if arg_keys[j][..] == k {
                            out.append(arg_vals[j][..]);
                            replaced = true;
                            break;
                        }
                    }
                    if !replaced { replaced = true; }
                }
                if replaced {
                    i = i + 2 + end + 1;
                    continue;
                }
            }
        }
        out.push(raw[i]);
        i += 1;
    }
}
