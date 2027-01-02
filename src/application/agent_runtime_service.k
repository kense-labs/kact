// Application Layer: Live Pure-K Hydration & Agent-Native Deterministic Runtime Service.
// Bridges zero-IO agent_session_ctx / dashboard_nav_ctx with KGPUI Semantics + TestDriver,
// state_store (dev_state.db), build_store (~/.kact/build.db), git_diff / git_diff_ops, and host_metrics.

namespace agent_runtime_service;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import kgpui;
import src.domain.dashboard_nav_ctx;
import src.domain.agent_session_ctx;
import src.domain.split_diff_ctx;
import src.domain.session_ctx;
import src.infrastructure.state_store;
import src.infrastructure.build_store;
import src.infrastructure.build_workspace;
import src.infrastructure.env_manager;
import src.infrastructure.ssh_runners;
import src.infrastructure.git_diff;
import src.infrastructure.git_diff_ops;
import src.infrastructure.host_metrics;
import src.infrastructure.mobile_studio_bridge;
import src.presentation.dashboard_model;
import src.presentation.dashboard_view;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let ch = s[i];
        if ch == '"' { out.append("\\\""); }
        else if ch == '\\' { out.append("\\\\"); }
        else if ch == '\n' { out.append("\\n"); }
        else if ch == '\r' { out.append("\\r"); }
        else if ch == '\t' { out.append("\\t"); }
        else if ch >= 32 { out.push(ch); }
    }
}

fn role_name(r: kgpui::Role) -> const u8[:] {
    match r {
        Window => "Window",
        Group => "Group",
        Button => "Button",
        Switch => "Switch",
        CheckBox => "CheckBox",
        TextField => "TextField",
        TextArea => "TextArea",
        Label => "Label",
        List => "List",
        ListItem => "ListItem",
        Link => "Link",
        Dialog => "Dialog",
        Alert => "Alert",
        Navigation => "Navigation",
        Tab => "Tab",
        TabList => "TabList",
        TabPanel => "TabPanel",
        Table => "Table",
        Toolbar => "Toolbar",
        Tree => "Tree",
        TreeItem => "TreeItem",
        _ => "Region",
    }
}

