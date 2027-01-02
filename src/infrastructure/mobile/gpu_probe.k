// Infrastructure Layer: Pure-K GPU Render Probe (`kact mobile probe-gpu`),
// Honest 4-State Cross-Platform Compatibility Matrix (`kact mobile matrix`),
// and VM-less `win-cross` Toolchain Probe (inspired by aurora-silicon).

namespace mobile_gpu_probe;

import std;
import os;
import .host_exec;
import gfx;
import kgpui;
import kgpui.desktop;
import kboot_ddd;
import src.infrastructure.png_encoder;
import src.domain.mobile.apple_auth;
import src.domain.mobile.wire;
import .ios_builder;
import .android_builder;
import .device_driver;
import .usbmux_driver;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let ch = s[i];
        if ch == '"' { out.append("\\\""); }
        else if ch == '\\' { out.append("\\\\"); }
        else if ch >= 32 { out.push(ch); }
    }
}

fn has_win_cross_tools(clang_cl_out: bool&, lld_link_out: bool&, osslsign_out: bool&, win_sdk_out: bool&) {
    var tmp: u8[>..] = [];
    clang_cl_out = host_exec::find_bin("clang-cl", tmp);
    lld_link_out = host_exec::find_bin("lld-link", tmp);
    osslsign_out = host_exec::find_bin("osslsigncode", tmp);
    var sdk_e: u8[>..] = [];
    win_sdk_out = (env("WIN_SDK_DIR", sdk_e) && sdk_e.len > 0 && is_dir(sdk_e[..])) ||
                  (env("XWIN_CACHE_DIR", sdk_e) && sdk_e.len > 0 && is_dir(sdk_e[..]));
}

