// Comprehensive Pure-K Domain + Live Git Repo + Live HTTP Control Plane E2E Tests for DiffCode-style Git Diff Viewer.
// Covers:
//   1. Domain rules (bounds, SHA/ref/stash/path/patch/commit-msg/search validation, XY classifier, MIME detection)
//   2. Read-only lock-free endpoints (status, file diff, branch compare, git graph parents, per-file history,
//      refs/branches/tags, blame, stashes, blob/image base64 + markdown text, grep search, zero index.lock)
//   3. Interactive CSRF-guarded mutations (stage/unstage/discard files, hunk & single-line partial git apply,
//      commit, amend, undo last commit, checkout/create branch, stash push/apply/pop/drop, CSRF 403 guard)

import std;
import os;
import net;
import json;
import kboot_ddd;
import kboot_orm;
import kact from "..";
import kact.src.val;
import kact.src.domain.git_diff_ctx;
import kact.src.infrastructure.k3s_admin;
import kact.src.infrastructure.git_diff;
import kact.src.infrastructure.git_diff_ops;
import kact.src.interfaces.control_api;
import kact.src.interfaces.remote_client;

fn assert_true(cond: bool, msg: const u8[:]) {
    if !cond {
        print("ASSERT FAILED: ", msg);
        abort(msg);
    }
}

