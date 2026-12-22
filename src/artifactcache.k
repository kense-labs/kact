// Pure K GitHub Actions Cache Server with disk-backed index, chunked out-of-order uploads,
// HTTP Range downloads, and automatic / on-demand garbage collection.
namespace artifactcache;

import std;
import os;
import net;
import .val;
import .crypto;
import .http;

let KEEP_UNUSED_SEC: i64 = 7 * 86400;   // 7 days
let KEEP_USED_SEC: i64   = 30 * 86400;  // 30 days
let KEEP_TMP_SEC: i64    = 86400;       // 24 hours for uncommitted uploads
let GC_INTERVAL_SEC: i64 = 600;         // 10 minutes

struct CacheConfig {
    listener: i64 = -1,
    base_dir: u8[..512] = "",
    token: u8[..64] = "",
    external_url: u8[..256] = "",
}

struct CacheEntry {
    id: i64 = 0,
    key: val::Str = val::Str { .. },
    version: val::Str = val::Str { .. },
    size: i64 = 0,
    complete: bool = false,
    created_at: i64 = 0,
    used_at: i64 = 0,
}

root struct CacheStore {
    next_id: i64 = 1,
    last_gc: i64 = 0,
    entries: CacheEntry[>..] = [],
}

fn now_sec() -> i64 {
    return time_ns() / 1000000000;
}

fn load_index(p: val::Pool&, st: CacheStore&, base_dir: const u8[:]) {
    let idx_path = val::path_join(base_dir, "index.json");
    var data: u8[>..] = [];
    if !read_file(idx_path, data) { return; }
    let root, err = val::parse_json(p, data);
    if err.len > 0 || root < 0 || p.vals[root].kind != val::KIND_OBJ { return; }
    st.next_id = val::obj_get_int(p, root, "next_id", 1);
    let arr = val::obj_get(p, root, "entries");
    if arr >= 0 && p.vals[arr].kind == val::KIND_ARR {
        var cur = p.vals[arr].first;
        while cur >= 0 {
            let item = p.entries[cur].val;
            let e = CacheEntry {
                id: val::obj_get_int(p, item, "id", 0),
                key: val::intern(p, val::obj_get_str(p, item, "key")),
                version: val::intern(p, val::obj_get_str(p, item, "version")),
                size: val::obj_get_int(p, item, "size", 0),
                complete: val::obj_get_bool(p, item, "complete", false),
                created_at: val::obj_get_int(p, item, "created_at", 0),
                used_at: val::obj_get_int(p, item, "used_at", 0),
            };
            st.entries.push(e);
            cur = p.entries[cur].next;
        }
    }
}

fn save_index(p: val::Pool&, st: const CacheStore&, base_dir: const u8[:]) {
    let root = val::new_obj(p);
    val::obj_set_int(p, root, "next_id", st.next_id);
    let arr = val::new_arr(p);
    for e in st.entries {
        if e.id <= 0 { continue; }
        let item = val::new_obj(p);
        val::obj_set_int(p, item, "id", e.id);
        val::obj_set_str(p, item, "key", val::sget(p, e.key));
        val::obj_set_str(p, item, "version", val::sget(p, e.version));
        val::obj_set_int(p, item, "size", e.size);
        val::obj_set_bool(p, item, "complete", e.complete);
        val::obj_set_int(p, item, "created_at", e.created_at);
        val::obj_set_int(p, item, "used_at", e.used_at);
        val::arr_push(p, arr, item);
    }
    val::obj_set(p, root, "entries", arr);
    var out: u8[>..] = [];
    val::to_json(p, root, out, 0, false);
    let _ = write_file_atomic(val::path_join(base_dir, "index.json"), out);
}

fn blob_path(base_dir: const u8[:], id: i64) -> u8[>..] {
    return val::path_join(val::path_join(base_dir, "blobs"), str(id));
}

fn tmp_dir(base_dir: const u8[:], id: i64) -> u8[>..] {
    return val::path_join(val::path_join(base_dir, "tmp"), str(id));
}

// Parse `bytes <start>-<end>/*` or `bytes <start>-<end>/<total>`. Returns (start, ok).
fn parse_content_range_start(cr: const u8[:]) -> i64, bool {
    let s = trim(cr);
    if !starts_with(s, "bytes ") { return 0, false; }
    let rest = trim(s[6..]);
    let dash = find(rest, "-");
    if dash <= 0 { return 0, false; }
    return parse_int(rest[..dash], 10);
}

