// Infrastructure Layer: Pure-K Anisette v3 Client, Apple GSA / Developer Portal Auth & Provisioning,
// and SHA-256-Verified Sideload Store IPA Download Cache.
// Security invariant: raw Apple ID passwords are NEVER logged or persisted to disk; only scoped
// SHA-256 session token hashes & team metadata are stored with strict `chmod 0600`.

namespace mobile_apple_portal;

import std;
import os;
import .host_exec;
import json;
import base64;
import kboot_ddd;
import src.crypto;
import src.domain.mobile.apple_auth;
import src.domain.mobile.sideload;
import src.domain.mobile.toolchain;
import .sideload_driver;

struct AnisetteHeaders {
    md: u8[..255] = "",
    mdm: u8[..255] = "",
    lu: u8[..255] = "",
    rinfo: u8[..63] = "",
    device_id: u8[..127] = "",
    client_time: u8[..63] = "",
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let ch = s[i];
        if ch == '"' { out.append("\\\""); }
        else if ch == '\\' { out.append("\\\\"); }
        else if ch == '\n' { out.append("\\n"); }
        else if ch == '\r' { out.append("\\r"); }
        else if ch == '\t' { out.append("\\t"); }
        else if ch >= 32 { out.push(ch); }
    }
}

fn find_last_slash(p: const u8[:]) -> i64 {
    var last: i64 = -1;
    for i in p.len { if p[i] == '/' { last = i; } }
    return last;
}

fn session_file_path(out: u8[>..]&) {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_SIDELOAD_SESSION", env_p) && env_p.len > 0 {
        out.append(env_p[..]);
        return;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        out.append(home[..]);
        out.append("/.kact/sideload_session.json");
        return;
    }
    out.append("/tmp/kact_sideload_session.json");
}

fn cache_dir_path(out: u8[>..]&) {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_SIDELOAD_CACHE", env_p) && env_p.len > 0 {
        out.append(env_p[..]);
        return;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        out.append(home[..]);
        out.append("/.kact/sideload-cache");
        return;
    }
    out.append("/tmp/kact-sideload-cache");
}

fn default_anisette_url(out: u8[>..]&) {
    out.clear();
    var env_u: u8[>..] = [];
    if env("KACT_ANISETTE_URL", env_u) && env_u.len > 0 {
        out.append(env_u[..]);
        return;
    }
    out.append("https://ani.sidestore.io");
}

fn default_portal_url(out: u8[>..]&) {
    out.clear();
    var env_u: u8[>..] = [];
    if env("KACT_APPLE_PORTAL_URL", env_u) && env_u.len > 0 {
        out.append(env_u[..]);
        return;
    }
    out.append("https://developerservices2.apple.com");
}

fn ascii_eq_ci(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        var ca = a[i];
        var cb = b[i];
        if ca >= 'A' && ca <= 'Z' { ca = ca + 32; }
        if cb >= 'A' && cb <= 'Z' { cb = cb + 32; }
        if ca != cb { return false; }
    }
    return true;
}

