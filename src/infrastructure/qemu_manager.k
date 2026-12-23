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
        // Parse cloud-init `user-data` (`- name: <user>`) for imported VMs before falling back to "kact".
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

fn wait_vm_ssh_and_cloud_init(v: const build_store::QemuVmRecord&, timeout_sec: i32,
                              qmp_ok_out: bool&, tcp_ok_out: bool&, ssh_ok_out: bool&,
                              waited_ms_out: i64&, diag_out: u8[>..]&) -> bool {
    qmp_ok_out = false;
    tcp_ok_out = false;
    ssh_ok_out = false;
    waited_ms_out = 0;
    diag_out.clear();

    let eff_timeout_s: i32 = if timeout_sec >= 5 && timeout_sec <= 900 { timeout_sec } else { 180 };
    let eff_timeout_ms: i64 = (eff_timeout_s as! i64) * 1000;
    let t0 = kboot_ddd::now_ms();
    var ssh_bin: u8[>..] = [];
    let has_ssh = env_manager::find_bin("ssh", ssh_bin);
    var ssh_user: u8[>..] = [];
    default_vm_ssh_user(v, "", ssh_user);
    var target: u8[>..] = [];
    if ssh_user.len > 0 { format(target, ssh_user[..], "@127.0.0.1"); } else { target.append("127.0.0.1"); }
    var port_s: u8[>..] = []; format(port_s, v.ssh_port);

    while true {
        waited_ms_out = kboot_ddd::now_ms() - t0;
        if v.pid > 1 && !is_pid_alive(v.pid) {
            diag_out.append("QEMU process exited before becoming ready");
            return false;
        }
        var qst: u8[>..] = [];
        if v.qmp_sock.len > 0 && qemu_qmp::query_status(v.qmp_sock[..], qst) {
            qmp_ok_out = true;
        }
        if v.ssh_port > 0 {
            let fd = net::connect_tcp("127.0.0.1", v.ssh_port, 500);
            if fd > 0 {
                tcp_ok_out = true;
                net::close(fd);
            }
        }
        if qmp_ok_out && tcp_ok_out && has_ssh {
            var sargs: u8[>..] = [];
            k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "BatchMode=yes");
            k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "ConnectTimeout=5");
            k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "StrictHostKeyChecking=no");
            k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "UserKnownHostsFile=/dev/null");
            k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "LogLevel=ERROR");
            k3s_admin::push_arg(sargs, "-p"); k3s_admin::push_arg(sargs, port_s[..]);
            if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
                k3s_admin::push_arg(sargs, "-i"); k3s_admin::push_arg(sargs, v.ssh_key[..]);
            }
            k3s_admin::push_arg(sargs, target[..]);
            if v.os[..] == "windows" {
                k3s_admin::push_arg(sargs, "cmd /c echo KACT_VM_READY");
            } else {
                k3s_admin::push_arg(sargs, "if command -v cloud-init >/dev/null 2>&1; then cloud-init status --wait >/dev/null 2>&1 || true; fi; echo KACT_VM_READY");
            }
            var so: u8[>..] = []; var se: u8[>..] = [];
            let rem_ms = eff_timeout_ms - (kboot_ddd::now_ms() - t0);
            let call_ms: i32 = if rem_ms > 45000 { 45000 } else if rem_ms > 5000 { rem_ms as! i32 } else { 5000 };
            let rc = k3s_admin::run_bin(ssh_bin[..], sargs[..], "", so, se, call_ms);
            if rc == 0 && find(so[..], "KACT_VM_READY") >= 0 {
                ssh_ok_out = true;
                waited_ms_out = kboot_ddd::now_ms() - t0;
                return true;
            }
            diag_out.clear();
            diag_out.append(trim(if se.len > 0 { se[..] } else { so[..] }));
        }
        if (kboot_ddd::now_ms() - t0) >= eff_timeout_ms {
            waited_ms_out = kboot_ddd::now_ms() - t0;
            if diag_out.len == 0 { diag_out.append("timed out waiting for QMP + SSH + cloud-init readiness"); }
            return false;
        }
        sleep_ms(1000);
    }
    return false;
}