// Parse `Range: bytes=<start>-<end>` (end optional). Returns (start, end_inclusive, has_range).
fn parse_http_range(rng: const u8[:], total_len: i64) -> i64, i64, bool {
    let s = trim(rng);
    if !starts_with(s, "bytes=") || total_len <= 0 { return 0, 0, false; }
    let spec = trim(s[6..]);
    let dash = find(spec, "-");
    if dash < 0 { return 0, 0, false; }
    let a = trim(spec[..dash]);
    let b = trim(spec[dash + 1..]);
    if a.len == 0 {
        // Suffix range: bytes=-N
        let suf, ok = parse_int(b, 10);
        if !ok || suf <= 0 { return 0, 0, false; }
        let start = if suf >= total_len { 0 } else { total_len - suf };
        return start, total_len - 1, true;
    }
    let start, ok1 = parse_int(a, 10);
    if !ok1 || start < 0 || start >= total_len { return 0, 0, false; }
    var end = total_len - 1;
    if b.len > 0 {
        let e, ok2 = parse_int(b, 10);
        if !ok2 || e < start { return 0, 0, false; }
        if e < end { end = e; }
    }
    return start, end, true;
}

// Assemble sorted temp chunk files in `tmp/<id>/` into `blobs/<id>` and verify size if expected >= 0.
fn commit_chunks(base_dir: const u8[:], id: i64, expected_size: i64) -> i64, u8[>..] {
    let tdir = tmp_dir(base_dir, id);
    let bp = blob_path(base_dir, id);
    var listing: u8[>..] = [];
    if !list_dir(tdir, listing) {
        // Fallback: blob may already be directly written
        if file_exists(bp) {
            let sz = stat_size(bp, true);
            if expected_size >= 0 && sz != expected_size {
                let _ = delete_file(bp);
                return 0, str("broken file: ", sz, " != ", expected_size);
            }
            return sz, str("");
        }
        return 0, str("no chunks uploaded");
    }

    var offsets: i64[>..] = [];
    var pos: i64 = 0;
    while pos < listing.len {
        var nl = pos;
        while nl < listing.len && listing[nl] != '\n' { nl += 1; }
        if nl > pos {
            let off, ok = parse_int(listing[pos..nl], 10);
            if ok && off >= 0 { offsets.push(off); }
        }
        pos = nl + 1;
    }
    // Sort chunk offsets ascending (insertion sort)
    for i in 1..offsets.len {
        let key = offsets[i];
        var j = i - 1;
        while j >= 0 && offsets[j] > key {
            offsets[j + 1] = offsets[j];
            j -= 1;
        }
        offsets[j + 1] = key;
    }

    var assembled: u8[>..] = [];
    for off in offsets {
        let cpath = val::path_join(tdir, str(off));
        var chunk: u8[>..] = [];
        if !read_file(cpath, chunk) {
            let _ = val::remove_all(tdir);
            return 0, str("failed reading chunk ", off);
        }
        // If offset exceeds current length, pad zeros; if overlapping, place at offset
        if off > assembled.len {
            let pad_n = off - assembled.len;
            for _ in pad_n { assembled.push(0); }
        }
        if off == assembled.len {
            assembled.append(chunk);
        } else {
            let end_pos = off + chunk.len;
            if end_pos > assembled.len {
                let extra = end_pos - assembled.len;
                for _ in extra { assembled.push(0); }
            }
            for k in chunk.len { assembled[off + k] = chunk[k]; }
        }
    }
    let _ = val::remove_all(tdir);

    if expected_size >= 0 && assembled.len != expected_size {
        let _ = delete_file(bp);
        return 0, str("broken file: ", assembled.len, " != ", expected_size);
    }
    let _ = val::mkdir_all(val::path_join(base_dir, "blobs"));
    if !write_file_atomic(bp, assembled) {
        return 0, str("failed writing committed cache blob");
    }
    return assembled.len, str("");
}

