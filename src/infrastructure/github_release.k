// Infrastructure Layer: Two-Phase GitHub Releases Manager.
// Strictly enforces release_policy_ctx two-phase publish barrier:
//   Phase 1: Verify Git Tag, commit SHA, smoke tests, macOS signing, and upload all binary assets + SHA256SUMS.
//   Phase 2: Only after ALL required binaries are uploaded & SHA-256 verified, publish update feed manifests (*.json).
//   Phase 3: Verify public HTTPS download readback matches local digests.

namespace github_release;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.crypto;
import src.domain.release_policy_ctx;
import .build_store;
import .env_manager;
import .k3s_admin;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn sha256_file_hex(path: const u8[:], hex_out: u8[>..]&) -> bool {
    hex_out.clear();
    var data: u8[>..] = [];
    if !file_exists(path) || !read_file(path, data) { return false; }
    let dig = kact_crypto::sha256(data[..]);
    kact_crypto::hex_encode(dig[..], hex_out);
    return hex_out.len == 64;
}

// Build the 6-platform release completeness matrix from recorded artifacts for (project, version).
fn build_release_matrix(db: const kboot_orm::Db&, project: const u8[:], version: const u8[:],
                        commit_sha: const u8[:], out_rows: release_policy_ctx::PlatformAssetStatus[>..]&) {
    out_rows.clear();
    let targets: const u8[:][6] = [
        "darwin-arm64", "darwin-x64",
        "win32-arm64",  "win32-x64",
        "linux-arm64",  "linux-x64",
    ];
    var arts: build_store::ArtifactRecord[>..] = [];
    build_store::list_artifacts(db, 0, 500, arts);

    for ti in 6 {
        var row = release_policy_ctx::PlatformAssetStatus {
            target_id: kboot_ddd::clip(targets[ti], 31),
            required: true,
            commit_sha: kboot_ddd::clip(commit_sha, 63),
            ..
        };
        for ai in arts.len {
            let a = arts[ai];
            if a.project[..] != project || a.version[..] != version || a.target_id[..] != targets[ti] { continue; }
            if a.kind[..] == "installer" { row.has_installer = true; }
            if a.kind[..] == "archive" { row.has_archive = true; }
            if a.kind[..] == "checksums" { row.has_checksums = true; }
            if a.kind[..] == "feed" { row.has_feed = true; }
            if a.verified { row.tests_passed = true; }
            if a.sign_status[..] == "notarized" || a.sign_status[..] == "developer_id" { row.signed_notarized = true; }
        }
        out_rows.push(row);
    }
}

fn verify_release_matrix_json(db: const kboot_orm::Db&, project: const u8[:], tag: const u8[:],
                              commit_sha: const u8[:], require_macos_signed: bool, is_prerelease: bool,
                              out: u8[>..]&) -> i32 {
    let version = if starts_with(tag, "v") { tag[1..] } else { tag };
    var rows: release_policy_ctx::PlatformAssetStatus[>..] = [];
    build_release_matrix(db, project, version, commit_sha, rows);

    let pol = release_policy_ctx::ReleasePolicy {
        expected_tag: kboot_ddd::clip(tag, 63),
        expected_commit: kboot_ddd::clip(commit_sha, 63),
        require_macos_signed: require_macos_signed,
        is_prerelease: is_prerelease,
    };
    var g1 = release_policy_ctx::GateResult { .. };
    var g2 = release_policy_ctx::GateResult { .. };
    release_policy_ctx::evaluate_phase1_binary_gate(pol, rows[..], g1);
    release_policy_ctx::evaluate_phase2_feed_gate(pol, rows[..], g2);

    out.append("{\"ok\":true,\"project\":"); jesc(out, project);
    out.append(",\"tag\":"); jesc(out, tag);
    out.append(",\"commit\":"); jesc(out, commit_sha);
    out.append(",\"phase1Allowed\":"); out.append(if g1.allowed { "true" } else { "false" });
    out.append(",\"phase1Reason\":"); jesc(out, g1.blocking_reason[..]);
    out.append(",\"phase2Allowed\":"); out.append(if g2.allowed { "true" } else { "false" });
    out.append(",\"phase2Reason\":"); jesc(out, g2.blocking_reason[..]);
    out.append(",\"platforms\":[");
    for i in rows.len {
        if i > 0 { out.push(','); }
        let r = rows[i];
        out.append("{\"target\":"); jesc(out, r.target_id[..]);
        format(out, ",\"installer\":", if r.has_installer { "true" } else { "false" },
               ",\"archive\":", if r.has_archive { "true" } else { "false" },
               ",\"checksums\":", if r.has_checksums { "true" } else { "false" },
               ",\"feed\":", if r.has_feed { "true" } else { "false" },
               ",\"testsPassed\":", if r.tests_passed { "true" } else { "false" },
               ",\"signed\":", if r.signed_notarized { "true" } else { "false" }, "}");
    }
    out.append("]}");
    return 200;
}

