// Infrastructure Layer: Unified Cross-Platform Pure-K Hardware Virtualization Binding.
// Dynamically loads the minimal generated OS HV shim (`libkact_hv.{dylib,so,dll}`) via ffi::dlopen
// so `k build` (kact & KStudio) links cleanly everywhere with zero checked-in C sources.

namespace hv_backend;

import std;
import os;
import ffi;
import src.domain.hypervisor.mem_map;

const HV_EXIT_CANCELED: u64 = 0;
const HV_EXIT_EXCEPTION: u64 = 1;
const HV_EXIT_VTIMER: u64 = 2;

const HV_MEM_READ: u32 = 1;
const HV_MEM_WRITE: u32 = 2;
const HV_MEM_EXEC: u32 = 4;
const HV_MEM_RWX: u32 = 7;

// GPR indices matching k_gpr_map in hv_abi_darwin.k / hv_abi_linux.k / hv_abi_win.k
const REG_X0: u32 = 0;
const REG_X1: u32 = 1;
const REG_X2: u32 = 2;
const REG_X3: u32 = 3;
const REG_PC: u32 = 31;
const REG_FPCR: u32 = 32;
const REG_FPSR: u32 = 33;
const REG_CPSR: u32 = 34;

// Key ARM64 EL1 System Register encodings (HV_SYS_REG_*)
const SYS_SCTLR_EL1: u32 = 0xC080;
const SYS_ACTLR_EL1: u32 = 0xC081;
const SYS_MPIDR_EL1: u32 = 0xC005;
const SYS_CNTV_CTL_EL0: u32 = 0xDF19;

// Typed function-pointer call trampolines (1 BLR instruction per call, zero overhead)
extern ptr fn call_i64_0(fp: u64) -> i64;
extern ptr fn call_u64_0(fp: u64) -> u64;
extern ptr fn call_i32_0(fp: u64) -> i32;
extern ptr fn call_void_0(fp: u64);
extern ptr fn call_i64_u64(fp: u64, a: u64) -> i64;
extern ptr fn call_u64_u64(fp: u64, a: u64) -> u64;
extern ptr fn call_i64_u32(fp: u64, a: u32) -> i64;
extern ptr fn call_u32_u32(fp: u64, a: u32) -> u32;
extern ptr fn call_void_u32(fp: u64, a: u32);
extern ptr fn call_i64_i32(fp: u64, a: i32) -> i64;
extern ptr fn call_void_i32(fp: u64, a: i32);
extern ptr fn call_i64_u32_u32(fp: u64, a: u32, b: u32) -> i64;
extern ptr fn call_i64_u32_i32(fp: u64, a: u32, b: i32) -> i64;
extern ptr fn call_i64_u32_u16(fp: u64, a: u32, b: u16) -> i64;
extern ptr fn call_i64_u32_u64(fp: u64, a: u32, b: u64) -> i64;
extern ptr fn call_i64_u64_u32(fp: u64, a: u64, b: u32) -> i64;
extern ptr fn call_i64_u64_i32(fp: u64, a: u64, b: i32) -> i64;
extern ptr fn call_i64_u64_u64(fp: u64, a: u64, b: u64) -> i64;
extern ptr fn call_u64_u64_u64(fp: u64, a: u64, b: u64) -> u64;
extern ptr fn call_void_u64_u64(fp: u64, a: u64, b: u64);
extern ptr fn call_i64_i32_u64(fp: u64, a: i32, b: u64) -> i64;
extern ptr fn call_void_u64_u64_i32(fp: u64, a: u64, b: u64, c: i32);
extern ptr fn call_u64_u64_u64_u32(fp: u64, a: u64, b: u64, c: u32) -> u64;
extern ptr fn call_i64_u64_u64_u64(fp: u64, a: u64, b: u64, c: u64) -> i64;
extern ptr fn call_i64_u32_u32_u64(fp: u64, a: u32, b: u32, c: u64) -> i64;
extern ptr fn call_void_u32_u32_i32(fp: u64, a: u32, b: u32, c: i32);
extern ptr fn call_i64_i32_u64_u64(fp: u64, a: i32, b: u64, c: u64) -> i64;
extern ptr fn call_i64_i32_u64_u32(fp: u64, a: i32, b: u64, c: u32) -> i64;
extern ptr fn call_i64_i32_u64_i32(fp: u64, a: i32, b: u64, c: i32) -> i64;
extern ptr fn call_i64_u64_u64_u64_u32(fp: u64, a: u64, b: u64, c: u64, d: u32) -> i64;
extern ptr fn call_void_u64_u64_u32_u64(fp: u64, a: u64, b: u64, c: u32, d: u64);
extern ptr fn call_void_u64_u64_u64_u64(fp: u64, a: u64, b: u64, c: u64, d: u64);
extern ptr fn call_i64_i32_u64_u64_i32(fp: u64, a: i32, b: u64, c: u64, d: i32) -> i64;
extern ptr fn call_i64_i32_u64_u64_u64(fp: u64, a: i32, b: u64, c: u64, d: u64) -> i64;
extern ptr fn call_i64_i32_u64_i32_u32(fp: u64, a: i32, b: u64, c: i32, d: u32) -> i64;
extern ptr fn call_i64_i32_u64_i32_u64(fp: u64, a: i32, b: u64, c: i32, d: u64) -> i64;
extern ptr fn call_i64_u64_u64_u64_u32_u32(fp: u64, a: u64, b: u64, c: u64, d: u32, e: u32) -> i64;
extern ptr fn call_i64_i32_u64_u64_u32_u16(fp: u64, a: i32, b: u64, c: u64, d: u32, e: u16) -> i64;

