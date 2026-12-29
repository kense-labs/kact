// Infrastructure Layer: Zero-QEMU Pure-K Disk Image & Runtime Discovery Toolkit (`kvmm img`).
// Uses Pure-K `kvmm img` subcommands (APFS `clonefile` / Linux `FICLONE` native CoW,
// Pure-K QCOW2 v2/v3 read-only importer, Pure-K GPT+ext4 boot extractor).

namespace vm_disk;

import std;
import os;
import json;
import .env_manager;
import .k3s_admin;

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

fn find_kvmm_bin(out: u8[>..]&) -> bool {
    return find_sibling_bin("KACT_KVMM_BIN", "kvmm", "kvmm", out);
}

fn find_kvmm_agent_bin(kvmm_bin: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var slash: i64 = -1;
    for i in kvmm_bin.len { if kvmm_bin[i] == '/' { slash = i; } }
    if slash > 0 {
        let cand = str(kvmm_bin[..slash], "/kvmm-agent-linux-arm64");
        if file_exists(cand[..]) { out.append(cand[..]); return true; }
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
    var bin: u8[>..] = [];
    if !find_kvmm_bin(bin) { err_out.append("kvmm binary not found"); return false; }
    let eff_gb = if disk_gb >= 1 && disk_gb <= 512 { disk_gb } else { 40 };
    let gb_s = str(eff_gb);
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "img");
    k3s_admin::push_arg(args, "create-raw");
    k3s_admin::push_arg(args, path);
    k3s_admin::push_arg(args, gb_s[..]);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(bin[..], args[..], "", so, se, 15000) != 0 {
        err_out.append(if se.len > 0 { se[..] } else { so[..] });
        return false;
    }
    return true;
}

fn clone_cow(src: const u8[:], dst: const u8[:], backing: const u8[:], err_out: u8[>..]&) -> bool {
    err_out.clear();
    var bin: u8[>..] = [];
    if !find_kvmm_bin(bin) { err_out.append("kvmm binary not found"); return false; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "img");
    k3s_admin::push_arg(args, "clone-cow");
    k3s_admin::push_arg(args, src);
    k3s_admin::push_arg(args, dst);
    if backing.len > 0 {
        k3s_admin::push_arg(args, "--backing");
        k3s_admin::push_arg(args, backing);
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(bin[..], args[..], "", so, se, 60000) != 0 {
        err_out.append(if se.len > 0 { se[..] } else { so[..] });
        return false;
    }
    return true;
}

fn info_json(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var bin: u8[>..] = [];
    if !find_kvmm_bin(bin) { return false; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "img");
    k3s_admin::push_arg(args, "info");
    k3s_admin::push_arg(args, path);
    var se: u8[>..] = [];
    return k3s_admin::run_bin(bin[..], args[..], "", out, se, 10000) == 0;
}

fn import_qcow2(src: const u8[:], dst: const u8[:], resize_gb: i32, err_out: u8[>..]&) -> bool {
    err_out.clear();
    var bin: u8[>..] = [];
    if !find_kvmm_bin(bin) { err_out.append("kvmm binary not found"); return false; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "img");
    k3s_admin::push_arg(args, "import-qcow2");
    k3s_admin::push_arg(args, src);
    k3s_admin::push_arg(args, dst);
    if resize_gb > 0 {
        let gbs = str(resize_gb);
        k3s_admin::push_arg(args, "--size-gb");
        k3s_admin::push_arg(args, gbs[..]);
    }
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(bin[..], args[..], "", so, se, 300000) != 0 {
        err_out.append(if se.len > 0 { se[..] } else { so[..] });
        return false;
    }
    return true;
}

fn extract_boot_and_inject_agent(raw_disk: const u8[:], boot_dir: const u8[:],
                                 kernel_out: u8[>..]&, initrd_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    kernel_out.clear();
    initrd_out.clear();
    err_out.clear();
    var bin: u8[>..] = [];
    if !find_kvmm_bin(bin) { err_out.append("kvmm binary not found"); return false; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "img");
    k3s_admin::push_arg(args, "extract-boot");
    k3s_admin::push_arg(args, raw_disk);
    k3s_admin::push_arg(args, boot_dir);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(bin[..], args[..], "", so, se, 60000) != 0 {
        err_out.append(if se.len > 0 { se[..] } else { so[..] });
        return false;
    }
    let kp = str(boot_dir, "/vmlinuz");
    let rp = str(boot_dir, "/initrd.img");
    if !file_exists(kp[..]) {
        err_out.append("extracted vmlinuz missing");
        return false;
    }
    kernel_out.append(kp[..]);
    if file_exists(rp[..]) {
        var agent_bin: u8[>..] = [];
        if find_kvmm_agent_bin(bin[..], agent_bin) {
            let inj = str(boot_dir, "/initrd-agent.img");
            var iargs: u8[>..] = [];
            k3s_admin::push_arg(iargs, "img");
            k3s_admin::push_arg(iargs, "inject-agent");
            k3s_admin::push_arg(iargs, agent_bin[..]);
            k3s_admin::push_arg(iargs, rp[..]);
            k3s_admin::push_arg(iargs, inj[..]);
            var iso: u8[>..] = []; var ise: u8[>..] = [];
            if k3s_admin::run_bin(bin[..], iargs[..], "", iso, ise, 30000) == 0 && file_exists(inj[..]) {
                initrd_out.append(inj[..]);
                return true;
            }
        }
        initrd_out.append(rp[..]);
    }
    return true;
}