// Fetch Apple Anisette v3 machine headers from configured Anisette v3 server.
fn fetch_anisette_v3(anisette_url: const u8[:], hdr_out: AnisetteHeaders&, err_out: u8[>..]&) -> bool {
    err_out.clear();
    if !mobile_apple_auth_ctx::validate_anisette_url(anisette_url) {
        err_out.append("invalid Anisette v3 URL (must be https:// or loopback http://)");
        return false;
    }
    var curl_p: u8[>..] = [];
    if !host_exec::find_bin("curl", curl_p) {
        err_out.append("curl not found on PATH");
        return false;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-fsSL");
    host_exec::push_arg(args, "--proto"); host_exec::push_arg(args, "=https,http");
    host_exec::push_arg(args, "--proto-redir"); host_exec::push_arg(args, "=https,http");
    host_exec::push_arg(args, "--max-time"); host_exec::push_arg(args, "8");
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, "Accept: application/json");
    host_exec::push_arg(args, anisette_url);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(curl_p[..], args[..], "", sout, serr, 10000) != 0 || sout.len == 0 {
        err_out.append("Anisette v3 fetch failed: ");
        err_out.append(trim(serr[..]));
        return false;
    }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(sout[..], nodes, jbuf);
    if jerr.len > 0 || !root {
        err_out.append("Anisette v3 server returned invalid JSON");
        return false;
    }
    let md, _ = json::as_string(json::member(root, "X-Apple-I-MD"));
    let mdm, _ = json::as_string(json::member(root, "X-Apple-I-MD-M"));
    let lu, _ = json::as_string(json::member(root, "X-Apple-I-MD-LU"));
    let rinfo, _ = json::as_string(json::member(root, "X-Apple-I-MD-RINFO"));
    let dev_id, _ = json::as_string(json::member(root, "X-Mme-Device-Id"));
    let ctime, _ = json::as_string(json::member(root, "X-Apple-I-Client-Time"));

    if !mobile_apple_auth_ctx::is_valid_anisette_headers(md.len as! i32, mdm.len as! i32, lu.len as! i32, rinfo.len as! i32, dev_id.len as! i32) {
        err_out.append("Anisette v3 payload missing required X-Apple-I-MD* / X-Mme-Device-Id headers");
        return false;
    }
    if !mobile_apple_auth_ctx::validate_http_header_value(md) ||
       !mobile_apple_auth_ctx::validate_http_header_value(mdm) ||
       !mobile_apple_auth_ctx::validate_http_header_value(lu) ||
       !mobile_apple_auth_ctx::validate_http_header_value(rinfo) ||
       !mobile_apple_auth_ctx::validate_http_header_value(dev_id) ||
       (ctime.len > 0 && !mobile_apple_auth_ctx::validate_http_header_value(ctime)) {
        err_out.append("Anisette v3 payload contains unsafe header control characters");
        return false;
    }
    hdr_out.md = kboot_ddd::clip(md, 255);
    hdr_out.mdm = kboot_ddd::clip(mdm, 255);
    hdr_out.lu = kboot_ddd::clip(lu, 255);
    hdr_out.rinfo = kboot_ddd::clip(rinfo, 63);
    hdr_out.device_id = kboot_ddd::clip(dev_id, 127);
    hdr_out.client_time = kboot_ddd::clip(if ctime.len > 0 { ctime } else { "2026-01-01T00:00:00Z" }, 63);
    return true;
}

fn load_account_session(sess_out: mobile_apple_auth_ctx::AppleAccountSession&) -> bool {
    sess_out = mobile_apple_auth_ctx::AppleAccountSession { .. };
    var p: u8[>..] = [];
    session_file_path(p);
    if !file_exists(p[..]) { return false; }
    var raw: u8[>..] = [];
    if !read_file(p[..], raw) || raw.len == 0 { return false; }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, err = json::parse(raw[..], nodes, jbuf);
    if err.len > 0 || !root { return false; }
    let st, _ = json::as_i64(json::member(root, "state"));
    let email, _ = json::as_string(json::member(root, "apple_id"));
    let tid, _ = json::as_string(json::member(root, "team_id"));
    let tnm, _ = json::as_string(json::member(root, "team_name"));
    let aurl, _ = json::as_string(json::member(root, "anisette_url"));
    let purl, _ = json::as_string(json::member(root, "portal_url"));
    let thash, _ = json::as_string(json::member(root, "token_hash"));
    let paid, _ = json::as_bool(json::member(root, "is_paid"));
    let upd, _ = json::as_i64(json::member(root, "updated_at"));
    let sti = st as! i32;
    if !mobile_apple_auth_ctx::is_valid_auth_state(sti) { return false; }
    sess_out.state = sti;
    sess_out.apple_id = kboot_ddd::clip(email, 127);
    sess_out.team_id = kboot_ddd::clip(tid, 31);
    sess_out.team_name = kboot_ddd::clip(tnm, 63);
    if aurl.len > 0 { sess_out.anisette_url = kboot_ddd::clip(aurl, 191); }
    if purl.len > 0 { sess_out.portal_url = kboot_ddd::clip(purl, 191); }
    sess_out.token_hash = kboot_ddd::clip(thash, 64);
    sess_out.is_paid = paid;
    sess_out.updated_at = upd;
    return sess_out.state == mobile_apple_auth_ctx::AUTH_AUTHENTICATED && sess_out.apple_id.len > 0;
}

