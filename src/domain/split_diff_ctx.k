// Domain Layer (ZERO I/O): JetBrains-Grade Side-by-Side Split Diff Alignment,
// Word-Level Inline Diff, Compact Hierarchical File Tree with Tri-State Checkboxes,
// Lightweight Syntax Highlighter, and Diff Overview Minimap Geometry.

namespace split_diff_ctx;

import std;
import kboot_ddd;

const HUNK_INSERT: i32 = 1;
const HUNK_MODIFY: i32 = 2;
const HUNK_DELETE: i32 = 3;

const LINE_CTX: i32 = 0;
const LINE_INSERT: i32 = 1;
const LINE_MODIFY: i32 = 2;
const LINE_DELETE: i32 = 3;

const CHECK_NONE: i32 = 0;
const CHECK_PARTIAL: i32 = 1;
const CHECK_ALL: i32 = 2;

const TREE_GROUP: i32 = 0;
const TREE_DIR: i32 = 1;
const TREE_FILE: i32 = 2;

const TOK_KEYWORD: i32 = 1;
const TOK_TYPE: i32 = 2;
const TOK_STRING: i32 = 3;
const TOK_NUMBER: i32 = 4;
const TOK_COMMENT: i32 = 5;

struct DiffSideLine {
    line_no: i32 = 0,
    kind: i32 = 0,          // LINE_CTX / LINE_INSERT / LINE_MODIFY / LINE_DELETE
    hunk_idx: i32 = -1,
    inline_start: i32 = 0,
    inline_end: i32 = 0,
    has_insert_below: bool = false,
    has_delete_below: bool = false,
    text: u8[..255] = "",
}

struct SplitHunk {
    kind: i32 = 0,          // HUNK_INSERT / HUNK_MODIFY / HUNK_DELETE
    left_start: i32 = 0,    // row index in left_lines (inclusive)
    left_end: i32 = 0,      // row index in left_lines (exclusive)
    right_start: i32 = 0,   // row index in right_lines (inclusive)
    right_end: i32 = 0,     // row index in right_lines (exclusive)
    old_start: i32 = 1,
    old_count: i32 = 0,
    new_start: i32 = 1,
    new_count: i32 = 0,
    staged: bool = false,
    patch: u8[..2047] = "",
}

struct FileTreeNode {
    kind: i32 = 0,          // TREE_GROUP / TREE_DIR / TREE_FILE
    depth: i32 = 0,
    check_state: i32 = 0,   // CHECK_NONE / CHECK_PARTIAL / CHECK_ALL
    collapsed: bool = false,
    file_idx: i32 = -1,
    file_count: i32 = 0,
    added: i32 = 0,
    deleted: i32 = 0,
    group_id: i32 = 0,      // 0 = tracked changes, 1 = untracked
    label: u8[..95] = "",
    full_path: u8[..127] = "",
    ext_badge: u8[..7] = "",
    status_code: u8[..3] = "",
}

struct FileEntryInput {
    path: u8[..127] = "",
    bucket: i32 = 4,        // 1=untracked, 3=staged, 4=unstaged, 5=both
    added: i32 = 0,
    deleted: i32 = 0,
    status_code: u8[..3] = "M",
}

struct SyntaxSpan {
    start: i32 = 0,
    end: i32 = 0,
    tok_kind: i32 = 0,
}

// --- Formally Verified Pure Domain Policies (Native K Builtin SMT) ---

fn combine_tri_state(staged_count: i32, total_count: i32) -> i32
    requires non_neg: staged_count >= 0 && total_count >= 0
    requires bounded: staged_count <= total_count
    ensures valid_range: result >= 0 && result <= 2
    ensures none_when_zero: !(staged_count == 0) || result == 0
    ensures all_when_full: !(total_count > 0 && staged_count == total_count) || result == 2
    ensures partial_when_mixed: !(staged_count > 0 && staged_count < total_count) || result == 1
{
    if staged_count == 0 { return CHECK_NONE; }
    if staged_count == total_count { return CHECK_ALL; }
    return CHECK_PARTIAL;
}

fn classify_hunk_kind(old_cnt: i32, new_cnt: i32) -> i32
    requires non_neg: old_cnt >= 0 && new_cnt >= 0
    requires non_empty: old_cnt > 0 || new_cnt > 0
    ensures valid: result >= 1 && result <= 3
    ensures insert_rule: !(old_cnt == 0 && new_cnt > 0) || result == 1
    ensures delete_rule: !(old_cnt > 0 && new_cnt == 0) || result == 3
    ensures modify_rule: !(old_cnt > 0 && new_cnt > 0) || result == 2
{
    if old_cnt == 0 { return HUNK_INSERT; }
    if new_cnt == 0 { return HUNK_DELETE; }
    return HUNK_MODIFY;
}

