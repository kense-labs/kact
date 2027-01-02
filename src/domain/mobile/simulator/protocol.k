// The transport decodes untrusted JSON before submitting a value to the fleet.
// No client can select its own access level or inject a reply channel.
namespace simulator_protocol;

import std;
import json;
import .policy;
import src.domain.mobile.toolchain;

const ANDROID: i32 = 1;
const IOS: i32 = 2;
const NATIVE: i32 = 3;
const MAX_BODY: i64 = 262144;
const MAX_IMAGE: i64 = 8388608;

struct Device {
    kind: i32 = 0,
    platform: u8[..7] = "",
    id: u8[..127] = "",
    name: u8[..127] = "",
    runtime: u8[..63] = "",
    booted: bool = false,
    profile: i32 = -1,
}

struct Action {
    name: u8[..31] = "",
    target: u8[..48] = "",
    session: i64 = 0,
    device: u8[..127] = "",
    value: u8[..1024] = "",
    x: i64 = -1, y: i64 = -1,
    x2: i64 = -1, y2: i64 = -1,
    width: i64 = 0, height: i64 = 0,
    duration_ms: i64 = 300,
    timeout_ms: i64 = 10000,
    scale_milli: i64 = 1000,
    serial: bool = false,
}

struct GroupMember {
    start_action: u8[..31] = "",
    target: u8[..48] = "",
    device: u8[..127] = "",
    serial: bool = false,
}

fn decode_group(params: json::Node?, members: GroupMember[>..]&, out: u8[>..]&) -> bool {
    members.clear();
    if !params || !is_object(params) { return error(out, "invalid_request"); }
    let list = json::member(params, "devices");
    let count = array_size(list);
    if !list || count < 1 || count > 8 { return error(out, "invalid_group", "Group must contain 1 to 8 devices"); }
    var item = list.first;
    while item {
        if !is_object(item) { return error(out, "invalid_group"); }
        let engine = string(item, "engine");
        let start_name: const u8[:] = if engine == "android" { "start_android" }
                                      else if engine == "xcode" || engine == "ios" { "start_ios" }
                                      else if engine == "k-native" || engine == "native" { "start_native" }
                                      else { "" };
        if start_name.len == 0 { return error(out, "invalid_engine", engine); }
        var action = Action { .. };
        if !decode(start_name, item, action, out) { return false; }
        for existing in members {
            if existing.target[..] == action.target[..] {
                return error(out, "duplicate_target", action.target[..]);
            }
        }
        var m = GroupMember { serial: action.serial, .. };
        m.start_action.append(start_name);
        m.target.append(action.target[..]);
        m.device.append(action.device[..]);
        members.push(m);
        item .= item.next;
    }
    return true;
}

fn string(node: json::Node?, key: const u8[:]) -> const u8[:] {
    let value, _ = json::as_string(json::member(node, key));
    return value;
}

fn integer(node: json::Node?, key: const u8[:], fallback: i64 = 0) -> i64 {
    let member = json::member(node, key);
    if !member { return fallback; }
    let value, ok = json::as_i64(member);
    return if ok { value } else { -1 };
}

fn array_size(node: json::Node?) -> i64 {
    guard node else { return -1; }
    match node.val {
        Arr arr => { return arr.count; },
        _ => { return -1; },
    }
}

fn is_object(node: json::Node?) -> bool {
    guard node else { return false; }
    match node.val {
        Obj => { return true; },
        _ => { return false; },
    }
}

fn error(out: u8[>..]&, code: const u8[:], detail: const u8[:] = "") -> bool {
    out.append("{\"ok\":false,\"error\":");
    json::format_string(out, code);
    if detail.len > 0 {
        out.append(",\"message\":");
        json::format_string(out, detail);
    }
    out.push('}');
    return false;
}

fn success(out: u8[>..]&) -> bool {
    out.append("{\"ok\":true}");
    return true;
}

fn starts_device(name: const u8[:]) -> bool {
    return name == "start_android" || name == "start_ios" || name == "start_native";
}

fn passive(name: const u8[:]) -> bool {
    return name == "screenshot" || name == "preview" || name == "snapshot" || name == "wait_for" ||
           name == "wait_ready" || name == "logs" || name == "profile" || name == "check_app";
}

fn writes_device(name: const u8[:]) -> bool {
    return name == "tap" || name == "swipe" || name == "type" || name == "key" ||
           name == "home" || name == "back" || name == "recent" || name == "open_url" ||
           name == "install" || name == "launch" || name == "terminate" || name == "tap_element" ||
           name == "tap_and_observe" || name == "rotate" || name == "theme" ||
           name == "pinch" || name == "reload" || name == "stop";
}

