namespace kiri;

import std;
import os;
import net;
import base64;
import .val;
import .http;
import .tar;
import .docker_auth;

struct Endpoint {
    is_unix: bool = true,
    is_pipe: bool = false,
    unix_path: u8[..512] = "",
    tcp_host: u8[..256] = "",
    tcp_port: i32 = 2375,
    raw_uri: u8[..512] = "",
}

fn parse_endpoint(uri: const u8[:]) -> Endpoint, bool {
    var ep = Endpoint { .. };
    if uri.len == 0 { return ep, false; }
    if uri.len <= 512 { ep.raw_uri.append(uri); }
    if starts_with(uri, "npipe://") {
        var p = uri[8..];
        // Normalize npipe:////./pipe/kiri -> \\.\pipe\kiri
        var np: u8[>..] = [];
        for c in p {
            if c == '/' { np.push('\\'); } else { np.push(c); }
        }
        if np.len == 0 || np.len > 512 { return ep, false; }
        ep.is_unix = false;
        ep.is_pipe = true;
        ep.unix_path.append(np);
        return ep, true;
    }
    if starts_with(uri, "\\\\.\\pipe\\") {
        if uri.len > 512 { return ep, false; }
        ep.is_unix = false;
        ep.is_pipe = true;
        ep.unix_path.append(uri);
        return ep, true;
    }
    if starts_with(uri, "unix://") {
        let p = uri[7..];
        if p.len == 0 || p[0] != '/' || p.len > 512 { return ep, false; }
        ep.is_unix = true;
        ep.is_pipe = false;
        ep.unix_path.append(p);
        return ep, true;
    }
    if starts_with(uri, "tcp://") || starts_with(uri, "http://") {
        let off = if starts_with(uri, "tcp://") { 6 } else { 7 };
        let rest = uri[off..];
        let colon = rfind(rest, ":");
        if colon > 0 {
            let host = rest[..colon];
            let port, ok = parse_int(rest[colon + 1..], 10);
            if !ok || port < 1 || port > 65535 || host.len > 256 { return ep, false; }
            ep.is_unix = false;
            ep.tcp_host.append(host);
            ep.tcp_port = port as! i32;
            return ep, true;
        }
        if rest.len == 0 || rest.len > 256 { return ep, false; }
        ep.is_unix = false;
        ep.tcp_host.append(rest);
        ep.tcp_port = 2375;
        return ep, true;
    }
    if starts_with(uri, "/") {
        if uri.len > 512 { return ep, false; }
        ep.is_unix = true;
        ep.unix_path.append(uri);
        ep.raw_uri.clear();
        if uri.len + 7 <= 512 {
            ep.raw_uri.append("unix://");
            ep.raw_uri.append(uri);
        }
        return ep, true;
    }
    return ep, false;
}

// Kiri implements the Engine HTTP protocol. Never inherit another
// runtime from DOCKER_HOST, a Docker context or a global socket alias.
fn detect_endpoint(override_uri: const u8[:]) -> Endpoint, bool {
    if override_uri.len > 0 && override_uri != "-" { return parse_endpoint(override_uri); }
    var socket: u8[>..] = [];
    if env("KIRI_SOCKET", socket) && socket.len > 0 { return parse_endpoint(socket); }
    var platform: u8[>..] = [];
    host_os(platform);
    if platform == "windows" {
        var pipe: u8[>..] = [];
        if env("KIRI_PIPE", pipe) && pipe.len > 0 { return parse_endpoint(pipe); }
        return parse_endpoint("npipe:////./pipe/kiri");
    }
    let service = "/run/kiri/docker.sock";
    if platform == "linux" && stat_kind(service, false) != 0 { return parse_endpoint(service); }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let user_socket = val::path_join(home, ".kiri/run/docker.sock");
        if platform != "linux" || stat_kind(user_socket, false) != 0 {
            return parse_endpoint(user_socket);
        }
    }
    if platform == "linux" { return parse_endpoint(service); }
    return Endpoint { .. }, false;
}

// Verify the runtime before sending registry credentials or workspace files.
// Kiri's generic Version field reports API compatibility, not its release.
fn engine_version(ep: const Endpoint&) -> u8[>..], u8[>..] {
    var headers: u8[>..] = [];
    var body: u8[>..] = [];
    let code = api_request(ep, "GET", "/version", "", "", "", headers, body);
    if code != 200 {
        return str(""), str("cannot reach Kiri at ", ep.raw_uri[..], ". Start Kiri or set KIRI_SOCKET");
    }
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, body);
    if err.len == 0 && root >= 0 && p.vals[root].kind == val::KIND_OBJ {
        let version = val::obj_get_str(p, root, "KiriVersion");
        if version.len > 0 { return str(version), str(""); }
    }
    return str(""), str("expected a Kiri engine at ", ep.raw_uri[..], " (missing KiriVersion)");
}

fn connect(ep: const Endpoint&) -> i64 {
    if ep.is_pipe {
        return net::connect_pipe(ep.unix_path[..], 10000);
    }
    if ep.is_unix {
        return net::connect_unix(ep.unix_path[..]);
    }
    return net::connect_tcp(ep.tcp_host[..], ep.tcp_port, 10000);
}

fn api_request(ep: const Endpoint&, method: const u8[:], path: const u8[:],
               content_type: const u8[:], extra_headers: const u8[:], body: const u8[:],
               resp_headers: u8[>..]&, resp_body: u8[>..]&) -> i32 {
    let sock = connect(ep);
    if sock <= 0 { return -1; }
    defer net::close(sock);
    let host = if ep.is_unix || ep.is_pipe { "localhost" } else { ep.tcp_host[..] };
    return wire_http::request_on_sock(sock, method, path, host, content_type, extra_headers, body, resp_headers, resp_body);
}

fn extract_docker_err_msg(body: const u8[:]) -> u8[>..] {
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, body);
    if err.len == 0 && root >= 0 && p.vals[root].kind == val::KIND_OBJ {
        let msg = val::obj_get_str(p, root, "message");
        if msg.len > 0 { return str(msg); }
        let e = val::obj_get_str(p, root, "error");
        if e.len > 0 { return str(e); }
    }
    return str(trim(body));
}

fn ping(ep: const Endpoint&) -> bool {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", "/_ping", "", "", "", rh, rb);
    return code == 200;
}

fn info(ep: const Endpoint&, p: val::Pool&) -> i64 {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", "/info", "", "", "", rh, rb);
    if code != 200 { return -1; }
    let root, err = val::parse_json(p, rb);
    if err.len > 0 { return -1; }
    return root;
}

// Parse image reference into (fromImage, tag).
fn split_image_ref(image: const u8[:]) -> const u8[:], const u8[:] {
    // Digest form: repo@sha256:...
    if find(image, "@") >= 0 {
        return image, "";
    }
    let last_slash = rfind(image, "/");
    let last_colon = rfind(image, ":");
    if last_colon > last_slash {
        return image[..last_colon], image[last_colon + 1..];
    }
    return image, "latest";
}