// Garbage-collect expired entries, stale uncommitted uploads, duplicate (key, version), and orphaned blobs.
fn gc_cache(p: val::Pool&, st: CacheStore&, base_dir: const u8[:], now: i64, force: bool) -> i64 {
    if !force && st.last_gc > 0 && now - st.last_gc < GC_INTERVAL_SEC {
        return 0;
    }
    st.last_gc = now;
    var removed: i64 = 0;

    for i in st.entries.len {
        let e = st.entries[i];
        if e.id <= 0 { continue; }
        var evict = false;
        if !e.complete {
            if now - e.created_at > KEEP_TMP_SEC { evict = true; }
        } else {
            if !file_exists(blob_path(base_dir, e.id)) {
                evict = true;
            } else if e.used_at > 0 && now - e.used_at > KEEP_USED_SEC {
                evict = true;
            } else if e.used_at == 0 && now - e.created_at > KEEP_UNUSED_SEC {
                evict = true;
            } else {
                // Evict older duplicate with same (key, version)
                let ek = val::sget(p, e.key);
                let ev = val::sget(p, e.version);
                for j in st.entries.len {
                    if j == i { continue; }
                    let o = st.entries[j];
                    if !o.complete || o.id <= 0 { continue; }
                    if val::sget(p, o.key) == ek && val::sget(p, o.version) == ev {
                        if o.created_at > e.created_at || (o.created_at == e.created_at && o.id > e.id) {
                            evict = true;
                            break;
                        }
                    }
                }
            }
        }
        if evict {
            let _ = delete_file(blob_path(base_dir, e.id));
            let _ = val::remove_all(tmp_dir(base_dir, e.id));
            st.entries[i].id = 0;
            removed += 1;
        }
    }

    // Remove orphaned blob files not referenced by any live entry
    let bdir = val::path_join(base_dir, "blobs");
    var blist: u8[>..] = [];
    if list_dir(bdir, blist) {
        var pos: i64 = 0;
        while pos < blist.len {
            var nl = pos;
            while nl < blist.len && blist[nl] != '\n' { nl += 1; }
            if nl > pos {
                let nm = blist[pos..nl];
                let bid, ok = parse_int(nm, 10);
                if ok {
                    var live = false;
                    for e in st.entries {
                        if e.id == bid { live = true; break; }
                    }
                    if !live {
                        let _ = delete_file(val::path_join(bdir, nm));
                        removed += 1;
                    }
                }
            }
            pos = nl + 1;
        }
    }
    if removed > 0 {
        save_index(p, st, base_dir);
    }
    return removed;
}

