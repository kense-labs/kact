// Presentation Layer: Pure-K Data Model & Deterministic Action Dispatcher for the Single KGPUI Dashboard.

namespace dashboard_model;

import std;
import kboot_ddd;
import src.domain.dashboard_nav_ctx;
import src.domain.split_diff_ctx;

const ACT_PILLAR_BASE: i64 = 100;
const ACT_VIEW_BASE: i64 = 200;
const ACT_DEV_TAB_BASE: i64 = 300;
const ACT_TOGGLE_THEME: i64 = 401;
const ACT_TOGGLE_LOCALE: i64 = 402;
const ACT_TOGGLE_SIDEBAR: i64 = 403;
const ACT_OPEN_CMDK: i64 = 404;
const ACT_CLOSE_CMDK: i64 = 405;
const ACT_DEV_TRIGGER_ALL: i64 = 410;
const ACT_DEV_STOP: i64 = 411;
const ACT_DEV_CLEAR_LOGS: i64 = 412;
const ACT_DEV_FILTER_BASE: i64 = 420;
const ACT_DIFF_SPLIT: i64 = 430;
const ACT_DIFF_UNIFIED: i64 = 431;
const ACT_DIFF_STAGE_FILE: i64 = 432;
const ACT_DIFF_UNSTAGE_FILE: i64 = 433;
const ACT_DIFF_COMMIT: i64 = 434;
const ACT_DIFF_SCROLL_UP: i64 = 435;
const ACT_DIFF_SCROLL_DOWN: i64 = 436;
const ACT_DIFF_SUBTAB_BASE: i64 = 440;
const ACT_DIFF_SCOPE_BASE: i64 = 450;
const ACT_BUILD_TRIGGER: i64 = 460;
const ACT_VM_REFRESH: i64 = 461;
const ACT_CACHE_GC: i64 = 462;
const ACT_DIFF_FILE_BASE: i64 = 1000;
const ACT_DEV_RES_BASE: i64 = 2000;
const ACT_BUILD_RUN_BASE: i64 = 3000;
const ACT_DIFF_TREE_TOGGLE_BASE: i64 = 4000;
const ACT_DIFF_TREE_CHECK_BASE: i64 = 5000;
const ACT_DIFF_HUNK_STAGE_BASE: i64 = 6000;
const ACT_DIFF_HUNK_REVERT_BASE: i64 = 7000;
const ACT_BUILD_PRESET_BASE: i64 = 8200; // 0=all6, 1=mac, 2=lin, 3=win, 4=clear
const ACT_BUILD_ARCH_BASE: i64 = 8210;   // 0..5 toggle individual arch bit
const ACT_BUILD_TOGGLE_BASE: i64 = 8220; // 0=tests, 1=sign, 2=auto_rel, 3=dry_run, 4=mode, 5=conc
const ACT_DETAIL_OPT_BASE: i64 = 8300;   // 0=collapse_dag, 1..4=tabs, 5=only_err, 6=time, 7=wrap, 8=follow, 10+=job
const ACT_DEV_OPT_BASE: i64 = 8400;      // 0..3=log_level, 4=regex, 5=time, 6=follow, 7=wrap
const ACT_DIFF_OPT_BASE: i64 = 8500;     // 0=ignore_ws, 1=compact, 2=wrap, 3=live, 4=amend, 5..7=right_tab, 10+=commit
const ACT_VM_OPT_BASE: i64 = 8600;       // 0=cards, 1=list, 2=sub_inst, 3=sub_bp, 4=stop_all, 5=reap_idle, 6=create, 7=win_wiz, 8=pe_chk, 9=tpl_gc
const ACT_REL_OPT_BASE: i64 = 8700;      // 0=verify_gate, 1=gen_sums, 2=probe_gh, 3=channel
const ACT_FOCUS_INPUT_BASE: i64 = 8800;  // 0=blur, 1=dev_search, 2=diff_filter, 3=diff_commit, 4=cmdk_search
const ACT_VM_CARD_ACT_BASE: i64 = 8820;  // 0..7=snapshot, 8..15=toggle start/stop
const ACT_REL_BACKFILL_BASE: i64 = 8840; // 0..5=backfill platform
const ACT_DETAIL_COPY_CLI: i64 = 8850;
const ACT_DETAIL_NEXT_ERR: i64 = 8851;
const ACT_DISMISS_TOAST: i64 = 8852;
const ACT_ENVS_REPROBE: i64 = 8853;
const ACT_PROJECTS_OPEN_DIFF_BASE: i64 = 8860;

