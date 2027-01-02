// Infrastructure Layer: 100% Zero-QEMU Pure-K VM Runtime Facade (`kvmm` + `knix` + `ssh-remote`).
// Powers ALL KAct Linux ARM64, Linux x86_64 (Hardware TSO), and Windows 11 ARM64 (+ Prism x64) workloads
// via Pure-K KVMM MicroVMs (`kvmm` HVF + GICv3 + Virtio-FS + Hybrid-Vsock + APFS/FICLONE CoW + KVMS v2
// live snapshots + in-process Pure-K vTPM 2.0 CRB) and Pure-K Knix zero-HV sandboxes — ZERO QEMU/swtpm/QMP.

namespace vm_runtime;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.domain.vm_fsm_ctx;
import src.domain.vm_spec_ctx;
import src.domain.resource_budget_ctx;
import .build_store;
import .host_metrics;
import .k3s_admin;
import .vm_disk;
import .kvmm_ctl;
import .kvmm_vsock_client;
import .env_manager;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn is_kvmm_backend(v: const build_store::QemuVmRecord&) -> bool {
    return v.backend[..] == "kvmm" || v.backend.len == 0;
}

fn is_knix_backend(v: const build_store::QemuVmRecord&) -> bool {
    return v.backend[..] == "knix";
}

fn is_ssh_remote_backend(v: const build_store::QemuVmRecord&) -> bool {
    return v.backend[..] == "ssh-remote";
}

fn is_safe_vm_name(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 63 || s[0] == '-' || s[0] == '.' { return false; }
    for i in s.len {
        let c = s[i];
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                 (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.';
        if !ok { return false; }
    }
    return true;
}

fn is_pid_alive(pid: i64) -> bool {
    if pid <= 1 { return false; }
    var args: u8[>..] = [];
    var ps: u8[>..] = []; format(ps, pid);
    k3s_admin::push_arg(args, "-0");
    k3s_admin::push_arg(args, ps[..]);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    return k3s_admin::run_bin("/bin/kill", args[..], "", sout, serr, 2000) == 0;
}

fn read_pid_file(path: const u8[:]) -> i64 {
    if !file_exists(path) { return 0; }
    var buf: u8[>..] = [];
    if !read_file(path, buf) { return 0; }
    let v, ok = parse_int(trim(buf[..]));
    return if ok && v > 1 { v } else { 0 };
}

fn default_vm_ssh_user(v: const build_store::QemuVmRecord&, user_override: const u8[:], out: u8[>..]&) {
    out.clear();
    if user_override.len > 0 { out.append(user_override); return; }
    if v.os[..] != "windows" && v.vm_dir.len > 0 {
        let uf = str(v.vm_dir[..], "/ssh_user");
        var raw: u8[>..] = [];
        if file_exists(uf[..]) && read_file(uf[..], raw) {
            let trimmed = trim(raw[..]);
            if trimmed.len > 0 && trimmed.len <= 31 {
                out.append(trimmed);
                return;
            }
        }
        let ud = str(v.vm_dir[..], "/user-data");
        raw.clear();
        if file_exists(ud[..]) && read_file(ud[..], raw) {
            let key_pos = find(raw[..], "name:");
            if key_pos >= 0 {
                var p: i64 = key_pos + 5;
                while p < raw.len && (raw[p] == ' ' || raw[p] == '\t' || raw[p] == '"' || raw[p] == '\'') { p += 1; }
                let start = p;
                while p < raw.len && ((raw[p] >= 'a' && raw[p] <= 'z') || (raw[p] >= 'A' && raw[p] <= 'Z') ||
                                      (raw[p] >= '0' && raw[p] <= '9') || raw[p] == '_' || raw[p] == '-') { p += 1; }
                if p > start && (p - start) <= 31 {
                    out.append(raw[start..p]);
                    return;
                }
            }
        }
        if file_exists(str(v.vm_dir[..], "/seed.iso")[..]) {
            out.append("kact");
        }
    }
}

fn effective_ctl_sock(v: const build_store::QemuVmRecord&, out: u8[>..]&) {
    out.clear();
    if v.ctl_sock.len > 0 && v.ctl_sock.len < 96 { out.append(v.ctl_sock[..]); return; }
    if v.vm_dir.len > 0 && v.vm_dir.len + 10 < 96 { format(out, v.vm_dir[..], "/kvmm.sock"); return; }
    format(out, "/tmp/kact-", v.name[..], ".ctl");
}

fn effective_vsock_sock(v: const build_store::QemuVmRecord&, out: u8[>..]&) {
    out.clear();
    if v.vsock_sock.len > 0 && v.vsock_sock.len < 96 { out.append(v.vsock_sock[..]); return; }
    if v.vm_dir.len > 0 && v.vm_dir.len + 11 < 96 { format(out, v.vm_dir[..], "/vsock.sock"); return; }
    format(out, "/tmp/kact-", v.name[..], ".vsock");
}

fn refresh_vm_liveness(db: const kboot_orm::Db&, v: build_store::QemuVmRecord&) {
    if is_knix_backend(v) || is_ssh_remote_backend(v) { return; }
    var alive = false;
    if v.pid > 0 && is_pid_alive(v.pid) {
        alive = true;
    } else if v.vm_dir.len > 0 {
        let pf = str(v.vm_dir[..], "/kvmm.pid");
        let fp = read_pid_file(pf[..]);
        if fp > 0 && is_pid_alive(fp) {
            v.pid = fp;
            alive = true;
        }
    }
    if alive {
        if v.state[..] == "stopped" || v.state[..] == "created" || v.state[..] == "error" {
            v.state = "running";
            let _ = build_store::upsert_vm(db, v);
        }
    } else if v.state[..] == "running" || v.state[..] == "busy" || v.state[..] == "starting" || v.state[..] == "paused" || v.state[..] == "ready" {
        v.state = "stopped";
        v.pid = 0;
        v.active_leases = 0;
        let _ = build_store::upsert_vm(db, v);
    }
}

fn to_fsm(v: const build_store::QemuVmRecord&) -> vm_fsm_ctx::VmFsmState {
    var st = vm_fsm_ctx::VM_STOPPED;
    if v.state[..] == "running" || v.state[..] == "ready" { st = vm_fsm_ctx::VM_READY; }
    else if v.state[..] == "busy" { st = vm_fsm_ctx::VM_BUSY; }
    else if v.state[..] == "starting" { st = vm_fsm_ctx::VM_STARTING; }
    else if v.state[..] == "stopping" { st = vm_fsm_ctx::VM_STOPPING; }
    else if v.state[..] == "paused" { st = vm_fsm_ctx::VM_PAUSED; }
    else if v.state[..] == "error" { st = vm_fsm_ctx::VM_ERROR; }
    else if v.state[..] == "created" { st = vm_fsm_ctx::VM_CREATED; }
    let alive = is_pid_alive(v.pid);
    return vm_fsm_ctx::VmFsmState {
        state: st,
        active_leases: v.active_leases,
        pid_alive: alive,
        vtpm_active: alive && v.tpm_enabled,
        requires_tpm: v.tpm_enabled,
        ram_mb: v.ram_mb,
        idle_since_ms: v.last_active_ms,
    };
}

fn is_vm_currently_running(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) { return false; }
    refresh_vm_liveness(db, v);
    return v.state[..] == "running" || v.state[..] == "busy" || v.state[..] == "ready";
}

fn acquire_vm_lease(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) { return false; }
    refresh_vm_liveness(db, v);
    if v.state[..] != "running" && v.state[..] != "busy" && v.state[..] != "ready" { return false; }
    v.active_leases += 1;
    v.state = "busy";
    v.last_active_ms = kboot_ddd::now_ms();
    return !kboot_ddd::is_err(build_store::upsert_vm(db, v));
}

fn release_vm_lease(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) { return false; }
    if v.active_leases > 0 { v.active_leases -= 1; }
    if v.active_leases == 0 && v.state[..] == "busy" { v.state = "running"; }
    v.last_active_ms = kboot_ddd::now_ms();
    return !kboot_ddd::is_err(build_store::upsert_vm(db, v));
}

