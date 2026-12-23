// Infrastructure Layer: Lock-Free Read-Only Git Diff & History Adapter (DiffCode-style).
// Every git invocation passes `--no-optional-locks` and `-c core.quotepath=false` via strict argv
// arrays (zero shell interpolation, zero `.git/index.lock` writes — safe alongside IDEs & AI agents).

namespace git_diff;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.val;
import src.domain.git_diff_ctx;
import .build_store;
import .build_workspace;
import .k3s_admin;

struct StatusFileItem {
    path: u8[..511] = "",
    old_path: u8[..511] = "",
    xy_x: u8 = ' ',
    xy_y: u8 = ' ',
    flags: git_diff_ctx::StatusFlags = git_diff_ctx::StatusFlags { .. },
    additions: i64 = 0,
    deletions: i64 = 0,
    staged_additions: i64 = 0,
    staged_deletions: i64 = 0,
    binary: bool = false,
}

struct CommitFileItem {
    status: u8[..7] = "",
    path: u8[..511] = "",
    old_path: u8[..511] = "",
    additions: i64 = 0,
    deletions: i64 = 0,
    binary: bool = false,
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn dir_exists(p: const u8[:]) -> bool {
    return p.len > 0 && stat_kind(p, true) == 2;
}

fn discover_git_bin(out: u8[>..]&) -> bool {
    out.clear();
    var env_g: u8[>..] = [];
    if env("GIT_BIN", env_g) && env_g.len > 0 && file_exists(env_g[..]) {
        out.append(env_g[..]);
        return true;
    }
    let cands: const u8[:][4] = [
        "/usr/bin/git",
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/bin/git",
    ];
    for i in 4 {
        if file_exists(cands[i]) {
            out.append(cands[i]);
            return true;
        }
    }
    return false;
}

// Strict read-only git invocation: always passes `--no-optional-locks` and `-c core.quotepath=false`.
fn run_git_ro(repo_dir: const u8[:], extra_args: const u8[:],
              stdout_out: u8[>..]&, stderr_out: u8[>..]&, timeout_ms: i32) -> i32 {
    var git_bin: u8[>..] = [];
    if !discover_git_bin(git_bin) {
        stdout_out.clear();
        stderr_out.clear();
        stderr_out.append("git binary not found");
        return -1;
    }
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, "--no-optional-locks");
    k3s_admin::push_arg(argv, "-C");
    k3s_admin::push_arg(argv, repo_dir);
    k3s_admin::push_arg(argv, "-c");
    k3s_admin::push_arg(argv, "core.quotepath=false");
    argv.append(extra_args);
    return k3s_admin::run_bin(git_bin[..], argv[..], "", stdout_out, stderr_out, timeout_ms);
}

// Explicit user-triggered mutating git invocation with stdin pipe (strict argv array, zero shell).
fn run_git_rw(repo_dir: const u8[:], extra_args: const u8[:], stdin_data: const u8[:],
              stdout_out: u8[>..]&, stderr_out: u8[>..]&, timeout_ms: i32) -> i32 {
    var git_bin: u8[>..] = [];
    if !discover_git_bin(git_bin) {
        stdout_out.clear();
        stderr_out.clear();
        stderr_out.append("git binary not found");
        return -1;
    }
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, "-C");
    k3s_admin::push_arg(argv, repo_dir);
    k3s_admin::push_arg(argv, "-c");
    k3s_admin::push_arg(argv, "core.quotepath=false");
    argv.append(extra_args);
    return k3s_admin::run_bin(git_bin[..], argv[..], stdin_data, stdout_out, stderr_out, timeout_ms);
}

fn has_ctrl_chars(s: const u8[:]) -> bool {
    for i in s.len {
        let c = s[i];
        if c < 0x20 || c == 0x7f { return true; }
    }
    return false;
}

// Resolve target repository directory from explicit `dir`, named `project`, or workspace `base_dir`.
// Returns: 0 = git repo resolved, 1 = existing dir but not a git repo, -1 = invalid/missing dir or project.
fn resolve_repo_root(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                     base_dir: const u8[:], out_root: u8[>..]&, out_err: u8[>..]&) -> i32 {
    out_root.clear();
    out_err.clear();

    var cand: u8[>..] = [];
    if dir_param.len > 0 {
        if dir_param.len > 512 || has_ctrl_chars(dir_param) {
            out_err.append("invalid directory path");
            return -1;
        }
        if dir_param[0] == '/' {
            cand = val::path_clean(dir_param);
        } else {
            let anchor = if base_dir.len > 0 { base_dir } else { "." };
            cand = val::path_abs(val::path_join(anchor, dir_param)[..]);
        }
        if !dir_exists(cand[..]) {
            format(out_err, "directory not found: ", cand[..]);
            return -1;
        }
    } else if project_name.len > 0 {
        var projs: build_store::ProjectRecord[>..] = [];
        build_store::list_projects(db, projs);
        if projs.len == 0 {
            var tmp: u8[>..] = [];
            let _ = build_workspace::discover_projects_json(db, base_dir, tmp);
            build_store::list_projects(db, projs);
        }
        var found = false;
        for i in projs.len {
            if projs[i].name[..] == project_name {
                cand = val::path_abs(projs[i].root_dir[..]);
                found = true;
                break;
            }
        }
        if !found {
            format(out_err, "project not found: ", project_name);
            return -1;
        }
        if !dir_exists(cand[..]) {
            format(out_err, "project directory missing: ", cand[..]);
            return -1;
        }
    } else {
        let anchor = if base_dir.len > 0 { base_dir } else { "." };
        cand = val::path_abs(anchor);
        if !dir_exists(cand[..]) {
            format(out_err, "workspace directory missing: ", cand[..]);
            return -1;
        }
    }

    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "rev-parse");
    k3s_admin::push_arg(args, "--show-toplevel");
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = run_git_ro(cand[..], args[..], so, se, 5000);
    let top = trim(so[..]);
    if rc == 0 && top.len > 0 {
        out_root.append(top);
        return 0;
    }
    out_root.append(cand[..]);
    out_err.append("not a git repository");
    return 1;
}

