// Interface Layer: Standalone KMobile CLI Router.
// Supports both clean top-level commands (`kact mobile dev|init|build|run|devices|doctor|matrix|
// probe-gpu|serve-stream|export-web|usbmux|account|store|sideload|snap|mcp`) and legacy
// `kact mobile mobile <subcmd>` alias for seamless migration from `kact mobile`.

namespace mobile_cli;

import std;
import os;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.manifest;
import src.domain.mobile.toolchain;
import src.domain.mobile.sideload;
import src.presentation.mobile.session_model;
import src.presentation.mobile.kui_mobile_runtime;
import src.presentation.mobile.simulator.screen;
import src.infrastructure.mobile.device_driver;
import src.infrastructure.mobile.fast_runtime;
import src.infrastructure.mobile.native_simulator;
import src.infrastructure.mobile.frame_stream;
import src.infrastructure.mobile.web_exporter;
import src.infrastructure.mobile.sideload_driver;
import src.infrastructure.mobile.usbmux_driver;
import src.infrastructure.mobile.apple_portal;
import src.infrastructure.mobile.gpu_probe;
import src.application.mobile.hot_reload_service;
import src.application.mobile.simulator.fleet;
import src.application.mobile.simulator.scenario;
import .simulator_sample;
import .simulator_mcp;

const KMOBILE_VERSION: const u8[:] = "0.8.0-kact";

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

fn launch_kstudio_kact_panel(dir: const u8[:]) -> i32 {
    var kstudio_bin: u8[>..] = [];
    if env("KSTUDIO_BIN", kstudio_bin) && kstudio_bin.len > 0 && file_exists(kstudio_bin[..]) {
        // use KSTUDIO_BIN
    } else if file_exists("/Volumes/GXF-Q-8T/kense/kstudio/build/kstudio") {
        kstudio_bin.append("/Volumes/GXF-Q-8T/kense/kstudio/build/kstudio");
    } else if file_exists("/Applications/KStudio.app/Contents/MacOS/kstudio") {
        kstudio_bin.append("/Applications/KStudio.app/Contents/MacOS/kstudio");
    }
    if kstudio_bin.len > 0 {
        var argv_buf: u8[>..] = [];
        argv_buf.append(kstudio_bin[..]); argv_buf.push(0);
        if dir.len > 0 { argv_buf.append(dir); argv_buf.push(0); }
        argv_buf.append("--kact"); argv_buf.push(0);
        argv_buf.push(0);
        let h = proc_spawn_ex(argv_buf[..], dir, "", false, "", false, false);
        if h >= 0 {
            write_stdout("{\"ok\":true,\"host\":\"kstudio\",\"panel\":\"IDE_NAV_KACT\"}\n");
            return 0;
        }
    }
    write_stdout("{\"ok\":true,\"host\":\"kstudio\",\"panel\":\"IDE_NAV_KACT\",\"note\":\"Open KStudio and select the KAct ActivityBar menu (Shift+Cmd+K), or run headless via kact device/mobile/scenario/mcp\"}\n");
    return 0;
}


fn print_help() {
    write_stdout("kact mobile — Pure-K iOS & Android Mobile Studio (KUI + KGPUI + KMOB v3) & Native Sideload Store\n\n");
    write_stdout("Usage: kact mobile <command> [options]\n\n");
    write_stdout("Mobile Studio & Cross-Platform Build:\n");
    write_stdout("  studio [--dir DIR] [--port PORT] [--no-open]  Launch browser Studio (Android + Xcode + KUI side-by-side)\n");
    write_stdout("  studio mcp [--dir DIR]                        Run simulator fleet stdio JSON-RPC 2.0 MCP server (agent-scoped)\n");
    write_stdout("  studio scenario <FILE.json> [--dir DIR]       Run cross-platform multi-device scenario with owned-only cleanup\n");
    write_stdout("  dev [--dir DIR] [--tab 0..3]       Launch native KGPUI Mobile Studio & Sideload Store\n");
    write_stdout("  init [DIR] [--name NAME]           Scaffold a pure-K KUI+KGPUI KMOB v3 mobile app\n");
    write_stdout("  build --target native|ios-sim|ios-sim-universal|ios-device|android-so|android-apk|android-apk-release|android-aab|knix-arm64|macos-ios\n");
    write_stdout("  run --ios|--android [--engine sim|k-native|knix|kvmm-android|kvmm-ios|macos-ios] [--device SLUG] [--tap X Y] [--swipe X1 Y1 X2 Y2] [--pinch N] [--deep-link URL] [--landscape] [--keyboard] [--frames N] [--snapshot P] [--snap-png P]\n");
    write_stdout("  simulate [--ios|--android] [--dir DIR] [--device SLUG] [--out PNG] [--tap X Y] [--swipe X1 Y1 X2 Y2] [--pinch N] [--deep-link URL] [--landscape] [--keyboard] [--frames N]\n");
    write_stdout("  logs --ios|--android --udid ID     Fetch recent device/simulator logs\n");
    write_stdout("  open-url --ios|--android --udid ID <url>\n");
    write_stdout("  devices [--json]                   List virtual profiles, simctl/isim, usbmuxd USB & ADB devices\n");
    write_stdout("  doctor [--json]                    Check K, iOS SDK, simctl/isim, usbmuxd, Android NDK/Zig & ADB\n");
    write_stdout("  matrix [--json]                    Honest 4-state compatibility matrix across 10 cross-build targets\n");
    write_stdout("  probe-gpu [--json]                 Benchmark Metal/Vulkan KGPUI frame, PNG encode & KMOB v3 wire\n");
    write_stdout("  serve-stream [--dir DIR] [--port 18890]  Stream live KMOB v3 frames with ETag/304 & POST /kmob/touch\n");
    write_stdout("  export-web [--dir DIR] [--out DIR] Export standalone WebAssembly + Canvas KMOB v3 browser preview\n");
    write_stdout("  snap [--device SLUG] [--inspector-tab 0..3] [--dark|--light] [--zh|--en] [--live] [--out PNG]\n\n");
    write_stdout("Sideload Store (iLoader / AltStore v2 compatible):\n");
    write_stdout("  usbmux [--json]                    Live Pure-K /var/run/usbmuxd ReadBUID & ListDevices handshake\n");
    write_stdout("  account status|login|logout [...]  Anisette v3 + PBKDF2 GSA/Portal session (0600, zero plaintext pwd)\n");
    write_stdout("  store list|add-source|remove-source|install <app-id> [--dry-run]\n");
    write_stdout("  sideload inspect|certs|install|pairing|diagnose [...]\n\n");
    write_stdout("Agent Automation:\n");
    write_stdout("  mcp [--dir DIR] [--budget N]       Run 5-primitive deterministic stdio JSON-RPC 2.0 MCP server\n");
}


fn dispatch_owned(owned_argv: const u8[..512][:], start_idx: i64) -> i32 {
    var views: const u8[:][>..] = [];
    let self_bin: const u8[:] = if owned_argv.len > 0 { owned_argv[0][..] } else { "kact" };
    if start_idx >= 0 && start_idx < owned_argv.len {
        for i in start_idx..owned_argv.len {
            views.push(owned_argv[i][..]);
        }
    }
    return dispatch(self_bin, views[..]);
}