fn refresh_host_and_builds(m: dashboard_model::DashboardModel&) {
    var ht = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(m.repo_dir[..], ht);
    m.ram_used_mb = ht.used_ram_mb;
    m.ram_total_mb = if ht.total_ram_mb > 0 { ht.total_ram_mb } else { 32768 };
    m.ram_pressure = ht.vm_pressure_level;

    // Probe loopback KMobile Studio URL if configured (never stores X-Studio-Token)
    var ms_url: u8[>..] = [];
    var ms_mcp: u8[>..] = [];
    var ms_port: i32 = 0;
    if mobile_studio_bridge::probe_configured_studio(ms_url, ms_mcp, ms_port) {
        m.mobile_studio_ready = true;
        m.mobile_studio_url = kboot_ddd::clip(ms_url[..], 127);
        m.mobile_mcp_url = kboot_ddd::clip(ms_mcp[..], 127);
    } else {
        m.mobile_studio_ready = false;
        m.mobile_studio_url = "";
        m.mobile_mcp_url = "";
    }

    var bdb, berr = build_store::open_build_db();
    if kboot_ddd::is_err(berr) { return; }
    defer kboot_orm::db_close(bdb);

    var projs: build_store::ProjectRecord[>..] = [];
    build_store::list_projects(bdb, projs);
    m.projects.clear();
    for i in projs.len {
        let p = projs[i];
        m.projects.push(dashboard_model::SimpleItemRow {
            id: p.id,
            col1: p.name,
            col2: kboot_ddd::clip(p.last_version[..], 63),
            col3: kboot_ddd::clip(p.repo[..], 63),
            col4: kboot_ddd::clip(p.root_dir[..], 127),
            status: kboot_ddd::clip("ok", 15),
        });
    }

    var runs: build_store::BuildRunRecord[>..] = [];
    build_store::list_build_runs(bdb, 30, runs);
    m.builds.clear();
    var running_c: i32 = 0;
    var ok_c: i32 = 0;
    for i in runs.len {
        let r = runs[i];
        if r.status[..] == "running" || r.status[..] == "queued" { running_c += 1; }
        if r.status[..] == "succeeded" { ok_c += 1; }
        m.builds.push(dashboard_model::SimpleItemRow {
            id: r.id,
            col1: r.project,
            col2: kboot_ddd::clip(r.version[..], 63),
            col3: kboot_ddd::clip(r.targets_csv[..], 63),
            col4: kboot_ddd::clip(str(r.status[..], " (", r.mode[..], ")")[..], 127),
            status: r.status,
        });
    }
    m.running_builds = running_c;
    m.total_builds = runs.len as! i32;
    m.success_rate_pct = if runs.len > 0 { ((ok_c * 100) / (runs.len as! i32)) } else { 100 };

    if runs.len > 0 {
        var jobs: build_store::BuildJobRecord[>..] = [];
        build_store::list_build_jobs(bdb, runs[0].id, jobs);
        m.detail_jobs.clear();
        for i in jobs.len {
            let j = jobs[i];
            m.detail_jobs.push(dashboard_model::SimpleItemRow {
                id: j.id,
                col1: j.job_key,
                col2: kboot_ddd::clip(j.target_id[..], 63),
                col3: j.runner_id,
                col4: kboot_ddd::clip(j.status[..], 127),
                status: j.status,
            });
        }
    }

    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(bdb, vms);
    m.vms.clear();
    var act_v: i32 = 0;
    for i in vms.len {
        let vm = vms[i];
        if vm.state[..] == "running" { act_v += 1; }
        m.vms.push(dashboard_model::SimpleItemRow {
            id: i + 1,
            col1: vm.name,
            col2: kboot_ddd::clip(str(vm.os[..], "/", vm.arch[..])[..], 63),
            col3: kboot_ddd::clip(str(vm.ram_mb, "M ", vm.accel[..])[..], 63),
            col4: kboot_ddd::clip(vm.state[..], 127),
            status: if vm.state[..] == "running" { kboot_ddd::clip("ok", 15) } else { kboot_ddd::clip("pending", 15) },
        });
    }
    m.vm_active = act_v;
    m.vm_total = vms.len as! i32;

    // Hydrate Workflows (.github/workflows/*.yml across registered projects)
    var wj: u8[>..] = [];
    if build_workspace::list_workflows_json(bdb, "", m.repo_dir[..], wj) == 200 {
        var wnodes: json::Node[>..] = [];
        var wjbuf: u8[>..] = [];
        let wroot, werr = json::parse(wj[..], wnodes, wjbuf);
        if werr.len == 0 {
            let warr = json::member(wroot, "workflows");
            if warr {
                m.workflows.clear();
                var wi: i64 = 0;
                var wit = warr.first;
                while wit && wi < 30 {
                    let wp, _ = json::as_string(json::member(wit, "project"));
                    let wf, _ = json::as_string(json::member(wit, "file"));
                    let wpath, _ = json::as_string(json::member(wit, "path"));
                    let is_cb, _ = json::as_bool(json::member(wit, "crossBuild"));
                    m.workflows.push(dashboard_model::SimpleItemRow {
                        id: wi + 1,
                        col1: kboot_ddd::clip(wf, 63),
                        col2: kboot_ddd::clip(wp, 63),
                        col3: kboot_ddd::clip(if is_cb { "Cross-Build" } else { "GHA / KRun" }, 63),
                        col4: kboot_ddd::clip(wpath, 127),
                        status: kboot_ddd::clip("ok", 15),
                    });
                    wi += 1;
                    wit .= wit.next;
                }
            }
        }
    }

    // Hydrate Runners (Local Host Metal/KRun + Pure-K KVMM VMs + SSH Runners)
    m.runners.clear();
    let tot_g = if m.ram_total_mb > 0 { m.ram_total_mb / 1024 } else { 32 };
    m.runners.push(dashboard_model::SimpleItemRow {
        id: 1,
        col1: kboot_ddd::clip("macos-local", 63),
        col2: kboot_ddd::clip("darwin/arm64 · Native", 63),
        col3: kboot_ddd::clip("online", 63),
        col4: kboot_ddd::clip(str(ht.cpu_cores, " cores · ", tot_g, " GiB RAM · Metal + KRun CRI")[..], 127),
        status: kboot_ddd::clip("ok", 15),
    });
    for i in vms.len {
        let vm = vms[i];
        let vrun = vm.state[..] == "running";
        m.runners.push(dashboard_model::SimpleItemRow {
            id: 100 + i,
            col1: vm.name,
            col2: kboot_ddd::clip(str(vm.os[..], "/", vm.arch[..], " · ", vm.accel[..])[..], 63),
            col3: kboot_ddd::clip(if vrun { "online" } else { "standby" }, 63),
            col4: kboot_ddd::clip(str(vm.vcpus, " vCPU · ", vm.ram_mb, "M RAM · KVMM CoW")[..], 127),
            status: kboot_ddd::clip(if vrun { "ok" } else { "pending" }, 15),
        });
    }
    var sruns: ssh_runners::SshRunner[>..] = [];
    ssh_runners::list_runners(sruns);
    for i in sruns.len {
        let sr = sruns[i];
        let son = sr.status[..] == "online";
        m.runners.push(dashboard_model::SimpleItemRow {
            id: 200 + sr.id,
            col1: sr.name,
            col2: kboot_ddd::clip(str(sr.os_kind[..], "/", sr.arch[..], " · SSH")[..], 63),
            col3: kboot_ddd::clip(sr.status[..], 63),
            col4: kboot_ddd::clip(if sr.last_probe_msg.len > 0 { sr.last_probe_msg[..] } else { sr.host[..] }, 127),
            status: kboot_ddd::clip(if son { "ok" } else { "pending" }, 15),
        });
    }

    // Hydrate Artifacts & Releases from SQLite build.db
    var arts: build_store::ArtifactRecord[>..] = [];
    build_store::list_artifacts(bdb, 0, 30, arts);
    m.artifacts.clear();
    for i in arts.len {
        let a = arts[i];
        let kb = a.size_bytes / 1024;
        let sz_s = if kb >= 1024 { str(kb / 1024, " MB") } else { str(kb, " KB") };
        m.artifacts.push(dashboard_model::SimpleItemRow {
            id: a.id,
            col1: kboot_ddd::clip(a.name[..], 63),
            col2: kboot_ddd::clip(str(a.project[..], " ", a.version[..])[..], 63),
            col3: kboot_ddd::clip(a.target_id[..], 63),
            col4: kboot_ddd::clip(str(sz_s[..], " · ", a.sign_status[..], " · sha256:", a.sha256[..if a.sha256.len > 10 { 10 } else { a.sha256.len }])[..], 127),
            status: kboot_ddd::clip(if a.verified { "ok" } else { "pending" }, 15),
        });
    }

    var rels: build_store::ReleaseRecord[>..] = [];
    build_store::list_releases(bdb, rels);
    m.releases.clear();
    for i in rels.len {
        let rl = rels[i];
        m.releases.push(dashboard_model::SimpleItemRow {
            id: rl.id,
            col1: rl.project,
            col2: rl.tag,
            col3: kboot_ddd::clip(rl.channel[..], 63),
            col4: kboot_ddd::clip(str(rl.status[..], " · phase ", rl.phase)[..], 127),
            status: kboot_ddd::clip(if rl.status[..] == "verified" || rl.status[..] == "published" { "ok" } else { "pending" }, 15),
        });
    }

    // Lazy one-shot Host Toolchain Probe (refreshed on demand via ACT_ENVS_REPROBE / ACT_VM_REFRESH)
    if !m.envs_probed {
        m.envs_probed = true;
        var probes: env_manager::ToolProbe[>..] = [];
        env_manager::probe_host_toolchains(probes);
        m.envs.clear();
        for i in probes.len {
            let pr = probes[i];
            let st_code = if pr.status[..] == "ok" { "ok" } else if pr.status[..] == "drift" { "pending" } else { "error" };
            m.envs.push(dashboard_model::SimpleItemRow {
                id: i + 1,
                col1: kboot_ddd::clip(pr.name[..], 63),
                col2: kboot_ddd::clip(if pr.locked.len > 0 { pr.locked[..] } else { "latest" }, 63),
                col3: kboot_ddd::clip(pr.status[..], 63),
                col4: kboot_ddd::clip(if pr.detected.len > 0 { pr.detected[..] } else { "not found in PATH" }, 127),
                status: kboot_ddd::clip(st_code, 15),
            });
        }
    }

    // Lazy one-shot Cache Pools Disk Scan (fast mode <= 350ms/pool, refreshed on ACT_CACHE_GC)
    if !m.cache_probed {
        m.cache_probed = true;
        var cj: u8[>..] = [];
        if build_workspace::query_cache_json(false, cj) == 200 {
            var cnodes: json::Node[>..] = [];
            var cjbuf: u8[>..] = [];
            let croot, cerr = json::parse(cj[..], cnodes, cjbuf);
            if cerr.len == 0 {
                let tmb, _ = json::as_i64(json::member(croot, "totalMb"));
                m.cache_total_mb = tmb;
                let pools = json::member(croot, "pools");
                if pools {
                    m.cache_items.clear();
                    var pi: i64 = 0;
                    var pit = pools.first;
                    while pit {
                        let nm, _ = json::as_string(json::member(pit, "name"));
                        let kd, _ = json::as_string(json::member(pit, "kind"));
                        let pth, _ = json::as_string(json::member(pit, "path"));
                        let ex, _ = json::as_bool(json::member(pit, "exists"));
                        let mb, _ = json::as_i64(json::member(pit, "sizeMb"));
                        let sz_lbl = if !ex { str("未创建") } else if mb >= 1024 { str(mb / 1024, ".", ((mb % 1024) * 10) / 1024, " GB") } else { str(mb, " MB") };
                        m.cache_items.push(dashboard_model::SimpleItemRow {
                            id: mb,
                            col1: kboot_ddd::clip(nm, 63),
                            col2: kboot_ddd::clip(kd, 63),
                            col3: kboot_ddd::clip(sz_lbl[..], 63),
                            col4: kboot_ddd::clip(pth, 127),
                            status: kboot_ddd::clip(if ex { "ok" } else { "pending" }, 15),
                        });
                        pi += 1;
                        pit .= pit.next;
                    }
                }
            }
        }
    }
}

