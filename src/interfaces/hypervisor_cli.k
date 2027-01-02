// Interfaces Layer: Native Pure-K Hypervisor CLI Subcommands (`kact vm boot|run|restore|doctor|img|_worker`).
// Absorbs all former standalone `kvmm` CLI operations directly into `kact` with zero separate binary.

namespace hypervisor_cli;

import std;
import os;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.arm64_boot;
import src.infrastructure.hypervisor.disk_image;
import src.application.hypervisor.vm_lifecycle;

const HYPERVISOR_VERSION: const u8[:] = "0.4.0";

fn parse_u64_str(s: const u8[:]) -> u64, bool {
    if s.len == 0 { return 0, false; }
    var v: u64 = 0;
    for i in s.len {
        let c = s[i];
        if c < '0' || c > '9' { return 0, false; }
        v = v * 10 + ((c - '0') as u64);
    }
    return v, true;
}

fn clip35(s: const u8[:]) -> u8[..35] {
    var out: u8[..35] = "";
    let n = min(s.len, 35);
    for i in n { out.push(s[i]); }
    return out;
}

fn clip255(s: const u8[:]) -> u8[..255] {
    var out: u8[..255] = "";
    let n = min(s.len, 255);
    for i in n { out.push(s[i]); }
    return out;
}

fn clip127(s: const u8[:]) -> u8[..127] {
    var out: u8[..127] = "";
    let n = min(s.len, 127);
    for i in n { out.push(s[i]); }
    return out;
}

fn clip511(s: const u8[:]) -> u8[..511] {
    var out: u8[..511] = "";
    let n = min(s.len, 511);
    for i in n { out.push(s[i]); }
    return out;
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let c = s[i];
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c >= 32 && c < 127 { out.push(c); }
    }
}

fn parse_share_spec(spec: const u8[:], tag_out: u8[..35]&, dir_out: u8[..255]&) -> bool {
    var col: i64 = -1;
    for i in spec.len { if spec[i] == ':' { col = i; break; } }
    if col <= 0 || col + 1 >= spec.len { return false; }
    tag_out = clip35(spec[..col]);
    dir_out = clip255(spec[(col + 1)..]);
    return true;
}

fn emit_report_json(rep: const vm_lifecycle::VmRunReport&, out: u8[>..]&) {
    out.clear();
    out.append("{\"ok\":"); out.append(if rep.ok { "true" } else { "false" });
    out.append(",\"exit_reason\":\""); jesc(out, rep.exit_reason[..]);
    out.append("\",\"vcpus_online\":"); out.append(str(rep.vcpus_online)[..]);
    out.append(",\"exits_total\":"); out.append(str(rep.exits_total)[..]);
    out.append(",\"mmio_exits\":"); out.append(str(rep.mmio_exits)[..]);
    out.append(",\"psci_exits\":"); out.append(str(rep.psci_exits)[..]);
    out.append(",\"sysreg_exits\":"); out.append(str(rep.sysreg_exits)[..]);
    out.append(",\"wfi_exits\":"); out.append(str(rep.wfi_exits)[..]);
    out.append(",\"setup_us\":"); out.append(str(rep.setup_us)[..]);
    out.append(",\"run_us\":"); out.append(str(rep.run_us)[..]);
    out.append(",\"uart_bytes\":"); out.append(str(rep.uart_bytes)[..]);
    out.append(",\"kmob_frames\":"); out.append(str(rep.kmob_frames)[..]);
    out.append(",\"gpu_flushes\":"); out.append(str(rep.gpu_flushes)[..]);
    out.append(",\"nvme_cmds\":"); out.append(str(rep.nvme_cmds)[..]);
    out.append(",\"vtpm_cmds\":"); out.append(str(rep.vtpm_cmds)[..]);
    out.append(",\"ramfb_configured\":"); out.append(if rep.ramfb_configured { "true" } else { "false" });
    out.append(",\"tso_active\":"); out.append(if rep.tso_active { "true" } else { "false" });
    out.append(",\"snapshot_saved\":"); out.append(if rep.snapshot_saved { "true" } else { "false" });
    out.append(",\"marker_hit\":"); out.append(if rep.marker_hit { "true" } else { "false" });
    if rep.err_msg.len > 0 {
        out.append(",\"error\":\""); jesc(out, rep.err_msg[..]); out.append("\"");
    }
    out.append("}\n");
}

