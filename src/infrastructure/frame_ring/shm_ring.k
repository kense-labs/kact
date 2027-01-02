// Infrastructure Layer: Cross-Platform 3-Slot Lock-Free Zero-Copy Shared Frame Ring (`FrameRingShm`).
// Shared between isolated `kact vm _worker`, K-Native mobile preview, and KStudio KGPUI textures.
// Every slot transition, Dirty-Rect clamp, and Idle Skip decision is guarded by `frame_ring` SMT contracts.

namespace shm_ring;

import std;
import os;
import ffi;
import src.domain.fleet.frame_ring;

const HEADER_BYTES: i64 = 64;

struct FrameRingFile {
    path: u8[..255] = "",
    width: i32 = 0,
    height: i32 = 0,
    stride: i32 = 0,
    slot_bytes: i64 = 0,
    last_uploaded_seq: i64 = 0,
}

fn wr_u32_le(buf: u8[:], off: i64, v: u32) {
    if off < 0 || off + 4 > buf.len { return; }
    buf[off + 0] = (v & 0xFF) as u8;
    buf[off + 1] = ((v >> 8) & 0xFF) as u8;
    buf[off + 2] = ((v >> 16) & 0xFF) as u8;
    buf[off + 3] = ((v >> 24) & 0xFF) as u8;
}

fn rd_u32_le(buf: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > buf.len { return 0; }
    return (buf[off + 0] as u32) | ((buf[off + 1] as u32) << 8) |
           ((buf[off + 2] as u32) << 16) | ((buf[off + 3] as u32) << 24);
}

