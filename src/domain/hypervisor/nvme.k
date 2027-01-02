// Domain Layer (ZERO I/O): NVMe 1.4 PCIe Controller Queue Ring, LBA Range,
// and PRP (Physical Region Page) Chunk Bounds Verification.
// Formally verified via Native K Builtin SMT (`k verify --solver builtin --no-cache --stats`).

namespace nvme_ctx;

import std;

const NVME_SECTOR_BYTES: u64 = 512;
const NVME_MAX_QSIZE: u32 = 4096;
const NVME_MAX_NLB: u64 = 65535;           // 0-based NLB -> max 65536 sectors = 32 MiB
const NVME_MAX_DISK_BLOCKS: u64 = 4294967296; // up to 2 TiB (512B sectors)

fn queue_next_idx(idx: u32, qsize: u32) -> u32
    requires valid_q: qsize >= 2 && qsize <= 4096 && idx < qsize
    ensures in_bounds: result < qsize
    ensures wraps: !(idx + 1 == qsize) || result == 0
    ensures steps: !(idx + 1 < qsize) || result == idx + 1
{
    if idx + 1 >= qsize { return 0; }
    return idx + 1;
}

fn queue_is_empty(head: u32, tail: u32) -> bool
    ensures exact: result == (head == tail)
{
    return head == tail;
}

// Validate NVMe Read/Write command LBA range (nlb_zb is 0-based as per NVMe 1.4 spec).
// Returns (byte_offset, byte_len, ok).
fn validate_lba_range(slba: u64, nlb_zb: u64, total_blocks: u64) -> u64, u64, bool
    requires valid_disk: total_blocks <= 4294967296
    requires valid_nlb: nlb_zb <= 65535
    ensures bounded_len: !result_2 || (result_1 >= 512 && result_1 <= 33554432)
    ensures in_disk: !result_2 || (slba < total_blocks && (nlb_zb + 1) <= total_blocks - slba)
    ensures exact_off: !result_2 || result_0 == slba * 512
{
    let blocks = nlb_zb + 1;
    if slba >= total_blocks || blocks > total_blocks - slba {
        return 0, 0, false;
    }
    return slba * NVME_SECTOR_BYTES, blocks * NVME_SECTOR_BYTES, true;
}

// Compute the exact safe transfer length for a PRP1 page-aligned/unaligned segment without crossing page boundary.
fn prp_chunk_len(prp_addr: u64, remaining: u64, page_size: u64) -> u64
    requires valid_page: page_size == 4096 || page_size == 16384
    requires nonzero_rem: remaining >= 1 && remaining <= 33554432
    ensures nonzero: result >= 1
    ensures le_remaining: result <= remaining
    ensures le_page: result <= page_size
    ensures stays_in_page: (prp_addr % page_size) + result <= page_size
{
    let page_off = prp_addr % page_size;
    let room = page_size - page_off;
    if remaining < room { return remaining; }
    return room;
}
