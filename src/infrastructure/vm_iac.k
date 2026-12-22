// Infrastructure Layer: Vagrant-Style Git-Managed QEMU VM-as-Code Engine.
// Implements:
//   - 3-Layer Content-Addressed qcow2 Backing Chain (Layer 0 OS Base [RO] -> Layer 1 Tools Template [RO] -> Layer 2 Overlay [RW])
//   - Detached Persistent Cache Volume (`caches/<vol>.qcow2`) preserved across resets & L1 rebuilds
//   - Dynamic cloud-init / autounattend.xml seed.iso generator (zero secrets in Git)
//   - `diff`, `lock`, `export-spec`, `up`, `provision`, `reset`, and Linux-only `.kbox.tar.zst` export/import

namespace vm_iac;

import std;
import os;
import json;
import kboot_ddd;
import kboot_orm;
import src.crypto;
import src.domain.vm_spec_ctx;
import .build_store;
import .build_config;
import .vm_spec_store;
import .qemu_manager;
import .env_manager;
import .k3s_admin;

fn jesc(out: u8[>..]&, s: const u8[:]) {
    json::format_string(out, s);
}

fn ensure_dir_p(path: const u8[:]) {
    if path.len == 0 || stat_kind(path, true) == 2 { return; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "-p");
    k3s_admin::push_arg(args, path);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let _ = k3s_admin::run_bin("/bin/mkdir", args[..], "", so, se, 3000);
}

fn chmod_mode(mode: const u8[:], path: const u8[:]) {
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, mode);
    k3s_admin::push_arg(args, path);
    var so: u8[>..] = []; var se: u8[>..] = [];
    let _ = k3s_admin::run_bin("/bin/chmod", args[..], "", so, se, 3000);
}

fn hash8(h: const u8[:]) -> const u8[:] {
    return if h.len >= 8 { h[..8] } else { h };
}

fn resolve_vm_root(base_dir: const u8[:], override_root: const u8[:], out: u8[>..]&) {
    out.clear();
    if override_root.len > 0 { out.append(override_root); return; }
    var ev: u8[>..] = [];
    if env("KACT_VM_ROOT", ev) && ev.len > 0 { out.append(ev[..]); return; }
    var bcfg = build_config::LocalBuildConfig { .. };
    if build_config::load_for_project_dir(base_dir, bcfg) && bcfg.vm_root.len > 0 {
        out.append(bcfg.vm_root[..]);
        return;
    }
    format(out, base_dir, "/.kact/vm-store");
}

fn qemu_img_create_base(path: const u8[:], disk_gb: i32) -> bool {
    var qimg: u8[>..] = [];
    if !env_manager::find_bin("qemu-img", qimg) { return false; }
    var sz: u8[>..] = [];
    let eff_gb = if disk_gb >= 1 && disk_gb <= 512 { disk_gb } else { 40 };
    format(sz, eff_gb, "G");
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "create");
    k3s_admin::push_arg(args, "-f");
    k3s_admin::push_arg(args, "qcow2");
    k3s_admin::push_arg(args, path);
    k3s_admin::push_arg(args, sz[..]);
    var so: u8[>..] = []; var se: u8[>..] = [];
    return k3s_admin::run_bin(qimg[..], args[..], "", so, se, 10000) == 0;
}

fn is_real_sha256(s: const u8[:]) -> bool {
    if s.len != 64 { return false; }
    if s == "0000000000000000000000000000000000000000000000000000000000000000" { return false; }
    if s == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" { return false; }
    for i in 64 {
        let c = s[i];
        let hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if !hex { return false; }
    }
    return true;
}

fn sha256_file_stream(path: const u8[:], hex_out: u8[>..]&) -> bool {
    hex_out.clear();
    if !file_exists(path) { return false; }
    var bin_p: u8[>..] = [];
    if env_manager::find_bin("shasum", bin_p) {
        var args: u8[>..] = [];
        k3s_admin::push_arg(args, "-a");
        k3s_admin::push_arg(args, "256");
        k3s_admin::push_arg(args, path);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(bin_p[..], args[..], "", so, se, 120000) == 0 && so.len >= 64 {
            hex_out.append(so[..64]);
            return true;
        }
    }
    if env_manager::find_bin("sha256sum", bin_p) {
        var args: u8[>..] = [];
        k3s_admin::push_arg(args, path);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(bin_p[..], args[..], "", so, se, 120000) == 0 && so.len >= 64 {
            hex_out.append(so[..64]);
            return true;
        }
    }
    var raw: u8[>..] = [];
    if !read_file(path, raw) { return false; }
    let h = kact_crypto::sha256_hex(raw[..]);
    hex_out.append(h[..]);
    return true;
}

fn eq_hex_icase(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for i in a.len {
        let ca = if a[i] >= 'A' && a[i] <= 'Z' { a[i] + 32 } else { a[i] };
        let cb = if b[i] >= 'A' && b[i] <= 'Z' { b[i] + 32 } else { b[i] };
        if ca != cb { return false; }
    }
    return true;
}

