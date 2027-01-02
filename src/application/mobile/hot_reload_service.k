// Application Layer: Pure-K Mobile Hot-Reload & Live User `app.k` KMOB v2 Frame Sync Service.

namespace mobile_hot_reload_service;

import std;
import os;
import json;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.manifest;
import src.domain.mobile.toolchain;
import src.domain.mobile.wire;
import src.infrastructure.mobile.host_exec;
import src.infrastructure.mobile.device_driver;
import src.presentation.mobile.session_model;
import src.presentation.mobile.kui_mobile_runtime;

root struct MobileWatcherState {
    project_dir: u8[..255] = "",
    initialized: bool = false,
    stamps: host_exec::FileStamp[>..] = [],
    pending_change_ms: i64 = 0,
    has_pending_change: bool = false,
    failed_attempts: i32 = 0,
    last_scan_ms: i64 = 0,
    touch_active: bool = false,
}

fn resolve_project_manifest(dir: const u8[:], entry_out: u8[>..]&, name_out: u8[>..]&, bid_out: u8[>..]&) -> bool {
    entry_out.clear(); name_out.clear(); bid_out.clear();
    let base = if dir.len > 0 { dir } else { "." };
    var mf = mobile_manifest_ctx::MobileAppManifest { .. };
    var raw: u8[>..] = [];
    let p_km = str(base, "/kmobile.kcl");
    let p_ka = str(base, "/kact.kcl");
    if file_exists(p_km[..]) && read_file(p_km[..], raw) {
        let _ = mobile_manifest_ctx::parse_manifest_text(raw[..], mf);
    } else if file_exists(p_ka[..]) && read_file(p_ka[..], raw) {
        let _ = mobile_manifest_ctx::parse_manifest_text(raw[..], mf);
    }
    if mf.loaded {
        entry_out.append(mf.entry[..]);
        name_out.append(mf.name[..]);
        bid_out.append(mf.bundle_id[..]);
        return true;
    }
    entry_out.append("app.k");
    return false;
}

fn has_user_mobile_app(dir: const u8[:]) -> bool {
    let base = if dir.len > 0 { dir } else { "." };
    var ent: u8[>..] = []; var nm: u8[>..] = []; var bid: u8[>..] = [];
    let _ = resolve_project_manifest(base, ent, nm, bid);
    if ent.len == 0 { ent.append("app.k"); }
    return file_exists(str(base, "/", ent[..])[..]) &&
           (file_exists(str(base, "/k.kcl")[..]) || file_exists(str(base, "/kact.kcl")[..]) || file_exists(str(base, "/kmobile.kcl")[..]));
}

fn sanitize_mobile_app_name(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    for i in raw.len {
        if out.len >= 40 { break; }
        let c: i32 = raw[i];
        if mobile_toolchain_ctx::is_ascii_alnum(c) || c == 95 || c == 45 {
            out.push(raw[i]);
        } else if c == 32 {
            out.push('_');
        }
    }
    if out.len == 0 || !mobile_toolchain_ctx::is_ascii_alpha(out[0]) {
        out.clear();
        out.append("kui_mobile_app");
    }
}

fn is_mobile_source_file(rel: const u8[:]) -> bool {
    return ends_with(rel, ".k") || ends_with(rel, ".kcl");
}

fn refresh_doctor_state(m: studio_model::StudioModel&) {
    var djson: u8[>..] = [];
    mobile_device_driver::probe_mobile_doctor_json(djson);
    m.mobile.doctor_json = kboot_ddd::clip(djson[..], 511);

    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, err = json::parse(djson[..], nodes, jbuf);
    if err.len > 0 { return; }
    let pct, ok_p = json::as_i64(json::member(root, "readiness_pct"));
    if ok_p { m.mobile.doctor_pct = pct as! i32; }

    let tools_n = json::member(root, "tools");
    let has_k, _ = json::as_bool(json::member(tools_n, "k"));
    m.mobile.doctor_k_ver = if has_k { "k v0.9.3" } else { "" };
    let has_ios, _ = json::as_bool(json::member(tools_n, "ios_sim_sdk"));
    let has_rt, _ = json::as_bool(json::member(tools_n, "ios_sim_runtime"));
    let has_ndk, _ = json::as_bool(json::member(tools_n, "android_ndk"));
    let has_zig, _ = json::as_bool(json::member(tools_n, "zig_cross_fallback"));
    let has_adb, _ = json::as_bool(json::member(tools_n, "adb"));
    m.mobile.doctor_has_ios_sdk = has_ios;
    m.mobile.doctor_has_sim_rt = has_rt;
    m.mobile.doctor_has_ndk = has_ndk;
    m.mobile.doctor_has_zig = has_zig;
    m.mobile.doctor_has_adb = has_adb;
}

