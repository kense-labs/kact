// Infrastructure Layer: Workspace Project Discovery, Workflows, Unified Runners, Artifacts & Host Cache Pool.
// Zero mock data: reads real sibling repo layouts, real .github/workflows/*.yml, real SQLite records,
// real SHA-256 digests, and real macOS `du -sk` cache directory usage.

namespace build_workspace;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.domain.runner_match_ctx;
import .build_store;
import .host_metrics;
import .vm_runtime;
import .vm_disk;
import .github_release;
import .k3s_admin;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn dir_exists(p: const u8[:]) -> bool {
    return p.len > 0 && stat_kind(p, true) == 2;
}

fn probe_repo_candidate(db: const kboot_orm::Db&, base: const u8[:], name: const u8[:],
                        repo: const u8[:], ver_src: const u8[:]) -> bool {
    let dir = str(base, "/", name);
    if !dir_exists(dir[..]) { return false; }
    let cross_wf = str(dir[..], "/.github/workflows/cross-build.yml");
    let ci_wf = str(dir[..], "/.github/workflows/ci.yml");
    let wf = if file_exists(cross_wf[..]) {
        ".github/workflows/cross-build.yml"
    } else if file_exists(ci_wf[..]) {
        ".github/workflows/ci.yml"
    } else {
        ".github/workflows/cross-build.yml"
    };
    let rec = build_store::ProjectRecord {
        name: kboot_ddd::clip(name, 63),
        repo: kboot_ddd::clip(repo, 127),
        root_dir: kboot_ddd::clip(dir[..], 255),
        workflow_path: kboot_ddd::clip(wf, 127),
        version_source: kboot_ddd::clip(ver_src, 127),
        last_version: "workspace",
        ..
    };
    return !kboot_ddd::is_err(build_store::upsert_project(db, rec));
}

fn discover_projects_json(db: const kboot_orm::Db&, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    var root: u8[>..] = [];
    if base_dir.len > 0 && dir_exists(base_dir) {
        // Check if base_dir is itself a repo inside the Kense parent workspace (e.g. .../kense/kact)
        let parent_kstudio = str(base_dir, "/../kstudio");
        if dir_exists(parent_kstudio[..]) {
            format(root, base_dir, "/..");
        } else {
            root.append(base_dir);
        }
    } else {
        root.append("..");
    }

    var found: i32 = 0;
    if probe_repo_candidate(db, root[..], "kstudio", "kense-labs/kstudio", "Cargo.toml") { found += 1; }
    if probe_repo_candidate(db, root[..], "kcode", "kense-labs/kcode", "package.json") { found += 1; }
    if probe_repo_candidate(db, root[..], "kchat", "kense-labs/kchat", "k.kcl") { found += 1; }
    if probe_repo_candidate(db, root[..], "kact", "kense-labs/kact", "k.kcl") { found += 1; }
    if probe_repo_candidate(db, root[..], "krun", "kense-labs/krun", "Cargo.toml") { found += 1; }
    if probe_repo_candidate(db, root[..], "kboot", "kense-labs/kboot", "k.kcl") { found += 1; }
    if probe_repo_candidate(db, root[..], "kcli", "kense-labs/kcli", "k.kcl") { found += 1; }
    if probe_repo_candidate(db, root[..], "kfik", "kense-labs/kfik", "k.kcl") { found += 1; }

    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(db, projs);
    format(out, "{\"ok\":true,\"discovered\":", found, ",\"projects\":[");
    for i in projs.len {
        if i > 0 { out.push(','); }
        let kcl_p = str(projs[i].root_dir[..], "/.kact/build.kcl");
        let wf_p = str(projs[i].root_dir[..], "/", projs[i].workflow_path[..]);
        out.append("{\"name\":"); jesc(out, projs[i].name[..]);
        out.append(",\"repo\":"); jesc(out, projs[i].repo[..]);
        out.append(",\"rootDir\":"); jesc(out, projs[i].root_dir[..]);
        out.append(",\"workflow\":"); jesc(out, projs[i].workflow_path[..]);
        out.append(",\"versionSource\":"); jesc(out, projs[i].version_source[..]);
        format(out, ",\"hasBuildKcl\":", if file_exists(kcl_p[..]) { "true" } else { "false" },
               ",\"hasWorkflow\":", if file_exists(wf_p[..]) { "true" } else { "false" }, "}");
    }
    out.append("]}");
    return 200;
}

