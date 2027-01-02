// Infrastructure Layer: Pure-K Virtio-Vsock (Device ID 19) + Firecracker Hybrid-Vsock Unix Bridge.
// Maps host Unix Domain Socket (`CONNECT <guest_port>\n` -> `OK <host_port>\n`) directly onto
// Linux Guest `AF_VSOCK` (CID=3) stream sockets with ZERO TCP/IP or SSH overhead.

namespace virtio_vsock;

import std;
import os;
import ffi;
import .hv_backend;

const VSOCK_HOST_CID: u64 = 2;
const VSOCK_GUEST_CID: u64 = 3;
const VSOCK_TYPE_STREAM: u16 = 1;

const OP_REQUEST: u16 = 1;
const OP_RESPONSE: u16 = 2;
const OP_RST: u16 = 3;
const OP_SHUTDOWN: u16 = 4;
const OP_RW: u16 = 5;
const OP_CREDIT_UPDATE: u16 = 6;
const OP_CREDIT_REQUEST: u16 = 7;

const VSOCK_HDR_LEN: i64 = 44;
const VSOCK_BUF_ALLOC: u32 = 262144;
const MAX_VSOCK_CONNS: i64 = 16;

struct VsockConn {
    active: bool = false,
    connected: bool = false,
    host_fd: i32 = -1,
    host_port: u32 = 0,
    guest_port: u32 = 0,
    fwd_cnt: u32 = 0,
    peer_fwd_cnt: u32 = 0,
    peer_buf_alloc: u32 = 262144,
    tx_cnt: u32 = 0,
    credit_req_sent: bool = false,
    created_ns: u64 = 0,
}

struct VsockPkt {
    op: u16 = 0,
    host_port: u32 = 0,
    guest_port: u32 = 0,
    flags: u32 = 0,
    fwd_cnt: u32 = 0,
    blob_off: i64 = 0,
    blob_len: i64 = 0,
}

struct VsockState {
    listen_fd: i32 = -1,
    next_host_port: u32 = 10000,
    conns: VsockConn[16] = [VsockConn {}; 16],
    rx_queue: VsockPkt[64] = [VsockPkt {}; 64],
    rx_count: i64 = 0,
    sock_path: u8[..255] = "",
    rx_blob: u8[>..] = [],
}

fn rd16(b: const u8[:], o: i64) -> u16 {
    return (b[o] as u16) | ((b[o + 1] as u16) << 8);
}

fn rd32(b: const u8[:], o: i64) -> u32 {
    return (b[o] as u32) | ((b[o + 1] as u32) << 8) | ((b[o + 2] as u32) << 16) | ((b[o + 3] as u32) << 24);
}

fn rd64(b: const u8[:], o: i64) -> u64 {
    return (rd32(b, o) as u64) | ((rd32(b, o + 4) as u64) << 32);
}

fn wr16(b: u8[:], o: i64, v: u16) {
    b[o] = (v & 0xFF) as u8;
    b[o + 1] = ((v >> 8) & 0xFF) as u8;
}

fn wr32(b: u8[:], o: i64, v: u32) {
    b[o] = (v & 0xFF) as u8;
    b[o + 1] = ((v >> 8) & 0xFF) as u8;
    b[o + 2] = ((v >> 16) & 0xFF) as u8;
    b[o + 3] = ((v >> 24) & 0xFF) as u8;
}

