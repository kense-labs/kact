// Infrastructure Layer: 100% Pure-K Disk Image Toolkit (Replaces `qemu-img` Completely).
// Provides:
//   - Instant sparse raw creation (`ftruncate`, <1ms)
//   - OS-native CoW cloning (macOS `clonefile(2)` / Linux `FICLONE`, <1ms) with `.kimg.json` backing lineage
//   - Pure-K read-only QCOW2 v2/v3 importer (supports backing files + RFC 1951 DEFLATE compressed clusters)
//   - Pure-K read-only GPT + ext4 filesystem reader to extract `/boot/vmlinuz` & `/boot/initrd.img` directly
//   - Pure-K SVR4 `newc` CPIO builder to inject `kvmm-agent` into any Linux initramfs without root/cpio CLI

namespace disk_image;

import std;
import os;
import ffi;
import src.domain.hypervisor.disk_image;
import .hv_backend;
import .kernel_loader;

fn rd_u16_le(b: const u8[:], o: i64) -> u16 {
    if o < 0 || o + 2 > b.len { return 0; }
    return (b[o] as u16) | ((b[o + 1] as u16) << 8);
}

fn rd_u32_le(b: const u8[:], o: i64) -> u32 {
    if o < 0 || o + 4 > b.len { return 0; }
    return (b[o] as u32) | ((b[o + 1] as u32) << 8) | ((b[o + 2] as u32) << 16) | ((b[o + 3] as u32) << 24);
}

fn rd_u64_le(b: const u8[:], o: i64) -> u64 {
    return (rd_u32_le(b, o) as u64) | ((rd_u32_le(b, o + 4) as u64) << 32);
}

fn rd_u32_be(b: const u8[:], o: i64) -> u32 {
    if o < 0 || o + 4 > b.len { return 0; }
    return ((b[o] as u32) << 24) | ((b[o + 1] as u32) << 16) | ((b[o + 2] as u32) << 8) | (b[o + 3] as u32);
}

fn rd_u64_be(b: const u8[:], o: i64) -> u64 {
    return ((rd_u32_be(b, o) as u64) << 32) | (rd_u32_be(b, o + 4) as u64);
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let c = s[i];
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c >= 32 && c < 127 { out.push(c); }
    }
}

fn write_sidecar(path: const u8[:], fmt: const u8[:], backing: const u8[:], size_bytes: u64, cow_native: bool) {
    let sc_path = str(path, ".kimg.json");
    var j: u8[>..] = [];
    j.append("{\"format\":\""); jesc(j, fmt);
    j.append("\",\"backing\":\""); jesc(j, backing);
    j.append("\",\"size_bytes\":"); j.append(str(size_bytes)[..]);
    j.append(",\"cow_native\":"); j.append(if cow_native { "true" } else { "false" });
    j.append("}\n");
    let _ = os::write_file(sc_path[..], j[..]);
}

fn read_sidecar_backing(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let sc_path = str(path, ".kimg.json");
    var raw: u8[>..] = [];
    if !os::read_file(sc_path[..], raw) { return false; }
    let key = "\"backing\":\"";
    if raw.len < key.len { return false; }
    for i in (raw.len - key.len) {
        if raw[i..(i + key.len)] == key {
            var p = i + key.len;
            while p < raw.len && raw[p] != '"' {
                if raw[p] == '\\' && p + 1 < raw.len { p += 1; }
                out.push(raw[p]);
                p += 1;
            }
            return out.len > 0;
        }
    }
    return false;
}

fn is_all_zero(buf: const u8[:]) -> bool {
    for i in buf.len {
        if buf[i] != 0 { return false; }
    }
    return true;
}

// 1. Instant sparse raw creation (<1ms, 0 bytes allocated on APFS/ext4/XFS)
fn create_raw_gb(path: const u8[:], size_gb: u64, err_out: u8[>..]&) -> bool {
    err_out.clear();
    if path.len == 0 || size_gb == 0 || size_gb > 2048 {
        err_out.append("invalid raw disk path or size_gb (1..2048)");
        return false;
    }
    let sz: u64 = size_gb * 1073741824;
    var cp: u8[>..] = [];
    hv_backend::cstr_buf(path, cp);
    let rc = hv_backend::blk_create_sparse_raw(ffi::slice_ptr(cp[..]), sz);
    if rc != 0 {
        err_out.append(str("failed creating sparse raw disk (rc=", rc, ")")[..]);
        return false;
    }
    write_sidecar(path, "raw-cow", "", sz, true);
    return true;
}

