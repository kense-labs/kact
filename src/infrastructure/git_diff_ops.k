// Infrastructure Layer: Extended DiffCode Git Operations (Read-Only Graph/Refs/Compare/Blame/Stash/Blob/Search
// + CSRF-Guarded Interactive Stage/Unstage/Discard/Hunk-Line Patch/Commit/Amend/Undo/Checkout/Stash).

namespace git_diff_ops;

import std;
import os;
import json;
import base64;
import kboot_ddd;
import kboot_orm;
import src.val;
import src.domain.git_diff_ctx;
import .k3s_admin;
import .git_diff;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn next_sep(s: const u8[:], start: i64, sep: u8) -> i64 {
    var i = start;
    while i < s.len && s[i] != sep { i += 1; }
    return i;
}

fn extract_paths_array(root: json::Node?, paths_out: u8[..511][>..]&) -> bool {
    paths_out.clear();
    let arr = json::member(root, "paths");
    guard arr else {
        // Also support single `"path": "..."` convenience field
        let single, ok_s = json::as_string(json::member(root, "path"));
        if ok_s && single.len > 0 {
            if !git_diff_ctx::is_safe_rel_path(single) { return false; }
            paths_out.push(kboot_ddd::clip(single, 511));
        }
        return true;
    }
    var c = arr.first;
    while c {
        let p, ok = json::as_string(c);
        if !ok || !git_diff_ctx::is_safe_rel_path(p) { return false; }
        paths_out.push(kboot_ddd::clip(p, 511));
        c .= c.next;
    }
    return true;
}

// 1. GET /api/diff/refs?project=&dir= — Local branches, remote branches & tags.
fn query_diff_refs_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                        base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append(",\"branches\":[],\"remotes\":[],\"tags\":[]}");
        return if rrc < 0 { 400 } else { 200 };
    }

    var args: u8[>..] = [];
    var so: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "for-each-ref");
    k3s_admin::push_arg(args, "--sort=-committerdate");
    k3s_admin::push_arg(args, "--format=%(refname)%00%(refname:short)%00%(HEAD)%00%(objectname:short)%00%(upstream:short)%00%(committerdate:unix)%00%(contents:subject)%1e");
    k3s_admin::push_arg(args, "refs/heads");
    k3s_admin::push_arg(args, "refs/remotes");
    k3s_admin::push_arg(args, "refs/tags");
    let _ = git_diff::run_git_ro(repo_root[..], args[..], so, se, 6000);

    var branches_j: u8[>..] = [];
    var remotes_j: u8[>..] = [];
    var tags_j: u8[>..] = [];
    var bc: i32 = 0; var rc: i32 = 0; var tc: i32 = 0;

    var pos: i64 = 0;
    while pos < so.len {
        let rec_end = next_sep(so[..], pos, 0x1e);
        var rec = so[pos..rec_end];
        pos = rec_end + 1;
        while rec.len > 0 && (rec[0] == '\n' || rec[0] == '\r') { rec = rec[1..]; }
        if rec.len == 0 { continue; }
        let f1 = next_sep(rec, 0, 0);
        if f1 >= rec.len { continue; }
        let f2 = next_sep(rec, f1 + 1, 0);
        if f2 >= rec.len { continue; }
        let f3 = next_sep(rec, f2 + 1, 0);
        if f3 >= rec.len { continue; }
        let f4 = next_sep(rec, f3 + 1, 0);
        if f4 >= rec.len { continue; }
        let f5 = next_sep(rec, f4 + 1, 0);
        if f5 >= rec.len { continue; }
        let f6 = next_sep(rec, f5 + 1, 0);
        if f6 >= rec.len { continue; }

        let full_ref = rec[..f1];
        let short_name = rec[f1 + 1..f2];
        let head_mark = trim(rec[f2 + 1..f3]);
        let short_sha = rec[f3 + 1..f4];
        let upstream = rec[f4 + 1..f5];
        let ts_s = rec[f5 + 1..f6];
        let subject = trim(rec[f6 + 1..]);
        var ts: i64 = 0;
        let tv, okt = parse_int(ts_s);
        if okt && tv > 0 { ts = tv; }

        if starts_with(full_ref, "refs/heads/") {
            if bc > 0 { branches_j.push(','); }
            bc += 1;
            branches_j.append("{\"name\":"); jesc(branches_j, short_name);
            format(branches_j, ",\"current\":", if head_mark == "*" { "true" } else { "false" }, ",\"sha\":");
            jesc(branches_j, short_sha);
            branches_j.append(",\"upstream\":"); jesc(branches_j, upstream);
            format(branches_j, ",\"timestamp\":", ts, ",\"subject\":");
            jesc(branches_j, subject);
            branches_j.push('}');
        } else if starts_with(full_ref, "refs/remotes/") {
            if ends_with(short_name, "/HEAD") { continue; }
            if rc > 0 { remotes_j.push(','); }
            rc += 1;
            remotes_j.append("{\"name\":"); jesc(remotes_j, short_name);
            remotes_j.append(",\"sha\":"); jesc(remotes_j, short_sha);
            format(remotes_j, ",\"timestamp\":", ts, ",\"subject\":");
            jesc(remotes_j, subject);
            remotes_j.push('}');
        } else if starts_with(full_ref, "refs/tags/") {
            if tc > 0 { tags_j.push(','); }
            tc += 1;
            tags_j.append("{\"name\":"); jesc(tags_j, short_name);
            tags_j.append(",\"sha\":"); jesc(tags_j, short_sha);
            format(tags_j, ",\"timestamp\":", ts, ",\"subject\":");
            jesc(tags_j, subject);
            tags_j.push('}');
        }
    }

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"branches\":["); out.append(branches_j[..]);
    out.append("],\"remotes\":["); out.append(remotes_j[..]);
    out.append("],\"tags\":["); out.append(tags_j[..]);
    out.append("]}");
    return 200;
}