// Fast FNV-1a 64-bit hash for change-detection fingerprint (avoids UI flicker on unchanged polls).
fn fnv1a_update(h: u64, data: const u8[:]) -> u64 {
    var acc = h;
    for i in data.len {
        acc = acc ^ data[i];
        acc = acc * 1099511628211;
    }
    return acc;
}

fn format_hex_u64(out: u8[>..]&, v: u64) {
    let hex = "0123456789abcdef";
    var i: i32 = 15;
    while i >= 0 {
        let nib = ((v >> ((i * 4) as! u64)) & 15) as! i64;
        out.push(hex[nib]);
        i -= 1;
    }
}

fn read_branch_and_head(repo_root: const u8[:], branch_out: u8[>..]&, sha_out: u8[>..]&,
                        ahead_out: i64&, behind_out: i64&) {
    branch_out.clear();
    sha_out.clear();
    ahead_out = 0;
    behind_out = 0;

    var args: u8[>..] = [];
    var so: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "rev-parse");
    k3s_admin::push_arg(args, "--abbrev-ref");
    k3s_admin::push_arg(args, "HEAD");
    if run_git_ro(repo_root, args[..], so, se, 3000) == 0 {
        let b = trim(so[..]);
        if b.len > 0 { branch_out.append(b); }
    }
    if branch_out.len == 0 {
        // Unborn repo fallback
        args.clear();
        k3s_admin::push_arg(args, "symbolic-ref");
        k3s_admin::push_arg(args, "--short");
        k3s_admin::push_arg(args, "HEAD");
        if run_git_ro(repo_root, args[..], so, se, 3000) == 0 {
            let b = trim(so[..]);
            if b.len > 0 { branch_out.append(b); }
        }
    }
    if branch_out.len == 0 { branch_out.append("HEAD"); }

    args.clear();
    k3s_admin::push_arg(args, "rev-parse");
    k3s_admin::push_arg(args, "--short");
    k3s_admin::push_arg(args, "HEAD");
    if run_git_ro(repo_root, args[..], so, se, 3000) == 0 {
        sha_out.append(trim(so[..]));
    }

    args.clear();
    k3s_admin::push_arg(args, "rev-list");
    k3s_admin::push_arg(args, "--left-right");
    k3s_admin::push_arg(args, "--count");
    k3s_admin::push_arg(args, "HEAD...@{u}");
    if run_git_ro(repo_root, args[..], so, se, 3000) == 0 {
        let line = trim(so[..]);
        var sp: i64 = -1;
        for i in line.len {
            if line[i] == '\t' || line[i] == ' ' { sp = i; break; }
        }
        if sp > 0 {
            let a, ok_a = parse_int(trim(line[..sp]));
            let b, ok_b = parse_int(trim(line[sp + 1..]));
            if ok_a && a >= 0 { ahead_out = a; }
            if ok_b && b >= 0 { behind_out = b; }
        }
    }
}

// Parse `git status --porcelain=v1 -z -uall` output into structured StatusFileItem entries.
fn parse_porcelain_z(raw: const u8[:], items: StatusFileItem[>..]&) {
    items.clear();
    var pos: i64 = 0;
    while pos < raw.len {
        var nul = pos;
        while nul < raw.len && raw[nul] != 0 { nul += 1; }
        let rec = raw[pos..nul];
        pos = nul + 1;
        if rec.len < 4 { continue; }
        let x = rec[0];
        let y = rec[1];
        if rec[2] != ' ' { continue; }
        let path_slice = rec[3..];
        var old_slice = raw[0..0];
        // For renames/copies in porcelain v1 -z, git appends the source path as the next NUL token.
        if x == 'R' || x == 'C' || y == 'R' || y == 'C' {
            var nul2 = pos;
            while nul2 < raw.len && raw[nul2] != 0 { nul2 += 1; }
            old_slice = raw[pos..nul2];
            pos = nul2 + 1;
        }
        var flags = git_diff_ctx::StatusFlags { .. };
        git_diff_ctx::classify_xy(x, y, flags);
        if !flags.staged && !flags.unstaged && !flags.untracked && !flags.conflict { continue; }
        items.push(StatusFileItem {
            path: kboot_ddd::clip(path_slice, 511),
            old_path: kboot_ddd::clip(old_slice, 511),
            xy_x: x,
            xy_y: y,
            flags: flags,
            ..
        });
    }
}