// 2. OS-native <1ms CoW clone (macOS APFS clonefile(2) / Linux FICLONE) with sparse fallback
fn clone_cow(src: const u8[:], dst: const u8[:], backing_hint: const u8[:], native_out: bool&, err_out: u8[>..]&) -> bool {
    err_out.clear();
    native_out = false;
    var sc: u8[>..] = [];
    var dc: u8[>..] = [];
    hv_backend::cstr_buf(src, sc);
    hv_backend::cstr_buf(dst, dc);

    let sfd = hv_backend::blk_open_raw(ffi::slice_ptr(sc[..]), 0);
    if sfd < 0 {
        err_out.append(str("source disk not found: ", src)[..]);
        return false;
    }
    let sz_i = hv_backend::blk_size_raw(sfd as i32);
    hv_backend::fd_close(sfd as i32);
    if sz_i <= 0 {
        err_out.append("source disk is empty");
        return false;
    }
    let sz = sz_i as u64;
    let bk = if backing_hint.len > 0 { backing_hint } else { src };

    if hv_backend::clonefile_cow_raw(ffi::slice_ptr(sc[..]), ffi::slice_ptr(dc[..])) == 0 {
        native_out = true;
        write_sidecar(dst, "raw-cow", bk, sz, true);
        return true;
    }

    // Cross-volume or non-reflink FS fallback: sparse chunk copy (preserves holes)
    if hv_backend::blk_create_sparse_raw(ffi::slice_ptr(dc[..]), sz) != 0 {
        err_out.append("failed creating destination sparse file");
        return false;
    }
    let rfd = hv_backend::blk_open_raw(ffi::slice_ptr(sc[..]), 0);
    let wfd = hv_backend::blk_open_raw(ffi::slice_ptr(dc[..]), 1);
    if rfd < 0 || wfd < 0 {
        if rfd >= 0 { hv_backend::fd_close(rfd as i32); }
        if wfd >= 0 { hv_backend::fd_close(wfd as i32); }
        err_out.append("failed opening disks for sparse copy");
        return false;
    }
    defer { hv_backend::fd_close(rfd as i32); hv_backend::fd_close(wfd as i32); }
    var chunk: u8[65536] = [0; 65536];
    var off: u64 = 0;
    while off < sz {
        let take = if sz - off > 65536 { 65536 } else { sz - off };
        if hv_backend::blk_pread_raw(rfd as i32, ffi::slice_ptr(chunk[..]), take, off) < 0 {
            err_out.append("pread failed during sparse copy");
            return false;
        }
        if !is_all_zero(chunk[..(take as i64)]) {
            if hv_backend::blk_pwrite_raw(wfd as i32, ffi::slice_ptr(chunk[..]), take, off) < 0 {
                err_out.append("pwrite failed during sparse copy");
                return false;
            }
        }
        off += take;
    }
    write_sidecar(dst, "raw-cow", bk, sz, false);
    return true;
}

// 3. Disk info & backing-chain inspection (replaces `qemu-img info --backing-chain`)
fn info_json(path: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var cp: u8[>..] = [];
    hv_backend::cstr_buf(path, cp);
    let fd = hv_backend::blk_open_raw(ffi::slice_ptr(cp[..]), 0);
    if fd < 0 {
        out.append("{\"ok\":false,\"error\":\"disk not found\"}\n");
        return false;
    }
    let sz = hv_backend::blk_size_raw(fd as i32);
    var hdr: u8[16] = [0; 16];
    let _ = hv_backend::blk_pread_raw(fd as i32, ffi::slice_ptr(hdr[..]), 16, 0);
    hv_backend::fd_close(fd as i32);

    let magic_be = rd_u32_be(hdr[..], 0);
    let fmt = if magic_be == disk_img_ctx::QCOW2_MAGIC { "qcow2" } else { "raw-cow" };
    out.append("{\"ok\":true,\"path\":\""); jesc(out, path);
    out.append("\",\"format\":\""); out.append(fmt);
    out.append("\",\"size_bytes\":"); out.append(str(sz)[..]);
    out.append(",\"backing_chain\":[");
    var cur: u8[>..] = [];
    cur.append(path);
    var first = true;
    for _ in 16 {
        var next_bk: u8[>..] = [];
        if !read_sidecar_backing(cur[..], next_bk) { break; }
        if !first { out.push(','); }
        first = false;
        out.push('"'); jesc(out, next_bk[..]); out.push('"');
        cur.clear();
        cur.append(next_bk[..]);
    }
    out.append("]}\n");
    return true;
}

// 4. Pure-K QCOW2 v2/v3 -> Sparse Raw Importer (ZERO qemu-img!)
fn read_qcow2_backing(src_path: const u8[:], bk_out: u8[..511]&) -> bool {
    bk_out = "";
    var sc: u8[>..] = [];
    hv_backend::cstr_buf(src_path, sc);
    let sfd = hv_backend::blk_open_raw(ffi::slice_ptr(sc[..]), 0);
    if sfd < 0 { return false; }
    defer { hv_backend::fd_close(sfd as i32); }
    let file_sz_i = hv_backend::blk_size_raw(sfd as i32);
    if file_sz_i < 72 { return false; }
    let file_sz = file_sz_i as u64;
    var hdr: u8[72] = [0; 72];
    if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(hdr[..]), 72, 0) < 0 { return false; }
    if rd_u32_be(hdr[..], 0) != disk_img_ctx::QCOW2_MAGIC { return false; }
    let back_off = rd_u64_be(hdr[..], 8);
    let back_sz = rd_u32_be(hdr[..], 16);
    if back_off == 0 || back_sz == 0 || back_sz > 510 || back_off + (back_sz as u64) > file_sz { return false; }
    var raw_bk: u8[512] = [0; 512];
    if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(raw_bk[..]), back_sz as u64, back_off) < 0 { return false; }
    if raw_bk[0] != '/' {
        // Resolve relative backing path against src_path parent directory
        var slash: i64 = -1;
        for i in src_path.len {
            if src_path[i] == '/' { slash = i; }
        }
        if slash >= 0 {
            for i in (slash + 1) {
                if bk_out.len < 510 { bk_out.push(src_path[i]); }
            }
        }
    }
    for i in (back_sz as i64) {
        if bk_out.len < 510 { bk_out.push(raw_bk[i]); }
    }
    return bk_out.len > 0;
}

