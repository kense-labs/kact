// Presentation Layer: Full KStack Views for Pure-K KVMM MicroVMs (vms.png), 3-Stage Releases Gate (releases.png),
// Projects, Workflows, Runners, Environments, Artifacts, Cache, and Settings.

namespace view_infra_delivery;

import std;
import kgpui;
import kboot_ddd;
import src.domain.dashboard_nav_ctx;
import src.presentation.dashboard_model;
import src.presentation.kstack_atoms;

fn render_vms_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let wrap = draft.child(page, draft.keyed(page, "view.vms").flex_col().size_full().gap(12), "", "KVMM / KRun Virtual Machines");

    // 1. Header + Card/List Switch + 7 KStack Action Buttons (exact vms.png)
    let hdr = draft.child(wrap, draft.keyed(wrap, "vm.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let hl = draft.child(hdr, draft.keyed(hdr, "l").flex_col().gap(3), "");
    let trow = draft.child(hl, draft.keyed(hl, "tr").flex_row().items_center().gap(9), "");
    let _ = draft.child(trow, draft.keyed(trow, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(trow, draft.keyed(trow, "t").text_left().text_color(pal.fg_default).text_size(17.5).line_height(22).font_weight(700), kstack_atoms::tr(en, "KVMM / KRun 虚拟机管理", "KVMM / KRun Virtual Machines"));
    let _ = draft.child(hl, draft.keyed(hl, "s").text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(16), kstack_atoms::tr(en, "纯 K 零 QEMU 架构 (KVMM MicroVM + Knix 零虚拟化) · .kact/vms.kcl 蓝图 · APFS CoW & KVMS v2 热快照", "Pure-K Zero-QEMU (KVMM MicroVM + Knix Zero-HV) · .kact/vms.kcl IaC · APFS CoW & KVMS v2 Live Snapshots"));

    let acts = draft.child(hdr, draft.keyed(hdr, "r").flex_row().items_center().gap(6), "");
    let seg = draft.child(acts, draft.keyed(acts, "seg").flex_row().p(2).gap(2).rounded(8).bg(pal.bg_raised).border_1().border_color(pal.border), "");
    let _ = draft.child(seg, draft.keyed(seg, "c").px(8).py(3).rounded(6).bg(if m.vm_view_cards { pal.bg_surface } else { pal.bg_raised }).text_color(if m.vm_view_cards { pal.fg_default } else { pal.fg_subtle }).text_size(11.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 0), kstack_atoms::tr(en, "卡片", "Cards"));
    let _ = draft.child(seg, draft.keyed(seg, "l").px(8).py(3).rounded(6).bg(if !m.vm_view_cards { pal.bg_surface } else { pal.bg_raised }).text_color(if !m.vm_view_cards { pal.fg_default } else { pal.fg_subtle }).text_size(11.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 1), kstack_atoms::tr(en, "列表", "List"));
    let _ = draft.child(acts, draft.keyed(acts, "new").px(10).py(5).rounded(8).bg(pal.brand).text_color(pal.brand_fg).text_size(11.5).font_weight(600).on_click(dashboard_model::ACT_VM_OPT_BASE + 6), kstack_atoms::tr(en, "+ 创建虚拟机", "+ Create VM"));
    let _ = draft.child(acts, draft.keyed(acts, "win").px(9).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 7), kstack_atoms::tr(en, "Windows 向导", "Win Wizard"));
    let _ = draft.child(acts, draft.keyed(acts, "pe").px(9).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 8), kstack_atoms::tr(en, "Win PE 预检", "PE Check"));
    let _ = draft.child(acts, draft.keyed(acts, "gc").px(9).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 9), kstack_atoms::tr(en, "模板 GC", "Template GC"));
    let _ = draft.child(acts, draft.keyed(acts, "reap").px(9).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 5), kstack_atoms::tr(en, "回收空闲", "Reap Idle"));
    let _ = draft.child(acts, draft.keyed(acts, "stop").px(10).py(5).rounded(8).bg(pal.del_edge).text_color(kgpui::rgb(0xffffff).ink).text_size(11.5).font_weight(600).on_click(dashboard_model::ACT_VM_OPT_BASE + 4), kstack_atoms::tr(en, "停止全部", "Stop All"));

    // 2. Underlined Sub-Tabs: 运行实例 / Git 代码化蓝图 (crisp active bottom underline)
    let tabs = draft.child(wrap, draft.keyed(wrap, "vm.tabs").flex_row().items_center().gap(20).w_full().border_b_1().border_color(pal.border).flex_none(), "");
    let t0_el = if m.vm_subtab == 0 {
        draft.keyed(tabs, "t0").pr(8).pb(8).border_b_2().border_color(pal.brand).text_color(pal.fg_default).text_size(13).font_weight(700).on_click(dashboard_model::ACT_VM_OPT_BASE + 2)
    } else {
        draft.keyed(tabs, "t0").pr(8).pb(8).text_color(pal.fg_subtle).text_size(13).font_weight(500).on_click(dashboard_model::ACT_VM_OPT_BASE + 2)
    };
    let t1_el = if m.vm_subtab == 1 {
        draft.keyed(tabs, "t1").pr(10).pb(8).border_b_2().border_color(pal.brand).text_color(pal.fg_default).text_size(13).font_weight(700).on_click(dashboard_model::ACT_VM_OPT_BASE + 3)
    } else {
        draft.keyed(tabs, "t1").pr(10).pb(8).text_color(pal.fg_subtle).text_size(13).font_weight(500).on_click(dashboard_model::ACT_VM_OPT_BASE + 3)
    };
    let _ = draft.child(tabs, t0_el, str(kstack_atoms::tr(en, "运行实例 (", "Running Instances ("), m.vms.len, ")")[..]);
    let _ = draft.child(tabs, t1_el, kstack_atoms::tr(en, "Git 代码化蓝图 (.kact/vms.kcl)", "Git IaC Blueprints (.kact/vms.kcl)"));

    // 3. Green External NVMe Safe-to-Eject Banner (exact vms.png)
    let safe_msg = if m.vm_active == 0 {
        kstack_atoms::tr(en, "外置 NVMe 存储处于安全可弹出状态 (无活跃 KVMM / VM 进程持有磁盘句柄)", "External NVMe storage is safe to eject (0 active KVMM / VM disk handles)")
    } else {
        kstack_atoms::tr(en, "外置 NVMe 存储活跃使用中 (请先点击「停止全部」再弹出磁盘)", "External NVMe in active use (click Stop All before ejecting)")
    };
    kstack_atoms::render_callout(draft, wrap, "nvme", if m.vm_active == 0 { 0 } else { 1 }, safe_msg, pal);

    // 4. VM Instances: True 2-Column KStack Card Grid (Cards mode) OR Compact Table (List mode)
    let body = draft.child(wrap, draft.keyed(wrap, "vm.body").flex_col().flex_1().w_full().gap(10).overflow_hidden(), "");
    if m.vms.len == 0 || m.vm_subtab == 1 {
        let ob = draft.child(body, draft.keyed(body, "ob").flex_col().flex_1().w_full().p(32).gap(12).items_center().justify_center().rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
        let _ = draft.child(ob, draft.keyed(ob, "t").text_color(pal.fg_default).text_size(15.5).line_height(22).font_weight(700), if m.vm_subtab == 1 { kstack_atoms::tr(en, "Git 代码化虚拟机蓝图 (.kact/vms.kcl)", "Git IaC VM Blueprints (.kact/vms.kcl)") } else { kstack_atoms::tr(en, "尚未注册任何 KVMM / KRun 虚拟机", "No KVMM / KRun Virtual Machines Registered") });
        let _ = draft.child(ob, draft.keyed(ob, "d").text_color(pal.fg_subtle).text_size(12.5).line_height(18), kstack_atoms::tr(en, "支持从 /Volumes/GXF-Q-8T/kact-vms 一键导入已有镜像，或通过 9 步向导创建 Linux / Windows 构建机。", "Import existing disks from /Volumes/GXF-Q-8T/kact-vms or launch the 9-step Linux/Windows wizard."));
        let btns = draft.child(ob, draft.keyed(ob, "bs").flex_row().items_center().gap(10).pt(6), "");
        let _ = draft.child(btns, draft.keyed(btns, "b0").px(14).py(7).rounded(9).bg(pal.brand).text_color(pal.brand_fg).text_size(12.5).font_weight(600).on_click(dashboard_model::ACT_VM_REFRESH), kstack_atoms::tr(en, "导入已有虚拟机", "Import Existing VMs"));
        let _ = draft.child(btns, draft.keyed(btns, "b1").px(14).py(7).rounded(9).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12.5).on_click(dashboard_model::ACT_VM_OPT_BASE + 7), kstack_atoms::tr(en, "启动 9 步向导", "Launch 9-Step Wizard"));
    } else if m.vm_view_cards {
        let lim = if m.vms.len > 6 { 6 } else { m.vms.len };
        var ri: i64 = 0;
        while ri < lim {
            let row = draft.child(body, draft.keyed(body, "vrow", ri).flex_row().w_full().gap(12).flex_none(), "");
            for ci in 2 {
                let vi = ri + ci;
                if vi >= lim {
                    let _ = draft.child(row, draft.keyed(row, "sp", ci).flex_1(), "");
                    continue;
                }
                let vm = m.vms[vi];
                let is_run = vm.status[..] == "ok" || vm.status[..] == "running";
                let card = draft.child(row, draft.keyed(row, "vmc", vi).flex_1().flex_col().p(14).gap(10).rounded(12).bg(pal.bg_surface).border_1().border_color(if is_run { pal.add_edge } else { pal.border }), "");
                let top = draft.child(card, draft.keyed(card, "top").flex_row().items_center().justify_between().w_full(), "");
                let tl = draft.child(top, draft.keyed(top, "l").flex_row().items_center().gap(8), "");
                let _ = draft.child(tl, draft.keyed(tl, "dot").w(8).h(8).rounded(4).bg(if is_run { pal.add_edge } else { pal.border }).flex_none(), "");
                let _ = draft.child(tl, draft.keyed(tl, "n").text_left().text_color(pal.fg_default).text_size(14).font_weight(700), vm.col1[..]);
                let _ = draft.child(tl, draft.keyed(tl, "a").px(7).py(2).rounded(7).bg(pal.bg_raised).text_color(pal.fg_muted).text_size(10.5).font_weight(600), vm.col2[..]);
                let _ = draft.child(top, draft.keyed(top, "st").px(9).py(2).rounded(10).bg(if is_run { pal.ok_bg } else { pal.bg_raised }).border_1().border_color(pal.border).text_color(if is_run { pal.ok_fg } else { pal.fg_subtle }).text_size(10.5).font_weight(600), if is_run { kstack_atoms::tr(en, "• 运行中", "• Running") } else { kstack_atoms::tr(en, "• 已停止", "• Stopped") });

                let meta = draft.child(card, draft.keyed(card, "meta").flex_row().items_center().justify_between().w_full(), "");
                let _ = draft.child(meta, draft.keyed(meta, "spec").text_left().text_color(pal.fg_muted).text_size(12), str(kstack_atoms::tr(en, "资源配额: ", "Spec: "), vm.col3[..])[..]);
                let _ = draft.child(meta, draft.keyed(meta, "cow").text_color(pal.fg_subtle).text_size(11), "3-Layer CoW · NVMe");

                let foot = draft.child(card, draft.keyed(card, "ft").flex_row().items_center().justify_between().w_full().pt(8).border_t_1().border_color(pal.border), "");
                let _ = draft.child(foot, draft.keyed(foot, "dsk").text_left().text_color(pal.fg_subtle).text_size(11), str("state: ", vm.col4[..])[..]);
                let fbtns = draft.child(foot, draft.keyed(foot, "bs").flex_row().items_center().gap(6), "");
                let _ = draft.child(fbtns, draft.keyed(fbtns, "tgl").px(10).py(4).rounded(7).bg(if is_run { pal.err_bg } else { pal.brand }).text_color(if is_run { pal.err_fg } else { pal.brand_fg }).text_size(11).font_weight(600).on_click(dashboard_model::ACT_VM_CARD_ACT_BASE + 8 + vi), if is_run { kstack_atoms::tr(en, "停止", "Stop") } else { kstack_atoms::tr(en, "启动", "Start") });
                let _ = draft.child(fbtns, draft.keyed(fbtns, "sn").px(9).py(4).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11).on_click(dashboard_model::ACT_VM_CARD_ACT_BASE + vi), kstack_atoms::tr(en, "快照", "Snapshot"));
                let _ = draft.child(fbtns, draft.keyed(fbtns, "con").px(9).py(4).rounded(7).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11).on_click(dashboard_model::ACT_VIEW_BASE + dashboard_nav_ctx::VIEW_DEV), kstack_atoms::tr(en, "终端", "Console"));
            }
            ri += 2;
        }
    } else {
        let tbl = draft.child(body, draft.keyed(body, "vmtbl").flex_col().flex_1().w_full().p(12).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
        let lim = if m.vms.len > 10 { 10 } else { m.vms.len };
        for vi in lim {
            let vm = m.vms[vi];
            let is_run = vm.status[..] == "ok" || vm.status[..] == "running";
            let card = draft.child(tbl, draft.keyed(tbl, "vm", vi).w_full().h(42).px(10).flex_row().items_center().justify_between().border_b_1().border_color(pal.border).flex_none(), "");
            let _ = draft.child(card, draft.keyed(card, "n").w(200).text_left().text_color(pal.fg_default).text_size(13).font_weight(600).flex_none(), vm.col1[..]);
            let _ = draft.child(card, draft.keyed(card, "a").w(160).text_left().text_color(pal.fg_muted).text_size(12).flex_none(), vm.col2[..]);
            let _ = draft.child(card, draft.keyed(card, "s").flex_1().text_left().text_color(pal.fg_subtle).text_size(12), vm.col3[..]);
            let vr = draft.child(card, draft.keyed(card, "r").flex_row().items_center().gap(8).flex_none(), "");
            let _ = draft.child(vr, draft.keyed(vr, "st").px(9).py(2).rounded(10).bg(if is_run { pal.ok_bg } else { pal.bg_raised }).text_color(if is_run { pal.ok_fg } else { pal.fg_muted }).text_size(11).font_weight(600), vm.col4[..]);
            let _ = draft.child(vr, draft.keyed(vr, "tgl").px(9).py(4).rounded(7).bg(pal.brand).text_color(pal.brand_fg).text_size(11).on_click(dashboard_model::ACT_VM_CARD_ACT_BASE + 8 + (vi % 8)), if is_run { kstack_atoms::tr(en, "停止", "Stop") } else { kstack_atoms::tr(en, "启动", "Start") });
            let _ = draft.child(vr, draft.keyed(vr, "sn").px(9).py(4).rounded(7).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11).on_click(dashboard_model::ACT_VM_CARD_ACT_BASE + (vi % 8)), kstack_atoms::tr(en, "快照", "Snapshot"));
        }
    }
}

