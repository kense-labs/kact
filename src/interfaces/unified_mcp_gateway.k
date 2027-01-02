// Interfaces Layer: Unified KAct MCP Gateway (JSON-RPC 2.0 over Stdio / Loopback).
// Exposes 6-OS fleet discovery/control, Bombadil LTL AI Test Loops, and all 32+ simulator
// tools through one single agent-scoped (`agent=true`) gateway with Take Over & stale-session enforcement.

namespace unified_mcp_gateway;

import std;
import os;
import json;
import kboot_ddd;
import src.domain.fleet.unified_device;
import src.domain.mobile.simulator.protocol;
import src.application.fleet.fleet_service;
import src.application.mobile.simulator.session;
import src.application.mobile.simulator.fleet;
import src.application.test_loop.ai_dev_test_loop_service;
import src.interfaces.simulator_mcp;

fn append_unified_tool(out: u8[>..]&, name: const u8[:], desc: const u8[:], first: bool) {
    if !first { out.push(','); }
    out.append("{\"name\":"); json::format_string(out, name);
    out.append(",\"description\":"); json::format_string(out, desc);
    out.append(",\"inputSchema\":{\"type\":\"object\"}}");
}

fn format_unified_tools_json(out: u8[>..]&) {
    out.clear();
    out.append("{\"tools\":[");
    append_unified_tool(out, "fleet_status", "Inspect host OS/RAM, Apple VZ/HVF/KVM/WHPX readiness, and all active 6-OS sessions", true);
    append_unified_tool(out, "fleet_start_device", "Start a Windows, macOS, Linux, openKylin, Android, or iOS device/VM under global RAM budget", false);
    append_unified_tool(out, "test_loop_run", "Execute an autonomous Bombadil LTL UI exploration + ddmin shrink test loop", false);
    append_unified_tool(out, "devices", "List available Android AVDs, Xcode iOS simulators, K-Native profiles, and VMs", false);
    append_unified_tool(out, "sessions", "List active sessions, monotonic session IDs, and Take Over lock status", false);
    append_unified_tool(out, "start_group", "Boot multiple cross-OS devices side-by-side with combined RAM admission", false);
    append_unified_tool(out, "screenshot", "Capture live PNG frame (read-only allowed during human Take Over)", false);
    append_unified_tool(out, "snapshot", "Inspect cross-platform accessibility/UI control tree", false);
    append_unified_tool(out, "tap", "Tap logical (x, y) — respects human Take Over (manual_control) and stale_session", false);
    append_unified_tool(out, "swipe", "Swipe gesture — respects human Take Over (manual_control) and stale_session", false);
    append_unified_tool(out, "type", "Type text into focused control — respects human Take Over and stale_session", false);
    append_unified_tool(out, "stop", "Stop an owned session matching expected session ID", false);
    out.append("]}");
}

// Dispatch unified 6-OS & test-loop tools cleanly with strict agent=true isolation.
fn dispatch_unified_tool(fs: fleet_service::FleetState&, tool_name: const u8[:],
                         target: const u8[:], os_str: const u8[:], max_steps: i64,
                         out: u8[>..]&) -> bool {
    out.clear();
    if tool_name == "fleet_status" {
        fleet_service::format_fleet_json(fs, out);
        return true;
    }
    if tool_name == "take_over" || tool_name == "hand_back" {
        out.append("{\"ok\":false,\"error\":\"forbidden_agent_takeover\"}");
        return false;
    }
    if tool_name == "test_loop_run" {
        let os_id = unified_device::parse_os_name(os_str);
        var cfg = ai_dev_test_loop_service::TestLoopConfig {
            target_device: kboot_ddd::clip(if target.len > 0 { target } else { "kui-ios" }, 48),
            os_family: if os_id >= 0 { os_id } else { unified_device::OS_IOS },
            max_steps: if max_steps > 0 { max_steps } else { 16 },
            ..
        };
        var rep = ai_dev_test_loop_service::TestLoopReport { .. };
        let ok = ai_dev_test_loop_service::run_exploration_loop(cfg, rep);
        ai_dev_test_loop_service::format_report_json(cfg, rep, out);
        return ok;
    }
    out.append("{\"ok\":false,\"error\":\"unknown_tool\"}");
    return false;
}

fn handle_unified_jsonrpc(fs: fleet_service::FleetState&, bus: simulator_session::Bus,
                          raw: const u8[:], reply_out: u8[>..]&) -> bool {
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
    studio_mcp::format_id(json::member(root, "id"), id_raw);
    let method = simulator_protocol::string(root, "method");

    if method == "notifications/initialized" || method == "notifications/cancelled" {
        return false;
    }
    if method == "initialize" {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"kact-unified-mcp\",\"version\":\"0.9.3\"}}}");
        return true;
    }
    if method == "tools/list" {
        var sim_tools: u8[>..] = [];
        studio_mcp::append_tools_list(sim_tools);
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"tools\":[");
        append_unified_tool(reply_out, "fleet_status", "Inspect host OS/RAM, Apple VZ/HVF/KVM/WHPX readiness, and all active 6-OS sessions", true);
        append_unified_tool(reply_out, "test_loop_run", "Execute an autonomous Bombadil LTL UI exploration + ddmin shrink test loop across 6 OSes", false);
        if sim_tools.len > 2 && sim_tools[0] == '[' && sim_tools[sim_tools.len - 1] == ']' {
            reply_out.push(',');
            reply_out.append(sim_tools[1..sim_tools.len - 1]);
        }
        reply_out.append("]}}");
        return true;
    }
    if method == "tools/call" {
        let params = json::member(root, "params");
        let tname = simulator_protocol::string(params, "name");
        if tname == "fleet_status" || tname == "test_loop_run" || tname == "take_over" || tname == "hand_back" {
            let targs = json::member(params, "arguments");
            let target = simulator_protocol::string(targs, "target");
            let os_str = simulator_protocol::string(targs, "os");
            let max_steps, _ = json::as_i64(json::member(targs, "steps"));
            var payload: u8[>..] = [];
            let ok = dispatch_unified_tool(fs, tname, target, os_str, max_steps, payload);
            reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
            reply_out.append(",\"result\":{\"isError\":"); json::format_bool(reply_out, !ok);
            reply_out.append(",\"content\":[{\"type\":\"text\",\"text\":");
            json::format_string(reply_out, payload[..]);
            reply_out.append("}],\"structuredContent\":");
            reply_out.append(payload[..]);
            reply_out.append("}}");
            return true;
        }
    }
    return studio_mcp::handle_jsonrpc(bus, raw, reply_out);
}

fn run_unified_stdio_server(project: const u8[:], executable: const u8[:]) -> i32 {
    install_cancel_handlers();
    var fs = fleet_service::FleetState { .. };
    fleet_service::init_fleet(fs, 32768);
    var fleet = simulator_fleet::start(project, executable);
    defer simulator_fleet::stop(fleet);
    var line: u8[>..] = [];
    var reply: u8[>..] = [];
    while !is_cancelled() && read_line(line) {
        if handle_unified_jsonrpc(fs, fleet.bus, line[..], reply) {
            reply.push('\n');
            write_stdout(reply[..]);
            flush_stdout();
        }
        line.clear();
    }
    return 0;
}
