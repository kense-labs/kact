// Studio Simulator MCP Endpoint (JSON-RPC 2.0 over stdio or HTTP POST /mcp).
// Always runs with agent=true: cannot claim/release human takeover, respects
// manual_control locks and stale-session checks.
namespace studio_mcp;

import std;
import os;
import json;
import base64;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;
import src.application.mobile.simulator.session;
import src.application.mobile.simulator.fleet;

fn append_tool_def(out: u8[>..]&, name: const u8[:], desc: const u8[:], first: bool) {
    if !first { out.push(','); }
    out.append("{\"name\":"); json::format_string(out, name);
    out.append(",\"description\":"); json::format_string(out, desc);
    out.append(",\"inputSchema\":{\"type\":\"object\"}}");
}

fn append_tools_list(out: u8[>..]&) {
    out.push('[');
    append_tool_def(out, "devices", "List available Android AVDs/emulators, Xcode iOS simulators, and KUI profiles with host memory", true);
    append_tool_def(out, "sessions", "List active simulator sessions, their session IDs, sizes, and human takeover status", false);
    append_tool_def(out, "activity", "Read recent simulator activity metadata", false);
    append_tool_def(out, "start_android", "Start an isolated Android Emulator AVD or attach to a booted emulator serial", false);
    append_tool_def(out, "start_ios", "Boot or attach to an Xcode iOS Simulator by UDID or name", false);
    append_tool_def(out, "start_native", "Start an isolated Pure-K KUI+KMOB preview session", false);
    append_tool_def(out, "start_group", "Boot multiple Android/iOS/K-Native devices side-by-side with combined memory admission check", false);
    append_tool_def(out, "stop", "Stop a simulator session (requires matching session ID)", false);
    append_tool_def(out, "screenshot", "Capture a live PNG screenshot from a simulator session", false);
    append_tool_def(out, "snapshot", "Inspect accessibility/KUI UI controls with bounding boxes", false);
    append_tool_def(out, "wait_for", "Wait/check for a UI control by label or id", false);
    append_tool_def(out, "wait_ready", "Verify a session is live and responsive", false);
    append_tool_def(out, "tap", "Tap at logical coordinates (x, y) on a simulator", false);
    append_tool_def(out, "tap_element", "Find an enabled UI control by label/id and tap its center", false);
    append_tool_def(out, "tap_and_observe", "Tap a UI control and return the updated control tree", false);
    append_tool_def(out, "swipe", "Swipe from (x1, y1) to (x2, y2) over durationMs", false);
    append_tool_def(out, "type", "Type text into the focused field on the simulator", false);
    append_tool_def(out, "key", "Send a hardware/navigation key (enter, backspace, escape, tab, up, down, left, right)", false);
    append_tool_def(out, "home", "Press the Home button", false);
    append_tool_def(out, "back", "Press the Back button", false);
    append_tool_def(out, "recent", "Open the Recent Apps switcher", false);
    append_tool_def(out, "open_url", "Open a deep link URL on the simulator", false);
    append_tool_def(out, "install", "Install an .apk (Android) or .app bundle (iOS)", false);
    append_tool_def(out, "launch", "Launch an installed app by package/bundle ID", false);
    append_tool_def(out, "terminate", "Force-stop an app by package/bundle ID", false);
    append_tool_def(out, "check_app", "Check whether an app package/bundle ID is installed", false);
    append_tool_def(out, "rotate", "Set simulator orientation (portrait or landscape)", false);
    append_tool_def(out, "theme", "Set simulator appearance (dark or light)", false);
    append_tool_def(out, "pinch", "Send a pinch gesture (scaleMilli 250..4000) to KUI preview", false);
    append_tool_def(out, "reload", "Rebuild and hot-reload a KUI preview session", false);
    append_tool_def(out, "logs", "Fetch recent simulator logs", false);
    append_tool_def(out, "profile", "Fetch simulator memory/performance metrics", false);
    out.push(']');
}

fn format_id(id_node: json::Node?, out: u8[>..]&) {
    let i_val, has_i = json::as_i64(id_node);
    if has_i { json::format_int(out, i_val); return; }
    let s_val, has_s = json::as_string(id_node);
    if has_s { json::format_string(out, s_val); return; }
    out.append("null");
}

fn handle_jsonrpc(bus: simulator_session::Bus, raw: const u8[:], reply_out: u8[>..]&) -> bool {
    reply_out.clear();
    let trimmed = trim(raw);
    if trimmed.len == 0 { return false; }

    var nodes: json::Node[>..] = [];
    var scratch: u8[>..] = [];
    let root, err = json::parse(trimmed, nodes, scratch);
    if err.len > 0 || !root || !simulator_protocol::is_object(root) {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}");
        return true;
    }

    var id_raw: u8[>..] = [];
    format_id(json::member(root, "id"), id_raw);
    let method = simulator_protocol::string(root, "method");

    if method == "notifications/initialized" || method == "notifications/cancelled" {
        return false;
    }
    if method == "initialize" {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"kmobile-studio-mcp\",\"version\":\"0.1.0\"}}}");
        return true;
    }
    if method == "ping" {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{}}");
        return true;
    }
    if method == "tools/list" {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"tools\":");
        append_tools_list(reply_out);
        reply_out.append("}}");
        return true;
    }
    if method == "tools/call" {
        let params = json::member(root, "params");
        let name = simulator_protocol::string(params, "name");
        let arguments = json::member(params, "arguments");
        var payload: u8[>..] = [];
        var ok = false;
        var is_png = false;

        if name == "take_over" || name == "hand_back" {
            let _ = simulator_protocol::error(payload, "forbidden_for_agent", "Agents cannot manage human takeover locks");
        } else if name == "start_group" {
            var members: simulator_protocol::GroupMember[>..] = [];
            if simulator_protocol::decode_group(arguments, members, payload) {
                ok = simulator_fleet::start_group(bus, members[..], true, payload);
            }
        } else {
            var action = simulator_protocol::Action { .. };
            if simulator_protocol::decode(name, arguments, action, payload) {
                ok = simulator_session::invoke(bus, action, true, payload);
                if ok && (name == "screenshot" || name == "preview") && payload.len > 8 && payload[0] == 137 {
                    is_png = true;
                }
            }
        }

        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"isError\":"); json::format_bool(reply_out, !ok);
        reply_out.append(",\"content\":[");
        if is_png {
            var b64: u8[>..] = [];
            base64::encode(b64, payload[..]);
            reply_out.append("{\"type\":\"image\",\"mimeType\":\"image/png\",\"data\":");
            json::format_string(reply_out, b64[..]);
            reply_out.push('}');
        } else {
            reply_out.append("{\"type\":\"text\",\"text\":");
            json::format_string(reply_out, payload[..]);
            reply_out.push('}');
        }
        reply_out.append("]}}");
        return true;
    }

    reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
    reply_out.append(",\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}");
    return true;
}

fn run_stdio(project: const u8[:], executable: const u8[:]) -> i32 {
    install_cancel_handlers();
    var fleet = simulator_fleet::start(project, executable);
    defer simulator_fleet::stop(fleet);
    var line: u8[>..] = [];
    var reply: u8[>..] = [];
    while !is_cancelled() && read_line(line) {
        if handle_jsonrpc(fleet.bus, line[..], reply) {
            reply.push('\n');
            write_stdout(reply[..]);
            flush_stdout();
        }
        line.clear();
    }
    return 0;
}
