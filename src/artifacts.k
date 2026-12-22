namespace artifacts;

import std;
import os;
import net;
import .val;
import .crypto;
import .http;

let V4_BASE = "/twirp/github.actions.results.api.v1.ArtifactService";
let GZIP_EXT = ".gz__";

struct ServerConfig {
    listener: i64 = -1,
    base_dir: u8[..512] = "",
    auth_key: u8[32] = [0; 32],
    sign_key: u8[32] = [0; 32],
    app_url: u8[..256] = "",
}

fn new_auth_key() -> u8[32] {
    var k: u8[32] = [0; 32];
    let _ = random_bytes(k[..]);
    return k;
}

// Create ACTIONS_RUNTIME_TOKEN HS256 JWT.
fn create_auth_token(key: const u8[:], task_id: i64, run_id: i64, job_id: i64) -> u8[>..] {
    let now = time_ns() / 1000000000;
    let exp = now + 86400;
    var p = val::Pool { .. };
    let obj = val::new_obj(p);
    val::obj_set_int(p, obj, "exp", exp);
    val::obj_set_int(p, obj, "nbf", now - 60);
    val::obj_set_str(p, obj, "scp", str("Actions.Results:", run_id, ":", job_id));
    val::obj_set_int(p, obj, "TaskID", task_id);
    val::obj_set_int(p, obj, "RunID", run_id);
    val::obj_set_int(p, obj, "JobID", job_id);
    val::obj_set_str(p, obj, "ac", "[{\"Scope\":\"\",\"Permission\":2}]");
    var j: u8[>..] = [];
    val::to_json(p, obj, j, 0, false);
    return kact_crypto::jwt_sign_hs256(j, key);
}

// Validate Authorization: Bearer <jwt> header and return (run_id, ok).
fn validate_bearer(key: const u8[:], headers: const u8[:]) -> i64, bool {
    let auth = wire_http::header_get(headers, "Authorization");
    if auth.len == 0 { return 0, false; }
    let sp = find(auth, " ");
    if sp <= 0 { return 0, false; }
    if !val::eq_fold(auth[..sp], "Bearer") { return 0, false; }
    let tok = trim(auth[sp + 1..]);
    if tok.len == 0 { return 0, false; }
    var payload: u8[>..] = [];
    if !kact_crypto::jwt_verify_hs256(tok, key, payload) { return 0, false; }
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, payload);
    if err.len > 0 || root < 0 { return 0, false; }
    let now = time_ns() / 1000000000;
    let exp = val::obj_get_int(p, root, "exp", 0);
    if exp > 0 && now > exp { return 0, false; }
    let run_id = val::obj_get_int(p, root, "RunID", -1);
    if run_id < 0 { return 0, false; }
    return run_id, true;
}

fn is_valid_id(s: const u8[:]) -> bool {
    if s.len == 0 || s == "." || s == ".." { return false; }
    if find(s, "/") >= 0 || find(s, "\\") >= 0 { return false; }
    return true;
}

fn has_traversal(raw: const u8[:]) -> bool {
    var dec: u8[>..] = [];
    wire_http::url_decode_path(raw, dec);
    var norm: u8[>..] = [];
    for c in dec { norm.push(if c == '\\' { '/' } else { c }); }
    var pos: i64 = 0;
    while pos <= norm.len {
        var sl = find(norm[pos..], "/");
        let end = if sl < 0 { norm.len } else { pos + sl };
        if norm[pos..end] == ".." { return true; }
        if sl < 0 { break; }
        pos = end + 1;
    }
    return false;
}

fn safe_resolve(base_dir: const u8[:], rel: const u8[:]) -> u8[>..] {
    let cleaned = val::path_clean(str("/", rel));
    var r = cleaned[..];
    while r.len > 0 && r[0] == '/' { r = r[1..]; }
    if r.len == 0 { return str(base_dir); }
    return val::path_join(base_dir, r);
}

fn path_under(root: const u8[:], rel: const u8[:]) -> u8[>..], bool {
    if rel.len > 0 && (rel[0] == '/' || has_traversal(rel)) {
        return str(""), false;
    }
    let resolved = safe_resolve(root, rel);
    let croot = val::path_clean(root);
    if resolved == croot { return resolved, true; }
    if starts_with(resolved, str(croot, "/")) { return resolved, true; }
    return str(""), false;
}