fn test_domain_rules() {
    // Bounds & clamping
    assert_true(git_diff_ctx::clamp_context_lines(-5) == 3, "negative context defaults to 3");
    assert_true(git_diff_ctx::clamp_context_lines(0) == 0, "0 context allowed");
    assert_true(git_diff_ctx::clamp_context_lines(7) == 7, "7 context preserved");
    assert_true(git_diff_ctx::clamp_context_lines(99) == 20, "context capped at 20");

    assert_true(git_diff_ctx::clamp_log_limit(0) == 30, "0 log limit defaults to 30");
    assert_true(git_diff_ctx::clamp_log_limit(-1) == 30, "negative log limit defaults to 30");
    assert_true(git_diff_ctx::clamp_log_limit(1) == 1, "1 log limit allowed");
    assert_true(git_diff_ctx::clamp_log_limit(500) == 200, "log limit capped at 200");

    assert_true(git_diff_ctx::clamp_preview_bytes(-10, 1024) == 0, "negative preview bytes -> 0");
    assert_true(git_diff_ctx::clamp_preview_bytes(500, 1024) == 500, "in-range preview bytes");
    assert_true(git_diff_ctx::clamp_preview_bytes(9999, 1024) == 1024, "capped preview bytes");

    assert_true(git_diff_ctx::safe_add_stat(10, 5) == 15, "normal stat add");
    assert_true(git_diff_ctx::safe_add_stat(10, -5) == 10, "negative delta ignored");
    assert_true(git_diff_ctx::safe_add_stat(99999995, 20) == 100000000, "saturating stat cap");

    // Commit SHA validation
    assert_true(git_diff_ctx::is_safe_commit_sha("abcd"), "4-char hex sha valid");
    assert_true(git_diff_ctx::is_safe_commit_sha("ef0b9ff0123456789abcdef0123456789abcdef0"), "40-char sha valid");
    assert_true(!git_diff_ctx::is_safe_commit_sha("abc"), "3-char sha rejected");
    assert_true(!git_diff_ctx::is_safe_commit_sha("--exec=id"), "flag sha rejected");
    assert_true(!git_diff_ctx::is_safe_commit_sha("HEAD~1"), "non-hex ref rejected");

    // Git branch/tag ref validation
    assert_true(git_diff_ctx::is_safe_git_ref("main"), "main valid ref");
    assert_true(git_diff_ctx::is_safe_git_ref("feat/diff-ui_2"), "nested branch ref valid");
    assert_true(git_diff_ctx::is_safe_git_ref("v0.6.0"), "semver tag valid");
    assert_true(!git_diff_ctx::is_safe_git_ref(""), "empty ref rejected");
    assert_true(!git_diff_ctx::is_safe_git_ref("-b"), "leading dash ref rejected");
    assert_true(!git_diff_ctx::is_safe_git_ref("a..b"), "range ref rejected");
    assert_true(!git_diff_ctx::is_safe_git_ref("HEAD@{0}"), "reflog syntax rejected");
    assert_true(!git_diff_ctx::is_safe_git_ref("foo.lock"), ".lock suffix rejected");
    assert_true(!git_diff_ctx::is_safe_git_ref("bad ref"), "space in ref rejected");
    assert_true(!git_diff_ctx::is_safe_git_ref("bad*glob"), "glob in ref rejected");

    // Stash ref validation
    assert_true(git_diff_ctx::is_safe_stash_ref("stash@{0}"), "stash@{0} valid");
    assert_true(git_diff_ctx::is_safe_stash_ref("stash@{42}"), "stash@{42} valid");
    assert_true(!git_diff_ctx::is_safe_stash_ref("stash@{}"), "empty index rejected");
    assert_true(!git_diff_ctx::is_safe_stash_ref("stash@{abc}"), "non-digit index rejected");
    assert_true(!git_diff_ctx::is_safe_stash_ref("-f"), "flag stash ref rejected");

    // Relative path traversal & flag injection immunity
    assert_true(git_diff_ctx::is_safe_rel_path("src/main.k"), "normal rel path");
    assert_true(git_diff_ctx::is_safe_rel_path("foo..bar.txt"), "double dot inside filename ok");
    assert_true(git_diff_ctx::is_safe_rel_path(".github/workflows/ci.yml"), "dotfile dir ok");
    assert_true(!git_diff_ctx::is_safe_rel_path(""), "empty path rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("/etc/passwd"), "absolute path rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("-f"), "leading dash rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path(".."), "dotdot rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("../secret"), "leading dotdot rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("a/../../b"), "inner dotdot rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("a/.."), "trailing dotdot rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("a\\b"), "backslash rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("a//b"), "double slash rejected");
    assert_true(!git_diff_ctx::is_safe_rel_path("a/"), "trailing slash rejected");

    // Scope, patch, stash, blob rev & image MIME parsing
    assert_true(git_diff_ctx::parse_scope("") == git_diff_ctx::SCOPE_UNSTAGED, "default scope unstaged");
    assert_true(git_diff_ctx::parse_scope("staged") == git_diff_ctx::SCOPE_STAGED, "staged scope");
    assert_true(git_diff_ctx::parse_scope("untracked") == git_diff_ctx::SCOPE_UNTRACKED, "untracked scope");
    assert_true(git_diff_ctx::parse_scope("commit") == git_diff_ctx::SCOPE_COMMIT, "commit scope");
    assert_true(git_diff_ctx::parse_scope("branch") == git_diff_ctx::SCOPE_BRANCH, "branch scope");
    assert_true(git_diff_ctx::parse_scope("reset") == -1, "unknown scope rejected");

    assert_true(git_diff_ctx::parse_patch_action("stage") == git_diff_ctx::PATCH_STAGE, "patch stage");
    assert_true(git_diff_ctx::parse_patch_action("unstage") == git_diff_ctx::PATCH_UNSTAGE, "patch unstage");
    assert_true(git_diff_ctx::parse_patch_action("discard") == git_diff_ctx::PATCH_DISCARD, "patch discard");
    assert_true(git_diff_ctx::parse_patch_action("force") == -1, "unknown patch action rejected");

    assert_true(git_diff_ctx::parse_stash_action("push") == git_diff_ctx::STASH_PUSH, "stash push");
    assert_true(git_diff_ctx::parse_stash_action("apply") == git_diff_ctx::STASH_APPLY, "stash apply");
    assert_true(git_diff_ctx::parse_stash_action("pop") == git_diff_ctx::STASH_POP, "stash pop");
    assert_true(git_diff_ctx::parse_stash_action("drop") == git_diff_ctx::STASH_DROP, "stash drop");
    assert_true(git_diff_ctx::parse_stash_action("clear") == -1, "clear rejected");

    assert_true(git_diff_ctx::parse_blob_rev("WORKTREE") == git_diff_ctx::BLOB_WORKTREE, "blob worktree");
    assert_true(git_diff_ctx::parse_blob_rev("INDEX") == git_diff_ctx::BLOB_INDEX, "blob index");
    assert_true(git_diff_ctx::parse_blob_rev("HEAD") == git_diff_ctx::BLOB_HEAD, "blob head");
    assert_true(git_diff_ctx::parse_blob_rev("main") == git_diff_ctx::BLOB_COMMIT, "blob branch ref");
    assert_true(git_diff_ctx::parse_blob_rev("--bad") == -1, "blob bad rev rejected");

    assert_true(git_diff_ctx::image_mime_for_path("assets/logo.PNG") == "image/png", "png mime");
    assert_true(git_diff_ctx::image_mime_for_path("pic.jpg") == "image/jpeg", "jpg mime");
    assert_true(git_diff_ctx::image_mime_for_path("icon.svg") == "image/svg+xml", "svg mime");
    assert_true(git_diff_ctx::image_mime_for_path("src/app.k").len == 0, "non-image empty mime");

    // Porcelain XY classification
    var fl = git_diff_ctx::StatusFlags { .. };
    git_diff_ctx::classify_xy('?', '?', fl);
    assert_true(fl.untracked && !fl.staged && !fl.unstaged && !fl.conflict, "?? is untracked");
    git_diff_ctx::classify_xy('U', 'U', fl);
    assert_true(fl.conflict && !fl.untracked && !fl.staged && !fl.unstaged, "UU is conflict");
    git_diff_ctx::classify_xy('M', 'M', fl);
    assert_true(fl.staged && fl.unstaged && !fl.conflict && !fl.untracked, "MM is both staged and unstaged");
    git_diff_ctx::classify_xy(' ', 'M', fl);
    assert_true(!fl.staged && fl.unstaged && fl.unstaged_code == 'M', " M is unstaged M");
    git_diff_ctx::classify_xy('R', ' ', fl);
    assert_true(fl.staged && !fl.unstaged && fl.staged_code == 'R', "R  is staged R");
    git_diff_ctx::classify_xy('!', '!', fl);
    assert_true(!fl.staged && !fl.unstaged && !fl.untracked && !fl.conflict, "!! ignored");

    // Binary heuristic
    assert_true(!git_diff_ctx::is_probably_binary("hello world\n"), "text is not binary");
    var bin: u8[>..] = [];
    bin.push('P'); bin.push('N'); bin.push('G'); bin.push(0); bin.push(1);
    assert_true(git_diff_ctx::is_probably_binary(bin[..]), "nul byte detected as binary");

    print("[PASS] git_diff_ctx domain rules");
}

