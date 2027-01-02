// Application Layer: Pure-K SMP MicroVM Lifecycle, Hardware GICv3 Bringup, Actor/Channel MMIO Router,
// PSCI v1.0 Multi-vCPU CPU_ON/CPU_OFF, Live JSON-RPC Control Plane (`kvmm.sock`), Async Virtio I/O,
// and Firecracker-Style SHA-256 MAP_PRIVATE CoW Snapshot/Restore.
// Respects Apple Hypervisor.framework strict per-thread vCPU ownership across all 1..8 vCPUs.

namespace vm_lifecycle;

import std;
import os;
import ffi;
import channel;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.arm64_boot;
import src.domain.hypervisor.fdt_builder;
import src.domain.hypervisor.snapshot;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.hypervisor.pl011_uart;
import src.infrastructure.hypervisor.kernel_loader;
import src.infrastructure.hypervisor.virtio_mmio;
import src.infrastructure.hypervisor.pflash_cfi;
import src.infrastructure.hypervisor.ramfb_png;
import src.infrastructure.hypervisor.fw_cfg;
import src.infrastructure.hypervisor.vtpm2_crb;
import src.infrastructure.hypervisor.pcie_ecam;
import .snapshot_service;
import .ios_vphone_boot;

// Custom KVMM Hypercall (HVC #0 with X0 = 0x86000001) for deterministic guest-requested snapshot pause
const KVMM_HC_SNAPSHOT_PAUSE: u32 = 0x86000001;

// Channel Event Kinds (vCPU worker -> Coordinator)
const EVT_CREATED: i32 = 1;
const EVT_MMIO: i32 = 2;
const EVT_PSCI_CPU_ON: i32 = 3;
const EVT_PSCI_CPU_OFF: i32 = 4;
const EVT_SYSTEM_OFF: i32 = 5;
const EVT_SYSTEM_RESET: i32 = 6;
const EVT_SNAPSHOT_HC: i32 = 7;
const EVT_WFI_STOP: i32 = 8;
const EVT_PAUSED: i32 = 9;
const EVT_REGS_SAVED: i32 = 10;
const EVT_ERROR: i32 = 11;
const EVT_TICK: i32 = 12;

// Channel Command Kinds (Coordinator -> vCPU worker)
const CMD_MMIO_REPLY: i32 = 1;
const CMD_PSCI_REPLY: i32 = 2;
const CMD_START_BOOT: i32 = 3;
const CMD_RESTORE_RUN: i32 = 4;
const CMD_RESTORE_PARK: i32 = 5;
const CMD_RESUME: i32 = 6;
const CMD_SAVE_REGS: i32 = 7;
const CMD_STOP: i32 = 8;

struct VcpuEvent {
    kind: i32 = 0,
    vcpu_idx: u32 = 0,
    is_write: bool = false,
    width: u64 = 0,
    addr: u64 = 0,
    val: u64 = 0,
    aux: u64 = 0,
}

struct VcpuCmd {
    kind: i32 = 0,
    val: u64 = 0,
    aux: u64 = 0,
}

struct VmBootConfig {
    profile: i32 = arm64_boot_ctx::PROFILE_ANDROID_GKI,
    vcpu_count: u32 = 1,
    ram_mb: u64 = 512,
    kernel_path: u8[..255] = "",
    ramdisk_path: u8[..255] = "",
    disk_path: u8[..255] = "",
    disk_rw: bool = false,
    disk1_rw_path: u8[..255] = "",
    disk2_ro_path: u8[..255] = "",
    devicetree_path: u8[..255] = "",
    bootargs: u8[..511] = "console=ttyAMA0 earlycon=pl011,0x09000000 root=/dev/vda rw",
    raw_kernel: bool = false,
    echo_uart: bool = true,
    max_exits: u64 = 0,          // 0 = unlimited
    max_ms: u64 = 15000,         // 0 = unlimited (daemon mode)
    stop_on_wfi: bool = false,
    stop_marker: u8[..127] = "",
    snapshot_out: u8[..255] = "",
    restore_from: u8[..255] = "",
    ctl_socket: u8[..255] = "",
    vsock_socket: u8[..255] = "",
    uart_log_path: u8[..255] = "",
    pidfile_path: u8[..255] = "",
    daemon: bool = false,
    net_enabled: bool = false,
    share0_tag: u8[..35] = "",
    share0_dir: u8[..255] = "",
    share0_ro: bool = false,
    share1_tag: u8[..35] = "",
    share1_dir: u8[..255] = "",
    share1_ro: bool = true,
    uefi_code_path: u8[..255] = "",
    uefi_vars_path: u8[..255] = "",
    vtpm_state_path: u8[..255] = "",
    iso_path: u8[..255] = "",
    tso_enabled: bool = false,
}

struct VmRunReport {
    ok: bool = false,
    exit_reason: u8[..63] = "",
    exits_total: u64 = 0,
    mmio_exits: u64 = 0,
    psci_exits: u64 = 0,
    sysreg_exits: u64 = 0,
    wfi_exits: u64 = 0,
    setup_us: u64 = 0,
    run_us: u64 = 0,
    uart_bytes: i64 = 0,
    kmob_frames: u64 = 0,
    gpu_flushes: u64 = 0,
    nvme_cmds: u64 = 0,
    vtpm_cmds: u64 = 0,
    ramfb_configured: bool = false,
    tso_active: bool = false,
    vcpus_online: u32 = 1,
    snapshot_saved: bool = false,
    marker_hit: bool = false,
    err_msg: u8[..255] = "",
}

fn contains_sub(hay: const u8[:], needle: const u8[:]) -> bool {
    if needle.len == 0 { return false; }
    if needle.len > hay.len { return false; }
    let lim = hay.len - needle.len + 1;
    for i in lim {
        if hay[i..(i + needle.len)] == needle { return true; }
    }
    return false;
}

fn extract_json_field(raw: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let pat = str("\"", key, "\"");
    if raw.len < pat.len + 3 { return false; }
    for i in (raw.len - pat.len - 2) {
        if raw[i..(i + pat.len)] == pat[..] {
            var p = i + pat.len;
            while p < raw.len && (raw[p] == ' ' || raw[p] == 9) { p += 1; }
            if p >= raw.len || raw[p] != ':' { continue; }
            p += 1;
            while p < raw.len && (raw[p] == ' ' || raw[p] == 9) { p += 1; }
            if p >= raw.len || raw[p] != '"' { continue; }
            p += 1;
            while p < raw.len && raw[p] != '"' {
                if raw[p] == '\\' && p + 1 < raw.len { p += 1; }
                out.push(raw[p]);
                p += 1;
            }
            return out.len > 0;
        }
    }
    return false;
}