// 2. GET /api/diff/compare?project=&dir=&base=<ref> — Compare working tree + HEAD against another branch/tag.
fn query_diff_compare_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                           base_dir: const u8[:], base_ref: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_safe_git_ref(base_ref) {
        out.append("{\"ok\":false,\"error\":\"invalid base branch/ref\"}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return if rrc < 0 { 400 } else { 404 };
    }

    var args: u8[>..] = [];
    var ns_out: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "diff");
    k3s_admin::push_arg(args, "--name-status");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, base_ref);
    let rc1 = git_diff::run_git_ro(repo_root[..], args[..], ns_out, se, 10000);
    if rc1 != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }

    var files: git_diff::CommitFileItem[>..] = [];
    git_diff::parse_commit_name_status_z(ns_out[..], files);

    var num_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "diff");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, base_ref);
    if git_diff::run_git_ro(repo_root[..], args[..], num_out, se, 10000) == 0 {
        git_diff::apply_commit_numstat_z(num_out[..], files);
    }

    var mb_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "merge-base");
    k3s_admin::push_arg(args, base_ref);
    k3s_admin::push_arg(args, "HEAD");
    let _ = git_diff::run_git_ro(repo_root[..], args[..], mb_out, se, 4000);

    var tot_add: i64 = 0; var tot_del: i64 = 0;
    for i in files.len {
        tot_add = git_diff_ctx::safe_add_stat(tot_add, files[i].additions);
        tot_del = git_diff_ctx::safe_add_stat(tot_del, files[i].deletions);
    }

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"base\":"); jesc(out, base_ref);
    out.append(",\"mergeBase\":"); jesc(out, trim(mb_out[..]));
    format(out, ",\"summary\":{\"totalFiles\":", files.len,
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

struct BlameMeta {
    sha: u8[..47] = "",
    author: u8[..95] = "",
    timestamp: i64 = 0,
    summary: u8[..255] = "",
}

fn find_blame_meta(metas: const BlameMeta[:], sha: const u8[:]) -> i64 {
    for i in metas.len {
        if metas[i].sha[..] == sha { return i; }
    }
    return -1;
}

// 3. GET /api/diff/blame?project=&dir=&path=<rel>&commit=<opt_sha> — Line-by-line git blame annotation.
fn query_diff_blame_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                         base_dir: const u8[:], rel_path: const u8[:], commit_sha: const u8[:],
                         out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_safe_rel_path(rel_path) {
        out.append("{\"ok\":false,\"error\":\"invalid relative path\"}");
        return 400;
    }
    if commit_sha.len > 0 && !git_diff_ctx::is_safe_commit_sha(commit_sha) {
        out.append("{\"ok\":false,\"error\":\"invalid commit sha\"}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return if rrc < 0 { 400 } else { 404 };
    }

    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "blame");
    k3s_admin::push_arg(args, "--line-porcelain");
    if commit_sha.len > 0 {
        k3s_admin::push_arg(args, commit_sha);
    }
    k3s_admin::push_arg(args, "--");
    k3s_admin::push_arg(args, rel_path);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = git_diff::run_git_ro(repo_root[..], args[..], so, se, 12000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }

    var metas: BlameMeta[>..] = [];
    var lines_j: u8[>..] = [];
    var line_count: i64 = 0;
    var truncated = false;

    var cur_sha: u8[..47] = "";
    var cur_line_no: i64 = 0;
    var cur_author: u8[..95] = "";
    var cur_ts: i64 = 0;
    var cur_summary: u8[..255] = "";

    var pos: i64 = 0;
    while pos < so.len {
        var nl = pos;
        while nl < so.len && so[nl] != '\n' { nl += 1; }
        var ln = so[pos..nl];
        pos = nl + 1;
        if ln.len > 0 && ln[ln.len - 1] == '\r' { ln = ln[..ln.len - 1]; }

        if ln.len > 0 && ln[0] == '\t' {
            if line_count >= git_diff_ctx::MAX_BLAME_LINES {
                truncated = true;
                break;
            }
            let midx = find_blame_meta(metas[..], cur_sha[..]);
            if midx < 0 {
                metas.push(BlameMeta {
                    sha: cur_sha,
                    author: cur_author,
                    timestamp: cur_ts,
                    summary: cur_summary,
                });
            } else {
                if cur_author.len == 0 { cur_author = metas[midx].author; }
                if cur_ts == 0 { cur_ts = metas[midx].timestamp; }
                if cur_summary.len == 0 { cur_summary = metas[midx].summary; }
            }
            if line_count > 0 { lines_j.push(','); }
            line_count += 1;
            let short_end = if cur_sha.len >= 7 { 7 } else { cur_sha.len };
            format(lines_j, "{\"line\":", cur_line_no, ",\"sha\":");
            jesc(lines_j, cur_sha[..]);
            lines_j.append(",\"shortSha\":");
            jesc(lines_j, cur_sha[..short_end]);
            lines_j.append(",\"author\":");
            jesc(lines_j, cur_author[..]);
            format(lines_j, ",\"timestamp\":", cur_ts, ",\"summary\":");
            jesc(lines_j, cur_summary[..]);
            lines_j.append(",\"text\":");
            jesc(lines_j, ln[1..]);
            lines_j.push('}');
            cur_sha = "";
            cur_author = "";
            cur_ts = 0;
            cur_summary = "";
            continue;
        }
        if cur_sha.len == 0 && ln.len >= 40 {
            let sp1 = find(ln, " ");
            if sp1 >= 40 {
                cur_sha = kboot_ddd::clip(ln[..sp1], 47);
                let rest = ln[sp1 + 1..];
                let sp2 = find(rest, " ");
                if sp2 > 0 {
                    let rest2 = rest[sp2 + 1..];
                    let sp3 = find(rest2, " ");
                    let lno_s = if sp3 > 0 { rest2[..sp3] } else { rest2 };
                    let v, ok = parse_int(lno_s);
                    if ok { cur_line_no = v; }
                }
            }
            continue;
        }
        if starts_with(ln, "author ") {
            cur_author = kboot_ddd::clip(ln[7..], 95);
        } else if starts_with(ln, "author-time ") {
            let v, ok = parse_int(trim(ln[12..]));
            if ok { cur_ts = v; }
        } else if starts_with(ln, "summary ") {
            cur_summary = kboot_ddd::clip(ln[8..], 255);
        }
    }

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"path\":"); jesc(out, rel_path);
    format(out, ",\"truncated\":", if truncated { "true" } else { "false" },
           ",\"totalLines\":", line_count, ",\"lines\":[");
    out.append(lines_j[..]);
    out.append("]}");
    return 200;
}