fn apply_qcow2_layer(src_path: const u8[:], dst_fd: i32, dst_size: u64, is_overlay: bool, err_out: u8[>..]&) -> bool {
    var sc: u8[>..] = [];
    hv_backend::cstr_buf(src_path, sc);
    let sfd = hv_backend::blk_open_raw(ffi::slice_ptr(sc[..]), 0);
    if sfd < 0 {
        err_out.append(str("failed opening qcow2: ", src_path)[..]);
        return false;
    }
    defer { hv_backend::fd_close(sfd as i32); }
    let file_sz_i = hv_backend::blk_size_raw(sfd as i32);
    if file_sz_i < 72 { err_out.append("qcow2 file truncated"); return false; }
    let file_sz = file_sz_i as u64;

    var hdr: u8[112] = [0; 112];
    let hread: u64 = if file_sz >= 112 { 112 } else { 72 };
    if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(hdr[..]), hread, 0) < 0 {
        err_out.append("failed reading qcow2 header");
        return false;
    }

    let magic = rd_u32_be(hdr[..], 0);
    let ver = rd_u32_be(hdr[..], 4);
    let cbits = rd_u32_be(hdr[..], 20);
    let vsize = rd_u64_be(hdr[..], 24);
    let crypt = rd_u32_be(hdr[..], 32);
    let l1_sz = rd_u32_be(hdr[..], 36);
    let l1_off = rd_u64_be(hdr[..], 40);
    let hdr_len = if ver >= 3 && hread >= 104 { rd_u32_be(hdr[..], 100) } else { 72 };
    let comp_type: u32 = if ver >= 3 && hdr_len >= 105 && hread >= 105 { hdr[104] as u32 } else { 0 };

    if !disk_img_ctx::validate_qcow2_header(magic, ver, cbits, vsize, crypt, l1_sz, comp_type) {
        err_out.append("unsupported or corrupt qcow2 header");
        return false;
    }

    let cluster_sz: u64 = (1 as u64) << (cbits as u64);
    let l2_entries: u64 = cluster_sz / 8;
    let csize_shift: u64 = 62 - ((cbits as u64) - 8);
    let csize_mask: u64 = ((1 as u64) << ((cbits as u64) - 8)) - 1;
    let coff_mask: u64 = ((1 as u64) << csize_shift) - 1;

    var l1_buf: u8[>..] = [];
    l1_buf.resize((l1_sz as i64) * 8, 0);
    if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(l1_buf[..]), (l1_sz as u64) * 8, l1_off) < 0 {
        err_out.append("failed reading qcow2 L1 table");
        return false;
    }

    var l2_buf: u8[>..] = [];
    l2_buf.resize(cluster_sz as i64, 0);
    var cl_buf: u8[>..] = [];
    cl_buf.resize(cluster_sz as i64, 0);
    var c_in: u8[>..] = [];
    var c_out: u8[>..] = [];

    for i1 in l1_sz {
        let l1e = rd_u64_be(l1_buf[..], (i1 as i64) * 8);
        let l2_off = l1e & 0x00fffffffffffe00;
        if l2_off == 0 || l2_off + cluster_sz > file_sz { continue; }
        if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(l2_buf[..]), cluster_sz, l2_off) < 0 {
            err_out.append("failed reading qcow2 L2 table");
            return false;
        }
        for i2 in l2_entries {
            let guest_off = ((i1 as u64) * l2_entries + i2) * cluster_sz;
            if guest_off >= vsize || guest_off >= dst_size { break; }
            let l2e = rd_u64_be(l2_buf[..], (i2 as i64) * 8);
            if l2e == 0 { continue; }
            let is_comp = ((l2e >> 62) & 1) != 0;
            let is_zero = (!is_comp) && ((l2e & 1) != 0);
            let host_off = l2e & 0x00fffffffffffe00;
            let kind = disk_img_ctx::classify_qcow2_l2(is_comp, is_zero, host_off);
            let write_len = if dst_size - guest_off < cluster_sz { dst_size - guest_off } else { cluster_sz };

            if kind == disk_img_ctx::L2_STANDARD {
                if host_off + cluster_sz > file_sz { continue; }
                if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(cl_buf[..]), cluster_sz, host_off) < 0 {
                    err_out.append("failed reading qcow2 cluster");
                    return false;
                }
                if !is_all_zero(cl_buf[..(write_len as i64)]) {
                    if hv_backend::blk_pwrite_raw(dst_fd, ffi::slice_ptr(cl_buf[..]), write_len, guest_off) < 0 {
                        err_out.append("failed writing raw cluster");
                        return false;
                    }
                }
            } else if kind == disk_img_ctx::L2_COMPRESSED {
                let coff = l2e & coff_mask;
                let nb_csectors = ((l2e >> csize_shift) & csize_mask) + 1;
                let max_bytes = nb_csectors * 512 - (coff & 511);
                let avail = if coff < file_sz { file_sz - coff } else { 0 };
                let to_read = if max_bytes < avail { max_bytes } else { avail };
                if to_read == 0 || to_read > cluster_sz + 4096 { continue; }
                c_in.resize(to_read as i64, 0);
                if hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(c_in[..]), to_read, coff) < 0 {
                    err_out.append("failed reading compressed qcow2 cluster");
                    return false;
                }
                if !kernel_loader::inflate_raw_bytes(c_in[..], cluster_sz as i64, c_out) {
                    err_out.append("failed inflating compressed qcow2 cluster");
                    return false;
                }
                if c_out.len < (cluster_sz as i64) {
                    c_out.resize(cluster_sz as i64, 0);
                }
                if !is_all_zero(c_out[..(write_len as i64)]) {
                    if hv_backend::blk_pwrite_raw(dst_fd, ffi::slice_ptr(c_out[..]), write_len, guest_off) < 0 {
                        err_out.append("failed writing inflated cluster");
                        return false;
                    }
                }
            } else if kind == disk_img_ctx::L2_ZERO && is_overlay {
                // Only need to explicitly zero if overlaying a backing file
                for z in (write_len as i64) { cl_buf[z] = 0; }
                let _ = hv_backend::blk_pwrite_raw(dst_fd, ffi::slice_ptr(cl_buf[..]), write_len, guest_off);
            }
        }
    }
    return true;
}

