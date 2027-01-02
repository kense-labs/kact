// Normalize UIAutomator XML and AXe accessibility snapshots into bounded
// controls. Never rely on coordinates from a previous observation to find a label.
namespace simulator_inspection;

import std;
import json;
import .tools;
import .ios;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;

struct Control {
    label: u8[..255] = "",
    id: u8[..255] = "",
    role: u8[..95] = "",
    enabled: bool = true,
    x: i64 = 0, y: i64 = 0, width: i64 = 0, height: i64 = 0,
}

fn add(controls: Control[>..]&, label: const u8[:], id: const u8[:], role: const u8[:],
       enabled: bool, x: i64, y: i64, w: i64, h: i64) {
    if controls.len >= 512 || (label.len == 0 && id.len == 0) || x < 0 || y < 0 ||
       x > 32768 || y > 32768 || w <= 0 || h <= 0 || w > 32768 || h > 32768 ||
       label.len > 255 || id.len > 255 { return; }
    var control = Control { x: x, y: y, width: w, height: h, enabled: enabled, .. };
    control.label.append(label); control.id.append(id);
    if role.len <= 95 { control.role.append(role); }
    controls.push(control);
}

fn serialize(controls: const Control[:], out: u8[>..]&) {
    out.append("{\"ok\":true,\"controls\":[");
    for item, i in controls {
        if i > 0 { out.push(','); }
        out.append("{\"label\":"); json::format_string(out, item.label[..]);
        out.append(",\"id\":"); json::format_string(out, item.id[..]);
        out.append(",\"role\":"); json::format_string(out, item.role[..]);
        out.append(",\"enabled\":"); json::format_bool(out, item.enabled);
        out.append(str(",\"x\":", item.x, ",\"y\":", item.y, ",\"width\":", item.width, ",\"height\":", item.height, "}")[..]);
    }
    out.append("]}");
}

fn match_control(controls: const Control[:], value: const u8[:], actionable: bool) -> i64 {
    var found: i64 = -1;
    for item, i in controls {
        if (item.label[..] == value || item.id[..] == value) && (!actionable || item.enabled) {
            if found >= 0 && actionable { return -2; }
            found = i;
        }
    }
    return found;
}

fn attribute(tag: const u8[:], prefix: const u8[:]) -> const u8[:] {
    let at = find(tag, prefix);
    if at < 0 { return ""; }
    let rest = tag[at + prefix.len..];
    let end = find(rest, "\"");
    if end < 0 { return ""; }
    return rest[..end];
}

fn unescape(text: const u8[:]) -> u8[>..] {
    var out: u8[>..] = [];
    var i: i64 = 0;
    while i < text.len && out.len <= 255 {
        if text[i] == '&' {
            let tail = text[i..];
            if starts_with(tail, "&amp;") { out.push('&'); i += 5; continue; }
            if starts_with(tail, "&apos;") { out.push(39); i += 6; continue; }
            if starts_with(tail, "&quot;") { out.push('"'); i += 6; continue; }
            if starts_with(tail, "&lt;") { out.push('<'); i += 4; continue; }
            if starts_with(tail, "&gt;") { out.push('>'); i += 4; continue; }
        }
        out.push(text[i]); i += 1;
    }
    return out;
}

fn android_node(tag: const u8[:], controls: Control[>..]&) {
    let bounds = attribute(tag, " bounds=\"");
    var pos: i64 = 0;
    var point: i64[4] = [0; 4];
    for i in 4 {
        if i == 2 {
            if pos >= bounds.len || bounds[pos] != ']' { return; }
            pos += 1;
        }
        if pos >= bounds.len || bounds[pos] != (if i == 0 || i == 2 { '[' } else { ',' }) { return; }
        pos += 1;
        let start = pos;
        while pos < bounds.len && bounds[pos] >= '0' && bounds[pos] <= '9' { pos += 1; }
        let n, ok = parse_int(bounds[start..pos]);
        if !ok || n < 0 || n > 32768 { return; }
        point[i] = n;
    }
    if pos + 1 != bounds.len || bounds[pos] != ']' { return; }
    let text = attribute(tag, " text=\"");
    let description = attribute(tag, " content-desc=\"");
    let id = attribute(tag, " resource-id=\"");
    let label = unescape(if text.len > 0 && attribute(tag, " password=\"") != "true" { text } else { description });
    add(controls, label[..], id, attribute(tag, " class=\""), attribute(tag, " enabled=\"") != "false",
        point[0], point[1], point[2] - point[0], point[3] - point[1]);
}

fn android_tree(raw: const u8[:], controls: Control[>..]&) -> bool {
    if find(raw, "<hierarchy") < 0 || find(raw, "</hierarchy>") < 0 { return false; }
    var pos: i64 = 0;
    while pos < raw.len && controls.len < 512 {
        let start = find(raw[pos..], "<node ");
        if start < 0 { break; }
        pos += start + 5;
        let end = find(raw[pos..], ">");
        if end < 0 { return false; }
        android_node(raw[pos..pos+end], controls);
        pos += end + 1;
    }
    return true;
}

fn ios_tree(raw: const u8[:], controls: Control[>..]&) -> bool {
    var nodes: json::Node[>..] = []; var scratch: u8[>..] = [];
    let root, e = json::parse(raw, nodes, scratch);
    if e.len > 0 || !root { return false; }
    for i in nodes.len {
        let frame = json::member(nodes[i], "frame");
        if !frame { continue; }
        let label = simulator_protocol::string(nodes[i], "AXLabel");
        let value = simulator_protocol::string(nodes[i], "AXValue");
        let role = simulator_protocol::string(nodes[i], "type");
        let enabled, ok = json::as_bool(json::member(nodes[i], "enabled"));
        add(controls, if label.len > 0 || find(role, "Secure") >= 0 { label } else { value },
            simulator_protocol::string(nodes[i], "AXUniqueId"), role, !ok || enabled,
            ios_simulator::number(frame, "x"), ios_simulator::number(frame, "y"),
            ios_simulator::number(frame, "width"), ios_simulator::number(frame, "height"));
        if controls.len >= 512 { break; }
    }
    return true;
}

fn inspect(tools: const simulator_tools::Tools&, android: bool, id: const u8[:],
           controls: Control[>..]&, err: u8[>..]&) -> bool {
    var data: u8[>..] = [];
    if android {
        if !simulator_tools::command(tools.adb[..], ["-s", id, "exec-out", "uiautomator", "dump", "/dev/tty"], 12000, data, err) { return false; }
        if android_tree(data[..], controls) { return true; }
    } else {
        if tools.axe.len == 0 { err.append("Install AXe to inspect the iOS accessibility tree"); return false; }
        if !simulator_tools::command(tools.axe[..], ["describe-ui", "--minimal-keys", "--udid", id], 12000, data, err) { return false; }
        if ios_tree(data[..], controls) { return true; }
    }
    err.append("The device did not return a complete accessibility tree");
    return false;
}
