// Infrastructure Layer: Pure-K Virtio-Net (Device ID 1) Zero-Privilege Userspace NAT Stack.
// Provides DHCP (10.0.2.15/24, gw/dns 10.0.2.2), ARP, ICMP echo, UDP/DNS forwarding, and
// TCP NAT over host BSD sockets (zero root, zero TUN/TAP, 100% Full SIP compatible).

namespace virtio_net;

import std;
import ffi;
import .hv_backend;

const VNET_HDR_LEN: i64 = 12;
const ETH_HDR_LEN: i64 = 14;
const MAX_TCP_FLOWS: i64 = 16;
const MAX_UDP_FLOWS: i64 = 16;

// Subnet: 10.0.2.0/24 (Guest = 10.0.2.15, Host GW/DNS = 10.0.2.2)
const GUEST_IP: u32 = 0x0A00020F;
const GW_IP: u32 = 0x0A000202;
const SUBNET_MASK: u32 = 0xFFFFFF00;

struct TcpFlow {
    active: bool = false,
    fd: i32 = -1,
    guest_port: u16 = 0,
    remote_ip: u32 = 0,
    remote_port: u16 = 0,
    guest_seq: u32 = 0,
    host_seq: u32 = 0,
    established: bool = false,
}

struct UdpFlow {
    active: bool = false,
    fd: i32 = -1,
    guest_port: u16 = 0,
    remote_ip: u32 = 0,
    remote_port: u16 = 0,
}

struct NetFrameDesc {
    off: i64 = 0,
    len: i64 = 0,
}

struct VirtioNetState {
    enabled: bool = false,
    guest_mac: u8[6] = [0x52, 0x54, 0x00, 0x4B, 0x56, 0x01],
    gw_mac: u8[6] = [0x52, 0x54, 0x00, 0x4B, 0x56, 0x02],
    upstream_dns_be: u32 = 0x01010101, // 1.1.1.1 in network byte order (symmetric)
    ip_id: u16 = 1,
    tcp_flows: TcpFlow[16] = [TcpFlow {}; 16],
    udp_flows: UdpFlow[16] = [UdpFlow {}; 16],
    rx_frames: NetFrameDesc[64] = [NetFrameDesc {}; 64],
    rx_count: i64 = 0,
    rx_blob: u8[>..] = [],
}

fn rd16_be(b: const u8[:], o: i64) -> u16 {
    return ((b[o] as u16) << 8) | (b[o + 1] as u16);
}

fn rd32_be(b: const u8[:], o: i64) -> u32 {
    return ((b[o] as u32) << 24) | ((b[o + 1] as u32) << 16) | ((b[o + 2] as u32) << 8) | (b[o + 3] as u32);
}

fn wr16_be(b: u8[:], o: i64, v: u16) {
    b[o] = ((v >> 8) & 0xFF) as u8;
    b[o + 1] = (v & 0xFF) as u8;
}

fn wr32_be(b: u8[:], o: i64, v: u32) {
    b[o] = ((v >> 24) & 0xFF) as u8;
    b[o + 1] = ((v >> 16) & 0xFF) as u8;
    b[o + 2] = ((v >> 8) & 0xFF) as u8;
    b[o + 3] = (v & 0xFF) as u8;
}

fn ip_to_be_net(ip_host: u32) -> u32 {
    // Convert host-order 0x0A000202 into big-endian memory layout for sin_addr.s_addr (on LE ARM64)
    return ((ip_host & 0xFF) << 24) | (((ip_host >> 8) & 0xFF) << 16) | (((ip_host >> 16) & 0xFF) << 8) | ((ip_host >> 24) & 0xFF);
}

fn inet_checksum(b: const u8[:]) -> u16 {
    var sum: u32 = 0;
    var i: i64 = 0;
    while i + 1 < b.len {
        sum += ((b[i] as u32) << 8) | (b[i + 1] as u32);
        i += 2;
    }
    if i < b.len { sum += (b[i] as u32) << 8; }
    while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16); }
    return (~sum & 0xFFFF) as u16;
}

fn tcp_udp_checksum(src_ip: u32, dst_ip: u32, proto: u8, seg: const u8[:]) -> u16 {
    var sum: u32 = 0;
    sum += (src_ip >> 16) & 0xFFFF;
    sum += src_ip & 0xFFFF;
    sum += (dst_ip >> 16) & 0xFFFF;
    sum += dst_ip & 0xFFFF;
    sum += proto as u32;
    sum += seg.len as u32;
    var i: i64 = 0;
    while i + 1 < seg.len {
        sum += ((seg[i] as u32) << 8) | (seg[i + 1] as u32);
        i += 2;
    }
    if i < seg.len { sum += (seg[i] as u32) << 8; }
    while (sum >> 16) != 0 { sum = (sum & 0xFFFF) + (sum >> 16); }
    return (~sum & 0xFFFF) as u16;
}