fn fnv1a_32(s: const u8[:]) -> i64 {
    var h: u32 = 2166136261;
    for c in s {
        h = (h ^ c) * 16777619;
    }
    return h;
}

fn sign_v4_url(sign_key: const u8[:], endp: const u8[:], expires: const u8[:], name: const u8[:], task_id: i64) -> u8[>..] {
    var msg: u8[>..] = [];
    let tid_s = str(task_id);
    format(msg, endp.len, "\0", endp);
    format(msg, expires.len, "\0", expires);
    format(msg, name.len, "\0", name);
    format(msg, tid_s.len, "\0", tid_s);
    let mac = kact_crypto::hmac_sha256(sign_key, msg);
    var b64: u8[>..] = [];
    kact_crypto::b64url_encode(mac[..], b64);
    return b64;
}

fn build_v4_url(cfg: const ServerConfig&, host: const u8[:], endp: const u8[:], name: const u8[:], run_id: i64) -> u8[>..] {
    let exp = str((time_ns() / 1000000000) + 3600);
    let sig = sign_v4_url(cfg.sign_key[..], endp, exp, name, run_id);
    let h = if cfg.app_url.len > 0 { cfg.app_url[..] } else { host };
    var url: u8[>..] = [];
    format(url, "http://", h, V4_BASE, "/", endp, "?sig=");
    wire_http::url_encode(sig, url);
    url.append("&expires=");
    wire_http::url_encode(exp, url);
    url.append("&artifactName=");
    wire_http::url_encode(name, url);
    format(url, "&taskID=", run_id);
    return url;
}

fn verify_v4_sig(cfg: const ServerConfig&, query: const u8[:], endp: const u8[:]) -> i64, u8[>..], bool {
    var sig: u8[>..] = [];
    var exp: u8[>..] = [];
    var name: u8[>..] = [];
    var tid_s: u8[>..] = [];
    if !wire_http::query_get(query, "sig", sig) || !wire_http::query_get(query, "expires", exp) ||
       !wire_http::query_get(query, "artifactName", name) || !wire_http::query_get(query, "taskID", tid_s) {
        return 0, str(""), false;
    }
    let tid, tok = parse_int(tid_s, 10);
    let exp_n, eok = parse_int(exp, 10);
    if !tok || !eok { return 0, str(""), false; }
    if (time_ns() / 1000000000) > exp_n { return 0, str(""), false; }
    let expected = sign_v4_url(cfg.sign_key[..], endp, exp, name, tid);
    if !kact_crypto::const_time_eq(sig, expected) { return 0, str(""), false; }
    return tid, name, true;
}

fn obj_get_str_any(p: const val::Pool&, obj: i64, k1: const u8[:], k2: const u8[:]) -> const u8[:] {
    let v1 = val::obj_get(p, obj, k1);
    if v1 >= 0 {
        if p.vals[v1].kind == val::KIND_STR { return val::sget(p, p.vals[v1].sval); }
        if p.vals[v1].kind == val::KIND_OBJ {
            let inner = val::obj_get(p, v1, "value");
            if inner >= 0 && p.vals[inner].kind == val::KIND_STR { return val::sget(p, p.vals[inner].sval); }
        }
    }
    let v2 = val::obj_get(p, obj, k2);
    if v2 >= 0 {
        if p.vals[v2].kind == val::KIND_STR { return val::sget(p, p.vals[v2].sval); }
        if p.vals[v2].kind == val::KIND_OBJ {
            let inner = val::obj_get(p, v2, "value");
            if inner >= 0 && p.vals[inner].kind == val::KIND_STR { return val::sget(p, p.vals[inner].sval); }
        }
    }
    return "";
}

// ---- Pure K Protobuf Wire Codec for ArtifactService v4 ----

fn pb_put_varint(out: u8[>..]&, v: u64) {
    var x = v;
    loop {
        var b = (x & 0x7F) as! u8;
        x = x >> 7;
        if x != 0 {
            out.push(b | 0x80);
        } else {
            out.push(b);
            break;
        }
    }
}

fn pb_put_tag(out: u8[>..]&, field_num: u64, wire_type: u64) {
    pb_put_varint(out, (field_num << 3) | wire_type);
}

