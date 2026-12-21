// Infrastructure Layer: Pure-K QEMU Virtual Machine Lifecycle, QMP & qcow2 Snapshot Manager.
// Zero-destructively imports existing <vm-root> VMs (krun-arm64, krun-amd64, win-ARM64, win-x64),
// enforces resource_budget_ctx 32 GiB RAM guard & vm_fsm_ctx invariants, and provides safe external-disk eject.

namespace qemu_manager;

import std;
import os;
import net;
import json;
import kboot_ddd;
import kboot_orm;
import src.domain.vm_fsm_ctx;
import src.domain.resource_budget_ctx;
import .build_store;
import .host_metrics;
import .qemu_qmp;
import .env_manager;
import .k3s_admin;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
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

fn to_fsm(v: const build_store::QemuVmRecord&) -> vm_fsm_ctx::VmFsmState {
    var st = vm_fsm_ctx::VM_STOPPED;
    if v.state[..] == "running" || v.state[..] == "ready" { st = vm_fsm_ctx::VM_READY; }
    else if v.state[..] == "busy" { st = vm_fsm_ctx::VM_BUSY; }
    else if v.state[..] == "starting" { st = vm_fsm_ctx::VM_STARTING; }
    else if v.state[..] == "stopping" { st = vm_fsm_ctx::VM_STOPPING; }
    else if v.state[..] == "error" { st = vm_fsm_ctx::VM_ERROR; }
    else if v.state[..] == "created" { st = vm_fsm_ctx::VM_CREATED; }
    return vm_fsm_ctx::VmFsmState {
        state: st,
        active_leases: v.active_leases,
        pid_alive: is_pid_alive(v.pid),
        swtpm_running: is_pid_alive(v.swtpm_pid),
        requires_tpm: v.tpm_enabled,
        ram_mb: v.ram_mb,
        idle_since_ms: v.last_active_ms,
    };
}

// Reconcile DB record against actual PID / QMP socket liveness on host.
fn refresh_vm_liveness(db: const kboot_orm::Db&, v: build_store::QemuVmRecord&) {
    if v.vm_dir.len > 0 {
        let pf = str(v.vm_dir[..], "/qemu.pid");
        let fpid = read_pid_file(pf[..]);
        if fpid > 1 { v.pid = fpid; }
        let tpf = str(v.vm_dir[..], "/tpm.pid");
        let tpid = read_pid_file(tpf[..]);
        if tpid > 1 { v.swtpm_pid = tpid; }
    }
    let alive = is_pid_alive(v.pid);
    var qst: u8[>..] = [];
    let qmp_ok = v.qmp_sock.len > 0 && qemu_qmp::query_status(v.qmp_sock[..], qst);
    if alive || qmp_ok {
        if v.active_leases > 0 {
            v.state = "busy";
        } else {
            v.state = "ready";
        }
    } else {
        v.pid = 0;
        if !is_pid_alive(v.swtpm_pid) { v.swtpm_pid = 0; }
        v.active_leases = 0;
        v.state = "stopped";
    }
    let _ = build_store::upsert_vm(db, v);
}

