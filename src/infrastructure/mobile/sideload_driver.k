// Infrastructure Layer: Pure-K Sideload Store, IPA/APK Archive Inspector,
// Apple Signing Identity / Pairing File Manager, and iOS/Android Device Sideloader.
// Modeled on nab138/iloader & AltStore/SideStore JSON Source format (zero Tauri/JS/WebView).

namespace mobile_sideload_driver;

import std;
import os;
import .host_exec;
import json;
import kboot_ddd;
import src.crypto;
import src.domain.mobile.sideload;
import src.domain.mobile.toolchain;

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

fn store_config_path(out: u8[>..]&) {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_SIDELOAD_STORE", env_p) && env_p.len > 0 {
        out.append(env_p[..]);
        return;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        out.append(home[..]);
        out.append("/.kact/sideload_store.json");
        return;
    }
    out.append("/tmp/kact_sideload_store.json");
}

fn seed_builtin_catalog(sources: mobile_sideload_ctx::SideloadSourceEntry[>..]&,
                        apps: mobile_sideload_ctx::SideloadAppEntry[>..]&) {
    sources.push(mobile_sideload_ctx::SideloadSourceEntry {
        id: kboot_ddd::clip("builtin", 31),
        name: kboot_ddd::clip("KAct Curated Sideload Store", 63),
        url: kboot_ddd::clip("builtin://kact-mobile-store", 255),
        app_count: 5,
        enabled: true,
    });
    apps.push(mobile_sideload_ctx::SideloadAppEntry {
        id: kboot_ddd::clip("kui-notes", 47),
        name: kboot_ddd::clip("KUI Notes Mobile", 63),
        bundle_id: kboot_ddd::clip("dev.kense.notes", 127),
        version: kboot_ddd::clip("0.2.0", 31),
        platform: kboot_ddd::clip("ios", 15),
        source_id: kboot_ddd::clip("builtin", 31),
        download_url: kboot_ddd::clip("local://workspace/app.k", 255),
        summary: kboot_ddd::clip("Pure-K KUI+KGPUI KMOB v2 local project build", 127),
        needs_pairing: false,
    });
    apps.push(mobile_sideload_ctx::SideloadAppEntry {
        id: kboot_ddd::clip("sidestore", 47),
        name: kboot_ddd::clip("SideStore", 63),
        bundle_id: kboot_ddd::clip("com.SideStore.SideStore", 127),
        version: kboot_ddd::clip("0.6.1", 31),
        platform: kboot_ddd::clip("ios", 15),
        source_id: kboot_ddd::clip("builtin", 31),
        download_url: kboot_ddd::clip("https://github.com/SideStore/SideStore/releases/latest/download/SideStore.ipa", 255),
        summary: kboot_ddd::clip("On-device iOS sideloading store (auto-places pairing file)", 127),
        needs_pairing: true,
    });
    apps.push(mobile_sideload_ctx::SideloadAppEntry {
        id: kboot_ddd::clip("livecontainer", 47),
        name: kboot_ddd::clip("LiveContainer", 63),
        bundle_id: kboot_ddd::clip("com.kdt.livecontainer", 127),
        version: kboot_ddd::clip("3.5.0", 31),
        platform: kboot_ddd::clip("ios", 15),
        source_id: kboot_ddd::clip("builtin", 31),
        download_url: kboot_ddd::clip("https://github.com/LiveContainer/LiveContainer/releases/latest/download/LiveContainer.ipa", 255),
        summary: kboot_ddd::clip("Run unlimited iOS IPAs inside 1 free sideload slot", 127),
        needs_pairing: true,
    });
    apps.push(mobile_sideload_ctx::SideloadAppEntry {
        id: kboot_ddd::clip("stikdebug", 47),
        name: kboot_ddd::clip("StikDebug", 63),
        bundle_id: kboot_ddd::clip("com.stik.debug", 127),
        version: kboot_ddd::clip("2.1.0", 31),
        platform: kboot_ddd::clip("ios", 15),
        source_id: kboot_ddd::clip("builtin", 31),
        download_url: kboot_ddd::clip("https://github.com/StephenDev0/StikDebug/releases/latest/download/StikDebug.ipa", 255),
        summary: kboot_ddd::clip("On-device iOS JIT debugger & pairing file helper", 127),
        needs_pairing: true,
    });
    apps.push(mobile_sideload_ctx::SideloadAppEntry {
        id: kboot_ddd::clip("feather", 47),
        name: kboot_ddd::clip("Feather", 63),
        bundle_id: kboot_ddd::clip("kh.crysalis.feather", 127),
        version: kboot_ddd::clip("1.4.0", 31),
        platform: kboot_ddd::clip("ios", 15),
        source_id: kboot_ddd::clip("builtin", 31),
        download_url: kboot_ddd::clip("https://github.com/khcrysalis/Feather/releases/latest/download/Feather.ipa", 255),
        summary: kboot_ddd::clip("Fast on-device iOS IPA signer & AltStore source browser", 127),
        needs_pairing: true,
    });
}