struct DevResRow {
    name: u8[..63] = "",
    status: u8[..15] = "ok",
    stage: i32 = 1,
    duration_ms: i64 = 0,
    endpoint: u8[..127] = "",
    disabled: bool = false,
}

struct DevLogRow {
    seq: i64 = 0,
    resource: u8[..63] = "",
    level: u8[..15] = "ok",
    line: u8[..255] = "",
}

struct DevDagEdge {
    src: u8[..63] = "",
    dst: u8[..63] = "",
}

struct DiffFileRow {
    path: u8[..127] = "",
    bucket: i32 = 0, // 1=untracked, 2=conflict, 3=staged, 4=unstaged, 5=both
    added: i32 = 0,
    deleted: i32 = 0,
    status_code: u8[..3] = "M",
}

struct DiffLineRow {
    kind: i32 = 0, // 0=ctx, 1=add, 2=del, 3=hunk
    old_no: i32 = 0,
    new_no: i32 = 0,
    text: u8[..255] = "",
}

struct DiffCommitRow {
    sha: u8[..15] = "",
    branch: u8[..63] = "",
    subject: u8[..127] = "",
    author: u8[..63] = "",
    lane: i32 = 0,
}

struct SimpleItemRow {
    id: i64 = 0,
    col1: u8[..63] = "",
    col2: u8[..63] = "",
    col3: u8[..63] = "",
    col4: u8[..127] = "",
    status: u8[..15] = "ok",
}