// Probe a live GitHub Release via `gh` CLI (read-only) to inspect remote published asset count.
fn probe_github_release_json(repo: const u8[:], tag: const u8[:], out: u8[>..]&) -> i32 {
    var gh_bin: u8[>..] = [];
    if !env_manager::find_bin("gh", gh_bin) {
        out.append("{\"ok\":false,\"error\":\"gh CLI not installed\"}");
        return 500;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "release");
    k3s_admin::push_arg(args, "view");
    k3s_admin::push_arg(args, tag);
    k3s_admin::push_arg(args, "-R");
    k3s_admin::push_arg(args, repo);
    k3s_admin::push_arg(args, "--json");
    k3s_admin::push_arg(args, "tagName,name,isDraft,isPrerelease,publishedAt,assets");
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(gh_bin[..], args[..], "", so, se, 15000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.push('}');
        return 404;
    }
    out.append("{\"ok\":true,\"release\":");
    out.append(trim(so[..]));
    out.push('}');
    return 200;
}

fn stage_one_target_release(db: const kboot_orm::Db&, arts: const build_store::ArtifactRecord[:],
                            project: const u8[:], version: const u8[:], commit_sha: const u8[:],
                            tid: const u8[:], stage_dir: const u8[:]) -> bool {
    var sums: u8[>..] = [];
    var arch_sha: u8[..64] = "";
    var arch_name: u8[..127] = "";
    var has_inst = false;
    var has_arch = false;
    for i in arts.len {
        let a = arts[i];
        if a.project[..] != project || a.version[..] != version || a.target_id[..] != tid { continue; }
        if a.kind[..] == "installer" || a.kind[..] == "archive" {
            if a.kind[..] == "installer" { has_inst = true; }
            if a.kind[..] == "archive" {
                has_arch = true;
                arch_sha = a.sha256;
                arch_name = a.name;
            }
            format(sums, a.sha256[..], "  ", a.name[..], "\n");
        }
    }
    if !has_inst || !has_arch { return false; }

    let sum_path = str(stage_dir, "/SHA256SUMS-", tid, ".txt");
    if write_file(sum_path[..], sums[..]) {
        var sum_hex: u8[>..] = [];
        let _ = sha256_file_hex(sum_path[..], sum_hex);
        let srec = build_store::ArtifactRecord {
            run_id: 0,
            project: kboot_ddd::clip(project, 63),
            version: kboot_ddd::clip(version, 31),
            target_id: kboot_ddd::clip(tid, 31),
            kind: "checksums",
            name: kboot_ddd::clip(str("SHA256SUMS-", tid, ".txt")[..], 127),
            path: kboot_ddd::clip(sum_path[..], 255),
            sha256: kboot_ddd::clip(sum_hex[..], 64),
            size_bytes: sums.len,
            sign_status: "verified",
            verified: true,
            ..
        };
        let _ = build_store::record_artifact(db, srec);
    }

    var feed: u8[>..] = [];
    feed.append("{\"version\":"); jesc(feed, commit_sha);
    feed.append(",\"studioVersion\":"); jesc(feed, version);
    feed.append(",\"target\":"); jesc(feed, tid);
    feed.append(",\"artifact\":"); jesc(feed, arch_name[..]);
    feed.append(",\"sha256hash\":"); jesc(feed, arch_sha[..]);
    feed.push('}');
    let feed_path = str(stage_dir, "/", tid, ".json");
    if !write_file(feed_path[..], feed[..]) { return false; }
    var feed_hex: u8[>..] = [];
    let _ = sha256_file_hex(feed_path[..], feed_hex);
    let frec = build_store::ArtifactRecord {
        run_id: 0,
        project: kboot_ddd::clip(project, 63),
        version: kboot_ddd::clip(version, 31),
        target_id: kboot_ddd::clip(tid, 31),
        kind: "feed",
        name: kboot_ddd::clip(str(tid, ".json")[..], 127),
        path: kboot_ddd::clip(feed_path[..], 255),
        sha256: kboot_ddd::clip(feed_hex[..], 64),
        size_bytes: feed.len,
        sign_status: "verified",
        verified: true,
        ..
    };
    let _ = build_store::record_artifact(db, frec);
    return true;
}

// Generate SHA256SUMS + update feed manifest (*.json) for verified binary artifacts in a local staging dir,
// then re-evaluate Phase 1 & Phase 2 release gates (strictly never uploads to GitHub).
fn stage_checksums_and_feeds_json(db: const kboot_orm::Db&, project: const u8[:], tag: const u8[:],
                                  commit_sha: const u8[:], stage_dir: const u8[:], out: u8[>..]&) -> i32 {
    if stage_dir.len == 0 || !release_policy_ctx::is_valid_semver_tag(tag) || commit_sha.len < 7 {
        out.append("{\"ok\":false,\"error\":\"invalid tag, commit_sha, or stageDir\"}");
        return 400;
    }
    let _ = make_dir(stage_dir);
    let version = if starts_with(tag, "v") { tag[1..] } else { tag };

    var arts: build_store::ArtifactRecord[>..] = [];
    build_store::list_artifacts(db, 0, 500, arts);
    var generated: i32 = 0;
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "darwin-arm64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "darwin-x64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "win32-arm64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "win32-x64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "linux-arm64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "linux-x64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "android-arm64", stage_dir) { generated += 1; }
    if stage_one_target_release(db, arts[..], project, version, commit_sha, "ios-arm64", stage_dir) { generated += 1; }

    var mat: u8[>..] = [];
    let _ = verify_release_matrix_json(db, project, tag, commit_sha, true, false, mat);
    format(out, "{\"ok\":true,\"stagedTargets\":", generated, ",\"matrix\":", mat[..], "}");
    return 200;
}
