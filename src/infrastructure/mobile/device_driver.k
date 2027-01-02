// Infrastructure Layer: Real Pure-K Mobile Device Drivers (iOS Simulator `xcrun simctl`,
// Android `adb`, KUI+KGPUI External App Process IPC, Mobile Scaffolder & Native/iOS-Sim/Android Packager).
// Zero mocks: every host probe, build, and simulator call executes real OS toolchains with strict timeouts.

namespace mobile_device_driver;

import std;
import os;
import .host_exec;
import json;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.toolchain;
import src.domain.mobile.wire;
import src.domain.mobile.manifest;
import .ios_builder;
import .android_builder;
import .usbmux_driver;
import .fast_runtime;

struct MobileBuildOpts {
    version_name: u8[..31] = "",
    version_code: i32 = 0,
    abis_csv: u8[..63] = "",
    release_mode: bool = false,
    keystore_path: u8[..255] = "",
    key_alias: u8[..63] = "",
    sign_identity: u8[..127] = "",
    provisioning_profile: u8[..255] = "",
    entitlements_path: u8[..255] = "",
}

fn find_android_bin(name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if host_exec::find_bin(name, out) { return true; }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p1 = str(home[..], "/Library/Android/sdk/platform-tools/", name);
        if file_exists(p1[..]) { out.append(p1[..]); return true; }
        let p2 = str(home[..], "/Android/Sdk/platform-tools/", name);
        if file_exists(p2[..]) { out.append(p2[..]); return true; }
    }
    var sdk: u8[>..] = [];
    if env("ANDROID_HOME", sdk) && sdk.len > 0 {
        let p3 = str(sdk[..], "/platform-tools/", name);
        if file_exists(p3[..]) { out.append(p3[..]); return true; }
    }
    return false;
}

// Pluggable Linux `isim` / `x86sim` iOS Simulator binary lookup (inspired by aurora-silicon/isim).
fn find_isim_bin(out: u8[>..]&) -> bool {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_ISIM_BIN", env_p) && env_p.len > 0 && file_exists(env_p[..]) {
        out.append(env_p[..]);
        return true;
    }
    if host_exec::find_bin("isim", out) { return true; }
    if host_exec::find_bin("x86sim", out) { return true; }
    return false;
}

// Probe Linux `isim` / `x86sim` virtual iOS devices if installed.
fn probe_isim_devices(devices_out: mobile_device_ctx::HostMobileDevice[>..]&, note_out: u8[>..]&) -> bool {
    note_out.clear();
    var isim_p: u8[>..] = [];
    if !find_isim_bin(isim_p) {
        note_out.append("isim not installed");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "list");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(isim_p[..], args[..], "", sout, serr, 3000);
    if rc != 0 {
        note_out.append("isim probe failed");
        return false;
    }
    devices_out.push(mobile_device_ctx::HostMobileDevice {
        platform: mobile_device_ctx::PLATFORM_IOS,
        udid: "isim-linux-default",
        name: "Linux iOS Simulator (isim)",
        runtime: "isim-linux",
        state: "Ready",
    });
    note_out.append("isim ok");
    return true;
}

// Probe real macOS iOS Simulators via `xcrun simctl list devices available -j` (strict 3.5s timeout),
// plus native `/var/run/usbmuxd` physical USB iOS devices and Linux `isim` fallback.
fn probe_ios_simulators(devices_out: mobile_device_ctx::HostMobileDevice[>..]&, note_out: u8[>..]&) -> bool {
    note_out.clear();
    let usb_added = mobile_usbmux_driver::append_usb_host_devices(devices_out);
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) {
        var isim_note: u8[>..] = [];
        if probe_isim_devices(devices_out, isim_note) {
            note_out.append(isim_note[..]);
            return true;
        }
        if usb_added > 0 {
            note_out.append(str("usbmuxd ok (", usb_added, " USB iOS devices)")[..]);
            return true;
        }
        note_out.append("xcrun unavailable (non-macOS or Xcode Command Line Tools not installed)");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "simctl");
    host_exec::push_arg(args, "list");
    host_exec::push_arg(args, "devices");
    host_exec::push_arg(args, "available");
    host_exec::push_arg(args, "-j");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(xcrun_p[..], args[..], "", sout, serr, 3500);
    if rc != 0 || sout.len == 0 {
        note_out.append("xcrun simctl unavailable or CoreSimulator timed out");
        return false;
    }
    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, jerr = json::parse(sout[..], nodes, jbuf);
    if jerr.len > 0 {
        note_out.append("failed parsing simctl JSON");
        return false;
    }
    let devs = json::member(root, "devices");
    if !devs { return true; }
    var rt = devs.first;
    while rt {
        let rt_key = rt.key;
        var short_rt = rt_key;
        let idx = find(rt_key, "SimRuntime.");
        if idx >= 0 && idx + 11 < rt_key.len { short_rt = rt_key[idx + 11..]; }
        var item = rt.first;
        while item {
            let nm, ok_n = json::as_string(json::member(item, "name"));
            let udid, ok_u = json::as_string(json::member(item, "udid"));
            let st, _ = json::as_string(json::member(item, "state"));
            if ok_n && ok_u && nm.len > 0 && udid.len > 0 && devices_out.len < 24 {
                devices_out.push(mobile_device_ctx::HostMobileDevice {
                    platform: mobile_device_ctx::PLATFORM_IOS,
                    udid: kboot_ddd::clip(udid, 63),
                    name: kboot_ddd::clip(nm, 63),
                    runtime: kboot_ddd::clip(short_rt, 47),
                    state: kboot_ddd::clip(if st.len > 0 { st } else { "Shutdown" }, 23),
                });
            }
            item .= item.next;
        }
        rt .= rt.next;
    }
    note_out.append("xcrun simctl ok");
    return true;
}

// Probe real Android devices & emulators via `adb devices -l`.
fn probe_android_devices(devices_out: mobile_device_ctx::HostMobileDevice[>..]&, note_out: u8[>..]&) -> bool {
    note_out.clear();
    var adb_p: u8[>..] = [];
    if !find_android_bin("adb", adb_p) {
        note_out.append("adb not found (install Android SDK platform-tools)");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "devices");
    host_exec::push_arg(args, "-l");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(adb_p[..], args[..], "", sout, serr, 2500);
    if rc != 0 {
        note_out.append("adb devices failed");
        return false;
    }
    var pos: i64 = 0;
    while pos < sout.len {
        let nl = find(sout[pos..], "\n");
        let end = if nl >= 0 { pos + nl } else { sout.len };
        let line = trim(sout[pos..end]);
        pos = end + 1;
        if line.len == 0 || starts_with(line, "List of devices") || starts_with(line, "*") { continue; }
        var sp: i64 = -1;
        for li in line.len {
            if line[li] == ' ' || line[li] == '\t' { sp = li; break; }
        }
        if sp <= 0 { continue; }
        let serial = line[..sp];
        let rest = trim(line[sp + 1..]);
        var sp2: i64 = -1;
        for ri in rest.len {
            if rest[ri] == ' ' || rest[ri] == '\t' { sp2 = ri; break; }
        }
        let st = if sp2 > 0 { rest[..sp2] } else { rest };
        var model_name = serial;
        let mi = find(rest, "model:");
        if mi >= 0 {
            let tail = rest[mi + 6..];
            let msp = find(tail, " ");
            model_name = if msp > 0 { tail[..msp] } else { tail };
        }
        devices_out.push(mobile_device_ctx::HostMobileDevice {
            platform: mobile_device_ctx::PLATFORM_ANDROID,
            udid: kboot_ddd::clip(serial, 63),
            name: kboot_ddd::clip(model_name, 63),
            runtime: "Android ADB",
            state: kboot_ddd::clip(st, 23),
        });
    }
    note_out.append("adb ok");
    return true;
}

fn boot_ios_simulator(udid: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(udid) { msg_out.append("invalid simulator UDID"); return false; }
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) {
        msg_out.append("xcrun unavailable");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "simctl");
    host_exec::push_arg(args, "boot");
    host_exec::push_arg(args, udid);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(xcrun_p[..], args[..], "", sout, serr, 8000);
    if rc == 0 || find(serr[..], "Booted") >= 0 {
        msg_out.append(str("booted iOS simulator ", udid)[..]);
        return true;
    }
    msg_out.append(trim(if serr.len > 0 { serr[..] } else { sout[..] }));
    return false;
}

