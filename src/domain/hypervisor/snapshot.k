// Domain Layer (ZERO I/O): Firecracker-Style CoW VM Snapshot Header, Alignment,
// Section Bounds, and Fail-Closed Restore Compatibility Contracts.
// Formally verified via Native K Builtin SMT.

namespace snapshot_ctx;

import std;

const SNAPSHOT_MAGIC: u32 = 0x534D564B; // "KVMS" little-endian
const SNAPSHOT_VERSION: u32 = 2;        // v2: 96B header with 32-byte SHA-256 payload digest + SMP vCPU array
const SNAPSHOT_HDR_BYTES: u64 = 96;
const MAX_GIC_STATE_BYTES: u64 = 16777216;    // 16 MiB
const MAX_VIRTIO_STATE_BYTES: u64 = 4194304;  // 4 MiB
const VCPU_REGS_RECORD_BYTES: u64 = 1280;     // 160 * u64 regs per vCPU (GPR + EL1 + 10 PAC + 9 GIC ICC + 32 SIMD Q)

// VM Lifecycle States (mirrors specs/tla/KvmmLifecycle.tla)
const VM_STATE_INIT: i32 = 0;
const VM_STATE_CONFIGURED: i32 = 1;
const VM_STATE_RUNNING: i32 = 2;
const VM_STATE_PAUSED: i32 = 3;
const VM_STATE_STOPPED: i32 = 4;

fn is_valid_vm_state(s: i32) -> bool
    ensures exact: result == (s >= 0 && s <= 4)
{
    return s >= 0 && s <= 4;
}

// Snapshots may ONLY be captured while the VM is cleanly PAUSED (all vCPUs stopped)
fn can_take_snapshot(state: i32, active_vcpus: u32) -> bool
    requires valid_state: state >= 0 && state <= 4
    ensures requires_paused: !result || (state == 3 && active_vcpus == 0)
{
    return state == VM_STATE_PAUSED && active_vcpus == 0;
}

// Restore may ONLY run during initial configuration BEFORE any vCPU enters guest execution
fn can_restore_snapshot(state: i32, active_vcpus: u32) -> bool
    requires valid_state: state >= 0 && state <= 4
    ensures requires_configured: !result || (state == 1 && active_vcpus == 0)
{
    return state == VM_STATE_CONFIGURED && active_vcpus == 0;
}

fn snapshot_vcpu_offset(vcpu_idx: u64, vcpu_count: u64) -> u64
    requires valid_idx: vcpu_count >= 1 && vcpu_count <= 8 && vcpu_idx < vcpu_count
    ensures in_range: result >= 96 && result + 1280 <= 96 + vcpu_count * 1280
{
    return SNAPSHOT_HDR_BYTES + vcpu_idx * VCPU_REGS_RECORD_BYTES;
}

fn snapshot_expected_size(vcpu_count: u64, gic_len: u64, virtio_len: u64) -> u64
    requires valid_vcpus: vcpu_count >= 1 && vcpu_count <= 8
    requires valid_gic: gic_len <= 16777216
    requires valid_virtio: virtio_len <= 4194304
    ensures exact: result == 96 + vcpu_count * 1280 + gic_len + virtio_len
    ensures bounded: result >= 1376 && result <= 20981856
{
    return SNAPSHOT_HDR_BYTES + vcpu_count * VCPU_REGS_RECORD_BYTES + gic_len + virtio_len;
}

fn validate_snapshot_meta(magic: u32, version: u32, vcpu_count: u64, granule: u64, ram_size: u64) -> bool
    ensures valid_magic: !result || (magic == 0x534D564B && version == 2)
    ensures valid_vcpus: !result || (vcpu_count >= 1 && vcpu_count <= 8)
    ensures valid_granule: !result || (granule == 4096 || granule == 16384)
    ensures valid_ram: !result || (ram_size >= 67108864 && ram_size <= 17179869184 && (ram_size % 2097152) == 0)
{
    if magic != SNAPSHOT_MAGIC || version != SNAPSHOT_VERSION { return false; }
    if vcpu_count < 1 || vcpu_count > 8 { return false; }
    if granule != 4096 && granule != 16384 { return false; }
    if ram_size < 67108864 || ram_size > 17179869184 { return false; }
    if (ram_size % 2097152) != 0 { return false; }
    return true;
}

fn validate_snapshot_sizes(vcpu_count: u64, gic_len: u64, virtio_len: u64, file_size: u64) -> bool
    requires valid_vcpus: vcpu_count >= 1 && vcpu_count <= 8
    ensures bounded_gic: !result || gic_len <= 16777216
    ensures bounded_virtio: !result || virtio_len <= 4194304
    ensures exact_file_size: !result || (file_size == 96 + vcpu_count * 1280 + gic_len + virtio_len)
{
    if gic_len > MAX_GIC_STATE_BYTES || virtio_len > MAX_VIRTIO_STATE_BYTES { return false; }
    let expected = snapshot_expected_size(vcpu_count, gic_len, virtio_len);
    return file_size == expected;
}

fn validate_snapshot_header(
    magic: u32,
    version: u32,
    vcpu_count: u64,
    granule: u64,
    ram_size: u64,
    gic_len: u64,
    virtio_len: u64,
    file_size: u64
) -> bool {
    if !validate_snapshot_meta(magic, version, vcpu_count, granule, ram_size) { return false; }
    return validate_snapshot_sizes(vcpu_count, gic_len, virtio_len, file_size);
}

fn is_cow_mem_file_valid(mem_file_bytes: u64, ram_size: u64, host_page_size: u64) -> bool
    requires valid_page: host_page_size == 4096 || host_page_size == 16384
    ensures exact_match: !result || (mem_file_bytes == ram_size && (ram_size % host_page_size) == 0 && ram_size >= 67108864)
{
    if ram_size < 67108864 || ram_size > 17179869184 { return false; }
    if (ram_size % host_page_size) != 0 { return false; }
    return mem_file_bytes == ram_size;
}