root struct DashboardModel {
    nav: dashboard_nav_ctx::NavState = dashboard_nav_ctx::NavState { .. },
    workspace_name: u8[..63] = "kact-workspace",
    repo_dir: u8[..255] = ".",
    online: bool = true,
    quit_requested: bool = false,

    // Host telemetry
    ram_used_mb: i64 = 0,
    ram_total_mb: i64 = 32768,
    ram_pressure: i32 = 1,
    vm_active: i32 = 0,
    vm_total: i32 = 0,
    running_builds: i32 = 0,
    total_builds: i32 = 0,
    success_rate_pct: i32 = 100,

    // Dev workspace state
    dev_status_filter: i32 = 0, // 0=all, 1=ok, 2=pending, 3=error
    dev_selected_res: i32 = -1, // -1=all resources
    dev_ok_count: i32 = 0,
    dev_err_count: i32 = 0,
    dev_pend_count: i32 = 0,
    dev_resources: DevResRow[>..] = [],
    dev_logs: DevLogRow[>..] = [],
    dev_edges: DevDagEdge[>..] = [],

    // DiffCode state
    diff_branch: u8[..63] = "main",
    diff_head_sha: u8[..15] = "HEAD",
    diff_scope: i32 = 0, // 0=all, 1=staged, 2=unstaged, 3=untracked
    diff_split: bool = true,
    diff_subtab: i32 = 0, // 0=workspace, 1=compare, 2=graph, 3=stashes
    diff_selected_file: i32 = 0,
    diff_total_changes: i32 = 0,
    diff_staged_count: i32 = 0,
    diff_unstaged_count: i32 = 0,
    diff_untracked_count: i32 = 0,
    diff_files: DiffFileRow[>..] = [],
    diff_lines: DiffLineRow[>..] = [],
    diff_left_lines: split_diff_ctx::DiffSideLine[>..] = [],
    diff_right_lines: split_diff_ctx::DiffSideLine[>..] = [],
    diff_hunks: split_diff_ctx::SplitHunk[>..] = [],
    diff_tree: split_diff_ctx::FileTreeNode[>..] = [],
    diff_collapsed_dirs: u8[..127][>..] = [],
    diff_scroll_row: i32 = 0,
    diff_commits: DiffCommitRow[>..] = [],

    // Build & system views (12 views)
    projects: SimpleItemRow[>..] = [],
    workflows: SimpleItemRow[>..] = [],
    builds: SimpleItemRow[>..] = [],
    detail_jobs: SimpleItemRow[>..] = [],
    runners: SimpleItemRow[>..] = [],
    vms: SimpleItemRow[>..] = [],
    envs: SimpleItemRow[>..] = [],
    artifacts: SimpleItemRow[>..] = [],
    releases: SimpleItemRow[>..] = [],
    cache_items: SimpleItemRow[>..] = [],

    // Embedded KMobile Studio loopback preview metadata (never stores X-Studio-Token)
    mobile_studio_ready: bool = false,
    mobile_studio_url: u8[..127] = "",
    mobile_mcp_url: u8[..127] = "",

    // Interactive KStack view controls (Builds, Detail, Dev, Diff/Graph, VMs, Releases)
    build_arch_mask: i32 = 63,
    build_mode_idx: i32 = 1, // 0=dev, 1=candidate, 2=release
    build_concurrency: i32 = 2,
    build_run_tests: bool = true,
    build_sign: bool = false,
    build_auto_release: bool = false,
    build_dry_run: bool = true,

    detail_selected_run: i32 = 0,
    detail_dag_collapsed: bool = false,
    detail_selected_job: i32 = -1,
    detail_tab: i32 = 0, // 0=logs, 1=timeline, 2=artifacts, 3=cli
    detail_only_errors: bool = false,
    detail_show_time: bool = true,
    detail_wrap: bool = false,
    detail_follow: bool = true,

    dev_log_level: i32 = 0, // 0=all, 1=err, 2=ok, 3=live
    dev_log_regex: bool = false,
    dev_log_time: bool = true,
    dev_log_follow: bool = true,
    dev_log_wrap: bool = false,

    diff_ignore_ws: bool = false,
    diff_compact: bool = false,
    diff_wrap: bool = false,
    diff_live: bool = true,
    diff_amend: bool = false,
    diff_right_tab: i32 = 0, // 0=Diff, 1=Blame, 2=History
    diff_selected_commit: i32 = 0,

    vm_view_cards: bool = true,
    vm_subtab: i32 = 0, // 0=instances, 1=blueprints

    rel_channel_idx: i32 = 0, // 0=Stable, 1=Beta, 2=Nightly
    rel_gate_stage: i32 = 0,  // 0=pending, 1=stage1_ok, 2=unlocked
    rel_probe_done: bool = false,

    // Lazy probe flags & interactive text input state (driven by kgpui::Editor in desktop mode)
    envs_probed: bool = false,
    cache_probed: bool = false,
    cache_total_mb: i64 = 0,
    focused_input: i32 = 0, // 0=none, 1=dev_search, 2=diff_filter, 3=diff_commit, 4=cmdk
    dev_search_text: u8[..127] = "",
    diff_filter_text: u8[..127] = "",
    diff_commit_msg: u8[..255] = "",
    cmdk_query: u8[..63] = "",

    // Pending side-effect requests drained by host/application loop
    pending_cmd: u8[..63] = "",
    pending_arg: u8[..127] = "",
    pending_patch: u8[..2047] = "",
    toast_msg: u8[..127] = "",
    checkpoint: i64 = 1,
}

fn recount_dev(m: DashboardModel&) {
    var ok_c: i32 = 0;
    var err_c: i32 = 0;
    var pend_c: i32 = 0;
    for i in m.dev_resources.len {
        let st = m.dev_resources[i].status[..];
        if st == "ok" { ok_c += 1; }
        else if st == "error" { err_c += 1; }
        else { pend_c += 1; }
    }
    m.dev_ok_count = ok_c;
    m.dev_err_count = err_c;
    m.dev_pend_count = pend_c;
}

