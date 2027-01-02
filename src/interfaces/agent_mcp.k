// Interface Layer: Pure-K 5-Primitive Progressive-Discovery MCP Server & Strict-Seq Session Protocol.
// Directly inspired by expo/exact/agent/mcp (describe, probe, dry_run, invoke, query) & session/api
// (one-line NDJSON with strict monotonic seq, single-use dry_run->invoke nonce, session budget, and checkpoint).

namespace agent_mcp;

import std;
import os;
import json;
import kboot_ddd;
import kgpui;
import src.domain.dashboard_nav_ctx;
import src.domain.agent_session_ctx;
import src.domain.mobile_studio_ctx;
import src.infrastructure.mobile_studio_bridge;
import src.presentation.dashboard_model;
import src.presentation.dashboard_view;
import src.application.agent_runtime_service;
import src.application.fleet.fleet_service;
import src.interfaces.kgpui_dashboard;
import src.interfaces.unified_mcp_gateway;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    agent_runtime_service::jesc(out, s);
}

struct ToolCallReq {
    tool: u8[..31] = "",
    scope: u8[..31] = "",
    offset: i64 = 0,
    max_bytes: i64 = 0,
    path: u8[..63] = "",
    op: u8[..63] = "",
    has_op: bool = false,
    arg: u8[..255] = "",
    nonce: i64 = 0,
}

fn dispatch_tool_call(model: dashboard_model::DashboardModel&, gate: agent_session_ctx::SessionGateState&,
                      driver: kgpui::TestDriver&, tree: kgpui::Tree&, elements: kgpui::Elements&,
                      scene: kgpui::Scene&, semantics: kgpui::Semantics&,
                      log_list: kgpui::ListState&, log_heights: kgpui::Heights&,
                      dev_db_path: const u8[:], req: const ToolCallReq&, payload_out: u8[>..]&) -> bool {
    payload_out.clear();
    if req.tool[..] == "describe" {
        if !agent_session_ctx::gate_charge_read(gate) {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"session_budget_exceeded\"}");
            return true;
        }
        agent_runtime_service::describe_schema_json(req.scope[..], req.offset, req.max_bytes, payload_out);
        return false;
    }
    if req.tool[..] == "probe" {
        if !agent_session_ctx::gate_charge_read(gate) {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"session_budget_exceeded\"}");
            return true;
        }
        agent_runtime_service::serialize_probe_json(model, semantics, gate, payload_out);
        return false;
    }
    if req.tool[..] == "query" {
        if !agent_session_ctx::gate_charge_read(gate) {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"session_budget_exceeded\"}");
            return true;
        }
        agent_runtime_service::serialize_query_json(model, semantics, gate, req.path[..], payload_out);
        return false;
    }
    if req.tool[..] == "dry_run" {
        if !req.has_op || req.op.len == 0 {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"missing_op\"}");
            return true;
        }
        let h = agent_session_ctx::hash_op_bytes(req.op[..], req.arg[..]);
        let nonce = agent_session_ctx::gate_dry_run(gate, h);
        if nonce <= 0 {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"session_budget_exceeded\"}");
            return true;
        }
        payload_out.append("{\"ok\":true,\"committed\":false,\"verdict\":\"allow\",\"op\":\"");
        jesc(payload_out, req.op[..]);
        payload_out.append("\",\"nonce\":"); payload_out.append(str(nonce)[..]);
        payload_out.append(",\"op_hash\":"); payload_out.append(str(h)[..]);
        payload_out.append(",\"checkpoint\":"); payload_out.append(str(gate.checkpoint)[..]);
        payload_out.append("}");
        return false;
    }
    if req.tool[..] == "invoke" {
        if !req.has_op || req.op.len == 0 {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"missing_op\"}");
            return true;
        }
        let h = agent_session_ctx::hash_op_bytes(req.op[..], req.arg[..]);
        let denial = agent_session_ctx::gate_invoke(gate, req.nonce, h);
        if denial != agent_session_ctx::DENY_NONE {
            payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"");
            payload_out.append(agent_session_ctx::denial_code_str(denial));
            payload_out.append("\",\"checkpoint\":");
            payload_out.append(str(gate.checkpoint)[..]);
            payload_out.append("}");
            return true;
        }
        var summary: u8[>..] = [];
        var ok_exec = false;
        if req.op[..] == "ui.snap" {
            let out_buf: u8[..255] = if req.arg.len > 0 { req.arg } else { kboot_ddd::clip("/tmp/kact-snap.png", 255) };
            ok_exec = kgpui_dashboard::capture_snapshot_png(model, out_buf[..], 1440, 900);
            if ok_exec { summary.append(str("wrote ", out_buf[..])[..]); } else { summary.append("snap_failed"); }
        } else {
            ok_exec = agent_runtime_service::apply_committed_op(
                model, driver, tree, elements, scene, semantics,
                log_list, log_heights, gate, dev_db_path, req.op[..], req.arg[..], summary,
            );
        }
        payload_out.append("{\"ok\":"); payload_out.append(if ok_exec { "true" } else { "false" });
        payload_out.append(",\"committed\":true,\"checkpoint\":"); payload_out.append(str(gate.checkpoint)[..]);
        payload_out.append(",\"clock_ms\":"); payload_out.append(str(gate.clock_ms)[..]);
        payload_out.append(",\"summary\":\""); jesc(payload_out, summary[..]);
        payload_out.append("\"}");
        return !ok_exec;
    }
    payload_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"unknown_tool\"}");
    return true;
}