fn pb_put_bool(out: u8[>..]&, field_num: u64, b: bool) {
    if !b { return; }
    pb_put_tag(out, field_num, 0);
    pb_put_varint(out, 1);
}

fn pb_put_i64(out: u8[>..]&, field_num: u64, v: i64) {
    if v == 0 { return; }
    pb_put_tag(out, field_num, 0);
    pb_put_varint(out, v as! u64);
}

fn pb_put_bytes(out: u8[>..]&, field_num: u64, data: const u8[:]) {
    if data.len == 0 { return; }
    pb_put_tag(out, field_num, 2);
    pb_put_varint(out, data.len as! u64);
    out.append(data);
}

fn pb_put_str(out: u8[>..]&, field_num: u64, s: const u8[:]) {
    pb_put_bytes(out, field_num, s);
}

fn pb_get_varint(data: const u8[:], pos: i64&) -> u64, bool {
    var res: u64 = 0;
    var shift: u64 = 0;
    while pos < data.len && shift < 64 {
        let b = data[pos];
        pos += 1;
        res = res | (((b & 0x7F) as u64) << shift);
        if (b & 0x80) == 0 { return res, true; }
        shift += 7;
    }
    return 0, false;
}

fn pb_skip_field(data: const u8[:], pos: i64&, wire_type: u64) -> bool {
    if wire_type == 0 {
        let _, ok = pb_get_varint(data, pos);
        return ok;
    }
    if wire_type == 1 {
        if pos + 8 > data.len { return false; }
        pos += 8;
        return true;
    }
    if wire_type == 2 {
        let ln, ok = pb_get_varint(data, pos);
        if !ok || pos + (ln as! i64) > data.len { return false; }
        pos += ln as! i64;
        return true;
    }
    if wire_type == 5 {
        if pos + 4 > data.len { return false; }
        pos += 4;
        return true;
    }
    return false;
}

// Decode google.protobuf.StringValue (field 1: string)
fn pb_decode_string_wrapper(data: const u8[:]) -> u8[>..] {
    var pos: i64 = 0;
    while pos < data.len {
        let tag, ok = pb_get_varint(data, pos);
        if !ok { break; }
        let fnum = tag >> 3;
        let wt = tag & 7;
        if fnum == 1 && wt == 2 {
            let ln, ok2 = pb_get_varint(data, pos);
            if !ok2 || pos + (ln as! i64) > data.len { break; }
            let s = data[pos..pos + (ln as! i64)];
            return str(s);
        }
        if !pb_skip_field(data, pos, wt) { break; }
    }
    return str("");
}

// Decode google.protobuf.Int64Value (field 1: int64)
fn pb_decode_int64_wrapper(data: const u8[:]) -> i64, bool {
    var pos: i64 = 0;
    while pos < data.len {
        let tag, ok = pb_get_varint(data, pos);
        if !ok { break; }
        let fnum = tag >> 3;
        let wt = tag & 7;
        if fnum == 1 && wt == 0 {
            let v, ok2 = pb_get_varint(data, pos);
            if !ok2 { break; }
            return v as! i64, true;
        }
        if !pb_skip_field(data, pos, wt) { break; }
    }
    return 0, false;
}