fn clamp_inline_offset(pos: i32, line_len: i32) -> i32
    requires non_neg_len: line_len >= 0 && line_len <= 1048576
    ensures lower: result >= 0
    ensures upper: result <= line_len
{
    if pos < 0 { return 0; }
    if pos > line_len { return line_len; }
    return pos;
}

fn inline_span_valid(start: i32, end: i32, line_len: i32) -> bool
    requires non_neg_len: line_len >= 0
    ensures exact: result == (start >= 0 && start <= end && end <= line_len)
{
    return start >= 0 && start <= end && end <= line_len;
}

fn bezier_strip_count(req: i32) -> i32
    ensures lower: result >= 4
    ensures upper: result <= 16
    ensures preserves: !(req >= 4 && req <= 16) || result == req
{
    if req < 4 { return 4; }
    if req > 16 { return 16; }
    return req;
}

fn minimap_clamp_y(y: i32, bar_h: i32) -> i32
    requires pos_bar: bar_h >= 0 && bar_h <= 16384
    ensures lower: result >= 0
    ensures upper: result <= bar_h
{
    if y < 0 { return 0; }
    if y > bar_h { return bar_h; }
    return y;
}

fn minimap_clamp_h(raw_h: i32, bar_h: i32) -> i32
    requires valid_bar: bar_h >= 4 && bar_h <= 16384
    ensures min_visible: result >= 4
    ensures fits_bar: result <= bar_h
{
    if raw_h < 4 { return 4; }
    if raw_h > bar_h { return bar_h; }
    return raw_h;
}

fn middle_truncate_prefix_len(max_chars: i32) -> i32
    requires valid_max: max_chars >= 7 && max_chars <= 256
    ensures positive: result >= 2
    ensures leaves_room: result + 5 <= max_chars
{
    return (max_chars - 3) / 2;
}

fn left_truncate_start(text_len: i32, max_chars: i32) -> i32
    requires valid_len: text_len >= 0 && text_len <= 1048576
    requires valid_max: max_chars >= 5 && max_chars <= 256
    ensures lower: result >= 0
    ensures upper: result <= text_len
    ensures fits_when_short: !(text_len <= max_chars) || result == 0
{
    if text_len <= max_chars { return 0; }
    let keep = max_chars - 3;
    return text_len - keep;
}

// --- Middle & Left Ellipsis + File Type Badge Helpers ---

fn middle_truncate(s: const u8[:], max_chars: i32, out: u8[>..]&) {
    out.clear();
    if max_chars < 7 || (s.len as! i32) <= max_chars {
        out.append(s);
        return;
    }
    let pfx = middle_truncate_prefix_len(max_chars) as i64;
    let sfx = (max_chars as i64) - 3 - pfx;
    out.append(s[..pfx]);
    out.append("...");
    out.append(s[s.len - sfx..]);
}

fn left_truncate(s: const u8[:], max_chars: i32, out: u8[>..]&) {
    out.clear();
    let slen = s.len as! i32;
    if max_chars < 5 || slen <= max_chars {
        out.append(s);
        return;
    }
    var st = left_truncate_start(slen, max_chars) as i64;
    while st < s.len && (s[st] & 0xc0) == 0x80 { st += 1; }
    out.append("...");
    out.append(s[st..]);
}

fn file_ext_badge(path: const u8[:]) -> const u8[:] {
    let dot = rfind(path, ".");
    if dot < 0 || dot + 1 >= path.len { return "F"; }
    let ext = path[dot + 1..];
    if ext == "k" || ext == "kt" || ext == "kts" { return "K"; }
    if ext == "ts" || ext == "tsx" { return "TS"; }
    if ext == "js" || ext == "mjs" { return "JS"; }
    if ext == "xml" || ext == "html" || ext == "svg" { return "<>"; }
    if ext == "json" || ext == "kcl" { return "{}"; }
    if ext == "yml" || ext == "yaml" { return "YM"; }
    if ext == "rs" { return "RS"; }
    if ext == "py" { return "PY"; }
    if ext == "sh" { return "SH"; }
    if ext == "md" { return "MD"; }
    if ext == "tla" || ext == "cfg" { return "TL"; }
    if ext == "c" || ext == "h" { return "C"; }
    return "F";
}