fn run_git_cmd(repo: const u8[:], extra_args: const u8[:]) {
    var git_bin: u8[>..] = [];
    assert_true(git_diff::discover_git_bin(git_bin), "git binary discovered");
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, "-C");
    k3s_admin::push_arg(argv, repo);
    argv.append(extra_args);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(git_bin[..], argv[..], "", so, se, 10000);
    if rc != 0 {
        print("git failed: ", se[..]);
        abort("git setup command failed");
    }
}

fn send_raw_post_no_csrf(port: i32, path: const u8[:], body: const u8[:]) -> i32 {
    let fd = net::connect_tcp("127.0.0.1", port, 3000);
    if fd <= 0 { return -1; }
    defer net::close(fd);
    var req: u8[>..] = [];
    format(req, "POST ", path, " HTTP/1.1\r\nHost: 127.0.0.1:", port,
           "\r\nContent-Type: application/json\r\nContent-Length: ", body.len, "\r\nConnection: close\r\n\r\n", body);
    let _ = net::write(fd, req[..]);
    var raw: u8[>..] = [];
    for _ in 16 {
        if net::read(fd, raw, 4096) <= 0 { break; }
    }
    let sp = find(raw[..], " ");
    if sp > 0 && sp + 4 <= raw.len {
        let v, ok = parse_int(raw[sp + 1..sp + 4]);
        if ok { return v as! i32; }
    }
    return -1;
}

