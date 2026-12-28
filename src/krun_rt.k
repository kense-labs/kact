// Core KRun CRI v1 Runtime Client (100% Pure K, zero Kiri, zero Docker Engine HTTP, zero hypervisor).
// Uses the official locked `krun_client` package (`kense-labs/krun`) over Unix h2c gRPC with strict
// `require_krun = true` identity verification on every RPC.

namespace krun_rt;

import std;
import os;
import net;
import base64;
import krun_client;
import src.domain.workspace_ctx;
import krun_client.wire;
import .val;
import .tar;
import .crypto;
import .domain.krun_dockerfile_ctx;
import .infrastructure.process_guard;

struct Endpoint {
    socket_path: u8[..255] = "",
    state_dir:   u8[..255] = "",
    krun_bin:    u8[..255] = "",
    raw_uri:     u8[..512] = "",
    explicit:    bool = false,
}

// ── Endpoint Parsing, Discovery & Managed KRun CRI v1 Auto-Launch ──

fn derive_state_dir(sock_path: const u8[:], out: u8[>..]&) {
    out.clear();
    let d = val::path_dir(sock_path);
    if d.len > 0 && d != "/" && d != "/tmp" && d != "/run" {
        out.append(d);
        return;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        format(out, home[..], "/.krun/kact");
        return;
    }
    out.append("/tmp/krun-kact");
}

fn find_in_path(bin_name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var penv: u8[>..] = [];
    if !env("PATH", penv) || penv.len == 0 { return false; }
    var pos: i64 = 0;
    while pos <= penv.len {
        var col = pos;
        while col < penv.len && penv[col] != ':' { col += 1; }
        let dir = penv[pos..col];
        if dir.len > 0 {
            let cand = val::path_join(dir, bin_name);
            if stat_kind(cand[..], false) == 1 {
                out.append(cand[..]);
                return true;
            }
        }
        pos = col + 1;
    }
    return false;
}

fn discover_krun_bin(out: u8[>..]&) -> bool {
    out.clear();
    var env_bin: u8[>..] = [];
    if env("KRUN_BIN", env_bin) && env_bin.len > 0 && stat_kind(env_bin[..], false) == 1 {
        out.append(env_bin[..]);
        return true;
    }
    if find_in_path("krun", out) { return true; }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let lb = val::path_join(home[..], ".local/bin/krun");
        if stat_kind(lb[..], false) == 1 { out.append(lb[..]); return true; }
        let kb = val::path_join(home[..], ".krun/bin/krun");
        if stat_kind(kb[..], false) == 1 { out.append(kb[..]); return true; }
    }
    // Check alongside the `kact` executable itself (side-by-side install or sibling repo checkout)
    let av = args();
    if av.len > 0 && av[0].len > 0 {
        var exe_p: u8[>..] = [];
        if realpath(av[0], exe_p) && exe_p.len > 0 {
            let exe_dir = val::path_dir(exe_p[..]);
            let s0 = val::path_join(exe_dir, "krun");
            if stat_kind(s0[..], false) == 1 { out.append(s0[..]); return true; }
            let repo_dir = val::path_dir(exe_dir);
            let s1 = val::path_join(val::path_dir(repo_dir), "krun/build/krun");
            if stat_kind(s1[..], false) == 1 { out.append(s1[..]); return true; }
        }
    }
    // Workspace sibling fallback for local development checkouts
    var cwd: u8[>..] = [];
    if realpath(".", cwd) && cwd.len > 0 {
        let c1 = val::path_join(val::path_dir(cwd[..]), "krun/build/krun");
        if stat_kind(c1[..], false) == 1 { out.append(c1[..]); return true; }
        let c2 = val::path_join(cwd[..], "krun/build/krun");
        if stat_kind(c2[..], false) == 1 { out.append(c2[..]); return true; }
    }
    return false;
}

fn discover_knix_bin(krun_bin: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var env_knix: u8[>..] = [];
    if env("KRUN_KNIX_BIN", env_knix) && env_knix.len > 0 && stat_kind(env_knix[..], false) == 1 {
        out.append(env_knix[..]);
        return true;
    }
    if krun_bin.len > 0 {
        let sib = val::path_join(val::path_dir(krun_bin), "knix");
        if stat_kind(sib[..], false) == 1 { out.append(sib[..]); return true; }
        let repo_root = val::path_dir(val::path_dir(krun_bin));
        let sib_repo = val::path_join(val::path_dir(repo_root[..]), "knix/build/knix");
        if stat_kind(sib_repo[..], false) == 1 { out.append(sib_repo[..]); return true; }
    }
    if find_in_path("knix", out) { return true; }
    return false;
}

fn parse_endpoint(uri: const u8[:]) -> Endpoint, bool {
    var ep = Endpoint { .. };
    if uri.len == 0 { return ep, false; }
    var p: const u8[:] = uri;
    if starts_with(uri, "unix://") {
        p = uri[7..];
    } else if !starts_with(uri, "/") {
        return ep, false;
    }
    if !krun_dockerfile_ctx::is_safe_cri_socket_path(p) { return ep, false; }
    ep.socket_path.append(p);
    format(ep.raw_uri, "unix://", p);
    var sdir: u8[>..] = [];
    if env("KRUN_STATE_DIR", sdir) && sdir.len > 0 && sdir.len <= 255 {
        ep.state_dir.append(sdir[..]);
    } else {
        derive_state_dir(p, sdir);
        if sdir.len <= 255 { ep.state_dir.append(sdir[..]); }
    }
    var kb: u8[>..] = [];
    if discover_krun_bin(kb) && kb.len <= 255 { ep.krun_bin.append(kb[..]); }
    return ep, true;
}

// Detect KRun CRI v1 Unix socket. Never inherits DOCKER_HOST, KIRI_SOCKET, or foreign sockets.
fn detect_endpoint(override_uri: const u8[:]) -> Endpoint, bool {
    if override_uri.len > 0 && override_uri != "-" {
        let ep, ok = parse_endpoint(override_uri);
        if !ok { return ep, false; }
        var out = ep;
        out.explicit = true;
        return out, true;
    }
    var env_sock: u8[>..] = [];
    if env("KRUN_SOCKET", env_sock) && env_sock.len > 0 {
        let ep, ok = parse_endpoint(env_sock[..]);
        if !ok { return ep, false; }
        var out = ep;
        out.explicit = true;
        return out, true;
    }
    env_sock.clear();
    if env("KRUN_CRI_SOCKET", env_sock) && env_sock.len > 0 {
        let ep, ok = parse_endpoint(env_sock[..]);
        if !ok { return ep, false; }
        var out = ep;
        out.explicit = true;
        return out, true;
    }
    // Check default system/user managed KRun CRI sockets
    let sys_sock = "/run/krun-cri.sock";
    if stat_kind(sys_sock, false) != 0 {
        let ep, ok = parse_endpoint(sys_sock);
        if ok { return ep, true; }
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        var user_sock: u8[>..] = [];
        format(user_sock, home[..], "/.krun/kact/cri-", getpid(), ".sock");
        if krun_dockerfile_ctx::is_safe_cri_socket_path(user_sock[..]) {
            let ep, ok = parse_endpoint(user_sock[..]);
            if ok { return ep, true; }
        }
    }
    var tmp_sock: u8[>..] = [];
    format(tmp_sock, "/tmp/krun-kact/cri-", getpid(), ".sock");
    return parse_endpoint(tmp_sock[..]);
}

// Verify endpoint speaks genuine KRun CRI v1 (never accepts foreign runtimes).
fn engine_version(ep: const Endpoint&) -> u8[>..], u8[>..] {
    if ep.socket_path.len == 0 {
        return str(""), str("invalid KRun CRI endpoint");
    }
    var resp: u8[>..] = [];
    var err: u8[>..] = [];
    let rc = krun_client::call(ep.socket_path[..], "/runtime.v1.RuntimeService/Version", "", resp, err, 5000);
    if rc != 0 {
        return str(""), str("cannot reach KRun CRI v1 at ", ep.raw_uri[..], " (", err[..], "). Start `krun cri serve` or set KRUN_SOCKET");
    }
    var ver: u8[>..] = [];
    if !krun_client::krun_version(resp[..], ver) {
        return str(""), str("expected a KRun CRI v1 runtime at ", ep.raw_uri[..], " (krun identity check failed)");
    }
    return ver, str("");
}

fn ping(ep: const Endpoint&) -> bool {
    let ver, err = engine_version(ep);
    return err.len == 0 && ver.len > 0;
}

var g_managed_krun_handles: i64[8] = [-1, -1, -1, -1, -1, -1, -1, -1];
var g_managed_krun_socks: u8[..255][8] = ["", "", "", "", "", "", "", ""];

fn track_managed_krun(child: i64, sock_path: const u8[:]) {
    for i in 8 {
        if g_managed_krun_handles[i] < 0 {
            g_managed_krun_handles[i] = child;
            g_managed_krun_socks[i] = kboot_ddd::clip(sock_path, 255);
            return;
        }
    }
}

