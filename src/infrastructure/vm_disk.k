// Infrastructure Layer: Zero-QEMU Pure-K Disk Image & Runtime Discovery Toolkit (`kvmm img`).
// Uses Pure-K `kvmm img` subcommands (APFS `clonefile` / Linux `FICLONE` native CoW,
// Pure-K QCOW2 v2/v3 read-only importer, Pure-K GPT+ext4 boot extractor).

namespace vm_disk;

import std;
import os;
import json;
import .env_manager;
import .k3s_admin;
import src.infrastructure.hypervisor.disk_image;

fn find_sibling_bin(env_key: const u8[:], rel_repo: const u8[:], bin_name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var ev: u8[>..] = [];
    if env_key.len > 0 && env(env_key, ev) && ev.len > 0 && file_exists(ev[..]) {
        out.append(ev[..]);
        return true;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p0 = str(home[..], "/.local/bin/", bin_name);
        if file_exists(p0[..]) { out.append(p0[..]); return true; }
    }
    var cur_wd: u8[>..] = [];
    cwd(cur_wd);
    if cur_wd.len > 0 {
        let c1 = str(cur_wd[..], "/../", rel_repo, "/build/", bin_name);
        if file_exists(c1[..]) { out.append(c1[..]); return true; }
        let c2 = str(cur_wd[..], "/", rel_repo, "/build/", bin_name);
        if file_exists(c2[..]) { out.append(c2[..]); return true; }
    }
    let kense_abs = str("/Volumes/GXF-Q-8T/kense/", rel_repo, "/build/", bin_name);
    if file_exists(kense_abs[..]) { out.append(kense_abs[..]); return true; }
    return env_manager::find_bin(bin_name, out);
}

fn find_self_kact_bin(out: u8[>..]&) -> bool {
    out.clear();
    var ev: u8[>..] = [];
    if env("KACT_BIN", ev) && ev.len > 0 && file_exists(ev[..]) {
        out.append(ev[..]);
        return true;
    }
    let argv = args();
    if argv.len > 0 && argv[0].len > 0 && file_exists(argv[0]) {
        out.append(argv[0]);
        return true;
    }
    var cur: u8[>..] = [];
    cwd(cur);
    if cur.len > 0 {
        let b1 = str(cur[..], "/build/kact");
        if file_exists(b1[..]) { out.append(b1[..]); return true; }
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let h1 = str(home[..], "/.local/bin/kact");
        if file_exists(h1[..]) { out.append(h1[..]); return true; }
    }
    if file_exists("/Volumes/GXF-Q-8T/kense/kact/build/kact") {
        out.append("/Volumes/GXF-Q-8T/kense/kact/build/kact");
        return true;
    }
    return env_manager::find_bin("kact", out);
}

fn find_kvmm_bin(out: u8[>..]&) -> bool {
    // Prefer built-in `kact vm _worker` (zero separate kvmm binary).
    var ev: u8[>..] = [];
    if env("KACT_KVMM_BIN", ev) && ev.len > 0 && file_exists(ev[..]) {
        out.clear();
        out.append(ev[..]);
        return true;
    }
    return find_self_kact_bin(out);
}

fn find_kvmm_agent_bin(kact_bin: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var ev: u8[>..] = [];
    if env("KACT_GUEST_AGENT_BIN", ev) && ev.len > 0 && file_exists(ev[..]) {
        out.append(ev[..]);
        return true;
    }
    var slash: i64 = -1;
    for i in kact_bin.len { if kact_bin[i] == '/' { slash = i; } }
    if slash > 0 {
        let c0 = str(kact_bin[..slash], "/kact-guest-agent-linux-arm64");
        if file_exists(c0[..]) { out.append(c0[..]); return true; }
        let c1 = str(kact_bin[..slash], "/kvmm-agent-linux-arm64");
        if file_exists(c1[..]) { out.append(c1[..]); return true; }
    }
    if find_sibling_bin("KACT_KVMM_AGENT_BIN", "kact", "kact-guest-agent-linux-arm64", out) {
        return true;
    }
    return find_sibling_bin("KACT_KVMM_AGENT_BIN", "kvmm", "kvmm-agent-linux-arm64", out);
}

