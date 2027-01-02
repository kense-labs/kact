// Android SDK adapter. AVD launches always use a temporary, read-only overlay.
// The process handle stays on the owning device thread until it is reaped.
namespace android_simulator;

import std;
import os;
import net;
import .tools;
import src.infrastructure.mobile.host_exec;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;

fn free_console(index: i64) -> bool {
    let port = simulator_policy::console_port(index) as! i32;
    let console = net::listen_tcp("127.0.0.1", port);
    if console < 0 { return false; }
    defer net::close(console);
    let adb = net::listen_tcp("127.0.0.1", port + 1);
    if adb < 0 { return false; }
    net::close(adb);
    return true;
}

fn drain(process: i64, log: u8[>..]&) -> bool {
    var bytes: u8[>..] = [];
    let _ = proc_read_out(process, bytes, 65536);
    let _ = proc_read_err(process, bytes, 65536);
    if bytes.len > 0 {
        if bytes.len + log.len > 65536 { log.clear(); }
        log.append(bytes[..]);
    }
    let status = proc_poll(process, 0);
    return status >= 0 && (status & 4) == 0;
}

fn boot(tools: const simulator_tools::Tools&, avd: const u8[:], serial: const u8[:],
        process: i64&, err: u8[>..]&) -> bool {
    var args: u8[>..] = [];
    let flags: const u8[:][13] = [
        tools.emulator[..], "-avd", avd, "-port", serial[9..], "-read-only", "-no-window",
        "-no-snapshot-save", "-no-audio", "-no-boot-anim", "-memory", "2048", "-no-metrics",
    ];
    for flag in flags { host_exec::push_arg(args, flag); }
    args.push(0);
    process = proc_spawn_ex(args[..], "", "", true, "", true, true);
    if process < 0 { err.append("Cannot start the Android Emulator"); return false; }
    var log: u8[>..] = [];
    let started = clock_ns();
    while !is_cancelled() && (clock_ns() - started) / 1000000 < 150000 {
        if !drain(process, log) {
            err.append("Android Emulator exited during startup. ");
            let off = if log.len > 512 { log.len - 512 } else { 0 };
            err.append(trim(log[off..]));
            return false;
        }
        var status: u8[>..] = []; var detail: u8[>..] = [];
        if simulator_tools::command(tools.adb[..], ["-s", serial, "shell", "getprop", "sys.boot_completed"], 2500, status, detail) &&
           trim(status[..]) == "1" && drain(process, log) {
            var wake: u8[>..] = [];
            let _ = simulator_tools::command(tools.adb[..], ["-s", serial, "shell", "wm", "dismiss-keyguard"], 3000, wake, detail);
            return true;
        }
        sleep_ms(350);
    }
    err.append("Android Emulator did not finish booting");
    return false;
}

fn stop(process: i64&) {
    if process < 0 { return; }
    // Terminate the process group we launched. Never send 'emu kill' to
    // a possibly recycled serial or to a session attached to a user's AVD.
    let _ = host_exec::terminate_and_reap(process, 4000);
    process = -1;
}

fn keycode(name: const u8[:], key: const u8[:]) -> const u8[:] {
    if name == "home" { return "3"; }
    if name == "back" { return "4"; }
    if name == "recent" { return "187"; }
    if key == "backspace" { return "67"; }
    if key == "enter" { return "66"; }
    if key == "escape" { return "111"; }
    if key == "tab" { return "61"; }
    if key == "up" { return "19"; }
    if key == "down" { return "20"; }
    if key == "left" { return "21"; }
    if key == "right" { return "22"; }
    return "";
}