// Cleanly terminate and reap every managed `krun cri serve` spawned by this `kact` process.
fn shutdown_managed() {
    for i in 8 {
        let h = g_managed_krun_handles[i];
        if h >= 0 {
            g_managed_krun_handles[i] = -1;
            let _ = process_guard::terminate_and_reap(h, 0, 1500);
            if g_managed_krun_socks[i].len > 0 {
                let _ = delete_file(g_managed_krun_socks[i][..]);
                g_managed_krun_socks[i] = "";
            }
        }
    }
}

// Launch managed `krun cri serve` bound to this `kact` parent PID (`KRUN_CRI_PARENT`) when no
// explicit external socket was forced and local socket is not yet running.
fn launch_managed_krun(ep: const Endpoint&) -> bool {
    if ep.explicit || ep.krun_bin.len == 0 || ep.socket_path.len == 0 || ep.state_dir.len == 0 {
        return false;
    }
    if !val::mkdir_all(ep.state_dir[..]) { return false; }
    let _ = chmod(ep.state_dir[..], 448);

    var argv: u8[>..] = [];
    argv.append(ep.krun_bin[..]); argv.push(0);
    argv.append("cri\0serve\0--socket\0"); argv.append(ep.socket_path[..]); argv.push(0);
    argv.append("--state-dir\0"); argv.append(ep.state_dir[..]); argv.push(0);
    argv.append("--socket-mode\0"); argv.append("0600\0");

    var envp: u8[>..] = [];
    format(envp, "KRUN_CRI_PARENT=", getpid());
    envp.push(0);
    var sid: u8[>..] = [];
    if process_guard::active_session_id(sid) {
        format(envp, "KACT_SESSION_ID=", sid[..]);
        envp.push(0);
    }
    var knix_p: u8[>..] = [];
    if discover_knix_bin(ep.krun_bin[..], knix_p) {
        format(envp, "KRUN_KNIX_BIN=", knix_p[..]);
        envp.push(0);
    }

    let child = proc_spawn_ex(argv[..], "", envp[..], true, "", true, false);
    if child <= 0 { return false; }

    let deadline = clock_ns() + 8000000000;
    var line: u8[>..] = [];
    var ready = false;
    while !is_cancelled() && clock_ns() < deadline {
        let flags = proc_poll(child, 50);
        if flags < 0 || (flags & 4) != 0 { break; }
        if (flags & 1) != 0 {
            if proc_read_out(child, line, 64) <= 0 { break; }
            if line[..] == "krun-cri-v1\n" { ready = true; break; }
            if !starts_with("krun-cri-v1\n", line[..]) { break; }
        }
    }
    if !ready {
        let _ = process_guard::terminate_and_reap(child, 0, 300);
        let _ = delete_file(ep.socket_path[..]);
        return false;
    }
    if !ping(ep) {
        let _ = process_guard::terminate_and_reap(child, 0, 300);
        let _ = delete_file(ep.socket_path[..]);
        return false;
    }
    track_managed_krun(child, ep.socket_path[..]);
    return true;
}

fn ensure_ready(ep: const Endpoint&) -> u8[>..] {
    let _, err1 = engine_version(ep);
    if err1.len == 0 { return str(""); }
    if !ep.explicit {
        // Wait briefly for any exiting managed `krun cri serve` to release the shared state-dir lock.
        for attempt in 10 {
            if attempt > 0 { sleep_ms(150); }
            if launch_managed_krun(ep) {
                let _, err2 = engine_version(ep);
                if err2.len == 0 { return str(""); }
                return err2;
            }
        }
    }
    return err1;
}

// ── CRI v1 Protobuf Helpers ──

fn cri_call(ep: const Endpoint&, service: const u8[:], method: const u8[:], req: const u8[:],
            resp: u8[>..]&, err: u8[>..]&, timeout_ms: i32 = 30000) -> i32 {
    return krun_client::call(ep.socket_path[..], str("/runtime.v1.", service, "/", method)[..],
                             req, resp, err, timeout_ms, true);
}

fn pb_get_bytes(msg: const u8[:], wanted: u32, out: u8[>..]&) -> bool {
    out.clear();
    var p: i64 = 0; var tag: u32 = 0; var num: u64 = 0;
    var data: u8[>..] = [];
    while p < msg.len {
        if !krun_client::field(msg, p, tag, num, data) { return false; }
        if tag == wanted {
            out.append(data[..]);
            return true;
        }
    }
    return false;
}

fn pb_get_i64(msg: const u8[:], wanted: u32, def_val: i64 = 0) -> i64 {
    var p: i64 = 0; var tag: u32 = 0; var num: u64 = 0;
    var data: u8[>..] = [];
    while p < msg.len {
        if !krun_client::field(msg, p, tag, num, data) { return def_val; }
        if tag == wanted { return num as! i64; }
    }
    return def_val;
}

fn pb_get_map_val(msg: const u8[:], map_tag: u32, key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var p: i64 = 0; var tag: u32 = 0; var num: u64 = 0;
    var item: u8[>..] = []; var k: u8[>..] = [];
    while p < msg.len {
        if !krun_client::field(msg, p, tag, num, item) { return false; }
        if tag == map_tag && pb_get_bytes(item[..], 1, k) && k[..] == key {
            return pb_get_bytes(item[..], 2, out);
        }
    }
    return false;
}

fn encode_image_spec(img_ref: const u8[:], out: u8[>..]&) {
    out.clear();
    krun_cri::pb_write_string_field(out, 1, img_ref);
}

fn norm_arch(a: const u8[:]) -> const u8[:] {
    if a == "x86_64" || a == "amd64" { return "amd64"; }
    if a == "aarch64" || a == "arm64" { return "arm64"; }
    if a == "any" || a.len == 0 { return ""; }
    return a;
}

fn info(ep: const Endpoint&, p: val::Pool&) -> i64 {
    let ver, err = engine_version(ep);
    if err.len > 0 { return -1; }
    let obj = val::new_obj(p);
    var arch: u8[>..] = [];
    if !host_arch(arch) || arch.len == 0 { arch.append("arm64"); }
    val::obj_set_str(p, obj, "Architecture", arch[..]);
    val::obj_set_str(p, obj, "OSType", "linux");
    val::obj_set_str(p, obj, "ServerVersion", ver[..]);
    val::obj_set_str(p, obj, "Runtime", "krun");
    return obj;
}

// ── ImageService Operations ──

fn split_image_ref(image: const u8[:]) -> const u8[:], const u8[:] {
    let slash = rfind(image, "/");
    let colon = rfind(image, ":");
    if colon > slash && colon > 0 {
        return image[..colon], image[colon + 1..];
    }
    return image, "latest";
}

fn make_auth_header(username: const u8[:], password: const u8[:], server: const u8[:]) -> u8[>..] {
    var p = val::Pool { .. };
    let obj = val::new_obj(p);
    val::obj_set_str(p, obj, "username", username);
    val::obj_set_str(p, obj, "password", password);
    if server.len > 0 { val::obj_set_str(p, obj, "serveraddress", server); }
    var j: u8[>..] = [];
    val::to_json(p, obj, j, 0, false);
    var b64: u8[>..] = [];
    base64::encode(b64, j[..]);
    return b64;
}

fn image_exists(ep: const Endpoint&, image: const u8[:], platform: const u8[:]) -> bool {
    let _ = platform;
    var ispec: u8[>..] = [];
    encode_image_spec(image, ispec);
    var req: u8[>..] = [];
    krun_cri::pb_write_submsg_always(req, 1, ispec[..]);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    if cri_call(ep, "ImageService", "ImageStatus", req[..], resp, err, 10000) != 0 { return false; }
    var img_msg: u8[>..] = [];
    if !pb_get_bytes(resp[..], 1, img_msg) || img_msg.len == 0 { return false; }
    var img_id: u8[>..] = [];
    return pb_get_bytes(img_msg[..], 1, img_id) && img_id.len > 0;
}

fn image_pull(ep: const Endpoint&, image: const u8[:], platform: const u8[:], auth_b64: const u8[:]) -> u8[>..] {
    let _ = platform;
    var ispec: u8[>..] = [];
    encode_image_spec(image, ispec);
    var req: u8[>..] = [];
    krun_cri::pb_write_submsg_always(req, 1, ispec[..]);
    if auth_b64.len > 0 {
        var raw_auth: u8[>..] = [];
        if base64::decode(raw_auth, auth_b64) {
            var p = val::Pool { .. };
            let aobj, jerr = val::parse_json(p, raw_auth[..]);
            if jerr.len == 0 && aobj >= 0 {
                let u = val::obj_get_str(p, aobj, "username");
                let pw = val::obj_get_str(p, aobj, "password");
                let srv = val::obj_get_str(p, aobj, "serveraddress");
                var ac: u8[>..] = [];
                krun_cri::pb_write_string_field(ac, 1, u);
                krun_cri::pb_write_string_field(ac, 2, pw);
                krun_cri::pb_write_string_field(ac, 4, srv);
                if ac.len > 0 { krun_cri::pb_write_submsg_always(req, 2, ac[..]); }
            }
        }
    }
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "ImageService", "PullImage", req[..], resp, err, 120000);
    if rc != 0 {
        return str("krun pull failed for '", image, "': ", err[..]);
    }
    return str("");
}

