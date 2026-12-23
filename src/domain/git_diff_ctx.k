// Domain Layer (ZERO I/O): Read-Only & Interactive Git Diff Validation, Status Classification & Bounds Policy.
// Enforces path-traversal immunity, flag-injection immunity, branch/stash ref validation,
// bounded context/log/preview/patch/commit-message limits, and deterministic porcelain-v1 XY classification.

namespace git_diff_ctx;

import std;

const SCOPE_UNSTAGED: i32 = 0;
const SCOPE_STAGED: i32 = 1;
const SCOPE_UNTRACKED: i32 = 2;
const SCOPE_COMMIT: i32 = 3;
const SCOPE_BRANCH: i32 = 4;

const BUCKET_NONE: i32 = 0;
const BUCKET_UNTRACKED: i32 = 1;
const BUCKET_CONFLICT: i32 = 2;
const BUCKET_STAGED_ONLY: i32 = 3;
const BUCKET_UNSTAGED_ONLY: i32 = 4;
const BUCKET_BOTH: i32 = 5;

const PATCH_STAGE: i32 = 0;
const PATCH_UNSTAGE: i32 = 1;
const PATCH_DISCARD: i32 = 2;

const STASH_PUSH: i32 = 0;
const STASH_APPLY: i32 = 1;
const STASH_POP: i32 = 2;
const STASH_DROP: i32 = 3;

const BLOB_WORKTREE: i32 = 0;
const BLOB_INDEX: i32 = 1;
const BLOB_HEAD: i32 = 2;
const BLOB_COMMIT: i32 = 3;

const DEFAULT_CONTEXT_LINES: i32 = 3;
const MAX_CONTEXT_LINES: i32 = 20;
const FULL_CONTEXT_LINES: i32 = 9999;

const DEFAULT_LOG_LIMIT: i32 = 30;
const MAX_LOG_LIMIT: i32 = 200;

const MAX_DIFF_BYTES: i64 = 1048576;
const MAX_UNTRACKED_PREVIEW_BYTES: i64 = 524288;
const MAX_IMAGE_BLOB_BYTES: i64 = 4194304;
const MAX_PATCH_BYTES: i64 = 1048576;
const MAX_COMMIT_MSG_BYTES: i64 = 16384;
const MAX_SEARCH_QUERY_BYTES: i64 = 128;
const MAX_BLAME_LINES: i64 = 5000;
const MAX_STAT_VALUE: i64 = 100000000;

struct StatusFlags {
    staged: bool = false,
    unstaged: bool = false,
    untracked: bool = false,
    conflict: bool = false,
    staged_code: u8 = ' ',
    unstaged_code: u8 = ' ',
}

struct DiffSummary {
    staged: i64 = 0,
    unstaged: i64 = 0,
    untracked: i64 = 0,
    conflicts: i64 = 0,
    total_files: i64 = 0,
    additions: i64 = 0,
    deletions: i64 = 0,
}

fn clamp_context_lines(req: i32) -> i32
    ensures non_neg: result >= 0
    ensures bounded: result <= 20
    ensures defaulted: req >= 0 || result == 3
{
    if req < 0 { return 3; }
    if req > 20 { return 20; }
    return req;
}

fn clamp_log_limit(req: i32) -> i32
    ensures positive: result >= 1
    ensures bounded: result <= 200
    ensures defaulted: req > 0 || result == 30
{
    if req <= 0 { return 30; }
    if req > 200 { return 200; }
    return req;
}

fn clamp_preview_bytes(req: i64, max_cap: i64) -> i64
    requires cap_valid: max_cap >= 0 && max_cap <= 4194304
    ensures non_neg: result >= 0
    ensures capped: result <= max_cap
{
    if req <= 0 { return 0; }
    if req > max_cap { return max_cap; }
    return req;
}

fn safe_add_stat(cur: i64, delta: i64) -> i64
    requires cur_valid: cur >= 0 && cur <= 100000000
    ensures monotonic: result >= cur
    ensures capped: result <= 100000000
{
    if delta <= 0 { return cur; }
    let room = 100000000 - cur;
    if delta >= room { return 100000000; }
    return cur + delta;
}

fn is_valid_sha_len(length: i64) -> bool
    ensures bounded: result == (length >= 4 && length <= 40)
{
    return length >= 4 && length <= 40;
}

fn is_valid_rel_path_len(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 512)
{
    return length >= 1 && length <= 512;
}

fn is_valid_ref_len(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 128)
{
    return length >= 1 && length <= 128;
}

fn is_valid_patch_size(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 1048576)
{
    return length >= 1 && length <= 1048576;
}

fn is_valid_commit_msg_len(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 16384)
{
    return length >= 1 && length <= 16384;
}

