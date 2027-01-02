// Infrastructure Layer: Pure-K Non-Blocking Loopback KMOB v2 Frame Stream Server.
// Streams live hot-reloaded KMOB v2 frames to running iOS Simulator / Android Emulator / Browser
// clients on `127.0.0.1:<port>` with ETag/304 Zero-Copy Idle Skip and POST /kmob/touch injection.

namespace mobile_frame_stream;

import std;
import net;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.toolchain;
import src.domain.mobile.wire;
import src.presentation.mobile.kui_mobile_runtime;

struct MobileStreamServer {
    listen_fd: i64 = -1,
    port: i32 = 18890,
    requests_served: i64 = 0,
    not_modified_hits: i64 = 0,
}

fn start_stream(srv: MobileStreamServer&, req_port: i32) -> bool {
    let p = mobile_toolchain_ctx::clamp_reload_port(req_port);
    let fd = net::listen_tcp("127.0.0.1", p);
    if fd < 0 { return false; }
    srv.listen_fd = fd;
    srv.port = p;
    return true;
}

fn stop_stream(srv: MobileStreamServer&) {
    if srv.listen_fd >= 0 {
        net::close(srv.listen_fd);
        srv.listen_fd = -1;
    }
}

fn write_all(fd: i64, data: const u8[:]) {
    var off: i64 = 0;
    while off < data.len {
        let n = net::write(fd, data[off..]);
        if n <= 0 { break; }
        off += n;
    }
}

fn query_param_i32(req_line: const u8[:], key: const u8[:], fallback: i32) -> i32 {
    let qm = find(req_line, "?");
    if qm < 0 || qm + 1 >= req_line.len { return fallback; }
    var pos = qm + 1;
    while pos < req_line.len {
        let ch = req_line[pos];
        if ch == ' ' || ch == '\r' || ch == '\n' { break; }
        var end = pos;
        while end < req_line.len {
            let c = req_line[end];
            if c == '&' || c == ' ' || c == '\r' || c == '\n' { break; }
            end += 1;
        }
        let pair = req_line[pos..end];
        if pair.len > key.len && pair[key.len] == '=' && starts_with(pair, key) {
            let v, ok = parse_int(pair[key.len + 1..]);
            return if ok { v as! i32 } else { fallback };
        }
        if end < req_line.len && req_line[end] == '&' { pos = end + 1; } else { break; }
    }
    return fallback;
}

fn ascii_lower(b: u8) -> u8 {
    return if b >= 'A' && b <= 'Z' { b + 32 } else { b };
}

fn find_header_value_ci(raw: const u8[:], header_lower: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < raw.len {
        var eol = pos;
        while eol < raw.len && raw[eol] != '\n' { eol += 1; }
        var end = eol;
        if end > pos && raw[end - 1] == '\r' { end -= 1; }
        let line = raw[pos..end];
        pos = eol + 1;
        if line.len == 0 { break; }
        if line.len > header_lower.len + 1 && line[header_lower.len] == ':' {
            var matched = true;
            for i in header_lower.len {
                if ascii_lower(line[i]) != header_lower[i] { matched = false; break; }
            }
            if matched {
                out.append(trim(line[header_lower.len + 1..]));
                return true;
            }
        }
    }
    return false;
}

fn is_loopback_origin(origin: const u8[:]) -> bool {
    return mobile_toolchain_ctx::is_loopback_origin_valid(origin);
}