fn capture_live_frame_from_bin(m: studio_model::StudioModel&) -> bool {
    if m.mobile.external_bin.len == 0 || !file_exists(m.mobile.external_bin[..]) {
        return false;
    }
    let prof = mobile_device_ctx::profile_for(m.mobile.device_idx);
    let vw = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, m.mobile.orientation);
    let vh = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, m.mobile.orientation);
    var kmob: u8[>..] = [];
    let ok = mobile_device_driver::capture_user_app_kmob_frame(
        m.mobile.external_bin[..], vw, vh, m.mobile.dark_mode,
        m.mobile.reload_gen as! i32, m.mobile.counter,
        m.mobile.pinch_scale_milli, m.mobile.deep_link[..], kmob,
    );
    if !ok { return false; }
    return kui_mobile_runtime::apply_kmob_frame_to_session(m.mobile, kmob[..]);
}

fn rebuild_and_capture_live_frame(m: studio_model::StudioModel&, reason: const u8[:]) -> bool {
    let dir = if m.repo_dir.len > 0 { m.repo_dir[..] } else { "." };
    if !has_user_mobile_app(dir) {
        kui_mobile_runtime::push_device_log(m.mobile, str("[mobile] no app.k in ", dir, " — using built-in KUI preview")[..]);
        return false;
    }
    if mobile_device_ctx::can_app_transition(m.mobile.app_state, mobile_device_ctx::APP_RELOADING) {
        m.mobile.app_state = mobile_device_ctx::APP_RELOADING;
    }
    var ent: u8[>..] = []; var m_nm: u8[>..] = []; var m_bid: u8[>..] = [];
    let loaded_mf = resolve_project_manifest(dir, ent, m_nm, m_bid);
    if ent.len == 0 { ent.append("app.k"); }
    var safe_name: u8[>..] = [];
    sanitize_mobile_app_name(if loaded_mf && m_nm.len > 0 { m_nm[..] } else { m.mobile.app_name[..] }, safe_name);
    let bid = if loaded_mf && mobile_toolchain_ctx::validate_bundle_id(m_bid[..]) {
        m_bid[..]
    } else if mobile_toolchain_ctx::validate_bundle_id(m.mobile.bundle_id[..]) {
        m.mobile.bundle_id[..]
    } else {
        "dev.kense.mobile"
    };
    m.mobile.app_name = kboot_ddd::clip(safe_name[..], 63);
    m.mobile.bundle_id = kboot_ddd::clip(bid, 95);
    var out_bin: u8[>..] = [];
    var build_log: u8[>..] = [];
    let ok_build = mobile_device_driver::build_mobile_artifact(
        dir, ent[..], safe_name[..], bid, "native", out_bin, build_log,
    );
    if !ok_build {
        m.mobile.app_state = mobile_device_ctx::APP_ERROR;
        let err_msg = if build_log.len > 0 { build_log[..] } else { "k build app.k failed" };
        m.mobile.last_build_error = kboot_ddd::clip(err_msg, 255);
        kui_mobile_runtime::push_device_log(m.mobile, str("[err] ", reason, ": ", kboot_ddd::clip(err_msg, 96)[..])[..]);
        kui_mobile_runtime::push_gesture_event(m.mobile, "error", 0, 0, 0, 0, 1000, str("build err (gen #", m.mobile.reload_gen, " kept)")[..]);
        return false;
    }
    m.mobile.external_bin = kboot_ddd::clip(out_bin[..], 255);
    m.mobile.last_build_artifact = kboot_ddd::clip(out_bin[..], 255);
    m.mobile.last_build_target = "native";
    m.mobile.reload_gen = mobile_device_ctx::next_reload_gen(m.mobile.reload_gen);
    if !capture_live_frame_from_bin(m) {
        m.mobile.app_state = mobile_device_ctx::APP_ERROR;
        m.mobile.last_build_error = "failed capturing KMOB frame from user app binary";
        kui_mobile_runtime::push_device_log(m.mobile, "[err] KMOB frame capture failed");
        return false;
    }
    m.mobile.live_user_mode = true;
    m.mobile.app_state = mobile_device_ctx::APP_RUNNING;
    m.mobile.last_build_error = "";
    kui_mobile_runtime::push_device_log(
        m.mobile,
        str("[ok] ", reason, " -> gen #", m.mobile.reload_gen, " (", m.mobile.last_draw_ops, " ops, ", m.mobile.semantics.len, " sems)")[..],
    );
    kui_mobile_runtime::push_gesture_event(
        m.mobile, "reload", 0, 0, 0, 0, 1000,
        str("live ", reason, " gen #", m.mobile.reload_gen)[..],
    );
    return true;
}