// --- Word-Level Inline Diff Between Two Modified Lines ---

fn is_ident_byte(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
}

fn leading_ws_len(s: const u8[:]) -> i64 {
    var i: i64 = 0;
    while i < s.len && (s[i] == ' ' || s[i] == '\t') { i += 1; }
    return i;
}

fn compute_inline_diff(a: const u8[:], b: const u8[:],
                       a_start: i32&, a_end: i32&, b_start: i32&, b_end: i32&) {
    let la = leading_ws_len(a);
    let lb = leading_ws_len(b);
    let ta = a[la..];
    let tb = b[lb..];
    if ta.len == 0 && tb.len == 0 {
        a_start = 0; a_end = 0; b_start = 0; b_end = 0;
        return;
    }

    var pre: i64 = 0;
    let min_len = if ta.len < tb.len { ta.len } else { tb.len };
    while pre < min_len && ta[pre] == tb[pre] { pre += 1; }
    // Snap prefix back to word start if we split mid-identifier
    while pre > 0 && pre < min_len && is_ident_byte(ta[pre - 1]) && (is_ident_byte(ta[pre]) || is_ident_byte(tb[pre])) {
        pre -= 1;
    }

    var suf: i64 = 0;
    let max_suf = min_len - pre;
    while suf < max_suf && ta[ta.len - 1 - suf] == tb[tb.len - 1 - suf] { suf += 1; }
    while suf > 0 && suf < max_suf && is_ident_byte(ta[ta.len - suf]) &&
          (is_ident_byte(ta[ta.len - 1 - suf]) || is_ident_byte(tb[tb.len - 1 - suf])) {
        suf -= 1;
    }

    var a0 = la + pre;
    var a1 = la + ta.len - suf;
    var b0 = lb + pre;
    var b1 = lb + tb.len - suf;
    while a0 < a1 && (a[a0] == ' ' || a[a0] == '\t') { a0 += 1; }
    while a1 > a0 && (a[a1 - 1] == ' ' || a[a1 - 1] == '\t') { a1 -= 1; }
    while b0 < b1 && (b[b0] == ' ' || b[b0] == '\t') { b0 += 1; }
    while b1 > b0 && (b[b1 - 1] == ' ' || b[b1 - 1] == '\t') { b1 -= 1; }

    let al = a.len as! i32;
    let bl = b.len as! i32;
    a_start = clamp_inline_offset(a0 as! i32, al);
    a_end = clamp_inline_offset(a1 as! i32, al);
    if a_end < a_start { a_end = a_start; }
    b_start = clamp_inline_offset(b0 as! i32, bl);
    b_end = clamp_inline_offset(b1 as! i32, bl);
    if b_end < b_start { b_end = b_start; }
}

fn line_similarity_pct(a: const u8[:], b: const u8[:]) -> i32 {
    let ta = a[leading_ws_len(a)..];
    let tb = b[leading_ws_len(b)..];
    if ta.len == 0 && tb.len == 0 { return 100; }
    if ta.len == 0 || tb.len == 0 { return 0; }
    if ta == tb { return 100; }
    let min_l = if ta.len < tb.len { ta.len } else { tb.len };
    let max_l = if ta.len > tb.len { ta.len } else { tb.len };
    var pre: i64 = 0;
    while pre < min_l && ta[pre] == tb[pre] { pre += 1; }
    var suf: i64 = 0;
    while suf < (min_l - pre) && ta[ta.len - 1 - suf] == tb[tb.len - 1 - suf] { suf += 1; }
    var shared = pre + suf;
    // Bonus if the trimmed shorter line appears inside the longer line
    if min_l >= 4 && (find(tb, ta) >= 0 || find(ta, tb) >= 0) {
        if min_l > shared { shared = min_l; }
    }
    return ((shared * 100) / max_l) as! i32;
}

// --- Unified Diff -> JetBrains Side-by-Side Split Alignment (ZERO fake spacer rows!) ---

fn parse_hunk_start_num(raw_l: const u8[:], marker: u8) -> i32 {
    let idx = find(raw_l, if marker == '-' { "-" } else { "+" });
    if idx < 0 { return 1; }
    var i = idx + 1;
    var v: i32 = 0;
    while i < raw_l.len && raw_l[i] >= '0' && raw_l[i] <= '9' {
        v = v * 10 + (raw_l[i] - '0');
        i += 1;
    }
    return if v > 0 { v } else { 1 };
}

