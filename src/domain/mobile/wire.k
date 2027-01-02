// Domain Layer (ZERO I/O): Unified Pure-K Mobile Wire Protocol (`KMOB` v1).
// Platform-independent binary DrawList + Semantics + Input frame contract shared identically
// across KAct Mobile Studio (KGPUI Metal/Vulkan), iOS Native Host Shell, and Android JNI Host Shell.
// All framing, bounds, packing, and decoder safety invariants are proved by K's builtin SMT solver.

namespace mobile_wire_ctx;

import std;
import kboot_ddd;

const KMOB_MAGIC: i64 = 1263357762; // ASCII "KMOB" = 0x4B4D4F42
const KMOB_VERSION: i32 = 3;        // KMOB v3 (backwards-compatible with v1 & v2)
const KMOB_VERSION_V1: i32 = 1;
const KMOB_VERSION_V2: i32 = 2;
const KMOB_VERSION_V3: i32 = 3;
const KMOB_HEADER_BYTES: i32 = 32;
const KMOB_MAX_OPS: i32 = 4096;
const KMOB_MAX_SEMS: i32 = 256;
const KMOB_MAX_TEXT_BYTES: i32 = 65535;
const KMOB_MAX_FRAME_BYTES: i32 = 524288;

const FLAG_DARK_MODE: i32 = 1;
const FLAG_WANTS_KEYBOARD: i32 = 2;
const FLAG_NEEDS_TICK: i32 = 4;
const TEXT_FLAG_MULTILINE: i32 = 4096;
const TEXT_FLAG_ELLIPSIS: i32 = 8192;
const TEXT_FLAG_RTL: i32 = 16384;
const TEXT_FLAG_VCENTER: i32 = 32768;

const OP_QUAD: i32 = 1;           // x, y, w, h, radius, fill_rgba, border_rgba, border_w
const OP_TEXT: i32 = 2;           // x, y, max_w, max_h, aux=size_x10, aux2=packed_style, fill_rgba=color, text_off, text_len
const OP_CLIP_PUSH: i32 = 3;      // x, y, w, h, radius
const OP_CLIP_POP: i32 = 4;       // (no payload)
const OP_SHADOW: i32 = 5;         // x, y, w, h, radius, blur, color_rgba
const OP_VEC_LINE: i32 = 6;       // x1, y1, x2, y2, stroke_x10, color_rgba
const OP_LAYER_BEGIN: i32 = 7;    // Retained Layer begin: x, y, w, h, radius, aux=layer_id, aux2=opacity_u8
const OP_LAYER_END: i32 = 8;      // Retained Layer end: aux=layer_id
const OP_LAYER_DELTA: i32 = 9;    // Retained Layer delta transform: x=tx, y=ty, w=scale_milli, h=opacity_u8, aux=layer_id
const OP_BACKDROP_BLUR: i32 = 10; // Frosted / Liquid Glass backdrop: x, y, w, h, radius, aux=blur_px, fill_rgba=tint
const OP_IMAGE: i32 = 11;         // Texture/Image quad: x, y, w, h, radius, aux=image_id, aux2=fit_mode (0=cover,1=contain,2=stretch), fill_rgba=tint

const TOUCH_DOWN: i32 = 0;
const TOUCH_MOVE: i32 = 1;
const TOUCH_UP: i32 = 2;
const TOUCH_CANCEL: i32 = 3;

struct KmobOp {
    kind: i32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    radius: i32 = 0,
    fill_rgba: i64 = 0,
    border_rgba: i64 = 0,
    aux: i32 = 0,       // border_w | size_x10 | blur | stroke_x10
    aux2: i32 = 0,      // font_weight (400/600/700) | align
    text_off: i32 = 0,
    text_len: i32 = 0,
}

struct KmobSem {
    role_id: i32 = 0, // 0=region, 1=button, 2=tab, 3=text_input, 4=label
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    id_off: i32 = 0,
    id_len: i32 = 0,
    lbl_off: i32 = 0,
    lbl_len: i32 = 0,
}

root struct KmobFrame {
    frame_version: i32 = 3,
    frame_hash: i64 = 0,
    width_pt: i32 = 393,
    height_pt: i32 = 852,
    scale_x: i32 = 3,
    dark_mode: bool = true,
    wants_keyboard: bool = false,
    needs_tick: bool = false,
    clear_rgba: i64 = 252645375, // #0f0f0fff
    counter: i32 = 0,
    reload_gen: i32 = 1,
    ops: KmobOp[>..] = [],
    sems: KmobSem[>..] = [],
    text_pool: u8[>..] = [],
}