// Parse an AltStore / SideStore compatible JSON source into `apps_out`.
fn parse_altstore_source_json(raw: const u8[:], src_id: const u8[:], src_name_out: u8[>..]&,
                              apps_out: mobile_sideload_ctx::SideloadAppEntry[>..]&) -> i32 {
    src_name_out.clear();
    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, jerr = json::parse(raw, nodes, jbuf);
    if jerr.len > 0 { return -1; }
    let sname, ok_sn = json::as_string(json::member(root, "name"));
    if ok_sn && sname.len > 0 { src_name_out.append(sname); } else { src_name_out.append(src_id); }

    let arr = json::member(root, "apps");
    var added: i32 = 0;
    if !arr { return 0; }
    var it = arr.first;
    while it {
        if apps_out.len >= 64 { break; }
        let nm, ok_nm = json::as_string(json::member(it, "name"));
        let bid, ok_bid = json::as_string(json::member(it, "bundleIdentifier"));
        if ok_nm && ok_bid && nm.len > 0 && mobile_toolchain_ctx::validate_bundle_id(bid) {
            var ver_s: u8[..31] = "1.0.0";
            let v1, ok_v1 = json::as_string(json::member(it, "version"));
            if ok_v1 && v1.len > 0 { ver_s = kboot_ddd::clip(v1, 31); }
            var dl_s: u8[..255] = "";
            let d1, ok_d1 = json::as_string(json::member(it, "downloadURL"));
            if ok_d1 && d1.len > 0 { dl_s = kboot_ddd::clip(d1, 255); }
            var sha_s: u8[..64] = "";
            let sh1, ok_sh1 = json::as_string(json::member(it, "sha256"));
            if ok_sh1 && sh1.len > 0 { sha_s = kboot_ddd::clip(sh1, 64); }
            let vers = json::member(it, "versions");
            if vers {
                let v0 = vers.first;
                if v0 {
                    let vv, ok_vv = json::as_string(json::member(v0, "version"));
                    if ok_vv && vv.len > 0 { ver_s = kboot_ddd::clip(vv, 31); }
                    let vd, ok_vd = json::as_string(json::member(v0, "downloadURL"));
                    if ok_vd && vd.len > 0 { dl_s = kboot_ddd::clip(vd, 255); }
                    let vs, ok_vs = json::as_string(json::member(v0, "sha256"));
                    if ok_vs && vs.len > 0 { sha_s = kboot_ddd::clip(vs, 64); }
                }
            }
            let desc_s, _ = json::as_string(json::member(it, "localizedDescription"));
            let plat_s, ok_pl = json::as_string(json::member(it, "platform"));
            let plat = if ok_pl && plat_s == "android" { "android" } else { "ios" };
            let app_id = str(src_id, ":", kboot_ddd::clip(bid, 24)[..]);
            apps_out.push(mobile_sideload_ctx::SideloadAppEntry {
                id: kboot_ddd::clip(app_id[..], 47),
                name: kboot_ddd::clip(nm, 63),
                bundle_id: kboot_ddd::clip(bid, 127),
                version: ver_s,
                platform: kboot_ddd::clip(plat, 15),
                source_id: kboot_ddd::clip(src_id, 31),
                download_url: dl_s,
                sha256: sha_s,
                summary: kboot_ddd::clip(desc_s, 127),
                needs_pairing: mobile_sideload_ctx::is_known_pairing_app(nm),
            });
            added += 1;
        }
        it .= it.next;
    }
    return added;
}

fn save_custom_sources(sources: const mobile_sideload_ctx::SideloadSourceEntry[:],
                       custom_apps: const mobile_sideload_ctx::SideloadAppEntry[:]) -> bool {
    var cfg_p: u8[>..] = [];
    store_config_path(cfg_p);
    let slash = find_last_slash(cfg_p[..]);
    if slash > 0 { let _ = host_exec::mkdir_all(cfg_p[0..slash]); }
    var out: u8[>..] = [];
    out.append("{\"sources\":[");
    var sc: i32 = 0;
    for i in sources.len {
        if sources[i].id[..] == "builtin" { continue; }
        if sc > 0 { out.push(','); }
        out.append("{\"id\":\""); jesc(out, sources[i].id[..]);
        out.append("\",\"name\":\""); jesc(out, sources[i].name[..]);
        out.append("\",\"url\":\""); jesc(out, sources[i].url[..]);
        out.append("\",\"app_count\":"); out.append(str(sources[i].app_count)[..]);
        out.append("}");
        sc += 1;
    }
    out.append("],\"apps\":[");
    var ac: i32 = 0;
    for i in custom_apps.len {
        if custom_apps[i].source_id[..] == "builtin" { continue; }
        if ac > 0 { out.push(','); }
        out.append("{\"id\":\""); jesc(out, custom_apps[i].id[..]);
        out.append("\",\"name\":\""); jesc(out, custom_apps[i].name[..]);
        out.append("\",\"bundleIdentifier\":\""); jesc(out, custom_apps[i].bundle_id[..]);
        out.append("\",\"version\":\""); jesc(out, custom_apps[i].version[..]);
        out.append("\",\"platform\":\""); jesc(out, custom_apps[i].platform[..]);
        out.append("\",\"source_id\":\""); jesc(out, custom_apps[i].source_id[..]);
        out.append("\",\"downloadURL\":\""); jesc(out, custom_apps[i].download_url[..]);
        out.append("\",\"sha256\":\""); jesc(out, custom_apps[i].sha256[..]);
        out.append("\",\"localizedDescription\":\""); jesc(out, custom_apps[i].summary[..]);
        out.append("\"}");
        ac += 1;
    }
    out.append("]}\n");
    return write_file(cfg_p[..], out[..]);
}

fn find_last_slash(p: const u8[:]) -> i64 {
    var last: i64 = -1;
    for i in p.len { if p[i] == '/' { last = i; } }
    return last;
}

