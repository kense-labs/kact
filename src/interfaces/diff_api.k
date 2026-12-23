// Interfaces Layer: Dedicated HTTP Router for DiffCode Local Git Diff & History APIs (`/api/diff/*`).
// All GET routes are strictly read-only (`--no-optional-locks`); all POST routes are invoked
// only after `control_api::is_control_post_authorized` (Host + Origin + JSON + X-Kact-Control).

namespace diff_api;

import std;
import json;
import kboot_ddd;
import kboot_orm;
import src.infrastructure.build_store;
import src.infrastructure.git_diff;
import src.infrastructure.git_diff_ops;

fn hex_nibble(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return (c - '0') as! i32; }
    if c >= 'a' && c <= 'f' { return (c - 'a' + 10) as! i32; }
    if c >= 'A' && c <= 'F' { return (c - 'A' + 10) as! i32; }
    return -1;
}

fn url_decode(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    var i: i64 = 0;
    while i < raw.len {
        if raw[i] == '%' && i + 2 < raw.len {
            let hi = hex_nibble(raw[i + 1]);
            let lo = hex_nibble(raw[i + 2]);
            if hi >= 0 && lo >= 0 {
                out.push(((hi << 4) | lo) as! u8);
                i += 3;
                continue;
            }
        } else if raw[i] == '+' {
            out.push(' ');
            i += 1;
            continue;
        }
        out.push(raw[i]);
        i += 1;
    }
}

fn query_param(qs: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < qs.len {
        var amp = pos;
        while amp < qs.len && qs[amp] != '&' { amp += 1; }
        let part = qs[pos..amp];
        let eq = find(part, "=");
        if eq > 0 && part[..eq] == key {
            url_decode(part[eq + 1..], out);
            return true;
        }
        pos = amp + 1;
    }
    return false;
}