fn import_qcow2(src_path: const u8[:], dst_path: const u8[:], resize_gb: u64, size_out: u64&, err_out: u8[>..]&) -> bool {
    err_out.clear();
    size_out = 0;
    var sc: u8[>..] = [];
    hv_backend::cstr_buf(src_path, sc);
    let sfd = hv_backend::blk_open_raw(ffi::slice_ptr(sc[..]), 0);
    if sfd < 0 { err_out.append("qcow2 source not found"); return false; }
    var hdr: u8[112] = [0; 112];
    let _ = hv_backend::blk_pread_raw(sfd as i32, ffi::slice_ptr(hdr[..]), 72, 0);
    hv_backend::fd_close(sfd as i32);

    let magic = rd_u32_be(hdr[..], 0);
    if magic != disk_img_ctx::QCOW2_MAGIC {
        // Already raw: just CoW clone!
        var nat = false;
        let ok = clone_cow(src_path, dst_path, "", nat, err_out);
        if ok {
            var dc: u8[>..] = [];
            hv_backend::cstr_buf(dst_path, dc);
            let dfd = hv_backend::blk_open_raw(ffi::slice_ptr(dc[..]), 0);
            if dfd >= 0 { size_out = hv_backend::blk_size_raw(dfd as i32) as u64; hv_backend::fd_close(dfd as i32); }
        }
        return ok;
    }

    let vsize = rd_u64_be(hdr[..], 24);
    let min_sz: u64 = resize_gb * 1073741824;
    let final_sz = if min_sz > vsize { min_sz } else { vsize };
    if final_sz < 512 || final_sz > disk_img_ctx::MAX_VIRTUAL_DISK_BYTES {
        err_out.append("invalid virtual disk size");
        return false;
    }

    var dc: u8[>..] = [];
    hv_backend::cstr_buf(dst_path, dc);
    if hv_backend::blk_create_sparse_raw(ffi::slice_ptr(dc[..]), final_sz) != 0 {
        err_out.append("failed creating destination sparse raw image");
        return false;
    }
    let dfd = hv_backend::blk_open_raw(ffi::slice_ptr(dc[..]), 1);
    if dfd < 0 { err_out.append("failed opening destination raw image"); return false; }
    defer { hv_backend::fd_close(dfd as i32); }

    // Iteratively resolve backing chain (leaf -> root), max depth 8
    var chain: u8[..511][9] = [""; 9];
    var chain_len: i64 = 1;
    for i in src_path.len {
        if chain[0].len < 510 { chain[0].push(src_path[i]); }
    }
    while chain_len < 9 {
        var next_bk: u8[..511] = "";
        if !read_qcow2_backing(chain[chain_len - 1][..], next_bk) { break; }
        chain[chain_len] = next_bk;
        chain_len += 1;
    }
    // Materialize from root backing layer down to leaf overlay
    var ci: i64 = chain_len - 1;
    while ci >= 0 {
        let is_ov = ci < chain_len - 1;
        if !apply_qcow2_layer(chain[ci][..], dfd as i32, final_sz, is_ov, err_out) { return false; }
        ci -= 1;
    }
    let _ = hv_backend::blk_fsync_raw(dfd as i32);
    size_out = final_sz;
    write_sidecar(dst_path, "raw-cow", "", final_sz, true);
    return true;
}

// 5. Pure-K Read-Only GPT + ext4 Boot Extractor (extracts /boot/vmlinuz & /boot/initrd.img)
struct Ext4Fs {
    fd: i32 = -1,
    part_off: u64 = 0,
    block_size: u64 = 4096,
    blocks_per_group: u32 = 0,
    inodes_per_group: u32 = 0,
    inode_size: u32 = 256,
    desc_size: u32 = 32,
    first_data_block: u32 = 0,
}