fn flush_change_block(
    rel_path: const u8[:],
    del_lines: const u8[..255][:], del_nos: const i32[:],
    add_lines: const u8[..255][:], add_nos: const i32[:],
    is_staged_file: bool,
    left_out: DiffSideLine[>..]&,
    right_out: DiffSideLine[>..]&,
    hunks_out: SplitHunk[>..]&,
    hunk_ctx_before: const u8[..255][:],
    hunk_ctx_old_start: i32,
    hunk_ctx_new_start: i32,
) {
    if del_lines.len == 0 && add_lines.len == 0 { return; }
    let hkind = classify_hunk_kind(del_lines.len as! i32, add_lines.len as! i32);
    let hidx = hunks_out.len as! i32;
    let l_start = left_out.len as! i32;
    let r_start = right_out.len as! i32;

    if hkind == HUNK_INSERT {
        if left_out.len > 0 {
            left_out[left_out.len - 1].has_insert_below = true;
        }
        for i in add_lines.len {
            right_out.push(DiffSideLine {
                line_no: add_nos[i],
                kind: LINE_INSERT,
                hunk_idx: hidx,
                inline_start: 0,
                inline_end: 0,
                text: add_lines[i],
                ..
            });
        }
    } else if hkind == HUNK_DELETE {
        if right_out.len > 0 {
            right_out[right_out.len - 1].has_delete_below = true;
        }
        for i in del_lines.len {
            left_out.push(DiffSideLine {
                line_no: del_nos[i],
                kind: LINE_DELETE,
                hunk_idx: hidx,
                inline_start: 0,
                inline_end: 0,
                text: del_lines[i],
                ..
            });
        }
    } else {
        // HUNK_MODIFY: monotonic similarity line-pairing so shifted lines don't smear inline blue highlights
        var pair_r: i32[>..] = [];
        var pair_l: i32[>..] = [];
        for i in del_lines.len { pair_r.push(-1); }
        for j in add_lines.len { pair_l.push(-1); }
        var next_j: i64 = 0;
        for i in del_lines.len {
            var best_j: i64 = -1;
            var best_sc: i32 = 34;
            let lim = if next_j + 8 < add_lines.len { next_j + 8 } else { add_lines.len };
            var j = next_j;
            while j < lim {
                let sc = line_similarity_pct(del_lines[i][..], add_lines[j][..]);
                if sc > best_sc {
                    best_sc = sc;
                    best_j = j;
                    if sc == 100 { break; }
                }
                j += 1;
            }
            if best_j >= 0 {
                pair_r[i] = best_j as! i32;
                pair_l[best_j] = i as! i32;
                next_j = best_j + 1;
            }
        }

        for i in del_lines.len {
            var a0: i32 = 0; var a1: i32 = 0; var b0: i32 = 0; var b1: i32 = 0;
            let pj = pair_r[i];
            if pj >= 0 {
                compute_inline_diff(del_lines[i][..], add_lines[pj][..], a0, a1, b0, b1);
            } else {
                let lead = leading_ws_len(del_lines[i][..]);
                if lead < del_lines[i].len {
                    a0 = lead as! i32;
                    a1 = del_lines[i].len as! i32;
                }
            }
            left_out.push(DiffSideLine {
                line_no: del_nos[i],
                kind: LINE_MODIFY,
                hunk_idx: hidx,
                inline_start: a0,
                inline_end: a1,
                text: del_lines[i],
                ..
            });
        }
        for j in add_lines.len {
            var a0: i32 = 0; var a1: i32 = 0; var b0: i32 = 0; var b1: i32 = 0;
            let pi = pair_l[j];
            if pi >= 0 {
                compute_inline_diff(del_lines[pi][..], add_lines[j][..], a0, a1, b0, b1);
            } else {
                let lead = leading_ws_len(add_lines[j][..]);
                if lead < add_lines[j].len {
                    b0 = lead as! i32;
                    b1 = add_lines[j].len as! i32;
                }
            }
            right_out.push(DiffSideLine {
                line_no: add_nos[j],
                kind: LINE_MODIFY,
                hunk_idx: hidx,
                inline_start: b0,
                inline_end: b1,
                text: add_lines[j],
                ..
            });
        }
    }

    // Build minimal self-contained single-hunk unified patch for per-hunk stage / revert!
    let o_start = if del_nos.len > 0 { del_nos[0] } else { hunk_ctx_old_start };
    let n_start = if add_nos.len > 0 { add_nos[0] } else { hunk_ctx_new_start };
    let ctx_n = hunk_ctx_before.len as! i32;
    let p_old_start = if o_start > ctx_n { o_start - ctx_n } else { 1 };
    let p_new_start = if n_start > ctx_n { n_start - ctx_n } else { 1 };
    let p_old_cnt = ctx_n + (del_lines.len as! i32);
    let p_new_cnt = ctx_n + (add_lines.len as! i32);
    var patch_buf: u8[>..] = [];
    patch_buf.append("--- a/"); patch_buf.append(rel_path); patch_buf.push('\n');
    patch_buf.append("+++ b/"); patch_buf.append(rel_path); patch_buf.push('\n');
    patch_buf.append(str("@@ -", p_old_start, ",", p_old_cnt, " +", p_new_start, ",", p_new_cnt, " @@\n")[..]);
    for ci in hunk_ctx_before.len {
        patch_buf.push(' '); patch_buf.append(hunk_ctx_before[ci][..]); patch_buf.push('\n');
    }
    for di in del_lines.len {
        patch_buf.push('-'); patch_buf.append(del_lines[di][..]); patch_buf.push('\n');
    }
    for ai in add_lines.len {
        patch_buf.push('+'); patch_buf.append(add_lines[ai][..]); patch_buf.push('\n');
    }

    hunks_out.push(SplitHunk {
        kind: hkind,
        left_start: l_start,
        left_end: left_out.len as! i32,
        right_start: r_start,
        right_end: right_out.len as! i32,
        old_start: o_start,
        old_count: del_lines.len as! i32,
        new_start: n_start,
        new_count: add_lines.len as! i32,
        staged: is_staged_file,
        patch: kboot_ddd::clip(patch_buf[..], 2047),
    });
}