// 4. GET /api/diff/stashes?project=&dir= — List git stashes.
fn query_diff_stashes_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                           base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append(",\"stashes\":[]}");
        return if rrc < 0 { 400 } else { 200 };
    }

    var args: u8[>..] = [];
    var so: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "stash");
    k3s_admin::push_arg(args, "list");
    k3s_admin::push_arg(args, "--pretty=format:%gd%x1f%H%x1f%h%x1f%at%x1f%gs%x1e");
    let rc = git_diff::run_git_ro(repo_root[..], args[..], so, se, 6000);

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"stashes\":[");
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
            let sref = rec[..f1];
            let sha = rec[f1 + 1..f2];
            let short_sha = rec[f2 + 1..f3];
            let ts_s = rec[f3 + 1..f4];
            let msg = rec[f4 + 1..];
            var ts: i64 = 0;
            let tv, okt = parse_int(ts_s);
            if okt && tv > 0 { ts = tv; }
            if emitted > 0 { out.push(','); }
            emitted += 1;
            out.append("{\"ref\":"); jesc(out, sref);
            out.append(",\"sha\":"); jesc(out, sha);
            out.append(",\"shortSha\":"); jesc(out, short_sha);
            format(out, ",\"timestamp\":", ts, ",\"message\":");
            jesc(out, msg);
            out.push('}');
        }
    }
    out.append("]}");
    return 200;
}

