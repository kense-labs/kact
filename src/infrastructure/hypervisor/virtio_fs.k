// Infrastructure Layer: Pure-K Virtio-FS (Device ID 26, FUSE 7.31) Host Directory Sharing.
// Confines every guest path strictly under the shared host directory using `openat` + `O_NOFOLLOW`
// + SMT-verified `disk_img_ctx::is_safe_fs_name` (blocks `../` and host symlink escapes fail-closed).

namespace virtio_fs;

import std;
import os;
import ffi;
import src.domain.hypervisor.disk_image;
import .hv_backend;

const FUSE_LOOKUP: u32 = 1;
const FUSE_FORGET: u32 = 2;
const FUSE_GETATTR: u32 = 3;
const FUSE_SETATTR: u32 = 4;
const FUSE_MKDIR: u32 = 9;
const FUSE_UNLINK: u32 = 10;
const FUSE_RMDIR: u32 = 11;
const FUSE_RENAME: u32 = 12;
const FUSE_OPEN: u32 = 14;
const FUSE_READ: u32 = 15;
const FUSE_WRITE: u32 = 16;
const FUSE_STATFS: u32 = 17;
const FUSE_RELEASE: u32 = 18;
const FUSE_FLUSH: u32 = 25;
const FUSE_INIT: u32 = 26;
const FUSE_OPENDIR: u32 = 27;
const FUSE_READDIR: u32 = 28;
const FUSE_RELEASEDIR: u32 = 29;
const FUSE_ACCESS: u32 = 34;
const FUSE_CREATE: u32 = 35;
const FUSE_BATCH_FORGET: u32 = 42;
const FUSE_READDIRPLUS: u32 = 44;
const FUSE_RENAME2: u32 = 45;

const ENOENT: i32 = 2;
const EIO: i32 = 5;
const EBADF: i32 = 9;
const EACCES: i32 = 13;
const EEXIST: i32 = 17;
const EINVAL: i32 = 22;
const EROFS: i32 = 30;
const ENOSYS: i32 = 38;

const MAX_NODES: i64 = 256;
const MAX_HANDLES: i64 = 64;

struct FsNode {
    active: bool = false,
    nodeid: u64 = 0,
    parent_id: u64 = 0,
    dir_fd: i32 = -1,    // valid if directory
    is_dir: bool = false,
    name: u8[..255] = "",
}

struct FsHandle {
    active: bool = false,
    fh: u64 = 0,
    fd: i32 = -1,
    is_dir: bool = false,
}

struct VirtioFsState {
    active: bool = false,
    read_only: bool = false,
    tag: u8[..35] = "",
    root_fd: i32 = -1,
    next_nodeid: u64 = 2,
    next_fh: u64 = 1,
    nodes: FsNode[256] = [FsNode {}; 256],
    handles: FsHandle[64] = [FsHandle {}; 64],
}

fn rd32(b: const u8[:], o: i64) -> u32 {
    if o < 0 || o + 4 > b.len { return 0; }
    return (b[o] as u32) | ((b[o + 1] as u32) << 8) | ((b[o + 2] as u32) << 16) | ((b[o + 3] as u32) << 24);
}

fn rd64(b: const u8[:], o: i64) -> u64 {
    return (rd32(b, o) as u64) | ((rd32(b, o + 4) as u64) << 32);
}

fn wr32(b: u8[:], o: i64, v: u32) {
    if o < 0 || o + 4 > b.len { return; }
    b[o] = (v & 0xFF) as u8;
    b[o + 1] = ((v >> 8) & 0xFF) as u8;
    b[o + 2] = ((v >> 16) & 0xFF) as u8;
    b[o + 3] = ((v >> 24) & 0xFF) as u8;
}

