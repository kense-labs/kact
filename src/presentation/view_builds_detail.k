// Presentation Layer: Full KStack Cross-Platform Build Center (6-Arch Matrix + TLA+ RAM Budget)
// and Build Task Detail View (Collapsible Vector DAG + Master-Detail Logs / Timeline / Artifacts / CLI).

namespace view_builds_detail;

import std;
import kgpui;
import src.domain.dashboard_nav_ctx;
import src.presentation.dashboard_model;
import src.presentation.kstack_atoms;

fn popcount6(mask: i32) -> i32 {
    var c: i32 = 0;
    for i in 6 {
        if ((mask >> (i as i32)) & 1) != 0 { c += 1; }
    }
    return c;
}

fn render_builds_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let sel_cnt = popcount6(m.build_arch_mask);
    let bwrap = draft.child(page, draft.keyed(page, "view.builds.wrap").flex_col().size_full().gap(10), "", "Cross-Platform Builds");

    // 1. Header + Preset Buttons + Primary CTA (exact builds.png)
    let bhdr = draft.child(bwrap, draft.keyed(bwrap, "b.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let bhl = draft.child(bhdr, draft.keyed(bhdr, "l").flex_col().gap(2), "");
    let btrow = draft.child(bhl, draft.keyed(bhl, "tr").flex_row().items_center().gap(9), "");
    let _ = draft.child(btrow, draft.keyed(btrow, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(btrow, draft.keyed(btrow, "t").text_left().text_color(pal.fg_default).text_size(17).line_height(22).font_weight(700), kstack_atoms::tr(en, "跨平台构建中心", "Cross-Platform Build Center"));
    let _ = draft.child(bhl, draft.keyed(bhl, "s").text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(16), kstack_atoms::tr(en, "在单台宿主机按 32 GiB 内存预算编排 6 架构跨平台矩阵构建与纯 K KVMM 原生验证", "6-arch cross-platform matrix under 32 GiB TLA+ memory budget guard"));

    let bhr = draft.child(bhdr, draft.keyed(bhdr, "r").flex_row().items_center().gap(6), "");
    let presets: const u8[:][5] = [
        kstack_atoms::tr(en, "全选 6 架构", "All 6"),
        "macOS",
        "Linux",
        "Windows",
        kstack_atoms::tr(en, "清空", "Clear"),
    ];
    for pi in 5 {
        let _ = draft.child(
            bhr,
            draft.keyed(bhr, "pr", pi).px(9).py(5).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border)
                .text_color(pal.fg_muted).text_size(11.5).line_height(15).on_click(dashboard_model::ACT_BUILD_PRESET_BASE + pi),
            presets[pi],
        );
    }
    let _ = draft.child(
        bhr,
        draft.keyed(bhr, "go").px(12).py(5).rounded(8).bg(pal.brand).text_color(pal.brand_fg)
            .text_size(12).line_height(16).font_weight(600).on_click(dashboard_model::ACT_BUILD_TRIGGER),
        str(kstack_atoms::tr(en, "启动构建 (", "Start Build ("), sel_cnt, "/6)")[..],
    );

    // 2. Build Configuration Card: 5-Col Form + 4 KStack Switches + TLA+ 32 GiB Meter + Amber Alert
    let cfg = draft.child(
        bwrap,
        draft.keyed(bwrap, "b.cfg").flex_col().w_full().p(12).gap(10).rounded(12)
            .bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(),
        "",
    );
    let frow = draft.child(cfg, draft.keyed(cfg, "frow").flex_row().w_full().gap(10), "");
    let proj_name = if m.projects.len > 0 { m.projects[0].col1[..] } else { "kstudio" };
    let mode_lbl = if m.build_mode_idx == 0 { "dev (开发快照)" } else if m.build_mode_idx == 1 { "candidate (候选构建)" } else { "release (正式发布)" };
    let conc_lbl = str(m.build_concurrency, if m.build_concurrency == 2 { " (推荐 / 32 GiB 平衡)" } else { " (自定义并发)" });
    kstack_atoms::render_form_field(draft, frow, "f0", kstack_atoms::tr(en, "项目", "Project"), proj_name, 0, pal);
    kstack_atoms::render_form_field(draft, frow, "f1", kstack_atoms::tr(en, "分支 / Tag / Commit", "Branch / Tag"), m.diff_branch[..], 0, pal);
    kstack_atoms::render_form_field(draft, frow, "f2", kstack_atoms::tr(en, "构建版本号", "Version"), "0.7.3-rc1", 0, pal);
    kstack_atoms::render_form_field(draft, frow, "f3", kstack_atoms::tr(en, "构建模式", "Build Mode"), mode_lbl, dashboard_model::ACT_BUILD_TOGGLE_BASE + 4, pal);
    kstack_atoms::render_form_field(draft, frow, "f4", kstack_atoms::tr(en, "最大并发度", "Concurrency"), conc_lbl[..], dashboard_model::ACT_BUILD_TOGGLE_BASE + 5, pal);

    let sw_row = draft.child(cfg, draft.keyed(cfg, "sws").flex_row().items_center().gap(18).w_full(), "");
    kstack_atoms::render_switch(draft, sw_row, "sw0", kstack_atoms::tr(en, "执行原生测试", "Run Native Tests"), m.build_run_tests, dashboard_model::ACT_BUILD_TOGGLE_BASE + 0, pal);
    kstack_atoms::render_switch(draft, sw_row, "sw1", kstack_atoms::tr(en, "代码签名与公证", "Sign & Notarize"), m.build_sign, dashboard_model::ACT_BUILD_TOGGLE_BASE + 1, pal);
    kstack_atoms::render_switch(draft, sw_row, "sw2", kstack_atoms::tr(en, "构建后自动入库发布", "Auto Stage Release"), m.build_auto_release, dashboard_model::ACT_BUILD_TOGGLE_BASE + 2, pal);
    kstack_atoms::render_switch(draft, sw_row, "sw3", kstack_atoms::tr(en, "Dry-Run 演练模式 (校验 DAG 与租约)", "Dry-Run (DAG & Leases)"), m.build_dry_run, dashboard_model::ACT_BUILD_TOGGLE_BASE + 3, pal);

    // TLA+ 32 GiB Segmented Memory Budget Bar (3 true proportional segments: Host + Guest + Reserve)
    let ram_g = m.ram_used_mb / 1024;
    let tot_g = if m.ram_total_mb > 0 { m.ram_total_mb / 1024 } else { 32 };
    let guest_g: i64 = (m.build_concurrency as i64) * 4;
    let res_g: i64 = 7;
    let mhdr = draft.child(cfg, draft.keyed(cfg, "mh").flex_row().items_center().justify_between().w_full(), "");
    let _ = draft.child(mhdr, draft.keyed(mhdr, "l").text_left().text_color(pal.fg_muted).text_size(11.5).line_height(15).font_weight(600), kstack_atoms::tr(en, "宿主机 32 GiB 内存预算 (TLA+ 形式化验证上限 13 GiB Guest)", "32 GiB Host Memory Budget (TLA+ Verified 13 GiB Guest Cap)"));
    let _ = draft.child(mhdr, draft.keyed(mhdr, "r").text_color(pal.fg_subtle).text_size(11).line_height(15), str("Host ", ram_g, "G + Guest ", guest_g, "G + Reserve ", res_g, "G / ", tot_g, "G")[..]);
    let mbar = draft.child(cfg, draft.keyed(cfg, "mbar").w_full().h(8).rounded(4).flex_row().gap(2).bg(pal.bg_raised).overflow_hidden(), "");
    let bar_px: i64 = 1120;
    let hw: f32 = if tot_g > 0 { (ram_g * bar_px) / tot_g } else { 490 };
    let gw: f32 = if tot_g > 0 { (guest_g * bar_px) / tot_g } else { 280 };
    let rw: f32 = if tot_g > 0 { (res_g * bar_px) / tot_g } else { 245 };
    let over_cap = ram_g + guest_g + res_g >= tot_g;
    let _ = draft.child(mbar, draft.keyed(mbar, "h").w(if hw > 640.0 { 640.0 } else { hw }).h_full().bg(kgpui::rgb(0x52525b)), "");
    let _ = draft.child(mbar, draft.keyed(mbar, "g").w(if gw > 380.0 { 380.0 } else { gw }).h_full().bg(if over_cap { pal.del_edge } else if ram_g + guest_g + res_g >= (tot_g * 8) / 10 { kgpui::rgb(0xf59e0b) } else { pal.add_edge }), "");
    let _ = draft.child(mbar, draft.keyed(mbar, "r").w(if rw > 260.0 { 260.0 } else { rw }).h_full().bg(kgpui::rgb(0xa1a1aa)), "");

    kstack_atoms::render_callout(
        draft, cfg, "warn", 1,
        kstack_atoms::tr(en, "内存护栏提示：当 Host + Guest 接近 32 GiB 时，调度器自动分波次串行化重型 KVMM 节点并等待缓冲释放。", "Memory Guard: When Host + Guest nears 32 GiB, heavy KVMM waves serialize automatically."),
        pal,
    );

    // 3. 2x3 Selectable 6-Arch Target Matrix (exact builds.png)
    let targets: const u8[:][6] = ["macOS ARM64 ", "macOS Intel ", "Linux ARM64 ", "Linux x64 ", "Windows ARM64 ", "Windows x64 "];
    let os_tags: const u8[:][6] = ["MAC", "MAC", "LIN", "LIN", "WIN", "WIN"];
    let engines: const u8[:][6] = ["Native ", "Cross ", "KVMM HVF ", "KVMM TSO ", "KVMM Win ", "KVMM Prism "];
    let descs: const u8[:][6] = [
        "Apple Silicon 原生 Metal 编译与签名",
        "macOS x86_64 交叉编译与通用产物",
        "KRun CRI / KVMM HVF 虚拟化原生编译打包",
        "KVMM HVF + Hardware TSO x86_64 交叉验证与打包",
        "PE/COFF ARM64 交叉工具链 + KVMM Win11 验证",
        "Windows x64 经 KVMM Win11 ARM64 Prism 原生验证",
    ];
    let pkgs: const u8[:][6] = ["DMG · ZIP ", "DMG · ZIP ", "AppImage · tar.gz ", "AppImage · tar.gz ", "EXE · ZIP ", "EXE · ZIP "];
    let etas: const u8[:][6] = ["~4m", "~5m", "~6m", "~8m", "~9m", "~14m"];

    for row_i in 2 {
        let mrow = draft.child(bwrap, draft.keyed(bwrap, "builds.row", row_i).flex_row().w_full().gap(10).flex_none(), "");
        for col_i in 3 {
            let ti = row_i * 3 + col_i;
            let checked = ((m.build_arch_mask >> (ti as i32)) & 1) != 0;
            let ready = ti < 3;
            let card = draft.child(
                mrow,
                draft.keyed(mrow, "target", ti).flex_1().flex_col().p(11).gap(7).rounded(11)
                    .bg(pal.bg_surface).border_1().border_color(if checked { pal.brand } else { pal.border })
                    .on_click(dashboard_model::ACT_BUILD_ARCH_BASE + ti),
                "",
                targets[ti],
            );
            let top = draft.child(card, draft.keyed(card, "top").flex_row().items_center().justify_between().w_full(), "");
            let tl = draft.child(top, draft.keyed(top, "tl").flex_row().items_center().gap(8), "");
            let _ = draft.child(tl, draft.keyed(tl, "ico").w(30).h(30).rounded(7).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(9.5).font_weight(700).flex_none(), os_tags[ti]);
            let tinfo = draft.child(tl, draft.keyed(tl, "ti").flex_col().gap(2), "");
            let th = draft.child(tinfo, draft.keyed(tinfo, "h").flex_row().items_center().gap(6), "");
            let _ = draft.child(th, draft.keyed(th, "arch").pr(6).text_left().text_color(pal.fg_default).text_size(12.5).line_height(16).font_weight(700), targets[ti]);
            let m_bg = if ready { pal.ok_bg } else if ti == 5 { pal.warn_bg } else { pal.bg_raised };
            let m_fg = if ready { pal.ok_fg } else if ti == 5 { pal.warn_fg } else { pal.fg_muted };
            let _ = draft.child(th, draft.keyed(th, "eng").px(6).py(1).rounded(7).bg(m_bg).text_color(m_fg).text_size(9.5).line_height(14).font_weight(600), engines[ti]);
            let _ = draft.child(tinfo, draft.keyed(tinfo, "ds").text_left().text_color(pal.fg_subtle).text_size(10.5).line_height(14), descs[ti]);
            let chk_box = draft.child(top, draft.keyed(top, "chk").w(18).h(18).rounded(5).flex_row().items_center().justify_center().bg(if checked { pal.brand } else { pal.bg_base }).border_1().border_color(if checked { pal.brand } else { pal.border }).flex_none(), "");
            if checked {
                let _ = draft.child(chk_box, draft.keyed(chk_box, "on").canvas_tag(kstack_atoms::CANVAS_CHECK).w(14).h(14), "");
            }

            let foot = draft.child(card, draft.keyed(card, "ft").flex_row().items_center().justify_between().w_full().pt(6).border_t_1().border_color(pal.border), "");
            let fl = draft.child(foot, draft.keyed(foot, "fl").flex_row().items_center().gap(8), "");
            let _ = draft.child(fl, draft.keyed(fl, "st").text_left().text_color(if ready { pal.ok_fg } else { pal.warn_fg }).text_size(10.5).line_height(14).font_weight(600), if ready { kstack_atoms::tr(en, "• 环境就绪", "• Ready") } else { kstack_atoms::tr(en, "• 未注册 VM", "• No VM") });
            let _ = draft.child(fl, draft.keyed(fl, "pk").pr(6).text_color(pal.fg_subtle).text_size(10).line_height(14), pkgs[ti]);
            let fr = draft.child(foot, draft.keyed(foot, "fr").flex_row().items_center().gap(6), "");
            let _ = draft.child(fr, draft.keyed(fr, "ok").px(7).py(1).rounded(8).bg(if ready { pal.ok_bg } else { pal.bg_raised }).text_color(if ready { pal.ok_fg } else { pal.fg_subtle }).text_size(9.5).line_height(13).font_weight(600), if ready { kstack_atoms::tr(en, "• 上次成功", "• Last OK") } else { kstack_atoms::tr(en, "• 待配置", "• Setup") });
            let _ = draft.child(fr, draft.keyed(fr, "eta").pr(4).text_color(pal.fg_subtle).text_size(10).line_height(14), etas[ti]);
        }
    }

    // 4. Bottom Build History Table Card (edge-to-edge columns: #, Project, Version, Matrix, Status, Mode)
    let hcard = draft.child(bwrap, draft.keyed(bwrap, "b.hist").flex_col().flex_1().w_full().p(12).gap(4).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
    let _ = draft.child(hcard, draft.keyed(hcard, "t").w_full().text_left().text_color(pal.fg_default).text_size(13.5).line_height(18).font_weight(700), kstack_atoms::tr(en, "构建任务历史", "Build Run History"));
    let th = draft.child(hcard, draft.keyed(hcard, "th").w_full().h(26).px(8).gap(12).flex_row().items_center().border_b_1().border_color(pal.border).flex_none(), "");
    let _ = draft.child(th, draft.keyed(th, "h0").w(48).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), "#");
    let _ = draft.child(th, draft.keyed(th, "h1").w(160).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), kstack_atoms::tr(en, "项目", "Project"));
    let _ = draft.child(th, draft.keyed(th, "h2").w(140).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), kstack_atoms::tr(en, "版本 / 引用", "Version"));
    let _ = draft.child(th, draft.keyed(th, "h3").flex_1().text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600), kstack_atoms::tr(en, "架构矩阵", "Target Matrix"));
    let _ = draft.child(th, draft.keyed(th, "h4").w(110).text_left().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), kstack_atoms::tr(en, "状态", "Status"));
    let _ = draft.child(th, draft.keyed(th, "h5").w(140).text_right().text_color(pal.fg_subtle).text_size(11).font_weight(600).flex_none(), kstack_atoms::tr(en, "模式与操作", "Mode"));

    let lim = if m.builds.len > 6 { 6 } else { m.builds.len };
    for bi in lim {
        let r = m.builds[bi];
        let is_err = r.status[..] == "error" || r.status[..] == "failed";
        let brow = draft.child(hcard, draft.keyed(hcard, "r", bi).w_full().h(31).px(8).gap(12).flex_row().items_center().border_b_1().border_color(pal.border).flex_none().on_click(dashboard_model::ACT_BUILD_RUN_BASE + bi), "");
        let _ = draft.child(brow, draft.keyed(brow, "c0").w(48).text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(16).flex_none(), str("#", if r.id > 0 { r.id } else { bi + 1 })[..]);
        let _ = draft.child(brow, draft.keyed(brow, "c1").w(160).text_left().text_color(pal.fg_default).text_size(12).line_height(16).font_weight(600).flex_none(), kstack_atoms::safe_utf8_clip(r.col1[..], 20));
        let _ = draft.child(brow, draft.keyed(brow, "c2").w(140).text_left().text_color(pal.fg_muted).text_size(11.5).line_height(16).flex_none(), kstack_atoms::safe_utf8_clip(r.col2[..], 18));
        var tbuf: u8[>..] = [];
        kstack_atoms::ellipsis_clip(r.col3[..], 46, tbuf);
        let _ = draft.child(brow, draft.keyed(brow, "c3").flex_1().text_left().text_color(pal.fg_muted).text_size(11.5).line_height(16), tbuf[..]);
        let st_wrap = draft.child(brow, draft.keyed(brow, "c4w").w(110).flex_row().items_center().flex_none(), "");
        let _ = draft.child(st_wrap, draft.keyed(st_wrap, "st").px(8).py(1).rounded(9).bg(if is_err { pal.err_bg } else { pal.ok_bg }).text_color(if is_err { pal.err_fg } else { pal.ok_fg }).text_size(10.5).line_height(14).font_weight(600), if is_err { kstack_atoms::tr(en, "• 失败", "• Failed") } else { kstack_atoms::tr(en, "• 成功", "• Succeeded") });
        let mode_str = if find(r.col4[..], "signed") >= 0 { kstack_atoms::tr(en, "签名构建 · 详情 >", "signed · Detail >") } else { kstack_atoms::tr(en, "候选构建 · 详情 >", "candidate · Detail >") };
        let _ = draft.child(brow, draft.keyed(brow, "c5").w(140).text_right().text_color(pal.fg_subtle).text_size(11).line_height(15).flex_none(), mode_str);
    }
}

