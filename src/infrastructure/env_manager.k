// Infrastructure Layer: Build Environment & Toolchain Probe Manager.
// Probes local host Pure-K runtimes (k, kvmm, knix, krun) and cross-compile toolchains (rustc, cargo, zig, bun, node, gh, codesign, xcrun, zstd, rsync),
// checks version locks, highlights drift, and returns structured JSON for CLI (`kact env probe`) and Web UI.

namespace env_manager;

import std;
import os;
import json;
import kboot_ddd;
import .k3s_admin;

struct ToolProbe {
    name: u8[..31] = "",
    locked: u8[..31] = "",
    detected: u8[..127] = "",
    status: u8[..15] = "missing", // ok | drift | missing
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn to_lower_ascii(c: u8) -> u8 {
    return if c >= 'A' && c <= 'Z' { c + 32 } else { c };
}

fn find_icase(hay: const u8[:], needle: const u8[:]) -> i64 {
    if needle.len == 0 { return 0; }
    if hay.len < needle.len { return -1; }
    let lim = hay.len - needle.len + 1;
    for i in lim {
        var ok = true;
        for j in needle.len {
            if to_lower_ascii(hay[i + j]) != to_lower_ascii(needle[j]) { ok = false; break; }
        }
        if ok { return i; }
    }
    return -1;
}

fn first_line(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    var pos: i64 = 0;
    while pos < raw.len {
        var end = pos;
        while end < raw.len && raw[end] != '\n' { end += 1; }
        let ln = trim(raw[pos..end]);
        if ln.len > 0 {
            out.append(ln);
            return;
        }
        pos = end + 1;
    }
}

fn find_bin_in_path(name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var penv: u8[>..] = [];
    if !env("PATH", penv) || penv.len == 0 { return false; }
    var pos: i64 = 0;
    while pos < penv.len {
        var end = pos;
        while end < penv.len && penv[end] != ':' { end += 1; }
        let dir = trim(penv[pos..end]);
        pos = end + 1;
        if dir.len == 0 { continue; }
        let cand = str(dir, "/", name);
        if file_exists(cand[..]) {
            out.append(cand[..]);
            return true;
        }
    }
    return false;
}

fn find_bin(name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p0 = str(home[..], "/.local/bin/", name);
        if file_exists(p0[..]) { out.append(p0[..]); return true; }
        let p1 = str(home[..], "/.cargo/bin/", name);
        if file_exists(p1[..]) { out.append(p1[..]); return true; }
        let p2 = str(home[..], "/.bun/bin/", name);
        if file_exists(p2[..]) { out.append(p2[..]); return true; }
    }
    let dirs: const u8[:][19] = [
        "/opt/homebrew/opt/rustup/bin/",
        "/opt/homebrew/opt/llvm/bin/",
        "/opt/homebrew/opt/llvm@22/bin/",
        "/opt/homebrew/opt/llvm@21/bin/",
        "/opt/homebrew/opt/llvm@20/bin/",
        "/opt/homebrew/opt/llvm@19/bin/",
        "/opt/homebrew/opt/llvm@18/bin/",
        "/opt/homebrew/opt/lld/bin/",
        "/opt/homebrew/opt/lld@22/bin/",
        "/opt/homebrew/opt/lld@21/bin/",
        "/opt/homebrew/opt/lld@20/bin/",
        "/opt/homebrew/opt/lld@19/bin/",
        "/opt/homebrew/opt/lld@18/bin/",
        "/opt/homebrew/bin/",
        "/usr/local/opt/llvm/bin/",
        "/usr/local/opt/lld/bin/",
        "/usr/local/bin/",
        "/usr/bin/",
        "/bin/",
    ];
    for i in 19 {
        let p = str(dirs[i], name);
        if file_exists(p[..]) { out.append(p[..]); return true; }
    }
    return find_bin_in_path(name, out);
}

fn probe_one(label: const u8[:], bin_name: const u8[:], arg1: const u8[:], locked: const u8[:], expected_sub: const u8[:]) -> ToolProbe {
    var tp = ToolProbe {
        name: kboot_ddd::clip(label, 31),
        locked: kboot_ddd::clip(locked, 31),
        ..
    };
    var bin_p: u8[>..] = [];
    if !find_bin(bin_name, bin_p) {
        tp.status = "missing";
        tp.detected = "not found";
        return tp;
    }
    var args: u8[>..] = [];
    if arg1.len > 0 { k3s_admin::push_arg(args, arg1); }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k3s_admin::run_bin(bin_p[..], args[..], "", sout, serr, 5000);
    var ln: u8[>..] = [];
    first_line(if sout.len > 0 { sout[..] } else { serr[..] }, ln);
    if rc != 0 && ln.len == 0 {
        tp.status = "missing";
        tp.detected = "probe failed";
        return tp;
    }
    tp.detected = kboot_ddd::clip(ln[..], 127);
    if expected_sub.len > 0 && find_icase(ln[..], expected_sub) < 0 {
        tp.status = "drift";
    } else {
        tp.status = "ok";
    }
    return tp;
}