fn probe_doctor_json(out: u8[>..]&) -> bool {
    out.clear();
    var caps_b: u8[64] = [0; 64];
    let rc = hv_backend::hv_probe_caps(ffi::slice_ptr(caps_b[..]));
    let ok = rc == 0;
    let c0 = arm64_boot_ctx::read_u64_le(caps_b[..], 0);
    let c1 = arm64_boot_ctx::read_u64_le(caps_b[..], 8);
    let c2 = arm64_boot_ctx::read_u64_le(caps_b[..], 16);
    let c3 = arm64_boot_ctx::read_u64_le(caps_b[..], 24);
    let c4 = arm64_boot_ctx::read_u64_le(caps_b[..], 32);
    let c5 = arm64_boot_ctx::read_u64_le(caps_b[..], 40);
    let c6 = arm64_boot_ctx::read_u64_le(caps_b[..], 48);
    let c7 = arm64_boot_ctx::read_u64_le(caps_b[..], 56);
    out.append("{\"ok\":");
    out.append(if ok { "true" } else { "false" });
    out.append(",\"engine\":\"kvmm\",\"backend\":\"");
    var hos: u8[>..] = [];
    let _ = host_os(hos);
    out.append(if hos[..] == "linux" { "kvm" } else { "apple-hypervisor-framework" });
    out.append("\",\"max_vcpus\":"); out.append(str(c0)[..]);
    out.append(",\"max_ipa_bits\":"); out.append(str(c1)[..]);
    out.append(",\"el2_supported\":"); out.append(if c2 != 0 { "true" } else { "false" });
    out.append(",\"gic_dist_size\":"); out.append(str(c3)[..]);
    out.append(",\"gic_redist_size\":"); out.append(str(c4)[..]);
    out.append(",\"spi_base\":"); out.append(str(c5)[..]);
    out.append(",\"spi_count\":"); out.append(str(c6)[..]);
    out.append(",\"host_page_size\":"); out.append(str(c7)[..]);
    out.append(",\"features\":[\"smp\",\"gicv3\",\"gicv3-msi\",\"pcie-ecam\",\"nvme-1.4\",\"xhci-hid\",\"vtpm2-crb\",\"acpi-6.4\",\"uefi-pflash\",\"ramfb-png\",\"hardware-tso\",\"virtio-blk\",\"virtio-vsock\",\"virtio-fs\",\"virtio-net\",\"virtio-rng\",\"cow-snapshot-v2-sha256\"]");
    if !ok {
        out.append(",\"hv_error\":"); out.append(str(rc)[..]);
    }
    out.append("}");
    return ok;
}

fn mask_mmio_val(v: u64, width: u64) -> u64 {
    if width == 1 { return v & 0xFF; }
    if width == 2 { return v & 0xFFFF; }
    if width == 4 { return v & 0xFFFFFFFF; }
    return v;
}

fn sign_extend_val(v: u64, width: u64) -> u64 {
    let m = mask_mmio_val(v, width);
    if width == 1 && (m & 0x80) != 0 { return m | 0xFFFFFFFFFFFFFF00; }
    if width == 2 && (m & 0x8000) != 0 { return m | 0xFFFFFFFFFFFF0000; }
    if width == 4 && (m & 0x80000000) != 0 { return m | 0xFFFFFFFF00000000; }
    return m;
}

fn clip_str63(s: const u8[:]) -> u8[..63] {
    var out: u8[..63] = "";
    let n = min(s.len, 63);
    for i in n { out.push(s[i]); }
    return out;
}

fn clip_str255(s: const u8[:]) -> u8[..255] {
    var out: u8[..255] = "";
    let n = min(s.len, 255);
    for i in n { out.push(s[i]); }
    return out;
}