var g_loaded: bool = false;
var g_tried: bool = false;
var g_lib: u64 = 0;

var g_hv_probe_caps: u64 = 0;
var g_hv_vm_create: u64 = 0;
var g_hv_vm_destroy: u64 = 0;
var g_hv_ram_alloc: u64 = 0;
var g_hv_ram_mmap_cow: u64 = 0;
var g_hv_ram_free: u64 = 0;
var g_hv_vm_map: u64 = 0;
var g_hv_vm_unmap: u64 = 0;
var g_hv_gic_create: u64 = 0;
var g_hv_gic_set_spi: u64 = 0;
var g_hv_gic_send_msi: u64 = 0;
var g_hv_gic_save_state: u64 = 0;
var g_hv_gic_restore_state: u64 = 0;
var g_hv_vcpu_create: u64 = 0;
var g_hv_vcpu_destroy: u64 = 0;
var g_hv_vcpu_run: u64 = 0;
var g_hv_vcpu_get_reg: u64 = 0;
var g_hv_vcpu_set_reg: u64 = 0;
var g_hv_vcpu_get_sys_reg: u64 = 0;
var g_hv_vcpu_set_sys_reg: u64 = 0;
var g_hv_vcpu_set_vtimer_mask: u64 = 0;
var g_hv_vcpu_set_tso: u64 = 0;
var g_hv_vcpu_get_tso: u64 = 0;
var g_hv_vcpu_save_regs64: u64 = 0;
var g_hv_vcpu_restore_regs64: u64 = 0;
var g_ram_load: u64 = 0;
var g_ram_store: u64 = 0;
var g_ram_copy_in: u64 = 0;
var g_ram_copy_out: u64 = 0;
var g_ram_dump_file: u64 = 0;
var g_monotonic_ns: u64 = 0;
var g_unix_listen: u64 = 0;
var g_unix_accept_nb: u64 = 0;
var g_fd_read_nb: u64 = 0;
var g_fd_write_all: u64 = 0;
var g_fd_close: u64 = 0;
var g_hv_vcpu_cancel: u64 = 0;
var g_hv_vcpus_exit_all: u64 = 0;
var g_mtx_lock: u64 = 0;
var g_mtx_unlock: u64 = 0;
var g_vcpu_wake_gen_get: u64 = 0;
var g_vcpu_park: u64 = 0;
var g_vcpu_wake: u64 = 0;
var g_install_signals: u64 = 0;
var g_sig_stop_flag: u64 = 0;
var g_random_bytes: u64 = 0;
var g_getpid: u64 = 0;
var g_daemonize: u64 = 0;
var g_blk_open: u64 = 0;
var g_blk_size: u64 = 0;
var g_blk_pread: u64 = 0;
var g_blk_pwrite: u64 = 0;
var g_blk_fsync: u64 = 0;
var g_blk_create_sparse: u64 = 0;
var g_clonefile_cow: u64 = 0;
var g_tcp_connect_nb: u64 = 0;
var g_udp_open_nb: u64 = 0;
var g_udp_sendto: u64 = 0;
var g_udp_recvfrom_nb: u64 = 0;
var g_fs_open_dir: u64 = 0;
var g_fs_stat_fd: u64 = 0;
var g_fs_stat_at: u64 = 0;
var g_fs_open_at: u64 = 0;
var g_fs_mkdir_at: u64 = 0;
var g_fs_unlink_at: u64 = 0;
var g_fs_rename_at: u64 = 0;
var g_fs_truncate_fd: u64 = 0;
var g_fs_list_dir_fd: u64 = 0;

fn try_dlopen_path(path: const u8[:]) -> u64 {
    if path.len == 0 || !file_exists(path) { return 0; }
    return ffi::dlopen(path);
}

