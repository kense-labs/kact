namespace wire_http;

import std;
import net;
import .val;

// ---- URL encoding / decoding ----

fn is_unreserved(c: u8) -> bool {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~';
}

fn url_encode(s: const u8[:], out: u8[>..]&) {
    let hex = "0123456789ABCDEF";
    for c in s {
        if is_unreserved(c) {
            out.push(c);
        } else {
            out.push('%');
            out.push(hex[(c >> 4)]);
            out.push(hex[(c & 15)]);
        }
    }
}

fn hex_val(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return c - 'a' + 10; }
    if c >= 'A' && c <= 'F' { return c - 'A' + 10; }
    return -1;
}

fn url_decode(s: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '%' && i + 2 < s.len {
            let hi = hex_val(s[i + 1]);
            let lo = hex_val(s[i + 2]);
            if hi >= 0 && lo >= 0 {
                out.push(((hi << 4) | lo) as! u8);
                i += 3;
                continue;
            }
        }
        if s[i] == '+' {
            out.push(' ');
        } else {
            out.push(s[i]);
        }
        i += 1;
    }
}

fn url_decode_path(s: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '%' && i + 2 < s.len {
            let hi = hex_val(s[i + 1]);
            let lo = hex_val(s[i + 2]);
            if hi >= 0 && lo >= 0 {
                out.push(((hi << 4) | lo) as! u8);
                i += 3;
                continue;
            }
        }
        out.push(s[i]);
        i += 1;
    }
}

// Find query parameter `name` in raw query string (after '?'), URL-decoded into `out`.
fn query_get(query: const u8[:], name: const u8[:], out: u8[>..]&) -> bool {
    var pos: i64 = 0;
    while pos <= query.len {
        var amp = find(query[pos..], "&");
        let end = if amp < 0 { query.len } else { pos + amp };
        let part = query[pos..end];
        let eq = find(part, "=");
        if eq >= 0 {
            var k: u8[>..] = [];
            url_decode(part[..eq], k);
            if k == name {
                url_decode(part[eq + 1..], out);
                return true;
            }
        } else if part == name {
            return true;
        }
        if amp < 0 { break; }
        pos = end + 1;
    }
    return false;
}

// Case-insensitive header lookup in raw header block (`Key: Value\r\n...`).
fn header_get(headers: const u8[:], name: const u8[:]) -> const u8[:] {
    var pos: i64 = 0;
    while pos < headers.len {
        var nl = find(headers[pos..], "\n");
        let end = if nl < 0 { headers.len } else { pos + nl };
        var line = headers[pos..end];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        let colon = find(line, ":");
        if colon > 0 {
            let k = trim(line[..colon]);
            if val::eq_fold(k, name) {
                return trim(line[colon + 1..]);
            }
        }
        if nl < 0 { break; }
        pos = end + 1;
    }
    return "";
}

// Decode HTTP/1.1 chunked transfer body into `out`. Returns false if truncated/malformed.
fn decode_chunked(raw: const u8[:], out: u8[>..]&) -> bool {
    var pos: i64 = 0;
    while pos < raw.len {
        let crlf = find(raw[pos..], "\r\n");
        if crlf < 0 { return false; }
        var size_line = raw[pos..pos + crlf];
        let semi = find(size_line, ";");
        if semi >= 0 { size_line = size_line[..semi]; }
        let sz, ok = parse_int(trim(size_line), 16);
        if !ok || sz < 0 { return false; }
        pos = pos + crlf + 2;
        if sz == 0 { return true; }
        if pos + sz > raw.len { return false; }
        out.append(raw[pos..pos + sz]);
        pos += sz;
        if pos + 2 <= raw.len && raw[pos] == '\r' && raw[pos + 1] == '\n' {
            pos += 2;
        }
    }
    return true;
}

// ---- HTTP/1.1 Client ----