// Apply `git diff [--cached] --numstat -z` stats onto parsed StatusFileItem entries.
fn apply_numstat_z(raw: const u8[:], staged: bool, items: StatusFileItem[>..]&) {
    var pos: i64 = 0;
    while pos < raw.len {
        var t1 = pos;
        while t1 < raw.len && raw[t1] != '\t' && raw[t1] != 0 { t1 += 1; }
        if t1 >= raw.len || raw[t1] != '\t' { break; }
        let add_s = raw[pos..t1];
        var t2 = t1 + 1;
        while t2 < raw.len && raw[t2] != '\t' && raw[t2] != 0 { t2 += 1; }
        if t2 >= raw.len || raw[t2] != '\t' { break; }
        let del_s = raw[t1 + 1..t2];
        var pstart = t2 + 1;

        var fpath = raw[0..0];
        if pstart < raw.len && raw[pstart] == 0 {
            // Rename/copy format in `--numstat -z`: <add>\t<del>\t\0<old>\0<new>\0
            pstart += 1;
            var old_end = pstart;
            while old_end < raw.len && raw[old_end] != 0 { old_end += 1; }
            let new_start = old_end + 1;
            var new_end = new_start;
            while new_end < raw.len && raw[new_end] != 0 { new_end += 1; }
            fpath = raw[new_start..new_end];
            pos = new_end + 1;
        } else {
            var pend = pstart;
            while pend < raw.len && raw[pend] != 0 { pend += 1; }
            fpath = raw[pstart..pend];
            pos = pend + 1;
        }

        let is_bin = add_s == "-" || del_s == "-";
        var add_n: i64 = 0;
        var del_n: i64 = 0;
        if !is_bin {
            let av, ok_a = parse_int(add_s);
            let dv, ok_d = parse_int(del_s);
            if ok_a && av > 0 { add_n = av; }
            if ok_d && dv > 0 { del_n = dv; }
        }
        for i in items.len {
            if items[i].path[..] == fpath {
                if staged {
                    items[i].staged_additions = git_diff_ctx::safe_add_stat(items[i].staged_additions, add_n);
                    items[i].staged_deletions = git_diff_ctx::safe_add_stat(items[i].staged_deletions, del_n);
                } else {
                    items[i].additions = git_diff_ctx::safe_add_stat(items[i].additions, add_n);
                    items[i].deletions = git_diff_ctx::safe_add_stat(items[i].deletions, del_n);
                }
                if is_bin { items[i].binary = true; }
                break;
            }
        }
    }
}

fn count_lines_fast(data: const u8[:]) -> i64 {
    if data.len == 0 { return 0; }
    var lines: i64 = 0;
    for i in data.len {
        if data[i] == '\n' { lines += 1; }
    }
    if data[data.len - 1] != '\n' { lines += 1; }
    return lines;
}

// Compute quick line count & binary flag for untracked files (capped to avoid reading huge binaries).
fn enrich_untracked_stats(repo_root: const u8[:], items: StatusFileItem[>..]&) {
    var inspected: i32 = 0;
    for i in items.len {
        if !items[i].flags.untracked { continue; }
        if inspected >= 64 { break; }
        if !git_diff_ctx::is_safe_rel_path(items[i].path[..]) { continue; }
        inspected += 1;
        let full = val::path_join(repo_root, items[i].path[..]);
        if stat_kind(full[..], false) != 1 { continue; }
        var buf: u8[>..] = [];
        if !read_file(full[..], buf) { continue; }
        if git_diff_ctx::is_probably_binary(buf[..]) {
            items[i].binary = true;
        } else {
            let cap = git_diff_ctx::clamp_preview_bytes(buf.len, git_diff_ctx::MAX_UNTRACKED_PREVIEW_BYTES);
            items[i].additions = count_lines_fast(buf[..cap]);
        }
    }
}

fn push_code_str(out: u8[>..]&, c: u8) {
    if c == ' ' || c == 0 {
        out.append("\"\"");
    } else {
        out.push('"');
        out.push(c);
        out.push('"');
    }
}