// Normalize Docker platform arch strings (x86_64 -> amd64, aarch64 -> arm64).
fn norm_arch(a: const u8[:]) -> const u8[:] {
    if a == "x86_64" { return "amd64"; }
    if a == "aarch64" { return "arm64"; }
    return a;
}

// Check if image exists locally (and matches platform if requested).
fn image_exists(ep: const Endpoint&, image: const u8[:], platform: const u8[:]) -> bool {
    var enc: u8[>..] = [];
    wire_http::url_encode(image, enc);
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", str("/images/", enc, "/json"), "", "", "", rh, rb);
    if code != 200 { return false; }
    if platform.len == 0 { return true; }
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, rb);
    if err.len > 0 || root < 0 { return true; }
    let img_os = val::obj_get_str(p, root, "Os");
    let img_arch = norm_arch(val::obj_get_str(p, root, "Architecture"));
    // Parse platform "os/arch[/variant]"
    let s1 = find(platform, "/");
    if s1 < 0 { return val::eq_fold(img_arch, norm_arch(platform)); }
    let want_os = platform[..s1];
    let rest = platform[s1 + 1..];
    let s2 = find(rest, "/");
    let want_arch = norm_arch(if s2 < 0 { rest } else { rest[..s2] });
    if want_os.len > 0 && img_os.len > 0 && !val::eq_fold(img_os, want_os) { return false; }
    if want_arch.len > 0 && img_arch.len > 0 && !val::eq_fold(img_arch, want_arch) { return false; }
    return true;
}

// Encode explicit credentials or ~/.docker/config.json auth for `X-Registry-Auth` header.
fn make_auth_header(username: const u8[:], password: const u8[:], server: const u8[:]) -> u8[>..] {
    if username.len == 0 && password.len == 0 { return str(""); }
    var p = val::Pool { .. };
    let obj = val::new_obj(p);
    val::obj_set_str(p, obj, "username", username);
    val::obj_set_str(p, obj, "password", password);
    if server.len > 0 { val::obj_set_str(p, obj, "serveraddress", server); }
    var j: u8[>..] = [];
    val::to_json(p, obj, j, 0, false);
    var b64: u8[>..] = [];
    base64::encode(b64, j);
    return b64;
}

// Check NDJSON stream from Docker pull/build for errors; returns first error message or "".
fn check_ndjson_errors(body: const u8[:]) -> u8[>..] {
    var pos: i64 = 0;
    while pos < body.len {
        var nl = pos;
        while nl < body.len && body[nl] != '\n' { nl += 1; }
        let line = trim(body[pos..nl]);
        if line.len > 0 && line[0] == '{' {
            var p = val::Pool { .. };
            let obj, err = val::parse_json(p, line);
            if err.len == 0 && obj >= 0 && p.vals[obj].kind == val::KIND_OBJ {
                let e = val::obj_get_str(p, obj, "error");
                if e.len > 0 { return str(e); }
                let ed = val::obj_get(p, obj, "errorDetail");
                if ed >= 0 && p.vals[ed].kind == val::KIND_OBJ {
                    let m = val::obj_get_str(p, ed, "message");
                    if m.len > 0 { return str(m); }
                }
            }
        }
        pos = nl + 1;
    }
    return str("");
}

fn image_pull(ep: const Endpoint&, image: const u8[:], platform: const u8[:], auth_b64: const u8[:]) -> u8[>..] {
    let from_img, tag = split_image_ref(image);
    var path: u8[>..] = [];
    path.append("/images/create?fromImage=");
    wire_http::url_encode(from_img, path);
    if tag.len > 0 {
        path.append("&tag=");
        wire_http::url_encode(tag, path);
    }
    if platform.len > 0 {
        path.append("&platform=");
        wire_http::url_encode(platform, path);
    }
    var eff_auth = str(auth_b64);
    if eff_auth.len == 0 {
        let ac, ok = docker_auth::load_docker_auth_config(image);
        if ok {
            if ac.identity_token.len > 0 {
                var p = val::Pool { .. };
                let obj = val::new_obj(p);
                val::obj_set_str(p, obj, "identitytoken", ac.identity_token);
                if ac.server_address.len > 0 { val::obj_set_str(p, obj, "serveraddress", ac.server_address); }
                var j: u8[>..] = [];
                val::to_json(p, obj, j, 0, false);
                base64::encode(eff_auth, j);
            } else {
                eff_auth = make_auth_header(ac.username, ac.password, ac.server_address);
            }
        }
    }
    var extra: u8[>..] = [];
    if eff_auth.len > 0 {
        format(extra, "X-Registry-Auth: ", eff_auth, "\r\n");
    }
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "POST", path, "", extra, "", rh, rb);
    if code < 0 { return str("kiri pull failed: cannot connect to Kiri"); }
    if code >= 400 {
        return str("pull failure (", code, "): ", extract_docker_err_msg(rb));
    }
    let nderr = check_ndjson_errors(rb);
    if nderr.len > 0 { return str("pull failure: ", nderr); }
    return str("");
}

fn image_remove(ep: const Endpoint&, image: const u8[:], force: bool) -> bool {
    var enc: u8[>..] = [];
    wire_http::url_encode(image, enc);
    var path = str("/images/", enc, if force { "?force=1&noprune=0" } else { "" });
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "DELETE", path, "", "", "", rh, rb);
    return code == 200 || code == 404;
}

// Forge takes an absolute local directory. Stage the exact context returned
// by the job (which can include generated files), never a stale host checkout.
// Linked or special files stay in tar form for Kiri's /build endpoint.
fn stage_context(archive: const u8[:], dir: const u8[:]) -> bool {
    var p = val::Pool { .. };
    var entries: tar::TarEntry[>..] = [];
    if !tar::parse_entries(archive, p, entries) { return false; }
    for entry in entries {
        let name = val::sget(p, entry.name);
        if starts_with(name, "/") || find(name, "\\") >= 0 { return false; }
        let rel = val::path_clean(name);
        if rel == ".." || starts_with(rel, "../") { return false; }
        let path = val::path_join(dir, rel);
        if entry.typeflag == tar::TYPE_DIR {
            if !val::mkdir_all(path) { return false; }
        } else if entry.typeflag == tar::TYPE_REG {
            if stat_kind(path, false) != 0 || !val::mkdir_all(val::path_dir(path)) { return false; }
            if !write_file(path, archive[entry.data_off..entry.data_off + entry.data_len]) { return false; }
            if !chmod(path, entry.mode & 511) { return false; }
        } else { return false; }
    }
    return true;
}

fn forge_result(body: const u8[:]) -> bool, u8[>..] {
    var pos: i64 = 0;
    while pos < body.len {
        var end = pos;
        while end < body.len && body[end] != '\n' { end += 1; }
        let line = trim(body[pos..end]);
        pos = end + 1;
        if line.len == 0 { continue; }
        var p = val::Pool { .. };
        let obj, err = val::parse_json(p, line);
        if err.len > 0 { return true, str("invalid Kiri Forge response"); }
        let msg = val::obj_get_str(p, obj, "error");
        if msg.len > 0 { return true, str("Kiri Forge build failed: ", msg); }
        if val::obj_has(p, obj, "fallback") || val::obj_get_str(p, obj, "native") == "off" {
            return false, str("");
        }
        if val::obj_get_str(p, val::obj_get(p, obj, "aux"), "ID").len > 0 { return true, str(""); }
    }
    return true, str("Kiri Forge stopped before returning an image ID");
}

