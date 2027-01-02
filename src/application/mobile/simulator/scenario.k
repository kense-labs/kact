// Cross-platform scenario runner: boots a device group concurrently,
// executes ordered steps with automatic session binding, and always stops
// only the sessions started by this scenario run.
namespace simulator_scenario;

import std;
import os;
import json;
import .session;
import .fleet;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;
import src.domain.mobile.toolchain;

struct BoundSession {
    target: u8[..48] = "",
    session: i64 = 0,
}

fn lookup_session(bound: const BoundSession[:], target: const u8[:]) -> i64 {
    for b in bound {
        if b.target[..] == target { return b.session; }
    }
    return 0;
}

fn parse_started_sessions(group_json: const u8[:], bound: BoundSession[>..]&) {
    var nodes: json::Node[>..] = [];
    var scratch: u8[>..] = [];
    let root, e = json::parse(group_json, nodes, scratch);
    if e.len > 0 || !root { return; }
    let results = json::member(root, "results");
    if !results { return; }
    var item = results.first;
    while item {
        let ok, has_ok = json::as_bool(json::member(item, "ok"));
        let sess = simulator_protocol::integer(item, "session");
        let target = simulator_protocol::string(item, "target");
        if has_ok && ok && sess > 0 && target.len > 0 && target.len <= 48 {
            var b = BoundSession { session: sess, .. };
            b.target.append(target);
            bound.push(b);
        }
        item .= item.next;
    }
}

fn stop_bound(bus: simulator_session::Bus, bound: const BoundSession[:], agent: bool) {
    for b in bound {
        var stop_act = simulator_protocol::Action { name: "stop", session: b.session, .. };
        stop_act.target.append(b.target[..]);
        var ignored: u8[>..] = [];
        let _ = simulator_session::invoke(bus, stop_act, agent, ignored);
    }
}

fn run_json(bus: simulator_session::Bus, raw_json: const u8[:], agent: bool, out: u8[>..]&) -> bool {
    var nodes: json::Node[>..] = [];
    var scratch: u8[>..] = [];
    let root, e = json::parse(raw_json, nodes, scratch);
    if e.len > 0 || !root || !simulator_protocol::is_object(root) {
        return simulator_protocol::error(out, "invalid_scenario_json");
    }
    var members: simulator_protocol::GroupMember[>..] = [];
    if !simulator_protocol::decode_group(root, members, out) { return false; }
    let name = simulator_protocol::string(root, "name");

    var group_out: u8[>..] = [];
    let group_ok = simulator_fleet::start_group(bus, members[..], agent, group_out);
    var bound: BoundSession[>..] = [];
    parse_started_sessions(group_out[..], bound);

    var final_ok = false;
    if !group_ok {
        out.append("{\"ok\":false,\"error\":\"group_start_failed\",\"name\":");
        json::format_string(out, name);
        out.append(",\"group\":");
        out.append(group_out[..]);
        out.push('}');
    } else {
        let steps = json::member(root, "steps");
        let step_count = simulator_protocol::array_size(steps);
        if step_count < 0 || step_count > 128 {
            let _ = simulator_protocol::error(out, "invalid_steps");
        } else {
            var receipts: u8[>..] = [];
            receipts.push('[');
            var all_ok = true;
            var idx: i64 = 0;
            var step = if steps { steps.first } else { null };
            while step {
                if idx > 0 { receipts.push(','); }
                let step_t0 = simulator_session::now_ms();
                let act_name = simulator_protocol::string(step, "action");
                let exp_a, has_ea = json::as_bool(json::member(step, "expectError"));
                let exp_b, has_eb = json::as_bool(json::member(step, "expect_error"));
                let expect_error = (has_ea && exp_a) || (has_eb && exp_b);
                var action = simulator_protocol::Action { .. };
                var err_buf: u8[>..] = [];
                var step_ok = simulator_protocol::decode(act_name, step, action, err_buf);
                if step_ok && !simulator_protocol::starts_device(act_name) &&
                   act_name != "sessions" && act_name != "devices" && act_name != "activity" {
                    if !json::member(step, "session") {
                        action.session = lookup_session(bound[..], action.target[..]);
                    }
                }
                var reply: u8[>..] = [];
                if step_ok {
                    step_ok = simulator_session::invoke(bus, action, agent, reply);
                    if step_ok && act_name == "screenshot" {
                        let save_path = simulator_protocol::string(step, "save");
                        if save_path.len > 0 {
                            if !mobile_toolchain_ctx::validate_safe_png_out_path(save_path) {
                                step_ok = false;
                                reply.clear();
                                let _ = simulator_protocol::error(reply, "unsafe_output_path");
                            } else if !write_file(save_path, reply[..]) {
                                step_ok = false;
                                reply.clear();
                                let _ = simulator_protocol::error(reply, "write_failed");
                            }
                        }
                    }
                } else {
                    reply.append(err_buf[..]);
                }

                let passed = if expect_error { !step_ok } else { step_ok };
                let elapsed_ms = max(0, simulator_session::now_ms() - step_t0);
                receipts.append("{\"step\":"); json::format_int(receipts, idx);
                receipts.append(",\"action\":"); json::format_string(receipts, act_name);
                receipts.append(",\"target\":"); json::format_string(receipts, action.target[..]);
                receipts.append(",\"session\":"); json::format_int(receipts, action.session);
                receipts.append(",\"durationMs\":"); json::format_int(receipts, elapsed_ms);
                receipts.append(",\"ok\":"); json::format_bool(receipts, passed);
                if expect_error { receipts.append(",\"expectError\":true"); }
                if !passed {
                    receipts.append(",\"detail\":");
                    if reply.len > 0 && reply[0] == '{' { receipts.append(reply[..]); }
                    else { json::format_string(receipts, reply[..]); }
                    all_ok = false;
                } else if step_ok && act_name == "screenshot" {
                    receipts.append(",\"bytes\":"); json::format_int(receipts, reply.len);
                }
                receipts.push('}');
                if !passed { break; }
                idx += 1;
                step .= step.next;
            }
            receipts.push(']');

            out.append("{\"ok\":"); json::format_bool(out, all_ok);
            out.append(",\"name\":"); json::format_string(out, name);
            out.append(",\"devices\":"); json::format_int(out, bound.len);
            out.append(",\"steps\":"); out.append(receipts[..]);
            out.push('}');
            final_ok = all_ok;
        }
    }
    stop_bound(bus, bound[..], agent);
    return final_ok;
}
