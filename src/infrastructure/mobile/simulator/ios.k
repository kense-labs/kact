// Xcode owns the simulator. AXe is a separate optional macOS executable for
// input and accessibility. A missing input adapter never fakes a gesture.
namespace ios_simulator;

import std;
import os;
import json;
import .tools;
import src.infrastructure.mobile.host_exec;
import src.domain.mobile.simulator.protocol;

fn boot(tools: const simulator_tools::Tools&, udid: const u8[:], already_booted: bool,
        owned: bool&, err: u8[>..]&) -> bool {
    var data: u8[>..] = [];
    if !already_booted {
        if !simulator_tools::command(tools.xcrun[..], ["simctl", "boot", udid], 30000, data, err) { return false; }
        owned = true;
    }
    return simulator_tools::command(tools.xcrun[..], ["simctl", "bootstatus", udid], 150000, data, err);
}

// A shutdown after SIGINT still needs to finish. run_bin normally propagates
// cancellation to its child immediately, so wait for this one bounded command.
fn shutdown(tools: const simulator_tools::Tools&, udid: const u8[:]) -> bool {
    var args: u8[>..] = [];
    host_exec::push_arg(args, tools.xcrun[..]);
    host_exec::push_arg(args, "simctl");
    host_exec::push_arg(args, "shutdown");
    host_exec::push_arg(args, udid);
    args.push(0);
    let process = spawn(args[..], "/dev/null", "/dev/null", 20000);
    if process < 0 { return false; }
    defer child_close(process as! u64);
    return wait(process as! u64) == 0;
}

fn keycode(value: const u8[:]) -> const u8[:] {
    if value == "enter" { return "40"; }
    if value == "escape" { return "41"; }
    if value == "backspace" { return "42"; }
    if value == "tab" { return "43"; }
    if value == "right" { return "79"; }
    if value == "left" { return "80"; }
    if value == "down" { return "81"; }
    if value == "up" { return "82"; }
    return "";
}

fn number(node: json::Node?, field: const u8[:]) -> i64 {
    let n, ok = json::as_f64(json::member(node, field));
    if !ok || n < -32768.0 || n > 32768.0 { return -1; }
    return n as! i64;
}

fn logical_size(tools: const simulator_tools::Tools&, udid: const u8[:], width: i64&, height: i64&) -> bool {
    if tools.axe.len == 0 { return false; }
    var data: u8[>..] = []; var err: u8[>..] = [];
    if !simulator_tools::command(tools.axe[..], ["--output", "json", "displays", "--udid", udid], 7000, data, err) { return false; }
    var nodes: json::Node[>..] = []; var buf: u8[>..] = [];
    let root, e = json::parse(data[..], nodes, buf);
    if e.len > 0 || !root { return false; }
    for i in nodes.len {
        let w = number(nodes[i], "width"); let h = number(nodes[i], "height");
        if w > 0 && h > 0 { width = w; height = h; return true; }
    }
    return false;
}

fn perform(tools: const simulator_tools::Tools&, udid: const u8[:],
           action: const simulator_protocol::Action&, out: u8[>..]&, err: u8[>..]&) -> bool {
    let op = action.name[..];
    let value = action.value[..];
    let xcrun = tools.xcrun[..];
    var data: u8[>..] = [];
    if op == "install" {
        if !ends_with(value, ".app") || !file_exists(str(value, "/Info.plist")[..]) || value[0] == '-' {
            err.append("Select an iOS Simulator .app bundle with Info.plist"); return false;
        }
        return simulator_tools::command(xcrun, ["simctl", "install", udid, value], 90000, data, err);
    }
    if op == "check_app" {
        var detail: u8[>..] = [];
        let ok = simulator_tools::command(xcrun, ["simctl", "appinfo", udid, value], 8000, data, detail);
        if !ok && find(detail[..], "not installed") < 0 && find(detail[..], "No such file") < 0 {
            err.append(detail[..]); return false;
        }
        out.append(if ok { "{\"ok\":true,\"installed\":true}" } else { "{\"ok\":true,\"installed\":false}" });
        return true;
    }
    if op == "launch" || op == "terminate" {
        return simulator_tools::command(xcrun, ["simctl", op, udid, value], 20000, data, err);
    }
    if op == "open_url" {
        return simulator_tools::command(xcrun, ["simctl", "openurl", udid, value], 10000, data, err);
    }
    if op == "theme" {
        return simulator_tools::command(xcrun, ["simctl", "ui", udid, "appearance", value], 8000, data, err);
    }
    if op == "logs" {
        return simulator_tools::command(xcrun, ["simctl", "spawn", udid, "log", "show", "--style", "compact", "--last", "5s"], 15000, out, err);
    }
    if op == "profile" {
        return simulator_tools::command(xcrun, ["simctl", "spawn", udid, "launchctl", "list"], 6000, out, err);
    }
    let axe = tools.axe[..];
    if axe.len == 0 { err.append("Install AXe for iOS input and accessibility"); return false; }
    if op == "tap" || op == "swipe" {
        let x = str(action.x); let y = str(action.y);
        if op == "tap" {
            return simulator_tools::command(axe, ["tap", "-x", x[..], "-y", y[..], "--udid", udid], 8000, data, err);
        }
        let x2 = str(action.x2); let y2 = str(action.y2); let duration = str(action.duration_ms / 1000.0);
        return simulator_tools::command(axe, ["swipe", "--start-x", x[..], "--start-y", y[..],
                "--end-x", x2[..], "--end-y", y2[..], "--duration", duration[..], "--udid", udid], 12000, data, err);
    }
    if op == "type" {
        var args: u8[>..] = [];
        host_exec::push_arg(args, "type"); host_exec::push_arg(args, "--stdin");
        host_exec::push_arg(args, "--udid"); host_exec::push_arg(args, udid);
        return host_exec::run_bin(axe, args[..], value, data, err, 30000) == 0;
    }
    if op == "home" {
        return simulator_tools::command(axe, ["button", "home", "--udid", udid], 8000, data, err);
    }
    if op == "key" {
        let code = keycode(value);
        if code.len == 0 { err.append("Unsupported key"); return false; }
        return simulator_tools::command(axe, ["key", code, "--udid", udid], 8000, data, err);
    }
    if op == "rotate" {
        let dir = if value == "landscape" { "left" } else { "portrait" };
        return simulator_tools::command(axe, ["rotate", dir, "--udid", udid], 8000, data, err);
    }
    err.append("This iOS driver does not support the requested action");
    return false;
}