// GET /api/diff/status?project=<name>&dir=<path>
fn query_diff_status_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                          base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc < 0 {
        out.append("{\"ok\":false,\"isGitRepo\":false,\"error\":");
        jesc(out, rerr[..]);
        out.append("}");
        return 400;
    }
    if rrc == 1 {
        out.append("{\"ok\":true,\"isGitRepo\":false,\"repoRoot\":");
        jesc(out, repo_root[..]);
        out.append(",\"repoName\":");
        jesc(out, val::path_base(repo_root[..]));
        out.append(",\"error\":");
        jesc(out, rerr[..]);
        out.append(",\"files\":[]}");
        return 200;
    }

    var branch: u8[>..] = [];
    var head_sha: u8[>..] = [];
    var ahead: i64 = 0;
    var behind: i64 = 0;
    read_branch_and_head(repo_root[..], branch, head_sha, ahead, behind);

    var args: u8[>..] = [];
    var porc_out: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "status");
    k3s_admin::push_arg(args, "--porcelain=v1");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, "-uall");
    let st_rc = run_git_ro(repo_root[..], args[..], porc_out, se, 10000);
    if st_rc != 0 {
        out.append("{\"ok\":false,\"isGitRepo\":true,\"repoRoot\":");
        jesc(out, repo_root[..]);
        out.append(",\"error\":");
        jesc(out, trim(se[..]));
        out.append("}");
        return 500;
    }

    var items: StatusFileItem[>..] = [];
    parse_porcelain_z(porc_out[..], items);

    var unst_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    if run_git_ro(repo_root[..], args[..], unst_out, se, 10000) == 0 {
        apply_numstat_z(unst_out[..], false, items);
    }

    var stg_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff");
    k3s_admin::push_arg(args, "--cached");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    if run_git_ro(repo_root[..], args[..], stg_out, se, 10000) == 0 {
        apply_numstat_z(stg_out[..], true, items);
    }

    enrich_untracked_stats(repo_root[..], items);

    var sum = git_diff_ctx::DiffSummary { .. };
    for i in items.len {
        let total_add = git_diff_ctx::safe_add_stat(items[i].additions, items[i].staged_additions);
        let total_del = git_diff_ctx::safe_add_stat(items[i].deletions, items[i].staged_deletions);
        git_diff_ctx::summary_add_file(sum, items[i].flags, total_add, total_del);
    }

    var fp: u64 = 14695981039346656037;
    fp = fnv1a_update(fp, head_sha[..]);
    fp = fnv1a_update(fp, branch[..]);
    fp = fnv1a_update(fp, porc_out[..]);
    fp = fnv1a_update(fp, unst_out[..]);
    fp = fnv1a_update(fp, stg_out[..]);
    var fp_hex: u8[>..] = [];
    format_hex_u64(fp_hex, fp);

    // Fetch last commit message (read-only) so Amend mode prefills smoothly.
    var last_msg: u8[>..] = [];
    if head_sha.len > 0 {
        args.clear();
        k3s_admin::push_arg(args, "log");
        k3s_admin::push_arg(args, "-1");
        k3s_admin::push_arg(args, "--pretty=format:%B");
        var lm_so: u8[>..] = [];
        if run_git_ro(repo_root[..], args[..], lm_so, se, 3000) == 0 {
            last_msg.append(trim(lm_so[..]));
        }
    }

    out.append("{\"ok\":true,\"isGitRepo\":true,\"readOnly\":true,\"repoRoot\":");
    jesc(out, repo_root[..]);
    out.append(",\"repoName\":");
    jesc(out, val::path_base(repo_root[..]));
    out.append(",\"branch\":");
    jesc(out, branch[..]);
    out.append(",\"headSha\":");
    jesc(out, head_sha[..]);
    out.append(",\"lastCommitMessage\":");
    jesc(out, last_msg[..]);
    format(out, ",\"ahead\":", ahead, ",\"behind\":", behind, ",\"fingerprint\":");
    jesc(out, fp_hex[..]);
    format(out, ",\"summary\":{\"staged\":", sum.staged,
           ",\"unstaged\":", sum.unstaged,
           ",\"untracked\":", sum.untracked,
           ",\"conflicts\":", sum.conflicts,
           ",\"totalFiles\":", sum.total_files,
           ",\"additions\":", sum.additions,
           ",\"deletions\":", sum.deletions, "},\"files\":[");
    for i in items.len {
        if i > 0 { out.push(','); }
        var xy_s: u8[..3] = "";
        xy_s.push(items[i].xy_x);
        xy_s.push(items[i].xy_y);
        out.append("{\"path\":"); jesc(out, items[i].path[..]);
        out.append(",\"oldPath\":"); jesc(out, items[i].old_path[..]);
        out.append(",\"xy\":"); jesc(out, xy_s[..]);
        out.append(",\"stagedStatus\":"); push_code_str(out, items[i].flags.staged_code);
        out.append(",\"unstagedStatus\":"); push_code_str(out, items[i].flags.unstaged_code);
        format(out, ",\"staged\":", if items[i].flags.staged { "true" } else { "false" },
               ",\"unstaged\":", if items[i].flags.unstaged { "true" } else { "false" },
               ",\"untracked\":", if items[i].flags.untracked { "true" } else { "false" },
               ",\"conflict\":", if items[i].flags.conflict { "true" } else { "false" },
               ",\"additions\":", items[i].additions,
               ",\"deletions\":", items[i].deletions,
               ",\"stagedAdditions\":", items[i].staged_additions,
               ",\"stagedDeletions\":", items[i].staged_deletions,
               ",\"binary\":", if items[i].binary { "true" } else { "false" }, "}");
    }
    out.append("]}");
    return 200;
}

fn count_diff_add_del(diff_txt: const u8[:], add_out: i64&, del_out: i64&, is_bin_out: bool&) {
    add_out = 0;
    del_out = 0;
    is_bin_out = false;
    var pos: i64 = 0;
    var in_hunk = false;
    while pos < diff_txt.len {
        var nl = pos;
        while nl < diff_txt.len && diff_txt[nl] != '\n' { nl += 1; }
        let line = diff_txt[pos..nl];
        pos = nl + 1;
        if starts_with(line, "@@ ") {
            in_hunk = true;
            continue;
        }
        if starts_with(line, "Binary files ") || starts_with(line, "GIT binary patch") {
            is_bin_out = true;
            continue;
        }
        if starts_with(line, "diff --git ") {
            in_hunk = false;
            continue;
        }
        if in_hunk && line.len > 0 {
            if line[0] == '+' && !starts_with(line, "+++") {
                add_out = git_diff_ctx::safe_add_stat(add_out, 1);
            } else if line[0] == '-' && !starts_with(line, "---") {
                del_out = git_diff_ctx::safe_add_stat(del_out, 1);
            }
        }
    }
}

fn build_untracked_diff(rel_path: const u8[:], content: const u8[:],
                        diff_out: u8[>..]&, add_out: i64&, truncated_out: bool&) {
    diff_out.clear();
    add_out = 0;
    let cap = git_diff_ctx::clamp_preview_bytes(content.len, git_diff_ctx::MAX_UNTRACKED_PREVIEW_BYTES);
    truncated_out = content.len > cap;
    let slice = content[..cap];
    let nlines = count_lines_fast(slice);
    add_out = nlines;
    format(diff_out, "diff --git a/", rel_path, " b/", rel_path,
           "\nnew file mode 100644\n--- /dev/null\n+++ b/", rel_path, "\n");
    if nlines == 0 { return; }
    format(diff_out, "@@ -0,0 +1,", nlines, " @@\n");
    var pos: i64 = 0;
    while pos < slice.len {
        var nl = pos;
        while nl < slice.len && slice[nl] != '\n' { nl += 1; }
        diff_out.push('+');
        var end = nl;
        if end > pos && slice[end - 1] == '\r' { end -= 1; }
        diff_out.append(slice[pos..end]);
        diff_out.push('\n');
        pos = nl + 1;
    }
}

