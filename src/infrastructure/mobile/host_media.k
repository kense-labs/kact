// Optional embedded resource and bounded voice decode at the native host boundary.
namespace host_media;

import std;
import os;
import src.domain.mobile.media;

const MAX_ASSET_BYTES: i64 = 67108864;
const MAX_ASSET_NAME: i64 = 128;
const MAX_VOICE_SECONDS: i64 = 60;
const VOICE_RATE_HZ: i64 = 16000;

fn wave_bytes(seconds: i64) -> i64
    requires seconds >= 1 && seconds <= 60
    ensures pcm16_mono: result == 44 + seconds * 32000
    ensures bounded: result > 44 && result <= 1920044
{
    return 44 + seconds * VOICE_RATE_HZ * 2;
}

fn asset_fits(bytes: i64, name_len: i64) -> bool
    ensures bounded: !result || (bytes > 0 && bytes <= 67108864 && name_len > 0 && name_len <= 128)
    ensures accepted: bytes < 1 || bytes > 67108864 || name_len < 1 || name_len > 128 || result
{
    return bytes >= 1 && bytes <= MAX_ASSET_BYTES && name_len >= 1 && name_len <= MAX_ASSET_NAME;
}

fn asset_char(code: i32, first: bool) -> bool
    ensures safe: !result || (code >= 45 && code <= 122 && code != 47 && code != 92)
    ensures leaf: !result || !first || (code >= 48 && code != 95)
    ensures alnum: !((code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)) || result
{
    return (code >= 48 && code <= 57) || (code >= 65 && code <= 90) ||
           (code >= 97 && code <= 122) || (!first && (code == 45 || code == 46 || code == 95));
}

// The optional file is an exact, explicitly selected input. Never add its
// source directory (or a previous build's asset tree) to the Android package.
fn stage_asset(project: const u8[:], bundle: const u8[:], android: bool, gradle: u8[>..]&) -> bool {
    var input: u8[>..] = [];
    if !env("KMOBILE_BUNDLE_FILE", input) || input.len == 0 { return true; }
    var path: u8[>..] = [];
    if input[0] != '/' { path.append(project); path.push('/'); }
    path.append(input[..]);
    var start: i64 = 0;
    for i in path.len {
        if path[i] < 32 { return false; }
        if path[i] == '/' { start = i + 1; }
    }
    let name = path[start..];
    let bytes = stat_size(path[..], true);
    if !asset_fits(bytes, name.len) || stat_kind(path[..], true) != 1 { return false; }
    for i in name.len { if !asset_char(name[i], i == 0) { return false; } }
    var root: u8[>..] = [];
    root.append(bundle);
    if android {
        // This source set is included only in builds with this asset enabled.
        root.append("/app/kmobile-assets");
        if !make_dir_all(root[..]) || stat_kind(root[..], false) != 2 { return false; }
        root.push('/');
        root.append(name);
        if !make_dir(root[..]) || stat_kind(root[..], false) != 2 { return false; }
    }
    let folder = str(root[..], "/kmobile");
    let output = str(folder[..], "/", name);
    let temp = str(folder[..], "/.copy");
    if !make_dir(folder[..]) || stat_kind(folder[..], false) != 2 || stat_kind(temp[..], false) != 0 { return false; }
    // Copy in chunks, then replace by rename so existing hard links are never written through.
    if !copy_file(path[..], temp[..]) || stat_size(temp[..], false) != bytes || !rename_file(temp[..], output[..]) {
        let _ = delete_file(temp[..]);
        return false;
    }
    if android {
        var dirs: u8[>..] = [];
        var files: u8[>..] = [];
        if !list_dir(root[..], dirs) || dirs[..] != "kmobile\n" ||
           !list_dir(folder[..], files) || files[..] != str(name, "\n")[..] { return false; }
        gradle.append(str("    sourceSets.getByName(\"main\").assets.srcDir(\"kmobile-assets/", name, "\")\n")[..]);
    }
    return true;
}

fn append_host(out: u8[>..]&, android: bool) {
    out.append(str("#define KM_WAVE_BYTES ", wave_bytes(MAX_VOICE_SECONDS), "\n")[..]);
    out.append(str("#define KM_VOICE_SECONDS ", MAX_VOICE_SECONDS, "\n")[..]);
    out.append(str("#define KM_VOICE_HZ ", VOICE_RATE_HZ, "\n")[..]);
    out.append(str("#define KM_INPUT_BYTES ", mobile_media_ctx::MAX_ATTACHMENT_BYTES, "\n")[..]);
    out.append(str("#define KM_MIN_HZ ", mobile_media_ctx::AUDIO_MIN_RATE_HZ, "\n")[..]);
    out.append(str("#define KM_MAX_HZ ", mobile_media_ctx::AUDIO_MAX_RATE_HZ, "\n")[..]);
    out.append(str("#define KM_ASSET_BYTES ", MAX_ASSET_BYTES, "\n")[..]);
    out.append(str("#define KM_ASSET_NAME ", MAX_ASSET_NAME, "\n")[..]);
    out.append(embed_file("host/media.inc"));
    if android { out.append(embed_file("host/android_media.inc")); }
    else { out.append(embed_file("host/ios_media.inc")); }
    out.append("\n");
}