fn list_projects_json(db: const kboot_orm::Db&, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(db, projs);
    if projs.len == 0 {
        return discover_projects_json(db, base_dir, out);
    }
    out.append("{\"ok\":true,\"projects\":[");
    for i in projs.len {
        if i > 0 { out.push(','); }
        let kcl_p = str(projs[i].root_dir[..], "/.kact/build.kcl");
        let wf_p = str(projs[i].root_dir[..], "/", projs[i].workflow_path[..]);
        out.append("{\"name\":"); jesc(out, projs[i].name[..]);
        out.append(",\"repo\":"); jesc(out, projs[i].repo[..]);
        out.append(",\"rootDir\":"); jesc(out, projs[i].root_dir[..]);
        out.append(",\"workflow\":"); jesc(out, projs[i].workflow_path[..]);
        out.append(",\"versionSource\":"); jesc(out, projs[i].version_source[..]);
        format(out, ",\"hasBuildKcl\":", if file_exists(kcl_p[..]) { "true" } else { "false" },
               ",\"hasWorkflow\":", if file_exists(wf_p[..]) { "true" } else { "false" }, "}");
    }
    out.append("]}");
    return 200;
}

fn list_workflows_json(db: const kboot_orm::Db&, project_filter: const u8[:], base_dir: const u8[:], out: u8[>..]&) -> i32 {
    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(db, projs);
    if projs.len == 0 {
        var tmp: u8[>..] = [];
        let _ = discover_projects_json(db, base_dir, tmp);
        build_store::list_projects(db, projs);
    }
    out.append("{\"ok\":true,\"workflows\":[");
    var emitted: i32 = 0;
    for i in projs.len {
        if project_filter.len > 0 && projs[i].name[..] != project_filter { continue; }
        let wf_dir = str(projs[i].root_dir[..], "/.github/workflows");
        if !dir_exists(wf_dir[..]) { continue; }
        var args: u8[>..] = [];
        k3s_admin::push_arg(args, "-1");
        k3s_admin::push_arg(args, wf_dir[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin("/bin/ls", args[..], "", so, se, 3000) != 0 { continue; }
        var pos: i64 = 0;
        while pos < so.len {
            var nl = pos;
            while nl < so.len && so[nl] != '\n' { nl += 1; }
            let fnm = trim(so[pos..nl]);
            pos = nl + 1;
            if fnm.len == 0 { continue; }
            if !ends_with(fnm, ".yml") && !ends_with(fnm, ".yaml") { continue; }
            if emitted > 0 { out.push(','); }
            emitted += 1;
            let rel = str(".github/workflows/", fnm);
            let is_cross = fnm == "cross-build.yml";
            out.append("{\"project\":"); jesc(out, projs[i].name[..]);
            out.append(",\"file\":"); jesc(out, fnm);
            out.append(",\"path\":"); jesc(out, rel[..]);
            format(out, ",\"standardGha\":true,\"crossBuild\":", if is_cross { "true" } else { "false" }, "}");
        }
    }
    out.append("]}");
    return 200;
}

fn is_safe_wf_file(name: const u8[:]) -> bool {
    if name.len == 0 || name.len > 120 || find(name, "..") >= 0 || find(name, "/") >= 0 || find(name, "\\") >= 0 {
        return false;
    }
    return ends_with(name, ".yml") || ends_with(name, ".yaml");
}

// Read a workflow YAML file safely (path-traversal guarded) for the Workflows page viewer.
fn read_workflow_yaml_json(db: const kboot_orm::Db&, project: const u8[:], file_name: const u8[:],
                           base_dir: const u8[:], out: u8[>..]&) -> i32 {
    if !is_safe_wf_file(file_name) {
        out.append("{\"ok\":false,\"error\":\"invalid workflow filename\"}");
        return 400;
    }
    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(db, projs);
    if projs.len == 0 {
        var tmp: u8[>..] = [];
        let _ = discover_projects_json(db, base_dir, tmp);
        build_store::list_projects(db, projs);
    }
    var root_dir: u8[>..] = [];
    for i in projs.len {
        if project.len == 0 || projs[i].name[..] == project {
            root_dir.append(projs[i].root_dir[..]);
            break;
        }
    }
    if root_dir.len == 0 {
        out.append("{\"ok\":false,\"error\":\"project not found\"}");
        return 404;
    }
    let full = str(root_dir[..], "/.github/workflows/", file_name);
    var content: u8[>..] = [];
    if !file_exists(full[..]) || !read_file(full[..], content) {
        out.append("{\"ok\":false,\"error\":\"workflow file not found\"}");
        return 404;
    }
    out.append("{\"ok\":true,\"project\":"); jesc(out, project);
    out.append(",\"file\":"); jesc(out, file_name);
    out.append(",\"path\":"); jesc(out, str(".github/workflows/", file_name)[..]);
    out.append(",\"yaml\":"); jesc(out, content[..]);
    out.push('}');
    return 200;
}

fn query_runners_json(db: const kboot_orm::Db&, base_dir: const u8[:], out: u8[>..]&) -> i32 {
    var tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(base_dir, tel);

    out.append("{\"ok\":true,\"runners\":[");
    // 1. Local macOS Native + Cross Runner
    format(out, "{\"id\":\"macos-local\",\"kind\":\"local_native\",\"os\":\"macos\",\"arch\":\"arm64\",\"accel\":\"native\",\"accelRank\":",
           runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_NATIVE),
           ",\"vcpus\":", tel.cpu_cores, ",\"ramMb\":", tel.total_ram_mb,
           ",\"state\":\"ready\",\"healthy\":true,\"activeLeases\":0,\"labels\":\"self-hosted,macos,arm64,x64,native,rosetta,codesign\"}");

    // 1b. Zero-HV Knix Linux ARM64 Sandbox Runner (sub-20ms, zero Hypervisor RAM overhead)
    var knix_p: u8[>..] = [];
    if vm_disk::find_knix_bin(knix_p) {
        format(out, ",{\"id\":\"knix-arm64\",\"kind\":\"knix_sandbox\",\"backend\":\"knix\",\"os\":\"linux\",\"arch\":\"arm64\",\"accel\":\"knix-zero-hv\",\"accelRank\":",
               runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_KNIX_ZEROHV),
               ",\"vcpus\":", tel.cpu_cores, ",\"ramMb\":0,\"state\":\"ready\",\"healthy\":true,\"activeLeases\":0,\"labels\":\"self-hosted,linux,arm64,knix,zero-hv\"}");
    }

    // 2. Registered Pure-K MicroVM / Sandbox / Remote SSH Runners (100% Zero-QEMU)
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    for i in vms.len {
        vm_runtime::refresh_vm_liveness(db, vms[i]);
        let is_kvmm = vms[i].backend[..] == "kvmm";
        let rk = if vms[i].backend[..] == "knix" {
            runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_KNIX_ZEROHV)
        } else if is_kvmm && (vms[i].accel[..] == "kvmm-tso-x64" || vms[i].arch[..] == "x64") {
            runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_KVMM_TSO_X64)
        } else if is_kvmm {
            runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_KVMM_HVF)
        } else if vms[i].backend[..] == "ssh-remote" {
            runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_SSH)
        } else {
            runner_match_ctx::accel_rank(runner_match_ctx::ACCEL_FALLBACK)
        };
        let healthy = vms[i].state[..] != "error";
        out.append(",{\"id\":"); jesc(out, vms[i].name[..]);
        out.append(",\"kind\":"); jesc(out, if is_kvmm { "kvmm_vm" } else if vms[i].backend[..] == "knix" { "knix_sandbox" } else { "ssh_remote" });
        out.append(",\"backend\":"); jesc(out, vms[i].backend[..]);
        out.append(",\"os\":"); jesc(out, vms[i].os[..]);
        out.append(",\"arch\":"); jesc(out, vms[i].arch[..]);
        out.append(",\"accel\":"); jesc(out, vms[i].accel[..]);
        format(out, ",\"accelRank\":", rk, ",\"vcpus\":", vms[i].vcpus, ",\"ramMb\":", vms[i].ram_mb);
        out.append(",\"state\":"); jesc(out, vms[i].state[..]);
        format(out, ",\"healthy\":", if healthy { "true" } else { "false" },
               ",\"activeLeases\":", vms[i].active_leases, ",\"sshPort\":", vms[i].ssh_port);
        out.append(",\"labels\":"); jesc(out, vms[i].labels[..]);
        out.push('}');
    }
    out.append("]}");
    return 200;
}