// Handles sub-arguments starting AFTER `kact vm img ...`, i.e., `args[0] == "create-raw"|...`
fn run_img(args: const u8[:][:]) -> i32 {
    if args.len < 1 {
        write_stderr("usage: kact vm img create-raw|clone-cow|info|import-qcow2|extract-boot|inject-agent ...\n");
        return 1;
    }
    let op = args[0];
    var err: u8[>..] = [];

    if op == "create-raw" && args.len >= 3 {
        let gb, ok = parse_u64_str(args[2]);
        if !ok || !disk_image::create_raw_gb(args[1], gb, err) {
            write_stdout(str("{\"ok\":false,\"error\":\"", err[..], "\"}\n")[..]);
            return 1;
        }
        var out: u8[>..] = [];
        out.append("{\"ok\":true,\"op\":\"create-raw\",\"path\":\""); jesc(out, args[1]);
        out.append("\",\"size_gb\":"); out.append(str(gb)[..]); out.append("}\n");
        write_stdout(out[..]);
        return 0;
    }
    if op == "clone-cow" && args.len >= 3 {
        var backing: u8[..255] = "";
        var i: i64 = 3;
        while i < args.len {
            if args[i] == "--backing" && i + 1 < args.len { backing = clip255(args[i + 1]); i += 2; continue; }
            i += 1;
        }
        var nat = false;
        if !disk_image::clone_cow(args[1], args[2], backing[..], nat, err) {
            write_stdout(str("{\"ok\":false,\"error\":\"", err[..], "\"}\n")[..]);
            return 1;
        }
        var out: u8[>..] = [];
        out.append("{\"ok\":true,\"op\":\"clone-cow\",\"dst\":\""); jesc(out, args[2]);
        out.append("\",\"cow_native\":"); out.append(if nat { "true" } else { "false" }); out.append("}\n");
        write_stdout(out[..]);
        return 0;
    }
    if op == "info" && args.len >= 2 {
        var out: u8[>..] = [];
        let ok = disk_image::info_json(args[1], out);
        write_stdout(out[..]);
        return if ok { 0 } else { 1 };
    }
    if op == "import-qcow2" && args.len >= 3 {
        var sz_gb: u64 = 0;
        var i: i64 = 3;
        while i < args.len {
            if args[i] == "--size-gb" && i + 1 < args.len {
                let v, ok = parse_u64_str(args[i + 1]);
                if ok { sz_gb = v; }
                i += 2;
                continue;
            }
            i += 1;
        }
        var out_sz: u64 = 0;
        if !disk_image::import_qcow2(args[1], args[2], sz_gb, out_sz, err) {
            write_stdout(str("{\"ok\":false,\"error\":\"", err[..], "\"}\n")[..]);
            return 1;
        }
        var out: u8[>..] = [];
        out.append("{\"ok\":true,\"op\":\"import-qcow2\",\"dst\":\""); jesc(out, args[2]);
        out.append("\",\"size_bytes\":"); out.append(str(out_sz)[..]); out.append("}\n");
        write_stdout(out[..]);
        return 0;
    }
    if op == "extract-boot" && args.len >= 3 {
        var kp: u8[>..] = []; var rp: u8[>..] = [];
        if !disk_image::extract_boot_artifacts(args[1], args[2], kp, rp, err) {
            write_stdout(str("{\"ok\":false,\"error\":\"", err[..], "\"}\n")[..]);
            return 1;
        }
        var out: u8[>..] = [];
        out.append("{\"ok\":true,\"op\":\"extract-boot\",\"kernel\":\""); jesc(out, kp[..]);
        out.append("\",\"initrd\":\""); jesc(out, rp[..]); out.append("\"}\n");
        write_stdout(out[..]);
        return 0;
    }
    if op == "inject-agent" && args.len >= 4 {
        if !disk_image::make_agent_initrd_overlay(args[1], args[2], args[3], err) {
            write_stdout(str("{\"ok\":false,\"error\":\"", err[..], "\"}\n")[..]);
            return 1;
        }
        var out: u8[>..] = [];
        out.append("{\"ok\":true,\"op\":\"inject-agent\",\"initrd\":\""); jesc(out, args[3]); out.append("\"}\n");
        write_stdout(out[..]);
        return 0;
    }
    write_stderr("kact vm img: unknown subcommand or missing args\n");
    return 1;
}