fn handle_client(cfg: const CacheConfig&, p: val::Pool&, st: CacheStore&, sock: i64) {
    var req = wire_http::Request { .. };
    var body: u8[>..] = [];
    if !wire_http::read_request(sock, p, req, body) { return; }

    let method = val::sget(p, req.method);
    let path = val::sget(p, req.path);
    let query = val::sget(p, req.query);
    let headers = val::sget(p, req.headers);
    let base_dir = cfg.base_dir[..];
    let api_prefix = str("/", cfg.token[..], "/_apis/artifactcache");

    if !starts_with(path, api_prefix) {
        let _ = wire_http::write_response(sock, 404, "application/json", "", "{\"message\":\"not found\"}");
        return;
    }
    let sub = path[api_prefix.len..];
    let _ = gc_cache(p, st, base_dir, now_sec(), false);

    // GET /cache?keys=...&version=...
    if sub == "/cache" && method == "GET" {
        var keys_q: u8[>..] = [];
        var ver_q: u8[>..] = [];
        let _ = wire_http::query_get(query, "keys", keys_q);
        let _ = wire_http::query_get(query, "version", ver_q);
        var best_idx: i64 = -1;
        var kpos: i64 = 0;
        while kpos <= keys_q.len {
            var comma = find(keys_q[kpos..], ",");
            let kend = if comma < 0 { keys_q.len } else { kpos + comma };
            var want_key: u8[>..] = [];
            val::lower_into(trim(keys_q[kpos..kend]), want_key);
            if want_key.len > 0 {
                var newest: i64 = -1;
                for i in st.entries.len {
                    let e = st.entries[i];
                    if !e.complete || e.id <= 0 { continue; }
                    if val::sget(p, e.version) != ver_q { continue; }
                    let ek = val::sget(p, e.key);
                    if ek == want_key || starts_with(ek, want_key) {
                        if newest < 0 || e.created_at > st.entries[newest].created_at || (e.created_at == st.entries[newest].created_at && e.id > st.entries[newest].id) {
                            newest = i;
                        }
                    }
                }
                if newest >= 0 {
                    best_idx = newest;
                    break;
                }
            }
            if comma < 0 { break; }
            kpos = kend + 1;
        }
        if best_idx < 0 || !file_exists(blob_path(base_dir, st.entries[best_idx].id)) {
            let _ = wire_http::write_response(sock, 204, "application/json", "", "");
            return;
        }
        st.entries[best_idx].used_at = now_sec();
        save_index(p, st, base_dir);
        let hit = st.entries[best_idx];
        let resp = val::new_obj(p);
        val::obj_set_str(p, resp, "result", "hit");
        val::obj_set_str(p, resp, "archiveLocation", str(cfg.external_url[..], "/_apis/artifactcache/artifacts/", hit.id));
        val::obj_set_str(p, resp, "cacheKey", val::sget(p, hit.key));
        var out: u8[>..] = [];
        val::to_json(p, resp, out, 0, false);
        let _ = wire_http::write_response(sock, 200, "application/json", "", out);
        return;
    }

    // POST /caches -> reserve
    if sub == "/caches" && method == "POST" {
        let jreq, jerr = val::parse_json(p, body);
        if jerr.len > 0 || jreq < 0 {
            let _ = wire_http::write_response(sock, 400, "application/json", "", "{\"message\":\"bad json\"}");
            return;
        }
        var klow: u8[>..] = [];
        val::lower_into(val::obj_get_str(p, jreq, "key"), klow);
        let ver = str(val::obj_get_str(p, jreq, "version"));
        let sz = val::obj_get_int(p, jreq, "cacheSize", 0);
        let id = st.next_id;
        st.next_id += 1;
        let now = now_sec();
        st.entries.push(CacheEntry {
            id: id,
            key: val::intern(p, klow),
            version: val::intern(p, ver),
            size: sz,
            complete: false,
            created_at: now,
            used_at: now,
        });
        let _ = val::mkdir_all(tmp_dir(base_dir, id));
        save_index(p, st, base_dir);
        let resp = val::new_obj(p);
        val::obj_set_int(p, resp, "cacheId", id);
        var out: u8[>..] = [];
        val::to_json(p, resp, out, 0, false);
        let _ = wire_http::write_response(sock, 200, "application/json", "", out);
        return;
    }

    // PATCH /caches/:id -> upload chunk at Content-Range offset
    if starts_with(sub, "/caches/") && method == "PATCH" {
        let id, ok = parse_int(sub[8..], 10);
        if !ok || id <= 0 {
            let _ = wire_http::write_response(sock, 400, "application/json", "", "{\"message\":\"bad id\"}");
            return;
        }
        let cr = wire_http::header_get(headers, "Content-Range");
        let off, has_off = parse_content_range_start(cr);
        let start_off = if has_off { off } else { 0 };
        let tdir = tmp_dir(base_dir, id);
        let _ = val::mkdir_all(tdir);
        let _ = write_file(val::path_join(tdir, str(start_off)), body);
        let _ = wire_http::write_response(sock, 204, "application/json", "", "");
        return;
    }

    // POST /caches/:id -> commit
    if starts_with(sub, "/caches/") && method == "POST" {
        let id, ok = parse_int(sub[8..], 10);
        if !ok || id <= 0 {
            let _ = wire_http::write_response(sock, 400, "application/json", "", "{\"message\":\"bad id\"}");
            return;
        }
        var expected_sz: i64 = -1;
        if trim(body).len > 0 {
            let jreq, jerr = val::parse_json(p, body);
            if jerr.len == 0 && jreq >= 0 && val::obj_has(p, jreq, "size") {
                expected_sz = val::obj_get_int(p, jreq, "size", -1);
            }
        }
        let written, cerr = commit_chunks(base_dir, id, expected_sz);
        if cerr.len > 0 {
            let _ = wire_http::write_response(sock, 500, "application/json", "", str("{\"message\":\"", cerr, "\"}"));
            return;
        }
        for i in st.entries.len {
            if st.entries[i].id == id {
                st.entries[i].complete = true;
                st.entries[i].size = written;
                st.entries[i].used_at = now_sec();
                break;
            }
        }
        save_index(p, st, base_dir);
        let _ = wire_http::write_response(sock, 204, "application/json", "", "");
        return;
    }

    // GET / HEAD /artifacts/:id -> download blob (with HTTP Range 206 support)
    if starts_with(sub, "/artifacts/") && (method == "GET" || method == "HEAD") {
        let id, ok = parse_int(sub[11..], 10);
        if !ok || id <= 0 {
            let _ = wire_http::write_response(sock, 400, "text/plain", "", "bad id");
            return;
        }
        var data: u8[>..] = [];
        if !read_file(blob_path(base_dir, id), data) {
            let _ = wire_http::write_response(sock, 404, "text/plain", "", "not found");
            return;
        }
        let rng = wire_http::header_get(headers, "Range");
        if rng.len > 0 {
            let rs, re, has_r = parse_http_range(rng, data.len);
            if has_r {
                let slice = data[rs..re + 1];
                let hdrs = str("Accept-Ranges: bytes\r\nContent-Range: bytes ", rs, "-", re, "/", data.len, "\r\n");
                if method == "HEAD" {
                    let _ = wire_http::write_response(sock, 206, "application/octet-stream", hdrs, "");
                } else {
                    let _ = wire_http::write_response(sock, 206, "application/octet-stream", hdrs, slice);
                }
                return;
            }
        }
        if method == "HEAD" {
            let hdrs = str("Accept-Ranges: bytes\r\nContent-Length: ", data.len, "\r\n");
            let _ = wire_http::write_response(sock, 200, "application/octet-stream", hdrs, "");
        } else {
            let _ = wire_http::write_response(sock, 200, "application/octet-stream", "Accept-Ranges: bytes\r\n", data);
        }
        return;
    }

    // POST /clean -> force immediate GC
    if sub == "/clean" && method == "POST" {
        let _ = gc_cache(p, st, base_dir, now_sec(), true);
        let _ = wire_http::write_response(sock, 204, "application/json", "", "");
        return;
    }

    let _ = wire_http::write_response(sock, 404, "application/json", "", "{\"message\":\"not found\"}");
}

