// Application Layer: Unified 6-OS Device & VM Fleet Service.
// Coordinates Windows 11, macOS (VZ), Linux, openKylin, Android (K-Native/GKI), and iOS (K-Native/simctl)
// under one consistent session registry with SMT-verified authority separation, Take Over locks,
// global memory admission, LRU Snapshot Park, and zero-copy FrameRingShm streams.

namespace fleet_service;

import std;
import os;
import json;
import kboot_ddd;
import src.domain.fleet.unified_device;
import src.domain.fleet.frame_ring;
import src.domain.fleet.fleet_budget;
import src.infrastructure.hypervisor.vz_darwin;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.frame_ring.shm_ring;

const MAX_FLEET_DEVICES: i64 = 16;

struct FleetState {
    host_os: i32 = unified_device::OS_MACOS,
    host_ram_mib: i64 = 32768,
    next_session: i64 = 1,
    sessions: unified_device::DeviceSession[>..] = [],
}

fn detect_host_os() -> i32 {
    var hos: u8[>..] = [];
    let _ = host_os(hos);
    if hos[..] == "macos" || hos[..] == "darwin" { return unified_device::OS_MACOS; }
    if hos[..] == "windows" { return unified_device::OS_WINDOWS; }
    if file_exists("/etc/kylin-release") || file_exists("/etc/openkylin-release") {
        return unified_device::OS_OPENKYLIN;
    }
    return unified_device::OS_LINUX;
}

fn default_engine_for(host_os: i32, guest_os: i32) -> i32 {
    if guest_os == unified_device::OS_MACOS { return unified_device::ENGINE_VZ_DARWIN; }
    if guest_os == unified_device::OS_IOS {
        return if host_os == unified_device::OS_MACOS { unified_device::ENGINE_SIMCTL } else { unified_device::ENGINE_K_NATIVE };
    }
    if guest_os == unified_device::OS_ANDROID { return unified_device::ENGINE_K_NATIVE; }
    if host_os == unified_device::OS_MACOS { return unified_device::ENGINE_HVF; }
    if host_os == unified_device::OS_WINDOWS { return unified_device::ENGINE_WHPX; }
    return unified_device::ENGINE_KVM;
}

fn init_fleet(fs: FleetState&, host_ram_mib: i64) {
    fs.host_os = detect_host_os();
    fs.host_ram_mib = if host_ram_mib >= 4096 && host_ram_mib <= 524288 { host_ram_mib } else { 32768 };
    fs.next_session = 1;
    fs.sessions.clear();
}

fn find_session(fs: const FleetState&, id: const u8[:]) -> i64 {
    for i in fs.sessions.len {
        if fs.sessions[i].id[..] == id { return i; }
    }
    return -1;
}

fn active_guest_ram_mib(fs: const FleetState&) -> i64 {
    var sum: i64 = 0;
    for i in fs.sessions.len {
        let st = fs.sessions[i].state;
        if st == unified_device::STATE_BOOTING || st == unified_device::STATE_LIVE {
            sum += fs.sessions[i].ram_mib as i64;
        }
    }
    return sum;
}

fn active_vm_count(fs: const FleetState&) -> i32 {
    var cnt: i32 = 0;
    for i in fs.sessions.len {
        let st = fs.sessions[i].state;
        if st == unified_device::STATE_BOOTING || st == unified_device::STATE_LIVE {
            cnt += 1;
        }
    }
    return cnt;
}

// Register & admit a new 6-OS device/VM session under global RAM & host-compatibility guardrails.
fn start_session(fs: FleetState&, id: const u8[:], os_family: i32, ram_mib: i32,
                 owned: bool, host_used_mib: i64, swap_pct: i32,
                 session_out: i64&, err_out: u8[>..]&) -> bool {
    err_out.clear();
    session_out = 0;
    if !unified_device::is_valid_os(os_family) {
        err_out.append("unsupported os_family");
        return false;
    }
    let eng = default_engine_for(fs.host_os, os_family);
    if !unified_device::can_run_on_host(fs.host_os, os_family, eng) {
        err_out.append("guest OS/engine unsupported on this host platform");
        return false;
    }
    let req_ram: i64 = if ram_mib >= 256 && ram_mib <= 65536 { ram_mib as i64 } else { 1024 };
    let reserve = fleet_budget::host_reserve_mib(fs.host_ram_mib);
    let act_ram = active_guest_ram_mib(fs);
    let act_vms = active_vm_count(fs);
    let safe_used = if host_used_mib >= 0 && host_used_mib <= 524288 { host_used_mib } else { 4096 };
    let safe_swap = if swap_pct >= 0 && swap_pct <= 100 { swap_pct } else { 0 };
    if !fleet_budget::can_admit_workload(fs.host_ram_mib, reserve, safe_used, act_ram, req_ram, act_vms, 8, safe_swap) {
        err_out.append("host memory/swap admission budget exceeded (park an idle VM first)");
        return false;
    }
    let sid = unified_device::next_session_id(fs.next_session - 1);
    if sid <= 0 {
        err_out.append("session id space exhausted");
        return false;
    }
    fs.next_session = sid + 1;

    var ds = unified_device::DeviceSession {
        id: kboot_ddd::clip(id, 48),
        os_family: os_family,
        engine: eng,
        state: unified_device::STATE_LIVE,
        session_id: sid,
        owned: owned,
        held_by_human: false,
        ram_mib: req_ram as i32,
        ..
    };
    let ring_p = str("/tmp/kact-fr-", id, "-", sid, ".shm");
    ds.frame_ring_key = kboot_ddd::clip(ring_p[..], 128);

    let existing = find_session(fs, id);
    if existing >= 0 {
        fs.sessions[existing] = ds;
    } else if fs.sessions.len < MAX_FLEET_DEVICES {
        fs.sessions.push(ds);
    } else {
        err_out.append("fleet device limit reached");
        return false;
    }
    session_out = sid;
    return true;
}

