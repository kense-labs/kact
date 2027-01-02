// Infrastructure Layer: Pure-K UEFI `fw_cfg` MMIO + DMA Controller (`0x0902_0000`).
// Serves ACPI 6.4 blobs (`etc/acpi/tables`, `etc/acpi/rsdp`, `etc/table-loader`),
// writable GOP `etc/ramfb`, `etc/boot-fail-wait`, and `etc/tpm/log` to AAVMF / TianoCore UEFI.

namespace fw_cfg;

import std;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.hypervisor.acpi_tables;
import src.infrastructure.hypervisor.ramfb_png;

const FW_CFG_SIGNATURE: u16 = 0x0000;
const FW_CFG_ID: u16 = 0x0001;
const FW_CFG_NB_CPUS: u16 = 0x0005;
const FW_CFG_FILE_DIR: u16 = 0x0019;
const FW_CFG_FILE_FIRST: u16 = 0x0020;

const DMA_CTL_ERROR: u32 = 0x01;
const DMA_CTL_READ: u32 = 0x02;
const DMA_CTL_SKIP: u32 = 0x04;
const DMA_CTL_SELECT: u32 = 0x08;
const DMA_CTL_WRITE: u32 = 0x10;

struct FwCfgFile {
    selector: u16 = 0,
    name: u8[..55] = "",
    writable: bool = false,
    is_ramfb: bool = false,
    arena_off: i64 = 0,
    arena_len: i64 = 0,
}

root struct FwCfgState {
    enabled: bool = false,
    ncpus: u16 = 1,
    selector: u16 = 0,
    offset: u64 = 0,
    dma_addr_hi: u32 = 0,
    ramfb: ramfb_png::RamfbState = ramfb_png::RamfbState {},
    files: FwCfgFile[>..] = [],
    blob_arena: u8[>..] = [],
    dir_blob: u8[>..] = [],
}

fn push_be16(out: u8[>..]&, v: u16) {
    out.push(((v >> 8) & 0xFF) as u8);
    out.push((v & 0xFF) as u8);
}

fn push_be32(out: u8[>..]&, v: u32) {
    out.push(((v >> 24) & 0xFF) as u8);
    out.push(((v >> 16) & 0xFF) as u8);
    out.push(((v >> 8) & 0xFF) as u8);
    out.push((v & 0xFF) as u8);
}

fn read_be32(b: const u8[:], off: i64) -> u32 {
    return ((b[off] as u32) << 24) | ((b[off + 1] as u32) << 16) |
           ((b[off + 2] as u32) << 8) | (b[off + 3] as u32);
}

fn read_be64(b: const u8[:], off: i64) -> u64 {
    return ((read_be32(b, off) as u64) << 32) | (read_be32(b, off + 4) as u64);
}

fn bswap16(v: u16) -> u16 { return ((v & 0xFF) << 8) | ((v >> 8) & 0xFF); }
fn bswap32(v: u32) -> u32 {
    return ((v & 0xFF) << 24) | (((v >> 8) & 0xFF) << 16) | (((v >> 16) & 0xFF) << 8) | ((v >> 24) & 0xFF);
}
fn bswap64(v: u64) -> u64 {
    let lo = bswap32((v & 0xFFFFFFFF) as u32) as u64;
    let hi = bswap32(((v >> 32) & 0xFFFFFFFF) as u32) as u64;
    return (lo << 32) | hi;
}

fn clip55(s: const u8[:]) -> u8[..55] {
    var out: u8[..55] = "";
    let n = if s.len < 55 { s.len } else { 55 };
    for i in n { out.push(s[i]); }
    return out;
}

fn add_file(st: FwCfgState&, name: const u8[:], payload: const u8[:], writable: bool, is_ramfb: bool) {
    let sel = (FW_CFG_FILE_FIRST as i64 + st.files.len) as u16;
    let off = st.blob_arena.len;
    st.blob_arena.append(payload);
    st.files.push(FwCfgFile {
        selector: sel,
        name: clip55(name),
        writable: writable,
        is_ramfb: is_ramfb,
        arena_off: off,
        arena_len: payload.len,
    });
}

fn rebuild_dir_blob(st: FwCfgState&) {
    st.dir_blob.clear();
    push_be32(st.dir_blob, st.files.len as u32);
    for i in st.files.len {
        push_be32(st.dir_blob, st.files[i].arena_len as u32);
        push_be16(st.dir_blob, st.files[i].selector);
        push_be16(st.dir_blob, 0);
        let nm = st.files[i].name[..];
        for k in 56 {
            st.dir_blob.push(if k < nm.len { nm[k] } else { 0 });
        }
    }
}

fn init_fw_cfg(
    st: FwCfgState&,
    ncpus: u32,
    gic_redist_base: u64,
    gic_redist_size: u64,
    enable_pcie: bool,
    enable_vtpm: bool
) {
    st.files.clear();
    st.blob_arena.clear();
    st.dir_blob.clear();
    st.ncpus = ncpus as u16;
    st.selector = 0;
    st.offset = 0;
    st.dma_addr_hi = 0;
    st.ramfb = ramfb_png::RamfbState {};

    var acpi = acpi_tables::AcpiBlobSet {};
    acpi_tables::build_acpi_64(ncpus, gic_redist_base, gic_redist_size, enable_pcie, enable_vtpm, acpi);

    add_file(st, "etc/acpi/tables", acpi.tables[..], false, false);
    add_file(st, "etc/acpi/rsdp", acpi.rsdp[..], false, false);
    add_file(st, "etc/table-loader", acpi.loader[..], false, false);

    var ramfb_init: u8[28] = [0; 28];
    add_file(st, "etc/ramfb", ramfb_init[..], true, true);

    var bfw: u8[4] = [0, 0, 0, 0];
    add_file(st, "etc/boot-fail-wait", bfw[..], false, false);

    if enable_vtpm {
        var tpmlog: u8[>..] = [];
        tpmlog.resize(65536, 0);
        add_file(st, "etc/tpm/log", tpmlog[..], true, false);
    }

    rebuild_dir_blob(st);
    st.enabled = true;
}