fn wr64(b: u8[:], o: i64, v: u64) {
    wr32(b, o, (v & 0xFFFFFFFF) as u32);
    wr32(b, o + 4, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn push_u32(b: u8[>..]&, v: u32) {
    b.push((v & 0xFF) as u8);
    b.push(((v >> 8) & 0xFF) as u8);
    b.push(((v >> 16) & 0xFF) as u8);
    b.push(((v >> 24) & 0xFF) as u8);
}

fn push_u64(b: u8[>..]&, v: u64) {
    push_u32(b, (v & 0xFFFFFFFF) as u32);
    push_u32(b, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn init_share(st: VirtioFsState&, tag: const u8[:], host_dir: const u8[:], read_only: bool) -> bool {
    st.active = false;
    st.read_only = read_only;
    st.next_nodeid = 2;
    st.next_fh = 1;
    for i in MAX_NODES { st.nodes[i] = FsNode {}; }
    for i in MAX_HANDLES { st.handles[i] = FsHandle {}; }
    if tag.len == 0 || host_dir.len == 0 { return false; }

    var hp: u8[>..] = [];
    hv_backend::cstr_buf(host_dir, hp);
    let rfd = hv_backend::fs_open_dir_raw(ffi::slice_ptr(hp[..]));
    if rfd < 0 { return false; }

    st.root_fd = rfd as i32;
    st.tag = "";
    let tn = min(tag.len, 35);
    for i in tn { st.tag.push(tag[i]); }
    st.nodes[0] = FsNode { active: true, nodeid: 1, parent_id: 1, dir_fd: st.root_fd, is_dir: true, name: "" };
    st.active = true;
    return true;
}

fn close_share(st: VirtioFsState&) {
    for i in MAX_HANDLES {
        if st.handles[i].active && st.handles[i].fd >= 0 {
            hv_backend::fd_close(st.handles[i].fd);
            st.handles[i] = FsHandle {};
        }
    }
    for i in 1..MAX_NODES {
        if st.nodes[i].active && st.nodes[i].dir_fd >= 0 {
            hv_backend::fd_close(st.nodes[i].dir_fd);
            st.nodes[i] = FsNode {};
        }
    }
    if st.root_fd >= 0 { hv_backend::fd_close(st.root_fd); st.root_fd = -1; }
    st.active = false;
}

fn find_node(st: const VirtioFsState&, nid: u64) -> i64 {
    for i in MAX_NODES {
        if st.nodes[i].active && st.nodes[i].nodeid == nid { return i; }
    }
    return -1;
}

fn find_child_node(st: const VirtioFsState&, parent_id: u64, name: const u8[:]) -> i64 {
    for i in 1..MAX_NODES {
        if st.nodes[i].active && st.nodes[i].parent_id == parent_id && st.nodes[i].name[..] == name {
            return i;
        }
    }
    return -1;
}

fn alloc_node(st: VirtioFsState&, parent_id: u64, name: const u8[:], is_dir: bool, dir_fd: i32) -> i64 {
    let ex = find_child_node(st, parent_id, name);
    if ex >= 0 {
        if dir_fd >= 0 { hv_backend::fd_close(dir_fd); }
        return ex;
    }
    for i in 1..MAX_NODES {
        if !st.nodes[i].active {
            let nid = st.next_nodeid;
            st.next_nodeid += 1;
            var nm: u8[..255] = "";
            let n = min(name.len, 255);
            for k in n { nm.push(name[k]); }
            st.nodes[i] = FsNode { active: true, nodeid: nid, parent_id: parent_id, dir_fd: dir_fd, is_dir: is_dir, name: nm };
            return i;
        }
    }
    if dir_fd >= 0 { hv_backend::fd_close(dir_fd); }
    return -1;
}

fn find_handle(st: const VirtioFsState&, fh: u64) -> i64 {
    for i in MAX_HANDLES {
        if st.handles[i].active && st.handles[i].fh == fh { return i; }
    }
    return -1;
}

fn alloc_handle(st: VirtioFsState&, fd: i32, is_dir: bool) -> u64 {
    for i in MAX_HANDLES {
        if !st.handles[i].active {
            let fh = st.next_fh;
            st.next_fh += 1;
            st.handles[i] = FsHandle { active: true, fh: fh, fd: fd, is_dir: is_dir };
            return fh;
        }
    }
    hv_backend::fd_close(fd);
    return 0;
}

fn write_fuse_attr(out: u8[>..]&, st8: const u8[:], nodeid: u64) {
    let sz = rd64(st8, 8);
    let blks = rd64(st8, 16);
    let mode = rd64(st8, 24) as u32;
    let nlink = rd64(st8, 32) as u32;
    let mtime = rd64(st8, 56);
    push_u64(out, nodeid); // ino
    push_u64(out, sz);     // size
    push_u64(out, blks);   // blocks
    push_u64(out, mtime);  // atime
    push_u64(out, mtime);  // mtime
    push_u64(out, mtime);  // ctime
    push_u32(out, 0); push_u32(out, 0); push_u32(out, 0); // nsecs
    push_u32(out, mode);
    push_u32(out, if nlink > 0 { nlink } else { 1 });
    push_u32(out, 0); // uid (map root inside guest for seamless build permissions)
    push_u32(out, 0); // gid
    push_u32(out, 0); // rdev
    push_u32(out, 4096); // blksize
    push_u32(out, 0); // flags
}

fn finish_fuse_reply(unique: u64, err_neg: i32, payload: const u8[:], out: u8[>..]&) {
    out.clear();
    let total = (16 + payload.len) as u32;
    push_u32(out, total);
    push_u32(out, err_neg as u32);
    push_u64(out, unique);
    if payload.len > 0 { out.append(payload); }
}

fn extract_cstr(b: const u8[:], start: i64) -> const u8[:] {
    if start < 0 || start >= b.len { return ""; }
    var end = start;
    while end < b.len && b[end] != 0 { end += 1; }
    return b[start..end];
}

fn handle_fuse_request(st: VirtioFsState&, req: const u8[:], resp_out: u8[>..]&) {
    resp_out.clear();
    if req.len < 40 { return; }
    let opcode = rd32(req, 4);
    let unique = rd64(req, 8);
    let nodeid = rd64(req, 16);
    var pay: u8[>..] = [];

    if opcode == FUSE_INIT {
        push_u32(pay, 7);      // major
        push_u32(pay, 31);     // minor
        push_u32(pay, 131072); // max_readahead
        push_u32(pay, 0);      // flags
        push_u32(pay, 16 | (12 << 16)); // max_background | congestion_threshold
        push_u32(pay, 65536);  // max_write
        push_u32(pay, 1);      // time_gran
        for _ in 36 { pay.push(0); }
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_FORGET || opcode == FUSE_BATCH_FORGET {
        return; // No reply per FUSE spec
    }

    if !st.active {
        finish_fuse_reply(unique, -EIO, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_LOOKUP {
        let pidx = find_node(st, nodeid);
        let name = extract_cstr(req, 40);
        if pidx < 0 || !st.nodes[pidx].is_dir || !disk_img_ctx::is_safe_fs_name(name) {
            finish_fuse_reply(unique, -ENOENT, pay[..], resp_out);
            return;
        }
        var nc: u8[>..] = [];
        hv_backend::cstr_buf(name, nc);
        var st8: u8[64] = [0; 64];
        if hv_backend::fs_stat_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), ffi::slice_ptr(st8[..])) != 0 {
            finish_fuse_reply(unique, -ENOENT, pay[..], resp_out);
            return;
        }
        let mode = rd64(st8[..], 24) as u32;
        let is_dir = (mode & 0xF000) == 0x4000;
        var dfd: i32 = -1;
        if is_dir {
            let f = hv_backend::fs_open_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), 0, 0);
            if f >= 0 { dfd = f as i32; }
        }
        let cidx = alloc_node(st, nodeid, name, is_dir, dfd);
        if cidx < 0 {
            finish_fuse_reply(unique, -EIO, pay[..], resp_out);
            return;
        }
        push_u64(pay, st.nodes[cidx].nodeid); // nodeid
        push_u64(pay, 1);                     // generation
        push_u64(pay, 1); push_u64(pay, 1);   // entry_valid, attr_valid
        push_u32(pay, 0); push_u32(pay, 0);   // nsecs
        write_fuse_attr(pay, st8[..], st.nodes[cidx].nodeid);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_GETATTR {
        let nidx = find_node(st, nodeid);
        if nidx < 0 { finish_fuse_reply(unique, -ENOENT, pay[..], resp_out); return; }
        var st8: u8[64] = [0; 64];
        var rc: i64 = -1;
        if st.nodes[nidx].is_dir && st.nodes[nidx].dir_fd >= 0 {
            rc = hv_backend::fs_stat_fd_raw(st.nodes[nidx].dir_fd, ffi::slice_ptr(st8[..]));
        } else {
            let pidx = find_node(st, st.nodes[nidx].parent_id);
            if pidx >= 0 && st.nodes[pidx].dir_fd >= 0 {
                var nc: u8[>..] = [];
                hv_backend::cstr_buf(st.nodes[nidx].name[..], nc);
                rc = hv_backend::fs_stat_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), ffi::slice_ptr(st8[..]));
            }
        }
        if rc != 0 { finish_fuse_reply(unique, -ENOENT, pay[..], resp_out); return; }
        push_u64(pay, 1); push_u32(pay, 0); push_u32(pay, 0);
        write_fuse_attr(pay, st8[..], nodeid);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_OPEN || opcode == FUSE_OPENDIR {
        let nidx = find_node(st, nodeid);
        if nidx < 0 { finish_fuse_reply(unique, -ENOENT, pay[..], resp_out); return; }
        var fd: i64 = -1;
        if opcode == FUSE_OPENDIR {
            if !st.nodes[nidx].is_dir || st.nodes[nidx].dir_fd < 0 {
                finish_fuse_reply(unique, -EINVAL, pay[..], resp_out); return;
            }
            fd = hv_backend::fs_open_at_raw(st.nodes[nidx].dir_fd, ffi::slice_ptr(".\0"), 0, 0);
        } else {
            let flags = if req.len >= 44 { rd32(req, 40) as i32 } else { 0 };
            if st.read_only && ((flags & 3) != 0 || (flags & 0x240) != 0) {
                finish_fuse_reply(unique, -EROFS, pay[..], resp_out); return;
            }
            let pidx = find_node(st, st.nodes[nidx].parent_id);
            if pidx < 0 || st.nodes[pidx].dir_fd < 0 {
                finish_fuse_reply(unique, -ENOENT, pay[..], resp_out); return;
            }
            var nc: u8[>..] = [];
            hv_backend::cstr_buf(st.nodes[nidx].name[..], nc);
            fd = hv_backend::fs_open_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), flags, 0644);
        }
        if fd < 0 { finish_fuse_reply(unique, (fd as i32), pay[..], resp_out); return; }
        let fh = alloc_handle(st, fd as i32, opcode == FUSE_OPENDIR);
        if fh == 0 { finish_fuse_reply(unique, -EIO, pay[..], resp_out); return; }
        push_u64(pay, fh); push_u32(pay, 0); push_u32(pay, 0);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_CREATE && req.len >= 56 {
        if st.read_only { finish_fuse_reply(unique, -EROFS, pay[..], resp_out); return; }
        let pidx = find_node(st, nodeid);
        let flags = rd32(req, 40) as i32;
        let mode = rd32(req, 44);
        let name = extract_cstr(req, 56);
        if pidx < 0 || !st.nodes[pidx].is_dir || !disk_img_ctx::is_safe_fs_name(name) {
            finish_fuse_reply(unique, -EINVAL, pay[..], resp_out); return;
        }
        var nc: u8[>..] = [];
        hv_backend::cstr_buf(name, nc);
        let open_flags = (flags & ~3) | 2 | 0x40; // O_RDWR | O_CREAT (clear O_ACCMODE bits before setting O_RDWR)
        let fd = hv_backend::fs_open_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), open_flags, mode);
        if fd < 0 { finish_fuse_reply(unique, fd as i32, pay[..], resp_out); return; }
        var st8: u8[64] = [0; 64];
        let _ = hv_backend::fs_stat_fd_raw(fd as i32, ffi::slice_ptr(st8[..]));
        let cidx = alloc_node(st, nodeid, name, false, -1);
        let fh = alloc_handle(st, fd as i32, false);
        if cidx < 0 || fh == 0 { finish_fuse_reply(unique, -EIO, pay[..], resp_out); return; }
        push_u64(pay, st.nodes[cidx].nodeid); push_u64(pay, 1);
        push_u64(pay, 1); push_u64(pay, 1); push_u32(pay, 0); push_u32(pay, 0);
        write_fuse_attr(pay, st8[..], st.nodes[cidx].nodeid);
        push_u64(pay, fh); push_u32(pay, 0); push_u32(pay, 0);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_READ && req.len >= 60 {
        let fh = rd64(req, 40);
        let off = rd64(req, 48);
        let sz = rd32(req, 56);
        let hidx = find_handle(st, fh);
        if hidx < 0 { finish_fuse_reply(unique, -EBADF, pay[..], resp_out); return; }
        let take = if sz > 65536 { 65536 as u64 } else { sz as u64 };
        let fsz = hv_backend::blk_size_raw(st.handles[hidx].fd);
        if fsz < 0 || off >= (fsz as u64) {
            finish_fuse_reply(unique, 0, pay[..], resp_out);
            return;
        }
        let avail = (fsz as u64) - off;
        let to_read = if take < avail { take } else { avail };
        pay.resize(to_read as i64, 0);
        if to_read > 0 && hv_backend::blk_pread_raw(st.handles[hidx].fd, ffi::slice_ptr(pay[..]), to_read, off) < 0 {
            pay.clear();
            finish_fuse_reply(unique, -EIO, pay[..], resp_out);
            return;
        }
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_WRITE && req.len >= 80 {
        if st.read_only { finish_fuse_reply(unique, -EROFS, pay[..], resp_out); return; }
        let fh = rd64(req, 40);
        let off = rd64(req, 48);
        let sz = rd32(req, 56) as i64;
        let hidx = find_handle(st, fh);
        if hidx < 0 || 80 + sz > req.len { finish_fuse_reply(unique, -EBADF, pay[..], resp_out); return; }
        let w = hv_backend::blk_pwrite_raw(st.handles[hidx].fd, ffi::slice_ptr(req[80..(80 + sz)]), sz as u64, off);
        if w < 0 { finish_fuse_reply(unique, -EIO, pay[..], resp_out); return; }
        push_u32(pay, w as u32); push_u32(pay, 0);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_READDIR && req.len >= 60 {
        let fh = rd64(req, 40);
        let off = rd64(req, 48);
        let max_sz = rd32(req, 56) as i64;
        let hidx = find_handle(st, fh);
        if hidx < 0 { finish_fuse_reply(unique, -EBADF, pay[..], resp_out); return; }
        var raw: u8[16384] = [0; 16384];
        let n = hv_backend::fs_list_dir_fd_raw(st.handles[hidx].fd, ffi::slice_ptr(raw[..]), 16384);
        if n < 0 { finish_fuse_reply(unique, -EIO, pay[..], resp_out); return; }
        var pos: i64 = 0;
        var ent_i: u64 = 0;
        while pos < n {
            let dtype = raw[pos] as u32;
            pos += 1;
            var end = pos;
            while end < n && raw[end] != 0 { end += 1; }
            let nm = raw[pos..end];
            pos = end + 1;
            ent_i += 1;
            if ent_i <= off { continue; }
            let rec_sz = 24 + ((nm.len + 7) / 8) * 8;
            if pay.len + rec_sz > max_sz { break; }
            push_u64(pay, 1000 + ent_i); // ino
            push_u64(pay, ent_i);        // next offset
            push_u32(pay, nm.len as u32);
            push_u32(pay, dtype);
            pay.append(nm);
            while (pay.len % 8) != 0 { pay.push(0); }
        }
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_RELEASE || opcode == FUSE_RELEASEDIR {
        if req.len >= 48 {
            let fh = rd64(req, 40);
            let hidx = find_handle(st, fh);
            if hidx >= 0 {
                hv_backend::fd_close(st.handles[hidx].fd);
                st.handles[hidx] = FsHandle {};
            }
        }
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_FLUSH || opcode == FUSE_ACCESS {
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_SETATTR && req.len >= 88 {
        if st.read_only { finish_fuse_reply(unique, -EROFS, pay[..], resp_out); return; }
        let valid = rd32(req, 40);
        let new_sz = rd64(req, 56);
        let nidx = find_node(st, nodeid);
        if nidx < 0 { finish_fuse_reply(unique, -ENOENT, pay[..], resp_out); return; }
        if (valid & 8) != 0 && !st.nodes[nidx].is_dir {
            let pidx = find_node(st, st.nodes[nidx].parent_id);
            if pidx >= 0 {
                var nc: u8[>..] = [];
                hv_backend::cstr_buf(st.nodes[nidx].name[..], nc);
                let fd = hv_backend::fs_open_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), 2, 0644);
                if fd >= 0 {
                    let _ = hv_backend::fs_truncate_fd_raw(fd as i32, new_sz);
                    hv_backend::fd_close(fd as i32);
                }
            }
        }
        var st8: u8[64] = [0; 64];
        let pidx = find_node(st, st.nodes[nidx].parent_id);
        if st.nodes[nidx].is_dir {
            let _ = hv_backend::fs_stat_fd_raw(st.nodes[nidx].dir_fd, ffi::slice_ptr(st8[..]));
        } else if pidx >= 0 {
            var nc: u8[>..] = [];
            hv_backend::cstr_buf(st.nodes[nidx].name[..], nc);
            let _ = hv_backend::fs_stat_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), ffi::slice_ptr(st8[..]));
        }
        push_u64(pay, 1); push_u32(pay, 0); push_u32(pay, 0);
        write_fuse_attr(pay, st8[..], nodeid);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_MKDIR && req.len >= 48 {
        if st.read_only { finish_fuse_reply(unique, -EROFS, pay[..], resp_out); return; }
        let pidx = find_node(st, nodeid);
        let mode = rd32(req, 40);
        let name = extract_cstr(req, 48);
        if pidx < 0 || !st.nodes[pidx].is_dir || !disk_img_ctx::is_safe_fs_name(name) {
            finish_fuse_reply(unique, -EINVAL, pay[..], resp_out); return;
        }
        var nc: u8[>..] = [];
        hv_backend::cstr_buf(name, nc);
        let rc = hv_backend::fs_mkdir_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), mode);
        if rc != 0 { finish_fuse_reply(unique, rc as i32, pay[..], resp_out); return; }
        var st8: u8[64] = [0; 64];
        let _ = hv_backend::fs_stat_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), ffi::slice_ptr(st8[..]));
        let dfd = hv_backend::fs_open_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), 0, 0);
        let cidx = alloc_node(st, nodeid, name, true, if dfd >= 0 { dfd as i32 } else { -1 });
        if cidx < 0 { finish_fuse_reply(unique, -EIO, pay[..], resp_out); return; }
        push_u64(pay, st.nodes[cidx].nodeid); push_u64(pay, 1);
        push_u64(pay, 1); push_u64(pay, 1); push_u32(pay, 0); push_u32(pay, 0);
        write_fuse_attr(pay, st8[..], st.nodes[cidx].nodeid);
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_UNLINK || opcode == FUSE_RMDIR {
        if st.read_only { finish_fuse_reply(unique, -EROFS, pay[..], resp_out); return; }
        let pidx = find_node(st, nodeid);
        let name = extract_cstr(req, 40);
        if pidx < 0 || !st.nodes[pidx].is_dir || !disk_img_ctx::is_safe_fs_name(name) {
            finish_fuse_reply(unique, -EINVAL, pay[..], resp_out); return;
        }
        var nc: u8[>..] = [];
        hv_backend::cstr_buf(name, nc);
        let rc = hv_backend::fs_unlink_at_raw(st.nodes[pidx].dir_fd, ffi::slice_ptr(nc[..]), if opcode == FUSE_RMDIR { 1 } else { 0 });
        finish_fuse_reply(unique, rc as i32, pay[..], resp_out);
        return;
    }

    if opcode == FUSE_STATFS {
        // fuse_kstatfs (80 bytes)
        push_u64(pay, 10485760); push_u64(pay, 5242880); push_u64(pay, 5242880);
        push_u64(pay, 1048576); push_u64(pay, 524288);
        push_u32(pay, 4096); push_u32(pay, 255); push_u32(pay, 4096); push_u32(pay, 0);
        for _ in 24 { pay.push(0); }
        finish_fuse_reply(unique, 0, pay[..], resp_out);
        return;
    }

    finish_fuse_reply(unique, -ENOSYS, pay[..], resp_out);
}