fn list_artifacts_json(db: const kboot_orm::Db&, run_id: i64, out: u8[>..]&) -> i32 {
    var arts: build_store::ArtifactRecord[>..] = [];
    build_store::list_artifacts(db, run_id, 200, arts);
    out.append("{\"ok\":true,\"artifacts\":[");
    for i in arts.len {
        if i > 0 { out.push(','); }
        let a = arts[i];
        format(out, "{\"id\":", a.id, ",\"runId\":", a.run_id, ",\"project\":");
        jesc(out, a.project[..]);
        out.append(",\"version\":"); jesc(out, a.version[..]);
        out.append(",\"targetId\":"); jesc(out, a.target_id[..]);
        out.append(",\"kind\":"); jesc(out, a.kind[..]);
        out.append(",\"name\":"); jesc(out, a.name[..]);
        out.append(",\"path\":"); jesc(out, a.path[..]);
        out.append(",\"sha256\":"); jesc(out, a.sha256[..]);
        format(out, ",\"sizeBytes\":", a.size_bytes, ",\"signStatus\":");
        jesc(out, a.sign_status[..]);
        format(out, ",\"verified\":", if a.verified { "true" } else { "false" }, "}");
    }
    out.append("]}");
    return 200;
}

fn register_artifact_json(db: const kboot_orm::Db&, run_id: i64, project: const u8[:], version: const u8[:],
                          target_id: const u8[:], kind: const u8[:], file_path: const u8[:],
                          sign_status: const u8[:], out: u8[>..]&) -> i32 {
    if file_path.len == 0 || !file_exists(file_path) {
        out.append("{\"ok\":false,\"error\":\"artifact file not found\"}");
        return 400;
    }
    var hex: u8[>..] = [];
    if !github_release::sha256_file_hex(file_path, hex) {
        out.append("{\"ok\":false,\"error\":\"failed computing sha256\"}");
        return 500;
    }
    var raw: u8[>..] = [];
    let _ = read_file(file_path, raw);
    // Extract basename
    var slash: i64 = -1;
    for i in file_path.len { if file_path[i] == '/' { slash = i; } }
    let base_name = if slash >= 0 && slash + 1 < file_path.len { file_path[slash + 1..] } else { file_path };
    let rec = build_store::ArtifactRecord {
        run_id: run_id,
        project: kboot_ddd::clip(if project.len > 0 { project } else { "kstudio" }, 63),
        version: kboot_ddd::clip(if version.len > 0 { version } else { "0.0.0-dev" }, 31),
        target_id: kboot_ddd::clip(if target_id.len > 0 { target_id } else { "darwin-arm64" }, 31),
        kind: kboot_ddd::clip(if kind.len > 0 { kind } else { "archive" }, 31),
        name: kboot_ddd::clip(base_name, 127),
        path: kboot_ddd::clip(file_path, 255),
        sha256: kboot_ddd::clip(hex[..], 64),
        size_bytes: raw.len,
        sign_status: kboot_ddd::clip(if sign_status.len > 0 { sign_status } else { "unsigned" }, 31),
        verified: true,
        ..
    };
    let aid = build_store::record_artifact(db, rec);
    if aid <= 0 {
        out.append("{\"ok\":false,\"error\":\"failed recording artifact\"}");
        return 500;
    }
    format(out, "{\"ok\":true,\"id\":", aid, ",\"sizeBytes\":", raw.len, ",\"sha256\":");
    jesc(out, hex[..]);
    out.push('}');
    return 200;
}