fn probe_zstd() -> ToolProbe {
    var tp = probe_one("zstd", "zstd", "--version", "installed", "");
    if tp.status[..] != "ok" { return tp; }
    // Accept both `*** Zstandard CLI ... v1.5.7 ***` and `zstd ...` version lines.
    if find_icase(tp.detected[..], "zstandard") >= 0 || find_icase(tp.detected[..], "zstd") >= 0 || find(tp.detected[..], "v1.") >= 0 {
        tp.status = "ok";
    } else {
        tp.status = "drift";
    }
    return tp;
}

fn probe_rustup_path_guard(warnings: u8[..255][>..]&) -> ToolProbe {
    var tp = ToolProbe { name: "rustc (PATH priority)", locked: "rustup-managed", .. };
    var path_rustc: u8[>..] = [];
    let has_path_rustc = find_bin_in_path("rustc", path_rustc);
    var rustup_p: u8[>..] = [];
    let has_rustup = find_bin("rustup", rustup_p);
    let has_brew_rustc = file_exists("/opt/homebrew/bin/rustc") || file_exists("/usr/local/bin/rustc");

    if !has_path_rustc && !has_rustup {
        tp.status = "missing";
        tp.detected = "rustc/rustup not found";
        return tp;
    }
    if has_path_rustc && (starts_with(path_rustc[..], "/opt/homebrew/bin/") || starts_with(path_rustc[..], "/usr/local/bin/")) {
        tp.status = "drift";
        tp.detected = kboot_ddd::clip(str("CONFLICT: ", path_rustc[..], " shadows rustup")[..], 127);
        warnings.push(kboot_ddd::clip("PATH conflict: Homebrew standalone rustc shadows rustup (breaks cross targets like x86_64-pc-windows-msvc). Fix: export PATH=\"$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:$PATH\" or `brew uninstall rust`.", 255));
        return tp;
    }
    if has_brew_rustc && has_rustup {
        warnings.push(kboot_ddd::clip("Advisory: Homebrew standalone rustc exists alongside rustup; keep ~/.cargo/bin before /opt/homebrew/bin in PATH.", 255));
    }
    if has_path_rustc {
        var so: u8[>..] = []; var se: u8[>..] = [];
        var ra: u8[>..] = []; k3s_admin::push_arg(ra, "--version");
        let _ = k3s_admin::run_bin(path_rustc[..], ra[..], "", so, se, 5000);
        var ln: u8[>..] = []; first_line(if so.len > 0 { so[..] } else { se[..] }, ln);
        tp.status = "ok";
        tp.detected = kboot_ddd::clip(str(path_rustc[..], " (", ln[..], ")")[..], 127);
        return tp;
    }
    tp.status = "drift";
    tp.detected = kboot_ddd::clip(str("rustup at ", rustup_p[..], " but rustc not on PATH")[..], 127);
    warnings.push(kboot_ddd::clip("rustup is installed but rustc is not in PATH; run `rustup default stable` and export PATH=\"$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:$PATH\".", 255));
    return tp;
}

fn probe_rustup_target(target_triple: const u8[:], warnings: u8[..255][>..]&) -> ToolProbe {
    var tp = ToolProbe {
        name: kboot_ddd::clip(str("rust-std:", target_triple)[..], 31),
        locked: "installed",
        ..
    };
    var rustup_p: u8[>..] = [];
    if !find_bin("rustup", rustup_p) {
        tp.status = "missing";
        tp.detected = "rustup not found";
        return tp;
    }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "target");
    k3s_admin::push_arg(args, "list");
    k3s_admin::push_arg(args, "--installed");
    var so: u8[>..] = []; var se: u8[>..] = [];
    let rc = k3s_admin::run_bin(rustup_p[..], args[..], "", so, se, 5000);
    if rc == 0 && find(so[..], target_triple) >= 0 {
        tp.status = "ok";
        tp.detected = kboot_ddd::clip(target_triple, 127);
    } else {
        tp.status = "missing";
        tp.detected = kboot_ddd::clip(str("missing (run: rustup target add ", target_triple, ")")[..], 127);
        warnings.push(kboot_ddd::clip(str("Missing Rust target ", target_triple, ": run `rustup target add ", target_triple, "`")[..], 255));
    }
    return tp;
}