fn refresh_dev_from_db(m: dashboard_model::DashboardModel&, dev_db_path: const u8[:], last_log_seq: i64&) {
    if dev_db_path.len == 0 || dev_db_path == ":memory:" || !file_exists(dev_db_path) { return; }
    var db, derr = state_store::open_and_migrate(dev_db_path);
    if kboot_ddd::is_err(derr) { return; }
    defer kboot_orm::db_close(db);

    var sess = session_ctx::SessionState { .. };
    if state_store::load_session(db, sess) && sess.workspace_name.len > 0 {
        m.workspace_name = sess.workspace_name;
    }

    var rlist: session_ctx::ResourceState[>..] = [];
    state_store::list_resources(db, rlist);
    m.dev_resources.clear();
    for i in rlist.len {
        let r = rlist[i];
        let st = if r.update_status == session_ctx::UPD_ERROR || r.runtime_status == session_ctx::RT_ERROR {
            "error"
        } else if r.update_status == session_ctx::UPD_OK && (r.runtime_status == session_ctx::RT_OK || r.runtime_status == session_ctx::RT_NOT_APPLICABLE) {
            "ok"
        } else {
            "pending"
        };
        m.dev_resources.push(dashboard_model::DevResRow {
            name: r.name,
            status: kboot_ddd::clip(st, 15),
            stage: 1,
            duration_ms: r.last_duration_ms,
            disabled: r.disabled,
            ..
        });
    }
    dashboard_model::recount_dev(m);

    var logs: state_store::LogEntry[>..] = [];
    state_store::query_logs(db, "", last_log_seq, 200, logs);
    for i in logs.len {
        let l = logs[i];
        if l.seq > last_log_seq { last_log_seq = l.seq; }
        m.dev_logs.push(dashboard_model::DevLogRow {
            seq: l.seq,
            resource: l.resource_name,
            level: l.level,
            line: kboot_ddd::clip(l.line[..], 255),
        });
    }
}