fn argument_key(name: const u8[:]) -> const u8[:] {
    if name == "open_url" { return "url"; }
    if name == "type" { return "text"; }
    if name == "install" { return "path"; }
    if name == "key" { return "key"; }
    if name == "launch" || name == "check_app" || name == "terminate" { return "id"; }
    if name == "theme" { return "theme"; }
    if name == "rotate" { return "orientation"; }
    if name == "tap_element" || name == "wait_for" || name == "tap_and_observe" { return "label"; }
    return "";
}

fn safe_value(v: const u8[:]) -> bool {
    for b in v { if b < 32 || b == 127 { return false; } }
    return true;
}

fn decode(name: const u8[:], params: json::Node?, action: Action&, out: u8[>..]&) -> bool {
    if name.len == 0 || name.len > 31 || (params && !is_object(params)) {
        return error(out, "invalid_request");
    }
    action = Action { .. };
    action.name.append(name);
    if name == "sessions" || name == "devices" || name == "activity" { return true; }
    let start = starts_device(name);
    if !start && !writes_device(name) && !passive(name) && name != "take_over" && name != "hand_back" {
        return error(out, "unknown_action", name);
    }
    let target = string(params, "target");
    if start && !json::member(params, "target") {
        action.target = if name == "start_android" { "android" } else if name == "start_ios" { "ios" } else { "native" };
    } else {
        if !simulator_policy::valid_target(target) { return error(out, "invalid_target"); }
        action.target.append(target);
    }
    action.session = integer(params, "session");
    if action.session < 0 || action.session > simulator_policy::MAX_SESSION_ID || (start && action.session != 0) {
        return error(out, "invalid_session");
    }
    if start {
        let field = if name == "start_android" { "avd" } else if name == "start_ios" { "udid" } else { "profile" };
        let device = string(params, field);
        let serial = string(params, "serial");
        if (json::member(params, field) && device.len == 0) || (json::member(params, "serial") && serial.len == 0) ||
           device.len > 127 || serial.len > 63 || !safe_value(device) || !safe_value(serial) ||
           (serial.len > 0 && (name != "start_android" || device.len > 0)) {
            return error(out, "invalid_device");
        }
        action.serial = serial.len > 0;
        action.device.append(if action.serial { serial } else { device });
        return true;
    }
    let field = argument_key(name);
    if field.len > 0 {
        let value = string(params, field);
        if value.len == 0 || value.len > 1024 || !safe_value(value) { return error(out, "invalid_argument", field); }
        if field == "id" && !mobile_toolchain_ctx::validate_bundle_id(value) { return error(out, "invalid_app_id"); }
        if field == "url" && !mobile_toolchain_ctx::validate_deep_link(value) { return error(out, "invalid_url"); }
        if field == "orientation" && value != "portrait" && value != "landscape" { return error(out, "invalid_orientation"); }
        if field == "theme" && value != "dark" && value != "light" { return error(out, "invalid_theme"); }
        if field == "key" && value != "enter" && value != "backspace" && value != "escape" && value != "tab" &&
           value != "left" && value != "right" && value != "up" && value != "down" {
            return error(out, "invalid_key");
        }
        action.value.append(value);
    }
    if name == "tap" || name == "swipe" {
        action.x = integer(params, if name == "tap" { "x" } else { "x1" }, -1);
        action.y = integer(params, if name == "tap" { "y" } else { "y1" }, -1);
        action.x2 = integer(params, "x2", -1);
        action.y2 = integer(params, "y2", -1);
        action.width = integer(params, "width");
        action.height = integer(params, "height");
        action.duration_ms = integer(params, "durationMs", integer(params, "duration_ms", 300));
        if action.width < 0 || action.height < 0 || action.width > 32768 || action.height > 32768 ||
           ((action.width == 0) != (action.height == 0)) ||
           !simulator_policy::valid_point(action.x, action.y, 32768, 32768) ||
           (name == "swipe" && !simulator_policy::valid_point(action.x2, action.y2, 32768, 32768)) ||
           action.duration_ms < 50 || action.duration_ms > 5000 { return error(out, "invalid_gesture"); }
    }
    if name == "pinch" {
        action.scale_milli = integer(params, "scaleMilli", -1);
        if action.scale_milli < 250 || action.scale_milli > 4000 { return error(out, "invalid_scale"); }
    }
    action.timeout_ms = integer(params, "timeoutMs", integer(params, "timeout_ms", 10000));
    if action.timeout_ms < 1 || action.timeout_ms > 300000 { return error(out, "invalid_timeout"); }
    return true;
}