// Build current KMOB binary payload from the live MobileAppSession (user live_frame_bytes or encoded KUI buffers).
fn build_session_kmob_bytes(s: const kui_mobile_runtime::MobileAppSession&, out: u8[>..]&) {
    out.clear();
    if s.live_user_mode && s.live_frame_bytes.len >= mobile_wire_ctx::KMOB_HEADER_BYTES {
        for i in s.live_frame_bytes.len { out.push(s.live_frame_bytes[i]); }
        return;
    }
    let prof = mobile_device_ctx::profile_for(s.device_idx);
    let vw = mobile_device_ctx::effective_width(prof.width_pt, prof.height_pt, s.orientation);
    let vh = mobile_device_ctx::effective_height(prof.width_pt, prof.height_pt, s.orientation);
    var kf = mobile_wire_ctx::KmobFrame {
        frame_version: mobile_wire_ctx::KMOB_VERSION_V3,
        width_pt: vw,
        height_pt: vh,
        scale_x: prof.scale_x,
        dark_mode: s.dark_mode,
        wants_keyboard: s.keyboard_open,
        clear_rgba: if s.dark_mode { 303174399 } else { 4143380223 },
        counter: s.counter,
        reload_gen: s.reload_gen as! i32,
        ..
    };
    for oi in s.draw_ops.len {
        let dr = s.draw_ops[oi];
        if dr.kind == 0 && dr.idx >= 0 && dr.idx < s.draw_quads.len {
            let q = s.draw_quads[dr.idx];
            let fa = (q.fill_a * 255.0 + 0.5) as! i32;
            let ba = (q.border_a * 255.0 + 0.5) as! i32;
            kf.ops.push(mobile_wire_ctx::KmobOp {
                kind: mobile_wire_ctx::OP_QUAD,
                x: q.x as! i32, y: q.y as! i32, w: q.w as! i32, h: q.h as! i32,
                radius: q.radius as! i32,
                fill_rgba: mobile_wire_ctx::pack_rgba_u32(mobile_wire_ctx::clamp_u8_val(q.fill_r), mobile_wire_ctx::clamp_u8_val(q.fill_g), mobile_wire_ctx::clamp_u8_val(q.fill_b), mobile_wire_ctx::clamp_u8_val(fa)),
                border_rgba: mobile_wire_ctx::pack_rgba_u32(mobile_wire_ctx::clamp_u8_val(q.border_r), mobile_wire_ctx::clamp_u8_val(q.border_g), mobile_wire_ctx::clamp_u8_val(q.border_b), mobile_wire_ctx::clamp_u8_val(ba)),
                aux: q.border_w as! i32,
                ..
            });
        } else if dr.kind == 1 && dr.idx >= 0 && dr.idx < s.draw_texts.len {
            let tc = s.draw_texts[dr.idx];
            var toff: i32 = 0; var tlen: i32 = 0;
            mobile_wire_ctx::append_text_pool(kf, tc.text[..], toff, tlen);
            kf.ops.push(mobile_wire_ctx::KmobOp {
                kind: mobile_wire_ctx::OP_TEXT,
                x: tc.x as! i32, y: tc.y as! i32, w: tc.max_w as! i32, h: tc.line_h as! i32,
                fill_rgba: mobile_wire_ctx::pack_rgba_u32(mobile_wire_ctx::clamp_u8_val(tc.r), mobile_wire_ctx::clamp_u8_val(tc.g), mobile_wire_ctx::clamp_u8_val(tc.b), 255),
                aux: (tc.size * 10.0 + 0.5) as! i32,
                aux2: ((tc.weight as! i32) & 1023) | ((tc.align & 3) << 10),
                text_off: toff,
                text_len: tlen,
                ..
            });
        }
    }
    for si in s.semantics.len {
        if kf.sems.len >= 128 { break; }
        let sm = s.semantics[si];
        var ioff: i32 = 0; var ilen: i32 = 0;
        var loff: i32 = 0; var llen: i32 = 0;
        mobile_wire_ctx::append_text_pool(kf, sm.id[..], ioff, ilen);
        mobile_wire_ctx::append_text_pool(kf, sm.label[..], loff, llen);
        let rid: i32 = if sm.role[..] == "button" { 1 } else if sm.role[..] == "tab" { 2 } else if sm.role[..] == "text_input" { 3 } else { 0 };
        kf.sems.push(mobile_wire_ctx::KmobSem {
            role_id: rid, x: sm.x, y: sm.y, w: sm.w, h: sm.h,
            id_off: ioff, id_len: ilen, lbl_off: loff, lbl_len: llen,
        });
    }
    let _ = mobile_wire_ctx::encode_kmob_frame(kf, out);
}