fn forge_build(ep: const Endpoint&, archive: const u8[:], tag: const u8[:],
               dockerfile: const u8[:], platform: const u8[:]) -> bool, u8[>..] {
    var tmp: u8[>..] = [];
    temp_dir(tmp);
    if !starts_with(tmp, "/") { return false, str(""); }
    let dir = val::path_join(tmp, str("kact-forge-", getpid(), "-", clock_ns()));
    if !make_dir(dir) { return false, str(""); }
    defer val::remove_all(dir);
    if !chmod(dir, 448) || !stage_context(archive, dir) { return false, str(""); }

    var p = val::Pool { .. };
    let req = val::new_obj(p);
    val::obj_set_str(p, req, "context", dir);
    val::obj_set_str(p, req, "dockerfile", dockerfile);
    if platform.len > 0 { val::obj_set_str(p, req, "platform", platform); }
    let tags = val::new_arr(p);
    val::arr_push(p, tags, val::new_str(p, tag));
    val::obj_set(p, req, "tags", tags);
    var body: u8[>..] = [];
    val::to_json(p, req, body);
    var headers: u8[>..] = [];
    var result: u8[>..] = [];
    let code = api_request(ep, "POST", "/kiri/build", "application/json", "", body, headers, result);
    if code == 404 { return false, str(""); }
    if code != 200 { return true, str("Kiri Forge request failed (", code, "): ", extract_docker_err_msg(result)); }
    return forge_result(result);
}

fn image_build(ep: const Endpoint&, tar_context: const u8[:], tag: const u8[:],
               dockerfile: const u8[:], platform: const u8[:], pull_parent: bool) -> u8[>..] {
    // Forge has no forced parent refresh. Preserve --pull via the tar API.
    if ep.is_unix && !pull_parent {
        let handled, err = forge_build(ep, tar_context, tag, dockerfile, platform);
        if handled { return err; }
    }
    var do_pull = pull_parent;
    for attempt in 2 {
        var path: u8[>..] = [];
        path.append("/build?rm=1&t=");
        wire_http::url_encode(tag, path);
        if dockerfile.len > 0 {
            path.append("&dockerfile=");
            wire_http::url_encode(dockerfile, path);
        }
        if platform.len > 0 {
            path.append("&platform=");
            wire_http::url_encode(platform, path);
        }
        if do_pull {
            path.append("&pull=1");
        }
        var rh: u8[>..] = [];
        var rb: u8[>..] = [];
        let code = api_request(ep, "POST", path, "application/x-tar", "", tar_context, rh, rb);
        if code < 0 { return str("kiri build failed: cannot connect to daemon"); }
        if code >= 400 { return str("kiri build failed (", code, "): ", extract_docker_err_msg(rb)); }
        let nderr = check_ndjson_errors(rb);
        if nderr.len == 0 { return str(""); }
        if attempt == 0 && !do_pull && find(nderr, "content digest") >= 0 && find(nderr, "not found") >= 0 {
            let _ = image_remove(ep, tag, true);
            do_pull = true;
            continue;
        }
        return str("kiri build failed: ", nderr);
    }
    return str("");
}

// ---- Networks & Volumes ----

fn network_ensure(ep: const Endpoint&, name: const u8[:]) -> u8[>..] {
    if name.len == 0 || name == "host" || name == "bridge" || name == "none" || starts_with(name, "container:") {
        return str("");
    }
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    var enc: u8[>..] = [];
    wire_http::url_encode(name, enc);
    let code = api_request(ep, "GET", str("/networks/", enc), "", "", "", rh, rb);
    if code == 200 { return str(""); }

    var p = val::Pool { .. };
    let body_obj = val::new_obj(p);
    val::obj_set_str(p, body_obj, "Name", name);
    val::obj_set_str(p, body_obj, "Driver", "bridge");
    var body_j: u8[>..] = [];
    val::to_json(p, body_obj, body_j, 0, false);

    rh.clear(); rb.clear();
    let c2 = api_request(ep, "POST", "/networks/create", "application/json", "", body_j, rh, rb);
    if c2 == 201 || c2 == 200 || c2 == 409 { return str(""); }
    return str("Kiri network create failed (", c2, "): ", extract_docker_err_msg(rb));
}

fn network_remove_if_empty(ep: const Endpoint&, name: const u8[:]) {
    if name.len == 0 || name == "host" || name == "bridge" || name == "none" || starts_with(name, "container:") {
        return;
    }
    var enc: u8[>..] = [];
    wire_http::url_encode(name, enc);
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", str("/networks/", enc), "", "", "", rh, rb);
    if code != 200 { return; }
    var p = val::Pool { .. };
    let net_obj, err = val::parse_json(p, rb);
    if err.len > 0 || net_obj < 0 { return; }
    let containers = val::obj_get(p, net_obj, "Containers");
    if containers >= 0 && p.vals[containers].kind == val::KIND_OBJ && p.vals[containers].count > 0 {
        return;
    }
    rh.clear(); rb.clear();
    let _ = api_request(ep, "DELETE", str("/networks/", enc), "", "", "", rh, rb);
}

fn volume_create(ep: const Endpoint&, name: const u8[:]) -> u8[>..] {
    var p = val::Pool { .. };
    let obj = val::new_obj(p);
    val::obj_set_str(p, obj, "Name", name);
    var body_j: u8[>..] = [];
    val::to_json(p, obj, body_j, 0, false);
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "POST", "/volumes/create", "application/json", "", body_j, rh, rb);
    if code == 201 || code == 200 { return str(""); }
    return str("Kiri volume create failed (", code, "): ", extract_docker_err_msg(rb));
}

fn volume_remove(ep: const Endpoint&, name: const u8[:]) {
    var enc: u8[>..] = [];
    wire_http::url_encode(name, enc);
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let _ = api_request(ep, "DELETE", str("/volumes/", enc, "?force=1"), "", "", "", rh, rb);
}

// ---- Containers ----

fn container_find_by_name(ep: const Endpoint&, name: const u8[:]) -> u8[>..] {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", "/containers/json?all=1", "", "", "", rh, rb);
    if code != 200 { return str(""); }
    var p = val::Pool { .. };
    let arr, err = val::parse_json(p, rb);
    if err.len > 0 || arr < 0 || p.vals[arr].kind != val::KIND_ARR { return str(""); }
    let want = str("/", name);
    var cur = p.vals[arr].first;
    while cur >= 0 {
        let cobj = p.entries[cur].val;
        let names = val::obj_get(p, cobj, "Names");
        if names >= 0 && p.vals[names].kind == val::KIND_ARR {
            var nc = p.vals[names].first;
            while nc >= 0 {
                let ns = val::as_str(p, p.entries[nc].val);
                if ns == want || ns == name {
                    return str(val::obj_get_str(p, cobj, "Id"));
                }
                nc = p.entries[nc].next;
            }
        }
        cur = p.entries[cur].next;
    }
    return str("");
}

