// Infrastructure Layer: Pure-K 2x16-bit Interleaved Intel/CFI NOR Flash (64 MiB).
// Powers UEFI PFLASH0 (read-only code ROM CFI probe) & PFLASH1 (persistent vars.fd NVRAM).
// Matches EDK2 ArmVirtQemu NorFlashDxe (`bank-width = 4`, `device-width = 2`, 256 KiB sectors).

namespace pflash_cfi;

import std;
import os;
import ffi;
import src.infrastructure.hypervisor.hv_backend;

const PFLASH_SIZE: u64 = 0x04000000;      // 64 MiB
const PFLASH_SECTOR_SIZE: u64 = 0x00040000; // 256 KiB (256 sectors)

const MODE_READ_ARRAY: u8 = 0xFF;
const MODE_READ_ID: u8 = 0x90;
const MODE_CFI_QUERY: u8 = 0x98;
const MODE_READ_STATUS: u8 = 0x70;
const MODE_PROGRAM_WORD: u8 = 0x40;
const MODE_BUF_COUNT: u8 = 0xE8;
const MODE_BUF_DATA: u8 = 0xE9;
const MODE_BUF_CONFIRM: u8 = 0xEA;
const MODE_ERASE_CONFIRM: u8 = 0x20;

root struct PflashState {
    enabled: bool = false,
    readonly: bool = true,
    fd: i32 = -1,
    ipa_base: u64 = 0,
    hv_hva: u64 = 0,
    hv_mapped: bool = false,
    mode: u8 = MODE_READ_ARRAY,
    status: u8 = 0x80,
    buf_rem: u32 = 0,
    buf: u8[>..] = [],
}

fn sync_hv_mapping(pf: PflashState&) {
    if pf.hv_hva == 0 { return; }
    let want_map = (pf.mode == MODE_READ_ARRAY);
    if want_map && !pf.hv_mapped {
        let flags = if pf.readonly { hv_backend::HV_MEM_READ | hv_backend::HV_MEM_EXEC } else { hv_backend::HV_MEM_READ };
        if hv_backend::hv_vm_map(pf.hv_hva, pf.ipa_base, PFLASH_SIZE, flags) == 0 {
            pf.hv_mapped = true;
        }
    } else if !want_map && pf.hv_mapped {
        let _ = hv_backend::hv_vm_unmap(pf.ipa_base, PFLASH_SIZE);
        pf.hv_mapped = false;
    }
}

fn init_flash(pf: PflashState&, path: const u8[:], readonly: bool, ipa_base: u64, map_hv: bool, err: u8[>..]&) -> bool {
    err.clear();
    pf.enabled = false;
    pf.readonly = readonly;
    pf.ipa_base = ipa_base;
    pf.hv_hva = 0;
    pf.hv_mapped = false;
    pf.mode = MODE_READ_ARRAY;
    pf.status = 0x80;
    pf.buf_rem = 0;
    pf.fd = -1;
    pf.buf.clear();

    if path.len == 0 { return true; }

    var p_c: u8[>..] = [];
    hv_backend::cstr_buf(path, p_c);
    if !readonly && !os::file_exists(path) {
        let crc = hv_backend::blk_create_sparse_raw(ffi::slice_ptr(p_c[..]), PFLASH_SIZE);
        if crc != 0 {
            err.append("failed to create vars.fd");
            return false;
        }
    }
    let fd = hv_backend::blk_open_raw(ffi::slice_ptr(p_c[..]), if readonly { 0 } else { 1 });
    if fd < 0 {
        err.append(str("failed to open pflash: ", path)[..]);
        return false;
    }
    pf.fd = fd as i32;
    let fsz = hv_backend::blk_size_raw(pf.fd);
    pf.buf.resize(PFLASH_SIZE as i64, if readonly { 0 } else { 0xFF });
    if fsz > 0 {
        let to_read: u64 = if (fsz as u64) > PFLASH_SIZE { PFLASH_SIZE } else { fsz as u64 };
        var off: u64 = 0;
        while off < to_read {
            let chunk = if to_read - off > 4194304 { 4194304 } else { to_read - off };
            let r = hv_backend::blk_pread_raw(pf.fd, ffi::slice_ptr(pf.buf[(off as i64)..]), chunk, off);
            if r <= 0 { break; }
            off += r as u64;
        }
    }
    if map_hv {
        let hva = hv_backend::hv_ram_alloc(PFLASH_SIZE);
        if hva == 0 {
            err.append("failed to allocate HVF pflash memory");
            hv_backend::fd_close(pf.fd);
            pf.fd = -1;
            return false;
        }
        pf.hv_hva = hva;
        hv_backend::ram_copy_in_raw(pf.hv_hva, 0, ffi::slice_ptr(pf.buf[..]), PFLASH_SIZE);
        let flags = if readonly { hv_backend::HV_MEM_READ | hv_backend::HV_MEM_EXEC } else { hv_backend::HV_MEM_READ };
        if hv_backend::hv_vm_map(pf.hv_hva, ipa_base, PFLASH_SIZE, flags) != 0 {
            err.append("failed to hv_vm_map pflash");
            hv_backend::hv_ram_free(pf.hv_hva, PFLASH_SIZE, 0);
            pf.hv_hva = 0;
            hv_backend::fd_close(pf.fd);
            pf.fd = -1;
            return false;
        }
        pf.hv_mapped = true;
    }
    pf.enabled = true;
    return true;
}