// GET /api/diff/file?project=<name>&dir=<path>&path=<rel>&scope=<unstaged|staged|untracked|commit|branch>&commit=<sha>&base=<ref>&ignoreWs=<0|1>&context=<3>&full=<0|1>
fn query_diff_file_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                        base_dir: const u8[:], rel_path: const u8[:], scope_str: const u8[:],
                        commit_sha: const u8[:], base_ref: const u8[:], ignore_ws: bool, ctx_req: i32, full_ctx: bool,
                        out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_safe_rel_path(rel_path) {
        out.append("{\"ok\":false,\"error\":\"invalid relative file path\"}");
        return 400;
    }
    let scope = git_diff_ctx::parse_scope(scope_str);
    if scope < 0 {
        out.append("{\"ok\":false,\"error\":\"invalid diff scope (expected: unstaged, staged, untracked, commit, branch)\"}");
        return 400;
    }
    if scope == git_diff_ctx::SCOPE_COMMIT && !git_diff_ctx::is_safe_commit_sha(commit_sha) {
        out.append("{\"ok\":false,\"error\":\"invalid commit sha\"}");
        return 400;
    }
    if scope == git_diff_ctx::SCOPE_BRANCH && !git_diff_ctx::is_safe_git_ref(base_ref) {
        out.append("{\"ok\":false,\"error\":\"invalid base branch/ref\"}");
        return 400;
    }

    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":");
        jesc(out, rerr[..]);
        out.append("}");
        return if rrc < 0 { 400 } else { 404 };
    }

    let eff_ctx = if full_ctx { git_diff_ctx::FULL_CONTEXT_LINES } else { git_diff_ctx::clamp_context_lines(ctx_req) };
    var diff_txt: u8[>..] = [];
    var add_n: i64 = 0;
    var del_n: i64 = 0;
    var is_bin = false;
    var truncated = false;

    if scope == git_diff_ctx::SCOPE_UNTRACKED {
        let full = val::path_join(repo_root[..], rel_path);
        let sk = stat_kind(full[..], false);
        if sk != 1 {
            out.append("{\"ok\":false,\"error\":\"untracked file not found or is not a regular file\"}");
            return 404;
        }
        var raw_file: u8[>..] = [];
        if !read_file(full[..], raw_file) {
            out.append("{\"ok\":false,\"error\":\"failed reading untracked file\"}");
            return 500;
        }
        if git_diff_ctx::is_probably_binary(raw_file[..]) {
            is_bin = true;
            format(diff_txt, "Binary file ", rel_path, " (", raw_file.len, " bytes)\n");
        } else {
            build_untracked_diff(rel_path, raw_file[..], diff_txt, add_n, truncated);
        }
    } else {
        var args: u8[>..] = [];
        var uflag: u8[>..] = [];
        format(uflag, "-U", eff_ctx);
        if scope == git_diff_ctx::SCOPE_COMMIT {
            k3s_admin::push_arg(args, "diff-tree");
            k3s_admin::push_arg(args, "--root");
            k3s_admin::push_arg(args, "-m");
            k3s_admin::push_arg(args, "--first-parent");
            k3s_admin::push_arg(args, "--no-commit-id");
            k3s_admin::push_arg(args, "-p");
            k3s_admin::push_arg(args, "--no-color");
            k3s_admin::push_arg(args, "--no-ext-diff");
            k3s_admin::push_arg(args, uflag[..]);
            if ignore_ws { k3s_admin::push_arg(args, "-w"); }
            k3s_admin::push_arg(args, commit_sha);
            k3s_admin::push_arg(args, "--");
            k3s_admin::push_arg(args, rel_path);
        } else if scope == git_diff_ctx::SCOPE_BRANCH {
            k3s_admin::push_arg(args, "diff");
            k3s_admin::push_arg(args, "--no-color");
            k3s_admin::push_arg(args, "--no-ext-diff");
            k3s_admin::push_arg(args, uflag[..]);
            if ignore_ws { k3s_admin::push_arg(args, "-w"); }
            k3s_admin::push_arg(args, base_ref);
            k3s_admin::push_arg(args, "--");
            k3s_admin::push_arg(args, rel_path);
        } else {
            k3s_admin::push_arg(args, "diff");
            if scope == git_diff_ctx::SCOPE_STAGED {
                k3s_admin::push_arg(args, "--cached");
            }
            k3s_admin::push_arg(args, "--no-color");
            k3s_admin::push_arg(args, "--no-ext-diff");
            k3s_admin::push_arg(args, uflag[..]);
            if ignore_ws { k3s_admin::push_arg(args, "-w"); }
            k3s_admin::push_arg(args, "--");
            k3s_admin::push_arg(args, rel_path);
        }
        var so: u8[>..] = []; var se: u8[>..] = [];
        let rc = run_git_ro(repo_root[..], args[..], so, se, 12000);
        if rc != 0 {
            out.append("{\"ok\":false,\"error\":");
            jesc(out, trim(se[..]));
            out.append("}");
            return 500;
        }
        let cap = git_diff_ctx::clamp_preview_bytes(so.len, git_diff_ctx::MAX_DIFF_BYTES);
        truncated = so.len > cap;
        diff_txt.append(so[..cap]);
        count_diff_add_del(diff_txt[..], add_n, del_n, is_bin);
    }

    let scope_label = if scope == git_diff_ctx::SCOPE_STAGED { "staged" }
                      else if scope == git_diff_ctx::SCOPE_UNTRACKED { "untracked" }
                      else if scope == git_diff_ctx::SCOPE_COMMIT { "commit" }
                      else if scope == git_diff_ctx::SCOPE_BRANCH { "branch" }
                      else { "unstaged" };

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"path\":"); jesc(out, rel_path);
    out.append(",\"scope\":"); jesc(out, scope_label);
    out.append(",\"commit\":"); jesc(out, commit_sha);
    format(out, ",\"ignoreWs\":", if ignore_ws { "true" } else { "false" },
           ",\"context\":", eff_ctx,
           ",\"fullContext\":", if full_ctx { "true" } else { "false" },
           ",\"binary\":", if is_bin { "true" } else { "false" },
           ",\"truncated\":", if truncated { "true" } else { "false" },
           ",\"additions\":", add_n,
           ",\"deletions\":", del_n,
           ",\"diff\":");
    jesc(out, diff_txt[..]);
    out.push('}');
    return 200;
}

