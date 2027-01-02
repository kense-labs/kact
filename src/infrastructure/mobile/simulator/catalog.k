// Only OS simulators and KUI profiles belong in Studio's launch catalog.
// Physical phones discovered by 'kmobile devices' are deliberately separate.
namespace simulator_catalog;

import std;
import os;
import json;
import .tools;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;
import src.domain.mobile.device;
import src.domain.mobile.toolchain;

root struct Catalog {
    devices: simulator_protocol::Device[>..] = [],
    android_note: u8[>..] = [],
    ios_note: u8[>..] = [],
}

fn is_emulator(id: const u8[:]) -> bool {
    if !starts_with(id, "emulator-") || id.len < 10 || id.len > 14 { return false; }
    for c in id[9..] { if c < '0' || c > '9' { return false; } }
    return true;
}

fn list_android(catalog: Catalog&, tools: const simulator_tools::Tools&) {
    if tools.adb.len == 0 {
        catalog.android_note.append("Install Android SDK platform-tools (adb).");
        return;
    }
    var names: u8[>..] = [];
    if tools.emulator.len == 0 { catalog.android_note.append("Android Emulator is missing."); }
    else if simulator_tools::command(tools.emulator[..], ["-list-avds"], 6000, names, catalog.android_note) {
        var pos: i64 = 0;
        while pos < names.len && catalog.devices.len < 256 {
            var end = pos;
            while end < names.len && names[end] != '\n' { end += 1; }
            let name = trim(names[pos..end]);
            pos = end + 1;
            if name.len == 0 || name.len > 127 || name[0] == '-' || !simulator_protocol::safe_value(name) ||
               find(name, " ") >= 0 || find(name, "/") >= 0 { continue; }
            var d = simulator_protocol::Device { kind: simulator_protocol::ANDROID, platform: "android", runtime: "Android AVD", .. };
            d.id.append(name); d.name.append(name);
            catalog.devices.push(d);
        }
        if catalog.devices.len == 0 { catalog.android_note.append("No AVD. Create one in Android Studio Device Manager."); }
    }
    var rows: u8[>..] = [];
    if !simulator_tools::command(tools.adb[..], ["devices", "-l"], 6000, rows, catalog.android_note) { return; }
    var pos: i64 = 0;
    while pos < rows.len && catalog.devices.len < 320 {
        var end = pos;
        while end < rows.len && rows[end] != '\n' { end += 1; }
        let row = trim(rows[pos..end]);
        pos = end + 1;
        var sep: i64 = 0;
        while sep < row.len && row[sep] != ' ' && row[sep] != '\t' { sep += 1; }
        if !is_emulator(row[..sep]) { continue; }
        let tail = trim(row[sep..]);
        if tail != "device" && !starts_with(tail, "device ") { continue; }
        var d = simulator_protocol::Device { kind: simulator_protocol::ANDROID, platform: "android", runtime: "Android · ADB", booted: true, .. };
        d.id.append(row[..sep]); d.name.append(row[..sep]);
        catalog.devices.push(d);
    }
}

fn parse_ios(catalog: Catalog&, raw: const u8[:]) {
    var nodes: json::Node[>..] = []; var bytes: u8[>..] = [];
    let root, e = json::parse(raw, nodes, bytes);
    let devices = json::member(root, "devices");
    if e.len > 0 || !devices { catalog.ios_note.append("Invalid simctl device list."); return; }
    var rt = devices.first;
    var added: i64 = 0;
    while rt {
        let sep = find(rt.key, "SimRuntime.iOS-");
        if sep >= 0 {
            var item = rt.first;
            while item && added < 512 {
                let name = simulator_protocol::string(item, "name");
                let id = simulator_protocol::string(item, "udid");
                let state = simulator_protocol::string(item, "state");
                if name.len > 0 && name.len <= 127 && id.len == 36 && mobile_toolchain_ctx::validate_udid(id) &&
                   (state == "Booted" || state == "Shutdown") {
                    var d = simulator_protocol::Device { kind: simulator_protocol::IOS, platform: "ios", booted: state == "Booted", .. };
                    d.id.append(id); d.name.append(name); d.runtime.append("iOS ");
                    for c in rt.key[sep+15..] {
                        if d.runtime.len < 63 { d.runtime.push(if c == '-' { '.' } else { c }); }
                    }
                    catalog.devices.push(d); added += 1;
                }
                item .= item.next;
            }
        }
        rt .= rt.next;
    }
    if added == 0 { catalog.ios_note.append("No available iOS Simulator runtime in Xcode."); }
}

