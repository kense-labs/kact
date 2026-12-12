namespace yaml;

import std;
import .val;

struct Anchor {
    name: val::Str = val::Str { .. },
    val_id: i64 = -1,
    active: bool = false,
}

root struct Parser {
    pos: i64 = 0,
    line: i32 = 1,
    col: i32 = 1,
    err_line: i32 = 0,
    err_col: i32 = 0,
    has_err: bool = false,
    err_msg: val::Str = val::Str { .. },
    anchors: Anchor[>..] = [],
    scratch: u8[>..<] = [],
}

fn set_err(p: val::Pool&, st: Parser&, msg: const u8[:]) -> i64 {
    if !st.has_err {
        st.has_err = true;
        st.err_line = st.line;
        st.err_col = st.col;
        st.err_msg = val::intern(p, msg);
    }
    return -1;
}

fn adv(text: const u8[:], st: Parser&) -> u8 {
    let c = text[st.pos];
    st.pos += 1;
    if c == '\n' {
        st.line += 1;
        st.col = 1;
    } else {
        st.col += 1;
    }
    return c;
}

fn skip_to_eol(text: const u8[:], st: Parser&) {
    while st.pos < text.len && text[st.pos] != '\n' {
        let _ = adv(text, st);
    }
}

fn skip_spaces_inline(text: const u8[:], st: Parser&) {
    while st.pos < text.len && (text[st.pos] == ' ' || text[st.pos] == '\t') {
        let _ = adv(text, st);
    }
}

fn is_eol_or_eof(text: const u8[:], pos: i64) -> bool {
    return pos >= text.len || text[pos] == '\n' || text[pos] == '\r';
}