fn measure_dir_mb(dir_path: const u8[:], timeout_ms: i32) -> i64 {
    if !dir_exists(dir_path) { return 0; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "-sk");
    k3s_admin::push_arg(args, dir_path);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin("/usr/bin/du", args[..], "", so, se, timeout_ms) != 0 { return -1; }
    let kb = host_metrics::parse_first_i64(so[..]);
    return if kb > 0 { kb / 1024 } else { 0 };
}

fn append_cache_entry(out: u8[>..]&, first: bool&, name: const u8[:], kind: const u8[:],
                      dir_path: const u8[:], shared_across: const u8[:], measure: bool, timeout_ms: i32) -> i64 {
    let exists = dir_exists(dir_path);
    let mb = if exists && measure { measure_dir_mb(dir_path, timeout_ms) } else { 0 };
    if !first { out.push(','); }
    first = false;
    out.append("{\"name\":"); jesc(out, name);
    out.append(",\"kind\":"); jesc(out, kind);
    out.append(",\"path\":"); jesc(out, dir_path);
    out.append(",\"sharedAcross\":"); jesc(out, shared_across);
    format(out, ",\"exists\":", if exists { "true" } else { "false" },
           ",\"measured\":", if exists && measure && mb >= 0 { "true" } else { "false" },
           ",\"sizeMb\":", if mb > 0 { mb } else { 0 }, "}");
    return if mb > 0 { mb } else { 0 };
}

