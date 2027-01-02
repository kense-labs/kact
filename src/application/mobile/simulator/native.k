// Persistent, isolated KUI sessions. Host simctl/adb are never needed here.
namespace simulator_native;

import std;
import os;
import sync;
import text.unicode;
import src.domain.mobile.device;
import src.domain.mobile.simulator.protocol;
import src.infrastructure.mobile.device_driver;
import src.infrastructure.mobile.simulator.app_process;
import src.infrastructure.mobile.simulator.inspection;
import src.application.mobile.hot_reload_service;
import src.presentation.mobile.kui_mobile_runtime;

fn width(app: const kui_mobile_runtime::MobileAppSession&) -> i32 {
    let p = mobile_device_ctx::profile_for(app.device_idx);
    return mobile_device_ctx::effective_width(p.width_pt, p.height_pt, app.orientation);
}

fn height(app: const kui_mobile_runtime::MobileAppSession&) -> i32 {
    let p = mobile_device_ctx::profile_for(app.device_idx);
    return mobile_device_ctx::effective_height(p.width_pt, p.height_pt, app.orientation);
}

fn viewport(app: const kui_mobile_runtime::MobileAppSession&, events: u8[>..]&) {
    let p = mobile_device_ctx::profile_for(app.device_idx);
    events.append(str("VIEWPORT ", width(app), " ", height(app), " ", p.scale_x, " ",
                      p.safe_top, " ", p.safe_bottom, " ", if app.dark_mode { 1 } else { 0 }, "\n")[..]);
}

fn reload(app: kui_mobile_runtime::MobileAppSession&, process: simulator_app_process::Process&,
          repo: const u8[:], executable: const u8[:], build_lock: sync::Mutex, err: u8[>..]&) -> bool {
    var path: u8[>..] = [];
    if repo.len == 0 {
        path.append(executable);
    } else {
        if !mobile_hot_reload_service::has_user_mobile_app(repo) {
            err.append("No KMobile app in --dir. Use kmobile init or omit --dir for the KUI sample."); return false;
        }
        var entry: u8[>..] = []; var name: u8[>..] = []; var id: u8[>..] = [];
        let _ = mobile_hot_reload_service::resolve_project_manifest(repo, entry, name, id);
        var log: u8[>..] = [];
        sync::mutex_lock(build_lock);
        defer sync::mutex_unlock(build_lock);
        if !mobile_device_driver::build_mobile_artifact(repo, entry[..], "kmobile_studio", id[..], "native", path, log) {
            err.append(unicode::truncate_utf8(log[..], 1536)); return false;
        }
    }
    var replacement = simulator_app_process::Process { .. };
    if !simulator_app_process::start(replacement, path[..], err) { return false; }
    var events: u8[>..] = []; var bytes: u8[>..] = [];
    if repo.len == 0 { events.append(str("PROFILE ", app.device_idx, "\n")[..]); }
    viewport(app, events);
    if !simulator_app_process::render(replacement, events[..], bytes, err) ||
       !kui_mobile_runtime::apply_kmob_frame_to_session(app, bytes[..]) {
        simulator_app_process::close(replacement);
        if err.len == 0 { err.append("Invalid KMOB frame from app.k"); }
        return false;
    }
    simulator_app_process::close(process);
    process = replacement;
    app.live_user_mode = true;
    app.reload_gen = mobile_device_ctx::next_reload_gen(app.reload_gen);
    return true;
}

fn inspect(app: const kui_mobile_runtime::MobileAppSession&, controls: simulator_inspection::Control[>..]&) {
    for item in app.semantics {
        simulator_inspection::add(controls, item.label[..], item.id[..], item.role[..], true, item.x, item.y, item.w, item.h);
    }
    // Include visible text runs that have no separate semantic node.
    for label in app.draw_texts {
        if label.text.len == 0 || simulator_inspection::match_control(controls[..], label.text[..], false) >= 0 { continue; }
        simulator_inspection::add(controls, label.text[..], "", "text", true, label.x as! i64, label.y as! i64,
                                  label.max_w as! i64, label.line_h as! i64);
    }
}


fn perform(app: kui_mobile_runtime::MobileAppSession&, process: simulator_app_process::Process&,
           action: const simulator_protocol::Action&, sample: bool, err: u8[>..]&) -> bool {
    let op = action.name[..]; let value = action.value[..];
    var events: u8[>..] = [];
    let previous_orientation = app.orientation;
    let previous_theme = app.dark_mode;
    if op == "rotate" || op == "theme" {
        if op == "rotate" { app.orientation = if value == "landscape" { 1 } else { 0 }; }
        else { app.dark_mode = value == "dark"; }
        viewport(app, events);
    } else if op == "tap" || op == "swipe" {
        events.append(str("TOUCH 0 ", action.x, " ", action.y, " 1\n")[..]);
        if op == "swipe" {
            for step in 1..9 {
                let px = action.x + (action.x2 - action.x) * step / 8;
                let py = action.y + (action.y2 - action.y) * step / 8;
                events.append(str("TOUCH 1 ", px, " ", py, " 1\n")[..]);
            }
            events.append(str("TOUCH 2 ", action.x2, " ", action.y2, " 1\n")[..]);
        } else { events.append(str("TOUCH 2 ", action.x, " ", action.y, " 1\n")[..]); }
    } else if op == "pinch" {
        events.append(str("PINCH ", width(app) / 2, " ", height(app) / 2, " ", action.scale_milli, "\n")[..]);
    } else if op == "type" {
        if !unicode::valid_utf8(value) { err.append("Invalid UTF-8 text"); return false; }
        each_utf8(value) { cp => events.append(str("KEY ", cp, " 0\n")[..]); };
    } else if op == "key" && (value == "backspace" || value == "enter" || value == "escape") {
        events.append(if value == "backspace" { "KEY 0 1\n" } else if value == "enter" { "KEY 13 0\n" } else { "KEY 27 0\n" });
    } else if op == "open_url" {
        if value.len > 127 { err.append("The K app deep link exceeds 127 bytes"); return false; }
        events.append(str("DEEP_LINK ", value, "\n")[..]);
    } else if sample && (op == "home" || op == "back") {
        events.append("HOME\n");
    } else {
        err.append("Action unavailable for this KUI session"); return false;
    }
    var bytes: u8[>..] = [];
    if !simulator_app_process::render(process, events[..], bytes, err) ||
       !kui_mobile_runtime::apply_kmob_frame_to_session(app, bytes[..]) {
        // A timed-out stream may contain an old reply. Never reuse it or
        // replay an input, and leave the previous good frame visible.
        simulator_app_process::close(process);
        app.orientation = previous_orientation; app.dark_mode = previous_theme;
        if err.len == 0 { err.append("Invalid KMOB frame. Reload the K app."); }
        return false;
    }
    app.clock.frame_no += 1;
    kui_mobile_runtime::push_device_log(app, op);
    return true;
}