fn is_valid_search_query_len(length: i64) -> bool
    ensures bounded: result == (length >= 1 && length <= 128)
{
    return length >= 1 && length <= 128;
}

fn is_hex_char(c: u8) -> bool
    ensures exact: result == ((c >= 48 && c <= 57) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70))
{
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

fn is_conflict_xy(x: u8, y: u8) -> bool
    ensures exact: result == (x == 85 || y == 85 || (x == 65 && y == 65) || (x == 68 && y == 68))
{
    if x == 'U' || y == 'U' { return true; }
    if x == 'A' && y == 'A' { return true; }
    if x == 'D' && y == 'D' { return true; }
    return false;
}

fn is_change_code(c: u8) -> bool
    ensures exact: result == (c == 77 || c == 65 || c == 68 || c == 82 || c == 67 || c == 84)
{
    return c == 'M' || c == 'A' || c == 'D' || c == 'R' || c == 'C' || c == 'T';
}

// Deterministic porcelain v1 XY bucket precedence:
// 0 = none/ignored, 1 = untracked (??), 2 = conflict, 3 = staged only, 4 = unstaged only, 5 = both.
fn classify_xy_bucket(is_untracked: bool, is_ignored: bool, is_conflict: bool,
                      has_x: bool, has_y: bool) -> i32
    ensures valid_range: result >= 0 && result <= 5
    ensures untracked_wins: (result == 1) == is_untracked
    ensures ignored_zero: is_untracked || !is_ignored || result == 0
    ensures conflict_exact: (result == 2) == (!is_untracked && !is_ignored && is_conflict)
{
    if is_untracked { return 1; }
    if is_ignored { return 0; }
    if is_conflict { return 2; }
    if has_x && has_y { return 5; }
    if has_x { return 3; }
    if has_y { return 4; }
    return 0;
}

// Validate git branch/tag ref characters (rejects space, control, ~ ^ : ? * [ \ DEL).
fn is_safe_ref_char(c: u8) -> bool
    ensures printable: !result || (c >= 33 && c <= 126)
    ensures no_glob: !result || (c != 63 && c != 42 && c != 91 && c != 92)
{
    if c <= 0x20 || c >= 0x7f { return false; }
    if c == '~' || c == '^' || c == ':' || c == '?' || c == '*' || c == '[' || c == '\\' {
        return false;
    }
    return true;
}

fn is_safe_commit_sha(sha: const u8[:]) -> bool {
    if !is_valid_sha_len(sha.len) { return false; }
    for i in sha.len {
        if !is_hex_char(sha[i]) { return false; }
    }
    return true;
}

// Strict git branch / tag / ref validator (prevents flag injection, '..' traversal, '@{' reflog tricks, '.lock').
fn is_safe_git_ref(ref_name: const u8[:]) -> bool {
    if !is_valid_ref_len(ref_name.len) { return false; }
    if ref_name[0] == '-' || ref_name[0] == '/' || ref_name[0] == '.' { return false; }
    if ref_name[ref_name.len - 1] == '/' || ref_name[ref_name.len - 1] == '.' { return false; }
    if ends_with(ref_name, ".lock") { return false; }
    if find(ref_name, "..") >= 0 || find(ref_name, "@{") >= 0 || find(ref_name, "//") >= 0 {
        return false;
    }
    for i in ref_name.len {
        if !is_safe_ref_char(ref_name[i]) { return false; }
    }
    return true;
}

// Strict stash reference validator: only allows `stash@{<0..9999>}`.
fn is_safe_stash_ref(sref: const u8[:]) -> bool {
    if sref.len < 9 || sref.len > 12 { return false; }
    if !starts_with(sref, "stash@{") || sref[sref.len - 1] != '}' { return false; }
    let digits = sref[7..sref.len - 1];
    if digits.len == 0 || digits.len > 4 { return false; }
    for i in digits.len {
        if digits[i] < '0' || digits[i] > '9' { return false; }
    }
    return true;
}

// Reject empty paths, flag-like leading '-', absolute paths, backslashes, control chars, and '..' segments.
fn is_safe_rel_path(path: const u8[:]) -> bool {
    if !is_valid_rel_path_len(path.len) { return false; }
    if path[0] == '/' || path[0] == '\\' || path[0] == '-' { return false; }
    var seg_start: i64 = 0;
    for i in path.len {
        let c = path[i];
        if c < 0x20 || c == 0x7f || c == '\\' { return false; }
        if c == '/' {
            let seg_len = i - seg_start;
            if seg_len == 0 { return false; }
            if seg_len == 2 && path[seg_start] == '.' && path[seg_start + 1] == '.' {
                return false;
            }
            seg_start = i + 1;
        }
    }
    let tail_len = path.len - seg_start;
    if tail_len == 0 { return false; }
    if tail_len == 2 && path[seg_start] == '.' && path[seg_start + 1] == '.' {
        return false;
    }
    return true;
}

fn parse_scope(scope: const u8[:]) -> i32 {
    if scope.len == 0 || scope == "unstaged" { return SCOPE_UNSTAGED; }
    if scope == "staged" { return SCOPE_STAGED; }
    if scope == "untracked" { return SCOPE_UNTRACKED; }
    if scope == "commit" { return SCOPE_COMMIT; }
    if scope == "branch" { return SCOPE_BRANCH; }
    return -1;
}

fn parse_patch_action(action: const u8[:]) -> i32 {
    if action == "stage" { return PATCH_STAGE; }
    if action == "unstage" { return PATCH_UNSTAGE; }
    if action == "discard" { return PATCH_DISCARD; }
    return -1;
}

fn parse_stash_action(action: const u8[:]) -> i32 {
    if action == "push" { return STASH_PUSH; }
    if action == "apply" { return STASH_APPLY; }
    if action == "pop" { return STASH_POP; }
    if action == "drop" { return STASH_DROP; }
    return -1;
}

fn parse_blob_rev(rev: const u8[:]) -> i32 {
    if rev.len == 0 || rev == "WORKTREE" { return BLOB_WORKTREE; }
    if rev == "INDEX" { return BLOB_INDEX; }
    if rev == "HEAD" { return BLOB_HEAD; }
    if is_safe_git_ref(rev) { return BLOB_COMMIT; }
    return -1;
}

// Classify a 2-byte Git porcelain v1 XY status pair into mutually-consistent UI buckets.
fn classify_xy(x: u8, y: u8, out: StatusFlags&) {
    out.staged = false;
    out.unstaged = false;
    out.untracked = false;
    out.conflict = false;
    out.staged_code = ' ';
    out.unstaged_code = ' ';

    let bucket = classify_xy_bucket(x == '?' && y == '?', x == '!' && y == '!',
                                    is_conflict_xy(x, y), is_change_code(x), is_change_code(y));
    if bucket == BUCKET_UNTRACKED {
        out.untracked = true;
        out.unstaged_code = '?';
        return;
    }
    if bucket == BUCKET_CONFLICT {
        out.conflict = true;
        out.staged_code = x;
        out.unstaged_code = y;
        return;
    }
    if bucket == BUCKET_STAGED_ONLY || bucket == BUCKET_BOTH {
        out.staged = true;
        out.staged_code = x;
    }
    if bucket == BUCKET_UNSTAGED_ONLY || bucket == BUCKET_BOTH {
        out.unstaged = true;
        out.unstaged_code = y;
    }
}

fn is_probably_binary(data: const u8[:]) -> bool {
    let lim = if data.len < 8192 { data.len } else { 8192 };
    for i in lim {
        if data[i] == 0 { return true; }
    }
    return false;
}

fn image_mime_for_path(path: const u8[:]) -> const u8[:] {
    var lower: u8[..15] = "";
    var dot: i64 = -1;
    var i: i64 = path.len - 1;
    while i >= 0 {
        if path[i] == '.' { dot = i; break; }
        if path[i] == '/' { break; }
        i -= 1;
    }
    if dot < 0 || dot + 1 >= path.len { return ""; }
    let ext = path[dot + 1..];
    if ext.len > 10 { return ""; }
    for k in ext.len {
        let c = ext[k];
        lower.push(if c >= 'A' && c <= 'Z' { c + 32 } else { c });
    }
    if lower[..] == "png" { return "image/png"; }
    if lower[..] == "jpg" || lower[..] == "jpeg" { return "image/jpeg"; }
    if lower[..] == "gif" { return "image/gif"; }
    if lower[..] == "webp" { return "image/webp"; }
    if lower[..] == "svg" { return "image/svg+xml"; }
    if lower[..] == "ico" { return "image/x-icon"; }
    if lower[..] == "bmp" { return "image/bmp"; }
    return "";
}

fn summary_add_file(s: DiffSummary&, flags: const StatusFlags&, add_lines: i64, del_lines: i64) {
    if flags.conflict { s.conflicts = safe_add_stat(s.conflicts, 1); }
    if flags.untracked { s.untracked = safe_add_stat(s.untracked, 1); }
    if flags.staged { s.staged = safe_add_stat(s.staged, 1); }
    if flags.unstaged { s.unstaged = safe_add_stat(s.unstaged, 1); }
    s.total_files = safe_add_stat(s.total_files, 1);
    s.additions = safe_add_stat(s.additions, add_lines);
    s.deletions = safe_add_stat(s.deletions, del_lines);
}
