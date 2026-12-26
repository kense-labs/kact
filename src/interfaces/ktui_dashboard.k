// Interface Layer: Pure-K `ktui` Terminal Fallback for Headless / SSH Sessions (`kact dev --tui`).

namespace ktui_dashboard;

import std;
import os;
import ktui;
import kboot_ddd;
import src.domain.dashboard_nav_ctx;
import src.presentation.dashboard_model;
import src.application.agent_runtime_service;

fn run_tui(initial_view: i32, repo_dir: const u8[:], dev_db_path: const u8[:]) -> i32 {
    var m = dashboard_model::DashboardModel { .. };
    m.repo_dir = kboot_ddd::clip(repo_dir, 255);
    dashboard_nav_ctx::nav_select_view(m.nav, dashboard_nav_ctx::clamp_view(initial_view));
    var last_log_seq: i64 = 0;

    agent_runtime_service::refresh_host_and_builds(m);
    agent_runtime_service::refresh_dev_from_db(m, dev_db_path, last_log_seq);
    agent_runtime_service::refresh_diff_from_repo(m);

    var term = ktui::Terminal { .. };
    if !ktui::init(term) {
        // Non-TTY fallback: print one structured status summary and wait until cancelled.
        write_stdout(str("kact tui: ", m.workspace_name[..], " view=", dashboard_nav_ctx::view_to_name(m.nav.active_view),
                         " dev=", m.dev_ok_count, "/", m.dev_resources.len,
                         " diff=", m.diff_total_changes, " builds=", m.total_builds, "\n"));
        flush_stdout();
        return 0;
    }
    defer ktui::restore(term);

    var last_poll = kboot_ddd::now_ms();
    while !is_cancelled() && !m.quit_requested {
        var screen: u8[>..] = [];
        screen.append("KAct Unified Dashboard (ktui)  |  [1] Dev  [2] Diff  [3] Build  [r] Refresh  [q] Quit\n");
        screen.append("--------------------------------------------------------------------------------\n");
        screen.append(str("View: ", dashboard_nav_ctx::view_label(m.nav.active_view, false),
                          "  |  Workspace: ", m.workspace_name[..],
                          "  |  Branch: ", m.diff_branch[..], " (", m.diff_total_changes, " files)",
                          "  |  RAM: ", m.ram_used_mb / 1024, "/", m.ram_total_mb / 1024, "G\n\n")[..]);
        if m.nav.active_view == dashboard_nav_ctx::VIEW_DEV {
            for i in m.dev_resources.len {
                let r = m.dev_resources[i];
                screen.append(str("  [", r.status[..], "] ", r.name[..], " (", r.duration_ms, "ms)\n")[..]);
            }
            screen.append("\nRecent Logs:\n");
            let start = if m.dev_logs.len > 12 { m.dev_logs.len - 12 } else { 0 };
            for i in start..m.dev_logs.len {
                screen.append(str("  ", m.dev_logs[i].resource[..], ": ", m.dev_logs[i].line[..], "\n")[..]);
            }
        } else if m.nav.active_view == dashboard_nav_ctx::VIEW_CHANGES {
            for i in m.diff_files.len {
                let f = m.diff_files[i];
                screen.append(str("  [", f.status_code[..], "] ", f.path[..], "  +", f.added, " -", f.deleted, "\n")[..]);
            }
        } else {
            for i in m.builds.len {
                let b = m.builds[i];
                screen.append(str("  ", b.col1[..], " ", b.col2[..], " [", b.col3[..], "] ", b.col4[..], "\n")[..]);
            }
        }

        let drawn = term.draw() { frame =>
            frame.render_widget(screen[..]);
        };
        if !drawn { break; }

        let ev, ok = ktui::poll_event(150);
        if ok {
            match ev {
                Key k => {
                    if ktui::is_char(k.key.code, 'q') { break; }
                    if ktui::is_char(k.key.code, '1') { let _ = dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + 0); }
                    if ktui::is_char(k.key.code, '2') { let _ = dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + 1); }
                    if ktui::is_char(k.key.code, '3') { let _ = dashboard_model::apply_action(m, dashboard_model::ACT_PILLAR_BASE + 2); }
                    if ktui::is_char(k.key.code, 'r') {
                        agent_runtime_service::refresh_dev_from_db(m, dev_db_path, last_log_seq);
                        agent_runtime_service::refresh_diff_from_repo(m);
                        agent_runtime_service::refresh_host_and_builds(m);
                    }
                },
                _ => {},
            }
        }

        let now = kboot_ddd::now_ms();
        if now - last_poll >= 1000 {
            last_poll = now;
            agent_runtime_service::refresh_dev_from_db(m, dev_db_path, last_log_seq);
            agent_runtime_service::refresh_diff_from_repo(m);
        }
    }
    return 0;
}