// Decode any of the 5 ArtifactService v4 protobuf request messages into a ValPool JSON-equivalent object.
fn pb_decode_v4_request(p: val::Pool&, rpc: const u8[:], body: const u8[:]) -> i64, u8[>..] {
    let obj = val::new_obj(p);
    var pos: i64 = 0;
    while pos < body.len {
        let tag, ok = pb_get_varint(body, pos);
        if !ok { return -1, str("truncated protobuf tag"); }
        let fnum = tag >> 3;
        let wt = tag & 7;
        if wt == 2 {
            let ln, ok2 = pb_get_varint(body, pos);
            if !ok2 || pos + (ln as! i64) > body.len { return -1, str("truncated protobuf bytes"); }
            let slice = body[pos..pos + (ln as! i64)];
            pos += ln as! i64;
            if fnum == 1 {
                val::obj_set_str(p, obj, "workflow_run_backend_id", slice);
            } else if fnum == 2 {
                val::obj_set_str(p, obj, "workflow_job_run_backend_id", slice);
            } else if fnum == 3 {
                if rpc == "ListArtifacts" {
                    let nf = pb_decode_string_wrapper(slice);
                    val::obj_set_str(p, obj, "name_filter", nf);
                } else {
                    val::obj_set_str(p, obj, "name", slice);
                }
            } else if fnum == 4 && rpc == "ListArtifacts" {
                let idv, has_id = pb_decode_int64_wrapper(slice);
                if has_id { val::obj_set_str(p, obj, "id_filter", str(idv)); }
            } else if fnum == 5 && rpc == "FinalizeArtifact" {
                let hv = pb_decode_string_wrapper(slice);
                val::obj_set_str(p, obj, "hash", hv);
            }
        } else if wt == 0 {
            let v, ok2 = pb_get_varint(body, pos);
            if !ok2 { return -1, str("truncated protobuf varint"); }
            if fnum == 4 && rpc == "FinalizeArtifact" {
                val::obj_set_int(p, obj, "size", v as! i64);
            } else if fnum == 5 && rpc == "CreateArtifact" {
                val::obj_set_int(p, obj, "version", v as! i64);
            }
        } else {
            if !pb_skip_field(body, pos, wt) { return -1, str("invalid protobuf field"); }
        }
    }
    return obj, str("");
}

