// External programs are host SDK boundaries. Always pass an argument vector.
namespace simulator_tools;

import std;
import os;
import src.infrastructure.mobile.host_exec;
import src.domain.mobile.simulator.protocol;

struct Tools {
    adb: u8[..1024] = "",
    emulator: u8[..1024] = "",
    xcrun: u8[..1024] = "",
    axe: u8[..1024] = "",
}

fn find_android(name: const u8[:], folder: const u8[:], out: u8[>..]&) -> bool {
    if host_exec::find_bin(name, out) { return true; }
    let keys: const u8[:][2] = ["ANDROID_SDK_ROOT", "ANDROID_HOME"];
    for key in keys {
        var root: u8[>..] = [];
        if env(key, root) && root.len > 0 {
            let path = str(root[..], "/", folder, "/", name);
            if file_exists(path[..]) { out.append(path[..]); return true; }
        }
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let paths: const u8[:][2] = ["/Library/Android/sdk/", "/Android/Sdk/"];
        for path in paths {
            let bin = str(home[..], path, folder, "/", name);
            if file_exists(bin[..]) { out.append(bin[..]); return true; }
        }
    }
    return false;
}

fn find_tool(key: const u8[:], name: const u8[:], beside: const u8[:] = "") -> u8[..1024] {
    var path: u8[>..] = [];
    var found: u8[..1024] = "";
    if !env(key, path) || path.len == 0 {
        if name == "adb" { let _ = find_android(name, "platform-tools", path); }
        else if name == "emulator" { let _ = find_android(name, "emulator", path); }
        else if !host_exec::find_bin(name, path) && beside.len > 0 {
            let local = str(beside, "/studio-tools/", name);
            if file_exists(local[..]) { path.append(local[..]); }
        }
    }
    if path.len > 0 && path.len <= 1024 && file_exists(path[..]) { found.append(path[..]); }
    return found;
}

fn discover(executable: const u8[:]) -> Tools {
    var full: u8[>..] = [];
    if !realpath(executable, full) { let _ = host_exec::find_bin_in_path(executable, full); }
    var end = full.len;
    while end > 0 && full[end - 1] != '/' { end -= 1; }
    return Tools {
        adb: find_tool("KMOBILE_ADB", "adb"),
        emulator: find_tool("KMOBILE_EMULATOR", "emulator"),
        xcrun: find_tool("KMOBILE_XCRUN", "xcrun"),
        axe: find_tool("KMOBILE_AXE", "axe", full[..end]),
    };
}

fn command(bin: const u8[:], argv: const u8[:][:], timeout_ms: i32,
           data: u8[>..]&, err: u8[>..]&) -> bool {
    var args: u8[>..] = [];
    for a in argv { host_exec::push_arg(args, a); }
    var stdout: u8[>..] = [];
    var stderr: u8[>..] = [];
    let code = host_exec::run_bin(bin, args[..], "", stdout, stderr, timeout_ms);
    if code != 0 || find(stderr[..], "\ncommand timed out\n") >= 0 {
        let detail = trim(if stderr.len > 0 { stderr[..] } else { stdout[..] });
        if detail.len > 0 && detail.len <= 1024 { err.append(detail); }
        else { err.append(str("Device command failed (", code, ")")[..]); }
        return false;
    }
    data.append(stdout[..]);
    return true;
}

fn dimensions(png: const u8[:], width: i64&, height: i64&) -> bool {
    if png.len < 33 || png[12..16] != "IHDR" || png[png.len-8..png.len-4] != "IEND" { return false; }
    var w: i64 = 0; var h: i64 = 0;
    for i in 4 { w = w * 256 + png[16+i]; h = h * 256 + png[20+i]; }
    if w < 1 || h < 1 || w > 32768 || h > 32768 { return false; }
    width = w; height = h;
    return true;
}

fn screenshot(tools: const Tools&, android: bool, id: const u8[:], out: u8[>..]&, err: u8[>..]&) -> bool {
    var png: u8[>..] = [];
    var ok = false;
    if android {
        ok = command(tools.adb[..], ["-s", id, "exec-out", "screencap", "-p"], 10000, png, err);
    } else {
        var dir: u8[>..] = [];
        if !create_temp_dir("kmobile-shot-", dir) {
            err.append("Cannot create temporary directory for iOS screenshot");
            return false;
        }
        let path = str(dir[..], "/frame.png");
        var ignored: u8[>..] = [];
        ok = command(tools.xcrun[..], ["simctl", "io", id, "screenshot", "--type=png", path[..]], 10000, ignored, err) &&
             read_file(path[..], png);
        let _ = delete_file(path[..]);
        let _ = delete_dir(dir[..]);
    }
    if !ok { return false; }
    var w: i64 = 0; var h: i64 = 0;
    if png.len > simulator_protocol::MAX_IMAGE || png.len < 33 || png[0] != 137 ||
       png[1..8] != "PNG\r\n\x1a\n" || !dimensions(png[..], w, h) {
        err.append("Incomplete or oversized PNG from simulator");
        return false;
    }
    out.append(png[..]);
    return true;
}

// 'adb shell' rebuilds a command line in the guest. Quote the entire argument
// again at that boundary, including embedded single quotes.
fn guest_argument(value: const u8[:]) -> u8[>..] {
    var result: u8[>..] = [];
    result.push(39);
    for c in value {
        if c == 39 { result.append("'\\''"); } else { result.push(c); }
    }
    result.push(39);
    return result;
}
