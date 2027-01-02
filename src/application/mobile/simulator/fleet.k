// Fleet coordinator: owns the session table, monotonic session numbers,
// admission control, human takeover locks, and owned-only exit cleanup.
namespace simulator_fleet;

import std;
import os;
import json;
import sync;
import channel;
import .session;
import .worker;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;
import src.infrastructure.mobile.simulator.tools;
import src.infrastructure.mobile.simulator.catalog;
import src.infrastructure.mobile.simulator.android;

struct Handle {
    bus: simulator_session::Bus = simulator_session::Bus { .. },
    build_lock: sync::Mutex = sync::Mutex { .. },
    coordinator: i64 = -1,
}

fn drain_events(bus: simulator_session::Bus, log: simulator_session::Activity[>..]&) {
    while true {
        let ev, status = channel::try_recv(bus.events);
        if status != 1 { break; }
        if log.len >= 128 {
            for i in 1..log.len { log[i - 1] = log[i]; }
            let _ = log.pop();
        }
        log.push(ev);
    }
}

fn reap_closed(sessions: simulator_session::Session[>..]&) {
    var write_idx: i64 = 0;
    for i in sessions.len {
        var s = sessions[i];
        let st = sync::atomic_i64_load(s.state);
        if st == simulator_policy::CLOSED {
            simulator_session::dispose(s);
        } else {
            if write_idx != i { sessions[write_idx] = s; }
            write_idx += 1;
        }
    }
    while sessions.len > write_idx { let _ = sessions.pop(); }
}

fn find_session(sessions: const simulator_session::Session[:], target: const u8[:]) -> i64 {
    for i in sessions.len {
        if sessions[i].target[..] == target { return i; }
    }
    return -1;
}

fn pending_memory_mib(sessions: const simulator_session::Session[:]) -> i64 {
    var total: i64 = 0;
    for i in sessions.len {
        let st = sync::atomic_i64_load(sessions[i].state);
        if st == simulator_policy::BOOTING {
            total += simulator_catalog::cost(sessions[i].device);
        }
    }
    return total;
}

fn serial_in_use(sessions: const simulator_session::Session[:], serial: const u8[:]) -> bool {
    for i in sessions.len {
        if sessions[i].serial[..] == serial { return true; }
    }
    return false;
}

fn device_in_use(sessions: const simulator_session::Session[:], d: const simulator_protocol::Device&) -> bool {
    if d.kind == simulator_protocol::NATIVE { return false; }
    if d.kind == simulator_protocol::ANDROID && !d.booted { return false; }
    for i in sessions.len {
        if sessions[i].device.kind == d.kind && sessions[i].device.id[..] == d.id[..] {
            return true;
        }
    }
    return false;
}