fn open_url_ios_simulator(udid: const u8[:], url: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(udid) { msg_out.append("invalid simulator UDID"); return false; }
    if !mobile_toolchain_ctx::validate_deep_link(url) { msg_out.append("invalid deep link url"); return false; }
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) {
        msg_out.append("xcrun unavailable");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "simctl");
    host_exec::push_arg(args, "openurl");
    host_exec::push_arg(args, udid);
    host_exec::push_arg(args, url);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(xcrun_p[..], args[..], "", sout, serr, 5000);
    if rc == 0 {
        msg_out.append(str("opened ", url, " on ", udid)[..]);
        return true;
    }
    msg_out.append(trim(serr[..]));
    return false;
}

fn screenshot_ios_simulator(udid: const u8[:], out_png: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(udid) { msg_out.append("invalid simulator UDID"); return false; }
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) {
        msg_out.append("xcrun unavailable");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "simctl");
    host_exec::push_arg(args, "io");
    host_exec::push_arg(args, udid);
    host_exec::push_arg(args, "screenshot");
    host_exec::push_arg(args, out_png);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(xcrun_p[..], args[..], "", sout, serr, 8000);
    if rc == 0 && file_exists(out_png) {
        msg_out.append(str("saved simulator screenshot ", out_png)[..]);
        return true;
    }
    msg_out.append(trim(serr[..]));
    return false;
}

fn has_ios_sim_runtime() -> bool {
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) { return false; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "simctl");
    host_exec::push_arg(args, "list");
    host_exec::push_arg(args, "runtimes");
    host_exec::push_arg(args, "available");
    host_exec::push_arg(args, "-j");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(xcrun_p[..], args[..], "", sout, serr, 3500) != 0 { return false; }
    return find(sout[..], "SimRuntime.iOS") >= 0;
}

fn install_and_launch_ios_simulator(udid: const u8[:], app_bundle: const u8[:], bundle_id: const u8[:],
                                    deep_link: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(udid) { msg_out.append("invalid simulator UDID"); return false; }
    if !mobile_toolchain_ctx::validate_bundle_id(bundle_id) { msg_out.append("invalid bundle_id"); return false; }
    if !file_exists(str(app_bundle, "/Info.plist")[..]) { msg_out.append("app bundle missing Info.plist"); return false; }
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) { msg_out.append("xcrun unavailable"); return false; }
    var boot_m: u8[>..] = [];
    let _ = boot_ios_simulator(udid, boot_m);

    var iargs: u8[>..] = [];
    host_exec::push_arg(iargs, "simctl"); host_exec::push_arg(iargs, "install");
    host_exec::push_arg(iargs, udid); host_exec::push_arg(iargs, app_bundle);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(xcrun_p[..], iargs[..], "", sout, serr, 20000) != 0 {
        msg_out.append("simctl install failed: "); msg_out.append(trim(serr[..]));
        return false;
    }

    var largs: u8[>..] = [];
    host_exec::push_arg(largs, "simctl"); host_exec::push_arg(largs, "launch");
    host_exec::push_arg(largs, udid); host_exec::push_arg(largs, bundle_id);
    sout.clear(); serr.clear();
    if host_exec::run_bin(xcrun_p[..], largs[..], "", sout, serr, 15000) != 0 {
        msg_out.append("simctl launch failed: "); msg_out.append(trim(serr[..]));
        return false;
    }
    if deep_link.len > 0 && mobile_toolchain_ctx::validate_deep_link(deep_link) {
        var om: u8[>..] = [];
        let _ = open_url_ios_simulator(udid, deep_link, om);
    }
    msg_out.append(str("installed & launched ", bundle_id, " on iOS simulator ", udid)[..]);
    return true;
}

fn install_and_launch_android(serial: const u8[:], apk_path: const u8[:], app_id: const u8[:],
                              deep_link: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(serial) { msg_out.append("invalid adb serial"); return false; }
    if !mobile_toolchain_ctx::validate_bundle_id(app_id) { msg_out.append("invalid Android app_id"); return false; }
    if !file_exists(apk_path) { msg_out.append("APK file not found"); return false; }
    var adb_p: u8[>..] = [];
    if !find_android_bin("adb", adb_p) { msg_out.append("adb not found"); return false; }

    var iargs: u8[>..] = [];
    host_exec::push_arg(iargs, "-s"); host_exec::push_arg(iargs, serial);
    host_exec::push_arg(iargs, "install"); host_exec::push_arg(iargs, "-r"); host_exec::push_arg(iargs, apk_path);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(adb_p[..], iargs[..], "", sout, serr, 30000) != 0 {
        msg_out.append("adb install failed: "); msg_out.append(trim(serr[..]));
        return false;
    }

    var largs: u8[>..] = [];
    host_exec::push_arg(largs, "-s"); host_exec::push_arg(largs, serial);
    host_exec::push_arg(largs, "shell"); host_exec::push_arg(largs, "am"); host_exec::push_arg(largs, "start");
    if deep_link.len > 0 && mobile_toolchain_ctx::validate_deep_link(deep_link) {
        host_exec::push_arg(largs, "-a"); host_exec::push_arg(largs, "android.intent.action.VIEW");
        let q_url = str("'", deep_link, "'");
        host_exec::push_arg(largs, "-d"); host_exec::push_arg(largs, q_url[..]);
    } else {
        var pkg_dot: u8[>..] = []; var pkg_dir: u8[>..] = []; var jni_p: u8[>..] = [];
        let comp = if mobile_manifest_ctx::bundle_id_to_java_pkg(app_id, pkg_dot, pkg_dir, jni_p) {
            str(pkg_dot[..], "/", pkg_dot[..], ".KMobileActivity")
        } else {
            str(app_id, "/dev.kense.mobile.KActMobileActivity")
        };
        host_exec::push_arg(largs, "-n"); host_exec::push_arg(largs, comp[..]);
    }
    sout.clear(); serr.clear();
    if host_exec::run_bin(adb_p[..], largs[..], "", sout, serr, 15000) != 0 {
        msg_out.append("adb am start failed: "); msg_out.append(trim(serr[..]));
        return false;
    }
    msg_out.append(str("installed & launched ", app_id, " on Android device ", serial)[..]);
    return true;
}

