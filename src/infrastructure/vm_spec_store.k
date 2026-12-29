// Infrastructure Layer: Git-Managed `.kact/vms.kcl` & `.kact/vms.lock` Loader,
// Content-Addressed SHA-256 Fingerprinter, Git Hygiene Scanner, and Reverse Spec Generator.

namespace vm_spec_store;

import std;
import os;
import kboot_ddd;
import src.crypto;
import src.domain.kcl_ctx;
import src.domain.vm_spec_ctx;
import .build_store;

fn child_str(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:]) -> const u8[:] {
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid >= 0 && doc.nodes[cid].kind == kcl_ctx::KCL_STR {
        return kcl_ctx::node_str(doc, cid);
    }
    return "";
}

fn child_i64(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:], fallback: i64) -> i64 {
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid >= 0 && doc.nodes[cid].kind == kcl_ctx::KCL_INT {
        return doc.nodes[cid].int_val;
    }
    return fallback;
}

fn child_bool(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:], fallback: bool) -> bool {
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid >= 0 && doc.nodes[cid].kind == kcl_ctx::KCL_BOOL {
        return doc.nodes[cid].bool_val;
    }
    return fallback;
}

fn join_str_list(doc: const kcl_ctx::KclDoc&, parent: i64, key: const u8[:], out: u8[>..]&) -> i32 {
    out.clear();
    let cid = kcl_ctx::find_child(doc, parent, key);
    if cid < 0 || doc.nodes[cid].kind != kcl_ctx::KCL_LIST { return 0; }
    var cnt: i32 = 0;
    var cur = doc.nodes[cid].first_child;
    while cur >= 0 {
        if doc.nodes[cur].kind == kcl_ctx::KCL_STR {
            if cnt > 0 { out.push(','); }
            out.append(kcl_ctx::node_str(doc, cur));
            cnt += 1;
        }
        cur = doc.nodes[cur].next_sibling;
    }
    return cnt;
}

fn is_safe_rel_path(rel: const u8[:]) -> bool {
    if rel.len == 0 || rel[0] == '/' || find(rel, "..") >= 0 || find(rel, "\\") >= 0 { return false; }
    return true;
}

// Compute deterministic Layer 0 (os_layer_hash) and Layer 1 (tools_layer_hash == spec_hash)
// using SHA-256 over declarative fields AND actual contents of referenced `.kact/provision/*` scripts.
fn compute_spec_hashes(base_dir: const u8[:], spec: vm_spec_ctx::VmSpec&,
                       steps: const vm_spec_ctx::VmProvisionStep[:], verify_csv: const u8[:],
                       hygiene: vm_spec_ctx::HygieneReport&) {
    var l0_buf: u8[>..] = [];
    format(l0_buf, "kact-vm-l0-v1\nname=", spec.name[..], "\nos=", spec.os[..], "\narch=", spec.arch[..],
           "\naccel=", spec.accel[..], "\ndisk_gb=", spec.disk_gb,
           "\nuefi=", if spec.uefi { "1" } else { "0" },
           "\ntpm=", if spec.tpm { "1" } else { "0" },
           "\nbase_kind=", spec.base_kind[..], "\nbase_url=", spec.base_url[..],
           "\nbase_sha256=", spec.base_sha256[..], "\nunattend=", spec.unattend_path[..], "\n");

    if spec.unattend_path.len > 0 && is_safe_rel_path(spec.unattend_path[..]) {
        let up = str(base_dir, "/", spec.unattend_path[..]);
        var ucontent: u8[>..] = [];
        if file_exists(up[..]) && read_file(up[..], ucontent) {
            vm_spec_ctx::validate_git_hygiene(ucontent[..], hygiene);
            l0_buf.append("unattend_sha=");
            l0_buf.append(kact_crypto::sha256_hex(ucontent[..])[..]);
            l0_buf.push('\n');
        }
    }

    var l1_steps: u8[>..] = [];
    for i in steps.len {
        var s_hash: u8[>..] = [];
        if steps[i].script.len > 0 && is_safe_rel_path(steps[i].script[..]) {
            let sp = str(base_dir, "/", steps[i].script[..]);
            var sc: u8[>..] = [];
            if file_exists(sp[..]) && read_file(sp[..], sc) {
                vm_spec_ctx::validate_git_hygiene(sc[..], hygiene);
                s_hash.append(kact_crypto::sha256_hex(sc[..])[..]);
            } else {
                s_hash.append("missing");
            }
        }
        if steps[i].layer[..] == "os" {
            format(l0_buf, "step:", steps[i].name[..], "|", steps[i].script[..], "|", steps[i].env_csv[..], "|", s_hash[..], "\n");
        } else {
            format(l1_steps, "step:", steps[i].name[..], "|", steps[i].script[..], "|", steps[i].env_csv[..], "|", s_hash[..], "\n");
        }
    }

    let h0 = kact_crypto::sha256_hex(l0_buf[..]);
    spec.os_layer_hash = kboot_ddd::clip(h0[..], 64);

    // Layer 1 content fingerprint intentionally excludes runtime-only fields
    // (vcpus, ram_mb, idle_timeout_sec, mode, labels) so tweaking VM resources never orphans templates.
    var l1_buf: u8[>..] = [];
    format(l1_buf, "kact-vm-l1-v2\nl0=", spec.os_layer_hash[..],
           "\ncache_volume=", spec.cache_volume[..], "\ncache_mount=", spec.cache_mount[..],
           "\nverify=", verify_csv, "\n");
    l1_buf.append(l1_steps[..]);
    let h1 = kact_crypto::sha256_hex(l1_buf[..]);
    spec.tools_layer_hash = kboot_ddd::clip(h1[..], 64);
    spec.spec_hash = kboot_ddd::clip(h1[..], 64);
}