// Vector Cross-Platform Build & Verify DAG Canvas (exact build-detail.png dotted grid + Bezier edges)
fn paint_build_dag_canvas(scene: kgpui::Scene&, mask: kgpui::Rect, box: kgpui::Rect, dark: bool, pal: kstack_atoms::Palette) {
    if box.w <= 40.0 || box.h <= 40.0 { return; }
    kstack_atoms::paint_dotted_grid(scene, mask, box, dark);

    // Stage 1 nodes on left (x + 28), Stage 2 node on right (x + 360)
    let x1 = box.x + 26.0;
    let x2 = box.x + 360.0;
    let w_card: f32 = 250.0;
    let h_card: f32 = 54.0;
    let y1a = box.y + 34.0;
    let y1b = box.y + 104.0;
    let y2a = box.y + 68.0;

    // Curved directional Bezier edge from cross-linux-x64 -> package-linux-x64 & build-darwin-arm64 -> package
    let edge_ink = if dark { kgpui::rgb(0x71717a).ink } else { kgpui::rgb(0x94a3b8).ink };
    kstack_atoms::paint_bezier_arrow(scene, mask, box, x1 + w_card, y1a + h_card / 2.0, x2 - 2.0, y2a + h_card / 2.0 - 8.0, edge_ink);
    kstack_atoms::paint_bezier_arrow(scene, mask, box, x1 + w_card, y1b + h_card / 2.0, x2 - 2.0, y2a + h_card / 2.0 + 8.0, pal.add_edge.ink);

    // Node cards (background + hairline border + green status dot)
    let rects: kgpui::Rect[3] = [
        kgpui::Rect { x1, y1a, w_card, h_card },
        kgpui::Rect { x1, y1b, w_card, h_card },
        kgpui::Rect { x2, y2a, w_card, h_card },
    ];
    for i in 3 {
        let rr = rects[i];
        scene.draw(mask, rr, pal.bg_surface.ink, kgpui::Paint.Fill { 10.0 });
        scene.draw(mask, rr, pal.border.ink, kgpui::Paint.Stroke { 10.0, 1.0 });
        scene.draw(mask, kgpui::Rect { rr.x + 12.0, rr.y + 15.0, 7.0, 7.0 }, pal.add_edge.ink, kgpui::Paint.Fill { 3.5 });
    }
}

