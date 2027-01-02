// Domain Layer (ZERO I/O): Single Unified KAct KGPUI Dashboard Navigation & Layout Policy.
// Guarantees a strict 14-view single dashboard with 3-pillar top switcher (Dev | Changes | Build),
// 4 sidebar groups, build-view memory across Dev/Diff switches, and bounded scroll/theme/locale transitions.

namespace dashboard_nav_ctx;

import std;

const VIEW_DEV: i32 = 0;
const VIEW_CHANGES: i32 = 1;
const VIEW_OVERVIEW: i32 = 2;
const VIEW_PROJECTS: i32 = 3;
const VIEW_WORKFLOWS: i32 = 4;
const VIEW_BUILDS: i32 = 5;
const VIEW_DETAIL: i32 = 6;
const VIEW_RUNNERS: i32 = 7;
const VIEW_VMS: i32 = 8;
const VIEW_ENVS: i32 = 9;
const VIEW_ARTIFACTS: i32 = 10;
const VIEW_RELEASES: i32 = 11;
const VIEW_CACHE: i32 = 12;
const VIEW_SETTINGS: i32 = 13;
const VIEW_COUNT: i32 = 14;

const PILLAR_DEV: i32 = 0;
const PILLAR_CHANGES: i32 = 1;
const PILLAR_BUILD: i32 = 2;

const GROUP_DEV_REVIEW: i32 = 0;
const GROUP_PIPELINES: i32 = 1;
const GROUP_INFRA: i32 = 2;
const GROUP_DELIVERY: i32 = 3;

const DEV_TAB_LOGS: i32 = 0;
const DEV_TAB_OVERVIEW: i32 = 1;
const DEV_TAB_CONFIG: i32 = 2;
const DEV_TAB_DAG: i32 = 3;

const THEME_LIGHT: i32 = 0;
const THEME_DARK: i32 = 1;

const LOCALE_ZH: i32 = 0;
const LOCALE_EN: i32 = 1;

struct NavState {
    active_view: i32 = 0,
    last_build_view: i32 = 2,
    dev_tab: i32 = 0,
    theme: i32 = 1,
    locale: i32 = 1,
    sidebar_collapsed: bool = false,
    cmdk_open: bool = false,
}

fn is_valid_view(v: i32) -> bool
    ensures exact: result == (v >= 0 && v < 14)
{
    return v >= 0 && v < 14;
}

