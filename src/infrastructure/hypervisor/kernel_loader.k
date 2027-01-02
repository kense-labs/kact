// Infrastructure Layer: Pure-K Kernel Loader with Native RFC 1952 Gzip / RFC 1951 DEFLATE Inflate,
// ARM64 Linux/Android GKI Image Validation, Raw Bare-Metal Payload Loader, and Ramdisk Loader.

namespace kernel_loader;

import std;
import os;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.arm64_boot;
import .hv_backend;

const WIN_SIZE: i64 = 32768;
const WIN_MASK: i64 = 32767;
const MAX_BITS: i64 = 15;
const MAX_KERNEL_UNCOMPRESSED: i64 = 134217728; // 128 MiB ceiling

struct HuffTable {
    counts: i32[16] = [0; 16],
    symbols: u16[320] = [0; 320],
}

fn huff_build(tbl: HuffTable&, lengths: const i32[:], num_syms: i64) -> bool {
    for i in 16 { tbl.counts[i] = 0; }
    for i in num_syms {
        let l = lengths[i];
        if l < 0 || l > MAX_BITS { return false; }
        tbl.counts[l] += 1;
    }
    if tbl.counts[0] == num_syms { return true; }
    var left: i32 = 1;
    for b in 1..16 {
        left = (left << 1) - tbl.counts[b];
        if left < 0 { return false; }
    }
    var offs: i32[16] = [0; 16];
    offs[1] = 0;
    for b in 1..15 { offs[b + 1] = offs[b] + tbl.counts[b]; }
    for sym in num_syms {
        let l = lengths[sym];
        if l != 0 {
            let pos = offs[l];
            if pos < 0 || pos >= 320 { return false; }
            tbl.symbols[pos] = sym as u16;
            offs[l] = pos + 1;
        }
    }
    return true;
}

root struct InflateCtx {
    src: u8[>..] = [],
    pos: i64 = 0,
    bitbuf: u64 = 0,
    bitcnt: i32 = 0,
    win: u8[32768] = [0; 32768],
    wpos: i64 = 0,
    out: u8[>..] = [],
    err: bool = false,
}

fn need_bits(st: InflateCtx&, n: i32) -> bool {
    while st.bitcnt < n {
        if st.pos >= st.src.len { st.err = true; return false; }
        st.bitbuf |= (st.src[st.pos] as u64) << (st.bitcnt as u64);
        st.pos += 1;
        st.bitcnt += 8;
    }
    return true;
}

fn get_bits(st: InflateCtx&, n: i32) -> u32 {
    if n == 0 { return 0; }
    if !need_bits(st, n) { return 0; }
    let v = (st.bitbuf & ((1 as u64 << (n as u64)) - 1)) as u32;
    st.bitbuf >>= (n as u64);
    st.bitcnt -= n;
    return v;
}

fn huff_decode(st: InflateCtx&, tbl: const HuffTable&) -> i32 {
    var code: i32 = 0;
    var first: i32 = 0;
    var index: i32 = 0;
    for b in 1..16 {
        code |= get_bits(st, 1) as i32;
        if st.err { return -1; }
        let cnt = tbl.counts[b];
        if code - cnt < first {
            let sym_idx = index + (code - first);
            if sym_idx < 0 || sym_idx >= 320 { st.err = true; return -1; }
            return tbl.symbols[sym_idx];
        }
        index += cnt;
        first = (first + cnt) << 1;
        code <<= 1;
    }
    st.err = true;
    return -1;
}

fn emit_byte(st: InflateCtx&, b: u8) -> bool {
    if st.out.len >= MAX_KERNEL_UNCOMPRESSED { st.err = true; return false; }
    st.win[st.wpos] = b;
    st.wpos = (st.wpos + 1) & WIN_MASK;
    st.out.push(b);
    return true;
}