fn refresh_diff_from_repo(m: dashboard_model::DashboardModel&) {
    var bdb, berr = build_store::open_build_db();
    if kboot_ddd::is_err(berr) { return; }
    defer kboot_orm::db_close(bdb);

    var st_json: u8[>..] = [];
    let sc = git_diff::query_diff_status_json(bdb, "", m.repo_dir[..], ".", st_json);
    if sc != 200 { return; }
    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, jerr = json::parse(st_json[..], nodes, jbuf);
    if jerr.len > 0 { return; }
    let br_s, ok_b = json::as_string(json::member(root, "branch"));
    if ok_b && br_s.len > 0 { m.diff_branch = kboot_ddd::clip(br_s, 63); }
    let sha_s, ok_h = json::as_string(json::member(root, "headSha"));
    if ok_h && sha_s.len > 0 { m.diff_head_sha = kboot_ddd::clip(sha_s, 7); }

    m.diff_files.clear();
    let files_n = json::member(root, "files");
    if files_n {
        var it = files_n.first;
        while it {
            let p, ok_p = json::as_string(json::member(it, "path"));
            if ok_p && p.len > 0 {
                let stg, _ = json::as_bool(json::member(it, "staged"));
                let unstg, _ = json::as_bool(json::member(it, "unstaged"));
                let untrk, _ = json::as_bool(json::member(it, "untracked"));
                let add_v, _ = json::as_i64(json::member(it, "additions"));
                let del_v, _ = json::as_i64(json::member(it, "deletions"));
                let stg_add_v, _ = json::as_i64(json::member(it, "stagedAdditions"));
                let stg_del_v, _ = json::as_i64(json::member(it, "stagedDeletions"));
                let bkt: i32 = if untrk { 1 } else if stg && unstg { 5 } else if stg { 3 } else { 4 };
                let code = if untrk { "U" } else { "M" };
                m.diff_files.push(dashboard_model::DiffFileRow {
                    path: kboot_ddd::clip(p, 127),
                    bucket: bkt,
                    added: (add_v + stg_add_v) as! i32,
                    deleted: (del_v + stg_del_v) as! i32,
                    status_code: kboot_ddd::clip(code, 3),
                });
            }
            it .= it.next;
        }
    }
    dashboard_model::recount_diff(m);

    // Load diff lines for selected file (both unified rows and JetBrains side-by-side split hunks)
    m.diff_lines.clear();
    m.diff_left_lines.clear();
    m.diff_right_lines.clear();
    m.diff_hunks.clear();
    if m.diff_selected_file >= 0 && m.diff_selected_file < (m.diff_files.len as! i32) {
        let f = m.diff_files[m.diff_selected_file];
        let scope = if f.bucket == 1 { "untracked" } else if f.bucket == 3 { "staged" } else { "unstaged" };
        var fj: u8[>..] = [];
        let fsc = git_diff::query_diff_file_json(bdb, "", m.repo_dir[..], ".", f.path[..], scope, "", "", false, 8, false, fj);
        if fsc == 200 {
            var fnodes: json::Node[>..] = [];
            var fjbuf: u8[>..] = [];
            let froot, ferr = json::parse(fj[..], fnodes, fjbuf);
            if ferr.len == 0 {
                let dtxt, ok_d = json::as_string(json::member(froot, "diff"));
                if ok_d && dtxt.len > 0 {
                    var diff_copy: u8[>..] = [];
                    diff_copy.append(dtxt);
                    var pos: i64 = 0;
                    var old_ln: i32 = 1;
                    var new_ln: i32 = 1;
                    while pos < dtxt.len && m.diff_lines.len < 200 {
                        let nl = find(dtxt[pos..], "\n");
                        let end = if nl >= 0 { pos + nl } else { dtxt.len };
                        let raw_l = dtxt[pos..end];
                        pos = end + 1;
                        if starts_with(raw_l, "diff --git") || starts_with(raw_l, "index ") ||
                           starts_with(raw_l, "--- ") || starts_with(raw_l, "+++ ") {
                            continue;
                        }
                        if starts_with(raw_l, "@@") {
                            // Parse `@@ -old,n +new,m @@`
                            let dash = find(raw_l, "-");
                            let plus = find(raw_l, "+");
                            if dash > 0 {
                                var oi = dash + 1;
                                var ov: i32 = 0;
                                while oi < raw_l.len && raw_l[oi] >= '0' && raw_l[oi] <= '9' {
                                    ov = ov * 10 + (raw_l[oi] - '0');
                                    oi += 1;
                                }
                                if ov > 0 { old_ln = ov; }
                            }
                            if plus > 0 {
                                var ni = plus + 1;
                                var nv: i32 = 0;
                                while ni < raw_l.len && raw_l[ni] >= '0' && raw_l[ni] <= '9' {
                                    nv = nv * 10 + (raw_l[ni] - '0');
                                    ni += 1;
                                }
                                if nv > 0 { new_ln = nv; }
                            }
                            m.diff_lines.push(dashboard_model::DiffLineRow {
                                kind: 3, old_no: 0, new_no: 0, text: kboot_ddd::clip(raw_l, 255),
                            });
                        } else if raw_l.len > 0 && raw_l[0] == '+' {
                            m.diff_lines.push(dashboard_model::DiffLineRow {
                                kind: 1, old_no: 0, new_no: new_ln, text: kboot_ddd::clip(raw_l[1..], 255),
                            });
                            new_ln += 1;
                        } else if raw_l.len > 0 && raw_l[0] == '-' {
                            m.diff_lines.push(dashboard_model::DiffLineRow {
                                kind: 2, old_no: old_ln, new_no: 0, text: kboot_ddd::clip(raw_l[1..], 255),
                            });
                            old_ln += 1;
                        } else {
                            let body = if raw_l.len > 0 && raw_l[0] == ' ' { raw_l[1..] } else { raw_l };
                            m.diff_lines.push(dashboard_model::DiffLineRow {
                                kind: 0, old_no: old_ln, new_no: new_ln, text: kboot_ddd::clip(body, 255),
                            });
                            old_ln += 1;
                            new_ln += 1;
                        }
                    }
                    split_diff_ctx::parse_unified_to_split(f.path[..], diff_copy[..], f.bucket == 3,
                                                           m.diff_left_lines, m.diff_right_lines, m.diff_hunks);
                }
            }
        }
    }

    // Load recent commit log for Git Graph tab
    var lj: u8[>..] = [];
    let lsc = git_diff::query_diff_log_json(bdb, "", m.repo_dir[..], ".", 20, "", "", lj);
    if lsc == 200 {
        var lnodes: json::Node[>..] = [];
        var ljbuf: u8[>..] = [];
        let lroot, lerr = json::parse(lj[..], lnodes, ljbuf);
        if lerr.len == 0 {
            let commits = json::member(lroot, "commits");
            if commits {
                m.diff_commits.clear();
                var ci: i64 = 0;
                var c = commits.first;
                while c {
                    let s1, ok_s1 = json::as_string(json::member(c, "shortSha"));
                    let s2, _ = json::as_string(json::member(c, "sha"));
                    let sha = if ok_s1 && s1.len > 0 { s1 } else { s2 };
                    let subj, _ = json::as_string(json::member(c, "subject"));
                    let auth, _ = json::as_string(json::member(c, "author"));
                    let refs, _ = json::as_string(json::member(c, "refs"));
                    m.diff_commits.push(dashboard_model::DiffCommitRow {
                        sha: kboot_ddd::clip(sha, 15),
                        branch: kboot_ddd::clip(if refs.len > 0 { refs } else { m.diff_branch[..] }, 63),
                        subject: kboot_ddd::clip(subj, 127),
                        author: kboot_ddd::clip(auth, 63),
                        lane: if ci % 3 == 1 { 1 } else { 0 },
                    });
                    ci += 1;
                    c .= c.next;
                }
            }
        }
    }
}