fn is_valid_mac_addr(s: const u8[:]) -> bool {
    if s.len != 17 { return false; }
    for i in 17 {
        let c = s[i];
        if (i % 3) == 2 {
            if c != ':' { return false; }
        } else {
            let hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
            if !hex { return false; }
        }
    }
    return true;
}

fn resolve_linux_vm_mac(v: const build_store::QemuVmRecord&, out: u8[>..]&) -> bool {
    out.clear();
    if v.vm_dir.len > 0 {
        let mf = str(v.vm_dir[..], "/mac");
        var raw: u8[>..] = [];
        if file_exists(mf[..]) && read_file(mf[..], raw) {
            let m = trim(raw[..]);
            if is_valid_mac_addr(m) {
                out.append(m);
                return true;
            }
        }
    }
    if v.name[..] == "krun-arm64" { out.append("52:54:00:ac:64:01"); return true; }
    if v.name[..] == "krun-amd64" { out.append("52:54:00:ac:64:02"); return true; }
    return false;
}

fn start_vm_opts(db: const kboot_orm::Db&, name: const u8[:], ram_override_mb: i32,
                 wait_ready: bool, wait_timeout_sec: i32, out: u8[>..]&) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    var fsm = to_fsm(v);
    if fsm.state == vm_fsm_ctx::VM_READY || fsm.state == vm_fsm_ctx::VM_BUSY {
        if wait_ready {
            var qok = false; var tok = false; var sok = false; var wms: i64 = 0; var diag: u8[>..] = [];
            if !wait_vm_ssh_and_cloud_init(v, wait_timeout_sec, qok, tok, sok, wms, diag) {
                format(out, "{\"ok\":false,\"error\":\"VM running but readiness wait failed\",\"qmpReachable\":",
                       if qok { "true" } else { "false" }, ",\"sshTcpReachable\":", if tok { "true" } else { "false" },
                       ",\"sshReady\":false,\"waitedMs\":", wms, ",\"detail\":");
                jesc(out, diag[..]);
                out.push('}');
                return 504;
            }
            format(out, "{\"ok\":true,\"alreadyRunning\":true,\"ready\":true,\"waitedMs\":", wms, ",\"vm\":");
            build_store::format_vm_json(v, out);
            out.push('}');
            return 200;
        }
        out.append("{\"ok\":true,\"alreadyRunning\":true,\"vm\":");
        build_store::format_vm_json(v, out);
        out.push('}');
        return 200;
    }
    if !vm_fsm_ctx::can_start(fsm) {
        out.append("{\"ok\":false,\"error\":\"VM cannot start from current state\"}");
        return 409;
    }

    let eff_ram_mb: i32 = if ram_override_mb >= 512 && ram_override_mb <= 65536 { ram_override_mb } else { v.ram_mb };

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
    let claim = resource_budget_ctx::JobClaim { is_vm: true, vm_already_running: false, ram_mb: eff_ram_mb, cpu_cores: v.vcpus, .. };
    var verdict = resource_budget_ctx::AdmissionVerdict { .. };
    resource_budget_ctx::evaluate_admission(pol, snap, claim, verdict);
    if !verdict.admitted {
        host_metrics::format_budget_rejection_json(pol, tel, active_guest_ram, eff_ram_mb, verdict, out);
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
    var ram_s: u8[>..] = []; format(ram_s, eff_ram_mb);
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
        let win_iso = str(v.vm_dir[..], "/install.iso");
        if file_exists(win_iso[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("media=cdrom,readonly=on,file=", win_iso[..])[..]);
        }
        let virtio_iso = str(v.vm_dir[..], "/virtio-win.iso");
        if file_exists(virtio_iso[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("media=cdrom,readonly=on,file=", virtio_iso[..])[..]);
        }
        let seed_iso = str(v.vm_dir[..], "/seed.iso");
        if file_exists(seed_iso[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("media=cdrom,readonly=on,file=", seed_iso[..])[..]);
        }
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
        if v.cache_disk_path.len > 0 && file_exists(v.cache_disk_path[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("if=virtio,file=", v.cache_disk_path[..], ",format=qcow2,discard=unmap")[..]);
        }
        let seed_iso = str(v.vm_dir[..], "/seed.iso");
        if file_exists(seed_iso[..]) {
            k3s_admin::push_arg(qargs, "-drive");
            k3s_admin::push_arg(qargs, str("if=virtio,file=", seed_iso[..], ",format=raw,readonly=on")[..]);
        }
        var fwd: u8[>..] = []; format(fwd, "user,id=net0,hostfwd=tcp:127.0.0.1:", v.ssh_port, "-:22");
        k3s_admin::push_arg(qargs, "-netdev"); k3s_admin::push_arg(qargs, fwd[..]);
        var nic: u8[>..] = [];
        nic.append("virtio-net-pci,netdev=net0");
        var mac_addr: u8[>..] = [];
        if resolve_linux_vm_mac(v, mac_addr) {
            nic.append(",mac=");
            nic.append(mac_addr[..]);
        }
        k3s_admin::push_arg(qargs, "-device"); k3s_admin::push_arg(qargs, nic[..]);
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
    v.state = if wait_ready { "starting" } else { "ready" };
    v.last_active_ms = kboot_ddd::now_ms();
    let _ = build_store::upsert_vm(db, v);

    if wait_ready {
        var qok = false; var tok = false; var sok = false; var wms: i64 = 0; var diag: u8[>..] = [];
        if !wait_vm_ssh_and_cloud_init(v, wait_timeout_sec, qok, tok, sok, wms, diag) {
            format(out, "{\"ok\":false,\"error\":\"VM started but did not reach SSH + cloud-init ready\",\"qmpReachable\":",
                   if qok { "true" } else { "false" }, ",\"sshTcpReachable\":", if tok { "true" } else { "false" },
                   ",\"sshReady\":false,\"waitedMs\":", wms, ",\"ramMb\":", eff_ram_mb, ",\"detail\":");
            jesc(out, diag[..]);
            out.push('}');
            return 504;
        }
        v.state = "ready";
        v.last_active_ms = kboot_ddd::now_ms();
        let _ = build_store::upsert_vm(db, v);
        format(out, "{\"ok\":true,\"ready\":true,\"waitedMs\":", wms, ",\"effectiveRamMb\":", eff_ram_mb, ",\"vm\":");
        build_store::format_vm_json(v, out);
        out.push('}');
        return 200;
    }

    format(out, "{\"ok\":true,\"effectiveRamMb\":", eff_ram_mb, ",\"vm\":");
    build_store::format_vm_json(v, out);
    out.push('}');
    return 200;
}

