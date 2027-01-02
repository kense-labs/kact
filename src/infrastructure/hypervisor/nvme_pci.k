// Infrastructure Layer: 100% Pure-K NVMe 1.4 PCIe Controller (Native Windows 11 `stornvme.sys` + EDK2 `NvmExpressDxe`).
// Queue wrap, LBA range, and PRP page-boundary bounds backed by SMT-verified `nvme_ctx`.

namespace nvme_pci;

import std;
import ffi;
import src.domain.hypervisor.nvme;
import src.infrastructure.hypervisor.hv_backend;

const NVME_MAX_QUEUES: i64 = 9; // QID 0 (Admin) + QID 1..8 (I/O)

struct NvmeSq {
    active: bool = false,
    gpa: u64 = 0,
    size: u32 = 0,
    head: u32 = 0,
    tail: u32 = 0,
    cqid: u16 = 0,
}

struct NvmeCq {
    active: bool = false,
    gpa: u64 = 0,
    size: u32 = 0,
    head: u32 = 0,
    tail: u32 = 0,
    phase: u16 = 1,
    ien: bool = true,
    iv: u16 = 0,
}

struct NvmeController {
    enabled: bool = false,
    fd: i32 = -1,
    readonly: bool = false,
    disk_bytes: u64 = 0,
    total_blocks: u64 = 0,
    page_size: u64 = 4096,

    // NVMe BAR0 Controller Registers
    cc: u32 = 0,
    csts: u32 = 0,
    intms: u32 = 0,
    aqa: u32 = 0,
    asq: u64 = 0,
    acq: u64 = 0,

    // Queues (index 0 = Admin, 1..8 = I/O)
    sqs: NvmeSq[9] = [NvmeSq {}; 9],
    cqs: NvmeCq[9] = [NvmeCq {}; 9],

    // IRQ / MSI-X signaling
    intx_spi: u32 = 35,
    irq_pending: bool = false,
    msix_enabled: bool = false,
    msix_addr: u64[16] = [0; 16],
    msix_data: u32[16] = [0; 16],
    msix_masked: bool[16] = [false; 16],

    // Stats
    cmds_completed: u64 = 0,
    reads_completed: u64 = 0,
    writes_completed: u64 = 0,
    serial_num: u8[..19] = "KVMM-NVME-0001",
}

fn init_nvme(ctrl: NvmeController&, disk_path: const u8[:], rw: bool, intx_spi: u32, serial: const u8[:]) -> bool {
    ctrl.enabled = false;
    ctrl.fd = -1;
    ctrl.readonly = !rw;
    ctrl.intx_spi = intx_spi;
    ctrl.irq_pending = false;
    ctrl.msix_enabled = false;
    ctrl.cc = 0;
    ctrl.csts = 0;
    ctrl.intms = 0;
    ctrl.aqa = 0;
    ctrl.asq = 0;
    ctrl.acq = 0;
    ctrl.page_size = 4096;
    ctrl.cmds_completed = 0;
    ctrl.reads_completed = 0;
    ctrl.writes_completed = 0;
    ctrl.serial_num = "";
    let sn = if serial.len < 19 { serial.len } else { 19 };
    for i in sn { ctrl.serial_num.push(serial[i]); }
    for q in NVME_MAX_QUEUES {
        ctrl.sqs[q] = NvmeSq {};
        ctrl.cqs[q] = NvmeCq {};
    }
    if disk_path.len == 0 { return true; }

    var p_c: u8[>..] = [];
    hv_backend::cstr_buf(disk_path, p_c);
    let fd = hv_backend::blk_open_raw(ffi::slice_ptr(p_c[..]), if rw { 1 } else { 0 });
    if fd < 0 { return false; }
    let sz = hv_backend::blk_size_raw(fd as i32);
    if sz < 512 {
        hv_backend::fd_close(fd as i32);
        return false;
    }
    ctrl.fd = fd as i32;
    ctrl.disk_bytes = sz as u64;
    ctrl.total_blocks = ctrl.disk_bytes / 512;
    ctrl.enabled = true;
    return true;
}