fn image_remove(ep: const Endpoint&, image: const u8[:], force: bool) -> bool {
    let _ = force;
    var ispec: u8[>..] = [];
    encode_image_spec(image, ispec);
    var req: u8[>..] = [];
    krun_cri::pb_write_submsg_always(req, 1, ispec[..]);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    return cri_call(ep, "ImageService", "RemoveImage", req[..], resp, err, 15000) == 0;
}

fn run_krun_cli_nul(ep: const Endpoint&, args_nul: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) -> i64 {
    stdout_out.clear(); stderr_out.clear();
    if ep.krun_bin.len == 0 {
        stderr_out.append("krun binary not found");
        return -1;
    }
    var argv: u8[>..] = [];
    argv.append(ep.krun_bin[..]); argv.push(0);
    argv.append(args_nul);
    let h = proc_spawn_ex(argv[..], "", "", true, "", true, true);
    if h <= 0 {
        stderr_out.append("failed to spawn krun");
        return -1;
    }
    var od = false; var ed = false;
    while !od || !ed {
        if is_cancelled() {
            return process_guard::terminate_and_reap(h, 0, 500);
        }
        let _ = proc_poll(h, 50);
        if !od {
            let r1 = proc_read_out(h, stdout_out, 65536);
            if r1 == 0 || r1 == -1 { od = true; }
        }
        if !ed {
            let r2 = proc_read_err(h, stderr_out, 65536);
            if r2 == 0 || r2 == -1 { ed = true; }
        }
    }
    let ec = proc_wait(h);
    proc_close(h);
    return ec;
}

fn image_load(ep: const Endpoint&, src_path: const u8[:], tag: const u8[:]) -> u8[>..] {
    if !krun_dockerfile_ctx::is_safe_image_tag(tag) {
        return str("invalid OCI image tag: ", tag);
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    var an: u8[>..] = [];
    an.append("cri"); an.push(0);
    an.append("load"); an.push(0);
    an.append(src_path); an.push(0);
    an.append("--tag"); an.push(0);
    an.append(tag); an.push(0);
    an.append("--state-dir"); an.push(0);
    an.append(ep.state_dir[..]); an.push(0);
    let ec = run_krun_cli_nul(ep, an[..], so, se);
    if ec != 0 {
        return str("krun cri load failed (", ec, "): ", trim(se[..]), " ", trim(so[..]));
    }
    return str("");
}

fn image_prune(ep: const Endpoint&, out: u8[>..]&) -> u8[>..] {
    var so: u8[>..] = []; var se: u8[>..] = [];
    var an: u8[>..] = [];
    an.append("cri"); an.push(0);
    an.append("gc"); an.push(0);
    an.append("--state-dir"); an.push(0);
    an.append(ep.state_dir[..]); an.push(0);
    let ec = run_krun_cli_nul(ep, an[..], so, se);
    out.clear();
    out.append(so[..]);
    if ec != 0 { return str("krun cri gc failed (", ec, "): ", trim(se[..])); }
    return str("");
}

// ── Networks (KRun PodSandboxes) & Local Volumes ──

fn safe_slug(name: const u8[:], out: u8[>..]&) {
    out.clear();
    for i in name.len {
        if out.len >= 96 { break; }
        let c = name[i];
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' {
            out.push(c);
        } else {
            out.push('_');
        }
    }
    if out.len == 0 { out.append("default"); }
}

fn volume_host_path(ep: const Endpoint&, name: const u8[:], out: u8[>..]&) {
    var slug: u8[>..] = [];
    safe_slug(name, slug);
    out.clear();
    format(out, ep.state_dir[..], "/kact-vols/", slug[..]);
}

fn volume_create(ep: const Endpoint&, name: const u8[:]) -> u8[>..] {
    var vp: u8[>..] = [];
    volume_host_path(ep, name, vp);
    if !val::mkdir_all(vp[..]) {
        return str("krun volume create failed: ", vp[..]);
    }
    return str("");
}

fn volume_remove(ep: const Endpoint&, name: const u8[:]) {
    if name.len == 0 { return; }
    var vp: u8[>..] = [];
    volume_host_path(ep, name, vp);
    val::remove_all(vp[..]);
}

fn net_sb_file(ep: const Endpoint&, name: const u8[:], out: u8[>..]&) {
    var slug: u8[>..] = [];
    safe_slug(name, slug);
    out.clear();
    format(out, ep.state_dir[..], "/kact-nets/", slug[..], ".sb");
}

fn create_pod_sandbox(ep: const Endpoint&, sb_name: const u8[:], net_label: const u8[:],
                      hostname: const u8[:], host_network: bool, sb_id_out: u8[>..]&) -> u8[>..] {
    sb_id_out.clear();
    var meta: u8[>..] = [];
    var uid_buf: u8[>..] = [];
    format(uid_buf, "kact-", getpid(), "-", clock_ns());
    krun_cri::pb_write_string_field(meta, 1, sb_name);
    krun_cri::pb_write_string_field(meta, 2, uid_buf[..]);
    krun_cri::pb_write_string_field(meta, 3, "kact");

    var cfg: u8[>..] = [];
    krun_cri::pb_write_submsg_always(cfg, 1, meta[..]);
    if hostname.len > 0 { krun_cri::pb_write_string_field(cfg, 2, hostname); }
    var log_dir: u8[>..] = [];
    format(log_dir, ep.state_dir[..], "/logs");
    let _ = val::mkdir_all(log_dir[..]);
    krun_cri::pb_write_string_field(cfg, 3, log_dir[..]);
    krun_cri::pb_write_kv_entry(cfg, 6, "managed-by", "kact");
    if net_label.len > 0 { krun_cri::pb_write_kv_entry(cfg, 6, "kact.network", net_label); }
    if host_network { krun_cri::pb_write_kv_entry(cfg, 7, "krun.io/host-network", "true"); }

    var req: u8[>..] = [];
    krun_cri::pb_write_submsg_always(req, 1, cfg[..]);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "RuntimeService", "RunPodSandbox", req[..], resp, err, 20000);
    if rc != 0 { return str("krun RunPodSandbox failed: ", err[..]); }
    if !pb_get_bytes(resp[..], 1, sb_id_out) || sb_id_out.len == 0 {
        return str("krun RunPodSandbox returned empty sandbox ID");
    }
    return str("");
}

fn stop_and_remove_sandbox(ep: const Endpoint&, sb_id: const u8[:]) {
    if sb_id.len == 0 { return; }
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, sb_id);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let _ = cri_call(ep, "RuntimeService", "StopPodSandbox", req[..], resp, err, 10000);
    let _ = cri_call(ep, "RuntimeService", "RemovePodSandbox", req[..], resp, err, 10000);
}

fn sandbox_alive(ep: const Endpoint&, sb_id: const u8[:]) -> bool {
    if sb_id.len == 0 { return false; }
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, sb_id);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    if cri_call(ep, "RuntimeService", "PodSandboxStatus", req[..], resp, err, 5000) != 0 { return false; }
    var st: u8[>..] = [];
    if !pb_get_bytes(resp[..], 1, st) { return false; }
    return pb_get_i64(st[..], 3, 1) == 0; // SANDBOX_READY == 0
}

fn network_ensure(ep: const Endpoint&, name: const u8[:]) -> u8[>..] {
    if name.len == 0 || name == "host" || name == "default" || name == "bridge" || name == "none" {
        return str("");
    }
    var nfile: u8[>..] = [];
    net_sb_file(ep, name, nfile);
    var existing: u8[>..] = [];
    if read_file(nfile[..], existing) && existing.len > 0 {
        let trimmed = trim(existing[..]);
        if sandbox_alive(ep, trimmed) { return str(""); }
    }
    var sb_id: u8[>..] = [];
    let err = create_pod_sandbox(ep, str("net-", name)[..], name, "", false, sb_id);
    if err.len > 0 { return err; }
    let _ = val::mkdir_all(val::path_dir(nfile[..]));
    let _ = write_file(nfile[..], sb_id[..]);
    return str("");
}

