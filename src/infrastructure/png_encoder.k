// Infrastructure Layer: Minimal Pure-K RGBA -> PNG Encoder (zero C/libpng dependency).
// Used by `kact snap` and KGPUI offscreen GPU readback tests to export deterministic PNG screenshots.

namespace png_encoder;

import std;

fn crc32_update(crc_in: u32, data: const u8[:]) -> u32 {
    var c: u32 = crc_in;
    for i in data.len {
        c = c ^ data[i];
        for _ in 8 {
            if (c & 1) != 0 {
                c = (c >> 1) ^ 0xEDB88320;
            } else {
                c = c >> 1;
            }
        }
    }
    return c;
}

fn push_be32(out: u8[>..]&, v: u32) {
    out.push(((v >> 24) & 0xff) as u8);
    out.push(((v >> 16) & 0xff) as u8);
    out.push(((v >> 8) & 0xff) as u8);
    out.push((v & 0xff) as u8);
}

fn push_le16(out: u8[>..]&, v: u32) {
    out.push((v & 0xff) as u8);
    out.push(((v >> 8) & 0xff) as u8);
}

fn push_chunk(out: u8[>..]&, ctype: const u8[:], payload: const u8[:]) {
    push_be32(out, payload.len as! u32);
    let start = out.len;
    out.append(ctype);
    out.append(payload);
    let crc = crc32_update(0xFFFFFFFF, out[start..]) ^ 0xFFFFFFFF;
    push_be32(out, crc);
}

// Encode tightly-packed RGBA8888 pixel buffer into a valid PNG image (zlib stored blocks).
fn encode_rgba_png(rgba: const u8[:], width: i32, height: i32, out: u8[>..]&) -> bool {
    out.clear();
    if width <= 0 || height <= 0 || width > 8192 || height > 8192 { return false; }
    let stride: i64 = (width as i64) * 4;
    let expected: i64 = stride * height;
    if rgba.len < expected { return false; }

    // 8-byte PNG signature
    let sig: u8[8] = [137, 80, 78, 71, 13, 10, 26, 10];
    out.append(sig[..]);

    // IHDR: width, height, bit_depth=8, color_type=6 (RGBA), comp=0, filter=0, interlace=0
    var ihdr: u8[>..] = [];
    push_be32(ihdr, width as! u32);
    push_be32(ihdr, height as! u32);
    ihdr.push(8);
    ihdr.push(6);
    ihdr.push(0);
    ihdr.push(0);
    ihdr.push(0);
    push_chunk(out, "IHDR", ihdr[..]);

    // Raw scanlines (filter byte 0 + RGBA bytes per row) wrapped in zlib stored blocks (max 65535B/block)
    var raw: u8[>..] = [];
    var s1: u32 = 1;
    var s2: u32 = 0;
    for y in height {
        raw.push(0);
        s1 = (s1 + 0) % 65521;
        s2 = (s2 + s1) % 65521;
        let row_off: i64 = y * stride;
        let row_slice = rgba[row_off..row_off + stride];
        raw.append(row_slice);
        for x in row_slice.len {
            s1 += row_slice[x];
            if s1 >= 65521 { s1 -= 65521; }
            s2 += s1;
            if s2 >= 65521 { s2 -= 65521; }
        }
    }

    var zbuf: u8[>..] = [];
    // Zlib header: CMF=0x78 (deflate, 32K window), FLG=0x01 (no dict, FCHECK valid: 0x7801 % 31 == 0)
    zbuf.push(0x78);
    zbuf.push(0x01);
    var pos: i64 = 0;
    while pos < raw.len {
        var chunk_len: i64 = raw.len - pos;
        if chunk_len > 65535 { chunk_len = 65535; }
        let is_final = (pos + chunk_len) >= raw.len;
        zbuf.push(if is_final { 1 } else { 0 });
        let ln: u32 = chunk_len as! u32;
        push_le16(zbuf, ln);
        push_le16(zbuf, ln ^ 0xFFFF);
        zbuf.append(raw[pos..pos + chunk_len]);
        pos += chunk_len;
    }
    let adler: u32 = (s2 << 16) | s1;
    push_be32(zbuf, adler);
    push_chunk(out, "IDAT", zbuf[..]);

    // IEND
    let empty: u8[0] = [];
    push_chunk(out, "IEND", empty[..]);
    return true;
}