fn close_nvme(ctrl: NvmeController&) {
    if ctrl.fd >= 0 {
        if !ctrl.readonly { let _ = hv_backend::blk_fsync_raw(ctrl.fd); }
        hv_backend::fd_close(ctrl.fd);
        ctrl.fd = -1;
    }
    ctrl.enabled = false;
}

fn le16(b: const u8[:], off: i64) -> u16 {
    return (b[off] as u16) | ((b[off + 1] as u16) << 8);
}

fn le32(b: const u8[:], off: i64) -> u32 {
    return (b[off] as u32) | ((b[off + 1] as u32) << 8) |
           ((b[off + 2] as u32) << 16) | ((b[off + 3] as u32) << 24);
}

fn le64(b: const u8[:], off: i64) -> u64 {
    return (le32(b, off) as u64) | ((le32(b, off + 4) as u64) << 32);
}

fn put_le16(b: u8[:], off: i64, v: u16) {
    b[off] = (v & 0xFF) as u8;
    b[off + 1] = ((v >> 8) & 0xFF) as u8;
}

fn put_le32(b: u8[:], off: i64, v: u32) {
    b[off] = (v & 0xFF) as u8;
    b[off + 1] = ((v >> 8) & 0xFF) as u8;
    b[off + 2] = ((v >> 16) & 0xFF) as u8;
    b[off + 3] = ((v >> 24) & 0xFF) as u8;
}