fn create_cow_overlay(base_img: const u8[:], overlay_img: const u8[:]) -> bool {
    var err: u8[>..] = [];
    return vm_disk::clone_cow(base_img, overlay_img, base_img, err);
}

fn ensure_dir_p(path: const u8[:]) {
    if path.len == 0 || stat_kind(path, true) == 2 { return; }
    let _ = os::make_dir_all(path);
}

fn wait_kvmm_agent_ready(vsock_path: const u8[:], pid: i64, timeout_sec: i32, elapsed_ms_out: i64&) -> bool {
    elapsed_ms_out = 0;
    let t0 = kboot_ddd::now_ms();
    let eff_tmo: i64 = if timeout_sec > 0 { timeout_sec } else { 60 };
    let max_ms: i64 = eff_tmo * 1000;
    while kboot_ddd::now_ms() - t0 < max_ms {
        if pid > 0 && !is_pid_alive(pid) {
            elapsed_ms_out = kboot_ddd::now_ms() - t0;
            return false;
        }
        if file_exists(vsock_path) && kvmm_vsock_client::ping(vsock_path, 1500) {
            elapsed_ms_out = kboot_ddd::now_ms() - t0;
            return true;
        }
        sleep_ms(100);
    }
    elapsed_ms_out = kboot_ddd::now_ms() - t0;
    return false;
}

// Automatically register Linux kernel `binfmt_misc` EM_X86_64 handler inside a running `kvmm --tso`
// ARM64 guest so `x86_64` binaries & OCI containers run transparently on Apple Silicon HVF + Hardware TSO
// (ZERO QEMU / ZERO TCG). Prefers guest JIT (FEX/Box64) when installed in auto mode, else uploads Pure-K kx86.
fn ensure_guest_x64_binfmt(vsock_sock: const u8[:], compat_mode: const u8[:], active_out: u8[>..]&) -> bool {
    active_out.clear();
    if compat_mode == "none" { return false; }

    var ec: i32 = -1;
    var so: u8[>..] = []; var se: u8[>..] = []; var err: u8[>..] = [];
    let probe_cmd = "for b in /usr/bin/FEXInterpreter /usr/bin/box64 /usr/local/bin/box64 /usr/local/bin/kx86-linux-arm64; do [ -x \"$b\" ] && echo \"$b\"; done; true";
    if !kvmm_vsock_client::exec_cmd(vsock_sock, probe_cmd, "", 10000, ec, so, se, err) {
        return false;
    }

    var bin_path: u8[>..] = [];
    var reg_name: u8[>..] = [];
    var reg_flags: u8[>..] = [];

    let has_fex = find(so[..], "/usr/bin/FEXInterpreter") >= 0;
    let has_box64_usr = find(so[..], "/usr/bin/box64") >= 0;
    let has_box64_loc = find(so[..], "/usr/local/bin/box64") >= 0;
    let has_kx86 = find(so[..], "/usr/local/bin/kx86-linux-arm64") >= 0;

    if (compat_mode == "fex" || compat_mode == "auto") && has_fex {
        bin_path.append("/usr/bin/FEXInterpreter");
        reg_name.append("fex-x86_64");
        reg_flags.append("POCF");
        active_out.append("fex");
    } else if (compat_mode == "box64" || compat_mode == "auto") && (has_box64_usr || has_box64_loc) {
        bin_path.append(if has_box64_usr { "/usr/bin/box64" } else { "/usr/local/bin/box64" });
        reg_name.append("box64-x86_64");
        reg_flags.append("OC");
        active_out.append("box64");
    } else {
        if !has_kx86 {
            var host_kx86: u8[>..] = [];
            if !vm_disk::find_kx86_linux_bin(host_kx86) { return false; }
            var uerr: u8[>..] = [];
            if !kvmm_vsock_client::upload_file(vsock_sock, host_kx86[..], "/usr/local/bin/kx86-linux-arm64", 493, uerr) {
                return false;
            }
        }
        bin_path.append("/usr/local/bin/kx86-linux-arm64");
        reg_name.append("kx86");
        reg_flags.append("OC");
        active_out.append("kx86");
    }

    let reg_cmd = str(
        "chmod 755 ", bin_path[..], " && ",
        "(mountpoint -q /proc/sys/fs/binfmt_misc || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc) && ",
        "for f in /proc/sys/fs/binfmt_misc/kx86 /proc/sys/fs/binfmt_misc/fex-x86_64 /proc/sys/fs/binfmt_misc/box64-x86_64; do ",
        "[ -e \"$f\" ] && echo -1 > \"$f\" || true; done && ",
        "printf '%s' ':", reg_name[..], ":M::\\x7fELF\\x02\\x01\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x02\\x00\\x3e\\x00:",
        "\\xff\\xff\\xff\\xff\\xff\\xfe\\xfe\\x00\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xfe\\xff\\xff\\xff:",
        bin_path[..], ":", reg_flags[..], "' > /proc/sys/fs/binfmt_misc/register"
    );
    if !kvmm_vsock_client::exec_cmd(vsock_sock, reg_cmd[..], "", 15000, ec, so, se, err) || ec != 0 {
        active_out.clear();
        return false;
    }
    return true;
}

