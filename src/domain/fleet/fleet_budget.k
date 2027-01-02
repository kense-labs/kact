// Domain Layer (ZERO I/O): Global 6-OS Fleet Memory Admission & LRU Snapshot Park Policy.
// Coordinates RAM headroom across all 6 guest OSes + local builds on 8–512 GiB hosts
// to guarantee 0 OOM and protect active builds and human Take Over sessions from eviction.

namespace fleet_budget;

import std;

const MIN_HOST_RESERVE_MIB: i64 = 2048;
const MAX_HOST_RAM_MIB: i64 = 524288;
const SWAP_PRESSURE_LIMIT_PCT: i32 = 85;
const MAX_CONCURRENT_VMS: i32 = 12;

fn host_reserve_mib(total_ram_mib: i64) -> i64
    requires valid_host: total_ram_mib >= 4096 && total_ram_mib <= 524288
    ensures min_reserve: result >= 2048
    ensures leaves_half: result <= total_ram_mib / 2
{
    let quarter = total_ram_mib / 4;
    if quarter < MIN_HOST_RESERVE_MIB { return MIN_HOST_RESERVE_MIB; }
    if quarter > 8192 { return 8192; }
    return quarter;
}

// Effective additional RSS charged for a guest, crediting verified CoW shared pages.
fn effective_guest_ram_mib(requested_mib: i64, cow_shared_mib: i64) -> i64
    requires valid_req: requested_mib >= 256 && requested_mib <= 65536
    requires valid_cow: cow_shared_mib >= 0 && cow_shared_mib <= 65536
    ensures floor_256: result >= 256
    ensures never_exceeds_req: result <= requested_mib
{
    let max_credit = (requested_mib - 256) / 2;
    let credit = if cow_shared_mib > max_credit { max_credit } else { cow_shared_mib };
    return requested_mib - credit;
}

// Fail-closed workload admission across 6-OS fleet + local compiler waves.
fn can_admit_workload(total_ram_mib: i64, reserve_mib: i64, host_used_mib: i64, active_guest_mib: i64,
                      req_mib: i64, active_vms: i32, max_vms: i32, swap_pressure_pct: i32) -> bool
    requires valid_host: total_ram_mib >= 4096 && total_ram_mib <= 524288
    requires valid_reserve: reserve_mib >= 2048 && reserve_mib <= total_ram_mib / 2
    requires valid_used: host_used_mib >= 0 && host_used_mib <= 524288
    requires valid_active: active_guest_mib >= 0 && active_guest_mib <= 524288
    requires valid_req: req_mib >= 256 && req_mib <= 65536
    requires valid_vms: active_vms >= 0 && active_vms <= 32 && max_vms >= 1 && max_vms <= 12
    requires valid_swap: swap_pressure_pct >= 0 && swap_pressure_pct <= 100
    ensures swap_blocks: swap_pressure_pct < 85 || !result
    ensures count_cap: active_vms < max_vms || !result
    ensures preserves_host_reserve: !result || (host_used_mib + req_mib + reserve_mib <= total_ram_mib)
    ensures respects_guest_cap: !result || (active_guest_mib + req_mib <= total_ram_mib - reserve_mib)
{
    if swap_pressure_pct >= SWAP_PRESSURE_LIMIT_PCT { return false; }
    if active_vms >= max_vms { return false; }
    let max_guest = total_ram_mib - reserve_mib;
    if host_used_mib + req_mib + reserve_mib > total_ram_mib { return false; }
    if active_guest_mib + req_mib > max_guest { return false; }
    return true;
}

// LRU Snapshot-to-Disk Park decision: reclaims RAM only from idle background VMs;
// strictly forbids evicting any VM with an active build or human Take Over lock.
fn should_park_lru_vm(available_mib: i64, needed_mib: i64, lru_idle_ms: i64, min_idle_ms: i64,
                      lru_has_active_build: bool, lru_held_by_human: bool) -> bool
    requires valid_mem: available_mib >= 0 && available_mib <= 524288 && needed_mib >= 256 && needed_mib <= 65536
    requires valid_time: lru_idle_ms >= 0 && min_idle_ms >= 0
    ensures never_park_human_takeover: !lru_held_by_human || !result
    ensures never_park_active_build: !lru_has_active_build || !result
    ensures never_park_when_headroom_ok: available_mib < needed_mib || !result
    ensures respects_idle_threshold: lru_idle_ms >= min_idle_ms || !result
{
    if lru_held_by_human || lru_has_active_build { return false; }
    if available_mib >= needed_mib { return false; }
    if lru_idle_ms < min_idle_ms { return false; }
    return true;
}