fn url_basename(url: const u8[:], out: u8[>..]&) {
    out.clear();
    var last_sl: i64 = -1;
    for i in url.len {
        if url[i] == '/' { last_sl = i; }
    }
    var raw = if last_sl >= 0 && last_sl + 1 < url.len { url[last_sl + 1..] } else { url };
    let q = find(raw, "?");
    if q >= 0 { raw = raw[..q]; }
    for i in raw.len {
        let c = raw[i];
        let safe = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                   (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.';
        if safe { out.push(c); }
    }
    if out.len == 0 { out.append("cloudimg.img"); }
}

// Rewrite official cloud image URL against a KACT_IMAGE_MIRROR base (e.g. Tuna mirror).
fn build_mirror_url(mirror_base: const u8[:], orig_url: const u8[:], out: u8[>..]&) {
    out.clear();
    var m = trim(mirror_base);
    if m.len == 0 { return; }
    // If mirror already looks like a direct file URL ending with .img/.qcow2/.iso, use verbatim.
    if ends_with(m, ".img") || ends_with(m, ".qcow2") || ends_with(m, ".raw") {
        out.append(m);
        return;
    }
    while m.len > 0 && m[m.len - 1] == '/' { m = m[..m.len - 1]; }
    // Preserve path after host if orig_url has https://host/<path>, else append basename.
    let sch = find(orig_url, "://");
    if sch >= 0 {
        let after = orig_url[sch + 3..];
        let sl = find(after, "/");
        if sl >= 0 && sl + 1 < after.len {
            let rel = after[sl + 1..];
            // If mirror ends with same path segment prefix (e.g. .../current), avoid doubling; just append basename
            var bn: u8[>..] = [];
            url_basename(orig_url, bn);
            if ends_with(m, "/current") || ends_with(m, "/release") {
                format(out, m, "/", bn[..]);
            } else {
                format(out, m, "/", rel);
            }
            return;
        }
    }
    var bn: u8[>..] = [];
    url_basename(orig_url, bn);
    format(out, m, "/", bn[..]);
}

// Download & SHA-256 verify cloudimg into `$VM_ROOT/images/`, trying KACT_IMAGE_MIRROR -> spec.base_mirrors -> spec.base_url.
fn download_cloud_image(vm_root: const u8[:], spec: const vm_spec_ctx::VmSpec&,
                        img_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    img_out.clear();
    err_out.clear();
    let img_dir = str(vm_root, "/images");
    ensure_dir_p(img_dir[..]);
    var bn: u8[>..] = [];
    url_basename(spec.base_url[..], bn);
    let prefix = if is_real_sha256(spec.base_sha256[..]) { hash8(spec.base_sha256[..]) } else { hash8(spec.os_layer_hash[..]) };
    format(img_out, img_dir[..], "/", prefix, "-", bn[..]);

    let check_sha = is_real_sha256(spec.base_sha256[..]);
    if file_exists(img_out[..]) && stat_size(img_out[..], true) > 0 {
        if !check_sha { return true; }
        var cur_sha: u8[>..] = [];
        if sha256_file_stream(img_out[..], cur_sha) && eq_hex_icase(cur_sha[..], spec.base_sha256[..]) {
            return true;
        }
        let _ = delete_file(img_out[..]);
    }

    // Build ordered candidate URL list: KACT_IMAGE_MIRROR -> spec.base_mirrors -> spec.base_url
    var urls: u8[..511][>..] = [];
    var env_mir: u8[>..] = [];
    if env("KACT_IMAGE_MIRROR", env_mir) && trim(env_mir[..]).len > 0 {
        var mu: u8[>..] = [];
        build_mirror_url(env_mir[..], spec.base_url[..], mu);
        if mu.len > 0 { urls.push(kboot_ddd::clip(mu[..], 511)); }
    }
    if spec.base_mirrors.len > 0 {
        var pos: i64 = 0;
        let ms = spec.base_mirrors[..];
        while pos < ms.len {
            var end = pos;
            while end < ms.len && ms[end] != ',' { end += 1; }
            let item = trim(ms[pos..end]);
            pos = end + 1;
            if item.len > 0 {
                var mu: u8[>..] = [];
                if starts_with(item, "http://") || starts_with(item, "https://") || starts_with(item, "file://") {
                    if ends_with(item, ".img") || ends_with(item, ".qcow2") || ends_with(item, ".raw") {
                        mu.append(item);
                    } else {
                        build_mirror_url(item, spec.base_url[..], mu);
                    }
                    if mu.len > 0 { urls.push(kboot_ddd::clip(mu[..], 511)); }
                }
            }
        }
    }
    if spec.base_url.len > 0 {
        urls.push(kboot_ddd::clip(spec.base_url[..], 511));
    }

    var curl_p: u8[>..] = [];
    if !env_manager::find_bin("curl", curl_p) {
        err_out.append("curl binary not found on host for cloudimg download");
        return false;
    }

    let part_p = str(img_out[..], ".part");
    for i in urls.len {
        if file_exists(part_p[..]) { let _ = delete_file(part_p[..]); }
        var cargs: u8[>..] = [];
        k3s_admin::push_arg(cargs, "-fSL");
        k3s_admin::push_arg(cargs, "--retry"); k3s_admin::push_arg(cargs, "2");
        k3s_admin::push_arg(cargs, "--connect-timeout"); k3s_admin::push_arg(cargs, "20");
        k3s_admin::push_arg(cargs, "-o"); k3s_admin::push_arg(cargs, part_p[..]);
        k3s_admin::push_arg(cargs, urls[i][..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        // 15-minute ceiling for large cloud images on slow networks
        let rc = k3s_admin::run_bin(curl_p[..], cargs[..], "", so, se, 900000);
        if rc == 0 && file_exists(part_p[..]) && stat_size(part_p[..], true) > 0 {
            if check_sha {
                var got_sha: u8[>..] = [];
                if !sha256_file_stream(part_p[..], got_sha) || !eq_hex_icase(got_sha[..], spec.base_sha256[..]) {
                    let _ = delete_file(part_p[..]);
                    err_out.clear();
                    format(err_out, "SHA-256 mismatch for ", urls[i][..], ": expected ", spec.base_sha256[..], ", got ", got_sha[..]);
                    continue;
                }
            }
            var margs: u8[>..] = [];
            k3s_admin::push_arg(margs, "-f");
            k3s_admin::push_arg(margs, part_p[..]);
            k3s_admin::push_arg(margs, img_out[..]);
            so.clear(); se.clear();
            if k3s_admin::run_bin("/bin/mv", margs[..], "", so, se, 10000) == 0 && file_exists(img_out[..]) {
                return true;
            }
        } else {
            let _ = delete_file(part_p[..]);
            err_out.clear();
            format(err_out, "download failed from ", urls[i][..], ": ", trim(se[..]));
        }
    }
    if err_out.len == 0 { err_out.append("failed downloading cloudimg from all candidate URLs"); }
    return false;
}

fn qemu_img_convert_and_resize(src_img: const u8[:], dst_qcow2: const u8[:], disk_gb: i32, err_out: u8[>..]&) -> bool {
    var qimg: u8[>..] = [];
    if !env_manager::find_bin("qemu-img", qimg) {
        err_out.append("qemu-img not found");
        return false;
    }
    let tmp_dst = str(dst_qcow2, ".tmp");
    if file_exists(tmp_dst[..]) { let _ = delete_file(tmp_dst[..]); }
    var cargs: u8[>..] = [];
    k3s_admin::push_arg(cargs, "convert");
    k3s_admin::push_arg(cargs, "-O");
    k3s_admin::push_arg(cargs, "qcow2");
    k3s_admin::push_arg(cargs, src_img);
    k3s_admin::push_arg(cargs, tmp_dst[..]);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(qimg[..], cargs[..], "", so, se, 300000) != 0 {
        let _ = delete_file(tmp_dst[..]);
        err_out.append(str("qemu-img convert failed: ", trim(se[..]))[..]);
        return false;
    }
    let eff_gb = if disk_gb >= 1 && disk_gb <= 512 { disk_gb } else { 40 };
    var sz: u8[>..] = []; format(sz, eff_gb, "G");
    var rargs: u8[>..] = [];
    k3s_admin::push_arg(rargs, "resize");
    k3s_admin::push_arg(rargs, tmp_dst[..]);
    k3s_admin::push_arg(rargs, sz[..]);
    so.clear(); se.clear();
    // Ignore shrink warning if target disk_gb is smaller than source virtual size
    let _ = k3s_admin::run_bin(qimg[..], rargs[..], "", so, se, 30000);
    var margs: u8[>..] = [];
    k3s_admin::push_arg(margs, "-f");
    k3s_admin::push_arg(margs, tmp_dst[..]);
    k3s_admin::push_arg(margs, dst_qcow2);
    so.clear(); se.clear();
    if k3s_admin::run_bin("/bin/mv", margs[..], "", so, se, 10000) != 0 {
        let _ = delete_file(tmp_dst[..]);
        err_out.append("failed moving converted Layer 0 qcow2 into place");
        return false;
    }
    return true;
}

// Generate per-VM Ed25519 SSH keypair inside `<vm_dir>/id_ed25519` (never committed to Git).
fn ensure_vm_ssh_keypair(vm_dir: const u8[:], vm_name: const u8[:], priv_out: u8[>..]&, pub_out: u8[>..]&) -> bool {
    priv_out.clear();
    pub_out.clear();
    ensure_dir_p(vm_dir);
    format(priv_out, vm_dir, "/id_ed25519");
    let pub_p = str(priv_out[..], ".pub");
    if !file_exists(priv_out[..]) || !file_exists(pub_p[..]) {
        if file_exists(priv_out[..]) { let _ = delete_file(priv_out[..]); }
        if file_exists(pub_p[..]) { let _ = delete_file(pub_p[..]); }
        var kg: u8[>..] = [];
        if !env_manager::find_bin("ssh-keygen", kg) { return false; }
        var args: u8[>..] = [];
        k3s_admin::push_arg(args, "-t"); k3s_admin::push_arg(args, "ed25519");
        k3s_admin::push_arg(args, "-N"); k3s_admin::push_arg(args, "");
        k3s_admin::push_arg(args, "-C"); k3s_admin::push_arg(args, str("kact-", vm_name)[..]);
        k3s_admin::push_arg(args, "-f"); k3s_admin::push_arg(args, priv_out[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(kg[..], args[..], "", so, se, 10000) != 0 { return false; }
    }
    chmod_mode("0600", priv_out[..]);
    var raw: u8[>..] = [];
    if !read_file(pub_p[..], raw) { return false; }
    pub_out.append(trim(raw[..]));
    return pub_out.len > 0;
}

// Discover EDK2 UEFI firmware for arm64 / x64 and copy writable vars.fd into `<vm_dir>/vars.fd`.
fn resolve_uefi_firmware(arch: const u8[:], vm_dir: const u8[:], code_out: u8[>..]&, vars_out: u8[>..]&) {
    code_out.clear();
    vars_out.clear();
    if arch == "arm64" {
        let codes: const u8[:][3] = [
            "/opt/homebrew/share/qemu/edk2-aarch64-code.fd",
            "/usr/local/share/qemu/edk2-aarch64-code.fd",
            "/usr/share/AAVMF/AAVMF_CODE.fd",
        ];
        for i in 3 {
            if file_exists(codes[i]) { code_out.append(codes[i]); break; }
        }
        let vars_src: const u8[:][3] = [
            "/opt/homebrew/share/qemu/edk2-arm-vars.fd",
            "/usr/local/share/qemu/edk2-arm-vars.fd",
            "/usr/share/AAVMF/AAVMF_VARS.fd",
        ];
        let dst_v = str(vm_dir, "/vars.fd");
        if !file_exists(dst_v[..]) {
            for i in 3 {
                if file_exists(vars_src[i]) {
                    var cpa: u8[>..] = [];
                    k3s_admin::push_arg(cpa, vars_src[i]);
                    k3s_admin::push_arg(cpa, dst_v[..]);
                    var so: u8[>..] = []; var se: u8[>..] = [];
                    let _ = k3s_admin::run_bin("/bin/cp", cpa[..], "", so, se, 5000);
                    break;
                }
            }
        }
        if file_exists(dst_v[..]) { vars_out.append(dst_v[..]); }
    } else {
        let codes: const u8[:][3] = [
            "/opt/homebrew/share/qemu/edk2-x86_64-code.fd",
            "/usr/local/share/qemu/edk2-x86_64-code.fd",
            "/usr/share/OVMF/OVMF_CODE.fd",
        ];
        for i in 3 {
            if file_exists(codes[i]) { code_out.append(codes[i]); break; }
        }
        let vars_src: const u8[:][3] = [
            "/opt/homebrew/share/qemu/edk2-i386-vars.fd",
            "/usr/local/share/qemu/edk2-i386-vars.fd",
            "/usr/share/OVMF/OVMF_VARS.fd",
        ];
        let dst_v = str(vm_dir, "/vars.fd");
        if !file_exists(dst_v[..]) {
            for i in 3 {
                if file_exists(vars_src[i]) {
                    var cpa: u8[>..] = [];
                    k3s_admin::push_arg(cpa, vars_src[i]);
                    k3s_admin::push_arg(cpa, dst_v[..]);
                    var so: u8[>..] = []; var se: u8[>..] = [];
                    let _ = k3s_admin::run_bin("/bin/cp", cpa[..], "", so, se, 5000);
                    break;
                }
            }
        }
        if file_exists(dst_v[..]) { vars_out.append(dst_v[..]); }
    }
}

// Materialize the 3-Layer Content-Addressed CoW Backing Chain + Detached Cache Volume.
// Invariant: L0 and L1 are chmod 444 (immutable backing files); L2 is writable CoW overlay;
// detached cache volume is NEVER wiped once created.
fn materialize_three_layer_cow(vm_root: const u8[:], spec: const vm_spec_ctx::VmSpec&,
                               dry_run: bool, force_l1: bool, force_l2: bool,
                               l0_out: u8[>..]&, l1_out: u8[>..]&, l2_out: u8[>..]&,
                               cache_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    l0_out.clear(); l1_out.clear(); l2_out.clear(); cache_out.clear(); err_out.clear();
    let tpl_dir = str(vm_root, "/templates");
    let vm_dir = str(vm_root, "/vms/", spec.name[..]);
    let cache_dir = str(vm_root, "/caches");
    ensure_dir_p(tpl_dir[..]);
    ensure_dir_p(vm_dir[..]);
    ensure_dir_p(cache_dir[..]);

    format(l0_out, tpl_dir[..], "/os-", spec.name[..], "-", hash8(spec.os_layer_hash[..]), ".qcow2");
    format(l1_out, tpl_dir[..], "/tpl-", spec.name[..], "-", hash8(spec.tools_layer_hash[..]), ".qcow2");
    format(l2_out, vm_dir[..], "/overlay.qcow2");

    // Layer 0: OS Base (read-only) — real cloudimg download/verify/convert when !dry_run && url is set
    if !file_exists(l0_out[..]) {
        if !dry_run && spec.base_kind[..] == "cloudimg" && spec.base_url.len > 0 {
            var dl_img: u8[>..] = [];
            if !download_cloud_image(vm_root, spec, dl_img, err_out) { return false; }
            if !qemu_img_convert_and_resize(dl_img[..], l0_out[..], spec.disk_gb, err_out) { return false; }
        } else {
            if !qemu_img_create_base(l0_out[..], spec.disk_gb) {
                err_out.append("qemu-img failed creating Layer 0 base disk");
                return false;
            }
        }
        chmod_mode("0444", l0_out[..]);
    }

    // Layer 1: Toolchain Template (CoW backed by Layer 0, read-only once sealed)
    if force_l1 && file_exists(l1_out[..]) {
        chmod_mode("0644", l1_out[..]);
        let _ = delete_file(l1_out[..]);
    }
    if !file_exists(l1_out[..]) {
        if !qemu_manager::create_cow_overlay(l0_out[..], l1_out[..]) {
            err_out.append("qemu-img failed creating Layer 1 CoW template");
            return false;
        }
        chmod_mode("0444", l1_out[..]);
    }

    // Layer 2: Writable Instance Overlay (CoW backed by Layer 1, <100ms resettable)
    if force_l2 && file_exists(l2_out[..]) {
        let _ = delete_file(l2_out[..]);
    }
    if !file_exists(l2_out[..]) {
        if !qemu_manager::create_cow_overlay(l1_out[..], l2_out[..]) {
            err_out.append("qemu-img failed creating Layer 2 CoW overlay");
            return false;
        }
    }

    // Detached Persistent Cache Volume (NEVER wiped on reset or Layer 1 re-bake)
    if spec.cache_volume.len > 0 {
        format(cache_out, cache_dir[..], "/", spec.cache_volume[..], ".qcow2");
        if !file_exists(cache_out[..]) {
            let _ = qemu_img_create_base(cache_out[..], if spec.cache_size_gb > 0 { spec.cache_size_gb } else { 60 });
        }
    }
    return true;
}

// Generate dynamic cloud-init / autounattend seed.iso at runtime (no secrets committed to Git).
// Injects per-VM SSH public key, default sudo user, rootfs auto-resize, and optional APT mirror.
fn generate_seed_iso(base_dir: const u8[:], vm_dir: const u8[:], spec: const vm_spec_ctx::VmSpec&,
                     ssh_pub_key: const u8[:], iso_out: u8[>..]&) -> bool {
    iso_out.clear();
    let stage = str(vm_dir, "/.seed-stage");
    ensure_dir_p(stage[..]);

    if spec.os[..] == "windows" {
        var xml: u8[>..] = [];
        if spec.unattend_path.len > 0 && vm_spec_store::is_safe_rel_path(spec.unattend_path[..]) {
            let up = str(base_dir, "/", spec.unattend_path[..]);
            let _ = read_file(up[..], xml);
        }
        if xml.len == 0 {
            format(xml, "<?xml version=\"1.0\" encoding=\"utf-8\"?><unattend><settings pass=\"oobeSystem\"><ComputerName>", spec.name[..], "</ComputerName></settings></unattend>\n");
        }
        let _ = write_file(str(stage[..], "/autounattend.xml")[..], xml[..]);
    } else {
        var meta: u8[>..] = [];
        format(meta, "instance-id: ", spec.name[..], "-", hash8(spec.spec_hash[..]), "\nlocal-hostname: ", spec.name[..], "\n");
        let _ = write_file(str(stage[..], "/meta-data")[..], meta[..]);

        let ssh_u = if spec.ssh_user.len > 0 { spec.ssh_user[..] } else { "kact" };
        let _ = write_file(str(vm_dir, "/ssh_user")[..], str(ssh_u, "\n")[..]);
        var apt_m: u8[>..] = [];
        if spec.apt_mirror.len > 0 {
            apt_m.append(spec.apt_mirror[..]);
        } else {
            let _ = env("KACT_APT_MIRROR", apt_m);
        }

        var ud: u8[>..] = [];
        format(ud, "#cloud-config\nhostname: ", spec.name[..], "\nssh_pwauth: false\npackage_update: true\n",
               "growpart:\n  mode: auto\n  devices: ['/']\nresize_rootfs: true\n",
               "users:\n  - name: ", ssh_u, "\n    groups: [sudo]\n    sudo: \"ALL=(ALL) NOPASSWD:ALL\"\n",
               "    shell: /bin/bash\n    lock_passwd: true\n");
        if ssh_pub_key.len > 0 {
            format(ud, "    ssh_authorized_keys:\n      - ", ssh_pub_key, "\n");
        }
        if trim(apt_m[..]).len > 0 {
            format(ud, "apt:\n  primary:\n    - arches: [default]\n      uri: ", trim(apt_m[..]), "\n");
        }
        format(ud, "runcmd:\n  - [ sh, -c, \"echo kact-spec=", hash8(spec.spec_hash[..]), " > /var/lib/kact-spec-hash\" ]\n");
        let _ = write_file(str(stage[..], "/user-data")[..], ud[..]);
    }

    format(iso_out, vm_dir, "/seed.iso");
    if file_exists(iso_out[..]) { let _ = delete_file(iso_out[..]); }
    var hdiutil_p: u8[>..] = [];
    if env_manager::find_bin("hdiutil", hdiutil_p) {
        var args: u8[>..] = [];
        k3s_admin::push_arg(args, "makehybrid");
        k3s_admin::push_arg(args, "-iso");
        k3s_admin::push_arg(args, "-joliet");
        k3s_admin::push_arg(args, "-default-volume-name");
        k3s_admin::push_arg(args, if spec.os[..] == "windows" { "KACTWIN" } else { "cidata" });
        k3s_admin::push_arg(args, "-o");
        k3s_admin::push_arg(args, iso_out[..]);
        k3s_admin::push_arg(args, stage[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(hdiutil_p[..], args[..], "", so, se, 15000) == 0 && file_exists(iso_out[..]) {
            return true;
        }
    }
    var mk_p: u8[>..] = [];
    if env_manager::find_bin("genisoimage", mk_p) || env_manager::find_bin("mkisofs", mk_p) {
        var args: u8[>..] = [];
        k3s_admin::push_arg(args, "-output"); k3s_admin::push_arg(args, iso_out[..]);
        k3s_admin::push_arg(args, "-volid"); k3s_admin::push_arg(args, if spec.os[..] == "windows" { "KACTWIN" } else { "cidata" });
        k3s_admin::push_arg(args, "-joliet"); k3s_admin::push_arg(args, "-rock");
        k3s_admin::push_arg(args, stage[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(mk_p[..], args[..], "", so, se, 15000) == 0 && file_exists(iso_out[..]) {
            return true;
        }
    }
    return false;
}

fn find_spec_by_name(specs: const vm_spec_ctx::VmSpec[:], name: const u8[:], out: vm_spec_ctx::VmSpec&) -> bool {
    for i in specs.len {
        if specs[i].name[..] == name { out = specs[i]; return true; }
    }
    return false;
}

fn alloc_free_ssh_port(db: const kboot_orm::Db&, seed_idx: i32) -> i32 {
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    var p: i32 = 22700 + seed_idx * 4;
    for _ in 64 {
        var used = false;
        for i in vms.len {
            if vms[i].ssh_port == p { used = true; break; }
        }
        if !used { return p; }
        p += 1;
    }
    return 22799;
}

// GET /api/vms/iac/diff & `kact vm diff`
fn vm_diff_json(base_dir: const u8[:], db: const kboot_orm::Db&, out: u8[>..]&) -> i32 {
    out.clear();
    var specs: vm_spec_ctx::VmSpec[>..] = [];
    var hyg = vm_spec_ctx::HygieneReport { .. };
    let has_spec = vm_spec_store::load_specs(base_dir, specs, hyg);
    var locks: vm_spec_ctx::VmLockEntry[>..] = [];
    let has_lock_file = vm_spec_store::load_locks(base_dir, locks);

    var n_sync: i32 = 0; var n_drift: i32 = 0; var n_miss: i32 = 0;
    out.append("{\"ok\":true,\"hasSpec\":"); out.append(if has_spec { "true" } else { "false" });
    out.append(",\"hasLock\":"); out.append(if has_lock_file { "true" } else { "false" });
    out.append(",\"hygiene\":{\"clean\":"); out.append(if hyg.clean { "true" } else { "false" });
    format(out, ",\"violations\":", hyg.violation_count, ",\"firstViolation\":");
    jesc(out, hyg.first_violation[..]);
    out.append("},\"vms\":[");

    for i in specs.len {
        let sp = specs[i];
        var lk = vm_spec_ctx::VmLockEntry { .. };
        let has_lk = vm_spec_store::find_lock(locks[..], sp.name[..], lk);
        var rec = build_store::QemuVmRecord { .. };
        let exists = build_store::find_vm(db, sp.name[..], rec);
        let diff = vm_spec_ctx::compute_diff(sp, lk, has_lk, exists, rec.os_layer_hash[..], rec.tools_layer_hash[..]);

        if diff.action == vm_spec_ctx::DIFF_IN_SYNC { n_sync += 1; }
        else if diff.action == vm_spec_ctx::DIFF_MISSING_VM { n_miss += 1; }
        else { n_drift += 1; }

        if i > 0 { out.push(','); }
        out.append("{\"name\":"); jesc(out, sp.name[..]);
        out.append(",\"os\":"); jesc(out, sp.os[..]);
        out.append(",\"arch\":"); jesc(out, sp.arch[..]);
        out.append(",\"accel\":"); jesc(out, sp.accel[..]);
        out.append(",\"mode\":"); jesc(out, sp.mode[..]);
        format(out, ",\"vcpus\":", sp.vcpus, ",\"ramMb\":", sp.ram_mb, ",\"diskGb\":", sp.disk_gb);
        out.append(",\"baseKind\":"); jesc(out, sp.base_kind[..]);
        out.append(",\"cacheVolume\":"); jesc(out, sp.cache_volume[..]);
        out.append(",\"cacheMount\":"); jesc(out, sp.cache_mount[..]);
        out.append(",\"specHash\":"); jesc(out, sp.spec_hash[..]);
        out.append(",\"osLayerHash\":"); jesc(out, sp.os_layer_hash[..]);
        out.append(",\"toolsLayerHash\":"); jesc(out, sp.tools_layer_hash[..]);
        out.append(",\"localOsHash\":"); jesc(out, rec.os_layer_hash[..]);
        out.append(",\"localToolsHash\":"); jesc(out, rec.tools_layer_hash[..]);
        out.append(",\"lockHash\":"); jesc(out, lk.spec_hash[..]);
        out.append(",\"action\":"); jesc(out, vm_spec_ctx::diff_action_str(diff.action));
        out.append(",\"reason\":"); jesc(out, diff.reason[..]);
        format(out, ",\"needsLayer0\":", if diff.needs_layer0 { "true" } else { "false" },
               ",\"needsLayer1\":", if diff.needs_layer1 { "true" } else { "false" },
               ",\"lockDrifted\":", if diff.lock_drifted { "true" } else { "false" },
               ",\"exportable\":", if vm_spec_ctx::can_export_box(sp) { "true" } else { "false" },
               ",\"localExists\":", if exists { "true" } else { "false" },
               ",\"localState\":"); jesc(out, if exists { rec.state[..] } else { "absent" });
        format(out, ",\"activeLeases\":", if exists { rec.active_leases } else { 0 },
               ",\"provisionCount\":", sp.provision_count, ",\"verifyCount\":", sp.verify_count, "}");
    }
    format(out, "],\"summary\":{\"total\":", specs.len, ",\"inSync\":", n_sync,
           ",\"drifted\":", n_drift, ",\"missing\":", n_miss, "}}");
    return 200;
}

// GET /api/vms/iac/spec
fn vm_spec_files_json(base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var spec_raw: u8[>..] = [];
    var lock_raw: u8[>..] = [];
    let sp_p = str(base_dir, "/.kact/vms.kcl");
    let lk_p = str(base_dir, "/.kact/vms.lock");
    let has_sp = file_exists(sp_p[..]) && read_file(sp_p[..], spec_raw);
    let has_lk = file_exists(lk_p[..]) && read_file(lk_p[..], lock_raw);
    out.append("{\"ok\":true,\"specPath\":\".kact/vms.kcl\",\"lockPath\":\".kact/vms.lock\",\"hasSpec\":");
    out.append(if has_sp { "true" } else { "false" });
    out.append(",\"hasLock\":"); out.append(if has_lk { "true" } else { "false" });
    out.append(",\"specKcl\":"); jesc(out, spec_raw[..]);
    out.append(",\"lockKcl\":"); jesc(out, lock_raw[..]);
    out.push('}');
    return 200;
}

// POST /api/vms/iac/lock & `kact vm lock`
fn vm_lock_json(base_dir: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var specs: vm_spec_ctx::VmSpec[>..] = [];
    var hyg = vm_spec_ctx::HygieneReport { .. };
    if !vm_spec_store::load_specs(base_dir, specs, hyg) || specs.len == 0 {
        out.append("{\"ok\":false,\"error\":\"missing or empty .kact/vms.kcl\"}");
        return 404;
    }
    if !hyg.clean {
        out.append("{\"ok\":false,\"error\":"); jesc(out, hyg.first_violation[..]); out.push('}');
        return 400;
    }
    if !vm_spec_store::write_lock_file(base_dir, specs[..]) {
        out.append("{\"ok\":false,\"error\":\"failed writing .kact/vms.lock\"}");
        return 500;
    }
    format(out, "{\"ok\":true,\"locked\":", specs.len, ",\"lockPath\":\".kact/vms.lock\"}");
    return 200;
}

// POST /api/vms/iac/export-spec & `kact vm export-spec`
fn vm_export_spec_json(base_dir: const u8[:], db: const kboot_orm::Db&, write_disk: bool, out: u8[>..]&) -> i32 {
    out.clear();
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    if vms.len == 0 {
        out.append("{\"ok\":false,\"error\":\"no registered QEMU VMs to export\"}");
        return 404;
    }
    var kcl: u8[>..] = [];
    vm_spec_store::generate_spec_from_vms(vms[..], kcl);
    var hyg = vm_spec_ctx::HygieneReport { .. };
    vm_spec_ctx::validate_git_hygiene(kcl[..], hyg);
    if !hyg.clean {
        out.append("{\"ok\":false,\"error\":"); jesc(out, hyg.first_violation[..]); out.push('}');
        return 500;
    }
    if write_disk {
        let dir = str(base_dir, "/.kact");
        ensure_dir_p(dir[..]);
        let _ = write_file(str(base_dir, "/.kact/vms.kcl")[..], kcl[..]);
    }
    format(out, "{\"ok\":true,\"count\":", vms.len, ",\"written\":", if write_disk { "true" } else { "false" }, ",\"kcl\":");
    jesc(out, kcl[..]);
    out.push('}');
    return 200;
}

// POST /api/vms/iac/init & `kact vm init` — Bootstrap Git-safe .kact/vms.kcl, starter provision script, and .kact/vms.lock.
fn vm_init_json(base_dir: const u8[:], force: bool, out: u8[>..]&) -> i32 {
    out.clear();
    let eff_dir = if base_dir.len > 0 { base_dir } else { "." };
    let kact_dir = str(eff_dir, "/.kact");
    let prov_dir = str(eff_dir, "/.kact/provision");
    let kcl_path = str(eff_dir, "/.kact/vms.kcl");
    let script_path = str(eff_dir, "/.kact/provision/tools.sh");

    if file_exists(kcl_path[..]) && !force {
        out.append("{\"ok\":false,\"error\":\".kact/vms.kcl already exists (pass --force to overwrite)\",\"specFile\":");
        jesc(out, kcl_path[..]);
        out.push('}');
        return 409;
    }

    ensure_dir_p(kact_dir[..]);
    ensure_dir_p(prov_dir[..]);

    if !file_exists(script_path[..]) || force {
        let starter_sh = str(
            "#!/usr/bin/env sh\n",
            "set -eu\n",
            "echo \"[kact-provision] installing base build tools\"\n",
            "export DEBIAN_FRONTEND=noninteractive\n",
            "apt-get update -qq && apt-get install -y -qq build-essential curl git pkg-config zstd p7zip-full >/dev/null\n"
        );
        if !write_file(script_path[..], starter_sh[..]) {
            out.append("{\"ok\":false,\"error\":\"failed writing .kact/provision/tools.sh\"}");
            return 500;
        }
    }

    let starter_kcl = str(
        "// Git-managed build VMs (zero host paths, zero secrets — safe to commit)\n",
        "vm \"linux-arm64-builder\" {\n",
        "  os = \"linux\"\n",
        "  arch = \"arm64\"\n",
        "  accel = \"hvf\"\n",
        "  vcpus = 4\n",
        "  ram_mb = 4096\n",
        "  disk_gb = 32\n",
        "  mode = \"persistent\"\n",
        "  idle_timeout_sec = 900\n",
        "  ssh_user = \"kact\"\n",
        "  apt_mirror = \"https://mirrors.tuna.tsinghua.edu.cn/ubuntu-ports\"\n",
        "  labels = [\"self-hosted\", \"linux\", \"arm64\", \"hvf\"]\n\n",
        "  base_image {\n",
        "    kind = \"cloudimg\"\n",
        "    url = \"https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-arm64.img\"\n",
        "    mirrors = [\n",
        "      \"https://mirrors.tuna.tsinghua.edu.cn/ubuntu-cloud-images/noble/current/noble-server-cloudimg-arm64.img\"\n",
        "    ]\n",
        "    sha256 = \"\"\n",
        "  }\n\n",
        "  mount \"cargo-xwin-cache\" {\n",
        "    target = \"/mnt/kact-cache\"\n",
        "    size_gb = 32\n",
        "  }\n\n",
        "  provision \"tools\" {\n",
        "    layer = \"tools\"\n",
        "    script = \".kact/provision/tools.sh\"\n",
        "  }\n",
        "}\n"
    );
    if !write_file(kcl_path[..], starter_kcl[..]) {
        out.append("{\"ok\":false,\"error\":\"failed writing .kact/vms.kcl\"}");
        return 500;
    }

    var specs: vm_spec_ctx::VmSpec[>..] = [];
    var hyg = vm_spec_ctx::HygieneReport { .. };
    if !vm_spec_store::load_specs(eff_dir, specs, hyg) || !hyg.clean {
        out.append("{\"ok\":false,\"error\":\"generated .kact/vms.kcl failed validation\"}");
        return 500;
    }
    let _ = vm_spec_store::write_lock_file(eff_dir, specs[..]);

    out.append("{\"ok\":true,\"specFile\":"); jesc(out, kcl_path[..]);
    out.append(",\"lockFile\":"); jesc(out, str(eff_dir, "/.kact/vms.lock")[..]);
    out.append(",\"provisionScript\":"); jesc(out, script_path[..]);
    format(out, ",\"vms\":", specs.len, ",\"hygieneClean\":true}");
    return 200;
}

// POST /api/vms/iac/up & `kact vm up` — Converge declared VM(s) to Git-managed 3-layer CoW state.
fn vm_up_json(base_dir: const u8[:], db: const kboot_orm::Db&, vm_name: const u8[:],
              vm_root_override: const u8[:], dry_run: bool, out: u8[>..]&) -> i32 {
    out.clear();
    var specs: vm_spec_ctx::VmSpec[>..] = [];
    var hyg = vm_spec_ctx::HygieneReport { .. };
    if !vm_spec_store::load_specs(base_dir, specs, hyg) || specs.len == 0 {
        out.append("{\"ok\":false,\"error\":\"missing or empty .kact/vms.kcl\"}");
        return 404;
    }
    if !hyg.clean {
        out.append("{\"ok\":false,\"error\":"); jesc(out, hyg.first_violation[..]); out.push('}');
        return 400;
    }
    var vm_root: u8[>..] = [];
    resolve_vm_root(base_dir, vm_root_override, vm_root);

    var converged: i32 = 0;
    out.append("{\"ok\":true,\"vmRoot\":"); jesc(out, vm_root[..]);
    out.append(",\"dryRun\":"); out.append(if dry_run { "true" } else { "false" });
    out.append(",\"results\":[");

    for i in specs.len {
        let sp = specs[i];
        if vm_name.len > 0 && sp.name[..] != vm_name { continue; }
        var l0: u8[>..] = []; var l1: u8[>..] = []; var l2: u8[>..] = []; var cache_p: u8[>..] = []; var merr: u8[>..] = [];
        if !materialize_three_layer_cow(vm_root[..], sp, dry_run, false, false, l0, l1, l2, cache_p, merr) {
            out.clear();
            out.append("{\"ok\":false,\"error\":");
            jesc(out, if merr.len > 0 { merr[..] } else { "qemu-img failed materializing 3-layer CoW chain" });
            out.push('}');
            return 500;
        }
        let vm_dir = str(vm_root[..], "/vms/", sp.name[..]);
        var ssh_priv: u8[>..] = []; var ssh_pub: u8[>..] = [];
        let key_ok = ensure_vm_ssh_keypair(vm_dir[..], sp.name[..], ssh_priv, ssh_pub);
        var seed_iso: u8[>..] = [];
        let seed_ok = generate_seed_iso(base_dir, vm_dir[..], sp, ssh_pub[..], seed_iso);
        var uefi_c: u8[>..] = []; var uefi_v: u8[>..] = [];
        if sp.uefi { resolve_uefi_firmware(sp.arch[..], vm_dir[..], uefi_c, uefi_v); }

        var rec = build_store::QemuVmRecord { .. };
        let existed = build_store::find_vm(db, sp.name[..], rec);
        if !existed {
            rec.name = sp.name;
            rec.ssh_port = alloc_free_ssh_port(db, i as! i32);
            rec.state = "stopped";
        }
        rec.os = sp.os;
        rec.arch = sp.arch;
        rec.accel = sp.accel;
        rec.machine = if sp.arch[..] == "arm64" { if sp.os[..] == "windows" { "virt,highmem=on" } else { "virt" } } else { "q35" };
        rec.cpu = if sp.accel[..] == "hvf" { "host" } else { "max" };
        rec.vcpus = sp.vcpus;
        rec.ram_mb = sp.ram_mb;
        rec.tpm_enabled = sp.tpm;
        rec.vm_dir = kboot_ddd::clip(vm_dir[..], 255);
        rec.disk_path = kboot_ddd::clip(l2[..], 255);
        rec.template_path = kboot_ddd::clip(l1[..], 255);
        if key_ok { rec.ssh_key = kboot_ddd::clip(ssh_priv[..], 255); }
        if uefi_c.len > 0 { rec.uefi_code = kboot_ddd::clip(uefi_c[..], 255); }
        if uefi_v.len > 0 { rec.uefi_vars = kboot_ddd::clip(uefi_v[..], 255); }
        rec.qmp_sock = kboot_ddd::clip(str(vm_dir[..], "/qmp.sock")[..], 255);
        rec.labels = sp.labels;
        rec.role = sp.role;
        rec.idle_timeout_sec = sp.idle_timeout_sec;
        rec.spec_hash = sp.spec_hash;
        rec.os_layer_hash = sp.os_layer_hash;
        rec.tools_layer_hash = sp.tools_layer_hash;
        rec.cache_disk_path = kboot_ddd::clip(cache_p[..], 255);
        rec.vm_mode = sp.mode;
        let _ = build_store::upsert_vm(db, rec);

        if converged > 0 { out.push(','); }
        converged += 1;
        out.append("{\"name\":"); jesc(out, sp.name[..]);
        out.append(",\"layer0\":"); jesc(out, l0[..]);
        out.append(",\"layer1\":"); jesc(out, l1[..]);
        out.append(",\"layer2\":"); jesc(out, l2[..]);
        out.append(",\"cacheDisk\":"); jesc(out, cache_p[..]);
        out.append(",\"seedIso\":"); jesc(out, if seed_ok { seed_iso[..] } else { "" });
        out.append(",\"sshKey\":"); jesc(out, if key_ok { ssh_priv[..] } else { "" });
        out.append(",\"sshUser\":"); jesc(out, if sp.ssh_user.len > 0 { sp.ssh_user[..] } else { "kact" });
        format(out, ",\"sshPort\":", rec.ssh_port);
        out.append(",\"specHash\":"); jesc(out, sp.spec_hash[..]);
        out.push('}');
    }
    if converged == 0 {
        out.clear();
        out.append("{\"ok\":false,\"error\":\"VM not found in .kact/vms.kcl\"}");
        return 404;
    }
    let _ = vm_spec_store::write_lock_file(base_dir, specs[..]);
    format(out, "],\"converged\":", converged, "}");
    return 200;
}

// POST /api/vms/iac/provision & `kact vm provision` — Fast Layer 1 CoW re-bake (preserves Layer 0 + cache disk).
fn vm_provision_json(base_dir: const u8[:], db: const kboot_orm::Db&, vm_name: const u8[:],
                     vm_root_override: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var specs: vm_spec_ctx::VmSpec[>..] = [];
    var hyg = vm_spec_ctx::HygieneReport { .. };
    if !vm_spec_store::load_specs(base_dir, specs, hyg) {
        out.append("{\"ok\":false,\"error\":\"missing .kact/vms.kcl\"}");
        return 404;
    }
    var sp = vm_spec_ctx::VmSpec { .. };
    if !find_spec_by_name(specs[..], vm_name, sp) {
        out.append("{\"ok\":false,\"error\":\"VM not declared in .kact/vms.kcl\"}");
        return 404;
    }
    var rec = build_store::QemuVmRecord { .. };
    let existed = build_store::find_vm(db, vm_name, rec);
    if existed {
        qemu_manager::refresh_vm_liveness(db, rec);
        if !vm_spec_ctx::can_reset_overlay(rec.active_leases, rec.state[..]) {
            out.append("{\"ok\":false,\"error\":\"cannot re-bake Layer 1 while VM is running or leased\"}");
            return 409;
        }
    }
    var vm_root: u8[>..] = [];
    resolve_vm_root(base_dir, vm_root_override, vm_root);
    var l0: u8[>..] = []; var l1: u8[>..] = []; var l2: u8[>..] = []; var cache_p: u8[>..] = []; var merr: u8[>..] = [];
    if !materialize_three_layer_cow(vm_root[..], sp, false, true, true, l0, l1, l2, cache_p, merr) {
        out.append("{\"ok\":false,\"error\":");
        jesc(out, if merr.len > 0 { merr[..] } else { "failed re-baking Layer 1 template" });
        out.push('}');
        return 500;
    }
    if existed {
        rec.disk_path = kboot_ddd::clip(l2[..], 255);
        rec.template_path = kboot_ddd::clip(l1[..], 255);
        rec.spec_hash = sp.spec_hash;
        rec.os_layer_hash = sp.os_layer_hash;
        rec.tools_layer_hash = sp.tools_layer_hash;
        rec.cache_disk_path = kboot_ddd::clip(cache_p[..], 255);
        let _ = build_store::upsert_vm(db, rec);
    }
    let _ = vm_spec_store::write_lock_file(base_dir, specs[..]);
    out.append("{\"ok\":true,\"name\":"); jesc(out, sp.name[..]);
    out.append(",\"layer0Preserved\":true,\"cachePreserved\":true,\"layer1\":"); jesc(out, l1[..]);
    out.append(",\"layer2\":"); jesc(out, l2[..]);
    out.append(",\"specHash\":"); jesc(out, sp.spec_hash[..]);
    out.push('}');
    return 200;
}

// POST /api/vms/iac/reset & `kact vm reset` — <100ms discard Layer 2 overlay back to sealed Layer 1 template.
// Strictly preserves Layer 0, Layer 1, and detached cache volume; refuses if active_leases > 0 or running.
fn vm_reset_json(base_dir: const u8[:], db: const kboot_orm::Db&, vm_name: const u8[:],
                 vm_root_override: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var rec = build_store::QemuVmRecord { .. };
    if !build_store::find_vm(db, vm_name, rec) {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    qemu_manager::refresh_vm_liveness(db, rec);
    if !vm_spec_ctx::can_reset_overlay(rec.active_leases, rec.state[..]) {
        out.append("{\"ok\":false,\"error\":\"refused: cannot reset VM overlay while running or leased\"}");
        return 409;
    }
    if rec.template_path.len == 0 || !file_exists(rec.template_path[..]) {
        out.append("{\"ok\":false,\"error\":\"VM has no sealed Layer 1 template; run kact vm up first\"}");
        return 400;
    }
    let t0 = kboot_ddd::now_ms();
    if rec.disk_path.len > 0 && file_exists(rec.disk_path[..]) {
        let _ = delete_file(rec.disk_path[..]);
    }
    if !qemu_manager::create_cow_overlay(rec.template_path[..], rec.disk_path[..]) {
        out.append("{\"ok\":false,\"error\":\"qemu-img failed recreating Layer 2 CoW overlay\"}");
        return 500;
    }
    let elapsed_ms = kboot_ddd::now_ms() - t0;
    out.append("{\"ok\":true,\"name\":"); jesc(out, rec.name[..]);
    out.append(",\"backingTemplate\":"); jesc(out, rec.template_path[..]);
    out.append(",\"overlay\":"); jesc(out, rec.disk_path[..]);
    out.append(",\"cachePreserved\":true,\"cacheDisk\":"); jesc(out, rec.cache_disk_path[..]);
    format(out, ",\"elapsedMs\":", elapsed_ms, "}");
    return 200;
}

// POST /api/vms/iac/box-export & `kact vm box-export` — Exports Linux-only `.kbox.tar.zst` (blocks Windows/licensed!).
fn vm_box_export_json(base_dir: const u8[:], db: const kboot_orm::Db&, vm_name: const u8[:],
                      vm_root_override: const u8[:], out_file: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    var specs: vm_spec_ctx::VmSpec[>..] = [];
    var hyg = vm_spec_ctx::HygieneReport { .. };
    let _ = vm_spec_store::load_specs(base_dir, specs, hyg);
    var sp = vm_spec_ctx::VmSpec { .. };
    let has_sp = find_spec_by_name(specs[..], vm_name, sp);

    var rec = build_store::QemuVmRecord { .. };
    let has_rec = build_store::find_vm(db, vm_name, rec);
    if !has_sp && !has_rec {
        out.append("{\"ok\":false,\"error\":\"VM not found\"}");
        return 404;
    }
    if !has_sp {
        sp.name = rec.name;
        sp.os = rec.os;
        sp.arch = rec.arch;
        sp.accel = rec.accel;
        sp.base_kind = if rec.os[..] == "windows" { "local-licensed-iso" } else { "cloudimg" };
        sp.spec_hash = rec.spec_hash;
    }

    // Compliance Red Line: Hard block licensed/Windows images (HTTP 403)
    if !vm_spec_ctx::can_export_box(sp) {
        out.append("{\"ok\":false,\"error\":\"compliance blocked: exporting Windows or local-licensed-iso images is forbidden\"}");
        return 403;
    }
    if !has_rec || rec.template_path.len == 0 || !file_exists(rec.template_path[..]) {
        out.append("{\"ok\":false,\"error\":\"no sealed Layer 1 template found; run kact vm up first\"}");
        return 400;
    }

    var vm_root: u8[>..] = [];
    resolve_vm_root(base_dir, vm_root_override, vm_root);
    let stage = str(vm_root[..], "/.box-export-", sp.name[..]);
    ensure_dir_p(stage[..]);

    var meta: u8[>..] = [];
    meta.append("{\"format\":\"kact-kbox-v1\",\"name\":"); jesc(meta, sp.name[..]);
    meta.append(",\"os\":"); jesc(meta, sp.os[..]);
    meta.append(",\"arch\":"); jesc(meta, sp.arch[..]);
    meta.append(",\"accel\":"); jesc(meta, sp.accel[..]);
    meta.append(",\"specHash\":"); jesc(meta, sp.spec_hash[..]);
    meta.append(",\"osLayerHash\":"); jesc(meta, sp.os_layer_hash[..]);
    meta.append(",\"toolsLayerHash\":"); jesc(meta, sp.tools_layer_hash[..]);
    meta.push('}');
    let _ = write_file(str(stage[..], "/metadata.json")[..], meta[..]);

    // Flatten Layer 0 + Layer 1 into standalone portable template.qcow2 inside staging dir
    var qimg: u8[>..] = [];
    if !env_manager::find_bin("qemu-img", qimg) {
        out.append("{\"ok\":false,\"error\":\"qemu-img not installed\"}");
        return 500;
    }
    let flat_qcow = str(stage[..], "/template.qcow2");
    if file_exists(flat_qcow[..]) { let _ = delete_file(flat_qcow[..]); }
    var cargs: u8[>..] = [];
    k3s_admin::push_arg(cargs, "convert");
    k3s_admin::push_arg(cargs, "-O");
    k3s_admin::push_arg(cargs, "qcow2");
    k3s_admin::push_arg(cargs, rec.template_path[..]);
    k3s_admin::push_arg(cargs, flat_qcow[..]);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(qimg[..], cargs[..], "", so, se, 60000) != 0 {
        out.append("{\"ok\":false,\"error\":\"qemu-img convert failed\"}");
        return 500;
    }

    var qraw: u8[>..] = [];
    let _ = read_file(flat_qcow[..], qraw);
    let sha = kact_crypto::sha256_hex(qraw[..]);
    let _ = write_file(str(stage[..], "/SHA256SUMS")[..], str(sha[..], "  template.qcow2\n")[..]);

    var target_box: u8[>..] = [];
    if out_file.len > 0 { target_box.append(out_file); }
    else { format(target_box, vm_root[..], "/", sp.name[..], "-", hash8(sp.spec_hash[..]), ".kbox.tar.zst"); }

    var zstd_p: u8[>..] = [];
    let has_zstd = env_manager::find_bin("zstd", zstd_p);
    var targs: u8[>..] = [];
    if has_zstd {
        k3s_admin::push_arg(targs, "--zstd");
    } else {
        k3s_admin::push_arg(targs, "-z");
    }
    k3s_admin::push_arg(targs, "-cf");
    k3s_admin::push_arg(targs, target_box[..]);
    k3s_admin::push_arg(targs, "-C");
    k3s_admin::push_arg(targs, stage[..]);
    k3s_admin::push_arg(targs, "metadata.json");
    k3s_admin::push_arg(targs, "SHA256SUMS");
    k3s_admin::push_arg(targs, "template.qcow2");
    so.clear(); se.clear();
    if k3s_admin::run_bin("/usr/bin/tar", targs[..], "", so, se, 60000) != 0 {
        out.append("{\"ok\":false,\"error\":\"tar archive creation failed\"}");
        return 500;
    }

    out.append("{\"ok\":true,\"name\":"); jesc(out, sp.name[..]);
    out.append(",\"boxPath\":"); jesc(out, target_box[..]);
    out.append(",\"templateSha256\":"); jesc(out, sha[..]);
    out.push('}');
    return 200;
}

// `kact vm box-import` — Verifies SHA256SUMS and installs `.kbox.tar.zst` into local template store.
fn vm_box_import_json(box_file: const u8[:], vm_root: const u8[:], db: const kboot_orm::Db&, out: u8[>..]&) -> i32 {
    out.clear();
    if box_file.len == 0 || !file_exists(box_file) {
        out.append("{\"ok\":false,\"error\":\"box archive file not found\"}");
        return 404;
    }
    let stage = str(vm_root, "/.box-import-stage");
    ensure_dir_p(stage[..]);
    var zstd_p: u8[>..] = [];
    let has_zstd = env_manager::find_bin("zstd", zstd_p);
    var targs: u8[>..] = [];
    if has_zstd && ends_with(box_file, ".zst") { k3s_admin::push_arg(targs, "--zstd"); }
    k3s_admin::push_arg(targs, "-xf");
    k3s_admin::push_arg(targs, box_file);
    k3s_admin::push_arg(targs, "-C");
    k3s_admin::push_arg(targs, stage[..]);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin("/usr/bin/tar", targs[..], "", so, se, 60000) != 0 {
        out.append("{\"ok\":false,\"error\":\"failed extracting kbox archive\"}");
        return 400;
    }
    var mraw: u8[>..] = []; var sraw: u8[>..] = []; var qraw: u8[>..] = [];
    if !read_file(str(stage[..], "/metadata.json")[..], mraw) ||
       !read_file(str(stage[..], "/SHA256SUMS")[..], sraw) ||
       !read_file(str(stage[..], "/template.qcow2")[..], qraw) {
        out.append("{\"ok\":false,\"error\":\"incomplete kbox archive (missing metadata/SHA256SUMS/template)\"}");
        return 400;
    }
    let actual_sha = kact_crypto::sha256_hex(qraw[..]);
    if find(sraw[..], actual_sha[..]) < 0 {
        out.append("{\"ok\":false,\"error\":\"SHA-256 verification failed on imported template.qcow2\"}");
        return 400;
    }
    var nodes: json::Node[>..] = []; var jbuf: u8[>..] = [];
    let root, jerr = json::parse(mraw[..], nodes, jbuf);
    if jerr.len > 0 || !root {
        out.append("{\"ok\":false,\"error\":\"invalid metadata.json in kbox\"}");
        return 400;
    }
    let vname, _ = json::as_string(json::member(root, "name"));
    let os_s, _ = json::as_string(json::member(root, "os"));
    let arch_s, _ = json::as_string(json::member(root, "arch"));
    let accel_s, _ = json::as_string(json::member(root, "accel"));
    let sh, _ = json::as_string(json::member(root, "specHash"));
    let h0, _ = json::as_string(json::member(root, "osLayerHash"));
    let h1, _ = json::as_string(json::member(root, "toolsLayerHash"));

    let tpl_dir = str(vm_root, "/templates");
    let vm_dir = str(vm_root, "/vms/", vname);
    ensure_dir_p(tpl_dir[..]);
    ensure_dir_p(vm_dir[..]);
    let dst_tpl = str(tpl_dir[..], "/tpl-", vname, "-", hash8(h1), ".qcow2");
    if file_exists(dst_tpl[..]) { chmod_mode("0644", dst_tpl[..]); let _ = delete_file(dst_tpl[..]); }
    let _ = write_file(dst_tpl[..], qraw[..]);
    chmod_mode("0444", dst_tpl[..]);

    let ov = str(vm_dir[..], "/overlay.qcow2");
    if file_exists(ov[..]) { let _ = delete_file(ov[..]); }
    let _ = qemu_manager::create_cow_overlay(dst_tpl[..], ov[..]);

    var rec = build_store::QemuVmRecord {
        name: kboot_ddd::clip(vname, 63),
        os: kboot_ddd::clip(if os_s.len > 0 { os_s } else { "linux" }, 15),
        arch: kboot_ddd::clip(if arch_s.len > 0 { arch_s } else { "arm64" }, 15),
        accel: kboot_ddd::clip(if accel_s.len > 0 { accel_s } else { "hvf" }, 15),
        disk_path: kboot_ddd::clip(ov[..], 255),
        ssh_port: alloc_free_ssh_port(db, 10),
        qmp_sock: kboot_ddd::clip(str(vm_dir[..], "/qmp.sock")[..], 255),
        vm_dir: kboot_ddd::clip(vm_dir[..], 255),
        state: "stopped",
        template_path: kboot_ddd::clip(dst_tpl[..], 255),
        spec_hash: kboot_ddd::clip(sh, 64),
        os_layer_hash: kboot_ddd::clip(h0, 64),
        tools_layer_hash: kboot_ddd::clip(h1, 64),
        ..
    };
    let _ = build_store::upsert_vm(db, rec);

    out.append("{\"ok\":true,\"name\":"); jesc(out, vname);
    out.append(",\"template\":"); jesc(out, dst_tpl[..]);
    out.append(",\"overlay\":"); jesc(out, ov[..]);
    out.append(",\"sha256\":"); jesc(out, actual_sha[..]);
    out.push('}');
    return 200;
}

// Inspect backing file chain of a qcow2 via `qemu-img info --backing-chain` and collect all referenced paths.
fn collect_backing_chain_refs(qimg_bin: const u8[:], path: const u8[:], refs: u8[..255][>..]&) {
    if path.len == 0 { return; }
    refs.push(kboot_ddd::clip(path, 255));
    if qimg_bin.len == 0 || !file_exists(path) { return; }
    var args: u8[>..] = [];
    k3s_admin::push_arg(args, "info");
    k3s_admin::push_arg(args, "--backing-chain");
    k3s_admin::push_arg(args, path);
    var so: u8[>..] = []; var se: u8[>..] = [];
    if k3s_admin::run_bin(qimg_bin, args[..], "", so, se, 10000) != 0 { return; }
    var pos: i64 = 0;
    while pos < so.len {
        var end = pos;
        while end < so.len && so[end] != '\n' { end += 1; }
        let ln = trim(so[pos..end]);
        pos = end + 1;
        if starts_with(ln, "backing file:") {
            var rest = trim(ln[13..]);
            let lp = find(rest, " (actual path:");
            if lp > 0 { rest = trim(rest[..lp]); }
            if rest.len > 0 { refs.push(kboot_ddd::clip(rest, 255)); }
        } else if starts_with(ln, "image:") {
            let rest = trim(ln[6..]);
            if rest.len > 0 { refs.push(kboot_ddd::clip(rest, 255)); }
        }
    }
}

fn is_path_referenced(refs: const u8[..255][:], full_p: const u8[:], base_name: const u8[:]) -> bool {
    for i in refs.len {
        if refs[i][..] == full_p || ends_with(refs[i][..], str("/", base_name)[..]) {
            return true;
        }
    }
    return false;
}

// `kact vm gc [--vm-root ...] [--dry-run]` — reclaim unreferenced orphan Layer 0/1 templates in `$VM_ROOT/templates/`.
fn vm_gc_json(base_dir: const u8[:], db: const kboot_orm::Db&, vm_root_override: const u8[:],
              dry_run: bool, out: u8[>..]&) -> i32 {
    out.clear();
    var vm_root: u8[>..] = [];
    resolve_vm_root(base_dir, vm_root_override, vm_root);
    let tpl_dir = str(vm_root[..], "/templates");
    if stat_kind(tpl_dir[..], true) != 2 {
        out.append("{\"ok\":true,\"vmRoot\":"); jesc(out, vm_root[..]);
        out.append(",\"dryRun\":"); out.append(if dry_run { "true" } else { "false" });
        out.append(",\"removed\":[],\"kept\":0,\"reclaimedBytes\":0}");
        return 200;
    }

    var qimg: u8[>..] = [];
    let _ = env_manager::find_bin("qemu-img", qimg);
    var vms: build_store::QemuVmRecord[>..] = [];
    build_store::list_vms(db, vms);
    var refs: u8[..255][>..] = [];
    for i in vms.len {
        collect_backing_chain_refs(qimg[..], vms[i].disk_path[..], refs);
        collect_backing_chain_refs(qimg[..], vms[i].template_path[..], refs);
        if vms[i].os_layer_hash.len >= 8 {
            let l0_expect = str(tpl_dir[..], "/os-", vms[i].name[..], "-", hash8(vms[i].os_layer_hash[..]), ".qcow2");
            refs.push(kboot_ddd::clip(l0_expect[..], 255));
        }
        if vms[i].tools_layer_hash.len >= 8 {
            let l1_expect = str(tpl_dir[..], "/tpl-", vms[i].name[..], "-", hash8(vms[i].tools_layer_hash[..]), ".qcow2");
            refs.push(kboot_ddd::clip(l1_expect[..], 255));
        }
    }

    var listing: u8[>..] = [];
    if !list_dir(tpl_dir[..], listing) {
        out.append("{\"ok\":false,\"error\":\"failed reading templates directory\"}");
        return 500;
    }

    var kept: i32 = 0;
    var removed_n: i32 = 0;
    var reclaimed: i64 = 0;
    out.append("{\"ok\":true,\"vmRoot\":"); jesc(out, vm_root[..]);
    out.append(",\"dryRun\":"); out.append(if dry_run { "true" } else { "false" });
    out.append(",\"removed\":[");

    var pos: i64 = 0;
    while pos < listing.len {
        var end = pos;
        while end < listing.len && listing[end] != '\n' { end += 1; }
        let fname = trim(listing[pos..end]);
        pos = end + 1;
        if fname.len == 0 || !ends_with(fname, ".qcow2") { continue; }
        if !starts_with(fname, "os-") && !starts_with(fname, "tpl-") { continue; }
        let full_p = str(tpl_dir[..], "/", fname);
        if is_path_referenced(refs[..], full_p[..], fname) {
            kept += 1;
            continue;
        }
        let fsz = stat_size(full_p[..], true);
        if !dry_run {
            chmod_mode("0644", full_p[..]);
            if !delete_file(full_p[..]) { continue; }
        }
        if removed_n > 0 { out.push(','); }
        removed_n += 1;
        if fsz > 0 { reclaimed += fsz; }
        out.append("{\"file\":"); jesc(out, full_p[..]);
        format(out, ",\"bytes\":", if fsz > 0 { fsz } else { 0 }, "}");
    }
    format(out, "],\"removedCount\":", removed_n, ",\"kept\":", kept, ",\"reclaimedBytes\":", reclaimed, "}");
    return 200;
}

fn expand_tilde_path(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    if raw.len >= 2 && raw[0] == '~' && raw[1] == '/' {
        var home: u8[>..] = [];
        if env("HOME", home) && home.len > 0 {
            format(out, home[..], raw[1..]);
            return;
        }
    }
    out.append(raw);
}

fn is_safe_wine_cli_cmd(s: const u8[:]) -> bool {
    if s.len == 0 { return true; }
    if s.len > 255 { return false; }
    for i in s.len {
        let c = s[i];
        if c < 0x20 || c == 0x7f || c == ';' || c == '|' || c == '&' || c == '`' ||
           c == '$' || c == '<' || c == '>' || c == '(' || c == ')' || c == '\'' || c == '"' {
            return false;
        }
    }
    return true;
}

// `kact vm init-windows <name> --iso <win11.iso>` — Compliance-preserving Windows 11 VM wizard.
// Validates user-supplied licensed ISO, probes swtpm/EDK2, fetches official virtio-win.iso,
// generates autounattend.xml (OpenSSH + VirtIO + WebView2 Runtime bootstrap) + seed.iso, and registers VM.
fn vm_init_windows_json(base_dir: const u8[:], db: const kboot_orm::Db&, vm_name: const u8[:],
                        iso_path_raw: const u8[:], vm_root_override: const u8[:],
                        dry_run: bool, out: u8[>..]&) -> i32 {
    out.clear();
    let eff_name = if vm_name.len > 0 { vm_name } else { "win11-x64" };
    if !qemu_manager::is_safe_vm_name(eff_name) {
        out.append("{\"ok\":false,\"error\":\"invalid VM name\"}");
        return 400;
    }
    if iso_path_raw.len == 0 {
        out.append("{\"ok\":false,\"error\":\"compliance gate: --iso <path-to-licensed-win11.iso> is required (kact never downloads Microsoft Windows ISOs)\",\"hint\":\"Download official Windows 11 ISO from Microsoft and run: kact vm init-windows win11-x64 --iso ~/Downloads/Win11_24H2_x64.iso\"}");
        return 400;
    }
    var iso_exp: u8[>..] = [];
    expand_tilde_path(iso_path_raw, iso_exp);
    var iso_abs: u8[>..] = [];
    let iso_path = if realpath(iso_exp[..], iso_abs) && iso_abs.len > 0 { iso_abs[..] } else { iso_exp[..] };
    let iso_exists = file_exists(iso_path);
    if !iso_exists && !dry_run {
        out.append("{\"ok\":false,\"error\":\"specified Windows ISO file not found\",\"iso\":");
        jesc(out, iso_path);
        out.push('}');
        return 404;
    }

    var swbin: u8[>..] = [];
    let has_swtpm = env_manager::find_bin("swtpm", swbin);
    var qbin: u8[>..] = [];
    let has_qemu = env_manager::find_bin("qemu-system-x86_64", qbin);
    var qimg: u8[>..] = [];
    let has_qimg = env_manager::find_bin("qemu-img", qimg);

    var vm_root: u8[>..] = [];
    resolve_vm_root(base_dir, vm_root_override, vm_root);
    let vm_dir = str(vm_root[..], "/vms/", eff_name);
    let img_dir = str(vm_root[..], "/images");
    var uefi_c: u8[>..] = []; var uefi_v: u8[>..] = [];
    if !dry_run {
        ensure_dir_p(vm_dir[..]);
        ensure_dir_p(img_dir[..]);
    }
    resolve_uefi_firmware("x64", vm_dir[..], uefi_c, uefi_v);

    var virtio_url: u8[>..] = [];
    if !env("KACT_VIRTIO_WIN_URL", virtio_url) || virtio_url.len == 0 {
        virtio_url.append("https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso");
    }
    let virtio_cached = str(img_dir[..], "/virtio-win.iso");
    var virtio_ready = file_exists(virtio_cached[..]) && stat_size(virtio_cached[..], true) > 0;
    var virtio_err: u8[>..] = [];
    if !dry_run && !virtio_ready {
        var curl_p: u8[>..] = [];
        if env_manager::find_bin("curl", curl_p) {
            let vp = str(virtio_cached[..], ".part");
            var cargs: u8[>..] = [];
            k3s_admin::push_arg(cargs, "-fSL");
            k3s_admin::push_arg(cargs, "--retry"); k3s_admin::push_arg(cargs, "2");
            k3s_admin::push_arg(cargs, "--connect-timeout"); k3s_admin::push_arg(cargs, "20");
            k3s_admin::push_arg(cargs, "-o"); k3s_admin::push_arg(cargs, vp[..]);
            k3s_admin::push_arg(cargs, virtio_url[..]);
            var so: u8[>..] = []; var se: u8[>..] = [];
            if k3s_admin::run_bin(curl_p[..], cargs[..], "", so, se, 600000) == 0 && file_exists(vp[..]) {
                var ma: u8[>..] = [];
                k3s_admin::push_arg(ma, "-f"); k3s_admin::push_arg(ma, vp[..]); k3s_admin::push_arg(ma, virtio_cached[..]);
                let _ = k3s_admin::run_bin("/bin/mv", ma[..], "", so, se, 10000);
                virtio_ready = file_exists(virtio_cached[..]);
            } else {
                let _ = delete_file(vp[..]);
                virtio_err.append(trim(se[..]));
            }
        } else {
            virtio_err.append("curl not found for virtio-win.iso download");
        }
    }

    var ssh_priv: u8[>..] = []; var ssh_pub: u8[>..] = [];
    var seed_iso: u8[>..] = [];
    let unattend_file = str(vm_dir[..], "/autounattend.xml");
    let disk_p = str(vm_dir[..], "/disk.qcow2");
    var registered = false;

    if !dry_run {
        let _ = ensure_vm_ssh_keypair(vm_dir[..], eff_name, ssh_priv, ssh_pub);
        // Generate autounattend.xml with OpenSSH Server, VirtIO drivers, and WebView2 Runtime bootstrapper.
        var xml: u8[>..] = [];
        format(xml,
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n",
            "<unattend xmlns=\"urn:schemas-microsoft-com:unattend\">\n",
            "  <settings pass=\"windowsPE\">\n",
            "    <component name=\"Microsoft-Windows-Setup\" processorArchitecture=\"amd64\" publicKeyToken=\"31bf3856ad364e35\" language=\"neutral\" versionScope=\"nonSxS\">\n",
            "      <UserData><AcceptEula>true</AcceptEula></UserData>\n",
            "    </component>\n",
            "  </settings>\n",
            "  <settings pass=\"oobeSystem\">\n",
            "    <component name=\"Microsoft-Windows-Shell-Setup\" processorArchitecture=\"amd64\" publicKeyToken=\"31bf3856ad364e35\" language=\"neutral\" versionScope=\"nonSxS\">\n",
            "      <ComputerName>", eff_name, "</ComputerName>\n",
            "      <OOBE><HideEULAPage>true</HideEULAPage><SkipMachineOOBE>true</SkipMachineOOBE><SkipUserOOBE>true</SkipUserOOBE></OOBE>\n",
            "      <FirstLogonCommands>\n",
            "        <SynchronousCommand wcm:action=\"add\" xmlns:wcm=\"http://schemas.microsoft.com/WMIConfig/2002/State\">\n",
            "          <Order>1</Order><Description>Enable OpenSSH Server</Description>\n",
            "          <CommandLine>powershell -NoProfile -Command \"Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0; Start-Service sshd; Set-Service -Name sshd -StartupType Automatic\"</CommandLine>\n",
            "        </SynchronousCommand>\n",
            "        <SynchronousCommand wcm:action=\"add\" xmlns:wcm=\"http://schemas.microsoft.com/WMIConfig/2002/State\">\n",
            "          <Order>2</Order><Description>Install WebView2 Evergreen Runtime</Description>\n",
            "          <CommandLine>powershell -NoProfile -Command \"$f=\\\"$env:TEMP\\MicrosoftEdgeWebview2Setup.exe\\\"; Invoke-WebRequest -Uri https://go.microsoft.com/fwlink/p/?LinkId=2124703 -OutFile $f; Start-Process $f -ArgumentList '/silent /install' -Wait\"</CommandLine>\n",
            "        </SynchronousCommand>\n");
        if ssh_pub.len > 0 {
            format(xml,
                "        <SynchronousCommand wcm:action=\"add\" xmlns:wcm=\"http://schemas.microsoft.com/WMIConfig/2002/State\">\n",
                "          <Order>3</Order><Description>Authorize kact SSH key</Description>\n",
                "          <CommandLine>powershell -NoProfile -Command \"New-Item -Force -ItemType Directory C:\\ProgramData\\ssh; Set-Content -Path C:\\ProgramData\\ssh\\administrators_authorized_keys -Value '", ssh_pub[..], "'\"</CommandLine>\n",
                "        </SynchronousCommand>\n");
        }
        xml.append("      </FirstLogonCommands>\n    </component>\n  </settings>\n</unattend>\n");
        let _ = write_file(unattend_file[..], xml[..]);

        // Stage seed.iso with autounattend.xml
        let stage = str(vm_dir[..], "/.seed-stage");
        ensure_dir_p(stage[..]);
        let _ = write_file(str(stage[..], "/autounattend.xml")[..], xml[..]);
        var dummy_sp = vm_spec_ctx::VmSpec { name: kboot_ddd::clip(eff_name, 63), os: "windows", .. };
        let _ = generate_seed_iso(base_dir, vm_dir[..], dummy_sp, ssh_pub[..], seed_iso);

        // Symlink local licensed ISO and virtio-win.iso into vm_dir so `kact vm start` attaches them automatically
        let dst_iso = str(vm_dir[..], "/install.iso");
        var lna: u8[>..] = []; var so: u8[>..] = []; var se: u8[>..] = [];
        k3s_admin::push_arg(lna, "-sf"); k3s_admin::push_arg(lna, iso_path); k3s_admin::push_arg(lna, dst_iso[..]);
        let _ = k3s_admin::run_bin("/bin/ln", lna[..], "", so, se, 3000);
        if virtio_ready {
            let dst_vio = str(vm_dir[..], "/virtio-win.iso");
            lna.clear();
            k3s_admin::push_arg(lna, "-sf"); k3s_admin::push_arg(lna, virtio_cached[..]); k3s_admin::push_arg(lna, dst_vio[..]);
            let _ = k3s_admin::run_bin("/bin/ln", lna[..], "", so, se, 3000);
        }
        if !file_exists(disk_p[..]) && has_qimg {
            let _ = qemu_img_create_base(disk_p[..], 48);
        }
        var rec = build_store::QemuVmRecord { .. };
        let existed = build_store::find_vm(db, eff_name, rec);
        if !existed {
            rec.name = kboot_ddd::clip(eff_name, 63);
            rec.ssh_port = alloc_free_ssh_port(db, 12);
            rec.state = "stopped";
        }
        rec.os = "windows";
        rec.os_ver = "Windows 11 Pro (local-licensed-iso)";
        rec.arch = "x64";
        rec.accel = "tcg";
        rec.machine = "q35";
        rec.cpu = "max";
        rec.vcpus = 4;
        rec.ram_mb = 4096;
        rec.disk_path = kboot_ddd::clip(disk_p[..], 255);
        rec.uefi_code = kboot_ddd::clip(uefi_c[..], 255);
        rec.uefi_vars = kboot_ddd::clip(uefi_v[..], 255);
        rec.tpm_enabled = true;
        rec.ssh_key = kboot_ddd::clip(ssh_priv[..], 255);
        rec.qmp_sock = kboot_ddd::clip(str(vm_dir[..], "/qmp.sock")[..], 255);
        rec.vm_dir = kboot_ddd::clip(vm_dir[..], 255);
        rec.labels = "self-hosted,windows,x64,qemu,tcg,inno";
        rec.role = "Windows 11 x64 Acceptance & Packaging VM";
        rec.idle_timeout_sec = 600;
        rec.vm_mode = "ephemeral";
        registered = !kboot_ddd::is_err(build_store::upsert_vm(db, rec));
    }

    out.append("{\"ok\":true,\"name\":"); jesc(out, eff_name);
    out.append(",\"compliance\":\"local-licensed-iso\",\"dryRun\":"); out.append(if dry_run { "true" } else { "false" });
    out.append(",\"isoPath\":"); jesc(out, iso_path);
    format(out, ",\"isoFound\":", if iso_exists { "true" } else { "false" },
           ",\"prereqs\":{\"swtpm\":", if has_swtpm { "true" } else { "false" },
           ",\"qemuX86_64\":", if has_qemu { "true" } else { "false" },
           ",\"qemuImg\":", if has_qimg { "true" } else { "false" },
           ",\"edk2Firmware\":", if uefi_c.len > 0 { "true" } else { "false" },
           ",\"virtioWinIso\":", if virtio_ready { "true" } else { "false" }, "}");
    out.append(",\"virtioWinPath\":"); jesc(out, virtio_cached[..]);
    if virtio_err.len > 0 { out.append(",\"virtioWarning\":"); jesc(out, virtio_err[..]); }
    out.append(",\"autounattend\":"); jesc(out, unattend_file[..]);
    out.append(",\"seedIso\":"); jesc(out, seed_iso[..]);
    out.append(",\"sshKey\":"); jesc(out, ssh_priv[..]);
    format(out, ",\"registered\":", if registered { "true" } else { "false" });
    out.append(",\"installHints\":[");
    var nh: i32 = 0;
    if !has_swtpm { out.append("\"brew install swtpm\""); nh += 1; }
    if !has_qemu || !has_qimg { if nh > 0 { out.push(','); } out.append("\"brew install qemu\""); nh += 1; }
    out.append("],\"nextStep\":");
    jesc(out, str("kact vm start ", eff_name, " --ram 4096")[..]);
    out.push('}');
    return 200;
}

fn find_icase_local(hay: const u8[:], needle: const u8[:]) -> i64 {
    if needle.len == 0 { return 0; }
    if hay.len < needle.len { return -1; }
    let lim = hay.len - needle.len + 1;
    for i in lim {
        var ok = true;
        for j in needle.len {
            let ca = if hay[i + j] >= 'A' && hay[i + j] <= 'Z' { hay[i + j] + 32 } else { hay[i + j] };
            let cb = if needle[j] >= 'A' && needle[j] <= 'Z' { needle[j] + 32 } else { needle[j] };
            if ca != cb { ok = false; break; }
        }
        if ok { return i; }
    }
    return -1;
}

// `kact vm verify-win-pe <artifact> [--vm <linux-x64-vm>] [--cli-cmd <cmd>]`
// Tier-1 Cross-Platform PE Pre-Check:
//   1. NSIS/ZIP extraction via 7z/7zz + SHA-256 manifest
//   2. COFF import table audit via llvm-readobj (zero vcruntime140.dll check)
//   3. Optional Wine CLI/ACP smoke check (host or inside specified Linux x64 VM)
fn vm_verify_win_pe_json(db: const kboot_orm::Db&, artifact_path_raw: const u8[:],
                         linux_vm_name: const u8[:], cli_cmd: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    if !is_safe_wine_cli_cmd(cli_cmd) {
        out.append("{\"ok\":false,\"error\":\"unsafe characters in --cli-cmd (shell metacharacters rejected)\"}");
        return 400;
    }
    var art_exp: u8[>..] = [];
    expand_tilde_path(artifact_path_raw, art_exp);
    let artifact_path = art_exp[..];
    if artifact_path.len == 0 || !file_exists(artifact_path) {
        out.append("{\"ok\":false,\"error\":\"artifact file not found\",\"path\":");
        jesc(out, artifact_path);
        out.push('}');
        return 404;
    }

    var art_sha: u8[>..] = [];
    let _ = sha256_file_stream(artifact_path, art_sha);
    let art_size = stat_size(artifact_path, true);

    // If --vm <linux-x64-vm> is specified, upload artifact and run 7z + llvm-readobj + wine inside that Linux VM.
    if linux_vm_name.len > 0 {
        var v = build_store::QemuVmRecord { .. };
        if !build_store::find_vm(db, linux_vm_name, v) {
            out.append("{\"ok\":false,\"error\":\"specified Linux x64 VM not found\"}");
            return 404;
        }
        qemu_manager::refresh_vm_liveness(db, v);
        if v.state[..] != "ready" && v.state[..] != "busy" {
            out.append("{\"ok\":false,\"error\":\"specified Linux x64 VM is not running; start it first\"}");
            return 409;
        }
        var bn: u8[>..] = [];
        url_basename(artifact_path, bn);
        let rem_art = str("/tmp/kact-pe-", bn[..]);
        let cp_rc = qemu_manager::vm_cp_exec(db, artifact_path, str(linux_vm_name, ":", rem_art[..])[..], "");
        if cp_rc != 0 {
            out.append("{\"ok\":false,\"error\":\"failed copying artifact into Linux VM\"}");
            return 500;
        }
        var ssh_bin: u8[>..] = [];
        if !env_manager::find_bin("ssh", ssh_bin) {
            out.append("{\"ok\":false,\"error\":\"ssh binary not found\"}");
            return 500;
        }
        var rscript: u8[>..] = [];
        format(rscript,
            "set -e; D=/tmp/kact-pe-stage-$$; mkdir -p \"$D\"; ",
            "7z x -y -o\"$D\" '", rem_art[..], "' >/dev/null 2>&1 || cp '", rem_art[..], "' \"$D/\"; ",
            "BAD=0; CNT=0; for f in $(find \"$D\" -type f \\( -iname '*.exe' -o -iname '*.dll' \\)); do ",
            "CNT=$((CNT+1)); if command -v llvm-readobj >/dev/null 2>&1; then ",
            "if llvm-readobj --coff-imports \"$f\" 2>/dev/null | grep -iq 'vcruntime140'; then BAD=1; echo \"BAD_CRT:$f\"; fi; ",
            "fi; done; echo \"PE_COUNT=$CNT BAD_CRT=$BAD\"; ");
        if cli_cmd.len > 0 {
            format(rscript, "if command -v wine >/dev/null 2>&1; then (cd \"$D\" && wine ", cli_cmd, "); echo \"WINE_RC=$?\"; else echo \"WINE_RC=-1\"; fi; ");
        }
        format(rscript, "rm -rf \"$D\" '", rem_art[..], "'");

        var user_b: u8[>..] = [];
        qemu_manager::default_vm_ssh_user(v, "", user_b);
        var tgt: u8[>..] = [];
        if user_b.len > 0 { format(tgt, user_b[..], "@127.0.0.1"); } else { tgt.append("127.0.0.1"); }
        var port_s: u8[>..] = []; format(port_s, v.ssh_port);
        var sargs: u8[>..] = [];
        k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "BatchMode=yes");
        k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "StrictHostKeyChecking=no");
        k3s_admin::push_arg(sargs, "-o"); k3s_admin::push_arg(sargs, "UserKnownHostsFile=/dev/null");
        k3s_admin::push_arg(sargs, "-p"); k3s_admin::push_arg(sargs, port_s[..]);
        if v.ssh_key.len > 0 && file_exists(v.ssh_key[..]) {
            k3s_admin::push_arg(sargs, "-i"); k3s_admin::push_arg(sargs, v.ssh_key[..]);
        }
        k3s_admin::push_arg(sargs, tgt[..]);
        k3s_admin::push_arg(sargs, rscript[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        let rc = k3s_admin::run_bin(ssh_bin[..], sargs[..], "", so, se, 120000);
        let zero_crt = find(so[..], "BAD_CRT=0") >= 0;
        format(out, "{\"ok\":", if rc == 0 && zero_crt { "true" } else { "false" },
               ",\"tier\":\"tier1-cross-precheck\",\"disclaimer\":\"Tier-1 cross-platform PE pre-check inside Linux VM (distinct from native Windows GUI acceptance)\",\"executorVm\":");
        jesc(out, linux_vm_name);
        out.append(",\"artifact\":"); jesc(out, artifact_path);
        out.append(",\"sha256\":"); jesc(out, art_sha[..]);
        format(out, ",\"sizeBytes\":", art_size, ",\"zeroVcruntime140\":", if zero_crt { "true" } else { "false" },
               ",\"exitCode\":", rc, ",\"output\":");
        jesc(out, trim(if so.len > 0 { so[..] } else { se[..] }));
        out.push('}');
        return if rc == 0 && zero_crt { 200 } else { 422 };
    }

    // Local host Tier-1 PE pre-check using 7z/7zz + llvm-readobj + optional wine
    let stage = str("/tmp/kact-winpe-", kboot_ddd::now_ms());
    ensure_dir_p(stage[..]);
    var seven_p: u8[>..] = [];
    let has_7z = env_manager::find_bin("7z", seven_p) || env_manager::find_bin("7zz", seven_p);
    var extracted = false;
    if has_7z {
        var xa: u8[>..] = [];
        k3s_admin::push_arg(xa, "x");
        k3s_admin::push_arg(xa, "-y");
        k3s_admin::push_arg(xa, str("-o", stage[..])[..]);
        k3s_admin::push_arg(xa, artifact_path);
        var so: u8[>..] = []; var se: u8[>..] = [];
        if k3s_admin::run_bin(seven_p[..], xa[..], "", so, se, 60000) == 0 {
            extracted = true;
        }
    }

    // Collect candidate PE files (.exe/.dll) inside stage (or the artifact itself if direct PE)
    var pe_files: u8[..255][>..] = [];
    if extracted {
        var stack: u8[..255][>..] = [];
        stack.push(kboot_ddd::clip(stage[..], 255));
        while stack.len > 0 && pe_files.len < 64 {
            let cur_d = stack[stack.len - 1];
            stack.pop();
            var listing: u8[>..] = [];
            if !list_dir(cur_d[..], listing) { continue; }
            var pos: i64 = 0;
            while pos < listing.len {
                var end = pos;
                while end < listing.len && listing[end] != '\n' { end += 1; }
                let nm = trim(listing[pos..end]);
                pos = end + 1;
                if nm.len == 0 { continue; }
                let fp = str(cur_d[..], "/", nm);
                let k = stat_kind(fp[..], false);
                if k == 2 {
                    stack.push(kboot_ddd::clip(fp[..], 255));
                } else if k == 1 && nm.len > 4 && (find_icase_local(nm, ".exe") == nm.len - 4 || find_icase_local(nm, ".dll") == nm.len - 4) {
                    pe_files.push(kboot_ddd::clip(fp[..], 255));
                }
            }
        }
    }
    if pe_files.len == 0 {
        pe_files.push(kboot_ddd::clip(artifact_path, 255));
    }

    var ro_p: u8[>..] = [];
    let has_ro = env_manager::find_bin("llvm-readobj", ro_p);
    var zero_vcrt = true;
    var pe_json: u8[>..] = [];
    pe_json.push('[');
    for i in pe_files.len {
        var psha: u8[>..] = [];
        let _ = sha256_file_stream(pe_files[i][..], psha);
        let psz = stat_size(pe_files[i][..], true);
        var has_vcrt = false;
        var ro_ok = false;
        if has_ro {
            var ra: u8[>..] = [];
            k3s_admin::push_arg(ra, "--coff-imports");
            k3s_admin::push_arg(ra, pe_files[i][..]);
            var so: u8[>..] = []; var se: u8[>..] = [];
            if k3s_admin::run_bin(ro_p[..], ra[..], "", so, se, 15000) == 0 {
                ro_ok = true;
                if find_icase_local(so[..], "vcruntime140") >= 0 {
                    has_vcrt = true;
                    zero_vcrt = false;
                }
            }
        }
        if i > 0 { pe_json.push(','); }
        pe_json.append("{\"path\":"); jesc(pe_json, pe_files[i][..]);
        format(pe_json, ",\"bytes\":", psz, ",\"sha256\":"); jesc(pe_json, psha[..]);
        format(pe_json, ",\"coffInspected\":", if ro_ok { "true" } else { "false" },
               ",\"importsVcruntime140\":", if has_vcrt { "true" } else { "false" }, "}");
    }
    pe_json.push(']');

    // Optional Wine CLI/ACP smoke
    var wine_p: u8[>..] = [];
    let has_wine = env_manager::find_bin("wine", wine_p);
    var wine_ran = false;
    var wine_rc: i32 = 0;
    var wine_out: u8[>..] = [];
    if cli_cmd.len > 0 && has_wine {
        wine_ran = true;
        var wa: u8[>..] = [];
        k3s_admin::push_arg(wa, "-c");
        k3s_admin::push_arg(wa, str("cd '", stage[..], "' && '", wine_p[..], "' ", cli_cmd)[..]);
        var so: u8[>..] = []; var se: u8[>..] = [];
        wine_rc = k3s_admin::run_bin("/bin/sh", wa[..], "", so, se, 60000);
        wine_out.append(trim(if so.len > 0 { so[..] } else { se[..] }));
    }

    // Clean up temporary staging dir
    var rma: u8[>..] = []; var so_c: u8[>..] = []; var se_c: u8[>..] = [];
    k3s_admin::push_arg(rma, "-rf"); k3s_admin::push_arg(rma, stage[..]);
    let _ = k3s_admin::run_bin("/bin/rm", rma[..], "", so_c, se_c, 5000);

    let overall_ok = zero_vcrt && (!wine_ran || wine_rc == 0);
    format(out, "{\"ok\":", if overall_ok { "true" } else { "false" },
           ",\"tier\":\"tier1-cross-precheck\",\"disclaimer\":\"Tier-1 cross-platform PE pre-check (NSIS extract + COFF import audit + optional Wine CLI smoke; distinct from native Windows GUI acceptance)\",\"artifact\":");
    jesc(out, artifact_path);
    out.append(",\"sha256\":"); jesc(out, art_sha[..]);
    format(out, ",\"sizeBytes\":", art_size,
           ",\"tools\":{\"sevenZip\":", if has_7z { "true" } else { "false" },
           ",\"llvmReadobj\":", if has_ro { "true" } else { "false" },
           ",\"wine\":", if has_wine { "true" } else { "false" },
           "},\"nsisExtracted\":", if extracted { "true" } else { "false" },
           ",\"zeroVcruntime140\":", if zero_vcrt { "true" } else { "false" },
           ",\"peFiles\":", pe_json[..],
           ",\"wineCheck\":{\"ran\":", if wine_ran { "true" } else { "false" },
           ",\"exitCode\":", wine_rc, ",\"output\":");
    jesc(out, wine_out[..]);
    out.append("}}");
    return if overall_ok { 200 } else { 422 };
}