// Read HTTP response headers and body from connected socket `sock` (assumes Connection: close or Content-Length/chunked).
// Returns HTTP status code, or -1 on network/protocol error.
fn read_response(sock: i64, resp_headers: u8[>..]&, resp_body: u8[>..]&) -> i32 {
    var raw: u8[>..] = [];
    var hdr_end: i64 = -1;
    loop {
        let n = net::read(sock, raw, 65536);
        if n < 0 { return -1; }
        let idx = find(raw, "\r\n\r\n");
        if idx >= 0 {
            hdr_end = idx;
            break;
        }
        if n == 0 { break; }
    }
    if hdr_end < 0 { return -1; }

    let status_end = find(raw[..hdr_end], "\r\n");
    let status_line = if status_end < 0 { raw[..hdr_end] } else { raw[..status_end] };
    // Parse "HTTP/1.x NNN ..."
    let sp1 = find(status_line, " ");
    if sp1 < 0 { return -1; }
    let rest = trim_start(status_line[sp1 + 1..]);
    let sp2 = find(rest, " ");
    let code_s = if sp2 < 0 { rest } else { rest[..sp2] };
    let code, ok = parse_int(code_s, 10);
    if !ok { return -1; }

    if status_end >= 0 && status_end + 2 <= hdr_end {
        resp_headers.append(raw[status_end + 2..hdr_end]);
    }
    let body_start = hdr_end + 4;

    // 100 Continue -> skip and read next response? (Rare unless Expect: 100-continue sent)
    if code == 204 || code == 304 {
        return code as! i32;
    }

    let te = header_get(resp_headers, "Transfer-Encoding");
    let cl_s = header_get(resp_headers, "Content-Length");

    if val::find_fold(te, "chunked") >= 0 {
        // Read until chunked terminator "0\r\n\r\n" or EOF
        loop {
            if raw.len >= body_start + 5 && raw[raw.len - 5..] == "0\r\n\r\n" {
                // Verify by attempting decode? Just check carefully on EOF or complete parse
                var tmp: u8[>..] = [];
                if decode_chunked(raw[body_start..], tmp) {
                    resp_body.append(tmp);
                    return code as! i32;
                }
            }
            let n = net::read(sock, raw, 65536);
            if n <= 0 { break; }
        }
        let _ = decode_chunked(raw[body_start..], resp_body);
        return code as! i32;
    }

    if cl_s.len > 0 {
        let cl, cl_ok = parse_int(cl_s, 10);
        if cl_ok && cl >= 0 {
            let target = body_start + cl;
            while raw.len < target {
                let want = target - raw.len;
                let n = net::read(sock, raw, if want > 65536 { 65536 } else { want });
                if n <= 0 { break; }
            }
            let avail = if raw.len > target { target } else { raw.len };
            if avail > body_start {
                resp_body.append(raw[body_start..avail]);
            }
            return code as! i32;
        }
    }

    // No Content-Length and not chunked (e.g. Docker hijacked stream or Connection: close) -> read until EOF
    loop {
        let n = net::read(sock, raw, 65536);
        if n <= 0 { break; }
    }
    if raw.len > body_start {
        resp_body.append(raw[body_start..]);
    }
    return code as! i32;
}

// Perform a full HTTP/1.1 request over an already-connected socket `sock`.
fn request_on_sock(sock: i64, method: const u8[:], target: const u8[:], host: const u8[:],
                   content_type: const u8[:], extra_headers: const u8[:], body: const u8[:],
                   resp_headers: u8[>..]&, resp_body: u8[>..]&) -> i32 {
    var req: u8[>..] = [];
    format(req, method, " ", target, " HTTP/1.1\r\n");
    format(req, "Host: ", host, "\r\n");
    req.append("User-Agent: kact/1.0\r\n");
    req.append("Connection: close\r\n");
    if content_type.len > 0 {
        format(req, "Content-Type: ", content_type, "\r\n");
    }
    if body.len > 0 || method == "POST" || method == "PUT" || method == "PATCH" {
        format(req, "Content-Length: ", body.len, "\r\n");
    }
    if extra_headers.len > 0 {
        req.append(extra_headers);
        if !ends_with(extra_headers, "\r\n") { req.append("\r\n"); }
    }
    req.append("\r\n");
    if !net::write_all(sock, req) { return -1; }
    if body.len > 0 {
        if !net::write_all(sock, body) { return -1; }
    }
    return read_response(sock, resp_headers, resp_body);
}