fn load_store_catalog(sources: mobile_sideload_ctx::SideloadSourceEntry[>..]&,
                      apps: mobile_sideload_ctx::SideloadAppEntry[>..]&) {
    sources.clear();
    apps.clear();
    seed_builtin_catalog(sources, apps);
    var cfg_p: u8[>..] = [];
    store_config_path(cfg_p);
    if !file_exists(cfg_p[..]) { return; }
    var raw: u8[>..] = [];
    if !read_file(cfg_p[..], raw) || raw.len == 0 { return; }
    var nodes: json::Node[>..] = [];
    var jbuf: u8[>..] = [];
    let root, err = json::parse(raw[..], nodes, jbuf);
    if err.len > 0 { return; }

    let sarr = json::member(root, "sources");
    if sarr {
        var sit = sarr.first;
        while sit {
            let sid, ok1 = json::as_string(json::member(sit, "id"));
            let snm, _ = json::as_string(json::member(sit, "name"));
            let surl, _ = json::as_string(json::member(sit, "url"));
            let acnt, _ = json::as_i64(json::member(sit, "app_count"));
            if ok1 && sid.len > 0 && sid != "builtin" {
                sources.push(mobile_sideload_ctx::SideloadSourceEntry {
                    id: kboot_ddd::clip(sid, 31),
                    name: kboot_ddd::clip(snm, 63),
                    url: kboot_ddd::clip(surl, 255),
                    app_count: acnt as! i32,
                    enabled: true,
                });
            }
            sit .= sit.next;
        }
    }
    let aarr = json::member(root, "apps");
    if aarr {
        var ait = aarr.first;
        while ait {
            if apps.len >= 64 { break; }
            let aid, ok1 = json::as_string(json::member(ait, "id"));
            let anm, ok2 = json::as_string(json::member(ait, "name"));
            let bid, ok3 = json::as_string(json::member(ait, "bundleIdentifier"));
            if ok1 && ok2 && ok3 {
                let ver, _ = json::as_string(json::member(ait, "version"));
                let plat, _ = json::as_string(json::member(ait, "platform"));
                let sid, _ = json::as_string(json::member(ait, "source_id"));
                let dl, _ = json::as_string(json::member(ait, "downloadURL"));
                let sh, _ = json::as_string(json::member(ait, "sha256"));
                let sm, _ = json::as_string(json::member(ait, "localizedDescription"));
                apps.push(mobile_sideload_ctx::SideloadAppEntry {
                    id: kboot_ddd::clip(aid, 47),
                    name: kboot_ddd::clip(anm, 63),
                    bundle_id: kboot_ddd::clip(bid, 127),
                    version: kboot_ddd::clip(ver, 31),
                    platform: kboot_ddd::clip(if plat.len > 0 { plat } else { "ios" }, 15),
                    source_id: kboot_ddd::clip(if sid.len > 0 { sid } else { "custom" }, 31),
                    download_url: kboot_ddd::clip(dl, 255),
                    sha256: kboot_ddd::clip(sh, 64),
                    summary: kboot_ddd::clip(sm, 127),
                    needs_pairing: mobile_sideload_ctx::is_known_pairing_app(anm),
                });
            }
            ait .= ait.next;
        }
    }
}

fn add_store_source(url_or_path: const u8[:], src_id_req: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !mobile_sideload_ctx::is_safe_store_source_url(url_or_path) {
        msg_out.append("invalid or unsafe source URL/path (must be https://, loopback http://, or local .json)");
        return false;
    }
    var raw: u8[>..] = [];
    if starts_with(url_or_path, "https://") || starts_with(url_or_path, "http://") {
        var curl_p: u8[>..] = [];
        if !host_exec::find_bin("curl", curl_p) {
            msg_out.append("curl not found on PATH");
            return false;
        }
        var cargs: u8[>..] = [];
        host_exec::push_arg(cargs, "-fsSL");
        host_exec::push_arg(cargs, "--proto"); host_exec::push_arg(cargs, "=https,http");
        host_exec::push_arg(cargs, "--proto-redir"); host_exec::push_arg(cargs, "=https,http");
        host_exec::push_arg(cargs, "--max-filesize"); host_exec::push_arg(cargs, "4194304");
        host_exec::push_arg(cargs, "--max-time"); host_exec::push_arg(cargs, "10");
        host_exec::push_arg(cargs, url_or_path);
        var serr: u8[>..] = [];
        if host_exec::run_bin(curl_p[..], cargs[..], "", raw, serr, 12000) != 0 || raw.len == 0 {
            msg_out.append("failed fetching store source: "); msg_out.append(trim(serr[..]));
            return false;
        }
    } else {
        if !file_exists(url_or_path) || !read_file(url_or_path, raw) {
            msg_out.append("source JSON file not found");
            return false;
        }
    }

    var sources: mobile_sideload_ctx::SideloadSourceEntry[>..] = [];
    var apps: mobile_sideload_ctx::SideloadAppEntry[>..] = [];
    load_store_catalog(sources, apps);

    let sid = if src_id_req.len > 0 { str(src_id_req) } else { str("src-", sources.len) };
    // Remove existing entries for this source id before re-adding
    var kept_src: mobile_sideload_ctx::SideloadSourceEntry[>..] = [];
    for i in sources.len { if sources[i].id[..] != sid[..] { kept_src.push(sources[i]); } }
    var kept_apps: mobile_sideload_ctx::SideloadAppEntry[>..] = [];
    for i in apps.len { if apps[i].source_id[..] != sid[..] { kept_apps.push(apps[i]); } }

    var parsed_name: u8[>..] = [];
    let cnt = parse_altstore_source_json(raw[..], sid[..], parsed_name, kept_apps);
    if cnt < 0 {
        msg_out.append("invalid AltStore/SideStore source JSON");
        return false;
    }
    kept_src.push(mobile_sideload_ctx::SideloadSourceEntry {
        id: kboot_ddd::clip(sid[..], 31),
        name: kboot_ddd::clip(parsed_name[..], 63),
        url: kboot_ddd::clip(url_or_path, 255),
        app_count: cnt,
        enabled: true,
    });
    if !save_custom_sources(kept_src[..], kept_apps[..]) {
        msg_out.append("failed persisting sideload store catalog");
        return false;
    }
    msg_out.append(str("added source '", parsed_name[..], "' (", cnt, " apps)")[..]);
    return true;
}

