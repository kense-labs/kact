// One FIFO per target. No emulator handle, app state or frame is shared with
// another device. A slow SDK command cannot hold the fleet's admission lock.
namespace simulator_worker;

import std;
import os;
import json;
import sync;
import channel;
import text.unicode;
import .session;
import .native;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;
import src.infrastructure.mobile.simulator.tools;
import src.infrastructure.mobile.simulator.android;
import src.infrastructure.mobile.simulator.ios;
import src.infrastructure.mobile.simulator.inspection;
import src.infrastructure.mobile.simulator.app_process;
import src.presentation.mobile.kui_mobile_runtime;
import src.presentation.mobile.simulator.screen;

root struct Runtime {
    app: kui_mobile_runtime::MobileAppSession = kui_mobile_runtime::MobileAppSession { .. },
    process: simulator_app_process::Process = simulator_app_process::Process { .. },
    emulator: i64 = -1,
    owns_ios: bool = false,
    scale: i64 = 1,
}

fn set_size(session: const simulator_session::Session&, w: i64, h: i64) {
    if simulator_policy::valid_point(0, 0, w, h) {
        sync::atomic_i64_store(session.size, w * 65536 + h);
    }
}

fn image(runtime: Runtime&, cache: simulator_screen::Cache&, session: const simulator_session::Session&, options: const simulator_session::Options&,
         out: u8[>..]&, err: u8[>..]&) -> bool {
    let kind = session.device.kind;
    if kind == simulator_protocol::NATIVE {
        let w = simulator_native::width(runtime.app);
        let h = simulator_native::height(runtime.app);
        if !simulator_screen::render(cache, runtime.app, w, h) {
            err.append("Failed to rasterize the KUI screen"); return false;
        }
        out.append(cache.png[..]); return true;
    }
    if !simulator_tools::screenshot(options.tools, kind == simulator_protocol::ANDROID, session.serial[..], out, err) { return false; }
    var w: i64 = 0; var h: i64 = 0;
    if simulator_tools::dimensions(out[..], w, h) && runtime.scale > 0 {
        set_size(session, w / runtime.scale, h / runtime.scale);
    }
    return true;
}

fn start(runtime: Runtime&, cache: simulator_screen::Cache&, session: const simulator_session::Session&, options: const simulator_session::Options&,
         err: u8[>..]&) -> bool {
    let d = session.device;
    if d.kind == simulator_protocol::NATIVE {
        runtime.app.device_idx = d.profile;
        if !simulator_native::reload(runtime.app, runtime.process, options.project[..], options.executable[..], options.build_lock, err) { return false; }
        set_size(session, simulator_native::width(runtime.app), simulator_native::height(runtime.app));
        return true;
    }
    if d.kind == simulator_protocol::ANDROID {
        if !d.booted && !android_simulator::boot(options.tools, d.id[..], session.serial[..], runtime.emulator, err) { return false; }
    } else {
        if !ios_simulator::boot(options.tools, d.id[..], d.booted, runtime.owns_ios, err) { return false; }
    }
    var png: u8[>..] = [];
    if !image(runtime, cache, session, options, png, err) { return false; }
    if d.kind == simulator_protocol::IOS && session.has_input {
        var w: i64 = 0; var h: i64 = 0;
        let pixels = sync::atomic_i64_load(session.size);
        if !ios_simulator::logical_size(options.tools, d.id[..], w, h) || w <= 0 || h <= 0 {
            err.append("AXe did not report a logical display size"); return false;
        }
        let pw = pixels / 65536; let ph = pixels % 65536;
        let scale = (pw + w / 2) / w;
        if scale < 1 || scale > 4 || abs(pw - w * scale) > 3 || abs(ph - h * scale) > 3 {
            err.append("iOS screen and input dimensions disagree"); return false;
        }
        runtime.scale = scale;
        set_size(session, w, h);
    }
    return true;
}