fn build_target_artifact(m: studio_model::StudioModel&, target: const u8[:],
                         artifact_out: u8[>..]&, log_out: u8[>..]&) -> bool {
    let dir = if m.repo_dir.len > 0 { m.repo_dir[..] } else { "." };
    if !has_user_mobile_app(dir) {
        log_out.clear();
        log_out.append("no mobile app.k found in workspace directory");
        kui_mobile_runtime::push_device_log(m.mobile, str("[build:", target, "] no app.k in ", dir)[..]);
        return false;
    }
    var ent: u8[>..] = []; var m_nm: u8[>..] = []; var m_bid: u8[>..] = [];
    let loaded_mf = resolve_project_manifest(dir, ent, m_nm, m_bid);
    if ent.len == 0 { ent.append("app.k"); }
    var safe_name: u8[>..] = [];
    sanitize_mobile_app_name(if loaded_mf && m_nm.len > 0 { m_nm[..] } else { m.mobile.app_name[..] }, safe_name);
    let bid = if loaded_mf && mobile_toolchain_ctx::validate_bundle_id(m_bid[..]) {
        m_bid[..]
    } else if mobile_toolchain_ctx::validate_bundle_id(m.mobile.bundle_id[..]) {
        m.mobile.bundle_id[..]
    } else {
        "dev.kense.mobile"
    };
    m.mobile.app_name = kboot_ddd::clip(safe_name[..], 63);
    m.mobile.bundle_id = kboot_ddd::clip(bid, 95);
    let ok = mobile_device_driver::build_mobile_artifact(
        dir, ent[..], safe_name[..], bid, target, artifact_out, log_out,
    );
    m.mobile.last_build_target = kboot_ddd::clip(target, 31);
    if ok {
        m.mobile.last_build_artifact = kboot_ddd::clip(artifact_out[..], 255);
        m.mobile.last_build_error = "";
        kui_mobile_runtime::push_device_log(m.mobile, str("[build:", target, "] OK -> ", kboot_ddd::clip(artifact_out[..], 80)[..])[..]);
    } else {
        m.mobile.last_build_error = kboot_ddd::clip(log_out[..], 255);
        kui_mobile_runtime::push_device_log(m.mobile, str("[build:", target, "] FAIL: ", kboot_ddd::clip(log_out[..], 80)[..])[..]);
    }
    return ok;
}

fn tick_hot_reload(ws: MobileWatcherState&, m: studio_model::StudioModel&, now_ms: i64) -> bool {
    if !m.mobile.watch_enabled { return false; }
    let dir = if m.repo_dir.len > 0 { m.repo_dir[..] } else { "." };
    if !has_user_mobile_app(dir) { return false; }
    if !ws.initialized || ws.project_dir[..] != dir {
        ws.project_dir = kboot_ddd::clip(dir, 255);
        host_exec::scan_mobile_sources(dir, ws.stamps);
        ws.initialized = true;
        ws.has_pending_change = false;
        ws.last_scan_ms = now_ms;
        return false;
    }
    if now_ms - ws.last_scan_ms >= 350 {
        ws.last_scan_ms = now_ms;
        var curr: host_exec::FileStamp[>..] = [];
        host_exec::scan_mobile_sources(dir, curr);
        var changed: u8[..255][>..] = [];
        host_exec::diff_snapshots(ws.stamps[..], curr[..], changed);
        if changed.len > 0 {
            var has_k_src = false;
            for i in changed.len {
                if is_mobile_source_file(changed[i][..]) { has_k_src = true; break; }
            }
            ws.stamps.clear();
            for i in curr.len { ws.stamps.push(curr[i]); }
            if has_k_src {
                ws.has_pending_change = true;
                ws.pending_change_ms = now_ms;
            }
        }
    }
    if !ws.has_pending_change { return false; }
    let elapsed_raw = now_ms - ws.pending_change_ms;
    let elapsed: i32 = if elapsed_raw < 0 { 0 } else if elapsed_raw > 86400000 { 86400000 } else { elapsed_raw as! i32 };
    let db_ms = mobile_toolchain_ctx::reload_backoff_ms(ws.failed_attempts);
    let st = if m.mobile.app_state >= 0 && m.mobile.app_state <= 4 { m.mobile.app_state } else { 2 };
    if !mobile_toolchain_ctx::hot_reload_should_fire(elapsed, db_ms, st, ws.touch_active) {
        return false;
    }
    ws.has_pending_change = false;
    let ok = rebuild_and_capture_live_frame(m, "watch_reload");
    if ok {
        ws.failed_attempts = 0;
    } else if ws.failed_attempts < 5 {
        ws.failed_attempts += 1;
    }
    return true;
}