// Demultiplex Docker non-TTY multiplexed stdout/stderr stream frames:
// Header: [stream_type: 1 (1=stdout, 2=stderr), 0, 0, 0, size: 4-byte BE u32]
fn demux_docker_stream(raw: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) {
    var pos: i64 = 0;
    while pos + 8 <= raw.len {
        let stype = raw[pos];
        let z1 = raw[pos + 1];
        let z2 = raw[pos + 2];
        let z3 = raw[pos + 3];
        if (stype == 0 || stype == 1 || stype == 2) && z1 == 0 && z2 == 0 && z3 == 0 {
            let sz: i64 = ((raw[pos + 4] as i64) << 24) |
                          ((raw[pos + 5] as i64) << 16) |
                          ((raw[pos + 6] as i64) << 8) |
                          raw[pos + 7];
            if sz >= 0 && pos + 8 + sz <= raw.len {
                let payload = raw[pos + 8..pos + 8 + sz];
                if stype == 2 { stderr_out.append(payload); }
                else { stdout_out.append(payload); }
                pos = pos + 8 + sz;
                continue;
            }
        }
        // Fallback: raw unframed stream (e.g. TTY mode)
        stdout_out.append(raw[pos..]);
        break;
    }
    if pos < raw.len && pos + 8 > raw.len {
        // Remainder if not framed
        if pos == 0 { stdout_out.append(raw); }
    }
}

// ---- Incremental real-time Docker HTTP stream reader ----
// Handles HTTP/1.1 101 hijacked streams, Transfer-Encoding: chunked, and raw streams,
// incrementally decoding Docker's 8-byte multiplexed stdout/stderr framing as chunks arrive.
root struct DockerStream {
    sock: i64 = -1,
    status: i32 = -1,
    chunked: bool = false,
    eof: bool = false,
    unframed: bool = false,
    raw_buf: u8[>..] = [],     // unprocessed bytes from socket (chunked framing if chunked)
    raw_pos: i64 = 0,
    chunk_rem: i64 = -1,       // bytes remaining in current HTTP chunk (-1 = awaiting chunk size line)
    chunk_crlf: bool = false,  // awaiting trailing \r\n after chunk data
    mux_buf: u8[>..] = [],     // decoded HTTP payload awaiting Docker 8-byte frame demux
    mux_pos: i64 = 0,
}

fn compact_buf(buf: u8[>..]&, pos: i64&) {
    if pos <= 0 { return; }
    if pos >= buf.len {
        buf.clear();
        pos = 0;
        return;
    }
    if pos >= 4096 {
        let rem = str(buf[pos..]);
        buf.clear();
        buf.append(rem);
        pos = 0;
    }
}

// Send an HTTP/1.1 request and read response headers, returning an open DockerStream ready to stream.
fn open_docker_stream(sock: i64, method: const u8[:], target: const u8[:], host: const u8[:],
                      content_type: const u8[:], extra_headers: const u8[:], body: const u8[:],
                      st: DockerStream&) -> i32 {
    st.sock = sock;
    st.status = -1;
    st.chunked = false;
    st.eof = false;
    st.unframed = false;
    st.raw_buf.clear();
    st.raw_pos = 0;
    st.chunk_rem = -1;
    st.chunk_crlf = false;
    st.mux_buf.clear();
    st.mux_pos = 0;

    var req: u8[>..] = [];
    format(req, method, " ", target, " HTTP/1.1\r\nHost: ", host, "\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n");
    if content_type.len > 0 { format(req, "Content-Type: ", content_type, "\r\n"); }
    if extra_headers.len > 0 {
        req.append(extra_headers);
        if !ends_with(extra_headers, "\r\n") { req.append("\r\n"); }
    }
    if body.len > 0 || method == "POST" || method == "PUT" {
        format(req, "Content-Length: ", body.len, "\r\n");
    }
    req.append("\r\n");
    if !net::write_all(sock, req) { return -1; }
    if body.len > 0 {
        if !net::write_all(sock, body) { return -1; }
    }

    var hdr_buf: u8[>..] = [];
    var hdr_end: i64 = -1;
    loop {
        let n = net::read(sock, hdr_buf, 8192);
        if n <= 0 { break; }
        let idx = find(hdr_buf, "\r\n\r\n");
        if idx >= 0 { hdr_end = idx; break; }
        if hdr_buf.len > 262144 { return -1; }
    }
    if hdr_end < 0 { return -1; }

    let first_nl = find(hdr_buf[..hdr_end], "\r\n");
    let status_line = if first_nl < 0 { hdr_buf[..hdr_end] } else { hdr_buf[..first_nl] };
    let sp = find(status_line, " ");
    if sp < 0 || sp + 4 > status_line.len { return -1; }
    let code, ok = parse_int(status_line[sp + 1..sp + 4], 10);
    if !ok { return -1; }
    st.status = code as! i32;

    let hdrs = if first_nl >= 0 && first_nl + 2 <= hdr_end { hdr_buf[first_nl + 2..hdr_end] } else { "" };
    let te = header_get(hdrs, "Transfer-Encoding");
    if st.status != 101 && val::find_fold(te, "chunked") >= 0 {
        st.chunked = true;
    }

    let body_start = hdr_end + 4;
    if body_start < hdr_buf.len {
        if st.chunked {
            st.raw_buf.append(hdr_buf[body_start..]);
        } else {
            st.mux_buf.append(hdr_buf[body_start..]);
        }
    }
    return st.status;
}