fn close_flash(pf: PflashState&) {
    if pf.hv_mapped {
        let _ = hv_backend::hv_vm_unmap(pf.ipa_base, PFLASH_SIZE);
        pf.hv_mapped = false;
    }
    if pf.hv_hva != 0 {
        hv_backend::hv_ram_free(pf.hv_hva, PFLASH_SIZE, 0);
        pf.hv_hva = 0;
    }
    if pf.fd >= 0 {
        if !pf.readonly { let _ = hv_backend::blk_fsync_raw(pf.fd); }
        hv_backend::fd_close(pf.fd);
        pf.fd = -1;
    }
    pf.buf.clear();
    pf.enabled = false;
}

fn cfi_query_byte(idx: u64) -> u8 {
    // 2x16-bit interleaved CFI table for 64 MiB total (32 MiB/chip, 256 sectors of 128 KiB/chip)
    if idx == 0x10 { return 0x51; } // 'Q'
    if idx == 0x11 { return 0x52; } // 'R'
    if idx == 0x12 { return 0x59; } // 'Y'
    if idx == 0x13 { return 0x01; } // Intel/Sharp Primary Algorithm
    if idx == 0x14 { return 0x00; }
    if idx == 0x15 { return 0x31; } // Primary Extended Query Table offset
    if idx == 0x16 { return 0x00; }
    if idx == 0x1B { return 0x45; } // Vcc min
    if idx == 0x1C { return 0x55; } // Vcc max
    if idx == 0x1F { return 0x07; }
    if idx == 0x20 { return 0x07; }
    if idx == 0x21 { return 0x0A; }
    if idx == 0x23 { return 0x04; }
    if idx == 0x24 { return 0x04; }
    if idx == 0x25 { return 0x04; }
    if idx == 0x27 { return 0x19; } // Device size = 2^25 = 32 MiB per chip (x2 = 64 MiB)
    if idx == 0x28 { return 0x02; } // x16 interface
    if idx == 0x29 { return 0x00; }
    if idx == 0x2A { return 0x0A; } // Max write buffer 2^10 = 1024 bytes
    if idx == 0x2B { return 0x00; }
    if idx == 0x2C { return 0x01; } // 1 erase block region
    if idx == 0x2D { return 0xFF; } // 256 blocks (low)
    if idx == 0x2E { return 0x00; } // 256 blocks (high)
    if idx == 0x2F { return 0x00; } // 128 KiB/chip = 0x0200 * 256B (low)
    if idx == 0x30 { return 0x02; } // 128 KiB/chip (high) -> x2 chips = 256 KiB erase block
    if idx == 0x31 { return 0x50; } // 'P'
    if idx == 0x32 { return 0x52; } // 'R'
    if idx == 0x33 { return 0x49; } // 'I'
    if idx == 0x34 { return 0x31; } // '1'
    if idx == 0x35 { return 0x30; } // '0'
    return 0;
}

fn cfi_interleave32(b: u8) -> u64 {
    let v = b as u64;
    return v | (v << 16);
}

fn read_array_val(pf: const PflashState&, off: u64, width: u64) -> u64 {
    if !pf.enabled || off + width > (pf.buf.len as u64) { return 0xFFFFFFFFFFFFFFFF; }
    var out: u64 = 0;
    for i in width {
        out |= (pf.buf[(off + i) as i64] as u64) << (i * 8);
    }
    return out;
}

fn persist_range(pf: PflashState&, off: u64, len: u64) {
    if pf.readonly || off + len > (pf.buf.len as u64) { return; }
    if pf.hv_hva != 0 {
        hv_backend::ram_copy_in_raw(pf.hv_hva, off, ffi::slice_ptr(pf.buf[(off as i64)..]), len);
    }
    if pf.fd >= 0 {
        let _ = hv_backend::blk_pwrite_raw(pf.fd, ffi::slice_ptr(pf.buf[(off as i64)..]), len, off);
    }
}

