// Application Layer: Firecracker-Style CoW VM Snapshot Save & Restore Service (KVMS v2).
// Captures paused SMP vCPU registers (all N vCPUs), native Apple HVF GICv3 state (hv_gic_state_create),
// 12-slot Virtio queue state, and RAM backing file, sealed with Pure-K FIPS 180-4 SHA-256 digest.

namespace snapshot_service;

import std;
import os;
import ffi;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.snapshot;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.hypervisor.virtio_mmio;
import src.crypto;

fn push_u32_le(b: u8[>..]&, v: u32) {
    b.push((v & 0xFF) as u8);
    b.push(((v >> 8) & 0xFF) as u8);
    b.push(((v >> 16) & 0xFF) as u8);
    b.push(((v >> 24) & 0xFF) as u8);
}

fn push_u64_le(b: u8[>..]&, v: u64) {
    push_u32_le(b, (v & 0xFFFFFFFF) as u32);
    push_u32_le(b, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn read_u32_le(b: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > b.len { return 0; }
    return b[off] | ((b[off + 1] as u32) << 8) | ((b[off + 2] as u32) << 16) | ((b[off + 3] as u32) << 24);
}

fn read_u64_le(b: const u8[:], off: i64) -> u64 {
    let lo: u64 = read_u32_le(b, off);
    let hi: u64 = read_u32_le(b, off + 4);
    return lo | (hi << 32);
}

struct SnapshotMeta {
    vcpu_count: u32 = 1,
    profile: u32 = 0,
    granule: u64 = 4096,
    ram_size: u64 = 0,
    gic_len: u64 = 0,
    virtio_len: u64 = 0,
    uart_imsc: u32 = 0,
    online_mask: u32 = 1,
}

// Save snapshot using pre-captured per-vCPU 1280B register buffers (required by Apple HVF thread affinity!)
fn save_snapshot_with_vcpu_regs(
    prefix_path: const u8[:],
    vm_state: i32,
    active_vcpus: u32,
    vcpu_count: u32,
    online_mask: u32,
    profile: u32,
    granule: u64,
    ram: const hv_backend::GuestRam&,
    bus: const virtio_mmio::VirtioBus&,
    uart_imsc: u32,
    vcpu_regs_concat: const u8[:],
    err_out: u8[>..]&
) -> bool {
    err_out.clear();
    if !snapshot_ctx::is_valid_vm_state(vm_state) || !snapshot_ctx::can_take_snapshot(vm_state, active_vcpus) {
        err_out.append("snapshot requires VM to be cleanly PAUSED with 0 active running vCPUs");
        return false;
    }
    let ncpus = mem_map_ctx::clamp_vcpu_count(vcpu_count);
    let expected_vcpu_bytes = (ncpus as i64) * 1280;
    if vcpu_regs_concat.len != expected_vcpu_bytes {
        err_out.append("vcpu register buffer length mismatch");
        return false;
    }

    // 1. Dump RAM backing file for MAP_PRIVATE CoW restore
    let mem_path = str(prefix_path, ".mem");
    var mem_c: u8[>..] = [];
    hv_backend::cstr_buf(mem_path[..], mem_c);
    if hv_backend::ram_dump_file_raw(ram.hva, ram.size, ffi::slice_ptr(mem_c[..])) != 0 {
        err_out.append("failed to write CoW guest memory snapshot file");
        return false;
    }

    // 2. Capture native hardware GICv3 state (hv_gic_state_create)
    var gic_buf: u8[>..] = [];
    var gic_len: u64 = 0;
    let rc_probe = hv_backend::hv_gic_save_state(0, 0, gic_len);
    if gic_len > 0 && gic_len <= snapshot_ctx::MAX_GIC_STATE_BYTES {
        gic_buf.resize(gic_len as i64, 0);
        if hv_backend::hv_gic_save_state(ffi::slice_ptr(gic_buf[..]), gic_len, gic_len) != 0 {
            err_out.append("hv_gic_save_state failed");
            return false;
        }
    } else if rc_probe != 0 && gic_len > snapshot_ctx::MAX_GIC_STATE_BYTES {
        err_out.append("gic state exceeds safety ceiling");
        return false;
    }

    // 3. Serialize Virtio device & queue indices
    var vbuf: u8[>..] = [];
    virtio_mmio::serialize_bus_state(bus, vbuf);

    // 4. Assemble payload (vCPU regs + GIC + Virtio) and compute FIPS 180-4 SHA-256 digest
    var payload: u8[>..] = [];
    payload.append(vcpu_regs_concat);
    if gic_buf.len > 0 { payload.append(gic_buf[..]); }
    payload.append(vbuf[..]);

    var digest: u8[32] = [0; 32];
    digest = kact_crypto::sha256(payload[..]);

    // 5. Build 96-byte KVMS v2 header + payload
    var out: u8[>..] = [];
    push_u32_le(out, snapshot_ctx::SNAPSHOT_MAGIC);
    push_u32_le(out, snapshot_ctx::SNAPSHOT_VERSION);
    push_u32_le(out, ncpus);
    push_u32_le(out, profile);
    push_u64_le(out, granule);
    push_u64_le(out, ram.size);
    push_u64_le(out, gic_buf.len as u64);
    push_u64_le(out, vbuf.len as u64);
    push_u64_le(out, uart_imsc);
    push_u64_le(out, online_mask);
    out.append(digest[..]); // bytes [64..96]
    out.append(payload[..]);

    if !snapshot_ctx::validate_snapshot_header(
        snapshot_ctx::SNAPSHOT_MAGIC, snapshot_ctx::SNAPSHOT_VERSION,
        ncpus, granule, ram.size, gic_buf.len as u64, vbuf.len as u64, out.len as u64
    ) {
        err_out.append("snapshot header self-check failed");
        return false;
    }

    let state_path = str(prefix_path, ".kvms");
    if !os::write_file(state_path[..], out[..]) {
        err_out.append("failed to write .kvms state file");
        return false;
    }
    return true;
}

fn load_snapshot_file(prefix_path: const u8[:], raw_out: u8[>..]&, meta_out: SnapshotMeta&, err_out: u8[>..]&) -> bool {
    raw_out.clear();
    err_out.clear();
    let state_path = str(prefix_path, ".kvms");
    if !os::read_file(state_path[..], raw_out) || raw_out.len < 96 {
        err_out.append(str("failed to read snapshot state file: ", state_path)[..]);
        return false;
    }
    let magic = read_u32_le(raw_out[..], 0);
    let ver = read_u32_le(raw_out[..], 4);
    let vcpus = read_u32_le(raw_out[..], 8);
    let prof = read_u32_le(raw_out[..], 12);
    let granule = read_u64_le(raw_out[..], 16);
    let ram_size = read_u64_le(raw_out[..], 24);
    let gic_len = read_u64_le(raw_out[..], 32);
    let virtio_len = read_u64_le(raw_out[..], 40);
    let uart_imsc = (read_u64_le(raw_out[..], 48) & 0xFFFFFFFF) as u32;
    let online_mask = (read_u64_le(raw_out[..], 56) & 0xFFFFFFFF) as u32;

    if !snapshot_ctx::validate_snapshot_header(magic, ver, vcpus, granule, ram_size, gic_len, virtio_len, raw_out.len as u64) {
        err_out.append("invalid or corrupt KVMS v2 snapshot header");
        return false;
    }

    // Fail-closed cryptographic SHA-256 verification of snapshot payload
    var actual_digest: u8[32] = [0; 32];
    actual_digest = kact_crypto::sha256(raw_out[96..]);
    if !kact_crypto::const_time_eq(raw_out[64..96], actual_digest[..]) {
        err_out.append("KVMS v2 snapshot SHA-256 integrity verification failed (tampered or corrupt)");
        return false;
    }

    meta_out.vcpu_count = vcpus;
    meta_out.profile = prof;
    meta_out.granule = granule;
    meta_out.ram_size = ram_size;
    meta_out.gic_len = gic_len;
    meta_out.virtio_len = virtio_len;
    meta_out.uart_imsc = uart_imsc;
    meta_out.online_mask = if online_mask != 0 { online_mask } else { 1 };
    return true;
}

// Restore GICv3 + Virtio bus + vCPU 0 (secondary vCPUs restore their own registers on their own threads)
fn apply_snapshot_gic_and_bus(
    raw: const u8[:],
    meta: const SnapshotMeta&,
    vm_state: i32,
    active_vcpus: u32,
    bus: virtio_mmio::VirtioBus&,
    err_out: u8[>..]&
) -> bool {
    err_out.clear();
    if !snapshot_ctx::is_valid_vm_state(vm_state) || !snapshot_ctx::can_restore_snapshot(vm_state, active_vcpus) {
        err_out.append("restore requires VM in CONFIGURED state with 0 running vCPUs");
        return false;
    }
    let vcpu_bytes = (meta.vcpu_count as i64) * 1280;
    let gic_off = 96 + vcpu_bytes;
    if meta.gic_len > 0 {
        let gslice = raw[gic_off..(gic_off + (meta.gic_len as i64))];
        if hv_backend::hv_gic_restore_state(ffi::slice_ptr(gslice), meta.gic_len) != 0 {
            err_out.append("hv_gic_restore_state failed");
            return false;
        }
    }
    let voff = gic_off + (meta.gic_len as i64);
    if meta.virtio_len > 0 {
        let vslice = raw[voff..(voff + (meta.virtio_len as i64))];
        if !virtio_mmio::deserialize_bus_state(bus, vslice) {
            err_out.append("virtio bus state restore failed");
            return false;
        }
    }
    return true;
}

fn apply_snapshot_vcpu(raw: const u8[:], meta: const SnapshotMeta&, vcpu_idx: u32) -> bool {
    if vcpu_idx >= meta.vcpu_count || meta.vcpu_count < 1 || meta.vcpu_count > 8 { return false; }
    let off = snapshot_ctx::snapshot_vcpu_offset(vcpu_idx as u64, meta.vcpu_count as u64) as i64;
    let rslice = raw[off..(off + 1280)];
    return hv_backend::hv_vcpu_restore_regs64(vcpu_idx, ffi::slice_ptr(rslice)) == 0;
}
