// Infrastructure Layer: Real Host Hardware, Memory Pressure, Disk & Pure-K KVMM/Knix Process Telemetry.
// Powers resource_budget_ctx admission decisions and GET /api/metrics/host.

namespace host_metrics;

import std;
import os;
import json;
import kboot_ddd;
import src.domain.resource_budget_ctx;
import .k3s_admin;

struct HostTelemetry {
    cpu_cores: i32 = 1,
    total_ram_mb: i64 = 32768,
    used_ram_mb: i64 = 7168,
    reclaimable_ram_mb: i64 = 0,
    available_ram_mb: i64 = 0,
    vm_pressure_level: i32 = 1, // macOS kern.memorystatus_vm_pressure_level: 1=normal, 2=warn, 4=critical
    swap_used_mb: i64 = 0,
    sys_disk_free_gb: i64 = 0,
    data_disk_free_gb: i64 = 0,
    active_qemu_procs: i32 = 0,
    active_qemu_rss_mb: i64 = 0,
    active_kvmm_procs: i32 = 0,
    active_kvmm_rss_mb: i64 = 0,
    active_knix_procs: i32 = 0,
    sampled_at_ms: i64 = 0,
}

fn parse_first_i64(s: const u8[:]) -> i64 {
    var i: i64 = 0;
    while i < s.len && (s[i] < '0' || s[i] > '9') { i += 1; }
    if i >= s.len { return 0; }
    var j = i;
    while j < s.len && s[j] >= '0' && s[j] <= '9' { j += 1; }
    let v, ok = parse_int(s[i..j]);
    return if ok { v } else { 0 };
}

// Parse macOS `vm_stat` page count for a line prefix like "Pages active:"
fn parse_vm_stat_pages(txt: const u8[:], label: const u8[:]) -> i64 {
    let idx = find(txt, label);
    if idx < 0 { return 0; }
    let rest = txt[idx + label.len..];
    var nl = find(rest, "\n");
    let line = if nl >= 0 { rest[..nl] } else { rest };
    return parse_first_i64(line);
}

// Parse macOS `sysctl vm.swapusage` "used = 123.45M"
fn parse_swap_used_mb(txt: const u8[:]) -> i64 {
    let idx = find(txt, "used =");
    if idx < 0 { return 0; }
    let rest = trim(txt[idx + 6..]);
    var j: i64 = 0;
    while j < rest.len && rest[j] >= '0' && rest[j] <= '9' { j += 1; }
    if j == 0 { return 0; }
    let v, ok = parse_int(rest[..j]);
    if !ok { return 0; }
    // Check unit M or G
    var k = j;
    while k < rest.len && rest[k] != ' ' && rest[k] != ',' { k += 1; }
    if k > j && (rest[k - 1] == 'G' || rest[k - 1] == 'g') { return v * 1024; }
    return v;
}

fn sample_df_free_gb(path: const u8[:]) -> i64 {
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "-k");
    k3s_admin::push_arg(args, if path.len > 0 { path } else { "/" });
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if k3s_admin::run_bin("/bin/df", args[..], "", sout, serr, 3000) != 0 { return 0; }
    // Second line, 4th column is available 1K-blocks
    let nl = find(sout[..], "\n");
    if nl < 0 || nl + 1 >= sout.len { return 0; }
    let ln = trim(sout[nl + 1..]);
    var col: i32 = 0;
    var pos: i64 = 0;
    while pos < ln.len {
        while pos < ln.len && (ln[pos] == ' ' || ln[pos] == '\t') { pos += 1; }
        var end = pos;
        while end < ln.len && ln[end] != ' ' && ln[end] != '\t' && ln[end] != '\n' { end += 1; }
        if end > pos {
            col += 1;
            if col == 4 {
                let kb, ok = parse_int(ln[pos..end]);
                return if ok { kb / (1024 * 1024) } else { 0 };
            }
        }
        pos = end;
    }
    return 0;
}