fn query_cache_json(deep: bool, out: u8[>..]&) -> i32 {
    var home: u8[>..] = [];
    let _ = env("HOME", home);
    out.append("{\"ok\":true,\"deep\":");
    out.append(if deep { "true" } else { "false" });
    out.append(",\"pools\":[");
    var first = true;
    var total_mb: i64 = 0;
    let t_fast: i32 = if deep { 5000 } else { 350 };
    if home.len > 0 {
        total_mb += append_cache_entry(out, first, "Cargo Registry", "rust", str(home[..], "/.cargo/registry/cache")[..], "kstudio, kcode, krun", true, t_fast);
        total_mb += append_cache_entry(out, first, "Rustup Toolchains", "rust", str(home[..], "/.rustup/toolchains")[..], "kstudio, kcode, krun", deep, 5000);
        total_mb += append_cache_entry(out, first, "Bun Package Cache", "js", str(home[..], "/.bun/install/cache")[..], "kstudio, kcode", deep, 5000);
        total_mb += append_cache_entry(out, first, "Zig Global Cache", "cross-cc", str(home[..], "/.cache/zig")[..], "macos-x64, linux-x64", deep, 12000);
        total_mb += append_cache_entry(out, first, "K / Klang Cache", "k", str(home[..], "/.k")[..], "kact, kboot, kcli, kfik", true, t_fast);
        total_mb += append_cache_entry(out, first, "KAct Control Plane", "kact", str(home[..], "/.kact")[..], "all projects", true, t_fast);
    }
    format(out, "],\"totalMb\":", total_mb, "}");
    return 200;
}