fn resolve_device(catalog: const simulator_catalog::Catalog&, sessions: const simulator_session::Session[:],
                  action: const simulator_protocol::Action&, out: simulator_protocol::Device&, err: u8[>..]&) -> bool {
    let op = action.name[..];
    let want = action.device[..];
    let kind = if op == "start_android" { simulator_protocol::ANDROID }
               else if op == "start_ios" { simulator_protocol::IOS }
               else { simulator_protocol::NATIVE };

    // Explicit device selection.
    if want.len > 0 {
        for d in catalog.devices {
            if d.kind != kind { continue; }
            if kind == simulator_protocol::ANDROID {
                if action.serial && !d.booted { continue; }
                if !action.serial && d.booted { continue; }
            }
            if d.id[..] == want || d.name[..] == want {
                if device_in_use(sessions, d) {
                    err.append("Requested device is already attached to another session");
                    return false;
                }
                out = d;
                return true;
            }
        }
        err.append(str("Requested ", if kind == simulator_protocol::ANDROID { "Android" } else if kind == simulator_protocol::IOS { "iOS" } else { "KUI" }, " device not found: ", want)[..]);
        return false;
    }

    // Default selection: for iOS prefer an already-booted simulator if free, otherwise first shutdown iPhone.
    if kind == simulator_protocol::IOS {
        for d in catalog.devices {
            if d.kind == kind && d.booted && !device_in_use(sessions, d) { out = d; return true; }
        }
        for d in catalog.devices {
            if d.kind == kind && !d.booted && find(d.name[..], "iPhone") >= 0 && !device_in_use(sessions, d) {
                out = d; return true;
            }
        }
    }
    // For Android default: prefer an AVD (read-only overlay), else a free booted emulator.
    if kind == simulator_protocol::ANDROID {
        for d in catalog.devices {
            if d.kind == kind && !d.booted { out = d; return true; }
        }
        for d in catalog.devices {
            if d.kind == kind && d.booted && !device_in_use(sessions, d) { out = d; return true; }
        }
    }
    // Fallback / Native default.
    for d in catalog.devices {
        if d.kind == kind && !device_in_use(sessions, d) { out = d; return true; }
    }
    if kind == simulator_protocol::ANDROID && catalog.android_note.len > 0 { err.append(catalog.android_note[..]); }
    else if kind == simulator_protocol::IOS && catalog.ios_note.len > 0 { err.append(catalog.ios_note[..]); }
    else { err.append("No matching simulator device available"); }
    return false;
}

fn allocate_android_serial(sessions: const simulator_session::Session[:], out: u8[..127]&) -> bool {
    out.clear();
    for slot in simulator_policy::MAX_SESSIONS {
        let port = simulator_policy::console_port(slot);
        let cand = str("emulator-", port);
        if serial_in_use(sessions, cand[..]) { continue; }
        if !android_simulator::free_console(slot) { continue; }
        out.append(cand[..]);
        return true;
    }
    return false;
}

fn handle_start(bus: simulator_session::Bus, options: const simulator_session::Options&,
                catalog: simulator_catalog::Catalog&, sessions: simulator_session::Session[>..]&,
                next_id: i64&, call: const simulator_session::Call&) {
    reap_closed(sessions);
    if sessions.len >= simulator_policy::MAX_SESSIONS {
        simulator_session::reject(bus, call, "session_limit_reached");
        return;
    }
    if find_session(sessions[..], call.action.target[..]) >= 0 {
        simulator_session::reject(bus, call, "target_exists", call.action.target[..]);
        return;
    }
    simulator_catalog::refresh(catalog, options.tools);
    var dev = simulator_protocol::Device { .. };
    var err: u8[>..] = [];
    if !resolve_device(catalog, sessions[..], call.action, dev, err) {
        simulator_session::reject(bus, call, "device_unavailable", err[..]);
        return;
    }
    let needed = simulator_catalog::cost(dev);
    let pending = pending_memory_mib(sessions[..]);
    let avail = mem_available_bytes() / 1048576;
    if !simulator_policy::fits(avail, pending, needed) {
        simulator_session::reject(bus, call, "insufficient_memory",
            str("Need ", needed, " MiB + ", simulator_policy::RESERVE_MIB, " MiB reserve; available ", avail, " MiB")[..]);
        return;
    }
    let id = simulator_policy::next_session(next_id);
    if id <= 0 {
        simulator_session::reject(bus, call, "session_ids_exhausted");
        return;
    }
    var s = simulator_session::Session {
        number: id,
        device: dev,
        has_input: dev.kind != simulator_protocol::IOS || options.tools.axe.len > 0,
        ..
    };
    s.target.append(call.action.target[..]);
    if dev.kind == simulator_protocol::ANDROID && !dev.booted {
        if !allocate_android_serial(sessions[..], s.serial) {
            simulator_session::reject(bus, call, "no_free_console_port");
            return;
        }
    } else if dev.kind == simulator_protocol::NATIVE {
        s.serial.append(call.action.target[..]);
    } else {
        s.serial.append(dev.id[..]);
    }
    next_id = id;
    simulator_session::initialize(s);
    s.worker = thread_spawn(simulator_worker::run, bus, s, options, call);
    sessions.push(s);
}