fn render_detail_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let wrap = draft.child(page, draft.keyed(page, "view.detail").flex_col().size_full().gap(12), "", "Build Detail");

    let run_idx = if m.detail_selected_run >= 0 && m.detail_selected_run < (m.builds.len as! i32) { m.detail_selected_run } else { 0 };
    let run_name = if m.builds.len > 0 { m.builds[run_idx].col1[..] } else { "kact-core" };
    let run_ver = if m.builds.len > 0 { m.builds[run_idx].col2[..] } else { "0.8.0" };
    let run_ok = m.builds.len == 0 || (m.builds[run_idx].status[..] != "error" && m.builds[run_idx].status[..] != "failed");

    // 1. Detail Header Row (exact build-detail.png)
    let hdr = draft.child(wrap, draft.keyed(wrap, "dt.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let hl = draft.child(hdr, draft.keyed(hdr, "l").flex_col().gap(3), "");
    let htop = draft.child(hl, draft.keyed(hl, "t").flex_row().items_center().gap(9), "");
    let _ = draft.child(htop, draft.keyed(htop, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(htop, draft.keyed(htop, "nm").text_left().text_color(pal.fg_default).text_size(18).line_height(22).font_weight(700), str(run_name, " #", run_idx + 1)[..]);
    let _ = draft.child(htop, draft.keyed(htop, "st").px(9).py(2).rounded(10).bg(if run_ok { pal.ok_bg } else { pal.err_bg }).border_1().border_color(pal.border).text_color(if run_ok { pal.ok_fg } else { pal.err_fg }).text_size(11).line_height(15).font_weight(600), if run_ok { kstack_atoms::tr(en, "• 成功", "• Succeeded") } else { kstack_atoms::tr(en, "• 失败", "• Failed") });
    let _ = draft.child(hl, draft.keyed(hl, "sub").text_left().text_color(pal.fg_subtle).text_size(12).line_height(16), str(run_ver, " · HEAD · candidate · 耗时 486ms · 并发 ", m.build_concurrency)[..]);

    let _ = draft.child(hdr, draft.keyed(hdr, "back").px(11).py(6).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).line_height(16).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_BUILDS), kstack_atoms::tr(en, "< 返回列表", "< Back to Builds"));

    // 2. Collapsible Cross-Platform Build & Verify DAG Card
    let dag_card = draft.child(wrap, draft.keyed(wrap, "dt.dag").flex_col().w_full().p(14).gap(8).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(), "");
    let dhdr = draft.child(dag_card, draft.keyed(dag_card, "h").flex_row().items_center().justify_between().w_full(), "");
    let dhl = draft.child(dhdr, draft.keyed(dhdr, "l").flex_col().gap(2), "");
    let _ = draft.child(dhl, draft.keyed(dhl, "t").text_left().text_color(pal.fg_default).text_size(14).line_height(19).font_weight(700), kstack_atoms::tr(en, "跨平台编译与原生验证 DAG", "Cross-Platform Build & Verify DAG"));
    let _ = draft.child(dhl, draft.keyed(dhl, "s").text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(15), kstack_atoms::tr(en, "展示交叉编译阶段与目标架构 KVMM 原生打包验证的依赖链路 · 点击节点筛选日志", "Shows cross-compile stages -> native KVMM package verification · Click node to filter logs"));
    let _ = draft.child(dhdr, draft.keyed(dhdr, "col").px(10).py(4).rounded(7).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11.5).line_height(15).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 0), if m.detail_dag_collapsed { kstack_atoms::tr(en, "+ 展开 DAG", "+ Expand DAG") } else { kstack_atoms::tr(en, "- 折叠 DAG", "- Collapse DAG") });

    if !m.detail_dag_collapsed {
        let dbox = draft.child(dag_card, draft.keyed(dag_card, "box").w_full().h(178).rounded(10).bg(pal.bg_base).border_1().border_color(pal.border).overflow_hidden(), "");
        let _ = draft.child(dbox, draft.keyed(dbox, "cv").canvas_tag(kstack_atoms::CANVAS_BUILD_DAG).size_full(), "", "Build Verify DAG");
        // Overlay crisp text labels matching the painted vector cards
        let ov = draft.child(dbox, draft.keyed(dbox, "ov").absolute().left(0).top(0).size_full().flex_row().px(26).pt(10).gap(84), "");
        let s1 = draft.child(ov, draft.keyed(ov, "s1").flex_col().w(250).gap(16), "");
        let _ = draft.child(s1, draft.keyed(s1, "h").text_left().text_color(pal.fg_subtle).text_size(10.5).font_weight(600), kstack_atoms::tr(en, "阶段 1 · 原生 / 交叉编译", "Stage 1 · Native / Cross Compile"));
        let n1a = draft.child(s1, draft.keyed(s1, "n1").w(250).h(54).pl(26).pr(10).py(8).flex_col().gap(4).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 10), "");
        let n1ah = draft.child(n1a, draft.keyed(n1a, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(n1ah, draft.keyed(n1ah, "t").text_left().text_color(pal.fg_default).text_size(12).font_weight(600), "build-darwin-arm64");
        let _ = draft.child(n1ah, draft.keyed(n1ah, "s").px(7).py(1).rounded(8).bg(pal.ok_bg).border_1().border_color(pal.border).text_color(pal.ok_fg).text_size(10).font_weight(600), kstack_atoms::tr(en, "• 成功", "• OK"));
        let _ = draft.child(n1a, draft.keyed(n1a, "m").text_left().text_color(pal.fg_subtle).text_size(10.5), "macos-local · darwin-arm64 · 29ms");

        let n1b = draft.child(s1, draft.keyed(s1, "n2").w(250).h(54).pl(26).pr(10).py(8).flex_col().gap(4).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 11), "");
        let n1bh = draft.child(n1b, draft.keyed(n1b, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(n1bh, draft.keyed(n1bh, "t").text_left().text_color(pal.fg_default).text_size(12).font_weight(600), "cross-linux-x64");
        let _ = draft.child(n1bh, draft.keyed(n1bh, "s").px(7).py(1).rounded(8).bg(pal.ok_bg).border_1().border_color(pal.border).text_color(pal.ok_fg).text_size(10).font_weight(600), kstack_atoms::tr(en, "• 成功", "• OK"));
        let _ = draft.child(n1b, draft.keyed(n1b, "m").text_left().text_color(pal.fg_subtle).text_size(10.5), "krun-arm64 · linux-x64 · 27ms");

        let s2 = draft.child(ov, draft.keyed(ov, "s2").flex_col().w(250).gap(50), "");
        let _ = draft.child(s2, draft.keyed(s2, "h").text_left().text_color(pal.fg_subtle).text_size(10.5).font_weight(600), kstack_atoms::tr(en, "阶段 2 · 目标架构打包验证", "Stage 2 · Target Package Verify"));
        let n2a = draft.child(s2, draft.keyed(s2, "n3").w(250).h(54).pl(26).pr(10).py(8).flex_col().gap(4).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 12), "");
        let n2ah = draft.child(n2a, draft.keyed(n2a, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(n2ah, draft.keyed(n2ah, "t").text_left().text_color(pal.fg_default).text_size(12).font_weight(600), "package-linux-x64");
        let _ = draft.child(n2ah, draft.keyed(n2ah, "s").px(7).py(1).rounded(8).bg(pal.ok_bg).border_1().border_color(pal.border).text_color(pal.ok_fg).text_size(10).font_weight(600), kstack_atoms::tr(en, "• 成功", "• OK"));
        let _ = draft.child(n2a, draft.keyed(n2a, "m").text_left().text_color(pal.fg_subtle).text_size(10.5), "krun-amd64 · linux-x64 · 38ms");
    }

    // 3. Split Master-Detail Job Nodes + 4-Tab Real-Time Logs / Timeline / Artifacts / CLI
    let split = draft.child(wrap, draft.keyed(wrap, "dt.split").flex_row().flex_1().w_full().gap(12).overflow_hidden(), "");

    // Left: Job Node Filter List (cleanly bounded to 6 visible cards + overflow footer, consistent stage/duration badges)
    let jpane = draft.child(split, draft.keyed(split, "dt.jobs").flex_col().w(276).h_full().p(12).gap(6).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none().overflow_hidden(), "");
    let jcnt = if m.detail_jobs.len > 0 { m.detail_jobs.len as! i32 } else { 3 };
    let _ = draft.child(jpane, draft.keyed(jpane, "h").w_full().text_left().text_color(pal.fg_default).text_size(13).line_height(18).font_weight(700), str(kstack_atoms::tr(en, "任务节点 (", "Job Nodes ("), jcnt, ")")[..]);
    let all_on = m.detail_selected_job < 0;
    let _ = draft.child(jpane, draft.keyed(jpane, "all").w_full().h(32).px(10).rounded(8).flex_row().items_center().bg(if all_on { pal.bg_active } else { pal.bg_base }).border_1().border_color(pal.border).text_left().text_color(pal.fg_default).text_size(12).font_weight(if all_on { 600 } else { 400 }).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 9), kstack_atoms::tr(en, "全部节点日志 (6)", "All Node Logs (6)"));

    let def_names: const u8[:][3] = ["build-darwin-arm64", "cross-linux-x64", "package-linux-x64"];
    let def_subs: const u8[:][3] = ["S0 · macos-local", "S0 · krun-arm64", "S1 · krun-amd64"];
    let def_ms: const u8[:][3] = ["29ms", "27ms", "38ms"];
    let show_n = if m.detail_jobs.len > 0 { if m.detail_jobs.len > 6 { 6 } else { m.detail_jobs.len } } else { 3 };
    for ji in show_n {
        let on = m.detail_selected_job == (ji as! i32);
        let jname = if m.detail_jobs.len > 0 { m.detail_jobs[ji].col1[..] } else { def_names[ji] };
        let stg_tag = if ji % 3 == 2 { "S1" } else { "S0" };
        let runner_s = if m.detail_jobs.len > 0 && m.detail_jobs[ji].col3.len > 0 { m.detail_jobs[ji].col3[..] } else { "macos-local" };
        let jsub = if m.detail_jobs.len > 0 { str(stg_tag, " · ", runner_s) } else { str(def_subs[ji]) };
        let jms = def_ms[ji % 3];
        let jerr = m.detail_jobs.len > 0 && (m.detail_jobs[ji].status[..] == "error" || m.detail_jobs[ji].status[..] == "failed");
        let jrow = draft.child(jpane, draft.keyed(jpane, "j", ji).w_full().px(10).py(6).rounded(8).flex_row().items_center().justify_between().bg(if on { pal.bg_active } else { pal.bg_surface }).border_1().border_color(if on { pal.brand } else { pal.border }).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 10 + ji), "");
        let jl = draft.child(jrow, draft.keyed(jrow, "l").flex_col().gap(2).flex_1().overflow_hidden(), "");
        let jtop = draft.child(jl, draft.keyed(jl, "t").flex_row().items_center().gap(6), "");
        let _ = draft.child(jtop, draft.keyed(jtop, "d").w(6).h(6).rounded(3).bg(if jerr { pal.del_edge } else { pal.add_edge }).flex_none(), "");
        var jnbuf: u8[>..] = [];
        kstack_atoms::ellipsis_clip(jname, 20, jnbuf);
        let _ = draft.child(jtop, draft.keyed(jtop, "n").pr(4).text_left().text_color(pal.fg_default).text_size(11.5).font_weight(600), jnbuf[..]);
        var jsbuf: u8[>..] = [];
        kstack_atoms::ellipsis_clip(jsub[..], 24, jsbuf);
        let _ = draft.child(jl, draft.keyed(jl, "s").pr(4).text_left().text_color(pal.fg_subtle).text_size(10.5), jsbuf[..]);
        let _ = draft.child(jrow, draft.keyed(jrow, "ms").px(8).py(2).rounded(6).bg(pal.bg_raised).text_color(pal.fg_muted).text_size(10).flex_none(), jms);
    }
    if m.detail_jobs.len > 6 {
        let _ = draft.child(jpane, draft.keyed(jpane, "more").w_full().pt(2).text_center().text_color(pal.fg_subtle).text_size(10.5), str("+ ", m.detail_jobs.len - 6, kstack_atoms::tr(en, " 个架构子任务已归档", " more arch jobs"))[..]);
    }

    // Right: 4-Tab Panel (Logs | Timeline | Artifacts | CLI)
    let lpane = draft.child(split, draft.keyed(split, "dt.logs").flex_col().flex_1().h_full().p(12).gap(8).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
    let ltabs = draft.child(lpane, draft.keyed(lpane, "tabs").flex_row().items_center().justify_between().w_full().pb(8).border_b_1().border_color(pal.border).flex_none(), "");
    let tl = draft.child(ltabs, draft.keyed(ltabs, "l").flex_row().items_center().gap(6), "");
    let art_lbl = str(kstack_atoms::tr(en, "产物 (", "Artifacts ("), m.artifacts.len, ")");
    let dtnames: const u8[:][4] = [
        kstack_atoms::tr(en, "实时日志", "Live Logs"),
        kstack_atoms::tr(en, "时间线与资源", "Timeline"),
        art_lbl[..],
        kstack_atoms::tr(en, "等效 CLI ", "Equivalent CLI "),
    ];
    for ti in 4 {
        let on = m.detail_tab == (ti as i32);
        let _ = draft.child(tl, draft.keyed(tl, "t", ti).pl(10).pr(14).py(4).rounded(7).bg(if on { pal.bg_active } else { pal.bg_surface }).text_color(if on { pal.fg_default } else { pal.fg_subtle }).text_size(12).line_height(16).font_weight(if on { 600 } else { 400 }).flex_none().on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 1 + ti), dtnames[ti]);
    }
    let _ = draft.child(ltabs, draft.keyed(ltabs, "cnt").text_color(pal.fg_subtle).text_size(11.5), str(jcnt, kstack_atoms::tr(en, " 节点 · 6/6 行", " jobs · 6/6 lines"))[..]);

    // Log Toolbar (Search, Only Errors, Next Error, Copy, Switches)
    let lbar = draft.child(lpane, draft.keyed(lpane, "lbar").flex_row().items_center().justify_between().w_full().gap(6).flex_none(), "");
    let lbl = draft.child(lbar, draft.keyed(lbar, "l").flex_row().items_center().gap(6), "");
    let _ = draft.child(lbl, draft.keyed(lbl, "srch").w(164).h(28).px(9).rounded(7).flex_row().items_center().bg(pal.bg_base).border_1().border_color(pal.border).text_left().text_color(pal.fg_subtle).text_size(11.5), kstack_atoms::tr(en, "搜索日志关键字...", "Filter log text..."));
    let _ = draft.child(lbl, draft.keyed(lbl, "err").px(8).py(4).rounded(7).bg(if m.detail_only_errors { pal.err_bg } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if m.detail_only_errors { pal.err_fg } else { pal.fg_muted }).text_size(11).on_click(dashboard_model::ACT_DETAIL_OPT_BASE + 5), kstack_atoms::tr(en, "仅错误 (0)", "Errors (0)"));
    let _ = draft.child(lbl, draft.keyed(lbl, "nerr").px(8).py(4).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11).on_click(dashboard_model::ACT_DETAIL_NEXT_ERR), kstack_atoms::tr(en, "下个错误", "Next Err"));
    let _ = draft.child(lbl, draft.keyed(lbl, "cpy").px(8).py(4).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11).on_click(dashboard_model::ACT_DETAIL_COPY_CLI), kstack_atoms::tr(en, "复制", "Copy"));
    let lbr = draft.child(lbar, draft.keyed(lbar, "r").flex_row().items_center().gap(9), "");
    kstack_atoms::render_switch(draft, lbr, "sw_t", kstack_atoms::tr(en, "时间", "Time"), m.detail_show_time, dashboard_model::ACT_DETAIL_OPT_BASE + 6, pal);
    kstack_atoms::render_switch(draft, lbr, "sw_w", kstack_atoms::tr(en, "换行", "Wrap"), m.detail_wrap, dashboard_model::ACT_DETAIL_OPT_BASE + 7, pal);
    kstack_atoms::render_switch(draft, lbr, "sw_f", kstack_atoms::tr(en, "跟随", "Follow"), m.detail_follow, dashboard_model::ACT_DETAIL_OPT_BASE + 8, pal);

    let lbody = draft.child(lpane, draft.keyed(lpane, "body").flex_col().flex_1().w_full().p(12).gap(6).rounded(9).bg(pal.bg_base).border_1().border_color(pal.border).overflow_hidden(), "");
    if m.detail_tab == 1 {
        // Gantt Timeline & Resource Peak Telemetry
        let _ = draft.child(lbody, draft.keyed(lbody, "tl.h").w_full().text_left().text_color(pal.fg_default).text_size(12).font_weight(600), kstack_atoms::tr(en, "阶段甘特时间线 · 峰值内存 Host 14G + Guest 8G (<= 32G 护栏)", "Stage Gantt Timeline · Peak RAM Host 14G + Guest 8G (<= 32G Guard)"));
        let tl_names: const u8[:][3] = ["build-darwin-arm64 (29ms)", "cross-linux-x64 (27ms)", "package-linux-x64 (38ms)"];
        let tl_off: f32[3] = [0.0, 12.0, 210.0];
        let tl_w: f32[3] = [195.0, 185.0, 240.0];
        for ti in 3 {
            let trow = draft.child(lbody, draft.keyed(lbody, "tlr", ti).w_full().h(30).flex_row().items_center().gap(10), "");
            let _ = draft.child(trow, draft.keyed(trow, "n").w(190).text_left().text_color(pal.fg_muted).text_size(11.5).flex_none(), tl_names[ti]);
            let track = draft.child(trow, draft.keyed(trow, "tr").flex_1().h(14).rounded(4).bg(pal.bg_raised).flex_row().items_center().overflow_hidden(), "");
            if tl_off[ti] > 0.0 { let _ = draft.child(track, draft.keyed(track, "sp").w(tl_off[ti]).h_full(), ""); }
            let _ = draft.child(track, draft.keyed(track, "bar").w(tl_w[ti]).h_full().rounded(4).bg(if ti == 2 { pal.mod_edge } else { pal.add_edge }), "");
        }
    } else if m.detail_tab == 2 {
        if m.artifacts.len == 0 {
            let _ = draft.child(lbody, draft.keyed(lbody, "art.e").w_full().text_left().text_color(pal.fg_subtle).text_size(12), kstack_atoms::tr(en, "该次构建为 Dry-Run / 验证模式，未生成磁盘安装包。切换至 Release 模式构建后自动归档 SHA-256 产物。", "Dry-Run / verification run produced no installer archive. Run in Release mode to archive SHA-256 artifacts."));
        } else {
            let alim = if m.artifacts.len > 6 { 6 } else { m.artifacts.len };
            for ai in alim {
                let a = m.artifacts[ai];
                let arow = draft.child(lbody, draft.keyed(lbody, "ar", ai).w_full().h(28).px(8).rounded(6).flex_row().items_center().justify_between().bg(pal.bg_surface).border_1().border_color(pal.border), "");
                let _ = draft.child(arow, draft.keyed(arow, "n").text_left().text_color(pal.fg_default).text_size(11.5).font_weight(600), a.col1[..]);
                let _ = draft.child(arow, draft.keyed(arow, "d").text_color(pal.fg_subtle).text_size(11), a.col4[..]);
            }
        }
    } else if m.detail_tab == 3 {
        let _ = draft.child(lbody, draft.keyed(lbody, "cli0").w_full().text_left().text_color(pal.fg_default).text_size(12).line_height(18), str("kact build --project ", run_name, " --version ", run_ver, " --targets all --concurrency ", m.build_concurrency)[..]);
        let _ = draft.child(lbody, draft.keyed(lbody, "cli1").w_full().text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(18), "kact check --json && make verify-native");
    } else {
        let lrows: const u8[:][6] = [
            "17:28:11  [scheduler]          dispatched wave #1 (concurrency=2, guest_ram=8G <= 13G TLA+ cap)",
            "17:28:11  [build-darwin-arm64] k build --locked kact.k -O2 -> native darwin/arm64 (29ms)",
            "17:28:11  [cross-linux-x64]    krun cri exec --arch amd64 -- k build --locked (27ms)",
            "17:28:12  [package-linux-x64]  verified SHA-256 & tar.gz manifest inside KRun container (38ms)",
            "17:28:12  [verify-native]      k verify --solver builtin --stats -> 175/175 SMT-Verified",
            "17:28:12  [scheduler]          run finished: all wave jobs succeeded in 486ms (0 orphan processes)",
        ];
        if m.detail_only_errors {
            let _ = draft.child(lbody, draft.keyed(lbody, "noerr").w_full().text_left().text_color(pal.ok_fg).text_size(12), kstack_atoms::tr(en, "• 0 条错误日志 — 所有编译与验证步骤均成功通过", "• 0 error log lines — all compile & verify steps succeeded"));
        } else {
            for li in 6 {
                if m.detail_selected_job == 0 && li != 1 && li != 5 { continue; }
                if m.detail_selected_job == 1 && li != 2 && li != 5 { continue; }
                if m.detail_selected_job == 2 && li != 3 && li != 5 { continue; }
                let lfg = if li == 4 || li == 5 { pal.ok_fg } else { pal.fg_muted };
                let ltxt = if m.detail_show_time { lrows[li] } else { lrows[li][10..] };
                let _ = draft.child(lbody, draft.keyed(lbody, "lr", li).w_full().text_left().text_color(lfg).text_size(11.5).line_height(18), ltxt);
            }
        }
    }
}