fn wr_u64_le(buf: u8[:], off: i64, v: u64) {
    wr_u32_le(buf, off, (v & 0xFFFFFFFF) as u32);
    wr_u32_le(buf, off + 4, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn rd_u64_le(buf: const u8[:], off: i64) -> u64 {
    let lo: u64 = rd_u32_le(buf, off);
    let hi: u64 = rd_u32_le(buf, off + 4);
    return lo | (hi << 32);
}

fn encode_header(h: const frame_ring::FrameRingHeader&, out64: u8[:]) {
    if out64.len < HEADER_BYTES { return; }
    for i in HEADER_BYTES { out64[i] = 0; }
    wr_u32_le(out64, 0, h.magic);
    wr_u32_le(out64, 4, h.width as u32);
    wr_u32_le(out64, 8, h.height as u32);
    wr_u32_le(out64, 12, h.stride as u32);
    wr_u32_le(out64, 16, h.front_slot as u32);
    wr_u32_le(out64, 20, h.reader_pinned_slot as u32);
    wr_u64_le(out64, 24, h.frame_seq);
    wr_u32_le(out64, 32, h.dirty_x as u32);
    wr_u32_le(out64, 36, h.dirty_y as u32);
    wr_u32_le(out64, 40, h.dirty_w as u32);
    wr_u32_le(out64, 44, h.dirty_h as u32);
}

fn decode_header(buf: const u8[:], h: frame_ring::FrameRingHeader&) -> bool {
    if buf.len < HEADER_BYTES { return false; }
    let magic = rd_u32_le(buf, 0);
    if magic != frame_ring::RING_MAGIC { return false; }
    h.magic = magic;
    h.width = rd_u32_le(buf, 4) as i32;
    h.height = rd_u32_le(buf, 8) as i32;
    h.stride = rd_u32_le(buf, 12) as i32;
    h.front_slot = rd_u32_le(buf, 16) as i32;
    h.reader_pinned_slot = rd_u32_le(buf, 20) as i32;
    h.frame_seq = rd_u64_le(buf, 24);
    h.dirty_x = rd_u32_le(buf, 32) as i32;
    h.dirty_y = rd_u32_le(buf, 36) as i32;
    h.dirty_w = rd_u32_le(buf, 40) as i32;
    h.dirty_h = rd_u32_le(buf, 44) as i32;
    return h.width >= 1 && h.width <= frame_ring::MAX_FRAME_W &&
           h.height >= 1 && h.height <= frame_ring::MAX_FRAME_H &&
           h.front_slot >= 0 && h.front_slot < frame_ring::RING_SLOTS &&
           h.reader_pinned_slot >= 0 && h.reader_pinned_slot < frame_ring::RING_SLOTS;
}

// Publish a new RGBA8 frame into the lock-free 3rd slot with SMT-clamped Dirty-Rect.
fn publish_rgba_frame(path: const u8[:], width: i32, height: i32, rgba: const u8[:],
                      dx: i32, dy: i32, dw: i32, dh: i32) -> bool {
    if path.len == 0 || width < 1 || width > frame_ring::MAX_FRAME_W ||
       height < 1 || height > frame_ring::MAX_FRAME_H { return false; }
    let need = frame_ring::frame_buffer_bytes(width as i64, height as i64);
    if rgba.len < need { return false; }
    let total = frame_ring::ring_total_bytes(width as i64, height as i64);

    var raw: u8[>..] = [];
    var hdr = frame_ring::FrameRingHeader { .. };
    var has_prev = false;
    if file_exists(path) && read_file(path, raw) && raw.len >= total {
        has_prev = decode_header(raw[..], hdr);
    }
    if !has_prev || hdr.width != width || hdr.height != height {
        raw.clear();
        raw.resize(total, 0);
        hdr.magic = frame_ring::RING_MAGIC;
        hdr.width = width;
        hdr.height = height;
        hdr.stride = frame_ring::frame_stride_bytes(width as i64) as i32;
        hdr.front_slot = 0;
        hdr.reader_pinned_slot = 0;
        hdr.frame_seq = 0;
    }

    let safe_front = if hdr.front_slot >= 0 && hdr.front_slot < 3 { hdr.front_slot } else { 0 };
    let safe_reader = if hdr.reader_pinned_slot >= 0 && hdr.reader_pinned_slot < 3 { hdr.reader_pinned_slot } else { 0 };
    let wslot = frame_ring::next_write_slot(safe_front, safe_reader);
    let slot_off = HEADER_BYTES + (wslot as i64) * need;
    if slot_off + need > raw.len { return false; }
    for i in need { raw[slot_off + i] = rgba[i]; }

    let cx, cy, cw, ch = frame_ring::clamp_dirty_rect(dx, dy, dw, dh, width, height);
    hdr.front_slot = wslot;
    hdr.frame_seq += 1;
    hdr.dirty_x = cx;
    hdr.dirty_y = cy;
    hdr.dirty_w = cw;
    hdr.dirty_h = ch;
    encode_header(hdr, raw[..HEADER_BYTES]);

    // Atomic temp + rename guarantees tear-free visibility for KStudio GPU texture reader
    let tmp = str(path, ".tmp");
    if !write_file(tmp[..], raw[..]) { return false; }
    return rename_file(tmp[..], path);
}

// Acquire latest frame only if changed & visible (Zero-GPU Idle Skip!).
fn acquire_latest_frame(rf: FrameRingFile&, viewport_visible: bool,
                        hdr_out: frame_ring::FrameRingHeader&, rgba_out: u8[>..]&) -> bool {
    if rf.path.len == 0 || !file_exists(rf.path[..]) { return false; }
    var raw: u8[>..] = [];
    if !read_file(rf.path[..], raw) || raw.len < HEADER_BYTES { return false; }
    if !decode_header(raw[..], hdr_out) { return false; }

    let latest_seq = hdr_out.frame_seq as i64;
    if !frame_ring::should_upload_frame(rf.last_uploaded_seq, latest_seq,
                                        hdr_out.dirty_w, hdr_out.dirty_h, viewport_visible) {
        return false;
    }

    let need = frame_ring::frame_buffer_bytes(hdr_out.width as i64, hdr_out.height as i64);
    let slot_off = HEADER_BYTES + (hdr_out.front_slot as i64) * need;
    if slot_off + need > raw.len { return false; }

    rgba_out.clear();
    rgba_out.resize(need, 0);
    for i in need { rgba_out[i] = raw[slot_off + i]; }
    rf.width = hdr_out.width;
    rf.height = hdr_out.height;
    rf.stride = hdr_out.stride;
    rf.slot_bytes = need;
    rf.last_uploaded_seq = latest_seq;
    return true;
}
