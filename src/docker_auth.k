// Pure K Docker Registry Credential Store (`~/.docker/config.json`, `auths`, `credsStore`, `credHelpers`)
// + GitHub CLI (`gh auth token`) token lookup.
// Mirrors upstream-act/pkg/container/docker_auth.go & pkg/gh/gh.go.
namespace docker_auth;

import std;
import os;
import base64;
import .val;

struct AuthConfig {
    username: u8[..256] = "",
    password: u8[..1024] = "",
    server_address: u8[..256] = "",
    identity_token: u8[..2048] = "",
}

fn copy_capped(dst: u8[:]&, s: const u8[:], cap: i64) {
    let _ = dst; let _ = s; let _ = cap;
}

// Extract registry hostname from a Docker image reference (default `index.docker.io`).
fn image_registry_host(image: const u8[:]) -> u8[>..] {
    let sl = find(image, "/");
    if sl > 0 {
        let first = image[..sl];
        if first == "localhost" || find(first, ".") >= 0 || find(first, ":") >= 0 {
            return str(first);
        }
    }
    return str("index.docker.io");
}

fn normalize_registry_key(raw: const u8[:]) -> u8[>..] {
    var s = trim(raw);
    if starts_with(s, "https://") { s = s[8..]; }
    else if starts_with(s, "http://") { s = s[7..]; }
    let sl = find(s, "/");
    if sl >= 0 { s = s[..sl]; }
    if s == "registry-1.docker.io" || s == "docker.io" || s == "index.docker.io" {
        return str("index.docker.io");
    }
    return str(s);
}

fn docker_config_path() -> u8[>..] {
    var dc: u8[>..] = [];
    if env("DOCKER_CONFIG", dc) && dc.len > 0 {
        return val::path_join(dc, "config.json");
    }
    var home: u8[>..] = [];
    if !env("HOME", home) || home.len == 0 {
        let _ = env("USERPROFILE", home);
    }
    if home.len == 0 { return str(""); }
    return val::path_join(val::path_join(home, ".docker"), "config.json");
}

// Invoke `docker-credential-<helper> get` passing server_url on stdin.
fn invoke_credential_helper(helper_suffix: const u8[:], server_url: const u8[:]) -> AuthConfig, bool {
    var ac = AuthConfig { .. };
    if helper_suffix.len == 0 { return ac, false; }
    let bin = str("docker-credential-", helper_suffix);
    var argv: u8[>..] = [];
    argv.append(bin); argv.push(0);
    argv.append("get"); argv.push(0);
    argv.push(0);

    let pid = proc_spawn_ex(argv, "", "", true, server_url, true, false);
    if pid <= 0 { return ac, false; }
    var out: u8[>..] = [];
    loop {
        let r = proc_read_out(pid, out, 65536);
        if r <= 0 {
            if proc_poll(pid, 200) < 0 { break; }
            let r2 = proc_read_out(pid, out, 65536);
            if r2 <= 0 { break; }
        }
    }
    let code = proc_wait(pid);
    proc_close(pid);
    if code != 0 || out.len == 0 { return ac, false; }

    var p = val::Pool { .. };
    let root, jerr = val::parse_json(p, out);
    if jerr.len > 0 || root < 0 || p.vals[root].kind != val::KIND_OBJ { return ac, false; }
    let u = val::obj_get_str(p, root, "Username");
    let s = val::obj_get_str(p, root, "Secret");
    if u == "<token>" {
        if s.len <= 2048 { ac.identity_token.append(s); }
    } else {
        if u.len <= 256 { ac.username.append(u); }
        if s.len <= 1024 { ac.password.append(s); }
    }
    if server_url.len <= 256 { ac.server_address.append(server_url); }
    return ac, (ac.username.len > 0 || ac.password.len > 0 || ac.identity_token.len > 0);
}

