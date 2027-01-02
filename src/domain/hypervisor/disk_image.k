// Domain Layer (ZERO I/O): Pure-K QCOW2 v2/v3 Header & L2 Table Validation,
// Block Device Bounds Guardrails, and Virtio-FS Sandbox Path Traversal Defense.
// Formally verified via Native K Builtin SMT (`k verify --solver builtin`).

namespace disk_img_ctx;

import std;

const QCOW2_MAGIC: u32 = 0x514649FB;           // "QFI\xfb" big-endian
const MAX_VIRTUAL_DISK_BYTES: u64 = 2199023255552; // 2 TiB safety cap
const MAX_L1_ENTRIES: u32 = 262144;            // supports up to 2 TiB @ 64 KiB clusters

// L2 entry classification
const L2_UNALLOCATED: i32 = 0;
const L2_STANDARD: i32 = 1;
const L2_COMPRESSED: i32 = 2;
const L2_ZERO: i32 = 3;

fn validate_qcow2_header(
    magic: u32,
    version: u32,
    cluster_bits: u32,
    virtual_size: u64,
    crypt_method: u32,
    l1_size: u32,
    comp_type: u32
) -> bool
    ensures valid_magic: !result || (magic == 0x514649FB && (version == 2 || version == 3))
    ensures valid_cluster: !result || (cluster_bits >= 9 && cluster_bits <= 21)
    ensures valid_size: !result || (virtual_size >= 512 && virtual_size <= 2199023255552)
    ensures unencrypted_deflate: !result || (crypt_method == 0 && comp_type == 0)
    ensures bounded_l1: !result || (l1_size >= 1 && l1_size <= 262144)
{
    if magic != QCOW2_MAGIC { return false; }
    if version != 2 && version != 3 { return false; }
    if cluster_bits < 9 || cluster_bits > 21 { return false; }
    if virtual_size < 512 || virtual_size > MAX_VIRTUAL_DISK_BYTES { return false; }
    if crypt_method != 0 { return false; }
    if comp_type != 0 { return false; }
    if l1_size < 1 || l1_size > MAX_L1_ENTRIES { return false; }
    return true;
}

fn validate_blk_io_range(sector: u64, byte_len: u64, disk_bytes: u64) -> u64, bool
    requires valid_disk: disk_bytes <= 2199023255552
    requires valid_len: byte_len >= 1 && byte_len <= 16777216
    ensures in_bounds: !result_1 || (result_0 + byte_len <= disk_bytes)
{
    if sector > 4294967296 { return 0, false; }
    let off = sector * 512;
    if off > disk_bytes || byte_len > disk_bytes - off { return 0, false; }
    return off, true;
}

fn classify_qcow2_l2(is_compressed: bool, is_zero: bool, host_off: u64) -> i32
    ensures valid_kind: result >= 0 && result <= 3
    ensures zero_when_empty: !(host_off == 0 && !is_compressed && !is_zero) || result == 0
    ensures compressed_wins: !is_compressed || result == 2
{
    if is_compressed { return L2_COMPRESSED; }
    if is_zero { return L2_ZERO; }
    if host_off == 0 { return L2_UNALLOCATED; }
    return L2_STANDARD;
}

// Virtio-FS single directory-entry component name guardrail: prevents "../", "/", NUL traversal escapes.
fn is_safe_fs_name(name: const u8[:]) -> bool {
    if name.len == 0 || name.len > 255 { return false; }
    if name == "." || name == ".." { return false; }
    for i in name.len {
        let c = name[i];
        if c == 0 || c == '/' { return false; }
    }
    return true;
}

fn validate_ext4_block_size(log_block_size: u32) -> u64, bool
    ensures valid_bs: !result_1 || (result_0 == 1024 || result_0 == 2048 || result_0 == 4096)
{
    if log_block_size == 0 { return 1024, true; }
    if log_block_size == 1 { return 2048, true; }
    if log_block_size == 2 { return 4096, true; }
    return 0, false;
}