// Non-blocking poll (timeout_ms = 0 for interactive loop, or small wait_ms in standalone daemon).
fn poll_once(srv: MobileStreamServer&, s: kui_mobile_runtime::MobileAppSession&, timeout_ms: i32) -> bool {
    if srv.listen_fd < 0 { return false; }
    let cfd = net::accept(srv.listen_fd, timeout_ms);
    if cfd < 0 { return false; }
    defer net::close(cfd);

    let _ = net::set_timeout(cfd, 300, 1000);
    var req: u8[>..] = [];
    var r_iters: i32 = 0;
    while req.len < 8192 && r_iters < 16 {
        let rn = net::read(cfd, req, 8192 - req.len);
        if rn <= 0 { break; }
        r_iters += 1;
        if find(req[..], "\r\n\r\n") >= 0 || find(req[..], "\n\n") >= 0 { break; }
    }
    if req.len == 0 { return false; }
    srv.requests_served += 1;

    let raw = req[..];
    var eol = find(raw, "\r\n");
    if eol < 0 { eol = find(raw, "\n"); }
    let line = if eol > 0 { raw[0..eol] } else { raw };

    var kmob: u8[>..] = [];
    build_session_kmob_bytes(s, kmob);
    let fhash = mobile_wire_ctx::compute_kmob_frame_hash(kmob[..]);
    let etag = str("\"", fhash, "\"");
    let frame_ver: i32 = if kmob.len >= 6 { let lo: i32 = kmob[4]; let hi: i32 = kmob[5]; lo + hi * 256 } else { 2 };

    var host_v: u8[>..] = [];
    if find_header_value_ci(raw, "host", host_v) && !mobile_toolchain_ctx::is_loopback_host_valid(host_v[..]) {
        let dbody = "{\"ok\":false,\"error\":\"host_rebinding_denied\"}";
        let dhdr = str("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: ", dbody.len, "\r\nConnection: close\r\n\r\n");
        write_all(cfd, dhdr[..]);
        write_all(cfd, dbody);
        return false;
    }

    var origin_v: u8[>..] = [];
    let has_origin = find_header_value_ci(raw, "origin", origin_v);

    if starts_with(line, "POST /kmob/touch") {
        if has_origin && !is_loopback_origin(origin_v[..]) {
            let dbody = "{\"ok\":false,\"error\":\"cross_origin_denied\"}";
            let dhdr = str("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: ", dbody.len, "\r\nConnection: close\r\n\r\n");
            write_all(cfd, dhdr[..]);
            write_all(cfd, dbody);
            return false;
        }
        let tx = query_param_i32(line, "x", 196);
        let ty = query_param_i32(line, "y", 420);
        kui_mobile_runtime::dispatch_touch_tap(s, tx, ty);
        let body = str("{\"ok\":true,\"counter\":", s.counter, ",\"gen\":", s.reload_gen, "}\n");
        let hdr = str("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ", body.len, "\r\nConnection: close\r\n\r\n");
        write_all(cfd, hdr[..]);
        write_all(cfd, body[..]);
        return true;
    }

    if starts_with(line, "GET /kmob/meta") {
        let body = str(
            "{\"ok\":true,\"version\":", frame_ver, ",\"gen\":", s.reload_gen,
            ",\"frame_no\":", s.clock.frame_no,
            ",\"timestamp_ms\":", s.clock.timestamp_ms,
            ",\"hash\":", fhash,
            ",\"bytes\":", kmob.len,
            ",\"skipped_idle_frames\":", s.clock.skipped_idle_frames,
            ",\"counter\":", s.counter, "}\n",
        );
        let hdr = str("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nETag: ", etag[..], "\r\nContent-Length: ", body.len, "\r\nConnection: close\r\n\r\n");
        write_all(cfd, hdr[..]);
        write_all(cfd, body[..]);
        return false;
    }

    if starts_with(line, "GET /kmob/frame") {
        var inm_v: u8[>..] = [];
        if find_header_value_ci(raw, "if-none-match", inm_v) && find(inm_v[..], etag[..]) >= 0 {
            srv.not_modified_hits += 1;
            let resp304 = str("HTTP/1.1 304 Not Modified\r\nETag: ", etag[..], "\r\nConnection: close\r\n\r\n");
            write_all(cfd, resp304[..]);
            return false;
        }
        let hdr = str("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nETag: ", etag[..], "\r\nContent-Length: ", kmob.len, "\r\nConnection: close\r\n\r\n");
        write_all(cfd, hdr[..]);
        write_all(cfd, kmob[..]);
        return false;
    }

    let nf = "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nNot Found";
    write_all(cfd, nf);
    return false;
}