fn drain_pending_cmd(m: dashboard_model::DashboardModel&, dev_db_path: const u8[:]) -> bool {
    if m.pending_cmd.len == 0 { return false; }
    let cmd = m.pending_cmd;
    let arg = m.pending_arg;
    let patch_txt = m.pending_patch;
    m.pending_cmd = "";
    m.pending_arg = "";
    m.pending_patch = "";

    if cmd[..] == "dev.trigger_all" && dev_db_path.len > 0 && dev_db_path != ":memory:" && file_exists(dev_db_path) {
        var db, derr = state_store::open_and_migrate(dev_db_path);
        if !kboot_ddd::is_err(derr) {
            defer kboot_orm::db_close(db);
            let _ = state_store::enqueue_command(db, "trigger_all", "", "");
        }
        return true;
    }
    if cmd[..] == "diff.stage" || cmd[..] == "diff.unstage" {
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) { return false; }
        defer kboot_orm::db_close(bdb);
        var req: u8[>..] = [];
        req.append("{\"dir\":\""); jesc(req, m.repo_dir[..]);
        req.append("\",\"paths\":[\""); jesc(req, arg[..]); req.append("\"]}");
        var pnodes: json::Node[>..] = [];
        var pjbuf: u8[>..] = [];
        let proot, jerr = json::parse(req[..], pnodes, pjbuf);
        if jerr.len == 0 {
            var out: u8[>..] = [];
            if cmd[..] == "diff.stage" {
                let _ = git_diff_ops::post_stage_json(bdb, proot, ".", out);
            } else {
                let _ = git_diff_ops::post_unstage_json(bdb, proot, ".", out);
            }
        }
        refresh_diff_from_repo(m);
        return true;
    }
    if cmd[..] == "diff.stage_scope" || cmd[..] == "diff.unstage_scope" {
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) { return false; }
        defer kboot_orm::db_close(bdb);
        let is_untracked_grp = arg[..] == "__group_untracked__" || starts_with(arg[..], "U:");
        let has_dir = arg.len > 2 && (starts_with(arg[..], "C:") || starts_with(arg[..], "U:"));
        let dpref = if has_dir { arg[2..] } else { "" };
        var req: u8[>..] = [];
        req.append("{\"dir\":\""); jesc(req, m.repo_dir[..]); req.append("\",\"paths\":[");
        var cnt: i32 = 0;
        for fi in m.diff_files.len {
            let p = m.diff_files[fi].path[..];
            if has_dir && split_diff_ctx::dir_of_path(p) != dpref { continue; }
            if !has_dir {
                let b = m.diff_files[fi].bucket;
                if is_untracked_grp && b != 1 && b != 3 { continue; }
            }
            if cnt > 0 { req.push(','); }
            req.push('"'); jesc(req, p); req.push('"');
            cnt += 1;
        }
        req.append("]}");
        if cnt > 0 {
            var pnodes: json::Node[>..] = [];
            var pjbuf: u8[>..] = [];
            let proot, jerr = json::parse(req[..], pnodes, pjbuf);
            if jerr.len == 0 {
                var out: u8[>..] = [];
                if cmd[..] == "diff.stage_scope" {
                    let _ = git_diff_ops::post_stage_json(bdb, proot, ".", out);
                } else {
                    let _ = git_diff_ops::post_unstage_json(bdb, proot, ".", out);
                }
            }
        }
        refresh_diff_from_repo(m);
        return true;
    }
    if cmd[..] == "diff.hunk_stage" || cmd[..] == "diff.hunk_unstage" || cmd[..] == "diff.hunk_discard" {
        if patch_txt.len == 0 { return false; }
        var bdb, berr = build_store::open_build_db();
        if kboot_ddd::is_err(berr) { return false; }
        defer kboot_orm::db_close(bdb);
        let pact = if cmd[..] == "diff.hunk_stage" { "stage" } else if cmd[..] == "diff.hunk_unstage" { "unstage" } else { "discard" };
        var req: u8[>..] = [];
        req.append("{\"dir\":\""); jesc(req, m.repo_dir[..]);
        req.append("\",\"action\":\""); req.append(pact);
        req.append("\",\"patch\":\""); jesc(req, patch_txt[..]); req.append("\"}");
        var pnodes: json::Node[>..] = [];
        var pjbuf: u8[>..] = [];
        let proot, jerr = json::parse(req[..], pnodes, pjbuf);
        if jerr.len == 0 {
            var out: u8[>..] = [];
            let _ = git_diff_ops::post_apply_patch_json(bdb, proot, ".", out);
        }
        refresh_diff_from_repo(m);
        return true;
    }
    if cmd[..] == "diff.select_file" {
        refresh_diff_from_repo(m);
        return true;
    }
    if cmd[..] == "host.refresh" || cmd[..] == "cache.gc" {
        refresh_host_and_builds(m);
        return true;
    }
    return false;
}