fn mmio_read(pf: const PflashState&, off: u64, width: u64) -> u64 {
    if !pf.enabled { return 0; }
    if pf.mode == MODE_READ_ARRAY {
        return read_array_val(pf, off, width);
    }
    if pf.mode == MODE_READ_STATUS || pf.mode == MODE_BUF_COUNT || pf.mode == MODE_BUF_DATA || pf.mode == MODE_BUF_CONFIRM {
        return cfi_interleave32(pf.status);
    }
    if pf.mode == MODE_CFI_QUERY {
        let qidx = (off >> 2) & 0xFF;
        return cfi_interleave32(cfi_query_byte(qidx));
    }
    if pf.mode == MODE_READ_ID {
        let qidx = (off >> 2) & 0xFF;
        if qidx == 0 { return cfi_interleave32(0x89); } // Intel manufacturer ID
        if qidx == 1 { return cfi_interleave32(0x18); } // Device ID
        return 0;
    }
    return read_array_val(pf, off, width);
}

fn mmio_write(pf: PflashState&, off: u64, width: u64, val: u64) {
    if !pf.enabled { return; }
    let cmd = (val & 0xFF) as u8;

    if pf.mode == MODE_PROGRAM_WORD {
        if !pf.readonly && off + width <= (pf.buf.len as u64) {
            for i in width {
                pf.buf[(off + i) as i64] = ((val >> (i * 8)) & 0xFF) as u8;
            }
            persist_range(pf, off, width);
        }
        pf.status = 0x80;
        pf.mode = MODE_READ_STATUS;
        return;
    }
    if pf.mode == MODE_BUF_COUNT {
        pf.buf_rem = ((val & 0xFFFF) as u32) + 1;
        pf.mode = MODE_BUF_DATA;
        return;
    }
    if pf.mode == MODE_BUF_DATA {
        if !pf.readonly && off + width <= (pf.buf.len as u64) {
            for i in width {
                pf.buf[(off + i) as i64] = ((val >> (i * 8)) & 0xFF) as u8;
            }
            persist_range(pf, off, width);
        }
        if pf.buf_rem > 1 {
            pf.buf_rem -= 1;
        } else {
            pf.buf_rem = 0;
            pf.mode = MODE_BUF_CONFIRM;
        }
        return;
    }
    if pf.mode == MODE_BUF_CONFIRM {
        pf.status = 0x80;
        pf.mode = if cmd == 0xD0 { MODE_READ_STATUS } else { MODE_READ_ARRAY };
        if !pf.readonly { sync_hv_mapping(pf); }
        return;
    }
    if pf.mode == MODE_ERASE_CONFIRM {
        if cmd == 0xD0 && !pf.readonly {
            let blk_off = (off / PFLASH_SECTOR_SIZE) * PFLASH_SECTOR_SIZE;
            if blk_off + PFLASH_SECTOR_SIZE <= (pf.buf.len as u64) {
                for i in PFLASH_SECTOR_SIZE {
                    pf.buf[(blk_off + i) as i64] = 0xFF;
                }
                persist_range(pf, blk_off, PFLASH_SECTOR_SIZE);
            }
            pf.status = 0x80;
            pf.mode = MODE_READ_STATUS;
        } else {
            pf.mode = MODE_READ_ARRAY;
        }
        if !pf.readonly { sync_hv_mapping(pf); }
        return;
    }

    // Command decode
    if cmd == 0xFF || cmd == 0xF0 {
        pf.mode = MODE_READ_ARRAY;
    } else if cmd == 0x98 {
        pf.mode = MODE_CFI_QUERY;
    } else if cmd == 0x90 {
        pf.mode = MODE_READ_ID;
    } else if cmd == 0x70 {
        pf.mode = MODE_READ_STATUS;
    } else if cmd == 0x50 {
        pf.status = 0x80;
        pf.mode = MODE_READ_ARRAY;
    } else if cmd == 0x40 || cmd == 0x10 {
        pf.mode = MODE_PROGRAM_WORD;
    } else if cmd == 0xE8 {
        pf.status = 0x80;
        pf.mode = MODE_BUF_COUNT;
    } else if cmd == 0x20 {
        pf.mode = MODE_ERASE_CONFIRM;
    } else if cmd == 0x60 {
        // Lock/unlock setup — accept & return to read array
        pf.mode = MODE_READ_ARRAY;
    }
    if !pf.readonly { sync_hv_mapping(pf); }
}