fn ext4_mount(fd: i32, part_off: u64, fs: Ext4Fs&) -> bool {
    var sb: u8[1024] = [0; 1024];
    if hv_backend::blk_pread_raw(fd, ffi::slice_ptr(sb[..]), 1024, part_off + 1024) < 0 { return false; }
    if rd_u16_le(sb[..], 56) != 0xEF53 { return false; }
    let log_bs = rd_u32_le(sb[..], 24);
    let bs, ok = disk_img_ctx::validate_ext4_block_size(log_bs);
    if !ok { return false; }
    let rev = rd_u32_le(sb[..], 76);
    let ino_sz: u32 = if rev >= 1 { rd_u16_le(sb[..], 88) as u32 } else { 128 };
    let incompat = rd_u32_le(sb[..], 96);
    var dsz: u32 = 32;
    if (incompat & 0x80) != 0 {
        let raw_d = rd_u16_le(sb[..], 254) as u32;
        if raw_d >= 32 { dsz = raw_d; }
    }
    fs = Ext4Fs {
        fd: fd,
        part_off: part_off,
        block_size: bs,
        blocks_per_group: rd_u32_le(sb[..], 32),
        inodes_per_group: rd_u32_le(sb[..], 40),
        inode_size: if ino_sz >= 128 { ino_sz } else { 128 },
        desc_size: dsz,
        first_data_block: rd_u32_le(sb[..], 20),
    };
    return fs.inodes_per_group > 0;
}

fn ext4_read_inode(fs: const Ext4Fs&, ino: u32, raw_out: u8[>..]&) -> bool {
    if ino == 0 { return false; }
    let grp = (ino - 1) / fs.inodes_per_group;
    let idx = (ino - 1) % fs.inodes_per_group;
    let bgdt_block: u64 = if fs.block_size == 1024 { 2 } else { 1 };
    let gd_off = fs.part_off + bgdt_block * fs.block_size + (grp as u64) * (fs.desc_size as u64);
    var gd: u8[64] = [0; 64];
    let gd_len: u64 = if fs.desc_size >= 64 { 64 } else { 32 };
    if hv_backend::blk_pread_raw(fs.fd, ffi::slice_ptr(gd[..]), gd_len, gd_off) < 0 { return false; }
    var itbl_blk: u64 = rd_u32_le(gd[..], 8) as u64;
    if fs.desc_size >= 64 {
        itbl_blk |= (rd_u32_le(gd[..], 40) as u64) << 32;
    }
    let ino_off = fs.part_off + itbl_blk * fs.block_size + (idx as u64) * (fs.inode_size as u64);
    raw_out.resize(fs.inode_size as i64, 0);
    return hv_backend::blk_pread_raw(fs.fd, ffi::slice_ptr(raw_out[..]), fs.inode_size as u64, ino_off) >= 0;
}

fn ext4_read_extent_node(fs: const Ext4Fs&, root_node: const u8[:], file_size: u64, out: u8[>..]&) -> bool {
    var frame_blk: u64[6] = [0; 6];
    var frame_idx: i64[6] = [0; 6];
    var sp: i64 = 0;
    var blk_buf: u8[4096] = [0; 4096];

    while sp >= 0 {
        var node_len: i64 = 0;
        var entries: i64 = 0;
        var depth: u16 = 0;
        if sp == 0 {
            node_len = root_node.len;
            if node_len < 12 || rd_u16_le(root_node, 0) != 0xF30A { return false; }
            entries = rd_u16_le(root_node, 2) as i64;
            depth = rd_u16_le(root_node, 6);
        } else {
            node_len = fs.block_size as i64;
            if node_len > 4096 { return false; }
            if hv_backend::blk_pread_raw(fs.fd, ffi::slice_ptr(blk_buf[..]), fs.block_size, fs.part_off + frame_blk[sp] * fs.block_size) < 0 {
                return false;
            }
            if node_len < 12 || rd_u16_le(blk_buf[..], 0) != 0xF30A { return false; }
            entries = rd_u16_le(blk_buf[..], 2) as i64;
            depth = rd_u16_le(blk_buf[..], 6);
        }

        if depth == 0 {
            for i in entries {
                let o = 12 + i * 12;
                if o + 12 > node_len { break; }
                let ee_block = if sp == 0 { rd_u32_le(root_node, o) as u64 } else { rd_u32_le(blk_buf[..], o) as u64 };
                var ee_len = if sp == 0 { rd_u16_le(root_node, o + 4) as u64 } else { rd_u16_le(blk_buf[..], o + 4) as u64 };
                let uninit = ee_len > 32768;
                if uninit { ee_len -= 32768; }
                let ee_start_hi = if sp == 0 { rd_u16_le(root_node, o + 6) as u64 } else { rd_u16_le(blk_buf[..], o + 6) as u64 };
                let ee_start_lo = if sp == 0 { rd_u32_le(root_node, o + 8) as u64 } else { rd_u32_le(blk_buf[..], o + 8) as u64 };
                let pblk = ee_start_lo | (ee_start_hi << 32);
                let dst_off = ee_block * fs.block_size;
                if dst_off >= file_size { continue; }
                var byte_len = ee_len * fs.block_size;
                if dst_off + byte_len > file_size { byte_len = file_size - dst_off; }
                if !uninit && byte_len > 0 {
                    if hv_backend::blk_pread_raw(fs.fd, ffi::slice_ptr(out[(dst_off as i64)..]), byte_len, fs.part_off + pblk * fs.block_size) < 0 {
                        return false;
                    }
                }
            }
            sp -= 1;
            continue;
        }

        let idx = frame_idx[sp];
        if idx >= entries {
            sp -= 1;
            continue;
        }
        let o = 12 + idx * 12;
        frame_idx[sp] = idx + 1;
        if o + 12 > node_len {
            sp -= 1;
            continue;
        }
        let leaf_lo = if sp == 0 { rd_u32_le(root_node, o + 4) as u64 } else { rd_u32_le(blk_buf[..], o + 4) as u64 };
        let leaf_hi = if sp == 0 { rd_u16_le(root_node, o + 8) as u64 } else { rd_u16_le(blk_buf[..], o + 8) as u64 };
        let pblk = leaf_lo | (leaf_hi << 32);
        if sp + 1 >= 6 { return false; }
        sp += 1;
        frame_blk[sp] = pblk;
        frame_idx[sp] = 0;
    }
    return true;
}