fn is_ws(c: u8) -> bool {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

fn is_flow_indicator(c: u8) -> bool {
    return c == ',' || c == '[' || c == ']' || c == '{' || c == '}';
}

// Skip blank lines, comments, and leading spaces; returns indentation of next content line (0-based spaces) or -1 at EOF / doc end.
fn skip_trivia(text: const u8[:], st: Parser&) -> i64 {
    loop {
        while st.pos < text.len && (text[st.pos] == ' ' || text[st.pos] == '\t') {
            let _ = adv(text, st);
        }
        if st.pos >= text.len { return -1; }
        let c = text[st.pos];
        if c == '\r' {
            let _ = adv(text, st);
            if st.pos < text.len && text[st.pos] == '\n' { let _ = adv(text, st); }
            continue;
        }
        if c == '\n' {
            let _ = adv(text, st);
            continue;
        }
        if c == '#' {
            skip_to_eol(text, st);
            continue;
        }
        // Check document markers at col 1: --- or ...
        if st.col == 1 && st.pos + 3 <= text.len {
            if (text[st.pos..st.pos + 3] == "---" || text[st.pos..st.pos + 3] == "...") &&
               (st.pos + 3 == text.len || is_ws(text[st.pos + 3])) {
                if text[st.pos] == '.' {
                    skip_to_eol(text, st);
                    return -1;
                }
                // Skip --- document start marker
                let _ = adv(text, st);
                let _ = adv(text, st);
                let _ = adv(text, st);
                skip_spaces_inline(text, st);
                if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
                if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
                if st.pos < text.len && text[st.pos] == '\n' { let _ = adv(text, st); }
                continue;
            }
        }
        return st.col - 1;
    }
}

fn skip_flow_ws(text: const u8[:], st: Parser&) {
    loop {
        while st.pos < text.len && (text[st.pos] == ' ' || text[st.pos] == '\t' || text[st.pos] == '\r' || text[st.pos] == '\n') {
            let _ = adv(text, st);
        }
        if st.pos < text.len && text[st.pos] == '#' {
            skip_to_eol(text, st);
            continue;
        }
        break;
    }
}

// Check if there is an unquoted mapping colon on the current line (outside flow brackets)
// starting from st.pos. Returns index of ':' or -1.
fn find_block_mapping_colon(text: const u8[:], start: i64) -> i64 {
    var i = start;
    if i >= text.len { return -1; }
    let first = text[i];
    if first == '"' {
        i += 1;
        while i < text.len && text[i] != '\n' {
            if text[i] == '\\' { i += 2; continue; }
            if text[i] == '"' {
                i += 1;
                while i < text.len && (text[i] == ' ' || text[i] == '\t') { i += 1; }
                if i < text.len && text[i] == ':' && (i + 1 >= text.len || is_ws(text[i + 1])) {
                    return i;
                }
                return -1;
            }
            i += 1;
        }
        return -1;
    }
    if first == '\'' {
        i += 1;
        while i < text.len && text[i] != '\n' {
            if text[i] == '\'' {
                if i + 1 < text.len && text[i + 1] == '\'' { i += 2; continue; }
                i += 1;
                while i < text.len && (text[i] == ' ' || text[i] == '\t') { i += 1; }
                if i < text.len && text[i] == ':' && (i + 1 >= text.len || is_ws(text[i + 1])) {
                    return i;
                }
                return -1;
            }
            i += 1;
        }
        return -1;
    }
    if first == '[' || first == '{' || first == '|' || first == '>' || first == '&' || first == '*' || first == '!' {
        return -1;
    }
    // Check if starts with "- " (block sequence item)
    if first == '-' && (i + 1 >= text.len || is_ws(text[i + 1])) {
        return -1;
    }
    while i < text.len && text[i] != '\n' && text[i] != '\r' {
        if text[i] == '#' && i > start && (text[i - 1] == ' ' || text[i - 1] == '\t') {
            return -1;
        }
        if text[i] == ':' && (i + 1 >= text.len || is_ws(text[i + 1])) {
            return i;
        }
        i += 1;
    }
    return -1;
}

fn parse_double_quoted_span(p: val::Pool&, text: const u8[:], st: Parser&) -> val::Str, bool {
    let _ = adv(text, st); // opening '"'
    let start = p.buf.len;
    while st.pos < text.len {
        let c = adv(text, st);
        if c == '"' {
            return val::Str { off: start, len: p.buf.len - start }, true;
        }
        if c == '\\' {
            if st.pos >= text.len {
                let _ = set_err(p, st, "unterminated escape in double-quoted string");
                return val::Str { .. }, false;
            }
            let e = adv(text, st);
            if e == '"' || e == '\\' || e == '/' || e == ' ' { p.buf.push(e); }
            else if e == 'n' { p.buf.push('\n'); }
            else if e == 'r' { p.buf.push('\r'); }
            else if e == 't' { p.buf.push('\t'); }
            else if e == '0' { p.buf.push(0); }
            else if e == 'a' { p.buf.push(7); }
            else if e == 'b' { p.buf.push(8); }
            else if e == 'v' { p.buf.push(11); }
            else if e == 'f' { p.buf.push(12); }
            else if e == 'e' { p.buf.push(27); }
            else if e == '\r' || e == '\n' {
                if e == '\r' && st.pos < text.len && text[st.pos] == '\n' { let _ = adv(text, st); }
                skip_spaces_inline(text, st);
            } else if e == 'x' {
                if st.pos + 2 <= text.len {
                    let v, ok = parse_int(text[st.pos..st.pos + 2], 16);
                    if ok {
                        let _ = adv(text, st);
                        let _ = adv(text, st);
                        val::append_utf8_cp(p.buf, v);
                    } else { p.buf.push(e); }
                }
            } else if e == 'u' {
                if st.pos + 4 <= text.len {
                    let v, ok = parse_int(text[st.pos..st.pos + 4], 16);
                    if ok {
                        for k in 4 { let _ = adv(text, st); }
                        val::append_utf8_cp(p.buf, v);
                    } else { p.buf.push(e); }
                }
            } else if e == 'U' {
                if st.pos + 8 <= text.len {
                    let v, ok = parse_int(text[st.pos..st.pos + 8], 16);
                    if ok {
                        for k in 8 { let _ = adv(text, st); }
                        val::append_utf8_cp(p.buf, v);
                    } else { p.buf.push(e); }
                }
            } else {
                p.buf.push(e);
            }
        } else if c == '\r' {
            continue;
        } else if c == '\n' {
            // Trim trailing spaces on previous line
            while p.buf.len > start && (p.buf[p.buf.len - 1] == ' ' || p.buf[p.buf.len - 1] == '\t') {
                // Note: p.buf is grow-only, so handle newlines via folding cleanly:
                break;
            }
            var blanks = 0;
            loop {
                skip_spaces_inline(text, st);
                if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
                if st.pos < text.len && text[st.pos] == '\n' {
                    let _ = adv(text, st);
                    blanks += 1;
                } else {
                    break;
                }
            }
            if blanks == 0 {
                p.buf.push(' ');
            } else {
                for b in blanks { p.buf.push('\n'); }
            }
        } else {
            p.buf.push(c);
        }
    }
    let _ = set_err(p, st, "unterminated double-quoted string");
    return val::Str { .. }, false;
}

fn parse_single_quoted_span(p: val::Pool&, text: const u8[:], st: Parser&) -> val::Str, bool {
    let _ = adv(text, st); // opening '\''
    let start = p.buf.len;
    while st.pos < text.len {
        let c = adv(text, st);
        if c == '\'' {
            if st.pos < text.len && text[st.pos] == '\'' {
                let _ = adv(text, st);
                p.buf.push('\'');
                continue;
            }
            return val::Str { off: start, len: p.buf.len - start }, true;
        } else if c == '\r' {
            continue;
        } else if c == '\n' {
            var blanks = 0;
            loop {
                skip_spaces_inline(text, st);
                if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
                if st.pos < text.len && text[st.pos] == '\n' {
                    let _ = adv(text, st);
                    blanks += 1;
                } else {
                    break;
                }
            }
            if blanks == 0 {
                p.buf.push(' ');
            } else {
                for b in blanks { p.buf.push('\n'); }
            }
        } else {
            p.buf.push(c);
        }
    }
    let _ = set_err(p, st, "unterminated single-quoted string");
    return val::Str { .. }, false;
}

fn is_plain_int(s: const u8[:]) -> i64, bool {
    if s.len == 0 { return 0, false; }
    var i = 0;
    var neg = false;
    if s[0] == '+' { i = 1; }
    else if s[0] == '-' { neg = true; i = 1; }
    if i >= s.len { return 0, false; }
    if i + 2 < s.len && s[i] == '0' && (s[i + 1] == 'x' || s[i + 1] == 'X') {
        let v, ok = parse_int(s[i + 2..], 16);
        if !ok { return 0, false; }
        return if neg { -v } else { v }, true;
    }
    if i + 2 < s.len && s[i] == '0' && (s[i + 1] == 'o' || s[i + 1] == 'O') {
        let v, ok = parse_int(s[i + 2..], 8);
        if !ok { return 0, false; }
        return if neg { -v } else { v }, true;
    }
    for j in i..s.len {
        if s[j] < '0' || s[j] > '9' { return 0, false; }
    }
    let v, ok = parse_int(s, 10);
    return v, ok;
}

fn is_plain_float(s: const u8[:]) -> f64, bool {
    if s.len == 0 { return 0.0, false; }
    if s == ".inf" || s == ".Inf" || s == ".INF" || s == "+.inf" || s == "+.Inf" || s == "+.INF" {
        return 1.0 / 0.0, true;
    }
    if s == "-.inf" || s == "-.Inf" || s == "-.INF" {
        return -1.0 / 0.0, true;
    }
    if s == ".nan" || s == ".NaN" || s == ".NAN" {
        return 0.0 / 0.0, true;
    }
    var i = 0;
    if s[0] == '+' || s[0] == '-' { i = 1; }
    if i >= s.len { return 0.0, false; }
    var has_dot = false;
    var has_exp = false;
    var digits_before = 0;
    var digits_after = 0;
    while i < s.len && s[i] >= '0' && s[i] <= '9' { digits_before += 1; i += 1; }
    if i < s.len && s[i] == '.' {
        has_dot = true;
        i += 1;
        while i < s.len && s[i] >= '0' && s[i] <= '9' { digits_after += 1; i += 1; }
    }
    if i < s.len && (s[i] == 'e' || s[i] == 'E') {
        has_exp = true;
        i += 1;
        if i < s.len && (s[i] == '+' || s[i] == '-') { i += 1; }
        var edigits = 0;
        while i < s.len && s[i] >= '0' && s[i] <= '9' { edigits += 1; i += 1; }
        if edigits == 0 { return 0.0, false; }
    }
    if i != s.len { return 0.0, false; }
    if !has_dot && !has_exp { return 0.0, false; }
    if digits_before == 0 && digits_after == 0 { return 0.0, false; }
    let v, ok = parse_flt(s);
    return v, ok;
}

fn make_plain_scalar(p: val::Pool&, s: const u8[:], tag: const u8[:], line: i32, col: i32) -> i64 {
    var id: i64 = -1;
    if tag == "!!str" {
        id = val::new_str_styled(p, s, val::STYLE_DOUBLE);
        val::set_pos(p, id, line, col);
        return id;
    }
    if tag == "!!null" || s.len == 0 || s == "null" || s == "Null" || s == "NULL" || s == "~" {
        id = val::new_null(p);
        val::set_pos(p, id, line, col);
        return id;
    }
    if s == "true" || s == "True" || s == "TRUE" {
        id = val::new_bool(p, true);
        val::set_pos(p, id, line, col);
        return id;
    }
    if s == "false" || s == "False" || s == "FALSE" {
        id = val::new_bool(p, false);
        val::set_pos(p, id, line, col);
        return id;
    }
    let iv, iok = is_plain_int(s);
    if iok {
        id = val::new_int(p, iv);
        val::set_pos(p, id, line, col);
        return id;
    }
    let fv, fok = is_plain_float(s);
    if fok {
        id = val::new_float(p, fv);
        val::set_pos(p, id, line, col);
        return id;
    }
    id = val::new_str_styled(p, s, val::STYLE_PLAIN);
    val::set_pos(p, id, line, col);
    return id;
}

// Parse block scalar: | or > with optional chomping (-/+) and indent digit (1-9).
fn parse_block_scalar(p: val::Pool&, text: const u8[:], st: Parser&, parent_indent: i64) -> i64 {
    let start_line = st.line;
    let start_col = st.col;
    let style_ch = adv(text, st); // '|' or '>'
    let is_folded = style_ch == '>';
    var chomp: i32 = 0; // 0 = clip, -1 = strip, 1 = keep
    var explicit_indent: i64 = 0;
    while st.pos < text.len && text[st.pos] != '\n' && text[st.pos] != '\r' {
        let c = text[st.pos];
        if c == '-' { chomp = -1; let _ = adv(text, st); }
        else if c == '+' { chomp = 1; let _ = adv(text, st); }
        else if c >= '1' && c <= '9' { explicit_indent = c - '0'; let _ = adv(text, st); }
        else if c == ' ' || c == '\t' { let _ = adv(text, st); }
        else if c == '#' { skip_to_eol(text, st); break; }
        else { return set_err(p, st, "invalid block scalar header"); }
    }
    if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
    if st.pos < text.len && text[st.pos] == '\n' { let _ = adv(text, st); }

    var content_indent: i64 = -1;
    if explicit_indent > 0 {
        content_indent = (if parent_indent < 0 { 0 } else { parent_indent }) + explicit_indent;
    }

    let mark = st.scratch.len;
    var trailing_nls: i64 = 0;
    var has_content = false;
    var prev_was_more_indented = false;

    while st.pos < text.len {
        let line_start = st.pos;
        var sp: i64 = 0;
        while st.pos < text.len && text[st.pos] == ' ' {
            sp += 1;
            let _ = adv(text, st);
        }
        // Check empty line
        if st.pos >= text.len || text[st.pos] == '\n' || text[st.pos] == '\r' {
            var extra_sp: i64 = 0;
            if content_indent >= 0 && sp > content_indent { extra_sp = sp - content_indent; }
            if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
            if st.pos < text.len && text[st.pos] == '\n' { let _ = adv(text, st); }
            if extra_sp > 0 {
                for k in trailing_nls { st.scratch.push('\n'); }
                trailing_nls = 0;
                for k in extra_sp { st.scratch.push(' '); }
                trailing_nls = 1;
                has_content = true;
            } else {
                trailing_nls += 1;
            }
            continue;
        }
        // Non-empty line
        if content_indent < 0 {
            if sp <= parent_indent {
                // Rewind to line_start
                st.pos = line_start;
                st.col = 1;
                break;
            }
            content_indent = sp;
        }
        if sp < content_indent {
            st.pos = line_start;
            st.col = 1;
            break;
        }
        let extra = sp - content_indent;
        let more_indented = extra > 0;
        if has_content {
            if !is_folded {
                for k in trailing_nls { st.scratch.push('\n'); }
            } else {
                if more_indented || prev_was_more_indented {
                    for k in trailing_nls { st.scratch.push('\n'); }
                } else if trailing_nls == 1 {
                    st.scratch.push(' ');
                } else if trailing_nls > 1 {
                    for k in trailing_nls - 1 { st.scratch.push('\n'); }
                }
            }
        } else {
            for k in trailing_nls { st.scratch.push('\n'); }
        }
        trailing_nls = 0;
        for k in extra { st.scratch.push(' '); }
        while st.pos < text.len && text[st.pos] != '\n' && text[st.pos] != '\r' {
            st.scratch.push(adv(text, st));
        }
        has_content = true;
        prev_was_more_indented = more_indented;
        if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
        if st.pos < text.len && text[st.pos] == '\n' {
            let _ = adv(text, st);
            trailing_nls = 1;
        } else {
            trailing_nls = 0;
        }
    }

    if has_content {
        if chomp == 0 {
            if trailing_nls > 0 { st.scratch.push('\n'); }
        } else if chomp == 1 {
            for k in trailing_nls { st.scratch.push('\n'); }
        }
    } else if chomp == 1 {
        for k in trailing_nls { st.scratch.push('\n'); }
    }

    let sp = val::intern(p, st.scratch[mark..]);
    st.scratch.resize(mark);
    let id = val::new_str_span(p, sp, if is_folded { val::STYLE_FOLDED } else { val::STYLE_LITERAL });
    val::set_pos(p, id, start_line, start_col);
    return id;
}

fn find_anchor(p: const val::Pool&, st: const Parser&, name: const u8[:]) -> i64 {
    var i = st.anchors.len - 1;
    while i >= 0 {
        if val::sget(p, st.anchors[i].name) == name { return i; }
        i -= 1;
    }
    return -1;
}

fn parse_ident_token(text: const u8[:], st: Parser&) -> const u8[:] {
    let start = st.pos;
    while st.pos < text.len && !is_ws(text[st.pos]) && !is_flow_indicator(text[st.pos]) {
        let _ = adv(text, st);
    }
    return text[start..st.pos];
}

// Parse plain scalar (possibly multi-line in block context, or up to flow delimiters in flow context).
fn parse_plain_scalar(p: val::Pool&, text: const u8[:], st: Parser&, min_indent: i64, in_flow: bool, tag: const u8[:]) -> i64 {
    let start_line = st.line;
    let start_col = st.col;
    let mark = st.scratch.len;

    if in_flow {
        while st.pos < text.len {
            let c = text[st.pos];
            if c == ',' || c == ']' || c == '}' { break; }
            if c == ':' && (st.pos + 1 >= text.len || is_ws(text[st.pos + 1]) || is_flow_indicator(text[st.pos + 1])) {
                break;
            }
            if c == '#' && st.pos > 0 && is_ws(text[st.pos - 1]) {
                skip_to_eol(text, st);
                break;
            }
            if c == '\r' { let _ = adv(text, st); continue; }
            if c == '\n' {
                let _ = adv(text, st);
                // Trim trailing spaces before newline
                while st.scratch.len > mark && (st.scratch[st.scratch.len - 1] == ' ' || st.scratch[st.scratch.len - 1] == '\t') {
                    st.scratch.pop();
                }
                var blanks = 0;
                loop {
                    skip_spaces_inline(text, st);
                    if st.pos < text.len && text[st.pos] == '\r' { let _ = adv(text, st); }
                    if st.pos < text.len && text[st.pos] == '\n' { let _ = adv(text, st); blanks += 1; }
                    else { break; }
                }
                if st.pos < text.len && (text[st.pos] == ',' || text[st.pos] == ']' || text[st.pos] == '}') { break; }
                if blanks == 0 { st.scratch.push(' '); }
                else { for b in blanks { st.scratch.push('\n'); } }
                continue;
            }
            st.scratch.push(adv(text, st));
        }
    } else {
        // First line
        while st.pos < text.len && text[st.pos] != '\n' && text[st.pos] != '\r' {
            let c = text[st.pos];
            if c == '#' && st.pos > 0 && (text[st.pos - 1] == ' ' || text[st.pos - 1] == '\t') {
                skip_to_eol(text, st);
                break;
            }
            st.scratch.push(adv(text, st));
        }
        while st.scratch.len > mark && (st.scratch[st.scratch.len - 1] == ' ' || st.scratch[st.scratch.len - 1] == '\t') {
            st.scratch.pop();
        }
        // Check for continuation lines indented strictly past min_indent
        loop {
            let save_pos = st.pos;
            let save_line = st.line;
            let save_col = st.col;
            var blanks = 0;
            while st.pos < text.len {
                if text[st.pos] == '\r' { let _ = adv(text, st); continue; }
                if text[st.pos] == '\n' { let _ = adv(text, st); blanks += 1; }
                else { break; }
                // Check if next line is blank or comment
                let ls = st.pos;
                var sp: i64 = 0;
                while st.pos < text.len && text[st.pos] == ' ' { sp += 1; let _ = adv(text, st); }
                if st.pos >= text.len || text[st.pos] == '\n' || text[st.pos] == '\r' {
                    continue;
                }
                if text[st.pos] == '#' {
                    // Comment terminates multi-line plain scalar
                    st.pos = save_pos; st.line = save_line; st.col = save_col;
                    blanks = -1;
                    break;
                }
                // Check document marker
                if sp == 0 && st.pos + 3 <= text.len &&
                   (text[st.pos..st.pos + 3] == "---" || text[st.pos..st.pos + 3] == "...") &&
                   (st.pos + 3 == text.len || is_ws(text[st.pos + 3])) {
                    st.pos = save_pos; st.line = save_line; st.col = save_col;
                    blanks = -1;
                    break;
                }
                // Continuation must be more indented than min_indent and not a new mapping key or seq item
                if sp <= min_indent || find_block_mapping_colon(text, st.pos) >= 0 ||
                   (text[st.pos] == '-' && (st.pos + 1 >= text.len || is_ws(text[st.pos + 1]))) {
                    st.pos = save_pos; st.line = save_line; st.col = save_col;
                    blanks = -1;
                    break;
                }
                let _ = ls;
                break;
            }
            if blanks <= 0 || st.pos >= text.len {
                if blanks >= 0 {
                    st.pos = save_pos; st.line = save_line; st.col = save_col;
                }
                break;
            }
            if blanks == 1 {
                st.scratch.push(' ');
            } else {
                for b in blanks - 1 { st.scratch.push('\n'); }
            }
            while st.pos < text.len && text[st.pos] != '\n' && text[st.pos] != '\r' {
                let c = text[st.pos];
                if c == '#' && st.pos > 0 && (text[st.pos - 1] == ' ' || text[st.pos - 1] == '\t') {
                    skip_to_eol(text, st);
                    break;
                }
                st.scratch.push(adv(text, st));
            }
            while st.scratch.len > mark && (st.scratch[st.scratch.len - 1] == ' ' || st.scratch[st.scratch.len - 1] == '\t') {
                st.scratch.pop();
            }
        }
    }

    while st.scratch.len > mark && (st.scratch[st.scratch.len - 1] == ' ' || st.scratch[st.scratch.len - 1] == '\t') {
        st.scratch.pop();
    }
    let id = make_plain_scalar(p, st.scratch[mark..], tag, start_line, start_col);
    st.scratch.resize(mark);
    return id;
}

// Merge keys helper: merges obj src into obj dst without overwriting existing keys in dst.
fn merge_obj_into(p: val::Pool&, dst: i64, src: i64) {
    if src < 0 || p.vals[src].kind != val::KIND_OBJ { return; }
    var cur = p.vals[src].first;
    while cur >= 0 {
        let ksp = p.entries[cur].key;
        let vid = p.entries[cur].val;
        let nxt = p.entries[cur].next;
        // Check if dst already has this key
        var found = false;
        var dc = p.vals[dst].first;
        while dc >= 0 {
            let dk = p.entries[dc].key;
            if dk.len == ksp.len && p.buf[dk.off..dk.off + dk.len] == p.buf[ksp.off..ksp.off + ksp.len] {
                found = true;
                break;
            }
            dc = p.entries[dc].next;
        }
        if !found {
            let cv = val::clone(p, vid);
            val::obj_set_span(p, dst, ksp, cv);
        }
        cur = nxt;
    }
}

fn apply_merge_value(p: val::Pool&, st: Parser&, dst: i64, mval: i64) -> bool {
    if mval < 0 { return false; }
    if p.vals[mval].kind == val::KIND_OBJ {
        merge_obj_into(p, dst, mval);
        return true;
    }
    if p.vals[mval].kind == val::KIND_ARR {
        var cur = p.vals[mval].first;
        while cur >= 0 {
            let elem = p.entries[cur].val;
            let nxt = p.entries[cur].next;
            if elem < 0 || p.vals[elem].kind != val::KIND_OBJ {
                let _ = set_err(p, st, "merge key sequence element must be mapping");
                return false;
            }
            merge_obj_into(p, dst, elem);
            cur = nxt;
        }
        return true;
    }
    let _ = set_err(p, st, "merge key value must be mapping or sequence of mappings");
    return false;
}

// Forward declarations via recursive cycle: parse_node -> parse_flow_seq/map/block_seq/block_map -> parse_node.
recursive fn parse_flow(p: val::Pool&, text: const u8[:], st: Parser&) -> i64 {
    skip_flow_ws(text, st);
    if st.pos >= text.len { return set_err(p, st, "unexpected EOF in flow value"); }
    let start_line = st.line;
    let start_col = st.col;

    // Optional anchor / tag
    var anchor_idx: i64 = -1;
    var tag_off: i64 = 0;
    var tag_len: i64 = 0;
    loop {
        if st.pos < text.len && text[st.pos] == '&' {
            let _ = adv(text, st);
            let aname = parse_ident_token(text, st);
            if aname.len == 0 { return set_err(p, st, "empty anchor name"); }
            anchor_idx = st.anchors.len;
            st.anchors.push(Anchor { name: val::intern(p, aname), val_id: -1, active: true });
            skip_flow_ws(text, st);
            continue;
        }
        if st.pos < text.len && text[st.pos] == '!' {
            let ttok = parse_ident_token(text, st);
            let tsp = val::intern(p, ttok);
            tag_off = tsp.off;
            tag_len = tsp.len;
            skip_flow_ws(text, st);
            continue;
        }
        break;
    }

    if st.pos >= text.len { return set_err(p, st, "unexpected EOF after anchor/tag"); }
    let c = text[st.pos];
    var res: i64 = -1;

    if c == '*' {
        let _ = adv(text, st);
        let aname = parse_ident_token(text, st);
        let ai = find_anchor(p, st, aname);
        if ai < 0 { return set_err(p, st, "unknown yaml alias"); }
        if st.anchors[ai].active || st.anchors[ai].val_id < 0 {
            return set_err(p, st, "recursive yaml alias");
        }
        res = val::clone(p, st.anchors[ai].val_id);
        val::set_pos(p, res, start_line, start_col);
    } else if c == '[' {
        let _ = adv(text, st);
        let arr = val::new_arr(p);
        val::set_pos(p, arr, start_line, start_col);
        skip_flow_ws(text, st);
        while st.pos < text.len && text[st.pos] != ']' {
            let item = parse_flow(p, text, st);
            if item < 0 { return -1; }
            val::arr_push(p, arr, item);
            skip_flow_ws(text, st);
            if st.pos < text.len && text[st.pos] == ',' {
                let _ = adv(text, st);
                skip_flow_ws(text, st);
            } else if st.pos < text.len && text[st.pos] != ']' {
                return set_err(p, st, "expected ',' or ']' in flow sequence");
            }
        }
        if st.pos >= text.len || text[st.pos] != ']' {
            return set_err(p, st, "unterminated flow sequence");
        }
        let _ = adv(text, st);
        res = arr;
    } else if c == '{' {
        let _ = adv(text, st);
        let obj = val::new_obj(p);
        val::set_pos(p, obj, start_line, start_col);
        skip_flow_ws(text, st);
        while st.pos < text.len && text[st.pos] != '}' {
            var ksp = val::Str { .. };
            var is_merge = false;
            if text[st.pos] == '"' {
                let sp, ok = parse_double_quoted_span(p, text, st);
                if !ok { return -1; }
                ksp = sp;
            } else if text[st.pos] == '\'' {
                let sp, ok = parse_single_quoted_span(p, text, st);
                if !ok { return -1; }
                ksp = sp;
            } else {
                let ks = st.pos;
                while st.pos < text.len {
                    let ch = text[st.pos];
                    if ch == ',' || ch == '}' || ch == '\n' || ch == '\r' { break; }
                    if ch == ':' && (st.pos + 1 >= text.len || is_ws(text[st.pos + 1]) || is_flow_indicator(text[st.pos + 1])) {
                        break;
                    }
                    let _ = adv(text, st);
                }
                let rawk = trim(text[ks..st.pos]);
                if rawk == "<<" { is_merge = true; }
                ksp = val::intern(p, rawk);
            }
            skip_flow_ws(text, st);
            var vid: i64 = -1;
            if st.pos < text.len && text[st.pos] == ':' {
                let _ = adv(text, st);
                skip_flow_ws(text, st);
                if st.pos < text.len && (text[st.pos] == ',' || text[st.pos] == '}') {
                    vid = val::new_null(p);
                } else {
                    vid = parse_flow(p, text, st);
                    if vid < 0 { return -1; }
                }
            } else {
                vid = val::new_null(p);
            }
            if is_merge {
                if !apply_merge_value(p, st, obj, vid) { return -1; }
            } else {
                val::obj_set_span(p, obj, ksp, vid);
            }
            skip_flow_ws(text, st);
            if st.pos < text.len && text[st.pos] == ',' {
                let _ = adv(text, st);
                skip_flow_ws(text, st);
            } else if st.pos < text.len && text[st.pos] != '}' {
                return set_err(p, st, "expected ',' or '}' in flow mapping");
            }
        }
        if st.pos >= text.len || text[st.pos] != '}' {
            return set_err(p, st, "unterminated flow mapping");
        }
        let _ = adv(text, st);
        res = obj;
    } else if c == '"' {
        let sp, ok = parse_double_quoted_span(p, text, st);
        if !ok { return -1; }
        res = val::new_str_span(p, sp, val::STYLE_DOUBLE);
        val::set_pos(p, res, start_line, start_col);
    } else if c == '\'' {
        let sp, ok = parse_single_quoted_span(p, text, st);
        if !ok { return -1; }
        res = val::new_str_span(p, sp, val::STYLE_SINGLE);
        val::set_pos(p, res, start_line, start_col);
    } else {
        let tag_s = if tag_len > 0 { p.buf[tag_off..tag_off + tag_len] } else { "" };
        res = parse_plain_scalar(p, text, st, -1, true, tag_s);
    }

    if anchor_idx >= 0 {
        st.anchors[anchor_idx].val_id = res;
        st.anchors[anchor_idx].active = false;
    }
    return res;
}

recursive fn parse_block(p: val::Pool&, text: const u8[:], st: Parser&, min_indent: i64, allow_same_seq: bool) -> i64 {
    let indent = skip_trivia(text, st);
    if indent < 0 { return val::new_null(p); }
    let is_seq = text[st.pos] == '-' && (st.pos + 1 >= text.len || is_ws(text[st.pos + 1]));
    if indent < min_indent || (indent == min_indent && !(allow_same_seq && is_seq)) {
        return val::new_null(p);
    }
    let start_line = st.line;
    let start_col = st.col;

    // Sequence at `indent`
    if is_seq {
        let arr = val::new_arr(p);
        val::set_pos(p, arr, start_line, start_col);
        loop {
            let cur_ind = skip_trivia(text, st);
            if cur_ind != indent { break; }
            if !(text[st.pos] == '-' && (st.pos + 1 >= text.len || is_ws(text[st.pos + 1]))) {
                break;
            }
            let _ = adv(text, st); // '-'
            // Skip spaces on same line after '-'
            var sp_after: i64 = 0;
            while st.pos < text.len && (text[st.pos] == ' ' || text[st.pos] == '\t') {
                sp_after += 1;
                let _ = adv(text, st);
            }
            var item: i64 = -1;
            if st.pos >= text.len || text[st.pos] == '\n' || text[st.pos] == '\r' || text[st.pos] == '#' {
                if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
                item = parse_block(p, text, st, indent, false);
            } else {
                // Inline item at column (st.col - 1); may itself be a compact mapping or nested sequence!
                let item_col = (st.col - 1) as i64;
                item = parse_value_at(p, text, st, item_col, indent);
            }
            if item < 0 { return -1; }
            val::arr_push(p, arr, item);
        }
        return arr;
    }

    // Mapping at `indent`
    if find_block_mapping_colon(text, st.pos) >= 0 {
        return parse_block_map(p, text, st, indent);
    }

    // Otherwise single value (anchor/tag/quoted/flow/block scalar/plain scalar)
    return parse_value_at(p, text, st, indent, min_indent);
}

recursive fn parse_block_map(p: val::Pool&, text: const u8[:], st: Parser&, map_indent: i64) -> i64 {
    let obj = val::new_obj(p);
    val::set_pos(p, obj, st.line, st.col);
    // Defer merge applications until all explicit keys in this mapping are parsed?
    // Actually in YAML, explicit keys always override merged keys regardless of order;
    // wait: if `<<: *a` comes BEFORE explicit key `k: 1`, `obj_set_span` overwrites `k`!
    // And if `<<: *a` comes AFTER explicit key `k: 1`, `merge_obj_into` skips existing keys!
    // So applying `<<` immediately works in BOTH orders!!
    loop {
        let cur_ind = skip_trivia(text, st);
        if cur_ind != map_indent { break; }
        let colon = find_block_mapping_colon(text, st.pos);
        if colon < 0 { break; }

        var ksp = val::Str { .. };
        var is_merge = false;
        if text[st.pos] == '"' {
            let sp, ok = parse_double_quoted_span(p, text, st);
            if !ok { return -1; }
            ksp = sp;
            skip_spaces_inline(text, st);
        } else if text[st.pos] == '\'' {
            let sp, ok = parse_single_quoted_span(p, text, st);
            if !ok { return -1; }
            ksp = sp;
            skip_spaces_inline(text, st);
        } else {
            let rawk = trim(text[st.pos..colon]);
            if rawk == "<<" { is_merge = true; }
            ksp = val::intern(p, rawk);
            while st.pos < colon { let _ = adv(text, st); }
        }
        if st.pos >= text.len || text[st.pos] != ':' {
            return set_err(p, st, "expected ':' in mapping");
        }
        let _ = adv(text, st); // ':'
        skip_spaces_inline(text, st);

        var vid: i64 = -1;
        if st.pos >= text.len || text[st.pos] == '\n' || text[st.pos] == '\r' || text[st.pos] == '#' {
            if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
            // Value on next indented line (sequence allowed at same indent!)
            vid = parse_block(p, text, st, map_indent, true);
        } else {
            let val_col = (st.col - 1) as i64;
            vid = parse_value_at(p, text, st, val_col, map_indent);
        }
        if vid < 0 { return -1; }
        if is_merge {
            if !apply_merge_value(p, st, obj, vid) { return -1; }
        } else {
            val::obj_set_span(p, obj, ksp, vid);
        }
    }
    return obj;
}

recursive fn parse_value_at(p: val::Pool&, text: const u8[:], st: Parser&, cur_col: i64, parent_indent: i64) -> i64 {
    let start_line = st.line;
    let start_col = st.col;

    // Optional anchor &name and/or tag !!type
    var anchor_idx: i64 = -1;
    var tag_off: i64 = 0;
    var tag_len: i64 = 0;
    loop {
        if st.pos < text.len && text[st.pos] == '&' {
            let _ = adv(text, st);
            let aname = parse_ident_token(text, st);
            if aname.len == 0 { return set_err(p, st, "empty anchor name"); }
            anchor_idx = st.anchors.len;
            st.anchors.push(Anchor { name: val::intern(p, aname), val_id: -1, active: true });
            skip_spaces_inline(text, st);
            continue;
        }
        if st.pos < text.len && text[st.pos] == '!' {
            let ttok = parse_ident_token(text, st);
            let tsp = val::intern(p, ttok);
            tag_off = tsp.off;
            tag_len = tsp.len;
            skip_spaces_inline(text, st);
            continue;
        }
        break;
    }

    var res: i64 = -1;

    // After anchor/tag, value might be on the next line (e.g. `a: &a\n  val: x`)!
    if st.pos >= text.len || text[st.pos] == '\n' || text[st.pos] == '\r' || text[st.pos] == '#' {
        if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
        res = parse_block(p, text, st, parent_indent, true);
    } else {
        let c = text[st.pos];
        if c == '*' {
            let _ = adv(text, st);
            let aname = parse_ident_token(text, st);
            let ai = find_anchor(p, st, aname);
            if ai < 0 { return set_err(p, st, "unknown yaml alias"); }
            if st.anchors[ai].active || st.anchors[ai].val_id < 0 {
                return set_err(p, st, "recursive yaml alias");
            }
            res = val::clone(p, st.anchors[ai].val_id);
            val::set_pos(p, res, start_line, start_col);
            skip_spaces_inline(text, st);
            if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
        } else if c == '|' || c == '>' {
            res = parse_block_scalar(p, text, st, parent_indent);
        } else if c == '[' || c == '{' {
            res = parse_flow(p, text, st);
            skip_spaces_inline(text, st);
            if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
        } else if c == '-' && (st.pos + 1 >= text.len || is_ws(text[st.pos + 1])) {
            // Nested compact block sequence (e.g., `- - a`)
            let seq_col = (st.col - 1) as i64;
            res = parse_block(p, text, st, seq_col, true);
        } else if find_block_mapping_colon(text, st.pos) >= 0 {
            // Compact mapping inside sequence item (e.g., `- name: foo\n  run: bar`)
            let map_col = (st.col - 1) as i64;
            res = parse_block_map(p, text, st, map_col);
        } else if c == '"' {
            let sp, ok = parse_double_quoted_span(p, text, st);
            if !ok { return -1; }
            res = val::new_str_span(p, sp, val::STYLE_DOUBLE);
            val::set_pos(p, res, start_line, start_col);
            skip_spaces_inline(text, st);
            if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
        } else if c == '\'' {
            let sp, ok = parse_single_quoted_span(p, text, st);
            if !ok { return -1; }
            res = val::new_str_span(p, sp, val::STYLE_SINGLE);
            val::set_pos(p, res, start_line, start_col);
            skip_spaces_inline(text, st);
            if st.pos < text.len && text[st.pos] == '#' { skip_to_eol(text, st); }
        } else {
            let tag_s = if tag_len > 0 { p.buf[tag_off..tag_off + tag_len] } else { "" };
            let _ = cur_col;
            res = parse_plain_scalar(p, text, st, parent_indent, false, tag_s);
        }
    }

    if res < 0 { return -1; }
    if anchor_idx >= 0 {
        st.anchors[anchor_idx].val_id = res;
        st.anchors[anchor_idx].active = false;
    }
    return res;
}

fn parse(p: val::Pool&, raw_text: const u8[:]) -> i64, u8[>..] {
    var text = raw_text;
    // Strip UTF-8 BOM if present
    if text.len >= 3 && text[0] == 0xEF && text[1] == 0xBB && text[2] == 0xBF {
        text = text[3..];
    }
    var st = Parser { .. };
    let ind = skip_trivia(text, st);
    if ind < 0 {
        return -1, str("EOF");
    }
    let root_id = parse_block(p, text, st, -1, true);
    if st.has_err || root_id < 0 {
        return -1, str("yaml line ", st.err_line, " col ", st.err_col, ": ", val::sget(p, st.err_msg));
    }
    return root_id, str("");
}
