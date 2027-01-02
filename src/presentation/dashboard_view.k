// Presentation Layer: Single Unified 14-View Pure-K KGPUI Dashboard Renderer.
// Zero Web/HTML/JS/React. Renders directly into kgpui::Elements + kgpui::Tree + kgpui::Semantics,
// supporting both native GPU desktop windows (Metal/D3D12/Vulkan) and deterministic headless TestDriver.

namespace dashboard_view;

import std;
import kgpui;
import src.domain.dashboard_nav_ctx;
import src.domain.split_diff_ctx;
import src.presentation.dashboard_model;
import src.presentation.kstack_atoms;
import src.presentation.view_builds_detail;
import src.presentation.view_infra_delivery;

const CANVAS_DIFF_GUTTER: i64 = kstack_atoms::CANVAS_DIFF_GUTTER;
const CANVAS_DIFF_MINIMAP: i64 = kstack_atoms::CANVAS_DIFF_MINIMAP;
const DIFF_ROW_H: f32 = 21.0;
const DIFF_VISIBLE_ROWS: i32 = 32;

fn palette_for(dark: bool) -> kstack_atoms::Palette {
    return kstack_atoms::palette_for(dark);
}

fn tr(en: bool, zh: const u8[:], english: const u8[:]) -> const u8[:] {
    return kstack_atoms::tr(en, zh, english);
}

fn render_header(draft: kgpui::Elements&, root: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let cur_pillar = dashboard_nav_ctx::view_to_pillar(dashboard_nav_ctx::clamp_view(m.nav.active_view));
    let hdr = draft.child(
        root,
        draft.keyed(root, "header")
            .flex_row().items_center().justify_between().h(48).w_full().px(14).gap(12)
            .bg(pal.bg_shell).flex_none(),
        "",
        "KAct Header",
    );

    // Left: Minimal KStack Brand mark + Monochrome 4-Pillar Mode Switcher + Live RAM Progress Meter Pill
    let h_left = draft.child(hdr, draft.keyed(hdr, "header.left").flex_row().items_center().gap(12), "");
    let brand_box = draft.child(
        h_left,
        draft.keyed(h_left, "brand").flex_row().items_center().gap(7).pr(4).flex_none(),
        "",
        "KAct Brand",
    );
    let _ = draft.child(brand_box, draft.keyed(brand_box, "k").w(22).h(22).rounded(6).bg(pal.brand).text_color(pal.brand_fg).text_size(12).font_weight(700), "K");
    let _ = draft.child(brand_box, draft.keyed(brand_box, "t").text_color(pal.fg_default).text_size(14).font_weight(700), "KAct");

    let sw = draft.child(
        h_left,
        draft.keyed(h_left, "pillar.switcher")
            .flex_row().items_center().gap(2).p(3).rounded(9)
            .bg(pal.bg_raised).border_1().border_color(pal.border)
            .accessible(kgpui::Role.TabList),
        "",
        "Primary Mode Switcher",
    );
    let dev_lbl = if m.dev_resources.len > 0 {
        str(tr(en, "开发运行 ", "Dev "), m.dev_ok_count, "/", m.dev_resources.len)
    } else {
        str(tr(en, "开发运行", "Dev"))
    };
    let diff_lbl = if m.diff_total_changes > 0 {
        str(tr(en, "代码变更 ", "Diff "), m.diff_total_changes)
    } else {
        str(tr(en, "代码变更", "Diff"))
    };
    let bld_lbl = if m.running_builds > 0 {
        str(tr(en, "构建与系统 ", "Build "), m.running_builds)
    } else {
        str(tr(en, "构建与系统", "Build"))
    };

    let p0_btn = draft.child(
        sw,
        draft.keyed(sw, "pillar.dev")
            .px(10).py(4).gap(6).rounded(6).flex_row().items_center()
            .on_click(dashboard_model::ACT_PILLAR_BASE + 0)
            .accessible(kgpui::Role.Tab, if cur_pillar == 0 { 1 } else { 0 })
            .bg(if cur_pillar == 0 { pal.bg_surface } else { pal.bg_raised }),
        "",
        "pillar.dev",
    );
    let _ = draft.child(p0_btn, draft.keyed(p0_btn, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + 20).w(13).h(13).flex_none(), "");
    let _ = draft.child(p0_btn, draft.keyed(p0_btn, "t").text_size(12).line_height(16).font_weight(if cur_pillar == 0 { 600 } else { 500 }).text_color(if cur_pillar == 0 { pal.fg_default } else { pal.fg_subtle }), dev_lbl[..]);


    let p1_btn = draft.child(
        sw,
        draft.keyed(sw, "pillar.changes")
            .px(10).py(4).gap(6).rounded(6).flex_row().items_center()
            .on_click(dashboard_model::ACT_PILLAR_BASE + 1)
            .accessible(kgpui::Role.Tab, if cur_pillar == 1 { 1 } else { 0 })
            .bg(if cur_pillar == 1 { pal.bg_surface } else { pal.bg_raised }),
        "",
        "pillar.changes",
    );
    let _ = draft.child(p1_btn, draft.keyed(p1_btn, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + 22).w(13).h(13).flex_none(), "");
    let _ = draft.child(p1_btn, draft.keyed(p1_btn, "t").text_size(12).line_height(16).font_weight(if cur_pillar == 1 { 600 } else { 500 }).text_color(if cur_pillar == 1 { pal.fg_default } else { pal.fg_subtle }), tr(en, "代码变更", "Diff"));
    if m.diff_total_changes > 0 {
        let _ = draft.child(p1_btn, draft.keyed(p1_btn, "b").px(6).py(1).rounded(8).bg(pal.bg_active).text_color(pal.fg_default).text_size(10).line_height(13).font_weight(600), str(m.diff_total_changes)[..]);
    }

    let p2_btn = draft.child(
        sw,
        draft.keyed(sw, "pillar.build")
            .px(10).py(4).gap(6).rounded(6).flex_row().items_center()
            .on_click(dashboard_model::ACT_PILLAR_BASE + 2)
            .accessible(kgpui::Role.Tab, if cur_pillar == 2 { 1 } else { 0 })
            .bg(if cur_pillar == 2 { pal.bg_surface } else { pal.bg_raised }),
        "",
        "pillar.build",
    );
    let _ = draft.child(p2_btn, draft.keyed(p2_btn, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + 23).w(13).h(13).flex_none(), "");
    let _ = draft.child(p2_btn, draft.keyed(p2_btn, "t").text_size(12).line_height(16).font_weight(if cur_pillar == 2 { 600 } else { 500 }).text_color(if cur_pillar == 2 { pal.fg_default } else { pal.fg_subtle }), bld_lbl[..]);

    // Iconic KStack Ready-Pill with live RAM horizontal meter bar
    let ram_g = m.ram_used_mb / 1024;
    let tot_g = if m.ram_total_mb > 0 { m.ram_total_mb / 1024 } else { 32 };
    let pct_num = if tot_g > 0 { (ram_g * 54) / tot_g } else { 24 };
    let fill_w: f32 = if pct_num < 6 { 6.0 } else if pct_num > 54 { 54.0 } else { pct_num };
    let meter_col = if (ram_g * 100) / tot_g >= 80 { pal.del_edge } else if (ram_g * 100) / tot_g >= 65 { kgpui::rgb(0xf59e0b) } else { pal.add_edge };
    let pill_txt = str(ram_g, "/", tot_g, "G · VM ", m.vm_active, "/", m.vm_total, " ");
    let ram_pill = draft.child(
        h_left,
        draft.keyed(h_left, "host.ram").flex_row().items_center().gap(8).px(11).py(4).rounded(14)
            .bg(pal.bg_surface).border_1().border_color(pal.border),
        "",
        "Host Telemetry",
    );
    let _ = draft.child(ram_pill, draft.keyed(ram_pill, "dot").w(7).h(7).rounded(4).bg(meter_col).flex_none(), "");
    let mtrack = draft.child(ram_pill, draft.keyed(ram_pill, "mtr").w(54).h(5).rounded(3).bg(pal.bg_raised).overflow_hidden().flex_none(), "");
    let _ = draft.child(mtrack, draft.keyed(mtrack, "mfl").w(fill_w).h(5).rounded(3).bg(meter_col), "");
    let _ = draft.child(ram_pill, draft.keyed(ram_pill, "txt").pr(8).text_color(pal.fg_default).text_size(11.5).line_height(16), pill_txt[..]);

    // Right: KStack Quick Jump with Cmd+K keycap, clean ghost Locale & Theme toggles
    let h_right = draft.child(hdr, draft.keyed(hdr, "header.right").flex_row().items_center().gap(8), "");
    let cmdk = draft.child(
        h_right,
        draft.keyed(h_right, "btn.cmdk").flex_row().items_center().gap(6).px(10).py(4).rounded(8)
            .bg(pal.bg_surface).border_1().border_color(pal.border).on_click(dashboard_model::ACT_OPEN_CMDK),
        "",
        "btn.cmdk",
    );
    let _ = draft.child(cmdk, draft.keyed(cmdk, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + 24).w(12).h(12).flex_none(), "");
    let _ = draft.child(cmdk, draft.keyed(cmdk, "l").text_color(pal.fg_muted).text_size(12).line_height(16), tr(en, "快速跳转", "Quick Jump"));
    let _ = draft.child(cmdk, draft.keyed(cmdk, "k").px(5).py(1).rounded(4).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_subtle).text_size(10.5).line_height(14), "Cmd+K");

    let _ = draft.child(
        h_right,
        draft.keyed(h_right, "btn.locale").px(9).py(5).rounded(7).bg(pal.bg_shell).text_color(pal.fg_muted).text_size(12).line_height(16).font_weight(500).on_click(dashboard_model::ACT_TOGGLE_LOCALE),
        if en { "中文" } else { "EN" },
        "btn.locale",
    );
    let th_btn = draft.child(
        h_right,
        draft.keyed(h_right, "btn.theme").flex_row().items_center().gap(5).px(9).py(5).rounded(7).bg(pal.bg_shell).on_click(dashboard_model::ACT_TOGGLE_THEME),
        "",
        "btn.theme",
    );
    let _ = draft.child(th_btn, draft.keyed(th_btn, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + 25).w(13).h(13).flex_none(), "");
    let _ = draft.child(th_btn, draft.keyed(th_btn, "t").text_color(pal.fg_muted).text_size(12).line_height(16).font_weight(500), if m.nav.theme == 1 { tr(en, "浅色", "Light") } else { tr(en, "深色", "Dark") });
}

fn render_sidebar(draft: kgpui::Elements&, body: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let sb_w: f32 = if m.nav.sidebar_collapsed { 56.0 } else { 212.0 };
    let sb = draft.child(
        body,
        draft.keyed(body, "sidebar")
            .flex_col().w(sb_w).h_full().px(10).pt(4).pb(10).gap(2).flex_none()
            .bg(pal.bg_shell).overflow_hidden()
            .accessible(kgpui::Role.Navigation),
        "",
        "Unified Sidebar",
    );

    let grp_titles: const u8[:][4] = [
        tr(en, "开发与审阅", "DEV & REVIEW"),
        tr(en, "构建与流水线", "PIPELINES"),
        tr(en, "本机虚拟化基础设施", "INFRASTRUCTURE"),
        tr(en, "产物与发布", "DELIVERY"),
    ];
    let grp_views: i32[14] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13];
    let grp_starts: i32[4] = [0, 3, 7, 10];
    let grp_ends: i32[4] = [3, 7, 10, 14];

    for g in 4 {
        if !m.nav.sidebar_collapsed {
            let _ = draft.child(
                sb,
                draft.keyed(sb, "grp", g).w_full().h(24).px(10).pt(if g == 0 { 2.0 } else { 8.0 }).pb(2).line_height(15)
                    .text_left().text_color(pal.fg_subtle).text_size(11).font_weight(500),
                grp_titles[g],
            );
        }
        var gi = grp_starts[g];
        while gi < grp_ends[g] {
            let v = grp_views[gi];
            let active = m.nav.active_view == v;
            let vname = dashboard_nav_ctx::view_to_name(v);
            let lbl = dashboard_nav_ctx::view_label(v, en);
            let key_str = str("nav.", vname);

            if m.nav.sidebar_collapsed {
                let btn = draft.keyed(sb, key_str[..])
                    .w_full().h(30).rounded(8).flex_row().items_center().justify_center()
                    .bg(if active { pal.bg_active } else { pal.bg_shell })
                    .text_color(if active { pal.fg_default } else { pal.fg_muted })
                    .text_size(12).font_weight(if active { 600 } else { 500 })
                    .on_click(dashboard_model::ACT_VIEW_BASE + v)
                    .accessible(kgpui::Role.Tab, if active { 1 } else { 0 });
                let _ = draft.child(sb, btn, vname[..1], key_str[..]);
            } else {
                let row = draft.child(
                    sb,
                    draft.keyed(sb, key_str[..])
                        .w_full().h(31).px(10).rounded(8).flex_row().items_center().justify_between()
                        .bg(if active { pal.bg_active } else { pal.bg_shell })
                        .on_click(dashboard_model::ACT_VIEW_BASE + v)
                        .accessible(kgpui::Role.Tab, if active { 1 } else { 0 }),
                    "",
                    key_str[..],
                );
                let row_l = draft.child(row, draft.keyed(row, "rl").flex_row().items_center().gap(8), "");
                let _ = draft.child(row_l, draft.keyed(row_l, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + v).w(14).h(14).flex_none(), "");
                let _ = draft.child(
                    row_l,
                    draft.keyed(row_l, "lbl").text_left()
                        .text_color(if active { pal.fg_default } else { pal.fg_muted })
                        .text_size(13).line_height(18).font_weight(if active { 600 } else { 400 }),
                    lbl,
                );
                if v == dashboard_nav_ctx::VIEW_DEV && m.dev_resources.len > 0 {
                    let b = str(m.dev_ok_count, "/", m.dev_resources.len);
                    let _ = draft.child(row, draft.keyed(row, "bdg").px(7).py(2).rounded(10).bg(pal.ok_bg).text_color(pal.ok_fg).text_size(10.5).line_height(14).font_weight(600), b[..]);
                } else if v == dashboard_nav_ctx::VIEW_CHANGES && m.diff_total_changes > 0 {
                    let b = str(m.diff_total_changes);
                    let _ = draft.child(row, draft.keyed(row, "bdg").px(6).py(1).rounded(8).bg(pal.bg_raised).text_color(pal.fg_default).text_size(11).line_height(15).font_weight(600), b[..]);
                }
            }
            gi += 1;
        }
    }

    let _ = draft.child(sb, draft.keyed(sb, "sb.spacer").flex_1(), "");
    let _ = draft.child(
        sb,
        draft.keyed(sb, "btn.collapse").w_full().h(32).px(10).pt(6).border_t_1().border_color(pal.border)
            .text_left().text_color(pal.fg_muted).text_size(12).line_height(18)
            .on_click(dashboard_model::ACT_TOGGLE_SIDEBAR),
        if m.nav.sidebar_collapsed { ">" } else { tr(en, "收起菜单", "Collapse") },
        "btn.collapse",
    );
}

