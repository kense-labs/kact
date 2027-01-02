// Infrastructure Layer: Pure-K UEFI GOP `ramfb` Framebuffer + Zero-Dependency PNG Encoder.
// Captures Windows 11 / UEFI linear XRGB8888 guest framebuffer to valid PNG via `kvmm.sock` `screendump`.

namespace ramfb_png;

import std;
import os;
import src.infrastructure.hypervisor.hv_backend;

const DRM_FORMAT_XRGB8888: u32 = 0x34325258; // 'XR24'

struct RamfbState {
    configured: bool = false,
    gpa: u64 = 0,
    fourcc: u32 = 0,
    flags: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    stride: u32 = 0,
}

fn read_be32(b: const u8[:], off: i64) -> u32 {
    return ((b[off] as u32) << 24) | ((b[off + 1] as u32) << 16) |
           ((b[off + 2] as u32) << 8) | (b[off + 3] as u32);
}

fn read_be64(b: const u8[:], off: i64) -> u64 {
    return ((read_be32(b, off) as u64) << 32) | (read_be32(b, off + 4) as u64);
}

fn push_be32(out: u8[>..]&, v: u32) {
    out.push(((v >> 24) & 0xFF) as u8);
    out.push(((v >> 16) & 0xFF) as u8);
    out.push(((v >> 8) & 0xFF) as u8);
    out.push((v & 0xFF) as u8);
}

// Parse big-endian 28-byte QEMU ramfb config written by UEFI QemuRamfbDxe via fw_cfg DMA.
fn apply_cfg_bytes(rf: RamfbState&, cfg28: const u8[:]) -> bool {
    if cfg28.len < 28 { return false; }
    let addr = read_be64(cfg28, 0);
    let fourcc = read_be32(cfg28, 8);
    let flags = read_be32(cfg28, 12);
    let w = read_be32(cfg28, 16);
    let h = read_be32(cfg28, 20);
    let stride = read_be32(cfg28, 24);
    if addr == 0 || w == 0 || h == 0 || w > 4096 || h > 4096 { return false; }
    rf.gpa = addr;
    rf.fourcc = fourcc;
    rf.flags = flags;
    rf.width = w;
    rf.height = h;
    rf.stride = if stride >= w * 4 { stride } else { w * 4 };
    rf.configured = true;
    return true;
}

fn crc32_bytes(data: const u8[:]) -> u32 {
    var crc: u32 = 0xFFFFFFFF;
    for i in data.len {
        crc ^= data[i] as u32;
        for _ in 8 {
            if (crc & 1) != 0 { crc = (crc >> 1) ^ 0xEDB88320; }
            else { crc >>= 1; }
        }
    }
    return crc ^ 0xFFFFFFFF;
}

fn append_png_chunk(out: u8[>..]&, ctype: const u8[:], payload: const u8[:]) {
    push_be32(out, payload.len as u32);
    let start = out.len;
    out.append(ctype);
    out.append(payload);
    let crc = crc32_bytes(out[start..]);
    push_be32(out, crc);
}

// Encode guest RAMFB XRGB8888 framebuffer directly into a standards-compliant RGB8 PNG file (RFC 2083 + RFC 1950/1951).
fn dump_screendump_png(ram: const hv_backend::GuestRam&, rf: const RamfbState&, path: const u8[:], err: u8[>..]&) -> bool {
    err.clear();
    if !rf.configured || rf.width == 0 || rf.height == 0 {
        err.append("ramfb framebuffer not yet initialized by UEFI GOP");
        return false;
    }
    let w = rf.width as i64;
    let h = rf.height as i64;
    let stride = rf.stride as u64;

    var raw_scan: u8[>..] = [];
    var row_in: u8[>..] = [];
    row_in.resize(w * 4, 0);

    var adler_a: u32 = 1;
    var adler_b: u32 = 0;

    for y in h {
        let row_gpa = rf.gpa + (y as u64) * stride;
        if !hv_backend::ram_read_bytes(ram, row_gpa, row_in[..]) {
            err.append("ramfb framebuffer GPA out of guest RAM bounds");
            return false;
        }
        // PNG filter type 0 (None)
        raw_scan.push(0);
        adler_a = (adler_a + 0) % 65521;
        adler_b = (adler_b + adler_a) % 65521;
        for x in w {
            // XRGB8888 little-endian memory order: [B, G, R, X]
            let b = row_in[x * 4 + 0];
            let g = row_in[x * 4 + 1];
            let r = row_in[x * 4 + 2];
            raw_scan.push(r);
            adler_a = (adler_a + (r as u32)) % 65521; adler_b = (adler_b + adler_a) % 65521;
            raw_scan.push(g);
            adler_a = (adler_a + (g as u32)) % 65521; adler_b = (adler_b + adler_a) % 65521;
            raw_scan.push(b);
            adler_a = (adler_a + (b as u32)) % 65521; adler_b = (adler_b + adler_a) % 65521;
        }
    }

    // Wrap raw scanlines in RFC 1950 zlib stream with uncompressed RFC 1951 stored blocks (max 65535B/block)
    var zlib: u8[>..] = [];
    zlib.push(0x78); // CMF: deflate 32K window
    zlib.push(0x01); // FLG: no dict, check bits valid (0x7801 % 31 == 0)
    var pos: i64 = 0;
    while pos < raw_scan.len {
        let rem = raw_scan.len - pos;
        let blk: u16 = if rem > 65535 { 65535 } else { rem as u16 };
        let is_last: u8 = if pos + (blk as i64) >= raw_scan.len { 1 } else { 0 };
        zlib.push(is_last); // BFINAL | BTYPE=00 (stored)
        zlib.push((blk & 0xFF) as u8);
        zlib.push(((blk >> 8) & 0xFF) as u8);
        let nblk: u16 = ~blk;
        zlib.push((nblk & 0xFF) as u8);
        zlib.push(((nblk >> 8) & 0xFF) as u8);
        zlib.append(raw_scan[pos..(pos + (blk as i64))]);
        pos += blk as i64;
    }
    push_be32(zlib, (adler_b << 16) | adler_a);

    var png: u8[>..] = [];
    png.push(0x89); png.push(0x50); png.push(0x4E); png.push(0x47);
    png.push(0x0D); png.push(0x0A); png.push(0x1A); png.push(0x0A);

    var ihdr: u8[>..] = [];
    push_be32(ihdr, rf.width);
    push_be32(ihdr, rf.height);
    ihdr.push(8); // bit depth
    ihdr.push(2); // color type: Truecolor RGB
    ihdr.push(0); // compression
    ihdr.push(0); // filter
    ihdr.push(0); // interlace
    append_png_chunk(png, "IHDR", ihdr[..]);
    append_png_chunk(png, "IDAT", zlib[..]);
    append_png_chunk(png, "IEND", "");

    if !os::write_file(path, png[..]) {
        err.append("failed writing PNG screendump");
        return false;
    }
    return true;
}