fn start_vm(db: const kboot_orm::Db&, name: const u8[:], out: u8[>..]&) -> i32 {
    return start_vm_opts(db, name, 0, false, 0, out);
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
        for _ in 10 {
            if !is_pid_alive(v.pid) { break; }
            sleep_ms(50);
        }
    }
    if is_pid_alive(v.swtpm_pid) {
        var ka: u8[>..] = []; var ps: u8[>..] = []; format(ps, v.swtpm_pid);
        k3s_admin::push_arg(ka, "-15"); k3s_admin::push_arg(ka, ps[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        let _ = k3s_admin::run_bin("/bin/kill", ka[..], "", so, se, 2000);
        for _ in 10 {
            if !is_pid_alive(v.swtpm_pid) { break; }
            sleep_ms(50);
        }
    }
    if v.vm_dir.len > 0 {
        if !is_pid_alive(v.pid) {
            let pid_f = str(v.vm_dir[..], "/qemu.pid");
            if file_exists(pid_f[..]) { let _ = delete_file(pid_f[..]); }
            let qmp_f = str(v.vm_dir[..], "/qmp.sock");
            if file_exists(qmp_f[..]) { let _ = delete_file(qmp_f[..]); }
            if v.qmp_sock.len > 0 && v.qmp_sock[..] != qmp_f[..] && file_exists(v.qmp_sock[..]) {
                let _ = delete_file(v.qmp_sock[..]);
            }
        }
        if !is_pid_alive(v.swtpm_pid) {
            let tpm_pf = str(v.vm_dir[..], "/tpm.pid");
            if file_exists(tpm_pf[..]) { let _ = delete_file(tpm_pf[..]); }
            let tpm_sf = str(v.vm_dir[..], "/tpm.sock");
            if file_exists(tpm_sf[..]) { let _ = delete_file(tpm_sf[..]); }
        }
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
    var ssh_user: u8[>..] = [];
    default_vm_ssh_user(v, "", ssh_user);
    var ssh_tgt: u8[>..] = [];
    if ssh_user.len > 0 { format(ssh_tgt, ssh_user[..], "@127.0.0.1"); } else { ssh_tgt.append("127.0.0.1"); }
    var ssh_cmd: u8[>..] = [];
    if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
        format(ssh_cmd, "ssh -p ", v.ssh_port, " -i ", v.ssh_key[..], " -o StrictHostKeyChecking=no ", ssh_tgt[..]);
    } else {
        format(ssh_cmd, "ssh -p ", v.ssh_port, " -o BatchMode=yes ", ssh_tgt[..]);
    }
    out.append("{\"ok\":true,\"name\":"); jesc(out, v.name[..]);
    out.append(",\"state\":"); jesc(out, v.state[..]);
    out.append(",\"qmpStatus\":"); jesc(out, if qmp_ok { qst[..] } else { "offline" });
    out.append(",\"sshHint\":"); jesc(out, ssh_cmd[..]);
    out.append(",\"kactSshHint\":"); jesc(out, str("kact vm ssh ", v.name[..])[..]);
    out.append(",\"kactCpHint\":"); jesc(out, str("kact vm cp ./file ", v.name[..], ":/tmp/")[..]);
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

// `kact vm logs <name> [--tail N]` — read raw serial console.log tail.
fn vm_logs_text(db: const kboot_orm::Db&, name: const u8[:], tail_lines: i32, out: u8[>..]&) -> i32 {
    out.clear();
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

// `kact vm rm <name> [--purge] [--force]` — remove VM DB record + overlay (and vm_dir on --purge).
// Never deletes shared Layer 0/1 templates or detached cache volumes (use `kact vm gc` for unreferenced templates).
fn rm_vm_json(db: const kboot_orm::Db&, name: const u8[:], purge: bool, force: bool, out: u8[>..]&) -> i32 {
    out.clear();
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    refresh_vm_liveness(db, v);
    let running = v.state[..] == "ready" || v.state[..] == "busy" || v.state[..] == "starting";
    if running || v.active_leases > 0 {
        if !force {
            out.append("{\"ok\":false,\"error\":\"VM is running or has active leases; stop it first or pass --force\"}");
            return 409;
        }
        var stop_out: u8[>..] = [];
        let _ = stop_vm(db, name, true, stop_out);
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

// `kact vm ssh <name> [--user U] [cmd...]` — open interactive SSH or run a command directly inside a VM.
fn vm_ssh_exec(db: const kboot_orm::Db&, name: const u8[:], user_override: const u8[:], cmd_args: const u8[:][:]) -> i32 {
    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, name, v) {
        write_stderr(str("kact vm ssh: VM '", name, "' not found\n"));
        return 1;
    }
    refresh_vm_liveness(db, v);
    if v.state[..] != "ready" && v.state[..] != "busy" {
        write_stderr(str("kact vm ssh: VM '", name, "' is ", v.state[..], " (start it with `kact vm start ", name, " --wait`)\n"));
        return 1;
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
    if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
        k3s_admin::push_arg(argv, "-i"); k3s_admin::push_arg(argv, v.ssh_key[..]);
    }
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=no");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "UserKnownHostsFile=/dev/null");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "LogLevel=ERROR");
    k3s_admin::push_arg(argv, target[..]);
    for i in cmd_args.len {
        k3s_admin::push_arg(argv, cmd_args[i]);
    }
    argv.push(0);

    let h = proc_spawn_ex(argv[..], "", "", true, "", false, false);
    if h < 0 {
        write_stderr("kact vm ssh: failed spawning ssh\n");
        return 1;
    }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}

// `kact vm cp <src> <dst> [--user U]` — copy files to/from a running VM (`<local> <vm>:<remote>` or `<vm>:<remote> <local>`).
fn vm_cp_exec(db: const kboot_orm::Db&, src: const u8[:], dst: const u8[:], user_override: const u8[:]) -> i32 {
    if src.len == 0 || dst.len == 0 {
        write_stderr("Usage: kact vm cp <local> <vm>:<remote>  |  kact vm cp <vm>:<remote> <local>\n");
        return 2;
    }
    let src_col = find(src, ":");
    let dst_col = find(dst, ":");
    let src_is_vm = src_col > 0 && src[0] != '/' && src[0] != '.';
    let dst_is_vm = dst_col > 0 && dst[0] != '/' && dst[0] != '.';
    if src_is_vm == dst_is_vm {
        write_stderr("kact vm cp: exactly one side must be <vm-name>:<remote-path>\n");
        return 2;
    }
    let vm_name = if src_is_vm { src[..src_col] } else { dst[..dst_col] };
    let remote_p = if src_is_vm { src[src_col + 1..] } else { dst[dst_col + 1..] };
    let local_p = if src_is_vm { dst } else { src };

    var v = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, vm_name, v) {
        write_stderr(str("kact vm cp: VM '", vm_name, "' not found\n"));
        return 1;
    }
    refresh_vm_liveness(db, v);
    if v.state[..] != "ready" && v.state[..] != "busy" {
        write_stderr(str("kact vm cp: VM '", vm_name, "' is ", v.state[..], " (start it first)\n"));
        return 1;
    }
    var scp_bin: u8[>..] = [];
    if !env_manager::find_bin("scp", scp_bin) {
        write_stderr("kact vm cp: scp binary not found on host\n");
        return 1;
    }
    var user_b: u8[>..] = [];
    default_vm_ssh_user(v, user_override, user_b);
    var rem_spec: u8[>..] = [];
    if user_b.len > 0 {
        format(rem_spec, user_b[..], "@127.0.0.1:", remote_p);
    } else {
        format(rem_spec, "127.0.0.1:", remote_p);
    }
    var port_s: u8[>..] = []; format(port_s, v.ssh_port);

    var argv: u8[>..] = [];
    k3s_admin::push_arg(argv, scp_bin[..]);
    k3s_admin::push_arg(argv, "-r");
    k3s_admin::push_arg(argv, "-P"); k3s_admin::push_arg(argv, port_s[..]);
    if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
        k3s_admin::push_arg(argv, "-i"); k3s_admin::push_arg(argv, v.ssh_key[..]);
    }
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "StrictHostKeyChecking=no");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "UserKnownHostsFile=/dev/null");
    k3s_admin::push_arg(argv, "-o"); k3s_admin::push_arg(argv, "LogLevel=ERROR");
    if src_is_vm {
        k3s_admin::push_arg(argv, rem_spec[..]);
        k3s_admin::push_arg(argv, local_p);
    } else {
        k3s_admin::push_arg(argv, local_p);
        k3s_admin::push_arg(argv, rem_spec[..]);
    }
    argv.push(0);

    let h = proc_spawn_ex(argv[..], "", "", true, "", false, false);
    if h < 0 {
        write_stderr("kact vm cp: failed spawning scp\n");
        return 1;
    }
    let rc = proc_wait(h);
    proc_close(h);
    return rc;
}