fn put_le64(b: u8[:], off: i64, v: u64) {
    put_le32(b, off, (v & 0xFFFFFFFF) as u32);
    put_le32(b, off + 4, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn put_ascii_padded(b: u8[:], off: i64, width: i64, s: const u8[:]) {
    let n = if s.len < width { s.len } else { width };
    for i in n { b[off + i] = s[i]; }
    for i in (width - n) { b[off + n + i] = 32; }
}

fn update_intx_level(ctrl: NvmeController&) {
    if ctrl.msix_enabled {
        if ctrl.irq_pending {
            let _ = hv_backend::hv_gic_set_spi(ctrl.intx_spi, 0);
            ctrl.irq_pending = false;
        }
        return;
    }
    var any_unacked = false;
    for q in NVME_MAX_QUEUES {
        if ctrl.cqs[q].active && ctrl.cqs[q].ien && !nvme_ctx::queue_is_empty(ctrl.cqs[q].head, ctrl.cqs[q].tail) {
            let iv_bit: u32 = 1 << (ctrl.cqs[q].iv & 31);
            if (ctrl.intms & iv_bit) == 0 {
                any_unacked = true;
                break;
            }
        }
    }
    if any_unacked != ctrl.irq_pending {
        ctrl.irq_pending = any_unacked;
        let _ = hv_backend::hv_gic_set_spi(ctrl.intx_spi, if any_unacked { 1 } else { 0 });
    }
}

fn signal_cq_irq(ctrl: NvmeController&, cqid: i64) {
    if cqid < 0 || cqid >= NVME_MAX_QUEUES || !ctrl.cqs[cqid].ien { return; }
    let iv = (ctrl.cqs[cqid].iv & 15) as i64;
    if ctrl.msix_enabled {
        if !ctrl.msix_masked[iv] && ctrl.msix_addr[iv] != 0 && ctrl.msix_data[iv] >= 32 {
            let _ = hv_backend::hv_gic_send_msi(ctrl.msix_addr[iv], ctrl.msix_data[iv]);
        }
        return;
    }
    update_intx_level(ctrl);
}

fn post_cqe(ctrl: NvmeController&, ram: const hv_backend::GuestRam&, cqid: i64, sqid: u16, cid: u16, dw0: u32, status: u16) {
    if cqid < 0 || cqid >= NVME_MAX_QUEUES || !ctrl.cqs[cqid].active { return; }
    let qsize = ctrl.cqs[cqid].size;
    if qsize < 2 || qsize > nvme_ctx::NVME_MAX_QSIZE { return; }
    let tail = ctrl.cqs[cqid].tail;
    let sq_head = if (sqid as i64) < NVME_MAX_QUEUES { ctrl.sqs[sqid as i64].head as u16 } else { 0 };
    var cqe: u8[16] = [0; 16];
    put_le32(cqe[..], 0, dw0);
    put_le32(cqe[..], 4, 0);
    put_le16(cqe[..], 8, sq_head);
    put_le16(cqe[..], 10, sqid);
    put_le16(cqe[..], 12, cid);
    let sf: u16 = ((status & 0x7FFF) << 1) | (ctrl.cqs[cqid].phase & 1);
    put_le16(cqe[..], 14, sf);
    let _ = hv_backend::ram_write_bytes(ram, ctrl.cqs[cqid].gpa + (tail as u64) * 16, cqe[..]);
    let next_t = nvme_ctx::queue_next_idx(tail, qsize);
    if next_t == 0 { ctrl.cqs[cqid].phase ^= 1; }
    ctrl.cqs[cqid].tail = next_t;
    ctrl.cmds_completed += 1;
    signal_cq_irq(ctrl, cqid);
}

// Transfer `data` between host buffer and guest PRP1 / PRP2 / PRP-List (NVMe 1.4 §4.3).
fn transfer_prp(ram: const hv_backend::GuestRam&, prp1: u64, prp2: u64, page_size: u64,
                is_write_to_guest: bool, buf: u8[:]) -> bool {
    let ps = if page_size == 4096 || page_size == 16384 { page_size } else { 4096 };
    let total = buf.len as u64;
    if total == 0 || total > 33554432 { return total == 0; }

    var done: u64 = 0;
    // 1. First segment via PRP1 (may be unaligned within first page)
    let c1 = nvme_ctx::prp_chunk_len(prp1, total, ps);
    let ok1 = if is_write_to_guest {
        hv_backend::ram_write_bytes(ram, prp1, buf[..(c1 as i64)])
    } else {
        hv_backend::ram_read_bytes(ram, prp1, buf[..(c1 as i64)])
    };
    if !ok1 { return false; }
    done += c1;
    if done >= total { return true; }

    // 2. If remaining fits in a single page, PRP2 IS the direct page address
    let rem_after_1 = total - done;
    if rem_after_1 <= ps {
        let ok2 = if is_write_to_guest {
            hv_backend::ram_write_bytes(ram, prp2, buf[(done as i64)..((done + rem_after_1) as i64)])
        } else {
            hv_backend::ram_read_bytes(ram, prp2, buf[(done as i64)..((done + rem_after_1) as i64)])
        };
        return ok2;
    }

    // 3. Otherwise PRP2 points to a PRP List (array of u64 GPAs; last entry in page chains to next PRP List page)
    var list_gpa = prp2;
    var iter_lim: i32 = 0;
    while done < total && iter_lim < 8192 {
        iter_lim += 1;
        let off_in_page = list_gpa % ps;
        let entries_left = (ps - off_in_page) / 8;
        if entries_left == 0 { return false; }
        let entry_gpa, ok_e = hv_backend::ram_read_u64(ram, list_gpa);
        if !ok_e { return false; }

        // If this is the last slot in the PRP list page AND more than 1 page of data remains, it chains to next list page
        if entries_left == 1 && (total - done) > ps {
            list_gpa = entry_gpa;
            continue;
        }
        let chunk = nvme_ctx::prp_chunk_len(entry_gpa, total - done, ps);
        let okc = if is_write_to_guest {
            hv_backend::ram_write_bytes(ram, entry_gpa, buf[(done as i64)..((done + chunk) as i64)])
        } else {
            hv_backend::ram_read_bytes(ram, entry_gpa, buf[(done as i64)..((done + chunk) as i64)])
        };
        if !okc { return false; }
        done += chunk;
        list_gpa += 8;
    }
    return done >= total;
}

fn handle_admin_cmd(ctrl: NvmeController&, ram: const hv_backend::GuestRam&, sqe: const u8[:]) {
    let opc = sqe[0];
    let cid = le16(sqe, 2);
    let nsid = le32(sqe, 4);
    let prp1 = le64(sqe, 24);
    let prp2 = le64(sqe, 32);
    let cdw10 = le32(sqe, 40);
    let cdw11 = le32(sqe, 44);

    if opc == 0x06 {
        // Identify
        let cns = cdw10 & 0xFF;
        var idbuf: u8[4096] = [0; 4096];
        if cns == 1 {
            // Identify Controller
            put_le16(idbuf[..], 0, 0x1B36);   // VID
            put_le16(idbuf[..], 2, 0x1B36);   // SSVID
            put_ascii_padded(idbuf[..], 4, 20, ctrl.serial_num[..]);
            put_ascii_padded(idbuf[..], 24, 40, "Pure-K KVMM NVMe 1.4 Controller");
            put_ascii_padded(idbuf[..], 64, 8, "0.3.0");
            idbuf[72] = 0;                     // RAB
            idbuf[73] = 0x52; idbuf[74] = 0x54; idbuf[75] = 0x00; // IEEE OUI
            idbuf[77] = 7;                     // MDTS = 2^7 * 4K = 512 KiB
            put_le16(idbuf[..], 78, 1);        // CNTLID
            put_le32(idbuf[..], 80, 0x00010400); // VER = 1.4.0
            put_le16(idbuf[..], 256, 0x0000);  // OACS
            idbuf[258] = 3;                    // ACL
            idbuf[259] = 3;                    // AERL
            idbuf[260] = 0x01;                 // FRMW
            idbuf[262] = 63;                   // ELPE
            idbuf[263] = 0;                    // NPSS (1 power state)
            idbuf[512] = 0x66;                 // SQES: min 64B (6), max 64B (6)
            idbuf[513] = 0x44;                 // CQES: min 16B (4), max 16B (4)
            put_le16(idbuf[..], 514, 0);       // MAXCMD
            put_le32(idbuf[..], 516, 1);       // NN = 1 namespace
            put_le16(idbuf[..], 520, 0x000C);  // ONCS: DSM + Write Zeroes
            idbuf[525] = 0x01;                 // VWC: Volatile Write Cache present
            put_le16(idbuf[..], 526, 0);       // AWUN
            put_le16(idbuf[..], 528, 0);       // AWUPF
            // Power State 0 descriptor at offset 2048
            put_le16(idbuf[..], 2048, 2500);
        } else if cns == 0 {
            // Identify Namespace 1
            if nsid == 1 || nsid == 0xFFFFFFFF {
                put_le64(idbuf[..], 0, ctrl.total_blocks);  // NSZE
                put_le64(idbuf[..], 8, ctrl.total_blocks);  // NCAP
                put_le64(idbuf[..], 16, ctrl.total_blocks); // NUSE
                idbuf[24] = 0;                              // NSFEAT
                idbuf[25] = 0;                              // NLBAF (1 LBA format, 0-based)
                idbuf[26] = 0;                              // FLBAS = format 0
                // LBAF0 at offset 128: LBADS = 9 (512 bytes)
                put_le32(idbuf[..], 128, (9 << 16));
                // Deterministic NGUID (16B at offset 104)
                idbuf[104] = 0x4B; idbuf[105] = 0x56; idbuf[106] = 0x4D; idbuf[107] = 0x4D;
                idbuf[119] = 0x01;
            }
        } else if cns == 2 {
            // Active Namespace ID List
            put_le32(idbuf[..], 0, 1);
        } else if cns == 3 {
            // Namespace Identification Descriptor List (NIDT=3 UUID, NIDL=16)
            idbuf[0] = 3; idbuf[1] = 16;
            idbuf[4] = 0x4B; idbuf[5] = 0x56; idbuf[6] = 0x4D; idbuf[7] = 0x4D;
            idbuf[19] = 0x01;
        }
        let ok = transfer_prp(ram, prp1, prp2, ctrl.page_size, true, idbuf[..]);
        post_cqe(ctrl, ram, 0, 0, cid, 0, if ok { 0 } else { 0x0002 });
        return;
    }

    if opc == 0x05 {
        // Create I/O Completion Queue
        let qid = (cdw10 & 0xFFFF) as i64;
        let qsz = ((cdw10 >> 16) & 0xFFFF) + 1;
        let iv = ((cdw11 >> 16) & 0xFFFF) as u16;
        let ien = ((cdw11 >> 1) & 1) != 0;
        if qid < 1 || qid >= NVME_MAX_QUEUES || qsz < 2 || qsz > nvme_ctx::NVME_MAX_QSIZE {
            post_cqe(ctrl, ram, 0, 0, cid, 0, 0x0101); // Invalid Queue Identifier/Size
            return;
        }
        ctrl.cqs[qid] = NvmeCq { active: true, gpa: prp1, size: qsz, head: 0, tail: 0, phase: 1, ien: ien, iv: iv };
        post_cqe(ctrl, ram, 0, 0, cid, 0, 0);
        return;
    }

    if opc == 0x01 {
        // Create I/O Submission Queue
        let qid = (cdw10 & 0xFFFF) as i64;
        let qsz = ((cdw10 >> 16) & 0xFFFF) + 1;
        let cqid = ((cdw11 >> 16) & 0xFFFF) as u16;
        if qid < 1 || qid >= NVME_MAX_QUEUES || qsz < 2 || qsz > nvme_ctx::NVME_MAX_QSIZE || (cqid as i64) >= NVME_MAX_QUEUES || !ctrl.cqs[cqid as i64].active {
            post_cqe(ctrl, ram, 0, 0, cid, 0, 0x0101);
            return;
        }
        ctrl.sqs[qid] = NvmeSq { active: true, gpa: prp1, size: qsz, head: 0, tail: 0, cqid: cqid };
        post_cqe(ctrl, ram, 0, 0, cid, 0, 0);
        return;
    }

    if opc == 0x00 {
        // Delete I/O SQ
        let qid = (cdw10 & 0xFFFF) as i64;
        if qid >= 1 && qid < NVME_MAX_QUEUES { ctrl.sqs[qid].active = false; }
        post_cqe(ctrl, ram, 0, 0, cid, 0, 0);
        return;
    }

    if opc == 0x04 {
        // Delete I/O CQ
        let qid = (cdw10 & 0xFFFF) as i64;
        if qid >= 1 && qid < NVME_MAX_QUEUES { ctrl.cqs[qid].active = false; }
        post_cqe(ctrl, ram, 0, 0, cid, 0, 0);
        return;
    }

    if opc == 0x09 || opc == 0x0A {
        // Set Features (0x09) / Get Features (0x0A)
        let fid = cdw10 & 0xFF;
        var dw0: u32 = 0;
        if fid == 0x07 {
            // Number of Queues: 8 I/O SQs (7 zero-based), 8 I/O CQs (7 zero-based)
            dw0 = (7 << 16) | 7;
        } else if fid == 0x06 {
            dw0 = 1; // Volatile write cache enabled
        }
        post_cqe(ctrl, ram, 0, 0, cid, dw0, 0);
        return;
    }

    if opc == 0x02 {
        // Get Log Page (Error / SMART / FW Slot -> zeroed valid page)
        let numdl = ((cdw10 >> 16) & 0xFFFF) as u64;
        let bytes = (numdl + 1) * 4;
        let capped = if bytes > 4096 { 4096 } else { bytes };
        var zbuf: u8[4096] = [0; 4096];
        let _ = transfer_prp(ram, prp1, prp2, ctrl.page_size, true, zbuf[..(capped as i64)]);
        post_cqe(ctrl, ram, 0, 0, cid, 0, 0);
        return;
    }

    if opc == 0x0C {
        // Async Event Request: park silently (spec-compliant; do not complete until event)
        return;
    }

    // Abort (0x08) or other benign admin commands -> success
    post_cqe(ctrl, ram, 0, 0, cid, 0, 0);
}

fn handle_io_cmd(ctrl: NvmeController&, ram: const hv_backend::GuestRam&, sqid: u16, sqe: const u8[:]) {
    let opc = sqe[0];
    let cid = le16(sqe, 2);
    let prp1 = le64(sqe, 24);
    let prp2 = le64(sqe, 32);
    let slba = le64(sqe, 40);
    let nlb_zb = (le32(sqe, 48) & 0xFFFF) as u64;
    let cqid = ctrl.sqs[sqid as i64].cqid as i64;

    if opc == 0x00 {
        // Flush
        if ctrl.fd >= 0 && !ctrl.readonly { let _ = hv_backend::blk_fsync_raw(ctrl.fd); }
        post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0);
        return;
    }

    if opc == 0x02 {
        // Read
        if ctrl.total_blocks > nvme_ctx::NVME_MAX_DISK_BLOCKS || nlb_zb > nvme_ctx::NVME_MAX_NLB {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0080); // LBA Out of Range
            return;
        }
        let off, blen, ok_rng = nvme_ctx::validate_lba_range(slba, nlb_zb, ctrl.total_blocks);
        if !ok_rng || ctrl.fd < 0 {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0080);
            return;
        }
        var buf: u8[>..] = [];
        buf.resize(blen as i64, 0);
        let rn = hv_backend::blk_pread_raw(ctrl.fd, ffi::slice_ptr(buf[..]), blen, off);
        if rn < 0 {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0281); // Unrecovered Read Error
            return;
        }
        let ok_t = transfer_prp(ram, prp1, prp2, ctrl.page_size, true, buf[..]);
        if ok_t { ctrl.reads_completed += 1; }
        post_cqe(ctrl, ram, cqid, sqid, cid, 0, if ok_t { 0 } else { 0x0004 });
        return;
    }

    if opc == 0x01 {
        // Write
        if ctrl.readonly {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0182); // Attempted Write to Read Only Range
            return;
        }
        if ctrl.total_blocks > nvme_ctx::NVME_MAX_DISK_BLOCKS || nlb_zb > nvme_ctx::NVME_MAX_NLB {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0080);
            return;
        }
        let off, blen, ok_rng = nvme_ctx::validate_lba_range(slba, nlb_zb, ctrl.total_blocks);
        if !ok_rng || ctrl.fd < 0 {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0080);
            return;
        }
        var buf: u8[>..] = [];
        buf.resize(blen as i64, 0);
        if !transfer_prp(ram, prp1, prp2, ctrl.page_size, false, buf[..]) {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0004);
            return;
        }
        let wn = hv_backend::blk_pwrite_raw(ctrl.fd, ffi::slice_ptr(buf[..]), blen, off);
        if wn < 0 {
            post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0280); // Write Fault
            return;
        }
        ctrl.writes_completed += 1;
        post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0);
        return;
    }

    if opc == 0x04 {
        // Write Zeroes
        if !ctrl.readonly && ctrl.fd >= 0 && ctrl.total_blocks <= nvme_ctx::NVME_MAX_DISK_BLOCKS && nlb_zb <= nvme_ctx::NVME_MAX_NLB {
            let off, blen, ok_rng = nvme_ctx::validate_lba_range(slba, nlb_zb, ctrl.total_blocks);
            if ok_rng {
                var zbuf: u8[>..] = [];
                zbuf.resize(blen as i64, 0);
                let _ = hv_backend::blk_pwrite_raw(ctrl.fd, ffi::slice_ptr(zbuf[..]), blen, off);
            }
        }
        post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0);
        return;
    }

    if opc == 0x09 {
        // Dataset Management (TRIM/Deallocate) — no-op success
        post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0);
        return;
    }

    post_cqe(ctrl, ram, cqid, sqid, cid, 0, 0x0001); // Invalid Command Opcode
}