// Launch or MAP_PRIVATE-restore a Pure-K KVMM MicroVM daemon with zero QEMU processes.
fn start_kvmm_vm_opts(db: const kboot_orm::Db&, v: build_store::QemuVmRecord&,
                      ram_override_mb: i32, wait_ready: bool, timeout_sec: i32,
                      workspace_share: const u8[:], force_cold: bool, out: u8[>..]&) -> i32 {
    refresh_vm_liveness(db, v);
    if v.state[..] == "running" || v.state[..] == "busy" {
        out.append("{\"ok\":true,\"alreadyRunning\":true,\"backend\":\"kvmm\",\"name\":");
        jesc(out, v.name[..]);
        format(out, ",\"pid\":", v.pid, "}");
        return 200;
    }

    var kvmm_bin: u8[>..] = [];
    if !vm_disk::find_kvmm_bin(kvmm_bin) {
        out.append("{\"ok\":false,\"error\":\"kvmm binary not found (build ../kvmm or set KACT_KVMM_BIN)\"}");
        return 500;
    }

    let snap_kvms = str(v.snapshot_path[..], ".kvms");
    let use_restore = !force_cold && v.snapshot_path.len > 0 && file_exists(snap_kvms[..]);

    // 1. Fail-closed host-RAM-adaptive budget admission check (works on 8–16 GiB laptops & 32–512 GiB workstations)
    var all_vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, all_vms);
    var active_cnt: i32 = 0;
    var active_ram: i64 = 0;
    for i in all_vms.len {
        refresh_vm_liveness(db, all_vms[i]);
        if all_vms[i].name[..] != v.name[..] && (all_vms[i].state[..] == "running" || all_vms[i].state[..] == "busy" || all_vms[i].state[..] == "paused") {
            active_cnt += 1;
            active_ram += all_vms[i].ram_mb;
        }
    }
    var tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(v.vm_dir[..], tel);
    var pol = resource_budget_ctx::HostBudgetPolicy { .. };
    host_metrics::resolve_host_policy(tel, pol);

    let def_ram = resource_budget_ctx::default_vm_ram_mb_for_host(pol.total_ram_mb);
    var req_ram: i32 = if ram_override_mb >= 256 && ram_override_mb <= 65536 {
        ram_override_mb
    } else if v.ram_mb > 0 {
        v.ram_mb
    } else {
        def_ram
    };
    if ram_override_mb == -1 {
        // `--ram auto`: auto-fit down to available host headroom (min 512 MiB, 256 MiB aligned)
        let eff_total = if tel.total_ram_mb > 0 && tel.total_ram_mb < pol.total_ram_mb { tel.total_ram_mb } else { pol.total_ram_mb };
        let headroom = if eff_total > tel.used_ram_mb + pol.reserve_host_ram_mb { eff_total - tel.used_ram_mb - pol.reserve_host_ram_mb } else { 0 };
        let gleft = if pol.max_guest_ram_mb > active_ram { pol.max_guest_ram_mb - active_ram } else { 0 };
        let fit = resource_budget_ctx::autofit_vm_ram_mb(req_ram, headroom, gleft);
        let aligned = (fit / 256) * 256;
        if aligned >= 512 { req_ram = aligned as! i32; }
    }

    let bsnap = host_metrics::to_budget_snapshot(tel, active_cnt, active_ram, 0);
    let claim = resource_budget_ctx::JobClaim {
        is_vm: true,
        vm_already_running: false,
        is_native_compile: false,
        is_knix_sandbox: false,
        cow_shared_ram_mb: if use_restore { (req_ram as! i64) / 2 } else { 0 },
        ram_mb: req_ram,
        cpu_cores: if v.vcpus > 0 { v.vcpus } else { 4 },
    };
    var verdict = resource_budget_ctx::AdmissionVerdict { .. };
    resource_budget_ctx::evaluate_admission(pol, bsnap, claim, verdict);
    if !verdict.admitted {
        host_metrics::format_budget_rejection_json(pol, tel, active_ram, req_ram, verdict, out);
        return 429;
    }

    ensure_dir_p(v.vm_dir[..]);
    var ctl_p: u8[>..] = []; effective_ctl_sock(v, ctl_p);
    var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
    let pid_p = str(v.vm_dir[..], "/kvmm.pid");
    let log_p = str(v.vm_dir[..], "/console.log");

    // 2. Ensure boot artifacts exist for cold boot (Linux kernel+initrd vs Windows UEFI ROM)
    let is_win = (v.os[..] == "windows");
    var kern_p: u8[>..] = [];
    var initrd_p: u8[>..] = [];
    var uefi_c: u8[>..] = [];
    if is_win {
        if v.uefi_code.len > 0 && file_exists(v.uefi_code[..]) {
            uefi_c.append(v.uefi_code[..]);
        } else {
            let _ = vm_disk::find_uefi_code(uefi_c);
        }
        if !use_restore && uefi_c.len == 0 {
            out.append("{\"ok\":false,\"error\":\"Windows ARM64 VM missing standalone AAVMF_CODE.fd (set KACT_UEFI_CODE or stage ~/.kact/firmware/AAVMF_CODE.fd)\"}");
            return 400;
        }
    } else {
        if v.kernel_path.len > 0 && file_exists(v.kernel_path[..]) {
            kern_p.append(v.kernel_path[..]);
            if v.initrd_path.len > 0 && file_exists(v.initrd_path[..]) { initrd_p.append(v.initrd_path[..]); }
        } else if !use_restore && v.disk_path.len > 0 && file_exists(v.disk_path[..]) {
            let boot_dir = str(v.vm_dir[..], "/boot");
            var berr: u8[>..] = [];
            if !vm_disk::extract_boot_and_inject_agent(v.disk_path[..], boot_dir[..], kern_p, initrd_p, berr) {
                out.append("{\"ok\":false,\"error\":\"failed extracting Linux boot artifacts from raw disk\",\"detail\":");
                jesc(out, berr[..]);
                out.push('}');
                return 500;
            }
            v.kernel_path = kboot_ddd::clip(kern_p[..], 255);
            v.initrd_path = kboot_ddd::clip(initrd_p[..], 255);
        }
        if !use_restore && kern_p.len == 0 {
            out.append("{\"ok\":false,\"error\":\"kvmm VM missing kernel_path and ext4 disk boot artifacts\"}");
            return 400;
        }
    }

    // 3. Build argv for isolated per-VM worker (`kact vm _worker run|restore --daemon`)
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, kvmm_bin[..]);
    if !ends_with(kvmm_bin[..], "/kvmm") && kvmm_bin[..] != "kvmm" {
        k3s_admin::push_arg(argv, "vm");
        k3s_admin::push_arg(argv, "_worker");
    }
    if use_restore {
        k3s_admin::push_arg(argv, "restore");
        k3s_admin::push_arg(argv, v.snapshot_path[..]);
    } else {
        k3s_admin::push_arg(argv, "run");
        k3s_admin::push_arg(argv, "--vcpus");
        let vc_s = str(if v.vcpus >= 1 && v.vcpus <= 8 { v.vcpus } else { 4 });
        k3s_admin::push_arg(argv, vc_s[..]);
        k3s_admin::push_arg(argv, "--ram");
        let rm_s = str(req_ram);
        k3s_admin::push_arg(argv, rm_s[..]);
        if !is_win {
            k3s_admin::push_arg(argv, "--kernel");
            k3s_admin::push_arg(argv, kern_p[..]);
            if initrd_p.len > 0 {
                k3s_admin::push_arg(argv, "--ramdisk");
                k3s_admin::push_arg(argv, initrd_p[..]);
            }
            k3s_admin::push_arg(argv, "--cmdline");
            k3s_admin::push_arg(argv, "console=ttyAMA0 earlycon=pl011,0x09000000 root=LABEL=cloudimg-rootfs rw");
        }
    }
    if v.disk_path.len > 0 && file_exists(v.disk_path[..]) {
        k3s_admin::push_arg(argv, "--disk");
        k3s_admin::push_arg(argv, v.disk_path[..]);
        k3s_admin::push_arg(argv, "--disk-rw");
    }
    if v.cache_disk_path.len > 0 && file_exists(v.cache_disk_path[..]) {
        k3s_admin::push_arg(argv, "--cache-disk");
        k3s_admin::push_arg(argv, v.cache_disk_path[..]);
    }
    let seed_iso = str(v.vm_dir[..], "/seed.iso");
    if !is_win && file_exists(seed_iso[..]) {
        k3s_admin::push_arg(argv, "--seed-iso");
        k3s_admin::push_arg(argv, seed_iso[..]);
    }
    k3s_admin::push_arg(argv, "--ctl-socket"); k3s_admin::push_arg(argv, ctl_p[..]);
    k3s_admin::push_arg(argv, "--vsock"); k3s_admin::push_arg(argv, vsock_p[..]);
    k3s_admin::push_arg(argv, "--pidfile"); k3s_admin::push_arg(argv, pid_p[..]);
    k3s_admin::push_arg(argv, "--uart-log"); k3s_admin::push_arg(argv, log_p[..]);
    k3s_admin::push_arg(argv, "--net"); k3s_admin::push_arg(argv, "user");
    if workspace_share.len > 0 && stat_kind(workspace_share, true) == 2 {
        let sp = str("workspace:", workspace_share);
        k3s_admin::push_arg(argv, "--share");
        k3s_admin::push_arg(argv, sp[..]);
    }
    // Enable Apple Silicon Hardware TSO (HV_SYS_REG_ACTLR_EL1.EnTSO=1) for Linux x64 workloads
    if !is_win && v.arch[..] == "x64" && v.x64_compat[..] != "none" {
        k3s_admin::push_arg(argv, "--tso");
    }
    // Windows 11 ARM64 native HVF profile (Pure-K PCIe ECAM + NVMe 1.4 + in-process vTPM 2.0 CRB + ACPI 6.4)
    if is_win {
        k3s_admin::push_arg(argv, "--profile");
        k3s_admin::push_arg(argv, "windows");
        if uefi_c.len > 0 {
            k3s_admin::push_arg(argv, "--uefi-code");
            k3s_admin::push_arg(argv, uefi_c[..]);
        }
        let uefi_v = if v.uefi_vars.len > 0 { str(v.uefi_vars[..]) } else { str(v.vm_dir[..], "/vars.fd") };
        k3s_admin::push_arg(argv, "--uefi-vars");
        k3s_admin::push_arg(argv, uefi_v[..]);
        if v.tpm_enabled {
            k3s_admin::push_arg(argv, "--vtpm");
            let tpm_st = str(v.vm_dir[..], "/vtpm2.state");
            k3s_admin::push_arg(argv, tpm_st[..]);
        }
    }
    k3s_admin::push_arg(argv, "--daemon");
    argv.push(0);

    let _ = os::delete_file(pid_p[..]);
    let h = proc_spawn_ex(argv[..], v.vm_dir[..], "", true, "", true, true);
    if h < 0 {
        out.append("{\"ok\":false,\"error\":\"failed spawning kvmm daemon\"}");
        return 500;
    }
    let rc = proc_wait(h);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let _ = proc_read_out(h, so, 4096);
    let _ = proc_read_err(h, se, 4096);
    proc_close(h);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":\"kvmm daemon failed to launch\",\"detail\":");
        jesc(out, if se.len > 0 { se[..] } else { so[..] });
        out.push('}');
        return 500;
    }

    var live_pid: i64 = 0;
    for _ in 40 {
        live_pid = read_pid_file(pid_p[..]);
        if live_pid > 0 && is_pid_alive(live_pid) { break; }
        sleep_ms(25);
    }
    if live_pid <= 0 {
        out.append("{\"ok\":false,\"error\":\"kvmm pidfile not created or process exited immediately\"}");
        return 500;
    }

    v.ctl_sock = kboot_ddd::clip(ctl_p[..], 255);
    v.vsock_sock = kboot_ddd::clip(vsock_p[..], 255);
    v.pid = live_pid;
    v.swtpm_pid = 0;
    v.state = "running";
    v.last_active_ms = kboot_ddd::now_ms();
    let _ = build_store::upsert_vm(db, v);

    var ready = false;
    var wait_ms: i64 = 0;
    if wait_ready {
        if is_win {
            let t0 = kboot_ddd::now_ms();
            let lim = (if timeout_sec > 0 { timeout_sec } else { 30 }) as i64 * 1000;
            var st_out: u8[>..] = [];
            while kboot_ddd::now_ms() - t0 < lim {
                if !is_pid_alive(live_pid) { break; }
                if kvmm_ctl::query_status(ctl_p[..], st_out) { ready = true; break; }
                sleep_ms(100);
            }
            wait_ms = kboot_ddd::now_ms() - t0;
        } else {
            ready = wait_kvmm_agent_ready(vsock_p[..], live_pid, timeout_sec, wait_ms);
        }
    }

    let want_tso = !is_win && v.arch[..] == "x64" && v.x64_compat[..] != "none";
    var x64_binfmt: u8[>..] = [];
    if ready && want_tso {
        let _ = ensure_guest_x64_binfmt(vsock_p[..], if v.x64_compat.len > 0 { v.x64_compat[..] } else { "auto" }, x64_binfmt);
    }

    out.append("{\"ok\":true,\"backend\":\"kvmm\",\"name\":"); jesc(out, v.name[..]);
    format(out, ",\"pid\":", live_pid, ",\"ramMb\":", req_ram,
           ",\"restoredFromSnapshot\":", if use_restore { "true" } else { "false" },
           ",\"agentReady\":", if ready { "true" } else { "false" },
           ",\"tsoActive\":", if want_tso { "true" } else { "false" },
           ",\"x64Binfmt\":");
    jesc(out, x64_binfmt[..]);
    format(out, ",\"waitMs\":", wait_ms, "}");
    return 200;
}