fn remove_store_source(src_id: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if src_id.len == 0 || src_id == "builtin" {
        msg_out.append("cannot remove builtin store source");
        return false;
    }
    var sources: mobile_sideload_ctx::SideloadSourceEntry[>..] = [];
    var apps: mobile_sideload_ctx::SideloadAppEntry[>..] = [];
    load_store_catalog(sources, apps);
    var kept_src: mobile_sideload_ctx::SideloadSourceEntry[>..] = [];
    var found = false;
    for i in sources.len {
        if sources[i].id[..] == src_id { found = true; continue; }
        kept_src.push(sources[i]);
    }
    if !found {
        msg_out.append(str("source not found: ", src_id)[..]);
        return false;
    }
    var kept_apps: mobile_sideload_ctx::SideloadAppEntry[>..] = [];
    for i in apps.len { if apps[i].source_id[..] != src_id { kept_apps.push(apps[i]); } }
    let _ = save_custom_sources(kept_src[..], kept_apps[..]);
    msg_out.append(str("removed source ", src_id)[..]);
    return true;
}

// Probe real Apple code-signing certificates from macOS Keychain (`security find-identity -v -p codesigning`).
fn probe_signing_certs(out: mobile_sideload_ctx::SigningCertInfo[>..]&) {
    out.clear();
    var sec_p: u8[>..] = [];
    if !host_exec::find_bin("security", sec_p) { return; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "find-identity");
    host_exec::push_arg(args, "-v");
    host_exec::push_arg(args, "-p");
    host_exec::push_arg(args, "codesigning");
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin(sec_p[..], args[..], "", sout, serr, 4000) != 0 { return; }
    var pos: i64 = 0;
    while pos < sout.len && out.len < 16 {
        var end = pos;
        while end < sout.len && sout[end] != '\n' { end += 1; }
        let line = trim(sout[pos..end]);
        pos = end + 1;
        let q1 = find(line, "\"");
        if q1 > 10 {
            let q2 = find(line[q1 + 1..], "\"");
            if q2 > 0 {
                let cn = line[q1 + 1..q1 + 1 + q2];
                // Extract 40-char hex SHA-1 fingerprint before quote
                let prefix = trim(line[0..q1]);
                let sp = find(prefix, ") ");
                let fp = if sp >= 0 && sp + 2 < prefix.len { trim(prefix[sp + 2..]) } else { prefix };
                out.push(mobile_sideload_ctx::SigningCertInfo {
                    fingerprint: kboot_ddd::clip(fp, 63),
                    common_name: kboot_ddd::clip(cn, 95),
                    team_id: kboot_ddd::clip("", 31),
                    valid: true,
                });
            }
        }
    }
}

fn find_adb_bin(out: u8[>..]&) -> bool {
    out.clear();
    if host_exec::find_bin("adb", out) { return true; }
    var sdk: u8[>..] = [];
    if env("ANDROID_HOME", sdk) && sdk.len > 0 {
        let p = str(sdk[..], "/platform-tools/adb");
        if file_exists(p[..]) { out.append(p[..]); return true; }
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p1 = str(home[..], "/Library/Android/sdk/platform-tools/adb");
        if file_exists(p1[..]) { out.append(p1[..]); return true; }
        let p2 = str(home[..], "/Android/Sdk/platform-tools/adb");
        if file_exists(p2[..]) { out.append(p2[..]); return true; }
    }
    return false;
}

fn has_usbmuxd_socket() -> bool {
    return stat_kind("/var/run/usbmuxd", false) > 0;
}

