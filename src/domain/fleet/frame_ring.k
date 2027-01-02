// Domain Layer (ZERO I/O): 3-Slot Lock-Free Zero-Copy Shared Frame Ring Policy.
// Guarantees tear-free triple-buffered GPU handoff, Dirty-Rect clamping, overflow-free
// RGBA8 pixel strides, Zero-GPU Idle Skip, and visibility-adaptive refresh pacing.

namespace frame_ring;

import std;

const RING_SLOTS: i32 = 3;
const MAX_FRAME_W: i32 = 4096;
const MAX_FRAME_H: i32 = 4096;
const BYTES_PER_PIXEL: i64 = 4;
const RING_MAGIC: u32 = 0x4B465231; // "KFR1"

struct FrameRingHeader {
    magic: u32 = RING_MAGIC,
    width: i32 = 0,
    height: i32 = 0,
    stride: i32 = 0,
    front_slot: i32 = 0,
    reader_pinned_slot: i32 = 0,
    frame_seq: u64 = 0,
    dirty_x: i32 = 0,
    dirty_y: i32 = 0,
    dirty_w: i32 = 0,
    dirty_h: i32 = 0,
}

// Lock-free triple-buffer slot selector: ALWAYS picks a free slot disjoint from both
// the currently published front_slot and the slot currently pinned by the GPU reader.
fn next_write_slot(front_slot: i32, reader_pinned_slot: i32) -> i32
    requires valid_front: front_slot >= 0 && front_slot < 3
    requires valid_reader: reader_pinned_slot >= 0 && reader_pinned_slot < 3
    ensures valid_slot: result >= 0 && result < 3
    ensures disjoint_front: result != front_slot
    ensures disjoint_reader: result != reader_pinned_slot
{
    if front_slot != 0 && reader_pinned_slot != 0 { return 0; }
    if front_slot != 1 && reader_pinned_slot != 1 { return 1; }
    return 2;
}

fn frame_stride_bytes(width: i64) -> i64
    requires valid_w: width >= 1 && width <= 4096
    ensures exact: result == width * 4
    ensures bounded: result >= 4 && result <= 16384
{
    return width * BYTES_PER_PIXEL;
}

fn frame_buffer_bytes(width: i64, height: i64) -> i64
    requires valid_w: width >= 1 && width <= 4096
    requires valid_h: height >= 1 && height <= 4096
    ensures positive: result >= 4
    ensures bounded: result <= 67108864
    ensures exact: result == width * height * 4
{
    return width * height * BYTES_PER_PIXEL;
}

// Total shared memory bytes for header (64B aligned) + 3 RGBA8 frame slots.
fn ring_total_bytes(width: i64, height: i64) -> i64
    requires valid_w: width >= 1 && width <= 4096
    requires valid_h: height >= 1 && height <= 4096
    ensures bounded: result >= 76 && result <= 201326656
    ensures exact: result == 64 + width * height * 12
{
    return 64 + width * height * 12;
}

fn clamp_coord(v: i32, limit: i32) -> i32
    requires valid_lim: limit >= 1 && limit <= 4096
    ensures in_range: result >= 0 && result <= limit
{
    if v < 0 { return 0; }
    if v > limit { return limit; }
    return v;
}

// Clamp an arbitrary guest Dirty-Rect strictly inside [0, frame_w] x [0, frame_h].
fn clamp_dirty_rect(x: i32, y: i32, w: i32, h: i32, frame_w: i32, frame_h: i32) -> i32, i32, i32, i32
    requires valid_frame: frame_w >= 1 && frame_w <= 4096 && frame_h >= 1 && frame_h <= 4096
    requires safe_dims: x >= -4096 && x <= 8192 && y >= -4096 && y <= 8192 && w >= 0 && w <= 8192 && h >= 0 && h <= 8192
    ensures x_in_bounds: result_0 >= 0 && result_0 <= frame_w
    ensures y_in_bounds: result_1 >= 0 && result_1 <= frame_h
    ensures w_non_neg: result_2 >= 0 && result_0 + result_2 <= frame_w
    ensures h_non_neg: result_3 >= 0 && result_1 + result_3 <= frame_h
{
    let x0 = clamp_coord(x, frame_w);
    let y0 = clamp_coord(y, frame_h);
    let x1 = clamp_coord(x + w, frame_w);
    let y1 = clamp_coord(y + h, frame_h);
    let rw = if x1 > x0 { x1 - x0 } else { 0 };
    let rh = if y1 > y0 { y1 - y0 } else { 0 };
    return x0, y0, rw, rh;
}

// Zero-GPU Idle Skip gate: never uploads textures when idle, occluded, or zero-area dirty rect.
fn should_upload_frame(last_uploaded_seq: i64, latest_seq: i64, dirty_w: i32, dirty_h: i32, viewport_visible: bool) -> bool
    requires non_neg: last_uploaded_seq >= 0 && latest_seq >= 0 && dirty_w >= 0 && dirty_h >= 0
    ensures skip_occluded: viewport_visible || !result
    ensures skip_unchanged: latest_seq > last_uploaded_seq || !result
    ensures skip_empty_dirty: (dirty_w > 0 && dirty_h > 0) || !result
    ensures exact: result == (viewport_visible && latest_seq > last_uploaded_seq && dirty_w > 0 && dirty_h > 0)
{
    return viewport_visible && latest_seq > last_uploaded_seq && dirty_w > 0 && dirty_h > 0;
}

// Adaptive FPS budget for 6-OS side-by-side grid (< 15% total CPU on Apple Silicon).
fn target_fps_for_viewport(is_focused: bool, is_visible: bool, is_idle: bool) -> i32
    ensures valid_fps: result == 0 || result == 1 || result == 15 || result == 60
    ensures hidden_zero: is_visible || result == 0
    ensures focused_active_60: !(is_visible && is_focused && !is_idle) || result == 60
    ensures idle_throttled: !(is_visible && is_idle) || result == 1
{
    if !is_visible { return 0; }
    if is_idle { return 1; }
    if is_focused { return 60; }
    return 15;
}