// Parse `.kact/vms.kcl` in `base_dir` into deterministic `VmSpec` list + Git hygiene report.
fn load_specs(base_dir: const u8[:], specs_out: vm_spec_ctx::VmSpec[>..]&,
              hygiene_out: vm_spec_ctx::HygieneReport&) -> bool {
    specs_out.clear();
    hygiene_out = vm_spec_ctx::HygieneReport { .. };
    let path = str(base_dir, "/.kact/vms.kcl");
    if !file_exists(path[..]) { return false; }
    var raw: u8[>..] = [];
    if !read_file(path[..], raw) { return false; }
    vm_spec_ctx::validate_git_hygiene(raw[..], hygiene_out);

    var doc = kcl_ctx::KclDoc { .. };
    let perr = kcl_ctx::parse(raw[..], doc);
    if kboot_ddd::is_err(perr) || doc.root < 0 { return false; }

    var cur = doc.nodes[doc.root].first_child;
    while cur >= 0 {
        if doc.nodes[cur].kind == kcl_ctx::KCL_BLOCK && kcl_ctx::node_key(doc, cur) == "vm" {
            let vname = kcl_ctx::node_label(doc, cur);
            if vname.len > 0 {
                var sp = vm_spec_ctx::VmSpec {
                    name: kboot_ddd::clip(vname, 63),
                    ..
                };
                let os_s = child_str(doc, cur, "os");
                if os_s.len > 0 { sp.os = kboot_ddd::clip(os_s, 15); }
                let ar_s = child_str(doc, cur, "arch");
                if ar_s.len > 0 { sp.arch = kboot_ddd::clip(ar_s, 15); }
                let be_s = child_str(doc, cur, "backend");
                if be_s.len > 0 { sp.backend = kboot_ddd::clip(be_s, 15); }
                let df_s = child_str(doc, cur, "disk_format");
                if df_s.len > 0 { sp.disk_format = kboot_ddd::clip(df_s, 15); }
                let xc_s = child_str(doc, cur, "x64_compat");
                if xc_s.len > 0 { sp.x64_compat = kboot_ddd::clip(xc_s, 15); }
                sp.snapshot_boot = child_bool(doc, cur, "snapshot_boot", true);
                let ac_s = child_str(doc, cur, "accel");
                if ac_s.len > 0 { sp.accel = kboot_ddd::clip(ac_s, 15); }
                sp.vcpus = child_i64(doc, cur, "vcpus", 4) as! i32;
                sp.ram_mb = child_i64(doc, cur, "ram_mb", 6144) as! i32;
                sp.disk_gb = child_i64(doc, cur, "disk_gb", 40) as! i32;
                sp.uefi = child_bool(doc, cur, "uefi", true);
                sp.tpm = child_bool(doc, cur, "tpm", sp.os[..] == "windows");
                let md_s = child_str(doc, cur, "mode");
                if md_s.len > 0 { sp.mode = kboot_ddd::clip(md_s, 15); }
                sp.idle_timeout_sec = child_i64(doc, cur, "idle_timeout_sec", 600) as! i32;
                let rl_s = child_str(doc, cur, "role");
                if rl_s.len > 0 { sp.role = kboot_ddd::clip(rl_s, 127); }
                let su_s = child_str(doc, cur, "ssh_user");
                if su_s.len > 0 { sp.ssh_user = kboot_ddd::clip(su_s, 31); }
                let am_s = child_str(doc, cur, "apt_mirror");
                if am_s.len > 0 { sp.apt_mirror = kboot_ddd::clip(am_s, 127); }

                var lb_csv: u8[>..] = [];
                if join_str_list(doc, cur, "labels", lb_csv) > 0 {
                    sp.labels = kboot_ddd::clip(lb_csv[..], 255);
                } else {
                    let lb_s = child_str(doc, cur, "labels");
                    if lb_s.len > 0 { sp.labels = kboot_ddd::clip(lb_s, 255); }
                }

                var verify_csv: u8[>..] = [];
                sp.verify_count = join_str_list(doc, cur, "verify", verify_csv);

                var steps: vm_spec_ctx::VmProvisionStep[>..] = [];
                var sub = doc.nodes[cur].first_child;
                while sub >= 0 {
                    if doc.nodes[sub].kind == kcl_ctx::KCL_BLOCK {
                        let sk = kcl_ctx::node_key(doc, sub);
                        let sl = kcl_ctx::node_label(doc, sub);
                        if sk == "base_image" {
                            let bk = child_str(doc, sub, "kind");
                            if bk.len > 0 { sp.base_kind = kboot_ddd::clip(bk, 31); }
                            let bu = child_str(doc, sub, "url");
                            if bu.len > 0 { sp.base_url = kboot_ddd::clip(bu, 255); }
                            var m_csv: u8[>..] = [];
                            if join_str_list(doc, sub, "mirrors", m_csv) > 0 {
                                sp.base_mirrors = kboot_ddd::clip(m_csv[..], 511);
                            } else {
                                let ms = child_str(doc, sub, "mirrors");
                                if ms.len > 0 { sp.base_mirrors = kboot_ddd::clip(ms, 511); }
                            }
                            let bs = child_str(doc, sub, "sha256");
                            if bs.len > 0 { sp.base_sha256 = kboot_ddd::clip(bs, 64); }
                            let bh = child_str(doc, sub, "hint");
                            if bh.len > 0 { sp.base_hint = kboot_ddd::clip(bh, 127); }
                            let ua = child_str(doc, sub, "unattend");
                            if ua.len > 0 { sp.unattend_path = kboot_ddd::clip(ua, 191); }
                        } else if sk == "mount" {
                            if sl.len > 0 { sp.cache_volume = kboot_ddd::clip(sl, 63); }
                            let mt = child_str(doc, sub, "target");
                            if mt.len > 0 { sp.cache_mount = kboot_ddd::clip(mt, 127); }
                            sp.cache_size_gb = child_i64(doc, sub, "size_gb", 40) as! i32;
                        } else if sk == "provision" {
                            var ps = vm_spec_ctx::VmProvisionStep {
                                name: kboot_ddd::clip(if sl.len > 0 { sl } else { "step" }, 63),
                                ..
                            };
                            let ly = child_str(doc, sub, "layer");
                            if ly.len > 0 { ps.layer = kboot_ddd::clip(ly, 15); }
                            let sc = child_str(doc, sub, "script");
                            if sc.len > 0 { ps.script = kboot_ddd::clip(sc, 191); }
                            let ev = child_str(doc, sub, "env");
                            if ev.len > 0 { ps.env_csv = kboot_ddd::clip(ev, 255); }
                            steps.push(ps);
                        }
                    }
                    sub = doc.nodes[sub].next_sibling;
                }
                sp.provision_count = steps.len as! i32;
                compute_spec_hashes(base_dir, sp, steps[..], verify_csv[..], hygiene_out);
                specs_out.push(sp);
            }
        }
        cur = doc.nodes[cur].next_sibling;
    }
    return true;
}