fn parse_unified_to_split(
    rel_path: const u8[:],
    unified: const u8[:],
    is_staged_file: bool,
    left_out: DiffSideLine[>..]&,
    right_out: DiffSideLine[>..]&,
    hunks_out: SplitHunk[>..]&,
) {
    left_out.clear();
    right_out.clear();
    hunks_out.clear();
    if unified.len == 0 { return; }

    var del_lines: u8[..255][>..] = [];
    var del_nos: i32[>..] = [];
    var add_lines: u8[..255][>..] = [];
    var add_nos: i32[>..] = [];
    var ctx_tail: u8[..255][>..] = [];

    var pos: i64 = 0;
    var old_ln: i32 = 1;
    var new_ln: i32 = 1;
    var in_hunk = false;

    while pos < unified.len && left_out.len < 400 && right_out.len < 400 {
        let nl = find(unified[pos..], "\n");
        let end = if nl >= 0 { pos + nl } else { unified.len };
        var raw_l = unified[pos..end];
        if raw_l.len > 0 && raw_l[raw_l.len - 1] == '\r' { raw_l = raw_l[..raw_l.len - 1]; }
        pos = end + 1;

        if starts_with(raw_l, "diff --git") || starts_with(raw_l, "index ") ||
           starts_with(raw_l, "--- ") || starts_with(raw_l, "+++ ") ||
           starts_with(raw_l, "new file") || starts_with(raw_l, "deleted file") ||
           starts_with(raw_l, "\\ No newline") {
            continue;
        }
        if starts_with(raw_l, "@@") {
            flush_change_block(rel_path, del_lines[..], del_nos[..], add_lines[..], add_nos[..],
                               is_staged_file, left_out, right_out, hunks_out, ctx_tail[..], old_ln, new_ln);
            del_lines.clear(); del_nos.clear(); add_lines.clear(); add_nos.clear(); ctx_tail.clear();
            old_ln = parse_hunk_start_num(raw_l, '-');
            new_ln = parse_hunk_start_num(raw_l, '+');
            in_hunk = true;
            continue;
        }
        if !in_hunk { continue; }

        if raw_l.len > 0 && raw_l[0] == '-' {
            del_lines.push(kboot_ddd::clip(raw_l[1..], 255));
            del_nos.push(old_ln);
            old_ln += 1;
        } else if raw_l.len > 0 && raw_l[0] == '+' {
            add_lines.push(kboot_ddd::clip(raw_l[1..], 255));
            add_nos.push(new_ln);
            new_ln += 1;
        } else {
            flush_change_block(rel_path, del_lines[..], del_nos[..], add_lines[..], add_nos[..],
                               is_staged_file, left_out, right_out, hunks_out, ctx_tail[..], old_ln, new_ln);
            del_lines.clear(); del_nos.clear(); add_lines.clear(); add_nos.clear();
            let body = if raw_l.len > 0 && raw_l[0] == ' ' { raw_l[1..] } else { raw_l };
            let clipped = kboot_ddd::clip(body, 255);
            left_out.push(DiffSideLine { line_no: old_ln, kind: LINE_CTX, hunk_idx: -1, text: clipped, .. });
            right_out.push(DiffSideLine { line_no: new_ln, kind: LINE_CTX, hunk_idx: -1, text: clipped, .. });
            if ctx_tail.len >= 3 {
                // Keep last 2 context lines for accurate single-hunk patches
                var nt: u8[..255][>..] = [];
                nt.push(ctx_tail[ctx_tail.len - 2]);
                nt.push(ctx_tail[ctx_tail.len - 1]);
                ctx_tail.clear();
                for k in nt.len { ctx_tail.push(nt[k]); }
            }
            ctx_tail.push(clipped);
            old_ln += 1;
            new_ln += 1;
        }
    }
    flush_change_block(rel_path, del_lines[..], del_nos[..], add_lines[..], add_nos[..],
                       is_staged_file, left_out, right_out, hunks_out, ctx_tail[..], old_ln, new_ln);
}