// Handles direct hypervisor engine commands:
//   kact vm doctor|hv-version|boot|run|restore|img|_worker ...
// Expects `sub_args` starting at the subcommand (`sub_args[0] == "boot"|"run"|...`).
fn is_direct_hv_subcmd(sub: const u8[:]) -> bool {
    return sub == "doctor" || sub == "hv-version" || sub == "boot" ||
           sub == "run" || sub == "restore" || sub == "img" || sub == "_worker";
}

fn dispatch(sub_args: const u8[:][:]) -> i32 {
    if sub_args.len == 0 { return 1; }
    var sub = sub_args[0];
    var start_idx: i64 = 1;
    // `kact vm _worker run|boot|restore ...` is the isolated per-VM process entry (1-VM-per-process for HVF safety).
    if sub == "_worker" {
        if sub_args.len < 2 {
            write_stderr("kact vm _worker: missing mode (run|boot|restore)\n");
            return 1;
        }
        sub = sub_args[1];
        start_idx = 2;
    }
    if sub == "hv-version" {
        write_stdout(str("kact-hypervisor ", HYPERVISOR_VERSION, "\n")[..]);
        return 0;
    }
    if sub == "doctor" {
        var j: u8[>..] = [];
        let ok = vm_lifecycle::probe_doctor_json(j);
        write_stdout(str(j[..], "\n")[..]);
        return if ok { 0 } else { 1 };
    }
    if sub == "img" {
        return run_img(sub_args[start_idx..]);
    }
    if sub == "boot" || sub == "run" || sub == "restore" {
        var cfg = vm_lifecycle::VmBootConfig {};
        if sub == "run" { cfg.max_ms = 0; cfg.profile = arm64_boot_ctx::PROFILE_LINUX_ARM64; }
        var as_json = false;
        var share_count: i32 = 0;
        var i: i64 = start_idx;
        while i < sub_args.len {
            let a = sub_args[i];
            if a == "--kernel" && i + 1 < sub_args.len { cfg.kernel_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--uefi-code" && i + 1 < sub_args.len { cfg.uefi_code_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--uefi-vars" && i + 1 < sub_args.len { cfg.uefi_vars_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--vtpm" && i + 1 < sub_args.len { cfg.vtpm_state_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--iso" && i + 1 < sub_args.len { cfg.iso_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--tso" { cfg.tso_enabled = true; i += 1; continue; }
            if (a == "--ramdisk" || a == "--initrd") && i + 1 < sub_args.len { cfg.ramdisk_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--disk" && i + 1 < sub_args.len { cfg.disk_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--disk-rw" { cfg.disk_rw = true; i += 1; continue; }
            if a == "--cache-disk" && i + 1 < sub_args.len { cfg.disk1_rw_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--seed-iso" && i + 1 < sub_args.len { cfg.disk2_ro_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--devicetree" && i + 1 < sub_args.len { cfg.devicetree_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if (a == "--cmdline" || a == "--bootargs") && i + 1 < sub_args.len { cfg.bootargs = clip511(sub_args[i + 1]); i += 2; continue; }
            if a == "--profile" && i + 1 < sub_args.len {
                let p = arm64_boot_ctx::parse_profile_name(sub_args[i + 1]);
                if p < 0 { write_stderr("kact vm: invalid --profile\n"); return 1; }
                cfg.profile = p;
                i += 2; continue;
            }
            if (a == "--ram-mb" || a == "--ram") && i + 1 < sub_args.len { let v, ok = parse_u64_str(sub_args[i + 1]); if ok { cfg.ram_mb = v; } i += 2; continue; }
            if (a == "--vcpus" || a == "--cpus") && i + 1 < sub_args.len { let v, ok = parse_u64_str(sub_args[i + 1]); if ok { cfg.vcpu_count = v as u32; } i += 2; continue; }
            if a == "--max-ms" && i + 1 < sub_args.len { let v, ok = parse_u64_str(sub_args[i + 1]); if ok { cfg.max_ms = v; } i += 2; continue; }
            if a == "--max-exits" && i + 1 < sub_args.len { let v, ok = parse_u64_str(sub_args[i + 1]); if ok { cfg.max_exits = v; } i += 2; continue; }
            if a == "--stop-marker" && i + 1 < sub_args.len { cfg.stop_marker = clip127(sub_args[i + 1]); i += 2; continue; }
            if a == "--snapshot-out" && i + 1 < sub_args.len { cfg.snapshot_out = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--from" && i + 1 < sub_args.len { cfg.restore_from = clip255(sub_args[i + 1]); i += 2; continue; }
            if (a == "--ctl-socket" || a == "--ctl") && i + 1 < sub_args.len { cfg.ctl_socket = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--vsock" && i + 1 < sub_args.len { cfg.vsock_socket = clip255(sub_args[i + 1]); i += 2; continue; }
            if (a == "--uart-log" || a == "--console-log") && i + 1 < sub_args.len { cfg.uart_log_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--pidfile" && i + 1 < sub_args.len { cfg.pidfile_path = clip255(sub_args[i + 1]); i += 2; continue; }
            if a == "--net" && i + 1 < sub_args.len { cfg.net_enabled = (sub_args[i + 1] == "user"); i += 2; continue; }
            if (a == "--share" || a == "--share-ro") && i + 1 < sub_args.len {
                let is_ro = (a == "--share-ro");
                if share_count == 0 {
                    if parse_share_spec(sub_args[i + 1], cfg.share0_tag, cfg.share0_dir) { cfg.share0_ro = is_ro; share_count += 1; }
                } else if share_count == 1 {
                    if parse_share_spec(sub_args[i + 1], cfg.share1_tag, cfg.share1_dir) { cfg.share1_ro = is_ro; share_count += 1; }
                }
                i += 2; continue;
            }
            if a == "--daemon" { cfg.daemon = true; cfg.max_ms = 0; i += 1; continue; }
            if a == "--raw" { cfg.raw_kernel = true; i += 1; continue; }
            if a == "--stop-on-wfi" { cfg.stop_on_wfi = true; i += 1; continue; }
            if a == "--quiet" || a == "--no-uart-echo" { cfg.echo_uart = false; i += 1; continue; }
            if a == "--json" { as_json = true; cfg.echo_uart = false; i += 1; continue; }
            if sub == "restore" && cfg.restore_from.len == 0 && a.len > 0 && a[0] != '-' { cfg.restore_from = clip255(a); i += 1; continue; }
            i += 1;
        }
        if (sub == "boot" || sub == "run") && cfg.kernel_path.len == 0 && cfg.uefi_code_path.len == 0 {
            write_stderr("kact vm: missing --kernel PATH or --uefi-code PATH\n");
            return 1;
        }
        if sub == "restore" && cfg.restore_from.len == 0 {
            write_stderr("kact vm restore: missing --from PREFIX\n");
            return 1;
        }
        var rep = vm_lifecycle::VmRunReport {};
        var ulog: u8[>..] = [];
        let ok = vm_lifecycle::run_vm(cfg, rep, ulog);
        if as_json {
            var jout: u8[>..] = [];
            emit_report_json(rep, jout);
            write_stdout(jout[..]);
        } else if !ok {
            write_stderr(str("kact vm error: ", rep.err_msg[..], "\n")[..]);
        }
        return if ok { 0 } else { 1 };
    }
    return 1;
}