// Dispatch `GET /api/diff/*`. Returns HTTP status code (> 0) if handled, or 0 if path is unknown.
fn handle_get(base_dir: const u8[:], path: const u8[:], qs: const u8[:], bout: u8[>..]&) -> i32 {
    bout.clear();
    var bdb, berr = build_store::open_build_db();
    if kboot_ddd::is_err(berr) {
        bout.append("{\"ok\":false,\"error\":\"failed opening build.db\"}");
        return 500;
    }
    defer kboot_orm::db_close(bdb);

    var pj: u8[>..] = []; var dr: u8[>..] = [];
    let _ = query_param(qs, "project", pj);
    let _ = query_param(qs, "dir", dr);

    if path == "/api/diff/status" {
        return git_diff::query_diff_status_json(bdb, pj[..], dr[..], base_dir, bout);
    }
    if path == "/api/diff/file" {
        var fp: u8[>..] = []; var sc: u8[>..] = []; var cm: u8[>..] = []; var bs: u8[>..] = [];
        var ws: u8[>..] = []; var cx: u8[>..] = []; var fl: u8[>..] = [];
        let _ = query_param(qs, "path", fp);
        let _ = query_param(qs, "scope", sc);
        let _ = query_param(qs, "commit", cm);
        let _ = query_param(qs, "base", bs);
        let _ = query_param(qs, "ignoreWs", ws);
        let _ = query_param(qs, "context", cx);
        let _ = query_param(qs, "full", fl);
        var ctx_n: i32 = 3;
        if cx.len > 0 {
            let v, ok = parse_int(cx[..]);
            if ok { ctx_n = v as! i32; }
        }
        let ignore_ws = ws[..] == "1" || ws[..] == "true";
        let full_ctx = fl[..] == "1" || fl[..] == "true";
        return git_diff::query_diff_file_json(bdb, pj[..], dr[..], base_dir,
                                              fp[..], sc[..], cm[..], bs[..], ignore_ws, ctx_n, full_ctx, bout);
    }
    if path == "/api/diff/log" {
        var lm: u8[>..] = []; var br: u8[>..] = []; var fp: u8[>..] = [];
        var lim_n: i32 = 50;
        if query_param(qs, "limit", lm) {
            let v, ok = parse_int(lm[..]);
            if ok { lim_n = v as! i32; }
        }
        let _ = query_param(qs, "branch", br);
        let _ = query_param(qs, "path", fp);
        return git_diff::query_diff_log_json(bdb, pj[..], dr[..], base_dir, lim_n, br[..], fp[..], bout);
    }
    if path == "/api/diff/commit" {
        var cm: u8[>..] = [];
        let _ = query_param(qs, "commit", cm);
        return git_diff::query_diff_commit_json(bdb, pj[..], dr[..], base_dir, cm[..], bout);
    }
    if path == "/api/diff/refs" {
        return git_diff_ops::query_diff_refs_json(bdb, pj[..], dr[..], base_dir, bout);
    }
    if path == "/api/diff/compare" {
        var bs: u8[>..] = [];
        let _ = query_param(qs, "base", bs);
        return git_diff_ops::query_diff_compare_json(bdb, pj[..], dr[..], base_dir, bs[..], bout);
    }
    if path == "/api/diff/blame" {
        var fp: u8[>..] = []; var cm: u8[>..] = [];
        let _ = query_param(qs, "path", fp);
        let _ = query_param(qs, "commit", cm);
        return git_diff_ops::query_diff_blame_json(bdb, pj[..], dr[..], base_dir, fp[..], cm[..], bout);
    }
    if path == "/api/diff/stashes" {
        return git_diff_ops::query_diff_stashes_json(bdb, pj[..], dr[..], base_dir, bout);
    }
    if path == "/api/diff/stash-show" {
        var sr: u8[>..] = []; var fp: u8[>..] = [];
        let _ = query_param(qs, "ref", sr);
        let _ = query_param(qs, "path", fp);
        return git_diff_ops::query_diff_stash_show_json(bdb, pj[..], dr[..], base_dir, sr[..], fp[..], bout);
    }
    if path == "/api/diff/blob" {
        var fp: u8[>..] = []; var rv: u8[>..] = []; var md: u8[>..] = [];
        let _ = query_param(qs, "path", fp);
        let _ = query_param(qs, "rev", rv);
        let _ = query_param(qs, "mode", md);
        return git_diff_ops::query_diff_blob_json(bdb, pj[..], dr[..], base_dir, fp[..], rv[..], md[..], bout);
    }
    if path == "/api/diff/search" {
        var q: u8[>..] = []; var sc: u8[>..] = [];
        let _ = query_param(qs, "q", q);
        let _ = query_param(qs, "scope", sc);
        return git_diff_ops::query_diff_search_json(bdb, pj[..], dr[..], base_dir, q[..], sc[..], bout);
    }
    return 0;
}

// Dispatch `POST /api/diff/*`. Returns HTTP status code (> 0) if handled, or 0 if path is unknown.
fn handle_post(bdb: const kboot_orm::Db&, base_dir: const u8[:], path: const u8[:],
               root: json::Node?, bout: u8[>..]&) -> i32 {
    bout.clear();
    if path == "/api/diff/stage" { return git_diff_ops::post_stage_json(bdb, root, base_dir, bout); }
    if path == "/api/diff/unstage" { return git_diff_ops::post_unstage_json(bdb, root, base_dir, bout); }
    if path == "/api/diff/discard" { return git_diff_ops::post_discard_json(bdb, root, base_dir, bout); }
    if path == "/api/diff/apply-patch" { return git_diff_ops::post_apply_patch_json(bdb, root, base_dir, bout); }
    if path == "/api/diff/commit" { return git_diff_ops::post_commit_json(bdb, root, base_dir, bout); }
    if path == "/api/diff/checkout" { return git_diff_ops::post_checkout_json(bdb, root, base_dir, bout); }
    if path == "/api/diff/stash" { return git_diff_ops::post_stash_json(bdb, root, base_dir, bout); }
    return 0;
}