fn count_sandbox_containers(ep: const Endpoint&, sb_id: const u8[:]) -> i64 {
    var filt: u8[>..] = [];
    krun_cri::pb_write_string_field(filt, 3, sb_id);
    var req: u8[>..] = [];
    krun_cri::pb_write_submsg_always(req, 1, filt[..]);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    if cri_call(ep, "RuntimeService", "ListContainers", req[..], resp, err, 10000) != 0 { return 0; }
    var count: i64 = 0;
    var p: i64 = 0; var tag: u32 = 0; var num: u64 = 0;
    var item: u8[>..] = [];
    while p < resp.len {
        if !krun_client::field(resp[..], p, tag, num, item) { break; }
        if tag == 1 { count += 1; }
    }
    return count;
}

fn network_remove_if_empty(ep: const Endpoint&, name: const u8[:]) {
    if name.len == 0 { return; }
    var nfile: u8[>..] = [];
    net_sb_file(ep, name, nfile);
    var existing: u8[>..] = [];
    if !read_file(nfile[..], existing) { return; }
    let sb_id = trim(existing[..]);
    if sb_id.len > 0 && count_sandbox_containers(ep, sb_id) == 0 {
        stop_and_remove_sandbox(ep, sb_id);
        let _ = delete_file(nfile[..]);
    }
}

// ── Container Lifecycle (CRI v1) ──

fn container_find_by_label(ep: const Endpoint&, k1: const u8[:], v1: const u8[:],
                           k2: const u8[:], v2: const u8[:], cid_out: u8[>..]&, sb_out: u8[>..]&) -> bool {
    cid_out.clear(); sb_out.clear();
    var filt: u8[>..] = [];
    if k1.len > 0 { krun_cri::pb_write_kv_entry(filt, 4, k1, v1); }
    if k2.len > 0 { krun_cri::pb_write_kv_entry(filt, 4, k2, v2); }
    var req: u8[>..] = [];
    if filt.len > 0 { krun_cri::pb_write_submsg_always(req, 1, filt[..]); }
    var resp: u8[>..] = []; var err: u8[>..] = [];
    if cri_call(ep, "RuntimeService", "ListContainers", req[..], resp, err, 10000) != 0 { return false; }
    var p: i64 = 0; var tag: u32 = 0; var num: u64 = 0;
    var item: u8[>..] = [];
    while p < resp.len {
        if !krun_client::field(resp[..], p, tag, num, item) { break; }
        if tag == 1 {
            if pb_get_bytes(item[..], 1, cid_out) && cid_out.len > 0 {
                let _ = pb_get_bytes(item[..], 2, sb_out);
                return true;
            }
        }
    }
    return false;
}

fn container_find_by_name(ep: const Endpoint&, name: const u8[:]) -> u8[>..] {
    var cid: u8[>..] = []; var sb: u8[>..] = [];
    if container_find_by_label(ep, "kact.name", name, "", "", cid, sb) { return cid; }
    return str("");
}

fn find_container_sandbox(ep: const Endpoint&, cid_or_name: const u8[:], sb_out: u8[>..]&) -> bool {
    sb_out.clear();
    var cid: u8[>..] = [];
    if container_find_by_label(ep, "kact.name", cid_or_name, "", "", cid, sb_out) && sb_out.len > 0 {
        return true;
    }
    // Lookup by container ID
    var filt: u8[>..] = [];
    krun_cri::pb_write_string_field(filt, 1, cid_or_name);
    var req: u8[>..] = [];
    krun_cri::pb_write_submsg_always(req, 1, filt[..]);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    if cri_call(ep, "RuntimeService", "ListContainers", req[..], resp, err, 10000) != 0 { return false; }
    var item: u8[>..] = [];
    if pb_get_bytes(resp[..], 1, item) {
        return pb_get_bytes(item[..], 2, sb_out) && sb_out.len > 0;
    }
    return false;
}

fn append_cri_mount(cfg: u8[>..]&, host_path: const u8[:], cont_path: const u8[:], ro: bool) {
    if host_path.len == 0 || cont_path.len == 0 { return; }
    var m: u8[>..] = [];
    krun_cri::pb_write_string_field(m, 1, cont_path);
    krun_cri::pb_write_string_field(m, 2, host_path);
    if ro { krun_cri::pb_write_bool_field(m, 3, true); }
    krun_cri::pb_write_submsg_always(cfg, 7, m[..]);
}

fn encode_bind_spec(ep: const Endpoint&, cfg: u8[>..]&, bind_s: const u8[:], mounts_rec: u8[>..]&) {
    let c1 = find(bind_s, ":");
    if c1 <= 0 { return; }
    let src_raw = bind_s[..c1];
    let rest = bind_s[c1 + 1..];
    let c2 = find(rest, ":");
    let dst = if c2 > 0 { rest[..c2] } else { rest };
    let opts = if c2 > 0 { rest[c2 + 1..] } else { "" };
    var ro = false;
    if opts == "ro" || find(opts, ",ro") >= 0 || starts_with(opts, "ro,") { ro = true; }
    var host_p: u8[>..] = [];
    if starts_with(src_raw, "/") {
        host_p.append(src_raw);
    } else {
        // Named volume -> local directory under <state_dir>/kact-vols/<slug>
        volume_host_path(ep, src_raw, host_p);
        let _ = val::mkdir_all(host_p[..]);
    }
    if host_p.len == 0 || dst.len == 0 { return; }
    append_cri_mount(cfg, host_p[..], dst, ro);
    format(mounts_rec, host_p[..], "\t", dst, "\n");
}