fn handle_client(cfg: const ServerConfig&, sock: i64) {
    var p = val::Pool { .. };
    var req = wire_http::Request { .. };
    var body: u8[>..] = [];
    if !wire_http::read_request(sock, p, req, body) { return; }

    let method = val::sget(p, req.method);
    let path = val::sget(p, req.path);
    let query = val::sget(p, req.query);
    let headers = val::sget(p, req.headers);
    let host = if req.host.len > 0 { val::sget(p, req.host) } else { "127.0.0.1" };
    let base_dir = cfg.base_dir[..];

    // Signed URL v4 routes (no Bearer JWT; verified by HMAC query sig)
    if path == str(V4_BASE, "/UploadArtifact") && method == "PUT" {
        let tid, aname, ok = verify_v4_sig(cfg, query, "UploadArtifact");
        if !ok { let _ = wire_http::write_response(sock, 401, "text/plain", "", "unauthorized"); return; }
        if !is_valid_id(aname) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid name"); return; }
        let run_dir = safe_resolve(base_dir, str(tid));
        let art_dir, ok1 = path_under(run_dir, aname);
        if !ok1 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        let zip_path, ok2 = path_under(art_dir, str(aname, ".zip"));
        if !ok2 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        var comp: u8[>..] = [];
        let has_comp = wire_http::query_get(query, "comp", comp);
        if !has_comp || comp == "block" || comp == "appendBlock" || comp == "appendblock" {
            let _ = val::mkdir_all(val::path_dir(zip_path));
            if !has_comp {
                let _ = write_file(zip_path, body);
            } else {
                let _ = append_file(zip_path, body);
            }
            let _ = wire_http::write_response(sock, 201, "application/json", "", "\"appended\"");
        } else {
            // comp=blocklist -> acknowledge
            let _ = wire_http::write_response(sock, 201, "application/json", "", "\"created\"");
        }
        return;
    }

    if path == str(V4_BASE, "/DownloadArtifact") && method == "GET" {
        let tid, aname, ok = verify_v4_sig(cfg, query, "DownloadArtifact");
        if !ok { let _ = wire_http::write_response(sock, 401, "text/plain", "", "unauthorized"); return; }
        if !is_valid_id(aname) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid name"); return; }
        let run_dir = safe_resolve(base_dir, str(tid));
        let art_dir, ok1 = path_under(run_dir, aname);
        if !ok1 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        let zip_path, ok2 = path_under(art_dir, str(aname, ".zip"));
        if !ok2 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        var fdata: u8[>..] = [];
        if !read_file(zip_path, fdata) {
            let _ = wire_http::write_response(sock, 404, "text/plain", "", "not found");
            return;
        }
        let _ = wire_http::write_response(sock, 200, "application/zip", "", fdata);
        return;
    }

    // All other routes require Bearer JWT!
    let token_run_id, auth_ok = validate_bearer(cfg.auth_key[..], headers);
    if !auth_ok {
        let _ = wire_http::write_response(sock, 401, "text/plain", "", "unauthorized");
        return;
    }
    let token_run_str = str(token_run_id);

    // ---- V4 Twirp RPCs (supports both application/json and application/protobuf) ----
    if starts_with(path, str(V4_BASE, "/")) && method == "POST" {
        let rpc = path[V4_BASE.len + 1..];
        let ctype = wire_http::header_get(headers, "Content-Type");
        let is_pb = find(ctype, "application/protobuf") >= 0 || find(ctype, "application/x-protobuf") >= 0;
        var jreq: i64 = -1;
        if is_pb {
            var perr: u8[>..] = [];
            jreq, perr = pb_decode_v4_request(p, rpc, body);
            if perr.len > 0 || jreq < 0 {
                let _ = wire_http::write_response(sock, 400, "application/json", "", "{\"error\":\"invalid protobuf\"}");
                return;
            }
        } else {
            var jerr: u8[>..] = [];
            jreq, jerr = val::parse_json(p, body);
            if jerr.len > 0 || jreq < 0 {
                let _ = wire_http::write_response(sock, 400, "application/json", "", "{\"error\":\"invalid json\"}");
                return;
            }
        }
        let raw_rid = str(obj_get_str_any(p, jreq, "workflow_run_backend_id", "workflowRunBackendId"));
        if raw_rid != token_run_str {
            let _ = wire_http::write_response(sock, 401, "text/plain", "", "run id mismatch");
            return;
        }
        let raw_jid = str(obj_get_str_any(p, jreq, "workflow_job_run_backend_id", "workflowJobRunBackendId"));

        if rpc == "CreateArtifact" {
            let aname = str(val::obj_get_str(p, jreq, "name"));
            if !is_valid_id(aname) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid name"); return; }
            let run_dir = safe_resolve(base_dir, raw_rid);
            let art_dir, ok1 = path_under(run_dir, aname);
            if !ok1 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
            let zip_path, ok2 = path_under(art_dir, str(aname, ".zip"));
            if !ok2 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
            let _ = val::mkdir_all(val::path_dir(zip_path));
            let _ = write_file(zip_path, "");
            let surl = build_v4_url(cfg, host, "UploadArtifact", aname, token_run_id);
            if is_pb {
                var out: u8[>..] = [];
                pb_put_bool(out, 1, true);
                pb_put_str(out, 2, surl);
                let _ = wire_http::write_response(sock, 200, "application/protobuf", "", out);
                return;
            }
            let resp = val::new_obj(p);
            val::obj_set_bool(p, resp, "ok", true);
            val::obj_set_str(p, resp, "signedUploadUrl", surl);
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json;charset=utf-8", "", out);
            return;
        }
        if rpc == "FinalizeArtifact" {
            let aname = str(val::obj_get_str(p, jreq, "name"));
            let aid = fnv1a_32(aname);
            if is_pb {
                var out: u8[>..] = [];
                pb_put_bool(out, 1, true);
                pb_put_i64(out, 2, aid);
                let _ = wire_http::write_response(sock, 200, "application/protobuf", "", out);
                return;
            }
            let resp = val::new_obj(p);
            val::obj_set_bool(p, resp, "ok", true);
            val::obj_set_str(p, resp, "artifactId", str(aid));
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json;charset=utf-8", "", out);
            return;
        }
        if rpc == "ListArtifacts" {
            let name_flt = str(obj_get_str_any(p, jreq, "name_filter", "nameFilter"));
            let id_flt_s = str(obj_get_str_any(p, jreq, "id_filter", "idFilter"));
            let run_dir = safe_resolve(base_dir, raw_rid);
            let arr = val::new_arr(p);
            var pb_out: u8[>..] = [];
            var listing: u8[>..] = [];
            if list_dir(run_dir, listing) {
                var pos: i64 = 0;
                while pos < listing.len {
                    var nl = pos;
                    while nl < listing.len && listing[nl] != '\n' { nl += 1; }
                    if nl > pos {
                        let ename = listing[pos..nl];
                        let aid = fnv1a_32(ename);
                        let aid_s = str(aid);
                        var keep = true;
                        if name_flt.len > 0 && ename != name_flt { keep = false; }
                        if id_flt_s.len > 0 && aid_s != id_flt_s { keep = false; }
                        if keep {
                            let zpath = val::path_join(val::path_join(run_dir, ename), str(ename, ".zip"));
                            let sz_raw = stat_size(zpath, true);
                            let sz = if sz_raw >= 0 { sz_raw } else { 0 };
                            let mtime = stat_mtime(zpath, true);
                            if is_pb {
                                var sub: u8[>..] = [];
                                pb_put_str(sub, 1, raw_rid);
                                pb_put_str(sub, 2, raw_jid);
                                pb_put_i64(sub, 3, aid);
                                pb_put_str(sub, 4, ename);
                                pb_put_i64(sub, 5, sz);
                                var ts: u8[>..] = [];
                                pb_put_i64(ts, 1, if mtime > 0 { mtime } else { 1767225600 });
                                pb_put_bytes(sub, 6, ts);
                                pb_put_bytes(pb_out, 1, sub);
                            } else {
                                let item = val::new_obj(p);
                                val::obj_set_str(p, item, "workflowRunBackendId", raw_rid);
                                val::obj_set_str(p, item, "workflowJobRunBackendId", raw_jid);
                                val::obj_set_str(p, item, "databaseId", aid_s);
                                val::obj_set_str(p, item, "name", ename);
                                val::obj_set_str(p, item, "size", str(sz));
                                val::obj_set_str(p, item, "createdAt", "2026-01-01T00:00:00Z");
                                val::arr_push(p, arr, item);
                            }
                        }
                    }
                    pos = nl + 1;
                }
            }
            if is_pb {
                let _ = wire_http::write_response(sock, 200, "application/protobuf", "", pb_out);
                return;
            }
            let resp = val::new_obj(p);
            val::obj_set(p, resp, "artifacts", arr);
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json;charset=utf-8", "", out);
            return;
        }
        if rpc == "GetSignedArtifactURL" {
            let aname = str(val::obj_get_str(p, jreq, "name"));
            if !is_valid_id(aname) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid name"); return; }
            let surl = build_v4_url(cfg, host, "DownloadArtifact", aname, token_run_id);
            if is_pb {
                var out: u8[>..] = [];
                pb_put_str(out, 1, surl);
                let _ = wire_http::write_response(sock, 200, "application/protobuf", "", out);
                return;
            }
            let resp = val::new_obj(p);
            val::obj_set_str(p, resp, "signedUrl", surl);
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json;charset=utf-8", "", out);
            return;
        }
        if rpc == "DeleteArtifact" {
            let aname = str(val::obj_get_str(p, jreq, "name"));
            if !is_valid_id(aname) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid name"); return; }
            let run_dir = safe_resolve(base_dir, raw_rid);
            let art_dir, ok1 = path_under(run_dir, aname);
            if !ok1 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
            let _ = val::remove_all(art_dir);
            let aid = fnv1a_32(aname);
            if is_pb {
                var out: u8[>..] = [];
                pb_put_bool(out, 1, true);
                pb_put_i64(out, 2, aid);
                let _ = wire_http::write_response(sock, 200, "application/protobuf", "", out);
                return;
            }
            let resp = val::new_obj(p);
            val::obj_set_bool(p, resp, "ok", true);
            val::obj_set_str(p, resp, "artifactId", str(aid));
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json;charset=utf-8", "", out);
            return;
        }
        let _ = wire_http::write_response(sock, 404, "text/plain", "", "unknown rpc");
        return;
    }

    // ---- V3 Pipeline Artifact Routes ----
    let v3_wf_prefix = "/_apis/pipelines/workflows/";
    if starts_with(path, v3_wf_prefix) {
        let rest = path[v3_wf_prefix.len..];
        let sl = find(rest, "/");
        if sl <= 0 || rest[sl + 1..] != "artifacts" {
            let _ = wire_http::write_response(sock, 404, "text/plain", "", "not found");
            return;
        }
        let run_id = rest[..sl];
        if !is_valid_id(run_id) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid run id"); return; }
        if run_id != token_run_str { let _ = wire_http::write_response(sock, 401, "text/plain", "", "run id mismatch"); return; }

        if method == "POST" {
            let resp = val::new_obj(p);
            val::obj_set_str(p, resp, "fileContainerResourceUrl", str("http://", host, "/upload/", run_id));
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json", "", out);
            return;
        }
        if method == "PATCH" {
            let _ = wire_http::write_response(sock, 200, "application/json", "", "{\"message\":\"success\"}");
            return;
        }
        if method == "GET" {
            let run_dir = safe_resolve(base_dir, run_id);
            let arr = val::new_arr(p);
            var listing: u8[>..] = [];
            if list_dir(run_dir, listing) {
                var pos: i64 = 0;
                while pos < listing.len {
                    var nl = pos;
                    while nl < listing.len && listing[nl] != '\n' { nl += 1; }
                    if nl > pos {
                        let item = val::new_obj(p);
                        val::obj_set_str(p, item, "name", listing[pos..nl]);
                        val::obj_set_str(p, item, "fileContainerResourceUrl", str("http://", host, "/download/", run_id));
                        val::arr_push(p, arr, item);
                    }
                    pos = nl + 1;
                }
            }
            let resp = val::new_obj(p);
            val::obj_set_int(p, resp, "count", val::arr_len(p, arr));
            val::obj_set(p, resp, "value", arr);
            var out: u8[>..] = [];
            val::to_json(p, resp, out, 0, false);
            let _ = wire_http::write_response(sock, 200, "application/json", "", out);
            return;
        }
    }

    if starts_with(path, "/upload/") && method == "PUT" {
        let run_id = path[8..];
        if !is_valid_id(run_id) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid run id"); return; }
        if run_id != token_run_str { let _ = wire_http::write_response(sock, 401, "text/plain", "", "run id mismatch"); return; }
        var item_path: u8[>..] = [];
        let _ = wire_http::query_get(query, "itemPath", item_path);
        if val::eq_fold(wire_http::header_get(headers, "Content-Encoding"), "gzip") {
            item_path.append(GZIP_EXT);
        }
        let run_dir = safe_resolve(base_dir, run_id);
        let safe_p, ok = path_under(run_dir, item_path);
        if !ok { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        let _ = val::mkdir_all(val::path_dir(safe_p));
        let cr = wire_http::header_get(headers, "Content-Range");
        if cr.len > 0 && !starts_with(cr, "bytes 0-") {
            let _ = append_file(safe_p, body);
        } else {
            let _ = write_file(safe_p, body);
        }
        let _ = wire_http::write_response(sock, 200, "application/json", "", "{\"message\":\"success\"}");
        return;
    }

    if starts_with(path, "/download/") && method == "GET" {
        let run_id = path[10..];
        if !is_valid_id(run_id) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid run id"); return; }
        if run_id != token_run_str { let _ = wire_http::write_response(sock, 401, "text/plain", "", "run id mismatch"); return; }
        var item_path: u8[>..] = [];
        let _ = wire_http::query_get(query, "itemPath", item_path);
        let run_dir = safe_resolve(base_dir, run_id);
        let safe_p, ok = path_under(run_dir, item_path);
        if !ok { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }

        let arr = val::new_arr(p);
        // Walk safe_p iteratively
        let sk = stat_kind(safe_p, true);
        if sk == 1 {
            let item = val::new_obj(p);
            val::obj_set_str(p, item, "path", item_path);
            val::obj_set_str(p, item, "itemType", "file");
            val::obj_set_str(p, item, "contentLocation", str("http://", host, "/artifact/", run_id, "/", item_path, "/."));
            val::arr_push(p, arr, item);
        } else if sk == 2 {
            var rel_buf: u8[>..] = [];
            var offs: i64[>..<] = [];
            var lens: i64[>..<] = [];
            offs.push(0); lens.push(0);
            while offs.len > 0 {
                let o = offs.pop();
                let l = lens.pop();
                let rel = rel_buf[o..o + l];
                let full = if rel.len == 0 { str(safe_p) } else { val::path_join(safe_p, rel) };
                var listing: u8[>..] = [];
                if !list_dir(full, listing) { continue; }
                var pos: i64 = 0;
                while pos < listing.len {
                    var nl = pos;
                    while nl < listing.len && listing[nl] != '\n' { nl += 1; }
                    if nl > pos {
                        let nm = listing[pos..nl];
                        let crel = if rel.len == 0 { str(nm) } else { str(rel, "/", nm) };
                        let cfull = val::path_join(safe_p, crel);
                        let ck = stat_kind(cfull, true);
                        if ck == 2 {
                            let co = rel_buf.len;
                            rel_buf.append(crel);
                            offs.push(co); lens.push(crel.len);
                        } else if ck == 1 {
                            var clean_rel = crel[..];
                            if ends_with(clean_rel, GZIP_EXT) {
                                clean_rel = clean_rel[..clean_rel.len - GZIP_EXT.len];
                            }
                            let full_item = val::path_join(item_path, clean_rel);
                            let item = val::new_obj(p);
                            val::obj_set_str(p, item, "path", full_item);
                            val::obj_set_str(p, item, "itemType", "file");
                            val::obj_set_str(p, item, "contentLocation", str("http://", host, "/artifact/", run_id, "/", item_path, "/", clean_rel));
                            val::arr_push(p, arr, item);
                        }
                    }
                    pos = nl + 1;
                }
            }
        }
        let resp = val::new_obj(p);
        val::obj_set(p, resp, "value", arr);
        var out: u8[>..] = [];
        val::to_json(p, resp, out, 0, false);
        let _ = wire_http::write_response(sock, 200, "application/json", "", out);
        return;
    }

    if starts_with(path, "/artifact/") && method == "GET" {
        let raw = path[10..];
        if has_traversal(raw) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        let sl = find(raw, "/");
        if sl <= 0 { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid run id"); return; }
        let run_id = raw[..sl];
        let rest_raw = raw[sl + 1..];
        var rest: u8[>..] = [];
        wire_http::url_decode_path(rest_raw, rest);
        if !is_valid_id(run_id) { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid run id"); return; }
        if run_id != token_run_str { let _ = wire_http::write_response(sock, 401, "text/plain", "", "run id mismatch"); return; }
        let run_dir = safe_resolve(base_dir, run_id);
        let safe_p, ok = path_under(run_dir, rest);
        if !ok { let _ = wire_http::write_response(sock, 400, "text/plain", "", "invalid path"); return; }
        var fdata: u8[>..] = [];
        if read_file(safe_p, fdata) {
            let _ = wire_http::write_response(sock, 200, "application/octet-stream", "", fdata);
            return;
        }
        if read_file(str(safe_p, GZIP_EXT), fdata) {
            let _ = wire_http::write_response(sock, 200, "application/octet-stream", "Content-Encoding: gzip\r\n", fdata);
            return;
        }
        let _ = wire_http::write_response(sock, 404, "text/plain", "", "not found");
        return;
    }

    let _ = wire_http::write_response(sock, 404, "text/plain", "", "not found");
}

thread_fn server_worker(cfg: ServerConfig) {
    loop {
        let c = net::accept(cfg.listener, 200);
        if c < 0 { break; }
        if c == 0 { continue; }
        let _ = net::set_timeout(c, 30000, 30000);
        handle_client(cfg, c);
        net::close(c);
    }
}

struct RunningServer {
    active: bool = false,
    listener: i64 = -1,
    thread_id: i64 = -1,
    port: i32 = 0,
    auth_key: u8[32] = [0; 32],
}

fn start(base_dir: const u8[:], bind_addr: const u8[:], port: i32, app_url: const u8[:]) -> RunningServer {
    var srv = RunningServer { .. };
    if base_dir.len == 0 { return srv; }
    let _ = val::mkdir_all(base_dir);
    let baddr = if bind_addr.len > 0 { bind_addr } else { "127.0.0.1" };
    let lid = net::listen_tcp(baddr, port);
    if lid <= 0 { return srv; }
    let actual_port = net::local_port(lid);
    let akey = new_auth_key();
    let skey = new_auth_key();

    var cfg = ServerConfig { listener: lid, auth_key: akey, sign_key: skey, .. };
    if base_dir.len <= 512 { cfg.base_dir.append(base_dir); }
    if app_url.len <= 256 { cfg.app_url.append(app_url); }
    let tid = thread_spawn(server_worker, cfg);
    srv.active = true;
    srv.listener = lid;
    srv.thread_id = tid;
    srv.port = actual_port;
    srv.auth_key = akey;
    return srv;
}

fn stop(srv: RunningServer&) {
    if !srv.active { return; }
    net::close(srv.listener);
    let _ = thread_wait(srv.thread_id);
    srv.active = false;
    srv.listener = -1;
}