// Inspect a real .ipa or .apk archive fail-closed: zip-slip check, Info.plist/Manifest extraction, SHA-256!
fn inspect_archive_json(archive_path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    if !file_exists(archive_path) {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"archive file not found\"}");
        return false;
    }
    let is_ipa = ends_with(archive_path, ".ipa");
    let is_apk = ends_with(archive_path, ".apk");
    if !is_ipa && !is_apk {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"only .ipa and .apk archives are supported\"}");
        return false;
    }
    var unzip_p: u8[>..] = [];
    if !host_exec::find_bin("unzip", unzip_p) {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"unzip binary not found\"}");
        return false;
    }

    // Step 1: List all entries and fail-closed on ANY zip-slip path traversal (`..` or absolute path)
    var largs: u8[>..] = [];
    host_exec::push_arg(largs, "-Z1");
    host_exec::push_arg(largs, archive_path);
    var lout: u8[>..] = []; var lerr: u8[>..] = [];
    if host_exec::run_bin(unzip_p[..], largs[..], "", lout, lerr, 10000) != 0 {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"corrupt zip archive\"}");
        return false;
    }

    var plist_entry: u8[..255] = "";
    var has_manifest = false;
    var has_arm64_so = false;
    var has_embedded_prov = false;
    var has_macos_junk = false;
    var ext_count: i32 = 0;
    var entry_count: i32 = 0;
    var pos: i64 = 0;
    while pos < lout.len {
        var end = pos;
        while end < lout.len && lout[end] != '\n' { end += 1; }
        let ent = trim(lout[pos..end]);
        pos = end + 1;
        if ent.len == 0 { continue; }
        entry_count += 1;
        if !mobile_sideload_ctx::is_safe_archive_entry(ent) {
            out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"unsafe zip-slip traversal entry detected\"}");
            return false;
        }
        if is_ipa {
            if starts_with(ent, "Payload/") && ends_with(ent, ".app/Info.plist") && plist_entry.len == 0 {
                plist_entry = kboot_ddd::clip(ent, 255);
            }
            if find(ent, "/PlugIns/") >= 0 && ends_with(ent, ".appex/Info.plist") {
                ext_count += 1;
            }
            if ends_with(ent, "/embedded.mobileprovision") || ent == "embedded.mobileprovision" {
                has_embedded_prov = true;
            }
            if starts_with(ent, "__MACOSX/") || find(ent, "/._") >= 0 || ends_with(ent, "/.DS_Store") {
                has_macos_junk = true;
            }
        } else {
            if ent == "AndroidManifest.xml" { has_manifest = true; }
            if starts_with(ent, "lib/arm64-v8a/") && ends_with(ent, ".so") { has_arm64_so = true; }
        }
    }

    // Step 1b: Fail-closed against Zip-Symlink escape entries (`lrwx...` in `unzip -Z`)
    var zargs: u8[>..] = [];
    host_exec::push_arg(zargs, "-Z");
    host_exec::push_arg(zargs, archive_path);
    var zout: u8[>..] = []; var zerr: u8[>..] = [];
    if host_exec::run_bin(unzip_p[..], zargs[..], "", zout, zerr, 10000) != 0 {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"failed verifying zip entry permissions\"}");
        return false;
    }
    var zp: i64 = 0;
    while zp < zout.len {
        var ze = zp;
        while ze < zout.len && zout[ze] != '\n' { ze += 1; }
        let zline = zout[zp..ze];
        zp = ze + 1;
        if zline.len > 10 && zline[0] == 'l' && (zline[1] == 'r' || zline[1] == '-') {
            out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"unsafe zip symlink entry detected\"}");
            return false;
        }
    }

    if is_ipa && plist_entry.len == 0 {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"IPA missing Payload/*.app/Info.plist\"}");
        return false;
    }
    if is_apk && !has_manifest {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"APK missing AndroidManifest.xml\"}");
        return false;
    }

    // Step 2: Guard against OOM zip-bomb before computing real SHA-256 digest
    let arch_sz = stat_size(archive_path, true);
    if arch_sz <= 0 || arch_sz > 268435456 {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"archive size exceeds 256 MiB limit\"}");
        return false;
    }
    var fbytes: u8[>..] = [];
    if !read_file(archive_path, fbytes) {
        out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"failed reading archive bytes\"}");
        return false;
    }
    let sha_hex = kact_crypto::sha256_hex(fbytes[..]);

    var bundle_id: u8[..127] = "";
    var app_name: u8[..63] = "";
    var version: u8[..31] = "1.0.0";
    var exe_name: u8[..63] = "";
    if is_ipa {
        // Extract Info.plist and convert to JSON via plutil
        var pargs: u8[>..] = [];
        host_exec::push_arg(pargs, "-c");
        host_exec::push_arg(pargs, "unzip -p \"$1\" \"$2\" | plutil -convert json -o - -- -");
        host_exec::push_arg(pargs, "--");
        host_exec::push_arg(pargs, archive_path);
        host_exec::push_arg(pargs, plist_entry[..]);
        var pout: u8[>..] = []; var perr: u8[>..] = [];
        if host_exec::run_bin("/bin/sh", pargs[..], "", pout, perr, 5000) == 0 && pout.len > 2 {
            var pnodes: json::Node[>..] = [];
            var pbuf: u8[>..] = [];
            let proot, jerr = json::parse(pout[..], pnodes, pbuf);
            if jerr.len == 0 {
                let b1, _ = json::as_string(json::member(proot, "CFBundleIdentifier"));
                let n1, _ = json::as_string(json::member(proot, "CFBundleDisplayName"));
                let n2, _ = json::as_string(json::member(proot, "CFBundleName"));
                let v1, _ = json::as_string(json::member(proot, "CFBundleShortVersionString"));
                let e1, _ = json::as_string(json::member(proot, "CFBundleExecutable"));
                bundle_id = kboot_ddd::clip(b1, 127);
                app_name = kboot_ddd::clip(if n1.len > 0 { n1 } else { n2 }, 63);
                if v1.len > 0 { version = kboot_ddd::clip(v1, 31); }
                exe_name = kboot_ddd::clip(e1, 63);
            }
        }
        if bundle_id.len > 0 && !mobile_toolchain_ctx::validate_bundle_id(bundle_id[..]) {
            out.append("{\"ok\":false,\"error_code\":\"invalid_archive\",\"error\":\"invalid CFBundleIdentifier in Info.plist\"}");
            return false;
        }
    }

    out.append("{\"ok\":true,\"format\":\""); out.append(if is_ipa { "ipa" } else { "apk" });
    out.append("\",\"path\":\""); jesc(out, archive_path);
    out.append("\",\"size_bytes\":"); out.append(str(fbytes.len)[..]);
    out.append(",\"sha256\":\""); out.append(sha_hex[..]);
    out.append("\",\"entries\":"); out.append(str(entry_count)[..]);
    out.append(",\"extensions\":"); out.append(str(ext_count)[..]);
    out.append(",\"app_ids_needed\":"); out.append(str(1 + ext_count)[..]);
    out.append(",\"bundle_id\":\""); jesc(out, bundle_id[..]);
    out.append("\",\"name\":\""); jesc(out, app_name[..]);
    out.append("\",\"version\":\""); jesc(out, version[..]);
    out.append("\",\"executable\":\""); jesc(out, exe_name[..]);
    let iloader_ready = is_ipa && bundle_id.len > 0 && mobile_toolchain_ctx::validate_ios_bundle_id(bundle_id[..]) &&
                        ext_count == 0 && !has_embedded_prov && !has_macos_junk;
    out.append("\",\"has_arm64_so\":"); out.append(if has_arm64_so { "true" } else { "false" });
    out.append(",\"has_embedded_provision\":"); out.append(if has_embedded_prov { "true" } else { "false" });
    out.append(",\"iloader_ready\":"); out.append(if iloader_ready { "true" } else { "false" });
    out.append(",\"zip_slip_safe\":true}");
    return true;
}