fn next_sep(s: const u8[:], start: i64, sep: u8) -> i64 {
    var i = start;
    while i < s.len && s[i] != sep { i += 1; }
    return i;
}

// GET /api/diff/log?project=<name>&dir=<path>&limit=<50>&branch=<__all__|ref>&path=<relpath>
fn query_diff_log_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                       base_dir: const u8[:], limit_req: i32, branch_ref: const u8[:],
                       file_path: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    if file_path.len > 0 && !git_diff_ctx::is_safe_rel_path(file_path) {
        out.append("{\"ok\":false,\"error\":\"invalid file path\",\"commits\":[]}");
        return 400;
    }
    if branch_ref.len > 0 && branch_ref != "__all__" && !git_diff_ctx::is_safe_git_ref(branch_ref) {
        out.append("{\"ok\":false,\"error\":\"invalid branch ref\",\"commits\":[]}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":");
        jesc(out, rerr[..]);
        out.append(",\"commits\":[]}");
        return if rrc < 0 { 400 } else { 200 };
    }

    let lim = git_diff_ctx::clamp_log_limit(limit_req);
    var nflag: u8[>..] = [];
    format(nflag, "-n", lim);
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "log");
    k3s_admin::push_arg(args, nflag[..]);
    k3s_admin::push_arg(args, "--topo-order");
    k3s_admin::push_arg(args, "--date=unix");
    k3s_admin::push_arg(args, "--pretty=format:%H%x1f%h%x1f%P%x1f%an%x1f%at%x1f%D%x1f%s%x1e");
    if branch_ref == "__all__" && file_path.len == 0 {
        // Exclude internal refs/stash pseudo-commits from the branch/tag commit graph.
        k3s_admin::push_arg(args, "--branches");
        k3s_admin::push_arg(args, "--tags");
        k3s_admin::push_arg(args, "--remotes");
    } else if branch_ref.len > 0 && branch_ref != "__all__" {
        k3s_admin::push_arg(args, branch_ref);
    }
    if file_path.len > 0 {
        k3s_admin::push_arg(args, "--follow");
        k3s_admin::push_arg(args, "--");
        k3s_admin::push_arg(args, file_path);
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = run_git_ro(repo_root[..], args[..], so, se, 10000);

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"commits\":[");
    if rc == 0 && so.len > 0 {
        var pos: i64 = 0;
        var emitted: i32 = 0;
        while pos < so.len {
            let rec_end = next_sep(so[..], pos, 0x1e);
            var rec = so[pos..rec_end];
            pos = rec_end + 1;
            while rec.len > 0 && (rec[0] == '\n' || rec[0] == '\r') { rec = rec[1..]; }
            if rec.len == 0 { continue; }
            let f1 = next_sep(rec, 0, 0x1f);
            if f1 >= rec.len { continue; }
            let f2 = next_sep(rec, f1 + 1, 0x1f);
            if f2 >= rec.len { continue; }
            let f3 = next_sep(rec, f2 + 1, 0x1f);
            if f3 >= rec.len { continue; }
            let f4 = next_sep(rec, f3 + 1, 0x1f);
            if f4 >= rec.len { continue; }
            let f5 = next_sep(rec, f4 + 1, 0x1f);
            if f5 >= rec.len { continue; }
            let f6 = next_sep(rec, f5 + 1, 0x1f);
            if f6 >= rec.len { continue; }
            let sha = rec[..f1];
            let short_sha = rec[f1 + 1..f2];
            let parents_raw = trim(rec[f2 + 1..f3]);
            let author = rec[f3 + 1..f4];
            let ts_s = rec[f4 + 1..f5];
            let refs = rec[f5 + 1..f6];
            let subject = rec[f6 + 1..];
            var ts: i64 = 0;
            let tv, ok_t = parse_int(ts_s);
            if ok_t && tv > 0 { ts = tv; }
            if emitted > 0 { out.push(','); }
            emitted += 1;
            out.append("{\"sha\":"); jesc(out, sha);
            out.append(",\"shortSha\":"); jesc(out, short_sha);
            out.append(",\"parents\":[");
            var pp: i64 = 0;
            var pcnt: i32 = 0;
            while pp < parents_raw.len {
                while pp < parents_raw.len && parents_raw[pp] == ' ' { pp += 1; }
                let ps = pp;
                while pp < parents_raw.len && parents_raw[pp] != ' ' { pp += 1; }
                if pp > ps {
                    if pcnt > 0 { out.push(','); }
                    pcnt += 1;
                    jesc(out, parents_raw[ps..pp]);
                }
            }
            out.append("],\"author\":"); jesc(out, author);
            format(out, ",\"timestamp\":", ts, ",\"refs\":");
            jesc(out, refs);
            out.append(",\"subject\":"); jesc(out, subject);
            out.push('}');
        }
    }
    out.append("]}");
    return 200;
}