// Run real single-shot KGPUI offscreen GPU render + RGBA->PNG encode + KMOB v2 wire benchmark.
fn run_gpu_probe_json(out: u8[>..]&) -> bool {
    out.clear();

    // 1. Real KMOB v2 wire encode + decode + FNV-1a hash benchmark (50 iterations)
    var kf = mobile_wire_ctx::KmobFrame {
        frame_version: mobile_wire_ctx::KMOB_VERSION_V2,
        width_pt:      393,
        height_pt:     852,
        scale_x:       3,
        dark_mode:     true,
        clear_rgba:    303174399,
        counter:       7,
        reload_gen:    1,
        ..
    };
    kf.ops.push(mobile_wire_ctx::KmobOp { kind: mobile_wire_ctx::OP_LAYER_BEGIN, x: 0, y: 0, w: 393, h: 852, aux: 1, aux2: 255, .. });
    kf.ops.push(mobile_wire_ctx::KmobOp { kind: mobile_wire_ctx::OP_BACKDROP_BLUR, x: 0, y: 0, w: 393, h: 82, aux: 16, fill_rgba: 404232396, .. });
    for i in 12 {
        kf.ops.push(mobile_wire_ctx::KmobOp {
            kind:      mobile_wire_ctx::OP_QUAD,
            x:         16, y: 96 + (i as! i32) * 56, w: 361, h: 46, radius: 10,
            fill_rgba: 505290495, border_rgba: 909522687, aux: 1, ..
        });
    }
    kf.ops.push(mobile_wire_ctx::KmobOp { kind: mobile_wire_ctx::OP_LAYER_END, x: 0, y: 0, w: 393, h: 852, aux: 1, .. });

    var wire_buf: u8[>..] = [];
    let t_enc0 = kboot_ddd::now_ms();
    var it_e: i32 = 0;
    while it_e < 50 {
        wire_buf.clear();
        let _ = mobile_wire_ctx::encode_kmob_frame(kf, wire_buf);
        it_e += 1;
    }
    let t_enc1 = kboot_ddd::now_ms();
    let enc_us = ((t_enc1 - t_enc0) * 1000) / 50;

    var dec_frame = mobile_wire_ctx::KmobFrame { .. };
    let t_dec0 = kboot_ddd::now_ms();
    var it_d: i32 = 0;
    var dec_ok = false;
    while it_d < 50 {
        dec_ok = mobile_wire_ctx::decode_kmob_frame(wire_buf[..], dec_frame);
        it_d += 1;
    }
    let t_dec1 = kboot_ddd::now_ms();
    let dec_us = ((t_dec1 - t_dec0) * 1000) / 50;
    let fhash = mobile_wire_ctx::compute_kmob_frame_hash(wire_buf[..]);

    // 2. Real KGPUI headless GPU frame render + RGBA readback + PNG encode (960x600)
    var gpu_ok = false;
    var frame_ms:      i64      = 0;
    var png_ms:        i64      = 0;
    var png_bytes:     i64      = 0;
    var host_open_ms:  i64      = 0;
    var view_build_ms: i64      = 0;
    var readback_ms:   i64      = 0;
    var rw:            i32      = 960;
    var rh:            i32      = 600;
    var drv_name:      u8[..63] = "";
    let t_open0 = kboot_ddd::now_ms();
    var host = desktop::Host { .. };
    if host.open("KAct GPU Probe", 960, 600, true) {
        host_open_ms = kboot_ddd::now_ms() - t_open0;
        var images = desktop::Images { .. };
        defer host.close(images);
        drv_name = kboot_ddd::clip(gfx::driver(), 63);
        var tree = kgpui::Tree { .. };
        var elements = kgpui::Elements { .. };
        var scene = kgpui::Scene { .. };
        let no_bind:  kgpui::Binding[0]      = [];
        let no_faces: kgpui::TrueTypeFace[0] = [];
        let fonts = desktop::Fonts { faces: no_faces[..], revision: 1, scale: 1, default_size: 12.0 };
        let t_view0 = kboot_ddd::now_ms();
        let rendered = host.render_view(tree, elements, fonts) { draft =>
            let r = draft.child(-1, kgpui::div(1).flex_col().size_full().bg(kgpui::rgb(0x11151d)).p(32), "", "GPU Probe");
            let _ = draft.child(r, draft.keyed(r, "card").size_full().rounded(12).bg(kgpui::rgb(0x1c222e)).border_1().border_color(kgpui::rgb(0x3b82f6)), "");
        };
        view_build_ms = kboot_ddd::now_ms() - t_view0;
        // Prime the graphics pipeline once so the measured sample represents
        // an interactive frame after initialization rather than shader/cache
        // creation work.
        if rendered && host.begin_frame(tree, no_bind[..]) {
            let full_r = kgpui::Rect { 0.0, 0.0, 960.0, 600.0 };
            scene.draw(full_r, full_r, kgpui::rgb(0x11151d).ink, kgpui::Paint.Fill { 0.0 }, 1.0);
            let card_r = kgpui::Rect { 32.0, 32.0, 896.0, 536.0 };
            scene.draw(full_r, card_r, kgpui::rgb(0x1c222e).ink, kgpui::Paint.Fill { 12.0 }, 1.0);
            scene.draw(full_r, card_r, kgpui::rgb(0x3b82f6).ink, kgpui::Paint.Stroke { 12.0, 1.5 }, 0.9);
            let _ = host.finish_frame(scene, images, 0, fonts);
            scene.reset();
        }
        let t_r0 = kboot_ddd::now_ms();
        if rendered && host.begin_frame(tree, no_bind[..]) {
            let full_r = kgpui::Rect { 0.0, 0.0, 960.0, 600.0 };
            scene.draw(full_r, full_r, kgpui::rgb(0x11151d).ink, kgpui::Paint.Fill { 0.0 }, 1.0);
            let card_r = kgpui::Rect { 32.0, 32.0, 896.0, 536.0 };
            scene.draw(full_r, card_r, kgpui::rgb(0x1c222e).ink, kgpui::Paint.Fill { 12.0 }, 1.0);
            scene.draw(full_r, card_r, kgpui::rgb(0x3b82f6).ink, kgpui::Paint.Stroke { 12.0, 1.5 }, 0.9);
            if host.finish_frame(scene, images, 0, fonts) {
                frame_ms = kboot_ddd::now_ms() - t_r0;
                let t_read0 = kboot_ddd::now_ms();
                let pixels = gfx::read_pixels(gfx::screen());
                readback_ms = kboot_ddd::now_ms() - t_read0;
                let sz = gfx::screen_size();
                if sz.x > 0 { rw = sz.x; }
                if sz.y > 0 { rh = sz.y; }
                let t_p0 = kboot_ddd::now_ms();
                var png: u8[>..] = [];
                if png_encoder::encode_rgba_png(pixels, rw, rh, png) && png.len > 100 {
                    png_ms = kboot_ddd::now_ms() - t_p0;
                    png_bytes = png.len;
                    gpu_ok = true;
                }
            }
        }
    }

    let is_macos = file_exists("/System/Library/CoreServices/SystemVersion.plist");
    let has_metal = is_macos;
    var vk_p: u8[>..] = [];
    let has_vulkan = host_exec::find_bin("vulkaninfo", vk_p);
    var ccl = false; var lld = false; var osl = false; var wsdk = false;
    has_win_cross_tools(ccl, lld, osl, wsdk);

    out.append("{\"schemaVersion\":1,\"wireVersion\":3,\"ok\":"); out.append(if gpu_ok && dec_ok { "true" } else { "false" });
    out.append(",\"gfx_driver\":\""); jesc(out, drv_name[..]);
    out.append("\",\"graphics_api\":\""); out.append(if has_metal { "Metal" } else if has_vulkan { "Vulkan" } else { "Software" });
    out.append("\",\"resolution\":\""); out.append(str(rw, "x", rh)[..]);
    out.append("\",\"frame_render_ms\":"); out.append(str(frame_ms)[..]);
    out.append(",\"host_open_ms\":"); out.append(str(host_open_ms)[..]);
    out.append(",\"view_build_ms\":"); out.append(str(view_build_ms)[..]);
    out.append(",\"readback_ms\":"); out.append(str(readback_ms)[..]);
    out.append(",\"png_encode_ms\":"); out.append(str(png_ms)[..]);
    out.append(",\"png_bytes\":"); out.append(str(png_bytes)[..]);
    out.append(",\"frameRenderMs\":"); out.append(str(frame_ms)[..]);
    out.append(",\"hostOpenMs\":"); out.append(str(host_open_ms)[..]);
    out.append(",\"viewBuildMs\":"); out.append(str(view_build_ms)[..]);
    out.append(",\"readbackMs\":"); out.append(str(readback_ms)[..]);
    out.append(",\"pngEncodeMs\":"); out.append(str(png_ms)[..]);
    out.append(",\"pngBytes\":"); out.append(str(png_bytes)[..]);
    out.append(",\"kmob_v2\":{");
    out.append("\"decode_ok\":"); out.append(if dec_ok { "true" } else { "false" });
    out.append(",\"frame_bytes\":"); out.append(str(wire_buf.len)[..]);
    out.append(",\"frame_hash\":"); out.append(str(fhash)[..]);
    out.append(",\"frameBytes\":"); out.append(str(wire_buf.len)[..]);
    out.append(",\"frameHash\":"); out.append(str(fhash)[..]);
    out.append(",\"decodeOk\":"); out.append(if dec_ok { "true" } else { "false" });
    out.append(",\"encode_us\":"); out.append(str(enc_us)[..]);
    out.append(",\"decode_us\":"); out.append(str(dec_us)[..]);
    out.append("},\"win_cross\":{");
    out.append("\"clang_cl\":"); out.append(if ccl { "true" } else { "false" });
    out.append(",\"lld_link\":"); out.append(if lld { "true" } else { "false" });
    out.append(",\"osslsigncode\":"); out.append(if osl { "true" } else { "false" });
    out.append(",\"win_sdk_dir\":"); out.append(if wsdk { "true" } else { "false" });
    out.append(",\"ready\":"); out.append(if ccl && lld && wsdk { "true" } else { "false" });
    out.append("}}");
    return gpu_ok && dec_ok;
}