thread_fn cache_worker(cfg: CacheConfig) {
    var p = val::Pool { .. };
    var st = CacheStore { .. };
    load_index(p, st, cfg.base_dir[..]);
    let _ = gc_cache(p, st, cfg.base_dir[..], now_sec(), true);
    loop {
        let c = net::accept(cfg.listener, 200);
        if c < 0 { break; }
        if c == 0 { continue; }
        let _ = net::set_timeout(c, 30000, 30000);
        handle_client(cfg, p, st, c);
        net::close(c);
    }
}

struct RunningCache {
    active: bool = false,
    listener: i64 = -1,
    thread_id: i64 = -1,
    port: i32 = 0,
    external_url: u8[..256] = "",
}

fn start(base_dir: const u8[:], bind_addr: const u8[:], port: i32, custom_ext_url: const u8[:]) -> RunningCache {
    var rc = RunningCache { .. };
    if base_dir.len == 0 { return rc; }
    let _ = val::mkdir_all(val::path_join(base_dir, "blobs"));
    var addr = str(bind_addr);
    if addr.len == 0 {
        let _ = net::outbound_ip(addr);
    }
    let lid = net::listen_tcp(addr, port);
    if lid <= 0 {
        let lid2 = net::listen_tcp("127.0.0.1", port);
        if lid2 <= 0 { return rc; }
        rc.listener = lid2;
        addr.clear();
        addr.append("127.0.0.1");
    } else {
        rc.listener = lid;
    }
    rc.port = net::local_port(rc.listener);

    var rbytes: u8[16] = [0; 16];
    let _ = random_bytes(rbytes[..]);
    var tok: u8[>..] = [];
    kact_crypto::hex_encode(rbytes[..], tok);

    let ext_url = if custom_ext_url.len > 0 {
        str(custom_ext_url, "/", tok)
    } else {
        str("http://", addr, ":", rc.port, "/", tok)
    };

    var cfg = CacheConfig { listener: rc.listener, .. };
    if base_dir.len <= 512 { cfg.base_dir.append(base_dir); }
    if tok.len <= 64 { cfg.token.append(tok); }
    if ext_url.len <= 256 {
        cfg.external_url.append(ext_url);
        rc.external_url.append(ext_url);
    }
    rc.thread_id = thread_spawn(cache_worker, cfg);
    rc.active = true;
    return rc;
}

fn stop(rc: RunningCache&) {
    if !rc.active { return; }
    net::close(rc.listener);
    let _ = thread_wait(rc.thread_id);
    rc.active = false;
    rc.listener = -1;
}