fn try_load_lib() -> u64 {
    var ev: u8[>..] = [];
    if env("KACT_HV_SHIM", ev) && ev.len > 0 {
        let h = try_dlopen_path(ev[..]);
        if h != 0 { return h; }
    }
    var hos: u8[>..] = [];
    let _ = host_os(hos);
    let lib_name = if hos[..] == "macos" || hos[..] == "darwin" {
        "libkact_hv.dylib"
    } else if hos[..] == "windows" {
        "kact_hv.dll"
    } else {
        "libkact_hv.so"
    };

    // 1. Sibling of current executable (args()[0])
    let argv = args();
    if argv.len > 0 && argv[0].len > 0 {
        var slash: i64 = -1;
        for i in argv[0].len {
            if argv[0][i] == '/' || argv[0][i] == '\\' { slash = i; }
        }
        if slash > 0 {
            let sib = str(argv[0][..slash], "/", lib_name);
            let h = try_dlopen_path(sib[..]);
            if h != 0 { return h; }
        }
    }

    // 2. Local build/ directory relative to cwd
    var cur: u8[>..] = [];
    cwd(cur);
    if cur.len > 0 {
        let c1 = str(cur[..], "/build/", lib_name);
        let h1 = try_dlopen_path(c1[..]);
        if h1 != 0 { return h1; }
        let c2 = str(cur[..], "/../kact/build/", lib_name);
        let h2 = try_dlopen_path(c2[..]);
        if h2 != 0 { return h2; }
    }

    // 3. User-level cache / install dir
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let h3 = try_dlopen_path(str(home[..], "/.local/lib/", lib_name)[..]);
        if h3 != 0 { return h3; }
        let h4 = try_dlopen_path(str(home[..], "/.kact/lib/", lib_name)[..]);
        if h4 != 0 { return h4; }
    }

    // 4. Fallback workspace build path
    let h5 = try_dlopen_path(str("/Volumes/GXF-Q-8T/kense/kact/build/", lib_name)[..]);
    if h5 != 0 { return h5; }

    return ffi::dlopen(lib_name);
}