fn container_create(ep: const Endpoint&, name: const u8[:], cfg_json: const u8[:], platform: const u8[:]) -> u8[>..], u8[>..] {
    var path: u8[>..] = [];
    path.append("/containers/create");
    var has_q = false;
    if name.len > 0 {
        path.append("?name=");
        wire_http::url_encode(name, path);
        has_q = true;
    }
    if platform.len > 0 {
        path.append(if has_q { "&platform=" } else { "?platform=" });
        wire_http::url_encode(platform, path);
    }
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "POST", path, "application/json", "", cfg_json, rh, rb);
    if code < 0 { return str(""), str("Kiri container create failed: cannot connect"); }
    if code >= 400 { return str(""), str("Kiri container create failed (", code, "): ", extract_docker_err_msg(rb)); }
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, rb);
    if err.len > 0 || root < 0 { return str(""), str("invalid container create response"); }
    return str(val::obj_get_str(p, root, "Id")), str("");
}

fn container_start(ep: const Endpoint&, cid: const u8[:]) -> u8[>..] {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "POST", str("/containers/", cid, "/start"), "", "", "", rh, rb);
    if code == 204 || code == 304 || code == 200 { return str(""); }
    return str("Kiri container start failed (", code, "): ", extract_docker_err_msg(rb));
}

fn container_inspect(ep: const Endpoint&, cid: const u8[:], p: val::Pool&) -> i64, u8[>..] {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", str("/containers/", cid, "/json"), "", "", "", rh, rb);
    if code != 200 { return -1, str("Kiri inspect failed (", code, "): ", extract_docker_err_msg(rb)); }
    let root, err = val::parse_json(p, rb);
    if err.len > 0 { return -1, err; }
    return root, str("");
}

fn container_wait(ep: const Endpoint&, cid: const u8[:]) -> i64, u8[>..] {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "POST", str("/containers/", cid, "/wait"), "", "", "", rh, rb);
    if code != 200 { return -1, str("Kiri wait failed (", code, "): ", extract_docker_err_msg(rb)); }
    var p = val::Pool { .. };
    let root, err = val::parse_json(p, rb);
    if err.len > 0 || root < 0 { return -1, str("invalid wait json"); }
    return val::obj_get_int(p, root, "StatusCode", -1), str("");
}

fn container_logs(ep: const Endpoint&, cid: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) -> u8[>..] {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "GET", str("/containers/", cid, "/logs?stdout=1&stderr=1"), "", "", "", rh, rb);
    if code != 200 { return str("Kiri logs failed (", code, "): ", extract_docker_err_msg(rb)); }
    wire_http::demux_docker_stream(rb, stdout_out, stderr_out);
    return str("");
}

fn container_stop(ep: const Endpoint&, cid: const u8[:], timeout_sec: i32 = 2) {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let _ = api_request(ep, "POST", str("/containers/", cid, "/stop?t=", timeout_sec), "", "", "", rh, rb);
}

fn container_remove(ep: const Endpoint&, cid: const u8[:], force: bool = true, remove_vols: bool = false) {
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let q = str("/containers/", cid, "?force=", if force { "1" } else { "0" }, "&v=", if remove_vols { "1" } else { "0" });
    let _ = api_request(ep, "DELETE", q, "", "", "", rh, rb);
}

fn container_put_archive(ep: const Endpoint&, cid: const u8[:], dest_path: const u8[:], tar_bytes: const u8[:]) -> u8[>..] {
    var path: u8[>..] = [];
    format(path, "/containers/", cid, "/archive?path=");
    wire_http::url_encode(dest_path, path);
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let code = api_request(ep, "PUT", path, "application/x-tar", "", tar_bytes, rh, rb);
    if code == 200 { return str(""); }
    return str("Kiri put archive failed (", code, "): ", extract_docker_err_msg(rb));
}

fn container_get_archive(ep: const Endpoint&, cid: const u8[:], src_path: const u8[:], tar_out: u8[>..]&) -> u8[>..] {
    var path: u8[>..] = [];
    format(path, "/containers/", cid, "/archive?path=");
    wire_http::url_encode(src_path, path);
    var rh: u8[>..] = [];
    let code = api_request(ep, "GET", path, "", "", "", rh, tar_out);
    if code == 200 { return str(""); }
    return str("Kiri get archive failed (", code, ")");
}

// Create a Docker exec instance and open a live streaming connection to `/exec/<id>/start`.
// Returns (exec_id, sock_handle, err_msg). Caller drains `stream` with `wire_http::read_docker_stream`,
// closes `sock`, and calls `exec_inspect_exit_code`.
fn exec_open_stream(ep: const Endpoint&, cid: const u8[:], cmd_arr_val: i64, env_arr_val: i64, p: val::Pool&,
                    workdir: const u8[:], user: const u8[:], stream: wire_http::DockerStream&) -> u8[>..], i64, u8[>..] {
    let req_obj = val::new_obj(p);
    val::obj_set_bool(p, req_obj, "AttachStdin", false);
    val::obj_set_bool(p, req_obj, "AttachStdout", true);
    val::obj_set_bool(p, req_obj, "AttachStderr", true);
    val::obj_set_bool(p, req_obj, "Tty", false);
    val::obj_set(p, req_obj, "Cmd", cmd_arr_val);
    if env_arr_val >= 0 { val::obj_set(p, req_obj, "Env", env_arr_val); }
    if workdir.len > 0 { val::obj_set_str(p, req_obj, "WorkingDir", workdir); }
    if user.len > 0 { val::obj_set_str(p, req_obj, "User", user); }

    var req_j: u8[>..] = [];
    val::to_json(p, req_obj, req_j, 0, false);

    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let c1 = api_request(ep, "POST", str("/containers/", cid, "/exec"), "application/json", "", req_j, rh, rb);
    if c1 != 201 && c1 != 200 {
        return str(""), -1, str("Kiri exec create failed (", c1, "): ", extract_docker_err_msg(rb));
    }
    let resp_obj, jerr = val::parse_json(p, rb);
    if jerr.len > 0 || resp_obj < 0 { return str(""), -1, str("invalid exec create response"); }
    let eid = str(val::obj_get_str(p, resp_obj, "Id"));
    if eid.len == 0 { return str(""), -1, str("empty exec id"); }

    let sock = connect(ep);
    if sock <= 0 { return eid, -1, str("Kiri exec start failed: cannot connect"); }
    let host = if ep.is_unix || ep.is_pipe { "localhost" } else { ep.tcp_host[..] };
    let target = str("/v1.44/exec/", eid, "/start");
    let c2 = wire_http::open_docker_stream(sock, "POST", target, host, "application/json", "",
                                      "{\"Detach\":false,\"Tty\":false}", stream);
    if c2 != 200 && c2 != 101 {
        net::close(sock);
        return eid, -1, str("Kiri exec start failed (", c2, ")");
    }
    return eid, sock, str("");
}