fn push_matrix_row(out: u8[>..]&, idx: i32, id: const u8[:], label: const u8[:],
                   has_tc: bool, has_rt: bool, failed: bool, reason: const u8[:],
                   v_cnt: i32&, off_cnt: i32&, miss_cnt: i32&, fail_cnt: i32&) {
    let st = mobile_apple_auth_ctx::classify_platform_matrix_state(has_tc, has_rt, failed);
    if st == mobile_apple_auth_ctx::MATRIX_VERIFIED { v_cnt += 1; }
    else if st == mobile_apple_auth_ctx::MATRIX_OFFLINE_ARTIFACT { off_cnt += 1; }
    else if st == mobile_apple_auth_ctx::MATRIX_MISSING_SDK { miss_cnt += 1; }
    else { fail_cnt += 1; }
    if idx > 0 { out.push(','); }
    out.append("{\"id\":\""); jesc(out, id);
    out.append("\",\"label\":\""); jesc(out, label);
    out.append("\",\"state\":\""); out.append(mobile_apple_auth_ctx::matrix_state_name(st));
    out.append("\",\"code\":"); out.append(str(st)[..]);
    out.append(",\"reason\":\""); jesc(out, reason);
    out.append("\"}");
}

// Build honest 4-state platform compatibility matrix across all 10 mobile & cross-build targets.
fn build_platform_matrix_json(out: u8[>..]&) {
    out.clear();
    var k_p:     u8[>..] = []; let has_k = host_exec::find_bin("k", k_p);
    var sim_sdk: u8[>..] = []; let has_sim_sdk = mobile_ios_builder::resolve_ios_sdk_path("iphonesimulator", sim_sdk);
    var dev_sdk: u8[>..] = []; let has_dev_sdk = mobile_ios_builder::resolve_ios_sdk_path("iphoneos", dev_sdk);
    let has_sim_rt = mobile_device_driver::has_ios_sim_runtime();
    var ndk_p:    u8[>..] = []; let has_ndk = mobile_android_builder::find_ndk_clang(ndk_p);
    var bt_p:     u8[>..] = []; let has_bt = mobile_android_builder::find_android_build_tool("aapt2", bt_p);
    var adb_p:    u8[>..] = []; let has_adb = mobile_device_driver::find_android_bin("adb", adb_p);
    var gr_p:     u8[>..] = []; let has_gradle = mobile_android_builder::find_gradle_bin(gr_p);
    var zig_p:    u8[>..] = []; let has_zig = host_exec::find_bin("zig", zig_p);
    var isim_p:   u8[>..] = []; let has_isim = mobile_device_driver::find_isim_bin(isim_p);
    var buid_tmp: u8[>..] = []; let has_usbmux = mobile_usbmux_driver::read_buid(buid_tmp);
    var ccl = false; var lld = false; var osl = false; var wsdk = false;
    has_win_cross_tools(ccl, lld, osl, wsdk);

    let is_macos = file_exists("/System/Library/CoreServices/SystemVersion.plist");
    let host_os = if is_macos { "macos" } else { "linux" };

    var rows: u8[>..] = [];
    var vc:   i32     = 0; var oc: i32 = 0; var mc: i32 = 0; var fc: i32 = 0;

    push_matrix_row(rows, 0, "kui-desktop-gpu", "KUI + KGPUI Desktop Mobile Studio",
        has_k, has_k, false,
        if has_k { "k + KGPUI GPU host ready (live hot-reload)" } else { "k compiler missing" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 1, "ios-sim-app", "iOS Simulator .app (arm64 Mach-O)",
        has_k && has_sim_sdk, has_k && has_sim_sdk, false,
        if has_k && has_sim_sdk { "Xcode iPhoneSimulator SDK ready (signed arm64 .app)" } else { "iPhoneSimulator SDK missing" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 2, "ios-sim-live", "iOS Simulator Live Boot (xcrun simctl)",
        has_k && has_sim_sdk, has_sim_rt, false,
        if has_sim_rt { "iOS Simulator runtime installed" } else if has_sim_sdk { "SDK present; install iOS Simulator Runtime via `xcodebuild -downloadPlatform iOS`" } else { "Xcode SDK missing" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 3, "ios-device-ipa", "iOS Device .ipa (arm64 iphoneos)",
        has_k && has_dev_sdk, false, false,
        if has_k && has_dev_sdk { "iPhoneOS SDK ready (produces arm64 .ipa; connect physical device for live run)" } else { "iPhoneOS SDK missing" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 4, "android-arm64-so", "Android arm64-v8a JNI libkact_mobile.so",
        has_k && (has_ndk || has_zig), has_k && (has_ndk || has_zig), false,
        if has_ndk { "Android NDK clang ready" } else if has_zig { "zig cc cross-compiler ready (arm64-v8a ELF .so)" } else { "Install Android NDK or zig" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 5, "android-apk-live", "Android APK Build & ADB Live Install",
        has_k && has_ndk && has_gradle, has_adb, false,
        if has_ndk && has_gradle && has_adb { "Android SDK/NDK + Gradle + adb ready" } else { "Install Android SDK/NDK + gradle + adb" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 6, "wasm-web-preview", "Browser WebAssembly KMOB v2 Export",
        has_k && has_zig, has_k && has_zig, false,
        if has_k && has_zig { "k wasm32-wasip1 + zig cc reactor ready" } else { "Requires k >=0.9.3 and zig" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 7, "sideload-usbmux", "Native /var/run/usbmuxd Sideload Channel",
        has_usbmux, has_usbmux, false,
        if has_usbmux { "Live usbmuxd plist handshake verified (BUID readable)" } else { "usbmuxd daemon socket unavailable" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 8, "linux-isim", "Linux iOS Simulator (aurora-silicon/isim)",
        has_k && has_isim, has_isim, false,
        if has_isim { "isim/x86sim binary ready" } else { "Optional Linux iOS simulator (`isim`) not installed" },
        vc, oc, mc, fc);

    push_matrix_row(rows, 9, "win-cross-novm", "VM-less Windows Cross-Build (clang-cl + lld-link)",
        ccl && lld && wsdk, osl, false,
        if ccl && lld && wsdk { "clang-cl + lld-link + WIN_SDK_DIR ready" } else { "Install clang-cl + lld-link + WIN_SDK_DIR for VM-less Windows builds" },
        vc, oc, mc, fc);

    out.append("{\"ok\":true,\"host_os\":\""); out.append(host_os);
    out.append("\",\"summary\":{\"verified\":"); out.append(str(vc)[..]);
    out.append(",\"offline_artifact\":"); out.append(str(oc)[..]);
    out.append(",\"missing_sdk\":"); out.append(str(mc)[..]);
    out.append(",\"failing\":"); out.append(str(fc)[..]);
    out.append(",\"total\":10},\"targets\":[");
    out.append(rows[..]);
    out.append("]}");
}