fn container_create(ep: const Endpoint&, name: const u8[:], cfg_json: const u8[:], platform: const u8[:]) -> u8[>..], u8[>..] {
    let _ = platform;
    var p = val::Pool { .. };
    let root, jerr = val::parse_json(p, cfg_json);
    if jerr.len > 0 || root < 0 {
        return str(""), str("invalid container config JSON: ", jerr);
    }
    let image = val::obj_get_str(p, root, "Image");
    if image.len == 0 { return str(""), str("container config missing Image"); }
    let workdir = val::obj_get_str(p, root, "WorkingDir");
    let hostname = val::obj_get_str(p, root, "Hostname");
    let user_s = val::obj_get_str(p, root, "User");
    let hc = val::obj_get(p, root, "HostConfig");
    let net_mode = if hc >= 0 { val::obj_get_str(p, hc, "NetworkMode") } else { "" };

    // Resolve PodSandbox (shared network / shared container sandbox / fresh ephemeral sandbox)
    var sb_id: u8[>..] = [];
    var own_sandbox = false;
    if starts_with(net_mode, "container:") {
        let target = net_mode[10..];
        let _ = find_container_sandbox(ep, target, sb_id);
    } else if net_mode.len > 0 && net_mode != "host" && net_mode != "default" && net_mode != "bridge" && net_mode != "none" {
        let nerr = network_ensure(ep, net_mode);
        if nerr.len > 0 { return str(""), nerr; }
        var nfile: u8[>..] = [];
        net_sb_file(ep, net_mode, nfile);
        var sbuf: u8[>..] = [];
        if read_file(nfile[..], sbuf) { sb_id.append(trim(sbuf[..])); }
    }
    if sb_id.len == 0 {
        let is_host_net = net_mode == "host";
        let sberr = create_pod_sandbox(ep, if name.len > 0 { name } else { "kact-pod" }, "", hostname, is_host_net, sb_id);
        if sberr.len > 0 { return str(""), sberr; }
        own_sandbox = true;
    }

    var meta: u8[>..] = [];
    krun_cri::pb_write_string_field(meta, 1, if name.len > 0 { name } else { "job" });
    var ispec: u8[>..] = [];
    encode_image_spec(image, ispec);

    var cfg: u8[>..] = [];
    krun_cri::pb_write_submsg_always(cfg, 1, meta[..]);
    krun_cri::pb_write_submsg_always(cfg, 2, ispec[..]);

    // Field 3: command (Entrypoint), Field 4: args (Cmd)
    let ep_v = val::obj_get(p, root, "Entrypoint");
    if ep_v >= 0 && p.vals[ep_v].kind == val::KIND_ARR {
        let n = val::arr_len(p, ep_v);
        for i in n { krun_cri::pb_write_string_field(cfg, 3, val::as_str(p, val::arr_get(p, ep_v, i))); }
    }
    let cmd_v = val::obj_get(p, root, "Cmd");
    if cmd_v >= 0 && p.vals[cmd_v].kind == val::KIND_ARR {
        let n = val::arr_len(p, cmd_v);
        for i in n { krun_cri::pb_write_string_field(cfg, 4, val::as_str(p, val::arr_get(p, cmd_v, i))); }
    }
    if workdir.len > 0 { krun_cri::pb_write_string_field(cfg, 5, workdir); }

    // Field 6: envs (KeyValue)
    let env_v = val::obj_get(p, root, "Env");
    if env_v >= 0 && p.vals[env_v].kind == val::KIND_ARR {
        let n = val::arr_len(p, env_v);
        for i in n {
            let es = val::as_str(p, val::arr_get(p, env_v, i));
            let eq = find(es, "=");
            if eq > 0 {
                krun_cri::pb_write_kv_entry(cfg, 6, es[..eq], es[eq + 1..]);
            }
        }
    }

    // Field 7: mounts (Binds + Mounts)
    var mounts_rec: u8[>..] = [];
    if hc >= 0 {
        let bv = val::obj_get(p, hc, "Binds");
        if bv >= 0 && p.vals[bv].kind == val::KIND_ARR {
            let n = val::arr_len(p, bv);
            for i in n { encode_bind_spec(ep, cfg, val::as_str(p, val::arr_get(p, bv, i)), mounts_rec); }
        }
        let mv = val::obj_get(p, hc, "Mounts");
        if mv >= 0 && p.vals[mv].kind == val::KIND_ARR {
            let n = val::arr_len(p, mv);
            for i in n {
                let mo = val::arr_get(p, mv, i);
                let mt = val::obj_get_str(p, mo, "Type");
                let ms = val::obj_get_str(p, mo, "Source");
                let md = val::obj_get_str(p, mo, "Target");
                let mro = val::obj_get_bool(p, mo, "ReadOnly", false);
                if (mt == "bind" || mt == "volume" || mt.len == 0) && ms.len > 0 && md.len > 0 {
                    var hp: u8[>..] = [];
                    if starts_with(ms, "/") { hp.append(ms); }
                    else { volume_host_path(ep, ms, hp); let _ = val::mkdir_all(hp[..]); }
                    append_cri_mount(cfg, hp[..], md, mro);
                    format(mounts_rec, hp[..], "\t", md, "\n");
                }
            }
        }
    }

    // Field 9: labels
    if name.len > 0 { krun_cri::pb_write_kv_entry(cfg, 9, "kact.name", name); }
    krun_cri::pb_write_kv_entry(cfg, 9, "managed-by", "kact");
    if own_sandbox { krun_cri::pb_write_kv_entry(cfg, 9, "kact.own-sandbox", "1"); }
    let lbl_v = val::obj_get(p, root, "Labels");
    if lbl_v >= 0 && p.vals[lbl_v].kind == val::KIND_OBJ {
        var cur = p.vals[lbl_v].first;
        while cur >= 0 {
            let lk = val::sget(p, p.entries[cur].key);
            var lv: u8[>..] = [];
            val::scalar_to_str(p, p.entries[cur].val, lv);
            krun_cri::pb_write_kv_entry(cfg, 9, lk, lv[..]);
            cur = p.entries[cur].next;
        }
    }

    // Field 11: log_path (relative inside sandbox log_directory)
    var slug: u8[>..] = [];
    safe_slug(if name.len > 0 { name } else { "c" }, slug);
    var log_rel: u8[>..] = [];
    format(log_rel, slug[..], "-", clock_ns(), ".log");
    krun_cri::pb_write_string_field(cfg, 11, log_rel[..]);

    // Field 15: LinuxContainerConfig (resources + security_context)
    var linux_cfg: u8[>..] = [];
    var res_cfg: u8[>..] = [];
    if hc >= 0 {
        let mem = val::obj_get_int(p, hc, "Memory", 0);
        if mem > 0 { krun_cri::pb_write_int64_field(res_cfg, 4, mem); }
        let csh = val::obj_get_int(p, hc, "CpuShares", 0);
        if csh > 0 { krun_cri::pb_write_int64_field(res_cfg, 3, csh); }
        let plim = val::obj_get_int(p, hc, "PidsLimit", 0);
        if plim > 0 {
            var ps: u8[>..] = []; format(ps, plim);
            krun_cri::pb_write_kv_entry(res_cfg, 8, "pids.max", ps[..]);
        }
    }
    if res_cfg.len > 0 { krun_cri::pb_write_submsg_always(linux_cfg, 1, res_cfg[..]); }
    var sec_cfg: u8[>..] = [];
    if hc >= 0 && val::obj_get_bool(p, hc, "ReadonlyRootfs", false) {
        krun_cri::pb_write_bool_field(sec_cfg, 2, true);
    }
    if user_s.len > 0 {
        krun_cri::pb_write_string_field(sec_cfg, 6, user_s);
    }
    if sec_cfg.len > 0 { krun_cri::pb_write_submsg_always(linux_cfg, 2, sec_cfg[..]); }
    if linux_cfg.len > 0 { krun_cri::pb_write_submsg_always(cfg, 15, linux_cfg[..]); }

    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, sb_id[..]);
    krun_cri::pb_write_submsg_always(req, 2, cfg[..]);

    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "RuntimeService", "CreateContainer", req[..], resp, err, 30000);
    if rc != 0 {
        if own_sandbox { stop_and_remove_sandbox(ep, sb_id[..]); }
        return str(""), str("krun CreateContainer failed: ", err[..]);
    }
    var cid: u8[>..] = [];
    if !pb_get_bytes(resp[..], 1, cid) || cid.len == 0 {
        if own_sandbox { stop_and_remove_sandbox(ep, sb_id[..]); }
        return str(""), str("krun CreateContainer returned empty ID");
    }
    // Persist bind-mount index for O(1) host-side put/get archive resolution
    if mounts_rec.len > 0 && ep.state_dir.len > 0 {
        var mdir: u8[>..] = [];
        format(mdir, ep.state_dir[..], "/kact-mounts");
        let _ = val::mkdir_all(mdir[..]);
        let _ = write_file(str(mdir[..], "/", cid[..], ".tsv")[..], mounts_rec[..]);
    }
    return cid, str("");
}

fn container_start(ep: const Endpoint&, cid: const u8[:]) -> u8[>..] {
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, cid);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "RuntimeService", "StartContainer", req[..], resp, err, 20000);
    if rc != 0 { return str("krun StartContainer failed: ", err[..]); }
    return str("");
}

fn container_stop(ep: const Endpoint&, cid: const u8[:], timeout_sec: i32 = 2) {
    if cid.len == 0 { return; }
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, cid);
    krun_cri::pb_write_int64_field(req, 2, timeout_sec);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let _ = cri_call(ep, "RuntimeService", "StopContainer", req[..], resp, err, 15000);
}

fn container_remove(ep: const Endpoint&, cid_or_name: const u8[:], force: bool = true, remove_vols: bool = false) {
    let _ = remove_vols;
    if cid_or_name.len == 0 { return; }
    var cid: u8[>..] = [];
    var sb_id: u8[>..] = [];
    let by_name = container_find_by_label(ep, "kact.name", cid_or_name, "", "", cid, sb_id);
    if !by_name {
        cid.append(cid_or_name);
        let _ = find_container_sandbox(ep, cid_or_name, sb_id);
    }
    // Check if container owns an ephemeral sandbox before deleting
    var own_sb = false;
    {
        var sreq: u8[>..] = [];
        krun_cri::pb_write_string_field(sreq, 1, cid[..]);
        var sresp: u8[>..] = []; var serr: u8[>..] = [];
        if cri_call(ep, "RuntimeService", "ContainerStatus", sreq[..], sresp, serr, 5000) == 0 {
            var st: u8[>..] = []; var ov: u8[>..] = [];
            if pb_get_bytes(sresp[..], 1, st) && pb_get_map_val(st[..], 12, "kact.own-sandbox", ov) && ov[..] == "1" {
                own_sb = true;
            }
        }
    }
    if force { container_stop(ep, cid[..], 1); }
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, cid[..]);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let _ = cri_call(ep, "RuntimeService", "RemoveContainer", req[..], resp, err, 15000);
    if ep.state_dir.len > 0 {
        let _ = delete_file(str(ep.state_dir[..], "/kact-mounts/", cid[..], ".tsv")[..]);
    }
    if own_sb && sb_id.len > 0 && count_sandbox_containers(ep, sb_id[..]) == 0 {
        stop_and_remove_sandbox(ep, sb_id[..]);
    }
}

fn pod_route(ep: const Endpoint&, sid: const u8[:], ip: const u8[:], route: workspace_ctx::PodRoute&) -> bool {
    var req: u8[>..] = []; var resp: u8[>..] = []; var err: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, sid);
    krun_cri::pb_write_bool_field(req, 2, true);
    var status: u8[>..] = []; var network: u8[>..] = [];
    var id: u8[>..] = []; var addr: u8[>..] = []; var info: u8[>..] = [];
    if cri_call(ep, "RuntimeService", "PodSandboxStatus", req[..], resp, err, 5000) != 0 ||
       !pb_get_bytes(resp[..], 1, status) || !pb_get_bytes(status[..], 1, id) ||
       !pb_get_bytes(status[..], 5, network) || !pb_get_bytes(network[..], 1, addr) ||
       !pb_get_map_val(resp[..], 2, "krun.podSocketDir", info) ||
       !workspace_ctx::accepts_pod_route(id[..] == sid, addr[..] == ip, id.len, info.len) { return false; }
    route.sandbox_id.clear(); route.sandbox_id.append(id[..]);
    route.socket_info.clear(); route.socket_info.append(info[..]);
    return true;
}