// 5. GET /api/diff/stash-show?project=&dir=&ref=stash@{0}&path=<opt> — Inspect stash files & diff.
fn query_diff_stash_show_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                              base_dir: const u8[:], stash_ref: const u8[:], rel_path: const u8[:],
                              out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_safe_stash_ref(stash_ref) {
        out.append("{\"ok\":false,\"error\":\"invalid stash ref (expected stash@{N})\"}");
        return 400;
    }
    if rel_path.len > 0 && !git_diff_ctx::is_safe_rel_path(rel_path) {
        out.append("{\"ok\":false,\"error\":\"invalid relative path\"}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return if rrc < 0 { 400 } else { 404 };
    }

    var args: u8[>..] = [];
    var ns_out: u8[>..] = []; var se: u8[>..] = [];
    k3s_admin::push_arg(args, "stash");
    k3s_admin::push_arg(args, "show");
    k3s_admin::push_arg(args, "--include-untracked");
    k3s_admin::push_arg(args, "--name-status");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, stash_ref);
    let rc1 = git_diff::run_git_ro(repo_root[..], args[..], ns_out, se, 8000);
    if rc1 != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 404;
    }
    var files: git_diff::CommitFileItem[>..] = [];
    git_diff::parse_commit_name_status_z(ns_out[..], files);

    var num_out: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "stash");
    k3s_admin::push_arg(args, "show");
    k3s_admin::push_arg(args, "--include-untracked");
    k3s_admin::push_arg(args, "--numstat");
    k3s_admin::push_arg(args, "-z");
    k3s_admin::push_arg(args, stash_ref);
    if git_diff::run_git_ro(repo_root[..], args[..], num_out, se, 8000) == 0 {
        git_diff::apply_commit_numstat_z(num_out[..], files);
    }

    var diff_out: u8[>..] = [];
    args.clear();
    if rel_path.len > 0 {
        // `git stash show -p` rejects `-- <path>` in Git; use `git diff <stash>^1 <stash> -- <path>`
        // and fall back to `<stash>^3:<path>` for untracked files saved with `stash push -u`.
        var p1_ref: u8[>..] = [];
        format(p1_ref, stash_ref, "^1");
        k3s_admin::push_arg(args, "diff");
        k3s_admin::push_arg(args, "--no-color");
        k3s_admin::push_arg(args, "--no-ext-diff");
        k3s_admin::push_arg(args, p1_ref[..]);
        k3s_admin::push_arg(args, stash_ref);
        k3s_admin::push_arg(args, "--");
        k3s_admin::push_arg(args, rel_path);
        let _ = git_diff::run_git_ro(repo_root[..], args[..], diff_out, se, 10000);
        if diff_out.len == 0 {
            var p3_spec: u8[>..] = [];
            format(p3_spec, stash_ref, "^3:", rel_path);
            var raw_u: u8[>..] = [];
            args.clear();
            k3s_admin::push_arg(args, "show");
            k3s_admin::push_arg(args, p3_spec[..]);
            if git_diff::run_git_ro(repo_root[..], args[..], raw_u, se, 8000) == 0 && !git_diff_ctx::is_probably_binary(raw_u[..]) {
                var uadd: i64 = 0; var utrunc = false;
                git_diff::build_untracked_diff(rel_path, raw_u[..], diff_out, uadd, utrunc);
            }
        }
    } else {
        k3s_admin::push_arg(args, "stash");
        k3s_admin::push_arg(args, "show");
        k3s_admin::push_arg(args, "-p");
        k3s_admin::push_arg(args, "--include-untracked");
        k3s_admin::push_arg(args, "--no-color");
        k3s_admin::push_arg(args, stash_ref);
        let _ = git_diff::run_git_ro(repo_root[..], args[..], diff_out, se, 10000);
    }
    let cap = git_diff_ctx::clamp_preview_bytes(diff_out.len, git_diff_ctx::MAX_DIFF_BYTES);
    var add_n: i64 = 0; var del_n: i64 = 0; var is_bin = false;
    git_diff::count_diff_add_del(diff_out[..cap], add_n, del_n, is_bin);

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"ref\":"); jesc(out, stash_ref);
    out.append(",\"path\":"); jesc(out, rel_path);
    format(out, ",\"additions\":", add_n, ",\"deletions\":", del_n, ",\"binary\":", if is_bin { "true" } else { "false" }, ",\"files\":[");
    for i in files.len {
        if i > 0 { out.push(','); }
        out.append("{\"status\":"); jesc(out, files[i].status[..]);
        out.append(",\"path\":"); jesc(out, files[i].path[..]);
        out.append(",\"oldPath\":"); jesc(out, files[i].old_path[..]);
        format(out, ",\"additions\":", files[i].additions,
               ",\"deletions\":", files[i].deletions,
               ",\"binary\":", if files[i].binary { "true" } else { "false" }, "}");
    }
    out.append("],\"diff\":"); jesc(out, diff_out[..cap]);
    out.push('}');
    return 200;
}