// --- Lightweight Multi-Language Syntax Tokenizer (Darcula Palette) ---

fn is_keyword(w: const u8[:]) -> bool {
    return w == "fn" || w == "let" || w == "var" || w == "const" || w == "struct" || w == "enum" ||
           w == "import" || w == "namespace" || w == "package" || w == "return" || w == "if" || w == "else" ||
           w == "while" || w == "for" || w == "in" || w == "break" || w == "continue" || w == "defer" ||
           w == "match" || w == "true" || w == "false" || w == "null" || w == "root" || w == "requires" || w == "ensures" ||
           w == "class" || w == "data" || w == "val" || w == "private" || w == "public" || w == "fun" ||
           w == "object" || w == "override" || w == "suspend" || w == "interface" || w == "sealed" || w == "when" ||
           w == "export" || w == "function" || w == "async" || w == "await" || w == "type" || w == "pub" ||
           w == "def" || w == "from" || w == "as" || w == "name" || w == "runs-on" || w == "steps" || w == "run";
}

fn tokenize_line(line: const u8[:], spans_out: SyntaxSpan[>..]&) {
    spans_out.clear();
    var i: i64 = 0;
    while i < line.len && spans_out.len < 48 {
        let c = line[i];
        // Line comment: // or #
        if (c == '/' && i + 1 < line.len && line[i + 1] == '/') || (c == '#' && (i == 0 || line[i - 1] == ' ')) {
            spans_out.push(SyntaxSpan { start: i as! i32, end: line.len as! i32, tok_kind: TOK_COMMENT });
            return;
        }
        // String literal "..." or '...'
        if c == '"' || c == '\'' {
            let q = c;
            let s0 = i;
            i += 1;
            while i < line.len && line[i] != q {
                if line[i] == '\\' && i + 1 < line.len { i += 2; } else { i += 1; }
            }
            if i < line.len { i += 1; }
            spans_out.push(SyntaxSpan { start: s0 as! i32, end: i as! i32, tok_kind: TOK_STRING });
            continue;
        }
        // Number literal
        if c >= '0' && c <= '9' && (i == 0 || !is_ident_byte(line[i - 1])) {
            let s0 = i;
            while i < line.len && ((line[i] >= '0' && line[i] <= '9') || line[i] == '.' || line[i] == 'x' ||
                                   (line[i] >= 'a' && line[i] <= 'f') || (line[i] >= 'A' && line[i] <= 'F')) {
                i += 1;
            }
            spans_out.push(SyntaxSpan { start: s0 as! i32, end: i as! i32, tok_kind: TOK_NUMBER });
            continue;
        }
        // Identifier: keyword or PascalCase Type
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' {
            let s0 = i;
            while i < line.len && is_ident_byte(line[i]) { i += 1; }
            let word = line[s0..i];
            if is_keyword(word) {
                spans_out.push(SyntaxSpan { start: s0 as! i32, end: i as! i32, tok_kind: TOK_KEYWORD });
            } else if c >= 'A' && c <= 'Z' && word.len >= 2 {
                spans_out.push(SyntaxSpan { start: s0 as! i32, end: i as! i32, tok_kind: TOK_TYPE });
            }
            continue;
        }
        i += 1;
    }
}

// --- Compact Hierarchical File Tree with Tri-State Checkboxes ---

fn is_path_collapsed(collapsed: const u8[..127][:], key: const u8[:]) -> bool {
    for i in collapsed.len {
        if collapsed[i][..] == key { return true; }
    }
    return false;
}