fn ensure_loaded() -> bool {
    if g_loaded { return true; }
    if g_tried { return false; }
    g_tried = true;
    let h = try_load_lib();
    if h == 0 { return false; }
    g_lib = h;
    g_hv_probe_caps = ffi::dlsym(h, "kvmm_hv_probe_caps");
    g_hv_vm_create = ffi::dlsym(h, "kvmm_hv_vm_create");
    g_hv_vm_destroy = ffi::dlsym(h, "kvmm_hv_vm_destroy");
    g_hv_ram_alloc = ffi::dlsym(h, "kvmm_hv_ram_alloc");
    g_hv_ram_mmap_cow = ffi::dlsym(h, "kvmm_hv_ram_mmap_cow");
    g_hv_ram_free = ffi::dlsym(h, "kvmm_hv_ram_free");
    g_hv_vm_map = ffi::dlsym(h, "kvmm_hv_vm_map");
    g_hv_vm_unmap = ffi::dlsym(h, "kvmm_hv_vm_unmap");
    g_hv_gic_create = ffi::dlsym(h, "kvmm_hv_gic_create");
    g_hv_gic_set_spi = ffi::dlsym(h, "kvmm_hv_gic_set_spi");
    g_hv_gic_send_msi = ffi::dlsym(h, "kvmm_hv_gic_send_msi");
    g_hv_gic_save_state = ffi::dlsym(h, "kvmm_hv_gic_save_state");
    g_hv_gic_restore_state = ffi::dlsym(h, "kvmm_hv_gic_restore_state");
    g_hv_vcpu_create = ffi::dlsym(h, "kvmm_hv_vcpu_create");
    g_hv_vcpu_destroy = ffi::dlsym(h, "kvmm_hv_vcpu_destroy");
    g_hv_vcpu_run = ffi::dlsym(h, "kvmm_hv_vcpu_run");
    g_hv_vcpu_get_reg = ffi::dlsym(h, "kvmm_hv_vcpu_get_reg");
    g_hv_vcpu_set_reg = ffi::dlsym(h, "kvmm_hv_vcpu_set_reg");
    g_hv_vcpu_get_sys_reg = ffi::dlsym(h, "kvmm_hv_vcpu_get_sys_reg");
    g_hv_vcpu_set_sys_reg = ffi::dlsym(h, "kvmm_hv_vcpu_set_sys_reg");
    g_hv_vcpu_set_vtimer_mask = ffi::dlsym(h, "kvmm_hv_vcpu_set_vtimer_mask");
    g_hv_vcpu_set_tso = ffi::dlsym(h, "kvmm_hv_vcpu_set_tso");
    g_hv_vcpu_get_tso = ffi::dlsym(h, "kvmm_hv_vcpu_get_tso");
    g_hv_vcpu_save_regs64 = ffi::dlsym(h, "kvmm_hv_vcpu_save_regs64");
    g_hv_vcpu_restore_regs64 = ffi::dlsym(h, "kvmm_hv_vcpu_restore_regs64");
    g_ram_load = ffi::dlsym(h, "kvmm_ram_load");
    g_ram_store = ffi::dlsym(h, "kvmm_ram_store");
    g_ram_copy_in = ffi::dlsym(h, "kvmm_ram_copy_in");
    g_ram_copy_out = ffi::dlsym(h, "kvmm_ram_copy_out");
    g_ram_dump_file = ffi::dlsym(h, "kvmm_ram_dump_file");
    g_monotonic_ns = ffi::dlsym(h, "kvmm_monotonic_ns");
    g_unix_listen = ffi::dlsym(h, "kvmm_unix_listen");
    g_unix_accept_nb = ffi::dlsym(h, "kvmm_unix_accept_nb");
    g_fd_read_nb = ffi::dlsym(h, "kvmm_fd_read_nb");
    g_fd_write_all = ffi::dlsym(h, "kvmm_fd_write_all");
    g_fd_close = ffi::dlsym(h, "kvmm_fd_close");
    g_hv_vcpu_cancel = ffi::dlsym(h, "kvmm_hv_vcpu_cancel");
    g_hv_vcpus_exit_all = ffi::dlsym(h, "kvmm_hv_vcpus_exit_all");
    g_mtx_lock = ffi::dlsym(h, "kvmm_mtx_lock");
    g_mtx_unlock = ffi::dlsym(h, "kvmm_mtx_unlock");
    g_vcpu_wake_gen_get = ffi::dlsym(h, "kvmm_vcpu_wake_gen_get");
    g_vcpu_park = ffi::dlsym(h, "kvmm_vcpu_park");
    g_vcpu_wake = ffi::dlsym(h, "kvmm_vcpu_wake");
    g_install_signals = ffi::dlsym(h, "kvmm_install_signals");
    g_sig_stop_flag = ffi::dlsym(h, "kvmm_sig_stop_flag");
    g_random_bytes = ffi::dlsym(h, "kvmm_random_bytes");
    g_getpid = ffi::dlsym(h, "kvmm_getpid");
    g_daemonize = ffi::dlsym(h, "kvmm_daemonize");
    g_blk_open = ffi::dlsym(h, "kvmm_blk_open");
    g_blk_size = ffi::dlsym(h, "kvmm_blk_size");
    g_blk_pread = ffi::dlsym(h, "kvmm_blk_pread");
    g_blk_pwrite = ffi::dlsym(h, "kvmm_blk_pwrite");
    g_blk_fsync = ffi::dlsym(h, "kvmm_blk_fsync");
    g_blk_create_sparse = ffi::dlsym(h, "kvmm_blk_create_sparse");
    g_clonefile_cow = ffi::dlsym(h, "kvmm_clonefile_cow");
    g_tcp_connect_nb = ffi::dlsym(h, "kvmm_tcp_connect_nb");
    g_udp_open_nb = ffi::dlsym(h, "kvmm_udp_open_nb");
    g_udp_sendto = ffi::dlsym(h, "kvmm_udp_sendto");
    g_udp_recvfrom_nb = ffi::dlsym(h, "kvmm_udp_recvfrom_nb");
    g_fs_open_dir = ffi::dlsym(h, "kvmm_fs_open_dir");
    g_fs_stat_fd = ffi::dlsym(h, "kvmm_fs_stat_fd");
    g_fs_stat_at = ffi::dlsym(h, "kvmm_fs_stat_at");
    g_fs_open_at = ffi::dlsym(h, "kvmm_fs_open_at");
    g_fs_mkdir_at = ffi::dlsym(h, "kvmm_fs_mkdir_at");
    g_fs_unlink_at = ffi::dlsym(h, "kvmm_fs_unlink_at");
    g_fs_rename_at = ffi::dlsym(h, "kvmm_fs_rename_at");
    g_fs_truncate_fd = ffi::dlsym(h, "kvmm_fs_truncate_fd");
    g_fs_list_dir_fd = ffi::dlsym(h, "kvmm_fs_list_dir_fd");
    g_loaded = (g_hv_probe_caps != 0 && g_hv_vm_create != 0);
    return g_loaded;
}

fn hv_probe_caps(out_caps_ptr: u64) -> i64 {
    if !ensure_loaded() || g_hv_probe_caps == 0 { return -1; }
    return call_i64_u64(g_hv_probe_caps, out_caps_ptr);
}

fn hv_vm_create(ipa_bits: u32, granule_4k: u32) -> i64 {
    if !ensure_loaded() || g_hv_vm_create == 0 { return -1; }
    return call_i64_u32_u32(g_hv_vm_create, ipa_bits, granule_4k);
}

fn hv_vm_destroy() -> i64 {
    if !ensure_loaded() || g_hv_vm_destroy == 0 { return -1; }
    return call_i64_0(g_hv_vm_destroy);
}

fn hv_ram_alloc(size: u64) -> u64 {
    if !ensure_loaded() || g_hv_ram_alloc == 0 { return 0; }
    return call_u64_u64(g_hv_ram_alloc, size);
}

fn hv_ram_mmap_cow(path_ptr: u64, size: u64) -> u64 {
    if !ensure_loaded() || g_hv_ram_mmap_cow == 0 { return 0; }
    return call_u64_u64_u64(g_hv_ram_mmap_cow, path_ptr, size);
}

