// Infrastructure Layer: Pure-K Virtio v1.2 MMIO Transport (12 Slots, 3 Queues/Slot).
// Backends:
//   Slot 0:  virtio-blk #0 (/dev/vda — FD-backed scatter-gather pread/pwrite, RO/RW)
//   Slot 1:  virtio-console (high-throughput console)
//   Slot 2:  virtio-gpu (2D scanout)
//   Slot 3:  virtio-input (multitouch/keyboard)
//   Slot 4:  virtio-vsock (CID=3, Firecracker hybrid-vsock Unix socket bridge)
//   Slot 5:  virtio-kmob (zero-copy KMOB v3 display ring)
//   Slot 6:  virtio-rng (host entropy for instant Linux CRNG init)
//   Slot 7:  virtio-net (zero-privilege userspace DHCP/ARP/DNS/TCP NAT)
//   Slot 8:  virtio-fs #0 (FUSE 7.31 host workspace sharing, dirfd-confined)
//   Slot 9:  virtio-blk #1 (/dev/vdb — detached persistent cache disk RW)
//   Slot 10: virtio-blk #2 (/dev/vdc — cloud-init seed.iso RO)
//   Slot 11: virtio-fs #1 (optional second share, e.g. read-only RosettaLinux)

namespace virtio_mmio;

import std;
import os;
import ffi;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.virtqueue;
import src.domain.hypervisor.disk_image;
import .hv_backend;
import .virtio_vsock;
import .virtio_fs;
import .virtio_net;

const MAX_QUEUES: i64 = 3;
const MAX_SLOTS: i64 = 12;
const MAX_BLK_DEVS: i64 = 3;

struct VirtQueue {
    num: u32 = 0,
    ready: bool = false,
    desc_lo: u32 = 0,
    desc_hi: u32 = 0,
    avail_lo: u32 = 0,
    avail_hi: u32 = 0,
    used_lo: u32 = 0,
    used_hi: u32 = 0,
    last_avail_idx: u16 = 0,
    used_idx: u16 = 0,
}

struct VirtioSlot {
    active: bool = false,
    slot_idx: u32 = 0,
    device_id: u32 = 0,
    blk_idx: i32 = -1,
    fs_idx: i32 = -1,
    device_features_lo: u32 = 0,
    device_features_hi: u32 = 1, // bit 0 of hi = VIRTIO_F_VERSION_1 (bit 32)
    device_features_sel: u32 = 0,
    driver_features_lo: u32 = 0,
    driver_features_hi: u32 = 0,
    driver_features_sel: u32 = 0,
    queue_sel: u32 = 0,
    status: u32 = 0,
    interrupt_status: u32 = 0,
    config_gen: u32 = 0,
    queues: VirtQueue[3] = [VirtQueue {}, VirtQueue {}, VirtQueue {}],
    config: u8[64] = [0; 64],
}

struct BlkDev {
    active: bool = false,
    fd: i32 = -1,
    size_bytes: u64 = 0,
    read_only: bool = true,
}

struct GpuScanout {
    width: u32 = 393,
    height: u32 = 852,
    active_res_id: u32 = 0,
    backing_gpa: u64 = 0,
    backing_len: u32 = 0,
    flush_count: u64 = 0,
}

root struct VirtioBus {
    slots: VirtioSlot[12] = [VirtioSlot {}; 12],
    slot_count: u32 = 0,
    blks: BlkDev[3] = [BlkDev {}, BlkDev {}, BlkDev {}],
    console_tx: u8[>..] = [],
    kmob_latest_frame: u8[>..] = [],
    kmob_frame_seq: u64 = 0,
    gpu: GpuScanout = GpuScanout {},
    input_events: u8[>..] = [],
    vsock: virtio_vsock::VsockState = virtio_vsock::VsockState {},
    net: virtio_net::VirtioNetState = virtio_net::VirtioNetState {},
    fs0: virtio_fs::VirtioFsState = virtio_fs::VirtioFsState {},
    fs1: virtio_fs::VirtioFsState = virtio_fs::VirtioFsState {},
}

fn put_le32_cfg(cfg: u8[:], off: i64, v: u32) {
    if off < 0 || off + 4 > cfg.len { return; }
    cfg[off] = (v & 0xFF) as u8;
    cfg[off + 1] = ((v >> 8) & 0xFF) as u8;
    cfg[off + 2] = ((v >> 16) & 0xFF) as u8;
    cfg[off + 3] = ((v >> 24) & 0xFF) as u8;
}