fn read_selected_byte(st: const FwCfgState&, off: u64) -> u8 {
    let sel = st.selector;
    if sel == FW_CFG_SIGNATURE {
        let sig = "QEMU";
        return if off < 4 { sig[off as i64] } else { 0 };
    }
    if sel == FW_CFG_ID {
        let id_bytes: u8[4] = [0x03, 0x00, 0x00, 0x00]; // Traditional + DMA
        return if off < 4 { id_bytes[off as i64] } else { 0 };
    }
    if sel == FW_CFG_NB_CPUS {
        if off == 0 { return (st.ncpus & 0xFF) as u8; }
        if off == 1 { return ((st.ncpus >> 8) & 0xFF) as u8; }
        return 0;
    }
    if sel == FW_CFG_FILE_DIR {
        return if off < (st.dir_blob.len as u64) { st.dir_blob[off as i64] } else { 0 };
    }
    if sel >= FW_CFG_FILE_FIRST {
        let idx = (sel - FW_CFG_FILE_FIRST) as i64;
        if idx >= 0 && idx < st.files.len {
            let f = st.files[idx];
            if (off as i64) < f.arena_len {
                return st.blob_arena[f.arena_off + (off as i64)];
            }
        }
    }
    return 0;
}

fn exec_dma(st: FwCfgState&, ram: const hv_backend::GuestRam&, desc_gpa: u64) {
    var desc: u8[16] = [0; 16];
    if !hv_backend::ram_read_bytes(ram, desc_gpa, desc[..]) { return; }
    let ctrl = read_be32(desc[..], 0);
    let len = read_be32(desc[..], 4) as u64;
    let addr = read_be64(desc[..], 8);

    if (ctrl & DMA_CTL_SELECT) != 0 {
        st.selector = ((ctrl >> 16) & 0xFFFF) as u16;
        st.offset = 0;
    }

    var err_flag: u32 = 0;
    if (ctrl & DMA_CTL_READ) != 0 && len > 0 {
        if len <= 16777216 {
            var tmp: u8[>..] = [];
            tmp.resize(len as i64, 0);
            for i in (len as i64) {
                tmp[i] = read_selected_byte(st, st.offset + (i as u64));
            }
            if !hv_backend::ram_write_bytes(ram, addr, tmp[..]) {
                err_flag = DMA_CTL_ERROR;
            }
            st.offset += len;
        } else {
            err_flag = DMA_CTL_ERROR;
        }
    } else if (ctrl & DMA_CTL_WRITE) != 0 && len > 0 {
        if st.selector >= FW_CFG_FILE_FIRST {
            let idx = (st.selector - FW_CFG_FILE_FIRST) as i64;
            if idx >= 0 && idx < st.files.len && st.files[idx].writable && len <= 1048576 {
                let f = st.files[idx];
                var tmp: u8[>..] = [];
                tmp.resize(len as i64, 0);
                if hv_backend::ram_read_bytes(ram, addr, tmp[..]) {
                    for i in (len as i64) {
                        let dst_i = (st.offset as i64) + i;
                        if dst_i < f.arena_len {
                            st.blob_arena[f.arena_off + dst_i] = tmp[i];
                        }
                    }
                    if f.is_ramfb {
                        let _ = ramfb_png::apply_cfg_bytes(st.ramfb, st.blob_arena[f.arena_off..(f.arena_off + f.arena_len)]);
                    }
                } else {
                    err_flag = DMA_CTL_ERROR;
                }
            }
        }
        st.offset += len;
    } else if (ctrl & DMA_CTL_SKIP) != 0 {
        st.offset += len;
    }

    // Write completion status (0 = success, DMA_CTL_ERROR = error) back to descriptor.control (BE32)
    var done_b: u8[4] = [0, 0, 0, (err_flag & 0xFF) as u8];
    let _ = hv_backend::ram_write_bytes(ram, desc_gpa, done_b[..]);
}

fn mmio_read(st: FwCfgState&, off: u64, width: u64) -> u64 {
    if !st.enabled { return 0; }
    if off == 0x00 {
        // Data register (big-endian stream read matching EDK2 QemuFwCfgMmioDxe)
        var v: u64 = 0;
        for i in width {
            let b = read_selected_byte(st, st.offset) as u64;
            st.offset += 1;
            v |= b << (i * 8);
        }
        return v;
    }
    if off == 0x10 {
        // DMA signature "QEMU CFG" in big-endian
        return bswap64(0x51454D5520434647);
    }
    return 0;
}

fn mmio_write(st: FwCfgState&, ram: const hv_backend::GuestRam&, off: u64, width: u64, val: u64) {
    if !st.enabled { return; }
    if off == 0x08 {
        // Selector register (big-endian 16-bit!)
        st.selector = bswap16((val & 0xFFFF) as u16);
        st.offset = 0;
        return;
    }
    if off == 0x10 {
        if width == 8 {
            let desc_gpa = bswap64(val);
            exec_dma(st, ram, desc_gpa);
        } else if width == 4 {
            st.dma_addr_hi = bswap32((val & 0xFFFFFFFF) as u32);
        }
        return;
    }
    if off == 0x14 && width == 4 {
        let lo = bswap32((val & 0xFFFFFFFF) as u32) as u64;
        let desc_gpa = ((st.dma_addr_hi as u64) << 32) | lo;
        exec_dma(st, ram, desc_gpa);
    }
}