fn stop(runtime: Runtime&, session: const simulator_session::Session&, options: const simulator_session::Options&) -> bool {
    simulator_session::transition(session, simulator_policy::STOPPING);
    simulator_app_process::close(runtime.process);
    android_simulator::stop(runtime.emulator);
    if runtime.owns_ios && !ios_simulator::shutdown(options.tools, session.serial[..]) {
        simulator_session::transition(session, simulator_policy::LIVE);
        return false;
    }
    runtime.owns_ios = false;
    simulator_session::transition(session, simulator_policy::CLOSED);
    return true;
}

fn execute(runtime: Runtime&, cache: simulator_screen::Cache&, session: const simulator_session::Session&, options: const simulator_session::Options&,
           call: const simulator_session::Call&, out: u8[>..]&) -> bool {
    var a = call.action;
    let kind = session.device.kind;
    let native = kind == simulator_protocol::NATIVE;
    let android = kind == simulator_protocol::ANDROID;
    let id = session.serial[..];
    var data: u8[>..] = []; var err: u8[>..] = [];
    if !simulator_session::permitted(session, call) { return simulator_protocol::error(out, "manual_control"); }
    if a.name[..] == "stop" {
        if !stop(runtime, session, options) { return simulator_protocol::error(out, "shutdown_failed"); }
        return simulator_protocol::success(out);
    }
    if a.name[..] == "wait_ready" { return simulator_protocol::success(out); }
    if a.name[..] == "screenshot" || a.name[..] == "preview" {
        if !image(runtime, cache, session, options, data, err) {
            return simulator_protocol::error(out, "frame_failed", err[..]);
        }
        out.append(data[..]); return true;
    }
    let observe = a.name[..] == "tap_and_observe";
    if a.name[..] == "wait_for" {
        let deadline = simulator_session::now_ms() + min(a.timeout_ms, 30000);
        while !is_cancelled() {
            var controls: simulator_inspection::Control[>..] = [];
            err.clear();
            let got = if native { simulator_native::inspect(runtime.app, controls); true }
                      else { simulator_inspection::inspect(options.tools, android, id, controls, err) };
            if got {
                let idx = simulator_inspection::match_control(controls[..], a.value[..], false);
                if idx >= 0 { return simulator_protocol::success(out); }
            }
            if simulator_session::now_ms() >= deadline { break; }
            sleep_ms(250);
        }
        return simulator_protocol::error(out, "control_not_found");
    }
    if a.name[..] == "snapshot" || a.name[..] == "tap_element" || observe {
        var controls: simulator_inspection::Control[>..] = [];
        if native { simulator_native::inspect(runtime.app, controls); }
        else if !simulator_inspection::inspect(options.tools, android, id, controls, err) {
            return simulator_protocol::error(out, "inspection_failed", err[..]);
        }
        if a.name[..] == "snapshot" { simulator_inspection::serialize(controls[..], out); return true; }
        let idx = simulator_inspection::match_control(controls[..], a.value[..], true);
        if idx == -2 { return simulator_protocol::error(out, "ambiguous_control"); }
        if idx < 0 { return simulator_protocol::error(out, "control_not_found"); }
        let item = controls[idx];
        a.name = "tap";
        a.x = simulator_policy::center(item.x, item.width);
        a.y = simulator_policy::center(item.y, item.height);
    }
    let op = a.name[..];
    if op == "tap" || op == "swipe" {
        let size = sync::atomic_i64_load(session.size);
        let width = size / 65536; let height = size % 65536;
        if a.width > 0 && (a.width != width || a.height != height) { return simulator_protocol::error(out, "viewport_changed"); }
        if !simulator_policy::valid_point(a.x, a.y, width, height) ||
           (op == "swipe" && !simulator_policy::valid_point(a.x2, a.y2, width, height)) {
            return simulator_protocol::error(out, "point_outside_screen");
        }
    }
    // Inspection can take seconds. Recheck the takeover epoch at dispatch.
    if !simulator_session::permitted(session, call) { return simulator_protocol::error(out, "manual_control"); }
    var ok = false;
    if native {
        if op == "reload" {
            ok = simulator_native::reload(runtime.app, runtime.process, options.project[..], options.executable[..], options.build_lock, err);
        } else if op == "logs" {
            for line in runtime.app.device_logs { data.append(line[..]); data.push('\n'); }
            for event in runtime.app.gesture_log { data.append(event.detail[..]); data.push('\n'); }
            ok = true;
        } else if op == "profile" {
            data.append(str("KMOB · ", runtime.app.last_draw_ops, " draw operations\n", runtime.app.semantics.len,
                " semantic nodes\n", runtime.app.live_frame_bytes.len, " frame bytes\n", runtime.app.clock.frame_no,
                " frames\n", runtime.app.clock.skipped_idle_frames, " idle skips")[..]);
            ok = true;
        } else {
            ok = simulator_native::perform(runtime.app, runtime.process, a, options.project.len == 0, err);
        }
        if ok && simulator_protocol::writes_device(op) {
            cache.png.clear();
            set_size(session, simulator_native::width(runtime.app), simulator_native::height(runtime.app));
        }
    } else if android {
        ok = android_simulator::perform(options.tools, id, a, data, err);
    } else {
        ok = ios_simulator::perform(options.tools, id, a, data, err);
    }
    if !ok {
        var clean: u8[>..] = [];
        unicode::sanitize_utf8(err[..], clean);
        return simulator_protocol::error(out, "action_failed", unicode::truncate_utf8(clean[..], 1536));
    }
    if simulator_protocol::writes_device(op) { let _ = sync::atomic_i64_fetch_add(session.revision, 1); }
    if observe {
        sleep_ms(160);
        var after: simulator_inspection::Control[>..] = [];
        if native { simulator_native::inspect(runtime.app, after); }
        else if !simulator_inspection::inspect(options.tools, android, id, after, err) {
            out.append("{\"ok\":false,\"error\":\"observation_failed\",\"tapped\":true}"); return false;
        }
        simulator_inspection::serialize(after[..], out);
        return true;
    }
    if op == "check_app" {
        out.append(data[..]); return true;
    }
    if op == "logs" || op == "profile" {
        var clean: u8[>..] = [];
        let off = if data.len > 32768 { data.len - 32768 } else { 0 };
        unicode::sanitize_utf8(data[off..], clean);
        out.append("{\"ok\":true,\"text\":"); json::format_string(out, clean[..]); out.push('}'); return true;
    }
    return simulator_protocol::success(out);
}

