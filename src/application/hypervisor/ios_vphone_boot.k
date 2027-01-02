// Application Layer: Apple Silicon iOS VPHONE600AP Direct EL1 Boot Profile (Phase 4B).
// Uses ONLY Apple's public Hypervisor.framework (Full SIP enabled) with 16KB IPA granule.
// Never bundles or distributes Apple firmware: requires user-provided local IPSW/PCC components.

namespace ios_vphone_boot;

import std;
import os;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.arm64_boot;
import src.infrastructure.hypervisor.hv_backend;

const APPLE_BOOT_ARGS_REVISION: u16 = 2;
const APPLE_BOOT_ARGS_VERSION: u16 = 2;
const APPLE_BOOT_ARGS_BYTES: i64 = 1024;
const IOS_BOOT_ARGS_OFFSET: u64 = 0x00100000;   // 1 MiB into RAM (16KB aligned)
const IOS_DTREE_OFFSET: u64 = 0x00140000;       // 1.25 MiB into RAM
const IOS_FB_OFFSET: u64 = 0x08000000;          // 128 MiB into RAM (393x852x4 framebuffer)

struct IosVphoneSpec {
    kernelcache_path: u8[..255] = "",
    devicetree_path: u8[..255] = "",
    sptm_path: u8[..255] = "",
    txm_path: u8[..255] = "",
    cmdline: u8[..255] = "serial=3 debug=0x14e -v",
    fb_width: u32 = 393,
    fb_height: u32 = 852,
}

fn put_u16_le(b: u8[:], off: i64, v: u16) {
    if off < 0 || off + 2 > b.len { return; }
    b[off] = (v & 0xFF) as u8;
    b[off + 1] = ((v >> 8) & 0xFF) as u8;
}

fn put_u32_le(b: u8[:], off: i64, v: u32) {
    if off < 0 || off + 4 > b.len { return; }
    b[off] = (v & 0xFF) as u8;
    b[off + 1] = ((v >> 8) & 0xFF) as u8;
    b[off + 2] = ((v >> 16) & 0xFF) as u8;
    b[off + 3] = ((v >> 24) & 0xFF) as u8;
}

fn put_u64_le(b: u8[:], off: i64, v: u64) {
    put_u32_le(b, off, (v & 0xFFFFFFFF) as u32);
    put_u32_le(b, off + 4, ((v >> 32) & 0xFFFFFFFF) as u32);
}

// Construct canonical ARM64 Apple XNU `boot_args` structure (Revision 2, Version 2)
fn build_apple_boot_args(
    ram_size: u64,
    dtree_gpa: u64,
    dtree_len: u32,
    top_of_kernel_data: u64,
    spec: const IosVphoneSpec&,
    out: u8[>..]&
) -> bool {
    out.clear();
    if !mem_map_ctx::is_valid_ram_size(ram_size) { return false; }
    out.resize(APPLE_BOOT_ARGS_BYTES, 0);
    let virt_base: u64 = 0xFFFFFFF007004000;
    let phys_base: u64 = mem_map_ctx::RAM_BASE;
    let fb_base: u64 = mem_map_ctx::RAM_BASE + IOS_FB_OFFSET;
    let stride: u64 = (spec.fb_width as u64) * 4;

    put_u16_le(out[..], 0, APPLE_BOOT_ARGS_REVISION);
    put_u16_le(out[..], 2, APPLE_BOOT_ARGS_VERSION);
    put_u64_le(out[..], 8, virt_base);
    put_u64_le(out[..], 16, phys_base);
    put_u64_le(out[..], 24, ram_size);
    put_u64_le(out[..], 32, top_of_kernel_data);
    // Boot_Video struct at offset 40: v_baseAddr, v_display=1, v_rowBytes, v_width, v_height, v_depth=32
    put_u64_le(out[..], 40, fb_base);
    put_u64_le(out[..], 48, 1);
    put_u64_le(out[..], 56, stride);
    put_u64_le(out[..], 64, spec.fb_width);
    put_u64_le(out[..], 72, spec.fb_height);
    put_u64_le(out[..], 80, 32);
    // machineType (offset 88), deviceTreeP (offset 96), deviceTreeLength (offset 104)
    put_u32_le(out[..], 88, 0x90); // VPHONE600AP BoardID
    put_u64_le(out[..], 96, dtree_gpa);
    put_u32_le(out[..], 104, dtree_len);
    // CommandLine at offset 108 (up to 608 bytes)
    let clen = min(spec.cmdline.len, 255);
    for i in clen { out[108 + i] = spec.cmdline[i]; }
    return true;
}

fn stage_vphone_payload(
    ram: const hv_backend::GuestRam&,
    spec: const IosVphoneSpec&,
    entry_gpa_out: u64&,
    boot_args_gpa_out: u64&,
    err_out: u8[>..]&
) -> bool {
    err_out.clear();
    if spec.kernelcache_path.len == 0 {
        err_out.append("ios-vphone profile requires user-supplied --kernel <kernelcache.bin> (Apple firmware is never bundled)");
        return false;
    }
    var kc: u8[>..] = [];
    if !os::read_file(spec.kernelcache_path[..], kc) || kc.len < 64 {
        err_out.append("failed to read user-supplied kernelcache");
        return false;
    }
    let entry_gpa = mem_map_ctx::RAM_BASE + mem_map_ctx::KERNEL_LOAD_OFFSET;
    if !hv_backend::ram_write_bytes(ram, entry_gpa, kc[..]) {
        err_out.append("kernelcache exceeds guest RAM");
        return false;
    }

    var dtree_len: u32 = 0;
    let dtree_gpa = mem_map_ctx::RAM_BASE + IOS_DTREE_OFFSET;
    if spec.devicetree_path.len > 0 {
        var dt: u8[>..] = [];
        if !os::read_file(spec.devicetree_path[..], dt) || dt.len == 0 {
            err_out.append("failed to read user-supplied devicetree");
            return false;
        }
        if !hv_backend::ram_write_bytes(ram, dtree_gpa, dt[..]) {
            err_out.append("devicetree exceeds guest RAM");
            return false;
        }
        dtree_len = dt.len as u32;
    }

    let boot_args_gpa = mem_map_ctx::RAM_BASE + IOS_BOOT_ARGS_OFFSET;
    let top_kdata = ((entry_gpa + (kc.len as u64) + 16383) / 16384) * 16384;
    var ba: u8[>..] = [];
    if !build_apple_boot_args(ram.size, dtree_gpa, dtree_len, top_kdata, spec, ba) {
        err_out.append("failed to construct Apple boot_args");
        return false;
    }
    if !hv_backend::ram_write_bytes(ram, boot_args_gpa, ba[..]) {
        err_out.append("failed to map Apple boot_args into RAM");
        return false;
    }
    entry_gpa_out = entry_gpa;
    boot_args_gpa_out = boot_args_gpa;
    return true;
}