// Serialize KGPUI retained Semantics tree into deterministic Agent-readable JSON.
fn serialize_semantics_json(sem: const kgpui::Semantics&, out: u8[>..]&) {
    out.clear();
    out.append("{\"generation\":");
    out.append(str(sem.generation)[..]);
    out.append(",\"focus\":");
    out.append(str(sem.focus)[..]);
    out.append(",\"node_count\":");
    out.append(str(sem.nodes.len)[..]);
    out.append(",\"nodes\":[");
    for i in sem.nodes.len {
        if i > 0 { out.push(','); }
        let n = sem.nodes[i];
        let label = sem.bytes[n.name..n.value];
        let val = sem.bytes[n.value..n.end];
        out.append("{\"id\":"); out.append(str(n.id)[..]);
        out.append(",\"parent\":"); out.append(str(n.parent)[..]);
        out.append(",\"role\":\""); out.append(role_name(n.role));
        out.append("\",\"name\":\""); jesc(out, label);
        out.append("\",\"value\":\""); jesc(out, val);
        out.append("\",\"enabled\":"); out.append(if n.enabled { "true" } else { "false" });
        out.append(",\"actionable\":"); out.append(if n.enabled && !n.busy && kgpui::pressable(n.role) { "true" } else { "false" });
        out.append(",\"bounds\":{\"x\":"); out.append(str(n.bounds.x as! i64)[..]);
        out.append(",\"y\":"); out.append(str(n.bounds.y as! i64)[..]);
        out.append(",\"w\":"); out.append(str(n.bounds.w as! i64)[..]);
        out.append(",\"h\":"); out.append(str(n.bounds.h as! i64)[..]);
        out.append("}}");
    }
    out.append("]}");
}

