namespace stack_cli;

import std;
import os;
import http.client;
import json;
import src.val;
import src.http;

// Resource, operation, method and relative API path. A colon denotes an ID.
let ROUTES = """
health GET healthz
whoami GET auth/me
summary GET dashboard/summary
monitor GET monitor/overview
nodes.list GET nodes
nodes.get GET nodes/:
nodes.create POST nodes
nodes.doctor POST nodes/:/doctor
nodes.upgrade POST nodes/:/upgrade
nodes.scheduling PUT nodes/:/scheduling
nodes.labels PUT nodes/:/labels
nodes.health GET nodes/:/health-checks
nodes.replicas GET nodes/:/replicas
nodes.evict POST nodes/:/evict
nodes.delete DELETE nodes/:
gpus.list GET gpus
models.list GET models
models.get GET models/:
models.create POST models
models.update PATCH models/:
models.delete DELETE models/:
models.download POST models/:/download
models.cancel POST models/:/download/cancel
models.refresh POST models/:/metadata/refresh
deployments.list GET deployments
deployments.get GET deployments/:
deployments.create POST deployments
deployments.update PUT deployments/:
deployments.delete DELETE deployments/:
deployments.preflight POST deployments/preflight
deployments.events GET deployments/:/events
deployments.candidates GET deployments/:/candidates
deployments.start POST deployments/:/start
deployments.stop POST deployments/:/stop
deployments.sleep POST deployments/:/sleep
deployments.wake POST deployments/:/wake
deployments.clone POST deployments/:/clone
deployments.routing PUT deployments/:/routing
instances.list GET instances
instances.get GET instances/:
instances.events GET instances/:/events
instances.logs GET instances/:/logs
instances.restart POST instances/:/restart
instances.sleep POST instances/:/sleep
instances.wake POST instances/:/wake
images.list GET images
images.get GET images/:
images.update PATCH images/:
images.delete DELETE images/:
networks.list GET networks
networks.create POST networks
networks.get GET networks/:
networks.update PUT networks/:
networks.delete DELETE networks/:
storages.list GET storages
storages.get GET storages/:
storages.create POST storages
storages.update PATCH storages/:
storages.delete DELETE storages/:
batches.list GET batches
batches.get GET batches/:
batches.create POST batches
batches.cancel POST batches/:/cancel
""";

fn word(s: const u8[:]) -> bool {
    if s.len == 0 || s.len > 128 { return false; }
    for c in s {
        if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') { return false; }
    }
    return true;
}

fn endpoint(url: const u8[:]) -> bool {
    if url.len < 9 || url.len > 310 { return false; }
    let secure = starts_with(url, "https://");
    if !secure && !starts_with(url, "http://") { return false; }
    let start: i64 = if secure { 8 } else { 7 };
    let address = url[start..];
    let sep = find(address, ":");
    let host = if sep < 0 { address } else { address[..sep] };
    if !secure && host != "127.0.0.1" { return false; }
    if host.len == 0 || host.len > 253 || host[host.len-1] == '-' { return false; }
    var n: i64 = 0;
    for c in host {
        if c == '.' {
            if n == 0 { return false; }
            n = 0;
        } else {
            if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' && n > 0) { return false; }
            n += 1;
            if n > 63 { return false; }
        }
    }
    if n == 0 || find(host, "-.") >= 0 { return false; }
    if sep < 0 { return true; }
    let port = address[sep+1..];
    if port.len == 0 || port.len > 5 { return false; }
    var v: i64 = 0;
    for c in port {
        if c < '0' || c > '9' { return false; }
        v = v * 10 + c - 48;
    }
    return v > 0 && v <= 65535;
}