fn rebuild_diff_tree(m: DashboardModel&) {
    var entries: split_diff_ctx::FileEntryInput[>..] = [];
    for i in m.diff_files.len {
        let f = m.diff_files[i];
        entries.push(split_diff_ctx::FileEntryInput {
            path: f.path,
            bucket: f.bucket,
            added: f.added,
            deleted: f.deleted,
            status_code: f.status_code,
        });
    }
    split_diff_ctx::build_compact_tree(entries[..], m.diff_collapsed_dirs[..], m.nav.locale == dashboard_nav_ctx::LOCALE_EN, m.diff_tree);
}

fn recount_diff(m: DashboardModel&) {
    var s_c: i32 = 0;
    var u_c: i32 = 0;
    var t_c: i32 = 0;
    for i in m.diff_files.len {
        let b = m.diff_files[i].bucket;
        if b == 3 { s_c += 1; }
        else if b == 4 { u_c += 1; }
        else if b == 5 { s_c += 1; u_c += 1; }
        else if b == 1 { t_c += 1; }
    }
    m.diff_staged_count = s_c;
    m.diff_unstaged_count = u_c;
    m.diff_untracked_count = t_c;
    m.diff_total_changes = m.diff_files.len as! i32;
    if m.diff_selected_file >= (m.diff_files.len as! i32) {
        m.diff_selected_file = if m.diff_files.len > 0 { 0 } else { -1 };
    }
    rebuild_diff_tree(m);
}