fn dir_of_path(path: const u8[:]) -> const u8[:] {
    let sl = rfind(path, "/");
    if sl <= 0 { return ""; }
    return path[..sl];
}

fn base_of_path(path: const u8[:]) -> const u8[:] {
    let sl = rfind(path, "/");
    if sl < 0 { return path; }
    return path[sl + 1..];
}

struct DirTrieNode {
    seg: u8[..95] = "",
    full_dir: u8[..127] = "",
    parent: i32 = -1,
    direct_files: i32 = 0,
    sub_files: i32 = 0,
    sub_staged: i32 = 0,
    child_dirs: i32 = 0,
    first_child: i32 = -1,
    next_sibling: i32 = -1,
}

fn find_or_add_trie_child(trie: DirTrieNode[>..]&, parent: i32, seg: const u8[:], full_dir: const u8[:]) -> i32 {
    var cur = trie[parent].first_child;
    var last: i32 = -1;
    while cur >= 0 {
        if trie[cur].seg[..] == seg { return cur; }
        last = cur;
        cur = trie[cur].next_sibling;
    }
    let idx = trie.len as! i32;
    trie.push(DirTrieNode {
        seg: kboot_ddd::clip(seg, 95),
        full_dir: kboot_ddd::clip(full_dir, 127),
        parent: parent,
        ..
    });
    if last < 0 {
        trie[parent].first_child = idx;
    } else {
        trie[last].next_sibling = idx;
    }
    trie[parent].child_dirs += 1;
    return idx;
}

recursive fn emit_trie_node(
    trie: const DirTrieNode[:],
    node_idx: i32,
    depth: i32,
    group_id: i32,
    files: const FileEntryInput[:],
    idxs: const i32[:],
    collapsed: const u8[..127][:],
    nodes_out: FileTreeNode[>..]&,
) {
    // Compact single-child empty intermediate directories (JetBrains "Compact Middle Packages")
    var cur = node_idx;
    var dir_collapsed = false;
    {
        var label_buf: u8[>..] = [];
        label_buf.append(trie[cur].seg[..]);
        while trie[cur].direct_files == 0 && trie[cur].child_dirs == 1 && trie[cur].first_child >= 0 {
            cur = trie[cur].first_child;
            label_buf.push('/');
            label_buf.append(trie[cur].seg[..]);
        }
        let dpath = trie[cur].full_dir[..];
        let dkey = str(if group_id == 0 { "C:" } else { "U:" }, dpath);
        dir_collapsed = is_path_collapsed(collapsed, dkey[..]);
        var disp_d: u8[>..] = [];
        let max_d_chars: i32 = if depth <= 1 { 26 } else { 24 };
        left_truncate(label_buf[..], max_d_chars, disp_d);
        nodes_out.push(FileTreeNode {
            kind: TREE_DIR,
            depth: depth,
            check_state: combine_tri_state(trie[cur].sub_staged, trie[cur].sub_files),
            collapsed: dir_collapsed,
            file_idx: -1,
            file_count: trie[cur].sub_files,
            group_id: group_id,
            label: kboot_ddd::clip(disp_d[..], 95),
            full_path: kboot_ddd::clip(dkey[..], 127),
            ..
        });
        if !dir_collapsed {
            // Emit direct files in this compacted directory first
            for k in idxs.len {
                let fi = idxs[k];
                if dir_of_path(files[fi].path[..]) != dpath { continue; }
                let f = files[fi];
                let bname = base_of_path(f.path[..]);
                var disp_f: u8[>..] = [];
                middle_truncate(bname, 17, disp_f);
                let f_chk = if f.bucket == 3 { CHECK_ALL } else if f.bucket == 5 { CHECK_PARTIAL } else { CHECK_NONE };
                let st_code = if f.bucket == 1 { "U" } else { f.status_code[..] };
                nodes_out.push(FileTreeNode {
                    kind: TREE_FILE,
                    depth: depth + 1,
                    check_state: f_chk,
                    collapsed: false,
                    file_idx: fi,
                    file_count: 1,
                    added: f.added,
                    deleted: f.deleted,
                    group_id: group_id,
                    label: kboot_ddd::clip(disp_f[..], 95),
                    full_path: f.path,
                    ext_badge: kboot_ddd::clip(file_ext_badge(f.path[..]), 7),
                    status_code: kboot_ddd::clip(st_code, 3),
                });
            }
        }
    }
    if dir_collapsed { return; }

    // Recurse into child directories (all dynamic locals already dropped above)
    var ch = trie[cur].first_child;
    while ch >= 0 {
        emit_trie_node(trie, ch, depth + 1, group_id, files, idxs, collapsed, nodes_out);
        ch = trie[ch].next_sibling;
    }
}