fn clamp_view(v: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result < 14
    ensures preserves_valid: !(v >= 0 && v < 14) || result == v
{
    if v < 0 || v >= 14 { return 0; }
    return v;
}

fn is_build_view(v: i32) -> bool
    ensures exact: result == (v >= 2 && v <= 13)
{
    return v >= 2 && v <= 13;
}

fn view_to_pillar(v: i32) -> i32
    requires valid: v >= 0 && v < 14
    ensures bounded: result >= 0 && result <= 2
    ensures dev_maps: v != 0 || result == 0
    ensures diff_maps: v != 1 || result == 1
    ensures build_maps: (v < 2 || v > 13) || result == 2
{
    if v == 0 { return 0; }
    if v == 1 { return 1; }
    return 2;
}

fn view_to_sidebar_group(v: i32) -> i32
    requires valid: v >= 0 && v < 14
    ensures bounded: result >= 0 && result <= 3
    ensures dev_group: (v > 2) || result == 0
    ensures pipe_group: (v < 3 || v > 6) || result == 1
    ensures infra_group: (v < 7 || v > 9) || result == 2
    ensures delivery_group: (v < 10 || v > 13) || result == 3
{
    if v <= 2 { return 0; }
    if v <= 6 { return 1; }
    if v <= 9 { return 2; }
    return 3;
}

fn remember_build_view(prev_last: i32, next_view: i32) -> i32
    requires prev_valid: prev_last >= 2 && prev_last <= 13
    requires next_valid: next_view >= 0 && next_view < 14
    ensures always_build: result >= 2 && result <= 13
    ensures keeps_on_non_build: (next_view >= 2 && next_view <= 13) || result == prev_last
    ensures updates_on_build: (next_view < 2 || next_view > 13) || result == next_view
{
    if next_view >= 2 && next_view <= 13 { return next_view; }
    return prev_last;
}

fn select_pillar_view(cur_view: i32, pillar: i32, last_build_view: i32) -> i32
    requires cur_valid: cur_view >= 0 && cur_view < 14
    requires pillar_valid: pillar >= 0 && pillar <= 2
    requires last_valid: last_build_view >= 2 && last_build_view <= 13
    ensures valid_out: result >= 0 && result < 14
    ensures dev_out: pillar != 0 || result == 0
    ensures diff_out: pillar != 1 || result == 1
    ensures build_out: pillar != 2 || (result >= 2 && result <= 13)
{
    if pillar == 0 { return 0; }
    if pillar == 1 { return 1; }
    if cur_view >= 2 && cur_view <= 13 { return cur_view; }
    return last_build_view;
}

fn toggle_binary(cur: i32) -> i32
    requires valid: cur == 0 || cur == 1
    ensures binary_out: result == 0 || result == 1
    ensures flipped: result != cur
{
    if cur == 0 { return 1; }
    return 0;
}

fn clamp_dev_tab(tab: i32) -> i32
    ensures bounded: result >= 0 && result <= 3
    ensures preserves: !(tab >= 0 && tab <= 3) || result == tab
{
    if tab < 0 || tab > 3 { return 0; }
    return tab;
}

fn clamp_scroll_offset(offset: i64, content_h: i64, viewport_h: i64) -> i64
    requires dims_valid: content_h >= 0 && content_h <= 1000000000 && viewport_h >= 0 && viewport_h <= 1000000000
    ensures non_neg: result >= 0
    ensures bounded_by_max: (content_h <= viewport_h && result == 0) || (content_h > viewport_h && result <= content_h - viewport_h)
{
    if content_h <= viewport_h { return 0; }
    let max_off = content_h - viewport_h;
    if offset <= 0 { return 0; }
    if offset > max_off { return max_off; }
    return offset;
}

fn nav_select_view(s: NavState&, next_view: i32) {
    let v = clamp_view(next_view);
    s.active_view = v;
    s.last_build_view = remember_build_view(if is_build_view(s.last_build_view) { s.last_build_view } else { VIEW_OVERVIEW }, v);
    s.cmdk_open = false;
}

fn nav_select_pillar(s: NavState&, pillar: i32) {
    let cur = clamp_view(s.active_view);
    let last_b = if is_build_view(s.last_build_view) { s.last_build_view } else { VIEW_OVERVIEW };
    let p = if pillar < 0 || pillar > 2 { 0 } else { pillar };
    let next_v = select_pillar_view(cur, p, last_b);
    s.active_view = next_v;
    s.last_build_view = remember_build_view(last_b, next_v);
}

fn view_from_name(name: const u8[:]) -> i32 {
    if name == "dev" { return VIEW_DEV; }
    if name == "changes" || name == "diff" { return VIEW_CHANGES; }
    if name == "overview" || name == "ui" || name == "build" { return VIEW_OVERVIEW; }
    if name == "projects" { return VIEW_PROJECTS; }
    if name == "workflows" { return VIEW_WORKFLOWS; }
    if name == "builds" { return VIEW_BUILDS; }
    if name == "detail" { return VIEW_DETAIL; }
    if name == "runners" { return VIEW_RUNNERS; }
    if name == "vms" { return VIEW_VMS; }
    if name == "envs" { return VIEW_ENVS; }
    if name == "artifacts" { return VIEW_ARTIFACTS; }
    if name == "releases" { return VIEW_RELEASES; }
    if name == "cache" { return VIEW_CACHE; }
    if name == "settings" { return VIEW_SETTINGS; }
    return -1;
}

fn view_to_name(v: i32) -> const u8[:] {
    if v == VIEW_DEV { return "dev"; }
    if v == VIEW_CHANGES { return "changes"; }
    if v == VIEW_OVERVIEW { return "overview"; }
    if v == VIEW_PROJECTS { return "projects"; }
    if v == VIEW_WORKFLOWS { return "workflows"; }
    if v == VIEW_BUILDS { return "builds"; }
    if v == VIEW_DETAIL { return "detail"; }
    if v == VIEW_RUNNERS { return "runners"; }
    if v == VIEW_VMS { return "vms"; }
    if v == VIEW_ENVS { return "envs"; }
    if v == VIEW_ARTIFACTS { return "artifacts"; }
    if v == VIEW_RELEASES { return "releases"; }
    if v == VIEW_CACHE { return "cache"; }
    if v == VIEW_SETTINGS { return "settings"; }
    return "dev";
}

fn resolve_system_locale(zh_flag: i32) -> i32
    requires flag_bin: zh_flag == 0 || zh_flag == 1
    ensures valid_locale: result == LOCALE_ZH || result == LOCALE_EN
    ensures zh_maps: zh_flag != 1 || result == LOCALE_ZH
    ensures en_maps: zh_flag != 0 || result == LOCALE_EN
{
    if zh_flag == 1 { return LOCALE_ZH; }
    return LOCALE_EN;
}

fn detect_locale_from_env_tag(tag: const u8[:]) -> i32 {
    if tag.len >= 2 && ((tag[0] == 'z' || tag[0] == 'Z') && (tag[1] == 'h' || tag[1] == 'H')) {
        return resolve_system_locale(1);
    }
    return resolve_system_locale(0);
}

fn view_label(v: i32, en: bool) -> const u8[:] {
    if v == VIEW_DEV { return if en { "Dev" } else { "开发运行" }; }
    if v == VIEW_CHANGES { return if en { "Diff" } else { "代码变更" }; }
    if v == VIEW_OVERVIEW { return if en { "Overview" } else { "总览" }; }
    if v == VIEW_PROJECTS { return if en { "Projects" } else { "项目" }; }
    if v == VIEW_WORKFLOWS { return if en { "Workflows" } else { "工作流" }; }
    if v == VIEW_BUILDS { return if en { "Builds" } else { "构建中心" }; }
    if v == VIEW_DETAIL { return if en { "Task Detail" } else { "任务详情" }; }
    if v == VIEW_RUNNERS { return if en { "Runners" } else { "构建节点" }; }
    if v == VIEW_VMS { return if en { "KVMM VMs" } else { "虚拟机" }; }
    if v == VIEW_ENVS { return if en { "Environments" } else { "构建环境" }; }
    if v == VIEW_ARTIFACTS { return if en { "Artifacts" } else { "构建产物" }; }
    if v == VIEW_RELEASES { return if en { "Releases" } else { "发布管理" }; }
    if v == VIEW_CACHE { return if en { "Cache" } else { "缓存管理" }; }
    if v == VIEW_SETTINGS { return if en { "Settings" } else { "设置" }; }
    return if en { "Dev" } else { "开发运行" };
}