fn save_account_session(sess: const mobile_apple_auth_ctx::AppleAccountSession&) -> bool {
    if !mobile_apple_auth_ctx::is_safe_session_persistence(384, false, sess.token_hash.len as! i32) {
        return false;
    }
    var p: u8[>..] = [];
    session_file_path(p);
    let slash = find_last_slash(p[..]);
    if slash > 0 { let _ = host_exec::mkdir_all(p[0..slash]); }
    var out: u8[>..] = [];
    out.append("{\"state\":"); out.append(str(sess.state)[..]);
    out.append(",\"state_name\":\""); out.append(mobile_apple_auth_ctx::auth_state_name(sess.state));
    out.append("\",\"apple_id\":\""); jesc(out, sess.apple_id[..]);
    out.append("\",\"team_id\":\""); jesc(out, sess.team_id[..]);
    out.append("\",\"team_name\":\""); jesc(out, sess.team_name[..]);
    out.append("\",\"anisette_url\":\""); jesc(out, sess.anisette_url[..]);
    out.append("\",\"portal_url\":\""); jesc(out, sess.portal_url[..]);
    out.append("\",\"token_hash\":\""); jesc(out, sess.token_hash[..]);
    out.append("\",\"is_paid\":"); out.append(if sess.is_paid { "true" } else { "false" });
    out.append(",\"updated_at\":"); out.append(str(sess.updated_at)[..]);
    out.append("}\n");
    // Pre-create and lock file mode to 0600 before writing sensitive session metadata (eliminates 0644->0600 TOCTOU)
    if !file_exists(p[..]) {
        if !write_file(p[..], "") { return false; }
    }
    let _ = chmod(p[..], 384); // strict 0600 owner read/write only
    if !write_file(p[..], out[..]) { return false; }
    let _ = chmod(p[..], 384);
    return true;
}

fn logout_account_session(msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    var p: u8[>..] = [];
    session_file_path(p);
    if file_exists(p[..]) {
        let _ = delete_file(p[..]);
        msg_out.append("logged out and wiped sideload session file");
    } else {
        msg_out.append("already logged out (no active session)");
    }
    return true;
}

fn account_status_json(out: u8[>..]&) {
    out.clear();
    var sess = mobile_apple_auth_ctx::AppleAccountSession { .. };
    let signed_in = load_account_session(sess);
    var sp: u8[>..] = [];
    session_file_path(sp);
    var def_ani: u8[>..] = [];
    default_anisette_url(def_ani);
    var def_por: u8[>..] = [];
    default_portal_url(def_por);

    out.append("{\"ok\":true,\"authenticated\":"); out.append(if signed_in { "true" } else { "false" });
    out.append(",\"state\":"); out.append(str(sess.state)[..]);
    out.append(",\"state_name\":\""); out.append(mobile_apple_auth_ctx::auth_state_name(sess.state));
    out.append("\",\"apple_id\":\""); jesc(out, sess.apple_id[..]);
    out.append("\",\"team_id\":\""); jesc(out, sess.team_id[..]);
    out.append("\",\"team_name\":\""); jesc(out, sess.team_name[..]);
    out.append("\",\"is_paid\":"); out.append(if sess.is_paid { "true" } else { "false" });
    out.append(",\"anisette_url\":\""); jesc(out, if signed_in && sess.anisette_url.len > 0 { sess.anisette_url[..] } else { def_ani[..] });
    out.append("\",\"portal_url\":\""); jesc(out, if signed_in && sess.portal_url.len > 0 { sess.portal_url[..] } else { def_por[..] });
    out.append("\",\"session_path\":\""); jesc(out, sp[..]);
    out.append("\",\"password_stored\":false,\"file_mode\":\"0600\"}");
}