fn pump_chunked(st: DockerStream&) {
    loop {
        if st.chunk_crlf {
            if st.raw_buf.len - st.raw_pos < 2 { break; }
            if st.raw_buf[st.raw_pos] == '\r' && st.raw_buf[st.raw_pos + 1] == '\n' {
                st.raw_pos += 2;
            }
            st.chunk_crlf = false;
        }
        if st.chunk_rem < 0 {
            let nl = find(st.raw_buf[st.raw_pos..], "\r\n");
            if nl < 0 { break; }
            let sz_line = trim(st.raw_buf[st.raw_pos..st.raw_pos + nl]);
            let semi = find(sz_line, ";");
            let hex_s = if semi >= 0 { trim(sz_line[..semi]) } else { sz_line };
            var csz: i64 = 0;
            for c in hex_s {
                let d = hex_val(c);
                if d < 0 { break; }
                csz = (csz << 4) | d;
            }
            st.raw_pos = st.raw_pos + nl + 2;
            if csz == 0 {
                st.eof = true;
                break;
            }
            st.chunk_rem = csz;
        }
        if st.chunk_rem > 0 {
            let avail = st.raw_buf.len - st.raw_pos;
            if avail <= 0 { break; }
            let take = if avail < st.chunk_rem { avail } else { st.chunk_rem };
            st.mux_buf.append(st.raw_buf[st.raw_pos..st.raw_pos + take]);
            st.raw_pos += take;
            st.chunk_rem -= take;
            if st.chunk_rem == 0 {
                st.chunk_rem = -1;
                st.chunk_crlf = true;
            }
        }
    }
    compact_buf(st.raw_buf, st.raw_pos);
}

fn drain_mux(st: DockerStream&, out_chunk: u8[>..]&, err_chunk: u8[>..]&) -> bool {
    var got_any = false;
    loop {
        let avail = st.mux_buf.len - st.mux_pos;
        if avail <= 0 { break; }
        if st.unframed {
            out_chunk.append(st.mux_buf[st.mux_pos..]);
            st.mux_pos = st.mux_buf.len;
            got_any = true;
            break;
        }
        if avail < 8 {
            if st.eof {
                out_chunk.append(st.mux_buf[st.mux_pos..]);
                st.mux_pos = st.mux_buf.len;
                got_any = true;
            }
            break;
        }
        let stype = st.mux_buf[st.mux_pos];
        let z1 = st.mux_buf[st.mux_pos + 1];
        let z2 = st.mux_buf[st.mux_pos + 2];
        let z3 = st.mux_buf[st.mux_pos + 3];
        if (stype == 0 || stype == 1 || stype == 2) && z1 == 0 && z2 == 0 && z3 == 0 {
            let sz: i64 = ((st.mux_buf[st.mux_pos + 4] as i64) << 24) |
                          ((st.mux_buf[st.mux_pos + 5] as i64) << 16) |
                          ((st.mux_buf[st.mux_pos + 6] as i64) << 8) |
                          st.mux_buf[st.mux_pos + 7];
            if sz >= 0 && sz <= 67108864 {
                if avail < 8 + sz { break; }
                let payload = st.mux_buf[st.mux_pos + 8..st.mux_pos + 8 + sz];
                if stype == 2 { err_chunk.append(payload); }
                else { out_chunk.append(payload); }
                st.mux_pos = st.mux_pos + 8 + sz;
                got_any = true;
                continue;
            }
        }
        // Fallback: unframed (TTY) stream
        st.unframed = true;
        out_chunk.append(st.mux_buf[st.mux_pos..]);
        st.mux_pos = st.mux_buf.len;
        got_any = true;
        break;
    }
    compact_buf(st.mux_buf, st.mux_pos);
    return got_any;
}