// Human-only Take Over / Hand Back authority check.
fn set_human_takeover(fs: FleetState&, id: const u8[:], is_agent: bool,
                      expected_session: i64, take_over: bool, err_out: u8[>..]&) -> bool {
    err_out.clear();
    let idx = find_session(fs, id);
    if idx < 0 { err_out.append("session_not_found"); return false; }
    let code = unified_device::authorize_device_op(
        is_agent, true, true, fs.sessions[idx].held_by_human,
        expected_session, fs.sessions[idx].session_id,
    );
    if code == unified_device::AUTH_ERR_FORBIDDEN_AGENT { err_out.append("forbidden_agent_takeover"); return false; }
    if code == unified_device::AUTH_ERR_STALE_SESSION { err_out.append("stale_session"); return false; }
    fs.sessions[idx].held_by_human = take_over;
    return true;
}

// Guard every device read/write op through the unified SMT-proved authorization contract.
fn check_op_authorized(fs: const FleetState&, id: const u8[:], is_agent: bool,
                       is_write: bool, expected_session: i64, err_out: u8[>..]&) -> bool {
    err_out.clear();
    let idx = find_session(fs, id);
    if idx < 0 { err_out.append("session_not_found"); return false; }
    let code = unified_device::authorize_device_op(
        is_agent, is_write, false, fs.sessions[idx].held_by_human,
        expected_session, fs.sessions[idx].session_id,
    );
    if code == unified_device::AUTH_ERR_STALE_SESSION { err_out.append("stale_session"); return false; }
    if code == unified_device::AUTH_ERR_MANUAL_CONTROL { err_out.append("manual_control"); return false; }
    if code != unified_device::AUTH_ALLOW { err_out.append("unauthorized"); return false; }
    return true;
}

// Serialize full 6-OS capability & live fleet JSON for KStudio sidebar / CLI / MCP.
fn format_fleet_json(fs: const FleetState&, out: u8[>..]&) {
    out.clear();
    var vz = vz_darwin::VzCapabilities { .. };
    let has_vz = vz_darwin::probe_capabilities(vz);
    out.append("{\"ok\":true,\"hostOs\":");
    json::format_string(out, unified_device::os_name(fs.host_os));
    out.append(",\"hostRamMib\":"); json::format_int(out, fs.host_ram_mib);
    out.append(",\"activeRamMib\":"); json::format_int(out, active_guest_ram_mib(fs));
    out.append(",\"appleVzReady\":"); json::format_bool(out, has_vz);
    out.append(",\"supportedGuests\":[\"windows\",\"macos\",\"linux\",\"openkylin\",\"android\",\"ios\"]");
    out.append(",\"sessions\":[");
    for i in fs.sessions.len {
        if i > 0 { out.push(','); }
        let s = fs.sessions[i];
        out.append("{\"id\":"); json::format_string(out, s.id[..]);
        out.append(",\"os\":"); json::format_string(out, unified_device::os_name(s.os_family));
        out.append(",\"session\":"); json::format_int(out, s.session_id);
        out.append(",\"state\":"); json::format_int(out, s.state as i64);
        out.append(",\"owned\":"); json::format_bool(out, s.owned);
        out.append(",\"heldByHuman\":"); json::format_bool(out, s.held_by_human);
        out.append(",\"ramMib\":"); json::format_int(out, s.ram_mib as i64);
        out.append(",\"frameRing\":"); json::format_string(out, s.frame_ring_key[..]);
        out.push('}');
    }
    out.append("]}");
}