fn start_vm_opts(db: const kboot_orm::Db&, name: const u8[:], ram_override_mb: i32,
                 wait_ready: bool, timeout_sec: i32, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if is_knix_backend(v) {
        v.state = "running";
        v.last_active_ms = kboot_ddd::now_ms();
        let _ = build_store::upsert_vm(db, v);
        out.append("{\"ok\":true,\"backend\":\"knix\",\"zeroHv\":true,\"name\":");
        jesc(out, v.name[..]);
        out.push('}');
        return 200;
    }
    if is_ssh_remote_backend(v) {
        out.append("{\"ok\":true,\"backend\":\"ssh-remote\",\"name\":");
        jesc(out, v.name[..]);
        out.append(",\"state\":\"running\"}");
        return 200;
    }
    if v.disk_format[..] == "qcow2" || ends_with(v.disk_path[..], ".qcow2") {
        out.append("{\"ok\":false,\"error\":\"unmigrated qcow2 disk; run `kact vm migrate ");
        out.append(v.name[..]);
        out.append("` to convert read-only to Pure-K raw-cow (zero QEMU)\"}");
        return 409;
    }
    return start_kvmm_vm_opts(db, v, ram_override_mb, wait_ready, timeout_sec, "", false, out);
}

fn stop_vm(db: const kboot_orm::Db&, name: const u8[:], force: bool, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if is_ssh_remote_backend(v) {
        out.append("{\"ok\":true,\"backend\":\"ssh-remote\",\"name\":"); jesc(out, v.name[..]);
        out.append(",\"state\":\"stopped\"}");
        return 200;
    }
    refresh_vm_liveness(db, v);
    if !force && v.active_leases > 0 {
        out.append("{\"ok\":false,\"error\":\"VM has active build leases; pass --force to stop\"}");
        return 409;
    }
    if !is_knix_backend(v) {
        var ctl_p: u8[>..] = []; effective_ctl_sock(v, ctl_p);
        var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
        if !force && vsock_p.len > 0 && file_exists(vsock_p[..]) {
            let _ = kvmm_vsock_client::poweroff(vsock_p[..]);
            sleep_ms(200);
        }
        if ctl_p.len > 0 && file_exists(ctl_p[..]) {
            let _ = kvmm_ctl::force_quit(ctl_p[..]);
            sleep_ms(150);
        }
        if v.pid > 0 && is_pid_alive(v.pid) {
            var kargs: u8[>..] = [];
            k3s_admin::push_arg(kargs, if force { "-9" } else { "-TERM" });
            let ps = str(v.pid);
            k3s_admin::push_arg(kargs, ps[..]);
            var so: u8[>..] = []; var se: u8[>..] = [];
            let _ = k3s_admin::run_bin("/bin/kill", kargs[..], "", so, se, 3000);
            for _ in 20 {
                if !is_pid_alive(v.pid) { break; }
                sleep_ms(50);
            }
            if is_pid_alive(v.pid) {
                var ka9: u8[>..] = [];
                k3s_admin::push_arg(ka9, "-9");
                k3s_admin::push_arg(ka9, ps[..]);
                let _ = k3s_admin::run_bin("/bin/kill", ka9[..], "", so, se, 3000);
            }
        }
    }
    v.state = "stopped";
    v.pid = 0;
    v.swtpm_pid = 0;
    v.active_leases = 0;
    let _ = build_store::upsert_vm(db, v);
    out.append("{\"ok\":true,\"backend\":"); jesc(out, v.backend[..]);
    out.append(",\"name\":"); jesc(out, v.name[..]);
    out.append(",\"state\":\"stopped\"}");
    return 200;
}

fn stop_all_vms(db: const kboot_orm::Db&, force: bool, out: u8[>..]&) -> i32 {
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    var stopped: i32 = 0;
    var tmp: u8[>..] = [];
    for i in vms.len {
        refresh_vm_liveness(db, vms[i]);
        if vms[i].state[..] != "stopped" && vms[i].state[..] != "created" {
            tmp.clear();
            let sc = stop_vm(db, vms[i].name[..], force, tmp);
            if sc == 200 { stopped += 1; }
        }
    }
    format(out, "{\"ok\":true,\"stoppedCount\":", stopped, ",\"ejectSafe\":true}");
    return 200;
}