fn probe_xwin_cache(warnings: u8[..255][>..]&) -> ToolProbe {
    var tp = ToolProbe { name: "xwin CRT cache", locked: "populated", .. };
    var xdir: u8[>..] = [];
    if env("XWIN_CACHE_DIR", xdir) && xdir.len > 0 && stat_kind(xdir[..], true) == 2 {
        tp.status = "ok";
        tp.detected = kboot_ddd::clip(xdir[..], 127);
        return tp;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let c1 = str(home[..], "/Library/Caches/cargo-xwin");
        let c2 = str(home[..], "/.cache/cargo-xwin");
        let c3 = str(home[..], "/.xwin");
        if stat_kind(c1[..], true) == 2 { tp.status = "ok"; tp.detected = kboot_ddd::clip(c1[..], 127); return tp; }
        if stat_kind(c2[..], true) == 2 { tp.status = "ok"; tp.detected = kboot_ddd::clip(c2[..], 127); return tp; }
        if stat_kind(c3[..], true) == 2 { tp.status = "ok"; tp.detected = kboot_ddd::clip(c3[..], 127); return tp; }
    }
    tp.status = "missing";
    tp.detected = "not cached yet (auto-fetched on first cargo xwin build)";
    warnings.push(kboot_ddd::clip("xwin CRT/SDK cache not found; first `cargo xwin build` will download MSVC CRT/SDK headers.", 255));
    return tp;
}

fn probe_sibling_tool(label: const u8[:], env_key: const u8[:], rel_repo: const u8[:], bin_name: const u8[:], arg1: const u8[:], locked: const u8[:], expected_sub: const u8[:]) -> ToolProbe {
    var tp = ToolProbe {
        name: kboot_ddd::clip(label, 31),
        locked: kboot_ddd::clip(locked, 31),
        ..
    };
    var bin_p: u8[>..] = [];
    var ev: u8[>..] = [];
    if env_key.len > 0 && env(env_key, ev) && ev.len > 0 && file_exists(ev[..]) {
        bin_p.append(ev[..]);
    } else {
        var cur_wd: u8[>..] = [];
        cwd(cur_wd);
        if cur_wd.len > 0 {
            let c1 = str(cur_wd[..], "/../", rel_repo, "/build/", bin_name);
            if file_exists(c1[..]) { bin_p.append(c1[..]); }
        }
        if bin_p.len == 0 {
            let ka = str("/Volumes/GXF-Q-8T/kense/", rel_repo, "/build/", bin_name);
            if file_exists(ka[..]) { bin_p.append(ka[..]); }
        }
        if bin_p.len == 0 { let _ = find_bin(bin_name, bin_p); }
    }
    if bin_p.len == 0 {
        tp.status = "missing";
        tp.detected = "not found";
        return tp;
    }
    var args: u8[>..] = [];
    if arg1.len > 0 { k3s_admin::push_arg(args, arg1); }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = k3s_admin::run_bin(bin_p[..], args[..], "", sout, serr, 5000);
    var ln: u8[>..] = [];
    first_line(if sout.len > 0 { sout[..] } else { serr[..] }, ln);
    if rc != 0 && ln.len == 0 {
        tp.status = "missing";
        tp.detected = "probe failed";
        return tp;
    }
    tp.detected = kboot_ddd::clip(ln[..], 127);
    if expected_sub.len > 0 && find_icase(ln[..], expected_sub) < 0 {
        tp.status = "drift";
    } else {
        tp.status = "ok";
    }
    return tp;
}

fn probe_host_toolchains(out: ToolProbe[>..]&) {
    out.clear();
    out.push(probe_one("K / Klang", "k", "--version", ">=0.9.3", "k v"));
    out.push(probe_sibling_tool("KVMM (Pure-K HVF)", "KACT_KVMM_BIN", "kvmm", "kvmm", "doctor", "Pure-K v2", "kvmm"));
    out.push(probe_sibling_tool("Knix (Zero-HV ELF)", "KACT_KNIX_BIN", "knix", "knix", "doctor", "zero-HV", "knix"));
    out.push(probe_sibling_tool("KRun (Zero-HV OCI)", "KACT_KRUN_VM_BIN", "krun", "krun-vm", "backend", "knix+kvmm", "knix"));
    var ros = ToolProbe { name: "RosettaLinux (x64)", locked: "optional", .. };
    if file_exists("/Library/Apple/usr/libexec/oah/RosettaLinux/rosetta") {
        ros.status = "ok";
        ros.detected = "/Library/Apple/usr/libexec/oah/RosettaLinux/rosetta";
    } else {
        ros.status = "ok";
        ros.detected = "not present (FEX/Box64 fallback)";
    }
    out.push(ros);
    out.push(probe_one("Zig", "zig", "version", ">=0.16", "0."));
    out.push(probe_one("Bun", "bun", "--version", ">=1.2", "1."));
    out.push(probe_one("Node.js", "node", "--version", ">=20.0", "v"));
    out.push(probe_one("GitHub CLI", "gh", "--version", ">=2.0", "gh version"));
    out.push(probe_zstd());
    out.push(probe_one("rsync", "rsync", "--version", "installed", "rsync"));
    out.push(probe_one("macOS codesign", "codesign", "-h", "GUI Keychain", "codesign"));
}