// Progressive-discovery `describe` with bounded pagination (256..32768 bytes, modeled on expo/exact/agent/mcp).
fn describe_schema_json(scope: const u8[:], offset_req: i64, max_bytes_req: i64, out: u8[>..]&) {
    var full: u8[>..] = [];
    if scope == "ops" || scope == "" {
        full.append("{\"scope\":\"ops\",\"operations\":[");
        full.append("{\"op\":\"nav.view\",\"args\":\"dev|mobile|changes|overview|projects|workflows|builds|detail|runners|vms|envs|artifacts|releases|cache|settings\",\"effect\":\"ui\"},");
        full.append("{\"op\":\"nav.pillar\",\"args\":\"dev|mobile|changes|build\",\"effect\":\"ui\"},");
        full.append("{\"op\":\"ui.click_id\",\"args\":\"<semantic_node_id>\",\"effect\":\"ui\"},");
        full.append("{\"op\":\"ui.toggle_theme\",\"args\":\"\",\"effect\":\"ui\"},");
        full.append("{\"op\":\"ui.toggle_locale\",\"args\":\"\",\"effect\":\"ui\"},");
        full.append("{\"op\":\"clock.advance\",\"args\":\"<delta_ms>\",\"effect\":\"clock\"},");
        full.append("{\"op\":\"clock.settle\",\"args\":\"<max_steps>\",\"effect\":\"clock\"},");
        full.append("{\"op\":\"diff.stage\",\"args\":\"<rel_path>\",\"effect\":\"git_write\"},");
        full.append("{\"op\":\"diff.unstage\",\"args\":\"<rel_path>\",\"effect\":\"git_write\"},");
        full.append("{\"op\":\"dev.trigger_all\",\"args\":\"\",\"effect\":\"dev_control\"},");
        full.append("{\"op\":\"ui.snap\",\"args\":\"<out_png_path>\",\"effect\":\"artifact\"}");
        full.append("]}");
    } else if scope == "views" {
        full.append("{\"scope\":\"views\",\"count\":15,\"views\":[\"dev\",\"mobile\",\"changes\",\"overview\",\"projects\",\"workflows\",\"builds\",\"detail\",\"runners\",\"vms\",\"envs\",\"artifacts\",\"releases\",\"cache\",\"settings\"]}");
    } else {
        full.append("{\"scope\":\"session\",\"protocol\":\"ndjson-seq-checkpoint\",\"mcp_primitives\":[\"describe\",\"probe\",\"dry_run\",\"invoke\",\"query\"]}");
    }
    let lim = agent_session_ctx::clamp_page_bytes(max_bytes_req);
    let off = if offset_req < 0 { 0 } else if offset_req > full.len { full.len } else { offset_req };
    var end = off + lim;
    if end > full.len { end = full.len; }
    out.clear();
    out.append("{\"total_bytes\":"); out.append(str(full.len)[..]);
    out.append(",\"offset\":"); out.append(str(off)[..]);
    out.append(",\"truncated\":"); out.append(if end < full.len { "true" } else { "false" });
    out.append(",\"chunk\":\""); jesc(out, full[off..end]);
    out.append("\"}");
}

// `probe`: returns live affordances available right now from KGPUI Semantics + KAct state.
fn serialize_probe_json(m: const dashboard_model::DashboardModel&, sem: const kgpui::Semantics&,
                        gate: const agent_session_ctx::SessionGateState&, out: u8[>..]&) {
    out.clear();
    out.append("{\"active_view\":\"");
    out.append(dashboard_nav_ctx::view_to_name(m.nav.active_view));
    out.append("\",\"checkpoint\":"); out.append(str(gate.checkpoint)[..]);
    out.append(",\"clock_ms\":"); out.append(str(gate.clock_ms)[..]);
    out.append(",\"budget_remaining\":"); out.append(str(gate.budget_limit - gate.budget_used)[..]);
    out.append(",\"affordances\":[");
    var count: i64 = 0;
    for i in sem.nodes.len {
        let n = sem.nodes[i];
        if !n.enabled || n.busy || !kgpui::pressable(n.role) { continue; }
        if count > 0 { out.push(','); }
        let label = sem.bytes[n.name..n.value];
        out.append("{\"op\":\"ui.click_id\",\"id\":"); out.append(str(n.id)[..]);
        out.append(",\"role\":\""); out.append(role_name(n.role));
        out.append("\",\"label\":\""); jesc(out, label);
        out.append("\"}");
        count += 1;
        if count >= 48 { break; }
    }
    out.append("],\"domain_ops\":[\"nav.view\",\"nav.pillar\",\"clock.advance\",\"clock.settle\",\"diff.stage\",\"diff.unstage\",\"dev.trigger_all\",\"ui.toggle_theme\",\"ui.toggle_locale\",\"ui.snap\",\"mobile.select_device\",\"mobile.rotate\",\"mobile.touch.tap\",\"mobile.touch.swipe\",\"mobile.touch.pinch\",\"mobile.keyboard\",\"mobile.deep_link\",\"mobile.reload\",\"mobile.tick\",\"mobile.watch_reload\",\"mobile.build\",\"mobile.run\",\"mobile.host_screenshot\",\"mobile.sideload.add_source\",\"mobile.sideload.inspect\",\"mobile.sideload.install\",\"mobile.store.install\",\"mobile.probe_host\",\"mobile.snap\"]}");
}