// Live KVMS v2 SHA-256 memory + GICv3 + SMP vCPU snapshot over `kvmm.sock`!
fn snapshot_live_vm(db: const kboot_orm::Db&, name: const u8[:], snap_name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if !is_kvmm_backend(v) {
        out.append("{\"ok\":false,\"error\":\"live KVMS v2 snapshot requires backend=kvmm; run `kact vm migrate` first\"}");
        return 400;
    }
    refresh_vm_liveness(db, v);
    if v.state[..] != "running" && v.state[..] != "paused" {
        out.append("{\"ok\":false,\"error\":\"VM must be running (with 0 active leases) to take live KVMS v2 snapshot\"}");
        return 409;
    }
    let sname = if snap_name.len > 0 && is_safe_vm_name(snap_name) { snap_name } else { "warm" };
    let snap_dir = str(v.vm_dir[..], "/snapshots");
    ensure_dir_p(snap_dir[..]);
    let pref = str(snap_dir[..], "/", sname);

    var ctl_p: u8[>..] = []; effective_ctl_sock(v, ctl_p);
    if !kvmm_ctl::snapshot_save(ctl_p[..], pref[..]) {
        out.append("{\"ok\":false,\"error\":\"kvmm.sock snapshot-save failed\"}");
        return 500;
    }
    // Also take APFS CoW disk snapshot paired with memory snapshot
    let disk_snap = str(pref[..], ".disk.raw");
    var derr: u8[>..] = [];
    if v.disk_path.len > 0 && file_exists(v.disk_path[..]) {
        let _ = vm_disk::clone_cow(v.disk_path[..], disk_snap[..], "", derr);
    }
    v.snapshot_path = kboot_ddd::clip(pref[..], 255);
    let _ = build_store::upsert_vm(db, v);

    out.append("{\"ok\":true,\"backend\":\"kvmm\",\"name\":"); jesc(out, v.name[..]);
    out.append(",\"snapshotPrefix\":"); jesc(out, pref[..]);
    out.append(",\"diskSnapshot\":"); jesc(out, disk_snap[..]);
    out.push('}');
    return 200;
}

fn restore_live_vm(db: const kboot_orm::Db&, name: const u8[:], snap_name: const u8[:], wait_ready: bool, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if !is_kvmm_backend(v) {
        out.append("{\"ok\":false,\"error\":\"live KVMS v2 restore requires backend=kvmm\"}");
        return 400;
    }
    var pref: u8[>..] = [];
    if snap_name.len > 0 && is_safe_vm_name(snap_name) {
        format(pref, v.vm_dir[..], "/snapshots/", snap_name);
    } else if v.snapshot_path.len > 0 {
        pref.append(v.snapshot_path[..]);
    } else {
        format(pref, v.vm_dir[..], "/snapshots/warm");
    }
    let kvms_f = str(pref[..], ".kvms");
    if !file_exists(kvms_f[..]) {
        out.append("{\"ok\":false,\"error\":\"KVMS v2 snapshot file not found\",\"path\":");
        jesc(out, kvms_f[..]);
        out.push('}');
        return 404;
    }
    var tmp: u8[>..] = [];
    refresh_vm_liveness(db, v);
    if v.state[..] == "running" || v.state[..] == "paused" {
        let _ = stop_vm(db, name, true, tmp);
        let _ = build_store::find_vm(db, name, v);
    }
    // Restore paired disk CoW snapshot if present so filesystem matches guest RAM page cache
    let disk_snap = str(pref[..], ".disk.raw");
    if file_exists(disk_snap[..]) && v.disk_path.len > 0 {
        var derr: u8[>..] = [];
        let _ = vm_disk::clone_cow(disk_snap[..], v.disk_path[..], "", derr);
    }
    v.snapshot_path = kboot_ddd::clip(pref[..], 255);
    let _ = build_store::upsert_vm(db, v);
    return start_kvmm_vm_opts(db, v, 0, wait_ready, 30, "", false, out);
}

fn snapshot_vm(db: const kboot_orm::Db&, name: const u8[:], snap_name: const u8[:], restore: bool, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    if !restore && (v.state[..] == "running" || v.state[..] == "paused") {
        return snapshot_live_vm(db, name, snap_name, out);
    }
    // Offline APFS/FICLONE CoW disk snapshot/restore (100% Pure-K `kvmm img`)
    let sname = if snap_name.len > 0 && is_safe_vm_name(snap_name) { snap_name } else { "snap" };
    let sdir = str(v.vm_dir[..], "/snapshots");
    ensure_dir_p(sdir[..]);
    let spath = str(sdir[..], "/", sname, ".raw");
    var err: u8[>..] = [];
    let ok = if restore {
        file_exists(spath[..]) && vm_disk::clone_cow(spath[..], v.disk_path[..], "", err)
    } else {
        vm_disk::clone_cow(v.disk_path[..], spath[..], "", err)
    };
    if !ok {
        out.append("{\"ok\":false,\"error\":\"kvmm CoW disk snapshot failed\",\"detail\":");
        jesc(out, err[..]);
        out.push('}');
        return 500;
    }
    out.append("{\"ok\":true,\"backend\":\"kvmm\",\"action\":");
    jesc(out, if restore { "restore" } else { "snapshot" });
    out.append(",\"snapshotPath\":"); jesc(out, spath[..]);
    out.push('}');
    return 200;
}

// Non-destructive read-only migration of an existing QEMU Linux `qcow2` VM -> Pure-K KVMM `raw-cow` + kernel/initrd-agent.
// NEVER modifies or deletes the original `.qcow2` file!
fn migrate_vm_to_kvmm(db: const kboot_orm::Db&, name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if v.os[..] == "windows" && v.arch[..] == "x64" {
        out.append("{\"ok\":false,\"error\":\"x86_64 Windows kernel disks use remote Windows (ssh-remote); run win32-x64 installers locally on Windows 11 ARM64 KVMM + Microsoft Prism\"}");
        return 400;
    }
    refresh_vm_liveness(db, v);
    if v.state[..] != "stopped" && v.state[..] != "created" && v.state[..] != "error" {
        out.append("{\"ok\":false,\"error\":\"stop VM before migrating to kvmm\"}");
        return 409;
    }
    if v.disk_path.len == 0 || !file_exists(v.disk_path[..]) {
        out.append("{\"ok\":false,\"error\":\"source disk_path not found\"}");
        return 404;
    }

    let raw_dst = str(v.vm_dir[..], "/disk.raw");
    var err: u8[>..] = [];
    if v.disk_path[..] != raw_dst[..] {
        if !vm_disk::import_qcow2(v.disk_path[..], raw_dst[..], 0, err) {
            out.append("{\"ok\":false,\"error\":\"kvmm img import-qcow2 failed\",\"detail\":");
            jesc(out, err[..]);
            out.push('}');
            return 500;
        }
    }
    var kp: u8[>..] = []; var rp: u8[>..] = [];
    if v.os[..] != "windows" {
        let boot_dir = str(v.vm_dir[..], "/boot");
        if !vm_disk::extract_boot_and_inject_agent(raw_dst[..], boot_dir[..], kp, rp, err) {
            out.append("{\"ok\":false,\"error\":\"kvmm img extract-boot failed\",\"detail\":");
            jesc(out, err[..]);
            out.push('}');
            return 500;
        }
    }

    let orig_disk = v.disk_path;
    v.backend = "kvmm";
    v.disk_format = "raw-cow";
    v.accel = if v.os[..] == "windows" { "kvmm-hvf" } else if v.arch[..] == "x64" { "kvmm-tso-x64" } else { "kvmm-hvf" };
    v.disk_path = kboot_ddd::clip(raw_dst[..], 255);
    v.kernel_path = kboot_ddd::clip(kp[..], 255);
    v.initrd_path = kboot_ddd::clip(rp[..], 255);
    v.ctl_sock = kboot_ddd::clip(str(v.vm_dir[..], "/kvmm.sock")[..], 255);
    v.vsock_sock = kboot_ddd::clip(str(v.vm_dir[..], "/vsock.sock")[..], 255);
    v.x64_compat = "auto";
    let _ = build_store::upsert_vm(db, v);

    out.append("{\"ok\":true,\"migrated\":true,\"backend\":\"kvmm\",\"diskFormat\":\"raw-cow\",\"name\":");
    jesc(out, v.name[..]);
    out.append(",\"originalDiskPreserved\":"); jesc(out, orig_disk[..]);
    out.append(",\"newRawDisk\":"); jesc(out, raw_dst[..]);
    out.append(",\"kernel\":"); jesc(out, kp[..]);
    out.append(",\"initrd\":"); jesc(out, rp[..]);
    out.push('}');
    return 200;
}