// Parse `.kact/vms.lock` into lock entries.
fn load_locks(base_dir: const u8[:], locks_out: vm_spec_ctx::VmLockEntry[>..]&) -> bool {
    locks_out.clear();
    let path = str(base_dir, "/.kact/vms.lock");
    if !file_exists(path[..]) { return false; }
    var raw: u8[>..] = [];
    if !read_file(path[..], raw) { return false; }

    var doc = kcl_ctx::KclDoc { .. };
    let perr = kcl_ctx::parse(raw[..], doc);
    if kboot_ddd::is_err(perr) || doc.root < 0 { return false; }

    var cur = doc.nodes[doc.root].first_child;
    while cur >= 0 {
        if doc.nodes[cur].kind == kcl_ctx::KCL_BLOCK && kcl_ctx::node_key(doc, cur) == "vm_lock" {
            let vname = kcl_ctx::node_label(doc, cur);
            if vname.len > 0 {
                var lk = vm_spec_ctx::VmLockEntry {
                    name: kboot_ddd::clip(vname, 63),
                    ..
                };
                let sh = child_str(doc, cur, "spec_hash");
                if sh.len > 0 { lk.spec_hash = kboot_ddd::clip(sh, 64); }
                let lh0 = child_str(doc, cur, "os_layer_hash");
                if lh0.len > 0 { lk.os_layer_hash = kboot_ddd::clip(lh0, 64); }
                let lh1 = child_str(doc, cur, "tools_layer_hash");
                if lh1.len > 0 { lk.tools_layer_hash = kboot_ddd::clip(lh1, 64); }
                let bs = child_str(doc, cur, "base_sha256");
                if bs.len > 0 { lk.base_sha256 = kboot_ddd::clip(bs, 64); }
                let vt = child_str(doc, cur, "verified_tools");
                if vt.len > 0 { lk.verified_tools = kboot_ddd::clip(vt, 255); }
                locks_out.push(lk);
            }
        }
        cur = doc.nodes[cur].next_sibling;
    }
    return true;
}