fn ext4_read_file_data(fs: const Ext4Fs&, ino_raw: const u8[:], max_bytes: u64, out: u8[>..]&) -> bool {
    out.clear();
    if ino_raw.len < 128 { return false; }
    let mode = rd_u16_le(ino_raw, 0);
    let sz_lo = rd_u32_le(ino_raw, 4) as u64;
    let sz_hi = if (mode & 0xF000) == 0x8000 { rd_u32_le(ino_raw, 108) as u64 } else { 0 };
    let fsize = sz_lo | (sz_hi << 32);
    if fsize > max_bytes { return false; }
    let flags = rd_u32_le(ino_raw, 32);

    // Inline fast symlink (<= 60 bytes stored directly in i_block[0..60])
    if (mode & 0xF000) == 0xA000 && fsize <= 60 {
        out.append(ino_raw[40..(40 + (fsize as i64))]);
        return true;
    }

    out.resize(fsize as i64, 0);
    if fsize == 0 { return true; }
    if (flags & 0x80000) != 0 {
        return ext4_read_extent_node(fs, ino_raw[40..100], fsize, out);
    }
    // Classic 12 direct blocks fallback
    for bi in 12 {
        let pblk = rd_u32_le(ino_raw, 40 + bi * 4) as u64;
        let dst_off = (bi as u64) * fs.block_size;
        if dst_off >= fsize { break; }
        let take = if fsize - dst_off < fs.block_size { fsize - dst_off } else { fs.block_size };
        if pblk > 0 {
            if hv_backend::blk_pread_raw(fs.fd, ffi::slice_ptr(out[(dst_off as i64)..]), take, fs.part_off + pblk * fs.block_size) < 0 {
                return false;
            }
        }
    }
    return true;
}

fn ext4_lookup_in_dir(fs: const Ext4Fs&, dir_ino: u32, want: const u8[:], prefix_mode: bool, matched_name: u8[>..]&) -> u32 {
    matched_name.clear();
    var di: u8[>..] = [];
    if !ext4_read_inode(fs, dir_ino, di) { return 0; }
    var data: u8[>..] = [];
    if !ext4_read_file_data(fs, di[..], 4194304, data) { return 0; }
    var pos: i64 = 0;
    var best_ino: u32 = 0;
    while pos + 8 <= data.len {
        let ino = rd_u32_le(data[..], pos);
        let rec_len = rd_u16_le(data[..], pos + 4) as i64;
        let name_len = data[pos + 6] as i64;
        if rec_len < 8 || pos + rec_len > data.len { break; }
        if ino != 0 && name_len > 0 && pos + 8 + name_len <= data.len {
            let nm = data[(pos + 8)..(pos + 8 + name_len)];
            if !prefix_mode {
                if nm == want {
                    matched_name.append(nm);
                    return ino;
                }
            } else if nm.len >= want.len && nm[..want.len] == want {
                best_ino = ino;
                matched_name.clear();
                matched_name.append(nm);
            }
        }
        pos += rec_len;
    }
    return best_ino;
}

fn ext4_resolve_path(fs: const Ext4Fs&, base_ino: u32, path: const u8[:]) -> u32 {
    if path.len == 0 { return 0; }
    var cur_path: u8[>..] = [];
    cur_path.append(path);
    var start_ino = base_ino;
    var tmp_nm: u8[>..] = [];

    for _ in 16 {
        if cur_path.len == 0 { return 0; }
        var cur = if cur_path[0] == '/' { 2 as u32 } else { start_ino };
        var pos: i64 = if cur_path[0] == '/' { 1 } else { 0 };
        var followed = false;
        while pos < cur_path.len {
            while pos < cur_path.len && cur_path[pos] == '/' { pos += 1; }
            if pos >= cur_path.len { break; }
            var end = pos;
            while end < cur_path.len && cur_path[end] != '/' { end += 1; }
            let comp = cur_path[pos..end];
            pos = end;
            let parent = cur;
            cur = ext4_lookup_in_dir(fs, cur, comp, false, tmp_nm);
            if cur == 0 { return 0; }
            var raw_i: u8[>..] = [];
            if !ext4_read_inode(fs, cur, raw_i) { return 0; }
            let mode = rd_u16_le(raw_i[..], 0);
            if (mode & 0xF000) == 0xA000 {
                var target: u8[>..] = [];
                if !ext4_read_file_data(fs, raw_i[..], 4096, target) { return 0; }
                var next_p: u8[>..] = [];
                next_p.append(target[..]);
                if pos < cur_path.len {
                    next_p.append(cur_path[pos..]);
                }
                cur_path.clear();
                cur_path.append(next_p[..]);
                start_ino = parent;
                followed = true;
                break;
            }
        }
        if !followed { return cur; }
    }
    return 0;
}

fn ext4_has_kernel_in(fs: const Ext4Fs&, dir_ino: u32) -> bool {
    var nm: u8[>..] = [];
    if ext4_resolve_path(fs, dir_ino, "vmlinuz") != 0 { return true; }
    return ext4_lookup_in_dir(fs, dir_ino, "vmlinuz-", true, nm) != 0;
}