fn handle_jsonrpc_line(model: dashboard_model::DashboardModel&, gate: agent_session_ctx::SessionGateState&,
                       driver: kgpui::TestDriver&, tree: kgpui::Tree&, elements: kgpui::Elements&,
                       scene: kgpui::Scene&, semantics: kgpui::Semantics&,
                       log_list: kgpui::ListState&, log_heights: kgpui::Heights&,
                       dev_db_path: const u8[:], line: const u8[:], reply_out: u8[>..]&) -> bool {
    reply_out.clear();
    let trimmed = trim(line);
    if trimmed.len == 0 { return false; }

    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, jerr = json::parse(trimmed, nodes, jbuf);
    if jerr.len > 0 {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"parse error\"}}");
        return true;
    }

    // Check optional strict monotonic `seq` envelope (exact session/api contract)
    let seq_node = json::member(root, "seq");
    let seq_v, has_seq = json::as_i64(seq_node);
    if has_seq {
        if !agent_session_ctx::gate_accept_seq(gate, seq_v) {
            reply_out.append("{\"ok\":false,\"committed\":false,\"denial\":\"out_of_order_seq\",\"expected_seq\":");
            reply_out.append(str(gate.last_seq + 1)[..]);
            reply_out.append(",\"checkpoint\":");
            reply_out.append(str(gate.checkpoint)[..]);
            reply_out.append("}");
            return true;
        }
    }

    let id_node = json::member(root, "id");
    let id_i, has_id_i = json::as_i64(id_node);
    let id_s, has_id_s = json::as_string(id_node);
    var id_raw: u8[>..] = [];
    if has_id_i { id_raw.append(str(id_i)[..]); }
    else if has_id_s { id_raw.push('"'); jesc(id_raw, id_s); id_raw.push('"'); }
    else { id_raw.append("null"); }

    let method, _ = json::as_string(json::member(root, "method"));
    if method == "initialize" {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{}},\"serverInfo\":{\"name\":\"kact-mcp\",\"version\":\"0.8.0\"}}}");
        return true;
    }
    if method == "notifications/initialized" {
        return false;
    }
    if method == "tools/list" {
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"tools\":[");
        reply_out.append("{\"name\":\"describe\",\"description\":\"Progressive paginated discovery of KAct KGPUI operations & views\"},");
        reply_out.append("{\"name\":\"probe\",\"description\":\"Probe live affordances & actionable KGPUI semantic nodes\"},");
        reply_out.append("{\"name\":\"dry_run\",\"description\":\"Validate operation preconditions without side effects and issue a single-use nonce\"},");
        reply_out.append("{\"name\":\"invoke\",\"description\":\"Commit an operation with its dry_run nonce and return a checkpoint CommitReceipt\"},");
        reply_out.append("{\"name\":\"query\",\"description\":\"Read-only query of live KAct state, clock, or KGPUI semantics tree\"}");
        reply_out.append("]}}");
        return true;
    }
    if method == "tools/call" {
        let params = json::member(root, "params");
        let tname, _ = json::as_string(json::member(params, "name"));
        if tname == "fleet_status" || tname == "test_loop_run" || tname == "take_over" || tname == "hand_back" {
            let targs = json::member(params, "arguments");
            let tgt_s, _ = json::as_string(json::member(targs, "target"));
            let os_s, _ = json::as_string(json::member(targs, "os"));
            let st_v, _ = json::as_i64(json::member(targs, "steps"));
            var fs = fleet_service::FleetState { .. };
            fleet_service::init_fleet(fs, 32768);
            var upayload: u8[>..] = [];
            let uok = unified_mcp_gateway::dispatch_unified_tool(fs, tname, tgt_s, os_s, st_v, upayload);
            reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
            reply_out.append(",\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"");
            jesc(reply_out, upayload[..]);
            reply_out.append("\"}],\"structuredContent\":");
            reply_out.append(upayload[..]);
            reply_out.append(",\"isError\":");
            reply_out.append(if uok { "false" } else { "true" });
            reply_out.append("}}");
            return true;
        }
        // Forward KMobile Studio simulator tool calls to loopback `/mcp` when configured (agent-scoped, zero token).
        if tname != "describe" && tname != "probe" && tname != "dry_run" && tname != "invoke" && tname != "query" {
            var surl: u8[>..] = [];
            var murl: u8[>..] = [];
            var sport: i32 = 0;
            if mobile_studio_bridge::probe_configured_studio(surl, murl, sport) {
                var mcache = mobile_studio_ctx::StudioSessionCache { .. };
                let _ = mobile_studio_bridge::refresh_sessions_from_studio(sport, mcache);
                var mreply: u8[>..] = [];
                let ok_m = mobile_studio_bridge::proxy_mcp_jsonrpc_line(sport, trimmed, mcache, mreply);
                reply_out.append(mreply[..]);
                return ok_m;
            }
        }
        let targs = json::member(params, "arguments");
        let sc_s, _ = json::as_string(json::member(targs, "scope"));
        let off_v, _ = json::as_i64(json::member(targs, "offset"));
        let max_v, _ = json::as_i64(json::member(targs, "max_bytes"));
        let p_s, _ = json::as_string(json::member(targs, "path"));
        let op_s, ok_op = json::as_string(json::member(targs, "op"));
        let arg_s, _ = json::as_string(json::member(targs, "arg"));
        let nc_v, _ = json::as_i64(json::member(targs, "nonce"));
        let treq = ToolCallReq {
            tool: kboot_ddd::clip(tname, 31),
            scope: kboot_ddd::clip(sc_s, 31),
            offset: off_v,
            max_bytes: max_v,
            path: kboot_ddd::clip(p_s, 63),
            op: kboot_ddd::clip(op_s, 63),
            has_op: ok_op,
            arg: kboot_ddd::clip(arg_s, 255),
            nonce: nc_v,
        };
        var payload: u8[>..] = [];
        let is_err = dispatch_tool_call(model, gate, driver, tree, elements, scene, semantics, log_list, log_heights, dev_db_path, treq, payload);
        reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
        reply_out.append(",\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"");
        jesc(reply_out, payload[..]);
        reply_out.append("\"}],\"structuredContent\":");
        reply_out.append(payload[..]);
        reply_out.append(",\"isError\":");
        reply_out.append(if is_err { "true" } else { "false" });
        reply_out.append("}}");
        return true;
    }

    reply_out.append("{\"jsonrpc\":\"2.0\",\"id\":"); reply_out.append(id_raw[..]);
    reply_out.append(",\"error\":{\"code\":-32601,\"message\":\"method not found\"}}");
    return true;
}

fn dump_ui_tree_json(repo_dir: const u8[:], initial_view: i32, dev_db_path: const u8[:], out: u8[>..]&) -> bool {
    var model = dashboard_model::DashboardModel { .. };
    var app = kgpui::App<i64> { .. };
    var driver = kgpui::TestDriver { .. };
    var tree = kgpui::Tree { .. };
    var elements = kgpui::Elements { .. };
    var scene = kgpui::Scene { .. };
    var semantics = kgpui::Semantics { .. };
    var log_list = kgpui::ListState { .. };
    var log_heights = kgpui::Heights { .. };
    var last_seq: i64 = 0;

    model.repo_dir = kboot_ddd::clip(repo_dir, 255);
    dashboard_nav_ctx::nav_select_view(model.nav, dashboard_nav_ctx::clamp_view(initial_view));
    log_list.view.overscan = 2;
    if !kgpui::open_test_driver(driver, app, 1440.0, 900.0) { return false; }

    agent_runtime_service::refresh_host_and_builds(model);
    agent_runtime_service::refresh_dev_from_db(model, dev_db_path, last_seq);
    agent_runtime_service::refresh_diff_from_repo(model);
    if !dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, model, log_list, log_heights) { return false; }
    let _ = elements.paint_elements(tree, driver.state, scene);
    let _ = elements.describe_elements(tree, driver.state, semantics);
    agent_runtime_service::serialize_semantics_json(semantics, out);
    return true;
}

