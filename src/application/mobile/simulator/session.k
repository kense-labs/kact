// A device thread owns its mutable runtime. Only bounded job queues, counters
// and immutable identifiers cross thread boundaries.
namespace simulator_session;

import std;
import os;
import json;
import channel;
import sync;
import src.domain.mobile.simulator.policy;
import src.domain.mobile.simulator.protocol;
import src.infrastructure.mobile.simulator.catalog;
import src.infrastructure.mobile.simulator.tools;

struct Options {
    tools: simulator_tools::Tools = simulator_tools::Tools { .. },
    project: u8[..1024] = "",
    executable: u8[..1024] = "",
    build_lock: sync::Mutex = sync::Mutex { .. },
}

struct Call {
    action: simulator_protocol::Action = simulator_protocol::Action { .. },
    agent: bool = false,
    epoch: i64 = 0,
    reply: channel::ByteChannel = channel::ByteChannel { id: 0 },
}

struct Activity {
    time_ms: i64 = 0, session: i64 = 0,
    target: u8[..48] = "", operation: u8[..31] = "",
    agent: bool = false, ok: bool = false,
}

struct Bus {
    requests: channel::Channel<Call> = channel::Channel<Call> { id: 0 },
    events: channel::Channel<Activity> = channel::Channel<Activity> { id: 0 },
}

struct Session {
    target: u8[..48] = "",
    number: i64 = 0,
    device: simulator_protocol::Device = simulator_protocol::Device { .. },
    serial: u8[..127] = "",
    has_input: bool = false,
    jobs: channel::Channel<Call> = channel::Channel<Call> { id: 0 },
    state: sync::AtomicI64 = sync::AtomicI64 { .. },
    size: sync::AtomicI64 = sync::AtomicI64 { .. },
    hold_until: sync::AtomicI64 = sync::AtomicI64 { .. },
    epoch: sync::AtomicI64 = sync::AtomicI64 { .. },
    revision: sync::AtomicI64 = sync::AtomicI64 { .. },
    worker: i64 = -1,
}

fn now_ms() -> i64 { return clock_ns() / 1000000; }

fn open_bus() -> Bus {
    return Bus { requests: channel::open<Call>(128, 16384), events: channel::open<Activity>(256, 2048) };
}

fn release_bus(bus: Bus) {
    channel::close(bus.events); channel::release(bus.events); channel::release(bus.requests);
}

fn initialize(s: Session&) {
    s.jobs = channel::open<Call>(16, 16384);
    s.state = sync::atomic_i64_new(simulator_policy::BOOTING);
    s.size = sync::atomic_i64_new(0);
    s.hold_until = sync::atomic_i64_new(0);
    s.epoch = sync::atomic_i64_new(0);
    s.revision = sync::atomic_i64_new(1);
}

fn dispose(s: Session&) {
    channel::close(s.jobs);
    if s.worker >= 0 { let _ = thread_wait(s.worker); }
    channel::release(s.jobs);
    sync::atomic_i64_free(s.state); sync::atomic_i64_free(s.size);
    sync::atomic_i64_free(s.hold_until); sync::atomic_i64_free(s.epoch);
    sync::atomic_i64_free(s.revision);
}

fn transition(s: const Session&, next: i64) {
    let current = sync::atomic_i64_load(s.state);
    assert(simulator_policy::may_transition(current, next));
    sync::atomic_i64_store(s.state, next);
}

fn describe(s: const Session&, out: u8[>..]&) {
    let state = sync::atomic_i64_load(s.state);
    let size = sync::atomic_i64_load(s.size);
    let hold = sync::atomic_i64_load(s.hold_until) - now_ms();
    out.append("{\"ok\":true,\"target\":"); json::format_string(out, s.target[..]);
    out.append(",\"session\":"); json::format_int(out, s.number);
    out.append(",\"device\":"); simulator_catalog::describe(s.device, out);
    out.append(",\"serial\":"); json::format_string(out, s.serial[..]);
    out.append(",\"state\":");
    json::format_string(out, if state == simulator_policy::LIVE { "running" } else if state == simulator_policy::BOOTING { "starting" }
                             else if state == simulator_policy::STOPPING { "stopping" } else { "stopped" });
    out.append(",\"owned\":"); json::format_bool(out, !s.device.booted);
    out.append(",\"input\":"); json::format_bool(out, s.has_input && size > 0);
    out.append(",\"width\":"); json::format_int(out, size / 65536);
    out.append(",\"height\":"); json::format_int(out, size % 65536);
    out.append(",\"revision\":"); json::format_int(out, sync::atomic_i64_load(s.revision));
    out.append(",\"held\":"); json::format_bool(out, hold > 0);
    out.append(",\"holdRemainingMs\":"); json::format_int(out, max(0, hold));
    out.push('}');
}

fn permitted(s: const Session&, call: const Call&) -> bool {
    let held = simulator_policy::is_held(now_ms(), sync::atomic_i64_load(s.hold_until));
    let changed = call.epoch != sync::atomic_i64_load(s.epoch);
    return simulator_policy::accepts_call(sync::atomic_i64_load(s.state), call.action.session, s.number,
            call.agent, simulator_protocol::writes_device(call.action.name[..]), held, changed);
}

fn respond(bus: Bus, call: const Call&, data: const u8[:], ok: bool) {
    let name = call.action.name[..];
    if name != "preview" && name != "sessions" && name != "activity" && name != "devices" {
        // Never persist arguments, typed text, links, screen content or paths.
        let event = Activity { time_ms: time_ns() / 1000000, session: call.action.session,
                               target: call.action.target, operation: call.action.name, agent: call.agent, ok: ok };
        let _ = channel::try_send(bus.events, event);
    }
    if channel::try_send(call.reply, data) != 1 { channel::close(call.reply); }
}

fn reject(bus: Bus, call: const Call&, code: const u8[:], detail: const u8[:] = "") {
    var out: u8[>..] = [];
    let _ = simulator_protocol::error(out, code, detail);
    respond(bus, call, out[..], false);
}

fn submit(bus: Bus, action: const simulator_protocol::Action&, agent: bool) -> channel::ByteChannel {
    let reply = channel::open_bytes(1, simulator_protocol::MAX_IMAGE);
    let call = Call { action: action, reply: reply, agent: agent, .. };
    if channel::try_send(bus.requests, call) != 1 { reject(bus, call, "studio_busy"); }
    return reply;
}

fn collect(reply: channel::ByteChannel, out: u8[>..]&) -> bool {
    defer channel::release(reply);
    let payload, received = channel::recv_async(reply).join();
    out.append(payload[..]);
    if !received { return simulator_protocol::error(out, "device_worker_closed"); }
    return out.len > 0 && (out[0] != '{' || starts_with(out[..], "{\"ok\":true"));
}

fn invoke(bus: Bus, action: const simulator_protocol::Action&, agent: bool, out: u8[>..]&) -> bool {
    let reply = submit(bus, action, agent);
    return collect(reply, out);
}