fn exec_inspect_exit_code(ep: const Endpoint&, eid: const u8[:], p: val::Pool&) -> i64, u8[>..] {
    var rh3: u8[>..] = [];
    var rb3: u8[>..] = [];
    let c3 = api_request(ep, "GET", str("/exec/", eid, "/json"), "", "", "", rh3, rb3);
    if c3 != 200 {
        return -1, str("Kiri exec inspect failed (", c3, ")");
    }
    let insp, ierr = val::parse_json(p, rb3);
    if ierr.len > 0 || insp < 0 { return -1, str("invalid exec inspect response"); }
    return val::obj_get_int(p, insp, "ExitCode", -1), str("");
}

// Terminate a still-running exec process (and its descendants inside `cid`) on timeout or cancellation.
fn exec_kill_process(ep: const Endpoint&, cid: const u8[:], eid: const u8[:]) {
    if cid.len == 0 || eid.len == 0 { return; }
    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let c = api_request(ep, "GET", str("/exec/", eid, "/json"), "", "", "", rh, rb);
    if c != 200 { return; }
    var p = val::Pool { .. };
    let insp, ierr = val::parse_json(p, rb);
    if ierr.len > 0 || insp < 0 { return; }
    let running = val::obj_get_bool(p, insp, "Running", false);
    let pid = val::obj_get_int(p, insp, "Pid", 0);
    if !running || pid <= 1 { return; }
    let kcmd = val::new_arr(p);
    val::arr_push(p, kcmd, val::new_str(p, "sh"));
    val::arr_push(p, kcmd, val::new_str(p, "-c"));
    let script = str("kill -TERM -", pid, " ", pid, " 2>/dev/null; for p in $(awk '/PPid:\\s*", pid, "$/{print FILENAME}' /proc/[0-9]*/status 2>/dev/null | cut -d/ -f3); do kill -KILL $p 2>/dev/null; done; sleep 0.1; kill -KILL -", pid, " ", pid, " 2>/dev/null || true");
    val::arr_push(p, kcmd, val::new_str(p, script));
    var so: u8[>..] = [];
    var se: u8[>..] = [];
    let _, _ = exec_run(ep, cid, kcmd, -1, p, "", "0", so, se);
}

// Open a live `follow=1` container logs stream.
fn container_open_logs_stream(ep: const Endpoint&, cid: const u8[:], stream: wire_http::DockerStream&) -> i64, u8[>..] {
    let sock = connect(ep);
    if sock <= 0 { return -1, str("Kiri logs stream failed: cannot connect"); }
    let host = if ep.is_unix || ep.is_pipe { "localhost" } else { ep.tcp_host[..] };
    let target = str("/v1.44/containers/", cid, "/logs?follow=1&stdout=1&stderr=1");
    let code = wire_http::open_docker_stream(sock, "GET", target, host, "", "", "", stream);
    if code != 200 && code != 101 {
        net::close(sock);
        return -1, str("Kiri logs stream failed (", code, ")");
    }
    return sock, str("");
}

// Run a command inside a running container via Docker Exec API (buffered convenience wrapper).
// Returns (exit_code, error_string).
fn exec_run(ep: const Endpoint&, cid: const u8[:], cmd_arr_val: i64, env_arr_val: i64, p: val::Pool&,
            workdir: const u8[:], user: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) -> i64, u8[>..] {
    let req_obj = val::new_obj(p);
    val::obj_set_bool(p, req_obj, "AttachStdin", false);
    val::obj_set_bool(p, req_obj, "AttachStdout", true);
    val::obj_set_bool(p, req_obj, "AttachStderr", true);
    val::obj_set_bool(p, req_obj, "Tty", false);
    val::obj_set(p, req_obj, "Cmd", cmd_arr_val);
    if env_arr_val >= 0 { val::obj_set(p, req_obj, "Env", env_arr_val); }
    if workdir.len > 0 { val::obj_set_str(p, req_obj, "WorkingDir", workdir); }
    if user.len > 0 { val::obj_set_str(p, req_obj, "User", user); }

    var req_j: u8[>..] = [];
    val::to_json(p, req_obj, req_j, 0, false);

    var rh: u8[>..] = [];
    var rb: u8[>..] = [];
    let c1 = api_request(ep, "POST", str("/containers/", cid, "/exec"), "application/json", "", req_j, rh, rb);
    if c1 != 201 && c1 != 200 {
        return -1, str("Kiri exec create failed (", c1, "): ", extract_docker_err_msg(rb));
    }
    let resp_obj, jerr = val::parse_json(p, rb);
    if jerr.len > 0 || resp_obj < 0 { return -1, str("invalid exec create response"); }
    let eid = str(val::obj_get_str(p, resp_obj, "Id"));
    if eid.len == 0 { return -1, str("empty exec id"); }

    // Start exec (non-detached, non-TTY -> multiplexed raw stream)
    var rh2: u8[>..] = [];
    var rb2: u8[>..] = [];
    let c2 = api_request(ep, "POST", str("/exec/", eid, "/start"), "application/json", "",
                         "{\"Detach\":false,\"Tty\":false}", rh2, rb2);
    if c2 != 200 && c2 != 101 {
        return -1, str("Kiri exec start failed (", c2, "): ", extract_docker_err_msg(rb2));
    }
    wire_http::demux_docker_stream(rb2, stdout_out, stderr_out);

    // Inspect exec for exit code
    var rh3: u8[>..] = [];
    var rb3: u8[>..] = [];
    let c3 = api_request(ep, "GET", str("/exec/", eid, "/json"), "", "", "", rh3, rb3);
    if c3 != 200 {
        return -1, str("Kiri exec inspect failed (", c3, ")");
    }
    let insp, ierr = val::parse_json(p, rb3);
    if ierr.len > 0 || insp < 0 { return -1, str("invalid exec inspect response"); }
    let ec = val::obj_get_int(p, insp, "ExitCode", -1);
    return ec, str("");
}

// Convenience: write a single text/binary file into a container path using tar + PUT archive.
fn copy_file_to_container(ep: const Endpoint&, cid: const u8[:], dir_in_container: const u8[:],
                          rel_name: const u8[:], mode: i32, content: const u8[:]) -> u8[>..] {
    var archive: u8[>..] = [];
    tar::append_file_bytes(archive, rel_name, mode, content);
    tar::finish(archive);
    return container_put_archive(ep, cid, dir_in_container, archive);
}

// Convenience: read a single file from a container via GET archive + tar parse.
fn read_file_from_container(ep: const Endpoint&, cid: const u8[:], path_in_container: const u8[:], out: u8[>..]&) -> bool {
    var archive: u8[>..] = [];
    let err = container_get_archive(ep, cid, path_in_container, archive);
    if err.len > 0 { return false; }
    var tp = val::Pool { .. };
    var entries: tar::TarEntry[>..] = [];
    if !tar::parse_entries(archive, tp, entries) { return false; }
    for e in entries {
        if e.typeflag == tar::TYPE_REG {
            out.append(archive[e.data_off..e.data_off + e.data_len]);
            return true;
        }
    }
    return false;
}