// Per-vCPU OS Thread Worker (100% Apple HVF per-thread affinity compliant: create, run, save, restore, destroy all happen on this thread!)
thread_fn vcpu_worker(
    idx: u32,
    stop_on_wfi: bool,
    tso_enabled: bool,
    evt_ch: channel::Channel<VcpuEvent>,
    cmd_ch: channel::Channel<VcpuCmd>,
    reg_in_ch: channel::ByteChannel,
    reg_out_ch: channel::ByteChannel
) {
    let crc = hv_backend::hv_vcpu_create(idx);
    if crc != 0 {
        let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_ERROR, vcpu_idx: idx, val: crc as u64, .. });
        return;
    }
    defer { let _ = hv_backend::hv_vcpu_destroy(idx); }
    var tso_ok: u64 = 0;
    if tso_enabled {
        if hv_backend::hv_vcpu_set_tso(idx, 1) == 0 && hv_backend::hv_vcpu_get_tso(idx) == 1 {
            tso_ok = 1;
        }
    }
    let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_CREATED, vcpu_idx: idx, aux: tso_ok, .. });

    var exit4_b: u8[32] = [0; 32];
    var running = false;
    var local_exits: u64 = 0;
    var consec_wfi: u32 = 0;

    while true {
        if !running {
            let cmd, ok = channel::recv_blocking<VcpuCmd>(cmd_ch);
            if !ok || cmd.kind == CMD_STOP { return; }
            if cmd.kind == CMD_START_BOOT {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, cmd.aux);
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X1, 0);
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X2, 0);
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X3, 0);
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, cmd.val);
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_CPSR, arm64_boot_ctx::ARM64_PSTATE_EL1H_DAIF);
                let _ = hv_backend::hv_vcpu_set_sys_reg(idx, hv_backend::SYS_SCTLR_EL1, 0x30C50838);
                running = true;
            } else if cmd.kind == CMD_RESTORE_RUN || cmd.kind == CMD_RESTORE_PARK {
                var rbuf: u8[>..] = [];
                while channel::try_recv(reg_in_ch, rbuf) != 1 { sleep_ms(1); }
                if rbuf.len == 1280 {
                    let _ = hv_backend::hv_vcpu_restore_regs64(idx, ffi::slice_ptr(rbuf[..]));
                }
                if tso_enabled { let _ = hv_backend::hv_vcpu_set_tso(idx, 1); }
                if cmd.kind == CMD_RESTORE_RUN { running = true; }
            } else if cmd.kind == CMD_RESUME {
                running = true;
            } else if cmd.kind == CMD_SAVE_REGS {
                var sbuf: u8[1280] = [0; 1280];
                let _ = hv_backend::hv_vcpu_save_regs64(idx, ffi::slice_ptr(sbuf[..]));
                let _ = channel::try_send(reg_out_ch, sbuf[..]);
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_REGS_SAVED, vcpu_idx: idx, .. });
            }
            continue;
        }

        // Check for non-blocking stop/pause command before re-entering guest
        let pre_cmd, pre_st = channel::try_recv<VcpuCmd>(cmd_ch);
        if pre_st == 1 {
            if pre_cmd.kind == CMD_STOP { return; }
            if pre_cmd.kind == CMD_SAVE_REGS {
                running = false;
                var sbuf: u8[1280] = [0; 1280];
                let _ = hv_backend::hv_vcpu_save_regs64(idx, ffi::slice_ptr(sbuf[..]));
                let _ = channel::try_send(reg_out_ch, sbuf[..]);
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_REGS_SAVED, vcpu_idx: idx, .. });
                continue;
            }
        }

        let rrc = hv_backend::hv_vcpu_run(idx, ffi::slice_ptr(exit4_b[..]));
        if rrc != 0 {
            let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_ERROR, vcpu_idx: idx, val: rrc as u64, aux: local_exits, .. });
            running = false;
            continue;
        }
        local_exits += 1;

        let reason = arm64_boot_ctx::read_u64_le(exit4_b[..], 0);
        let syndrome = arm64_boot_ctx::read_u64_le(exit4_b[..], 8);
        let ipa = arm64_boot_ctx::read_u64_le(exit4_b[..], 24);

        if reason == hv_backend::HV_EXIT_VTIMER {
            consec_wfi = 0;
            let _ = hv_backend::hv_vcpu_set_vtimer_mask(idx, 0);
            if local_exits >= 256 {
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_TICK, vcpu_idx: idx, aux: local_exits, .. });
                local_exits = 0;
            }
            continue;
        }
        if reason == hv_backend::HV_EXIT_CANCELED {
            consec_wfi = 0;
            running = false;
            let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_PAUSED, vcpu_idx: idx, aux: local_exits, .. });
            local_exits = 0;
            continue;
        }
        if reason != hv_backend::HV_EXIT_EXCEPTION {
            running = false;
            let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_ERROR, vcpu_idx: idx, val: reason, aux: local_exits, .. });
            local_exits = 0;
            continue;
        }

        let ec = arm64_boot_ctx::extract_ec(syndrome);
        var pc: u64 = 0;
        let _ = hv_backend::hv_vcpu_get_reg(idx, hv_backend::REG_PC, pc);

        if ec == arm64_boot_ctx::EC_DATA_ABORT_LOWER {
            consec_wfi = 0;
            let isv, is_write, width, srt, sse = arm64_boot_ctx::decode_data_abort(syndrome);
            if !isv {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, pc + 4);
                continue;
            }
            var wval: u64 = 0;
            if is_write && srt < 31 {
                let _ = hv_backend::hv_vcpu_get_reg(idx, srt as u32, wval);
            }
            let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent {
                kind: EVT_MMIO, vcpu_idx: idx, is_write: is_write, width: width, addr: ipa, val: wval, aux: local_exits,
            });
            local_exits = 0;
            let rep, rok = channel::recv_blocking<VcpuCmd>(cmd_ch);
            if !rok || rep.kind == CMD_STOP { return; }
            if !is_write && srt < 31 {
                let rv = if sse { sign_extend_val(rep.val, width) } else { mask_mmio_val(rep.val, width) };
                let _ = hv_backend::hv_vcpu_set_reg(idx, srt as u32, rv);
            }
            let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, pc + 4);
            if rep.kind == CMD_RESTORE_PARK {
                running = false;
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_PAUSED, vcpu_idx: idx, .. });
            }
            continue;
        }

        if ec == arm64_boot_ctx::EC_HVC64 || ec == arm64_boot_ctx::EC_SMC64 {
            consec_wfi = 0;
            var x0: u64 = 0;
            let _ = hv_backend::hv_vcpu_get_reg(idx, hv_backend::REG_X0, x0);
            let fid = (x0 & 0xFFFFFFFF) as u32;
            if ec == arm64_boot_ctx::EC_SMC64 {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, pc + 4);
            }
            if fid == KVMM_HC_SNAPSHOT_PAUSE {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0);
                running = false;
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_SNAPSHOT_HC, vcpu_idx: idx, aux: local_exits, .. });
                local_exits = 0;
                continue;
            }
            let act = arm64_boot_ctx::classify_psci(fid);
            if act == arm64_boot_ctx::PSCI_ACT_VERSION {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0x00010000);
            } else if act == arm64_boot_ctx::PSCI_ACT_FEATURES {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0);
            } else if act == arm64_boot_ctx::PSCI_ACT_MIGRATE_INFO {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 2);
            } else if act == arm64_boot_ctx::PSCI_ACT_AFFINITY_INFO {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0);
            } else if act == arm64_boot_ctx::PSCI_ACT_CPU_ON {
                var target_mpidr: u64 = 0;
                var entry_pc: u64 = 0;
                var ctx_id: u64 = 0;
                let _ = hv_backend::hv_vcpu_get_reg(idx, hv_backend::REG_X1, target_mpidr);
                let _ = hv_backend::hv_vcpu_get_reg(idx, hv_backend::REG_X2, entry_pc);
                let _ = hv_backend::hv_vcpu_get_reg(idx, hv_backend::REG_X3, ctx_id);
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent {
                    kind: EVT_PSCI_CPU_ON, vcpu_idx: idx, addr: entry_pc, val: target_mpidr, aux: ctx_id, ..
                });
                let rep, rok = channel::recv_blocking<VcpuCmd>(cmd_ch);
                if !rok || rep.kind == CMD_STOP { return; }
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, rep.val);
            } else if act == arm64_boot_ctx::PSCI_ACT_CPU_OFF {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0);
                running = false;
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_PSCI_CPU_OFF, vcpu_idx: idx, aux: local_exits, .. });
                local_exits = 0;
            } else if act == arm64_boot_ctx::PSCI_ACT_SYSTEM_OFF || act == arm64_boot_ctx::PSCI_ACT_SYSTEM_RESET {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0);
                running = false;
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent {
                    kind: if act == arm64_boot_ctx::PSCI_ACT_SYSTEM_OFF { EVT_SYSTEM_OFF } else { EVT_SYSTEM_RESET },
                    vcpu_idx: idx, aux: local_exits, ..
                });
                local_exits = 0;
            } else {
                let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_X0, 0xFFFFFFFFFFFFFFFF);
            }
            continue;
        }

        if ec == arm64_boot_ctx::EC_WFI_WFE {
            let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, pc + 4);
            if stop_on_wfi {
                running = false;
                let _ = channel::send_blocking<VcpuEvent>(evt_ch, VcpuEvent { kind: EVT_WFI_STOP, vcpu_idx: idx, aux: local_exits, .. });
                local_exits = 0;
                continue;
            }
            consec_wfi += 1;
            if consec_wfi >= 4 { sleep_ms(1); }
            continue;
        }

        if ec == arm64_boot_ctx::EC_SYSREG {
            consec_wfi = 0;
            let is_read = (syndrome & 1) != 0;
            let rt = ((syndrome >> 5) & 31) as u32;
            let crn = (syndrome >> 10) & 0xF;
            let crm = (syndrome >> 1) & 0xF;
            let op2 = (syndrome >> 17) & 7;
            if is_read && rt < 31 {
                var sval: u64 = 0;
                // PMCCNTR_EL0 (CRn=9, CRm=13, op2=0) -> live monotonic cycle counter for Windows bootmgfw/ntoskrnl
                if crn == 9 && crm == 13 && op2 == 0 {
                    sval = hv_backend::monotonic_ns();
                } else if crn == 9 && crm == 12 && op2 == 0 {
                    // PMCR_EL0: 6 event counters (N=6 << 11) | E=1
                    sval = (6 << 11) | 1;
                }
                let _ = hv_backend::hv_vcpu_set_reg(idx, rt, sval);
            }
            let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, pc + 4);
            continue;
        }

        let _ = hv_backend::hv_vcpu_set_reg(idx, hv_backend::REG_PC, pc + 4);
    }
}

fn pause_all_running(
    ncpus: u32,
    running_mask: u32&,
    evt_ch: channel::Channel<VcpuEvent>,
    cmd_chs: const channel::Channel<VcpuCmd>[:]
) {
    if running_mask == 0 { return; }
    let _ = hv_backend::hv_vcpus_exit_all(ncpus);
    var tries: i32 = 0;
    while running_mask != 0 && tries < 2000 {
        let ev, st = channel::try_recv<VcpuEvent>(evt_ch);
        if st == 1 {
            if ev.kind == EVT_PAUSED || ev.kind == EVT_PSCI_CPU_OFF || ev.kind == EVT_SYSTEM_OFF ||
               ev.kind == EVT_SYSTEM_RESET || ev.kind == EVT_SNAPSHOT_HC || ev.kind == EVT_WFI_STOP || ev.kind == EVT_ERROR {
                running_mask &= ~(1 << ev.vcpu_idx);
            } else if ev.kind == EVT_MMIO {
                // Reply with park directive so vCPU immediately pauses cleanly
                let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ev.vcpu_idx], VcpuCmd { kind: CMD_RESTORE_PARK, val: 0, .. });
            } else if ev.kind == EVT_PSCI_CPU_ON {
                let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ev.vcpu_idx], VcpuCmd { kind: CMD_PSCI_REPLY, val: 0xFFFFFFFFFFFFFFFF, .. });
                let _ = hv_backend::hv_vcpus_exit_all(ncpus);
            }
        } else {
            let _ = hv_backend::hv_vcpus_exit_all(ncpus);
            sleep_ms(1);
            tries += 1;
        }
    }
}

