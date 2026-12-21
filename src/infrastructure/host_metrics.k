// Infrastructure Layer: Real Host Hardware, Memory Pressure, Disk & QEMU Process Telemetry.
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
    swap_used_mb: i64 = 0,
    sys_disk_free_gb: i64 = 0,
    data_disk_free_gb: i64 = 0,
    active_qemu_procs: i32 = 0,
    active_qemu_rss_mb: i64 = 0,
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

    // 1. CPU & RAM via sysctl (macOS)
    var s_args: u8[>..] = [];
    k3s_admin::push_arg(s_args, "-n");
    k3s_admin::push_arg(s_args, "hw.ncpu");
    k3s_admin::push_arg(s_args, "hw.memsize");
    k3s_admin::push_arg(s_args, "vm.swapusage");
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
                }
                line_i += 1;
            }
            pos = end + 1;
        }
    }

    // 2. Active + Wired + Compressed pages via vm_stat
    var v_args: u8[>..] = [];
    sout.clear(); serr.clear();
    if k3s_admin::run_bin("/usr/bin/vm_stat", v_args[..], "", sout, serr, 3000) == 0 {
        let page_sz = parse_first_i64(sout[..]);
        let eff_ps = if page_sz >= 4096 && page_sz <= 65536 { page_sz } else { 16384 };
        let active = parse_vm_stat_pages(sout[..], "Pages active:");
        let wired = parse_vm_stat_pages(sout[..], "Pages wired down:");
        let comp = parse_vm_stat_pages(sout[..], "Pages occupied by compressor:");
        let used_bytes = (active + wired + comp) * eff_ps;
        if used_bytes > 0 {
            out.used_ram_mb = used_bytes / (1024 * 1024);
        }
    }

    // 3. Disk free GB
    out.sys_disk_free_gb = sample_df_free_gb("/");
    out.data_disk_free_gb = if data_dir.len > 0 && stat_kind(data_dir, true) == 2 {
        sample_df_free_gb(data_dir)
    } else {
        out.sys_disk_free_gb
    };

    // 4. Live QEMU processes & RSS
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
            if find(ln, "qemu-system-") >= 0 {
                out.active_qemu_procs += 1;
                out.active_qemu_rss_mb += parse_first_i64(ln) / 1024;
            }
            pos = end + 1;
        }
    }
}

fn to_budget_snapshot(t: const HostTelemetry&, active_vms: i32, active_guest_ram_mb: i64,
                      active_native: i32) -> resource_budget_ctx::HostSnapshot {
    return resource_budget_ctx::HostSnapshot {
        total_ram_mb: t.total_ram_mb,
        used_ram_mb: t.used_ram_mb,
        swap_used_mb: t.swap_used_mb,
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
           ",\"swapUsedMb\":", t.swap_used_mb,
           ",\"sysDiskFreeGb\":", t.sys_disk_free_gb,
           ",\"dataDiskFreeGb\":", t.data_disk_free_gb,
           ",\"activeQemuProcs\":", t.active_qemu_procs,
           ",\"activeQemuRssMb\":", t.active_qemu_rss_mb,
           ",\"sampledAtMs\":", t.sampled_at_ms,
           ",\"policy\":{\"reserveHostRamMb\":", pol.reserve_host_ram_mb,
           ",\"maxGuestRamMb\":", pol.max_guest_ram_mb,
           ",\"maxParallelVms\":", pol.max_parallel_vms,
           ",\"swapPauseMb\":", pol.swap_pause_mb,
           ",\"minFreeDiskGb\":", pol.min_free_disk_gb, "}}");
}