fn serialize_sessions(sessions: const simulator_session::Session[:], out: u8[>..]&) {
    out.append("{\"ok\":true,\"sessions\":[");
    var count: i64 = 0;
    for i in sessions.len {
        let st = sync::atomic_i64_load(sessions[i].state);
        if st == simulator_policy::CLOSED { continue; }
        if count > 0 { out.push(','); }
        simulator_session::describe(sessions[i], out);
        count += 1;
    }
    out.append("]}");
}

fn serialize_activity(log: const simulator_session::Activity[:], out: u8[>..]&) {
    out.append("{\"ok\":true,\"activity\":[");
    for ev, i in log {
        if i > 0 { out.push(','); }
        out.append("{\"timeMs\":"); json::format_int(out, ev.time_ms);
        out.append(",\"session\":"); json::format_int(out, ev.session);
        out.append(",\"target\":"); json::format_string(out, ev.target[..]);
        out.append(",\"operation\":"); json::format_string(out, ev.operation[..]);
        out.append(",\"agent\":"); json::format_bool(out, ev.agent);
        out.append(",\"ok\":"); json::format_bool(out, ev.ok);
        out.push('}');
    }
    out.append("]}");
}

thread_fn run_coordinator(bus: simulator_session::Bus, options: simulator_session::Options) {
    var catalog = simulator_catalog::Catalog { .. };
    var sessions: simulator_session::Session[>..] = [];
    var activities: simulator_session::Activity[>..] = [];
    var next_id: i64 = 0;
    simulator_catalog::refresh(catalog, options.tools);

    while true {
        let call, received = channel::recv_blocking(bus.requests);
        if !received { break; }
        drain_events(bus, activities);
        reap_closed(sessions);
        let op = call.action.name[..];

        if op == "devices" {
            simulator_catalog::refresh(catalog, options.tools);
            var out: u8[>..] = [];
            simulator_catalog::serialize(catalog, options.tools, out);
            simulator_session::respond(bus, call, out[..], true);
            continue;
        }
        if op == "sessions" {
            var out: u8[>..] = [];
            serialize_sessions(sessions[..], out);
            simulator_session::respond(bus, call, out[..], true);
            continue;
        }
        if op == "activity" {
            var out: u8[>..] = [];
            serialize_activity(activities[..], out);
            simulator_session::respond(bus, call, out[..], true);
            continue;
        }
        if simulator_protocol::starts_device(op) {
            handle_start(bus, options, catalog, sessions, next_id, call);
            continue;
        }
        if op == "take_over" || op == "hand_back" {
            if !simulator_policy::may_manage_takeover(call.agent) {
                simulator_session::reject(bus, call, "forbidden_for_agent", "Only human users may toggle takeover");
                continue;
            }
            let idx = find_session(sessions[..], call.action.target[..]);
            if idx < 0 {
                simulator_session::reject(bus, call, "session_not_found");
                continue;
            }
            let s = sessions[idx];
            if simulator_policy::is_stale_session(call.action.session, s.number) {
                simulator_session::reject(bus, call, "stale_session");
                continue;
            }
            if op == "take_over" {
                sync::atomic_i64_store(s.hold_until, simulator_policy::hold_deadline(simulator_session::now_ms()));
                let _ = sync::atomic_i64_fetch_add(s.epoch, 1);
            } else {
                sync::atomic_i64_store(s.hold_until, 0);
            }
            var out: u8[>..] = [];
            simulator_session::describe(s, out);
            simulator_session::respond(bus, call, out[..], true);
            continue;
        }

        let idx = find_session(sessions[..], call.action.target[..]);
        if idx < 0 {
            simulator_session::reject(bus, call, "session_not_found");
            continue;
        }
        let s = sessions[idx];
        if simulator_policy::is_stale_session(call.action.session, s.number) {
            simulator_session::reject(bus, call, "stale_session");
            continue;
        }
        let st = sync::atomic_i64_load(s.state);
        if st == simulator_policy::BOOTING {
            simulator_session::reject(bus, call, "session_starting");
            continue;
        }
        if st != simulator_policy::LIVE {
            simulator_session::reject(bus, call, "session_closed");
            continue;
        }
        var routed = call;
        routed.epoch = sync::atomic_i64_load(s.epoch);
        if !simulator_session::permitted(s, routed) {
            simulator_session::reject(bus, call, "manual_control", "Device is held by human operator");
            continue;
        }
        if channel::try_send(s.jobs, routed) != 1 {
            simulator_session::reject(bus, call, "device_busy");
        }
    }

    // Drain any remaining queued requests and cleanly shut down only owned instances.
    while true {
        let queued, status = channel::try_recv(bus.requests);
        if status != 1 { break; }
        simulator_session::reject(bus, queued, "studio_closing");
    }
    for i in sessions.len {
        channel::close(sessions[i].jobs);
    }
    for i in sessions.len {
        var s = sessions[i];
        simulator_session::dispose(s);
    }
    sessions.clear();
}