// Read next available demuxed stdout/stderr chunk from an open DockerStream.
// Returns true while stream is still open or produced data; false on EOF with no remaining data.
fn read_docker_stream(st: DockerStream&, out_chunk: u8[>..]&, err_chunk: u8[>..]&) -> bool {
    out_chunk.clear();
    err_chunk.clear();
    if st.chunked { pump_chunked(st); }
    if drain_mux(st, out_chunk, err_chunk) { return true; }
    if st.eof { return false; }

    loop {
        var tmp: u8[>..] = [];
        let n = net::read(st.sock, tmp, 16384);
        if n <= 0 {
            st.eof = true;
            if st.chunked { pump_chunked(st); }
            return drain_mux(st, out_chunk, err_chunk);
        }
        if st.chunked {
            st.raw_buf.append(tmp);
            pump_chunked(st);
        } else {
            st.mux_buf.append(tmp);
        }
        if drain_mux(st, out_chunk, err_chunk) { return true; }
        if st.eof { return false; }
    }
    return false;
}

// Poll-aware variant of read_docker_stream for deadline/cancellation enforcement.
// Returns: 1 = produced data, 0 = EOF, -2 = poll timeout (no data ready yet).
fn read_docker_stream_poll(st: DockerStream&, out_chunk: u8[>..]&, err_chunk: u8[>..]&, poll_ms: i32) -> i32 {
    out_chunk.clear();
    err_chunk.clear();
    if st.chunked { pump_chunked(st); }
    if drain_mux(st, out_chunk, err_chunk) { return 1; }
    if st.eof { return 0; }

    let pr = net::poll_read(st.sock, poll_ms);
    if pr == 0 { return -2; }
    if pr < 0 {
        st.eof = true;
        if st.chunked { pump_chunked(st); }
        return if drain_mux(st, out_chunk, err_chunk) { 1 } else { 0 };
    }
    var tmp: u8[>..] = [];
    let n = net::read(st.sock, tmp, 16384);
    if n <= 0 {
        st.eof = true;
        if st.chunked { pump_chunked(st); }
        return if drain_mux(st, out_chunk, err_chunk) { 1 } else { 0 };
    }
    if st.chunked {
        st.raw_buf.append(tmp);
        pump_chunked(st);
    } else {
        st.mux_buf.append(tmp);
    }
    if drain_mux(st, out_chunk, err_chunk) { return 1; }
    if st.eof { return 0; }
    return -2;
}

// ---- HTTP/1.1 Server helpers ----

struct Request {
    method: val::Str = val::Str { .. },
    target: val::Str = val::Str { .. },
    path: val::Str = val::Str { .. },
    query: val::Str = val::Str { .. },
    headers: val::Str = val::Str { .. },
    host: val::Str = val::Str { .. },
}