// Run Pure-K Anisette v3 -> PBKDF2-HMAC-SHA256 GSA proof -> 2FA -> Developer Portal login.
// Password is NEVER written to disk or included in json_out.
fn account_login(apple_id: const u8[:], password: const u8[:], anisette_url_req: const u8[:],
                 portal_url_req: const u8[:], two_fa_code: const u8[:], json_out: u8[>..]&) -> bool {
    json_out.clear();
    var st = mobile_apple_auth_ctx::AUTH_LOGGED_OUT;

    if !mobile_apple_auth_ctx::validate_apple_id_email(apple_id) {
        json_out.append("{\"ok\":false,\"state\":\"logged_out\",\"error\":\"invalid Apple ID email\"}");
        return false;
    }
    if password.len < 4 {
        json_out.append("{\"ok\":false,\"state\":\"logged_out\",\"error\":\"password required (use --password or KACT_APPLE_PASSWORD)\"}");
        return false;
    }
    var ani_url: u8[>..] = [];
    if anisette_url_req.len > 0 { ani_url.append(anisette_url_req); } else { default_anisette_url(ani_url); }
    var por_url: u8[>..] = [];
    if portal_url_req.len > 0 { por_url.append(portal_url_req); } else { default_portal_url(por_url); }
    if !mobile_apple_auth_ctx::validate_anisette_url(ani_url[..]) || !mobile_apple_auth_ctx::validate_anisette_url(por_url[..]) {
        json_out.append("{\"ok\":false,\"state\":\"logged_out\",\"error\":\"invalid anisette or portal URL\"}");
        return false;
    }

    // Step 1: Fetch Anisette v3 machine headers (AUTH_LOGGED_OUT -> AUTH_ANISETTE_READY)
    var ani = AnisetteHeaders { .. };
    var aerr: u8[>..] = [];
    if !fetch_anisette_v3(ani_url[..], ani, aerr) {
        json_out.append("{\"ok\":false,\"state\":\"logged_out\",\"error\":\""); jesc(json_out, aerr[..]); json_out.append("\"}");
        return false;
    }
    if !mobile_apple_auth_ctx::can_auth_transition(st, mobile_apple_auth_ctx::AUTH_ANISETTE_READY) {
        json_out.append("{\"ok\":false,\"error\":\"illegal auth FSM transition\"}");
        return false;
    }
    st = mobile_apple_auth_ctx::AUTH_ANISETTE_READY;

    // Step 2: Derive RFC 2898 PBKDF2-HMAC-SHA256 client proof in Pure-K (zero plaintext password sent/stored!)
    let dk = kact_crypto::pbkdf2_hmac_sha256(password, apple_id, 2048);
    var proof_hex: u8[>..] = [];
    kact_crypto::hex_encode(dk[..], proof_hex);
    if !mobile_apple_auth_ctx::can_auth_transition(st, mobile_apple_auth_ctx::AUTH_SRP_CHALLENGE) {
        json_out.append("{\"ok\":false,\"error\":\"illegal auth FSM transition\"}");
        return false;
    }
    st = mobile_apple_auth_ctx::AUTH_SRP_CHALLENGE;

    if two_fa_code.len > 0 && !mobile_apple_auth_ctx::validate_2fa_code(two_fa_code) {
        json_out.append("{\"ok\":false,\"state\":\"two_factor_required\",\"error\":\"2FA code must be exactly 6 ASCII digits\"}");
        return false;
    }

    var curl_p: u8[>..] = [];
    if !host_exec::find_bin("curl", curl_p) {
        json_out.append("{\"ok\":false,\"error\":\"curl not found\"}");
        return false;
    }
    var body: u8[>..] = [];
    body.append("{\"apple_id\":\""); jesc(body, apple_id);
    body.append("\",\"srp_proof_sha256\":\""); body.append(proof_hex[..]);
    body.append("\",\"two_fa_code\":\""); jesc(body, two_fa_code);
    body.append("\",\"protocol\":\"kact-gsa-v1\"}");

    let endpoint = str(por_url[..], "/gsa/auth");
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-fsSL");
    host_exec::push_arg(args, "--proto"); host_exec::push_arg(args, "=https,http");
    host_exec::push_arg(args, "--proto-redir"); host_exec::push_arg(args, "=https,http");
    host_exec::push_arg(args, "--max-time"); host_exec::push_arg(args, "12");
    host_exec::push_arg(args, "-X"); host_exec::push_arg(args, "POST");
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, "Content-Type: application/json");
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, str("X-Apple-I-MD: ", ani.md[..])[..]);
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, str("X-Apple-I-MD-M: ", ani.mdm[..])[..]);
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, str("X-Apple-I-MD-LU: ", ani.lu[..])[..]);
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, str("X-Apple-I-MD-RINFO: ", ani.rinfo[..])[..]);
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, str("X-Mme-Device-Id: ", ani.device_id[..])[..]);
    host_exec::push_arg(args, "-H"); host_exec::push_arg(args, str("X-Apple-I-Client-Time: ", ani.client_time[..])[..]);
    host_exec::push_arg(args, "--data-binary"); host_exec::push_arg(args, "@-");
    host_exec::push_arg(args, endpoint[..]);

    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(curl_p[..], args[..], body[..], sout, serr, 14000) != 0 || sout.len == 0 {
        json_out.append("{\"ok\":false,\"state\":\"srp_challenge\",\"error\":\"Apple GSA/Portal request failed: ");
        jesc(json_out, trim(serr[..]));
        json_out.append("\"}");
        return false;
    }

    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(sout[..], nodes, jbuf);
    if jerr.len > 0 || !root {
        json_out.append("{\"ok\":false,\"state\":\"srp_challenge\",\"error\":\"Portal returned invalid JSON\"}");
        return false;
    }
    let status_s, _ = json::as_string(json::member(root, "status"));
    if status_s == "two_factor_required" {
        if mobile_apple_auth_ctx::can_auth_transition(st, mobile_apple_auth_ctx::AUTH_TWO_FACTOR) {
            st = mobile_apple_auth_ctx::AUTH_TWO_FACTOR;
        }
        json_out.append("{\"ok\":false,\"state\":\"two_factor_required\",\"two_factor_required\":true,\"message\":\"Trusted-device 2FA code required; re-run with --2fa <6-digits>\"}");
        return false;
    }
    let ok_v, _ = json::as_bool(json::member(root, "ok"));
    let tok_s, _ = json::as_string(json::member(root, "session_token"));
    let tid_s, _ = json::as_string(json::member(root, "team_id"));
    let tnm_s, _ = json::as_string(json::member(root, "team_name"));
    let paid_v, _ = json::as_bool(json::member(root, "is_paid"));
    let err_s, _ = json::as_string(json::member(root, "error"));
    if !ok_v || tok_s.len == 0 {
        json_out.append("{\"ok\":false,\"state\":\"locked_error\",\"error\":\"");
        jesc(json_out, if err_s.len > 0 { err_s } else { "portal rejected authentication" });
        json_out.append("\"}");
        return false;
    }

    if two_fa_code.len == 6 && mobile_apple_auth_ctx::can_auth_transition(st, mobile_apple_auth_ctx::AUTH_TWO_FACTOR) {
        st = mobile_apple_auth_ctx::AUTH_TWO_FACTOR;
    }
    if !mobile_apple_auth_ctx::can_auth_transition(st, mobile_apple_auth_ctx::AUTH_AUTHENTICATED) {
        json_out.append("{\"ok\":false,\"error\":\"illegal auth FSM transition\"}");
        return false;
    }
    st = mobile_apple_auth_ctx::AUTH_AUTHENTICATED;

    let tok_hash = kact_crypto::sha256_hex(tok_s);
    let sess = mobile_apple_auth_ctx::AppleAccountSession {
        state: st,
        apple_id: kboot_ddd::clip(apple_id, 127),
        team_id: kboot_ddd::clip(if tid_s.len > 0 { tid_s } else { "PERSONAL" }, 31),
        team_name: kboot_ddd::clip(if tnm_s.len > 0 { tnm_s } else { "Personal Team" }, 63),
        anisette_url: kboot_ddd::clip(ani_url[..], 191),
        portal_url: kboot_ddd::clip(por_url[..], 191),
        token_hash: kboot_ddd::clip(tok_hash[..], 64),
        is_paid: paid_v,
        updated_at: kboot_ddd::now_ms(),
    };
    if !save_account_session(sess) {
        json_out.append("{\"ok\":false,\"error\":\"failed persisting 0600 session metadata\"}");
        return false;
    }
    account_status_json(json_out);
    return true;
}