// Validate a real iOS pairing plist file (`plutil -lint` + required key presence, fail-closed).
fn validate_pairing_file(plist_path: const u8[:], msg_out: u8[>..]&) -> bool {
    msg_out.clear();
    if !file_exists(plist_path) {
        msg_out.append("pairing file not found");
        return false;
    }
    var raw: u8[>..] = [];
    if !read_file(plist_path, raw) || raw.len < 32 {
        msg_out.append("pairing file is empty or truncated");
        return false;
    }
    var pl_p: u8[>..] = [];
    if host_exec::find_bin("plutil", pl_p) {
        var args: u8[>..] = [];
        host_exec::push_arg(args, "-lint");
        host_exec::push_arg(args, plist_path);
        var sout: u8[>..] = []; var serr: u8[>..] = [];
        if host_exec::run_bin(pl_p[..], args[..], "", sout, serr, 4000) != 0 {
            msg_out.append("pairing plist lint failed");
            return false;
        }
    }
    let has_keys = find(raw[..], "HostID") >= 0 || find(raw[..], "SystemBUID") >= 0 ||
                   find(raw[..], "UDID") >= 0 || find(raw[..], "RootCertificate") >= 0 ||
                   find(raw[..], "remote_unlock_host_key") >= 0;
    if !has_keys {
        msg_out.append("pairing plist missing required lockdown/remote-pairing keys (HostID/SystemBUID/UDID)");
        return false;
    }
    msg_out.append("valid iOS pairing plist");
    return true;
}

// Stage or place a validated pairing file for a target sideload app (SideStore, LiveContainer, StikDebug, Feather...).
fn place_pairing_file(app_name: const u8[:], plist_path: const u8[:], udid: const u8[:], out_path: u8[>..]&, msg_out: u8[>..]&) -> bool {
    out_path.clear();
    msg_out.clear();
    if !mobile_sideload_ctx::is_known_pairing_app(app_name) {
        msg_out.append("unsupported pairing target app (supported: SideStore, LiveContainer, Feather, StikDebug, Protokolle, Antrag)");
        return false;
    }
    var vmsg: u8[>..] = [];
    if !validate_pairing_file(plist_path, vmsg) {
        msg_out.append(vmsg[..]);
        return false;
    }
    if udid.len > 0 && !mobile_toolchain_ctx::validate_udid(udid) {
        msg_out.append("invalid device UDID");
        return false;
    }
    let target_rel = mobile_sideload_ctx::pairing_target_filename(app_name);
    var home: u8[>..] = [];
    let base_home = if env("HOME", home) && home.len > 0 { str(home[..], "/.kact/pairing") } else { str("/tmp/kact-pairing") };
    let dev_seg = if udid.len > 0 { udid } else { "default" };
    let dst_file = str(base_home[..], "/", dev_seg, "/", app_name, "/", target_rel);
    let slash = find_last_slash(dst_file[..]);
    if slash > 0 { let _ = host_exec::mkdir_all(dst_file[0..slash]); }
    var bytes: u8[>..] = [];
    if !read_file(plist_path, bytes) {
        msg_out.append("failed reading pairing file");
        return false;
    }
    if !file_exists(dst_file[..]) { let _ = write_file(dst_file[..], ""); }
    let _ = chmod(dst_file[..], 384); // strict 0600 owner read/write (protects HostPrivateKey/EscrowBag)
    if !write_file(dst_file[..], bytes[..]) {
        msg_out.append("failed staging pairing file");
        return false;
    }
    let _ = chmod(dst_file[..], 384);
    out_path.append(dst_file[..]);
    msg_out.append(str("staged validated pairing file for ", app_name, " -> ", dst_file[..])[..]);
    return true;
}