fn container_inspect(ep: const Endpoint&, cid: const u8[:], p: val::Pool&) -> i64, u8[>..] {
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, cid);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "RuntimeService", "ContainerStatus", req[..], resp, err, 10000);
    if rc != 0 { return -1, str("krun ContainerStatus failed: ", err[..]); }
    var st: u8[>..] = [];
    if !pb_get_bytes(resp[..], 1, st) { return -1, str("empty ContainerStatus"); }

    let state_i = krun_dockerfile_ctx::classify_cri_state(pb_get_i64(st[..], 3, 3) as! i32);
    let exit_c = pb_get_i64(st[..], 7, 0);
    var log_p: u8[>..] = [];
    let _ = pb_get_bytes(st[..], 15, log_p);

    let obj = val::new_obj(p);
    val::obj_set_str(p, obj, "Id", cid);
    val::obj_set_str(p, obj, "LogPath", log_p[..]);

    let st_obj = val::new_obj(p);
    val::obj_set_bool(p, st_obj, "Running", state_i == krun_dockerfile_ctx::CRI_STATE_RUNNING);
    val::obj_set_int(p, st_obj, "ExitCode", exit_c);
    val::obj_set(p, obj, "State", st_obj);

    // Resolve Pod IP from PodSandboxStatus if available
    var pod_ip: u8[>..] = [];
    var sb_id: u8[>..] = [];
    if find_container_sandbox(ep, cid, sb_id) {
        var sbreq: u8[>..] = [];
        krun_cri::pb_write_string_field(sbreq, 1, sb_id[..]);
        var sbresp: u8[>..] = []; var sberr: u8[>..] = [];
        if cri_call(ep, "RuntimeService", "PodSandboxStatus", sbreq[..], sbresp, sberr, 5000) == 0 {
            var sbst: u8[>..] = []; var net_msg: u8[>..] = [];
            if pb_get_bytes(sbresp[..], 1, sbst) && pb_get_bytes(sbst[..], 5, net_msg) {
                let _ = pb_get_bytes(net_msg[..], 1, pod_ip);
            }
        }
    }
    if pod_ip.len == 0 { pod_ip.append("127.0.0.1"); }
    let ns_obj = val::new_obj(p);
    val::obj_set_str(p, ns_obj, "IPAddress", pod_ip[..]);
    val::obj_set(p, obj, "NetworkSettings", ns_obj);

    let cfg_obj = val::new_obj(p);
    val::obj_set(p, obj, "Config", cfg_obj);
    return obj, str("");
}

fn container_wait(ep: const Endpoint&, cid: const u8[:]) -> i64, u8[>..] {
    loop {
        var req: u8[>..] = [];
        krun_cri::pb_write_string_field(req, 1, cid);
        var resp: u8[>..] = []; var err: u8[>..] = [];
        let rc = cri_call(ep, "RuntimeService", "ContainerStatus", req[..], resp, err, 10000);
        if rc != 0 { return -1, str("krun ContainerStatus failed while waiting: ", err[..]); }
        var st: u8[>..] = [];
        if !pb_get_bytes(resp[..], 1, st) { return -1, str("empty ContainerStatus"); }
        let state_i = krun_dockerfile_ctx::classify_cri_state(pb_get_i64(st[..], 3, 3) as! i32);
        if krun_dockerfile_ctx::is_cri_terminal_state(state_i) {
            return pb_get_i64(st[..], 7, 0), str("");
        }
        if is_cancelled() { return -1, str("cancelled"); }
        sleep_ms(30);
    }
}

// Parse standard Kubernetes CRI log lines (`<ts> stdout|stderr F|P <text>`) into stdout/stderr buffers.
fn parse_cri_log_bytes(raw: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) {
    var pos: i64 = 0;
    while pos < raw.len {
        var nl = pos;
        while nl < raw.len && raw[nl] != '\n' { nl += 1; }
        let line = raw[pos..nl];
        let has_nl = nl < raw.len;
        pos = nl + 1;
        // Format: <ts> <stream> <tag> <msg>
        let s1 = find(line, " ");
        if s1 > 0 && s1 + 1 < line.len {
            let r1 = line[s1 + 1..];
            let s2 = find(r1, " ");
            if s2 > 0 && s2 + 1 < r1.len {
                let stream = r1[..s2];
                let r2 = r1[s2 + 1..];
                let s3 = find(r2, " ");
                if s3 > 0 && (stream == "stdout" || stream == "stderr") {
                    let msg = r2[s3 + 1..];
                    if stream == "stderr" {
                        stderr_out.append(msg);
                        if has_nl { stderr_out.push('\n'); }
                    } else {
                        stdout_out.append(msg);
                        if has_nl { stdout_out.push('\n'); }
                    }
                    continue;
                }
            }
        }
        stdout_out.append(line);
        if has_nl { stdout_out.push('\n'); }
    }
}

fn container_logs(ep: const Endpoint&, cid: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&) -> u8[>..] {
    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, cid);
    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "RuntimeService", "ContainerStatus", req[..], resp, err, 10000);
    if rc != 0 { return str("krun container_logs failed: ", err[..]); }
    var st: u8[>..] = []; var log_p: u8[>..] = [];
    if !pb_get_bytes(resp[..], 1, st) || !pb_get_bytes(st[..], 15, log_p) || log_p.len == 0 {
        return str("");
    }
    var raw: u8[>..] = [];
    if !read_file(log_p[..], raw) { return str(""); }
    parse_cri_log_bytes(raw[..], stdout_out, stderr_out);
    return str("");
}

// ── Exec (CRI v1 ExecSync) ──

fn append_sh_single_quoted(out: u8[>..]&, s: const u8[:]) {
    out.push('\'');
    for i in s.len {
        if s[i] == '\'' { out.append("'\"'\"'"); }
        else { out.push(s[i]); }
    }
    out.push('\'');
}