fn exec_vm_json(db: const kboot_orm::Db&, name: const u8[:], cmd: const u8[:], cwd: const u8[:],
                timeout_sec: i32, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if !is_kvmm_backend(v) {
        out.append("{\"ok\":false,\"error\":\"direct vsock exec requires backend=kvmm (use `kact vm ssh` for ssh-remote runners)\"}");
        return 400;
    }
    refresh_vm_liveness(db, v);
    if v.state[..] != "running" && v.state[..] != "busy" {
        out.append("{\"ok\":false,\"error\":\"VM is not running\"}");
        return 409;
    }
    var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
    var ec: i32 = -1;
    var so: u8[>..] = []; var se: u8[>..] = []; var err: u8[>..] = [];
    let eff_tmo_ms: i32 = (if timeout_sec > 0 { timeout_sec } else { 120 }) * 1000;
    let ok = kvmm_vsock_client::exec_cmd(vsock_p[..], cmd, cwd, eff_tmo_ms, ec, so, se, err);
    if !ok {
        out.append("{\"ok\":false,\"error\":"); jesc(out, err[..]); out.push('}');
        return 500;
    }
    out.append("{\"ok\":true,\"backend\":\"kvmm\",\"exitCode\":");
    format(out, ec, ",\"stdout\":"); jesc(out, so[..]);
    out.append(",\"stderr\":"); jesc(out, se[..]);
    out.push('}');
    return 200;
}

fn list_vms_json(db: const kboot_orm::Db&, out: u8[>..]&) {
    out.clear();
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    var fsms: vm_fsm_ctx::VmFsmState[>..] = [];
    out.append("{\"ok\":true,\"vms\":[");
    for i in vms.len {
        refresh_vm_liveness(db, vms[i]);
        fsms.push(to_fsm(vms[i]));
        if i > 0 { out.push(','); }
        build_store::format_vm_json(vms[i], out);
    }
    let safe = vm_fsm_ctx::is_eject_safe(fsms[..]);
    format(out, "],\"ejectSafe\":", if safe { "true" } else { "false" }, "}");
}

fn query_vm_console_json(db: const kboot_orm::Db&, name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    var ctl_p: u8[>..] = []; effective_ctl_sock(v, ctl_p);
    var cst: u8[>..] = [];
    let ctl_ok = kvmm_ctl::query_status(ctl_p[..], cst);
    var log_tail: u8[>..] = [];
    if v.vm_dir.len > 0 {
        let lf = str(v.vm_dir[..], "/console.log");
        var raw: u8[>..] = [];
        if file_exists(lf[..]) && read_file(lf[..], raw) {
            let start = if raw.len > 4096 { raw.len - 4096 } else { 0 };
            log_tail.append(raw[start..]);
        }
    }
    out.append("{\"ok\":true,\"backend\":"); jesc(out, v.backend[..]);
    out.append(",\"name\":"); jesc(out, v.name[..]);
    out.append(",\"state\":"); jesc(out, v.state[..]);
    out.append(",\"ctlStatus\":"); jesc(out, if ctl_ok { cst[..] } else { "offline" });
    out.append(",\"kactExecHint\":"); jesc(out, str("kact vm exec ", v.name[..], " -- uname -a")[..]);
    out.append(",\"kactCpHint\":"); jesc(out, str("kact vm cp ./file ", v.name[..], ":/tmp/")[..]);
    out.append(",\"consoleTail\":"); jesc(out, log_tail[..]);
    out.push('}');
    return 200;
}

fn probe_vm_json(db: const kboot_orm::Db&, name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    let pid_ok = v.pid > 0 && is_pid_alive(v.pid);
    var ctl_p: u8[>..] = []; effective_ctl_sock(v, ctl_p);
    var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
    var cst: u8[>..] = [];
    let ctl_ok = kvmm_ctl::query_status(ctl_p[..], cst);
    let vsock_ok = pid_ok && kvmm_vsock_client::ping(vsock_p[..], 1500);
    out.append("{\"ok\":true,\"backend\":"); jesc(out, v.backend[..]);
    out.append(",\"name\":"); jesc(out, v.name[..]);
    out.append(",\"state\":"); jesc(out, v.state[..]);
    format(out, ",\"pidAlive\":", if pid_ok { "true" } else { "false" },
           ",\"ctlOk\":", if ctl_ok { "true" } else { "false" },
           ",\"vsockReady\":", if vsock_ok { "true" } else { "false" },
           ",\"sshReady\":", if vsock_ok { "true" } else { "false" }, "}");
    return 200;
}

fn reap_idle_vms_json(db: const kboot_orm::Db&, out: u8[>..]&) -> i32 {
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    let now = kboot_ddd::now_ms();
    var reaped: i32 = 0;
    var tmp: u8[>..] = [];
    for i in vms.len {
        refresh_vm_liveness(db, vms[i]);
        let f = to_fsm(vms[i]);
        let tmo_ms: i64 = (vms[i].idle_timeout_sec as! i64) * 1000;
        if vm_fsm_ctx::should_idle_shutdown(f, now, tmo_ms) {
            tmp.clear();
            if stop_vm(db, vms[i].name[..], false, tmp) == 200 { reaped += 1; }
        }
    }
    format(out, "{\"ok\":true,\"reaped\":", reaped, "}");
    return 200;
}

fn vm_logs_text(db: const kboot_orm::Db&, name: const u8[:], tail_lines: i32, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("kact vm logs: VM not found\n");
        return 404;
    }
    if v.vm_dir.len == 0 {
        out.append("kact vm logs: VM directory not configured\n");
        return 404;
    }
    let lf = str(v.vm_dir[..], "/console.log");
    var raw: u8[>..] = [];
    if !file_exists(lf[..]) || !read_file(lf[..], raw) {
        out.append("kact vm logs: console.log not found (VM may not have booted yet)\n");
        return 404;
    }
    let want: i32 = if tail_lines > 0 && tail_lines <= 10000 { tail_lines } else { 120 };
    var lines_found: i32 = 0;
    var start: i64 = raw.len;
    while start > 0 {
        start -= 1;
        if raw[start] == '\n' {
            if start < raw.len - 1 {
                lines_found += 1;
                if lines_found >= want {
                    start += 1;
                    break;
                }
            }
        }
    }
    out.append(raw[start..]);
    return 200;
}

fn is_safe_purge_dir(p: const u8[:]) -> bool {
    if p.len < 5 || p == "/" || p == "/tmp" || p == "/Users" || p == "/Volumes" || find(p, "..") >= 0 { return false; }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 && p == home[..] { return false; }
    return true;
}