fn render_dev_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette,
                   log_list: kgpui::ListState&, log_heights: kgpui::Heights&, viewport_h: f32) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let shell = draft.child(page, draft.keyed(page, "dev.shell").flex_col().size_full().gap(10), "", "Dev Workspace");

    // Top KStack Dev Workspace Pill Bar (matching dark-dev.png)
    let bar = draft.child(
        shell,
        draft.keyed(shell, "dev.bar").flex_row().items_center().justify_between().px(14).py(9).rounded(12)
            .bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(),
        "",
    );
    let ws_left = draft.child(bar, draft.keyed(bar, "dev.ws_l").flex_row().items_center().gap(10), "");
    let _ = draft.child(ws_left, draft.keyed(ws_left, "dev.ws_title").px(10).py(4).rounded(8).bg(pal.bg_raised).text_left().text_color(pal.fg_default).text_size(12.5).line_height(16).font_weight(600), m.workspace_name[..]);
    let dev_meter = draft.child(ws_left, draft.keyed(ws_left, "dev.mtr_pill").flex_row().items_center().gap(7).px(10).py(4).rounded(12).bg(pal.bg_base).border_1().border_color(pal.border), "");
    let _ = draft.child(dev_meter, draft.keyed(dev_meter, "d").w(7).h(7).rounded(4).bg(if m.dev_resources.len > 0 { pal.add_edge } else { pal.border }).flex_none(), "");
    let dtr = draft.child(dev_meter, draft.keyed(dev_meter, "tr").w(48).h(4).rounded(2).bg(pal.bg_raised).overflow_hidden().flex_none(), "");
    let dfill: f32 = if m.dev_resources.len > 0 { (m.dev_ok_count * 48) / (m.dev_resources.len as! i32) } else { 0.0 };
    if dfill > 0.0 {
        let _ = draft.child(dtr, draft.keyed(dtr, "fl").w(dfill).h(4).rounded(2).bg(pal.add_edge), "");
    }
    let ready_txt = str(m.dev_ok_count, "/", m.dev_resources.len);
    let _ = draft.child(dev_meter, draft.keyed(dev_meter, "dev.ready_pill").text_color(pal.fg_default).text_size(11.5).line_height(15).font_weight(600), ready_txt[..]);
    let _ = draft.child(ws_left, draft.keyed(ws_left, "ep1").px(9).py(4).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11.5).line_height(15), "API Gateway");
    let _ = draft.child(ws_left, draft.keyed(ws_left, "ep2").px(9).py(4).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11.5).line_height(15), "Mobile Preview");

    let bar_btns = draft.child(bar, draft.keyed(bar, "dev.bar_btns").flex_row().items_center().gap(7), "");
    let diff_btn_txt = if m.diff_total_changes > 0 { str(tr(en, "代码变更 ", "Diff "), m.diff_total_changes) } else { str(tr(en, "代码变更", "Diff")) };
    let _ = draft.child(
        bar_btns,
        draft.keyed(bar_btns, "dev.goto_diff").px(10).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).line_height(16).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_CHANGES),
        diff_btn_txt[..],
        "dev.goto_diff",
    );
    let _ = draft.child(
        bar_btns,
        draft.keyed(bar_btns, "dev.trigger_all").px(10).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).line_height(16).on_click(dashboard_model::ACT_DEV_TRIGGER_ALL),
        tr(en, "触发全部", "Trigger All"),
        "dev.trigger_all",
    );
    let _ = draft.child(
        bar_btns,
        draft.keyed(bar_btns, "dev.args").px(9).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(12).line_height(16),
        "Args",
    );
    let _ = draft.child(
        bar_btns,
        draft.keyed(bar_btns, "dev.stop").px(12).py(5).rounded(8).bg(pal.del_edge).text_color(kgpui::rgb(0xffffff).ink).text_size(12).line_height(16).font_weight(600).on_click(dashboard_model::ACT_DEV_STOP),
        tr(en, "停止会话", "Stop"),
        "dev.stop",
    );

    // 2-pane body: 288px Resource list + Detail panel
    let split = draft.child(shell, draft.keyed(shell, "dev.split").flex_row().flex_1().w_full().gap(10).overflow_hidden(), "");

    // Left 288px resource sidebar (exact dev-logs.png: search box + status tabs + All + stage tree)
    let rpane = draft.child(
        split,
        draft.keyed(split, "dev.res_pane").flex_col().w(288).h_full().p(12).gap(8).rounded(12)
            .bg(pal.bg_surface).border_1().border_color(pal.border).flex_none().overflow_hidden(),
        "",
        "Dev Resources",
    );
    let _ = draft.child(rpane, draft.keyed(rpane, "dev.srch").w_full().h(30).px(10).rounded(8).flex_row().items_center().bg(pal.bg_base).border_1().border_color(pal.border).text_left().text_color(pal.fg_subtle).text_size(12), tr(en, "筛选资源...", "Filter resources..."));
    let frow = draft.child(rpane, draft.keyed(rpane, "dev.filters").flex_row().gap(4).w_full().flex_none(), "");
    let flabels: u8[..31][4] = [
        kboot_ddd::clip(str(tr(en, "全部 ", "All "), m.dev_resources.len)[..], 31),
        kboot_ddd::clip(str(tr(en, "就绪 ", "OK "), m.dev_ok_count)[..], 31),
        kboot_ddd::clip(str(tr(en, "运行 ", "Run "), m.dev_pend_count)[..], 31),
        kboot_ddd::clip(str(tr(en, "异常 ", "Err "), m.dev_err_count)[..], 31),
    ];
    for fi in 4 {
        let on = m.dev_status_filter == (fi as i32);
        let _ = draft.child(
            frow,
            draft.keyed(frow, "dev.flt", fi).flex_1().py(5).rounded(6)
                .bg(if on { pal.bg_active } else { pal.bg_raised })
                .text_color(if on { pal.fg_default } else { pal.fg_subtle })
                .text_size(11).font_weight(if on { 600 } else { 400 }).on_click(dashboard_model::ACT_DEV_FILTER_BASE + fi),
            flabels[fi][..],
        );
    }

    let all_sel = m.dev_selected_res < 0;
    let all_row = draft.child(
        rpane,
        draft.keyed(rpane, "dev.res_all").w_full().h(34).px(10).rounded(7)
            .flex_row().items_center().justify_between()
            .bg(if all_sel { pal.bg_active } else { pal.bg_base })
            .border_1().border_color(if all_sel { pal.brand } else { pal.border })
            .on_click(dashboard_model::ACT_DEV_RES_BASE),
        "",
        "dev.res_all",
    );
    let all_l = draft.child(all_row, draft.keyed(all_row, "l").flex_row().items_center().gap(8), "");
    let _ = draft.child(all_l, draft.keyed(all_l, "d").w(6).h(6).rounded(3).bg(pal.brand).flex_none(), "");
    let _ = draft.child(all_l, draft.keyed(all_l, "t").text_left().text_color(pal.fg_default).text_size(12).font_weight(600), tr(en, "全部资源日志", "All Resource Logs"));
    let _ = draft.child(all_row, draft.keyed(all_row, "c").text_color(pal.fg_subtle).text_size(10.5), str(m.dev_logs.len, " lines")[..]);

    if m.dev_resources.len == 0 {
        let hint_box = draft.child(
            rpane,
            draft.keyed(rpane, "dev.res_empty").flex_col().w_full().p(12).gap(6).rounded(8)
                .bg(pal.bg_base).border_1().border_color(pal.border),
            "",
        );
        let _ = draft.child(hint_box, draft.keyed(hint_box, "t").w_full().text_left().text_color(pal.fg_muted).text_size(11.5).line_height(16).font_weight(600), tr(en, "尚未配置本地服务", "No Active Dev Services"));
        let _ = draft.child(hint_box, draft.keyed(hint_box, "s").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(16), tr(en, "添加 kact.kcl 或点击「触发全部」启动", "Add kact.kcl or click Trigger All"));
    }

    for ri in m.dev_resources.len {
        let r = m.dev_resources[ri];
        if m.dev_status_filter == 1 && r.status[..] != "ok" { continue; }
        if m.dev_status_filter == 2 && r.status[..] != "pending" { continue; }
        if m.dev_status_filter == 3 && r.status[..] != "error" { continue; }
        let sel = m.dev_selected_res == (ri as! i32);
        let dcol = if r.status[..] == "error" { pal.del_edge } else if r.status[..] == "ok" { pal.add_edge } else { pal.warn_bg };
        let fg = if r.status[..] == "error" { pal.err_fg } else if r.status[..] == "ok" { pal.ok_fg } else { pal.warn_fg };
        let rrow = draft.child(
            rpane,
            draft.keyed(rpane, "dev.res", ri).w_full().h(34).px(10).rounded(7)
                .flex_row().items_center().justify_between()
                .bg(if sel { pal.bg_active } else { pal.bg_base })
                .border_1().border_color(if sel { pal.brand } else { pal.border })
                .on_click(dashboard_model::ACT_DEV_RES_BASE + ri + 1),
            "",
            r.name[..],
        );
        let rl = draft.child(rrow, draft.keyed(rrow, "l").flex_row().items_center().gap(8), "");
        let _ = draft.child(rl, draft.keyed(rl, "d").w(6).h(6).rounded(3).bg(dcol).flex_none(), "");
        let _ = draft.child(rl, draft.keyed(rl, "n").text_left().text_color(pal.fg_default).text_size(12).font_weight(500), r.name[..]);
        let _ = draft.child(rrow, draft.keyed(rrow, "m").text_color(fg).text_size(10.5), str("S", r.stage, " · ", r.duration_ms, "ms")[..]);
    }

    // Right detail panel (exact dev-logs.png + dev-dag.png)
    let dpane = draft.child(
        split,
        draft.keyed(split, "dev.detail_pane").flex_col().flex_1().h_full().p(12).gap(8).rounded(12)
            .bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(),
        "",
    );
    let dtitle = if m.dev_selected_res >= 0 && m.dev_selected_res < (m.dev_resources.len as! i32) {
        m.dev_resources[m.dev_selected_res].name[..]
    } else {
        tr(en, "全部资源", "All Resources")
    };
    let _ = draft.child(dpane, draft.keyed(dpane, "dev.dt").w_full().text_left().text_color(pal.fg_default).text_size(14.5).line_height(19).font_weight(700), dtitle);
    let tabbar = draft.child(dpane, draft.keyed(dpane, "dev.tabs").flex_row().items_center().justify_between().w_full().pb(8).border_b_1().border_color(pal.border).flex_none(), "");
    let tleft = draft.child(tabbar, draft.keyed(tabbar, "dev.tabs.left").flex_row().gap(6), "");
    let dtab_names: const u8[:][4] = [
        tr(en, "日志", "Logs"),
        tr(en, "概览", "Overview"),
        tr(en, "配置", "Config"),
        tr(en, "依赖图 DAG", "DAG"),
    ];
    for ti in 4 {
        let on = m.nav.dev_tab == (ti as i32);
        let tab_el = if on {
            draft.keyed(tleft, "dev.tab", ti).px(10).py(5).border_b_2().border_color(pal.brand)
                .bg(pal.bg_surface).text_color(pal.fg_default)
                .text_size(12).line_height(16).font_weight(700).on_click(dashboard_model::ACT_DEV_TAB_BASE + ti)
                .accessible(kgpui::Role.Tab, 1)
        } else {
            draft.keyed(tleft, "dev.tab", ti).px(10).py(5)
                .bg(pal.bg_surface).text_color(pal.fg_subtle)
                .text_size(12).line_height(16).font_weight(400).on_click(dashboard_model::ACT_DEV_TAB_BASE + ti)
                .accessible(kgpui::Role.Tab, 0)
        };
        let _ = draft.child(tleft, tab_el, dtab_names[ti]);
    }
    let _ = draft.child(
        tleft,
        draft.keyed(tleft, "dev.tab.diff").px(10).py(4).rounded(7).bg(pal.bg_surface).text_color(pal.fg_muted).text_size(12).line_height(16).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_CHANGES),
        diff_btn_txt[..],
    );
    let _ = draft.child(
        tabbar,
        draft.keyed(tabbar, "dev.log_cnt").text_color(pal.fg_subtle).text_size(11.5),
        str(tr(en, "共 ", "Total "), m.dev_logs.len, tr(en, " 行日志", " log lines"))[..],
    );

    if m.nav.dev_tab == dashboard_nav_ctx::DEV_TAB_DAG {
        // Interactive Vector DAG Canvas with dotted grid & directional Bezier edges (exact dev-dag.png)
        let is_live_dag = m.dev_resources.len > 0;
        let dh = draft.child(dpane, draft.keyed(dpane, "dag.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
        let dhl = draft.child(dh, draft.keyed(dh, "l").flex_row().items_center().gap(8), "");
        let _ = draft.child(dhl, draft.keyed(dhl, "t").text_left().text_color(pal.fg_default).text_size(13).font_weight(700), tr(en, "资源依赖拓扑 (DAG)", "Resource Dependency Topology (DAG)"));
        if !is_live_dag {
            let _ = draft.child(dhl, draft.keyed(dhl, "prev").px(8).py(2).rounded(8).bg(pal.warn_bg).border_1().border_color(pal.border).text_color(pal.warn_fg).text_size(10.5).font_weight(600), tr(en, "示例拓扑预览 · 运行 kact dev 激活实时节点", "Sample Topology Preview · Run kact dev for live state"));
        }
        let _ = draft.child(dh, draft.keyed(dh, "s").text_color(pal.fg_subtle).text_size(11.5), tr(en, "点击节点跳转对应资源日志与配置", "Click node to inspect resource logs & config"));
        let dag_box = draft.child(dpane, draft.keyed(dpane, "dev.dag").flex_1().w_full().rounded(10).bg(pal.bg_base).border_1().border_color(pal.border).overflow_hidden(), "", "Resource DAG");
        let _ = draft.child(dag_box, draft.keyed(dag_box, "cv").canvas_tag(kstack_atoms::CANVAS_DEV_DAG).size_full(), "");
        let node_st_txt = if is_live_dag { tr(en, "• 就绪", "• Ready") } else { tr(en, "• 待启动", "• Idle") };
        let node_st_fg = if is_live_dag { pal.ok_fg } else { pal.fg_subtle };
        let dov = draft.child(dag_box, draft.keyed(dag_box, "ov").absolute().left(0).top(0).size_full().flex_row().px(32).pt(16).gap(96), "");
        let sc1 = draft.child(dov, draft.keyed(dov, "s1").flex_col().w(240).gap(16), "");
        let _ = draft.child(sc1, draft.keyed(sc1, "h").text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600), tr(en, "阶段 1", "Stage 1"));
        let dn0 = draft.child(sc1, draft.keyed(sc1, "n0").w(240).h(58).pl(26).pr(10).py(9).flex_col().gap(4), "");
        let dn0h = draft.child(dn0, draft.keyed(dn0, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(dn0h, draft.keyed(dn0h, "n").text_left().text_color(pal.fg_default).text_size(12.5).font_weight(600), if m.dev_resources.len > 0 { m.dev_resources[0].name[..] } else { "api-server" });
        let _ = draft.child(dn0h, draft.keyed(dn0h, "b").text_color(node_st_fg).text_size(10.5).font_weight(600), node_st_txt);
        let _ = draft.child(dn0, draft.keyed(dn0, "m").text_left().text_color(pal.fg_subtle).text_size(11), tr(en, "本地进程 · 23ms", "Local process · 23ms"));

        let sc2 = draft.child(dov, draft.keyed(dov, "s2").flex_col().w(240).gap(18), "");
        let _ = draft.child(sc2, draft.keyed(sc2, "h").text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600), tr(en, "阶段 2", "Stage 2"));
        let dn1 = draft.child(sc2, draft.keyed(sc2, "n1").w(240).h(58).pl(26).pr(10).py(9).flex_col().gap(4), "");
        let dn1h = draft.child(dn1, draft.keyed(dn1, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(dn1h, draft.keyed(dn1h, "n").text_left().text_color(pal.fg_default).text_size(12.5).font_weight(600), if m.dev_resources.len > 1 { m.dev_resources[1].name[..] } else { "kui-mobile-app" });
        let _ = draft.child(dn1h, draft.keyed(dn1h, "b").text_color(node_st_fg).text_size(10.5).font_weight(600), node_st_txt);
        let _ = draft.child(dn1, draft.keyed(dn1, "m").text_left().text_color(pal.fg_subtle).text_size(11), tr(en, "KUI + KGPUI · 19ms", "KUI + KGPUI · 19ms"));

        let dn2 = draft.child(sc2, draft.keyed(sc2, "n2").w(240).h(58).pl(26).pr(10).py(9).flex_col().gap(4), "");
        let dn2h = draft.child(dn2, draft.keyed(dn2, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(dn2h, draft.keyed(dn2h, "n").text_left().text_color(pal.fg_default).text_size(12.5).font_weight(600), if m.dev_resources.len > 2 { m.dev_resources[2].name[..] } else { "worker-queue" });
        let _ = draft.child(dn2h, draft.keyed(dn2h, "b").text_color(node_st_fg).text_size(10.5).font_weight(600), node_st_txt);
        let _ = draft.child(dn2, draft.keyed(dn2, "m").text_left().text_color(pal.fg_subtle).text_size(11), tr(en, "KRun 容器 · 23ms", "KRun CRI · 23ms"));
    } else if m.nav.dev_tab == dashboard_nav_ctx::DEV_TAB_OVERVIEW || m.nav.dev_tab == dashboard_nav_ctx::DEV_TAB_CONFIG {
        let info = draft.child(dpane, draft.keyed(dpane, "dev.meta").flex_col().flex_1().p(12).gap(8).bg(pal.bg_base).rounded(8), "");
        let _ = draft.child(info, draft.keyed(info, "dev.meta.ws").text_left().text_color(pal.fg_default).text_size(13), str("Workspace: ", m.workspace_name[..], "  Dir: ", m.repo_dir[..])[..]);
        for ri in m.dev_resources.len {
            let r = m.dev_resources[ri];
            let _ = draft.child(info, draft.keyed(info, "dev.meta.r", ri).p(8).rounded(6).bg(pal.bg_surface).text_left().text_color(pal.fg_muted).text_size(12),
                str(r.name[..], " | stage=", r.stage, " | status=", r.status[..], " | endpoint=", r.endpoint[..])[..]);
        }
    } else {
        // KStack Log Filter & Control Bar (generous padding so .* and Live never clip)
        let lctl = draft.child(dpane, draft.keyed(dpane, "dev.lctl").flex_row().items_center().justify_between().w_full().gap(8).flex_none(), "");
        let lcl = draft.child(lctl, draft.keyed(lctl, "l").flex_row().items_center().gap(6), "");
        let srch_foc = m.focused_input == 1;
        let srch_txt = if m.dev_search_text.len > 0 { m.dev_search_text[..] } else { tr(en, "搜索日志...", "Search logs...") };
        let _ = draft.child(lcl, draft.keyed(lcl, "srch").w(166).h(28).px(9).rounded(7).flex_row().items_center().bg(pal.bg_base).border_1().border_color(if srch_foc { pal.brand } else { pal.border }).text_left().text_color(if m.dev_search_text.len > 0 { pal.fg_default } else { pal.fg_subtle }).text_size(11.5).on_click(dashboard_model::ACT_FOCUS_INPUT_BASE + 1), srch_txt);
        let _ = draft.child(lcl, draft.keyed(lcl, "rx").w(34).h(26).rounded(6).flex_row().items_center().justify_center().bg(if m.dev_log_regex { pal.brand } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if m.dev_log_regex { pal.brand_fg } else { pal.fg_default }).text_size(11.5).font_weight(600).flex_none().on_click(dashboard_model::ACT_DEV_OPT_BASE + 4), ".*");
        let lvls: const u8[:][4] = [tr(en, "全部", "All"), tr(en, "错误", "Err"), "OK", "Live"];
        for li in 4 {
            let on = m.dev_log_level == (li as i32);
            let _ = draft.child(lcl, draft.keyed(lcl, "lv", li).w(48).h(26).rounded(12).flex_row().items_center().justify_center().bg(if on { pal.brand } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if on { pal.brand_fg } else { pal.fg_muted }).text_size(11).line_height(15).flex_none().on_click(dashboard_model::ACT_DEV_OPT_BASE + li), lvls[li]);
        }
        let lcr = draft.child(lctl, draft.keyed(lctl, "r").flex_row().items_center().gap(10), "");
        kstack_atoms::render_switch(draft, lcr, "sw_t", tr(en, "时间", "Time"), m.dev_log_time, dashboard_model::ACT_DEV_OPT_BASE + 5, pal);
        kstack_atoms::render_switch(draft, lcr, "sw_f", tr(en, "跟随", "Follow"), m.dev_log_follow, dashboard_model::ACT_DEV_OPT_BASE + 6, pal);
        kstack_atoms::render_switch(draft, lcr, "sw_w", tr(en, "换行", "Wrap"), m.dev_log_wrap, dashboard_model::ACT_DEV_OPT_BASE + 7, pal);
        let _ = draft.child(lcr, draft.keyed(lcr, "dev.clear_logs").px(8).py(4).rounded(6).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11).on_click(dashboard_model::ACT_DEV_CLEAR_LOGS), tr(en, "清空", "Clear"));

        // High-performance KGPUI VirtualList for 100k+ streaming dev logs
        let log_h: f32 = if viewport_h > 310.0 { viewport_h - 310.0 } else { 300.0 };
        let lbox = draft.child(
            dpane,
            draft.keyed(dpane, "dev.logs_box").w_full().h(log_h).bg(pal.bg_base).rounded(9).border_1().border_color(pal.border).overflow_hidden(),
            "",
            "Dev Log Stream",
        );
        if m.dev_logs.len == 0 {
            let empty_wrap = draft.child(lbox, draft.keyed(lbox, "dev.logs.empty").flex_col().w_full().p(24).gap(16), "");
            let ehdr = draft.child(empty_wrap, draft.keyed(empty_wrap, "h").flex_row().items_center().gap(10), "");
            let _ = draft.child(ehdr, draft.keyed(ehdr, "d").w(8).h(8).rounded(4).bg(pal.add_edge).flex_none(), "");
            let _ = draft.child(ehdr, draft.keyed(ehdr, "t").text_left().text_color(pal.fg_default).text_size(15).line_height(20).font_weight(600),
                tr(en, "开发工作区已就绪 · 等待实时日志流", "Dev Workspace Ready · Waiting for Live Logs"));
            let _ = draft.child(empty_wrap, draft.keyed(empty_wrap, "desc").w_full().text_left().text_color(pal.fg_subtle).text_size(12).line_height(18),
                tr(en, "点击右上角「触发全部」启动 KRun/进程资源，或在终端运行以下任一命令：", "Click Trigger All to launch KRun/process resources, or start a live session from CLI:"));
            let cmds = draft.child(empty_wrap, draft.keyed(empty_wrap, "cmds").flex_col().w_full().gap(8), "");
            let c1 = draft.child(cmds, draft.keyed(cmds, "c1").flex_row().items_center().justify_between().w_full().px(14).py(12).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border), "");
            let _ = draft.child(c1, draft.keyed(c1, "cmd").text_left().text_color(pal.badge_m).text_size(12).line_height(18).font_weight(600), "kact dev --dir .");
            let _ = draft.child(c1, draft.keyed(c1, "tip").text_color(pal.fg_subtle).text_size(11.5).line_height(18), tr(en, "启动多服务编排与热重载日志流", "Start multi-service dev orchestrator"));
            let c2 = draft.child(cmds, draft.keyed(cmds, "c2").flex_row().items_center().justify_between().w_full().px(14).py(12).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border), "");
            let mob_cmd = if m.mobile_studio_ready && m.mobile_studio_url.len > 0 { m.mobile_studio_url[..] } else { "kact mobile studio --no-open" };
            let mob_tip = if m.mobile_studio_ready {
                tr(en, "KMobile 多端并排预览已就绪 · 浏览器打开并可随时 Take Over 接管", "KMobile Studio Live · Open side-by-side grid & Take Over")
            } else {
                tr(en, "启动 KMobile 多端模拟器（Android/iOS/KUI 并排预览 + MCP + Take Over）", "Launch KMobile Studio (Android/iOS/KUI side-by-side grid + MCP)")
            };
            let _ = draft.child(c2, draft.keyed(c2, "cmd").text_left().text_color(pal.ok_fg).text_size(12).line_height(18).font_weight(600), mob_cmd);
            let _ = draft.child(c2, draft.keyed(c2, "tip").text_color(pal.fg_subtle).text_size(11.5).line_height(18), mob_tip);
            let c3 = draft.child(cmds, draft.keyed(cmds, "c3").flex_row().items_center().justify_between().w_full().px(14).py(12).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border), "");
            let _ = draft.child(c3, draft.keyed(c3, "cmd").text_left().text_color(pal.warn_fg).text_size(12).line_height(18).font_weight(600), "kact diff");
            let _ = draft.child(c3, draft.keyed(c3, "tip").text_color(pal.fg_subtle).text_size(11.5).line_height(18), tr(en, "打开 JetBrains 级分栏代码变更审查器", "Open JetBrains-grade Split Diff Editor"));

            let caps = draft.child(empty_wrap, draft.keyed(empty_wrap, "caps").flex_row().w_full().gap(10).pt(6), "");
            let cap1 = draft.child(caps, draft.keyed(caps, "k1").flex_1().flex_col().p(14).gap(5).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border), "");
            let _ = draft.child(cap1, draft.keyed(cap1, "h").w_full().text_left().text_color(pal.fg_default).text_size(12.5).line_height(18).font_weight(600), tr(en, "KRun 容器与进程编排", "KRun Local Orchestrator"));
            let _ = draft.child(cap1, draft.keyed(cap1, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(17), tr(en, "DAG 依赖启动 · Ctrl+C 零僵尸回收", "Staged DAG · Zero-orphan cleanup"));

            let cap2 = draft.child(caps, draft.keyed(caps, "k2").flex_1().flex_col().p(14).gap(5).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border), "");
            let _ = draft.child(cap2, draft.keyed(cap2, "h").w_full().text_left().text_color(pal.fg_default).text_size(12.5).line_height(18).font_weight(600), tr(en, "纯 K GPU 渲染引擎", "Pure-K GPU Engine"));
            let _ = draft.child(cap2, draft.keyed(cap2, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(17), tr(en, "KUI 0.2 + KGPUI 1.1.2 · 零 WebView", "KUI 0.2 + KGPUI 1.1.2 · Zero WebView"));

            let cap3 = draft.child(caps, draft.keyed(caps, "k3").flex_1().flex_col().p(14).gap(5).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border), "");
            let _ = draft.child(cap3, draft.keyed(cap3, "h").w_full().text_left().text_color(pal.fg_default).text_size(12.5).line_height(18).font_weight(600), tr(en, "形式化验证与 MCP 协议", "SMT + MCP Agent Loop"));
            let _ = draft.child(cap3, draft.keyed(cap3, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(17), tr(en, "175/175 SMT 证明 · MCP 5 原语", "175/175 SMT · 5-tool MCP"));
        } else {
            let _ = log_heights.reset(m.dev_logs.len, 22.0);
            let _ = log_list.layout_list(log_heights, kgpui::Rect { 0.0, 0.0, 900.0, log_h });
            let _ = draft.virtual_rows(lbox, log_list, log_heights) { body, parent, index =>
                let entry = m.dev_logs[index];
                let lfg = if entry.level[..] == "error" { pal.err_fg } else { pal.fg_muted };
                let ltxt = str("#", entry.seq, " [", entry.resource[..], "] ", entry.line[..]);
                let _ = body.child(parent, body.keyed(parent, "log.row", index).w_full().px(10).py(2).text_left().text_color(lfg).text_size(12), ltxt[..]);
            };
        }
    }
}

fn safe_utf8_clip(s: const u8[:], max_bytes: i64) -> const u8[:] {
    return kstack_atoms::safe_utf8_clip(s, max_bytes);
}

fn attach_code_highlights(draft: kgpui::Elements&, idx: i64, text: const u8[:],
                          inline_start: i32, inline_end: i32, line_kind: i32, pal: kstack_atoms::Palette) {
    if idx < 0 || text.len == 0 { return; }
    var spans: split_diff_ctx::SyntaxSpan[>..] = [];
    split_diff_ctx::tokenize_line(text, spans);
    var hls: kgpui::TextHighlight[>..] = [];
    for si in spans.len {
        let sp = spans[si];
        let a = sp.start as i64;
        let b = sp.end as i64;
        if a < 0 || b <= a || b > text.len { continue; }
        let col = if sp.tok_kind == split_diff_ctx::TOK_KEYWORD { pal.syn_kw }
                  else if sp.tok_kind == split_diff_ctx::TOK_TYPE { pal.syn_type }
                  else if sp.tok_kind == split_diff_ctx::TOK_STRING { pal.syn_str }
                  else if sp.tok_kind == split_diff_ctx::TOK_NUMBER { pal.syn_num }
                  else { pal.syn_cmt };
        hls.push(kgpui::TextHighlight {
            start: a,
            end: b,
            style: kgpui::HighlightStyle { has_color: true, color: col, .. },
        });
    }
    if line_kind == split_diff_ctx::LINE_MODIFY && inline_end > inline_start {
        var ia = inline_start as i64;
        var ib = inline_end as i64;
        if ia < 0 { ia = 0; }
        if ib > text.len { ib = text.len; }
        while ia > 0 && ia < text.len && (text[ia] & 0xc0) == 0x80 { ia -= 1; }
        while ib > ia && ib < text.len && (text[ib] & 0xc0) == 0x80 { ib -= 1; }
        if ib > ia {
            hls.push(kgpui::TextHighlight {
                start: ia,
                end: ib,
                style: kgpui::HighlightStyle { has_background: true, background: pal.mod_inline.ink, bg_alpha: 1.0, .. },
            });
        }
    }
    if hls.len > 0 {
        let _ = draft.styled_text(idx, hls[..]);
    }
}

fn hunk_anchor_row(hk: split_diff_ctx::SplitHunk) -> i32 {
    if hk.kind == split_diff_ctx::HUNK_INSERT {
        return if hk.left_start > 0 { hk.left_start - 1 } else { hk.right_start };
    }
    if hk.kind == split_diff_ctx::HUNK_DELETE {
        return hk.left_start;
    }
    return if hk.left_start < hk.right_start { hk.left_start } else { hk.right_start };
}

fn hunk_control_y(hk: split_diff_ctx::SplitHunk, scroll: i32) -> f32 {
    let rel = hunk_anchor_row(hk) - scroll;
    let y: f32 = rel * DIFF_ROW_H + 3.0;
    return if y < 2.0 { 2.0 } else { y };
}

// Render JetBrains-grade smooth curved Bezier hunk ribbons (tag 101), diff overview minimap (tag 102),
// and KUI + KGPUI live Mobile Device Bezel & Screen (tag 103).
fn paint_diff_canvas(scene: kgpui::Scene&, tag: i64, node: kgpui::Node, m: const dashboard_model::DashboardModel&) {
    let dark = m.nav.theme == dashboard_nav_ctx::THEME_DARK;
    let pal = palette_for(dark);
    if kstack_atoms::paint_atom_canvas(scene, tag, node.mask, node.bounds, dark, pal) {
        return;
    }
    if tag == kstack_atoms::CANVAS_BUILD_DAG {
        view_builds_detail::paint_build_dag_canvas(scene, node.mask, node.bounds, dark, pal);
        return;
    }
    if tag == kstack_atoms::CANVAS_DEV_DAG {
        let box = node.bounds;
        if box.w <= 40.0 || box.h <= 40.0 { return; }
        kstack_atoms::paint_dotted_grid(scene, node.mask, box, dark);
        let x1 = box.x + 32.0;
        let x2 = box.x + 368.0;
        let w_c: f32 = 240.0;
        let h_c: f32 = 58.0;
        let y1 = box.y + 44.0;
        let y2a = box.y + 44.0;
        let y2b = box.y + 120.0;
        kstack_atoms::paint_bezier_arrow(scene, node.mask, box, x1 + w_c, y1 + h_c / 2.0, x2 - 2.0, y2a + h_c / 2.0, pal.add_edge.ink);
        kstack_atoms::paint_bezier_arrow(scene, node.mask, box, x1 + w_c, y1 + h_c / 2.0, x2 - 2.0, y2b + h_c / 2.0, pal.mod_edge.ink);
        let cards: kgpui::Rect[3] = [
            kgpui::Rect { x1, y1, w_c, h_c },
            kgpui::Rect { x2, y2a, w_c, h_c },
            kgpui::Rect { x2, y2b, w_c, h_c },
        ];
        for i in 3 {
            let rr = cards[i];
            scene.draw(node.mask, rr, pal.bg_surface.ink, kgpui::Paint.Fill { 10.0 });
            scene.draw(node.mask, rr, pal.border.ink, kgpui::Paint.Stroke { 10.0, 1.0 });
            scene.draw(node.mask, kgpui::Rect { rr.x + 12.0, rr.y + 16.0, 7.0, 7.0 }, pal.add_edge.ink, kgpui::Paint.Fill { 3.5 });
        }
        return;
    }
    if tag == kstack_atoms::CANVAS_GIT_GRAPH {
        // Multi-rail colored Git Commit Graph swimlane (connects ALL lane-1 commits — zero orphaned dots!)
        let box = node.bounds;
        if box.w <= 16.0 || box.h <= 16.0 { return; }
        let row_h: f32 = 54.0;
        let c_main = kgpui::rgb(0x2563eb).ink;
        let c_feat = kgpui::rgb(0x16a34a).ink;
        let c_fix = kgpui::rgb(0xd97706).ink;
        let n_vis = if m.diff_commits.len > 10 { 10 } else if m.diff_commits.len > 0 { m.diff_commits.len } else { 4 };
        let total_h: f32 = n_vis * row_h;
        // Main vertical rail (lane 0)
        scene.draw(node.mask, kgpui::Rect { box.x + 14.0, box.y + 20.0, 2.0, if total_h > 30.0 { total_h - 30.0 } else { 20.0 } }, c_main, kgpui::Paint.Fill { 1.0 });
        // Find span of ALL lane-1 commits so every green commit dot sits on a continuous connected branch rail!
        var first_l1: i64 = -1;
        var last_l1: i64 = -1;
        for ci in n_vis {
            let lane = if ci < m.diff_commits.len { m.diff_commits[ci].lane } else if ci == 1 { 1 } else { 0 };
            if lane > 0 {
                if first_l1 < 0 { first_l1 = ci; }
                last_l1 = ci;
            }
        }
        if first_l1 >= 0 {
            let y_top = box.y + 21.0 + first_l1 * row_h;
            let y_bot = box.y + 21.0 + last_l1 * row_h;
            if y_bot > y_top {
                scene.draw(node.mask, kgpui::Rect { box.x + 30.0, y_top, 2.0, y_bot - y_top }, c_feat, kgpui::Paint.Fill { 1.0 });
            }
            // Merge-back Bezier from top lane-1 commit into lane-0 parent above it (or row 0)
            let merge_y = if first_l1 > 0 { box.y + 21.0 + (first_l1 - 1) * row_h } else { box.y + 21.0 };
            kstack_atoms::paint_bezier_arrow(scene, node.mask, box, box.x + 31.0, y_top, box.x + 16.0, merge_y, c_feat);
            // Branch-out Bezier from lane-0 base below last lane-1 commit
            let base_ci = if last_l1 + 1 < n_vis { last_l1 + 1 } else { last_l1 };
            let base_y = box.y + 21.0 + base_ci * row_h;
            kstack_atoms::paint_bezier_arrow(scene, node.mask, box, box.x + 16.0, base_y, box.x + 30.0, y_bot, c_feat);
        }
        for ci in n_vis {
            let lane = if ci < m.diff_commits.len { m.diff_commits[ci].lane } else if ci == 1 { 1 } else { 0 };
            let rx = box.x + 10.0 + (if lane > 0 { 16.0 } else { 0.0 });
            let ry = box.y + 16.0 + ci * row_h;
            let col = if lane == 0 { c_main } else if lane == 1 { c_feat } else { c_fix };
            scene.draw(node.mask, kgpui::Rect { rx, ry, 10.0, 10.0 }, col, kgpui::Paint.Fill { 5.0 });
            if ci == 0 {
                scene.draw(node.mask, kgpui::Rect { rx + 3.0, ry + 3.0, 4.0, 4.0 }, pal.bg_surface.ink, kgpui::Paint.Fill { 2.0 });
            }
        }
        return;
    }
    if tag != CANVAS_DIFF_GUTTER && tag != CANVAS_DIFF_MINIMAP { return; }
    let r = node.bounds;
    let mask = node.mask;
    if r.w <= 0.0 || r.h <= 0.0 || mask.w <= 0.0 || mask.h <= 0.0 { return; }
    let scroll = m.diff_scroll_row;

    if tag == CANVAS_DIFF_GUTTER {
        let strips = split_diff_ctx::bezier_strip_count(14);
        let cx = r.w / 2.0;
        let cy = r.h / 2.0;
        // Pass 1: Smooth solid hunk-tinted cubic-Bezier connector ribbons
        for hi in m.diff_hunks.len {
            let hk = m.diff_hunks[hi];
            var ly0: f32 = (hk.left_start - scroll) * DIFF_ROW_H;
            var ly1: f32 = (hk.left_end - scroll) * DIFF_ROW_H;
            var ry0: f32 = (hk.right_start - scroll) * DIFF_ROW_H;
            var ry1: f32 = (hk.right_end - scroll) * DIFF_ROW_H;
            if hk.kind == split_diff_ctx::HUNK_INSERT {
                ly1 = ly0 + 2.0;
            } else if hk.kind == split_diff_ctx::HUNK_DELETE {
                ry1 = ry0 + 2.0;
            }
            if ly1 < -24.0 && ry1 < -24.0 { continue; }
            if ly0 > r.h + 24.0 && ry0 > r.h + 24.0 { continue; }

            let fill_ink = if hk.kind == split_diff_ctx::HUNK_INSERT { pal.add_bg.ink }
                           else if hk.kind == split_diff_ctx::HUNK_DELETE { pal.del_bg.ink }
                           else { pal.mod_bg.ink };
            let edge_ink = if hk.kind == split_diff_ctx::HUNK_INSERT { pal.add_edge.ink }
                           else if hk.kind == split_diff_ctx::HUNK_DELETE { pal.del_edge.ink }
                           else { pal.mod_edge.ink };

            var top_pts: kgpui::Point[>..] = [];
            var bot_pts: kgpui::Point[>..] = [];
            for k in strips {
                let strips_f: f32 = strips;
                let t0: f32 = k / strips_f;
                let t1: f32 = (k + 1) / strips_f;
                let s0 = t0 * t0 * (3.0 - 2.0 * t0);
                let s1 = t1 * t1 * (3.0 - 2.0 * t1);
                let x0 = t0 * r.w - cx;
                let x1 = t1 * r.w - cx;
                let ty0 = ly0 + (ry0 - ly0) * s0 - cy;
                let ty1 = ly0 + (ry0 - ly0) * s1 - cy;
                let by0 = ly1 + (ry1 - ly1) * s0 - cy;
                let by1 = ly1 + (ry1 - ly1) * s1 - cy;
                let quad = [
                    kgpui::Point { x0, ty0 },
                    kgpui::Point { x1, ty1 },
                    kgpui::Point { x1, by1 },
                    kgpui::Point { x0, by0 },
                ];
                scene.path(mask, r, fill_ink, quad[..], 0.0);
                if k == 0 {
                    top_pts.push(kgpui::Point { x0, ty0 });
                    bot_pts.push(kgpui::Point { x0, by0 });
                }
                top_pts.push(kgpui::Point { x1, ty1 });
                bot_pts.push(kgpui::Point { x1, by1 });
            }
            if hk.kind != split_diff_ctx::HUNK_MODIFY {
                scene.path(mask, r, edge_ink, top_pts[..], 1.2);
                scene.path(mask, r, edge_ink, bot_pts[..], 1.2);
            }
        }
        // Pass 2: Crisp vector JetBrains per-hunk checkbox (✓ / empty) & curved undo arrow (↩)
        for hi in m.diff_hunks.len {
            let hk = m.diff_hunks[hi];
            let arow = hunk_anchor_row(hk) - scroll;
            if arow < -1 || arow >= DIFF_VISIBLE_ROWS { continue; }
            let y_top = hunk_control_y(hk, scroll);
            if y_top + 16.0 > r.h { continue; }

            // 15x15 vector checkbox at x = r.x + 6
            let chk_box = kgpui::Rect { r.x + 6.0, r.y + y_top, 15.0, 15.0 };
            if hk.staged {
                scene.draw(mask, chk_box, pal.chk_bg.ink, kgpui::Paint.Fill { 3.5 });
                let chk_pts = [
                    kgpui::Point { -4.0, 0.2 },
                    kgpui::Point { -1.2, 3.2 },
                    kgpui::Point { 4.2, -3.2 },
                ];
                scene.path(mask, chk_box, pal.brand_fg, chk_pts[..], 1.8);
            } else {
                scene.draw(mask, chk_box, pal.bg_surface.ink, kgpui::Paint.Fill { 3.5 });
                scene.draw(mask, chk_box, pal.fg_subtle, kgpui::Paint.Stroke { 3.5, 1.2 });
            }

            // Vector curved revert/undo arrow at x = r.x + 28
            let rev_box = kgpui::Rect { r.x + 28.0, r.y + y_top, 18.0, 15.0 };
            let head_pts = [
                kgpui::Point { -1.5, -4.5 },
                kgpui::Point { -5.2, -1.2 },
                kgpui::Point { -1.5, 2.0 },
            ];
            let arc_pts = [
                kgpui::Point { -4.5, -1.2 },
                kgpui::Point { 2.2, -1.2 },
                kgpui::Point { 4.6, 0.4 },
                kgpui::Point { 4.6, 2.8 },
                kgpui::Point { 2.2, 4.4 },
                kgpui::Point { -1.0, 4.4 },
            ];
            scene.path(mask, rev_box, pal.fg_muted, head_pts[..], 1.5);
            scene.path(mask, rev_box, pal.fg_muted, arc_pts[..], 1.5);
        }
        return;
    }

    // CANVAS_DIFF_MINIMAP: proportional green/blue/red hunk ticks + subtle viewport indicator on right edge
    let total_rows = if m.diff_right_lines.len > m.diff_left_lines.len {
        m.diff_right_lines.len as! i32
    } else {
        m.diff_left_lines.len as! i32
    };
    let bar_h = r.h as! i32;
    if total_rows <= 0 || bar_h < 8 { return; }
    // Subtle translucent viewport range indicator
    let vp_y: f32 = split_diff_ctx::minimap_clamp_y((scroll * bar_h) / total_rows, bar_h);
    let vp_h: f32 = split_diff_ctx::minimap_clamp_h((DIFF_VISIBLE_ROWS * bar_h) / total_rows, bar_h);
    let vp_rect = kgpui::Rect { r.x + 1.0, r.y + vp_y, if r.w > 2.0 { r.w - 2.0 } else { r.w }, vp_h };
    scene.draw(mask, vp_rect, pal.fg_default, kgpui::Paint.Fill { 2.0 }, 0.08);

    for hi in m.diff_hunks.len {
        let hk = m.diff_hunks[hi];
        let srow = if hk.right_start > 0 || hk.kind == split_diff_ctx::HUNK_INSERT { hk.right_start } else { hk.left_start };
        let span = if hk.kind == split_diff_ctx::HUNK_DELETE {
            hk.left_end - hk.left_start
        } else {
            hk.right_end - hk.right_start
        };
        let raw_y = (srow * bar_h) / total_rows;
        let raw_h = ((if span > 0 { span } else { 1 }) * bar_h) / total_rows;
        let ty = split_diff_ctx::minimap_clamp_y(raw_y, bar_h);
        let th = split_diff_ctx::minimap_clamp_h(raw_h, bar_h);
        let ink = if hk.kind == split_diff_ctx::HUNK_INSERT { pal.add_edge.ink }
                  else if hk.kind == split_diff_ctx::HUNK_DELETE { pal.del_edge.ink }
                  else { kgpui::rgb(0x467cd2).ink };
        let ty_f: f32 = ty;
        let th_f: f32 = th;
        let tick = kgpui::Rect { r.x + 2.0, r.y + ty_f, if r.w > 4.0 { r.w - 4.0 } else { r.w }, th_f };
        scene.draw(mask, tick, ink, kgpui::Paint.Fill { 2.0 });
    }
}

fn ext_badge_bg(path: const u8[:], badge: const u8[:], pal: kstack_atoms::Palette) -> kgpui::Rgba {
    if ends_with(path, ".kt") || ends_with(path, ".kts") { return kgpui::rgb(0x7f52ff); }
    if ends_with(path, ".k") { return kgpui::rgb(0x0ea5e9); }
    if badge == "<>" { return kgpui::rgb(0x3a3222); }
    if badge == "TS" { return kgpui::rgb(0x2563eb); }
    if badge == "JS" { return kgpui::rgb(0x856404); }
    if badge == "PY" { return kgpui::rgb(0x2d6a4f); }
    if badge == "YM" || badge == "{}" { return kgpui::rgb(0x6b46c1); }
    if badge == "SH" { return kgpui::rgb(0x3f6212); }
    return pal.bg_raised;
}

fn ext_badge_fg(badge: const u8[:], pal: kstack_atoms::Palette) -> kgpui::Color {
    if badge == "<>" { return kgpui::rgb(0xe8a849).ink; }
    if badge == "F" || badge == "MD" { return pal.fg_muted; }
    return pal.brand_fg;
}

fn render_diff_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let shell = draft.child(page, draft.keyed(page, "diff.shell").flex_col().size_full().gap(8), "", "DiffCode View");

    // Top KStack DiffCode Workspace Bar (exact diff-split.png: branch + 零锁只读 + stats + subtabs + options)
    let bar = draft.child(
        shell,
        draft.keyed(shell, "diff.bar").flex_row().items_center().justify_between().px(12).py(7).rounded(10)
            .bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(),
        "",
    );
    let bar_l = draft.child(bar, draft.keyed(bar, "diff.bar_l").flex_row().items_center().gap(8), "");
    let b_info = str(m.diff_branch[..], " @", m.diff_head_sha[..]);
    let _ = draft.child(bar_l, draft.keyed(bar_l, "diff.branch_info").px(8).py(2).rounded(7).bg(pal.bg_raised).text_color(pal.fg_default).text_size(11.5).font_weight(600), b_info[..]);
    let _ = draft.child(bar_l, draft.keyed(bar_l, "diff.lock").px(8).py(2).rounded(8).bg(pal.ok_bg).border_1().border_color(pal.border).text_color(pal.ok_fg).text_size(10.5).font_weight(600), tr(en, "• 零锁只读", "• Lock-Free"));
    let _ = draft.child(bar_l, draft.keyed(bar_l, "diff.cnt").text_color(pal.fg_subtle).text_size(11.5), str(m.diff_total_changes, " ", tr(en, "个文件", "files"))[..]);

    let bar_r = draft.child(bar, draft.keyed(bar, "diff.bar_r").flex_row().items_center().gap(5), "");
    let subtabs: const u8[:][4] = [
        tr(en, "工作区", "Workspace"),
        tr(en, "分支对比", "Compare"),
        tr(en, "提交图谱", "Git Graph"),
        tr(en, "暂存栈", "Stashes"),
    ];
    for si in 4 {
        let on = m.diff_subtab == (si as i32);
        let _ = draft.child(
            bar_r,
            draft.keyed(bar_r, "diff.sub", si).px(8).py(3).rounded(6)
                .bg(if on { pal.bg_active } else { pal.bg_raised })
                .text_color(if on { pal.fg_default } else { pal.fg_subtle })
                .text_size(11).font_weight(if on { 600 } else { 400 }).on_click(dashboard_model::ACT_DIFF_SUBTAB_BASE + si),
            subtabs[si],
        );
    }
    let _ = draft.child(bar_r, draft.keyed(bar_r, "diff.mode_split").px(9).py(3).rounded(6).bg(if m.diff_split { pal.brand } else { pal.bg_raised }).text_color(if m.diff_split { pal.brand_fg } else { pal.fg_subtle }).text_size(11).flex_none().on_click(dashboard_model::ACT_DIFF_SPLIT), tr(en, "分栏", "Split"));
    let _ = draft.child(bar_r, draft.keyed(bar_r, "diff.mode_unified").px(9).py(3).rounded(6).bg(if !m.diff_split { pal.brand } else { pal.bg_raised }).text_color(if !m.diff_split { pal.brand_fg } else { pal.fg_subtle }).text_size(11).flex_none().on_click(dashboard_model::ACT_DIFF_UNIFIED), tr(en, "统一", "Unified"));
    let _ = draft.child(bar_r, draft.keyed(bar_r, "diff.opt.ws").w(38).h(24).rounded(6).flex_row().items_center().justify_center().bg(if m.diff_ignore_ws { pal.brand } else { pal.bg_raised }).text_color(if m.diff_ignore_ws { pal.brand_fg } else { pal.fg_muted }).text_size(10.5).flex_none().on_click(dashboard_model::ACT_DIFF_OPT_BASE + 0), "-w");
    let _ = draft.child(bar_r, draft.keyed(bar_r, "diff.opt.cmp").px(9).py(3).rounded(6).bg(if m.diff_compact { pal.brand } else { pal.bg_raised }).text_color(if m.diff_compact { pal.brand_fg } else { pal.fg_muted }).text_size(10.5).flex_none().on_click(dashboard_model::ACT_DIFF_OPT_BASE + 1), tr(en, "紧凑", "Compact"));
    let _ = draft.child(bar_r, draft.keyed(bar_r, "diff.opt.live").px(10).py(3).rounded(6).bg(if m.diff_live { pal.ok_bg } else { pal.bg_raised }).text_color(if m.diff_live { pal.ok_fg } else { pal.fg_muted }).text_size(10.5).flex_none().on_click(dashboard_model::ACT_DIFF_OPT_BASE + 3), tr(en, "实时", "Live"));

    // === DEDICATED 3-COLUMN VECTOR COMMIT GRAPH VIEW (exact diff-graph.png) ===
    if m.diff_subtab == 2 {
        let gsplit = draft.child(shell, draft.keyed(shell, "diff.gsplit").flex_row().flex_1().w_full().gap(10).overflow_hidden(), "");
        // Left: Branches & Tags (216px)
        let bcol = draft.child(gsplit, draft.keyed(gsplit, "dg.br").flex_col().w(216).h_full().p(10).gap(6).rounded(10).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(), "");
        let _ = draft.child(bcol, draft.keyed(bcol, "h").w_full().text_left().text_color(pal.fg_default).text_size(12.5).font_weight(700), tr(en, "分支与标签", "Branches & Tags"));
        let new_row = draft.child(bcol, draft.keyed(bcol, "newr").flex_row().w_full().gap(4), "");
        let _ = draft.child(new_row, draft.keyed(new_row, "in").flex_1().h(28).px(8).rounded(7).flex_row().items_center().bg(pal.bg_base).border_1().border_color(pal.border).text_left().text_color(pal.fg_subtle).text_size(11), tr(en, "新建分支名...", "New branch..."));
        let _ = draft.child(new_row, draft.keyed(new_row, "add").w(28).h(28).rounded(7).flex_row().items_center().justify_center().bg(pal.brand).text_color(pal.brand_fg).text_size(13).font_weight(700).flex_none(), "+");
        let _ = draft.child(bcol, draft.keyed(bcol, "all").w_full().h(28).px(8).rounded(7).flex_row().items_center().bg(pal.bg_active).text_left().text_color(pal.fg_default).text_size(11.5).font_weight(600), tr(en, "所有分支 (--all)", "All Branches (--all)"));
        let _ = draft.child(bcol, draft.keyed(bcol, "lh").w_full().pt(4).text_left().text_color(pal.fg_subtle).text_size(10.5).font_weight(600), tr(en, "本地分支 (2)", "Local Branches (2)"));
        let br0 = draft.child(bcol, draft.keyed(bcol, "b0").w_full().h(30).px(8).rounded(6).flex_row().items_center().justify_between().bg(pal.bg_base).border_1().border_color(pal.border), "");
        let _ = draft.child(br0, draft.keyed(br0, "n").text_left().text_color(pal.fg_default).text_size(11.5).font_weight(600), m.diff_branch[..]);
        let _ = draft.child(br0, draft.keyed(br0, "hd").px(6).py(1).rounded(6).bg(pal.ok_bg).text_color(pal.ok_fg).text_size(9.5).font_weight(600), "HEAD");
        let br1 = draft.child(bcol, draft.keyed(bcol, "b1").w_full().h(30).px(8).rounded(6).flex_row().items_center().justify_between().bg(pal.bg_surface).border_1().border_color(pal.border), "");
        let _ = draft.child(br1, draft.keyed(br1, "n").text_left().text_color(pal.fg_muted).text_size(11), "feat/kui-mobile");
        let _ = draft.child(br1, draft.keyed(br1, "cmp").px(6).py(1).rounded(5).bg(pal.bg_raised).text_color(pal.fg_subtle).text_size(9.5).on_click(dashboard_model::ACT_DIFF_SUBTAB_BASE + 1), tr(en, "对比", "Diff"));

        // Middle: Vector Swimlane Graph + Commit Cards (444px)
        let ccol = draft.child(gsplit, draft.keyed(gsplit, "dg.cm").flex_col().w(444).h_full().p(10).gap(8).rounded(10).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none().overflow_hidden(), "");
        let _ = draft.child(ccol, draft.keyed(ccol, "srch").w_full().h(28).px(9).rounded(7).flex_row().items_center().bg(pal.bg_base).border_1().border_color(pal.border).text_left().text_color(pal.fg_subtle).text_size(11), tr(en, "搜索提交信息、SHA 或作者...", "Search commits, SHA or author..."));
        let gbody = draft.child(ccol, draft.keyed(ccol, "body").flex_row().flex_1().w_full().overflow_hidden(), "");
        let _ = draft.child(gbody, draft.keyed(gbody, "lanes").canvas_tag(kstack_atoms::CANVAS_GIT_GRAPH).w(46).h_full().flex_none(), "");
        let clist = draft.child(gbody, draft.keyed(gbody, "list").flex_col().flex_1().h_full().gap(4).overflow_hidden(), "");
        let clim = if m.diff_commits.len > 10 { 10 } else { m.diff_commits.len };
        for ci in clim {
            let c = m.diff_commits[ci];
            let on = m.diff_selected_commit == (ci as! i32);
            let card = draft.child(clist, draft.keyed(clist, "c", ci).w_full().h(50).px(10).py(6).rounded(8).flex_col().gap(3).bg(if on { pal.bg_active } else { pal.bg_base }).border_1().border_color(if on { pal.brand } else { pal.border }).flex_none().on_click(dashboard_model::ACT_DIFF_OPT_BASE + 10 + ci), "");
            let ch = draft.child(card, draft.keyed(card, "h").flex_row().items_center().justify_between().w_full(), "");
            var subj_buf: u8[>..] = [];
            kstack_atoms::ellipsis_clip(c.subject[..], 32, subj_buf);
            let _ = draft.child(ch, draft.keyed(ch, "sub").flex_1().pr(6).text_left().text_color(pal.fg_default).text_size(11.5).line_height(16).font_weight(600), subj_buf[..]);
            let _ = draft.child(ch, draft.keyed(ch, "sha").px(6).py(1).rounded(5).bg(pal.bg_raised).text_color(pal.fg_muted).text_size(9.5).flex_none(), c.sha[..]);
            let cm = draft.child(card, draft.keyed(card, "m").flex_row().items_center().justify_between().w_full(), "");
            var au_buf: u8[>..] = [];
            kstack_atoms::ellipsis_clip(c.author[..], 22, au_buf);
            let _ = draft.child(cm, draft.keyed(cm, "au").text_left().text_color(pal.fg_subtle).text_size(10.5).line_height(15), au_buf[..]);
            if c.branch.len > 0 {
                // Keep only the first ref before any comma so badge never shows "HEAD -> main,"
                let comma_pos = find(c.branch[..], ",");
                let clean_ref = if comma_pos > 0 { c.branch[..comma_pos] } else { c.branch[..] };
                var ref_buf: u8[>..] = [];
                kstack_atoms::ellipsis_clip(clean_ref, 18, ref_buf);
                let _ = draft.child(cm, draft.keyed(cm, "br").px(7).py(1).rounded(6).bg(pal.ok_bg).text_color(pal.ok_fg).text_size(9.5).line_height(14).font_weight(600), ref_buf[..]);
            }
        }

        // Right: Selected Commit Diff Inspector (Header + Diff/Blame/History tabs + Changed Files + Inline Code Diff Preview)
        let icard = draft.child(gsplit, draft.keyed(gsplit, "dg.insp").flex_col().flex_1().h_full().p(12).gap(8).rounded(10).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
        let sel_c = if m.diff_selected_commit >= 0 && m.diff_selected_commit < (m.diff_commits.len as! i32) { m.diff_selected_commit } else { 0 };
        let c_sha = if m.diff_commits.len > 0 { m.diff_commits[sel_c].sha[..] } else { m.diff_head_sha[..] };
        let c_subj = if m.diff_commits.len > 0 { m.diff_commits[sel_c].subject[..] } else { "HEAD commit" };
        let c_auth = if m.diff_commits.len > 0 { m.diff_commits[sel_c].author[..] } else { "KAct" };
        let ihdr = draft.child(icard, draft.keyed(icard, "h").flex_col().w_full().pb(8).gap(4).border_b_1().border_color(pal.border).flex_none(), "");
        var isubj_buf: u8[>..] = [];
        kstack_atoms::ellipsis_clip(str(c_sha, "  ", c_subj)[..], 48, isubj_buf);
        let _ = draft.child(ihdr, draft.keyed(ihdr, "s").w_full().h(20).line_height(20).text_left().text_color(pal.fg_default).text_size(13).font_weight(700), isubj_buf[..]);
        let imeta = draft.child(ihdr, draft.keyed(ihdr, "m").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(imeta, draft.keyed(imeta, "a").h(18).line_height(18).text_left().text_color(pal.fg_subtle).text_size(11), str(c_auth, "  ·  ", m.diff_total_changes, " files changed")[..]);
        let rtabs = draft.child(imeta, draft.keyed(imeta, "rt").flex_row().items_center().gap(4), "");
        let rt_lbls: const u8[:][3] = ["Diff", "Blame", tr(en, "历史", "History")];
        for rti in 3 {
            let ron = m.diff_right_tab == (rti as i32);
            let _ = draft.child(rtabs, draft.keyed(rtabs, "t", rti).px(8).py(2).rounded(6).bg(if ron { pal.brand } else { pal.bg_raised }).text_color(if ron { pal.brand_fg } else { pal.fg_muted }).text_size(10.5).font_weight(if ron { 600 } else { 400 }).on_click(dashboard_model::ACT_DIFF_OPT_BASE + 5 + rti), rt_lbls[rti]);
        }

        // Top section: Changed files (capped cleanly to 6 rows)
        let fbox = draft.child(icard, draft.keyed(icard, "fb").flex_col().w_full().p(8).gap(4).rounded(8).bg(pal.bg_base).border_1().border_color(pal.border).flex_none().overflow_hidden(), "");
        let flim = if m.diff_files.len > 6 { 6 } else { m.diff_files.len };
        for fi in flim {
            let f = m.diff_files[fi];
            let frow = draft.child(fbox, draft.keyed(fbox, "f", fi).w_full().h(26).px(8).rounded(6).flex_row().items_center().justify_between().bg(pal.bg_surface).border_1().border_color(pal.border).on_click(dashboard_model::ACT_DIFF_FILE_BASE + fi), "");
            var fp_buf: u8[>..] = [];
            kstack_atoms::ellipsis_clip(f.path[..], 42, fp_buf);
            let _ = draft.child(frow, draft.keyed(frow, "p").flex_1().h(20).line_height(20).text_left().text_color(pal.fg_default).text_size(11), fp_buf[..]);
            let _ = draft.child(frow, draft.keyed(frow, "st").px(4).text_color(pal.ok_fg).text_size(10.5).font_weight(600).flex_none(), str("+", f.added, " -", f.deleted)[..]);
        }

        // Bottom section: Inline Code Diff Preview (fills lower inspector space richly!)
        let dprev = draft.child(icard, draft.keyed(icard, "dp").flex_col().flex_1().w_full().p(8).gap(2).rounded(8).bg(pal.bg_editor).border_1().border_color(pal.border).overflow_hidden(), "");
        let _ = draft.child(dprev, draft.keyed(dprev, "dh").w_full().pb(4).border_b_1().border_color(pal.border).text_left().text_color(pal.fg_subtle).text_size(10.5).font_weight(600), tr(en, "代码变更预览 (Inline Patch)", "Inline Diff Preview"));
        let prev_lim = if m.diff_lines.len > 14 { 14 } else { m.diff_lines.len };
        for li in prev_lim {
            let dl = m.diff_lines[li];
            let lbg = if dl.kind == 1 { pal.add_bg } else if dl.kind == 2 { pal.del_bg } else if dl.kind == 3 { pal.hunk_bg } else { pal.bg_editor };
            let lfg = if dl.kind == 1 { pal.ok_fg } else if dl.kind == 2 { pal.err_fg } else { pal.syn_code };
            let pfx = if dl.kind == 1 { "+" } else if dl.kind == 2 { "-" } else { " " };
            var lbuf: u8[>..] = [];
            kstack_atoms::ellipsis_clip(dl.text[..], 54, lbuf);
            let lstr = if dl.kind == 3 { str(lbuf[..]) } else { str(pfx, " ", lbuf[..]) };
            let _ = draft.child(dprev, draft.keyed(dprev, "dl", li).w_full().h(19).line_height(19).px(6).bg(lbg).text_left().text_color(lfg).text_size(10.5), lstr[..]);
        }
        return;
    }

    let split = draft.child(shell, draft.keyed(shell, "diff.split").flex_row().flex_1().w_full().gap(0).rounded(10)
        .border_1().border_color(pal.border).overflow_hidden(), "");

    // === LEFT PANEL (300px): KStack Filter + JetBrains Hierarchical Tree + Commit Composer Box ===
    let fpane = draft.child(
        split,
        draft.keyed(split, "diff.file_pane").flex_col().w(300).h_full().p(8).gap(4)
            .bg(pal.bg_surface).border_r_1().border_color(pal.border).flex_none().overflow_hidden(),
        "",
        "Changed Files Tree",
    );
    let flt_foc = m.focused_input == 2;
    let flt_txt = if m.diff_filter_text.len > 0 { m.diff_filter_text[..] } else { tr(en, "过滤文件路径...", "Filter file paths...") };
    let _ = draft.child(fpane, draft.keyed(fpane, "diff.fsrch").w_full().h(26).px(8).rounded(6).flex_row().items_center().bg(pal.bg_base).border_1().border_color(if flt_foc { pal.brand } else { pal.border }).text_left().text_color(if m.diff_filter_text.len > 0 { pal.fg_default } else { pal.fg_subtle }).text_size(11).flex_none().on_click(dashboard_model::ACT_FOCUS_INPUT_BASE + 2), flt_txt);
    let fscopes = draft.child(fpane, draft.keyed(fpane, "diff.scopes").flex_row().w_full().gap(4).flex_none(), "");
    let slbls: u8[..31][4] = [
        kboot_ddd::clip(str(tr(en, "全部 ", "All "), m.diff_total_changes)[..], 31),
        kboot_ddd::clip(str(tr(en, "暂存 ", "Stg "), m.diff_staged_count)[..], 31),
        kboot_ddd::clip(str(tr(en, "未暂存 ", "Mod "), m.diff_unstaged_count)[..], 31),
        kboot_ddd::clip(str(tr(en, "未跟踪 ", "Unt "), m.diff_untracked_count)[..], 31),
    ];
    for si in 4 {
        let on = m.diff_scope == (si as i32);
        let _ = draft.child(fscopes, draft.keyed(fscopes, "sc", si).flex_1().py(3).rounded(6).bg(if on { pal.brand } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if on { pal.brand_fg } else { pal.fg_muted }).text_size(10).font_weight(if on { 600 } else { 500 }).on_click(dashboard_model::ACT_DIFF_SCOPE_BASE + si), slbls[si][..]);
    }

    let tree_list = draft.child(fpane, draft.keyed(fpane, "diff.tree_list").flex_col().flex_1().w_full().gap(2).overflow_hidden(), "");
    let max_tree = if m.diff_tree.len > 20 { 20 } else { m.diff_tree.len };
    for ti in max_tree {
        let tn = m.diff_tree[ti];
        let is_sel = tn.kind == split_diff_ctx::TREE_FILE && tn.file_idx == m.diff_selected_file;
        let indent_px: f32 = tn.depth * 14.0 + 4.0;
        let row_act = if tn.kind == split_diff_ctx::TREE_FILE {
            dashboard_model::ACT_DIFF_FILE_BASE + tn.file_idx
        } else {
            dashboard_model::ACT_DIFF_TREE_TOGGLE_BASE + ti
        };
        let row = draft.child(
            tree_list,
            draft.keyed(tree_list, "tree.row", ti).w_full().h(25).pl(indent_px).pr(10).rounded(5)
                .flex_row().items_center().justify_between().gap(4)
                .bg(if is_sel { pal.tree_sel } else { pal.bg_surface })
                .on_click(row_act),
            "",
            tn.full_path[..],
        );

        let left_g = draft.child(row, draft.keyed(row, "l").flex_row().items_center().gap(5).flex_1().overflow_hidden(), "");
        // Collapse chevron for groups & dirs
        if tn.kind != split_diff_ctx::TREE_FILE {
            let _ = draft.child(
                left_g,
                draft.keyed(left_g, "chev").w(12).text_color(pal.fg_subtle).text_size(11)
                    .on_click(dashboard_model::ACT_DIFF_TREE_TOGGLE_BASE + ti),
                if tn.collapsed { "▸" } else { "▾" },
            );
        } else {
            let _ = draft.child(left_g, draft.keyed(left_g, "sp").w(6), "");
        }

        // Tri-state JetBrains checkbox: [✓] blue, [−] blue partial, [ ] bordered empty
        let chk_on = tn.check_state != split_diff_ctx::CHECK_NONE;
        let chk_sym = if tn.check_state == split_diff_ctx::CHECK_ALL { "✓" }
                      else if tn.check_state == split_diff_ctx::CHECK_PARTIAL { "−" }
                      else { "" };
        let _ = draft.child(
            left_g,
            draft.keyed(left_g, "chk").w(15).h(15).rounded(3).flex_none()
                .bg(if chk_on { pal.chk_bg } else { pal.bg_editor })
                .border_1().border_color(if chk_on { pal.chk_bg } else { kgpui::rgb(0x6f737a) })
                .text_color(pal.brand_fg).text_size(10).font_weight(700)
                .on_click(dashboard_model::ACT_DIFF_TREE_CHECK_BASE + ti),
            chk_sym,
            str("chk.", tn.full_path[..])[..],
        );

        // Folder Glyph / Language Badge + Label
        if tn.kind == split_diff_ctx::TREE_GROUP {
            let unit = if en { if tn.file_count == 1 { " file" } else { " files" } } else { " 个文件" };
            let gtxt = str(tn.label[..], "  ", tn.file_count, unit);
            let _ = draft.child(left_g, draft.keyed(left_g, "lbl").h(20).line_height(20).text_left().text_color(pal.fg_default).text_size(12).font_weight(600), gtxt[..]);
        } else if tn.kind == split_diff_ctx::TREE_DIR {
            // Miniature clean vector-style folder glyph (tab + body) instead of literal "DIR" text
            let fld = draft.child(left_g, draft.keyed(left_g, "fld").flex_col().w(14).h(12).flex_none().justify_end(), "");
            let _ = draft.child(fld, draft.keyed(fld, "tab").w(6).h(3).rounded(1).bg(kgpui::rgb(0x7c8696)), "");
            let _ = draft.child(fld, draft.keyed(fld, "body").w(14).h(9).rounded(2).bg(kgpui::rgb(0x8e98a8)), "");
            let dtxt = str(tn.label[..], " ", tn.file_count);
            let _ = draft.child(left_g, draft.keyed(left_g, "lbl").h(20).line_height(20).text_left().text_color(pal.fg_muted).text_size(11), dtxt[..]);
        } else {
            let ibg = ext_badge_bg(tn.full_path[..], tn.ext_badge[..], pal);
            let ifg = ext_badge_fg(tn.ext_badge[..], pal);
            let _ = draft.child(
                left_g,
                draft.keyed(left_g, "ico").w(18).h(15).rounded(3).bg(ibg).text_color(ifg).text_size(9).font_weight(700).flex_none(),
                tn.ext_badge[..],
            );
            let fcol = if tn.group_id == 1 { pal.badge_u } else { pal.fg_default };
            var fname_disp: u8[>..] = [];
            let fn_lim: i32 = if tn.added > 0 || tn.deleted > 0 { 18 } else { 24 };
            split_diff_ctx::middle_truncate(tn.label[..], fn_lim, fname_disp);
            let _ = draft.child(left_g, draft.keyed(left_g, "lbl").h(20).line_height(20).text_left().text_color(fcol).text_size(11), fname_disp[..]);
        }

        // Right side of file row: green +add, red -del, blue M / orange U status
        if tn.kind == split_diff_ctx::TREE_FILE {
            let r_g = draft.child(row, draft.keyed(row, "r").flex_row().items_center().gap(4).flex_none(), "");
            if tn.added > 0 {
                let _ = draft.child(r_g, draft.keyed(r_g, "add").text_color(pal.ok_fg).text_size(10).font_weight(600), str("+", tn.added)[..]);
            }
            if tn.deleted > 0 {
                let _ = draft.child(r_g, draft.keyed(r_g, "del").text_color(pal.err_fg).text_size(10).font_weight(600), str("-", tn.deleted)[..]);
            }
            let scol = if tn.status_code[..] == "U" { pal.badge_u } else { pal.badge_m };
            let _ = draft.child(r_g, draft.keyed(r_g, "st").text_color(scol).text_size(10).font_weight(700), tn.status_code[..]);
        }
    }

    // Bottom KStack Commit Composer Box (interactive message input + muted disabled Commit(0) state)
    let cbox = draft.child(fpane, draft.keyed(fpane, "diff.cbox").flex_col().w_full().pt(6).gap(5).border_t_1().border_color(pal.border).flex_none(), "");
    let c_foc = m.focused_input == 3;
    let c_txt = if m.diff_commit_msg.len > 0 { m.diff_commit_msg[..] } else { tr(en, "输入提交说明... (点击输入)", "Commit message... (click to type)") };
    let _ = draft.child(cbox, draft.keyed(cbox, "msg").w_full().h(34).p(7).rounded(7).bg(pal.bg_base).border_1().border_color(if c_foc { pal.brand } else { pal.border }).text_left().text_color(if m.diff_commit_msg.len > 0 { pal.fg_default } else { pal.fg_subtle }).text_size(10.5).on_click(dashboard_model::ACT_FOCUS_INPUT_BASE + 3), c_txt);
    let act_row = draft.child(cbox, draft.keyed(cbox, "diff.actions").flex_row().items_center().justify_between().gap(5), "");
    let _ = draft.child(act_row, draft.keyed(act_row, "diff.amend").px(7).py(4).rounded(5).bg(if m.diff_amend { pal.brand } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if m.diff_amend { pal.brand_fg } else { pal.fg_muted }).text_size(10.5).on_click(dashboard_model::ACT_DIFF_OPT_BASE + 4), "Amend");
    let _ = draft.child(act_row, draft.keyed(act_row, "diff.stage").px(8).py(4).rounded(5).bg(pal.ok_bg).border_1().border_color(pal.border).text_color(pal.ok_fg).text_size(10.5).font_weight(600).on_click(dashboard_model::ACT_DIFF_STAGE_FILE), tr(en, "暂存", "Stage"));
    let _ = draft.child(act_row, draft.keyed(act_row, "diff.unstage").px(8).py(4).rounded(5).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(10.5).on_click(dashboard_model::ACT_DIFF_UNSTAGE_FILE), tr(en, "撤销", "Undo"));
    let can_commit = m.diff_staged_count > 0;
    let _ = draft.child(act_row, draft.keyed(act_row, "diff.commit").px(10).py(4).rounded(6).bg(if can_commit { pal.brand } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if can_commit { pal.brand_fg } else { pal.fg_subtle }).text_size(10.5).font_weight(600).on_click(dashboard_model::ACT_DIFF_COMMIT), str(tr(en, "提交 (", "Commit ("), m.diff_staged_count, ")")[..]);

    // === RIGHT PANEL: JetBrains True Side-by-Side Split Diff / Unified ===
    let rpane = draft.child(
        split,
        draft.keyed(split, "diff.code_pane").flex_col().flex_1().h_full().bg(pal.bg_editor).overflow_hidden(),
        "",
        "Diff Code Editor",
    );

    if !m.diff_split {
        // Unified Diff Mode
        let uwrap = draft.child(rpane, draft.keyed(rpane, "diff.uni").flex_col().size_full().p(10).gap(1), "");
        let sel_title = if m.diff_selected_file >= 0 && m.diff_selected_file < (m.diff_files.len as! i32) {
            str(m.diff_files[m.diff_selected_file].path[..], "  [Unified]")
        } else {
            str(tr(en, "无选中文件", "No file selected"))
        };
        let _ = draft.child(uwrap, draft.keyed(uwrap, "diff.file_hdr").pb(6).text_left().text_color(pal.fg_default).text_size(12).font_weight(600), sel_title[..]);
        let max_lines = if m.diff_lines.len > 30 { 30 } else { m.diff_lines.len };
        for li in max_lines {
            let dl = m.diff_lines[li];
            let lbg = if dl.kind == 1 { pal.add_bg } else if dl.kind == 2 { pal.del_bg } else if dl.kind == 3 { pal.hunk_bg } else { pal.bg_editor };
            let lfg = if dl.kind == 1 { pal.ok_fg } else if dl.kind == 2 { pal.err_fg } else { pal.syn_code };
            let pfx = if dl.kind == 1 { "+" } else if dl.kind == 2 { "-" } else { " " };
            let body = safe_utf8_clip(dl.text[..], 92);
            let line_str = if dl.kind == 3 { str(body) } else { str(dl.old_no, "|", dl.new_no, " ", pfx, " ", body) };
            let lrow = draft.child(uwrap, draft.keyed(uwrap, "diff.line", li).w_full().h(20).px(8).flex_row().items_center().justify_start().bg(lbg), "");
            let _ = draft.child(lrow, draft.keyed(lrow, "txt").text_left().text_color(lfg).text_size(11), line_str[..]);
        }
    } else {
        // === JETBRAINS TRUE SIDE-BY-SIDE SPLIT DIFF (HEAD | Curved Gutter + Per-Hunk Controls | Workspace | Minimap) ===
        let col_hdr = draft.child(
            rpane,
            draft.keyed(rpane, "split.hdr").flex_row().items_center().w_full().h(28)
                .bg(pal.bg_surface).border_b_1().border_color(pal.border).flex_none(),
            "",
        );
        let sel_name = if m.diff_selected_file >= 0 && m.diff_selected_file < (m.diff_files.len as! i32) {
            m.diff_files[m.diff_selected_file].path[..]
        } else {
            ""
        };
        var short_sel: u8[>..] = [];
        split_diff_ctx::left_truncate(sel_name, 38, short_sel);
        let _ = draft.child(
            col_hdr,
            draft.keyed(col_hdr, "hdr.left").flex_1().h(22).line_height(22).px(10).text_left().text_color(pal.fg_muted).text_size(11).font_weight(600).overflow_hidden(),
            str("HEAD  ", short_sel[..])[..],
        );
        // Center header spacer + scroll up/down controls
        let ctr_hdr = draft.child(col_hdr, draft.keyed(col_hdr, "hdr.ctr").w(130).flex_row().items_center().justify_center().gap(6).flex_none(), "");
        let _ = draft.child(ctr_hdr, draft.keyed(ctr_hdr, "sc.up").px(6).py(2).rounded(4).bg(pal.bg_raised).text_color(pal.fg_muted).text_size(10).on_click(dashboard_model::ACT_DIFF_SCROLL_UP), "▲");
        let _ = draft.child(ctr_hdr, draft.keyed(ctr_hdr, "sc.dn").px(6).py(2).rounded(4).bg(pal.bg_raised).text_color(pal.fg_muted).text_size(10).on_click(dashboard_model::ACT_DIFF_SCROLL_DOWN), "▼");
        let r_hdr_wrap = draft.child(col_hdr, draft.keyed(col_hdr, "hdr.rightw").flex_1().h(22).px(10).flex_row().items_center().justify_between(), "");
        let _ = draft.child(
            r_hdr_wrap,
            draft.keyed(r_hdr_wrap, "hdr.right").text_left().text_color(pal.fg_muted).text_size(11).font_weight(600),
            tr(en, "工作区", "Workspace"),
        );
        let rh_tabs = draft.child(r_hdr_wrap, draft.keyed(r_hdr_wrap, "rt").flex_row().items_center().gap(4), "");
        let rh_lbls: const u8[:][3] = ["Diff", "Blame", tr(en, "历史", "History")];
        for rhi in 3 {
            let rhon = m.diff_right_tab == (rhi as i32);
            let _ = draft.child(rh_tabs, draft.keyed(rh_tabs, "t", rhi).px(6).py(1).rounded(5).bg(if rhon { pal.bg_active } else { pal.bg_surface }).text_color(if rhon { pal.fg_default } else { pal.fg_subtle }).text_size(10).font_weight(if rhon { 600 } else { 400 }).on_click(dashboard_model::ACT_DIFF_OPT_BASE + 5 + rhi), rh_lbls[rhi]);
        }

        // Main Split Editor Body
        let sbody = draft.child(rpane, draft.keyed(rpane, "split.body").flex_row().flex_1().w_full().overflow_hidden(), "");
        let scroll = m.diff_scroll_row;

        // 1. Left Code Column (HEAD)
        let lcode = draft.child(sbody, draft.keyed(sbody, "split.lcode").flex_col().flex_1().h_full().bg(pal.bg_editor).overflow_hidden(), "");
        // 2. Left Line Numbers (38px with generous right padding so digits never touch gutter)
        let lnums = draft.child(sbody, draft.keyed(sbody, "split.lnums").flex_col().w(38).h_full().bg(pal.bg_editor).flex_none().overflow_hidden(), "");

        for ri in DIFF_VISIBLE_ROWS {
            let idx = (scroll + ri) as i64;
            if idx < m.diff_left_lines.len {
                let ln = m.diff_left_lines[idx];
                let rbg = if ln.kind == split_diff_ctx::LINE_MODIFY { pal.mod_bg }
                          else if ln.kind == split_diff_ctx::LINE_DELETE { pal.del_bg }
                          else { pal.bg_editor };
                var cstyle = draft.keyed(lcode, "lc", ri).w_full().h(DIFF_ROW_H).px(8)
                    .flex_row().items_center().justify_start().bg(rbg).overflow_hidden();
                if ln.has_insert_below {
                    cstyle = cstyle.border_b_2().border_color(pal.add_edge);
                }
                let row_el = draft.child(lcode, cstyle, "");
                let code_txt = safe_utf8_clip(ln.text[..], 100);
                let tidx = draft.child(
                    row_el,
                    draft.keyed(row_el, "t").whitespace_normal().w(900).h(DIFF_ROW_H).line_height(DIFF_ROW_H)
                        .text_left().text_color(pal.syn_code).text_size(11.5),
                    code_txt,
                );
                attach_code_highlights(draft, tidx, code_txt, ln.inline_start, ln.inline_end, ln.kind, pal);

                let _ = draft.child(
                    lnums,
                    draft.keyed(lnums, "ln", ri).w_full().h(DIFF_ROW_H).pr(10)
                        .flex_row().items_center().justify_end().bg(rbg)
                        .text_right().text_color(pal.fg_subtle).text_size(10),
                    str(ln.line_no)[..],
                );
            } else {
                let _ = draft.child(lcode, draft.keyed(lcode, "lc.e", ri).w_full().h(DIFF_ROW_H).bg(pal.bg_editor), "");
                let _ = draft.child(lnums, draft.keyed(lnums, "ln.e", ri).w_full().h(DIFF_ROW_H).bg(pal.bg_editor), "");
            }
        }

        // 3. Center Gutter (54px): Curved Bezier Hunk Connectors + Vector Per-Hunk Checkmark & Curved Undo Arrow!
        let cgutter = draft.child(
            sbody,
            draft.keyed(sbody, "split.gutter").relative().w(54).h_full().bg(pal.bg_editor).flex_none().overflow_hidden(),
            "",
            "Diff Hunk Gutter",
        );
        let _ = draft.child(
            cgutter,
            draft.keyed(cgutter, "gutter.canvas").canvas_tag(CANVAS_DIFF_GUTTER).size_full(),
            "",
        );
        // Transparent clickable hit targets matching the vector checkbox & undo arrow painted in CANVAS_DIFF_GUTTER
        for hi in m.diff_hunks.len {
            let hk = m.diff_hunks[hi];
            let arow = hunk_anchor_row(hk) - scroll;
            if arow < -1 || arow >= DIFF_VISIBLE_ROWS { continue; }
            let y_top = hunk_control_y(hk, scroll);
            let _ = draft.child(
                cgutter,
                draft.keyed(cgutter, "hk.chk", hi).absolute().left(6.0).top(y_top).w(15).h(15)
                    .on_click(dashboard_model::ACT_DIFF_HUNK_STAGE_BASE + hi),
                "",
                str("hunk.stage.", hi)[..],
            );
            let _ = draft.child(
                cgutter,
                draft.keyed(cgutter, "hk.rev", hi).absolute().left(28.0).top(y_top).w(18).h(15)
                    .on_click(dashboard_model::ACT_DIFF_HUNK_REVERT_BASE + hi),
                "",
                str("hunk.revert.", hi)[..],
            );
        }

        // 4. Right Line Numbers (38px with generous left padding so digits never touch gutter)
        let rnums = draft.child(sbody, draft.keyed(sbody, "split.rnums").flex_col().w(38).h_full().bg(pal.bg_editor).flex_none().overflow_hidden(), "");
        // 5. Right Code Column (Workspace)
        let rcode = draft.child(sbody, draft.keyed(sbody, "split.rcode").flex_col().flex_1().h_full().bg(pal.bg_editor).overflow_hidden(), "");

        for ri in DIFF_VISIBLE_ROWS {
            let idx = (scroll + ri) as i64;
            if idx < m.diff_right_lines.len {
                let rn = m.diff_right_lines[idx];
                let rbg = if rn.kind == split_diff_ctx::LINE_INSERT { pal.add_bg }
                          else if rn.kind == split_diff_ctx::LINE_MODIFY { pal.mod_bg }
                          else { pal.bg_editor };
                let _ = draft.child(
                    rnums,
                    draft.keyed(rnums, "rn", ri).w_full().h(DIFF_ROW_H).pl(10)
                        .flex_row().items_center().justify_start().bg(rbg)
                        .text_left().text_color(pal.fg_subtle).text_size(10),
                    str(rn.line_no)[..],
                );
                var cstyle = draft.keyed(rcode, "rc", ri).w_full().h(DIFF_ROW_H).px(8)
                    .flex_row().items_center().justify_start().bg(rbg).overflow_hidden();
                if rn.has_delete_below {
                    cstyle = cstyle.border_b_2().border_color(pal.del_edge);
                }
                let row_el = draft.child(rcode, cstyle, "");
                let code_txt = safe_utf8_clip(rn.text[..], 100);
                let tidx = draft.child(
                    row_el,
                    draft.keyed(row_el, "t").whitespace_normal().w(900).h(DIFF_ROW_H).line_height(DIFF_ROW_H)
                        .text_left().text_color(pal.syn_code).text_size(11.5),
                    code_txt,
                );
                attach_code_highlights(draft, tidx, code_txt, rn.inline_start, rn.inline_end, rn.kind, pal);
            } else {
                let _ = draft.child(rnums, draft.keyed(rnums, "rn.e", ri).w_full().h(DIFF_ROW_H).bg(pal.bg_editor), "");
                let _ = draft.child(rcode, draft.keyed(rcode, "rc.e", ri).w_full().h(DIFF_ROW_H).bg(pal.bg_editor), "");
            }
        }

        // 6. Right-Edge Diff Overview Minimap Bar (10px)
        let _ = draft.child(
            sbody,
            draft.keyed(sbody, "split.minimap").canvas_tag(CANVAS_DIFF_MINIMAP)
                .w(10).h_full().bg(pal.bg_surface).border_l_1().border_color(pal.border).flex_none(),
            "",
            "Diff Minimap",
        );
    }
}

fn format_pill_badge(raw: const u8[:], out: u8[>..]&) {
    kstack_atoms::format_pill_badge(raw, out);
}

fn render_overview_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let wrap = draft.child(page, draft.keyed(page, "view.overview").flex_col().size_full().gap(16), "", "Overview");

    // 1. Iconic KStack Overview Title Row + Monochrome CTA Buttons (matching overview.png)
    let hdr_row = draft.child(wrap, draft.keyed(wrap, "ov.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let h_left = draft.child(hdr_row, draft.keyed(hdr_row, "l").flex_col().gap(4), "");
    let trow = draft.child(h_left, draft.keyed(h_left, "tr").flex_row().items_center().gap(9), "");
    let _ = draft.child(trow, draft.keyed(trow, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(trow, draft.keyed(trow, "t").text_left().text_color(pal.fg_default).text_size(18).line_height(24).font_weight(700), tr(en, "本地跨平台构建概览", "Local Cross-Platform Build Overview"));
    let _ = draft.child(h_left, draft.keyed(h_left, "s").text_left().text_color(pal.fg_subtle).text_size(12.5).line_height(18), tr(en, "单台宿主机统一编排 6 种目标架构构建、纯 K KVMM 虚拟机调度、移动预览与发布门禁。", "Unified 6-arch local builds, Pure-K KVMM VMs, Mobile Studio & Release gates."));

    let h_acts = draft.child(hdr_row, draft.keyed(hdr_row, "r").flex_row().items_center().gap(8), "");
    let _ = draft.child(h_acts, draft.keyed(h_acts, "a0").px(13).py(7).rounded(9).bg(pal.brand).text_color(pal.brand_fg).text_size(12).line_height(16).font_weight(600).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_BUILDS), tr(en, "新建跨平台构建", "New 6-Arch Build"));
    let _ = draft.child(h_acts, draft.keyed(h_acts, "a1").px(11).py(7).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).line_height(16).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_WORKFLOWS), tr(en, "运行工作流", "Workflows"));
    let _ = draft.child(h_acts, draft.keyed(h_acts, "a2").px(11).py(7).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).line_height(16).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_VMS), tr(en, "+ 虚拟机", "+ VM"));
    let _ = draft.child(h_acts, draft.keyed(h_acts, "a3").px(11).py(7).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).line_height(16).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_RELEASES), tr(en, "发布版本", "Releases"));

    // 2. Four KStack Monochrome KPI Cards (left bold metric, right helper text)
    let kpis = draft.child(wrap, draft.keyed(wrap, "ov.kpis").flex_row().w_full().gap(12).flex_none(), "");
    let v0 = str(m.running_builds, " / ", m.total_builds);
    let v1 = str(m.success_rate_pct, "%");
    let v2 = str(m.diff_total_changes);
    let tot_g = if m.ram_total_mb > 0 { m.ram_total_mb / 1024 } else { 32 };
    let v3 = str(m.ram_used_mb / 1024, " / ", tot_g, "G");

    let k0 = draft.child(kpis, draft.keyed(kpis, "kpi.0").flex_1().flex_col().p(16).gap(10).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(k0, draft.keyed(k0, "l").w_full().text_left().text_color(pal.fg_subtle).text_size(12).line_height(16), tr(en, "运行中 / 总任务", "Active / Total Runs"));
    let k0b = draft.child(k0, draft.keyed(k0, "b").w_full().flex_row().items_end().justify_between(), "");
    let _ = draft.child(k0b, draft.keyed(k0b, "v").text_left().text_color(pal.fg_default).text_size(24).line_height(28).font_weight(700), v0[..]);
    let _ = draft.child(k0b, draft.keyed(k0b, "s").text_color(pal.fg_subtle).text_size(11.5).line_height(16), tr(en, "6 架构矩阵", "6-arch matrix"));

    let k1 = draft.child(kpis, draft.keyed(kpis, "kpi.1").flex_1().flex_col().p(16).gap(10).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(k1, draft.keyed(k1, "l").w_full().text_left().text_color(pal.fg_subtle).text_size(12).line_height(16), tr(en, "构建成功率", "Success Rate"));
    let k1b = draft.child(k1, draft.keyed(k1, "b").w_full().flex_row().items_end().justify_between(), "");
    let _ = draft.child(k1b, draft.keyed(k1b, "v").text_left().text_color(pal.ok_fg).text_size(24).line_height(28).font_weight(700), v1[..]);
    let _ = draft.child(k1b, draft.keyed(k1b, "s").text_color(pal.fg_subtle).text_size(11.5).line_height(16), tr(en, "175/175 SMT 全绿", "175/175 SMT"));

    let k2 = draft.child(kpis, draft.keyed(kpis, "kpi.2").flex_1().flex_col().p(16).gap(10).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(k2, draft.keyed(k2, "l").w_full().text_left().text_color(pal.fg_subtle).text_size(12).line_height(16), tr(en, "工作区代码变更", "Changed Files"));
    let k2b = draft.child(k2, draft.keyed(k2, "b").w_full().flex_row().items_end().justify_between(), "");
    let _ = draft.child(k2b, draft.keyed(k2b, "v").text_left().text_color(pal.fg_default).text_size(24).line_height(28).font_weight(700), v2[..]);
    let _ = draft.child(k2b, draft.keyed(k2b, "s").text_color(pal.fg_subtle).text_size(11.5).line_height(16), tr(en, "分栏 Diff 就绪", "Split Diff ready"));

    let k3 = draft.child(kpis, draft.keyed(kpis, "kpi.3").flex_1().flex_col().p(16).gap(10).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(k3, draft.keyed(k3, "l").w_full().text_left().text_color(pal.fg_subtle).text_size(12).line_height(16), tr(en, "宿主机内存护栏", "Host RAM Guard"));
    let k3b = draft.child(k3, draft.keyed(k3, "b").w_full().flex_row().items_end().justify_between(), "");
    let ram_pct = if tot_g > 0 { ((m.ram_used_mb / 1024) * 100) / tot_g } else { 45 };
    let ram_kpi_col = if ram_pct >= 80 { pal.err_fg } else if ram_pct >= 65 { pal.warn_fg } else { pal.ok_fg };
    let _ = draft.child(k3b, draft.keyed(k3b, "v").text_left().text_color(ram_kpi_col).text_size(24).line_height(28).font_weight(700), v3[..]);
    let _ = draft.child(k3b, draft.keyed(k3b, "s").text_color(pal.fg_subtle).text_size(11.5).line_height(16), tr(en, "32G 安全上限", "32G budget"));

    // 3. KStack 2-Column Main Body: Left Recent Builds Table (edge-to-edge 6 cols) + Right 6-Arch Readiness & Releases
    let cols = draft.child(wrap, draft.keyed(wrap, "ov.cols").flex_row().flex_1().w_full().gap(14).overflow_hidden(), "");

    let lcard = draft.child(cols, draft.keyed(cols, "ov.recent").flex_col().flex_1().h_full().p(16).gap(8).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
    let lhdr = draft.child(lcard, draft.keyed(lcard, "h").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let lhl = draft.child(lhdr, draft.keyed(lhdr, "l").flex_col().gap(2), "");
    let _ = draft.child(lhl, draft.keyed(lhl, "t").text_left().text_color(pal.fg_default).text_size(14.5).line_height(20).font_weight(700), tr(en, "最近构建记录", "Recent Builds"));
    let _ = draft.child(lhl, draft.keyed(lhl, "s").text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(16), tr(en, "点击任意记录查看跨平台 DAG 与实时日志", "Click any build run to inspect DAG & logs"));
    let _ = draft.child(lhdr, draft.keyed(lhdr, "all").text_color(pal.fg_muted).text_size(12).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_BUILDS), tr(en, "全部 >", "All >"));

    let th = draft.child(lcard, draft.keyed(lcard, "th").w_full().h(30).px(8).gap(10).flex_row().items_center().border_b_1().border_color(pal.border).flex_none(), "");
    let _ = draft.child(th, draft.keyed(th, "h0").w(44).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), "#");
    let _ = draft.child(th, draft.keyed(th, "h1").w(124).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), tr(en, "项目", "Project"));
    let _ = draft.child(th, draft.keyed(th, "h2").w(104).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), tr(en, "版本", "Version"));
    let _ = draft.child(th, draft.keyed(th, "h3").flex_1().text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600), tr(en, "目标架构", "Targets"));
    let _ = draft.child(th, draft.keyed(th, "h4").w(96).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), tr(en, "状态", "Status"));
    let _ = draft.child(th, draft.keyed(th, "h5").w(92).text_right().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), tr(en, "模式", "Mode"));

    let blim = if m.builds.len > 11 { 11 } else { m.builds.len };
    for bi in blim {
        let r = m.builds[bi];
        let is_err = r.status[..] == "error" || r.status[..] == "failed";
        let brow = draft.child(lcard, draft.keyed(lcard, "r", bi).w_full().h(36).px(8).gap(10).flex_row().items_center().border_b_1().border_color(pal.border).flex_none().on_click(dashboard_model::ACT_BUILD_RUN_BASE + bi), "");
        let _ = draft.child(brow, draft.keyed(brow, "c0").w(44).text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(18).flex_none(), str("#", if r.id > 0 { r.id } else { bi + 1 })[..]);
        let _ = draft.child(brow, draft.keyed(brow, "c1").w(124).text_left().text_color(pal.fg_default).text_size(12.5).line_height(18).font_weight(600).flex_none(), safe_utf8_clip(r.col1[..], 18));
        let _ = draft.child(brow, draft.keyed(brow, "c2").w(104).text_left().text_color(pal.fg_muted).text_size(12).line_height(18).flex_none(), safe_utf8_clip(r.col2[..], 14));
        var pbuf: u8[>..] = [];
        kstack_atoms::ellipsis_clip(r.col3[..], 32, pbuf);
        let _ = draft.child(brow, draft.keyed(brow, "c3").flex_1().text_left().text_color(pal.fg_muted).text_size(11.5).line_height(18), pbuf[..]);
        let st_wrap = draft.child(brow, draft.keyed(brow, "c4w").w(96).flex_row().items_center().flex_none(), "");
        let st_bg = if is_err { pal.err_bg } else { pal.ok_bg };
        let st_fg = if is_err { pal.err_fg } else { pal.ok_fg };
        let st_lbl = if is_err { tr(en, "• 失败", "• Failed") } else { tr(en, "• 成功", "• OK") };
        let _ = draft.child(st_wrap, draft.keyed(st_wrap, "st").px(9).py(2).rounded(10).bg(st_bg).border_1().border_color(pal.border).text_color(st_fg).text_size(11).line_height(15).font_weight(600), st_lbl);
        let m_lbl = if find(r.col4[..], "signed") >= 0 { "signed" } else { "candidate" };
        let _ = draft.child(brow, draft.keyed(brow, "c5").w(92).text_right().text_color(pal.fg_subtle).text_size(11).line_height(18).flex_none(), m_lbl);
    }

    // Right column: 6-Arch Readiness Card + Recent Releases Card (populated!)
    let rcol = draft.child(cols, draft.keyed(cols, "ov.rcol").flex_col().w(332).h_full().gap(12).flex_none(), "");
    let rarch = draft.child(rcol, draft.keyed(rcol, "ov.arch").flex_col().w_full().p(16).gap(8).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(rarch, draft.keyed(rarch, "t").w_full().text_left().text_color(pal.fg_default).text_size(14).line_height(20).font_weight(700), tr(en, "6 架构目标就绪状态", "6-Arch Target Readiness"));
    let anames: const u8[:][6] = ["macOS ARM64", "macOS Intel", "Windows ARM64", "Windows x64", "Linux ARM64", "Linux x64"];
    let amodes: const u8[:][6] = ["• Native", "• Cross Compile", "• KVMM HVF", "• KVMM Prism", "• KVMM / Knix", "• KVMM TSO"];
    for ai in 6 {
        let ready = ai < 2 || ai == 4;
        let arow = draft.child(rarch, draft.keyed(rarch, "a", ai).w_full().h(34).px(12).rounded(9).flex_row().items_center().justify_between().bg(pal.bg_base).border_1().border_color(pal.border), "");
        let _ = draft.child(arow, draft.keyed(arow, "n").text_left().text_color(pal.fg_default).text_size(12.5).line_height(18).font_weight(600), anames[ai]);
        let _ = draft.child(arow, draft.keyed(arow, "m").px(8).py(2).rounded(10).bg(if ready { pal.ok_bg } else { pal.bg_surface }).border_1().border_color(pal.border).text_color(if ready { pal.ok_fg } else { pal.fg_muted }).text_size(10.5).line_height(14).font_weight(600), amodes[ai]);
    }

    let rrel = draft.child(rcol, draft.keyed(rcol, "ov.rel").flex_col().flex_1().w_full().p(16).gap(8).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
    let rrh = draft.child(rrel, draft.keyed(rrel, "h").flex_row().items_center().justify_between().w_full(), "");
    let _ = draft.child(rrh, draft.keyed(rrh, "t").text_left().text_color(pal.fg_default).text_size(14).line_height(20).font_weight(700), tr(en, "最近发布", "Recent Releases"));
    let _ = draft.child(rrh, draft.keyed(rrh, "m").text_color(pal.fg_muted).text_size(12).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_RELEASES), tr(en, "管理 >", "Manage >"));
    if m.releases.len > 0 {
        let rlim = if m.releases.len > 3 { 3 } else { m.releases.len };
        for ri in rlim {
            let rl = m.releases[ri];
            let rrow = draft.child(rrel, draft.keyed(rrel, "rl", ri).w_full().px(10).py(7).rounded(8).flex_row().items_center().justify_between().bg(pal.bg_base).border_1().border_color(pal.border).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_RELEASES), "");
            let _ = draft.child(rrow, draft.keyed(rrow, "n").text_left().text_color(pal.fg_default).text_size(12).font_weight(600), str(rl.col1[..], " ", rl.col2[..])[..]);
            let _ = draft.child(rrow, draft.keyed(rrow, "s").px(7).py(1).rounded(8).bg(pal.ok_bg).text_color(pal.ok_fg).text_size(10).font_weight(600), rl.col3[..]);
        }
    } else {
        let bcard = draft.child(rrel, draft.keyed(rrel, "base").w_full().p(10).gap(4).rounded(9).flex_col().bg(pal.bg_base).border_1().border_color(pal.border).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_RELEASES), "");
        let bh = draft.child(bcard, draft.keyed(bcard, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(bh, draft.keyed(bh, "t").text_left().text_color(pal.fg_default).text_size(12.5).font_weight(600), "kact v0.8.0 · Stable");
        let _ = draft.child(bh, draft.keyed(bh, "b").px(7).py(1).rounded(8).bg(pal.ok_bg).text_color(pal.ok_fg).text_size(10).font_weight(600), tr(en, "• 门禁就绪", "• Gate Ready"));
        let _ = draft.child(bcard, draft.keyed(bcard, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(16), tr(en, "三段式发布门禁 · SHA-256 签名与 6 平台回读校验", "3-stage release gate · SHA-256 + 6-arch verify"));
    }
}


fn render_dashboard_tree(draft: kgpui::Elements&, m: const dashboard_model::DashboardModel&,
                         log_list: kgpui::ListState&, log_heights: kgpui::Heights&, viewport: kgpui::Rect) {
    let dark = m.nav.theme == dashboard_nav_ctx::THEME_DARK;
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let pal = palette_for(dark);

    let root = draft.child(
        -1,
        kgpui::div(1).flex_col().size_full().bg(pal.bg_shell).text_color(pal.fg_default).overflow_hidden(),
        "",
        "KAct Unified KGPUI Dashboard",
    );

    render_header(draft, root, m, pal);

    let body = draft.child(root, draft.keyed(root, "body").flex_row().flex_1().w_full().overflow_hidden(), "");
    render_sidebar(draft, body, m, pal);

    // KStack Signature Floating Rounded Content Sheet inside the Neutral Shell
    let page_outer = draft.child(
        body,
        draft.keyed(body, "main.outer").flex_col().flex_1().h_full().pr(10).pb(10).bg(pal.bg_shell).overflow_hidden(),
        "",
    );
    let page = draft.child(
        page_outer,
        draft.keyed(page_outer, "main.page").flex_col().size_full().p(18).rounded(14)
            .bg(pal.bg_sheet).border_1().border_color(pal.border).overflow_hidden(),
        "",
        "Main Content",
    );

    let v = dashboard_nav_ctx::clamp_view(m.nav.active_view);
    if v == dashboard_nav_ctx::VIEW_DEV {
        render_dev_view(draft, page, m, pal, log_list, log_heights, viewport.h);
    } else if v == dashboard_nav_ctx::VIEW_CHANGES {
        render_diff_view(draft, page, m, pal);
    } else if v == dashboard_nav_ctx::VIEW_OVERVIEW {
        render_overview_view(draft, page, m, pal);
    } else if v == dashboard_nav_ctx::VIEW_PROJECTS {
        view_infra_delivery::render_kstack_list_view(
            draft, page, "view.projects",
            tr(en, "项目管理", "Projects"),
            tr(en, "已注册本地仓库、最近构建版本与代码变更直达入口", "Registered local repositories, latest versions & quick DiffCode access"),
            tr(en, "+ 新建跨平台构建", "+ New Build"),
            dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_BUILDS,
            tr(en, "项目名称", "Project"), tr(en, "最新版本", "Version"), tr(en, "代码仓库", "Repository"), tr(en, "本地工作目录 (点击打开 Diff)", "Local Path (Click for Diff)"),
            str(m.projects.len, tr(en, " 个项目", " projects"))[..],
            dashboard_model::ACT_PROJECTS_OPEN_DIFF_BASE,
            m.projects[..], pal, tr(en, "暂无已注册项目", "No projects registered"),
        );
    } else if v == dashboard_nav_ctx::VIEW_WORKFLOWS {
        view_infra_delivery::render_kstack_list_view(
            draft, page, "view.workflows",
            tr(en, "工作流 Workflows", "Workflows"),
            tr(en, "自动扫描本地 .github/workflows/*.yml 并以纯 K KRun CRI 隔离执行", "Auto-scanned .github/workflows/*.yml executed locally via KRun CRI"),
            tr(en, "触发跨平台构建", "Run Workflow"),
            dashboard_model::ACT_BUILD_TRIGGER,
            tr(en, "工作流文件", "Workflow File"), tr(en, "所属项目", "Project"), tr(en, "执行引擎", "Engine"), tr(en, "仓库相对路径", "Repository Path"),
            str(m.workflows.len, tr(en, " 个工作流", " workflows"))[..],
            0, m.workflows[..], pal, tr(en, "未发现 .github/workflows/*.yml 工作流文件", "No .github/workflows/*.yml files found"),
        );
    } else if v == dashboard_nav_ctx::VIEW_BUILDS {
        view_builds_detail::render_builds_view(draft, page, m, pal);
    } else if v == dashboard_nav_ctx::VIEW_DETAIL {
        view_builds_detail::render_detail_view(draft, page, m, pal);
    } else if v == dashboard_nav_ctx::VIEW_RUNNERS {
        view_infra_delivery::render_kstack_list_view(
            draft, page, "view.runners",
            tr(en, "构建节点 Runners", "Build Runners"),
            tr(en, "本机 Apple Silicon 与局域网 SSH 构建节点实时负载与调度标签", "Local Apple Silicon & LAN SSH build runners with live capacity"),
            tr(en, "刷新节点", "Refresh Runners"),
            dashboard_model::ACT_VM_REFRESH,
            tr(en, "节点名称", "Runner"), tr(en, "平台架构", "Platform"), tr(en, "状态", "Status"), tr(en, "连接目标", "Endpoint"),
            str(m.runners.len, tr(en, " 个节点", " runners"))[..],
            0, m.runners[..], pal, tr(en, "暂无已注册构建节点", "No runners registered"),
        );
    } else if v == dashboard_nav_ctx::VIEW_VMS {
        view_infra_delivery::render_vms_view(draft, page, m, pal);
    } else if v == dashboard_nav_ctx::VIEW_ENVS {
        view_infra_delivery::render_kstack_list_view(
            draft, page, "view.envs",
            tr(en, "构建环境 Environments", "Build Environments"),
            tr(en, "本机编译器、交叉工具链、KRun CRI 与虚拟化环境探测状态", "Detected local compilers, cross toolchains, KRun CRI & virtualization"),
            tr(en, "重新探测环境", "Re-probe Envs"),
            dashboard_model::ACT_ENVS_REPROBE,
            tr(en, "工具 / 环境", "Tool / Env"), tr(en, "版本", "Version"), tr(en, "状态", "Status"), tr(en, "路径 / 说明", "Path / Details"),
            str(m.envs.len, tr(en, " 项工具", " tools"))[..],
            0, m.envs[..], pal, tr(en, "暂无环境探测结果", "No environment probes yet"),
        );
    } else if v == dashboard_nav_ctx::VIEW_ARTIFACTS {
        view_infra_delivery::render_kstack_list_view(
            draft, page, "view.artifacts",
            tr(en, "构建产物 Artifacts", "Build Artifacts"),
            tr(en, "本地 6 架构安装包、二进制与 SHA-256 校验摘要清单", "Local 6-arch installers, binaries & SHA-256 digest manifests"),
            tr(en, "刷新产物", "Refresh"),
            dashboard_model::ACT_VM_REFRESH,
            tr(en, "产物文件", "Artifact"), tr(en, "目标平台", "Target"), tr(en, "大小", "Size"), tr(en, "SHA-256 / 路径", "SHA-256 / Path"),
            str(m.artifacts.len, tr(en, " 个产物", " artifacts"))[..],
            0, m.artifacts[..], pal, tr(en, "暂无构建产物", "No build artifacts yet"),
        );
    } else if v == dashboard_nav_ctx::VIEW_RELEASES {
        view_infra_delivery::render_releases_view(draft, page, m, pal);
    } else if v == dashboard_nav_ctx::VIEW_CACHE {
        view_infra_delivery::render_cache_view(draft, page, m, pal);
    } else {
        view_infra_delivery::render_settings_view(draft, page, m, pal);
    }

    // Dismissible KStack Toast Notification Pill
    if m.toast_msg.len > 0 {
        let toast = draft.child(
            root,
            draft.keyed(root, "toast.pill").deferred(8).absolute().right(24).bottom(20)
                .px(14).py(9).gap(10).rounded(10).flex_row().items_center()
                .bg(pal.brand).border_1().border_color(pal.border).on_click(dashboard_model::ACT_DISMISS_TOAST),
            "",
        );
        let _ = draft.child(toast, draft.keyed(toast, "m").text_color(pal.brand_fg).text_size(12).font_weight(500), m.toast_msg[..]);
        let _ = draft.child(toast, draft.keyed(toast, "x").text_color(pal.brand_fg).text_size(11).font_weight(700), "x");
    }

    // Cmd+K deferred command palette overlay (all 14 views in a crisp 2-column grid)
    if m.nav.cmdk_open {
        let ov = draft.child(
            root,
            draft.keyed(root, "cmdk.overlay").deferred(10).anchored()
                .w(540).h(410).p(16).gap(10).flex_col().rounded(14)
                .bg(pal.bg_surface).border_1().border_color(pal.border)
                .on_mouse_down_out(dashboard_model::ACT_CLOSE_CMDK)
                .accessible(kgpui::Role.Dialog),
            "",
            "Quick Jump Palette",
        );
        let ch = draft.child(ov, draft.keyed(ov, "cmdk.hdr").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(ch, draft.keyed(ch, "t").text_left().text_color(pal.fg_default).text_size(14).font_weight(700), tr(en, "快速跳转 (14 个统一视图)", "Quick Jump (14 Unified Views)"));
        let _ = draft.child(ch, draft.keyed(ch, "esc").px(7).py(2).rounded(5).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_subtle).text_size(10.5).on_click(dashboard_model::ACT_CLOSE_CMDK), "Esc");
        var vi: i32 = 0;
        while vi < dashboard_nav_ctx::VIEW_COUNT {
            let crow = draft.child(ov, draft.keyed(ov, "cmdk.row", vi).flex_row().w_full().gap(8), "");
            for ci in 2 {
                let idx = vi + (ci as i32);
                if idx >= dashboard_nav_ctx::VIEW_COUNT {
                    let _ = draft.child(crow, draft.keyed(crow, "sp", ci).flex_1(), "");
                    continue;
                }
                let vlbl = dashboard_nav_ctx::view_label(idx, en);
                let item = draft.child(
                    crow,
                    draft.keyed(crow, "cmdk.item", idx).flex_1().h(32).px(10).gap(8).rounded(7).flex_row().items_center()
                        .bg(if m.nav.active_view == idx { pal.bg_active } else { pal.bg_base })
                        .border_1().border_color(pal.border)
                        .on_click(dashboard_model::ACT_VIEW_BASE + idx),
                    "",
                );
                let _ = draft.child(item, draft.keyed(item, "ic").canvas_tag(kstack_atoms::CANVAS_ICON_BASE + idx).w(13).h(13).flex_none(), "");
                let _ = draft.child(item, draft.keyed(item, "l").text_left().text_color(pal.fg_default).text_size(12).font_weight(if m.nav.active_view == idx { 600 } else { 400 }), vlbl);
            }
            vi += 2;
        }
    }
}

// Render headless via kgpui::Elements (used by TestDriver, Agent MCP headless sessions & unit tests)
fn render_headless(elements: kgpui::Elements&, tree: kgpui::Tree&, state: kgpui::State&,
                   viewport: kgpui::Rect, m: const dashboard_model::DashboardModel&,
                   log_list: kgpui::ListState&, log_heights: kgpui::Heights&) -> bool {
    return elements.render_elements(tree, state, viewport) { draft =>
        render_dashboard_tree(draft, m, log_list, log_heights, viewport);
    };
}