// 6. GET /api/diff/blob?project=&dir=&path=<rel>&rev=<WORKTREE|INDEX|HEAD|sha>&mode=<auto|text|base64>
// Powers Image Diff (before/after base64 images) & Markdown Live Preview.
fn query_diff_blob_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                        base_dir: const u8[:], rel_path: const u8[:], rev_str: const u8[:],
                        mode_str: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_safe_rel_path(rel_path) {
        out.append("{\"ok\":false,\"error\":\"invalid relative path\"}");
        return 400;
    }
    let rev_kind = git_diff_ctx::parse_blob_rev(rev_str);
    if rev_kind < 0 {
        out.append("{\"ok\":false,\"error\":\"invalid blob rev\"}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return if rrc < 0 { 400 } else { 404 };
    }

    var raw: u8[>..] = [];
    var exists = false;
    if rev_kind == git_diff_ctx::BLOB_WORKTREE {
        let full = val::path_join(repo_root[..], rel_path);
        if stat_kind(full[..], false) == 1 && read_file(full[..], raw) {
            exists = true;
        }
    } else {
        var obj_spec: u8[>..] = [];
        if rev_kind == git_diff_ctx::BLOB_INDEX {
            format(obj_spec, ":", rel_path);
        } else if rev_kind == git_diff_ctx::BLOB_HEAD {
            format(obj_spec, "HEAD:", rel_path);
        } else {
            format(obj_spec, rev_str, ":", rel_path);
        }
        var args: u8[>..] = [];
        var se: u8[>..] = [];
        k3s_admin::push_arg(args, "show");
        k3s_admin::push_arg(args, obj_spec[..]);
        if git_diff::run_git_ro(repo_root[..], args[..], raw, se, 8000) == 0 {
            exists = true;
        }
    }

    let img_mime = git_diff_ctx::image_mime_for_path(rel_path);
    let as_b64 = mode_str == "base64" || (mode_str != "text" && img_mime.len > 0);
    let mime = if img_mime.len > 0 { img_mime } else { "text/plain" };

    if !exists {
        out.append("{\"ok\":true,\"exists\":false,\"path\":"); jesc(out, rel_path);
        out.append(",\"rev\":"); jesc(out, if rev_str.len > 0 { rev_str } else { "WORKTREE" });
        out.append(",\"mime\":"); jesc(out, mime);
        out.append(",\"encoding\":\"none\",\"bytes\":0,\"data\":\"\"}");
        return 200;
    }

    if as_b64 {
        let cap = git_diff_ctx::clamp_preview_bytes(raw.len, git_diff_ctx::MAX_IMAGE_BLOB_BYTES);
        let trunc = raw.len > cap;
        var b64: u8[>..] = [];
        base64::encode(b64, raw[..cap]);
        out.append("{\"ok\":true,\"exists\":true,\"path\":"); jesc(out, rel_path);
        out.append(",\"rev\":"); jesc(out, if rev_str.len > 0 { rev_str } else { "WORKTREE" });
        out.append(",\"mime\":"); jesc(out, mime);
        format(out, ",\"encoding\":\"base64\",\"bytes\":", raw.len,
               ",\"truncated\":", if trunc { "true" } else { "false" }, ",\"data\":");
        jesc(out, b64[..]);
        out.push('}');
        return 200;
    }

    let is_bin = git_diff_ctx::is_probably_binary(raw[..]);
    let cap = git_diff_ctx::clamp_preview_bytes(raw.len, git_diff_ctx::MAX_UNTRACKED_PREVIEW_BYTES);
    let trunc = raw.len > cap;
    out.append("{\"ok\":true,\"exists\":true,\"path\":"); jesc(out, rel_path);
    out.append(",\"rev\":"); jesc(out, if rev_str.len > 0 { rev_str } else { "WORKTREE" });
    out.append(",\"mime\":"); jesc(out, mime);
    format(out, ",\"encoding\":\"utf8\",\"binary\":", if is_bin { "true" } else { "false" },
           ",\"bytes\":", raw.len, ",\"truncated\":", if trunc { "true" } else { "false" }, ",\"data\":");
    jesc(out, if is_bin { "" } else { raw[..cap] });
    out.push('}');
    return 200;
}