fn parse_commit_name_status_z(raw: const u8[:], files: CommitFileItem[>..]&) {
    files.clear();
    var pos: i64 = 0;
    while pos < raw.len {
        let s_end = next_sep(raw, pos, 0);
        if s_end >= raw.len { break; }
        let st = raw[pos..s_end];
        pos = s_end + 1;
        if st.len == 0 { continue; }
        let p1_end = next_sep(raw, pos, 0);
        let p1 = raw[pos..p1_end];
        pos = p1_end + 1;
        if st[0] == 'R' || st[0] == 'C' {
            let p2_end = next_sep(raw, pos, 0);
            let p2 = raw[pos..p2_end];
            pos = p2_end + 1;
            var code: u8[..7] = "";
            code.push(st[0]);
            files.push(CommitFileItem {
                status: code,
                path: kboot_ddd::clip(p2, 511),
                old_path: kboot_ddd::clip(p1, 511),
                ..
            });
        } else {
            var code: u8[..7] = "";
            code.push(st[0]);
            files.push(CommitFileItem {
                status: code,
                path: kboot_ddd::clip(p1, 511),
                ..
            });
        }
    }
}

fn apply_commit_numstat_z(raw: const u8[:], files: CommitFileItem[>..]&) {
    var pos: i64 = 0;
    while pos < raw.len {
        var t1 = pos;
        while t1 < raw.len && raw[t1] != '\t' && raw[t1] != 0 { t1 += 1; }
        if t1 >= raw.len || raw[t1] != '\t' { break; }
        let add_s = raw[pos..t1];
        var t2 = t1 + 1;
        while t2 < raw.len && raw[t2] != '\t' && raw[t2] != 0 { t2 += 1; }
        if t2 >= raw.len || raw[t2] != '\t' { break; }
        let del_s = raw[t1 + 1..t2];
        var pstart = t2 + 1;

        var fpath = raw[0..0];
        if pstart < raw.len && raw[pstart] == 0 {
            pstart += 1;
            let old_end = next_sep(raw, pstart, 0);
            let new_start = old_end + 1;
            let new_end = next_sep(raw, new_start, 0);
            fpath = raw[new_start..new_end];
            pos = new_end + 1;
        } else {
            let pend = next_sep(raw, pstart, 0);
            fpath = raw[pstart..pend];
            pos = pend + 1;
        }

        let is_bin = add_s == "-" || del_s == "-";
        var add_n: i64 = 0;
        var del_n: i64 = 0;
        if !is_bin {
            let av, ok_a = parse_int(add_s);
            let dv, ok_d = parse_int(del_s);
            if ok_a && av > 0 { add_n = av; }
            if ok_d && dv > 0 { del_n = dv; }
        }
        for i in files.len {
            if files[i].path[..] == fpath {
                files[i].additions = git_diff_ctx::safe_add_stat(files[i].additions, add_n);
                files[i].deletions = git_diff_ctx::safe_add_stat(files[i].deletions, del_n);
                if is_bin { files[i].binary = true; }
                break;
            }
        }
    }
}

// GET /api/diff/commit?project=<name>&dir=<path>&commit=<sha>
fn query_diff_commit_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                          base_dir: const u8[:], commit_sha: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_safe_commit_sha(commit_sha) {
        out.append("{\"ok\":false,\"error\":\"invalid commit sha\"}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":");
        jesc(out, rerr[..]);
        out.append("}");
        return if rrc < 0 { 400 } else { 404 };
    }

    var args: u8[>..] = [];
    var meta_out: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "show");
    k3s_admin::push_arg(args, "-s");
    k3s_admin::push_arg(args, "--date=unix");
    k3s_admin::push_arg(args, "--format=%H%x1f%h%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b");
    k3s_admin::push_arg(args, commit_sha);
    if run_git_ro(repo_root[..], args[..], meta_out, se, 6000) != 0 {
        out.append("{\"ok\":false,\"error\":");
        jesc(out, trim(se[..]));
        out.append("}");
        return 404;
    }

    let rec = meta_out[..];
    let f1 = next_sep(rec, 0, 0x1f);
    let f2 = next_sep(rec, if f1 < rec.len { f1 + 1 } else { rec.len }, 0x1f);
    let f3 = next_sep(rec, if f2 < rec.len { f2 + 1 } else { rec.len }, 0x1f);
    let f4 = next_sep(rec, if f3 < rec.len { f3 + 1 } else { rec.len }, 0x1f);
    let f5 = next_sep(rec, if f4 < rec.len { f4 + 1 } else { rec.len }, 0x1f);
    let f6 = next_sep(rec, if f5 < rec.len { f5 + 1 } else { rec.len }, 0x1f);
    let f7 = next_sep(rec, if f6 < rec.len { f6 + 1 } else { rec.len }, 0x1f);
    let sha = rec[..f1];
    let short_sha = if f1 < rec.len { rec[f1 + 1..f2] } else { "" };
    let author = if f2 < rec.len { rec[f2 + 1..f3] } else { "" };
    let email = if f3 < rec.len { rec[f3 + 1..f4] } else { "" };
    let ts_s = if f4 < rec.len { rec[f4 + 1..f5] } else { "" };
    let refs = if f5 < rec.len { rec[f5 + 1..f6] } else { "" };
    let subject = if f6 < rec.len { rec[f6 + 1..f7] } else { "" };
    let body_raw = if f7 < rec.len { trim(rec[f7 + 1..]) } else { "" };
    var ts: i64 = 0;
    let tv, ok_t = parse_int(ts_s);
    if ok_t && tv > 0 { ts = tv; }

    var ns_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff-tree");
    k3s_admin::push_arg(args, "--root");
    k3s_admin::push_arg(args, "-m");
    k3s_admin::push_arg(args, "--first-parent");
    k3s_admin::push_arg(args, "--no-commit-id");
    k3s_admin::push_arg(args, "-r");
    k3s_admin::push_arg(args, "--name-status");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, commit_sha);
    var files: CommitFileItem[>..] = [];
    if run_git_ro(repo_root[..], args[..], ns_out, se, 8000) == 0 {
        parse_commit_name_status_z(ns_out[..], files);
    }

    var num_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff-tree");
    k3s_admin::push_arg(args, "--root");
    k3s_admin::push_arg(args, "-m");
    k3s_admin::push_arg(args, "--first-parent");
    k3s_admin::push_arg(args, "--no-commit-id");
    k3s_admin::push_arg(args, "-r");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, commit_sha);
    if run_git_ro(repo_root[..], args[..], num_out, se, 8000) == 0 {
        apply_commit_numstat_z(num_out[..], files);
    }

    var tot_add: i64 = 0;
    var tot_del: i64 = 0;
    for i in files.len {
        tot_add = git_diff_ctx::safe_add_stat(tot_add, files[i].additions);
        tot_del = git_diff_ctx::safe_add_stat(tot_del, files[i].deletions);
    }

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"commit\":{\"sha\":"); jesc(out, sha);
    out.append(",\"shortSha\":"); jesc(out, short_sha);
    out.append(",\"author\":"); jesc(out, author);
    out.append(",\"email\":"); jesc(out, email);
    format(out, ",\"timestamp\":", ts, ",\"refs\":"); jesc(out, refs);
    out.append(",\"subject\":"); jesc(out, subject);
    out.append(",\"body\":"); jesc(out, body_raw);
    format(out, "},\"summary\":{\"totalFiles\":", files.len,
           ",\"additions\":", tot_add, ",\"deletions\":", tot_del, "},\"files\":[");
    for i in files.len {
        if i > 0 { out.push(','); }
        out.append("{\"status\":"); jesc(out, files[i].status[..]);
        out.append(",\"path\":"); jesc(out, files[i].path[..]);
        out.append(",\"oldPath\":"); jesc(out, files[i].old_path[..]);
        format(out, ",\"additions\":", files[i].additions,
               ",\"deletions\":", files[i].deletions,
               ",\"binary\":", if files[i].binary { "true" } else { "false" }, "}");
    }
    out.append("]}");
    return 200;
}