fn process_sq(ctrl: NvmeController&, ram: const hv_backend::GuestRam&, sqid: i64) {
    if sqid < 0 || sqid >= NVME_MAX_QUEUES || !ctrl.sqs[sqid].active { return; }
    let qsize = ctrl.sqs[sqid].size;
    if qsize < 2 || qsize > nvme_ctx::NVME_MAX_QSIZE { return; }
    var budget: i32 = 1024;
    while !nvme_ctx::queue_is_empty(ctrl.sqs[sqid].head, ctrl.sqs[sqid].tail) && budget > 0 {
        budget -= 1;
        let head = ctrl.sqs[sqid].head;
        var sqe: u8[64] = [0; 64];
        if !hv_backend::ram_read_bytes(ram, ctrl.sqs[sqid].gpa + (head as u64) * 64, sqe[..]) {
            break;
        }
        ctrl.sqs[sqid].head = nvme_ctx::queue_next_idx(head, qsize);
        if sqid == 0 {
            handle_admin_cmd(ctrl, ram, sqe[..]);
        } else {
            handle_io_cmd(ctrl, ram, sqid as u16, sqe[..]);
        }
    }
}

fn bar0_read(ctrl: const NvmeController&, off: u64, width: u64) -> u64 {
    if !ctrl.enabled { return 0; }
    // CAP (64-bit at 0x00): MQES=255 (256 entries), CQR=1, TO=40 (20s), DSTRD=0 (4B stride), CSS=1 (NVM), MPSMIN=0 (4K), MPSMAX=2 (16K)
    let cap: u64 = 0x00200020280100FF;
    if off == 0x00 { return if width == 8 { cap } else { cap & 0xFFFFFFFF }; }
    if off == 0x04 { return (cap >> 32) & 0xFFFFFFFF; }
    if off == 0x08 { return 0x00010400; } // VS: NVMe 1.4.0
    if off == 0x0C { return ctrl.intms as u64; }
    if off == 0x10 { return ctrl.intms as u64; }
    if off == 0x14 { return ctrl.cc as u64; }
    if off == 0x1C { return ctrl.csts as u64; }
    if off == 0x24 { return ctrl.aqa as u64; }
    if off == 0x28 { return if width == 8 { ctrl.asq } else { ctrl.asq & 0xFFFFFFFF }; }
    if off == 0x2C { return (ctrl.asq >> 32) & 0xFFFFFFFF; }
    if off == 0x30 { return if width == 8 { ctrl.acq } else { ctrl.acq & 0xFFFFFFFF }; }
    if off == 0x34 { return (ctrl.acq >> 32) & 0xFFFFFFFF; }
    // MSI-X Table at BAR0 + 0x2000 (16 entries * 16B = 256B)
    if off >= 0x2000 && off < 0x2100 {
        let idx = ((off - 0x2000) / 16) as i64;
        let f = (off - 0x2000) % 16;
        if f == 0 { return ctrl.msix_addr[idx] & 0xFFFFFFFF; }
        if f == 4 { return (ctrl.msix_addr[idx] >> 32) & 0xFFFFFFFF; }
        if f == 8 { return ctrl.msix_data[idx] as u64; }
        if f == 12 { return if ctrl.msix_masked[idx] { 1 } else { 0 }; }
    }
    return 0;
}