// Execute the full 6-stage iloader-style sideload pipeline with fail-closed validation, quota enforcement,
// real signing (`codesign`) & device installation (`devicectl`/`ideviceinstaller`/`adb`), or `--dry-run`.
fn sideload_install_archive(archive_path: const u8[:], udid: const u8[:], identity: const u8[:],
                            profile_path: const u8[:], active_apps: i32, app_ids_7d: i32,
                            is_paid: bool, dry_run: bool, json_out: u8[>..]&) -> bool {
    json_out.clear();
    // Stage 1: Validate archive (zip-slip, plist/manifest, SHA-256)
    var insp: u8[>..] = [];
    if !inspect_archive_json(archive_path, insp) {
        let code = mobile_sideload_ctx::ERR_BAD_ARCHIVE;
        json_out.append("{\"ok\":false,\"step\":\"validate_archive\",\"error_code\":\"");
        json_out.append(mobile_sideload_ctx::error_code_str(code));
        json_out.append("\",\"remediation_en\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_en(code));
        json_out.append("\",\"remediation_zh\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_zh(code));
        json_out.append("\",\"inspect\":"); json_out.append(insp[..]); json_out.append("}");
        return false;
    }

    var ext_cnt: i32 = 0;
    var fmt_b: u8[..15] = "ipa";
    var bid_b: u8[..127] = "";
    var sha_b: u8[..64] = "";
    {
        var inodes: json::Node[>..] = [];
        var ibuf: u8[>..] = [];
        let iroot, _ = json::parse(insp[..], inodes, ibuf);
        let ext_i, _ = json::as_i64(json::member(iroot, "extensions"));
        let fmt_s, _ = json::as_string(json::member(iroot, "format"));
        let bid_s, _ = json::as_string(json::member(iroot, "bundle_id"));
        let sha_s, _ = json::as_string(json::member(iroot, "sha256"));
        ext_cnt = if ext_i < 0 { 0 } else if ext_i > 16 { 16 } else { ext_i as! i32 };
        fmt_b = kboot_ddd::clip(fmt_s, 15);
        bid_b = kboot_ddd::clip(bid_s, 127);
        sha_b = kboot_ddd::clip(sha_s, 64);
    }

    // Stage 2: Enforce Apple Free/Paid Sideload Quota (SMT-verified policy)
    if fmt_b[..] == "ipa" {
        let aa = if active_apps < 0 { 0 } else if active_apps > 200 { 200 } else { active_apps };
        let ai = if app_ids_7d < 0 { 0 } else if app_ids_7d > 2000 { 2000 } else { app_ids_7d };
        if !mobile_sideload_ctx::can_install_sideload_app(aa, ai, ext_cnt, is_paid, false) {
            let code = if !is_paid && aa >= 3 { mobile_sideload_ctx::ERR_MAX_APPS } else { mobile_sideload_ctx::ERR_MAX_APP_IDS };
            json_out.append("{\"ok\":false,\"step\":\"check_quota\",\"error_code\":\"");
            json_out.append(mobile_sideload_ctx::error_code_str(code));
            json_out.append("\",\"remediation_en\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_en(code));
            json_out.append("\",\"remediation_zh\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_zh(code));
            json_out.append("\"}");
            return false;
        }
    }

    if udid.len > 0 && !mobile_toolchain_ctx::validate_udid(udid) {
        json_out.append("{\"ok\":false,\"step\":\"install_device\",\"error_code\":\"no_device_connected\",\"error\":\"invalid UDID\"}");
        return false;
    }

    var certs: mobile_sideload_ctx::SigningCertInfo[>..] = [];
    probe_signing_certs(certs);
    let eff_id = if identity.len > 0 { identity } else if certs.len > 0 { certs[0].fingerprint[..] } else { "-" };

    if dry_run {
        json_out.append("{\"ok\":true,\"dry_run\":true,\"step\":\"completed\",\"format\":\""); json_out.append(fmt_b[..]);
        json_out.append("\",\"bundle_id\":\""); jesc(json_out, bid_b[..]);
        json_out.append("\",\"sha256\":\""); json_out.append(sha_b[..]);
        json_out.append("\",\"signing_identity\":\""); jesc(json_out, eff_id);
        json_out.append("\",\"usbmuxd_ready\":"); json_out.append(if has_usbmuxd_socket() { "true" } else { "false" });
        json_out.append(",\"certs_found\":"); json_out.append(str(certs.len)[..]);
        json_out.append(",\"steps\":[\"validate_archive\",\"check_quota\",\"sign_bundle\",\"place_pairing\",\"install_device\",\"completed\"]}");
        return true;
    }

    // Real device installation path
    if udid.len == 0 {
        let code = mobile_sideload_ctx::ERR_NO_DEVICE;
        json_out.append("{\"ok\":false,\"step\":\"install_device\",\"error_code\":\"");
        json_out.append(mobile_sideload_ctx::error_code_str(code));
        json_out.append("\",\"remediation_en\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_en(code));
        json_out.append("\",\"remediation_zh\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_zh(code));
        json_out.append("\"}");
        return false;
    }

    if fmt_b[..] == "apk" {
        var adb_p: u8[>..] = [];
        if !find_adb_bin(adb_p) {
            json_out.append("{\"ok\":false,\"step\":\"install_device\",\"error_code\":\"no_device_connected\",\"error\":\"adb not found\"}");
            return false;
        }
        var aargs: u8[>..] = [];
        host_exec::push_arg(aargs, "-s"); host_exec::push_arg(aargs, udid);
        host_exec::push_arg(aargs, "install"); host_exec::push_arg(aargs, "-r"); host_exec::push_arg(aargs, archive_path);
        var sout: u8[>..] = []; var serr: u8[>..] = [];
        if host_exec::run_bin(adb_p[..], aargs[..], "", sout, serr, 30000) != 0 {
            json_out.append("{\"ok\":false,\"step\":\"install_device\",\"error\":\""); jesc(json_out, trim(serr[..])); json_out.append("\"}");
            return false;
        }
        json_out.append("{\"ok\":true,\"step\":\"completed\",\"format\":\"apk\",\"udid\":\""); jesc(json_out, udid); json_out.append("\"}");
        return true;
    }

    // iOS .ipa: unpack in private mktemp dir, embed provisioning profile, extract real Entitlements, re-sign with codesign, and always clean up!
    var shargs: u8[>..] = [];
    host_exec::push_arg(shargs, "-c");
    host_exec::push_arg(shargs, "set -e; STAGE=$(mktemp -d /tmp/kmob-sl.XXXXXX); trap 'rm -rf \"$STAGE\"' EXIT; unzip -qo \"$1\" -d \"$STAGE\"; APP=\"\"; for d in \"$STAGE\"/Payload/*.app; do [ -d \"$d\" ] && APP=\"$d\" && break; done; [ -n \"$APP\" ] || { echo 'missing_app_bundle' >&2; exit 1; }; ENT_FLAG=\"\"; if [ -n \"$2\" ] && [ -f \"$2\" ]; then cp \"$2\" \"$APP/embedded.mobileprovision\"; if command -v security >/dev/null 2>&1 && command -v plutil >/dev/null 2>&1 && security cms -D -i \"$APP/embedded.mobileprovision\" > \"$STAGE/prov.plist\" 2>/dev/null && plutil -extract Entitlements xml1 -o \"$STAGE/ent.plist\" \"$STAGE/prov.plist\" 2>/dev/null; then ENT_FLAG=\"$STAGE/ent.plist\"; fi; fi; if [ -n \"$ENT_FLAG\" ]; then codesign --force --sign \"$3\" --entitlements \"$ENT_FLAG\" --deep \"$APP\"; else codesign --force --sign \"$3\" --deep \"$APP\"; fi; if command -v xcrun >/dev/null 2>&1; then xcrun devicectl device install app --device \"$4\" \"$APP\"; elif command -v ideviceinstaller >/dev/null 2>&1; then (cd \"$STAGE\" && zip -qr resigned.ipa Payload) && ideviceinstaller -u \"$4\" -i \"$STAGE/resigned.ipa\"; else echo 'no_device_installer' >&2; exit 1; fi");
    host_exec::push_arg(shargs, "--");
    host_exec::push_arg(shargs, archive_path);
    host_exec::push_arg(shargs, profile_path);
    host_exec::push_arg(shargs, eff_id);
    host_exec::push_arg(shargs, udid);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin("/bin/sh", shargs[..], "", sout, serr, 45000);
    if rc != 0 {
        let raw_err = if serr.len > 0 { trim(serr[..]) } else { trim(sout[..]) };
        let ecode = mobile_sideload_ctx::classify_sideload_error(raw_err);
        json_out.append("{\"ok\":false,\"step\":\"install_device\",\"error_code\":\"");
        json_out.append(mobile_sideload_ctx::error_code_str(ecode));
        json_out.append("\",\"raw_error\":\""); jesc(json_out, kboot_ddd::clip(raw_err, 220)[..]);
        json_out.append("\",\"remediation_en\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_en(ecode));
        json_out.append("\",\"remediation_zh\":\""); jesc(json_out, mobile_sideload_ctx::error_remediation_zh(ecode));
        json_out.append("\"}");
        return false;
    }
    json_out.append("{\"ok\":true,\"step\":\"completed\",\"format\":\"ipa\",\"bundle_id\":\""); jesc(json_out, bid_b[..]);
    json_out.append("\",\"udid\":\""); jesc(json_out, udid); json_out.append("\"}");
    return true;
}

fn serialize_store_json(sources: const mobile_sideload_ctx::SideloadSourceEntry[:],
                        apps: const mobile_sideload_ctx::SideloadAppEntry[:],
                        certs: const mobile_sideload_ctx::SigningCertInfo[:],
                        out: u8[>..]&) {
    out.clear();
    out.append("{\"ok\":true,\"usbmuxd_ready\":"); out.append(if has_usbmuxd_socket() { "true" } else { "false" });
    out.append(",\"free_quota\":{\"max_active_apps\":3,\"max_app_ids_7d\":10,\"max_certs\":2,\"ttl_hours\":168}");
    out.append(",\"sources\":[");
    for i in sources.len {
        if i > 0 { out.push(','); }
        out.append("{\"id\":\""); jesc(out, sources[i].id[..]);
        out.append("\",\"name\":\""); jesc(out, sources[i].name[..]);
        out.append("\",\"url\":\""); jesc(out, sources[i].url[..]);
        out.append("\",\"app_count\":"); out.append(str(sources[i].app_count)[..]);
        out.append("}");
    }
    out.append("],\"apps\":[");
    for i in apps.len {
        if i > 0 { out.push(','); }
        out.append("{\"id\":\""); jesc(out, apps[i].id[..]);
        out.append("\",\"name\":\""); jesc(out, apps[i].name[..]);
        out.append("\",\"bundle_id\":\""); jesc(out, apps[i].bundle_id[..]);
        out.append("\",\"version\":\""); jesc(out, apps[i].version[..]);
        out.append("\",\"platform\":\""); jesc(out, apps[i].platform[..]);
        out.append("\",\"source_id\":\""); jesc(out, apps[i].source_id[..]);
        out.append("\",\"download_url\":\""); jesc(out, apps[i].download_url[..]);
        out.append("\",\"needs_pairing\":"); out.append(if apps[i].needs_pairing { "true" } else { "false" });
        out.append(",\"summary\":\""); jesc(out, apps[i].summary[..]);
        out.append("\"}");
    }
    out.append("],\"certs\":[");
    for i in certs.len {
        if i > 0 { out.push(','); }
        out.append("{\"fingerprint\":\""); jesc(out, certs[i].fingerprint[..]);
        out.append("\",\"common_name\":\""); jesc(out, certs[i].common_name[..]);
        out.append("\",\"valid\":"); out.append(if certs[i].valid { "true" } else { "false" });
        out.append("}");
    }
    out.append("]}");
}