fn decode_codes(st: InflateCtx&, lit_t: const HuffTable&, dist_t: const HuffTable&) -> bool {
    let len_base: i32[29] = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258];
    let len_ext: i32[29] = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0];
    let dist_base: i32[30] = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577];
    let dist_ext: i32[30] = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13];
    while true {
        let sym = huff_decode(st, lit_t);
        if st.err || sym < 0 { return false; }
        if sym < 256 {
            if !emit_byte(st, sym as u8) { return false; }
        } else if sym == 256 {
            return true;
        } else {
            let lidx = sym - 257;
            if lidx < 0 || lidx >= 29 { st.err = true; return false; }
            let length = len_base[lidx] + (get_bits(st, len_ext[lidx]) as i32);
            if st.err { return false; }
            let dsym = huff_decode(st, dist_t);
            if st.err || dsym < 0 || dsym >= 30 { st.err = true; return false; }
            let dist = dist_base[dsym] + (get_bits(st, dist_ext[dsym]) as i32);
            if st.err || dist <= 0 || dist > WIN_SIZE { st.err = true; return false; }
            for _ in length {
                let b = st.win[(st.wpos - dist) & WIN_MASK];
                if !emit_byte(st, b) { return false; }
            }
        }
    }
    return false;
}

fn inflate_fixed(st: InflateCtx&) -> bool {
    var lit_l: i32[288] = [0; 288];
    for i in 0..144 { lit_l[i] = 8; }
    for i in 144..256 { lit_l[i] = 9; }
    for i in 256..280 { lit_l[i] = 7; }
    for i in 280..288 { lit_l[i] = 8; }
    var dist_l: i32[30] = [5; 30];
    var lit_t = HuffTable {};
    var dist_t = HuffTable {};
    if !huff_build(lit_t, lit_l[..], 288) || !huff_build(dist_t, dist_l[..], 30) { return false; }
    return decode_codes(st, lit_t, dist_t);
}

fn inflate_dynamic(st: InflateCtx&) -> bool {
    let order: i32[19] = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15];
    let nlen = (get_bits(st, 5) as i32) + 257;
    let ndist = (get_bits(st, 5) as i32) + 1;
    let ncode = (get_bits(st, 4) as i32) + 4;
    if st.err || nlen > 286 || ndist > 30 || ncode > 19 { return false; }
    var clens: i32[19] = [0; 19];
    for i in ncode {
        clens[order[i]] = get_bits(st, 3) as i32;
        if st.err { return false; }
    }
    var code_t = HuffTable {};
    if !huff_build(code_t, clens[..], 19) { return false; }
    var all_l: i32[320] = [0; 320];
    let total = nlen + ndist;
    var idx: i32 = 0;
    while idx < total {
        let sym = huff_decode(st, code_t);
        if st.err || sym < 0 { return false; }
        if sym < 16 {
            all_l[idx] = sym;
            idx += 1;
        } else if sym == 16 {
            if idx == 0 { return false; }
            let rep = (get_bits(st, 2) as i32) + 3;
            let prev = all_l[idx - 1];
            for _ in rep { if idx >= total { return false; } all_l[idx] = prev; idx += 1; }
        } else if sym == 17 {
            let rep = (get_bits(st, 3) as i32) + 3;
            for _ in rep { if idx >= total { return false; } all_l[idx] = 0; idx += 1; }
        } else if sym == 18 {
            let rep = (get_bits(st, 7) as i32) + 11;
            for _ in rep { if idx >= total { return false; } all_l[idx] = 0; idx += 1; }
        } else {
            return false;
        }
    }
    var lit_t = HuffTable {};
    var dist_t = HuffTable {};
    if !huff_build(lit_t, all_l[..nlen], nlen) { return false; }
    if !huff_build(dist_t, all_l[nlen..total], ndist) { return false; }
    return decode_codes(st, lit_t, dist_t);
}

// Pure-K RFC 1951 raw DEFLATE inflate (reused by both Gzip kernel loader & QCOW2 compressed clusters)
fn inflate_raw_bytes(raw: const u8[:], max_out: i64, out: u8[>..]&) -> bool {
    out.clear();
    var st = InflateCtx {};
    st.src.append(raw);
    var bfinal: u32 = 0;
    while bfinal == 0 {
        bfinal = get_bits(st, 1);
        let btype = get_bits(st, 2);
        if st.err { return false; }
        if btype == 0 {
            st.bitbuf = 0;
            st.bitcnt = 0;
            if st.pos + 4 > st.src.len { return false; }
            let blen = (st.src[st.pos] as i64) | ((st.src[st.pos + 1] as i64) << 8);
            st.pos += 4;
            if st.pos + blen > st.src.len { return false; }
            for i in blen {
                if !emit_byte(st, st.src[st.pos + i]) { return false; }
                if max_out > 0 && st.out.len > max_out { return false; }
            }
            st.pos += blen;
        } else if btype == 1 {
            if !inflate_fixed(st) { return false; }
        } else if btype == 2 {
            if !inflate_dynamic(st) { return false; }
        } else {
            return false;
        }
        if max_out > 0 && st.out.len > max_out { return false; }
    }
    out.append(st.out[..]);
    return true;
}