fn find_lock(locks: const vm_spec_ctx::VmLockEntry[:], name: const u8[:], out: vm_spec_ctx::VmLockEntry&) -> bool {
    for i in locks.len {
        if locks[i].name[..] == name { out = locks[i]; return true; }
    }
    return false;
}

// Write deterministic `.kact/vms.lock` (checked into Git for drift detection).
fn write_lock_file(base_dir: const u8[:], specs: const vm_spec_ctx::VmSpec[:]) -> bool {
    let dir = str(base_dir, "/.kact");
    if stat_kind(dir[..], true) != 2 { let _ = make_dir(dir[..]); }
    let path = str(base_dir, "/.kact/vms.lock");
    var buf: u8[>..] = [];
    buf.append("// Auto-generated by `kact vm lock`. Commit to Git to pin VM template fingerprints.\n");
    for i in specs.len {
        let s = specs[i];
        format(buf, "\nvm_lock \"", s.name[..], "\" {\n",
               "  spec_hash = \"", s.spec_hash[..], "\"\n",
               "  os_layer_hash = \"", s.os_layer_hash[..], "\"\n",
               "  tools_layer_hash = \"", s.tools_layer_hash[..], "\"\n",
               "  base_sha256 = \"", s.base_sha256[..], "\"\n",
               "  mode = \"", s.mode[..], "\"\n",
               "  exportable = ", if vm_spec_ctx::can_export_box(s) { "true" } else { "false" }, "\n",
               "}\n");
    }
    return write_file(path[..], buf[..]);
}