fn token_variable(name: const u8[:]) -> bool {
    if !starts_with(name, "KSTACK_") || !word(name) || !ends_with(name, "_TOKEN") { return false; }
    for c in name {
        if !(c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_') { return false; }
    }
    return true;
}

fn fail(msg: const u8[:]) -> i32 {
    write_stderr(str("kact stack: ", msg, "\n"));
    return 2;
}

fn usage() -> i32 {
    write_stdout("""
kact stack context set NAME --server ORIGIN --token-env KSTACK_NAME_TOKEN [--ca-file PEM]
kact stack context list | current | use NAME | show NAME | remove NAME
kact stack health | whoami | summary | monitor [--context NAME]
kact stack RESOURCE OPERATION [ID] [--context NAME] [--query KEY=VALUE] [--file BODY.json]
kact stack api METHOD PATH [--context NAME] [--file BODY.json]

A request uses --context, then KACT_STACK_CONTEXT, then the saved selection.
Use an HTTPS origin or HTTP on 127.0.0.1. Tokens come only from the named
environment variable. Writes require --context NAME and --confirm NAME.
Use relative paths under /api/v1 for api. Output is the server response.
Routes (replace . with a space, : with an ID):
""");
    write_stdout(ROUTES);
    write_stdout("\n");
    return 0;
}

fn bounded_read(path: const u8[:], limit: i64, out: u8[>..]&) -> bool {
    let reader = os_reader::open(path);
    if reader == 0 { return false; }
    defer os_reader::close(reader);
    loop {
        let got = os_reader::read(reader, out, limit + 1 - out.len);
        if got < 0 || out.len > limit { return false; }
        if got == 0 { return true; }
    }
}

fn valid_ca(path: const u8[:]) -> bool {
    if path.len == 0 || path.len > 512 || path[0] != '/' { return false; }
    for c in path { if c < 32 || c == 127 { return false; } }
    return true;
}

fn load_profile(dir: const u8[:], name: const u8[:], server: u8[>..]&, variable: u8[>..]&, ca: u8[>..]&) -> bool {
    if !word(name) { return false; }
    var text: u8[>..] = [];
    if !bounded_read(str(dir, "/", name, ".profile"), 1024, text) { return false; }
    let split = find(text[..], "\n");
    if split < 1 { return false; }
    server.append(text[..split]);
    let rest = text[split+1..];
    let newline = find(rest, "\n");
    if newline >= 0 {
        ca.append(rest[newline+1..]);
        if !starts_with(server[..], "https://") || !valid_ca(ca[..]) { return false; }
        variable.append(rest[..newline]);
    } else { variable.append(rest); }
    return endpoint(server[..]) && token_variable(variable[..]);
}

fn contexts(dir: const u8[:], args_in: const u8[:][:]) -> i32 {
    if args_in.len == 0 { return usage(); }
    let action = args_in[0];
    let selector = str(dir, "/current");
    var current: u8[>..] = [];
    if file_exists(selector[..]) && (!bounded_read(selector[..], 128, current) || !word(current[..])) {
        return fail("invalid current selection");
    }
    if action == "list" && args_in.len == 1 {
        var files: u8[>..] = [];
        if !is_dir(dir) { return 0; }
        if !list_dir(dir, files) { return fail("cannot read context directory"); }
        var start: i64 = 0;
        while start < files.len {
            var end = start;
            while end < files.len && files[end] != '\n' { end += 1; }
            let entry = files[start..end];
            if ends_with(entry, ".profile") {
                let name = entry[..entry.len-8];
                var url: u8[>..] = []; var key: u8[>..] = []; var ca: u8[>..] = [];
                if !load_profile(dir, name, url, key, ca) { return fail("invalid context file"); }
                write_stdout(str(if name == current[..] { "* " } else { "  " }, name, "\t", url[..], "\t", key[..], "\n"));
            }
            start = end+1;
        }
        return 0;
    }
    if action == "current" && args_in.len == 1 {
        if current.len == 0 { return fail("no saved context"); }
        write_stdout(str(current[..], "\n"));
        return 0;
    }
    if args_in.len < 2 || !word(args_in[1]) { return fail("expected a context name"); }
    let name = args_in[1];
    let path = str(dir, "/", name, ".profile");
    if action == "set" {
        if (args_in.len != 6 && args_in.len != 8) || args_in[2] != "--server" || args_in[4] != "--token-env" ||
           !endpoint(args_in[3]) || !token_variable(args_in[5]) {
            return fail("expected --server HTTPS_ORIGIN --token-env KSTACK_NAME_TOKEN");
        }
        var data = str(args_in[3], "\n", args_in[5]);
        if args_in.len == 8 {
            if args_in[6] != "--ca-file" || !starts_with(args_in[3], "https://") || !valid_ca(args_in[7]) || !file_exists(args_in[7]) {
                return fail("expected HTTPS and an absolute CA file path");
            }
            format(data, "\n", args_in[7]);
        }
        if !val::mkdir_all(dir) || !write_file_atomic(path[..], data[..]) {
            return fail("cannot save context");
        }
        return 0;
    }
    if args_in.len != 2 { return fail("unexpected context arguments"); }
    if action == "remove" {
        if name == current[..] && !delete_file(selector[..]) { return fail("cannot clear saved selection"); }
        if !delete_file(path[..]) { return fail("cannot remove context"); }
        return 0;
    }
    var url: u8[>..] = []; var key: u8[>..] = []; var ca: u8[>..] = [];
    if !load_profile(dir, name, url, key, ca) { return fail("unknown or invalid context"); }
    if action == "use" {
        if !write_file_atomic(selector[..], name) { return fail("cannot select context"); }
        return 0;
    }
    if action == "show" {
        write_stdout(str(name, "\t", url[..], "\t", key[..], "\n"));
        return 0;
    }
    return fail("unknown context command");
}

fn resolve_route(parts: const u8[:][:], method: u8[>..]&, target: u8[>..]&) -> bool {
    if parts.len < 1 || parts.len > 3 { return false; }
    if parts[0] == "api" {
        if parts.len != 3 { return false; }
        let m = parts[1];
        if m != "GET" && m != "POST" && m != "PATCH" && m != "PUT" && m != "DELETE" { return false; }
        let path = parts[2];
        if path.len == 0 || path.len > 1024 || ends_with(path, "/") { return false; }
        var pos: i64 = 0;
        while pos < path.len {
            var end = pos;
            while end < path.len && path[end] != '/' { end += 1; }
            if !word(path[pos..end]) { return false; }
            pos = end+1;
        }
        method.append(m); target.append(path);
        return true;
    }
    var key: u8[>..] = []; var ca: u8[>..] = [];
    if !word(parts[0]) { return false; }
    key.append(parts[0]);
    if parts.len >= 2 {
        if !word(parts[1]) { return false; }
        format(key, ".", parts[1]);
    }
    var pos: i64 = 0;
    while pos < ROUTES.len {
        var end = pos;
        while end < ROUTES.len && ROUTES[end] != '\n' { end += 1; }
        let line = ROUTES[pos..end];
        pos = end+1;
        let sep = find(line, " ");
        if sep < 1 || line[..sep] != key[..] { continue; }
        let rest = line[sep+1..];
        let next = find(rest, " ");
        if next < 1 { return false; }
        method.append(rest[..next]);
        let route = rest[next+1..];
        let slot = find(route, ":");
        if slot < 0 { target.append(route); return parts.len == 1 || parts.len == 2; }
        if parts.len != 3 || !word(parts[2]) { return false; }
        format(target, route[..slot], parts[2], route[slot+1..]);
        return true;
    }
    return false;
}

fn run(argv: const u8[:][:]) -> i32 {
    if argv.len == 0 || argv[argv.len-1] == "--help" || argv[0] == "help" { return usage(); }
    var dir: u8[>..] = [];
    if !env("KACT_STACK_HOME", dir) {
        if !env("HOME", dir) || dir.len == 0 { return fail("HOME not set"); }
        dir.append("/.config/kact/stacks");
    }
    if dir.len == 0 || dir[0] != '/' { return fail("expected an absolute config directory"); }
    if argv[0] == "context" { return contexts(dir[..], argv[1..]); }
    var i: i64 = 0;
    while i < argv.len && !starts_with(argv[i], "--") { i += 1; }
    var method: u8[>..] = []; var path: u8[>..] = [];
    if !resolve_route(argv[..i], method, path) { return fail("unknown operation or invalid ID; see kact stack --help"); }
    var selected: u8[>..] = []; var confirm: u8[>..] = []; var file: u8[>..] = [];
    var query: u8[>..] = [];
    while i < argv.len {
        if i+1 >= argv.len || argv[i+1].len == 0 { return fail("missing option value"); }
        let flag = argv[i]; let value = argv[i+1];
        if flag == "--context" && selected.len == 0 { selected.append(value); }
        else if flag == "--confirm" && confirm.len == 0 { confirm.append(value); }
        else if flag == "--file" && file.len == 0 { file.append(value); }
        else if flag == "--query" {
            let sep = find(value, "=");
            if sep <= 0 || !word(value[..sep]) || value.len > 1024 { return fail("expected --query KEY=VALUE"); }
            query.push(if query.len == 0 { '?' } else { '&' });
            query.append(value[..sep+1]);
            wire_http::url_encode(value[sep+1..], query);
        } else { return fail("unknown or repeated option"); }
        i += 2;
    }
    if method[..] != "GET" {
        if selected.len == 0 || confirm[..] != selected[..] { return fail("writes require --context NAME --confirm NAME"); }
    } else if confirm.len > 0 || file.len > 0 { return fail("GET takes no body or confirmation"); }
    if selected.len == 0 && !env("KACT_STACK_CONTEXT", selected) {
        if !bounded_read(str(dir[..], "/current"), 128, selected) { return fail("select a context first"); }
    }
    var server: u8[>..] = []; var variable: u8[>..] = [];
    var ca: u8[>..] = [];
    if !load_profile(dir[..], selected[..], server, variable, ca) { return fail("unknown or invalid context"); }
    var token: u8[>..] = [];
    if !env(variable[..], token) || !word(token[..]) ||
       !(starts_with(token[..], "gwp_") && token.len >= 12 || starts_with(token[..], "kpt-kstack-") && token.len >= 19) {
        return fail("missing or invalid KStack platform token");
    }
    let url = str(server[..], "/api/v1/", path[..], query[..]);
    if url.len > 2048 { return fail("request URL too long"); }
    var req = http::Request { allow_private: true, max_response_bytes: 8388608, .. };
    if ca.len > 0 { req.ca_file.append(ca[..]); }
    req.method.clear(); req.method.append(method[..]); req.url.append(url[..]);
    format(req.headers, "Authorization: Bearer ", token[..], "\r\nAccept: application/json\r\n");
    if file.len > 0 {
        if !bounded_read(file[..], 1048576, req.body) || req.body.len == 0 { return fail("cannot read JSON body (limit 1 MiB)"); }
        var doc: json::Node[>..] = []; var decoded: u8[>..] = [];
        let root, parse_error = json::parse(req.body[..], doc, decoded);
        if root == null || parse_error.len > 0 { return fail("invalid JSON body"); }
        req.headers.append("Content-Type: application/json\r\n");
    }
    var resp = http::Response { .. }; var error_text: u8[>..] = [];
    if !http::request(req, resp, error_text) { return fail("request failed; check network, TLS or response size"); }
    if resp.status < 200 || resp.status >= 300 {
        write_stderr(str("kact stack: ", selected[..], " HTTP ", resp.status, "\n"));
        return 1;
    }
    if find(resp.body[..], token[..]) >= 0 { return fail("response contained the platform token"); }
    if resp.body.len > 0 {
        write_stdout(resp.body[..]);
        if resp.body[resp.body.len-1] != '\n' { write_stdout("\n"); }
    }
    return 0;
}