fn enqueue_eth(st: VirtioNetState&, dst_mac: const u8[:], eth_type: u16, payload: const u8[:]) {
    if st.rx_count >= 64 || st.rx_blob.len + VNET_HDR_LEN + ETH_HDR_LEN + payload.len > 1048576 { return; }
    var frame: u8[>..] = [];
    frame.resize(VNET_HDR_LEN + ETH_HDR_LEN, 0);
    for i in 6 { frame[VNET_HDR_LEN + i] = dst_mac[i]; }
    for i in 6 { frame[VNET_HDR_LEN + 6 + i] = st.gw_mac[i]; }
    wr16_be(frame[..], VNET_HDR_LEN + 12, eth_type);
    frame.append(payload);
    let off = st.rx_blob.len;
    st.rx_blob.append(frame[..]);
    st.rx_frames[st.rx_count] = NetFrameDesc { off: off, len: frame.len };
    st.rx_count += 1;
}

fn send_ipv4(st: VirtioNetState&, src_ip: u32, dst_ip: u32, proto: u8, payload: const u8[:]) {
    var pkt: u8[>..] = [];
    pkt.resize(20, 0);
    pkt[0] = 0x45;
    wr16_be(pkt[..], 2, (20 + payload.len) as u16);
    st.ip_id += 1;
    wr16_be(pkt[..], 4, st.ip_id);
    pkt[8] = 64;
    pkt[9] = proto;
    wr32_be(pkt[..], 12, src_ip);
    wr32_be(pkt[..], 16, dst_ip);
    wr16_be(pkt[..], 10, inet_checksum(pkt[..20]));
    pkt.append(payload);
    enqueue_eth(st, st.guest_mac[..], 0x0800, pkt[..]);
}

fn send_udp_to_guest(st: VirtioNetState&, src_ip: u32, dst_ip: u32, src_port: u16, dst_port: u16, data: const u8[:]) {
    var u: u8[>..] = [];
    u.resize(8, 0);
    wr16_be(u[..], 0, src_port);
    wr16_be(u[..], 2, dst_port);
    wr16_be(u[..], 4, (8 + data.len) as u16);
    u.append(data);
    wr16_be(u[..], 6, tcp_udp_checksum(src_ip, dst_ip, 17, u[..]));
    send_ipv4(st, src_ip, dst_ip, 17, u[..]);
}

fn send_tcp_to_guest(st: VirtioNetState&, fl: TcpFlow&, flags: u8, data: const u8[:]) {
    var t: u8[>..] = [];
    t.resize(20, 0);
    wr16_be(t[..], 0, fl.remote_port);
    wr16_be(t[..], 2, fl.guest_port);
    wr32_be(t[..], 4, fl.host_seq);
    wr32_be(t[..], 8, fl.guest_seq);
    t[12] = 0x50; // 20-byte header
    t[13] = flags;
    wr16_be(t[..], 14, 32768);
    if data.len > 0 { t.append(data); }
    wr16_be(t[..], 16, tcp_udp_checksum(fl.remote_ip, GUEST_IP, 6, t[..]));
    send_ipv4(st, fl.remote_ip, GUEST_IP, 6, t[..]);
    if (flags & 0x02) != 0 || (flags & 0x01) != 0 { fl.host_seq += 1; }
    fl.host_seq += data.len as u32;
}

fn handle_dhcp(st: VirtioNetState&, bootp: const u8[:]) {
    if bootp.len < 244 || bootp[0] != 1 { return; }
    var msg_type: u8 = 0;
    var p: i64 = 240;
    while p < bootp.len && bootp[p] != 255 {
        let opt = bootp[p];
        if opt == 0 { p += 1; continue; }
        if p + 1 >= bootp.len { break; }
        let olen = bootp[p + 1] as i64;
        if opt == 53 && olen >= 1 && p + 2 < bootp.len { msg_type = bootp[p + 2]; }
        p += 2 + olen;
    }
    let reply_type: u8 = if msg_type == 1 { 2 } else if msg_type == 3 { 5 } else { return; };

    var rep: u8[>..] = [];
    rep.resize(240, 0);
    rep[0] = 2; rep[1] = 1; rep[2] = 6;
    for i in 4 { rep[4 + i] = bootp[4 + i]; } // xid
    wr32_be(rep[..], 16, GUEST_IP); // yiaddr
    wr32_be(rep[..], 20, GW_IP);    // siaddr
    for i in 6 { rep[28 + i] = bootp[28 + i]; } // chaddr
    rep[236] = 99; rep[237] = 130; rep[238] = 83; rep[239] = 99; // magic cookie
    // Option 53: DHCP message type
    rep.push(53); rep.push(1); rep.push(reply_type);
    // Option 54: Server ID
    rep.push(54); rep.push(4); rep.push(10); rep.push(0); rep.push(2); rep.push(2);
    // Option 51: Lease time (86400s)
    rep.push(51); rep.push(4); rep.push(0); rep.push(1); rep.push(81); rep.push(128);
    // Option 1: Subnet mask
    rep.push(1); rep.push(4); rep.push(255); rep.push(255); rep.push(255); rep.push(0);
    // Option 3: Router
    rep.push(3); rep.push(4); rep.push(10); rep.push(0); rep.push(2); rep.push(2);
    // Option 6: DNS
    rep.push(6); rep.push(4); rep.push(10); rep.push(0); rep.push(2); rep.push(2);
    rep.push(255);
    send_udp_to_guest(st, GW_IP, 0xFFFFFFFF, 67, 68, rep[..]);
}