// Parse shell-quoted container options (e.g. `--env FOO=1 --volume /a:/b --user 1000 --health-cmd "mysqladmin ping" ...`)
// into a flat list of argument tokens stored in a ValPool array.
fn split_shell_words(p: val::Pool&, s: const u8[:]) -> i64 {
    let arr = val::new_arr(p);
    var i: i64 = 0;
    while i < s.len {
        while i < s.len && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r') { i += 1; }
        if i >= s.len { break; }
        var tok: u8[>..] = [];
        var in_sq = false;
        var in_dq = false;
        while i < s.len {
            let c = s[i];
            if in_sq {
                if c == '\'' { in_sq = false; }
                else { tok.push(c); }
                i += 1;
            } else if in_dq {
                if c == '"' { in_dq = false; i += 1; }
                else if c == '\\' && i + 1 < s.len {
                    let nx = s[i + 1];
                    if nx == '"' || nx == '\\' || nx == '$' || nx == '`' { tok.push(nx); i += 2; }
                    else { tok.push(c); i += 1; }
                } else { tok.push(c); i += 1; }
            } else {
                if c == ' ' || c == '\t' || c == '\n' || c == '\r' { break; }
                if c == '\'' { in_sq = true; i += 1; }
                else if c == '"' { in_dq = true; i += 1; }
                else if c == '\\' && i + 1 < s.len { tok.push(s[i + 1]); i += 2; }
                else { tok.push(c); i += 1; }
            }
        }
        val::arr_push(p, arr, val::new_str(p, tok));
    }
    return arr;
}

// Parse Go duration strings like "10s", "500ms", "1m30s" into nanoseconds (for Docker Healthcheck).
fn parse_duration_ns(s: const u8[:]) -> i64 {
    var total: i64 = 0;
    var i: i64 = 0;
    while i < s.len {
        let ns = i;
        while i < s.len && s[i] >= '0' && s[i] <= '9' { i += 1; }
        if i == ns { break; }
        let num, ok = parse_int(s[ns..i], 10);
        if !ok { break; }
        let us = i;
        while i < s.len && !(s[i] >= '0' && s[i] <= '9') { i += 1; }
        let unit = s[us..i];
        if unit == "ns" { total += num; }
        else if unit == "us" || unit == "µs" { total += num * 1000; }
        else if unit == "ms" { total += num * 1000000; }
        else if unit == "s" || unit.len == 0 { total += num * 1000000000; }
        else if unit == "m" { total += num * 60000000000; }
        else if unit == "h" { total += num * 3600000000000; }
    }
    return total;
}

// Parse Docker byte-size strings like "512m", "2g", "64mb", "1.5G", "1024" into bytes.
fn parse_byte_size(s: const u8[:]) -> i64, bool {
    let t = trim(s);
    if t.len == 0 { return 0, false; }
    var i: i64 = 0;
    if t[0] == '-' { i = 1; }
    var saw_dot = false;
    while i < t.len && ((t[i] >= '0' && t[i] <= '9') || (t[i] == '.' && !saw_dot)) {
        if t[i] == '.' { saw_dot = true; }
        i += 1;
    }
    if i == 0 || (i == 1 && t[0] == '-') { return 0, false; }
    let num_s = t[..i];
    var unit: u8[>..] = [];
    val::lower_into(trim(t[i..]), unit);
    var mult: f64 = 1.0;
    if unit.len == 0 || unit == "b" { mult = 1.0; }
    else if unit == "k" || unit == "kb" || unit == "kib" { mult = 1024.0; }
    else if unit == "m" || unit == "mb" || unit == "mib" { mult = 1048576.0; }
    else if unit == "g" || unit == "gb" || unit == "gib" { mult = 1073741824.0; }
    else if unit == "t" || unit == "tb" || unit == "tib" { mult = 1099511627776.0; }
    else { return 0, false; }
    if !saw_dot && mult == 1.0 {
        let iv, ok = parse_int(num_s, 10);
        return iv, ok;
    }
    let fv, ok = parse_flt(num_s);
    if !ok { return 0, false; }
    return (fv * mult) as! i64, true;
}

fn ensure_obj_field(p: val::Pool&, parent: i64, key: const u8[:]) -> i64 {
    var v = val::obj_get(p, parent, key);
    if v < 0 || p.vals[v].kind != val::KIND_OBJ {
        v = val::new_obj(p);
        val::obj_set(p, parent, key, v);
    }
    return v;
}

fn ensure_arr_field(p: val::Pool&, parent: i64, key: const u8[:]) -> i64 {
    var v = val::obj_get(p, parent, key);
    if v < 0 || p.vals[v].kind != val::KIND_ARR {
        v = val::new_arr(p);
        val::obj_set(p, parent, key, v);
    }
    return v;
}

// Parse `--mount type=bind,source=/a,target=/b,readonly` into a Docker Mount object.
fn parse_mount_opt(p: val::Pool&, spec: const u8[:]) -> i64 {
    let mobj = val::new_obj(p);
    val::obj_set_str(p, mobj, "Type", "volume");
    var pos: i64 = 0;
    while pos <= spec.len {
        var cm = pos;
        while cm < spec.len && spec[cm] != ',' { cm += 1; }
        let part = trim(spec[pos..cm]);
        if part.len > 0 {
            let eq = find(part, "=");
            var lk: u8[>..] = [];
            let pv = if eq > 0 { trim(part[eq + 1..]) } else { part[..0] };
            if eq > 0 {
                val::lower_into(trim(part[..eq]), lk);
            } else {
                val::lower_into(part, lk);
            }
            if lk == "type" { val::obj_set_str(p, mobj, "Type", pv); }
            else if lk == "source" || lk == "src" { val::obj_set_str(p, mobj, "Source", pv); }
            else if lk == "target" || lk == "dst" || lk == "destination" { val::obj_set_str(p, mobj, "Target", pv); }
            else if lk == "readonly" || lk == "ro" {
                let is_ro = pv.len == 0 || pv == "1" || val::eq_fold(pv, "true");
                val::obj_set_bool(p, mobj, "ReadOnly", is_ro);
            } else if lk == "consistency" { val::obj_set_str(p, mobj, "Consistency", pv); }
            else if lk == "bind-propagation" {
                let bo = ensure_obj_field(p, mobj, "BindOptions");
                val::obj_set_str(p, bo, "Propagation", pv);
            } else if lk == "tmpfs-size" {
                let sz, ok = parse_byte_size(pv);
                if ok {
                    let to = ensure_obj_field(p, mobj, "TmpfsOptions");
                    val::obj_set_int(p, to, "SizeBytes", sz);
                }
            } else if lk == "tmpfs-mode" {
                let md, ok = parse_int(pv, 8);
                if ok {
                    let to = ensure_obj_field(p, mobj, "TmpfsOptions");
                    val::obj_set_int(p, to, "Mode", md);
                }
            }
        }
        pos = cm + 1;
    }
    return mobj;
}