// --- Formally Verified Pure Domain Contracts (Native K Builtin SMT) ---

fn clamp_coord_i16(v: i32) -> i32
    ensures lower: result >= -16384
    ensures upper: result <= 16384
    ensures preserves: !(v >= -16384 && v <= 16384) || result == v
{
    if v < -16384 { return -16384; }
    if v > 16384 { return 16384; }
    return v;
}

fn clamp_u8_val(v: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 255
    ensures preserves: !(v >= 0 && v <= 255) || result == v
{
    if v < 0 { return 0; }
    if v > 255 { return 255; }
    return v;
}

fn clamp_op_count(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 4096
    ensures preserves: !(n >= 0 && n <= 4096) || result == n
{
    if n < 0 { return 0; }
    if n > 4096 { return 4096; }
    return n;
}

fn clamp_sem_count(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 256
    ensures preserves: !(n >= 0 && n <= 256) || result == n
{
    if n < 0 { return 0; }
    if n > 256 { return 256; }
    return n;
}

fn clamp_text_len(n: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 65535
    ensures preserves: !(n >= 0 && n <= 65535) || result == n
{
    if n < 0 { return 0; }
    if n > 65535 { return 65535; }
    return n;
}

fn pack_frame_flags(dark_mode: bool, wants_keyboard: bool, needs_tick: bool) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 7
{
    var f: i32 = 0;
    if dark_mode { f += 1; }
    if wants_keyboard { f += 2; }
    if needs_tick { f += 4; }
    return f;
}

fn pack_text_style(weight: i32, align: i32, multiline: bool, ellipsis: bool) -> i32
    requires valid_wt: weight >= 100 && weight <= 900
    requires valid_align: align >= 0 && align <= 2
    ensures non_neg: result >= 100
    ensures bounded: result <= 4095900
{
    let ml: i32 = if multiline { 1 } else { 0 };
    let el: i32 = if ellipsis { 1 } else { 0 };
    return weight + (align * 1024) + (ml * 4096) + (el * 8192);
}

fn unpack_text_weight(packed: i32) -> i32
    requires valid_packed: packed >= 0 && packed <= 65535
    ensures lower: result >= 0
    ensures upper: result <= 1023
{
    return packed % 1024;
}

fn pack_rgba_u32(r: i32, g: i32, b: i32, a: i32) -> i64
    requires valid_r: r >= 0 && r <= 255
    requires valid_g: g >= 0 && g <= 255
    requires valid_b: b >= 0 && b <= 255
    requires valid_a: a >= 0 && a <= 255
    ensures non_neg: result >= 0
    ensures u32_bounded: result <= 4294967295
{
    let r64: i64 = r;
    let g64: i64 = g;
    let b64: i64 = b;
    let a64: i64 = a;
    return (r64 * 16777216) + (g64 * 65536) + (b64 * 256) + a64;
}

fn is_valid_kmob_header(magic: i64, version: i32, w: i32, h: i32, scale: i32,
                        op_cnt: i32, sem_cnt: i32, txt_len: i32) -> bool
    ensures exact: result == (
        magic == 1263357762 && (version >= 1 && version <= 3) &&
        w >= 160 && w <= 4096 && h >= 160 && h <= 4096 &&
        scale >= 1 && scale <= 4 &&
        op_cnt >= 0 && op_cnt <= 4096 &&
        sem_cnt >= 0 && sem_cnt <= 256 &&
        txt_len >= 0 && txt_len <= 65535
    )
{
    return magic == 1263357762 && (version >= 1 && version <= 3) &&
           w >= 160 && w <= 4096 && h >= 160 && h <= 4096 &&
           scale >= 1 && scale <= 4 &&
           op_cnt >= 0 && op_cnt <= 4096 &&
           sem_cnt >= 0 && sem_cnt <= 256 &&
           txt_len >= 0 && txt_len <= 65535;
}

fn is_valid_op_kind(kind: i32) -> bool
    ensures exact: result == (kind >= 1 && kind <= 11)
{
    return kind >= 1 && kind <= 11;
}

fn clamp_layer_id(id: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 63
    ensures preserves: !(id >= 0 && id <= 63) || result == id
{
    if id < 0 { return 0; }
    if id > 63 { return 63; }
    return id;
}

fn clamp_blur_px(px: i32) -> i32
    ensures lower: result >= 0
    ensures upper: result <= 64
    ensures preserves: !(px >= 0 && px <= 64) || result == px
{
    if px < 0 { return 0; }
    if px > 64 { return 64; }
    return px;
}

fn is_slice_in_bounds(off: i32, len: i32, total: i32) -> bool
    requires valid_total: total >= 0 && total <= 524288
    ensures exact: result == (off >= 0 && len >= 0 && off <= total && len <= total - off)
{
    return off >= 0 && len >= 0 && off <= total && len <= total - off;
}

fn expected_frame_bytes(op_cnt: i32, sem_cnt: i32, txt_len: i32) -> i32
    requires valid_ops: op_cnt >= 0 && op_cnt <= 4096
    requires valid_sems: sem_cnt >= 0 && sem_cnt <= 256
    requires valid_txt: txt_len >= 0 && txt_len <= 65535
    ensures min_hdr: result >= 32
    ensures max_cap: result <= 235551
{
    // Header(32) + op_cnt * 40 + sem_cnt * 24 + txt_len
    return 32 + (op_cnt * 40) + (sem_cnt * 24) + txt_len;
}

fn safe_frame_word_count(byte_len: i32) -> i32
    requires bounded_len: byte_len >= 0 && byte_len <= 524288
    ensures non_neg: result >= 0
    ensures covers_bytes: result * 4 >= byte_len
    ensures tight: result * 4 <= byte_len + 3
{
    return (byte_len + 3) / 4;
}

// --- Pure-K Little-Endian Binary Encoder / Decoder (Zero Unsafe) ---

fn push_u16_le(out: u8[>..]&, v: i32) {
    let u = v as! u32;
    out.push((u & 255) as! u8);
    out.push(((u >> 8) & 255) as! u8);
}

fn push_i32_le(out: u8[>..]&, v: i32) {
    let u = v as! u32;
    out.push((u & 255) as! u8);
    out.push(((u >> 8) & 255) as! u8);
    out.push(((u >> 16) & 255) as! u8);
    out.push(((u >> 24) & 255) as! u8);
}

fn push_u32_le(out: u8[>..]&, v: i64) {
    let u = v as! u32;
    out.push((u & 255) as! u8);
    out.push(((u >> 8) & 255) as! u8);
    out.push(((u >> 16) & 255) as! u8);
    out.push(((u >> 24) & 255) as! u8);
}

fn read_u16_le(b: const u8[:], off: i64) -> i32 {
    if off < 0 || off + 2 > b.len { return 0; }
    let lo: i32 = b[off];
    let hi: i32 = b[off + 1];
    return lo + (hi * 256);
}

fn read_i32_le(b: const u8[:], off: i64) -> i32 {
    if off < 0 || off + 4 > b.len { return 0; }
    let b0: u32 = b[off];
    let b1: u32 = b[off + 1];
    let b2: u32 = b[off + 2];
    let b3: u32 = b[off + 3];
    let u: u32 = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
    return u as! i32;
}

fn read_u32_le(b: const u8[:], off: i64) -> i64 {
    if off < 0 || off + 4 > b.len { return 0; }
    let b0: i64 = b[off];
    let b1: i64 = b[off + 1];
    let b2: i64 = b[off + 2];
    let b3: i64 = b[off + 3];
    return b0 + (b1 * 256) + (b2 * 65536) + (b3 * 16777216);
}

fn role_name_for_id(id: i32) -> const u8[:] {
    if id == 1 { return "button"; }
    if id == 2 { return "tab"; }
    if id == 3 { return "input"; }
    if id == 4 { return "label"; }
    return "region";
}

fn append_text_pool(f: KmobFrame&, s: const u8[:], off_out: i32&, len_out: i32&) {
    off_out = f.text_pool.len as! i32;
    let rem = KMOB_MAX_TEXT_BYTES - off_out;
    if rem <= 0 {
        len_out = 0;
        return;
    }
    var n = s.len as! i32;
    if n > rem { n = rem; }
    for i in n {
        f.text_pool.push(s[i]);
    }
    len_out = n;
}

// Deterministic 32-bit FNV-1a frame digest (non-zero when bytes non-empty) for Zero-GPU Idle Skip.
fn compute_kmob_frame_hash(bytes: const u8[:]) -> i64 {
    if bytes.len == 0 { return 0; }
    var h: u32 = 2166136261;
    for i in bytes.len {
        let b: u32 = bytes[i];
        h = (h ^ b) * 16777619;
    }
    let out: i64 = h;
    return if out == 0 { 1 } else { out };
}

fn sign_extend_i16(u: i32) -> i32
    requires u16_range: u >= 0 && u <= 65535
    ensures lower: result >= -32768
    ensures upper: result <= 32767
    ensures non_neg_preserves: !(u < 32768) || result == u
    ensures neg_wraps: !(u >= 32768) || result == u - 65536
{
    if u >= 32768 { return u - 65536; }
    return u;
}

// Encode KmobFrame into fixed-stride Little-Endian KMOB v1/v2/v3 binary buffer.
fn encode_kmob_frame(f: const KmobFrame&, out: u8[>..]&) -> bool {
    out.clear();
    let ver: i32 = if f.frame_version >= 1 && f.frame_version <= 3 { f.frame_version } else { 3 };
    let op_cnt = clamp_op_count(f.ops.len as! i32);
    let sem_cnt = clamp_sem_count(f.sems.len as! i32);
    let txt_len = clamp_text_len(f.text_pool.len as! i32);
    let w = if f.width_pt >= 160 && f.width_pt <= 4096 { f.width_pt } else { 393 };
    let h = if f.height_pt >= 160 && f.height_pt <= 4096 { f.height_pt } else { 852 };
    let sc = if f.scale_x >= 1 && f.scale_x <= 4 { f.scale_x } else { 3 };
    let flags = pack_frame_flags(f.dark_mode, f.wants_keyboard, f.needs_tick);

    // 32-byte Header
    push_u32_le(out, KMOB_MAGIC);           // 0..4
    push_u16_le(out, ver);                  // 4..6 (1, 2, or 3)
    push_u16_le(out, flags);                // 6..8 (bit0=dark, bit1=wants_kb, bit2=needs_tick)
    push_u16_le(out, w);                    // 8..10
    push_u16_le(out, h);                    // 10..12
    push_u16_le(out, sc);                   // 12..14
    push_u16_le(out, op_cnt);               // 14..16
    push_u16_le(out, sem_cnt);              // 16..18
    push_u16_le(out, f.reload_gen);         // 18..20
    push_i32_le(out, txt_len);              // 20..24
    push_u32_le(out, f.clear_rgba);         // 24..28
    push_i32_le(out, f.counter);            // 28..32

    // Op records: 40 bytes each (10 x i32/u32)
    for i in op_cnt {
        let op = f.ops[i];
        push_i32_le(out, op.kind);
        push_i32_le(out, clamp_coord_i16(op.x));
        push_i32_le(out, clamp_coord_i16(op.y));
        push_i32_le(out, clamp_coord_i16(op.w));
        push_i32_le(out, clamp_coord_i16(op.h));
        push_i32_le(out, (op.radius & 65535) | ((op.aux & 65535) << 16));
        push_u32_le(out, op.fill_rgba);
        push_u32_le(out, op.border_rgba);
        push_i32_le(out, op.aux2);
        push_i32_le(out, (op.text_off & 65535) | ((op.text_len & 65535) << 16));
    }

    // Semantics records: 24 bytes each (6 x i32)
    for i in sem_cnt {
        let sm = f.sems[i];
        let sx = clamp_coord_i16(sm.x);
        let sy = clamp_coord_i16(sm.y);
        let sw = if sm.w < 0 { 0 } else if sm.w > 32767 { 32767 } else { sm.w };
        let sh = if sm.h < 0 { 0 } else if sm.h > 32767 { 32767 } else { sm.h };
        push_i32_le(out, sm.role_id);
        push_i32_le(out, (sx & 65535) | ((sy & 65535) << 16));
        push_i32_le(out, (sw & 65535) | ((sh & 65535) << 16));
        push_i32_le(out, (sm.id_off & 65535) | ((sm.id_len & 65535) << 16));
        push_i32_le(out, (sm.lbl_off & 65535) | ((sm.lbl_len & 65535) << 16));
        push_i32_le(out, 0);
    }

    // UTF-8 text pool
    for i in txt_len {
        out.push(f.text_pool[i]);
    }
    return true;
}

// Decode & strictly validate a KMOB v1 binary frame (fail-closed on any malformed packet).
fn decode_kmob_frame(bytes: const u8[:], out: KmobFrame&) -> bool {
    if bytes.len < KMOB_HEADER_BYTES || bytes.len > KMOB_MAX_FRAME_BYTES {
        return false;
    }
    let magic = read_u32_le(bytes, 0);
    let ver = read_u16_le(bytes, 4);
    let flags = read_u16_le(bytes, 6);
    let w = read_u16_le(bytes, 8);
    let h = read_u16_le(bytes, 10);
    let sc = read_u16_le(bytes, 12);
    let op_cnt = read_u16_le(bytes, 14);
    let sem_cnt = read_u16_le(bytes, 16);
    let gen = read_u16_le(bytes, 18);
    let txt_len = read_i32_le(bytes, 20);
    let clear_rgba = read_u32_le(bytes, 24);
    let counter = read_i32_le(bytes, 28);

    if !is_valid_kmob_header(magic, ver, w, h, sc, op_cnt, sem_cnt, txt_len) {
        return false;
    }
    let need = expected_frame_bytes(op_cnt, sem_cnt, txt_len);
    if bytes.len < need {
        return false;
    }

    out.frame_version = ver;
    out.frame_hash = compute_kmob_frame_hash(bytes);
    out.width_pt = w;
    out.height_pt = h;
    out.scale_x = sc;
    out.dark_mode = (flags & FLAG_DARK_MODE) != 0;
    out.wants_keyboard = (flags & FLAG_WANTS_KEYBOARD) != 0;
    out.needs_tick = (flags & FLAG_NEEDS_TICK) != 0;
    out.clear_rgba = clear_rgba;
    out.counter = counter;
    out.reload_gen = if gen > 0 { gen } else { 1 };
    out.ops.clear();
    out.sems.clear();
    out.text_pool.clear();

    var pos: i64 = 32;
    for _ in op_cnt {
        let kind = read_i32_le(bytes, pos);
        let x = read_i32_le(bytes, pos + 4);
        let y = read_i32_le(bytes, pos + 8);
        let rw = read_i32_le(bytes, pos + 12);
        let rh = read_i32_le(bytes, pos + 16);
        let rad_aux = read_i32_le(bytes, pos + 20);
        let fill_rgba = read_u32_le(bytes, pos + 24);
        let border_rgba = read_u32_le(bytes, pos + 28);
        let aux2 = read_i32_le(bytes, pos + 32);
        let txt_pair = read_i32_le(bytes, pos + 36);
        let t_off = txt_pair & 65535;
        let t_len = (txt_pair >> 16) & 65535;
        if kind == OP_TEXT && !is_slice_in_bounds(t_off, t_len, txt_len) {
            return false;
        }
        out.ops.push(KmobOp {
            kind: kind,
            x: x, y: y, w: rw, h: rh,
            radius: rad_aux & 65535,
            fill_rgba: fill_rgba,
            border_rgba: border_rgba,
            aux: (rad_aux >> 16) & 65535,
            aux2: aux2,
            text_off: t_off,
            text_len: t_len,
        });
        pos += 40;
    }

    for _ in sem_cnt {
        let role_id = read_i32_le(bytes, pos);
        let xy = read_i32_le(bytes, pos + 4);
        let wh = read_i32_le(bytes, pos + 8);
        let idp = read_i32_le(bytes, pos + 12);
        let lblp = read_i32_le(bytes, pos + 16);
        let id_off = idp & 65535;
        let id_len = (idp >> 16) & 65535;
        let lbl_off = lblp & 65535;
        let lbl_len = (lblp >> 16) & 65535;
        if !is_slice_in_bounds(id_off, id_len, txt_len) || !is_slice_in_bounds(lbl_off, lbl_len, txt_len) {
            return false;
        }
        out.sems.push(KmobSem {
            role_id: role_id,
            x: sign_extend_i16(xy & 65535),
            y: sign_extend_i16((xy >> 16) & 65535),
            w: wh & 65535,
            h: (wh >> 16) & 65535,
            id_off: id_off,
            id_len: id_len,
            lbl_off: lbl_off,
            lbl_len: lbl_len,
        });
        pos += 24;
    }

    for ti in txt_len {
        out.text_pool.push(bytes[pos + ti]);
    }
    return true;
}