fn screenshot_android(serial: const u8[:], out_png: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(serial) { msg_out.append("invalid adb serial"); return false; }
    var adb_p: u8[>..] = [];
    if !find_android_bin("adb", adb_p) { msg_out.append("adb not found"); return false; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-s"); host_exec::push_arg(args, serial);
    host_exec::push_arg(args, "exec-out"); host_exec::push_arg(args, "screencap"); host_exec::push_arg(args, "-p");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(adb_p[..], args[..], "", sout, serr, 10000) != 0 || sout.len < 64 || !mobile_toolchain_ctx::has_png_magic(sout[..]) {
        msg_out.append("adb screencap failed or returned non-PNG payload");
        return false;
    }
    if !write_file(out_png, sout[..]) { msg_out.append("failed writing png"); return false; }
    msg_out.append(str("saved Android screenshot ", out_png)[..]);
    return true;
}

fn open_url_android(serial: const u8[:], url: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_toolchain_ctx::validate_udid(serial) { msg_out.append("invalid adb serial"); return false; }
    if !mobile_toolchain_ctx::validate_deep_link(url) { msg_out.append("invalid deep link url"); return false; }
    var adb_p: u8[>..] = [];
    if !find_android_bin("adb", adb_p) { msg_out.append("adb not found"); return false; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-s"); host_exec::push_arg(args, serial);
    host_exec::push_arg(args, "shell"); host_exec::push_arg(args, "am"); host_exec::push_arg(args, "start");
    host_exec::push_arg(args, "-a"); host_exec::push_arg(args, "android.intent.action.VIEW");
    let q_url = str("'", url, "'");
    host_exec::push_arg(args, "-d"); host_exec::push_arg(args, q_url[..]);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(adb_p[..], args[..], "", sout, serr, 8000) != 0 {
        msg_out.append("adb open url failed");
        return false;
    }
    msg_out.append(str("opened ", url, " on Android ", serial)[..]);
    return true;
}

fn fetch_device_logs(plat: const u8[:], udid: const u8[:], lines: i32, out_logs: u8[>..]&, err_out: u8[>..]&) -> bool {
    out_logs.clear();
    err_out.clear();
    if !mobile_toolchain_ctx::validate_udid(udid) { err_out.append("invalid device udid/serial"); return false; }
    let lim = if lines < 1 { 80 } else if lines > 2000 { 2000 } else { lines };
    if plat == "android" {
        var adb_p: u8[>..] = [];
        if !find_android_bin("adb", adb_p) { err_out.append("adb not found"); return false; }
        var args: u8[>..] = [];
        host_exec::push_arg(args, "-s"); host_exec::push_arg(args, udid);
        host_exec::push_arg(args, "logcat"); host_exec::push_arg(args, "-d");
        host_exec::push_arg(args, "-t"); host_exec::push_arg(args, str(lim)[..]);
        return host_exec::run_bin(adb_p[..], args[..], "", out_logs, err_out, 10000) == 0;
    }
    var xcrun_p: u8[>..] = [];
    if !host_exec::find_bin("xcrun", xcrun_p) { err_out.append("xcrun unavailable"); return false; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "simctl"); host_exec::push_arg(args, "spawn");
    host_exec::push_arg(args, udid); host_exec::push_arg(args, "log");
    host_exec::push_arg(args, "show"); host_exec::push_arg(args, "--style"); host_exec::push_arg(args, "compact");
    host_exec::push_arg(args, "--last"); host_exec::push_arg(args, "30s");
    var full_logs: u8[>..] = [];
    if host_exec::run_bin(xcrun_p[..], args[..], "", full_logs, err_out, 10000) != 0 { return false; }
    // Respect `lim` by keeping at most the last `lim` newline-delimited lines
    var nl_cnt: i32 = 0;
    var cut: i64 = 0;
    var idx: i64 = full_logs.len - 1;
    while idx >= 0 {
        if full_logs[idx] == '\n' {
            nl_cnt += 1;
            if nl_cnt > lim { cut = idx + 1; break; }
        }
        idx -= 1;
    }
    out_logs.append(full_logs[cut..]);
    return true;
}

// Comprehensive iOS & Android Mobile Toolchain Doctor (`kact mobile doctor --json`)
fn probe_mobile_doctor_json(out: u8[>..]&) {
    out.clear();
    var k_p: u8[>..] = []; let has_k = host_exec::find_bin("k", k_p);
    var xc_p: u8[>..] = []; let has_xc = host_exec::find_bin("xcrun", xc_p);
    var sim_sdk: u8[>..] = []; let has_sim_sdk = mobile_ios_builder::resolve_ios_sdk_path("iphonesimulator", sim_sdk);
    var dev_sdk: u8[>..] = []; let has_dev_sdk = mobile_ios_builder::resolve_ios_sdk_path("iphoneos", dev_sdk);
    let has_sim_rt = has_ios_sim_runtime();
    var sign_p: u8[>..] = []; let has_sign = host_exec::find_bin("codesign", sign_p);
    var ndk_p: u8[>..] = []; let has_ndk = mobile_android_builder::find_ndk_clang(ndk_p);
    var bt_p: u8[>..] = []; let has_bt = mobile_android_builder::find_android_build_tool("aapt2", bt_p);
    var adb_p: u8[>..] = []; let has_adb = find_android_bin("adb", adb_p);
    var gr_p: u8[>..] = []; let has_gradle = mobile_android_builder::find_gradle_bin(gr_p);
    var zig_p: u8[>..] = []; let has_zig = host_exec::find_bin("zig", zig_p);
    var isim_p: u8[>..] = []; let has_isim = find_isim_bin(isim_p);
    var buid_tmp: u8[>..] = []; let has_usbmux = mobile_usbmux_driver::read_buid(buid_tmp);
    var knix_p: u8[>..] = []; let has_knix = mobile_fast_runtime::find_knix_bin(knix_p);
    var krun_p: u8[>..] = []; let has_krun = mobile_fast_runtime::find_krun_bin(krun_p);
    var kvmm_p: u8[>..] = []; let has_kvmm = mobile_fast_runtime::find_kvmm_bin(kvmm_p);
    let score = mobile_toolchain_ctx::doctor_readiness_pct_bool(has_k, has_sim_sdk, has_sim_rt, has_ndk || has_zig, has_adb);

    out.append("{\"ok\":true,\"engine\":\"kui+kgpui\",\"readiness_pct\":");
    out.append(str(score)[..]);
    out.append(",\"tools\":{");
    out.append("\"k\":"); out.append(if has_k { "true" } else { "false" });
    out.append(",\"xcrun\":"); out.append(if has_xc { "true" } else { "false" });
    out.append(",\"ios_sim_sdk\":"); out.append(if has_sim_sdk { "true" } else { "false" });
    out.append(",\"ios_device_sdk\":"); out.append(if has_dev_sdk { "true" } else { "false" });
    out.append(",\"ios_sim_runtime\":"); out.append(if has_sim_rt { "true" } else { "false" });
    out.append(",\"codesign\":"); out.append(if has_sign { "true" } else { "false" });
    out.append(",\"android_ndk\":"); out.append(if has_ndk { "true" } else { "false" });
    out.append(",\"android_build_tools\":"); out.append(if has_bt { "true" } else { "false" });
    out.append(",\"adb\":"); out.append(if has_adb { "true" } else { "false" });
    out.append(",\"gradle\":"); out.append(if has_gradle { "true" } else { "false" });
    out.append(",\"zig_cross_fallback\":"); out.append(if has_zig { "true" } else { "false" });
    out.append(",\"linux_isim\":"); out.append(if has_isim { "true" } else { "false" });
    out.append(",\"usbmuxd_live\":"); out.append(if has_usbmux { "true" } else { "false" });
    out.append(",\"knix\":"); out.append(if has_knix { "true" } else { "false" });
    out.append(",\"krun\":"); out.append(if has_krun { "true" } else { "false" });
    out.append(",\"kvmm\":"); out.append(if has_kvmm { "true" } else { "false" });
    out.append("},\"capabilities\":{");
    out.append("\"kui_studio_hot_reload\":"); out.append(if has_k { "true" } else { "false" });
    out.append(",\"ios_sim_app_build\":"); out.append(if has_k && has_sim_sdk { "true" } else { "false" });
    out.append(",\"ios_sim_live_run\":"); out.append(if has_k && has_sim_sdk && has_sim_rt { "true" } else { "false" });
    out.append(",\"ios_device_ipa_build\":"); out.append(if has_k && has_dev_sdk { "true" } else { "false" });
    out.append(",\"android_so_build\":"); out.append(if has_k && (has_ndk || has_zig) { "true" } else { "false" });
    out.append(",\"android_apk_build\":"); out.append(if has_k && has_ndk && has_gradle { "true" } else { "false" });
    out.append(",\"android_live_run\":"); out.append(if has_k && has_ndk && has_gradle && has_adb { "true" } else { "false" });
    out.append(",\"linux_isim_run\":"); out.append(if has_k && has_isim { "true" } else { "false" });
    out.append(",\"native_usbmuxd_sideload\":"); out.append(if has_usbmux { "true" } else { "false" });
    out.append(",\"pure_k_simulator\":"); out.append(if has_k { "true" } else { "false" });
    out.append(",\"knix_zero_hv_run\":"); out.append(if has_k && has_zig && has_knix { "true" } else { "false" });
    out.append(",\"kvmm_microvm_run\":"); out.append(if has_kvmm { "true" } else { "false" });
    out.append(",\"macos_ios_fast_preview\":"); out.append(if has_k && has_xc { "true" } else { "false" });
    out.append("}}");
}

// Scaffold a 100% pure-K KUI + KGPUI Mobile App project with unified KMOB v1 ABI for
// Desktop Mobile Studio hot-reload, iOS Simulator/Device (.app/.ipa), and Android JNI (.so/.apk).
fn scaffold_kui_mobile_app(dir: const u8[:], app_name: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    let clean_name = if app_name.len > 0 { app_name } else { "my_kui_mobile" };
    if !mobile_toolchain_ctx::validate_app_name(clean_name) {
        msg_out.append("invalid app_name (must start with ASCII letter, alnum/_/- only)");
        return false;
    }
    // Apple CFBundleIdentifier rejects underscores while K package and workspace
    // names intentionally continue to support them. Keep the source-facing name
    // stable and derive an iOS-safe bundle suffix for generated manifests.
    var ios_name: u8[>..] = [];
    for i in clean_name.len {
        let c: i32 = clean_name[i];
        ios_name.push(mobile_toolchain_ctx::ios_bundle_char(c) as! u8);
    }
    let _ = host_exec::mkdir_all(dir);

    var kkcl: u8[>..] = [];
    kkcl.append("package {\n    name = \""); kkcl.append(clean_name); kkcl.append("\"\n    version = \"0.1.0\"\n    license = \"MIT\"\n}\n\n");
    kkcl.append("dependencies {\n");
    kkcl.append("    kgpui = { git = \"kense-labs/KGPUI\" version = \"^1.1.2\" }\n");
    kkcl.append("    kui = { git = \"kense-labs/KUI\" ref = \"main\" }\n");
    kkcl.append("    gfx = { git = \"kense-labs/k-gfx\" ref = \"main\" }\n");
    kkcl.append("    ui = { git = \"kense-labs/k-ui\" ref = \"main\" }\n");
    kkcl.append("}\n\nbuild { entry = \"app.k\" output = \"build\" }\ntoolchain { version = \">=0.9.3\" }\n");

    var kact_kcl: u8[>..] = [];
    kact_kcl.append("workspace {\n    name = \""); kact_kcl.append(clean_name); kact_kcl.append("\"\n}\n\n");
    kact_kcl.append("kui_mobile_app \""); kact_kcl.append(clean_name); kact_kcl.append("\" {\n");
    kact_kcl.append("    entry = \"app.k\"\n");
    kact_kcl.append("    device = \"iphone-16-pro\"\n");
    kact_kcl.append("    bundle_id = \"dev.kense."); kact_kcl.append(ios_name[..]); kact_kcl.append("\"\n");
    kact_kcl.append("    scheme = \""); kact_kcl.append(clean_name); kact_kcl.append("\"\n");
    kact_kcl.append("    deps = [\"app.k\"]\n");
    kact_kcl.append("}\n");

    var app_k: u8[>..] = [];
    app_k.append("// Pure-K KUI + KGPUI Mobile Application (Desktop Studio + iOS + Android + Wasm KMOB v3 ABI)\n");
    app_k.append("import std;\nimport os;\nimport ffi;\nimport kgpui;\nimport kui;\n\n");
    app_k.append("struct MobileAppState {\n");
    app_k.append("    w: i32 = 393,\n    h: i32 = 852,\n    scale: i32 = 3,\n    safe_t: i32 = 54,\n    safe_b: i32 = 30,\n");
    app_k.append("    tab: i32 = 0,\n    counter: i32 = 0,\n    pinch_milli: i32 = 1000,\n    reload_gen: i32 = 1,\n    dark: bool = true,\n");
    app_k.append("    frame_no: i32 = 0,\n    timestamp_ms: i32 = 0,\n");
    app_k.append("    route: u8[..127] = \"/home\",\n    last_event: u8[..95] = \"ready\",\n}\n\n");
    app_k.append("var g_state = MobileAppState { .. };\n");
    app_k.append("var g_url_buf: u8[>..] = [];\n");
    app_k.append("var g_frame_buf: u8[>..] = [];\n\n");
    app_k.append("fn km_u16(out: u8[>..]&, v: i32) { let u = v as! u32; out.push((u & 255) as! u8); out.push(((u >> 8) & 255) as! u8); }\n");
    app_k.append("fn km_i32(out: u8[>..]&, v: i32) { let u = v as! u32; out.push((u & 255) as! u8); out.push(((u >> 8) & 255) as! u8); out.push(((u >> 16) & 255) as! u8); out.push(((u >> 24) & 255) as! u8); }\n");
    app_k.append("fn km_u32(out: u8[>..]&, v: i64) { let u = v as! u32; out.push((u & 255) as! u8); out.push(((u >> 8) & 255) as! u8); out.push(((u >> 16) & 255) as! u8); out.push(((u >> 24) & 255) as! u8); }\n");
    app_k.append("fn hsla_to_rgba_u32(c: kgpui::Hsla, op: f32) -> i64 {\n");
    app_k.append("    let px = kui_ui::to_u8_rgba(c);\n");
    app_k.append("    let r: i64 = px[0]; let g: i64 = px[1]; let b: i64 = px[2];\n");
    app_k.append("    let af: f32 = px[3]; var a = (af * op + 0.5) as! i64; if a < 0 { a = 0; } if a > 255 { a = 255; }\n");
    app_k.append("    return (r * 16777216) + (g * 65536) + (b * 256) + a;\n}\n\n");
    app_k.append("fn render_mobile_screen(ui: kui_ui::Ui&, st: const MobileAppState&) -> kui_ui::El {\n");
    app_k.append("    let bg = if st.dark { kgpui::hsla(0.0, 0.0, 0.07, 1.0) } else { kgpui::hsla(0.0, 0.0, 0.97, 1.0) };\n");
    app_k.append("    let card = if st.dark { kgpui::hsla(0.0, 0.0, 0.12, 1.0) } else { kgpui::hsla(0.0, 0.0, 1.0, 1.0) };\n");
    app_k.append("    let border = if st.dark { kgpui::hsla(0.0, 0.0, 0.22, 1.0) } else { kgpui::hsla(0.0, 0.0, 0.86, 1.0) };\n");
    app_k.append("    let fg = if st.dark { kgpui::hsla(0.0, 0.0, 0.96, 1.0) } else { kgpui::hsla(0.0, 0.0, 0.09, 1.0) };\n");
    app_k.append("    let muted = if st.dark { kgpui::hsla(0.0, 0.0, 0.65, 1.0) } else { kgpui::hsla(0.0, 0.0, 0.42, 1.0) };\n");
    app_k.append("    let brand = if st.dark { kgpui::hsla(0.0, 0.0, 0.96, 1.0) } else { kgpui::hsla(0.0, 0.0, 0.09, 1.0) };\n");
    app_k.append("    let brand_fg = if st.dark { kgpui::hsla(0.0, 0.0, 0.07, 1.0) } else { kgpui::hsla(0.0, 0.0, 1.0, 1.0) };\n");
    app_k.append("    let ok = kgpui::hsla(142.0 / 360.0, 0.71, 0.45, 1.0);\n");
    app_k.append("    let st_h: f32 = if st.safe_t > 24 { st.safe_t } else { 36 };\n");
    app_k.append("    let hdr = kui_ui::div(ui).id(\"app.header\").w_full().h(46.0).px_pad(16.0).flex_row().items_center().justify_between().bg(card).border_b_1().border_color(border)\n");
    app_k.append("        .child(kui_ui::text_el(ui, \""); app_k.append(clean_name); app_k.append("\").text_size(16.0).font_semibold().text_color(fg))\n");
    app_k.append("        .child(kui_ui::text_el(ui, str(\"Gen #\", st.reload_gen)[..]).text_size(11.0).font_semibold().text_color(ok));\n");
    app_k.append("    let hero = kui_ui::div(ui).id(\"app.hero\").role(kgpui::Role.Region).aria_label(\"User App Hero\").w_full().p(14.0).rounded(14.0).bg(card).border_1().border_color(border).flex_col().gap(6.0)\n");
    app_k.append("        .child(kui_ui::text_el(ui, \"Pure-K Live Mobile App\").text_size(15.0).font_semibold().text_color(fg))\n");
    app_k.append("        .child(kui_ui::text_el(ui, str(\"Route: \", st.route[..])[..]).text_size(12.0).text_color(muted))\n");
    app_k.append("        .child(kui_ui::text_el(ui, str(\"Event: \", st.last_event[..], \" | Zoom \", st.pinch_milli / 10, \"%\")[..]).text_size(11.0).text_color(ok));\n");
    app_k.append("    let inc_btn = kui_ui::div(ui).id(\"btn.increment\").role(kgpui::Role.Button).aria_label(\"Increment Counter\").w_full().h(42.0).rounded(10.0).bg(brand).flex_row().items_center().justify_center()\n");
    app_k.append("        .child(kui_ui::text_el(ui, str(\"Tap Counter: \", st.counter)[..]).text_size(13.5).font_semibold().text_color(brand_fg));\n");
    app_k.append("    let body = kui_ui::div(ui).id(\"app.body\").flex_1().w_full().p(16.0).flex_col().gap(12.0).child(hero).child(inc_btn);\n");
    app_k.append("    let tabs = kui_ui::div(ui).id(\"app.tabs\").w_full().h(52.0).px_pad(16.0).bg(card).border_t_1().border_color(border).flex_row().items_center().justify_around()\n");
    app_k.append("        .child(kui_ui::div(ui).id(\"tab.home\").role(kgpui::Role.Tab).aria_label(\"Home\").px_pad(12.0).py_pad(6.0).child(kui_ui::text_el(ui, \"Home\").text_size(12.0).font_semibold().text_color(fg)))\n");
    app_k.append("        .child(kui_ui::div(ui).id(\"tab.explore\").role(kgpui::Role.Tab).aria_label(\"Explore\").px_pad(12.0).py_pad(6.0).child(kui_ui::text_el(ui, \"Explore\").text_size(12.0).text_color(muted)))\n");
    app_k.append("        .child(kui_ui::div(ui).id(\"tab.profile\").role(kgpui::Role.Tab).aria_label(\"Profile\").px_pad(12.0).py_pad(6.0).child(kui_ui::text_el(ui, \"Profile\").text_size(12.0).text_color(muted)));\n");
    app_k.append("    return kui_ui::div(ui).id(\"app.root\").size_full().flex_col().bg(bg)\n");
    app_k.append("        .child(kui_ui::div(ui).w_full().h(st_h).px_pad(20.0).flex_row().items_center().justify_between()\n");
    app_k.append("            .child(kui_ui::text_el(ui, \"9:41\").text_size(12.0).font_semibold().text_color(fg))\n");
    app_k.append("            .child(kui_ui::text_el(ui, \"5G 100%\").text_size(11.0).text_color(muted)))\n");
    app_k.append("        .child(hdr).child(body).child(tabs);\n}\n\n");
    app_k.append("fn encode_drawlist_kmob(ui: const kui_ui::Ui&, dl: const kui_ui::DrawList&, st: const MobileAppState&, out: u8[>..]&) -> i32 {\n");
    app_k.append("    var ops_raw: u8[>..] = [];\n    var sems_raw: u8[>..] = [];\n    var txt_pool: u8[>..] = [];\n    var op_cnt: i32 = 0;\n    var sem_cnt: i32 = 0;\n");
    app_k.append("    // KMOB v2 Retained Layer Begin (layer_id=1) + Frosted Glass Header Backdrop\n");
    app_k.append("    km_i32(ops_raw, 7); km_i32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, st.w); km_i32(ops_raw, st.h);\n");
    app_k.append("    km_i32(ops_raw, (1 << 16)); km_u32(ops_raw, 0); km_u32(ops_raw, 0); km_i32(ops_raw, 255); km_i32(ops_raw, 0); op_cnt += 1;\n");
    app_k.append("    km_i32(ops_raw, 10); km_i32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, st.w); km_i32(ops_raw, 82);\n");
    app_k.append("    km_i32(ops_raw, (16 << 16)); km_u32(ops_raw, if st.dark { 404232396 } else { 4294967240 }); km_u32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, 0); op_cnt += 1;\n");
    app_k.append("    for i in dl.ops.len {\n");
    app_k.append("        if op_cnt >= 2000 { break; }\n        let op = dl.ops[i];\n");
    app_k.append("        match op.kind {\n");
    app_k.append("            Quad => {\n                let q = dl.quads[op.index];\n");
    app_k.append("                let rad = (q.corners.top_left + 0.5) as! i32;\n                let bw = (q.border_widths.top + 0.5) as! i32;\n");
    app_k.append("                km_i32(ops_raw, 1); km_i32(ops_raw, q.rect.origin.x as! i32); km_i32(ops_raw, q.rect.origin.y as! i32);\n");
    app_k.append("                km_i32(ops_raw, q.rect.size.width as! i32); km_i32(ops_raw, q.rect.size.height as! i32);\n");
    app_k.append("                km_i32(ops_raw, (rad & 65535) | ((bw & 65535) << 16));\n");
    app_k.append("                km_u32(ops_raw, hsla_to_rgba_u32(q.fill, q.opacity));\n");
    app_k.append("                km_u32(ops_raw, hsla_to_rgba_u32(q.border_color, q.opacity));\n");
    app_k.append("                km_i32(ops_raw, 0); km_i32(ops_raw, 0); op_cnt += 1;\n            },\n");
    app_k.append("            Text => {\n                let tx = dl.texts[op.index];\n");
    app_k.append("                if tx.text_offset >= 0 && tx.text_len > 0 && tx.text_offset + tx.text_len <= (dl.text_buf.len as! i32) && txt_pool.len + tx.text_len < 30000 {\n");
    app_k.append("                    let toff = txt_pool.len as! i32;\n");
    app_k.append("                    for bi in tx.text_len { txt_pool.push(dl.text_buf[tx.text_offset + bi]); }\n");
    app_k.append("                    let sz10 = (tx.size * 10.0 + 0.5) as! i32;\n");
    app_k.append("                    let wt: i32 = match tx.weight { Bold => 700, SemiBold => 600, Medium => 500, _ => 400 };\n");
    app_k.append("                    km_i32(ops_raw, 2); km_i32(ops_raw, tx.x as! i32); km_i32(ops_raw, tx.y as! i32);\n");
    app_k.append("                    km_i32(ops_raw, tx.max_width as! i32); km_i32(ops_raw, tx.line_height as! i32);\n");
    app_k.append("                    km_i32(ops_raw, (sz10 & 65535) << 16);\n");
    app_k.append("                    km_u32(ops_raw, hsla_to_rgba_u32(tx.color, 1.0)); km_u32(ops_raw, 0); km_i32(ops_raw, wt);\n");
    app_k.append("                    km_i32(ops_raw, (toff & 65535) | ((tx.text_len & 65535) << 16)); op_cnt += 1;\n                }\n            },\n");
    app_k.append("            ClipPush => {\n                let rad = (op.clip_radii.top_left + 0.5) as! i32;\n");
    app_k.append("                km_i32(ops_raw, 3); km_i32(ops_raw, op.clip.origin.x as! i32); km_i32(ops_raw, op.clip.origin.y as! i32);\n");
    app_k.append("                km_i32(ops_raw, op.clip.size.width as! i32); km_i32(ops_raw, op.clip.size.height as! i32);\n");
    app_k.append("                km_i32(ops_raw, rad & 65535); km_u32(ops_raw, 0); km_u32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, 0); op_cnt += 1;\n            },\n");
    app_k.append("            ClipPop => { km_i32(ops_raw, 4); for _ in 9 { km_i32(ops_raw, 0); } op_cnt += 1; },\n");
    app_k.append("            _ => {},\n        }\n    }\n");
    app_k.append("    // KMOB v2 Retained Layer End (layer_id=1)\n");
    app_k.append("    km_i32(ops_raw, 8); km_i32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, 0);\n");
    app_k.append("    km_i32(ops_raw, (1 << 16)); km_u32(ops_raw, 0); km_u32(ops_raw, 0); km_i32(ops_raw, 0); km_i32(ops_raw, 0); op_cnt += 1;\n");
    app_k.append("    for ni in ui.nodes.len {\n");
    app_k.append("        if sem_cnt >= 64 { break; }\n        let nd = ui.nodes[ni];\n");
    app_k.append("        if nd.eid == 0 && nd.aria_len == 0 { continue; }\n");
    app_k.append("        let lbl = if nd.aria_len > 0 { ui.node_str(nd.aria_offset, nd.aria_len) } else if nd.payload == kui_ui::NodePayloadKind.Text && nd.data_len > 0 { ui.node_str(nd.data_offset, nd.data_len) } else { \"\" };\n");
    app_k.append("        if lbl.len == 0 { continue; }\n");
    app_k.append("        let id_s = str(\"kui#\", ni);\n");
    app_k.append("        if txt_pool.len + id_s.len + lbl.len >= 31000 { break; }\n");
    app_k.append("        let ioff = txt_pool.len as! i32; for bi in id_s.len { txt_pool.push(id_s[bi]); }\n");
    app_k.append("        let loff = txt_pool.len as! i32; for bi in lbl.len { txt_pool.push(lbl[bi]); }\n");
    app_k.append("        let rid: i32 = match nd.style.role { Button => 1, Tab => 2, TextInput => 3, _ => 0 };\n");
    app_k.append("        let b = ui.bounds_of(nd.eid);\n");
    app_k.append("        km_i32(sems_raw, rid);\n");
    app_k.append("        km_i32(sems_raw, ((b.origin.x as! i32) & 65535) | (((b.origin.y as! i32) & 65535) << 16));\n");
    app_k.append("        km_i32(sems_raw, ((b.size.width as! i32) & 65535) | (((b.size.height as! i32) & 65535) << 16));\n");
    app_k.append("        km_i32(sems_raw, (ioff & 65535) | (((id_s.len as! i32) & 65535) << 16));\n");
    app_k.append("        km_i32(sems_raw, (loff & 65535) | (((lbl.len as! i32) & 65535) << 16));\n");
    app_k.append("        km_i32(sems_raw, 0); sem_cnt += 1;\n    }\n");
    app_k.append("    out.clear();\n");
    app_k.append("    km_u32(out, 1263357762); km_u16(out, 3); km_u16(out, if st.dark { 1 } else { 0 });\n");
    app_k.append("    km_u16(out, st.w); km_u16(out, st.h); km_u16(out, st.scale);\n");
    app_k.append("    km_u16(out, op_cnt); km_u16(out, sem_cnt); km_u16(out, st.reload_gen);\n");
    app_k.append("    km_i32(out, txt_pool.len as! i32);\n");
    app_k.append("    km_u32(out, if st.dark { 303174399 } else { 4143380223 });\n");
    app_k.append("    km_i32(out, st.counter);\n");
    app_k.append("    for bi in ops_raw.len { out.push(ops_raw[bi]); }\n");
    app_k.append("    for bi in sems_raw.len { out.push(sems_raw[bi]); }\n");
    app_k.append("    for bi in txt_pool.len { out.push(txt_pool[bi]); }\n");
    app_k.append("    return out.len as! i32;\n}\n\n");

    app_k.append("// --- Unified Pure-K Mobile C-ABI (Shared by iOS Objective-C Shell & Android JNI Shell) ---\n");
    app_k.append("export fn kact_mobile_init(w: i32, h: i32, scale: i32) -> i32 {\n");
    app_k.append("    if w >= 160 { g_state.w = w; } if h >= 160 { g_state.h = h; } if scale >= 1 { g_state.scale = scale; }\n");
    app_k.append("    return 1;\n}\n");
    app_k.append("export fn kact_mobile_set_viewport(w: i32, h: i32, scale: i32, safe_t: i32, safe_b: i32, dark: i32) -> i32 {\n");
    app_k.append("    if w >= 160 { g_state.w = w; } if h >= 160 { g_state.h = h; } if scale >= 1 { g_state.scale = scale; }\n");
    app_k.append("    g_state.safe_t = safe_t; g_state.safe_b = safe_b; g_state.dark = dark != 0;\n");
    app_k.append("    return 1;\n}\n");
    app_k.append("export fn kact_mobile_tick(frame_no: i32, ts_ms: i32) -> i32 {\n");
    app_k.append("    if frame_no >= 0 { g_state.frame_no = frame_no; }\n");
    app_k.append("    if ts_ms >= 0 { g_state.timestamp_ms = ts_ms; }\n");
    app_k.append("    return g_state.frame_no;\n}\n");
    app_k.append("export fn kact_mobile_touch(phase: i32, x: i32, y: i32, pid: i32) -> i32 {\n");
    app_k.append("    if phase == 0 { g_state.counter += 1; g_state.last_event.clear(); let ev = str(\"tap(\", x, \",\", y, \")\"); for k in (if ev.len > 95 { 95 } else { ev.len }) { g_state.last_event.push(ev[k]); } }\n");
    app_k.append("    return g_state.counter + pid - pid;\n}\n");
    app_k.append("export fn kact_mobile_pinch(cx: i32, cy: i32, scale_milli: i32) -> i32 {\n");
    app_k.append("    g_state.pinch_milli = if scale_milli < 250 { 250 } else if scale_milli > 4000 { 4000 } else { scale_milli };\n");
    app_k.append("    g_state.last_event = \"pinch\"; return g_state.pinch_milli + cx - cx + cy - cy;\n}\n");
    app_k.append("export fn kact_mobile_key(codepoint: i32, backspace: i32) -> i32 {\n");
    app_k.append("    g_state.last_event = if backspace != 0 { \"backspace\" } else { \"key\" };\n");
    app_k.append("    return codepoint;\n}\n");
    app_k.append("export fn kact_mobile_push_url_byte(b: i32) -> i32 {\n");
    app_k.append("    if g_url_buf.len < 126 && b >= 32 && b <= 126 { g_url_buf.push(b as! u8); }\n");
    app_k.append("    return g_url_buf.len as! i32;\n}\n");
    app_k.append("export fn kact_mobile_commit_url() -> i32 {\n");
    app_k.append("    if g_url_buf.len > 0 { g_state.route.clear(); for i in g_url_buf.len { g_state.route.push(g_url_buf[i]); } g_url_buf.clear(); g_state.last_event = \"deep_link\"; }\n");
    app_k.append("    return g_state.route.len as! i32;\n}\n");
    app_k.append("export fn kact_mobile_render_frame() -> i32 {\n");
    app_k.append("    var ui = kui_ui::Ui { .. }; var dl = kui_ui::DrawList { .. }; kui::init(ui);\n");
    app_k.append("    let wf: f32 = g_state.w; let hf: f32 = g_state.h; let sf: f32 = g_state.scale;\n");
    app_k.append("    ui.begin_frame(wf, hf, sf);\n");
    app_k.append("    let root = render_mobile_screen(ui, g_state);\n");
    app_k.append("    kui_ui::finish_frame(ui, dl, root.idx);\n");
    app_k.append("    return encode_drawlist_kmob(ui, dl, g_state, g_frame_buf);\n}\n");
    app_k.append("export fn kact_mobile_frame_ptr() -> u64 {\n");
    app_k.append("    if g_frame_buf.len == 0 { return 0; }\n");
    app_k.append("    return ffi::slice_ptr(g_frame_buf[..]);\n}\n");
    app_k.append("export fn kact_mobile_frame_u32(word_idx: i32) -> i32 {\n");
    app_k.append("    let base: i64 = (word_idx as i64) * 4;\n");
    app_k.append("    var u: u32 = 0;\n");
    app_k.append("    if base >= 0 && base < g_frame_buf.len { let b0: u32 = g_frame_buf[base]; u |= b0; }\n");
    app_k.append("    if base + 1 >= 0 && base + 1 < g_frame_buf.len { let b1: u32 = g_frame_buf[base + 1]; u |= b1 << 8; }\n");
    app_k.append("    if base + 2 >= 0 && base + 2 < g_frame_buf.len { let b2: u32 = g_frame_buf[base + 2]; u |= b2 << 16; }\n");
    app_k.append("    if base + 3 >= 0 && base + 3 < g_frame_buf.len { let b3: u32 = g_frame_buf[base + 3]; u |= b3 << 24; }\n");
    app_k.append("    return u as! i32;\n}\n");
    app_k.append("export fn kact_mobile_render_ops(width_pt: i32, height_pt: i32) -> i32 {\n");
    app_k.append("    let _ = kact_mobile_init(width_pt, height_pt, 3);\n");
    app_k.append("    let _ = kact_mobile_render_frame();\n");
    app_k.append("    if g_frame_buf.len < 16 { return 0; }\n");
    app_k.append("    let lo: i32 = g_frame_buf[14]; let hi: i32 = g_frame_buf[15];\n");
    app_k.append("    return lo + (hi * 256);\n}\n\n");

    app_k.append("fn km_next_tok(s: const u8[:], pos: i64&) -> const u8[:] {\n");
    app_k.append("    while pos < s.len && (s[pos] == ' ' || s[pos] == '\\t') { pos += 1; }\n");
    app_k.append("    let st = pos;\n");
    app_k.append("    while pos < s.len && s[pos] != ' ' && s[pos] != '\\t' && s[pos] != '\\r' && s[pos] != '\\n' { pos += 1; }\n");
    app_k.append("    return s[st..pos];\n}\n");
    app_k.append("fn km_next_i32(s: const u8[:], pos: i64&, fb: i32) -> i32 { let t = km_next_tok(s, pos); let v, ok = parse_int(t); return if ok { v as! i32 } else { fb }; }\n");
    app_k.append("fn run_kact_ipc_loop() {\n");
    app_k.append("    let hex = \"0123456789abcdef\";\n");
    app_k.append("    var line: u8[>..] = [];\n    var out_hex: u8[>..] = [];\n");
    app_k.append("    while read_line(line) {\n");
    app_k.append("        let s = trim(line[..]);\n        var pos: i64 = 0;\n        let cmd = km_next_tok(s, pos);\n");
    app_k.append("        if cmd == \"QUIT\" { break; }\n");
    app_k.append("        else if cmd == \"VIEWPORT\" { let _ = kact_mobile_set_viewport(km_next_i32(s, pos, 393), km_next_i32(s, pos, 852), km_next_i32(s, pos, 3), km_next_i32(s, pos, 54), km_next_i32(s, pos, 30), km_next_i32(s, pos, 1)); write_stdout(\"OK\\n\"); flush_stdout(); }\n");
    app_k.append("        else if cmd == \"TOUCH\" { let _ = kact_mobile_touch(km_next_i32(s, pos, 0), km_next_i32(s, pos, 0), km_next_i32(s, pos, 0), km_next_i32(s, pos, 0)); write_stdout(\"OK\\n\"); flush_stdout(); }\n");
    app_k.append("        else if cmd == \"PINCH\" { let _ = kact_mobile_pinch(km_next_i32(s, pos, 196), km_next_i32(s, pos, 260), km_next_i32(s, pos, 1000)); write_stdout(\"OK\\n\"); flush_stdout(); }\n");
    app_k.append("        else if cmd == \"KEY\" { let _ = kact_mobile_key(km_next_i32(s, pos, 0), km_next_i32(s, pos, 0)); write_stdout(\"OK\\n\"); flush_stdout(); }\n");
    app_k.append("        else if cmd == \"DEEP_LINK\" { let u = km_next_tok(s, pos); g_state.route.clear(); for k in (if u.len > 127 { 127 } else { u.len }) { g_state.route.push(u[k]); } g_state.last_event = \"deep_link\"; write_stdout(\"OK\\n\"); flush_stdout(); }\n");
    app_k.append("        else if cmd == \"RENDER\" {\n");
    app_k.append("            let _ = kact_mobile_render_frame();\n");
    app_k.append("            out_hex.clear(); out_hex.append(\"FRAME \");\n");
    app_k.append("            for bi in g_frame_buf.len { let b = g_frame_buf[bi]; out_hex.push(hex[(b >> 4) as i64]); out_hex.push(hex[(b & 15) as i64]); }\n");
    app_k.append("            out_hex.push('\\n'); write_stdout(out_hex[..]); flush_stdout();\n");
    app_k.append("        }\n        line.clear();\n    }\n}\n\n");
    app_k.append("fn main() {\n");
    app_k.append("    let argv = args();\n    var probe_mode = false;\n    var ipc_mode = false;\n    var frame_out: u8[..255] = \"\";\n");
    app_k.append("    var i: i64 = 0;\n");
    app_k.append("    while i < argv.len {\n");
    app_k.append("        let a = argv[i];\n");
    app_k.append("        if a == \"--kact-ipc\" { ipc_mode = true; i += 1; continue; }\n");
    app_k.append("        if a == \"--kact-probe\" { probe_mode = true; i += 1; continue; }\n");
    app_k.append("        if a == \"--kact-frame-out\" && i + 1 < argv.len { frame_out.clear(); let s = argv[i + 1]; for k in (if s.len > 255 { 255 } else { s.len }) { frame_out.push(s[k]); } i += 2; continue; }\n");
    app_k.append("        if a == \"--w\" && i + 1 < argv.len { let v, ok = parse_int(argv[i + 1]); if ok && v >= 160 { g_state.w = v as! i32; } i += 2; continue; }\n");
    app_k.append("        if a == \"--h\" && i + 1 < argv.len { let v, ok = parse_int(argv[i + 1]); if ok && v >= 160 { g_state.h = v as! i32; } i += 2; continue; }\n");
    app_k.append("        if a == \"--dark\" && i + 1 < argv.len { g_state.dark = argv[i + 1] != \"0\"; i += 2; continue; }\n");
    app_k.append("        if a == \"--gen\" && i + 1 < argv.len { let v, ok = parse_int(argv[i + 1]); if ok && v >= 1 { g_state.reload_gen = v as! i32; } i += 2; continue; }\n");
    app_k.append("        if a == \"--pinch\" && i + 1 < argv.len { let v, ok = parse_int(argv[i + 1]); if ok { let _ = kact_mobile_pinch(196, 260, v as! i32); } i += 2; continue; }\n");
    app_k.append("        if a == \"--deep-link\" && i + 1 < argv.len { let s = argv[i + 1]; g_state.route.clear(); for k in (if s.len > 127 { 127 } else { s.len }) { g_state.route.push(s[k]); } g_state.last_event = \"deep_link\"; i += 2; continue; }\n");
    app_k.append("        if a == \"--tap-inc\" { let _ = kact_mobile_touch(0, 196, 420, 0); i += 1; continue; }\n");
    app_k.append("        i += 1;\n    }\n");
    app_k.append("    if ipc_mode { run_kact_ipc_loop(); return; }\n");
    app_k.append("    let fbytes = kact_mobile_render_frame();\n");
    app_k.append("    if frame_out.len > 0 { let _ = write_file(frame_out[..], g_frame_buf[..]); return; }\n");
    app_k.append("    let ops_n = if g_frame_buf.len >= 16 { let a: i32 = g_frame_buf[14]; let b: i32 = g_frame_buf[15]; a + b * 256 } else { 0 };\n");
    app_k.append("    let sem_n = if g_frame_buf.len >= 18 { let a: i32 = g_frame_buf[16]; let b: i32 = g_frame_buf[17]; a + b * 256 } else { 0 };\n");
    app_k.append("    if probe_mode {\n");
    app_k.append("        write_stdout(str(\"{\\\"ok\\\":true,\\\"engine\\\":\\\"kui+kgpui\\\",\\\"app\\\":\\\""); app_k.append(clean_name);
    app_k.append("\\\",\\\"route\\\":\\\"\", g_state.route[..], \"\\\",\\\"counter\\\":\", g_state.counter, \",\\\"draw_ops\\\":\", ops_n, \",\\\"nodes\\\":\", sem_n, \",\\\"kmob_bytes\\\":\", fbytes, \"}\\n\")[..]);\n");
    app_k.append("        return;\n    }\n");
    app_k.append("    write_stdout(str(\"KUI+KGPUI mobile app rendered \", ops_n, \" draw ops (\", fbytes, \" KMOB bytes).\\n\")[..]);\n}\n");

    let p_kkcl = str(dir, "/k.kcl");
    let p_kact = str(dir, "/kact.kcl");
    let p_kmob = str(dir, "/kmobile.kcl");
    let p_app = str(dir, "/app.k");
    var kmob_kcl: u8[>..] = [];
    kmob_kcl.append("app {\n    name = \""); kmob_kcl.append(clean_name); kmob_kcl.append("\"\n");
    kmob_kcl.append("    bundle_id = \"dev.kense."); kmob_kcl.append(ios_name[..]); kmob_kcl.append("\"\n");
    kmob_kcl.append("    entry = \"app.k\"\n    version_name = \"0.1.0\"\n    version_code = 1\n");
    kmob_kcl.append("    url_scheme = \""); kmob_kcl.append(clean_name); kmob_kcl.append("\"\n}\n\n");
    kmob_kcl.append("android {\n    min_sdk = 21\n    target_sdk = 35\n    abis = [\"arm64-v8a\", \"armeabi-v7a\"]\n    cleartext_debug = true\n}\n\n");
    kmob_kcl.append("ios {\n    min_os = \"16.0\"\n}\n");
    if !write_file(p_kkcl[..], kkcl[..]) || !write_file(p_kact[..], kact_kcl[..]) || !write_file(p_kmob[..], kmob_kcl[..]) || !write_file(p_app[..], app_k[..]) {
        msg_out.append("failed writing scaffold files");
        return false;
    }
    msg_out.append(str("scaffolded pure-K KUI+KGPUI mobile app (KMOB v1 ABI) at ", dir)[..]);
    return true;
}

// Run a compiled external KUI+KGPUI user mobile app binary in `--kact-probe` mode to inspect its live state!
fn probe_external_mobile_app(bin_path: const u8[:], deep_link: const u8[:], tap_inc: bool, json_out: u8[>..]&) -> bool {
    json_out.clear();
    if !file_exists(bin_path) { return false; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "--kact-probe");
    if deep_link.len > 0 {
        host_exec::push_arg(args, "--deep-link");
        host_exec::push_arg(args, deep_link);
    }
    if tap_inc {
        host_exec::push_arg(args, "--tap-inc");
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(bin_path, args[..], "", sout, serr, 5000);
    if rc != 0 || sout.len == 0 { return false; }
    json_out.append(trim(sout[..]));
    return true;
}

// Capture a live binary KMOB v1 frame directly from the user's compiled `app.k` binary!
fn capture_user_app_kmob_frame(bin_path: const u8[:], w: i32, h: i32, dark: bool, gen: i32,
                               taps: i32, pinch_milli: i32, deep_link: const u8[:], kmob_out: u8[>..]&) -> bool {
    kmob_out.clear();
    if !file_exists(bin_path) { return false; }
    let tmp_f = str(bin_path, ".", kboot_ddd::now_ms(), ".frame.kmob");
    var args: u8[>..] = [];
    host_exec::push_arg(args, "--kact-frame-out"); host_exec::push_arg(args, tmp_f[..]);
    host_exec::push_arg(args, "--w"); host_exec::push_arg(args, str(w)[..]);
    host_exec::push_arg(args, "--h"); host_exec::push_arg(args, str(h)[..]);
    host_exec::push_arg(args, "--dark"); host_exec::push_arg(args, if dark { "1" } else { "0" });
    host_exec::push_arg(args, "--gen"); host_exec::push_arg(args, str(gen)[..]);
    host_exec::push_arg(args, "--pinch"); host_exec::push_arg(args, str(pinch_milli)[..]);
    if deep_link.len > 0 {
        host_exec::push_arg(args, "--deep-link"); host_exec::push_arg(args, deep_link);
    }
    let lim_taps = if taps > 16 { 16 } else if taps > 0 { taps } else { 0 };
    for _ in lim_taps { host_exec::push_arg(args, "--tap-inc"); }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(bin_path, args[..], "", sout, serr, 5000);
    if rc != 0 || !file_exists(tmp_f[..]) {
        let _ = delete_file(tmp_f[..]);
        return false;
    }
    let ok = read_file(tmp_f[..], kmob_out) && kmob_out.len >= 32;
    let _ = delete_file(tmp_f[..]);
    return ok;
}

// Build production mobile artifacts with manifest + CLI overrides (`MobileBuildOpts`).
fn build_mobile_artifact_ex(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                            bundle_id: const u8[:], target: const u8[:], opts: const MobileBuildOpts&,
                            out_path: u8[>..]&, log_out: u8[>..]&) -> bool {
    out_path.clear();
    log_out.clear();
    let dir = if project_dir.len > 0 { project_dir } else { "." };

    // Load kmobile.kcl / kact.kcl manifest defaults when CLI arguments are omitted
    var mf = mobile_manifest_ctx::MobileAppManifest { .. };
    var mraw: u8[>..] = [];
    if file_exists(str(dir, "/kmobile.kcl")[..]) && read_file(str(dir, "/kmobile.kcl")[..], mraw) {
        let _ = mobile_manifest_ctx::parse_manifest_text(mraw[..], mf);
    } else if file_exists(str(dir, "/kact.kcl")[..]) && read_file(str(dir, "/kact.kcl")[..], mraw) {
        let _ = mobile_manifest_ctx::parse_manifest_text(mraw[..], mf);
    }

    let entry = if entry_file.len > 0 { entry_file } else if mf.loaded { mf.entry[..] } else { "app.k" };
    let name = if app_name.len > 0 { app_name } else if mf.loaded { mf.name[..] } else { "kui_mobile_app" };
    let bid = if bundle_id.len > 0 { bundle_id } else if mf.loaded { mf.bundle_id[..] } else { "dev.kense.mobile" };

    if !mobile_toolchain_ctx::validate_app_name(name) {
        log_out.append("invalid app_name");
        return false;
    }
    if !mobile_toolchain_ctx::validate_bundle_id(bid) {
        log_out.append("invalid bundle_id");
        return false;
    }

    let tcode = mobile_toolchain_ctx::parse_mobile_target(target);
    if tcode == mobile_toolchain_ctx::TARGET_IOS_SIM || tcode == mobile_toolchain_ctx::TARGET_IOS_SIM_UNIVERSAL || tcode == mobile_toolchain_ctx::TARGET_IOS_DEVICE {
        var icfg = mobile_ios_builder::IosBuildConfig { .. };
        mobile_ios_builder::load_ios_config_from_project(dir, tcode == mobile_toolchain_ctx::TARGET_IOS_DEVICE, icfg);
        icfg.universal_sim = tcode == mobile_toolchain_ctx::TARGET_IOS_SIM_UNIVERSAL;
        icfg.release_mode = opts.release_mode || tcode == mobile_toolchain_ctx::TARGET_IOS_DEVICE;
        if opts.version_name.len > 0 { icfg.version_name = opts.version_name; }
        if opts.version_code > 0 { icfg.version_code = opts.version_code; }
        if opts.sign_identity.len > 0 { icfg.sign_identity = opts.sign_identity; }
        if opts.provisioning_profile.len > 0 { icfg.provisioning_profile = opts.provisioning_profile; }
        if opts.entitlements_path.len > 0 { icfg.entitlements_path = opts.entitlements_path; }
        if opts.release_mode { icfg.debug_ats = false; }
        let ios_bid = if bundle_id.len > 0 { bundle_id } else if mf.loaded && mf.ios_bundle_id.len > 0 { mf.ios_bundle_id[..] } else { bid };
        return mobile_ios_builder::build_ios_app_bundle_ex(dir, entry, name, ios_bid, icfg, out_path, log_out);
    }
    if tcode == mobile_toolchain_ctx::TARGET_ANDROID_SO || tcode == mobile_toolchain_ctx::TARGET_ANDROID_APK ||
       tcode == mobile_toolchain_ctx::TARGET_ANDROID_APK_RELEASE || tcode == mobile_toolchain_ctx::TARGET_ANDROID_AAB {
        var acfg = mobile_android_builder::AndroidBuildConfig { .. };
        mobile_android_builder::load_android_config_from_project(dir, tcode != mobile_toolchain_ctx::TARGET_ANDROID_SO, acfg);
        acfg.release_mode = opts.release_mode || tcode == mobile_toolchain_ctx::TARGET_ANDROID_APK_RELEASE || tcode == mobile_toolchain_ctx::TARGET_ANDROID_AAB;
        acfg.want_aab = tcode == mobile_toolchain_ctx::TARGET_ANDROID_AAB;
        if opts.version_name.len > 0 { acfg.version_name = opts.version_name; }
        if opts.version_code > 0 { acfg.version_code = opts.version_code; }
        if opts.abis_csv.len > 0 { acfg.abi_mask = mobile_manifest_ctx::parse_abi_csv(opts.abis_csv[..]); }
        if opts.keystore_path.len > 0 { acfg.keystore_path = opts.keystore_path; }
        if opts.key_alias.len > 0 { acfg.key_alias = opts.key_alias; }
        return mobile_android_builder::build_android_artifact_ex(dir, entry, name, bid, acfg, out_path, log_out);
    }
    if tcode == mobile_toolchain_ctx::TARGET_KNIX_ARM64 {
        return mobile_fast_runtime::build_knix_arm64_elf(dir, entry, name, out_path, log_out);
    }
    if tcode == mobile_toolchain_ctx::TARGET_MACOS_IOS_HOST {
        return mobile_fast_runtime::build_macos_ios_host(dir, entry, name, out_path, log_out);
    }
    if tcode != mobile_toolchain_ctx::TARGET_NATIVE {
        log_out.append(str("unsupported mobile target: ", target)[..]);
        return false;
    }

    var k_bin: u8[>..] = [];
    var k_env: u8[>..] = [];
    if env("K_BIN", k_env) && k_env.len > 0 && file_exists(k_env[..]) {
        k_bin.append(k_env[..]);
    } else if !host_exec::find_bin("k", k_bin) {
        log_out.append("k compiler not found on PATH");
        return false;
    }
    let out_dir = str(dir, "/build/mobile");
    let _ = host_exec::mkdir_all(out_dir[..]);
    let exe = str("build/mobile/", name);
    let full_exe = str(dir, "/", exe[..]);
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-c");
    host_exec::push_arg(args, "cd \"$1\" && shift && exec \"$@\"");
    host_exec::push_arg(args, "--");
    host_exec::push_arg(args, dir);
    host_exec::push_arg(args, k_bin[..]);
    host_exec::push_arg(args, "build");
    if file_exists(str(dir, "/k.lock")[..]) { host_exec::push_arg(args, "--locked"); }
    host_exec::push_arg(args, entry);
    host_exec::push_arg(args, "-O1");
    host_exec::push_arg(args, "-o");
    host_exec::push_arg(args, exe[..]);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin("/bin/sh", args[..], "", sout, serr, 120000);
    log_out.append(sout[..]);
    if serr.len > 0 { log_out.append(serr[..]); }
    if rc != 0 { return false; }
    out_path.append(full_exe[..]);
    return true;
}

fn build_mobile_artifact(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                         bundle_id: const u8[:], target: const u8[:], out_path: u8[>..]&, log_out: u8[>..]&) -> bool {
    let opts = MobileBuildOpts { .. };
    return build_mobile_artifact_ex(project_dir, entry_file, app_name, bundle_id, target, opts, out_path, log_out);
}