// 7. GET /api/diff/search?project=&dir=&q=<query>&scope=<repo|changes> — Lock-free repo/changed-files grep.
fn query_diff_search_json(db: const kboot_orm::Db&, project_name: const u8[:], dir_param: const u8[:],
                          base_dir: const u8[:], query_str: const u8[:], scope_str: const u8[:],
                          out: u8[>..]&) -> i32 {
    out.clear();
    if !git_diff_ctx::is_valid_search_query_len(query_str.len) || git_diff::has_ctrl_chars(query_str) {
        out.append("{\"ok\":false,\"error\":\"invalid search query (1-128 chars)\",\"matches\":[]}");
        return 400;
    }
    var repo_root: u8[>..] = [];
    var rerr: u8[>..] = [];
    let rrc = git_diff::resolve_repo_root(db, project_name, dir_param, base_dir, repo_root, rerr);
    if rrc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append(",\"matches\":[]}");
        return if rrc < 0 { 400 } else { 200 };
    }

    let only_changes = scope_str == "changes";
    var changed_paths: u8[..511][>..] = [];
    if only_changes {
        var sargs: u8[>..] = [];
        var porc: u8[>..] = []; var se: u8[>..] = [];
        k3s_admin::push_arg(sargs, "status");
        k3s_admin::push_arg(sargs, "--porcelain=v1");
        k3s_admin::push_arg(sargs, "-z");
        k3s_admin::push_arg(sargs, "-uall");
        if git_diff::run_git_ro(repo_root[..], sargs[..], porc, se, 6000) == 0 {
            var items: git_diff::StatusFileItem[>..] = [];
            git_diff::parse_porcelain_z(porc[..], items);
            for i in items.len {
                if git_diff_ctx::is_safe_rel_path(items[i].path[..]) && changed_paths.len < 64 {
                    changed_paths.push(items[i].path);
                }
            }
        }
        if changed_paths.len == 0 {
            out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
            out.append(",\"query\":"); jesc(out, query_str);
            out.append(",\"scope\":\"changes\",\"matches\":[]}");
            return 200;
        }
    }

    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "grep");
    k3s_admin::push_arg(args, "-n");
    k3s_admin::push_arg(args, "-I");
    k3s_admin::push_arg(args, "-i");
    k3s_admin::push_arg(args, "-F");
    k3s_admin::push_arg(args, "--max-count=30");
    k3s_admin::push_arg(args, "--untracked");
    k3s_admin::push_arg(args, "-e");
    k3s_admin::push_arg(args, query_str);
    if only_changes {
        k3s_admin::push_arg(args, "--");
        for i in changed_paths.len {
            k3s_admin::push_arg(args, changed_paths[i][..]);
        }
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    let _ = git_diff::run_git_ro(repo_root[..], args[..], so, se, 8000);

    out.append("{\"ok\":true,\"repoRoot\":"); jesc(out, repo_root[..]);
    out.append(",\"query\":"); jesc(out, query_str);
    out.append(",\"scope\":"); jesc(out, if only_changes { "changes" } else { "repo" });
    out.append(",\"matches\":[");
    var pos: i64 = 0;
    var emitted: i32 = 0;
    while pos < so.len && emitted < 150 {
        var nl = pos;
        while nl < so.len && so[nl] != '\n' { nl += 1; }
        var ln = so[pos..nl];
        pos = nl + 1;
        if ln.len > 0 && ln[ln.len - 1] == '\r' { ln = ln[..ln.len - 1]; }
        if ln.len == 0 { continue; }
        let c1 = find(ln, ":");
        if c1 <= 0 || c1 + 1 >= ln.len { continue; }
        let rest = ln[c1 + 1..];
        let c2 = find(rest, ":");
        if c2 <= 0 { continue; }
        let fp = ln[..c1];
        let lno_s = rest[..c2];
        let txt = rest[c2 + 1..];
        let lno, ok = parse_int(lno_s);
        if !ok { continue; }
        if emitted > 0 { out.push(','); }
        emitted += 1;
        out.append("{\"path\":"); jesc(out, fp);
        format(out, ",\"line\":", lno, ",\"text\":");
        let tcap = if txt.len > 300 { 300 } else { txt.len };
        jesc(out, txt[..tcap]);
        out.push('}');
    }
    out.append("]}");
    return 200;
}

// ---- Mutating Operations (POST /api/diff/* — CSRF/Origin/Host/X-Kact-Control protected by control_api) ----

// 8. POST /api/diff/stage — { project?, dir?, paths?: [...], all?: bool }
fn post_stage_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let all_b, oka = json::as_bool(json::member(root, "all"));
    var paths: u8[..511][>..] = [];
    if !extract_paths_array(root, paths) {
        out.append("{\"ok\":false,\"error\":\"invalid relative path in paths\"}");
        return 400;
    }
    if !(oka && all_b) && paths.len == 0 {
        out.append("{\"ok\":false,\"error\":\"paths or all=true required\"}");
        return 400;
    }
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "add");
    if oka && all_b {
        k3s_admin::push_arg(args, "-A");
    } else {
        k3s_admin::push_arg(args, "--");
        for i in paths.len { k3s_admin::push_arg(args, paths[i][..]); }
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }
    format(out, "{\"ok\":true,\"staged\":", if oka && all_b { -1 } else { paths.len }, "}");
    return 200;
}