fn handle_guest_tx(st: VirtioNetState&, frame: const u8[:]) {
    if !st.enabled || frame.len < VNET_HDR_LEN + ETH_HDR_LEN { return; }
    let eth = frame[VNET_HDR_LEN..];
    let eth_type = rd16_be(eth, 12);

    if eth_type == 0x0806 && eth.len >= ETH_HDR_LEN + 28 {
        // ARP request -> reply for GW_IP (10.0.2.2)
        let arp = eth[ETH_HDR_LEN..];
        if rd16_be(arp, 6) == 1 && rd32_be(arp, 24) == GW_IP {
            var rep: u8[28] = [0; 28];
            wr16_be(rep[..], 0, 1); wr16_be(rep[..], 2, 0x0800);
            rep[4] = 6; rep[5] = 4; wr16_be(rep[..], 6, 2);
            for i in 6 { rep[8 + i] = st.gw_mac[i]; }
            wr32_be(rep[..], 14, GW_IP);
            for i in 6 { rep[18 + i] = arp[8 + i]; }
            wr32_be(rep[..], 24, rd32_be(arp, 14));
            enqueue_eth(st, arp[8..14], 0x0806, rep[..]);
        }
        return;
    }

    if eth_type != 0x0800 || eth.len < ETH_HDR_LEN + 20 { return; }
    let ip = eth[ETH_HDR_LEN..];
    let ihl = ((ip[0] & 0x0F) as i64) * 4;
    if ihl < 20 || ihl > ip.len { return; }
    let proto = ip[9];
    let src_ip = rd32_be(ip, 12);
    let dst_ip = rd32_be(ip, 16);
    let l4 = ip[ihl..];

    if proto == 1 && l4.len >= 8 && l4[0] == 8 {
        // ICMP Echo Request -> Echo Reply
        var rep: u8[>..] = [];
        rep.append(l4);
        rep[0] = 0; rep[2] = 0; rep[3] = 0;
        wr16_be(rep[..], 2, inet_checksum(rep[..]));
        send_ipv4(st, dst_ip, src_ip, 1, rep[..]);
        return;
    }

    if proto == 17 && l4.len >= 8 {
        let sport = rd16_be(l4, 0);
        let dport = rd16_be(l4, 2);
        let udata = l4[8..];
        if dport == 67 { handle_dhcp(st, udata); return; }
        // Forward UDP (including DNS to 10.0.2.2:53 -> upstream_dns_be:53)
        let real_ip_be = if dst_ip == GW_IP && dport == 53 { st.upstream_dns_be } else { ip_to_be_net(dst_ip) };
        var slot: i64 = -1;
        for i in MAX_UDP_FLOWS {
            if st.udp_flows[i].active && st.udp_flows[i].guest_port == sport && st.udp_flows[i].remote_ip == dst_ip && st.udp_flows[i].remote_port == dport {
                slot = i; break;
            }
            if slot < 0 && !st.udp_flows[i].active { slot = i; }
        }
        if slot >= 0 {
            if !st.udp_flows[slot].active {
                let ufd = hv_backend::udp_open_nb();
                if ufd < 0 { return; }
                st.udp_flows[slot] = UdpFlow { active: true, fd: ufd as i32, guest_port: sport, remote_ip: dst_ip, remote_port: dport };
            }
            let _ = hv_backend::udp_sendto_raw(st.udp_flows[slot].fd, ffi::slice_ptr(udata), udata.len as u64, real_ip_be, dport);
        }
        return;
    }

    if proto == 6 && l4.len >= 20 {
        let sport = rd16_be(l4, 0);
        let dport = rd16_be(l4, 2);
        let seq = rd32_be(l4, 4);
        let doff = (((l4[12] >> 4) & 0xF) as i64) * 4;
        let flags = l4[13];
        if doff < 20 || doff > l4.len { return; }
        let tdata = l4[doff..];

        var idx: i64 = -1;
        for i in MAX_TCP_FLOWS {
            if st.tcp_flows[i].active && st.tcp_flows[i].guest_port == sport && st.tcp_flows[i].remote_ip == dst_ip && st.tcp_flows[i].remote_port == dport {
                idx = i; break;
            }
        }
        if (flags & 0x02) != 0 && idx < 0 {
            // SYN -> initiate host TCP connect
            for i in MAX_TCP_FLOWS { if !st.tcp_flows[i].active { idx = i; break; } }
            if idx < 0 { return; }
            let fd = hv_backend::tcp_connect_nb(ip_to_be_net(dst_ip), dport);
            if fd < 0 { return; }
            st.tcp_flows[idx] = TcpFlow {
                active: true, fd: fd as i32, guest_port: sport, remote_ip: dst_ip, remote_port: dport,
                guest_seq: seq + 1, host_seq: 0x100000 + (idx as u32) * 4096, established: true,
            };
            var empty: u8[0] = [];
            send_tcp_to_guest(st, st.tcp_flows[idx], 0x12, empty[..]); // SYN+ACK
            return;
        }
        if idx < 0 { return; }
        if (flags & 0x04) != 0 || (flags & 0x01) != 0 {
            if (flags & 0x01) != 0 {
                st.tcp_flows[idx].guest_seq = seq + (tdata.len as u32) + 1;
                var empty: u8[0] = [];
                send_tcp_to_guest(st, st.tcp_flows[idx], 0x11, empty[..]); // FIN+ACK
            }
            hv_backend::fd_close(st.tcp_flows[idx].fd);
            st.tcp_flows[idx] = TcpFlow {};
            return;
        }
        if tdata.len > 0 {
            let _ = hv_backend::fd_write_all(st.tcp_flows[idx].fd, ffi::slice_ptr(tdata), tdata.len as u64);
            st.tcp_flows[idx].guest_seq = seq + (tdata.len as u32);
            var empty: u8[0] = [];
            send_tcp_to_guest(st, st.tcp_flows[idx], 0x10, empty[..]); // ACK
        }
    }
}