fn collect_all_vcpu_regs(
    ncpus: u32,
    evt_ch: channel::Channel<VcpuEvent>,
    cmd_chs: const channel::Channel<VcpuCmd>[:],
    reg_out_chs: const channel::ByteChannel[:],
    concat_out: u8[>..]&
) -> bool {
    concat_out.clear();
    for ci in ncpus {
        let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ci], VcpuCmd { kind: CMD_SAVE_REGS, .. });
    }
    var saved: u32 = 0;
    var tries: i32 = 0;
    while saved < ncpus && tries < 2000 {
        let ev, st = channel::try_recv<VcpuEvent>(evt_ch);
        if st == 1 && ev.kind == EVT_REGS_SAVED { saved += 1; }
        else { sleep_ms(1); tries += 1; }
    }
    if saved < ncpus { return false; }
    for ci in ncpus {
        var rbuf: u8[>..] = [];
        if channel::try_recv(reg_out_chs[ci], rbuf) != 1 || rbuf.len != 1280 { return false; }
        concat_out.append(rbuf[..]);
    }
    return true;
}

fn run_vm(cfg: const VmBootConfig&, report: VmRunReport&, uart_log_out: u8[>..]&) -> bool {
    uart_log_out.clear();
    hv_backend::install_signals();

    if cfg.daemon {
        var pf_c: u8[>..] = [];
        var lf_c: u8[>..] = [];
        hv_backend::cstr_buf(cfg.pidfile_path[..], pf_c);
        hv_backend::cstr_buf(cfg.uart_log_path[..], lf_c);
        let drc = hv_backend::daemonize_raw(ffi::slice_ptr(pf_c[..]), ffi::slice_ptr(lf_c[..]));
        if drc != 0 {
            report.err_msg = clip_str255(str("daemonize failed: ", drc)[..]);
            return false;
        }
    } else if cfg.pidfile_path.len > 0 {
        let _ = os::write_file(cfg.pidfile_path[..], str(hv_backend::host_getpid(), "\n")[..]);
    }

    let t_start = hv_backend::monotonic_ns();
    let is_restore = cfg.restore_from.len > 0;

    // 1. Probe host hardware virtualization & GICv3 region requirements
    var caps_b: u8[64] = [0; 64];
    let prc = hv_backend::hv_probe_caps(ffi::slice_ptr(caps_b[..]));
    if prc != 0 {
        report.err_msg = clip_str255(str("HV unavailable (code=", prc, ", ensure com.apple.security.hypervisor entitlement)")[..]);
        return false;
    }
    let cap_dist = arm64_boot_ctx::read_u64_le(caps_b[..], 24);
    let cap_redist = arm64_boot_ctx::read_u64_le(caps_b[..], 32);
    let gic_dist_sz = if cap_dist > 0 { cap_dist } else { mem_map_ctx::GIC_DIST_SIZE };
    let gic_redist_sz = if cap_redist > 0 { cap_redist } else { mem_map_ctx::GIC_REDIST_SIZE };

    // 2. Resolve configuration (cold boot vs CoW snapshot restore)
    var snap_raw: u8[>..] = [];
    var snap_meta = snapshot_service::SnapshotMeta {};
    var ram_size = mem_map_ctx::clamp_ram_size(cfg.ram_mb);
    var ncpus = mem_map_ctx::clamp_vcpu_count(cfg.vcpu_count);
    var prof = if cfg.profile >= 0 && cfg.profile <= 3 { cfg.profile } else { arm64_boot_ctx::PROFILE_ANDROID_GKI };
    var granule = arm64_boot_ctx::profile_ipa_granule(prof);
    let uefi_mode = cfg.uefi_code_path.len > 0 || prof == arm64_boot_ctx::PROFILE_WINDOWS_ARM64;
    let vtpm_enabled = cfg.vtpm_state_path.len > 0 || prof == arm64_boot_ctx::PROFILE_WINDOWS_ARM64;
    let ipa_bits = if uefi_mode { 40 } else { arm64_boot_ctx::profile_ipa_bits(prof) };
    let gic_redist_base: u64 = if mem_map_ctx::GIC_REDIST_BASE + gic_redist_sz <= mem_map_ctx::UART_PL011_BASE {
        mem_map_ctx::GIC_REDIST_BASE
    } else if uefi_mode && mem_map_ctx::GIC_REDIST_UEFI_BASE + gic_redist_sz <= mem_map_ctx::GIC_REDIST_HIGH_BASE {
        mem_map_ctx::GIC_REDIST_UEFI_BASE
    } else {
        mem_map_ctx::GIC_REDIST_HIGH_BASE
    };

    if is_restore {
        var serr: u8[>..] = [];
        if !snapshot_service::load_snapshot_file(cfg.restore_from[..], snap_raw, snap_meta, serr) {
            report.err_msg = clip_str255(serr[..]);
            return false;
        }
        ram_size = snap_meta.ram_size;
        ncpus = mem_map_ctx::clamp_vcpu_count(snap_meta.vcpu_count);
        prof = snap_meta.profile as i32;
        granule = snap_meta.granule;
    }

    // 3. Create VM with matching IPA size (40-bit for Windows/UEFI PCIe ECAM, 36-bit for compact Linux) & granule
    let vm_rc = hv_backend::hv_vm_create(ipa_bits, if granule == 4096 { 1 } else { 0 });
    if vm_rc != 0 {
        report.err_msg = clip_str255(str("hv_vm_create failed: ", vm_rc)[..]);
        return false;
    }
    defer { let _ = hv_backend::hv_vm_destroy(); }

    // 4. Allocate guest RAM (fresh anonymous allocation OR instant MAP_PRIVATE CoW snapshot mmap)
    var ram = hv_backend::GuestRam { size: ram_size };
    if is_restore {
        let mem_path = str(cfg.restore_from[..], ".mem");
        var mem_c: u8[>..] = [];
        hv_backend::cstr_buf(mem_path[..], mem_c);
        ram.hva = hv_backend::hv_ram_mmap_cow(ffi::slice_ptr(mem_c[..]), ram_size);
        ram.is_cow_mmap = true;
    } else {
        ram.hva = hv_backend::hv_ram_alloc(ram_size);
        ram.is_cow_mmap = false;
    }
    if ram.hva == 0 {
        report.err_msg = clip_str255("failed to allocate/mmap guest RAM");
        return false;
    }
    defer { hv_backend::hv_ram_free(ram.hva, ram.size, if ram.is_cow_mmap { 1 } else { 0 }); }

    let map_rc = hv_backend::hv_vm_map(ram.hva, mem_map_ctx::RAM_BASE, ram.size, hv_backend::HV_MEM_RWX);
    if map_rc != 0 {
        report.err_msg = clip_str255(str("hv_vm_map failed: ", map_rc)[..]);
        return false;
    }
    defer { let _ = hv_backend::hv_vm_unmap(mem_map_ctx::RAM_BASE, ram.size); }

    // 5. Create native hardware GICv3 (+ Hardware GICv3 MSI Frame when PCIe/UEFI active) BEFORE creating vCPUs
    let gic_rc = if uefi_mode {
        hv_backend::hv_gic_create(
            mem_map_ctx::GIC_DIST_BASE, gic_redist_base,
            mem_map_ctx::GIC_MSI_BASE, mem_map_ctx::GIC_MSI_SPI_BASE, mem_map_ctx::GIC_MSI_SPI_COUNT
        )
    } else {
        hv_backend::hv_gic_create(mem_map_ctx::GIC_DIST_BASE, gic_redist_base, 0, 0, 0)
    };
    if gic_rc != 0 {
        report.err_msg = clip_str255(str("hv_gic_create failed: ", gic_rc)[..]);
        return false;
    }

    // 6. Initialize Virtual Devices (PL011 UART + Virtio-MMIO + UEFI PFlash/fw_cfg/vTPM2/PCIe NVMe/xHCI)
    var uart = pl011_uart::Pl011State { echo_stdout: cfg.echo_uart && !cfg.daemon };
    var bus = virtio_mmio::VirtioBus {};
    virtio_mmio::init_bus(
        bus,
        if uefi_mode { "" } else { cfg.disk_path[..] }, cfg.disk_rw,
        cfg.disk1_rw_path[..], cfg.disk2_ro_path[..],
        cfg.vsock_socket[..], cfg.net_enabled,
        cfg.share0_tag[..], cfg.share0_dir[..], cfg.share0_ro,
        cfg.share1_tag[..], cfg.share1_dir[..], cfg.share1_ro
    );
    defer { virtio_mmio::close_bus(bus); }

    var pf0 = pflash_cfi::PflashState {};
    var pf1 = pflash_cfi::PflashState {};
    var fwcfg = fw_cfg::FwCfgState {};
    var vtpm = vtpm2_crb::Vtpm2State {};
    var pcie = pcie_ecam::PcieComplex {};
    defer {
        pflash_cfi::close_flash(pf0);
        pflash_cfi::close_flash(pf1);
        pcie_ecam::close_pcie(pcie);
        vtpm2_crb::persist_vtpm2(vtpm);
    }

    if uefi_mode {
        var ferr: u8[>..] = [];
        if cfg.uefi_code_path.len == 0 || !pflash_cfi::init_flash(pf0, cfg.uefi_code_path[..], true, mem_map_ctx::PFLASH0_BASE, true, ferr) {
            report.err_msg = clip_str255(if ferr.len > 0 { ferr[..] } else { "missing --uefi-code PATH for UEFI/Windows profile" });
            return false;
        }
        if cfg.uefi_vars_path.len > 0 {
            if !pflash_cfi::init_flash(pf1, cfg.uefi_vars_path[..], false, mem_map_ctx::PFLASH1_BASE, true, ferr) {
                report.err_msg = clip_str255(ferr[..]);
                return false;
            }
        }
        if vtpm_enabled {
            vtpm2_crb::init_vtpm2(vtpm, cfg.vtpm_state_path[..]);
        }
        fw_cfg::init_fw_cfg(fwcfg, ncpus, gic_redist_base, gic_redist_sz, true, vtpm_enabled);
        let net_slot: i32 = if cfg.net_enabled { 7 } else { -1 };
        let vsock_slot: i32 = if cfg.vsock_socket.len > 0 { 4 } else { -1 };
        let iso_p = if cfg.iso_path.len > 0 { cfg.iso_path[..] } else { cfg.disk2_ro_path[..] };
        if !pcie_ecam::init_pcie(pcie, cfg.disk_path[..], cfg.disk_rw, iso_p, net_slot, vsock_slot) {
            report.err_msg = clip_str255("failed to initialize Pure-K PCIe NVMe 1.4 controller");
            return false;
        }
    }

    // 7. Spawn `ncpus` dedicated per-vCPU OS threads (honors Apple HVF thread affinity)
    let evt_ch = channel::open<VcpuEvent>(128, 128);
    var cmd_chs: channel::Channel<VcpuCmd>[8] = [channel::Channel<VcpuCmd> { id: 0 }; 8];
    var reg_in_chs: channel::ByteChannel[8] = [channel::ByteChannel { id: 0 }; 8];
    var reg_out_chs: channel::ByteChannel[8] = [channel::ByteChannel { id: 0 }; 8];
    var tids: i64[8] = [-1; 8];

    defer {
        let _ = hv_backend::hv_vcpus_exit_all(ncpus);
        for ci in ncpus {
            if cmd_chs[ci].id > 0 {
                let _ = channel::try_send<VcpuCmd>(cmd_chs[ci], VcpuCmd { kind: CMD_STOP, .. });
            }
            if tids[ci] >= 0 { thread_wait(tids[ci]); }
            if cmd_chs[ci].id > 0 { channel::close<VcpuCmd>(cmd_chs[ci]); channel::release<VcpuCmd>(cmd_chs[ci]); }
            if reg_in_chs[ci].id > 0 { channel::close(reg_in_chs[ci]); channel::release(reg_in_chs[ci]); }
            if reg_out_chs[ci].id > 0 { channel::close(reg_out_chs[ci]); channel::release(reg_out_chs[ci]); }
        }
        channel::close<VcpuEvent>(evt_ch); channel::release<VcpuEvent>(evt_ch);
    }

    var tso_all_ok = cfg.tso_enabled;
    for ci in ncpus {
        cmd_chs[ci] = channel::open<VcpuCmd>(16, 64);
        reg_in_chs[ci] = channel::open_bytes(4, 2048);
        reg_out_chs[ci] = channel::open_bytes(4, 2048);
        tids[ci] = thread_spawn(vcpu_worker, ci, cfg.stop_on_wfi, cfg.tso_enabled, evt_ch, cmd_chs[ci], reg_in_chs[ci], reg_out_chs[ci]);
        // Wait for vCPU `ci` to finish hv_vcpu_create + MPIDR_EL1 before spawning `ci + 1` so Apple HVF
        // deterministically maps GICv3 Redistributor slot `ci` to vCPU `ci` (prevents PPI 27 misrouting).
        let ev, ok = channel::recv_blocking<VcpuEvent>(evt_ch);
        if !ok || ev.kind != EVT_CREATED {
            report.err_msg = clip_str255(str("hv_vcpu_create failed for vcpu ", ci, " (code=", ev.val, ")")[..]);
            return false;
        }
        if cfg.tso_enabled && ev.aux == 0 { tso_all_ok = false; }
    }
    report.tso_active = tso_all_ok;

    // 8. Stage Boot Payload or Restore Snapshot State
    var vm_state = snapshot_ctx::VM_STATE_CONFIGURED;
    var online_mask: u32 = 1;
    var running_mask: u32 = 0;
    var boot_entry: u64 = 0;
    var boot_x0: u64 = 0;

    if is_restore {
        var rerr: u8[>..] = [];
        if !snapshot_service::apply_snapshot_gic_and_bus(snap_raw[..], snap_meta, vm_state, 0, bus, rerr) {
            report.err_msg = clip_str255(rerr[..]);
            return false;
        }
        uart.imsc = snap_meta.uart_imsc;
        online_mask = snap_meta.online_mask;
        for ci in ncpus {
            let off = snapshot_ctx::snapshot_vcpu_offset(ci as u64, ncpus as u64) as i64;
            let _ = channel::try_send(reg_in_chs[ci], snap_raw[off..(off + 1280)]);
            let is_on = ((online_mask >> ci) & 1) != 0;
            let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ci], VcpuCmd { kind: if is_on { CMD_RESTORE_RUN } else { CMD_RESTORE_PARK }, .. });
            if is_on { running_mask |= (1 << ci); }
        }
    } else if uefi_mode {
        // UEFI / Windows 11 ARM64 Boot: DTB placed at RAM_BASE (0x4000_0000), vCPU0 enters PFLASH0 at PC = 0x0000_0000!
        var fspec = fdt_builder_ctx::FdtMachineSpec {
            vcpu_count: ncpus,
            ram_size: ram.size,
            gic_dist_size: gic_dist_sz,
            gic_redist_base: gic_redist_base,
            gic_redist_size: gic_redist_sz,
            virtio_count: 0,
            initrd_start: 0,
            initrd_end: 0,
            bootargs: "",
            enable_uefi: true,
            enable_pcie: true,
            enable_vtpm: vtpm_enabled,
        };
        var dtb: u8[>..] = [];
        if !fdt_builder_ctx::build_arm64_virt_dtb(fspec, dtb) {
            report.err_msg = clip_str255("failed to generate ARM64 UEFI FDT");
            return false;
        }
        if !hv_backend::ram_write_bytes(ram, mem_map_ctx::RAM_BASE, dtb[..]) {
            report.err_msg = clip_str255("failed to write UEFI DTB at RAM_BASE");
            return false;
        }
        boot_entry = mem_map_ctx::PFLASH0_BASE;
        boot_x0 = mem_map_ctx::RAM_BASE;
        let _ = channel::send_blocking<VcpuCmd>(cmd_chs[0], VcpuCmd { kind: CMD_START_BOOT, val: boot_entry, aux: boot_x0 });
        running_mask = 1;
    } else if prof == arm64_boot_ctx::PROFILE_IOS_VPHONE {
        var vspec = ios_vphone_boot::IosVphoneSpec {
            kernelcache_path: cfg.kernel_path,
            devicetree_path: cfg.devicetree_path,
        };
        var ierr: u8[>..] = [];
        if !ios_vphone_boot::stage_vphone_payload(ram, vspec, boot_entry, boot_x0, ierr) {
            report.err_msg = clip_str255(ierr[..]);
            return false;
        }
        let _ = channel::send_blocking<VcpuCmd>(cmd_chs[0], VcpuCmd { kind: CMD_START_BOOT, val: boot_entry, aux: boot_x0 });
        running_mask = 1;
    } else {
        var kinfo = kernel_loader::LoadedKernel {};
        var kerr: u8[>..] = [];
        if !kernel_loader::load_kernel_into_ram(ram, cfg.kernel_path[..], cfg.raw_kernel, kinfo, kerr) {
            report.err_msg = clip_str255(kerr[..]);
            return false;
        }
        var rd_start: u64 = 0;
        var rd_end: u64 = 0;
        if !kernel_loader::load_ramdisk_into_ram(ram, cfg.ramdisk_path[..], rd_start, rd_end, kerr) {
            report.err_msg = clip_str255(kerr[..]);
            return false;
        }
        var fspec = fdt_builder_ctx::FdtMachineSpec {
            vcpu_count: ncpus,
            ram_size: ram.size,
            gic_dist_size: gic_dist_sz,
            gic_redist_base: gic_redist_base,
            gic_redist_size: gic_redist_sz,
            virtio_count: bus.slot_count,
            initrd_start: rd_start,
            initrd_end: rd_end,
            bootargs: cfg.bootargs,
        };
        var dtb: u8[>..] = [];
        if !fdt_builder_ctx::build_arm64_virt_dtb(fspec, dtb) {
            report.err_msg = clip_str255("failed to generate ARM64 FDT");
            return false;
        }
        let fdt_gpa = mem_map_ctx::fdt_load_gpa(ram.size);
        if !hv_backend::ram_write_bytes(ram, fdt_gpa, dtb[..]) {
            report.err_msg = clip_str255("failed to write DTB into guest RAM");
            return false;
        }
        boot_entry = kinfo.entry_gpa;
        boot_x0 = fdt_gpa;
        let _ = channel::send_blocking<VcpuCmd>(cmd_chs[0], VcpuCmd { kind: CMD_START_BOOT, val: boot_entry, aux: boot_x0 });
        running_mask = 1;
    }

    // 9. Control Socket Listener (`kvmm.sock` — QMP Replacement)
    var ctl_fd: i32 = -1;
    if cfg.ctl_socket.len > 0 {
        var sc: u8[>..] = [];
        hv_backend::cstr_buf(cfg.ctl_socket[..], sc);
        let lfd = hv_backend::unix_listen_raw(ffi::slice_ptr(sc[..]));
        if lfd >= 0 { ctl_fd = lfd as i32; }
    }
    defer {
        if ctl_fd >= 0 { hv_backend::fd_close(ctl_fd); }
        if cfg.ctl_socket.len > 0 { let _ = os::delete_file(cfg.ctl_socket[..]); }
        if cfg.vsock_socket.len > 0 { let _ = os::delete_file(cfg.vsock_socket[..]); }
        if cfg.pidfile_path.len > 0 { let _ = os::delete_file(cfg.pidfile_path[..]); }
    }

    let t_run_start = hv_backend::monotonic_ns();
    report.setup_us = (t_run_start - t_start) / 1000;
    let deadline_ns: u64 = if cfg.max_ms > 0 { t_run_start + cfg.max_ms * 1000000 } else { 0 };

    // 10. Main Coordinator Event Loop (MMIO + PSCI SMP + Async Virtio I/O + JSON-RPC Control Plane)
    vm_state = snapshot_ctx::VM_STATE_RUNNING;
    var stop_now = false;
    var want_final_snapshot = false;
    var flushed_uart_len: i64 = 0;
    var idle_spins: u32 = 0;
    var bg_tick: u32 = 0;
    var last_mmio_addr: u64 = 0;
    var last_mmio_kind: i32 = 0;
    var last_mmio_w: bool = false;

    while !stop_now {
        if hv_backend::sig_stop_flag() != 0 {
            report.exit_reason = clip_str63("signal_stop");
            break;
        }
        if cfg.max_exits > 0 && report.exits_total >= cfg.max_exits {
            report.exit_reason = clip_str63("max_exits");
            break;
        }
        if deadline_ns > 0 && hv_backend::monotonic_ns() >= deadline_ns {
            report.exit_reason = clip_str63(str("timeout(mmio=", last_mmio_addr, ",k=", last_mmio_kind, ",w=", if last_mmio_w { 1 } else { 0 }, ")")[..]);
            break;
        }

        // Drain pending vCPU events in tight batch
        var handled_any = false;
        for _ in 64 {
            let ev, st = channel::try_recv<VcpuEvent>(evt_ch);
            if st != 1 { break; }
            handled_any = true;
            if ev.kind != EVT_PSCI_CPU_ON {
                report.exits_total += ev.aux;
            }

            if ev.kind == EVT_MMIO {
                report.mmio_exits += 1;
                let kind = mem_map_ctx::classify_mmio_kind(ev.addr, ev.width);
                last_mmio_addr = ev.addr;
                last_mmio_kind = kind;
                last_mmio_w = ev.is_write;
                var rval: u64 = 0;
                if ev.is_write {
                    if kind == mem_map_ctx::MMIO_UART_PL011 {
                        pl011_uart::mmio_write(uart, ev.addr - mem_map_ctx::UART_PL011_BASE, ev.val);
                        if cfg.stop_marker.len > 0 && contains_sub(uart.tx_log[..], cfg.stop_marker[..]) {
                            report.marker_hit = true;
                            report.exit_reason = clip_str63("marker_hit");
                            if cfg.snapshot_out.len > 0 { want_final_snapshot = true; }
                            stop_now = true;
                        }
                    } else if kind == mem_map_ctx::MMIO_VIRTIO_SLOT {
                        let slot, off = mem_map_ctx::virtio_mmio_decode(ev.addr, ev.width);
                        virtio_mmio::mmio_write(bus, ram, slot as u32, off, ev.val);
                    } else if kind == mem_map_ctx::MMIO_PFLASH0 {
                        pflash_cfi::mmio_write(pf0, ev.addr - mem_map_ctx::PFLASH0_BASE, ev.width, ev.val);
                    } else if kind == mem_map_ctx::MMIO_PFLASH1 {
                        pflash_cfi::mmio_write(pf1, ev.addr - mem_map_ctx::PFLASH1_BASE, ev.width, ev.val);
                    } else if kind == mem_map_ctx::MMIO_FW_CFG {
                        fw_cfg::mmio_write(fwcfg, ram, ev.addr - mem_map_ctx::FW_CFG_BASE, ev.width, ev.val);
                    } else if kind == mem_map_ctx::MMIO_VTPM2_CRB {
                        vtpm2_crb::mmio_write(vtpm, ev.addr - mem_map_ctx::VTPM2_CRB_BASE, ev.width, ev.val);
                    } else if kind == mem_map_ctx::MMIO_PCIE_MMIO32 {
                        pcie_ecam::mmio32_write(pcie, bus, ram, ev.addr, ev.width, ev.val);
                    } else if kind == mem_map_ctx::MMIO_PCIE_ECAM {
                        pcie_ecam::ecam_write(pcie, ev.addr - mem_map_ctx::PCIE_ECAM_BASE, ev.width, ev.val);
                    }
                } else {
                    if kind == mem_map_ctx::MMIO_UART_PL011 {
                        rval = pl011_uart::mmio_read(uart, ev.addr - mem_map_ctx::UART_PL011_BASE);
                    } else if kind == mem_map_ctx::MMIO_RTC_PL031 {
                        rval = pl011_uart::pl031_read(ev.addr - mem_map_ctx::RTC_PL031_BASE);
                    } else if kind == mem_map_ctx::MMIO_VIRTIO_SLOT {
                        let slot, off = mem_map_ctx::virtio_mmio_decode(ev.addr, ev.width);
                        rval = virtio_mmio::mmio_read(bus, slot as u32, off);
                    } else if kind == mem_map_ctx::MMIO_PFLASH0 {
                        rval = pflash_cfi::mmio_read(pf0, ev.addr - mem_map_ctx::PFLASH0_BASE, ev.width);
                    } else if kind == mem_map_ctx::MMIO_PFLASH1 {
                        rval = pflash_cfi::mmio_read(pf1, ev.addr - mem_map_ctx::PFLASH1_BASE, ev.width);
                    } else if kind == mem_map_ctx::MMIO_FW_CFG {
                        rval = fw_cfg::mmio_read(fwcfg, ev.addr - mem_map_ctx::FW_CFG_BASE, ev.width);
                    } else if kind == mem_map_ctx::MMIO_VTPM2_CRB {
                        rval = vtpm2_crb::mmio_read(vtpm, ev.addr - mem_map_ctx::VTPM2_CRB_BASE, ev.width);
                    } else if kind == mem_map_ctx::MMIO_PCIE_MMIO32 {
                        rval = pcie_ecam::mmio32_read(pcie, bus, ev.addr, ev.width);
                    } else if kind == mem_map_ctx::MMIO_PCIE_ECAM {
                        rval = pcie_ecam::ecam_read(pcie, ev.addr - mem_map_ctx::PCIE_ECAM_BASE, ev.width);
                    }
                }
                let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ev.vcpu_idx], VcpuCmd { kind: CMD_MMIO_REPLY, val: rval, .. });
                if stop_now { break; }
            } else if ev.kind == EVT_PSCI_CPU_ON {
                report.psci_exits += 1;
                let tgt = (ev.val & 0xFF) as u32;
                var ret_code: u64 = 0xFFFFFFFFFFFFFFFE; // PSCI_INVALID_PARAMS
                if tgt < ncpus {
                    if ((online_mask >> tgt) & 1) != 0 {
                        ret_code = 0xFFFFFFFFFFFFFFFC; // PSCI_ALREADY_ON
                    } else {
                        online_mask |= (1 << tgt);
                        running_mask |= (1 << tgt);
                        let _ = channel::send_blocking<VcpuCmd>(cmd_chs[tgt], VcpuCmd { kind: CMD_START_BOOT, val: ev.addr, aux: ev.aux });
                        ret_code = 0; // PSCI_SUCCESS
                    }
                }
                let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ev.vcpu_idx], VcpuCmd { kind: CMD_PSCI_REPLY, val: ret_code, .. });
            } else if ev.kind == EVT_PSCI_CPU_OFF {
                report.psci_exits += 1;
                online_mask &= ~(1 << ev.vcpu_idx);
                running_mask &= ~(1 << ev.vcpu_idx);
            } else if ev.kind == EVT_SYSTEM_OFF || ev.kind == EVT_SYSTEM_RESET {
                report.psci_exits += 1;
                running_mask &= ~(1 << ev.vcpu_idx);
                report.exit_reason = clip_str63(if ev.kind == EVT_SYSTEM_OFF { "psci_system_off" } else { "psci_system_reset" });
                stop_now = true;
                break;
            } else if ev.kind == EVT_SNAPSHOT_HC {
                running_mask &= ~(1 << ev.vcpu_idx);
                want_final_snapshot = cfg.snapshot_out.len > 0;
                report.exit_reason = clip_str63("snapshot_hypercall");
                stop_now = true;
                break;
            } else if ev.kind == EVT_WFI_STOP {
                report.wfi_exits += 1;
                running_mask &= ~(1 << ev.vcpu_idx);
                report.exit_reason = clip_str63("wfi");
                if cfg.snapshot_out.len > 0 { want_final_snapshot = true; }
                stop_now = true;
                break;
            } else if ev.kind == EVT_ERROR {
                running_mask &= ~(1 << ev.vcpu_idx);
                report.err_msg = clip_str255(str("vcpu ", ev.vcpu_idx, " hv error: ", ev.val)[..]);
                report.exit_reason = clip_str63("hv_error");
                stop_now = true;
                break;
            }
        }
        if stop_now { break; }

        // Stream incremental UART output to console log file if requested
        if cfg.uart_log_path.len > 0 && uart.tx_log.len > flushed_uart_len && (!handled_any || (uart.tx_log.len - flushed_uart_len) >= 256) {
            let _ = os::append_file(cfg.uart_log_path[..], uart.tx_log[flushed_uart_len..]);
            flushed_uart_len = uart.tx_log.len;
        }

        // Poll async Virtio host I/O & control plane:
        //   - every 1ms wake while sleeping (idle_spins >= 4096) for sub-2ms RPC latency,
        //   - periodically during short idle spins, and
        //   - unconditionally every 256 loop ticks so heavy SMP MMIO never starves vsock/ctl.
        bg_tick += 1;
        let do_bg_poll = (idle_spins >= 4096) ||
                         (!handled_any && (idle_spins == 0 || (idle_spins & 255) == 0)) ||
                         ((bg_tick & 255) == 0);
        if do_bg_poll {
            if virtio_mmio::poll_async_io(bus, ram) {
                handled_any = true;
            }
        }

        // Poll Control Plane Unix Socket (`kvmm.sock` JSON-RPC)
        if do_bg_poll && ctl_fd >= 0 {
            let cfd = hv_backend::unix_accept_nb(ctl_fd);
            if cfd >= 0 {
                handled_any = true;
                var cbuf: u8[512] = [0; 512];
                let rn = hv_backend::fd_read_nb(cfd as i32, ffi::slice_ptr(cbuf[..]), 511, 20);
                if rn > 0 {
                    let cmd = cbuf[..rn];
                    if contains_sub(cmd, "\"quit\"") || contains_sub(cmd, "STOP") || contains_sub(cmd, "\"system-powerdown\"") {
                        let resp = "{\"ok\":true,\"status\":\"stopping\"}\n";
                        let _ = hv_backend::fd_write_all(cfd as i32, ffi::slice_ptr(resp), resp.len as u64);
                        report.exit_reason = clip_str63("ctl_stop");
                        stop_now = true;
                    } else if contains_sub(cmd, "\"pause\"") {
                        pause_all_running(ncpus, running_mask, evt_ch, cmd_chs[..]);
                        vm_state = snapshot_ctx::VM_STATE_PAUSED;
                        let resp = "{\"ok\":true,\"status\":\"paused\"}\n";
                        let _ = hv_backend::fd_write_all(cfd as i32, ffi::slice_ptr(resp), resp.len as u64);
                    } else if contains_sub(cmd, "\"resume\"") {
                        if vm_state == snapshot_ctx::VM_STATE_PAUSED {
                            for ci in ncpus {
                                if ((online_mask >> ci) & 1) != 0 {
                                    let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ci], VcpuCmd { kind: CMD_RESUME, .. });
                                    running_mask |= (1 << ci);
                                }
                            }
                            vm_state = snapshot_ctx::VM_STATE_RUNNING;
                        }
                        let resp = "{\"ok\":true,\"status\":\"running\"}\n";
                        let _ = hv_backend::fd_write_all(cfd as i32, ffi::slice_ptr(resp), resp.len as u64);
                    } else if contains_sub(cmd, "\"snapshot-save\"") || contains_sub(cmd, "SNAPSHOT") {
                        var spref: u8[>..] = [];
                        let has_p = extract_json_field(cmd, "prefix", spref);
                        if !has_p && cfg.snapshot_out.len > 0 { spref.append(cfg.snapshot_out[..]); }
                        let was_running = vm_state == snapshot_ctx::VM_STATE_RUNNING;
                        pause_all_running(ncpus, running_mask, evt_ch, cmd_chs[..]);
                        vm_state = snapshot_ctx::VM_STATE_PAUSED;
                        var vregs: u8[>..] = [];
                        var serr: u8[>..] = [];
                        let sok = spref.len > 0 && collect_all_vcpu_regs(ncpus, evt_ch, cmd_chs[..], reg_out_chs[..], vregs) &&
                                  snapshot_service::save_snapshot_with_vcpu_regs(
                                      spref[..], vm_state, 0, ncpus, online_mask, prof as u32, granule, ram, bus, uart.imsc, vregs[..], serr
                                  );
                        if contains_sub(cmd, "SNAPSHOT") {
                            if sok { report.snapshot_saved = true; }
                            report.exit_reason = clip_str63("ctl_snapshot");
                            stop_now = true;
                        } else if was_running {
                            for ci in ncpus {
                                if ((online_mask >> ci) & 1) != 0 {
                                    let _ = channel::send_blocking<VcpuCmd>(cmd_chs[ci], VcpuCmd { kind: CMD_RESUME, .. });
                                    running_mask |= (1 << ci);
                                }
                            }
                            vm_state = snapshot_ctx::VM_STATE_RUNNING;
                        }
                        let resp = if sok { str("{\"ok\":true,\"action\":\"snapshot-save\"}\n") }
                                   else { str("{\"ok\":false,\"error\":\"", serr[..], "\"}\n") };
                        let _ = hv_backend::fd_write_all(cfd as i32, ffi::slice_ptr(resp[..]), resp.len as u64);
                    } else if contains_sub(cmd, "\"screendump\"") {
                        var spath: u8[>..] = [];
                        let has_p = extract_json_field(cmd, "path", spath);
                        var derr: u8[>..] = [];
                        let ok_sd = has_p && ramfb_png::dump_screendump_png(ram, fwcfg.ramfb, spath[..], derr);
                        let resp = if ok_sd {
                            str("{\"ok\":true,\"action\":\"screendump\",\"width\":", fwcfg.ramfb.width, ",\"height\":", fwcfg.ramfb.height, "}\n")
                        } else {
                            str("{\"ok\":false,\"error\":\"", if derr.len > 0 { derr[..] } else { "missing path" }, "\"}\n")
                        };
                        let _ = hv_backend::fd_write_all(cfd as i32, ffi::slice_ptr(resp[..]), resp.len as u64);
                    } else {
                        let st_s = if vm_state == snapshot_ctx::VM_STATE_PAUSED { "paused" } else { "running" };
                        let resp = str(
                            "{\"ok\":true,\"status\":\"", st_s,
                            "\",\"vcpus\":", ncpus,
                            ",\"online_mask\":", online_mask,
                            ",\"exits\":", report.exits_total,
                            ",\"mmio_exits\":", report.mmio_exits,
                            ",\"uart_bytes\":", uart.tx_log.len,
                            ",\"kmob_frames\":", bus.kmob_frame_seq,
                            ",\"nvme_cmds\":", pcie.nvme0.cmds_completed,
                            ",\"vtpm_cmds\":", vtpm.cmds_executed,
                            ",\"ramfb_ready\":", if fwcfg.ramfb.configured { "true" } else { "false" },
                            ",\"tso_active\":", if report.tso_active { "true" } else { "false" },
                            "}\n"
                        );
                        let _ = hv_backend::fd_write_all(cfd as i32, ffi::slice_ptr(resp[..]), resp.len as u64);
                    }
                }
                hv_backend::fd_close(cfd as i32);
            }
        }

        if handled_any {
            idle_spins = 0;
        } else {
            idle_spins += 1;
            if idle_spins >= 4096 { sleep_ms(1); }
        }
    }

    // 11. Pause all online vCPUs cleanly and capture final snapshot if requested
    pause_all_running(ncpus, running_mask, evt_ch, cmd_chs[..]);
    vm_state = snapshot_ctx::VM_STATE_PAUSED;
    if want_final_snapshot && cfg.snapshot_out.len > 0 {
        var vregs: u8[>..] = [];
        var serr: u8[>..] = [];
        if collect_all_vcpu_regs(ncpus, evt_ch, cmd_chs[..], reg_out_chs[..], vregs) &&
           snapshot_service::save_snapshot_with_vcpu_regs(
               cfg.snapshot_out[..], vm_state, 0, ncpus, online_mask, prof as u32, granule, ram, bus, uart.imsc, vregs[..], serr
           ) {
            report.snapshot_saved = true;
        } else {
            report.err_msg = clip_str255(if serr.len > 0 { serr[..] } else { "failed collecting SMP vCPU regs for snapshot" });
        }
    }

    if cfg.uart_log_path.len > 0 && uart.tx_log.len > flushed_uart_len {
        let _ = os::append_file(cfg.uart_log_path[..], uart.tx_log[flushed_uart_len..]);
    }

    var on_cnt: u32 = 0;
    for ci in ncpus { if ((online_mask >> ci) & 1) != 0 { on_cnt += 1; } }
    report.vcpus_online = on_cnt;
    report.run_us = (hv_backend::monotonic_ns() - t_run_start) / 1000;
    report.uart_bytes = uart.tx_log.len;
    report.kmob_frames = bus.kmob_frame_seq;
    report.gpu_flushes = bus.gpu.flush_count;
    report.nvme_cmds = pcie.nvme0.cmds_completed + pcie.nvme1.cmds_completed;
    report.vtpm_cmds = vtpm.cmds_executed;
    report.ramfb_configured = fwcfg.ramfb.configured;
    uart_log_out.append(uart.tx_log[..]);
    report.ok = report.err_msg.len == 0;
    return report.ok;
}
