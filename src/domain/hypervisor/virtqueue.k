// Domain Layer (ZERO I/O): Virtio v1.2 Split-Virtqueue Ring Arithmetic, Descriptor Chain
// Cycle/Depth Guardrails, and Bounds-Safe Guest Buffer Validation.
// Formally verified via Native K Builtin SMT.

namespace virtqueue_ctx;

import std;

const MAX_QUEUE_SIZE: u32 = 256;
const MAX_CHAIN_DEPTH: u32 = 64;

const VRING_DESC_F_NEXT: u16 = 1;
const VRING_DESC_F_WRITE: u16 = 2;

const VIRTIO_MMIO_MAGIC: u32 = 0x74726976; // "virt"
const VIRTIO_MMIO_VERSION: u32 = 2;        // Modern Virtio 1.0+ MMIO
const VIRTIO_MMIO_VENDOR: u32 = 0x4B564D4D; // "KVMM"

// Standard Virtio Device IDs (Virtio 1.2 + custom KMOB)
const DEV_NET: u32 = 1;
const DEV_BLK: u32 = 2;
const DEV_CONSOLE: u32 = 3;
const DEV_RNG: u32 = 4;
const DEV_GPU: u32 = 16;
const DEV_INPUT: u32 = 18;
const DEV_VSOCK: u32 = 19;
const DEV_FS: u32 = 26;
const DEV_KMOB: u32 = 42; // Custom zero-copy KMOB v3 display/input ring

fn is_valid_queue_size(qsz: u32) -> bool
    ensures bounded: !result || (qsz >= 2 && qsz <= 256)
{
    return qsz == 2 || qsz == 4 || qsz == 8 || qsz == 16 || qsz == 32 || qsz == 64 || qsz == 128 || qsz == 256;
}

fn ring_slot(idx: u16, qsz: u32) -> u32
    requires valid_qsz: qsz == 2 || qsz == 4 || qsz == 8 || qsz == 16 || qsz == 32 || qsz == 64 || qsz == 128 || qsz == 256
    ensures in_range: result < qsz
{
    return idx % qsz;
}

fn next_avail_count(avail_idx: u16, last_avail: u16, qsz: u32) -> u32
    requires valid_qsz: qsz == 2 || qsz == 4 || qsz == 8 || qsz == 16 || qsz == 32 || qsz == 64 || qsz == 128 || qsz == 256
    ensures bounded: result <= qsz
{
    let a: u32 = avail_idx;
    let b: u32 = last_avail;
    let diff = (a + 65536 - b) % 65536;
    if diff > qsz { return qsz; }
    return diff;
}

fn desc_addr_in_ram(desc_gpa: u64, desc_len: u32, ram_base: u64, ram_size: u64) -> bool
    requires valid_ram: ram_base == 0x40000000 && ram_size >= 67108864 && ram_size <= 17179869184
    ensures safe: !result || (desc_gpa >= ram_base && (desc_gpa - ram_base) + desc_len <= ram_size)
{
    if desc_gpa < ram_base { return false; }
    let off = desc_gpa - ram_base;
    let dlen: u64 = desc_len;
    if off > ram_size || dlen > ram_size - off { return false; }
    return true;
}

fn can_follow_chain(steps: u32, next_idx: u16, qsz: u32) -> bool
    requires valid_qsz: qsz == 2 || qsz == 4 || qsz == 8 || qsz == 16 || qsz == 32 || qsz == 64 || qsz == 128 || qsz == 256
    ensures depth_capped: !result || steps < 64
    ensures idx_valid: !result || next_idx < qsz
{
    if steps >= MAX_CHAIN_DEPTH { return false; }
    if next_idx >= qsz { return false; }
    return true;
}

fn vring_desc_table_bytes(qsz: u32) -> u64
    requires valid_qsz: qsz >= 2 && qsz <= 256
    ensures exact: result == qsz * 16
{
    return qsz * 16;
}

fn vring_avail_bytes(qsz: u32) -> u64
    requires valid_qsz: qsz >= 2 && qsz <= 256
    ensures exact: result == 6 + qsz * 2
{
    return 6 + qsz * 2;
}

fn vring_used_bytes(qsz: u32) -> u64
    requires valid_qsz: qsz >= 2 && qsz <= 256
    ensures exact: result == 6 + qsz * 8
{
    return 6 + qsz * 8;
}