fn gunzip_bytes(raw: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if raw.len < 18 || raw[0] != 0x1F || raw[1] != 0x8B || raw[2] != 8 { return false; }
    let flg = raw[3];
    var p: i64 = 10;
    if (flg & 4) != 0 {
        if p + 2 > raw.len { return false; }
        let xlen = (raw[p] as i64) | ((raw[p + 1] as i64) << 8);
        p += 2 + xlen;
    }
    if (flg & 8) != 0 { while p < raw.len && raw[p] != 0 { p += 1; } p += 1; }
    if (flg & 16) != 0 { while p < raw.len && raw[p] != 0 { p += 1; } p += 1; }
    if (flg & 2) != 0 { p += 2; }
    if p >= raw.len { return false; }
    return inflate_raw_bytes(raw[p..], MAX_KERNEL_UNCOMPRESSED, out);
}

struct LoadedKernel {
    entry_gpa: u64 = 0,
    image_bytes: u64 = 0,
    page_size: u64 = 4096,
    was_gzip: bool = false,
}

fn load_kernel_into_ram(ram: const hv_backend::GuestRam&, path: const u8[:], raw_mode: bool, out_info: LoadedKernel&, err_out: u8[>..]&) -> bool {
    err_out.clear();
    var file_raw: u8[>..] = [];
    if !os::read_file(path, file_raw) || file_raw.len == 0 {
        err_out.append(str("failed to read kernel file: ", path)[..]);
        return false;
    }

    var img: u8[>..] = [];
    if !raw_mode && file_raw.len >= 18 && file_raw[0] == 0x1F && file_raw[1] == 0x8B {
        if !gunzip_bytes(file_raw[..], img) {
            err_out.append("failed to gunzip ARM64 kernel Image");
            return false;
        }
        out_info.was_gzip = true;
    } else {
        img.append(file_raw[..]);
        out_info.was_gzip = false;
    }

    let load_gpa = mem_map_ctx::RAM_BASE + mem_map_ctx::KERNEL_LOAD_OFFSET;
    if !raw_mode {
        if img.len < 64 { err_out.append("kernel image < 64 bytes"); return false; }
        let image_size = arm64_boot_ctx::read_u64_le(img[..], 16);
        let flags = arm64_boot_ctx::read_u64_le(img[..], 24);
        let magic = arm64_boot_ctx::read_u32_le(img[..], 56);
        if !mem_map_ctx::is_valid_ram_size(ram.size) { err_out.append("invalid guest ram size"); return false; }
        if !arm64_boot_ctx::validate_arm64_image_header(magic, image_size, img.len as u64, ram.size) {
            err_out.append("invalid ARM64 Linux Image header (expected ARMd magic & RAM fit)");
            return false;
        }
        out_info.page_size = arm64_boot_ctx::arm64_image_page_size(flags);
    } else {
        out_info.page_size = 4096;
    }

    if !hv_backend::ram_write_bytes(ram, load_gpa, img[..]) {
        err_out.append("failed to copy kernel image into guest RAM");
        return false;
    }
    out_info.entry_gpa = load_gpa;
    out_info.image_bytes = img.len as u64;
    return true;
}

fn load_ramdisk_into_ram(ram: const hv_backend::GuestRam&, path: const u8[:], start_out: u64&, end_out: u64&, err_out: u8[>..]&) -> bool {
    start_out = 0;
    end_out = 0;
    err_out.clear();
    if path.len == 0 { return true; }
    var raw: u8[>..] = [];
    if !os::read_file(path, raw) || raw.len == 0 {
        err_out.append(str("failed to read ramdisk: ", path)[..]);
        return false;
    }
    let rd_gpa = mem_map_ctx::RAM_BASE + mem_map_ctx::RAMDISK_LOAD_OFFSET;
    if !hv_backend::ram_write_bytes(ram, rd_gpa, raw[..]) {
        err_out.append("failed to copy ramdisk into guest RAM");
        return false;
    }
    start_out = rd_gpa;
    end_out = rd_gpa + (raw.len as u64);
    return true;
}