fn perform(tools: const simulator_tools::Tools&, serial: const u8[:],
           action: const simulator_protocol::Action&, out: u8[>..]&, err: u8[>..]&) -> bool {
    let adb = tools.adb[..];
    let op = action.name[..];
    let value = action.value[..];
    var data: u8[>..] = [];
    if op == "tap" || op == "swipe" {
        let x = str(action.x); let y = str(action.y);
        if op == "tap" {
            return simulator_tools::command(adb, ["-s", serial, "shell", "input", "tap", x[..], y[..]], 6000, data, err);
        }
        let x2 = str(action.x2); let y2 = str(action.y2); let ms = str(action.duration_ms);
        return simulator_tools::command(adb, ["-s", serial, "shell", "input", "swipe", x[..], y[..], x2[..], y2[..], ms[..]], 12000, data, err);
    }
    if op == "type" {
        for c in value {
            if c > 126 { err.append("Android input text supports printable ASCII only"); return false; }
        }
        // Android's input utility rewrites %s into a space, even inside quotes.
        if find(value, "%s") >= 0 { err.append("Android input text cannot represent literal %s"); return false; }
        let text = simulator_tools::guest_argument(value);
        return simulator_tools::command(adb, ["-s", serial, "shell", "input", "text", text[..]], 15000, data, err);
    }
    if op == "key" || op == "home" || op == "back" || op == "recent" {
        let code = keycode(op, value);
        if code.len == 0 { err.append("Unsupported key"); return false; }
        return simulator_tools::command(adb, ["-s", serial, "shell", "input", "keyevent", code], 6000, data, err);
    }
    if op == "install" {
        if !ends_with(value, ".apk") || !file_exists(value) || value[0] == '-' {
            err.append("Choose an existing .apk file"); return false;
        }
        if !simulator_tools::command(adb, ["-s", serial, "install", "-r", value], 120000, data, err) { return false; }
        if find(data[..], "Success") < 0 { err.append("ADB did not confirm installation"); return false; }
        return true;
    }
    if op == "check_app" {
        if !simulator_tools::command(adb, ["-s", serial, "shell", "pm", "list", "packages", value], 8000, data, err) { return false; }
        let installed = find(str("\n", trim(data[..]), "\n")[..], str("\npackage:", value, "\n")[..]) >= 0;
        out.append(if installed { "{\"ok\":true,\"installed\":true}" } else { "{\"ok\":true,\"installed\":false}" });
        return true;
    }
    if op == "launch" || op == "open_url" {
        if op == "launch" {
            if !simulator_tools::command(adb, ["-s", serial, "shell", "am", "start", "-a", "android.intent.action.MAIN",
                    "-c", "android.intent.category.LAUNCHER", "-p", value], 15000, data, err) { return false; }
        } else {
            let url = simulator_tools::guest_argument(value);
            if !simulator_tools::command(adb, ["-s", serial, "shell", "am", "start", "-a",
                    "android.intent.action.VIEW", "-d", url[..]], 15000, data, err) { return false; }
        }
        if find(data[..], "Error:") >= 0 || find(data[..], "Exception") >= 0 {
            err.append("Android could not resolve the activity"); return false;
        }
        return true;
    }
    if op == "terminate" {
        return simulator_tools::command(adb, ["-s", serial, "shell", "am", "force-stop", value], 8000, data, err);
    }
    if op == "theme" {
        let mode = if value == "dark" { "yes" } else { "no" };
        return simulator_tools::command(adb, ["-s", serial, "shell", "cmd", "uimode", "night", mode], 8000, data, err);
    }
    if op == "rotate" {
        let rotation = if value == "landscape" { "1" } else { "0" };
        return simulator_tools::command(adb, ["-s", serial, "shell", "wm", "user-rotation", "lock", rotation], 8000, data, err);
    }
    if op == "logs" {
        return simulator_tools::command(adb, ["-s", serial, "logcat", "-d", "-t", "60"], 7000, out, err);
    }
    if op == "profile" {
        return simulator_tools::command(adb, ["-s", serial, "shell", "cat", "/proc/meminfo", "/proc/loadavg"], 5000, out, err);
    }
    err.append("This Android driver does not support the requested action");
    return false;
}