// 9. POST /api/diff/unstage — { project?, dir?, paths?: [...], all?: bool }
fn post_unstage_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let all_b, oka = json::as_bool(json::member(root, "all"));
    var paths: u8[..511][>..] = [];
    if !extract_paths_array(root, paths) {
        out.append("{\"ok\":false,\"error\":\"invalid relative path in paths\"}");
        return 400;
    }
    if !(oka && all_b) && paths.len == 0 {
        out.append("{\"ok\":false,\"error\":\"paths or all=true required\"}");
        return 400;
    }
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "reset");
    k3s_admin::push_arg(args, "-q");
    k3s_admin::push_arg(args, "HEAD");
    if !(oka && all_b) {
        k3s_admin::push_arg(args, "--");
        for i in paths.len { k3s_admin::push_arg(args, paths[i][..]); }
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    var rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
    if rc != 0 {
        // Fallback for unborn HEAD (no commits yet)
        args.clear();
        k3s_admin::push_arg(args, "rm");
        k3s_admin::push_arg(args, "--cached");
        k3s_admin::push_arg(args, "-q");
        if oka && all_b {
            k3s_admin::push_arg(args, "-r");
            k3s_admin::push_arg(args, ".");
        } else {
            k3s_admin::push_arg(args, "--");
            for i in paths.len { k3s_admin::push_arg(args, paths[i][..]); }
        }
        rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
    }
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }
    format(out, "{\"ok\":true,\"unstaged\":", if oka && all_b { -1 } else { paths.len }, "}");
    return 200;
}

// 10. POST /api/diff/discard — { project?, dir?, paths: [...], untracked?: bool }
fn post_discard_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let unt_b, oku = json::as_bool(json::member(root, "untracked"));
    var paths: u8[..511][>..] = [];
    if !extract_paths_array(root, paths) || paths.len == 0 {
        out.append("{\"ok\":false,\"error\":\"valid paths required\"}");
        return 400;
    }
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }
    if oku && unt_b {
        for i in paths.len {
            let full = val::path_join(repo_root[..], paths[i][..]);
            if stat_kind(full[..], false) == 1 {
                if !delete_file(full[..]) {
                    out.append("{\"ok\":false,\"error\":\"failed deleting untracked file\"}");
                    return 500;
                }
            }
        }
        format(out, "{\"ok\":true,\"discarded\":", paths.len, ",\"untracked\":true}");
        return 200;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "checkout");
    k3s_admin::push_arg(args, "--");
    for i in paths.len { k3s_admin::push_arg(args, paths[i][..]); }
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }
    format(out, "{\"ok\":true,\"discarded\":", paths.len, "}");
    return 200;
}

// 11. POST /api/diff/apply-patch — { project?, dir?, action: "stage"|"unstage"|"discard", patch: "..." }
// Powers Hunk-level & Line-level Stage / Unstage / Rollback (DiffCode's signature granular control).
fn post_apply_patch_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let act_s, _ = json::as_string(json::member(root, "action"));
    let patch_s, _ = json::as_string(json::member(root, "patch"));
    let act = git_diff_ctx::parse_patch_action(act_s);
    if act < 0 {
        out.append("{\"ok\":false,\"error\":\"invalid patch action (expected: stage, unstage, discard)\"}");
        return 400;
    }
    if !git_diff_ctx::is_valid_patch_size(patch_s.len) {
        out.append("{\"ok\":false,\"error\":\"invalid or empty patch payload\"}");
        return 400;
    }
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "apply");
    if act == git_diff_ctx::PATCH_STAGE {
        k3s_admin::push_arg(args, "--cached");
    } else if act == git_diff_ctx::PATCH_UNSTAGE {
        k3s_admin::push_arg(args, "--cached");
        k3s_admin::push_arg(args, "-R");
    } else {
        k3s_admin::push_arg(args, "-R");
    }
    k3s_admin::push_arg(args, "--unidiff-zero");
    k3s_admin::push_arg(args, "--whitespace=nowarn");
    k3s_admin::push_arg(args, "-");
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = git_diff::run_git_rw(repo_root[..], args[..], patch_s, so, se, 10000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }
    out.append("{\"ok\":true,\"action\":"); jesc(out, act_s); out.push('}');
    return 200;
}