fn exec_run(ep: const Endpoint&, cid: const u8[:], cmd_arr_val: i64, env_arr_val: i64, p: val::Pool&,
            workdir: const u8[:], user: const u8[:], stdout_out: u8[>..]&, stderr_out: u8[>..]&,
            timeout_sec: i64 = 300) -> i64, u8[>..] {
    let _ = user;
    let eff_timeout = krun_dockerfile_ctx::clamp_exec_timeout_sec(timeout_sec);
    let n_cmd = if cmd_arr_val >= 0 { val::arr_len(p, cmd_arr_val) } else { 0 };
    if n_cmd == 0 { return -1, str("empty exec command"); }
    let n_env = if env_arr_val >= 0 && p.vals[env_arr_val].kind == val::KIND_ARR { val::arr_len(p, env_arr_val) } else { 0 };

    var req: u8[>..] = [];
    krun_cri::pb_write_string_field(req, 1, cid);

    if workdir.len > 0 || n_env > 0 {
        // Safely set workdir & env vars inside container before exec'ing argv verbatim (`exec "$@"`)
        var script: u8[>..] = [];
        if workdir.len > 0 {
            script.append("cd ");
            append_sh_single_quoted(script, workdir);
            script.append(" && ");
        }
        for i in n_env {
            let es = val::as_str(p, val::arr_get(p, env_arr_val, i));
            let eq = find(es, "=");
            if eq > 0 {
                let k = es[..eq];
                // Validate POSIX identifier before exporting
                var ok_id = true;
                for ki in k.len {
                    let c = k[ki];
                    let ok_c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || (ki > 0 && c >= '0' && c <= '9');
                    if !ok_c { ok_id = false; break; }
                }
                if ok_id {
                    script.append("export ");
                    script.append(k);
                    script.push('=');
                    append_sh_single_quoted(script, es[eq + 1..]);
                    script.append("; ");
                }
            }
        }
        script.append("exec \"$@\"");
        krun_cri::pb_write_string_field(req, 2, "/bin/sh");
        krun_cri::pb_write_string_field(req, 2, "-c");
        krun_cri::pb_write_string_field(req, 2, script[..]);
        krun_cri::pb_write_string_field(req, 2, "kact-exec");
        for i in n_cmd {
            krun_cri::pb_write_string_field(req, 2, val::as_str(p, val::arr_get(p, cmd_arr_val, i)));
        }
    } else {
        for i in n_cmd {
            krun_cri::pb_write_string_field(req, 2, val::as_str(p, val::arr_get(p, cmd_arr_val, i)));
        }
    }
    krun_cri::pb_write_int64_field(req, 3, eff_timeout);

    var resp: u8[>..] = []; var err: u8[>..] = [];
    let rc = cri_call(ep, "RuntimeService", "ExecSync", req[..], resp, err, (eff_timeout * 1000 + 5000) as! i32);
    if rc != 0 {
        return -1, str("krun ExecSync failed: ", err[..]);
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    let _ = pb_get_bytes(resp[..], 1, so);
    let _ = pb_get_bytes(resp[..], 2, se);
    stdout_out.append(so[..]);
    stderr_out.append(se[..]);
    let ec = pb_get_i64(resp[..], 3, 0);
    return ec, str("");
}

// ── Container Filesystem Archive I/O (Direct KRun Rootfs / Bind-Mount Resolution + Exec Fallback) ──

fn resolve_container_host_path(ep: const Endpoint&, cid: const u8[:], cont_path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if ep.state_dir.len == 0 || cid.len == 0 { return false; }
    let clean = val::path_clean(cont_path);
    // 1. Check recorded host bind mounts first (longest prefix wins)
    var mraw: u8[>..] = [];
    let mfile = str(ep.state_dir[..], "/kact-mounts/", cid, ".tsv");
    if read_file(mfile[..], mraw) {
        var best_len: i64 = -1;
        var best_host: u8[>..] = [];
        var best_rel: u8[>..] = [];
        var pos: i64 = 0;
        while pos < mraw.len {
            var nl = pos;
            while nl < mraw.len && mraw[nl] != '\n' { nl += 1; }
            let line = mraw[pos..nl];
            pos = nl + 1;
            let tab = find(line, "\t");
            if tab <= 0 { continue; }
            let hp = line[..tab];
            let cp = val::path_clean(line[tab + 1..]);
            if clean == cp || (starts_with(clean, cp[..]) && clean.len > cp.len && clean[cp.len] == '/') {
                if cp.len > best_len {
                    best_len = cp.len;
                    best_host.clear(); best_host.append(hp);
                    best_rel.clear();
                    if clean.len > cp.len { best_rel.append(clean[cp.len + 1..]); }
                }
            }
        }
        if best_len >= 0 {
            if best_rel.len > 0 { out.append(val::path_join(best_host[..], best_rel[..])); }
            else { out.append(best_host[..]); }
            return true;
        }
    }
    // 2. Direct KRun container rootfs / thin-snapshot upper layer (`<state_dir>/containers/<cid>/{rootfs,upper}`)
    let cbase = str(ep.state_dir[..], "/containers/", cid);
    let rootfs = str(cbase[..], "/rootfs");
    if stat_kind(rootfs[..], false) != 2 { return false; }
    var off: i64 = 0;
    while off < clean.len && clean[off] == '/' { off += 1; }
    let rel = clean[off..];
    if rel == ".." || starts_with(rel, "../") { return false; }
    if rel.len == 0 || rel == "." {
        let upper = str(cbase[..], "/upper");
        if stat_kind(upper[..], false) == 2 { out.append(upper[..]); }
        else { out.append(rootfs[..]); }
        return true;
    }
    let sl = find(rel, "/");
    let top = if sl > 0 { rel[..sl] } else { rel };
    let rfs_top = val::path_join(rootfs[..], top);
    if stat_kind(rfs_top[..], false) == 2 {
        out.append(val::path_join(rootfs[..], rel));
        return true;
    }
    let upper = str(cbase[..], "/upper");
    if stat_kind(upper[..], false) == 2 {
        out.append(val::path_join(upper[..], rel));
        return true;
    }
    out.append(val::path_join(rootfs[..], rel));
    return true;
}

fn extract_tar_to_dir(archive: const u8[:], dest_dir: const u8[:]) -> bool {
    if !val::mkdir_all(dest_dir) { return false; }
    var p = val::Pool { .. };
    var entries: tar::TarEntry[>..] = [];
    if !tar::parse_entries(archive, p, entries) { return false; }
    for entry in entries {
        let raw_name = val::sget(p, entry.name);
        let rel_buf = val::path_clean(raw_name);
        var off: i64 = 0;
        while off < rel_buf.len && rel_buf[off] == '/' { off += 1; }
        let rel = rel_buf[off..];
        if rel == "." || rel.len == 0 { continue; }
        if rel == ".." || starts_with(rel, "../") || find(rel, "\\") >= 0 { return false; }
        let full = val::path_join(dest_dir, rel);
        if entry.typeflag == tar::TYPE_DIR {
            if !val::mkdir_all(full[..]) { return false; }
        } else if entry.typeflag == tar::TYPE_REG || entry.typeflag == 0 {
            if !val::mkdir_all(val::path_dir(full[..])) { return false; }
            if !write_file(full[..], archive[entry.data_off..entry.data_off + entry.data_len]) { return false; }
            let _ = chmod(full[..], entry.mode & 511);
        }
    }
    return true;
}

fn container_put_archive(ep: const Endpoint&, cid: const u8[:], dest_path: const u8[:], tar_bytes: const u8[:]) -> u8[>..] {
    var host_dst: u8[>..] = [];
    if resolve_container_host_path(ep, cid, dest_path, host_dst) {
        if extract_tar_to_dir(tar_bytes, host_dst[..]) { return str(""); }
        return str("krun put_archive failed extracting into ", host_dst[..]);
    }
    // Fallback for external/remote state_dir: base64 + tar via ExecSync
    var b64: u8[>..] = [];
    base64::encode(b64, tar_bytes);
    var p = val::Pool { .. };
    let cmd = val::new_arr(p);
    val::arr_push(p, cmd, val::new_str(p, "/bin/sh"));
    val::arr_push(p, cmd, val::new_str(p, "-c"));
    var script: u8[>..] = [];
    script.append("mkdir -p ");
    append_sh_single_quoted(script, dest_path);
    script.append(" && printf '%s' ");
    append_sh_single_quoted(script, b64[..]);
    script.append(" | base64 -d | tar -xf - -C ");
    append_sh_single_quoted(script, dest_path);
    val::arr_push(p, cmd, val::new_str(p, script[..]));
    var so: u8[>..] = []; var se: u8[>..] = [];
    let ec, xerr = exec_run(ep, cid, cmd, -1, p, "", "", so, se, 60);
    if xerr.len > 0 || ec != 0 {
        return str("krun put_archive exec fallback failed: ", xerr[..], " ", se[..]);
    }
    return str("");
}

fn container_get_archive(ep: const Endpoint&, cid: const u8[:], src_path: const u8[:], tar_out: u8[>..]&) -> u8[>..] {
    tar_out.clear();
    var host_src: u8[>..] = [];
    if resolve_container_host_path(ep, cid, src_path, host_src) {
        let sk = stat_kind(host_src[..], false);
        if sk == 1 {
            var content: u8[>..] = [];
            if !read_file(host_src[..], content) { return str("krun get_archive failed reading file"); }
            tar::append_file_bytes(tar_out, val::path_base(host_src[..]), 420, content[..]);
            tar::finish(tar_out);
            return str("");
        }
        if sk == 2 {
            if !tar::pack_dir(host_src[..], "", false, false, tar_out) {
                return str("krun get_archive failed packing dir");
            }
            return str("");
        }
        return str("krun get_archive path not found: ", src_path);
    }
    // Fallback via ExecSync
    var p = val::Pool { .. };
    let cmd = val::new_arr(p);
    val::arr_push(p, cmd, val::new_str(p, "/bin/sh"));
    val::arr_push(p, cmd, val::new_str(p, "-c"));
    var script: u8[>..] = [];
    script.append("tar -cf - -C ");
    append_sh_single_quoted(script, val::path_dir(src_path));
    script.append(" ");
    append_sh_single_quoted(script, val::path_base(src_path));
    script.append(" | base64");
    val::arr_push(p, cmd, val::new_str(p, script[..]));
    var so: u8[>..] = []; var se: u8[>..] = [];
    let ec, xerr = exec_run(ep, cid, cmd, -1, p, "", "", so, se, 60);
    if xerr.len > 0 || ec != 0 { return str("krun get_archive exec fallback failed"); }
    // Strip newlines from base64 output
    var clean_b64: u8[>..] = [];
    for c in so[..] { if c != '\n' && c != '\r' && c != ' ' { clean_b64.push(c); } }
    if !base64::decode(tar_out, clean_b64[..]) { return str("krun get_archive base64 decode failed"); }
    return str("");
}

fn copy_file_to_container(ep: const Endpoint&, cid: const u8[:], dir_in_container: const u8[:],
                          rel_name: const u8[:], mode: i32, content: const u8[:]) -> u8[>..] {
    var archive: u8[>..] = [];
    tar::append_file_bytes(archive, rel_name, mode, content);
    tar::finish(archive);
    return container_put_archive(ep, cid, dir_in_container, archive);
}

fn read_file_from_container(ep: const Endpoint&, cid: const u8[:], path_in_container: const u8[:], out: u8[>..]&) -> bool {
    var host_p: u8[>..] = [];
    if resolve_container_host_path(ep, cid, path_in_container, host_p) && stat_kind(host_p[..], false) == 1 {
        return read_file(host_p[..], out);
    }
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

// ── Shared Shell/Container Option Parsers (Used by Actions Runner & Unit Tests) ──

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
            if eq > 0 { val::lower_into(trim(part[..eq]), lk); }
            else { val::lower_into(part, lk); }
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

        if flag == "--privileged" { val::obj_set_bool(p, hc_obj, "Privileged", if has_eq { val_s != "false" } else { true }); continue; }
        if flag == "--init" { val::obj_set_bool(p, hc_obj, "Init", if has_eq { val_s != "false" } else { true }); continue; }
        if flag == "--read-only" { val::obj_set_bool(p, hc_obj, "ReadonlyRootfs", if has_eq { val_s != "false" } else { true }); continue; }
        if flag == "--oom-kill-disable" { val::obj_set_bool(p, hc_obj, "OomKillDisable", if has_eq { val_s != "false" } else { true }); continue; }
        if flag == "--no-healthcheck" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            let tarr = val::new_arr(p);
            val::arr_push(p, tarr, val::new_str(p, "NONE"));
            val::obj_set(p, hcheck, "Test", tarr);
            continue;
        }

        if !has_eq && i < n {
            val_s = str(val::as_str(p, val::arr_get(p, toks, i)));
            i += 1;
        }
        if flag == "-e" || flag == "--env" { val::arr_push(p, env_arr, val::new_str(p, val_s)); }
        else if flag == "--env-file" {
            var ef: u8[>..] = [];
            if read_file(val_s, ef) {
                var pos: i64 = 0;
                while pos < ef.len {
                    var nl = pos;
                    while nl < ef.len && ef[nl] != '\n' { nl += 1; }
                    let line = trim(ef[pos..nl]);
                    if line.len > 0 && line[0] != '#' { val::arr_push(p, env_arr, val::new_str(p, line)); }
                    pos = nl + 1;
                }
            }
        } else if flag == "-v" || flag == "--volume" { val::arr_push(p, binds_arr, val::new_str(p, val_s)); }
        else if flag == "--mount" {
            let mobj = parse_mount_opt(p, val_s);
            if mounts_arr >= 0 { val::arr_push(p, mounts_arr, mobj); }
            else { let ma = ensure_arr_field(p, hc_obj, "Mounts"); val::arr_push(p, ma, mobj); }
        } else if flag == "--volumes-from" { val::arr_push(p, ensure_arr_field(p, hc_obj, "VolumesFrom"), val::new_str(p, val_s)); }
        else if flag == "--tmpfs" {
            let tm = ensure_obj_field(p, hc_obj, "Tmpfs");
            let col = find(val_s, ":");
            if col > 0 { val::obj_set_str(p, tm, val_s[..col], val_s[col + 1..]); }
            else if val_s.len > 0 { val::obj_set_str(p, tm, val_s, ""); }
        } else if flag == "-u" || flag == "--user" { val::obj_set_str(p, cfg_obj, "User", val_s); }
        else if flag == "-w" || flag == "--workdir" { val::obj_set_str(p, cfg_obj, "WorkingDir", val_s); }
        else if flag == "-h" || flag == "--hostname" { val::obj_set_str(p, cfg_obj, "Hostname", val_s); }
        else if flag == "--domainname" { val::obj_set_str(p, cfg_obj, "Domainname", val_s); }
        else if flag == "--network" || flag == "--net" { val::obj_set_str(p, hc_obj, "NetworkMode", val_s); }
        else if flag == "--userns" { val::obj_set_str(p, hc_obj, "UsernsMode", val_s); }
        else if flag == "--pid" { val::obj_set_str(p, hc_obj, "PidMode", val_s); }
        else if flag == "--ipc" { val::obj_set_str(p, hc_obj, "IpcMode", val_s); }
        else if flag == "--uts" { val::obj_set_str(p, hc_obj, "UTSMode", val_s); }
        else if flag == "--cgroupns" { val::obj_set_str(p, hc_obj, "CgroupnsMode", val_s); }
        else if flag == "--cgroup-parent" { val::obj_set_str(p, hc_obj, "CgroupParent", val_s); }
        else if flag == "--runtime" { val::obj_set_str(p, hc_obj, "Runtime", val_s); }
        else if flag == "--isolation" { val::obj_set_str(p, hc_obj, "Isolation", val_s); }
        else if flag == "--stop-signal" { val::obj_set_str(p, cfg_obj, "StopSignal", val_s); }
        else if flag == "--stop-timeout" {
            let st, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, cfg_obj, "StopTimeout", st); }
        } else if flag == "--add-host" { val::arr_push(p, ensure_arr_field(p, hc_obj, "ExtraHosts"), val::new_str(p, val_s)); }
        else if flag == "--cap-add" { val::arr_push(p, ensure_arr_field(p, hc_obj, "CapAdd"), val::new_str(p, val_s)); }
        else if flag == "--cap-drop" { val::arr_push(p, ensure_arr_field(p, hc_obj, "CapDrop"), val::new_str(p, val_s)); }
        else if flag == "--security-opt" { val::arr_push(p, ensure_arr_field(p, hc_obj, "SecurityOpt"), val::new_str(p, val_s)); }
        else if flag == "--group-add" { val::arr_push(p, ensure_arr_field(p, hc_obj, "GroupAdd"), val::new_str(p, val_s)); }
        else if flag == "--dns" { val::arr_push(p, ensure_arr_field(p, hc_obj, "Dns"), val::new_str(p, val_s)); }
        else if flag == "--dns-search" { val::arr_push(p, ensure_arr_field(p, hc_obj, "DnsSearch"), val::new_str(p, val_s)); }
        else if flag == "--dns-opt" || flag == "--dns-option" { val::arr_push(p, ensure_arr_field(p, hc_obj, "DnsOptions"), val::new_str(p, val_s)); }
        else if flag == "-l" || flag == "--label" {
            let lobj = ensure_obj_field(p, cfg_obj, "Labels");
            let leq = find(val_s, "=");
            if leq > 0 { val::obj_set_str(p, lobj, val_s[..leq], val_s[leq + 1..]); }
            else if val_s.len > 0 { val::obj_set_str(p, lobj, val_s, ""); }
        } else if flag == "--health-cmd" {
            let hcheck = ensure_obj_field(p, cfg_obj, "Healthcheck");
            let tarr = val::new_arr(p);
            val::arr_push(p, tarr, val::new_str(p, "CMD-SHELL"));
            val::arr_push(p, tarr, val::new_str(p, val_s));
            val::obj_set(p, hcheck, "Test", tarr);
        } else if flag == "--health-interval" { val::obj_set_int(p, ensure_obj_field(p, cfg_obj, "Healthcheck"), "Interval", parse_duration_ns(val_s)); }
        else if flag == "--health-timeout" { val::obj_set_int(p, ensure_obj_field(p, cfg_obj, "Healthcheck"), "Timeout", parse_duration_ns(val_s)); }
        else if flag == "--health-start-period" { val::obj_set_int(p, ensure_obj_field(p, cfg_obj, "Healthcheck"), "StartPeriod", parse_duration_ns(val_s)); }
        else if flag == "--health-retries" {
            let r, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, ensure_obj_field(p, cfg_obj, "Healthcheck"), "Retries", r); }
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
            if val_s == "-1" { val::obj_set_int(p, hc_obj, "MemorySwap", -1); }
            else { let sz, ok = parse_byte_size(val_s); if ok { val::obj_set_int(p, hc_obj, "MemorySwap", sz); } }
        } else if flag == "--memory-reservation" {
            let sz, ok = parse_byte_size(val_s);
            if ok { val::obj_set_int(p, hc_obj, "MemoryReservation", sz); }
        } else if flag == "--cpus" {
            let cf, ok = parse_flt(val_s);
            if ok && cf > 0.0 { val::obj_set_int(p, hc_obj, "NanoCpus", (cf * 1000000000.0) as! i64); }
        } else if flag == "-c" || flag == "--cpu-shares" {
            let cs, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, hc_obj, "CpuShares", cs); }
        } else if flag == "--pids-limit" {
            let pl, ok = parse_int(val_s, 10);
            if ok { val::obj_set_int(p, hc_obj, "PidsLimit", pl); }
        } else if flag == "--ulimit" {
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
            let devs = ensure_arr_field(p, hc_obj, "Devices");
            let d1 = find(val_s, ":");
            var host_d = str(val_s);
            var cont_d = str(val_s);
            var perms = str("rwm");
            if d1 > 0 {
                host_d = str(val_s[..d1]);
                let rem = val_s[d1 + 1..];
                let d2 = find(rem, ":");
                if d2 > 0 { cont_d = str(rem[..d2]); perms = str(rem[d2 + 1..]); }
                else if rem.len > 0 { cont_d = str(rem); }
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
            if val::eq_fold(val_s, "all") { val::obj_set_int(p, req, "Count", -1); }
            else {
                let cnt, ok = parse_int(val_s, 10);
                if ok { val::obj_set_int(p, req, "Count", cnt); }
            }
            val::arr_push(p, drs, req);
        }
    }
}