fn put_le64_cfg(cfg: u8[:], off: i64, v: u64) {
    put_le32_cfg(cfg, off, (v & 0xFFFFFFFF) as u32);
    put_le32_cfg(cfg, off + 4, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn attach_blk_slot(bus: VirtioBus&, slot_idx: u32, blk_idx: i32, path: const u8[:], read_only: bool, force_active: bool) {
    if blk_idx < 0 || (blk_idx as i64) >= MAX_BLK_DEVS { return; }
    var fd: i32 = -1;
    var sz: u64 = 0;
    if path.len > 0 {
        var cp: u8[>..] = [];
        hv_backend::cstr_buf(path, cp);
        let raw_fd = hv_backend::blk_open_raw(ffi::slice_ptr(cp[..]), if read_only { 0 } else { 1 });
        if raw_fd >= 0 {
            fd = raw_fd as i32;
            let fsz = hv_backend::blk_size_raw(fd);
            if fsz > 0 { sz = fsz as u64; }
        }
    }
    if fd < 0 && !force_active { return; }
    bus.blks[blk_idx] = BlkDev { active: fd >= 0, fd: fd, size_bytes: sz, read_only: read_only };
    let sectors = if sz >= 512 { sz / 512 } else { 2048 };
    let ro_bit: u32 = if read_only { (1 << 5) } else { 0 };
    let flush_bit: u32 = (1 << 9); // VIRTIO_BLK_F_FLUSH
    bus.slots[slot_idx] = VirtioSlot {
        active: true,
        slot_idx: slot_idx,
        device_id: virtqueue_ctx::DEV_BLK,
        blk_idx: blk_idx,
        device_features_lo: ro_bit | flush_bit,
        device_features_hi: 1,
    };
    put_le64_cfg(bus.slots[slot_idx].config[..], 0, sectors);
}

fn attach_fs_slot(bus: VirtioBus&, slot_idx: u32, fs_idx: i32, tag: const u8[:], host_dir: const u8[:], read_only: bool) {
    if tag.len == 0 || host_dir.len == 0 { return; }
    let ok = if fs_idx == 0 {
        virtio_fs::init_share(bus.fs0, tag, host_dir, read_only)
    } else {
        virtio_fs::init_share(bus.fs1, tag, host_dir, read_only)
    };
    if !ok { return; }
    bus.slots[slot_idx] = VirtioSlot {
        active: true,
        slot_idx: slot_idx,
        device_id: virtqueue_ctx::DEV_FS,
        fs_idx: fs_idx,
        device_features_lo: 0,
        device_features_hi: 1,
    };
    let tn = min(tag.len, 36);
    for i in tn { bus.slots[slot_idx].config[i] = tag[i]; }
    put_le32_cfg(bus.slots[slot_idx].config[..], 36, 1); // num_request_queues = 1
}

fn init_bus(
    bus: VirtioBus&,
    disk0_path: const u8[:],
    disk0_rw: bool,
    disk1_rw_path: const u8[:],
    disk2_ro_path: const u8[:],
    vsock_path: const u8[:],
    net_enabled: bool,
    share0_tag: const u8[:],
    share0_dir: const u8[:],
    share0_ro: bool,
    share1_tag: const u8[:],
    share1_dir: const u8[:],
    share1_ro: bool
) {
    bus.slot_count = 0;
    for i in MAX_SLOTS { bus.slots[i] = VirtioSlot {}; }
    for i in MAX_BLK_DEVS { bus.blks[i] = BlkDev {}; }

    // Slot 0: virtio-blk #0 (/dev/vda)
    attach_blk_slot(bus, 0, 0, disk0_path, !disk0_rw, true);

    // Slot 1: virtio-console
    bus.slots[1] = VirtioSlot {
        active: true, slot_idx: 1, device_id: virtqueue_ctx::DEV_CONSOLE,
        device_features_lo: 1, device_features_hi: 1,
    };
    put_le32_cfg(bus.slots[1].config[..], 0, 80 | (25 << 16));

    // Slot 2: virtio-gpu
    bus.slots[2] = VirtioSlot {
        active: true, slot_idx: 2, device_id: virtqueue_ctx::DEV_GPU,
        device_features_lo: 0, device_features_hi: 1,
    };
    put_le32_cfg(bus.slots[2].config[..], 8, 1);

    // Slot 3: virtio-input
    bus.slots[3] = VirtioSlot {
        active: true, slot_idx: 3, device_id: virtqueue_ctx::DEV_INPUT,
        device_features_lo: 0, device_features_hi: 1,
    };

    // Slot 4: virtio-vsock (guest_cid = 3)
    let _ = virtio_vsock::init_vsock(bus.vsock, vsock_path);
    bus.slots[4] = VirtioSlot {
        active: true, slot_idx: 4, device_id: virtqueue_ctx::DEV_VSOCK,
        device_features_lo: 0, device_features_hi: 1,
    };
    put_le64_cfg(bus.slots[4].config[..], 0, virtio_vsock::VSOCK_GUEST_CID);

    // Slot 5: virtio-kmob
    bus.slots[5] = VirtioSlot {
        active: true, slot_idx: 5, device_id: virtqueue_ctx::DEV_KMOB,
        device_features_lo: 0, device_features_hi: 1,
    };
    put_le32_cfg(bus.slots[5].config[..], 0, 393);
    put_le32_cfg(bus.slots[5].config[..], 4, 852);
    put_le32_cfg(bus.slots[5].config[..], 8, 3);

    // Slot 6: virtio-rng (instant kernel CRNG entropy)
    bus.slots[6] = VirtioSlot {
        active: true, slot_idx: 6, device_id: virtqueue_ctx::DEV_RNG,
        device_features_lo: 0, device_features_hi: 1,
    };

    // Slot 7: virtio-net (optional zero-privilege userspace NAT)
    bus.net.enabled = net_enabled;
    if net_enabled {
        bus.slots[7] = VirtioSlot {
            active: true, slot_idx: 7, device_id: virtqueue_ctx::DEV_NET,
            device_features_lo: (1 << 5), // VIRTIO_NET_F_MAC
            device_features_hi: 1,
        };
        for m in 6 { bus.slots[7].config[m] = bus.net.guest_mac[m]; }
    }

    // Slot 8: virtio-fs #0 (workspace)
    attach_fs_slot(bus, 8, 0, share0_tag, share0_dir, share0_ro);

    // Slot 9: virtio-blk #1 (/dev/vdb persistent cache disk RW)
    attach_blk_slot(bus, 9, 1, disk1_rw_path, false, false);

    // Slot 10: virtio-blk #2 (/dev/vdc cloud-init seed.iso RO)
    attach_blk_slot(bus, 10, 2, disk2_ro_path, true, false);

    // Slot 11: virtio-fs #1 (optional second share, e.g. RosettaLinux RO)
    attach_fs_slot(bus, 11, 1, share1_tag, share1_dir, share1_ro);

    bus.slot_count = 12;
}

fn init_default_mobile_bus(bus: VirtioBus&, blk_path: const u8[:]) {
    init_bus(bus, blk_path, false, "", "", "", false, "", "", false, "", "", true);
}

fn close_bus(bus: VirtioBus&) {
    for i in MAX_BLK_DEVS {
        if bus.blks[i].fd >= 0 {
            let _ = hv_backend::blk_fsync_raw(bus.blks[i].fd);
            hv_backend::fd_close(bus.blks[i].fd);
            bus.blks[i] = BlkDev {};
        }
    }
    virtio_vsock::close_vsock(bus.vsock);
    virtio_net::close_net(bus.net);
    virtio_fs::close_share(bus.fs0);
    virtio_fs::close_share(bus.fs1);
}

fn push_used(ram: const hv_backend::GuestRam&, s: VirtioSlot&, q: VirtQueue&, head_idx: u16, written: u32) {
    if !virtqueue_ctx::is_valid_queue_size(q.num) { return; }
    let used_gpa = (q.used_lo as u64) | ((q.used_hi as u64) << 32);
    let slot = virtqueue_ctx::ring_slot(q.used_idx, q.num);
    let elem_gpa = used_gpa + 4 + (slot as u64) * 8;
    let _ = hv_backend::ram_write_u32(ram, elem_gpa, head_idx);
    let _ = hv_backend::ram_write_u32(ram, elem_gpa + 4, written);
    q.used_idx = ((q.used_idx + 1) & 0xFFFF) as u16;
    let _ = hv_backend::ram_write_u16(ram, used_gpa + 2, q.used_idx);
    s.interrupt_status |= 1;
    if s.slot_idx < 16 {
        let _ = hv_backend::hv_gic_set_spi(mem_map_ctx::virtio_slot_irq(s.slot_idx), 1);
    }
}

// Deliver queued host->guest packets into guest RX virtqueue (q0) for virtio-vsock or virtio-net
fn drain_rx_queue(bus: VirtioBus&, ram: const hv_backend::GuestRam&, slot_idx: u32) -> bool {
    if (slot_idx as i64) >= MAX_SLOTS { return false; }
    let s: VirtioSlot& = bus.slots[slot_idx];
    if !s.active { return false; }
    let q: VirtQueue& = s.queues[0];
    if !q.ready || !virtqueue_ctx::is_valid_queue_size(q.num) { return false; }
    if !mem_map_ctx::is_valid_ram_size(ram.size) { return false; }

    let desc_gpa = (q.desc_lo as u64) | ((q.desc_hi as u64) << 32);
    let avail_gpa = (q.avail_lo as u64) | ((q.avail_hi as u64) << 32);
    var delivered = false;
    var pkt: u8[>..] = [];

    for _ in 64 {
        let has_pkt = if s.device_id == virtqueue_ctx::DEV_VSOCK {
            bus.vsock.rx_count > 0
        } else if s.device_id == virtqueue_ctx::DEV_NET {
            bus.net.rx_count > 0
        } else {
            false
        };
        if !has_pkt { break; }

        let avail_idx, ok_a = hv_backend::ram_read_u16(ram, avail_gpa + 2);
        if !ok_a || virtqueue_ctx::next_avail_count(avail_idx, q.last_avail_idx, q.num) == 0 { break; }

        let popped = if s.device_id == virtqueue_ctx::DEV_VSOCK {
            virtio_vsock::pop_rx_packet(bus.vsock, pkt)
        } else {
            virtio_net::pop_rx_frame(bus.net, pkt)
        };
        if !popped { break; }

        let ring_i = virtqueue_ctx::ring_slot(q.last_avail_idx, q.num);
        let head_idx, ok_h = hv_backend::ram_read_u16(ram, avail_gpa + 4 + (ring_i as u64) * 2);
        q.last_avail_idx = ((q.last_avail_idx + 1) & 0xFFFF) as u16;
        if !ok_h || !virtqueue_ctx::can_follow_chain(0, head_idx, q.num) { continue; }

        var cur = head_idx;
        var steps: u32 = 0;
        var copied: i64 = 0;
        while virtqueue_ctx::can_follow_chain(steps, cur, q.num) && copied < pkt.len {
            let de = desc_gpa + (cur as u64) * 16;
            let addr, ok1 = hv_backend::ram_read_u64(ram, de);
            let dlen, ok2 = hv_backend::ram_read_u32(ram, de + 8);
            let dflags, ok3 = hv_backend::ram_read_u16(ram, de + 12);
            let dnext, ok4 = hv_backend::ram_read_u16(ram, de + 14);
            if !ok1 || !ok2 || !ok3 || !ok4 { break; }
            if !virtqueue_ctx::desc_addr_in_ram(addr, dlen, mem_map_ctx::RAM_BASE, ram.size) { break; }
            if (dflags & virtqueue_ctx::VRING_DESC_F_WRITE) != 0 {
                let take = min(dlen as i64, pkt.len - copied);
                if take > 0 {
                    let _ = hv_backend::ram_write_bytes(ram, addr, pkt[copied..(copied + take)]);
                    copied += take;
                }
            }
            steps += 1;
            if (dflags & virtqueue_ctx::VRING_DESC_F_NEXT) == 0 { break; }
            cur = dnext;
        }
        push_used(ram, s, q, head_idx, copied as u32);
        delivered = true;
    }
    return delivered;
}

fn poll_async_io(bus: VirtioBus&, ram: const hv_backend::GuestRam&) -> bool {
    var woke = false;
    let vsock_ready = bus.slots[4].active && bus.slots[4].queues[0].ready && bus.slots[4].queues[1].ready;
    let _ = virtio_vsock::poll_host_io(bus.vsock, vsock_ready);
    if vsock_ready && bus.vsock.rx_count > 0 {
        if drain_rx_queue(bus, ram, 4) { woke = true; }
    }
    if bus.net.enabled {
        let _ = virtio_net::poll_host_io(bus.net);
        if bus.net.rx_count > 0 {
            if drain_rx_queue(bus, ram, 7) { woke = true; }
        }
    }
    return woke;
}

fn process_queue(bus: VirtioBus&, ram: const hv_backend::GuestRam&, slot_idx: u32, q_idx: u32) {
    if (slot_idx as i64) >= MAX_SLOTS || (q_idx as i64) >= MAX_QUEUES { return; }
    let s: VirtioSlot& = bus.slots[slot_idx];
    if !s.active { return; }

    // RX queues (q0) for vsock/net are drained via drain_rx_queue; event/rx queues stay posted until async host events
    if q_idx == 0 && (s.device_id == virtqueue_ctx::DEV_VSOCK || s.device_id == virtqueue_ctx::DEV_NET) {
        let _ = drain_rx_queue(bus, ram, slot_idx);
        return;
    }
    if (s.device_id == virtqueue_ctx::DEV_VSOCK && q_idx == 2) ||
       (s.device_id == virtqueue_ctx::DEV_CONSOLE && q_idx == 0) ||
       (s.device_id == virtqueue_ctx::DEV_INPUT && q_idx == 0) {
        return;
    }

    let q: VirtQueue& = s.queues[q_idx];
    if !q.ready || !virtqueue_ctx::is_valid_queue_size(q.num) { return; }
    if !mem_map_ctx::is_valid_ram_size(ram.size) { return; }

    let desc_gpa = (q.desc_lo as u64) | ((q.desc_hi as u64) << 32);
    let avail_gpa = (q.avail_lo as u64) | ((q.avail_hi as u64) << 32);
    let avail_idx, ok_a = hv_backend::ram_read_u16(ram, avail_gpa + 2);
    if !ok_a { return; }

    let pending = virtqueue_ctx::next_avail_count(avail_idx, q.last_avail_idx, q.num);
    for _ in pending {
        let ring_i = virtqueue_ctx::ring_slot(q.last_avail_idx, q.num);
        let head_idx, ok_h = hv_backend::ram_read_u16(ram, avail_gpa + 4 + (ring_i as u64) * 2);
        q.last_avail_idx = ((q.last_avail_idx + 1) & 0xFFFF) as u16;
        if !ok_h || !virtqueue_ctx::can_follow_chain(0, head_idx, q.num) { continue; }

        var written: u32 = 0;
        var cur = head_idx;
        var steps: u32 = 0;
        var blk_type: u32 = 0;
        var blk_off: u64 = 0;
        var blk_status: u8 = 0;
        var tx_accum: u8[>..] = [];
        var fs_req: u8[>..] = [];
        var fs_out_addrs: u64[16] = [0; 16];
        var fs_out_lens: u32[16] = [0; 16];
        var fs_out_cnt: i64 = 0;

        while virtqueue_ctx::can_follow_chain(steps, cur, q.num) {
            let de = desc_gpa + (cur as u64) * 16;
            let addr, ok1 = hv_backend::ram_read_u64(ram, de);
            let dlen, ok2 = hv_backend::ram_read_u32(ram, de + 8);
            let dflags, ok3 = hv_backend::ram_read_u16(ram, de + 12);
            let dnext, ok4 = hv_backend::ram_read_u16(ram, de + 14);
            if !ok1 || !ok2 || !ok3 || !ok4 { break; }
            if !virtqueue_ctx::desc_addr_in_ram(addr, dlen, mem_map_ctx::RAM_BASE, ram.size) { break; }

            let is_write = (dflags & virtqueue_ctx::VRING_DESC_F_WRITE) != 0;
            let has_next = (dflags & virtqueue_ctx::VRING_DESC_F_NEXT) != 0;

            if s.device_id == virtqueue_ctx::DEV_BLK {
                let bi = s.blk_idx;
                let has_blk = bi >= 0 && (bi as i64) < MAX_BLK_DEVS && bus.blks[bi].active && bus.blks[bi].fd >= 0;
                if steps == 0 && dlen >= 16 && !is_write {
                    let t, _ = hv_backend::ram_read_u32(ram, addr);
                    let sec, _ = hv_backend::ram_read_u64(ram, addr + 8);
                    blk_type = t;
                    blk_off = sec * 512;
                    blk_status = if blk_type == 0 || blk_type == 1 || blk_type == 4 || blk_type == 8 { 0 } else { 2 };
                    if blk_type == 4 && has_blk {
                        let _ = hv_backend::blk_fsync_raw(bus.blks[bi].fd);
                    }
                } else if !has_next && is_write && dlen == 1 {
                    var st_b: u8[1] = [blk_status];
                    let _ = hv_backend::ram_write_bytes(ram, addr, st_b[..]);
                    written += 1;
                } else if blk_type == 0 && is_write && dlen <= 4194304 {
                    // VIRTIO_BLK_T_IN (scatter-gather sector read)
                    var tmp: u8[>..] = [];
                    tmp.resize(dlen as i64, 0);
                    if has_blk {
                        let _ = hv_backend::blk_pread_raw(bus.blks[bi].fd, ffi::slice_ptr(tmp[..]), dlen as u64, blk_off);
                    }
                    let _ = hv_backend::ram_write_bytes(ram, addr, tmp[..]);
                    blk_off += dlen as u64;
                    written += dlen;
                } else if blk_type == 1 && !is_write && dlen <= 4194304 {
                    // VIRTIO_BLK_T_OUT (scatter-gather sector write)
                    if !has_blk || bus.blks[bi].read_only {
                        blk_status = 1; // VIRTIO_BLK_S_IOERR
                    } else {
                        var tmp: u8[>..] = [];
                        tmp.resize(dlen as i64, 0);
                        if hv_backend::ram_read_bytes(ram, addr, tmp[..]) {
                            let wrc = hv_backend::blk_pwrite_raw(bus.blks[bi].fd, ffi::slice_ptr(tmp[..]), dlen as u64, blk_off);
                            if wrc < 0 { blk_status = 1; }
                        }
                        blk_off += dlen as u64;
                    }
                } else if blk_type == 8 && is_write && dlen <= 64 {
                    // VIRTIO_BLK_T_GET_ID
                    let id_s = if bi == 0 { "kvmm-vda" } else if bi == 1 { "kvmm-vdb" } else { "kvmm-vdc" };
                    let n = min(dlen as i64, id_s.len);
                    let _ = hv_backend::ram_write_bytes(ram, addr, id_s[..n]);
                    written += n as u32;
                }
            } else if s.device_id == virtqueue_ctx::DEV_RNG && is_write && dlen > 0 && dlen <= 65536 {
                var rbuf: u8[>..] = [];
                rbuf.resize(dlen as i64, 0);
                hv_backend::random_bytes(ffi::slice_ptr(rbuf[..]), dlen as u64);
                let _ = hv_backend::ram_write_bytes(ram, addr, rbuf[..]);
                written += dlen;
            } else if s.device_id == virtqueue_ctx::DEV_VSOCK && q_idx == 1 && !is_write && dlen <= 262144 {
                let prev = tx_accum.len;
                tx_accum.resize(prev + (dlen as i64), 0);
                let _ = hv_backend::ram_read_bytes(ram, addr, tx_accum[prev..]);
            } else if s.device_id == virtqueue_ctx::DEV_NET && q_idx == 1 && !is_write && dlen <= 65536 {
                let prev = tx_accum.len;
                tx_accum.resize(prev + (dlen as i64), 0);
                let _ = hv_backend::ram_read_bytes(ram, addr, tx_accum[prev..]);
            } else if s.device_id == virtqueue_ctx::DEV_FS {
                if !is_write && fs_req.len + (dlen as i64) <= 131072 {
                    let prev = fs_req.len;
                    fs_req.resize(prev + (dlen as i64), 0);
                    let _ = hv_backend::ram_read_bytes(ram, addr, fs_req[prev..]);
                } else if is_write && fs_out_cnt < 16 {
                    fs_out_addrs[fs_out_cnt] = addr;
                    fs_out_lens[fs_out_cnt] = dlen;
                    fs_out_cnt += 1;
                }
            } else if s.device_id == virtqueue_ctx::DEV_CONSOLE && q_idx == 1 && !is_write && dlen <= 65536 {
                var cbuf: u8[>..] = [];
                cbuf.resize(dlen as i64, 0);
                if hv_backend::ram_read_bytes(ram, addr, cbuf[..]) {
                    if bus.console_tx.len + cbuf.len <= 4194304 { bus.console_tx.append(cbuf[..]); }
                }
            } else if s.device_id == virtqueue_ctx::DEV_KMOB && !is_write && dlen >= 32 && dlen <= 524288 {
                var fbuf: u8[>..] = [];
                fbuf.resize(dlen as i64, 0);
                if hv_backend::ram_read_bytes(ram, addr, fbuf[..]) {
                    bus.kmob_latest_frame.clear();
                    bus.kmob_latest_frame.append(fbuf[..]);
                    bus.kmob_frame_seq += 1;
                }
            } else if s.device_id == virtqueue_ctx::DEV_GPU {
                if steps == 0 && !is_write && dlen >= 24 {
                    let cmd_type, _ = hv_backend::ram_read_u32(ram, addr);
                    blk_type = cmd_type;
                    if cmd_type == 0x0101 && dlen >= 40 {
                        let rid, _ = hv_backend::ram_read_u32(ram, addr + 24);
                        let w, _ = hv_backend::ram_read_u32(ram, addr + 32);
                        let h, _ = hv_backend::ram_read_u32(ram, addr + 36);
                        bus.gpu.active_res_id = rid;
                        if w > 0 && w <= 4096 { bus.gpu.width = w; }
                        if h > 0 && h <= 4096 { bus.gpu.height = h; }
                    } else if cmd_type == 0x0104 {
                        bus.gpu.flush_count += 1;
                    }
                } else if is_write && dlen >= 24 {
                    if blk_type == 0x0100 && dlen >= 48 {
                        // VIRTIO_GPU_CMD_GET_DISPLAY_INFO -> RESP_OK_DISPLAY_INFO (0x1101)
                        let _ = hv_backend::ram_write_u32(ram, addr, 0x1101);
                        let _ = hv_backend::ram_write_u32(ram, addr + 24, 0);
                        let _ = hv_backend::ram_write_u32(ram, addr + 28, 0);
                        let _ = hv_backend::ram_write_u32(ram, addr + 32, bus.gpu.width);
                        let _ = hv_backend::ram_write_u32(ram, addr + 36, bus.gpu.height);
                        let _ = hv_backend::ram_write_u32(ram, addr + 40, 1);
                        let _ = hv_backend::ram_write_u32(ram, addr + 44, 0);
                        written += dlen;
                    } else {
                        let _ = hv_backend::ram_write_u32(ram, addr, 0x1100);
                        written += 24;
                    }
                }
            }

            steps += 1;
            if !has_next { break; }
            cur = dnext;
        }

        // Complete whole-chain handlers (vsock TX, net TX, FUSE request->reply)
        if s.device_id == virtqueue_ctx::DEV_VSOCK && q_idx == 1 && tx_accum.len > 0 {
            virtio_vsock::handle_guest_tx(bus.vsock, tx_accum[..]);
            push_used(ram, s, q, head_idx, 0);
            if bus.vsock.rx_count > 0 { let _ = drain_rx_queue(bus, ram, slot_idx); }
            continue;
        }
        if s.device_id == virtqueue_ctx::DEV_NET && q_idx == 1 && tx_accum.len > 0 {
            virtio_net::handle_guest_tx(bus.net, tx_accum[..]);
            push_used(ram, s, q, head_idx, 0);
            if bus.net.rx_count > 0 { let _ = drain_rx_queue(bus, ram, slot_idx); }
            continue;
        }
        if s.device_id == virtqueue_ctx::DEV_FS && fs_req.len >= 40 {
            var fresp: u8[>..] = [];
            if s.fs_idx == 0 {
                virtio_fs::handle_fuse_request(bus.fs0, fs_req[..], fresp);
            } else {
                virtio_fs::handle_fuse_request(bus.fs1, fs_req[..], fresp);
            }
            var fpos: i64 = 0;
            for oi in fs_out_cnt {
                if fpos >= fresp.len { break; }
                let take = min(fs_out_lens[oi] as i64, fresp.len - fpos);
                if take > 0 {
                    let _ = hv_backend::ram_write_bytes(ram, fs_out_addrs[oi], fresp[fpos..(fpos + take)]);
                    fpos += take;
                }
            }
            written = fpos as u32;
        }

        push_used(ram, s, q, head_idx, written);
    }
}

fn mmio_read(bus: VirtioBus&, slot_idx: u32, off: u64) -> u64 {
    if (slot_idx as i64) >= MAX_SLOTS || !bus.slots[slot_idx].active {
        if off == 0x000 { return virtqueue_ctx::VIRTIO_MMIO_MAGIC; }
        if off == 0x004 { return virtqueue_ctx::VIRTIO_MMIO_VERSION; }
        return 0;
    }
    let s: const VirtioSlot& = bus.slots[slot_idx];
    if off == 0x000 { return virtqueue_ctx::VIRTIO_MMIO_MAGIC; }
    if off == 0x004 { return virtqueue_ctx::VIRTIO_MMIO_VERSION; }
    if off == 0x008 { return s.device_id; }
    if off == 0x00C { return virtqueue_ctx::VIRTIO_MMIO_VENDOR; }
    if off == 0x010 { return if s.device_features_sel == 0 { s.device_features_lo } else if s.device_features_sel == 1 { s.device_features_hi } else { 0 }; }
    if off == 0x034 { return if (s.queue_sel as i64) < MAX_QUEUES { virtqueue_ctx::MAX_QUEUE_SIZE } else { 0 }; }
    if off == 0x044 { return if (s.queue_sel as i64) < MAX_QUEUES && s.queues[s.queue_sel].ready { 1 } else { 0 }; }
    if off == 0x060 { return s.interrupt_status; }
    if off == 0x070 { return s.status; }
    // Virtio 1.2 §4.2.2: SHMLenLow/High (0x0B0/0x0B4) MUST return 0xFFFFFFFF (-1ULL) when no DAX SHM region exists
    if off == 0x0B0 || off == 0x0B4 || off == 0x0B8 || off == 0x0BC { return 0xFFFFFFFF; }
    if off == 0x0FC { return s.config_gen; }
    if off >= 0x100 && off < 0x140 {
        let co = (off - 0x100) as i64;
        var res: u64 = 0;
        for b in 4 {
            if co + b < 64 { res |= (s.config[co + b] as u64) << ((b * 8) as u64); }
        }
        return res;
    }
    return 0;
}

fn mmio_write(bus: VirtioBus&, ram: const hv_backend::GuestRam&, slot_idx: u32, off: u64, val: u64) {
    if (slot_idx as i64) >= MAX_SLOTS || !bus.slots[slot_idx].active { return; }
    let v = (val & 0xFFFFFFFF) as u32;
    let s: VirtioSlot& = bus.slots[slot_idx];
    if off == 0x014 { s.device_features_sel = v; return; }
    if off == 0x020 {
        if s.driver_features_sel == 0 { s.driver_features_lo = v; }
        else if s.driver_features_sel == 1 { s.driver_features_hi = v; }
        return;
    }
    if off == 0x024 { s.driver_features_sel = v; return; }
    if off == 0x030 { s.queue_sel = v; return; }
    if off == 0x038 && (s.queue_sel as i64) < MAX_QUEUES { s.queues[s.queue_sel].num = v; return; }
    if off == 0x044 && (s.queue_sel as i64) < MAX_QUEUES { s.queues[s.queue_sel].ready = (v != 0); return; }
    if off == 0x050 {
        process_queue(bus, ram, slot_idx, v);
        return;
    }
    if off == 0x064 {
        s.interrupt_status &= ~v;
        if s.interrupt_status == 0 && s.slot_idx < 16 {
            let _ = hv_backend::hv_gic_set_spi(mem_map_ctx::virtio_slot_irq(s.slot_idx), 0);
        }
        return;
    }
    if off == 0x070 {
        if v == 0 {
            s.status = 0;
            s.interrupt_status = 0;
            for qi in MAX_QUEUES { s.queues[qi] = VirtQueue {}; }
            if s.slot_idx < 16 { let _ = hv_backend::hv_gic_set_spi(mem_map_ctx::virtio_slot_irq(s.slot_idx), 0); }
        } else {
            s.status = v;
        }
        return;
    }
    if (s.queue_sel as i64) < MAX_QUEUES {
        let q: VirtQueue& = s.queues[s.queue_sel];
        if off == 0x080 { q.desc_lo = v; return; }
        if off == 0x084 { q.desc_hi = v; return; }
        if off == 0x090 { q.avail_lo = v; return; }
        if off == 0x094 { q.avail_hi = v; return; }
        if off == 0x0A0 { q.used_lo = v; return; }
        if off == 0x0A4 { q.used_hi = v; return; }
    }
}

// Serialize all 12 Virtio slots (3 queues per slot) = 12 * 128 = 1536 bytes deterministic snapshot record
fn serialize_bus_state(bus: const VirtioBus&, out: u8[>..]&) {
    out.clear();
    for i in MAX_SLOTS {
        let s: const VirtioSlot& = bus.slots[i];
        var rec: u8[128] = [0; 128];
        put_le32_cfg(rec[..], 0, if s.active { 1 } else { 0 });
        put_le32_cfg(rec[..], 4, s.device_id);
        put_le32_cfg(rec[..], 8, s.status);
        put_le32_cfg(rec[..], 12, s.interrupt_status);
        for qi in MAX_QUEUES {
            let b = 16 + qi * 36;
            put_le32_cfg(rec[..], b, s.queues[qi].num);
            put_le32_cfg(rec[..], b + 4, if s.queues[qi].ready { 1 } else { 0 });
            put_le32_cfg(rec[..], b + 8, s.queues[qi].desc_lo);
            put_le32_cfg(rec[..], b + 12, s.queues[qi].desc_hi);
            put_le32_cfg(rec[..], b + 16, s.queues[qi].avail_lo);
            put_le32_cfg(rec[..], b + 20, s.queues[qi].avail_hi);
            put_le32_cfg(rec[..], b + 24, s.queues[qi].used_lo);
            put_le32_cfg(rec[..], b + 28, s.queues[qi].used_hi);
            put_le32_cfg(rec[..], b + 32, (s.queues[qi].last_avail_idx as u32) | ((s.queues[qi].used_idx as u32) << 16));
        }
        out.append(rec[..]);
    }
}

fn read_u32_buf(b: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > b.len { return 0; }
    return b[off] | ((b[off + 1] as u32) << 8) | ((b[off + 2] as u32) << 16) | ((b[off + 3] as u32) << 24);
}

fn deserialize_bus_state(bus: VirtioBus&, data: const u8[:]) -> bool {
    if data.len != MAX_SLOTS * 128 { return false; }
    for i in MAX_SLOTS {
        let base = i * 128;
        let s: VirtioSlot& = bus.slots[i];
        s.active = read_u32_buf(data, base) != 0;
        s.device_id = read_u32_buf(data, base + 4);
        s.status = read_u32_buf(data, base + 8);
        s.interrupt_status = read_u32_buf(data, base + 12);
        for qi in MAX_QUEUES {
            let b = base + 16 + qi * 36;
            s.queues[qi].num = read_u32_buf(data, b);
            s.queues[qi].ready = read_u32_buf(data, b + 4) != 0;
            s.queues[qi].desc_lo = read_u32_buf(data, b + 8);
            s.queues[qi].desc_hi = read_u32_buf(data, b + 12);
            s.queues[qi].avail_lo = read_u32_buf(data, b + 16);
            s.queues[qi].avail_hi = read_u32_buf(data, b + 20);
            s.queues[qi].used_lo = read_u32_buf(data, b + 24);
            s.queues[qi].used_hi = read_u32_buf(data, b + 28);
            let idxp = read_u32_buf(data, b + 32);
            s.queues[qi].last_avail_idx = (idxp & 0xFFFF) as u16;
            s.queues[qi].used_idx = ((idxp >> 16) & 0xFFFF) as u16;
        }
    }
    return true;
}