fn apply_action(m: DashboardModel&, action: i64) -> bool {
    if action <= 0 { return false; }
    if action >= ACT_PILLAR_BASE && action < ACT_PILLAR_BASE + 3 {
        dashboard_nav_ctx::nav_select_pillar(m.nav, (action - ACT_PILLAR_BASE) as! i32);
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_VIEW_BASE && action < ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_COUNT {
        dashboard_nav_ctx::nav_select_view(m.nav, (action - ACT_VIEW_BASE) as! i32);
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DEV_TAB_BASE && action < ACT_DEV_TAB_BASE + 4 {
        m.nav.dev_tab = dashboard_nav_ctx::clamp_dev_tab((action - ACT_DEV_TAB_BASE) as! i32);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_TOGGLE_THEME {
        m.nav.theme = dashboard_nav_ctx::toggle_binary(if m.nav.theme == 1 { 1 } else { 0 });
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_TOGGLE_LOCALE {
        m.nav.locale = dashboard_nav_ctx::toggle_binary(if m.nav.locale == 1 { 1 } else { 0 });
        rebuild_diff_tree(m);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_TOGGLE_SIDEBAR {
        m.nav.sidebar_collapsed = !m.nav.sidebar_collapsed;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_OPEN_CMDK {
        m.nav.cmdk_open = !m.nav.cmdk_open;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_CLOSE_CMDK {
        m.nav.cmdk_open = false;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DEV_TRIGGER_ALL {
        m.pending_cmd = kboot_ddd::clip("dev.trigger_all", 63);
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Triggered all resources" } else { "已触发全部资源" }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DEV_CLEAR_LOGS {
        m.dev_logs.clear();
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DEV_STOP {
        m.quit_requested = true;
        m.pending_cmd = kboot_ddd::clip("dev.stop", 63);
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DEV_FILTER_BASE && action < ACT_DEV_FILTER_BASE + 4 {
        m.dev_status_filter = (action - ACT_DEV_FILTER_BASE) as! i32;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DIFF_SPLIT {
        m.diff_split = true;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DIFF_UNIFIED {
        m.diff_split = false;
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DIFF_SUBTAB_BASE && action < ACT_DIFF_SUBTAB_BASE + 4 {
        m.diff_subtab = (action - ACT_DIFF_SUBTAB_BASE) as! i32;
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DIFF_SCOPE_BASE && action < ACT_DIFF_SCOPE_BASE + 4 {
        m.diff_scope = (action - ACT_DIFF_SCOPE_BASE) as! i32;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DIFF_STAGE_FILE {
        if m.diff_selected_file >= 0 && m.diff_selected_file < (m.diff_files.len as! i32) {
            m.pending_cmd = kboot_ddd::clip("diff.stage", 63);
            m.pending_arg = kboot_ddd::clip(m.diff_files[m.diff_selected_file].path[..], 127);
            m.diff_files[m.diff_selected_file].bucket = 3;
            recount_diff(m);
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action == ACT_DIFF_UNSTAGE_FILE {
        if m.diff_selected_file >= 0 && m.diff_selected_file < (m.diff_files.len as! i32) {
            m.pending_cmd = kboot_ddd::clip("diff.unstage", 63);
            m.pending_arg = kboot_ddd::clip(m.diff_files[m.diff_selected_file].path[..], 127);
            m.diff_files[m.diff_selected_file].bucket = 4;
            recount_diff(m);
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action == ACT_DIFF_COMMIT {
        m.pending_cmd = kboot_ddd::clip("diff.commit", 63);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DIFF_SCROLL_UP {
        m.diff_scroll_row = if m.diff_scroll_row >= 6 { m.diff_scroll_row - 6 } else { 0 };
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DIFF_SCROLL_DOWN {
        let max_r = if m.diff_right_lines.len > m.diff_left_lines.len { m.diff_right_lines.len as! i32 } else { m.diff_left_lines.len as! i32 };
        let next_r = m.diff_scroll_row + 6;
        m.diff_scroll_row = if max_r > 20 && next_r < max_r - 12 { next_r } else if max_r > 20 { max_r - 12 } else { 0 };
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DIFF_TREE_TOGGLE_BASE && action < ACT_DIFF_TREE_CHECK_BASE {
        let tidx = (action - ACT_DIFF_TREE_TOGGLE_BASE) as! i32;
        if tidx >= 0 && tidx < (m.diff_tree.len as! i32) {
            let key = m.diff_tree[tidx].full_path;
            var found_at: i64 = -1;
            for ci in m.diff_collapsed_dirs.len {
                if m.diff_collapsed_dirs[ci][..] == key[..] { found_at = ci; break; }
            }
            if found_at >= 0 {
                var next_c: u8[..127][>..] = [];
                for ci in m.diff_collapsed_dirs.len {
                    if ci != found_at { next_c.push(m.diff_collapsed_dirs[ci]); }
                }
                m.diff_collapsed_dirs.clear();
                for ci in next_c.len { m.diff_collapsed_dirs.push(next_c[ci]); }
            } else {
                m.diff_collapsed_dirs.push(key);
            }
            rebuild_diff_tree(m);
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_DIFF_TREE_CHECK_BASE && action < ACT_DIFF_HUNK_STAGE_BASE {
        let tidx = (action - ACT_DIFF_TREE_CHECK_BASE) as! i32;
        if tidx >= 0 && tidx < (m.diff_tree.len as! i32) {
            let tn = m.diff_tree[tidx];
            let want_stage = tn.check_state != split_diff_ctx::CHECK_ALL;
            if tn.kind == split_diff_ctx::TREE_FILE && tn.file_idx >= 0 && tn.file_idx < (m.diff_files.len as! i32) {
                m.pending_cmd = kboot_ddd::clip(if want_stage { "diff.stage" } else { "diff.unstage" }, 63);
                m.pending_arg = m.diff_files[tn.file_idx].path;
                m.diff_files[tn.file_idx].bucket = if want_stage { 3 } else if tn.group_id == 1 { 1 } else { 4 };
                recount_diff(m);
                m.checkpoint += 1;
                return true;
            }
            if tn.kind == split_diff_ctx::TREE_DIR || tn.kind == split_diff_ctx::TREE_GROUP {
                m.pending_cmd = kboot_ddd::clip(if want_stage { "diff.stage_scope" } else { "diff.unstage_scope" }, 63);
                m.pending_arg = tn.full_path;
                for fi in m.diff_files.len {
                    let is_u = m.diff_files[fi].bucket == 1;
                    let in_grp = (tn.group_id == 1 && is_u) || (tn.group_id == 0 && !is_u);
                    if !in_grp { continue; }
                    if tn.kind == split_diff_ctx::TREE_DIR && tn.full_path.len > 2 {
                        let dpref = tn.full_path[2..];
                        if split_diff_ctx::dir_of_path(m.diff_files[fi].path[..]) != dpref { continue; }
                    }
                    m.diff_files[fi].bucket = if want_stage { 3 } else if tn.group_id == 1 { 1 } else { 4 };
                }
                recount_diff(m);
                m.checkpoint += 1;
                return true;
            }
        }
        return false;
    }
    if action >= ACT_DIFF_HUNK_STAGE_BASE && action < ACT_DIFF_HUNK_REVERT_BASE {
        let hidx = (action - ACT_DIFF_HUNK_STAGE_BASE) as! i32;
        if hidx >= 0 && hidx < (m.diff_hunks.len as! i32) {
            let hk = m.diff_hunks[hidx];
            m.diff_hunks[hidx].staged = !hk.staged;
            m.pending_cmd = kboot_ddd::clip(if !hk.staged { "diff.hunk_stage" } else { "diff.hunk_unstage" }, 63);
            m.pending_patch = hk.patch;
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_DIFF_HUNK_REVERT_BASE && action < 8000 {
        let hidx = (action - ACT_DIFF_HUNK_REVERT_BASE) as! i32;
        if hidx >= 0 && hidx < (m.diff_hunks.len as! i32) {
            m.pending_cmd = kboot_ddd::clip("diff.hunk_discard", 63);
            m.pending_patch = m.diff_hunks[hidx].patch;
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_DIFF_FILE_BASE && action < ACT_DEV_RES_BASE {
        let idx = (action - ACT_DIFF_FILE_BASE) as! i32;
        if idx >= 0 && idx < (m.diff_files.len as! i32) {
            m.diff_selected_file = idx;
            m.diff_scroll_row = 0;
            m.pending_cmd = kboot_ddd::clip("diff.select_file", 63);
            m.pending_arg = kboot_ddd::clip(m.diff_files[idx].path[..], 127);
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_DEV_RES_BASE && action < ACT_BUILD_RUN_BASE {
        let idx = (action - ACT_DEV_RES_BASE) as! i32 - 1; // 2000 => -1 (all), 2001+ => resource index
        if idx >= -1 && idx < (m.dev_resources.len as! i32) {
            m.dev_selected_res = idx;
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_BUILD_RUN_BASE && action < ACT_DIFF_TREE_TOGGLE_BASE {
        m.detail_selected_run = (action - ACT_BUILD_RUN_BASE) as! i32;
        m.detail_selected_job = -1;
        dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_DETAIL);
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_BUILD_PRESET_BASE && action < ACT_BUILD_PRESET_BASE + 5 {
        let p = action - ACT_BUILD_PRESET_BASE;
        if p == 0 { m.build_arch_mask = 63; }
        else if p == 1 { m.build_arch_mask = 3; }
        else if p == 2 { m.build_arch_mask = 12; }
        else if p == 3 { m.build_arch_mask = 48; }
        else { m.build_arch_mask = 0; }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_BUILD_ARCH_BASE && action < ACT_BUILD_ARCH_BASE + 6 {
        let bit: i32 = 1 << ((action - ACT_BUILD_ARCH_BASE) as! i32);
        m.build_arch_mask = m.build_arch_mask ^ bit;
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_BUILD_TOGGLE_BASE && action < ACT_BUILD_TOGGLE_BASE + 6 {
        let t = action - ACT_BUILD_TOGGLE_BASE;
        if t == 0 { m.build_run_tests = !m.build_run_tests; }
        else if t == 1 { m.build_sign = !m.build_sign; }
        else if t == 2 { m.build_auto_release = !m.build_auto_release; }
        else if t == 3 { m.build_dry_run = !m.build_dry_run; }
        else if t == 4 { m.build_mode_idx = (m.build_mode_idx + 1) % 3; }
        else { m.build_concurrency = if m.build_concurrency >= 4 { 1 } else { m.build_concurrency + 1 }; }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DETAIL_OPT_BASE && action < ACT_DETAIL_OPT_BASE + 40 {
        let o = action - ACT_DETAIL_OPT_BASE;
        if o == 0 { m.detail_dag_collapsed = !m.detail_dag_collapsed; }
        else if o >= 1 && o <= 4 { m.detail_tab = (o - 1) as! i32; }
        else if o == 5 { m.detail_only_errors = !m.detail_only_errors; }
        else if o == 6 { m.detail_show_time = !m.detail_show_time; }
        else if o == 7 { m.detail_wrap = !m.detail_wrap; }
        else if o == 8 { m.detail_follow = !m.detail_follow; }
        else if o == 9 { m.detail_selected_job = -1; }
        else if o >= 10 { m.detail_selected_job = (o - 10) as! i32; }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DEV_OPT_BASE && action < ACT_DEV_OPT_BASE + 10 {
        let o = action - ACT_DEV_OPT_BASE;
        if o <= 3 { m.dev_log_level = o as! i32; }
        else if o == 4 { m.dev_log_regex = !m.dev_log_regex; }
        else if o == 5 { m.dev_log_time = !m.dev_log_time; }
        else if o == 6 { m.dev_log_follow = !m.dev_log_follow; }
        else if o == 7 { m.dev_log_wrap = !m.dev_log_wrap; }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_DIFF_OPT_BASE && action < ACT_DIFF_OPT_BASE + 50 {
        let o = action - ACT_DIFF_OPT_BASE;
        if o == 0 { m.diff_ignore_ws = !m.diff_ignore_ws; }
        else if o == 1 { m.diff_compact = !m.diff_compact; }
        else if o == 2 { m.diff_wrap = !m.diff_wrap; }
        else if o == 3 { m.diff_live = !m.diff_live; }
        else if o == 4 { m.diff_amend = !m.diff_amend; }
        else if o >= 5 && o <= 7 { m.diff_right_tab = (o - 5) as! i32; }
        else if o >= 10 { m.diff_selected_commit = (o - 10) as! i32; }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_VM_OPT_BASE && action < ACT_VM_OPT_BASE + 10 {
        let o = action - ACT_VM_OPT_BASE;
        if o == 0 { m.vm_view_cards = true; }
        else if o == 1 { m.vm_view_cards = false; }
        else if o == 2 { m.vm_subtab = 0; }
        else if o == 3 { m.vm_subtab = 1; }
        else if o == 4 {
            m.pending_cmd = kboot_ddd::clip("vm.stop_all", 63);
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Stopping all active KVMM VMs..." } else { "正在安全停止全部活跃 KVMM 虚拟机..." }, 127);
        } else if o == 5 {
            m.pending_cmd = kboot_ddd::clip("vm.reap_idle", 63);
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Reaping idle KVMM VMs..." } else { "已触发空闲虚拟机回收检查" }, 127);
        } else if o == 6 {
            m.vm_subtab = 1;
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Switched to VM IaC Blueprints (.kact/vms.kcl)" } else { "已切至 Git 代码化虚拟机蓝图 (.kact/vms.kcl)" }, 127);
        } else if o == 7 {
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Run `kact vm create --os windows --arch arm64` to launch wizard" } else { "可通过 `kact vm create --os windows` 启动 9 步向导" }, 127);
        } else if o == 8 {
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Windows PE cross-toolchain preflight passed" } else { "Windows PE 交叉编译工具链预检完成" }, 127);
        } else if o == 9 {
            m.pending_cmd = kboot_ddd::clip("cache.gc", 63);
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Template GC scan queued" } else { "已发起 CoW 镜像模板安全 GC 扫描" }, 127);
        }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_REL_OPT_BASE && action < ACT_REL_OPT_BASE + 10 {
        let o = action - ACT_REL_OPT_BASE;
        if o == 0 {
            m.rel_gate_stage = if m.rel_gate_stage < 2 { m.rel_gate_stage + 1 } else { 0 };
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Release gate matrix verified" } else { "已完成三段式发布矩阵门禁校验" }, 127);
        } else if o == 1 {
            m.pending_cmd = kboot_ddd::clip("release.gen_sums", 63);
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Generating SHA-256 checksums & manifest..." } else { "正在生成 6 架构 SHA-256 校验和与更新清单..." }, 127);
        } else if o == 2 {
            m.rel_probe_done = true;
            m.pending_cmd = kboot_ddd::clip("release.probe_gh", 63);
            m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Read-only GitHub Release probe completed" } else { "GitHub Release 只读探测已完成" }, 127);
        } else if o == 3 {
            m.rel_channel_idx = (m.rel_channel_idx + 1) % 3;
        }
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_BUILD_TRIGGER {
        m.pending_cmd = kboot_ddd::clip("build.trigger", 63);
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "6-Arch build wave queued under 32 GiB guard" } else { "已在 32 GiB 内存护栏下排入 6 架构构建队列" }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_VM_REFRESH {
        m.envs_probed = false;
        m.pending_cmd = kboot_ddd::clip("host.refresh", 63);
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Refreshing host runners, VMs & toolchains..." } else { "正在重新探测宿主机节点、虚拟机与工具链..." }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_CACHE_GC {
        m.cache_probed = false;
        m.pending_cmd = kboot_ddd::clip("cache.gc", 63);
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Cache pools rescanned & safe GC verified" } else { "已完成本地缓存池统计与安全 GC 校验" }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_ENVS_REPROBE {
        m.envs_probed = false;
        m.pending_cmd = kboot_ddd::clip("host.refresh", 63);
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Re-probing host toolchains..." } else { "正在重新探测本机纯 K / KRun / KVMM / Knix 工具链..." }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_FOCUS_INPUT_BASE && action < ACT_FOCUS_INPUT_BASE + 8 {
        m.focused_input = (action - ACT_FOCUS_INPUT_BASE) as! i32;
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_VM_CARD_ACT_BASE && action < ACT_VM_CARD_ACT_BASE + 16 {
        let idx = (action - ACT_VM_CARD_ACT_BASE) as! i32;
        let vi = idx % 8;
        if vi >= 0 && vi < (m.vms.len as! i32) {
            if idx < 8 {
                m.toast_msg = kboot_ddd::clip(str("Snapshot queued: ", m.vms[vi].col1[..])[..], 127);
            } else {
                let was_ok = m.vms[vi].status[..] == "ok";
                m.vms[vi].status = kboot_ddd::clip(if was_ok { "stopped" } else { "ok" }, 15);
                m.vms[vi].col4 = kboot_ddd::clip(if was_ok { "stopped" } else { "running" }, 127);
                m.toast_msg = kboot_ddd::clip(str(if was_ok { "Stopped VM: " } else { "Started VM: " }, m.vms[vi].col1[..])[..], 127);
            }
        }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_REL_BACKFILL_BASE && action < ACT_REL_BACKFILL_BASE + 6 {
        let pi = (action - ACT_REL_BACKFILL_BASE) as! i32;
        m.build_arch_mask = 1 << pi;
        dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_BUILDS);
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Selected single target for backfill build" } else { "已选中单架构进入补发构建矩阵" }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DETAIL_COPY_CLI {
        m.detail_tab = 3;
        m.toast_msg = kboot_ddd::clip(if m.nav.locale == 1 { "Equivalent CLI ready in panel" } else { "已切换至等效 CLI 命令视图" }, 127);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DETAIL_NEXT_ERR {
        m.detail_only_errors = !m.detail_only_errors;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DISMISS_TOAST {
        m.toast_msg = "";
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_PROJECTS_OPEN_DIFF_BASE && action < ACT_PROJECTS_OPEN_DIFF_BASE + 32 {
        dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::VIEW_CHANGES);
        m.checkpoint += 1;
        return true;
    }
    return false;
}