thread_fn run(bus: simulator_session::Bus, session: simulator_session::Session,
              options: simulator_session::Options, first: simulator_session::Call) {
    var runtime = Runtime { .. };
    var cache = simulator_screen::Cache { .. };
    var err: u8[>..] = [];
    if start(runtime, cache, session, options, err) {
        simulator_session::transition(session, simulator_policy::LIVE);
        var info: u8[>..] = []; simulator_session::describe(session, info);
        simulator_session::respond(bus, first, info[..], true);
    } else {
        let stopped = stop(runtime, session, options);
        simulator_session::reject(bus, first, if stopped { "start_failed" } else { "shutdown_failed" }, err[..]);
    }
    while sync::atomic_i64_load(session.state) == simulator_policy::LIVE {
        let call, received = channel::recv_blocking(session.jobs);
        if !received {
            if !stop(runtime, session, options) { write_stderr("kmobile: could not shut down owned iOS simulator\n"); }
            break;
        }
        if is_cancelled() || channel::is_closed(session.jobs) {
            simulator_session::reject(bus, call, "studio_closing");
            continue;
        }
        var result: u8[>..] = [];
        let ok = execute(runtime, cache, session, options, call, result);
        simulator_session::respond(bus, call, result[..], ok);
    }
    channel::close(session.jobs);
    // Requests racing with stop must finish and cannot move to a new session.
    while true {
        let queued, status = channel::try_recv(session.jobs);
        if status != 1 { break; }
        simulator_session::reject(bus, queued, "session_closed");
    }
}