fn bar0_write(ctrl: NvmeController&, ram: const hv_backend::GuestRam&, off: u64, width: u64, val: u64) {
    if !ctrl.enabled { return; }
    if off == 0x0C {
        ctrl.intms |= (val & 0xFFFFFFFF) as u32;
        update_intx_level(ctrl);
        return;
    }
    if off == 0x10 {
        ctrl.intms &= ~((val & 0xFFFFFFFF) as u32);
        update_intx_level(ctrl);
        return;
    }
    if off == 0x14 {
        let new_cc = (val & 0xFFFFFFFF) as u32;
        let was_en = (ctrl.cc & 1) != 0;
        let now_en = (new_cc & 1) != 0;
        let shn = (new_cc >> 14) & 3;
        ctrl.cc = new_cc;
        if now_en && !was_en {
            let mps = ((new_cc >> 7) & 0xF) as u64;
            ctrl.page_size = if mps == 2 { 16384 } else { 4096 };
            let asqs = (ctrl.aqa & 0xFFF) + 1;
            let acqs = ((ctrl.aqa >> 16) & 0xFFF) + 1;
            ctrl.sqs[0] = NvmeSq { active: true, gpa: ctrl.asq & ~0xFFF, size: if asqs >= 2 { asqs } else { 2 }, head: 0, tail: 0, cqid: 0 };
            ctrl.cqs[0] = NvmeCq { active: true, gpa: ctrl.acq & ~0xFFF, size: if acqs >= 2 { acqs } else { 2 }, head: 0, tail: 0, phase: 1, ien: true, iv: 0 };
            ctrl.csts = 1; // RDY = 1
        } else if !now_en && was_en {
            for q in NVME_MAX_QUEUES {
                ctrl.sqs[q].active = false;
                ctrl.cqs[q].active = false;
            }
            ctrl.csts = 0; // RDY = 0
            update_intx_level(ctrl);
        }
        if shn != 0 {
            if ctrl.fd >= 0 && !ctrl.readonly { let _ = hv_backend::blk_fsync_raw(ctrl.fd); }
            ctrl.csts = (ctrl.csts & ~0x0C) | 0x08; // SHST = 2 (Shutdown complete)
        }
        return;
    }
    if off == 0x24 { ctrl.aqa = (val & 0xFFFFFFFF) as u32; return; }
    if off == 0x28 {
        if width == 8 { ctrl.asq = val; }
        else { ctrl.asq = (ctrl.asq & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF); }
        return;
    }
    if off == 0x2C { ctrl.asq = (ctrl.asq & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32); return; }
    if off == 0x30 {
        if width == 8 { ctrl.acq = val; }
        else { ctrl.acq = (ctrl.acq & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF); }
        return;
    }
    if off == 0x34 { ctrl.acq = (ctrl.acq & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32); return; }

    // Doorbells at 0x1000 + (2*qid)*4 (SQ tail) and 0x1000 + (2*qid + 1)*4 (CQ head)
    if off >= 0x1000 && off < 0x1100 {
        let db_idx = ((off - 0x1000) / 4) as i64;
        let qid = db_idx / 2;
        let is_cq = (db_idx % 2) == 1;
        let nv = (val & 0xFFFF) as u32;
        if qid < NVME_MAX_QUEUES {
            if is_cq {
                if ctrl.cqs[qid].active && nv < ctrl.cqs[qid].size {
                    ctrl.cqs[qid].head = nv;
                    update_intx_level(ctrl);
                }
            } else {
                if ctrl.sqs[qid].active && nv < ctrl.sqs[qid].size {
                    ctrl.sqs[qid].tail = nv;
                    process_sq(ctrl, ram, qid);
                }
            }
        }
        return;
    }

    // MSI-X Table at BAR0 + 0x2000
    if off >= 0x2000 && off < 0x2100 {
        let idx = ((off - 0x2000) / 16) as i64;
        let f = (off - 0x2000) % 16;
        if f == 0 { ctrl.msix_addr[idx] = (ctrl.msix_addr[idx] & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF); }
        else if f == 4 { ctrl.msix_addr[idx] = (ctrl.msix_addr[idx] & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32); }
        else if f == 8 { ctrl.msix_data[idx] = (val & 0xFFFFFFFF) as u32; }
        else if f == 12 { ctrl.msix_masked[idx] = (val & 1) != 0; }
    }
}