fn hv_ram_free(hva: u64, size: u64, is_mmap: i32) {
    if !ensure_loaded() || g_hv_ram_free == 0 { return; }
    call_void_u64_u64_i32(g_hv_ram_free, hva, size, is_mmap);
}

fn hv_vm_map(hva: u64, ipa: u64, size: u64, flags: u32) -> i64 {
    if !ensure_loaded() || g_hv_vm_map == 0 { return -1; }
    return call_i64_u64_u64_u64_u32(g_hv_vm_map, hva, ipa, size, flags);
}

fn hv_vm_unmap(ipa: u64, size: u64) -> i64 {
    if !ensure_loaded() || g_hv_vm_unmap == 0 { return -1; }
    return call_i64_u64_u64(g_hv_vm_unmap, ipa, size);
}

fn hv_gic_create(dist_base: u64, redist_base: u64, msi_base: u64, msi_spi_base: u32, msi_count: u32) -> i64 {
    if !ensure_loaded() || g_hv_gic_create == 0 { return -1; }
    return call_i64_u64_u64_u64_u32_u32(g_hv_gic_create, dist_base, redist_base, msi_base, msi_spi_base, msi_count);
}

fn hv_gic_set_spi(intid: u32, level: i32) -> i64 {
    if !ensure_loaded() || g_hv_gic_set_spi == 0 { return -1; }
    return call_i64_u32_i32(g_hv_gic_set_spi, intid, level);
}

fn hv_gic_send_msi(addr: u64, intid: u32) -> i64 {
    if !ensure_loaded() || g_hv_gic_send_msi == 0 { return -1; }
    return call_i64_u64_u32(g_hv_gic_send_msi, addr, intid);
}

fn hv_gic_save_state(buf_ptr: u64, cap: u64, out_len: u64&) -> i64 {
    if !ensure_loaded() || g_hv_gic_save_state == 0 { return -1; }
    var tmp: u8[8] = [0; 8];
    let p = ffi::slice_ptr(tmp[..]);
    let rc = call_i64_u64_u64_u64(g_hv_gic_save_state, buf_ptr, cap, p);
    out_len = ffi::load_u64(p);
    return rc;
}

fn hv_gic_restore_state(buf_ptr: u64, len: u64) -> i64 {
    if !ensure_loaded() || g_hv_gic_restore_state == 0 { return -1; }
    return call_i64_u64_u64(g_hv_gic_restore_state, buf_ptr, len);
}

fn hv_vcpu_create(idx: u32) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_create == 0 { return -1; }
    return call_i64_u32(g_hv_vcpu_create, idx);
}

fn hv_vcpu_destroy(idx: u32) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_destroy == 0 { return -1; }
    return call_i64_u32(g_hv_vcpu_destroy, idx);
}

fn hv_vcpu_run(idx: u32, out_exit4_ptr: u64) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_run == 0 { return -1; }
    return call_i64_u32_u64(g_hv_vcpu_run, idx, out_exit4_ptr);
}

fn hv_vcpu_get_reg(idx: u32, reg_id: u32, out_val: u64&) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_get_reg == 0 { return -1; }
    var tmp: u8[8] = [0; 8];
    let p = ffi::slice_ptr(tmp[..]);
    let rc = call_i64_u32_u32_u64(g_hv_vcpu_get_reg, idx, reg_id, p);
    out_val = ffi::load_u64(p);
    return rc;
}

fn hv_vcpu_set_reg(idx: u32, reg_id: u32, val: u64) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_set_reg == 0 { return -1; }
    return call_i64_u32_u32_u64(g_hv_vcpu_set_reg, idx, reg_id, val);
}

fn hv_vcpu_get_sys_reg(idx: u32, sys_reg: u32, out_val: u64&) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_get_sys_reg == 0 { return -1; }
    var tmp: u8[8] = [0; 8];
    let p = ffi::slice_ptr(tmp[..]);
    let rc = call_i64_u32_u32_u64(g_hv_vcpu_get_sys_reg, idx, sys_reg, p);
    out_val = ffi::load_u64(p);
    return rc;
}

fn hv_vcpu_set_sys_reg(idx: u32, sys_reg: u32, val: u64) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_set_sys_reg == 0 { return -1; }
    return call_i64_u32_u32_u64(g_hv_vcpu_set_sys_reg, idx, sys_reg, val);
}

fn hv_vcpu_set_vtimer_mask(idx: u32, masked: i32) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_set_vtimer_mask == 0 { return -1; }
    return call_i64_u32_i32(g_hv_vcpu_set_vtimer_mask, idx, masked);
}

fn hv_vcpu_set_tso(idx: u32, enable: i32) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_set_tso == 0 { return -1; }
    return call_i64_u32_i32(g_hv_vcpu_set_tso, idx, enable);
}