fn poll_host_io(st: VirtioNetState&) -> bool {
    if !st.enabled { return false; }
    var queued = false;
    var buf: u8[1400] = [0; 1400];
    for i in MAX_UDP_FLOWS {
        if !st.udp_flows[i].active { continue; }
        let rn = hv_backend::udp_recvfrom_nb(st.udp_flows[i].fd, ffi::slice_ptr(buf[..]), 1400);
        if rn > 0 {
            send_udp_to_guest(st, st.udp_flows[i].remote_ip, GUEST_IP, st.udp_flows[i].remote_port, st.udp_flows[i].guest_port, buf[..rn]);
            queued = true;
        }
    }
    for i in MAX_TCP_FLOWS {
        if !st.tcp_flows[i].active || !st.tcp_flows[i].established { continue; }
        let rn = hv_backend::fd_read_nb(st.tcp_flows[i].fd, ffi::slice_ptr(buf[..]), 1400, 0);
        if rn > 0 {
            send_tcp_to_guest(st, st.tcp_flows[i], 0x18, buf[..rn]); // PSH+ACK
            queued = true;
        } else if rn < 0 {
            var empty: u8[0] = [];
            send_tcp_to_guest(st, st.tcp_flows[i], 0x11, empty[..]); // FIN+ACK
            hv_backend::fd_close(st.tcp_flows[i].fd);
            st.tcp_flows[i] = TcpFlow {};
            queued = true;
        }
    }
    return queued;
}

fn pop_rx_frame(st: VirtioNetState&, out: u8[>..]&) -> bool {
    out.clear();
    if st.rx_count == 0 { return false; }
    let d = st.rx_frames[0];
    for i in 1..st.rx_count { st.rx_frames[i - 1] = st.rx_frames[i]; }
    st.rx_count -= 1;
    if d.len > 0 && d.off + d.len <= st.rx_blob.len {
        out.append(st.rx_blob[d.off..(d.off + d.len)]);
    }
    if st.rx_count == 0 { st.rx_blob.clear(); }
    return out.len > 0;
}

fn close_net(st: VirtioNetState&) {
    for i in MAX_TCP_FLOWS {
        if st.tcp_flows[i].active && st.tcp_flows[i].fd >= 0 { hv_backend::fd_close(st.tcp_flows[i].fd); }
        st.tcp_flows[i] = TcpFlow {};
    }
    for i in MAX_UDP_FLOWS {
        if st.udp_flows[i].active && st.udp_flows[i].fd >= 0 { hv_backend::fd_close(st.udp_flows[i].fd); }
        st.udp_flows[i] = UdpFlow {};
    }
    st.enabled = false;
}