fn rm_vm_json(db: const kboot_orm::Db&, name: const u8[:], purge: bool, force: bool, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    let running = v.state[..] == "ready" || v.state[..] == "running" || v.state[..] == "busy" || v.state[..] == "starting" || v.state[..] == "paused";
    if running || v.active_leases > 0 {
        if !force {
            out.append("{\"ok\":false,\"error\":\"VM is running or has active leases; stop it first or pass --force\"}");
            return 409;
        }
        var tmp: u8[>..] = [];
        let _ = stop_vm(db, name, true, tmp);
    }
    var removed_overlay = false;
    if v.disk_path.len > 0 && file_exists(v.disk_path[..]) && v.disk_path[..] != v.template_path[..] {
        removed_overlay = delete_file(v.disk_path[..]);
    }
    var purged_dir = false;
    if purge && v.vm_dir.len > 0 && stat_kind(v.vm_dir[..], true) == 2 && is_safe_purge_dir(v.vm_dir[..]) {
        var rargs: u8[>..] = [];
        k3s_admin::push_arg(rargs, "-rf");
        k3s_admin::push_arg(rargs, v.vm_dir[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        purged_dir = k3s_admin::run_bin("/bin/rm", rargs[..], "", so, se, 10000) == 0;
    }
    if !build_store::delete_vm(db, name) {
        out.append("{\"ok\":false,\"error\":\"failed deleting VM from build.db\"}");
        return 500;
    }
    out.append("{\"ok\":true,\"removed\":"); jesc(out, name);
    format(out, ",\"overlayDeleted\":", if removed_overlay { "true" } else { "false" },
           ",\"purgedDir\":", if purged_dir { "true" } else { "false" },
           ",\"cachePreserved\":true}");
    return 200;
}

fn create_vm_json(db: const kboot_orm::Db&, name: const u8[:], os_kind: const u8[:], arch: const u8[:],
                  vcpus: i32, ram_mb: i32, disk_gb: i32, ssh_port: i32, base_img: const u8[:],
                  vm_root: const u8[:], labels: const u8[:], backend_req: const u8[:], out: u8[>..]&) -> i32 {
    var kvmm_bin: u8[>..] = [];
    let has_kvmm = vm_disk::find_kvmm_bin(kvmm_bin);
    var knix_bin: u8[>..] = [];
    let has_knix = vm_disk::find_knix_bin(knix_bin);
    let eff_code = vm_spec_ctx::resolve_effective_backend(
        vm_spec_ctx::parse_backend_code(backend_req),
        os_kind == "windows", has_kvmm, has_knix, false
    );
    if !is_safe_vm_name(name) {
        out.append("{\"ok\":false,\"error\":\"invalid VM name\"}");
        return 400;
    }
    var existing: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, existing);
    for i in existing.len {
        if existing[i].name[..] == name {
            out.append("{\"ok\":false,\"error\":\"VM with this name already exists\"}");
            return 409;
        }
        if ssh_port > 0 && existing[i].ssh_port == ssh_port {
            out.append("{\"ok\":false,\"error\":\"SSH port already in use by another VM\"}");
            return 409;
        }
    }
    let root = if vm_root.len > 0 { vm_root } else { ".kact/vm-store" };
    let vdir = str(root, "/", name);
    ensure_dir_p(vdir[..]);
    let disk_p = str(vdir[..], "/disk.raw");
    var derr: u8[>..] = [];
    if base_img.len > 0 && file_exists(base_img) {
        if !vm_disk::import_qcow2(base_img, disk_p[..], disk_gb, derr) {
            out.append("{\"ok\":false,\"error\":\"kvmm img import failed\",\"detail\":");
            jesc(out, derr[..]);
            out.push('}');
            return 500;
        }
    } else if !file_exists(disk_p[..]) {
        if !vm_disk::create_raw(disk_p[..], if disk_gb > 0 { disk_gb } else { 40 }, derr) {
            out.append("{\"ok\":false,\"error\":\"kvmm img create-raw failed\",\"detail\":");
            jesc(out, derr[..]);
            out.push('}');
            return 500;
        }
    }
    var kp: u8[>..] = []; var rp: u8[>..] = [];
    if os_kind != "windows" && base_img.len > 0 && file_exists(disk_p[..]) {
        let _ = vm_disk::extract_boot_and_inject_agent(disk_p[..], str(vdir[..], "/boot")[..], kp, rp, derr);
    }

    var host_tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(vdir[..], host_tel);
    let host_def_ram = resource_budget_ctx::default_vm_ram_mb_for_host(
        if host_tel.total_ram_mb >= 4096 && host_tel.total_ram_mb <= 524288 { host_tel.total_ram_mb } else { 16384 }
    );
    let eff_be = vm_spec_ctx::backend_name(eff_code);
    let eff_os = if os_kind.len > 0 { os_kind } else { "linux" };
    let eff_arch = if arch.len > 0 { arch } else { "arm64" };
    let def_labels = str("self-hosted,", eff_os, ",", eff_arch, ",kvmm");
    let rec = build_store::QemuVmRecord {
        name: kboot_ddd::clip(name, 63),
        os: kboot_ddd::clip(eff_os, 15),
        arch: kboot_ddd::clip(eff_arch, 15),
        accel: kboot_ddd::clip(if eff_code == vm_spec_ctx::BACKEND_KNIX { "knix-zero-hv" } else if eff_os == "windows" { "kvmm-hvf" } else if eff_arch == "x64" { "kvmm-tso-x64" } else { "kvmm-hvf" }, 15),
        machine: "kvmm-virt",
        cpu: "host",
        vcpus: if vcpus >= 1 && vcpus <= 8 { vcpus } else { 4 },
        ram_mb: if ram_mb >= 256 && ram_mb <= 65536 { ram_mb } else { host_def_ram },
        disk_path: kboot_ddd::clip(disk_p[..], 255),
        tpm_enabled: eff_os == "windows",
        ssh_port: if ssh_port > 0 { ssh_port } else { 22664 },
        vm_dir: kboot_ddd::clip(vdir[..], 255),
        state: "stopped",
        labels: kboot_ddd::clip(if labels.len > 0 { labels } else { def_labels[..] }, 255),
        role: "kvmm-builder",
        backend: kboot_ddd::clip(eff_be, 15),
        disk_format: "raw-cow",
        ctl_sock: kboot_ddd::clip(str(vdir[..], "/kvmm.sock")[..], 255),
        vsock_sock: kboot_ddd::clip(str(vdir[..], "/vsock.sock")[..], 255),
        kernel_path: kboot_ddd::clip(kp[..], 255),
        initrd_path: kboot_ddd::clip(rp[..], 255),
        x64_compat: "auto",
        ..
    };
    let uerr = build_store::upsert_vm(db, rec);
    if kboot_ddd::is_err(uerr) {
        out.append("{\"ok\":false,\"error\":\"failed saving VM record\"}");
        return 500;
    }
    out.append("{\"ok\":true,\"vm\":");
    build_store::format_vm_json(rec, out);
    out.push('}');
    return 200;
}

fn clone_vm_json(db: const kboot_orm::Db&, src_name: const u8[:], new_name: const u8[:],
                 new_ssh_port: i32, new_dir: const u8[:], out: u8[>..]&) -> i32 {
    var src = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, src_name, src) {
        out.append("{\"ok\":false,\"error\":\"source VM not found\"}");
        return 404;
    }
    if !is_safe_vm_name(new_name) {
        out.append("{\"ok\":false,\"error\":\"invalid new VM name\"}");
        return 400;
    }
    var dst_dir: u8[>..] = [];
    if new_dir.len > 0 { dst_dir.append(new_dir); }
    else {
        var slash: i64 = -1;
        for i in src.vm_dir.len { if src.vm_dir[i] == '/' { slash = i; } }
        if slash > 0 { format(dst_dir, src.vm_dir[..slash], "/", new_name); }
        else { format(dst_dir, ".kact/vm-store/", new_name); }
    }
    ensure_dir_p(dst_dir[..]);
    let dst_disk = str(dst_dir[..], "/disk.raw");
    var derr: u8[>..] = [];
    if !vm_disk::clone_cow(src.disk_path[..], dst_disk[..], src.disk_path[..], derr) {
        out.append("{\"ok\":false,\"error\":\"kvmm APFS/FICLONE CoW clone failed\",\"detail\":");
        jesc(out, derr[..]);
        out.push('}');
        return 500;
    }
    var dst = src;
    dst.name = kboot_ddd::clip(new_name, 63);
    dst.vm_dir = kboot_ddd::clip(dst_dir[..], 255);
    dst.disk_path = kboot_ddd::clip(dst_disk[..], 255);
    dst.ssh_port = if new_ssh_port > 0 { new_ssh_port } else { src.ssh_port + 1 };
    dst.ctl_sock = kboot_ddd::clip(str(dst_dir[..], "/kvmm.sock")[..], 255);
    dst.vsock_sock = kboot_ddd::clip(str(dst_dir[..], "/vsock.sock")[..], 255);
    dst.state = "stopped";
    dst.pid = 0;
    dst.active_leases = 0;
    let _ = build_store::upsert_vm(db, dst);
    out.append("{\"ok\":true,\"cloned\":true,\"backend\":\"kvmm\",\"vm\":");
    build_store::format_vm_json(dst, out);
    out.push('}');
    return 200;
}