fn hv_vcpu_get_tso(idx: u32) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_get_tso == 0 { return -1; }
    return call_i64_u32(g_hv_vcpu_get_tso, idx);
}

fn hv_vcpu_save_regs64(idx: u32, out64_ptr: u64) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_save_regs64 == 0 { return -1; }
    return call_i64_u32_u64(g_hv_vcpu_save_regs64, idx, out64_ptr);
}

fn hv_vcpu_restore_regs64(idx: u32, in64_ptr: u64) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_restore_regs64 == 0 { return -1; }
    return call_i64_u32_u64(g_hv_vcpu_restore_regs64, idx, in64_ptr);
}

fn ram_load_raw(hva: u64, off: u64, width: u32) -> u64 {
    if !ensure_loaded() || g_ram_load == 0 { return 0; }
    return call_u64_u64_u64_u32(g_ram_load, hva, off, width);
}

fn ram_store_raw(hva: u64, off: u64, width: u32, val: u64) {
    if !ensure_loaded() || g_ram_store == 0 { return; }
    call_void_u64_u64_u32_u64(g_ram_store, hva, off, width, val);
}

fn ram_copy_in_raw(hva: u64, off: u64, src_ptr: u64, len: u64) {
    if !ensure_loaded() || g_ram_copy_in == 0 { return; }
    call_void_u64_u64_u64_u64(g_ram_copy_in, hva, off, src_ptr, len);
}

fn ram_copy_out_raw(hva: u64, off: u64, dst_ptr: u64, len: u64) {
    if !ensure_loaded() || g_ram_copy_out == 0 { return; }
    call_void_u64_u64_u64_u64(g_ram_copy_out, hva, off, dst_ptr, len);
}

fn ram_dump_file_raw(hva: u64, size: u64, path_ptr: u64) -> i64 {
    if !ensure_loaded() || g_ram_dump_file == 0 { return -1; }
    return call_i64_u64_u64_u64(g_ram_dump_file, hva, size, path_ptr);
}

fn monotonic_ns() -> u64 {
    if !ensure_loaded() || g_monotonic_ns == 0 { return 0; }
    return call_u64_0(g_monotonic_ns);
}

fn unix_listen_raw(path_ptr: u64) -> i64 {
    if !ensure_loaded() || g_unix_listen == 0 { return -1; }
    return call_i64_u64(g_unix_listen, path_ptr);
}

fn unix_accept_nb(listen_fd: i32) -> i64 {
    if !ensure_loaded() || g_unix_accept_nb == 0 { return -1; }
    return call_i64_i32(g_unix_accept_nb, listen_fd);
}

fn fd_read_nb(fd: i32, buf_ptr: u64, cap: u64, timeout_ms: i32) -> i64 {
    if !ensure_loaded() || g_fd_read_nb == 0 { return -1; }
    return call_i64_i32_u64_u64_i32(g_fd_read_nb, fd, buf_ptr, cap, timeout_ms);
}

fn fd_write_all(fd: i32, buf_ptr: u64, len: u64) -> i64 {
    if !ensure_loaded() || g_fd_write_all == 0 { return -1; }
    return call_i64_i32_u64_u64(g_fd_write_all, fd, buf_ptr, len);
}

fn fd_close(fd: i32) {
    if !ensure_loaded() || g_fd_close == 0 { return; }
    call_void_i32(g_fd_close, fd);
}

fn hv_vcpu_cancel(idx: u32) -> i64 {
    if !ensure_loaded() || g_hv_vcpu_cancel == 0 { return -1; }
    return call_i64_u32(g_hv_vcpu_cancel, idx);
}

fn hv_vcpus_exit_all(count: u32) -> i64 {
    if !ensure_loaded() || g_hv_vcpus_exit_all == 0 { return -1; }
    return call_i64_u32(g_hv_vcpus_exit_all, count);
}

fn mtx_lock(id: u32) {
    if !ensure_loaded() || g_mtx_lock == 0 { return; }
    call_void_u32(g_mtx_lock, id);
}

fn mtx_unlock(id: u32) {
    if !ensure_loaded() || g_mtx_unlock == 0 { return; }
    call_void_u32(g_mtx_unlock, id);
}

fn vcpu_wake_gen_get(idx: u32) -> u32 {
    if !ensure_loaded() || g_vcpu_wake_gen_get == 0 { return 0; }
    return call_u32_u32(g_vcpu_wake_gen_get, idx);
}

fn vcpu_park(idx: u32, seen_gen: u32, timeout_ms: i32) {
    if !ensure_loaded() || g_vcpu_park == 0 { return; }
    call_void_u32_u32_i32(g_vcpu_park, idx, seen_gen, timeout_ms);
}

fn vcpu_wake(idx: u32) {
    if !ensure_loaded() || g_vcpu_wake == 0 { return; }
    call_void_u32(g_vcpu_wake, idx);
}

fn install_signals() {
    if !ensure_loaded() || g_install_signals == 0 { return; }
    call_void_0(g_install_signals);
}