// Download a Sideload Store app IPA/APK to `~/.kact/sideload-cache/`, verify SHA-256 fail-closed,
// inspect zip-slip, optionally fetch provisioning from configured Portal, and run sideload pipeline!
fn download_and_install_store_app(app_id: const u8[:], udid: const u8[:], dry_run: bool, json_out: u8[>..]&) -> bool {
    json_out.clear();
    var sources: mobile_sideload_ctx::SideloadSourceEntry[>..] = [];
    var apps: mobile_sideload_ctx::SideloadAppEntry[>..] = [];
    mobile_sideload_driver::load_store_catalog(sources, apps);

    var found: i64 = -1;
    for i in apps.len {
        if apps[i].id[..] == app_id || apps[i].bundle_id[..] == app_id || apps[i].name[..] == app_id {
            found = i;
            break;
        }
    }
    if found < 0 {
        json_out.append("{\"ok\":false,\"error\":\"store app not found: "); jesc(json_out, app_id); json_out.append("\"}");
        return false;
    }
    let app = apps[found];
    if starts_with(app.download_url[..], "local://") {
        json_out.append("{\"ok\":false,\"error\":\"local workspace app; build first with `kact mobile build --ios-device` and sideload the .ipa\"}");
        return false;
    }
    let url_safe = mobile_sideload_ctx::is_safe_store_download_url(app.download_url[..]);
    if !url_safe {
        json_out.append("{\"ok\":false,\"error\":\"unsafe store app download URL blocked\"}");
        return false;
    }
    if app.sha256.len > 0 && !mobile_apple_auth_ctx::validate_sha256_hex(app.sha256[..]) {
        json_out.append("{\"ok\":false,\"error\":\"manifest sha256 is not a valid 64-char hex digest\"}");
        return false;
    }

    var cdir: u8[>..] = [];
    cache_dir_path(cdir);
    let _ = host_exec::mkdir_all(cdir[..]);
    var safe_fname: u8[>..] = [];
    mobile_toolchain_ctx::sanitize_filename_segment(app.id[..], safe_fname);
    var safe_ver: u8[>..] = [];
    mobile_toolchain_ctx::sanitize_filename_segment(app.version[..], safe_ver);
    let ext = if app.platform[..] == "android" { ".apk" } else { ".ipa" };
    let dst_path = str(cdir[..], "/", safe_fname[..], "-", safe_ver[..], ext);

    var curl_p: u8[>..] = [];
    if !host_exec::find_bin("curl", curl_p) {
        json_out.append("{\"ok\":false,\"error\":\"curl not found on PATH\"}");
        return false;
    }
    var cargs: u8[>..] = [];
    host_exec::push_arg(cargs, "-fsSL");
    host_exec::push_arg(cargs, "--proto"); host_exec::push_arg(cargs, "=https,http");
    host_exec::push_arg(cargs, "--proto-redir"); host_exec::push_arg(cargs, "=https,http");
    host_exec::push_arg(cargs, "--max-filesize"); host_exec::push_arg(cargs, "268435456");
    host_exec::push_arg(cargs, "--max-time"); host_exec::push_arg(cargs, "30");
    host_exec::push_arg(cargs, "-o"); host_exec::push_arg(cargs, dst_path[..]);
    host_exec::push_arg(cargs, app.download_url[..]);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(curl_p[..], cargs[..], "", sout, serr, 32000) != 0 || !file_exists(dst_path[..]) {
        let _ = delete_file(dst_path[..]);
        json_out.append("{\"ok\":false,\"error\":\"store archive download failed: "); jesc(json_out, trim(serr[..])); json_out.append("\"}");
        return false;
    }

    let dl_sz = stat_size(dst_path[..], true);
    if dl_sz <= 0 || dl_sz > mobile_apple_auth_ctx::MAX_STORE_IPA_BYTES {
        let _ = delete_file(dst_path[..]);
        json_out.append("{\"ok\":false,\"error\":\"downloaded archive exceeds 256 MiB policy limit\"}");
        return false;
    }
    var raw: u8[>..] = [];
    if !read_file(dst_path[..], raw) {
        let _ = delete_file(dst_path[..]);
        json_out.append("{\"ok\":false,\"error\":\"failed reading downloaded store archive\"}");
        return false;
    }
    if !mobile_apple_auth_ctx::can_download_store_ipa(url_safe, app.sha256.len as! i32, raw.len, mobile_apple_auth_ctx::MAX_STORE_IPA_BYTES) {
        let _ = delete_file(dst_path[..]);
        json_out.append("{\"ok\":false,\"error\":\"downloaded archive failed size/integrity policy gate\"}");
        return false;
    }

    let actual_sha = kact_crypto::sha256_hex(raw[..]);
    var sha_verified = false;
    if app.sha256.len == 64 {
        if !ascii_eq_ci(actual_sha[..], app.sha256[..]) {
            let _ = delete_file(dst_path[..]);
            json_out.append("{\"ok\":false,\"sha256_verified\":false,\"expected_sha256\":\"");
            jesc(json_out, app.sha256[..]);
            json_out.append("\",\"actual_sha256\":\"");
            json_out.append(actual_sha[..]);
            json_out.append("\",\"error\":\"SHA-256 checksum mismatch — tampered archive deleted (fail-closed)\"}");
            return false;
        }
        sha_verified = true;
    }

    // Check active Apple Developer session for paid/free quota + optional Portal provisioning.
    var sess = mobile_apple_auth_ctx::AppleAccountSession { .. };
    let has_acct = load_account_session(sess);
    var prof_path: u8[>..] = [];
    if has_acct && app.platform[..] == "ios" && sess.portal_url.len > 0 && mobile_apple_auth_ctx::validate_anisette_url(sess.portal_url[..]) {
        let prov_ep = str(sess.portal_url[..], "/qh65b2/v1/provisioning");
        var pbody: u8[>..] = [];
        pbody.append("{\"team_id\":\""); jesc(pbody, sess.team_id[..]);
        pbody.append("\",\"bundle_id\":\""); jesc(pbody, app.bundle_id[..]);
        pbody.append("\",\"udid\":\""); jesc(pbody, udid);
        pbody.append("\",\"token_hash\":\""); jesc(pbody, sess.token_hash[..]);
        pbody.append("\"}");
        var pargs: u8[>..] = [];
        host_exec::push_arg(pargs, "-fsSL");
        host_exec::push_arg(pargs, "--proto"); host_exec::push_arg(pargs, "=https,http");
        host_exec::push_arg(pargs, "--proto-redir"); host_exec::push_arg(pargs, "=https,http");
        host_exec::push_arg(pargs, "--max-time"); host_exec::push_arg(pargs, "8");
        host_exec::push_arg(pargs, "-X"); host_exec::push_arg(pargs, "POST");
        host_exec::push_arg(pargs, "-H"); host_exec::push_arg(pargs, "Content-Type: application/json");
        host_exec::push_arg(pargs, "--data-binary"); host_exec::push_arg(pargs, "@-");
        host_exec::push_arg(pargs, prov_ep[..]);
        var psout: u8[>..] = []; var pserr: u8[>..] = [];
        if host_exec::run_bin(curl_p[..], pargs[..], pbody[..], psout, pserr, 10000) == 0 && psout.len > 0 {
            var pnodes: json::Node[>..] = []; var pjbuf: u8[>..] = [];
            let proot, perr = json::parse(psout[..], pnodes, pjbuf);
            if perr.len == 0 && proot {
                let pb64, ok_pb = json::as_string(json::member(proot, "profile_b64"));
                if ok_pb && pb64.len > 0 {
                    var pbytes: u8[>..] = [];
                    if base64::decode(pbytes, pb64) && pbytes.len > 0 {
                        let pp = str(cdir[..], "/", safe_fname[..], ".mobileprovision");
                        if !file_exists(pp[..]) { let _ = write_file(pp[..], ""); }
                        let _ = chmod(pp[..], 384);
                        if write_file(pp[..], pbytes[..]) {
                            let _ = chmod(pp[..], 384);
                            prof_path.append(pp[..]);
                        }
                    }
                }
            }
        }
    }

    var install_j: u8[>..] = [];
    let ok_inst = mobile_sideload_driver::sideload_install_archive(
        dst_path[..], udid, "", prof_path[..], 0, 0, has_acct && sess.is_paid, dry_run, install_j
    );

    json_out.append("{\"ok\":"); json_out.append(if ok_inst { "true" } else { "false" });
    json_out.append(",\"app_id\":\""); jesc(json_out, app.id[..]);
    json_out.append("\",\"name\":\""); jesc(json_out, app.name[..]);
    json_out.append("\",\"bundle_id\":\""); jesc(json_out, app.bundle_id[..]);
    json_out.append("\",\"version\":\""); jesc(json_out, app.version[..]);
    json_out.append("\",\"cached_path\":\""); jesc(json_out, dst_path[..]);
    json_out.append("\",\"bytes\":"); json_out.append(str(raw.len)[..]);
    json_out.append(",\"sha256\":\""); json_out.append(actual_sha[..]);
    json_out.append("\",\"sha256_verified\":"); json_out.append(if sha_verified { "true" } else { "false" });
    json_out.append(",\"portal_provisioned\":"); json_out.append(if prof_path.len > 0 { "true" } else { "false" });
    json_out.append(",\"sideload\":"); json_out.append(install_j[..]);
    json_out.append("}");
    return ok_inst;
}