// Apply Docker CLI `--options` flags directly onto a container create JSON object (`cfg_obj`)
// and its nested `HostConfig` object (`hc_obj`).
fn apply_container_options(p: val::Pool&, cfg_obj: i64, hc_obj: i64, env_arr: i64, binds_arr: i64, opts: const u8[:], mounts_arr: i64 = -1) {
    if opts.len == 0 { return; }
    let toks = split_shell_words(p, opts);
    let n = val::arr_len(p, toks);
    var i: i64 = 0;
    while i < n {
        let raw = str(val::as_str(p, val::arr_get(p, toks, i)));
        var flag = str(raw);
        var val_s: u8[>..] = [];
        var has_eq = false;
        let eq = find(raw, "=");
        if starts_with(raw, "-") && eq > 0 {
            flag = str(raw[..eq]);
            val_s = str(raw[eq + 1..]);
            has_eq = true;
        }
        i += 1;

        if flag == "--privileged" {
            val::obj_set_bool(p, hc_obj, "Privileged", if has_eq { val_s != "false" } else { true });
            continue;
        }
        if flag == "--init" {
            val::obj_set_bool(p, hc_obj, "Init", if has_eq { val_s != "false" } else { true });
            continue;
        }
        if flag == "--read-only" {
            val::obj_set_bool(p, hc_obj, "ReadonlyRootfs", if has_eq { val_s != "false" } else { true });
            continue;
        }
        if flag == "--oom-kill-disable" {
            val::obj_set_bool(p, hc_obj, "OomKillDisable", if has_eq { val_s != "false" } else { true });
            continue;
        }
        if flag == "--no-healthcheck" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            let tarr = val::new_arr(p);
            val::arr_push(p, tarr, val::new_str(p, "NONE"));
            val::obj_set(p, hcheck, "Test", tarr);
            continue;
        }

        // Options taking a value argument
        if !has_eq && i < n {
            val_s = str(val::as_str(p, val::arr_get(p, toks, i)));
            i += 1;
        }
        if flag == "-e" || flag == "--env" {
            val::arr_push(p, env_arr, val::new_str(p, val_s));
        } else if flag == "--env-file" {
            var ef: u8[>..] = [];
            if read_file(val_s, ef) {
                var pos: i64 = 0;
                while pos < ef.len {
                    var nl = pos;
                    while nl < ef.len && ef[nl] != '\n' { nl += 1; }
                    let line = trim(ef[pos..nl]);
                    if line.len > 0 && line[0] != '#' {
                        val::arr_push(p, env_arr, val::new_str(p, line));
                    }
                    pos = nl + 1;
                }
            }
        } else if flag == "-v" || flag == "--volume" {
            val::arr_push(p, binds_arr, val::new_str(p, val_s));
        } else if flag == "--mount" {
            let mobj = parse_mount_opt(p, val_s);
            if mounts_arr >= 0 {
                val::arr_push(p, mounts_arr, mobj);
            } else {
                let ma = ensure_arr_field(p, hc_obj, "Mounts");
                val::arr_push(p, ma, mobj);
            }
        } else if flag == "--volumes-from" {
            let vf = ensure_arr_field(p, hc_obj, "VolumesFrom");
            val::arr_push(p, vf, val::new_str(p, val_s));
        } else if flag == "--tmpfs" {
            let tm = ensure_obj_field(p, hc_obj, "Tmpfs");
            let col = find(val_s, ":");
            if col > 0 {
                val::obj_set_str(p, tm, val_s[..col], val_s[col + 1..]);
            } else if val_s.len > 0 {
                val::obj_set_str(p, tm, val_s, "");
            }
        } else if flag == "-u" || flag == "--user" {
            val::obj_set_str(p, cfg_obj, "User", val_s);
        } else if flag == "-w" || flag == "--workdir" {
            val::obj_set_str(p, cfg_obj, "WorkingDir", val_s);
        } else if flag == "-h" || flag == "--hostname" {
            val::obj_set_str(p, cfg_obj, "Hostname", val_s);
        } else if flag == "--domainname" {
            val::obj_set_str(p, cfg_obj, "Domainname", val_s);
        } else if flag == "--network" || flag == "--net" {
            val::obj_set_str(p, hc_obj, "NetworkMode", val_s);
        } else if flag == "--userns" {
            val::obj_set_str(p, hc_obj, "UsernsMode", val_s);
        } else if flag == "--pid" {
            val::obj_set_str(p, hc_obj, "PidMode", val_s);
        } else if flag == "--ipc" {
            val::obj_set_str(p, hc_obj, "IpcMode", val_s);
        } else if flag == "--uts" {
            val::obj_set_str(p, hc_obj, "UTSMode", val_s);
        } else if flag == "--cgroupns" {
            val::obj_set_str(p, hc_obj, "CgroupnsMode", val_s);
        } else if flag == "--cgroup-parent" {
            val::obj_set_str(p, hc_obj, "CgroupParent", val_s);
        } else if flag == "--runtime" {
            val::obj_set_str(p, hc_obj, "Runtime", val_s);
        } else if flag == "--isolation" {
            val::obj_set_str(p, hc_obj, "Isolation", val_s);
        } else if flag == "--stop-signal" {
            val::obj_set_str(p, cfg_obj, "StopSignal", val_s);
        } else if flag == "--stop-timeout" {
            let st, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, cfg_obj, "StopTimeout", st); }
        } else if flag == "--add-host" {
            let eh = ensure_arr_field(p, hc_obj, "ExtraHosts");
            val::arr_push(p, eh, val::new_str(p, val_s));
        } else if flag == "--cap-add" {
            let ca = ensure_arr_field(p, hc_obj, "CapAdd");
            val::arr_push(p, ca, val::new_str(p, val_s));
        } else if flag == "--cap-drop" {
            let cd = ensure_arr_field(p, hc_obj, "CapDrop");
            val::arr_push(p, cd, val::new_str(p, val_s));
        } else if flag == "--security-opt" {
            let so = ensure_arr_field(p, hc_obj, "SecurityOpt");
            val::arr_push(p, so, val::new_str(p, val_s));
        } else if flag == "--group-add" {
            let ga = ensure_arr_field(p, hc_obj, "GroupAdd");
            val::arr_push(p, ga, val::new_str(p, val_s));
        } else if flag == "--dns" {
            let da = ensure_arr_field(p, hc_obj, "Dns");
            val::arr_push(p, da, val::new_str(p, val_s));
        } else if flag == "--dns-search" {
            let ds = ensure_arr_field(p, hc_obj, "DnsSearch");
            val::arr_push(p, ds, val::new_str(p, val_s));
        } else if flag == "--dns-opt" || flag == "--dns-option" {
            let dopt = ensure_arr_field(p, hc_obj, "DnsOptions");
            val::arr_push(p, dopt, val::new_str(p, val_s));
        } else if flag == "-l" || flag == "--label" {
            let lobj = ensure_obj_field(p, cfg_obj, "Labels");
            let leq = find(val_s, "=");
            if leq > 0 { val::obj_set_str(p, lobj, val_s[..leq], val_s[leq + 1..]); }
            else if val_s.len > 0 { val::obj_set_str(p, lobj, val_s, ""); }
        } else if flag == "--label-file" {
            let lobj = ensure_obj_field(p, cfg_obj, "Labels");
            var lf: u8[>..] = [];
            if read_file(val_s, lf) {
                var pos: i64 = 0;
                while pos < lf.len {
                    var nl = pos;
                    while nl < lf.len && lf[nl] != '\n' { nl += 1; }
                    let line = trim(lf[pos..nl]);
                    if line.len > 0 && line[0] != '#' {
                        let leq = find(line, "=");
                        if leq > 0 { val::obj_set_str(p, lobj, line[..leq], line[leq + 1..]); }
                        else { val::obj_set_str(p, lobj, line, ""); }
                    }
                    pos = nl + 1;
                }
            }
        } else if flag == "--health-cmd" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            let tarr = val::new_arr(p);
            val::arr_push(p, tarr, val::new_str(p, "CMD-SHELL"));
            val::arr_push(p, tarr, val::new_str(p, val_s));
            val::obj_set(p, hcheck, "Test", tarr);
        } else if flag == "--health-interval" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            val::obj_set_int(p, hcheck, "Interval", parse_duration_ns(val_s));
        } else if flag == "--health-timeout" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            val::obj_set_int(p, hcheck, "Timeout", parse_duration_ns(val_s));
        } else if flag == "--health-start-period" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            val::obj_set_int(p, hcheck, "StartPeriod", parse_duration_ns(val_s));
        } else if flag == "--health-retries" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            let r, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, hcheck, "Retries", r); }
        } else if flag == "--entrypoint" {
            let epa = val::new_arr(p);
            val::arr_push(p, epa, val::new_str(p, val_s));
            val::obj_set(p, cfg_obj, "Entrypoint", epa);
        } else if flag == "--shm-size" {
            let sz, ok = parse_byte_size(val_s);
            if ok { val::obj_set_int(p, hc_obj, "ShmSize", sz); }
        } else if flag == "--memory" || flag == "-m" {
            let sz, ok = parse_byte_size(val_s);
            if ok { val::obj_set_int(p, hc_obj, "Memory", sz); }
        } else if flag == "--memory-swap" {
            if val_s == "-1" {
                val::obj_set_int(p, hc_obj, "MemorySwap", -1);
            } else {
                let sz, ok = parse_byte_size(val_s);
                if ok { val::obj_set_int(p, hc_obj, "MemorySwap", sz); }
            }
        } else if flag == "--memory-reservation" {
            let sz, ok = parse_byte_size(val_s);
            if ok { val::obj_set_int(p, hc_obj, "MemoryReservation", sz); }
        } else if flag == "--cpus" {
            let cf, ok = parse_flt(val_s);
            if ok && cf > 0.0 {
                val::obj_set_int(p, hc_obj, "NanoCpus", (cf * 1000000000.0) as! i64);
            }
        } else if flag == "-c" || flag == "--cpu-shares" {
            let cs, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, hc_obj, "CpuShares", cs); }
        } else if flag == "--cpuset-cpus" {
            val::obj_set_str(p, hc_obj, "CpusetCpus", val_s);
        } else if flag == "--cpuset-mems" {
            val::obj_set_str(p, hc_obj, "CpusetMems", val_s);
        } else if flag == "--pids-limit" {
            let pl, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, hc_obj, "PidsLimit", pl); }
        } else if flag == "--oom-score-adj" {
            let oa, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, hc_obj, "OomScoreAdj", oa); }
        } else if flag == "--ulimit" {
            // Format: <type>=<soft limit>[:<hard limit>]
            let ueq = find(val_s, "=");
            if ueq > 0 {
                let uname = val_s[..ueq];
                let urest = val_s[ueq + 1..];
                let col = find(urest, ":");
                let soft_s = if col > 0 { urest[..col] } else { urest };
                let hard_s = if col > 0 { urest[col + 1..] } else { soft_s };
                let sv, ok1 = parse_int(soft_s, 10);
                let hv, ok2 = parse_int(hard_s, 10);
                if ok1 && ok2 {
                    let ul = ensure_arr_field(p, hc_obj, "Ulimits");
                    let uo = val::new_obj(p);
                    val::obj_set_str(p, uo, "Name", uname);
                    val::obj_set_int(p, uo, "Soft", sv);
                    val::obj_set_int(p, uo, "Hard", hv);
                    val::arr_push(p, ul, uo);
                }
            }
        } else if flag == "--device" {
            // Format: <host-dev>[:<container-dev>[:<perms>]]
            let devs = ensure_arr_field(p, hc_obj, "Devices");
            let d1 = find(val_s, ":");
            var host_d = str(val_s);
            var cont_d = str(val_s);
            var perms = str("rwm");
            if d1 > 0 {
                host_d = str(val_s[..d1]);
                let rem = val_s[d1 + 1..];
                let d2 = find(rem, ":");
                if d2 > 0 {
                    cont_d = str(rem[..d2]);
                    perms = str(rem[d2 + 1..]);
                } else if rem.len > 0 {
                    cont_d = str(rem);
                }
            }
            let dev_o = val::new_obj(p);
            val::obj_set_str(p, dev_o, "PathOnHost", host_d);
            val::obj_set_str(p, dev_o, "PathInContainer", cont_d);
            val::obj_set_str(p, dev_o, "CgroupPermissions", perms);
            val::arr_push(p, devs, dev_o);
        } else if flag == "--gpus" {
            let drs = ensure_arr_field(p, hc_obj, "DeviceRequests");
            let req = val::new_obj(p);
            val::obj_set_str(p, req, "Driver", "");
            let caps_outer = val::new_arr(p);
            let caps_inner = val::new_arr(p);
            val::arr_push(p, caps_inner, val::new_str(p, "gpu"));
            val::arr_push(p, caps_outer, caps_inner);
            val::obj_set(p, req, "Capabilities", caps_outer);
            if val::eq_fold(val_s, "all") {
                val::obj_set_int(p, req, "Count", -1);
            } else {
                let cnt, ok = parse_int(val_s, 10);
                if ok {
                    val::obj_set_int(p, req, "Count", cnt);
                } else {
                    // e.g. device=0,1
                    val::obj_set_int(p, req, "Count", 0);
                    let ids = val::new_arr(p);
                    var dv = val_s[..];
                    if starts_with(dv, "device=") { dv = dv[7..]; }
                    var dpos: i64 = 0;
                    while dpos <= dv.len {
                        var cm = dpos;
                        while cm < dv.len && dv[cm] != ',' { cm += 1; }
                        let item = trim(dv[dpos..cm]);
                        if item.len > 0 { val::arr_push(p, ids, val::new_str(p, item)); }
                        dpos = cm + 1;
                    }
                    val::obj_set(p, req, "DeviceIDs", ids);
                }
            }
            val::arr_push(p, drs, req);
        }
    }
}