fn sample_host(data_dir: const u8[:], out: HostTelemetry&) {
    out = HostTelemetry { sampled_at_ms: kboot_ddd::now_ms(), .. };

    // 1. CPU, RAM, swap & memory pressure via sysctl (macOS)
    var s_args: u8[>..] = [];
    k3s_admin::push_arg(s_args, "-n");
    k3s_admin::push_arg(s_args, "hw.ncpu");
    k3s_admin::push_arg(s_args, "hw.memsize");
    k3s_admin::push_arg(s_args, "vm.swapusage");
    k3s_admin::push_arg(s_args, "kern.memorystatus_vm_pressure_level");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if k3s_admin::run_bin("/usr/sbin/sysctl", s_args[..], "", sout, serr, 3000) == 0 {
        var pos: i64 = 0;
        var line_i: i32 = 0;
        while pos < sout.len {
            var end = pos;
            while end < sout.len && sout[end] != '\n' { end += 1; }
            let ln = trim(sout[pos..end]);
            if ln.len > 0 {
                if line_i == 0 {
                    let c, ok = parse_int(ln);
                    if ok && c > 0 { out.cpu_cores = c as! i32; }
                } else if line_i == 1 {
                    let mem_b, ok = parse_int(ln);
                    if ok && mem_b > 0 { out.total_ram_mb = mem_b / (1024 * 1024); }
                } else if line_i == 2 {
                    out.swap_used_mb = parse_swap_used_mb(ln);
                } else if line_i == 3 {
                    let pl, ok = parse_int(ln);
                    if ok && pl >= 1 { out.vm_pressure_level = pl as! i32; }
                }
                line_i += 1;
            }
            pos = end + 1;
        }
    }

    // 2. Pressure-aware macOS memory accounting via vm_stat (excludes reclaimable file/inactive/purgeable cache)
    var v_args: u8[>..] = [];
    sout.clear(); serr.clear();
    if k3s_admin::run_bin("/usr/bin/vm_stat", v_args[..], "", sout, serr, 3000) == 0 {
        let page_sz = parse_first_i64(sout[..]);
        let eff_ps = if page_sz >= 4096 && page_sz <= 65536 { page_sz } else { 16384 };
        let free_p = parse_vm_stat_pages(sout[..], "Pages free:");
        let spec_p = parse_vm_stat_pages(sout[..], "Pages speculative:");
        let active = parse_vm_stat_pages(sout[..], "Pages active:");
        let inactive = parse_vm_stat_pages(sout[..], "Pages inactive:");
        let wired = parse_vm_stat_pages(sout[..], "Pages wired down:");
        let purgeable = parse_vm_stat_pages(sout[..], "Pages purgeable:");
        let file_backed = parse_vm_stat_pages(sout[..], "File-backed pages:");
        let comp = parse_vm_stat_pages(sout[..], "Pages occupied by compressor:");

        let cache_p = if file_backed > inactive { file_backed } else { inactive };
        let reclaim_mb = ((free_p + spec_p + purgeable + cache_p) * eff_ps) / (1024 * 1024);
        out.reclaimable_ram_mb = if reclaim_mb > out.total_ram_mb { out.total_ram_mb } else if reclaim_mb < 0 { 0 } else { reclaim_mb };

        // Under NORMAL pressure (level 1), macOS reclaims purgeable/inactive/compressed cache on demand;
        // under WARN (2) or CRITICAL (4), tighten effective hard usage toward active+wired+compressor.
        let active_hard = if active > purgeable { active - purgeable } else { 0 };
        let comp_eff = if out.vm_pressure_level <= 1 {
            comp / 4
        } else if out.vm_pressure_level == 2 {
            (comp * 3) / 4
        } else {
            comp
        };
        let used_pages = if out.vm_pressure_level >= 4 { active + wired + comp } else { active_hard + wired + comp_eff };
        let used_mb = (used_pages * eff_ps) / (1024 * 1024);
        if used_mb > 0 {
            out.used_ram_mb = if used_mb > out.total_ram_mb { out.total_ram_mb } else { used_mb };
        }
    } else if file_exists("/proc/meminfo") {
        var mi: u8[>..] = [];
        if read_file("/proc/meminfo", mi) {
            let mt_kb = parse_vm_stat_pages(mi[..], "MemTotal:");
            let ma_kb = parse_vm_stat_pages(mi[..], "MemAvailable:");
            if mt_kb > 0 {
                out.total_ram_mb = mt_kb / 1024;
                if ma_kb > 0 && ma_kb <= mt_kb {
                    out.reclaimable_ram_mb = ma_kb / 1024;
                    out.used_ram_mb = (mt_kb - ma_kb) / 1024;
                }
            }
        }
    }
    out.available_ram_mb = if out.total_ram_mb > out.used_ram_mb { out.total_ram_mb - out.used_ram_mb } else { 0 };

    // 3. Disk free GB
    out.sys_disk_free_gb = sample_df_free_gb("/");
    out.data_disk_free_gb = if data_dir.len > 0 && stat_kind(data_dir, true) == 2 {
        sample_df_free_gb(data_dir)
    } else {
        out.sys_disk_free_gb
    };

    // 4. Live Pure-K KVMM & Knix processes & RSS (Zero QEMU)
    var p_args: u8[>..] = [];
    k3s_admin::push_arg(p_args, "-eo");
    k3s_admin::push_arg(p_args, "rss=,comm=");
    sout.clear(); serr.clear();
    if k3s_admin::run_bin("/bin/ps", p_args[..], "", sout, serr, 3000) == 0 {
        var pos: i64 = 0;
        while pos < sout.len {
            var end = pos;
            while end < sout.len && sout[end] != '\n' { end += 1; }
            let ln = trim(sout[pos..end]);
            if ends_with(ln, "/kvmm") || ends_with(ln, " kvmm") || ln == "kvmm" {
                out.active_kvmm_procs += 1;
                out.active_kvmm_rss_mb += parse_first_i64(ln) / 1024;
            } else if ends_with(ln, "/knix") || ends_with(ln, " knix") || ln == "knix" {
                out.active_knix_procs += 1;
            }
            pos = end + 1;
        }
    }
}