fn start(project: const u8[:], executable: const u8[:]) -> Handle {
    var options = simulator_session::Options {
        tools: simulator_tools::discover(executable),
        build_lock: sync::mutex_new(),
        ..
    };
    if project.len > 0 && project.len <= 1024 { options.project.append(project); }
    if executable.len > 0 && executable.len <= 1024 { options.executable.append(executable); }
    let bus = simulator_session::open_bus();
    let tid = thread_spawn(run_coordinator, bus, options);
    return Handle { bus: bus, build_lock: options.build_lock, coordinator: tid };
}

fn stop(handle: Handle&) {
    if handle.coordinator >= 0 {
        channel::close(handle.bus.requests);
        let _ = thread_wait(handle.coordinator);
        handle.coordinator = -1;
        simulator_session::release_bus(handle.bus);
        sync::mutex_free(handle.build_lock);
    }
}

// Launch a group of devices concurrently after validating combined memory budget.
fn start_group(bus: simulator_session::Bus, members: const simulator_protocol::GroupMember[:],
               agent: bool, out: u8[>..]&) -> bool {
    var n_and: i64 = 0; var n_ios: i64 = 0; var n_nat: i64 = 0;
    for m in members {
        if m.start_action[..] == "start_android" && !m.serial { n_and += 1; }
        else if m.start_action[..] == "start_ios" { n_ios += 1; }
        else if m.start_action[..] == "start_native" { n_nat += 1; }
    }
    let cost = simulator_policy::admission_cost(n_and, n_ios, n_nat);
    let avail = mem_available_bytes() / 1048576;
    if !simulator_policy::fits(avail, 0, cost) {
        return simulator_protocol::error(out, "insufficient_memory",
            str("Group needs ", cost, " MiB + ", simulator_policy::RESERVE_MIB, " MiB reserve; available ", avail, " MiB")[..]);
    }
    var replies: channel::ByteChannel[>..] = [];
    for m in members {
        var action = simulator_protocol::Action { serial: m.serial, .. };
        action.name.append(m.start_action[..]);
        action.target.append(m.target[..]);
        action.device.append(m.device[..]);
        replies.push(simulator_session::submit(bus, action, agent));
    }
    var items: u8[>..] = [];
    items.push('[');
    var all_ok = true;
    for i in replies.len {
        if i > 0 { items.push(','); }
        var item: u8[>..] = [];
        let ok = simulator_session::collect(replies[i], item);
        if !ok { all_ok = false; }
        items.append(item[..]);
    }
    items.push(']');
    out.append("{\"ok\":");
    json::format_bool(out, all_ok);
    out.append(",\"results\":");
    out.append(items[..]);
    out.push('}');
    return all_ok;
}