fn sig_stop_flag() -> i32 {
    if !ensure_loaded() || g_sig_stop_flag == 0 { return 0; }
    return call_i32_0(g_sig_stop_flag);
}

fn random_bytes(buf_ptr: u64, len: u64) {
    if !ensure_loaded() || g_random_bytes == 0 { return; }
    call_void_u64_u64(g_random_bytes, buf_ptr, len);
}

fn host_getpid() -> i64 {
    if !ensure_loaded() || g_getpid == 0 { return -1; }
    return call_i64_0(g_getpid);
}

fn daemonize_raw(pidfile_ptr: u64, log_ptr: u64) -> i64 {
    if !ensure_loaded() || g_daemonize == 0 { return -1; }
    return call_i64_u64_u64(g_daemonize, pidfile_ptr, log_ptr);
}

fn blk_open_raw(path_ptr: u64, rw: i32) -> i64 {
    if !ensure_loaded() || g_blk_open == 0 { return -1; }
    return call_i64_u64_i32(g_blk_open, path_ptr, rw);
}

fn blk_size_raw(fd: i32) -> i64 {
    if !ensure_loaded() || g_blk_size == 0 { return -1; }
    return call_i64_i32(g_blk_size, fd);
}

fn blk_pread_raw(fd: i32, buf_ptr: u64, len: u64, off: u64) -> i64 {
    if !ensure_loaded() || g_blk_pread == 0 { return -1; }
    return call_i64_i32_u64_u64_u64(g_blk_pread, fd, buf_ptr, len, off);
}

fn blk_pwrite_raw(fd: i32, buf_ptr: u64, len: u64, off: u64) -> i64 {
    if !ensure_loaded() || g_blk_pwrite == 0 { return -1; }
    return call_i64_i32_u64_u64_u64(g_blk_pwrite, fd, buf_ptr, len, off);
}

fn blk_fsync_raw(fd: i32) -> i64 {
    if !ensure_loaded() || g_blk_fsync == 0 { return -1; }
    return call_i64_i32(g_blk_fsync, fd);
}

fn blk_create_sparse_raw(path_ptr: u64, size_bytes: u64) -> i64 {
    if !ensure_loaded() || g_blk_create_sparse == 0 { return -1; }
    return call_i64_u64_u64(g_blk_create_sparse, path_ptr, size_bytes);
}

fn clonefile_cow_raw(src_ptr: u64, dst_ptr: u64) -> i64 {
    if !ensure_loaded() || g_clonefile_cow == 0 { return -1; }
    return call_i64_u64_u64(g_clonefile_cow, src_ptr, dst_ptr);
}

fn tcp_connect_nb(ipv4_be: u32, port_host: u16) -> i64 {
    if !ensure_loaded() || g_tcp_connect_nb == 0 { return -1; }
    return call_i64_u32_u16(g_tcp_connect_nb, ipv4_be, port_host);
}

fn udp_open_nb() -> i64 {
    if !ensure_loaded() || g_udp_open_nb == 0 { return -1; }
    return call_i64_0(g_udp_open_nb);
}

fn udp_sendto_raw(fd: i32, buf_ptr: u64, len: u64, ipv4_be: u32, port_host: u16) -> i64 {
    if !ensure_loaded() || g_udp_sendto == 0 { return -1; }
    return call_i64_i32_u64_u64_u32_u16(g_udp_sendto, fd, buf_ptr, len, ipv4_be, port_host);
}

fn udp_recvfrom_nb(fd: i32, buf_ptr: u64, cap: u64) -> i64 {
    if !ensure_loaded() || g_udp_recvfrom_nb == 0 { return -1; }
    return call_i64_i32_u64_u64(g_udp_recvfrom_nb, fd, buf_ptr, cap);
}

fn fs_open_dir_raw(path_ptr: u64) -> i64 {
    if !ensure_loaded() || g_fs_open_dir == 0 { return -1; }
    return call_i64_u64(g_fs_open_dir, path_ptr);
}

fn fs_stat_fd_raw(fd: i32, out8_ptr: u64) -> i64 {
    if !ensure_loaded() || g_fs_stat_fd == 0 { return -1; }
    return call_i64_i32_u64(g_fs_stat_fd, fd, out8_ptr);
}

fn fs_stat_at_raw(dirfd: i32, name_ptr: u64, out8_ptr: u64) -> i64 {
    if !ensure_loaded() || g_fs_stat_at == 0 { return -1; }
    return call_i64_i32_u64_u64(g_fs_stat_at, dirfd, name_ptr, out8_ptr);
}

fn fs_open_at_raw(dirfd: i32, name_ptr: u64, flags: i32, mode: u32) -> i64 {
    if !ensure_loaded() || g_fs_open_at == 0 { return -1; }
    return call_i64_i32_u64_i32_u32(g_fs_open_at, dirfd, name_ptr, flags, mode);
}