// Reverse-generate clean Git-safe `.kact/vms.kcl` from existing registered VMs in build.db.
// Zero host paths, zero SSH keys, zero passwords ever emitted.
fn generate_spec_from_vms(vms: const build_store::QemuVmRecord[:], out: u8[>..]&) {
    out.clear();
    out.append("// Generated by `kact vm export-spec` — Vagrant-style Git-managed Pure-K KVMM VM Blueprint\n");
    out.append("// Commit this file + .kact/vms.lock to Git; keep disk.qcow2, keys, TPM & ISOs out of Git.\n");
    for i in vms.len {
        let v = vms[i];
        let is_win = v.os[..] == "windows";
        let mode = if v.vm_mode.len > 0 { v.vm_mode[..] } else if is_win || v.arch[..] == "x64" { "ephemeral" } else { "persistent" };
        let eff_be = if v.backend.len > 0 { v.backend[..] } else if is_win { "ssh-remote" } else { "kvmm" };
        let eff_fmt = if v.disk_format.len > 0 { v.disk_format[..] } else if is_win { "qcow2" } else { "raw-cow" };
        format(out, "\nvm \"", v.name[..], "\" {\n",
               "  os = \"", v.os[..], "\"\n",
               "  arch = \"", v.arch[..], "\"\n",
               "  backend = \"", eff_be, "\"\n",
               "  disk_format = \"", eff_fmt, "\"\n",
               "  accel = \"", v.accel[..], "\"\n",
               "  vcpus = ", v.vcpus, "\n",
               "  ram_mb = ", v.ram_mb, "\n",
               "  disk_gb = ", if is_win { 48 } else { 40 }, "\n",
               "  uefi = true\n",
               "  tpm = ", if v.tpm_enabled { "true" } else { "false" }, "\n",
               "  mode = \"", mode, "\"\n",
               "  idle_timeout_sec = ", v.idle_timeout_sec, "\n",
               "  role = \"", if v.role.len > 0 { v.role[..] } else { "builder" }, "\"\n",
               "  labels = \"", v.labels[..], "\"\n\n");
        if is_win {
            format(out, "  base_image {\n",
                   "    kind = \"local-licensed-iso\"\n",
                   "    hint = \"Windows 11 24H2 ", v.arch[..], " ISO (user-supplied licensed media)\"\n",
                   "    sha256 = \"0000000000000000000000000000000000000000000000000000000000000000\"\n",
                   "    unattend = \".kact/provision/win11-autounattend.xml.tmpl\"\n",
                   "  }\n\n",
                   "  provision \"virtio-ssh\" {\n",
                   "    layer = \"os\"\n",
                   "    script = \".kact/provision/win-layer0-base.ps1\"\n",
                   "  }\n\n",
                   "  provision \"inno-setup\" {\n",
                   "    layer = \"tools\"\n",
                   "    script = \".kact/provision/win-layer1-inno.ps1\"\n",
                   "  }\n");
        } else {
            format(out, "  base_image {\n",
                   "    kind = \"cloudimg\"\n",
                   "    url = \"https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-", if v.arch[..] == "arm64" { "arm64" } else { "amd64" }, ".img\"\n",
                   "    sha256 = \"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"\n",
                   "  }\n\n");
            if v.arch[..] == "arm64" {
                out.append("  mount \"cargo-xwin-cache\" {\n    target = \"/mnt/kact-cache\"\n    size_gb = 60\n  }\n\n");
            }
            out.append("  provision \"linux-base\" {\n    layer = \"os\"\n    script = \".kact/provision/linux-base.sh\"\n  }\n\n");
            out.append("  provision \"rust-xwin\" {\n    layer = \"tools\"\n    script = \".kact/provision/linux-rust-xwin.sh\"\n  }\n");
        }
        out.append("}\n");
    }
}
