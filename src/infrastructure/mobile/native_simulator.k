// Infrastructure Layer: Pure-K KMobile app-level simulator.
// This path owns the virtual device session, event replay, KMOB frame decoding,
// and optional KGPUI snapshot. It never calls simctl, adb, CoreSimulator, or
// the Android Emulator. Platform kernels and official simulators remain optional
// separate deployment targets.

namespace mobile_native_simulator;

import std;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.toolchain;
import src.domain.mobile.simulator.receipt;
import src.domain.mobile.replay;
import src.application.mobile.hot_reload_service;
import src.presentation.mobile.session_model;
import src.presentation.mobile.kui_mobile_runtime;
import os;
import src.presentation.mobile.simulator.screen;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let c = s[i];
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c >= 32 && c < 127 { out.push(c); }
    }
}

fn run_native_simulator(repo_dir: const u8[:], platform: const u8[:], device_slug: const u8[:],
                        out_png: const u8[:], tap_x: i32, tap_y: i32, pinch_milli: i32,
                        keyboard: bool, frames: i32, swipe_x1: i32, swipe_y1: i32,
                        swipe_x2: i32, swipe_y2: i32, deep_link: const u8[:], landscape: bool,
                        out_json: u8[>..]&, err_out: u8[>..]&) -> bool {
    out_json.clear();
    err_out.clear();
    if platform != "ios" && platform != "android" {
        err_out.append("platform must be ios or android");
        return false;
    }

    var slug: u8[..31] = if device_slug.len > 0 { kboot_ddd::clip(device_slug, 31) } else {
        if platform == "android" { "pixel-9-pro" } else { "iphone-16-pro" }
    };
    let idx = mobile_device_ctx::device_idx_from_slug(slug[..]);
    let profile = mobile_device_ctx::profile_for(idx);
    if (platform == "android" && profile.platform != mobile_device_ctx::PLATFORM_ANDROID) ||
       (platform == "ios" && profile.platform != mobile_device_ctx::PLATFORM_IOS) {
        err_out.append("device slug does not match platform");
        return false;
    }

    var m = studio_model::StudioModel { .. };
    m.repo_dir = kboot_ddd::clip(repo_dir, 255);
    m.mobile.device_idx = idx;
    m.mobile.orientation = if landscape { mobile_device_ctx::ORIENT_LANDSCAPE } else { mobile_device_ctx::ORIENT_PORTRAIT };
    if deep_link.len > 0 {
        if !mobile_toolchain_ctx::validate_deep_link(deep_link) {
            err_out.append("invalid deep link");
            return false;
        }
        m.mobile.deep_link = kboot_ddd::clip(deep_link, 127);
    }
    m.mobile.app_name = if platform == "android" { "KMobile Android Native Simulator" } else { "KMobile iOS Native Simulator" };
    m.mobile.bundle_id = if platform == "android" { "dev.kense.kmobile.android-sim" } else { "dev.kense.kmobile.ios-sim" };

    let has_app = mobile_hot_reload_service::has_user_mobile_app(repo_dir);
    if has_app {
        if !mobile_hot_reload_service::rebuild_and_capture_live_frame(m, "pure_k_simulator_start") {
            err_out.append(if m.mobile.last_build_error.len > 0 { m.mobile.last_build_error[..] } else { "Pure-K app frame capture failed" });
            return false;
        }
    } else {
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
    }

    // Event dispatch updates the logical KUI state immediately. Live app frame
    // capture is deferred until the batch completes because each capture runs
    // the external Pure-K executable and decodes a KMOB frame.
    var live_frame_dirty = false;
    if keyboard {
        m.mobile.keyboard_open = true;
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
    }
    if tap_x >= 0 && tap_y >= 0 {
        kui_mobile_runtime::dispatch_touch_tap(m.mobile, tap_x, tap_y);
        if m.mobile.live_user_mode { live_frame_dirty = true; }
    }
    if pinch_milli > 0 {
        kui_mobile_runtime::dispatch_touch_pinch(m.mobile, profile.width_pt / 2, profile.height_pt / 3, pinch_milli);
        if m.mobile.live_user_mode { live_frame_dirty = true; }
    }
    if swipe_x1 >= 0 && swipe_y1 >= 0 && swipe_x2 >= 0 && swipe_y2 >= 0 {
        kui_mobile_runtime::dispatch_touch_swipe(m.mobile, swipe_x1, swipe_y1, swipe_x2, swipe_y2, 8);
        if m.mobile.live_user_mode { live_frame_dirty = true; }
    }
    if live_frame_dirty {
        let _ = mobile_hot_reload_service::capture_live_frame_from_bin(m);
    }

    let frame_count = mobile_toolchain_ctx::clamp_native_simulator_frames(frames);
    for _ in frame_count { let _ = kui_mobile_runtime::step_mobile_frame(m.mobile, 16, false); }

    var sc = simulator_screen::Cache { .. };
    let w_px: i64 = if landscape { profile.height_pt } else { profile.width_pt };
    let h_px: i64 = if landscape { profile.width_pt } else { profile.height_pt };
    if out_png.len > 0 && (!simulator_screen::render(sc, m.mobile, w_px, h_px) || !write_file(out_png, sc.png[..])) {
        err_out.append("failed to capture Pure-K simulator snapshot");
        return false;
    }

    var replay = mobile_replay_ctx::ReplayTrace { .. };
    mobile_simulator_receipt_ctx::build_replay_trace(
        platform, slug[..], tap_x, tap_y, pinch_milli, keyboard, frame_count,
        swipe_x1, swipe_y1, swipe_x2, swipe_y2, deep_link, landscape,
        m.mobile.clock.frame_no, m.mobile.clock.timestamp_ms,
        kui_mobile_runtime::session_frame_digest(m.mobile), replay,
    );

    out_json.append("{\"ok\":true,\"engine\":\"k-native-simulator\",\"platform\":\"");
    out_json.append(platform);
    out_json.append("\",\"device\":\""); out_json.append(slug[..]);
    out_json.append("\",\"official_simulator\":false,\"pure_k_session\":true,\"live_user_mode\":");
    out_json.append(if m.mobile.live_user_mode { "true" } else { "false" });
    out_json.append(",\"app_state\":\""); out_json.append(mobile_device_ctx::app_state_name(m.mobile.app_state));
    out_json.append("\",\"frame_bytes\":"); out_json.append(str(m.mobile.live_frame_bytes.len)[..]);
    out_json.append(",\"draw_ops\":"); out_json.append(str(m.mobile.last_draw_ops)[..]);
    out_json.append(",\"semantics\":"); out_json.append(str(m.mobile.semantics.len)[..]);
    out_json.append(",\"counter\":"); out_json.append(str(m.mobile.counter)[..]);
    out_json.append(",\"reload_gen\":"); out_json.append(str(m.mobile.reload_gen)[..]);
    out_json.append(",\"orientation\":\""); out_json.append(if landscape { "landscape" } else { "portrait" });
    out_json.append("\",\"deep_link\":\""); jesc(out_json, m.mobile.deep_link[..]);
    out_json.append("\""); out_json.append(",\"gesture\":\""); jesc(out_json, m.mobile.last_gesture[..]);
    out_json.append("\",\"replay\":{\"schemaVersion\":1,\"eventCount\":");
    out_json.append(str(replay.events.len)[..]);
    out_json.append(",\"rollingHash\":"); out_json.append(str(replay.rolling_hash)[..]);
    out_json.append(",\"dropped\":"); out_json.append(str(replay.dropped)[..]);
    out_json.append(",\"frameHash\":"); out_json.append(str(m.mobile.clock.last_frame_hash)[..]);
    out_json.append("},\"performance\":{\"frameNo\":");
    out_json.append(str(m.mobile.clock.frame_no)[..]);
    out_json.append(",\"timestampMs\":"); out_json.append(str(m.mobile.clock.timestamp_ms)[..]);
    out_json.append(",\"idleSkippedFrames\":"); out_json.append(str(m.mobile.clock.skipped_idle_frames)[..]);
    out_json.append(",\"simulatedDurationMs\":");
    out_json.append(str(m.mobile.clock.timestamp_ms)[..]);
    out_json.append("}");
    out_json.append(",\"snapshot\":\""); jesc(out_json, out_png);
    out_json.append("\"}\n");
    return true;
}