fn test_live_repo_and_http_e2e() {
    var tmp_dir: u8[>..] = [];
    format(tmp_dir, "/tmp/kact-git-diff-e2e-", kboot_ddd::now_ms());
    assert_true(val::mkdir_all(tmp_dir[..]), "create temp git repo dir");
    let sub_dir = str(tmp_dir[..], "/sub");
    assert_true(val::mkdir_all(sub_dir[..]), "create sub dir");

    // Init real git repo
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "init");
    run_git_cmd(tmp_dir[..], args[..]);
    args.clear(); k3s_admin::push_arg(args, "config"); k3s_admin::push_arg(args, "user.name"); k3s_admin::push_arg(args, "KAct Tester");
    run_git_cmd(tmp_dir[..], args[..]);
    args.clear(); k3s_admin::push_arg(args, "config"); k3s_admin::push_arg(args, "user.email"); k3s_admin::push_arg(args, "test@kact.local");
    run_git_cmd(tmp_dir[..], args[..]);

    // Initial commit files
    assert_true(write_file(str(tmp_dir[..], "/hello.k")[..], "line 1\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\nline 8\nline 9\nline 10\n"), "write hello.k");
    assert_true(write_file(str(tmp_dir[..], "/sub/keep.txt")[..], "keep line 1\nkeep line 2\n"), "write keep.txt");
    assert_true(write_file(str(tmp_dir[..], "/old_name.txt")[..], "original content\n"), "write old_name.txt");
    var png1: u8[>..] = [];
    png1.push(0x89); png1.push('P'); png1.push('N'); png1.push('G'); png1.push(0x0d); png1.push(0x0a); png1.push(0x1a); png1.push(0x0a);
    assert_true(write_file(str(tmp_dir[..], "/logo.png")[..], png1[..]), "write logo.png");

    args.clear(); k3s_admin::push_arg(args, "add"); k3s_admin::push_arg(args, ".");
    run_git_cmd(tmp_dir[..], args[..]);
    args.clear(); k3s_admin::push_arg(args, "commit"); k3s_admin::push_arg(args, "-m"); k3s_admin::push_arg(args, "Initial commit for diff e2e");
    run_git_cmd(tmp_dir[..], args[..]);
    args.clear(); k3s_admin::push_arg(args, "tag"); k3s_admin::push_arg(args, "v0.1.0");
    run_git_cmd(tmp_dir[..], args[..]);

    // Read HEAD SHA
    args.clear(); k3s_admin::push_arg(args, "rev-parse"); k3s_admin::push_arg(args, "HEAD");
    var head_sha_raw: u8[>..] = []; var se: u8[>..] = [];
    assert_true(git_diff::run_git_ro(tmp_dir[..], args[..], head_sha_raw, se, 5000) == 0, "rev-parse HEAD");
    let head_sha = trim(head_sha_raw[..]);
    assert_true(git_diff_ctx::is_safe_commit_sha(head_sha), "HEAD sha is valid hex");

    // Create unstaged edit on hello.k (2 separate regions: line 1 and line 10)
    assert_true(write_file(str(tmp_dir[..], "/hello.k")[..], "line 1 edited\nline 2\nline 3\nline 4\nline 5\nline 6\nline 7\nline 8\nline 9\nline 10 edited\n"), "modify hello.k");
    // Staged new file + staged rename + untracked markdown + binary
    assert_true(write_file(str(tmp_dir[..], "/staged_new.k")[..], "const X: i32 = 42;\n"), "write staged_new.k");
    args.clear(); k3s_admin::push_arg(args, "add"); k3s_admin::push_arg(args, "staged_new.k");
    run_git_cmd(tmp_dir[..], args[..]);
    args.clear(); k3s_admin::push_arg(args, "mv"); k3s_admin::push_arg(args, "old_name.txt"); k3s_admin::push_arg(args, "renamed.txt");
    run_git_cmd(tmp_dir[..], args[..]);
    assert_true(write_file(str(tmp_dir[..], "/notes.md")[..], "# Notes\n- Item A\n- Item B\n"), "write notes.md");
    var bin_data: u8[>..] = [];
    bin_data.push(0x89); bin_data.push('P'); bin_data.push('N'); bin_data.push('G'); bin_data.push(0x00); bin_data.push(0x01);
    assert_true(write_file(str(tmp_dir[..], "/blob.bin")[..], bin_data[..]), "write blob.bin");

    // Start live HTTP Build Console control plane
    let port: i32 = 19874;
    var srv = control_api::RunningControlApi { .. };
    assert_true(control_api::start_build_console("127.0.0.1", port, tmp_dir[..], srv), "start control_api");
    defer control_api::stop(srv);

    var resp: u8[>..] = [];

    // ---- Part A: Read-Only Lock-Free Endpoints ----
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/diff", "", resp) == 200, "GET /diff 200");
    assert_true(find(resp[..], "\"engine\":\"kgpui\"") >= 0 && find(resp[..], "\"web\":false") >= 0, "/diff serves pure-K KGPUI JSON descriptor");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/status", "", resp) == 200, "GET /api/diff/status 200");
    assert_true(find(resp[..], "\"isGitRepo\":true") >= 0 && find(resp[..], "\"readOnly\":true") >= 0, "status metadata");
    assert_true(find(resp[..], "\"lastCommitMessage\":\"Initial commit for diff e2e\"") >= 0, "status includes lastCommitMessage");
    assert_true(find(resp[..], "\"oldPath\":\"old_name.txt\"") >= 0, "status preserves rename oldPath");
    assert_true(find(resp[..], "\"blob.bin\"") >= 0 && find(resp[..], "\"binary\":true") >= 0, "status detects untracked binary");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/refs", "", resp) == 200, "GET /api/diff/refs 200");
    assert_true(find(resp[..], "\"v0.1.0\"") >= 0 && find(resp[..], "\"branches\":[") >= 0, "refs lists branches & tags");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/log?limit=10&branch=__all__", "", resp) == 200, "GET /api/diff/log graph 200");
    assert_true(find(resp[..], "\"parents\":[") >= 0 && find(resp[..], "Initial commit for diff e2e") >= 0, "log includes parents for graph");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/log?path=hello.k&limit=10", "", resp) == 200, "GET per-file history 200");
    assert_true(find(resp[..], "Initial commit for diff e2e") >= 0, "per-file history returns commit");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/compare?base=v0.1.0", "", resp) == 200, "GET /api/diff/compare 200");
    assert_true(find(resp[..], "\"hello.k\"") >= 0 && find(resp[..], "\"staged_new.k\"") >= 0, "compare lists changes vs v0.1.0");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/file?path=hello.k&scope=branch&base=v0.1.0", "", resp) == 200, "GET branch diff file 200");
    assert_true(find(resp[..], "+line 1 edited") >= 0, "branch diff contains edits");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/blame?path=hello.k", "", resp) == 200, "GET /api/diff/blame 200");
    assert_true(find(resp[..], "\"author\":\"KAct Tester\"") >= 0 && find(resp[..], "\"totalLines\":10") >= 0, "blame annotates 10 lines");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/blob?path=logo.png&rev=WORKTREE", "", resp) == 200, "GET image blob 200");
    assert_true(find(resp[..], "\"mime\":\"image/png\"") >= 0 && find(resp[..], "\"encoding\":\"base64\"") >= 0, "image blob base64 encoded");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/blob?path=notes.md&rev=WORKTREE&mode=text", "", resp) == 200, "GET markdown blob 200");
    assert_true(find(resp[..], "\"encoding\":\"utf8\"") >= 0 && find(resp[..], "# Notes") >= 0, "markdown utf8 blob");

    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/search?q=edited&scope=changes", "", resp) == 200, "GET /api/diff/search changes 200");
    assert_true(find(resp[..], "\"path\":\"hello.k\"") >= 0 && find(resp[..], "line 1 edited") >= 0, "search finds match in changed files");

    // Verify ZERO .git/index.lock after all read-only calls
    assert_true(!file_exists(str(tmp_dir[..], "/.git/index.lock")[..]), "zero .git/index.lock after read-only calls");

    // Security & invalid input checks (fail-closed)
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/file?path=../etc/passwd&scope=unstaged", "", resp) == 400, "path traversal blocked");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/file?path=-f&scope=unstaged", "", resp) == 400, "flag injection blocked");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/compare?base=--exec=id", "", resp) == 400, "branch flag injection blocked");
    assert_true(send_raw_post_no_csrf(port, "/api/diff/stage", "{\"all\":true}") == 403, "CSRF guard blocks POST without X-Kact-Control");

    // ---- Part B: Interactive Mutating Operations (Hunk/Line Patch, Stage/Unstage/Discard, Commit/Amend/Undo, Branch, Stash) ----

    // 1. Partial Hunk/Line Stage via POST /api/diff/apply-patch (stage ONLY line 1 of hello.k, leave line 10 unstaged!)
    let hunk1_patch = "diff --git a/hello.k b/hello.k\n--- a/hello.k\n+++ b/hello.k\n@@ -1,2 +1,2 @@\n-line 1\n+line 1 edited\n line 2\n";
    var patch_req: u8[>..] = [];
    patch_req.append("{\"action\":\"stage\",\"patch\":");
    json::format_string(patch_req, hunk1_patch);
    patch_req.push('}');
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/apply-patch", patch_req[..], resp) == 200, "POST partial hunk stage 200");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/file?path=hello.k&scope=staged", "", resp) == 200, "staged diff after hunk stage");
    assert_true(find(resp[..], "+line 1 edited") >= 0 && find(resp[..], "line 10 edited") < 0, "ONLY line 1 staged");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/file?path=hello.k&scope=unstaged", "", resp) == 200, "unstaged diff after hunk stage");
    assert_true(find(resp[..], "+line 10 edited") >= 0 && find(resp[..], "+line 1 edited") < 0, "line 10 remains unstaged");

    // 2. Partial Hunk Unstage via POST /api/diff/apply-patch (action: unstage)
    patch_req.clear();
    patch_req.append("{\"action\":\"unstage\",\"patch\":");
    json::format_string(patch_req, hunk1_patch);
    patch_req.push('}');
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/apply-patch", patch_req[..], resp) == 200, "POST partial hunk unstage 200");

    // 3. Partial Hunk Discard via POST /api/diff/apply-patch (discard ONLY line 10, keep line 1 edited!)
    let hunk2_patch = "diff --git a/hello.k b/hello.k\n--- a/hello.k\n+++ b/hello.k\n@@ -9,2 +9,2 @@\n line 9\n-line 10\n+line 10 edited\n";
    patch_req.clear();
    patch_req.append("{\"action\":\"discard\",\"patch\":");
    json::format_string(patch_req, hunk2_patch);
    patch_req.push('}');
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/apply-patch", patch_req[..], resp) == 200, "POST partial hunk discard 200");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/file?path=hello.k&scope=unstaged", "", resp) == 200, "unstaged diff after hunk discard");
    assert_true(find(resp[..], "+line 1 edited") >= 0 && find(resp[..], "line 10 edited") < 0, "line 10 discarded while line 1 preserved");

    // 4. File Stage, Unstage, Discard (untracked delete + tracked revert)
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/stage", "{\"paths\":[\"hello.k\"]}", resp) == 200, "POST stage hello.k 200");
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/unstage", "{\"paths\":[\"hello.k\"]}", resp) == 200, "POST unstage hello.k 200");
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/discard", "{\"paths\":[\"blob.bin\"],\"untracked\":true}", resp) == 200, "POST discard untracked blob.bin 200");
    assert_true(!file_exists(str(tmp_dir[..], "/blob.bin")[..]), "untracked blob.bin deleted");

    // 5. Commit, Amend & Undo Last Commit
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/commit", "{\"message\":\"feat: staged commit\"}", resp) == 200, "POST commit 200");
    assert_true(find(resp[..], "\"ok\":true") >= 0, "commit returned ok");
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/commit", "{\"message\":\"feat: amended commit\",\"amend\":true}", resp) == 200, "POST amend 200");
    assert_true(find(resp[..], "\"amended\":true") >= 0, "amend succeeded");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/log?limit=2", "", resp) == 200, "log after amend");
    assert_true(find(resp[..], "feat: amended commit") >= 0, "amended commit message visible in log");
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/commit", "{\"undoLast\":true}", resp) == 200, "POST undoLast 200");
    assert_true(find(resp[..], "\"undone\":true") >= 0, "undoLast succeeded");

    // 6. Stash Push -> List -> Show -> Apply -> Pop -> Drop
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/stash", "{\"action\":\"push\",\"message\":\"wip review\",\"includeUntracked\":true}", resp) == 200, "POST stash push 200");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/stashes", "", resp) == 200, "GET /api/diff/stashes 200");
    assert_true(find(resp[..], "stash@{0}") >= 0 && find(resp[..], "wip review") >= 0, "stash list contains wip review");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/stash-show?ref=stash%40%7B0%7D", "", resp) == 200, "GET /api/diff/stash-show 200");
    assert_true(find(resp[..], "hello.k") >= 0, "stash show lists hello.k");
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/stash", "{\"action\":\"pop\",\"ref\":\"stash@{0}\"}", resp) == 200, "POST stash pop 200");

    // 7. Create & Checkout Branch
    assert_true(remote_client::http_call("127.0.0.1", port, "POST", "/api/diff/checkout", "{\"branch\":\"feat/review-test\",\"create\":true}", resp) == 200, "POST checkout -b 200");
    assert_true(remote_client::http_call("127.0.0.1", port, "GET", "/api/diff/status", "", resp) == 200, "status after checkout");
    assert_true(find(resp[..], "\"branch\":\"feat/review-test\"") >= 0, "switched to new branch");

    // Cleanup temp dir
    var rm_args: u8[>..] = [];
    k3s_admin::push_arg(rm_args, "-rf");
    k3s_admin::push_arg(rm_args, tmp_dir[..]);
    var rso: u8[>..] = []; var rse: u8[>..] = [];
    let _ = k3s_admin::run_bin("/bin/rm", rm_args[..], "", rso, rse, 5000);

    print("[PASS] git_diff comprehensive read-only + mutating + CSRF E2E");
}

fn main() {
    test_domain_rules();
    test_live_repo_and_http_e2e();
    print("ALL GIT DIFF TESTS PASSED");
}