fn append_group_tree(
    group_id: i32,
    group_label: const u8[:],
    files: const FileEntryInput[:],
    collapsed: const u8[..127][:],
    nodes_out: FileTreeNode[>..]&,
) {
    // Collect indices belonging to this group (0=tracked, 1=untracked)
    var idxs: i32[>..] = [];
    var grp_staged: i32 = 0;
    for i in files.len {
        let is_untracked = files[i].bucket == 1;
        if (group_id == 1 && is_untracked) || (group_id == 0 && !is_untracked) {
            idxs.push(i as! i32);
            if files[i].bucket == 3 || files[i].bucket == 5 { grp_staged += 1; }
        }
    }
    if idxs.len == 0 { return; }

    let gkey = if group_id == 0 { "__group_changes__" } else { "__group_untracked__" };
    let g_col = is_path_collapsed(collapsed, gkey);
    let g_chk = combine_tri_state(grp_staged, idxs.len as! i32);
    nodes_out.push(FileTreeNode {
        kind: TREE_GROUP,
        depth: 0,
        check_state: g_chk,
        collapsed: g_col,
        file_idx: -1,
        file_count: idxs.len as! i32,
        group_id: group_id,
        label: kboot_ddd::clip(group_label, 95),
        full_path: kboot_ddd::clip(gkey, 127),
        ..
    });
    if g_col { return; }

    // Build nested directory trie with root at index 0
    var trie: DirTrieNode[>..] = [];
    trie.push(DirTrieNode { .. });
    for k in idxs.len {
        let fi = idxs[k];
        let dpath = dir_of_path(files[fi].path[..]);
        let is_stg = files[fi].bucket == 3 || files[fi].bucket == 5;
        var cur: i32 = 0;
        trie[0].sub_files += 1;
        if is_stg { trie[0].sub_staged += 1; }
        if dpath.len == 0 {
            trie[0].direct_files += 1;
            continue;
        }
        var pos: i64 = 0;
        while pos < dpath.len {
            let sl = find(dpath[pos..], "/");
            let end = if sl >= 0 { pos + sl } else { dpath.len };
            let seg = dpath[pos..end];
            if seg.len > 0 {
                cur = find_or_add_trie_child(trie, cur, seg, dpath[..end]);
                trie[cur].sub_files += 1;
                if is_stg { trie[cur].sub_staged += 1; }
            }
            pos = end + 1;
        }
        trie[cur].direct_files += 1;
    }

    // Emit root-level files (no directory prefix)
    for k in idxs.len {
        let fi = idxs[k];
        if dir_of_path(files[fi].path[..]).len > 0 { continue; }
        let f = files[fi];
        let bname = base_of_path(f.path[..]);
        var disp_f: u8[>..] = [];
        middle_truncate(bname, 19, disp_f);
        let f_chk = if f.bucket == 3 { CHECK_ALL } else if f.bucket == 5 { CHECK_PARTIAL } else { CHECK_NONE };
        let st_code = if f.bucket == 1 { "U" } else { f.status_code[..] };
        nodes_out.push(FileTreeNode {
            kind: TREE_FILE,
            depth: 1,
            check_state: f_chk,
            collapsed: false,
            file_idx: fi,
            file_count: 1,
            added: f.added,
            deleted: f.deleted,
            group_id: group_id,
            label: kboot_ddd::clip(disp_f[..], 95),
            full_path: f.path,
            ext_badge: kboot_ddd::clip(file_ext_badge(f.path[..]), 7),
            status_code: kboot_ddd::clip(st_code, 3),
        });
    }

    // Emit nested compacted directory subtrees
    var ch = trie[0].first_child;
    while ch >= 0 {
        emit_trie_node(trie[..], ch, 1, group_id, files, idxs[..], collapsed, nodes_out);
        ch = trie[ch].next_sibling;
    }
}

fn build_compact_tree(
    files: const FileEntryInput[:],
    collapsed: const u8[..127][:],
    en: bool,
    nodes_out: FileTreeNode[>..]&,
) {
    nodes_out.clear();
    append_group_tree(0, if en { "Changes" } else { "变更" }, files, collapsed, nodes_out);
    append_group_tree(1, if en { "Untracked Files" } else { "未跟踪文件" }, files, collapsed, nodes_out);
}
