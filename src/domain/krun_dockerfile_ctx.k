// Domain Layer: Pure KRun CRI v1 & Dockerfile/OCI Build Context (ZERO OS/IO).
// All scalar bounds, CRI state classifications, and tag/path character invariants are
// verified by K's native builtin prover (`k verify src/domain/krun_dockerfile_ctx.k --solver builtin --stats`).

namespace krun_dockerfile_ctx;

import std;

let CRI_SOCKET_MAX_LEN: i64 = 103; // POSIX sockaddr_un.sun_path safe cap
let IMAGE_TAG_MAX_LEN:  i64 = 255;
let COPY_PATH_MAX_LEN:  i64 = 512;
let EXEC_TIMEOUT_DEFAULT_SEC: i64 = 300;
let EXEC_TIMEOUT_MAX_SEC:     i64 = 86400;

let CRI_STATE_CREATED: i32 = 0;
let CRI_STATE_RUNNING: i32 = 1;
let CRI_STATE_EXITED:  i32 = 2;
let CRI_STATE_UNKNOWN: i32 = 3;

let DF_NONE:       i32 = 0;
let DF_FROM:       i32 = 1;
let DF_ARG:        i32 = 2;
let DF_ENV:        i32 = 3;
let DF_WORKDIR:    i32 = 4;
let DF_COPY:       i32 = 5;
let DF_ADD:        i32 = 6;
let DF_RUN:        i32 = 7;
let DF_ENTRYPOINT: i32 = 8;
let DF_CMD:        i32 = 9;
let DF_USER:       i32 = 10;
let DF_EXPOSE:     i32 = 11;
let DF_LABEL:      i32 = 12;

struct DfStep {
    kind: i32 = 0,
    line_no: i32 = 0,
    arg: u8[..2047] = "",
}

// ── Formally Verified Scalar Invariants (Native K Builtin Prover) ──

fn is_valid_cri_socket_len(length: i64) -> bool
    ensures bounded: result == (length >= 2 && length <= 103)
{
    return length >= 2 && length <= 103;
}

fn is_valid_image_tag_len(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 255)
{
    return length >= 1 && length <= 255;
}

fn is_valid_copy_path_len(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 512)
{
    return length >= 1 && length <= 512;
}

fn is_safe_tag_char(c: u8) -> bool
    ensures printable: !result || (c >= 33 && c <= 126)
    ensures no_shell_meta: !result || (c != 59 && c != 124 && c != 38 && c != 36 && c != 96 && c != 92 && c != 34 && c != 39)
{
    if c < 33 || c > 126 { return false; }
    if c == 59 || c == 124 || c == 38 || c == 36 || c == 96 || c == 92 || c == 34 || c == 39 { return false; }
    return true;
}

fn classify_cri_state(raw_state: i32) -> i32
    ensures valid_range: result >= 0 && result <= 3
    ensures running_exact: (result == 1) == (raw_state == 1)
    ensures exited_exact: (result == 2) == (raw_state == 2)
{
    if raw_state == 0 { return 0; }
    if raw_state == 1 { return 1; }
    if raw_state == 2 { return 2; }
    return 3;
}

fn is_cri_terminal_state(state: i32) -> bool
    ensures exact: result == (state == 2)
{
    return state == 2;
}

fn clamp_exec_timeout_sec(req: i64) -> i64
    ensures positive: result >= 1
    ensures bounded: result <= 86400
    ensures defaulted: (req > 0) || (result == 300)
{
    if req <= 0 { return 300; }
    if req > 86400 { return 86400; }
    return req;
}

// ── Pure Slice Validators & Multi-Line Dockerfile Parser ──

fn is_safe_cri_socket_path(path: const u8[:]) -> bool {
    if !is_valid_cri_socket_len(path.len) { return false; }
    if path[0] != '/' { return false; }
    for i in path.len {
        let c = path[i];
        if c == 0 || c == '\r' || c == '\n' { return false; }
    }
    return true;
}

fn is_safe_image_tag(tag: const u8[:]) -> bool {
    if !is_valid_image_tag_len(tag.len) { return false; }
    if tag[0] == '-' { return false; }
    for i in tag.len {
        if !is_safe_tag_char(tag[i]) { return false; }
    }
    return true;
}