fn find_ext4_boot_partition(fd: i32, fs_out: Ext4Fs&, boot_dir_ino_out: u32&) -> bool {
    boot_dir_ino_out = 2;
    // Check raw unpartitioned ext4 first
    var raw_fs = Ext4Fs {};
    if ext4_mount(fd, 0, raw_fs) {
        let b = ext4_resolve_path(raw_fs, 2, "/boot");
        if b != 0 && ext4_has_kernel_in(raw_fs, b) {
            fs_out = raw_fs; boot_dir_ino_out = b; return true;
        }
        if ext4_has_kernel_in(raw_fs, 2) {
            fs_out = raw_fs; boot_dir_ino_out = 2; return true;
        }
    }
    // Parse GPT header at LBA 1 (offset 512)
    var gpt: u8[92] = [0; 92];
    if hv_backend::blk_pread_raw(fd, ffi::slice_ptr(gpt[..]), 92, 512) < 0 { return false; }
    if gpt[0..8] != "EFI PART" { return false; }
    let part_lba = rd_u64_le(gpt[..], 72);
    let num_parts = rd_u32_le(gpt[..], 80);
    let entry_sz = rd_u32_le(gpt[..], 84);
    if entry_sz < 128 || entry_sz > 512 || num_parts == 0 || num_parts > 128 { return false; }

    var ent: u8[128] = [0; 128];
    var fallback_off: u64 = 0;
    var has_fallback = false;
    for i in num_parts {
        let eoff = part_lba * 512 + (i as u64) * (entry_sz as u64);
        if hv_backend::blk_pread_raw(fd, ffi::slice_ptr(ent[..]), 128, eoff) < 0 { break; }
        let first_lba = rd_u64_le(ent[..], 32);
        let last_lba = rd_u64_le(ent[..], 40);
        if first_lba == 0 || last_lba <= first_lba { continue; }
        var cand = Ext4Fs {};
        if ext4_mount(fd, first_lba * 512, cand) {
            // 1. Check /boot inside this ext4 partition (standard root partition)
            let b = ext4_resolve_path(cand, 2, "/boot");
            if b != 0 && ext4_has_kernel_in(cand, b) {
                fs_out = cand; boot_dir_ino_out = b; return true;
            }
            // 2. Check root / of this ext4 partition (Ubuntu 24.04 dedicated BOOT partition!)
            if ext4_has_kernel_in(cand, 2) {
                fs_out = cand; boot_dir_ino_out = 2; return true;
            }
            if !has_fallback { fallback_off = first_lba * 512; has_fallback = true; }
        }
    }
    if has_fallback && ext4_mount(fd, fallback_off, fs_out) {
        let b = ext4_resolve_path(fs_out, 2, "/boot");
        boot_dir_ino_out = if b != 0 { b } else { 2 };
        return true;
    }
    return false;
}

fn extract_boot_artifacts(disk_raw: const u8[:], out_dir: const u8[:], k_out: u8[>..]&, rd_out: u8[>..]&, err_out: u8[>..]&) -> bool {
    k_out.clear(); rd_out.clear(); err_out.clear();
    var cp: u8[>..] = [];
    hv_backend::cstr_buf(disk_raw, cp);
    let fd = hv_backend::blk_open_raw(ffi::slice_ptr(cp[..]), 0);
    if fd < 0 { err_out.append("raw disk not found"); return false; }
    defer { hv_backend::fd_close(fd as i32); }

    var fs = Ext4Fs {};
    var boot_ino: u32 = 2;
    if !find_ext4_boot_partition(fd as i32, fs, boot_ino) {
        err_out.append("no ext4 boot/root partition found in disk image");
        return false;
    }
    let _ = os::make_dir_all(out_dir);

    var knm: u8[>..] = [];
    var k_ino = ext4_resolve_path(fs, boot_ino, "vmlinuz");
    if k_ino == 0 {
        k_ino = ext4_lookup_in_dir(fs, boot_ino, "vmlinuz-", true, knm);
    }
    if k_ino == 0 { err_out.append("no vmlinuz kernel found in ext4 boot directory"); return false; }

    var k_raw_i: u8[>..] = [];
    var k_bytes: u8[>..] = [];
    if !ext4_read_inode(fs, k_ino, k_raw_i) || !ext4_read_file_data(fs, k_raw_i[..], 134217728, k_bytes) || k_bytes.len < 64 {
        err_out.append("failed reading kernel image from ext4");
        return false;
    }
    let kp = str(out_dir, "/vmlinuz");
    if !os::write_file(kp[..], k_bytes[..]) { err_out.append("failed writing extracted vmlinuz"); return false; }
    k_out.append(kp[..]);

    var rnm: u8[>..] = [];
    var r_ino = ext4_resolve_path(fs, boot_ino, "initrd.img");
    if r_ino == 0 {
        r_ino = ext4_lookup_in_dir(fs, boot_ino, "initrd.img-", true, rnm);
    }
    if r_ino != 0 {
        var r_raw_i: u8[>..] = [];
        var r_bytes: u8[>..] = [];
        if ext4_read_inode(fs, r_ino, r_raw_i) && ext4_read_file_data(fs, r_raw_i[..], 268435456, r_bytes) && r_bytes.len > 0 {
            let rp = str(out_dir, "/initrd.img");
            if os::write_file(rp[..], r_bytes[..]) {
                rd_out.append(rp[..]);
            }
        }
    }
    return true;
}