fn list_ios(catalog: Catalog&, tools: const simulator_tools::Tools&) {
    if tools.xcrun.len == 0 { catalog.ios_note.append("Xcode Simulator requires macOS and Xcode."); return; }
    var rows: u8[>..] = [];
    if simulator_tools::command(tools.xcrun[..], ["simctl", "list", "devices", "available", "-j"], 8000, rows, catalog.ios_note) {
        parse_ios(catalog, rows[..]);
    }
}

fn refresh(catalog: Catalog&, tools: const simulator_tools::Tools&) {
    catalog.devices.clear(); catalog.android_note.clear(); catalog.ios_note.clear();
    list_android(catalog, tools);
    list_ios(catalog, tools);
    list_native(catalog);
}

fn list_native(catalog: Catalog&) {
    for idx in mobile_device_ctx::DEVICE_COUNT {
        let profile = mobile_device_ctx::profile_for(idx);
        var d = simulator_protocol::Device {
            kind: simulator_protocol::NATIVE, profile: idx,
            platform: if profile.platform == mobile_device_ctx::PLATFORM_ANDROID { "android" } else { "ios" },
            runtime: "KUI · KMOB", ..
        };
        d.id.append(profile.slug[..]); d.name.append(profile.name[..]);
        catalog.devices.push(d);
    }
}

fn cost(d: const simulator_protocol::Device&) -> i64 {
    if d.booted { return 0; }
    if d.kind == simulator_protocol::ANDROID { return simulator_policy::admission_cost(1, 0, 0); }
    if d.kind == simulator_protocol::IOS { return simulator_policy::admission_cost(0, 1, 0); }
    return simulator_policy::admission_cost(0, 0, 1);
}

fn engine(kind: i32) -> const u8[:] {
    if kind == simulator_protocol::ANDROID { return "android"; }
    if kind == simulator_protocol::IOS { return "xcode"; }
    return "k-native";
}

fn describe(d: const simulator_protocol::Device&, out: u8[>..]&) {
    out.append("{\"engine\":"); json::format_string(out, engine(d.kind));
    out.append(",\"platform\":"); json::format_string(out, d.platform[..]);
    out.append(",\"id\":"); json::format_string(out, d.id[..]);
    out.append(",\"name\":"); json::format_string(out, d.name[..]);
    out.append(",\"runtime\":"); json::format_string(out, d.runtime[..]);
    out.append(",\"booted\":"); json::format_bool(out, d.booted);
    out.append(",\"estimateMiB\":"); json::format_int(out, cost(d)); out.push('}');
}

fn memory(out: u8[>..]&) {
    out.append(",\"memory\":{\"availableMiB\":"); json::format_int(out, mem_available_bytes() / 1048576);
    out.append(",\"totalMiB\":"); json::format_int(out, mem_total_bytes() / 1048576);
    out.append(",\"reserveMiB\":"); json::format_int(out, simulator_policy::RESERVE_MIB);
    out.push('}');
}

fn serialize(catalog: const Catalog&, tools: const simulator_tools::Tools&, out: u8[>..]&) {
    out.append("{\"ok\":true,\"devices\":[");
    for d, i in catalog.devices {
        if i > 0 { out.push(','); }
        describe(d, out);
    }
    out.append("],\"androidNote\":"); json::format_string(out, catalog.android_note[..]);
    out.append(",\"iosNote\":"); json::format_string(out, catalog.ios_note[..]);
    out.append(",\"tools\":{\"adb\":"); json::format_bool(out, tools.adb.len > 0);
    out.append(",\"emulator\":"); json::format_bool(out, tools.emulator.len > 0);
    out.append(",\"xcrun\":"); json::format_bool(out, tools.xcrun.len > 0);
    out.append(",\"axe\":"); json::format_bool(out, tools.axe.len > 0);
    out.push('}'); memory(out); out.push('}');
}