// Zero-destructively import an existing QEMU VM directory into build.db.
fn import_existing_vm(db: const kboot_orm::Db&, vm_dir: const u8[:], name: const u8[:],
                      os_kind: const u8[:], arch: const u8[:], accel: const u8[:],
                      ssh_port: i32, tpm_enabled: bool, role: const u8[:], out: u8[>..]&) -> i32 {
    if !is_safe_vm_name(name) || vm_dir.len == 0 || stat_kind(vm_dir, true) != 2 {
        out.append("{\"ok\":false,\"error\":\"invalid VM name or directory not found\"}");
        return 400;
    }
    let disk = str(vm_dir, "/disk.qcow2");
    if !file_exists(disk[..]) {
        out.append("{\"ok\":false,\"error\":\"disk.qcow2 not found in VM directory\"}");
        return 400;
    }

    let is_arm = arch == "arm64" || arch == "aarch64";
    let is_win = os_kind == "windows";
    let eff_arch = if is_arm { "arm64" } else { "x64" };
    let eff_os = if is_win { "windows" } else { "linux" };
    let eff_accel = if accel.len > 0 { accel } else if is_arm && !is_win { "hvf" } else { "tcg" };
    let eff_mach = if is_arm { if is_win { "virt,highmem=on" } else { "virt" } } else { "q35" };
    let eff_cpu = if eff_accel == "hvf" { "host" } else { "max" };
    let uefi_code = if is_arm {
        "/opt/homebrew/share/qemu/edk2-aarch64-code.fd"
    } else {
        "/opt/homebrew/share/qemu/edk2-x86_64-code.fd"
    };
    let uefi_vars = str(vm_dir, "/vars.fd");
    let ssh_key = str(vm_dir, "/id_ed25519");
    let qmp_sock = str(vm_dir, "/qmp.sock");

    var lbl: u8[>..] = [];
    format(lbl, "self-hosted,", eff_os, ",", eff_arch, ",qemu,", eff_accel);
    if !is_win && is_arm {
        lbl.append(",cross-linux-x64,cross-windows-msvc");
    }
    if is_win {
        lbl.append(",inno");
    }

    var rec = build_store::QemuVmRecord {
        name: kboot_ddd::clip(name, 63),
        os: kboot_ddd::clip(eff_os, 15),
        os_ver: kboot_ddd::clip(if is_win { "Windows 11 Pro" } else { "Ubuntu 24.04 LTS" }, 63),
        arch: kboot_ddd::clip(eff_arch, 15),
        accel: kboot_ddd::clip(eff_accel, 15),
        machine: kboot_ddd::clip(eff_mach, 31),
        cpu: kboot_ddd::clip(eff_cpu, 31),
        vcpus: 4,
        ram_mb: 6144,
        disk_path: kboot_ddd::clip(disk[..], 255),
        uefi_code: kboot_ddd::clip(if file_exists(uefi_code) { uefi_code } else { "" }, 255),
        uefi_vars: kboot_ddd::clip(if file_exists(uefi_vars[..]) { uefi_vars[..] } else { "" }, 255),
        tpm_enabled: tpm_enabled || is_win,
        ssh_port: ssh_port,
        ssh_key: kboot_ddd::clip(if file_exists(ssh_key[..]) { ssh_key[..] } else { "" }, 255),
        qmp_sock: kboot_ddd::clip(qmp_sock[..], 255),
        vm_dir: kboot_ddd::clip(vm_dir, 255),
        state: "stopped",
        labels: kboot_ddd::clip(lbl[..], 255),
        role: kboot_ddd::clip(role, 127),
        idle_timeout_sec: if eff_accel == "hvf" { 900 } else { 300 },
        ..
    };
    refresh_vm_liveness(db, rec);
    out.append("{\"ok\":true,\"vm\":");
    build_store::format_vm_json(rec, out);
    out.push('}');
    return 200;
}

// Auto-discover & import the standard 4-VM layout inside <vm-root> (krun-arm64, krun-amd64, win-ARM64, win-x64).
fn import_vm_root_dir(db: const kboot_orm::Db&, vm_root: const u8[:], out: u8[>..]&) -> i32 {
    if vm_root.len == 0 || stat_kind(vm_root, true) != 2 {
        out.append("{\"ok\":false,\"error\":\"vm_root directory not found\"}");
        return 400;
    }
    var count: i32 = 0;
    var tmp: u8[>..] = [];
    let d1 = str(vm_root, "/krun-arm64");
    tmp.clear();
    if stat_kind(d1[..], true) == 2 && import_existing_vm(db, d1[..], "krun-arm64", "linux", "arm64", "hvf", 22464, false, "Linux ARM64 HVF + Cross-Compile Hub", tmp) == 200 { count += 1; }
    let d2 = str(vm_root, "/krun-amd64");
    tmp.clear();
    if stat_kind(d2[..], true) == 2 && import_existing_vm(db, d2[..], "krun-amd64", "linux", "x64", "tcg", 22864, false, "Linux x64 TCG Package & Smoke", tmp) == 200 { count += 1; }
    let d3 = str(vm_root, "/win-ARM64");
    tmp.clear();
    if stat_kind(d3[..], true) == 2 && import_existing_vm(db, d3[..], "win-arm64", "windows", "arm64", "tcg", 22564, true, "Windows ARM64 Inno Setup & Smoke", tmp) == 200 { count += 1; }
    let d4 = str(vm_root, "/win-x64");
    tmp.clear();
    if stat_kind(d4[..], true) == 2 && import_existing_vm(db, d4[..], "win-x64", "windows", "x64", "tcg", 22964, true, "Windows x64 TCG Inno Setup & Smoke", tmp) == 200 { count += 1; }

    format(out, "{\"ok\":true,\"imported\":", count, "}");
    return 200;
}