// 6. Pure-K SVR4 `newc` CPIO Overlay Generator (concatenates cleanly onto any Linux initrd.img!)
fn push_hex8(out: u8[>..]&, v: u32) {
    let hex = "0123456789ABCDEF";
    for i in 8 {
        let sh = ((7 - i) * 4) as u32;
        out.push(hex[((v >> sh) & 0xF) as i64]);
    }
}

fn cpio_pad4(out: u8[>..]&) {
    while (out.len % 4) != 0 { out.push(0); }
}

fn cpio_add_entry(out: u8[>..]&, ino: u32, mode: u32, name: const u8[:], data: const u8[:]) {
    out.append("070701");
    push_hex8(out, ino);
    push_hex8(out, mode);
    push_hex8(out, 0); // uid
    push_hex8(out, 0); // gid
    push_hex8(out, 1); // nlink
    push_hex8(out, 0); // mtime
    push_hex8(out, data.len as u32);
    push_hex8(out, 0); push_hex8(out, 0); // dev
    push_hex8(out, 0); push_hex8(out, 0); // rdev
    push_hex8(out, (name.len + 1) as u32);
    push_hex8(out, 0); // check
    out.append(name);
    out.push(0);
    cpio_pad4(out);
    if data.len > 0 {
        out.append(data);
        cpio_pad4(out);
    }
}

fn make_agent_initrd_overlay(agent_bin_path: const u8[:], base_initrd: const u8[:], out_path: const u8[:], err_out: u8[>..]&) -> bool {
    err_out.clear();
    var agent_bytes: u8[>..] = [];
    if !os::read_file(agent_bin_path, agent_bytes) || agent_bytes.len < 64 {
        err_out.append("failed reading kvmm-agent binary");
        return false;
    }
    var out: u8[>..] = [];
    if base_initrd.len > 0 {
        if !os::read_file(base_initrd, out) || out.len == 0 {
            err_out.append("failed reading base initrd");
            return false;
        }
        cpio_pad4(out);
    }

    var hook_script: u8[>..] = [];
    hook_script.append("#!/bin/sh\n");
    hook_script.append("mount -o remount,rw /root 2>/dev/null || true\n");
    hook_script.append("mkdir -p /root/usr/local/bin /root/etc/systemd/system /root/etc/systemd/system/sysinit.target.wants /root/etc/systemd/system/multi-user.target.wants\n");
    hook_script.append("cp /usr/local/bin/kvmm-agent /root/usr/local/bin/kvmm-agent\n");
    hook_script.append("chmod 0755 /root/usr/local/bin/kvmm-agent\n");
    hook_script.append("cat > /root/etc/systemd/system/kvmm-agent.service <<'EOF'\n");
    hook_script.append("[Unit]\nDescription=KVMM Pure-K Vsock Agent\nDefaultDependencies=no\nAfter=local-fs.target\n[Service]\nStandardOutput=journal+console\nStandardError=journal+console\nExecStartPre=-/sbin/modprobe vsock\nExecStartPre=-/sbin/modprobe vmw_vsock_virtio_transport\nExecStartPre=-/sbin/modprobe virtiofs\nExecStart=/usr/local/bin/kvmm-agent\nRestart=always\nRestartSec=1\n[Install]\nWantedBy=sysinit.target\nEOF\n");
    hook_script.append("ln -sf /etc/systemd/system/kvmm-agent.service /root/etc/systemd/system/sysinit.target.wants/kvmm-agent.service\n");
    hook_script.append("ln -sf /etc/systemd/system/kvmm-agent.service /root/etc/systemd/system/multi-user.target.wants/kvmm-agent.service\n");
    hook_script.append("exit 0\n");

    var param_conf: u8[>..] = [];
    param_conf.append("if [ -d /root/etc ] && [ ! -f /run/kvmm-agent-injected ]; then\n");
    param_conf.append("  mkdir -p /run && touch /run/kvmm-agent-injected\n");
    param_conf.append("  /scripts/init-bottom/kvmm-agent || true\n");
    param_conf.append("fi\n");

    var empty: u8[0] = [];
    cpio_add_entry(out, 1001, 0x41ED, "usr", empty[..]);
    cpio_add_entry(out, 1002, 0x41ED, "usr/local", empty[..]);
    cpio_add_entry(out, 1003, 0x41ED, "usr/local/bin", empty[..]);
    cpio_add_entry(out, 1004, 0x81ED, "usr/local/bin/kvmm-agent", agent_bytes[..]);
    cpio_add_entry(out, 1005, 0x41ED, "scripts", empty[..]);
    cpio_add_entry(out, 1006, 0x41ED, "scripts/init-bottom", empty[..]);
    cpio_add_entry(out, 1007, 0x81ED, "scripts/init-bottom/kvmm-agent", hook_script[..]);
    cpio_add_entry(out, 1008, 0x41ED, "conf", empty[..]);
    cpio_add_entry(out, 1009, 0x81A4, "conf/param.conf", param_conf[..]);
    cpio_add_entry(out, 0, 0, "TRAILER!!!", empty[..]);
    // Pad trailer to 512-byte boundary as Linux initramfs expects
    while (out.len % 512) != 0 { out.push(0); }

    if !os::write_file(out_path, out[..]) {
        err_out.append("failed writing agent-injected initrd");
        return false;
    }
    return true;
}
