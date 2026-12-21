// Infrastructure Layer: Build Environment & Toolchain Probe Manager.
// Probes local host toolchains (k, rustc, cargo, zig, bun, node, qemu, swtpm, gh, codesign, xcrun, zstd, rsync),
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

fn first_line(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    let nl = find(raw, "\n");
    let ln = if nl >= 0 { trim(raw[..nl]) } else { trim(raw) };
    out.append(ln);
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
    let dirs: const u8[:][5] = [
        "/opt/homebrew/bin/",
        "/opt/homebrew/opt/rustup/bin/",
        "/usr/local/bin/",
        "/usr/bin/",
        "/bin/",
    ];
    for i in 5 {
        let p = str(dirs[i], name);
        if file_exists(p[..]) { out.append(p[..]); return true; }
    }
    return false;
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
    if expected_sub.len > 0 && find(ln[..], expected_sub) < 0 {
        tp.status = "drift";
    } else {
        tp.status = "ok";
    }
    return tp;
}

fn probe_host_toolchains(out: ToolProbe[>..]&) {
    out.clear();
    out.push(probe_one("K / Klang", "k", "--version", ">=0.8.3", "0.8."));
    out.push(probe_one("QEMU aarch64", "qemu-system-aarch64", "--version", ">=11.0", "11."));
    out.push(probe_one("QEMU x86_64", "qemu-system-x86_64", "--version", ">=11.0", "11."));
    out.push(probe_one("qemu-img", "qemu-img", "--version", ">=11.0", "11."));
    out.push(probe_one("swtpm (TPM2)", "swtpm", "--version", ">=0.10", "0.10"));
    out.push(probe_one("Zig", "zig", "version", "0.17.1 (proj)", "0.17.1"));
    out.push(probe_one("Bun", "bun", "--version", "1.4.5 (proj)", "1.4.5"));
    out.push(probe_one("Node.js", "node", "--version", ">=24.0", "v"));
    out.push(probe_one("GitHub CLI", "gh", "--version", ">=2.0", "gh version"));
    out.push(probe_one("zstd", "zstd", "--version", "installed", "zstd"));
    out.push(probe_one("rsync", "rsync", "--version", "installed", "rsync"));
    out.push(probe_one("macOS codesign", "codesign", "-h", "GUI Keychain", "codesign"));
}

fn format_env_probes_json(probes: const ToolProbe[:], out: u8[>..]&) {
    out.clear();
    var n_ok: i32 = 0; var n_drift: i32 = 0; var n_miss: i32 = 0;
    for i in probes.len {
        if probes[i].status[..] == "ok" { n_ok += 1; }
        else if probes[i].status[..] == "drift" { n_drift += 1; }
        else { n_miss += 1; }
    }
    format(out, "{\"ok\":true,\"summary\":{\"ok\":", n_ok, ",\"drift\":", n_drift, ",\"missing\":", n_miss, "},\"tools\":[");
    for i in probes.len {
        if i > 0 { out.push(','); }
        out.append("{\"name\":"); jesc(out, probes[i].name[..]);
        out.append(",\"locked\":"); jesc(out, probes[i].locked[..]);
        out.append(",\"detected\":"); jesc(out, probes[i].detected[..]);
        out.append(",\"status\":"); jesc(out, probes[i].status[..]);
        out.push('}');
    }
    out.append("]}");
}