fn probe_toolchains_for_profile(profile: const u8[:], out: ToolProbe[>..]&, warnings: u8[..255][>..]&) {
    out.clear();
    warnings.clear();
    if profile == "rust-cross" || profile == "tauri-cross" {
        out.push(probe_one("rustup", "rustup", "--version", "installed", "rustup"));
        out.push(probe_rustup_path_guard(warnings));
        out.push(probe_rustup_target("x86_64-pc-windows-msvc", warnings));
        out.push(probe_one("cargo-xwin", "cargo-xwin", "--version", "installed", "cargo-xwin"));
        out.push(probe_one("lld-link", "lld-link", "--version", "LLVM lld", "LLD"));
        out.push(probe_one("llvm-rc", "llvm-rc", "/?", "LLVM rc", "LLVM"));
        out.push(probe_one("clang-cl", "clang-cl", "--version", "LLVM clang", "clang"));
        out.push(probe_one("makensis (NSIS)", "makensis", "-VERSION", ">=3.0", "v"));
        out.push(probe_xwin_cache(warnings));
        out.push(probe_zstd());
        if profile == "tauri-cross" {
            out.push(probe_one("Node.js", "node", "--version", ">=20.0", "v"));
            out.push(probe_one("Bun", "bun", "--version", "installed", "1."));
            var seven_p: u8[>..] = [];
            if find_bin("7z", seven_p) {
                out.push(probe_one("7-Zip (NSIS verify)", "7z", "-h", "installed", "7-Zip"));
            } else {
                out.push(probe_one("7-Zip (NSIS verify)", "7zz", "-h", "installed", "7-Zip"));
            }
            out.push(probe_one("llvm-readobj", "llvm-readobj", "--version", "PE COFF audit", "LLVM"));
        }
        var lc: u8[>..] = [];
        var lg: u8[>..] = [];
        if (!env("LC_ALL", lc) || lc.len == 0) && (!env("LANG", lg) || lg.len == 0) {
            warnings.push(kboot_ddd::clip("Locale unset (LC_ALL/LANG empty): makensis v3.13 may abort with std::bad_alloc; kact Host Executor auto-injects LC_ALL=en_US.UTF-8.", 255));
        }
        return;
    }
    probe_host_toolchains(out);
}

fn format_env_probes_with_warnings_json(profile: const u8[:], probes: const ToolProbe[:],
                                        warnings: const u8[..255][:], out: u8[>..]&) {
    out.clear();
    var n_ok: i32 = 0; var n_drift: i32 = 0; var n_miss: i32 = 0;
    for i in probes.len {
        if probes[i].status[..] == "ok" { n_ok += 1; }
        else if probes[i].status[..] == "drift" { n_drift += 1; }
        else { n_miss += 1; }
    }
    out.append("{\"ok\":true,\"profile\":");
    jesc(out, if profile.len > 0 { profile } else { "default" });
    format(out, ",\"summary\":{\"ok\":", n_ok, ",\"drift\":", n_drift, ",\"missing\":", n_miss, "},\"tools\":[");
    for i in probes.len {
        if i > 0 { out.push(','); }
        out.append("{\"name\":"); jesc(out, probes[i].name[..]);
        out.append(",\"locked\":"); jesc(out, probes[i].locked[..]);
        out.append(",\"detected\":"); jesc(out, probes[i].detected[..]);
        out.append(",\"status\":"); jesc(out, probes[i].status[..]);
        out.push('}');
    }
    out.append("],\"warnings\":[");
    for i in warnings.len {
        if i > 0 { out.push(','); }
        jesc(out, warnings[i][..]);
    }
    out.append("]}");
}

fn format_env_probes_json(probes: const ToolProbe[:], out: u8[>..]&) {
    var empty_w: u8[..255][>..] = [];
    format_env_probes_with_warnings_json("default", probes, empty_w[..], out);
}