// 12. POST /api/diff/commit — { project?, dir?, message, amend?: bool, undoLast?: bool }
fn post_commit_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let msg, _ = json::as_string(json::member(root, "message"));
    let amend_b, oka = json::as_bool(json::member(root, "amend"));
    let undo_b, oku = json::as_bool(json::member(root, "undoLast"));
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }

    var args: u8[>..] = [];
    var so: u8[>..] = []; var se: u8[>..] = [];
    if oku && undo_b {
        k3s_admin::push_arg(args, "reset");
        k3s_admin::push_arg(args, "--soft");
        k3s_admin::push_arg(args, "HEAD~1");
        let rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
        if rc != 0 {
            out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
            return 400;
        }
        out.append("{\"ok\":true,\"undone\":true}");
        return 200;
    }

    let trimmed = trim(msg);
    if !git_diff_ctx::is_valid_commit_msg_len(trimmed.len) {
        out.append("{\"ok\":false,\"error\":\"commit message required (1-16384 bytes)\"}");
        return 400;
    }
    k3s_admin::push_arg(args, "commit");
    if oka && amend_b { k3s_admin::push_arg(args, "--amend"); }
    k3s_admin::push_arg(args, "-F");
    k3s_admin::push_arg(args, "-");
    let rc = git_diff::run_git_rw(repo_root[..], args[..], trimmed, so, se, 20000);
    if rc != 0 {
        let err_txt = if trim(se[..]).len > 0 { trim(se[..]) } else { trim(so[..]) };
        out.append("{\"ok\":false,\"error\":"); jesc(out, err_txt); out.append("}");
        return 400;
    }
    var sha_so: u8[>..] = [];
    args.clear();
    k3s_admin::push_arg(args, "rev-parse");
    k3s_admin::push_arg(args, "--short");
    k3s_admin::push_arg(args, "HEAD");
    let _ = git_diff::run_git_ro(repo_root[..], args[..], sha_so, se, 3000);
    out.append("{\"ok\":true,\"sha\":"); jesc(out, trim(sha_so[..]));
    format(out, ",\"amended\":", if oka && amend_b { "true" } else { "false" }, "}");
    return 200;
}

// 13. POST /api/diff/checkout — { project?, dir?, branch, create?: bool }
fn post_checkout_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let branch, _ = json::as_string(json::member(root, "branch"));
    let create_b, okc = json::as_bool(json::member(root, "create"));
    if !git_diff_ctx::is_safe_git_ref(branch) {
        out.append("{\"ok\":false,\"error\":\"invalid branch name\"}");
        return 400;
    }
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "checkout");
    if okc && create_b { k3s_admin::push_arg(args, "-b"); }
    k3s_admin::push_arg(args, branch);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.append("}");
        return 400;
    }
    out.append("{\"ok\":true,\"branch\":"); jesc(out, branch);
    format(out, ",\"created\":", if okc && create_b { "true" } else { "false" }, "}");
    return 200;
}

// 14. POST /api/diff/stash — { project?, dir?, action: "push"|"apply"|"pop"|"drop", ref?, message?, includeUntracked? }
fn post_stash_json(db: const kboot_orm::Db&, root: json::Node?, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let pj, _ = json::as_string(json::member(root, "project"));
    let dr, _ = json::as_string(json::member(root, "dir"));
    let act_s, _ = json::as_string(json::member(root, "action"));
    let sref, _ = json::as_string(json::member(root, "ref"));
    let msg, _ = json::as_string(json::member(root, "message"));
    let inc_u, oku = json::as_bool(json::member(root, "includeUntracked"));
    let act = git_diff_ctx::parse_stash_action(act_s);
    if act < 0 {
        out.append("{\"ok\":false,\"error\":\"invalid stash action (expected: push, apply, pop, drop)\"}");
        return 400;
    }
    if act != git_diff_ctx::STASH_PUSH && !git_diff_ctx::is_safe_stash_ref(sref) {
        out.append("{\"ok\":false,\"error\":\"valid stash@{N} ref required\"}");
        return 400;
    }
    if msg.len > 256 || git_diff::has_ctrl_chars(msg) {
        out.append("{\"ok\":false,\"error\":\"invalid stash message\"}");
        return 400;
    }
    var repo_root: u8[>..] = []; var rerr: u8[>..] = [];
    if git_diff::resolve_repo_root(db, pj, dr, base_dir, repo_root, rerr) != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, rerr[..]); out.append("}");
        return 400;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "stash");
    if act == git_diff_ctx::STASH_PUSH {
        k3s_admin::push_arg(args, "push");
        if oku && inc_u { k3s_admin::push_arg(args, "-u"); }
        if trim(msg).len > 0 {
            k3s_admin::push_arg(args, "-m");
            k3s_admin::push_arg(args, trim(msg));
        }
    } else if act == git_diff_ctx::STASH_APPLY {
        k3s_admin::push_arg(args, "apply");
        k3s_admin::push_arg(args, sref);
    } else if act == git_diff_ctx::STASH_POP {
        k3s_admin::push_arg(args, "pop");
        k3s_admin::push_arg(args, sref);
    } else {
        k3s_admin::push_arg(args, "drop");
        k3s_admin::push_arg(args, sref);
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = git_diff::run_git_rw(repo_root[..], args[..], "", so, se, 10000);
    if rc != 0 {
        let err_txt = if trim(se[..]).len > 0 { trim(se[..]) } else { trim(so[..]) };
        out.append("{\"ok\":false,\"error\":"); jesc(out, err_txt); out.append("}");
        return 400;
    }
    out.append("{\"ok\":true,\"action\":"); jesc(out, act_s); out.push('}');
    return 200;
}
