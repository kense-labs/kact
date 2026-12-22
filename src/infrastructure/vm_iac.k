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

// Materialize the 3-Layer Content-Addressed CoW Backing Chain + Detached Cache Volume.
// Invariant: L0 and L1 are chmod 444 (immutable backing files); L2 is writable CoW overlay;
// detached cache volume is NEVER wiped once created.
fn materialize_three_layer_cow(vm_root: const u8[:], spec: const vm_spec_ctx::VmSpec&,
                               force_l1: bool, force_l2: bool,
                               l0_out: u8[>..]&, l1_out: u8[>..]&, l2_out: u8[>..]&, cache_out: u8[>..]&) -> bool {
    l0_out.clear(); l1_out.clear(); l2_out.clear(); cache_out.clear();
    let tpl_dir = str(vm_root, "/templates");
    let vm_dir = str(vm_root, "/vms/", spec.name[..]);
    let cache_dir = str(vm_root, "/caches");
    ensure_dir_p(tpl_dir[..]);
    ensure_dir_p(vm_dir[..]);
    ensure_dir_p(cache_dir[..]);

    format(l0_out, tpl_dir[..], "/os-", spec.name[..], "-", hash8(spec.os_layer_hash[..]), ".qcow2");
    format(l1_out, tpl_dir[..], "/tpl-", spec.name[..], "-", hash8(spec.tools_layer_hash[..]), ".qcow2");
    format(l2_out, vm_dir[..], "/overlay.qcow2");

    // Layer 0: OS Base (read-only)
    if !file_exists(l0_out[..]) {
        if !qemu_img_create_base(l0_out[..], spec.disk_gb) { return false; }
        chmod_mode("0444", l0_out[..]);
    }

    // Layer 1: Toolchain Template (CoW backed by Layer 0, read-only once sealed)
    if force_l1 && file_exists(l1_out[..]) {
        chmod_mode("0644", l1_out[..]);
        let _ = delete_file(l1_out[..]);
    }
    if !file_exists(l1_out[..]) {
        if !qemu_manager::create_cow_overlay(l0_out[..], l1_out[..]) { return false; }
        chmod_mode("0444", l1_out[..]);
    }

    // Layer 2: Writable Instance Overlay (CoW backed by Layer 1, <100ms resettable)
    if force_l2 && file_exists(l2_out[..]) {
        let _ = delete_file(l2_out[..]);
    }
    if !file_exists(l2_out[..]) {
        if !qemu_manager::create_cow_overlay(l1_out[..], l2_out[..]) { return false; }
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
fn generate_seed_iso(base_dir: const u8[:], vm_dir: const u8[:], spec: const vm_spec_ctx::VmSpec&, iso_out: u8[>..]&) -> bool {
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

        var ud: u8[>..] = [];
        format(ud, "#cloud-config\nhostname: ", spec.name[..], "\nssh_pwauth: false\npackage_update: true\n",
               "runcmd:\n  - [ sh, -c, \"echo kact-spec=", hash8(spec.spec_hash[..]), " > /var/lib/kact-spec-hash\" ]\n");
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
        var l0: u8[>..] = []; var l1: u8[>..] = []; var l2: u8[>..] = []; var cache_p: u8[>..] = [];
        if !materialize_three_layer_cow(vm_root[..], sp, false, false, l0, l1, l2, cache_p) {
            out.clear();
            out.append("{\"ok\":false,\"error\":\"qemu-img failed materializing 3-layer CoW chain\"}");
            return 500;
        }
        let vm_dir = str(vm_root[..], "/vms/", sp.name[..]);
        var seed_iso: u8[>..] = [];
        let seed_ok = generate_seed_iso(base_dir, vm_dir[..], sp, seed_iso);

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
        rec.machine = if sp.arch[..] == "arm64" { "virt" } else { "q35" };
        rec.cpu = if sp.accel[..] == "hvf" { "host" } else { "max" };
        rec.vcpus = sp.vcpus;
        rec.ram_mb = sp.ram_mb;
        rec.tpm_enabled = sp.tpm;
        rec.vm_dir = kboot_ddd::clip(vm_dir[..], 255);
        rec.disk_path = kboot_ddd::clip(l2[..], 255);
        rec.template_path = kboot_ddd::clip(l1[..], 255);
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
    var l0: u8[>..] = []; var l1: u8[>..] = []; var l2: u8[>..] = []; var cache_p: u8[>..] = [];
    if !materialize_three_layer_cow(vm_root[..], sp, true, true, l0, l1, l2, cache_p) {
        out.append("{\"ok\":false,\"error\":\"failed re-baking Layer 1 template\"}");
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