fn find_knix_bin(out: u8[>..]&) -> bool {
    return find_sibling_bin("KACT_KNIX_BIN", "knix", "knix", out);
}

fn find_krun_vm_bin(out: u8[>..]&) -> bool {
    return find_sibling_bin("KACT_KRUN_VM_BIN", "krun", "krun-vm", out);
}

fn find_kx86_linux_bin(out: u8[>..]&) -> bool {
    return find_sibling_bin("KACT_KX86_LINUX_BIN", "knix", "kx86-linux-arm64", out);
}

// Discover standalone TianoCore AAVMF ROM independent of QEMU.
fn find_uefi_code(out: u8[>..]&) -> bool {
    out.clear();
    var ev: u8[>..] = [];
    if env("KACT_UEFI_CODE", ev) && ev.len > 0 && file_exists(ev[..]) {
        out.append(ev[..]);
        return true;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p0 = str(home[..], "/.kact/firmware/AAVMF_CODE.fd");
        if file_exists(p0[..]) { out.append(p0[..]); return true; }
    }
    let cands: const u8[:][4] = [
        "/Volumes/GXF-Q-8T/kense/kvmm/build/AAVMF_CODE.fd",
        "/Volumes/GXF-Q-8T/kense/kvmm/build/kvmm-uefi.bin",
        "/usr/share/AAVMF/AAVMF_CODE.fd",
        "/opt/homebrew/share/aavmf/AAVMF_CODE.fd",
    ];
    for i in 4 {
        if file_exists(cands[i]) { out.append(cands[i]); return true; }
    }
    return false;
}

fn create_raw(path: const u8[:], disk_gb: i32, err_out: u8[>..]&) -> bool {
    err_out.clear();
    let eff_gb: u64 = if disk_gb >= 1 && disk_gb <= 512 { disk_gb as u64 } else { 40 };
    return disk_image::create_raw_gb(path, eff_gb, err_out);
}

fn clone_cow(src: const u8[:], dst: const u8[:], backing: const u8[:], err_out: u8[>..]&) -> bool {
    err_out.clear();
    var nat = false;
    return disk_image::clone_cow(src, dst, backing, nat, err_out);
}

fn info_json(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    return disk_image::info_json(path, out);
}

fn import_qcow2(src: const u8[:], dst: const u8[:], resize_gb: i32, err_out: u8[>..]&) -> bool {
    err_out.clear();
    let sz_gb: u64 = if resize_gb > 0 { resize_gb as u64 } else { 0 };
    var out_sz: u64 = 0;
    return disk_image::import_qcow2(src, dst, sz_gb, out_sz, err_out);
}

fn extract_boot_and_inject_agent(raw_disk: const u8[:], boot_dir: const u8[:],
                                 kernel_out: u8[>..]&, initrd_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    kernel_out.clear();
    initrd_out.clear();
    err_out.clear();
    var kp: u8[>..] = [];
    var rp: u8[>..] = [];
    if !disk_image::extract_boot_artifacts(raw_disk, boot_dir, kp, rp, err_out) {
        return false;
    }
    if kp.len == 0 || !file_exists(kp[..]) {
        err_out.append("extracted vmlinuz missing");
        return false;
    }
    kernel_out.append(kp[..]);
    if rp.len > 0 && file_exists(rp[..]) {
        var self_bin: u8[>..] = [];
        let _ = find_self_kact_bin(self_bin);
        var agent_bin: u8[>..] = [];
        if find_kvmm_agent_bin(self_bin[..], agent_bin) {
            let inj = str(boot_dir, "/initrd-agent.img");
            var ierr: u8[>..] = [];
            if disk_image::make_agent_initrd_overlay(agent_bin[..], rp[..], inj[..], ierr) && file_exists(inj[..]) {
                initrd_out.append(inj[..]);
                return true;
            }
        }
        initrd_out.append(rp[..]);
    }
    return true;
}