// `query`: structured read-only observation of live KGPUI Dashboard + KUI Mobile Studio + Session state.
fn serialize_query_json(m: const dashboard_model::DashboardModel&, sem: const kgpui::Semantics&,
                        gate: const agent_session_ctx::SessionGateState&, path: const u8[:], out: u8[>..]&) {
    if path == "ui.tree" || path == "semantics" {
        serialize_semantics_json(sem, out);
        return;
    }
    out.clear();
    out.append("{\"path\":\""); jesc(out, path);
    out.append("\",\"active_view\":\""); out.append(dashboard_nav_ctx::view_to_name(m.nav.active_view));
    out.append("\",\"pillar\":"); out.append(str(dashboard_nav_ctx::view_to_pillar(dashboard_nav_ctx::clamp_view(m.nav.active_view)))[..]);
    out.append(",\"theme\":\""); out.append(if m.nav.theme == 1 { "dark" } else { "light" });
    out.append("\",\"locale\":\""); out.append(if m.nav.locale == 1 { "en" } else { "zh" });
    out.append("\",\"checkpoint\":"); out.append(str(gate.checkpoint)[..]);
    out.append(",\"clock_ms\":"); out.append(str(gate.clock_ms)[..]);
    out.append(",\"dev_resources\":"); out.append(str(m.dev_resources.len)[..]);
    out.append(",\"dev_logs\":"); out.append(str(m.dev_logs.len)[..]);
    out.append(",\"diff_files\":"); out.append(str(m.diff_files.len)[..]);
    out.append(",\"diff_staged\":"); out.append(str(m.diff_staged_count)[..]);
    out.append(",\"semantic_nodes\":"); out.append(str(sem.nodes.len)[..]);
    out.append("}");
}

// Execute a committed agent operation against the live KGPUI TestDriver + Model.
fn apply_committed_op(m: dashboard_model::DashboardModel&, driver: kgpui::TestDriver&,
                      tree: kgpui::Tree&, elements: kgpui::Elements&, scene: kgpui::Scene&,
                      sem: kgpui::Semantics&, log_list: kgpui::ListState&, log_heights: kgpui::Heights&,
                      gate: agent_session_ctx::SessionGateState&, dev_db_path: const u8[:],
                      op: const u8[:], arg: const u8[:], summary_out: u8[>..]&) -> bool {
    summary_out.clear();
    if op == "nav.view" {
        let v = dashboard_nav_ctx::view_from_name(arg);
        if v < 0 { summary_out.append("unknown_view"); return false; }
        let _ = dashboard_model::apply_action(m, dashboard_model::ACT_VIEW_BASE + v);
        summary_out.append(str("switched view to ", dashboard_nav_ctx::view_to_name(m.nav.active_view))[..]);
    } else if op == "nav.pillar" {
        let p: i32 = if arg == "changes" || arg == "diff" { 1 } else if arg == "build" { 2 } else { 0 };
        let _ = dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + p);
        summary_out.append(str("switched pillar to ", arg)[..]);
    } else if op == "ui.toggle_theme" {
        let _ = dashboard_model::apply_action(m, dashboard_model::ACT_TOGGLE_THEME);
        summary_out.append(if m.nav.theme == 1 { "theme=dark" } else { "theme=light" });
    } else if op == "ui.toggle_locale" {
        let _ = dashboard_model::apply_action(m, dashboard_model::ACT_TOGGLE_LOCALE);
        summary_out.append(if m.nav.locale == 1 { "locale=en" } else { "locale=zh" });
    } else if op == "ui.click_id" {
        let nid, ok = parse_int(arg);
        if !ok || nid <= 0 { summary_out.append("invalid_node_id"); return false; }
        let act = elements.element_action(tree, nid);
        if act <= 0 { summary_out.append("node_not_clickable"); return false; }
        let _ = dashboard_model::apply_action(m, act);
        summary_out.append(str("clicked node ", nid, " action=", act)[..]);
    } else if op == "clock.advance" {
        let d, ok = parse_int(arg);
        if !ok || d < 0 { summary_out.append("invalid_delta_ms"); return false; }
        let now_ms = agent_session_ctx::gate_advance_clock(gate, d);
        let _ = kgpui::advance_ms(driver, d);
        summary_out.append(str("clock_ms=", now_ms)[..]);
    } else if op == "clock.settle" {
        let req_s, ok = parse_int(arg);
        let steps = agent_session_ctx::clamp_settle_steps(if ok { req_s as! i32 } else { 64 });
        let _ = kgpui::advance_ms(driver, 16);
        let now_ms = agent_session_ctx::gate_advance_clock(gate, 16);
        summary_out.append(str("settled steps<=", steps, " clock_ms=", now_ms)[..]);
    } else if op == "diff.stage" {
        m.pending_cmd = kboot_ddd::clip("diff.stage", 63);
        m.pending_arg = kboot_ddd::clip(arg, 127);
        let _ = drain_pending_cmd(m, dev_db_path);
        summary_out.append(str("staged ", arg)[..]);
    } else if op == "diff.unstage" {
        m.pending_cmd = kboot_ddd::clip("diff.unstage", 63);
        m.pending_arg = kboot_ddd::clip(arg, 127);
        let _ = drain_pending_cmd(m, dev_db_path);
        summary_out.append(str("unstaged ", arg)[..]);
    } else if op == "dev.trigger_all" {
        let _ = dashboard_model::apply_action(m, dashboard_model::ACT_DEV_TRIGGER_ALL);
        let _ = drain_pending_cmd(m, dev_db_path);
        summary_out.append("triggered_all_resources");
    } else {
        summary_out.append("unsupported_op");
        return false;
    }

    // Re-render KGPUI retained scene & refresh Semantics snapshot atomically
    let ok_r = dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, m, log_list, log_heights);
    if !ok_r { summary_out.append(" render_failed_rolled_back"); return false; }
    let _ = elements.paint_elements(tree, driver.state, scene);
    let _ = elements.describe_elements(tree, driver.state, sem);
    return true;
}