// Human-readable terminal summary for `kact diff [path] --stat [--log]`.
fn format_cli_stat(db: const kboot_orm::Db&, dir_param: const u8[:], show_log: bool,
                   log_limit: i32, out: u8[>..]&) -> i32 {
    out.clear();
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = resolve_repo_root(db, "", dir_param, ".", repo_root, rerr);
    if rrc != 0 {
        format(out, "kact diff: ", rerr[..], " (", repo_root[..], ")\n");
        return 1;
    }

    var branch: u8[>..] = [];
    var head_sha: u8[>..] = [];
    var ahead: i64 = 0;
    var behind: i64 = 0;
    read_branch_and_head(repo_root[..], branch, head_sha, ahead, behind);

    var args: u8[>..] = [];
    var porc_out: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "status");
    k3s_admin::push_arg(args, "--porcelain=v1");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, "-uall");
    let _ = run_git_ro(repo_root[..], args[..], porc_out, se, 10000);
    var items: StatusFileItem[>..] = [];
    parse_porcelain_z(porc_out[..], items);

    var unst_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    if run_git_ro(repo_root[..], args[..], unst_out, se, 10000) == 0 {
        apply_numstat_z(unst_out[..], false, items);
    }
    var stg_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff");
    k3s_admin::push_arg(args, "--cached");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    if run_git_ro(repo_root[..], args[..], stg_out, se, 10000) == 0 {
        apply_numstat_z(stg_out[..], true, items);
    }
    enrich_untracked_stats(repo_root[..], items);

    var sum = git_diff_ctx::DiffSummary { .. };
    for i in items.len {
        let ta = git_diff_ctx::safe_add_stat(items[i].additions, items[i].staged_additions);
        let td = git_diff_ctx::safe_add_stat(items[i].deletions, items[i].staged_deletions);
        git_diff_ctx::summary_add_file(sum, items[i].flags, ta, td);
    }

    format(out, "repo: ", repo_root[..], "\n");
    format(out, "branch: ", branch[..]);
    if head_sha.len > 0 { format(out, " @ ", head_sha[..]); }
    if ahead > 0 || behind > 0 { format(out, " (ahead ", ahead, ", behind ", behind, ")"); }
    out.append("  [read-only, --no-optional-locks]\n");
    format(out, "summary: ", sum.total_files, " files (staged ", sum.staged,
           ", unstaged ", sum.unstaged, ", untracked ", sum.untracked,
           ", conflicts ", sum.conflicts, ") +", sum.additions, " -", sum.deletions, "\n");
    if items.len == 0 {
        out.append("working tree clean\n");
    } else {
        for i in items.len {
            let ta = git_diff_ctx::safe_add_stat(items[i].additions, items[i].staged_additions);
            let td = git_diff_ctx::safe_add_stat(items[i].deletions, items[i].staged_deletions);
            out.append("  ");
            out.push(items[i].xy_x);
            out.push(items[i].xy_y);
            out.append("  ");
            out.append(items[i].path[..]);
            if items[i].binary {
                out.append("  (binary)\n");
            } else {
                format(out, "  +", ta, " -", td, "\n");
            }
        }
    }
    if show_log {
        let lim = git_diff_ctx::clamp_log_limit(log_limit);
        var nflag: u8[>..] = [];
        format(nflag, "-n", lim);
        args.clear();
        k3s_admin::push_arg(args, "log");
        k3s_admin::push_arg(args, nflag[..]);
        k3s_admin::push_arg(args, "--oneline");
        var lo: u8[>..] = [];
        if run_git_ro(repo_root[..], args[..], lo, se, 6000) == 0 && lo.len > 0 {
            out.append("\nrecent commits:\n");
            out.append(lo[..]);
        }
    }
    return 0;
}