fn import_existing_vm_dir(db: const kboot_orm::Db&, vm_dir: const u8[:], name: const u8[:],
                          os_kind: const u8[:], arch: const u8[:], ssh_port: i32, role: const u8[:]) -> bool {
    if !is_safe_vm_name(name) || vm_dir.len == 0 || stat_kind(vm_dir, true) != 2 { return false; }
    let raw_p = str(vm_dir, "/disk.raw");
    let qcow_p = str(vm_dir, "/disk.qcow2");
    let has_raw = file_exists(raw_p[..]);
    if !has_raw && !file_exists(qcow_p[..]) { return false; }
    let disk_p = if has_raw { raw_p[..] } else { qcow_p[..] };
    let is_win = os_kind == "windows";
    let be = if is_win && arch == "x64" { "ssh-remote" } else { "kvmm" };
    let acc = if is_win { "kvmm-hvf" } else if arch == "x64" { "kvmm-tso-x64" } else { "kvmm-hvf" };
    let lbl = str("self-hosted,", os_kind, ",", arch, ",kvmm");
    var host_tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(vm_dir, host_tel);
    let imp_ram = resource_budget_ctx::default_vm_ram_mb_for_host(
        if host_tel.total_ram_mb >= 4096 && host_tel.total_ram_mb <= 524288 { host_tel.total_ram_mb } else { 16384 }
    );
    var rec = build_store::QemuVmRecord {
        name: kboot_ddd::clip(name, 63),
        os: kboot_ddd::clip(os_kind, 15),
        os_ver: kboot_ddd::clip(if is_win { "Windows 11 Pro" } else { "Ubuntu 24.04 LTS" }, 63),
        arch: kboot_ddd::clip(arch, 15),
        accel: kboot_ddd::clip(acc, 15),
        machine: "kvmm-virt",
        cpu: "host",
        vcpus: 4,
        ram_mb: imp_ram,
        disk_path: kboot_ddd::clip(disk_p, 255),
        tpm_enabled: is_win,
        ssh_port: ssh_port,
        vm_dir: kboot_ddd::clip(vm_dir, 255),
        state: "stopped",
        labels: kboot_ddd::clip(lbl[..], 255),
        role: kboot_ddd::clip(role, 127),
        idle_timeout_sec: 900,
        backend: kboot_ddd::clip(be, 15),
        disk_format: if has_raw { "raw-cow" } else { "qcow2" },
        ctl_sock: kboot_ddd::clip(str(vm_dir, "/kvmm.sock")[..], 255),
        vsock_sock: kboot_ddd::clip(str(vm_dir, "/vsock.sock")[..], 255),
        x64_compat: "auto",
        ..
    };
    refresh_vm_liveness(db, rec);
    return !kboot_ddd::is_err(build_store::upsert_vm(db, rec));
}

// Zero-destructively discovers & registers existing VM directories (never alters original .qcow2 files).
fn import_vm_root_dir(db: const kboot_orm::Db&, vm_root: const u8[:], out: u8[>..]&) -> i32 {
    if vm_root.len == 0 || stat_kind(vm_root, true) != 2 {
        out.append("{\"ok\":false,\"error\":\"vm_root directory not found\"}");
        return 400;
    }
    var count: i32 = 0;
    let d1 = str(vm_root, "/krun-arm64");
    if stat_kind(d1[..], true) == 2 && import_existing_vm_dir(db, d1[..], "krun-arm64", "linux", "arm64", 22464, "Linux ARM64 KVMM HVF Builder") { count += 1; }
    let d2 = str(vm_root, "/krun-amd64");
    if stat_kind(d2[..], true) == 2 && import_existing_vm_dir(db, d2[..], "krun-amd64", "linux", "x64", 22864, "Linux x64 KVMM Hardware-TSO Builder") { count += 1; }
    let d3 = str(vm_root, "/win-ARM64");
    if stat_kind(d3[..], true) == 2 && import_existing_vm_dir(db, d3[..], "win-arm64", "windows", "arm64", 22564, "Windows 11 ARM64 KVMM HVF + Prism x64") { count += 1; }
    let d4 = str(vm_root, "/win-x64");
    if stat_kind(d4[..], true) == 2 && import_existing_vm_dir(db, d4[..], "win-x64", "windows", "x64", 22964, "Windows x64 (Remote SSH or Prism on win-arm64)") { count += 1; }
    format(out, "{\"ok\":true,\"imported\":", count, "}");
    return 200;
}

fn vm_ssh_exec(db: const kboot_orm::Db&, name: const u8[:], user_override: const u8[:], cmd_args: const u8[:][:]) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        write_stderr(str("kact vm exec: VM '", name, "' not found\n")[..]);
        return 1;
    }
    if is_kvmm_backend(v) {
        refresh_vm_liveness(db, v);
        if v.state[..] != "running" && v.state[..] != "busy" {
            write_stderr(str("kact vm: kvmm VM '", name, "' is not running\n")[..]);
            return 1;
        }
        var cmd: u8[>..] = [];
        for i in cmd_args.len {
            if i > 0 { cmd.push(' '); }
            cmd.append(cmd_args[i]);
        }
        if cmd.len == 0 { cmd.append("uname -a && nproc"); }
        var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
        var ec: i32 = 1;
        var so: u8[>..] = []; var se: u8[>..] = []; var err: u8[>..] = [];
        if !kvmm_vsock_client::exec_cmd(vsock_p[..], cmd[..], "", 1800000, ec, so, se, err) {
            write_stderr(str("kact vm exec error: ", err[..], "\n")[..]);
            return 1;
        }
        if so.len > 0 { write_stdout(so[..]); }
        if se.len > 0 { write_stderr(se[..]); }
        return ec;
    }
    var ssh_bin: u8[>..] = [];
    if !env_manager::find_bin("ssh", ssh_bin) {
        write_stderr("kact vm ssh: ssh binary not found on host\n");
        return 1;
    }
    var user_b: u8[>..] = [];
    default_vm_ssh_user(v, user_override, user_b);
    var target: u8[>..] = [];
    if user_b.len > 0 { format(target, user_b[..], "@127.0.0.1"); } else { target.append("127.0.0.1"); }
    var port_s: u8[>..] = []; format(port_s, v.ssh_port);
    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, ssh_bin[..]);
    k3s_admin::push_arg(argv, "-p"); k3s_admin::push_arg(argv, port_s[..]);
    if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) { k3s_admin::push_arg(argv, "-i"); k3s_admin::push_arg(argv, v.ssh_key[..]); }
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=no");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "UserKnownHostsFile=/dev/null");
    k3s_admin::push_arg(argv, target[..]);
    for i in cmd_args.len { k3s_admin::push_arg(argv, cmd_args[i]); }
    argv.push(0);
    let h = proc_spawn_ex(argv[..], "", "", true, "", false, false);
    if h < 0 { return 1; }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

fn vm_cp_exec(db: const kboot_orm::Db&, src: const u8[:], dst: const u8[:], user_override: const u8[:]) -> i32 {
    let sc = find(src, ":");
    let dc = find(dst, ":");
    if dc > 0 && sc < 0 {
        let vname = dst[..dc];
        let gpath = dst[(dc + 1)..];
        var v = build_store::QemuVmRecord { .. };
        if build_store::find_vm(db, vname, v) && is_kvmm_backend(v) {
            var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
            var err: u8[>..] = [];
            if !kvmm_vsock_client::upload_file(vsock_p[..], src, gpath, 420, err) {
                write_stderr(str("kact vm cp upload error: ", err[..], "\n")[..]);
                return 1;
            }
            return 0;
        }
    } else if sc > 0 && dc < 0 {
        let vname = src[..sc];
        let gpath = src[(sc + 1)..];
        var v = build_store::QemuVmRecord { .. };
        if build_store::find_vm(db, vname, v) && is_kvmm_backend(v) {
            var vsock_p: u8[>..] = []; effective_vsock_sock(v, vsock_p);
            var err: u8[>..] = [];
            if !kvmm_vsock_client::download_file(vsock_p[..], gpath, dst, err) {
                write_stderr(str("kact vm cp download error: ", err[..], "\n")[..]);
                return 1;
            }
            return 0;
        }
    }
    let _ = user_override;
    write_stderr("kact vm cp: target must be a running kvmm VM (<local> <vm>:<remote> or <vm>:<remote> <local>)\n");
    return 1;
}