fn start_vm(db: const kboot_orm::Db&, name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    var fsm = to_fsm(v);
    if fsm.state == vm_fsm_ctx::VM_READY || fsm.state == vm_fsm_ctx::VM_BUSY {
        out.append("{\"ok\":true,\"alreadyRunning\":true,\"vm\":");
        build_store::format_vm_json(v, out);
        out.push('}');
        return 200;
    }
    if !vm_fsm_ctx::can_start(fsm) {
        out.append("{\"ok\":false,\"error\":\"VM cannot start from current state\"}");
        return 409;
    }

    // 32 GiB host memory & disk budget admission check
    var all_vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, all_vms);
    var active_vms: i32 = 0;
    var active_guest_ram: i64 = 0;
    for i in all_vms.len {
        if all_vms[i].state[..] == "ready" || all_vms[i].state[..] == "busy" || all_vms[i].state[..] == "starting" {
            active_vms += 1;
            active_guest_ram += all_vms[i].ram_mb;
        }
    }
    var tel = host_metrics::HostTelemetry { .. };
    host_metrics::sample_host(v.vm_dir[..], tel);
    let pol = resource_budget_ctx::HostBudgetPolicy { .. };
    let snap = host_metrics::to_budget_snapshot(tel, active_vms, active_guest_ram, 0);
    let claim = resource_budget_ctx::JobClaim { is_vm: true, vm_already_running: false, ram_mb: v.ram_mb, cpu_cores: v.vcpus, .. };
    var verdict = resource_budget_ctx::AdmissionVerdict { .. };
    resource_budget_ctx::evaluate_admission(pol, snap, claim, verdict);
    if !verdict.admitted {
        out.append("{\"ok\":false,\"error\":\"resource budget rejected VM start\",\"reason\":");
        jesc(out, verdict.reason_code[..]);
        out.push('}');
        return 429;
    }

    let qbin_name = if v.arch[..] == "arm64" { "qemu-system-aarch64" } else { "qemu-system-x86_64" };
    var qbin: u8[>..] = [];
    if !env_manager::find_bin(qbin_name, qbin) {
        out.append("{\"ok\":false,\"error\":\"QEMU binary not found on host\"}");
        return 500;
    }

    // Start swtpm if required (Windows 11 TPM 2.0)
    if v.tpm_enabled {
        var swbin: u8[>..] = [];
        if !env_manager::find_bin("swtpm", swbin) {
            out.append("{\"ok\":false,\"error\":\"swtpm binary required for TPM VM\"}");
            return 500;
        }
        let tpm_dir = str(v.vm_dir[..], "/tpm");
        let _ = make_dir(tpm_dir[..]);
        let tpm_sock = str(v.vm_dir[..], "/tpm.sock");
        let tpm_pidf = str(v.vm_dir[..], "/tpm.pid");
        var targs: u8[>..] = [];
        k3s_admin::push_arg(targs, "socket");
        k3s_admin::push_arg(targs, "--tpm2");
        k3s_admin::push_arg(targs, "--tpmstate"); k3s_admin::push_arg(targs, str("dir=", tpm_dir[..])[..]);
        k3s_admin::push_arg(targs, "--ctrl"); k3s_admin::push_arg(targs, str("type=unixio,path=", tpm_sock[..])[..]);
        k3s_admin::push_arg(targs, "--daemon"); k3s_admin::push_arg(targs, "--terminate");
        k3s_admin::push_arg(targs, "--pid"); k3s_admin::push_arg(targs, str("file=", tpm_pidf[..])[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(swbin[..], targs[..], "", so, se, 8000) != 0 {
            out.append("{\"ok\":false,\"error\":\"failed starting swtpm daemon\"}");
            return 500;
        }
        v.swtpm_pid = read_pid_file(tpm_pidf[..]);
    }

    let pid_file = str(v.vm_dir[..], "/qemu.pid");
    let con_log = str(v.vm_dir[..], "/console.log");
    let qmp_path = if v.qmp_sock.len > 0 { str(v.qmp_sock[..]) } else { str(v.vm_dir[..], "/qmp.sock") };
    var qargs: u8[>..] = [];
    k3s_admin::push_arg(qargs, "-name"); k3s_admin::push_arg(qargs, v.name[..]);
    k3s_admin::push_arg(qargs, "-machine");
    if v.accel[..] == "hvf" {
        k3s_admin::push_arg(qargs, str(v.machine[..], ",accel=hvf")[..]);
    } else {
        k3s_admin::push_arg(qargs, v.machine[..]);
        k3s_admin::push_arg(qargs, "-accel"); k3s_admin::push_arg(qargs, "tcg,thread=multi");
    }
    k3s_admin::push_arg(qargs, "-cpu"); k3s_admin::push_arg(qargs, v.cpu[..]);
    var smp_s: u8[>..] = []; format(smp_s, v.vcpus);
    var ram_s: u8[>..] = []; format(ram_s, v.ram_mb);
    k3s_admin::push_arg(qargs, "-smp"); k3s_admin::push_arg(qargs, smp_s[..]);
    k3s_admin::push_arg(qargs, "-m"); k3s_admin::push_arg(qargs, ram_s[..]);
    k3s_admin::push_arg(qargs, "-display"); k3s_admin::push_arg(qargs, "none");
    k3s_admin::push_arg(qargs, "-serial"); k3s_admin::push_arg(qargs, str("file:", con_log[..])[..]);
    k3s_admin::push_arg(qargs, "-qmp"); k3s_admin::push_arg(qargs, str("unix:", qmp_path[..], ",server=on,wait=off")[..]);
    k3s_admin::push_arg(qargs, "-pidfile"); k3s_admin::push_arg(qargs, pid_file[..]);
    k3s_admin::push_arg(qargs, "-daemonize");

    if v.uefi_code.len > 0 && file_exists(v.uefi_code[..]) {
        k3s_admin::push_arg(qargs, "-drive");
        k3s_admin::push_arg(qargs, str("if=pflash,format=raw,readonly=on,file=", v.uefi_code[..])[..]);
        if v.uefi_vars.len > 0 && file_exists(v.uefi_vars[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("if=pflash,format=raw,file=", v.uefi_vars[..])[..]);
        }
    }
    if v.os[..] == "windows" {
        k3s_admin::push_arg(qargs, "-drive");
        k3s_admin::push_arg(qargs, str("if=none,format=qcow2,id=os,file=", v.disk_path[..], ",discard=unmap")[..]);
        k3s_admin::push_arg(qargs, "-device"); k3s_admin::push_arg(qargs, "nvme,drive=os,serial=winbuild,bootindex=1");
        k3s_admin::push_arg(qargs, "-device"); k3s_admin::push_arg(qargs, "qemu-xhci");
        k3s_admin::push_arg(qargs, "-device"); k3s_admin::push_arg(qargs, "usb-kbd");
        k3s_admin::push_arg(qargs, "-device"); k3s_admin::push_arg(qargs, "usb-tablet");
        if v.tpm_enabled {
            let tpm_sock = str(v.vm_dir[..], "/tpm.sock");
            k3s_admin::push_arg(qargs, "-chardev"); k3s_admin::push_arg(qargs, str("socket,id=ctpm,path=", tpm_sock[..])[..]);
            k3s_admin::push_arg(qargs, "-tpmdev"); k3s_admin::push_arg(qargs, "emulator,id=tpm0,chardev=ctpm");
            k3s_admin::push_arg(qargs, "-device");
            k3s_admin::push_arg(qargs, if v.arch[..] == "arm64" { "tpm-tis-device,tpmdev=tpm0" } else { "tpm-tis,tpmdev=tpm0" });
        }
        var fwd: u8[>..] = []; format(fwd, "user,id=n0,hostfwd=tcp:127.0.0.1:", v.ssh_port, "-:22");
        k3s_admin::push_arg(qargs, "-netdev"); k3s_admin::push_arg(qargs, fwd[..]);
        k3s_admin::push_arg(qargs, "-device");
        k3s_admin::push_arg(qargs, if v.arch[..] == "arm64" { "usb-net,netdev=n0" } else { "e1000e,netdev=n0" });
        k3s_admin::push_arg(qargs, "-device");
        k3s_admin::push_arg(qargs, if v.arch[..] == "arm64" { "ramfb" } else { "VGA" });
    } else {
        k3s_admin::push_arg(qargs, "-drive");
        k3s_admin::push_arg(qargs, str("if=virtio,file=", v.disk_path[..], ",format=qcow2,discard=unmap")[..]);
        let seed_iso = str(v.vm_dir[..], "/seed.iso");
        if file_exists(seed_iso[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("if=virtio,file=", seed_iso[..], ",format=raw,readonly=on")[..]);
        }
        var fwd: u8[>..] = []; format(fwd, "user,id=net0,hostfwd=tcp:127.0.0.1:", v.ssh_port, "-:22");
        k3s_admin::push_arg(qargs, "-netdev"); k3s_admin::push_arg(qargs, fwd[..]);
        k3s_admin::push_arg(qargs, "-device"); k3s_admin::push_arg(qargs, "virtio-net-pci,netdev=net0");
    }

    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(qbin[..], qargs[..], "", so, se, 15000);
    if rc != 0 {
        vm_fsm_ctx::transition_crash(fsm);
        v.state = "error"; v.pid = 0; v.swtpm_pid = 0;
        let _ = build_store::upsert_vm(db, v);
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.push('}');
        return 500;
    }

    let _ = vm_fsm_ctx::transition_start(fsm);
    v.pid = read_pid_file(pid_file[..]);
    v.qmp_sock = kboot_ddd::clip(qmp_path[..], 255);
    v.state = "ready";
    v.last_active_ms = kboot_ddd::now_ms();
    let _ = build_store::upsert_vm(db, v);

    out.append("{\"ok\":true,\"vm\":");
    build_store::format_vm_json(v, out);
    out.push('}');
    return 200;
}

fn stop_vm(db: const kboot_orm::Db&, name: const u8[:], force: bool, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    var fsm = to_fsm(v);
    if fsm.state == vm_fsm_ctx::VM_STOPPED {
        out.append("{\"ok\":true,\"alreadyStopped\":true}");
        return 200;
    }
    if !vm_fsm_ctx::transition_stop_begin(fsm, force) {
        out.append("{\"ok\":false,\"error\":\"VM has active build leases (pass force=true to override)\"}");
        return 409;
    }

    if v.qmp_sock.len > 0 && file_exists(v.qmp_sock[..]) {
        if force {
            let _ = qemu_qmp::force_quit(v.qmp_sock[..]);
        } else {
            let _ = qemu_qmp::system_powerdown(v.qmp_sock[..]);
            for _ in 20 {
                if !is_pid_alive(v.pid) { break; }
                sleep_ms(500);
            }
            if is_pid_alive(v.pid) {
                let _ = qemu_qmp::force_quit(v.qmp_sock[..]);
            }
        }
    }
    if is_pid_alive(v.pid) {
        var ka: u8[>..] = []; var ps: u8[>..] = []; format(ps, v.pid);
        k3s_admin::push_arg(ka, "-15"); k3s_admin::push_arg(ka, ps[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        let _ = k3s_admin::run_bin("/bin/kill", ka[..], "", so, se, 2000);
    }
    if is_pid_alive(v.swtpm_pid) {
        var ka: u8[>..] = []; var ps: u8[>..] = []; format(ps, v.swtpm_pid);
        k3s_admin::push_arg(ka, "-15"); k3s_admin::push_arg(ka, ps[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        let _ = k3s_admin::run_bin("/bin/kill", ka[..], "", so, se, 2000);
    }

    vm_fsm_ctx::transition_stopped(fsm);
    v.state = "stopped";
    v.pid = 0;
    v.swtpm_pid = 0;
    v.active_leases = 0;
    let _ = build_store::upsert_vm(db, v);

    out.append("{\"ok\":true,\"vm\":");
    build_store::format_vm_json(v, out);
    out.push('}');
    return 200;
}

fn stop_all_vms(db: const kboot_orm::Db&, force: bool, out: u8[>..]&) -> i32 {
    out.clear();
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    var fsms: vm_fsm_ctx::VmFsmState[>..] = [];
    var stopped_n: i32 = 0;
    var tmp: u8[>..] = [];
    for i in vms.len {
        tmp.clear();
        let sc = stop_vm(db, vms[i].name[..], force, tmp);
        if sc == 200 { stopped_n += 1; }
        var cur = build_store::QemuVmRecord { .. };
        if build_store::find_vm(db, vms[i].name[..], cur) {
            fsms.push(to_fsm(cur));
        }
    }
    let safe = vm_fsm_ctx::is_eject_safe(fsms[..]);
    format(out, "{\"ok\":true,\"stopped\":", stopped_n, ",\"ejectSafe\":", if safe { "true" } else { "false" }, "}");
    return 200;
}

fn snapshot_vm(db: const kboot_orm::Db&, name: const u8[:], snap_name: const u8[:], restore: bool, out: u8[>..]&) -> i32 {
    if !is_safe_vm_name(snap_name) {
        out.append("{\"ok\":false,\"error\":\"invalid snapshot name\"}");
        return 400;
    }
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    let fsm = to_fsm(v);
    if !vm_fsm_ctx::can_snapshot(fsm) {
        out.append("{\"ok\":false,\"error\":\"VM must be stopped with 0 active leases before snapshot/restore\"}");
        return 409;
    }
    var qimg: u8[>..] = [];
    if !env_manager::find_bin("qemu-img", qimg) {
        out.append("{\"ok\":false,\"error\":\"qemu-img not found\"}");
        return 500;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "snapshot");
    k3s_admin::push_arg(args, if restore { "-a" } else { "-c" });
    k3s_admin::push_arg(args, snap_name);
    k3s_admin::push_arg(args, v.disk_path[..]);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(qimg[..], args[..], "", so, se, 30000);
    if rc != 0 {
        out.append("{\"ok\":false,\"error\":"); jesc(out, trim(se[..])); out.push('}');
        return 500;
    }
    out.append("{\"ok\":true,\"action\":"); jesc(out, if restore { "restore" } else { "snapshot" });
    out.append(",\"snapshot\":"); jesc(out, snap_name);
    out.push('}');
    return 200;
}

fn create_cow_overlay(base_qcow2: const u8[:], overlay_qcow2: const u8[:]) -> bool {
    if !file_exists(base_qcow2) || overlay_qcow2.len == 0 { return false; }
    var qimg: u8[>..] = [];
    if !env_manager::find_bin("qemu-img", qimg) { return false; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "create");
    k3s_admin::push_arg(args, "-f"); k3s_admin::push_arg(args, "qcow2");
    k3s_admin::push_arg(args, "-F"); k3s_admin::push_arg(args, "qcow2");
    k3s_admin::push_arg(args, "-b"); k3s_admin::push_arg(args, base_qcow2);
    k3s_admin::push_arg(args, overlay_qcow2);
    var so: u8[>..] = []; var se: u8[>..] = [];
    return k3s_admin::run_bin(qimg[..], args[..], "", so, se, 10000) == 0;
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
    out.clear();
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    var qst: u8[>..] = [];
    let qmp_ok = v.qmp_sock.len > 0 && qemu_qmp::query_status(v.qmp_sock[..], qst);
    var log_tail: u8[>..] = [];
    if v.vm_dir.len > 0 {
        let lf = str(v.vm_dir[..], "/console.log");
        var raw: u8[>..] = [];
        if file_exists(lf[..]) && read_file(lf[..], raw) {
            let start = if raw.len > 4096 { raw.len - 4096 } else { 0 };
            log_tail.append(raw[start..]);
        }
    }
    var ssh_cmd: u8[>..] = [];
    format(ssh_cmd, "ssh -p ", v.ssh_port, " -o BatchMode=yes 127.0.0.1");
    out.append("{\"ok\":true,\"name\":"); jesc(out, v.name[..]);
    out.append(",\"state\":"); jesc(out, v.state[..]);
    out.append(",\"qmpStatus\":"); jesc(out, if qmp_ok { qst[..] } else { "offline" });
    out.append(",\"sshHint\":"); jesc(out, ssh_cmd[..]);
    out.append(",\"consoleTail\":"); jesc(out, log_tail[..]);
    out.push('}');
    return 200;
}

// Non-destructive live readiness probe (PID + QMP + localhost TCP SSH banner reachability).
fn probe_vm_json(db: const kboot_orm::Db&, name: const u8[:], out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    var qst: u8[>..] = [];
    let qmp_ok = v.qmp_sock.len > 0 && qemu_qmp::query_status(v.qmp_sock[..], qst);
    var ssh_tcp_ok = false;
    if v.ssh_port > 0 && v.pid > 0 {
        let fd = net::connect_tcp("127.0.0.1", v.ssh_port, 500);
        if fd > 0 {
            ssh_tcp_ok = true;
            net::close(fd);
        }
    }
    out.append("{\"ok\":true,\"name\":"); jesc(out, v.name[..]);
    out.append(",\"state\":"); jesc(out, v.state[..]);
    format(out, ",\"pid\":", v.pid, ",\"swtpmPid\":", v.swtpm_pid, ",\"sshPort\":", v.ssh_port,
           ",\"sshTcpReachable\":", if ssh_tcp_ok { "true" } else { "false" },
           ",\"qmpReachable\":", if qmp_ok { "true" } else { "false" }, ",\"qmpStatus\":");
    jesc(out, if qmp_ok { qst[..] } else { "offline" });
    out.push('}');
    return 200;
}

// Stop only idle READY VMs whose idle_timeout_sec has elapsed and active_leases == 0 (never stops BUSY VMs).
fn reap_idle_vms_json(db: const kboot_orm::Db&, out: u8[>..]&) -> i32 {
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    let now = kboot_ddd::now_ms();
    var reaped: i32 = 0;
    var tmp: u8[>..] = [];
    for i in vms.len {
        refresh_vm_liveness(db, vms[i]);
        let fsm = to_fsm(vms[i]);
        let timeout_ms: i64 = (vms[i].idle_timeout_sec as! i64) * 1000;
        if vm_fsm_ctx::should_idle_shutdown(fsm, now, timeout_ms) {
            tmp.clear();
            if stop_vm(db, vms[i].name[..], false, tmp) == 200 {
                reaped += 1;
            }
        }
    }
    format(out, "{\"ok\":true,\"reaped\":", reaped, "}");
    return 200;
}

// Non-destructive check whether a registered VM is currently alive (ready or busy).
fn is_vm_currently_running(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) { return false; }
    refresh_vm_liveness(db, v);
    return v.state[..] == "ready" || v.state[..] == "busy";
}

// Acquire a build lease on a READY/BUSY VM (persisted in qemu_vms.active_leases).
fn acquire_vm_lease(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) { return false; }
    refresh_vm_liveness(db, v);
    var fsm = to_fsm(v);
    if !vm_fsm_ctx::acquire_lease(fsm) { return false; }
    v.state = kboot_ddd::clip(vm_fsm_ctx::state_name(fsm.state), 15);
    v.active_leases = fsm.active_leases;
    v.last_active_ms = kboot_ddd::now_ms();
    return !kboot_ddd::is_err(build_store::upsert_vm(db, v));
}

// Release a build lease on a VM; transitions BUSY -> READY when active_leases hits 0.
fn release_vm_lease(db: const kboot_orm::Db&, name: const u8[:]) -> bool {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) { return false; }
    var fsm = to_fsm(v);
    let now = kboot_ddd::now_ms();
    if !vm_fsm_ctx::release_lease(fsm, now) { return false; }
    v.state = kboot_ddd::clip(vm_fsm_ctx::state_name(fsm.state), 15);
    v.active_leases = fsm.active_leases;
    v.last_active_ms = now;
    return !kboot_ddd::is_err(build_store::upsert_vm(db, v));
}

// VM Creation Wizard Backend: validates spec, checks SSH port uniqueness & 32 GiB RAM ceiling,
// creates real qcow2 disk (or CoW overlay from base_template), and registers VM in build.db.
fn create_vm_json(db: const kboot_orm::Db&, name: const u8[:], os_kind: const u8[:], arch: const u8[:],
                  accel: const u8[:], vcpus: i32, ram_mb: i32, disk_gb: i32, ssh_port: i32,
                  tpm_enabled: bool, vm_dir: const u8[:], base_template: const u8[:],
                  role: const u8[:], out: u8[>..]&) -> i32 {
    if !is_safe_vm_name(name) {
        out.append("{\"ok\":false,\"error\":\"invalid VM name\"}");
        return 400;
    }
    if os_kind != "linux" && os_kind != "windows" {
        out.append("{\"ok\":false,\"error\":\"os must be linux or windows\"}");
        return 400;
    }
    if arch != "arm64" && arch != "x64" {
        out.append("{\"ok\":false,\"error\":\"arch must be arm64 or x64\"}");
        return 400;
    }
    if ssh_port < 10000 || ssh_port > 65535 {
        out.append("{\"ok\":false,\"error\":\"sshPort must be in 10000..65535\"}");
        return 400;
    }
    let pol = resource_budget_ctx::HostBudgetPolicy { .. };
    if ram_mb < 1024 || ram_mb > pol.max_guest_ram_mb {
        out.append("{\"ok\":false,\"error\":\"ramMb outside safe guest budget (1024..13312)\"}");
        return 400;
    }
    let eff_vcpus = if vcpus >= 1 && vcpus <= 8 { vcpus } else { 4 };
    let eff_disk = if disk_gb >= 1 && disk_gb <= 256 { disk_gb } else { 40 };
    let eff_accel = if accel == "hvf" && arch == "arm64" && os_kind == "linux" { "hvf" } else { "tcg" };

    // Reject duplicate VM name or SSH port collision
    var existing: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, existing);
    for i in existing.len {
        if existing[i].name[..] == name {
            out.append("{\"ok\":false,\"error\":\"VM with this name already exists\"}");
            return 409;
        }
        if existing[i].ssh_port == ssh_port {
            out.append("{\"ok\":false,\"error\":\"SSH port already allocated to another VM\"}");
            return 409;
        }
    }

    var dir: u8[>..] = [];
    if vm_dir.len > 0 {
        dir.append(vm_dir);
    } else {
        var home: u8[>..] = [];
        let _ = env("HOME", home);
        format(dir, if home.len > 0 { home[..] } else { "/tmp" }, "/.kact/vms/", name);
    }
    let _ = make_dir(dir[..]);
    let disk_p = str(dir[..], "/disk.qcow2");
    if !file_exists(disk_p[..]) {
        if base_template.len > 0 && file_exists(base_template) {
            if !create_cow_overlay(base_template, disk_p[..]) {
                out.append("{\"ok\":false,\"error\":\"failed creating CoW overlay from base template\"}");
                return 500;
            }
        } else {
            var qimg: u8[>..] = [];
            if !env_manager::find_bin("qemu-img", qimg) {
                out.append("{\"ok\":false,\"error\":\"qemu-img not found\"}");
                return 500;
            }
            var sz: u8[>..] = []; format(sz, eff_disk, "G");
            var qa: u8[>..] = [];
            k3s_admin::push_arg(qa, "create");
            k3s_admin::push_arg(qa, "-f"); k3s_admin::push_arg(qa, "qcow2");
            k3s_admin::push_arg(qa, disk_p[..]);
            k3s_admin::push_arg(qa, sz[..]);
            var so: u8[>..] = []; var se: u8[>..] = [];
            if k3s_admin::run_bin(qimg[..], qa[..], "", so, se, 15000) != 0 {
                out.append("{\"ok\":false,\"error\":\"qemu-img create failed\"}");
                return 500;
            }
        }
    }

    var labels: u8[>..] = [];
    format(labels, "self-hosted,", os_kind, ",", arch, ",qemu,", eff_accel);
    let rec = build_store::QemuVmRecord {
        name: kboot_ddd::clip(name, 63),
        os: kboot_ddd::clip(os_kind, 15),
        os_ver: if os_kind == "windows" { "Windows 11 Pro" } else { "Ubuntu 24.04 LTS" },
        arch: kboot_ddd::clip(arch, 15),
        accel: kboot_ddd::clip(eff_accel, 15),
        machine: if arch == "arm64" { if os_kind == "windows" { "virt,highmem=on" } else { "virt" } } else { "q35" },
        cpu: if eff_accel == "hvf" { "host" } else { "max" },
        vcpus: eff_vcpus,
        ram_mb: ram_mb,
        disk_path: kboot_ddd::clip(disk_p[..], 255),
        tpm_enabled: tpm_enabled || os_kind == "windows",
        ssh_port: ssh_port,
        qmp_sock: kboot_ddd::clip(str(dir[..], "/qmp.sock")[..], 255),
        vm_dir: kboot_ddd::clip(dir[..], 255),
        state: "stopped",
        template_path: kboot_ddd::clip(base_template, 255),
        labels: kboot_ddd::clip(labels[..], 255),
        role: kboot_ddd::clip(if role.len > 0 { role } else { "Custom Local Build VM" }, 127),
        idle_timeout_sec: 600,
        ..
    };
    let uerr = build_store::upsert_vm(db, rec);
    if kboot_ddd::is_err(uerr) {
        out.append("{\"ok\":false,\"error\":\"failed persisting new VM\"}");
        return 500;
    }
    out.append("{\"ok\":true,\"vm\":");
    build_store::format_vm_json(rec, out);
    out.push('}');
    return 200;
}

// Clone an existing STOPPED VM into a lightweight CoW overlay VM (instant zero-copy qcow2 backing file).
fn clone_vm_json(db: const kboot_orm::Db&, src_name: const u8[:], new_name: const u8[:],
                 ssh_port: i32, new_dir: const u8[:], out: u8[>..]&) -> i32 {
    var src = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, src_name, src) {
        out.append("{\"ok\":false,\"error\":\"source VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, src);
    let fsm = to_fsm(src);
    if !vm_fsm_ctx::can_snapshot(fsm) {
        out.append("{\"ok\":false,\"error\":\"source VM must be stopped with 0 active leases before cloning\"}");
        return 409;
    }
    if src.disk_path.len == 0 || !file_exists(src.disk_path[..]) {
        out.append("{\"ok\":false,\"error\":\"source VM disk.qcow2 not found\"}");
        return 400;
    }
    return create_vm_json(db, new_name, src.os[..], src.arch[..], src.accel[..],
                          src.vcpus, src.ram_mb, 40, ssh_port, src.tpm_enabled,
                          new_dir, src.disk_path[..], str("CoW clone of ", src.name[..])[..], out);
}