fn render_releases_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let wrap = draft.child(page, draft.keyed(page, "view.releases").flex_col().size_full().gap(10), "", "Releases");

    // 1. Header + 3 Release Gate Action Buttons (exact releases.png)
    let hdr = draft.child(wrap, draft.keyed(wrap, "rl.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let hl = draft.child(hdr, draft.keyed(hdr, "l").flex_col().gap(2), "");
    let trow = draft.child(hl, draft.keyed(hl, "tr").flex_row().items_center().gap(9), "");
    let _ = draft.child(trow, draft.keyed(trow, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(trow, draft.keyed(trow, "t").text_left().text_color(pal.fg_default).text_size(17.5).line_height(22).font_weight(700), kstack_atoms::tr(en, "发布管理与三段式门禁", "Releases & 3-Stage Release Gate"));
    let _ = draft.child(hl, draft.keyed(hl, "s").text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(16), kstack_atoms::tr(en, "6 架构二进制上传 + 公开下载 SHA-256 校验通过后，方解锁更新清单 (TLA+ ReleaseTwoPhaseGate)", "Unlocks update manifest only after 6-arch upload + public SHA-256 check (TLA+ ReleaseTwoPhaseGate)"));

    let acts = draft.child(hdr, draft.keyed(hdr, "r").flex_row().items_center().gap(6), "");
    let _ = draft.child(acts, draft.keyed(acts, "v").px(11).py(5).rounded(8).bg(pal.brand).text_color(pal.brand_fg).text_size(11.5).font_weight(600).on_click(dashboard_model::ACT_REL_OPT_BASE + 0), kstack_atoms::tr(en, "校验发布矩阵", "Verify Matrix"));
    let _ = draft.child(acts, draft.keyed(acts, "s").px(10).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11.5).on_click(dashboard_model::ACT_REL_OPT_BASE + 1), kstack_atoms::tr(en, "生成校验和与清单", "Gen Checksums"));
    let _ = draft.child(acts, draft.keyed(acts, "p").px(10).py(5).rounded(8).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(11.5).on_click(dashboard_model::ACT_REL_OPT_BASE + 2), kstack_atoms::tr(en, "只读探测 GitHub", "Probe GitHub"));

    // 2. 5-Column Release Target Form Card
    let form = draft.child(wrap, draft.keyed(wrap, "rl.form").flex_row().w_full().p(11).gap(10).rounded(11).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(), "");
    let chan = if m.rel_channel_idx == 0 { "Stable Release" } else if m.rel_channel_idx == 1 { "Beta Pre-Release" } else { "Nightly" };
    kstack_atoms::render_form_field(draft, form, "f0", kstack_atoms::tr(en, "项目", "Project"), "kstudio", 0, pal);
    kstack_atoms::render_form_field(draft, form, "f1", kstack_atoms::tr(en, "GitHub 仓库", "GitHub Repo"), "kense-labs/kstudio", 0, pal);
    kstack_atoms::render_form_field(draft, form, "f2", kstack_atoms::tr(en, "发布版本号 / Tag", "Release Tag"), "v0.3.32", 0, pal);
    kstack_atoms::render_form_field(draft, form, "f3", "Commit", m.diff_head_sha[..], 0, pal);
    kstack_atoms::render_form_field(draft, form, "f4", kstack_atoms::tr(en, "发布通道", "Channel"), chan, dashboard_model::ACT_REL_OPT_BASE + 3, pal);

    // 3. 3-Stage Release Gate Stepper Cards (exact releases.png)
    let stgs = draft.child(wrap, draft.keyed(wrap, "rl.stgs").flex_row().w_full().gap(10).flex_none(), "");
    let s_titles: const u8[:][3] = [
        kstack_atoms::tr(en, "1. 阶段一: 六架构二进制门禁", "1. Stage 1: 6-Arch Binary Gate"),
        kstack_atoms::tr(en, "2. 阶段二: 公开下载与 SHA-256 校验", "2. Stage 2: Public SHA-256 Check"),
        kstack_atoms::tr(en, "3. 阶段三: 更新清单发布门禁", "3. Stage 3: Update Manifest Gate"),
    ];
    let s_descs: const u8[:][3] = [
        kstack_atoms::tr(en, "检查 6 架构安装包、原生测试通过与 macOS 公证签名", "Checks 6 installers, native tests & macOS notarization"),
        kstack_atoms::tr(en, "通过 gh CLI 只读回读公网资产并比对 SHA-256 摘要", "Read-only gh CLI asset readback & SHA-256 verification"),
        kstack_atoms::tr(en, "阶段一与二均通过前强制锁定 latest.json 更新通道", "Locks latest.json update feed until Stages 1 & 2 pass"),
    ];
    for si in 3 {
        let passed = (si == 0 && m.rel_gate_stage >= 1) || (si >= 1 && m.rel_gate_stage >= 2);
        let locked = si == 2 && m.rel_gate_stage < 2;
        let scard = draft.child(stgs, draft.keyed(stgs, "s", si).flex_1().flex_col().p(11).gap(5).rounded(11).bg(pal.bg_surface).border_1().border_color(if passed { pal.add_edge } else { pal.border }), "");
        let sh = draft.child(scard, draft.keyed(scard, "h").flex_row().items_center().justify_between().w_full(), "");
        let _ = draft.child(sh, draft.keyed(sh, "t").text_left().text_color(pal.fg_default).text_size(12).line_height(16).font_weight(700), s_titles[si]);
        let b_bg = if passed { pal.ok_bg } else if locked { pal.err_bg } else { pal.bg_raised };
        let b_fg = if passed { pal.ok_fg } else if locked { pal.err_fg } else { pal.fg_muted };
        let b_txt = if passed { kstack_atoms::tr(en, "• 已通过", "• Passed") } else if locked { kstack_atoms::tr(en, "• 已锁定", "• Locked") } else if si == 0 { kstack_atoms::tr(en, "• 待校验", "• Pending") } else { kstack_atoms::tr(en, "• 待命", "• Standby") };
        let _ = draft.child(sh, draft.keyed(sh, "b").px(7).py(1).rounded(8).bg(b_bg).text_color(b_fg).text_size(10).line_height(14).font_weight(600), b_txt);
        let _ = draft.child(scard, draft.keyed(scard, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11).line_height(15), s_descs[si]);
    }

    // 4. 6-Platform x 8-Column Artifact Completeness Matrix Table (edge-to-edge flex columns)
    let mcard = draft.child(wrap, draft.keyed(wrap, "rl.mat").flex_col().w_full().p(12).gap(2).rounded(11).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(), "");
    let _ = draft.child(mcard, draft.keyed(mcard, "t").w_full().pb(4).text_left().text_color(pal.fg_default).text_size(13).font_weight(700), kstack_atoms::tr(en, "kstudio v0.3.32 · 六平台产物完整性矩阵", "kstudio v0.3.32 · 6-Platform Artifact Completeness Matrix"));
    let mth = draft.child(mcard, draft.keyed(mcard, "th").w_full().h(26).px(8).gap(8).flex_row().items_center().border_b_1().border_color(pal.border), "");
    let cols_h: const u8[:][8] = [
        kstack_atoms::tr(en, "平台架构", "Platform"),
        kstack_atoms::tr(en, "安装包", "Installer"),
        kstack_atoms::tr(en, "更新包", "Updater"),
        kstack_atoms::tr(en, "校验和", "SHA-256"),
        kstack_atoms::tr(en, "更新清单", "Manifest"),
        kstack_atoms::tr(en, "测试", "Tests"),
        kstack_atoms::tr(en, "签名", "Signed"),
        kstack_atoms::tr(en, "操作", "Action"),
    ];
    let _ = draft.child(mth, draft.keyed(mth, "c0").w(150).text_left().text_color(pal.fg_subtle).text_size(10.5).font_weight(600).flex_none(), cols_h[0]);
    for ci in 6 {
        let _ = draft.child(mth, draft.keyed(mth, "c", ci + 1).flex_1().text_left().text_color(pal.fg_subtle).text_size(10.5).font_weight(600), cols_h[ci + 1]);
    }
    let _ = draft.child(mth, draft.keyed(mth, "c7").w(104).text_right().text_color(pal.fg_subtle).text_size(10.5).font_weight(600).flex_none(), cols_h[7]);

    let plats: const u8[:][6] = ["darwin-arm64", "darwin-x64", "win32-arm64", "win32-x64", "linux-arm64", "linux-x64"];
    for pi in 6 {
        let prow = draft.child(mcard, draft.keyed(mcard, "r", pi).w_full().h(30).px(8).gap(8).flex_row().items_center().border_b_1().border_color(pal.border), "");
        let _ = draft.child(prow, draft.keyed(prow, "p").w(150).text_left().text_color(pal.fg_default).text_size(11.5).font_weight(600).flex_none(), plats[pi]);
        for ci in 6 {
            let ok = m.rel_gate_stage >= 1 && (pi < 2 || ci < 4);
            let cell = draft.child(prow, draft.keyed(prow, "c", ci).flex_1().flex_row().items_center(), "");
            let _ = draft.child(cell, draft.keyed(cell, "b").px(8).py(1).rounded(8).bg(if ok { pal.ok_bg } else { pal.bg_raised }).text_color(if ok { pal.ok_fg } else { pal.fg_subtle }).text_size(10).line_height(13).font_weight(600), if ok { "• OK" } else { "• —" });
        }
        let bf_wrap = draft.child(prow, draft.keyed(prow, "bfw").w(104).flex_row().items_center().justify_end().flex_none(), "");
        let _ = draft.child(bf_wrap, draft.keyed(bf_wrap, "bf").px(9).py(2).rounded(6).bg(pal.bg_surface).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(10.5).on_click(dashboard_model::ACT_REL_BACKFILL_BASE + pi), kstack_atoms::tr(en, "补发此架构", "Backfill"));
    }

    // 5. Bottom 2-Column Split: Top-Left Aligned Release Notes + GitHub Probe Results
    let bot = draft.child(wrap, draft.keyed(wrap, "rl.bot").flex_row().flex_1().w_full().gap(12).overflow_hidden(), "");
    let ncard = draft.child(bot, draft.keyed(bot, "notes").flex_1().flex_col().p(12).gap(6).rounded(11).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(ncard, draft.keyed(ncard, "h").w_full().text_left().text_color(pal.fg_default).text_size(12.5).font_weight(700), kstack_atoms::tr(en, "Release Notes 编辑", "Release Notes Editor"));
    let nbox = draft.child(ncard, draft.keyed(ncard, "b").w_full().flex_1().p(10).gap(4).flex_col().items_start().justify_start().rounded(8).bg(pal.bg_base).border_1().border_color(pal.border), "");
    let _ = draft.child(nbox, draft.keyed(nbox, "l0").w_full().text_left().text_color(pal.fg_default).text_size(11.5).line_height(17).font_weight(600), "## Highlights (v0.8.0)");
    let _ = draft.child(nbox, draft.keyed(nbox, "l1").w_full().text_left().text_color(pal.fg_muted).text_size(11.5).line_height(17), "- Pure-K KUI 0.2 + KGPUI 1.1.2 unified dashboard & Mobile Studio");
    let _ = draft.child(nbox, draft.keyed(nbox, "l2").w_full().text_left().text_color(pal.fg_muted).text_size(11.5).line_height(17), "- 175/175 Native SMT proofs + 3 TLA+ specs (16 invariants)");

    let pcard = draft.child(bot, draft.keyed(bot, "probe").flex_1().flex_col().p(12).gap(6).rounded(11).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(pcard, draft.keyed(pcard, "h").w_full().text_left().text_color(pal.fg_default).text_size(12.5).font_weight(700), kstack_atoms::tr(en, "GitHub Release 只读探测结果", "GitHub Release Read-Only Probe"));
    let pbox = draft.child(pcard, draft.keyed(pcard, "b").w_full().flex_1().p(10).gap(4).flex_col().items_start().justify_start().rounded(8).bg(pal.bg_base).border_1().border_color(pal.border), "");
    let pmsg = if m.rel_probe_done {
        kstack_atoms::tr(en, "已探测 kense-labs/kstudio · 等待上传全部 6 平台 SHA-256 资产包", "Probed kense-labs/kstudio · awaiting all 6 platform SHA-256 assets")
    } else {
        kstack_atoms::tr(en, "点击右上角「只读探测 GitHub」以校验远端 Release 资产完整性与 SHA-256 摘要。", "Click Probe GitHub above to inspect remote Release assets & SHA-256 checksums.")
    };
    let _ = draft.child(pbox, draft.keyed(pbox, "l0").w_full().text_left().text_color(if m.rel_probe_done { pal.ok_fg } else { pal.fg_subtle }).text_size(11.5).line_height(17), pmsg);
}

// Specialized KStack Table View with Domain-Accurate Localized Headers, Summary Pill & Non-Truncated Columns
fn render_kstack_list_view(draft: kgpui::Elements&, page: i64, key_pfx: const u8[:], title: const u8[:],
                           subtitle: const u8[:], cta_lbl: const u8[:], cta_act: i64,
                           h1: const u8[:], h2: const u8[:], h3: const u8[:], h4: const u8[:],
                           summary_pill: const u8[:], row_act_base: i64,
                           rows: const dashboard_model::SimpleItemRow[:], pal: kstack_atoms::Palette,
                           empty_msg: const u8[:]) {
    let wrap = draft.child(page, draft.keyed(page, key_pfx).flex_col().size_full().gap(14), "", title);
    let hdr = draft.child(wrap, draft.keyed(wrap, "hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let hl = draft.child(hdr, draft.keyed(hdr, "l").flex_col().gap(3), "");
    let trow = draft.child(hl, draft.keyed(hl, "trow").flex_row().items_center().gap(9), "");
    let _ = draft.child(trow, draft.keyed(trow, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(trow, draft.keyed(trow, "title").text_left().text_color(pal.fg_default).text_size(18).line_height(24).font_weight(700), title);
    if summary_pill.len > 0 {
        let _ = draft.child(trow, draft.keyed(trow, "sp").px(8).py(2).rounded(10).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_muted).text_size(11).font_weight(600), summary_pill);
    }
    let _ = draft.child(hl, draft.keyed(hl, "sub").w_full().text_left().text_color(pal.fg_subtle).text_size(12.5).line_height(18), subtitle);
    if cta_lbl.len > 0 {
        let _ = draft.child(hdr, draft.keyed(hdr, "cta").px(12).py(6).rounded(8).bg(pal.brand).text_color(pal.brand_fg).text_size(12).line_height(16).font_weight(600).on_click(cta_act), cta_lbl);
    }

    let tbl = draft.child(wrap, draft.keyed(wrap, "tbl").flex_col().flex_1().w_full().p(14).gap(0).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).overflow_hidden(), "");
    let th = draft.child(tbl, draft.keyed(tbl, "th").w_full().h(32).px(12).gap(12).flex_row().items_center().border_b_1().border_color(pal.border).flex_none(), "");
    let _ = draft.child(th, draft.keyed(th, "h1").w(200).text_left().text_color(pal.fg_subtle).text_size(11.5).font_weight(600).flex_none(), h1);
    let _ = draft.child(th, draft.keyed(th, "h2").w(180).text_left().text_color(pal.fg_subtle).text_size(11.5).font_weight(600).flex_none(), h2);
    let _ = draft.child(th, draft.keyed(th, "h3").w(180).text_left().text_color(pal.fg_subtle).text_size(11.5).font_weight(600).flex_none(), h3);
    let _ = draft.child(th, draft.keyed(th, "h4").flex_1().text_left().text_color(pal.fg_subtle).text_size(11.5).font_weight(600), h4);

    if rows.len == 0 {
        let emp = draft.child(tbl, draft.keyed(tbl, "empty").flex_col().flex_1().w_full().items_center().justify_center().gap(10), "");
        let _ = draft.child(emp, draft.keyed(emp, "msg").text_color(pal.fg_muted).text_size(13.5).font_weight(600), empty_msg);
        if cta_lbl.len > 0 {
            let _ = draft.child(emp, draft.keyed(emp, "btn").px(12).py(6).rounded(8).bg(pal.bg_raised).border_1().border_color(pal.border).text_color(pal.fg_default).text_size(12).on_click(cta_act), cta_lbl);
        }
        return;
    }

    let lim = if rows.len > 14 { 14 } else { rows.len };
    for i in lim {
        let r = rows[i];
        let is_err = r.status[..] == "error" || r.status[..] == "failed";
        let is_ok = r.status[..] == "ok" || r.status[..] == "succeeded" || r.status[..] == "online" || r.status[..] == "ready";
        let pill_bg = if is_err { pal.err_bg } else if is_ok { pal.ok_bg } else { pal.bg_raised };
        let pill_fg = if is_err { pal.err_fg } else if is_ok { pal.ok_fg } else { pal.fg_muted };
        let row_el = if row_act_base > 0 {
            draft.keyed(tbl, "row", i).w_full().h(40).px(12).gap(12).flex_row().items_center().bg(pal.bg_surface).border_b_1().border_color(pal.border).flex_none().on_click(row_act_base + i)
        } else {
            draft.keyed(tbl, "row", i).w_full().h(40).px(12).gap(12).flex_row().items_center().bg(pal.bg_surface).border_b_1().border_color(pal.border).flex_none()
        };
        let row = draft.child(tbl, row_el, "");
        var b1: u8[>..] = []; kstack_atoms::ellipsis_clip(r.col1[..], 26, b1);
        var b2: u8[>..] = []; kstack_atoms::ellipsis_clip(r.col2[..], 24, b2);
        var b4: u8[>..] = []; kstack_atoms::ellipsis_clip(r.col4[..], 68, b4);
        let _ = draft.child(row, draft.keyed(row, "c1").w(200).text_left().text_color(pal.fg_default).text_size(12.5).line_height(18).font_weight(600).flex_none(), b1[..]);
        let _ = draft.child(row, draft.keyed(row, "c2").w(180).text_left().text_color(pal.fg_muted).text_size(12).line_height(18).flex_none(), b2[..]);
        let c3_wrap = draft.child(row, draft.keyed(row, "c3w").w(180).flex_row().items_center().flex_none(), "");
        if r.col3.len > 0 {
            var pill_str: u8[>..] = [];
            kstack_atoms::ellipsis_clip(r.col3[..], 24, pill_str);
            let _ = draft.child(c3_wrap, draft.keyed(c3_wrap, "c3").px(9).py(2).rounded(10).bg(pill_bg).border_1().border_color(pal.border).text_color(pill_fg).text_size(11).line_height(15).font_weight(600).flex_none(), pill_str[..]);
        }
        let c4_fg = if is_err { pal.err_fg } else { pal.fg_muted };
        let _ = draft.child(row, draft.keyed(row, "c4").flex_1().text_left().text_color(c4_fg).text_size(12).line_height(18), b4[..]);
    }
}

// Dedicated KStack Cache View with Total Storage Summary KPI Bar + Cache Pools Table
fn render_cache_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let tot_s = if m.cache_total_mb >= 1024 {
        str(m.cache_total_mb / 1024, ".", ((m.cache_total_mb % 1024) * 10) / 1024, " GB")
    } else {
        str(m.cache_total_mb, " MB")
    };
    let pill = str(kstack_atoms::tr(en, "已扫描 ", "Scanned "), m.cache_items.len, kstack_atoms::tr(en, " 个缓存池 · ", " pools · "), tot_s[..]);
    render_kstack_list_view(
        draft, page, "view.cache",
        kstack_atoms::tr(en, "缓存管理 Cache", "Cache Management"),
        kstack_atoms::tr(en, "K / Rust / Bun / Zig / KAct 跨项目共享缓存池磁盘占用与安全回收", "Cross-project shared K / Rust / Bun / Zig / KAct cache pools"),
        kstack_atoms::tr(en, "重新扫描与安全 GC", "Rescan & Safe GC"),
        dashboard_model::ACT_CACHE_GC,
        kstack_atoms::tr(en, "缓存池名称", "Cache Pool"),
        kstack_atoms::tr(en, "工具链类型", "Toolchain"),
        kstack_atoms::tr(en, "已用空间", "Disk Usage"),
        kstack_atoms::tr(en, "本地路径", "Local Path"),
        pill[..], 0, m.cache_items[..], pal,
        kstack_atoms::tr(en, "点击右上角扫描本地缓存池", "Click Rescan above to inspect cache pools"),
    );
}

// Dedicated KStack Interactive Settings View (3 Preference Cards — replaces bare 3-row stub table)
fn render_settings_view(draft: kgpui::Elements&, page: i64, m: const dashboard_model::DashboardModel&, pal: kstack_atoms::Palette) {
    let en = m.nav.locale == dashboard_nav_ctx::LOCALE_EN;
    let dark = m.nav.theme == dashboard_nav_ctx::THEME_DARK;
    let wrap = draft.child(page, draft.keyed(page, "view.settings").flex_col().size_full().gap(14), "", "Settings");

    let hdr = draft.child(wrap, draft.keyed(wrap, "st.hdr").flex_row().items_center().justify_between().w_full().flex_none(), "");
    let hl = draft.child(hdr, draft.keyed(hdr, "l").flex_col().gap(3), "");
    let trow = draft.child(hl, draft.keyed(hl, "tr").flex_row().items_center().gap(9), "");
    let _ = draft.child(trow, draft.keyed(trow, "bar").w(3).h(18).rounded(2).bg(pal.brand).flex_none(), "");
    let _ = draft.child(trow, draft.keyed(trow, "t").text_left().text_color(pal.fg_default).text_size(18).line_height(24).font_weight(700), kstack_atoms::tr(en, "系统设置 Settings", "System Settings"));
    let _ = draft.child(hl, draft.keyed(hl, "s").text_left().text_color(pal.fg_subtle).text_size(12.5).line_height(18), kstack_atoms::tr(en, "KStack Zeron 外观偏好、32 GiB 构建护栏策略与纯 K GPU / MCP 引擎状态", "KStack Zeron appearance, 32 GiB build guardrails & Pure-K GPU / MCP engine"));
    let _ = draft.child(hdr, draft.keyed(hdr, "cta").px(12).py(6).rounded(8).bg(pal.brand).text_color(pal.brand_fg).text_size(12).font_weight(600).on_click(dashboard_model::ACT_TOGGLE_THEME), if dark { kstack_atoms::tr(en, "切换亮色主题", "Switch to Light") } else { kstack_atoms::tr(en, "切换深色主题", "Switch to Dark") });

    // Card 1: Appearance & Navigation
    let c1 = draft.child(wrap, draft.keyed(wrap, "st.c1").flex_col().w_full().p(16).gap(12).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(), "");
    let _ = draft.child(c1, draft.keyed(c1, "h").w_full().text_left().text_color(pal.fg_default).text_size(14).font_weight(700), kstack_atoms::tr(en, "外观与交互偏好", "Appearance & Navigation"));
    let r1 = draft.child(c1, draft.keyed(c1, "r1").flex_row().items_center().justify_between().w_full().py(6).border_b_1().border_color(pal.border), "");
    let _ = draft.child(r1, draft.keyed(r1, "l").text_left().text_color(pal.fg_muted).text_size(12.5), kstack_atoms::tr(en, "界面主题 (KStack Zeron Monochrome)", "Theme (KStack Zeron Monochrome)"));
    kstack_atoms::render_switch(draft, r1, "sw_dk", if dark { kstack_atoms::tr(en, "深色模式 Dark", "Dark Mode") } else { kstack_atoms::tr(en, "亮色模式 Light", "Light Mode") }, dark, dashboard_model::ACT_TOGGLE_THEME, pal);

    let r2 = draft.child(c1, draft.keyed(c1, "r2").flex_row().items_center().justify_between().w_full().py(6).border_b_1().border_color(pal.border), "");
    let _ = draft.child(r2, draft.keyed(r2, "l").text_left().text_color(pal.fg_muted).text_size(12.5), kstack_atoms::tr(en, "界面语言 (双语即时切换)", "Interface Language"));
    kstack_atoms::render_switch(draft, r2, "sw_en", if en { "English (EN)" } else { "简体中文 (ZH)" }, en, dashboard_model::ACT_TOGGLE_LOCALE, pal);

    let r3 = draft.child(c1, draft.keyed(c1, "r3").flex_row().items_center().justify_between().w_full().py(6), "");
    let _ = draft.child(r3, draft.keyed(r3, "l").text_left().text_color(pal.fg_muted).text_size(12.5), kstack_atoms::tr(en, "左侧导航栏紧凑折叠", "Compact Collapsed Sidebar"));
    kstack_atoms::render_switch(draft, r3, "sw_sb", if m.nav.sidebar_collapsed { kstack_atoms::tr(en, "已折叠", "Collapsed") } else { kstack_atoms::tr(en, "展开", "Expanded") }, m.nav.sidebar_collapsed, dashboard_model::ACT_TOGGLE_SIDEBAR, pal);

    // Card 2: Build Guardrails & Concurrency Defaults
    let c2 = draft.child(wrap, draft.keyed(wrap, "st.c2").flex_col().w_full().p(16).gap(12).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border).flex_none(), "");
    let _ = draft.child(c2, draft.keyed(c2, "h").w_full().text_left().text_color(pal.fg_default).text_size(14).font_weight(700), kstack_atoms::tr(en, "构建调度与 32 GiB 内存护栏默认值", "Build Scheduler & 32 GiB Guardrail Defaults"));
    let g2 = draft.child(c2, draft.keyed(c2, "g2").flex_row().w_full().gap(12), "");
    let mode_lbl = if m.build_mode_idx == 0 { "dev" } else if m.build_mode_idx == 1 { "candidate" } else { "release" };
    kstack_atoms::render_form_field(draft, g2, "f0", kstack_atoms::tr(en, "默认构建模式", "Default Mode"), mode_lbl, dashboard_model::ACT_BUILD_TOGGLE_BASE + 4, pal);
    kstack_atoms::render_form_field(draft, g2, "f1", kstack_atoms::tr(en, "默认并发波次", "Default Concurrency"), str(m.build_concurrency, " waves")[..], dashboard_model::ACT_BUILD_TOGGLE_BASE + 5, pal);
    kstack_atoms::render_form_field(draft, g2, "f2", kstack_atoms::tr(en, "默认发布通道", "Release Channel"), if m.rel_channel_idx == 0 { "Stable" } else if m.rel_channel_idx == 1 { "Beta" } else { "Nightly" }, dashboard_model::ACT_REL_OPT_BASE + 3, pal);
    let sw2 = draft.child(c2, draft.keyed(c2, "sw2").flex_row().items_center().gap(20), "");
    kstack_atoms::render_switch(draft, sw2, "t", kstack_atoms::tr(en, "构建后执行原生测试", "Run Native Tests"), m.build_run_tests, dashboard_model::ACT_BUILD_TOGGLE_BASE + 0, pal);
    kstack_atoms::render_switch(draft, sw2, "d", kstack_atoms::tr(en, "默认启用 Dry-Run 演练", "Default Dry-Run"), m.build_dry_run, dashboard_model::ACT_BUILD_TOGGLE_BASE + 3, pal);

    // Card 3: Pure-K Runtime & Formal Verification Attestation
    let c3 = draft.child(wrap, draft.keyed(wrap, "st.c3").flex_row().flex_1().w_full().gap(12), "");
    let b0 = draft.child(c3, draft.keyed(c3, "b0").flex_1().flex_col().p(16).gap(6).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(b0, draft.keyed(b0, "h").w_full().text_left().text_color(pal.fg_default).text_size(13).font_weight(700), kstack_atoms::tr(en, "纯 K GPU 渲染引擎", "Pure-K GPU Engine"));
    let _ = draft.child(b0, draft.keyed(b0, "v").w_full().text_left().text_color(pal.ok_fg).text_size(12).font_weight(600), "KUI 0.2.0 + KGPUI 1.1.2 (Zero WebView)");
    let _ = draft.child(b0, draft.keyed(b0, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(17), "Metal / D3D12 / Vulkan · Helvetica Neue + SF Mono + Hiragino Sans GB");

    let b1 = draft.child(c3, draft.keyed(c3, "b1").flex_1().flex_col().p(16).gap(6).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(b1, draft.keyed(b1, "h").w_full().text_left().text_color(pal.fg_default).text_size(13).font_weight(700), kstack_atoms::tr(en, "形式化验证与安全契约", "Formal Verification"));
    let _ = draft.child(b1, draft.keyed(b1, "v").w_full().text_left().text_color(pal.ok_fg).text_size(12).font_weight(600), "175/175 SMT-Verified (k v0.9.3 builtin)");
    let _ = draft.child(b1, draft.keyed(b1, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(17), "3 TLA+ Specs (16 invariants) · Zero-Orphan Process Guard");

    let b2 = draft.child(c3, draft.keyed(c3, "b2").flex_1().flex_col().p(16).gap(6).rounded(12).bg(pal.bg_surface).border_1().border_color(pal.border), "");
    let _ = draft.child(b2, draft.keyed(b2, "h").w_full().text_left().text_color(pal.fg_default).text_size(13).font_weight(700), kstack_atoms::tr(en, "Agent MCP 协议与控制面", "Agent MCP Control Plane"));
    let _ = draft.child(b2, draft.keyed(b2, "v").w_full().text_left().text_color(pal.ok_fg).text_size(12).font_weight(600), "UDS NDJSON · 5-Tool MCP");
    let _ = draft.child(b2, draft.keyed(b2, "d").w_full().text_left().text_color(pal.fg_subtle).text_size(11.5).line_height(17), "Strict seq | Single-use dry_run nonce | Seekable virtual clock");
}