fn env_i64(key: const u8[:], min_v: i64, max_v: i64, fallback: i64) -> i64 {
    var ev: u8[>..] = [];
    if env(key, ev) && ev.len > 0 {
        let v, ok = parse_int(trim(ev[..]));
        if ok && v >= min_v && v <= max_v { return v; }
    }
    return fallback;
}

// Compute host-RAM-adaptive budget policy with optional environment overrides (works on 8–512 GiB hosts).
fn resolve_host_policy(t: const HostTelemetry&, out: resource_budget_ctx::HostBudgetPolicy&) {
    out = resource_budget_ctx::policy_for_host(t.total_ram_mb, t.cpu_cores);
    out.reserve_host_ram_mb = env_i64("KACT_RESERVE_RAM_MB", 1024, 131072, out.reserve_host_ram_mb);
    out.max_guest_ram_mb = env_i64("KACT_MAX_GUEST_RAM_MB", 1024, 524288, out.max_guest_ram_mb);
    out.max_parallel_vms = env_i64("KACT_MAX_PARALLEL_VMS", 1, 32, out.max_parallel_vms) as! i32;
    out.swap_pause_mb = env_i64("KACT_SWAP_PAUSE_MB", 1024, 65536, out.swap_pause_mb);
    out.min_free_disk_gb = env_i64("KACT_MIN_FREE_DISK_GB", 5, 1024, out.min_free_disk_gb);
}

fn to_budget_snapshot(t: const HostTelemetry&, active_vms: i32, active_guest_ram_mb: i64,
                      active_native: i32) -> resource_budget_ctx::HostSnapshot {
    // Historical cold swap files can remain allocated lazily after a burst of compilation.
    // Scale the headroom threshold proportionally to host RAM (4 GiB on 16 GiB Macs, 8 GiB on 32+ GiB)
    // so stale swap alone never starves a 16 GiB laptop that has healthy free/reclaimable RAM.
    let cold_swap_floor: i64 = if t.total_ram_mb <= 16384 { 4096 } else if t.total_ram_mb <= 24576 { 6144 } else { 8192 };
    let eff_swap_mb = if t.available_ram_mb >= cold_swap_floor && t.vm_pressure_level <= 1 {
        0
    } else if t.vm_pressure_level <= 1 {
        t.swap_used_mb / 2
    } else {
        t.swap_used_mb
    };
    return resource_budget_ctx::HostSnapshot {
        total_ram_mb: t.total_ram_mb,
        used_ram_mb: t.used_ram_mb,
        swap_used_mb: eff_swap_mb,
        free_disk_gb: t.data_disk_free_gb,
        active_vms: active_vms,
        active_guest_ram_mb: active_guest_ram_mb,
        active_native_jobs: active_native,
    };
}