fn fs_mkdir_at_raw(dirfd: i32, name_ptr: u64, mode: u32) -> i64 {
    if !ensure_loaded() || g_fs_mkdir_at == 0 { return -1; }
    return call_i64_i32_u64_u32(g_fs_mkdir_at, dirfd, name_ptr, mode);
}

fn fs_unlink_at_raw(dirfd: i32, name_ptr: u64, is_dir: i32) -> i64 {
    if !ensure_loaded() || g_fs_unlink_at == 0 { return -1; }
    return call_i64_i32_u64_i32(g_fs_unlink_at, dirfd, name_ptr, is_dir);
}

fn fs_rename_at_raw(olddir: i32, oldn_ptr: u64, newdir: i32, newn_ptr: u64) -> i64 {
    if !ensure_loaded() || g_fs_rename_at == 0 { return -1; }
    return call_i64_i32_u64_i32_u64(g_fs_rename_at, olddir, oldn_ptr, newdir, newn_ptr);
}

fn fs_truncate_fd_raw(fd: i32, sz: u64) -> i64 {
    if !ensure_loaded() || g_fs_truncate_fd == 0 { return -1; }
    return call_i64_i32_u64(g_fs_truncate_fd, fd, sz);
}

fn fs_list_dir_fd_raw(dirfd: i32, buf_ptr: u64, cap: u64) -> i64 {
    if !ensure_loaded() || g_fs_list_dir_fd == 0 { return -1; }
    return call_i64_i32_u64_u64(g_fs_list_dir_fd, dirfd, buf_ptr, cap);
}

struct GuestRam {
    hva: u64 = 0,
    size: u64 = 0,
    is_cow_mmap: bool = false,
}

fn ram_write_bytes(ram: const GuestRam&, gpa: u64, data: const u8[:]) -> bool {
    if ram.hva == 0 || data.len == 0 { return data.len == 0; }
    if !mem_map_ctx::is_valid_ram_size(ram.size) { return false; }
    let dlen = data.len as u64;
    if dlen > 134217728 { return false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, dlen, ram.size);
    if !ok { return false; }
    ram_copy_in_raw(ram.hva, off, ffi::slice_ptr(data), dlen);
    return true;
}

fn ram_read_bytes(ram: const GuestRam&, gpa: u64, out: u8[:]) -> bool {
    if ram.hva == 0 || out.len == 0 { return out.len == 0; }
    if !mem_map_ctx::is_valid_ram_size(ram.size) { return false; }
    let dlen = out.len as u64;
    if dlen > 134217728 { return false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, dlen, ram.size);
    if !ok { return false; }
    ram_copy_out_raw(ram.hva, off, ffi::slice_ptr(out), dlen);
    return true;
}

fn ram_read_u32(ram: const GuestRam&, gpa: u64) -> u32, bool {
    if ram.hva == 0 || !mem_map_ctx::is_valid_ram_size(ram.size) { return 0, false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, 4, ram.size);
    if !ok { return 0, false; }
    return (ram_load_raw(ram.hva, off, 4) & 0xFFFFFFFF) as u32, true;
}

fn ram_read_u64(ram: const GuestRam&, gpa: u64) -> u64, bool {
    if ram.hva == 0 || !mem_map_ctx::is_valid_ram_size(ram.size) { return 0, false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, 8, ram.size);
    if !ok { return 0, false; }
    return ram_load_raw(ram.hva, off, 8), true;
}

fn ram_write_u32(ram: const GuestRam&, gpa: u64, v: u32) -> bool {
    if ram.hva == 0 || !mem_map_ctx::is_valid_ram_size(ram.size) { return false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, 4, ram.size);
    if !ok { return false; }
    ram_store_raw(ram.hva, off, 4, v);
    return true;
}

fn ram_write_u64(ram: const GuestRam&, gpa: u64, v: u64) -> bool {
    if ram.hva == 0 || !mem_map_ctx::is_valid_ram_size(ram.size) { return false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, 8, ram.size);
    if !ok { return false; }
    ram_store_raw(ram.hva, off, 8, v);
    return true;
}

fn ram_write_u16(ram: const GuestRam&, gpa: u64, v: u16) -> bool {
    if ram.hva == 0 || !mem_map_ctx::is_valid_ram_size(ram.size) { return false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, 2, ram.size);
    if !ok { return false; }
    ram_store_raw(ram.hva, off, 2, v);
    return true;
}

fn ram_read_u16(ram: const GuestRam&, gpa: u64) -> u16, bool {
    if ram.hva == 0 || !mem_map_ctx::is_valid_ram_size(ram.size) { return 0, false; }
    let off, ok = mem_map_ctx::gpa_to_ram_offset(gpa, 2, ram.size);
    if !ok { return 0, false; }
    return (ram_load_raw(ram.hva, off, 2) & 0xFFFF) as u16, true;
}

fn cstr_buf(s: const u8[:], out: u8[>..]&) {
    out.clear();
    out.append(s);
    out.push(0);
}