// Run stdio MCP JSON-RPC 2.0 server loop (pure K, zero external deps).
fn run_stdio_server(repo_dir: const u8[:], initial_view: i32, budget_limit: i64, dev_db_path: const u8[:]) -> i32 {
    var model = dashboard_model::DashboardModel { .. };
    var gate = agent_session_ctx::SessionGateState { .. };
    var app = kgpui::App<i64> { .. };
    var driver = kgpui::TestDriver { .. };
    var tree = kgpui::Tree { .. };
    var elements = kgpui::Elements { .. };
    var scene = kgpui::Scene { .. };
    var semantics = kgpui::Semantics { .. };
    var log_list = kgpui::ListState { .. };
    var log_heights = kgpui::Heights { .. };
    var last_seq: i64 = 0;

    model.repo_dir = kboot_ddd::clip(repo_dir, 255);
    if budget_limit > 0 && budget_limit <= agent_session_ctx::MAX_BUDGET_LIMIT {
        gate.budget_limit = budget_limit;
    }
    dashboard_nav_ctx::nav_select_view(model.nav, dashboard_nav_ctx::clamp_view(initial_view));
    log_list.view.overscan = 2;
    if !kgpui::open_test_driver(driver, app, 1440.0, 900.0) {
        write_stderr("kact mcp: failed initializing KGPUI runtime\n");
        return 1;
    }
    agent_runtime_service::refresh_host_and_builds(model);
    agent_runtime_service::refresh_dev_from_db(model, dev_db_path, last_seq);
    agent_runtime_service::refresh_diff_from_repo(model);
    if !dashboard_view::render_headless(elements, tree, driver.state, driver.viewport, model, log_list, log_heights) {
        write_stderr("kact mcp: initial KGPUI render failed\n");
        return 1;
    }
    let _ = elements.paint_elements(tree, driver.state, scene);
    let _ = elements.describe_elements(tree, driver.state, semantics);

    var line: u8[>..] = [];
    var reply: u8[>..] = [];
    while !is_cancelled() {
        line.clear();
        if !read_line(line) { break; }
        if handle_jsonrpc_line(model, gate, driver, tree, elements, scene, semantics, log_list, log_heights, dev_db_path, line[..], reply) {
            write_stdout(reply[..]);
            write_stdout("\n");
            flush_stdout();
        }
    }
    return 0;
}