fn wr64(b: u8[:], o: i64, v: u64) {
    wr32(b, o, (v & 0xFFFFFFFF) as u32);
    wr32(b, o + 4, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn init_vsock(st: VsockState&, sock_path: const u8[:]) -> bool {
    st.listen_fd = -1;
    st.rx_count = 0;
    st.rx_blob.clear();
    for i in MAX_VSOCK_CONNS { st.conns[i] = VsockConn {}; }
    if sock_path.len == 0 { return true; }
    var cp: u8[>..] = [];
    hv_backend::cstr_buf(sock_path, cp);
    let fd = hv_backend::unix_listen_raw(ffi::slice_ptr(cp[..]));
    if fd < 0 { return false; }
    st.listen_fd = fd as i32;
    let n = min(sock_path.len, 255);
    st.sock_path = "";
    for i in n { st.sock_path.push(sock_path[i]); }
    return true;
}

fn close_vsock(st: VsockState&) {
    for i in MAX_VSOCK_CONNS {
        if st.conns[i].active && st.conns[i].host_fd >= 0 {
            hv_backend::fd_close(st.conns[i].host_fd);
            st.conns[i] = VsockConn {};
        }
    }
    if st.listen_fd >= 0 {
        hv_backend::fd_close(st.listen_fd);
        st.listen_fd = -1;
    }
}

fn find_conn(st: const VsockState&, host_port: u32, guest_port: u32) -> i64 {
    for i in MAX_VSOCK_CONNS {
        if st.conns[i].active && st.conns[i].host_port == host_port && st.conns[i].guest_port == guest_port {
            return i;
        }
    }
    return -1;
}

fn enqueue_rx(st: VsockState&, op: u16, hp: u32, gp: u32, flags: u32, fwd: u32, data: const u8[:]) {
    if st.rx_count >= 64 || st.rx_blob.len + data.len > 4194304 { return; }
    let off = st.rx_blob.len;
    if data.len > 0 { st.rx_blob.append(data); }
    st.rx_queue[st.rx_count] = VsockPkt { op: op, host_port: hp, guest_port: gp, flags: flags, fwd_cnt: fwd, blob_off: off, blob_len: data.len };
    st.rx_count += 1;
}

fn parse_connect_port(line: const u8[:]) -> u32, bool {
    if line.len < 9 || line[0..8] != "CONNECT " { return 0, false; }
    var p: i64 = 8;
    var val: u64 = 0;
    var digits: i64 = 0;
    while p < line.len && line[p] >= '0' && line[p] <= '9' {
        val = val * 10 + ((line[p] - '0') as u64);
        if val > 65535 { return 0, false; }
        digits += 1;
        p += 1;
    }
    return val as u32, digits > 0 && val > 0;
}

// Poll host Unix socket listener + active host client fds to feed Guest RX queue.
// Returns true if new packets were enqueued for the guest.
fn poll_host_io(st: VsockState&, guest_ready: bool) -> bool {
    var queued = false;
    let now_ns = hv_backend::monotonic_ns();
    // Reap stale un-answered handshake connections older than 2 seconds so pre-boot probes never exhaust slots
    for i in MAX_VSOCK_CONNS {
        if st.conns[i].active && !st.conns[i].connected && now_ns > st.conns[i].created_ns + 2000000000 {
            if st.conns[i].host_fd >= 0 { hv_backend::fd_close(st.conns[i].host_fd); }
            st.conns[i] = VsockConn {};
        }
    }
    if st.listen_fd >= 0 {
        let cfd = hv_backend::unix_accept_nb(st.listen_fd);
        if cfd >= 0 {
            if !guest_ready {
                hv_backend::fd_close(cfd as i32);
            } else {
                var line: u8[128] = [0; 128];
                let rn = hv_backend::fd_read_nb(cfd as i32, ffi::slice_ptr(line[..]), 127, 50);
                var gport: u32 = 0;
                var ok = false;
                if rn > 0 {
                    let gp, gok = parse_connect_port(line[..rn]);
                    gport = gp;
                    ok = gok;
                }
                var slot: i64 = -1;
                if ok {
                    for i in MAX_VSOCK_CONNS {
                        if !st.conns[i].active { slot = i; break; }
                    }
                    if slot < 0 {
                        for i in MAX_VSOCK_CONNS {
                            if st.conns[i].active && !st.conns[i].connected {
                                if st.conns[i].host_fd >= 0 { hv_backend::fd_close(st.conns[i].host_fd); }
                                st.conns[i] = VsockConn {};
                                slot = i;
                                break;
                            }
                        }
                    }
                }
                if ok && slot >= 0 {
                    let hp = st.next_host_port;
                    st.next_host_port += 1;
                    if st.next_host_port > 60000 { st.next_host_port = 10000; }
                    st.conns[slot] = VsockConn {
                        active: true,
                        connected: false,
                        host_fd: cfd as i32,
                        host_port: hp,
                        guest_port: gport,
                        created_ns: now_ns,
                    };
                    var empty: u8[0] = [];
                    enqueue_rx(st, OP_REQUEST, hp, gport, 0, 0, empty[..]);
                    queued = true;
                } else {
                    hv_backend::fd_close(cfd as i32);
                }
            }
        }
    }

    // Keep each Virtio-Vsock RX packet <= 2048 bytes payload so hdr (44B) + payload (<=2048B)
    // always fits comfortably inside Linux 6.2+ sk_buff RX descriptors (4096 - skb_shared_info ~= 3732B).
    var buf: u8[2048] = [0; 2048];
    for i in MAX_VSOCK_CONNS {
        if !st.conns[i].active || !st.conns[i].connected || st.conns[i].host_fd < 0 { continue; }
        for _ in 16 {
            if st.rx_count >= 56 { break; }
            // Virtio-Vsock §5.10.6.3 flow control: never exceed guest peer_buf_alloc credit window.
            let in_flight: u32 = st.conns[i].tx_cnt - st.conns[i].peer_fwd_cnt;
            if in_flight >= st.conns[i].peer_buf_alloc {
                if !st.conns[i].credit_req_sent {
                    var empty: u8[0] = [];
                    enqueue_rx(st, OP_CREDIT_REQUEST, st.conns[i].host_port, st.conns[i].guest_port, 0, st.conns[i].fwd_cnt, empty[..]);
                    st.conns[i].credit_req_sent = true;
                    queued = true;
                }
                break;
            }
            let avail: u32 = st.conns[i].peer_buf_alloc - in_flight;
            let want: u64 = if avail < 2048 { avail as u64 } else { 2048 };
            let rn = hv_backend::fd_read_nb(st.conns[i].host_fd, ffi::slice_ptr(buf[..]), want, 0);
            if rn > 0 {
                enqueue_rx(st, OP_RW, st.conns[i].host_port, st.conns[i].guest_port, 0, st.conns[i].fwd_cnt, buf[..rn]);
                st.conns[i].tx_cnt += rn as u32;
                queued = true;
            } else if rn < 0 {
                // Host peer closed
                var empty: u8[0] = [];
                enqueue_rx(st, OP_SHUTDOWN, st.conns[i].host_port, st.conns[i].guest_port, 3, st.conns[i].fwd_cnt, empty[..]);
                hv_backend::fd_close(st.conns[i].host_fd);
                st.conns[i].host_fd = -1;
                st.conns[i].active = false;
                queued = true;
                break;
            } else {
                break;
            }
        }
    }
    return queued;
}

// Handle a packet transmitted by the Guest on TX queue (q1)
fn handle_guest_tx(st: VsockState&, pkt: const u8[:]) {
    if pkt.len < VSOCK_HDR_LEN { return; }
    let src_cid = rd64(pkt, 0);
    let dst_cid = rd64(pkt, 8);
    let src_port = rd32(pkt, 16);
    let dst_port = rd32(pkt, 20);
    let plen = rd32(pkt, 24) as i64;
    let op = rd16(pkt, 30);
    let _flags = rd32(pkt, 32);
    let peer_buf = rd32(pkt, 36);
    let peer_fwd = rd32(pkt, 40);
    let _ = src_cid;
    if dst_cid != VSOCK_HOST_CID { return; }

    let idx = find_conn(st, dst_port, src_port);
    if idx < 0 {
        if op == OP_REQUEST {
            // Guest tried connecting to host; reset cleanly unless handled
            var empty: u8[0] = [];
            enqueue_rx(st, OP_RST, dst_port, src_port, 0, 0, empty[..]);
        }
        return;
    }
    if peer_buf > 0 { st.conns[idx].peer_buf_alloc = peer_buf; }
    if peer_fwd != st.conns[idx].peer_fwd_cnt {
        st.conns[idx].peer_fwd_cnt = peer_fwd;
        st.conns[idx].credit_req_sent = false;
    }

    if op == OP_RESPONSE {
        st.conns[idx].connected = true;
        let ok_line = str("OK ", dst_port, "\n");
        let _ = hv_backend::fd_write_all(st.conns[idx].host_fd, ffi::slice_ptr(ok_line[..]), ok_line.len as u64);
    } else if op == OP_RW {
        if plen > 0 && VSOCK_HDR_LEN + plen <= pkt.len {
            let pay = pkt[VSOCK_HDR_LEN..(VSOCK_HDR_LEN + plen)];
            let _ = hv_backend::fd_write_all(st.conns[idx].host_fd, ffi::slice_ptr(pay), plen as u64);
            st.conns[idx].fwd_cnt += plen as u32;
            if (st.conns[idx].fwd_cnt % 65536) < (plen as u32) {
                var empty: u8[0] = [];
                enqueue_rx(st, OP_CREDIT_UPDATE, dst_port, src_port, 0, st.conns[idx].fwd_cnt, empty[..]);
            }
        }
    } else if op == OP_CREDIT_REQUEST {
        var empty: u8[0] = [];
        enqueue_rx(st, OP_CREDIT_UPDATE, dst_port, src_port, 0, st.conns[idx].fwd_cnt, empty[..]);
    } else if op == OP_SHUTDOWN || op == OP_RST {
        if op == OP_SHUTDOWN {
            var empty: u8[0] = [];
            enqueue_rx(st, OP_RST, dst_port, src_port, 0, st.conns[idx].fwd_cnt, empty[..]);
        }
        if st.conns[idx].host_fd >= 0 { hv_backend::fd_close(st.conns[idx].host_fd); }
        st.conns[idx] = VsockConn {};
    }
}

// Pop next RX packet serialized as 44-byte virtio_vsock_hdr + payload for Guest RX virtqueue (q0)
fn pop_rx_packet(st: VsockState&, out: u8[>..]&) -> bool {
    out.clear();
    if st.rx_count == 0 { return false; }
    let p = st.rx_queue[0];
    for i in 1..st.rx_count { st.rx_queue[i - 1] = st.rx_queue[i]; }
    st.rx_count -= 1;

    out.resize(VSOCK_HDR_LEN, 0);
    wr64(out[..], 0, VSOCK_HOST_CID);
    wr64(out[..], 8, VSOCK_GUEST_CID);
    wr32(out[..], 16, p.host_port);
    wr32(out[..], 20, p.guest_port);
    wr32(out[..], 24, p.blob_len as u32);
    wr16(out[..], 28, VSOCK_TYPE_STREAM);
    wr16(out[..], 30, p.op);
    wr32(out[..], 32, p.flags);
    wr32(out[..], 36, VSOCK_BUF_ALLOC);
    wr32(out[..], 40, p.fwd_cnt);
    if p.blob_len > 0 && p.blob_off + p.blob_len <= st.rx_blob.len {
        out.append(st.rx_blob[p.blob_off..(p.blob_off + p.blob_len)]);
    }
    if st.rx_count == 0 { st.rx_blob.clear(); }
    return true;
}