fn dispatch(self_bin: const u8[:], raw_args: const u8[:][:]) -> i32 {
    if raw_args.len == 0 {
        print_help();
        return 0;
    }
    var args = raw_args;
    let sub = args[0];
    let rest = if args.len > 1 { args[1..] } else { args[0..0] };

    if sub == "-h" || sub == "--help" || sub == "help" {
        print_help();
        return 0;
    }
    if sub == "-v" || sub == "--version" || sub == "version" {
        write_stdout(str("kact mobile ", KMOBILE_VERSION, "\n"));
        return 0;
    }
    if sub == "--kact-ipc" {
        return studio_sample::run();
    }
    if sub == "studio" {
        if rest.len > 0 && rest[0] == "mcp" {
            var dir: u8[..1024] = "";
            var i: i64 = 1;
            while i < rest.len {
                if (rest[i] == "-C" || rest[i] == "--dir") && i + 1 < rest.len {
                    dir.clear(); dir.append(kboot_ddd::clip(rest[i + 1], 1024)[..]); i += 2; continue;
                }
                i += 1;
            }
            return studio_mcp::run_stdio(dir[..], self_bin);
        }
        if rest.len > 0 && rest[0] == "scenario" {
            var dir: u8[..1024] = "";
            var file_path: u8[..1024] = "";
            var i: i64 = 1;
            while i < rest.len {
                if (rest[i] == "-C" || rest[i] == "--dir") && i + 1 < rest.len {
                    dir.clear(); dir.append(kboot_ddd::clip(rest[i + 1], 1024)[..]); i += 2; continue;
                }
                if !starts_with(rest[i], "-") && file_path.len == 0 {
                    file_path.append(kboot_ddd::clip(rest[i], 1024)[..]);
                }
                i += 1;
            }
            if file_path.len == 0 {
                write_stderr("Usage: kact mobile studio scenario <file.json> [--dir DIR]\n");
                return 1;
            }
            var raw: u8[>..] = [];
            if !read_file(file_path[..], raw) {
                write_stderr(str("kact mobile studio scenario: cannot read ", file_path[..], "\n")[..]);
                return 1;
            }
            install_cancel_handlers();
            var fleet = simulator_fleet::start(dir[..], self_bin);
            defer simulator_fleet::stop(fleet);
            var out: u8[>..] = [];
            let ok = simulator_scenario::run_json(fleet.bus, raw[..], false, out);
            out.push('\n');
            write_stdout(out[..]);
            return if ok { 0 } else { 1 };
        }
        var dir: u8[..1024] = "";
        var port: i32 = 0;
        var open_browser = true;
        var i: i64 = 0;
        while i < rest.len {
            if (rest[i] == "-C" || rest[i] == "--dir") && i + 1 < rest.len {
                dir.clear(); dir.append(kboot_ddd::clip(rest[i + 1], 1024)[..]); i += 2; continue;
            }
            if rest[i] == "--port" && i + 1 < rest.len {
                let v, ok = parse_int(rest[i + 1]);
                if ok && v >= 0 && v <= 65535 { port = v as! i32; }
                i += 2; continue;
            }
            if rest[i] == "--no-open" { open_browser = false; i += 1; continue; }
            i += 1;
        }
        let _ = port; let _ = open_browser;
        return launch_kstudio_kact_panel(dir[..]);
    }
    if sub == "scenario" {
        var dir: u8[..1024] = "";
        var file_path: u8[..1024] = "";
        var i: i64 = 0;
        while i < rest.len {
            if (rest[i] == "-C" || rest[i] == "--dir") && i + 1 < rest.len {
                dir.clear(); dir.append(kboot_ddd::clip(rest[i + 1], 1024)[..]); i += 2; continue;
            }
            if !starts_with(rest[i], "-") && file_path.len == 0 {
                file_path.append(kboot_ddd::clip(rest[i], 1024)[..]);
            }
            i += 1;
        }
        if file_path.len == 0 {
            write_stderr("Usage: kact mobile scenario <file.json> [--dir DIR]\n");
            return 1;
        }
        var raw: u8[>..] = [];
        if !read_file(file_path[..], raw) {
            write_stderr(str("kact mobile scenario: cannot read ", file_path[..], "\n")[..]);
            return 1;
        }
        install_cancel_handlers();
        var fleet = simulator_fleet::start(dir[..], self_bin);
        defer simulator_fleet::stop(fleet);
        var out: u8[>..] = [];
        let ok = simulator_scenario::run_json(fleet.bus, raw[..], false, out);
        out.push('\n');
        write_stdout(out[..]);
        return if ok { 0 } else { 1 };
    }
    if sub == "mcp" {
        var dir: u8[..255] = ".";
        var budget: i64 = 0;
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--budget" && i + 1 < rest.len { let v, ok = parse_int(rest[i + 1]); if ok { budget = v; } i += 2; continue; }
            if a == "--view" && i + 1 < rest.len { i += 2; continue; }
            i += 1;
        }
        let _ = budget;
        return studio_mcp::run_stdio(dir[..], self_bin);
    }
    if sub == "init" {
        var dir: u8[..255] = ".";
        var app_name: u8[..63] = "my_kui_mobile";
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if a == "--name" && i + 1 < rest.len { app_name = kboot_ddd::clip(rest[i + 1], 63); i += 2; continue; }
            if !starts_with(a, "-") { dir = kboot_ddd::clip(a, 255); }
            i += 1;
        }
        var msg: u8[>..] = [];
        let ok = mobile_device_driver::scaffold_kui_mobile_app(dir[..], app_name[..], msg);
        var out: u8[>..] = [];
        out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
        out.append(",\"dir\":\""); jesc(out, dir[..]);
        out.append("\",\"name\":\""); jesc(out, app_name[..]);
        out.append("\",\"message\":\""); jesc(out, msg[..]);
        out.append("\"}\n");
        write_stdout(out[..]);
        return if ok { 0 } else { 1 };
    }
    if sub == "doctor" {
        var jout: u8[>..] = [];
        mobile_device_driver::probe_mobile_doctor_json(jout);
        write_stdout(str(jout[..], "\n"));
        return 0;
    }
    if sub == "devices" {
        var as_json = false;
        for i in rest.len { if rest[i] == "--json" { as_json = true; } }
        var devs: mobile_device_ctx::HostMobileDevice[>..] = [];
        var ios_note: u8[>..] = [];
        var and_note: u8[>..] = [];
        let _ = mobile_device_driver::probe_ios_simulators(devs, ios_note);
        let _ = mobile_device_driver::probe_android_devices(devs, and_note);
        if as_json {
            var out: u8[>..] = [];
            out.append("{\"ok\":true,\"engine\":\"kui+kgpui\",\"ios_note\":\""); jesc(out, ios_note[..]);
            out.append("\",\"android_note\":\""); jesc(out, and_note[..]);
            out.append("\",\"virtual_devices\":[");
            for di in mobile_device_ctx::DEVICE_COUNT {
                if di > 0 { out.push(','); }
                let dp = mobile_device_ctx::profile_for(di);
                out.append("{\"slug\":\""); out.append(dp.slug[..]);
                out.append("\",\"name\":\""); jesc(out, dp.name[..]);
                out.append("\",\"os\":\""); out.append(dp.os_label[..]);
                out.append("\",\"width_pt\":"); out.append(str(dp.width_pt)[..]);
                out.append(",\"height_pt\":"); out.append(str(dp.height_pt)[..]);
                out.append(",\"scale_x\":"); out.append(str(dp.scale_x)[..]);
                out.append("}");
            }
            out.append("],\"host_devices\":[");
            for hi in devs.len {
                if hi > 0 { out.push(','); }
                let hd = devs[hi];
                out.append("{\"platform\":\""); out.append(if hd.platform == 0 { "ios" } else { "android" });
                out.append("\",\"udid\":\""); jesc(out, hd.udid[..]);
                out.append("\",\"name\":\""); jesc(out, hd.name[..]);
                out.append("\",\"runtime\":\""); jesc(out, hd.runtime[..]);
                out.append("\",\"state\":\""); jesc(out, hd.state[..]);
                out.append("\"}");
            }
            out.append("]}\n");
            write_stdout(out[..]);
        } else {
            write_stdout("Virtual KUI+KGPUI Devices:\n");
            for di in mobile_device_ctx::DEVICE_COUNT {
                let dp = mobile_device_ctx::profile_for(di);
                write_stdout(str("  - ", dp.slug[..], "  (", dp.name[..], ", ", dp.os_label[..], ", ", dp.width_pt, "x", dp.height_pt, " @", dp.scale_x, "x)\n"));
            }
            write_stdout(str("Host Simulators/Devices (iOS: ", ios_note[..], " | Android: ", and_note[..], "):\n"));
            for hi in devs.len {
                let hd = devs[hi];
                write_stdout(str("  - [", if hd.platform == 0 { "iOS" } else { "Android" }, "] ", hd.name[..], " (", hd.runtime[..], ") ", hd.state[..], " ", hd.udid[..], "\n"));
            }
        }
        return 0;
    }
    if sub == "dev" {
        var dir: u8[..255] = ".";
        var tab: i32 = 0;
        var i: i64 = 0;
        while i < rest.len {
            if (rest[i] == "-C" || rest[i] == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if rest[i] == "--tab" && i + 1 < rest.len { let v, ok = parse_int(rest[i + 1]); if ok { tab = v as! i32; } i += 2; continue; }
            i += 1;
        }
        install_cancel_handlers();
        let _ = tab;
        return launch_kstudio_kact_panel(dir[..]);
    }
    if sub == "snap" {
        var dir: u8[..255] = ".";
        var out_path: u8[..255] = "/tmp/kmobile-snap.png";
        var dev_slug: u8[..31] = "iphone-16-pro";
        var landscape = false;
        var dark = true;
        var en = false;
        var do_tap = false;
        var do_pinch = false;
        var do_kb = false;
        var do_live = false;
        var probe_host = false;
        var insp_tab: i32 = 0;
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if (a == "-o" || a == "--out") && i + 1 < rest.len { out_path = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--device" && i + 1 < rest.len { dev_slug = kboot_ddd::clip(rest[i + 1], 31); i += 2; continue; }
            if a == "--inspector-tab" && i + 1 < rest.len {
                let tv, ok_t = parse_int(rest[i + 1]);
                if ok_t && tv >= 0 && tv <= 3 { insp_tab = tv as! i32; }
                i += 2;
                continue;
            }
            if a == "--landscape" { landscape = true; i += 1; continue; }
            if a == "--dark" { dark = true; i += 1; continue; }
            if a == "--light" { dark = false; i += 1; continue; }
            if a == "--en" { en = true; i += 1; continue; }
            if a == "--zh" { en = false; i += 1; continue; }
            if a == "--tap" { do_tap = true; i += 1; continue; }
            if a == "--pinch" { do_pinch = true; i += 1; continue; }
            if a == "--keyboard" { do_kb = true; i += 1; continue; }
            if a == "--live" { do_live = true; i += 1; continue; }
            if a == "--probe-host" { probe_host = true; i += 1; continue; }
            i += 1;
        }
        var m = studio_model::StudioModel { .. };
        m.repo_dir = dir;
        m.theme = if dark { studio_model::THEME_DARK } else { studio_model::THEME_LIGHT };
        m.locale = if en { studio_model::LOCALE_EN } else { studio_model::LOCALE_ZH };
        m.mobile.device_idx = mobile_device_ctx::device_idx_from_slug(dev_slug[..]);
        m.mobile.orientation = if landscape { mobile_device_ctx::ORIENT_LANDSCAPE } else { mobile_device_ctx::ORIENT_PORTRAIT };
        m.mobile.dark_mode = dark;
        m.mobile.keyboard_open = do_kb;
        m.mobile.inspector_tab = insp_tab;
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
        if do_live && mobile_hot_reload_service::has_user_mobile_app(dir[..]) {
            let _ = mobile_hot_reload_service::rebuild_and_capture_live_frame(m, "snap_live");
        }
        let sp = mobile_device_ctx::profile_for(m.mobile.device_idx);
        let sw_pt = mobile_device_ctx::effective_width(sp.width_pt, sp.height_pt, m.mobile.orientation);
        let sh_pt = mobile_device_ctx::effective_height(sp.width_pt, sp.height_pt, m.mobile.orientation);
        if do_tap { kui_mobile_runtime::dispatch_touch_tap(m.mobile, sw_pt / 2, sh_pt / 3); }
        if do_pinch { kui_mobile_runtime::dispatch_touch_pinch(m.mobile, sw_pt / 2, sh_pt / 3, 1350); }
        var sc_snap = simulator_screen::Cache { .. };
        if !simulator_screen::render(sc_snap, m.mobile, sw_pt, sh_pt) || !write_file(out_path[..], sc_snap.png[..]) {
            write_stderr(str("kact mobile snap: failed rendering ", out_path[..], "\n"));
            return 1;
        }
        var sout: u8[>..] = [];
        sout.append("{\"ok\":true,\"engine\":\"kui+kgpui\",\"device\":\"");
        jesc(sout, dev_slug[..]);
        sout.append("\",\"live_user_mode\":");
        sout.append(if m.mobile.live_user_mode { "true" } else { "false" });
        sout.append(",\"draw_ops\":"); sout.append(str(m.mobile.last_draw_ops)[..]);
        sout.append(",\"kui_nodes\":"); sout.append(str(m.mobile.last_node_count)[..]);
        sout.append(",\"out\":\"");
        jesc(sout, out_path[..]);
        sout.append("\"}\n");
        write_stdout(sout[..]);
        return 0;
    }
    if sub == "simulate" {
        var dir: u8[..255] = ".";
        var plat: u8[..15] = "ios";
        var device: u8[..31] = "";
        var out_png: u8[..255] = "";
        var tap_x: i32 = -1;
        var tap_y: i32 = -1;
        var pinch_milli: i32 = 0;
        var swipe_x1: i32 = -1;
        var swipe_y1: i32 = -1;
        var swipe_x2: i32 = -1;
        var swipe_y2: i32 = -1;
        var deep_link: u8[..255] = "";
        var landscape = false;
        var keyboard = false;
        var frames: i32 = 1;
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--ios" { plat = "ios"; i += 1; continue; }
            if a == "--android" { plat = "android"; i += 1; continue; }
            if a == "--device" && i + 1 < rest.len { device = kboot_ddd::clip(rest[i + 1], 31); i += 2; continue; }
            if (a == "--out" || a == "--snap-png") && i + 1 < rest.len { out_png = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--landscape" { landscape = true; i += 1; continue; }
            if a == "--deep-link" && i + 1 < rest.len { deep_link = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--tap" && i + 2 < rest.len {
                let tx, ok_x = parse_int(rest[i + 1]); let ty, ok_y = parse_int(rest[i + 2]);
                if ok_x && ok_y { tap_x = tx as! i32; tap_y = ty as! i32; }
                i += 3; continue;
            }
            if a == "--swipe" && i + 4 < rest.len {
                let x1, ok_x1 = parse_int(rest[i + 1]); let y1, ok_y1 = parse_int(rest[i + 2]);
                let x2, ok_x2 = parse_int(rest[i + 3]); let y2, ok_y2 = parse_int(rest[i + 4]);
                if ok_x1 && ok_y1 && ok_x2 && ok_y2 {
                    swipe_x1 = x1 as! i32; swipe_y1 = y1 as! i32; swipe_x2 = x2 as! i32; swipe_y2 = y2 as! i32;
                }
                i += 5; continue;
            }
            if a == "--pinch" && i + 1 < rest.len { let v, ok_p = parse_int(rest[i + 1]); if ok_p { pinch_milli = v as! i32; } i += 2; continue; }
            if a == "--keyboard" { keyboard = true; i += 1; continue; }
            if a == "--frames" && i + 1 < rest.len { let v, ok_f = parse_int(rest[i + 1]); if ok_f { frames = v as! i32; } i += 2; continue; }
            i += 1;
        }
        var sj: u8[>..] = []; var se: u8[>..] = [];
        let ok_s = mobile_native_simulator::run_native_simulator(
            dir[..], plat[..], device[..], out_png[..], tap_x, tap_y, pinch_milli, keyboard, frames,
            swipe_x1, swipe_y1, swipe_x2, swipe_y2, deep_link[..], landscape, sj, se,
        );
        if ok_s { write_stdout(sj[..]); return 0; }
        var sf: u8[>..] = [];
        sf.append("{\"ok\":false,\"engine\":\"k-native-simulator\",\"official_simulator\":false,\"error\":\""); jesc(sf, se[..]); sf.append("\"}\n");
        write_stdout(sf[..]);
        return 1;
    }
    if sub == "run" {
        var dir: u8[..255] = ".";
        var plat: u8[..15] = "ios";
        var engine: u8[..31] = "sim";
        var udid: u8[..127] = "";
        var entry: u8[..127] = "";
        var app_name: u8[..63] = "";
        var bundle_id: u8[..127] = "";
        var sim_device: u8[..31] = "";
        var deep_link: u8[..255] = "";
        var sim_tap_x: i32 = -1;
        var sim_tap_y: i32 = -1;
        var sim_pinch_milli: i32 = 0;
        var sim_swipe_x1: i32 = -1;
        var sim_swipe_y1: i32 = -1;
        var sim_swipe_x2: i32 = -1;
        var sim_swipe_y2: i32 = -1;
        var sim_keyboard = false;
        var sim_landscape = false;
        var sim_frames: i32 = 1;
        var kernel_p: u8[..255] = "";
        var ramdisk_p: u8[..255] = "";
        var snapshot_p: u8[..255] = "";
        var snap_out: u8[..255] = "";
        var stop_marker: u8[..127] = "";
        var snap_png: u8[..255] = "";
        var max_ms: i64 = 5000;
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--ios" { plat = "ios"; i += 1; continue; }
            if a == "--android" { plat = "android"; i += 1; continue; }
            if a == "--engine" && i + 1 < rest.len { engine = kboot_ddd::clip(rest[i + 1], 31); i += 2; continue; }
            if a == "--udid" && i + 1 < rest.len { udid = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--entry" && i + 1 < rest.len { entry = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--name" && i + 1 < rest.len { app_name = kboot_ddd::clip(rest[i + 1], 63); i += 2; continue; }
            if a == "--bundle-id" && i + 1 < rest.len { bundle_id = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--device" && i + 1 < rest.len { sim_device = kboot_ddd::clip(rest[i + 1], 31); i += 2; continue; }
            if a == "--deep-link" && i + 1 < rest.len { deep_link = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--landscape" { sim_landscape = true; i += 1; continue; }
            if a == "--keyboard" { sim_keyboard = true; i += 1; continue; }
            if a == "--tap" && i + 2 < rest.len {
                let tx, ok_tx = parse_int(rest[i + 1]); let ty, ok_ty = parse_int(rest[i + 2]);
                if ok_tx && ok_ty { sim_tap_x = tx as! i32; sim_tap_y = ty as! i32; }
                i += 3; continue;
            }
            if a == "--swipe" && i + 4 < rest.len {
                let x1, ok_x1 = parse_int(rest[i + 1]); let y1, ok_y1 = parse_int(rest[i + 2]);
                let x2, ok_x2 = parse_int(rest[i + 3]); let y2, ok_y2 = parse_int(rest[i + 4]);
                if ok_x1 && ok_y1 && ok_x2 && ok_y2 {
                    sim_swipe_x1 = x1 as! i32; sim_swipe_y1 = y1 as! i32;
                    sim_swipe_x2 = x2 as! i32; sim_swipe_y2 = y2 as! i32;
                }
                i += 5; continue;
            }
            if a == "--pinch" && i + 1 < rest.len { let v, ok_p = parse_int(rest[i + 1]); if ok_p { sim_pinch_milli = v as! i32; } i += 2; continue; }
            if a == "--frames" && i + 1 < rest.len { let v, ok_f = parse_int(rest[i + 1]); if ok_f { sim_frames = v as! i32; } i += 2; continue; }
            if a == "--kernel" && i + 1 < rest.len { kernel_p = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--ramdisk" && i + 1 < rest.len { ramdisk_p = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--snapshot" && i + 1 < rest.len { snapshot_p = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--snapshot-out" && i + 1 < rest.len { snap_out = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--stop-marker" && i + 1 < rest.len { stop_marker = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--snap-png" && i + 1 < rest.len { snap_png = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--max-ms" && i + 1 < rest.len { let v, ok_m = parse_int(rest[i + 1]); if ok_m && v > 0 { max_ms = v; } i += 2; continue; }
            i += 1;
        }
        let eng_id = mobile_toolchain_ctx::parse_run_engine(engine[..]);
        if !mobile_toolchain_ctx::is_valid_run_engine(eng_id) {
            write_stderr("kact mobile run: invalid --engine (expected sim|k-native|knix|kvmm-android|kvmm-ios|macos-ios)\n");
            return 1;
        }
        if eng_id == mobile_toolchain_ctx::ENGINE_KVMM_ANDROID || eng_id == mobile_toolchain_ctx::ENGINE_KVMM_IOS {
            let prof = if eng_id == mobile_toolchain_ctx::ENGINE_KVMM_IOS { "ios-vphone" } else { "android" };
            var kj: u8[>..] = []; var kerr: u8[>..] = [];
            let ok_v = mobile_fast_runtime::run_kvmm_vm(prof, kernel_p[..], ramdisk_p[..], snapshot_p[..], snap_out[..], stop_marker[..], max_ms, kj, kerr);
            if ok_v { write_stdout(kj[..]); return 0; }
            var je: u8[>..] = [];
            je.append("{\"ok\":false,\"engine\":\""); je.append(engine[..]);
            je.append("\",\"error\":\""); jesc(je, kerr[..]);
            je.append("\"}\n");
            write_stdout(je[..]);
            return 1;
        }
        var mf = mobile_manifest_ctx::MobileAppManifest { .. };
        var mraw: u8[>..] = [];
        if file_exists(str(dir[..], "/kmobile.kcl")[..]) && read_file(str(dir[..], "/kmobile.kcl")[..], mraw) {
            let _ = mobile_manifest_ctx::parse_manifest_text(mraw[..], mf);
        } else if file_exists(str(dir[..], "/kact.kcl")[..]) && read_file(str(dir[..], "/kact.kcl")[..], mraw) {
            let _ = mobile_manifest_ctx::parse_manifest_text(mraw[..], mf);
        }
        if entry.len == 0 { entry = if mf.loaded { mf.entry } else { kboot_ddd::clip("app.k", 127) }; }
        if app_name.len == 0 { app_name = if mf.loaded { kboot_ddd::clip(mf.name[..], 63) } else { kboot_ddd::clip("kui_mobile_app", 63) }; }
        if bundle_id.len == 0 { bundle_id = if mf.loaded { mf.bundle_id } else { kboot_ddd::clip("dev.kense.mobile", 127) }; }
        if eng_id == mobile_toolchain_ctx::ENGINE_K_NATIVE {
            var kj: u8[>..] = []; var ke: u8[>..] = [];
            let selected_device = if sim_device.len > 0 { sim_device[..] } else if plat[..] == "android" { "pixel-9-pro" } else { "iphone-16-pro" };
            if mobile_native_simulator::run_native_simulator(
                dir[..], plat[..], selected_device, snap_png[..], sim_tap_x, sim_tap_y,
                sim_pinch_milli, sim_keyboard, sim_frames, sim_swipe_x1, sim_swipe_y1,
                sim_swipe_x2, sim_swipe_y2, deep_link[..], sim_landscape, kj, ke,
            ) {
                write_stdout(kj[..]); return 0;
            }
            var je: u8[>..] = [];
            je.append("{\"ok\":false,\"engine\":\"k-native-simulator\",\"official_simulator\":false,\"error\":\""); jesc(je, ke[..]); je.append("\"}\n");
            write_stdout(je[..]);
            return 1;
        }
        if eng_id == mobile_toolchain_ctx::ENGINE_KNIX || eng_id == mobile_toolchain_ctx::ENGINE_MACOS_IOS {
            let tgt = if eng_id == mobile_toolchain_ctx::ENGINE_KNIX { "knix-arm64" } else { "macos-ios" };
            var art_p: u8[>..] = []; var blog: u8[>..] = [];
            if !mobile_device_driver::build_mobile_artifact(dir[..], entry[..], app_name[..], bundle_id[..], tgt, art_p, blog) {
                var jerr: u8[>..] = [];
                jerr.append("{\"ok\":false,\"stage\":\"build\",\"engine\":\""); jerr.append(engine[..]);
                jerr.append("\",\"log\":\""); jesc(jerr, kboot_ddd::clip(blog[..], 380)[..]);
                jerr.append("\"}\n");
                write_stdout(jerr[..]);
                return 1;
            }
            var rj: u8[>..] = []; var rerr: u8[>..] = [];
            let ok_r = if eng_id == mobile_toolchain_ctx::ENGINE_KNIX {
                mobile_fast_runtime::run_knix_arm64_elf(art_p[..], rj, rerr)
            } else {
                mobile_fast_runtime::run_macos_ios_host(art_p[..], snap_png[..], rj, rerr)
            };
            if ok_r { write_stdout(rj[..]); return 0; }
            var jfail: u8[>..] = [];
            jfail.append("{\"ok\":false,\"stage\":\"run\",\"engine\":\""); jfail.append(engine[..]);
            jfail.append("\",\"error\":\""); jesc(jfail, rerr[..]);
            jfail.append("\"}\n");
            write_stdout(jfail[..]);
            return 1;
        }
        let build_tgt = if plat[..] == "ios" { "ios-sim" } else { "android-apk" };
        var art_p: u8[>..] = []; var blog: u8[>..] = [];
        let ok_b = mobile_device_driver::build_mobile_artifact(dir[..], entry[..], app_name[..], bundle_id[..], build_tgt, art_p, blog);
        if !ok_b {
            var jerr: u8[>..] = [];
            jerr.append("{\"ok\":false,\"stage\":\"build\",\"platform\":\""); jerr.append(plat[..]);
            jerr.append("\",\"log\":\""); jesc(jerr, kboot_ddd::clip(blog[..], 380)[..]);
            jerr.append("\"}\n");
            write_stdout(jerr[..]);
            return 1;
        }
        if udid.len == 0 {
            var devs: mobile_device_ctx::HostMobileDevice[>..] = [];
            var n1: u8[>..] = [];
            if plat[..] == "ios" { let _ = mobile_device_driver::probe_ios_simulators(devs, n1); }
            else { let _ = mobile_device_driver::probe_android_devices(devs, n1); }
            for di in devs.len {
                if udid.len == 0 || devs[di].state[..] == "Booted" || devs[di].state[..] == "device" {
                    udid = kboot_ddd::clip(devs[di].udid[..], 127);
                    if devs[di].state[..] == "Booted" || devs[di].state[..] == "device" { break; }
                }
            }
        }
        if udid.len == 0 {
            var jnd: u8[>..] = [];
            jnd.append("{\"ok\":false,\"stage\":\"deploy\",\"platform\":\""); jnd.append(plat[..]);
            jnd.append("\",\"artifact\":\""); jesc(jnd, art_p[..]);
            jnd.append("\",\"error\":\"no target simulator/device found (pass --udid or install runtime)\"}\n");
            write_stdout(jnd[..]);
            return 1;
        }
        var dmsg: u8[>..] = [];
        let ok_d = if plat[..] == "ios" {
            mobile_device_driver::install_and_launch_ios_simulator(udid[..], art_p[..], bundle_id[..], deep_link[..], dmsg)
        } else {
            mobile_device_driver::install_and_launch_android(udid[..], art_p[..], bundle_id[..], deep_link[..], dmsg)
        };
        var jout: u8[>..] = [];
        jout.append("{\"ok\":"); jout.append(if ok_d { "true" } else { "false" });
        jout.append(",\"platform\":\""); jout.append(plat[..]);
        jout.append("\",\"udid\":\""); jesc(jout, udid[..]);
        jout.append("\",\"artifact\":\""); jesc(jout, art_p[..]);
        jout.append("\",\"message\":\""); jesc(jout, dmsg[..]);
        jout.append("\"}\n");
        write_stdout(jout[..]);
        return if ok_d { 0 } else { 1 };
    }
    if sub == "open-url" {
        var plat: u8[..15] = "ios";
        var udid: u8[..127] = "";
        var url: u8[..255] = "";
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if a == "--ios" { plat = "ios"; i += 1; continue; }
            if a == "--android" { plat = "android"; i += 1; continue; }
            if a == "--udid" && i + 1 < rest.len { udid = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if !starts_with(a, "-") { url = kboot_ddd::clip(a, 255); }
            i += 1;
        }
        if !mobile_toolchain_ctx::validate_deep_link(url[..]) {
            write_stderr("kact mobile open-url: invalid or missing deep link URL\n");
            return 1;
        }
        if !mobile_toolchain_ctx::validate_udid(udid[..]) {
            write_stderr("kact mobile open-url: invalid or missing --udid\n");
            return 1;
        }
        var omsg: u8[>..] = [];
        let ok_o = if plat[..] == "ios" {
            mobile_device_driver::open_url_ios_simulator(udid[..], url[..], omsg)
        } else {
            mobile_device_driver::open_url_android(udid[..], url[..], omsg)
        };
        var jout: u8[>..] = [];
        jout.append("{\"ok\":"); jout.append(if ok_o { "true" } else { "false" });
        jout.append(",\"platform\":\""); jout.append(plat[..]);
        jout.append("\",\"message\":\""); jesc(jout, omsg[..]);
        jout.append("\"}\n");
        write_stdout(jout[..]);
        return if ok_o { 0 } else { 1 };
    }
    if sub == "logs" {
        var plat: u8[..15] = "android";
        var udid: u8[..127] = "";
        var lines: i32 = 80;
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if a == "--ios" { plat = "ios"; i += 1; continue; }
            if a == "--android" { plat = "android"; i += 1; continue; }
            if a == "--udid" && i + 1 < rest.len { udid = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--lines" && i + 1 < rest.len { let v, ok_l = parse_int(rest[i + 1]); if ok_l { lines = v as! i32; } i += 2; continue; }
            i += 1;
        }
        var lout: u8[>..] = []; var lerr: u8[>..] = [];
        let ok_l = mobile_device_driver::fetch_device_logs(plat[..], udid[..], lines, lout, lerr);
        if ok_l { write_stdout(lout[..]); return 0; }
        write_stderr(str("kact mobile logs error: ", lerr[..], "\n")[..]);
        return 1;
    }
    if sub == "build" {
        var dir: u8[..255] = ".";
        var target: u8[..31] = "native";
        var entry: u8[..127] = "";
        var app_name: u8[..63] = "";
        var bundle_id: u8[..127] = "";
        var opts = mobile_device_driver::MobileBuildOpts { .. };
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--target" && i + 1 < rest.len { target = kboot_ddd::clip(rest[i + 1], 31); i += 2; continue; }
            if a == "--entry" && i + 1 < rest.len { entry = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--name" && i + 1 < rest.len { app_name = kboot_ddd::clip(rest[i + 1], 63); i += 2; continue; }
            if a == "--bundle-id" && i + 1 < rest.len { bundle_id = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--version" && i + 1 < rest.len { opts.version_name = kboot_ddd::clip(rest[i + 1], 31); i += 2; continue; }
            if a == "--version-code" && i + 1 < rest.len { let v, ok_vc = parse_int(rest[i + 1]); if ok_vc { opts.version_code = v as! i32; } i += 2; continue; }
            if a == "--abis" && i + 1 < rest.len { opts.abis_csv = kboot_ddd::clip(rest[i + 1], 63); i += 2; continue; }
            if a == "--release" { opts.release_mode = true; i += 1; continue; }
            if a == "--keystore" && i + 1 < rest.len { opts.keystore_path = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--key-alias" && i + 1 < rest.len { opts.key_alias = kboot_ddd::clip(rest[i + 1], 63); i += 2; continue; }
            if a == "--sign-identity" && i + 1 < rest.len { opts.sign_identity = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--provisioning-profile" && i + 1 < rest.len { opts.provisioning_profile = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--entitlements" && i + 1 < rest.len { opts.entitlements_path = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            i += 1;
        }
        var out_p: u8[>..] = []; var log_buf: u8[>..] = [];
        let ok = mobile_device_driver::build_mobile_artifact_ex(dir[..], entry[..], app_name[..], bundle_id[..], target[..], opts, out_p, log_buf);
        var jout: u8[>..] = [];
        jout.append("{\"ok\":"); jout.append(if ok { "true" } else { "false" });
        jout.append(",\"target\":\""); jesc(jout, target[..]);
        jout.append("\",\"artifact\":\""); jesc(jout, out_p[..]);
        let log_tail = if log_buf.len > 511 { log_buf[(log_buf.len - 511)..] } else { log_buf[..] };
        jout.append("\",\"log\":\""); jesc(jout, log_tail);
        jout.append("\"}\n");
        write_stdout(jout[..]);
        return if ok { 0 } else { 1 };
    }
    if sub == "export-web" {
        var dir: u8[..255] = ".";
        var entry: u8[..127] = "";
        var app_name: u8[..63] = "";
        var out_dir: u8[..255] = "";
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--entry" && i + 1 < rest.len { entry = kboot_ddd::clip(rest[i + 1], 127); i += 2; continue; }
            if a == "--name" && i + 1 < rest.len { app_name = kboot_ddd::clip(rest[i + 1], 63); i += 2; continue; }
            if (a == "-o" || a == "--out") && i + 1 < rest.len { out_dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            i += 1;
        }
        var mf = mobile_manifest_ctx::MobileAppManifest { .. };
        var mraw: u8[>..] = [];
        if file_exists(str(dir[..], "/kmobile.kcl")[..]) && read_file(str(dir[..], "/kmobile.kcl")[..], mraw) {
            let _ = mobile_manifest_ctx::parse_manifest_text(mraw[..], mf);
        } else if file_exists(str(dir[..], "/kact.kcl")[..]) && read_file(str(dir[..], "/kact.kcl")[..], mraw) {
            let _ = mobile_manifest_ctx::parse_manifest_text(mraw[..], mf);
        }
        if entry.len == 0 { entry = if mf.loaded { mf.entry } else { kboot_ddd::clip("app.k", 127) }; }
        if app_name.len == 0 { app_name = if mf.loaded { kboot_ddd::clip(mf.name[..], 63) } else { kboot_ddd::clip("kui_mobile_app", 63) }; }
        var html_p: u8[>..] = []; var log_buf: u8[>..] = [];
        let ok = mobile_web_exporter::export_web_preview(dir[..], entry[..], app_name[..], out_dir[..], html_p, log_buf);
        var jout: u8[>..] = [];
        jout.append("{\"ok\":"); jout.append(if ok { "true" } else { "false" });
        jout.append(",\"html\":\""); jesc(jout, html_p[..]);
        let log_tail = if log_buf.len > 511 { log_buf[(log_buf.len - 511)..] } else { log_buf[..] };
        jout.append("\",\"log\":\""); jesc(jout, log_tail);
        jout.append("\"}\n");
        write_stdout(jout[..]);
        return if ok { 0 } else { 1 };
    }
    if sub == "serve-stream" || sub == "stream" {
        var dir: u8[..255] = ".";
        var port: i32 = 18890;
        var max_reqs: i64 = 0;
        var i: i64 = 0;
        while i < rest.len {
            let a = rest[i];
            if (a == "-C" || a == "--dir") && i + 1 < rest.len { dir = kboot_ddd::clip(rest[i + 1], 255); i += 2; continue; }
            if a == "--port" && i + 1 < rest.len { let v, ok_p = parse_int(rest[i + 1]); if ok_p { port = v as! i32; } i += 2; continue; }
            if a == "--max-requests" && i + 1 < rest.len { let v, ok_m = parse_int(rest[i + 1]); if ok_m { max_reqs = v; } i += 2; continue; }
            i += 1;
        }
        install_cancel_handlers();
        var m = studio_model::StudioModel { .. };
        m.repo_dir = dir;
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
        if mobile_hot_reload_service::has_user_mobile_app(dir[..]) {
            let _ = mobile_hot_reload_service::rebuild_and_capture_live_frame(m, "stream_start");
        }
        let _ = kui_mobile_runtime::step_mobile_frame(m.mobile, 16, true);
        var srv = mobile_frame_stream::MobileStreamServer { .. };
        if !mobile_frame_stream::start_stream(srv, port) {
            write_stderr(str("kact mobile serve-stream: failed binding 127.0.0.1:", port, "\n"));
            return 1;
        }
        defer mobile_frame_stream::stop_stream(srv);
        write_stdout(str("{\"ok\":true,\"listening\":\"http://127.0.0.1:", srv.port, "/kmob/meta\"}\n"));
        while !is_cancelled() {
            let _ = mobile_frame_stream::poll_once(srv, m.mobile, 100);
            if max_reqs > 0 && srv.requests_served >= max_reqs { break; }
        }
        return 0;
    }
    if sub == "usbmux" {
        var probe_ld = false;
        for i in rest.len { if rest[i] == "--probe-lockdown" { probe_ld = true; } }
        var jout: u8[>..] = [];
        let ok = mobile_usbmux_driver::probe_usbmux_ex_json(probe_ld, jout);
        write_stdout(str(jout[..], "\n"));
        return if ok { 0 } else { 1 };
    }
    if sub == "account" {
        let asub = if rest.len > 0 { rest[0] } else { "status" };
        let arest = if rest.len > 1 { rest[1..] } else { rest[0..0] };
        if asub == "status" {
            var jout: u8[>..] = [];
            mobile_apple_portal::account_status_json(jout);
            write_stdout(str(jout[..], "\n"));
            return 0;
        }
        if asub == "logout" {
            var msg: u8[>..] = [];
            let _ = mobile_apple_portal::logout_account_session(msg);
            var jout: u8[>..] = [];
            jout.append("{\"ok\":true,\"authenticated\":false,\"message\":\"");
            jesc(jout, msg[..]);
            jout.append("\"}\n");
            write_stdout(jout[..]);
            return 0;
        }
        if asub == "login" {
            var apple_id: u8[..127] = "";
            var password: u8[..127] = "";
            var ani_url: u8[..191] = "";
            var por_url: u8[..191] = "";
            var two_fa: u8[..15] = "";
            var i: i64 = 0;
            while i < arest.len {
                let a = arest[i];
                if a == "--apple-id" && i + 1 < arest.len { apple_id = kboot_ddd::clip(arest[i + 1], 127); i += 2; continue; }
                if a == "--password" && i + 1 < arest.len { password = kboot_ddd::clip(arest[i + 1], 127); i += 2; continue; }
                if a == "--password-stdin" { var pline: u8[>..] = []; if read_line(pline) { password = kboot_ddd::clip(trim(pline[..]), 127); } i += 1; continue; }
                if a == "--anisette-url" && i + 1 < arest.len { ani_url = kboot_ddd::clip(arest[i + 1], 191); i += 2; continue; }
                if a == "--portal-url" && i + 1 < arest.len { por_url = kboot_ddd::clip(arest[i + 1], 191); i += 2; continue; }
                if a == "--2fa" && i + 1 < arest.len { two_fa = kboot_ddd::clip(arest[i + 1], 15); i += 2; continue; }
                i += 1;
            }
            if password.len == 0 {
                var epwd: u8[>..] = [];
                if env("KACT_APPLE_PASSWORD", epwd) && epwd.len > 0 { password = kboot_ddd::clip(epwd[..], 127); }
                else if env("KMOBILE_APPLE_PASSWORD", epwd) && epwd.len > 0 { password = kboot_ddd::clip(epwd[..], 127); }
            }
            var jout: u8[>..] = [];
            let ok = mobile_apple_portal::account_login(apple_id[..], password[..], ani_url[..], por_url[..], two_fa[..], jout);
            write_stdout(str(jout[..], "\n"));
            return if ok { 0 } else { 1 };
        }
        write_stderr(str("kact mobile account: unknown action '", asub, "'\n"));
        return 1;
    }
    if sub == "probe-gpu" {
        var jout: u8[>..] = [];
        let ok = mobile_gpu_probe::run_gpu_probe_json(jout);
        write_stdout(str(jout[..], "\n"));
        return if ok { 0 } else { 1 };
    }
    if sub == "matrix" {
        var jout: u8[>..] = [];
        mobile_gpu_probe::build_platform_matrix_json(jout);
        write_stdout(str(jout[..], "\n"));
        return 0;
    }
    if sub == "store" {
        let ssub = if rest.len > 0 { rest[0] } else { "list" };
        let srest = if rest.len > 1 { rest[1..] } else { rest[0..0] };
        if ssub == "list" {
            var srcs: mobile_sideload_ctx::SideloadSourceEntry[>..] = [];
            var apps: mobile_sideload_ctx::SideloadAppEntry[>..] = [];
            var certs: mobile_sideload_ctx::SigningCertInfo[>..] = [];
            mobile_sideload_driver::load_store_catalog(srcs, apps);
            mobile_sideload_driver::probe_signing_certs(certs);
            var jout: u8[>..] = [];
            mobile_sideload_driver::serialize_store_json(srcs[..], apps[..], certs[..], jout);
            write_stdout(str(jout[..], "\n"));
            return 0;
        }
        if ssub == "add-source" {
            var url_s: u8[..255] = "";
            var sid_s: u8[..31] = "";
            var i: i64 = 0;
            while i < srest.len {
                if srest[i] == "--id" && i + 1 < srest.len { sid_s = kboot_ddd::clip(srest[i + 1], 31); i += 2; continue; }
                if !starts_with(srest[i], "-") { url_s = kboot_ddd::clip(srest[i], 255); }
                i += 1;
            }
            var msg: u8[>..] = [];
            let ok = mobile_sideload_driver::add_store_source(url_s[..], sid_s[..], msg);
            var jout: u8[>..] = [];
            jout.append("{\"ok\":"); jout.append(if ok { "true" } else { "false" });
            jout.append(",\"message\":\""); jesc(jout, msg[..]); jout.append("\"}\n");
            write_stdout(jout[..]);
            return if ok { 0 } else { 1 };
        }
        if ssub == "remove-source" {
            let sid = if srest.len > 0 { srest[0] } else { "" };
            var msg: u8[>..] = [];
            let ok = mobile_sideload_driver::remove_store_source(sid, msg);
            var jout: u8[>..] = [];
            jout.append("{\"ok\":"); jout.append(if ok { "true" } else { "false" });
            jout.append(",\"message\":\""); jesc(jout, msg[..]); jout.append("\"}\n");
            write_stdout(jout[..]);
            return if ok { 0 } else { 1 };
        }
        if ssub == "install" {
            var app_id: u8[..127] = "";
            var udid: u8[..127] = "";
            var dry_run = false;
            var i: i64 = 0;
            while i < srest.len {
                let a = srest[i];
                if a == "--udid" && i + 1 < srest.len { udid = kboot_ddd::clip(srest[i + 1], 127); i += 2; continue; }
                if a == "--dry-run" { dry_run = true; i += 1; continue; }
                if !starts_with(a, "-") { app_id = kboot_ddd::clip(a, 127); }
                i += 1;
            }
            var jout: u8[>..] = [];
            let ok = mobile_apple_portal::download_and_install_store_app(app_id[..], udid[..], dry_run, jout);
            write_stdout(str(jout[..], "\n"));
            return if ok { 0 } else { 1 };
        }
        write_stderr(str("kact mobile store: unknown action '", ssub, "'\n"));
        return 1;
    }
    if sub == "sideload" {
        let ssub = if rest.len > 0 { rest[0] } else { "certs" };
        let srest = if rest.len > 1 { rest[1..] } else { rest[0..0] };
        if ssub == "inspect" {
            let path = if srest.len > 0 { srest[0] } else { "" };
            var jout: u8[>..] = [];
            let ok = mobile_sideload_driver::inspect_archive_json(path, jout);
            write_stdout(str(jout[..], "\n"));
            return if ok { 0 } else { 1 };
        }
        if ssub == "certs" {
            var certs: mobile_sideload_ctx::SigningCertInfo[>..] = [];
            mobile_sideload_driver::probe_signing_certs(certs);
            var jout: u8[>..] = [];
            jout.append("{\"ok\":true,\"usbmuxd_ready\":"); jout.append(if mobile_sideload_driver::has_usbmuxd_socket() { "true" } else { "false" });
            jout.append(",\"max_certs\":2,\"count\":"); jout.append(str(certs.len)[..]);
            jout.append(",\"certs\":[");
            for ci in certs.len {
                if ci > 0 { jout.push(','); }
                jout.append("{\"fingerprint\":\""); jesc(jout, certs[ci].fingerprint[..]);
                jout.append("\",\"common_name\":\""); jesc(jout, certs[ci].common_name[..]);
                jout.append("\",\"valid\":true}");
            }
            jout.append("]}\n");
            write_stdout(jout[..]);
            return 0;
        }
        if ssub == "install" {
            var archive_p: u8[..255] = "";
            var udid: u8[..127] = "";
            var ident: u8[..127] = "";
            var prof_p: u8[..255] = "";
            var dry_run = false;
            var paid = false;
            var active_a: i32 = 0;
            var ids_7d: i32 = 0;
            var i: i64 = 0;
            while i < srest.len {
                let a = srest[i];
                if a == "--udid" && i + 1 < srest.len { udid = kboot_ddd::clip(srest[i + 1], 127); i += 2; continue; }
                if a == "--identity" && i + 1 < srest.len { ident = kboot_ddd::clip(srest[i + 1], 127); i += 2; continue; }
                if a == "--profile" && i + 1 < srest.len { prof_p = kboot_ddd::clip(srest[i + 1], 255); i += 2; continue; }
                if a == "--active-apps" && i + 1 < srest.len { let v, ok_v = parse_int(srest[i + 1]); if ok_v { active_a = v as! i32; } i += 2; continue; }
                if a == "--app-ids-7d" && i + 1 < srest.len { let v, ok_v = parse_int(srest[i + 1]); if ok_v { ids_7d = v as! i32; } i += 2; continue; }
                if a == "--dry-run" { dry_run = true; i += 1; continue; }
                if a == "--paid" { paid = true; i += 1; continue; }
                if !starts_with(a, "-") { archive_p = kboot_ddd::clip(a, 255); }
                i += 1;
            }
            var jout: u8[>..] = [];
            let ok = mobile_sideload_driver::sideload_install_archive(archive_p[..], udid[..], ident[..], prof_p[..], active_a, ids_7d, paid, dry_run, jout);
            write_stdout(str(jout[..], "\n"));
            return if ok { 0 } else { 1 };
        }
        if ssub == "pairing" {
            var app_nm: u8[..63] = "";
            var plist_p: u8[..255] = "";
            var udid: u8[..127] = "";
            var i: i64 = 0;
            while i < srest.len {
                let a = srest[i];
                if a == "--place" && i + 1 < srest.len { app_nm = kboot_ddd::clip(srest[i + 1], 63); i += 2; continue; }
                if a == "--file" && i + 1 < srest.len { plist_p = kboot_ddd::clip(srest[i + 1], 255); i += 2; continue; }
                if a == "--udid" && i + 1 < srest.len { udid = kboot_ddd::clip(srest[i + 1], 127); i += 2; continue; }
                i += 1;
            }
            var dst: u8[>..] = []; var msg: u8[>..] = [];
            let ok = mobile_sideload_driver::place_pairing_file(app_nm[..], plist_p[..], udid[..], dst, msg);
            var jout: u8[>..] = [];
            jout.append("{\"ok\":"); jout.append(if ok { "true" } else { "false" });
            jout.append(",\"staged_path\":\""); jesc(jout, dst[..]);
            jout.append("\",\"message\":\""); jesc(jout, msg[..]); jout.append("\"}\n");
            write_stdout(jout[..]);
            return if ok { 0 } else { 1 };
        }
        if ssub == "diagnose" {
            let raw_e = if srest.len > 0 { srest[0] } else { "" };
            let code = mobile_sideload_ctx::classify_sideload_error(raw_e);
            var jout: u8[>..] = [];
            jout.append("{\"ok\":true,\"error_code\":\""); jout.append(mobile_sideload_ctx::error_code_str(code));
            jout.append("\",\"remediation_en\":\""); jesc(jout, mobile_sideload_ctx::error_remediation_en(code));
            jout.append("\",\"remediation_zh\":\""); jesc(jout, mobile_sideload_ctx::error_remediation_zh(code));
            jout.append("\"}\n");
            write_stdout(jout[..]);
            return 0;
        }
        write_stderr(str("kact mobile sideload: unknown action '", ssub, "'\n"));
        return 1;
    }
    write_stderr(str("kmobile: unknown command '", sub, "' (run `kact mobile --help`)\n"));
    return 1;
}