fn format_telemetry_json(t: const HostTelemetry&, pol: const resource_budget_ctx::HostBudgetPolicy&, out: u8[>..]&) {
    out.clear();
    format(out, "{\"ok\":true,\"cpuCores\":", t.cpu_cores,
           ",\"totalRamMb\":", t.total_ram_mb,
           ",\"usedRamMb\":", t.used_ram_mb,
           ",\"reclaimableRamMb\":", t.reclaimable_ram_mb,
           ",\"availableRamMb\":", t.available_ram_mb,
           ",\"vmPressureLevel\":", t.vm_pressure_level,
           ",\"swapUsedMb\":", t.swap_used_mb,
           ",\"sysDiskFreeGb\":", t.sys_disk_free_gb,
           ",\"dataDiskFreeGb\":", t.data_disk_free_gb,
           ",\"activeQemuProcs\":", t.active_qemu_procs,
           ",\"activeQemuRssMb\":", t.active_qemu_rss_mb,
           ",\"activeKvmmProcs\":", t.active_kvmm_procs,
           ",\"activeKvmmRssMb\":", t.active_kvmm_rss_mb,
           ",\"activeKnixProcs\":", t.active_knix_procs,
           ",\"activeVmProcs\":", t.active_kvmm_procs + t.active_qemu_procs,
           ",\"activeVmRssMb\":", t.active_kvmm_rss_mb + t.active_qemu_rss_mb,
           ",\"sampledAtMs\":", t.sampled_at_ms,
           ",\"policy\":{\"reserveHostRamMb\":", pol.reserve_host_ram_mb,
           ",\"maxGuestRamMb\":", pol.max_guest_ram_mb,
           ",\"maxParallelVms\":", pol.max_parallel_vms,
           ",\"swapPauseMb\":", pol.swap_pause_mb,
           ",\"minFreeDiskGb\":", pol.min_free_disk_gb, "}}");
}

fn format_budget_rejection_json(pol: const resource_budget_ctx::HostBudgetPolicy&, t: const HostTelemetry&,
                                active_guest_ram_mb: i64, requested_ram_mb: i64,
                                verdict: const resource_budget_ctx::AdmissionVerdict&, out: u8[>..]&) {
    let eff_total = if t.total_ram_mb > 0 && t.total_ram_mb < pol.total_ram_mb { t.total_ram_mb } else { pol.total_ram_mb };
    let headroom = eff_total - t.used_ram_mb - pol.reserve_host_ram_mb;
    let max_allow = if headroom > 0 { headroom } else { 0 };
    out.append("{\"ok\":false,\"error\":\"resource budget rejected VM start\",\"reason\":");
    json::format_string(out, verdict.reason_code[..]);
    format(out, ",\"budget\":{\"totalRamMb\":", eff_total,
           ",\"usedRamMb\":", t.used_ram_mb,
           ",\"reclaimableRamMb\":", t.reclaimable_ram_mb,
           ",\"availableRamMb\":", t.available_ram_mb,
           ",\"reserveRamMb\":", pol.reserve_host_ram_mb,
           ",\"requestedRamMb\":", requested_ram_mb,
           ",\"maxAdmissibleRamMb\":", max_allow,
           ",\"projectedRamMb\":", verdict.projected_ram_mb,
           ",\"activeGuestRamMb\":", active_guest_ram_mb,
           ",\"maxGuestRamMb\":", pol.max_guest_ram_mb,
           ",\"swapUsedMb\":", t.swap_used_mb,
           ",\"swapPauseMb\":", pol.swap_pause_mb,
           ",\"vmPressureLevel\":", t.vm_pressure_level,
           ",\"freeDiskGb\":", t.data_disk_free_gb,
           "},\"hint\":\"retry with `kact vm start <name> --ram auto` or `--ram ",
           if max_allow >= 1024 { max_allow } else { 1024 },
           "` (or run lightweight tasks via Zero-HV `knix` / set KACT_RESERVE_RAM_MB)\"}");
}