// Load AuthConfig from a specific Docker config.json text for `image`.
fn load_auth_from_config_json(cfg_json: const u8[:], image: const u8[:], allow_helpers: bool) -> AuthConfig, bool {
    var ac = AuthConfig { .. };
    if trim(cfg_json).len == 0 { return ac, false; }
    var p = val::Pool { .. };
    let root, jerr = val::parse_json(p, cfg_json);
    if jerr.len > 0 || root < 0 || p.vals[root].kind != val::KIND_OBJ { return ac, false; }

    let host = image_registry_host(image);
    let norm_host = normalize_registry_key(host);

    // 1. Check credHelpers[registry]
    let helpers = val::obj_get(p, root, "credHelpers");
    if allow_helpers && helpers >= 0 && p.vals[helpers].kind == val::KIND_OBJ {
        var cur = p.vals[helpers].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            let hv = val::as_str(p, p.entries[cur].val);
            if normalize_registry_key(k) == norm_host && hv.len > 0 {
                let res, ok = invoke_credential_helper(hv, k);
                if ok { return res, true; }
            }
            cur = p.entries[cur].next;
        }
    }

    // 2. Check auths[registry]
    let auths = val::obj_get(p, root, "auths");
    if auths >= 0 && p.vals[auths].kind == val::KIND_OBJ {
        var cur = p.vals[auths].first;
        while cur >= 0 {
            let k = val::sget(p, p.entries[cur].key);
            let entry = p.entries[cur].val;
            if normalize_registry_key(k) == norm_host && entry >= 0 && p.vals[entry].kind == val::KIND_OBJ {
                let b64 = val::obj_get_str(p, entry, "auth");
                let idt = val::obj_get_str(p, entry, "identitytoken");
                if b64.len > 0 {
                    var dec: u8[>..] = [];
                    if base64::decode(dec, b64) {
                        let col = find(dec, ":");
                        if col >= 0 {
                            let us = dec[..col];
                            let ps = dec[col + 1..];
                            if us.len <= 256 { ac.username.append(us); }
                            if ps.len <= 1024 { ac.password.append(ps); }
                            if k.len <= 256 { ac.server_address.append(k); }
                            return ac, true;
                        }
                    }
                }
                if idt.len > 0 {
                    if idt.len <= 2048 { ac.identity_token.append(idt); }
                    if k.len <= 256 { ac.server_address.append(k); }
                    return ac, true;
                }
            }
            cur = p.entries[cur].next;
        }
    }

    // 3. Fallback to credsStore
    let store = val::obj_get_str(p, root, "credsStore");
    if allow_helpers && store.len > 0 {
        let query_addr = if norm_host == "index.docker.io" { "https://index.docker.io/v1/" } else { host[..] };
        let res, ok = invoke_credential_helper(store, query_addr);
        if ok { return res, true; }
    }
    return ac, false;
}

// Load Docker auth config for `image` from user's Docker config.json.
fn load_docker_auth_config(image: const u8[:]) -> AuthConfig, bool {
    let path = docker_config_path();
    if path.len == 0 { return AuthConfig { .. }, false; }
    var data: u8[>..] = [];
    if !read_file(path, data) { return AuthConfig { .. }, false; }
    return load_auth_from_config_json(data, image, true);
}

// Mirror upstream-act/pkg/gh/gh.go: GetToken via `gh auth token` (optional fallback).
fn get_gh_cli_token(workdir: const u8[:]) -> u8[>..], bool {
    var argv: u8[>..] = [];
    argv.append("gh"); argv.push(0);
    argv.append("auth"); argv.push(0);
    argv.append("token"); argv.push(0);
    argv.push(0);
    let pid = proc_spawn_ex(argv, workdir, "", true, "", true, false);
    if pid <= 0 { return str(""), false; }
    var out: u8[>..] = [];
    loop {
        let r = proc_read_out(pid, out, 4096);
        if r <= 0 {
            if proc_poll(pid, 500) < 0 { break; }
            let r2 = proc_read_out(pid, out, 4096);
            if r2 <= 0 { break; }
        }
    }
    let code = proc_wait(pid);
    proc_close(pid);
    if code != 0 { return str(""), false; }
    let nl = find(out, "\n");
    let line = if nl >= 0 { trim(out[..nl]) } else { trim(out) };
    if line.len == 0 { return str(""), false; }
    return str(line), true;
}