// Read one HTTP/1.1 request from client socket `sock`.
fn read_request(sock: i64, p: val::Pool&, req: Request&, body_out: u8[>..]&) -> bool {
    var raw: u8[>..] = [];
    var hdr_end: i64 = -1;
    loop {
        let n = net::read(sock, raw, 65536);
        if n <= 0 { break; }
        let idx = find(raw, "\r\n\r\n");
        if idx >= 0 {
            hdr_end = idx;
            break;
        }
        if raw.len > 1048576 { return false; } // 1MB header cap
    }
    if hdr_end < 0 { return false; }

    let first_nl = find(raw[..hdr_end], "\r\n");
    let req_line = if first_nl < 0 { raw[..hdr_end] } else { raw[..first_nl] };
    let sp1 = find(req_line, " ");
    if sp1 <= 0 { return false; }
    let method_s = req_line[..sp1];
    let after1 = req_line[sp1 + 1..];
    let sp2 = find(after1, " ");
    let target_s = if sp2 < 0 { after1 } else { after1[..sp2] };

    let qmark = find(target_s, "?");
    let path_s = if qmark < 0 { target_s } else { target_s[..qmark] };
    let query_s = if qmark < 0 { "" } else { target_s[qmark + 1..] };
    let hdr_s = if first_nl >= 0 && first_nl + 2 <= hdr_end { raw[first_nl + 2..hdr_end] } else { "" };

    req.method = val::intern(p, method_s);
    req.target = val::intern(p, target_s);
    req.path = val::intern(p, path_s);
    req.query = val::intern(p, query_s);
    req.headers = val::intern(p, hdr_s);
    req.host = val::intern(p, header_get(hdr_s, "Host"));

    let body_start = hdr_end + 4;
    let expect = header_get(hdr_s, "Expect");
    if val::eq_fold(expect, "100-continue") {
        let _ = net::write_all(sock, "HTTP/1.1 100 Continue\r\n\r\n");
    }

    let te = header_get(hdr_s, "Transfer-Encoding");
    let cl_s = header_get(hdr_s, "Content-Length");

    let max_body: i64 = 67108864; // 64 MiB cap
    if val::find_fold(te, "chunked") >= 0 {
        loop {
            var tmp: u8[>..] = [];
            if raw.len >= body_start + 5 && decode_chunked(raw[body_start..], tmp) {
                if raw[raw.len - 5..] == "0\r\n\r\n" {
                    body_out.append(tmp);
                    return true;
                }
            }
            if raw.len - body_start > max_body { return false; }
            let n = net::read(sock, raw, 65536);
            if n <= 0 { break; }
        }
        let _ = decode_chunked(raw[body_start..], body_out);
        return true;
    }

    if cl_s.len > 0 {
        let cl, ok = parse_int(cl_s, 10);
        if !ok || cl < 0 || cl > max_body { return false; }
        if cl > 0 {
            let target = body_start + cl;
            while raw.len < target {
                let want = target - raw.len;
                let n = net::read(sock, raw, if want > 65536 { 65536 } else { want });
                if n <= 0 { break; }
            }
            let avail = if raw.len > target { target } else { raw.len };
            if avail > body_start { body_out.append(raw[body_start..avail]); }
        }
    } else if raw.len > body_start {
        body_out.append(raw[body_start..]);
    }
    return true;
}

fn status_reason(code: i32) -> const u8[:] {
    if code == 200 { return "OK"; }
    if code == 201 { return "Created"; }
    if code == 202 { return "Accepted"; }
    if code == 204 { return "No Content"; }
    if code == 206 { return "Partial Content"; }
    if code == 400 { return "Bad Request"; }
    if code == 401 { return "Unauthorized"; }
    if code == 403 { return "Forbidden"; }
    if code == 404 { return "Not Found"; }
    if code == 405 { return "Method Not Allowed"; }
    if code == 409 { return "Conflict"; }
    if code == 500 { return "Internal Server Error"; }
    return "OK";
}

fn write_response(sock: i64, status: i32, content_type: const u8[:], extra_headers: const u8[:], body: const u8[:]) -> bool {
    var hdr: u8[>..] = [];
    format(hdr, "HTTP/1.1 ", status, " ", status_reason(status), "\r\n");
    if content_type.len > 0 {
        format(hdr, "Content-Type: ", content_type, "\r\n");
    }
    if val::find_fold(extra_headers, "content-length:") < 0 {
        format(hdr, "Content-Length: ", body.len, "\r\n");
    }
    hdr.append("Connection: close\r\n");
    if extra_headers.len > 0 {
        hdr.append(extra_headers);
        if !ends_with(extra_headers, "\r\n") { hdr.append("\r\n"); }
    }
    hdr.append("\r\n");
    if !net::write_all(sock, hdr) { return false; }
    if body.len > 0 {
        return net::write_all(sock, body);
    }
    return true;
}