fn is_safe_copy_rel_path(rel: const u8[:]) -> bool {
    if !is_valid_copy_path_len(rel.len) { return false; }
    if rel[0] == '/' || rel[0] == '\\' { return false; }
    var seg_start: i64 = 0;
    for i in rel.len {
        let c = rel[i];
        if c == 0 || c == '\\' || c == '\r' || c == '\n' { return false; }
        if c == '/' {
            let seg = rel[seg_start..i];
            if seg == ".." { return false; }
            seg_start = i + 1;
        }
    }
    if rel[seg_start..] == ".." { return false; }
    return true;
}

fn ascii_upper(c: u8) -> u8 {
    if c >= 'a' && c <= 'z' { return c - 32; }
    return c;
}

fn eq_ci(a: const u8[:], b_upper: const u8[:]) -> bool {
    if a.len != b_upper.len { return false; }
    for i in a.len {
        if ascii_upper(a[i]) != b_upper[i] { return false; }
    }
    return true;
}

fn classify_instruction(kw: const u8[:]) -> i32 {
    if eq_ci(kw, "FROM") { return DF_FROM; }
    if eq_ci(kw, "ARG") { return DF_ARG; }
    if eq_ci(kw, "ENV") { return DF_ENV; }
    if eq_ci(kw, "WORKDIR") { return DF_WORKDIR; }
    if eq_ci(kw, "COPY") { return DF_COPY; }
    if eq_ci(kw, "ADD") { return DF_ADD; }
    if eq_ci(kw, "RUN") { return DF_RUN; }
    if eq_ci(kw, "ENTRYPOINT") { return DF_ENTRYPOINT; }
    if eq_ci(kw, "CMD") { return DF_CMD; }
    if eq_ci(kw, "USER") { return DF_USER; }
    if eq_ci(kw, "EXPOSE") { return DF_EXPOSE; }
    if eq_ci(kw, "LABEL") { return DF_LABEL; }
    return DF_NONE;
}

// Parse a Dockerfile into normalized single-line instructions (joining trailing `\` continuations
// and skipping comments / blank lines).
fn parse_dockerfile(src: const u8[:], steps: DfStep[>..]&) {
    steps.clear();
    var pos: i64 = 0;
    var cur_line: i32 = 0;
    var logical: u8[>..] = [];
    var logical_start_line: i32 = 0;

    while pos <= src.len {
        var nl = pos;
        while nl < src.len && src[nl] != '\n' { nl += 1; }
        cur_line += 1;
        var raw = src[pos..nl];
        if raw.len > 0 && raw[raw.len - 1] == '\r' { raw = raw[..raw.len - 1]; }
        pos = nl + 1;

        let trimmed = trim(raw);
        if logical.len == 0 {
            if trimmed.len == 0 || trimmed[0] == '#' {
                if pos > src.len { break; }
                continue;
            }
            logical_start_line = cur_line;
        } else {
            // Inside continuation: skip pure comment lines
            if trimmed.len > 0 && trimmed[0] == '#' {
                if pos > src.len { break; }
                continue;
            }
        }

        // Check trailing backslash continuation
        var r_end = raw.len;
        while r_end > 0 && (raw[r_end - 1] == ' ' || raw[r_end - 1] == '\t') { r_end -= 1; }
        let cont = r_end > 0 && raw[r_end - 1] == '\\';
        let piece = if cont { trim(raw[..r_end - 1]) } else { trimmed };
        if logical.len > 0 && piece.len > 0 { logical.push(' '); }
        logical.append(piece);

        if cont && pos <= src.len { continue; }

        let full = trim(logical[..]);
        if full.len > 0 {
            var sp: i64 = 0;
            while sp < full.len && full[sp] != ' ' && full[sp] != '\t' { sp += 1; }
            let kind = classify_instruction(full[..sp]);
            if kind != DF_NONE {
                var arg = if sp < full.len { trim(full[sp + 1..]) } else { "" };
                if arg.len > 2047 { arg = arg[..2047]; }
                var st = DfStep { kind: kind, line_no: logical_start_line, .. };
                st.arg.append(arg);
                steps.push(st);
            }
        }
        logical.clear();
        if pos > src.len { break; }
    }
}
