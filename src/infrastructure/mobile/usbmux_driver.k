// Infrastructure Layer: Pure-K Native Apple `usbmuxd` Unix Domain Socket Client.
// Speaks Apple's binary-header + XML-plist protocol (version=1, msg_type=8 Plist) directly
// over `/var/run/usbmuxd` via `net::connect_unix` — zero libimobiledevice / idevice_id dependency.
// Implements `ReadBUID`, `ListDevices`, `ReadPairRecord`, and structured JSON diagnostics.

namespace mobile_usbmux_driver;

import std;
import os;
import net;
import base64;
import kboot_ddd;
import src.domain.mobile.device;
import src.domain.mobile.toolchain;

const USBMUX_VERSION_PLIST: u32 = 1;
const USBMUX_MSG_PLIST: u32 = 8;
const USBMUX_MAX_PACKET: i64 = 1048576; // 1 MiB fail-closed cap

struct UsbMuxDevice {
    device_id: i32 = 0,
    product_id: i32 = 0,
    udid: u8[..63] = "",
    connection_type: u8[..23] = "USB",
}

fn resolve_socket_path(out: u8[>..]&) {
    out.clear();
    var env_p: u8[>..] = [];
    if env("KACT_USBMUXD_SOCKET", env_p) && env_p.len > 0 {
        out.append(env_p[..]);
        return;
    }
    out.append("/var/run/usbmuxd");
}

fn push_u32_le(out: u8[>..]&, v: u32) {
    out.push((v & 255) as! u8);
    out.push(((v >> 8) & 255) as! u8);
    out.push(((v >> 16) & 255) as! u8);
    out.push(((v >> 24) & 255) as! u8);
}

fn read_u32_le(buf: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > buf.len { return 0; }
    let b0: u32 = buf[off];
    let b1: u32 = buf[off + 1];
    let b2: u32 = buf[off + 2];
    let b3: u32 = buf[off + 3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn push_u32_be(out: u8[>..]&, v: u32) {
    out.push(((v >> 24) & 255) as! u8);
    out.push(((v >> 16) & 255) as! u8);
    out.push(((v >> 8) & 255) as! u8);
    out.push((v & 255) as! u8);
}

fn read_u32_be(buf: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > buf.len { return 0; }
    let b0: u32 = buf[off];
    let b1: u32 = buf[off + 1];
    let b2: u32 = buf[off + 2];
    let b3: u32 = buf[off + 3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

fn htons_u16(port: i32) -> i32 {
    let p = port & 65535;
    return ((p & 255) << 8) | ((p >> 8) & 255);
}

fn jesc(out: u8[>..]&, s: const u8[:]) {
    for i in s.len {
        let ch = s[i];
        if ch == '"' { out.append("\\\""); }
        else if ch == '\\' { out.append("\\\\"); }
        else if ch == '\n' { out.append("\\n"); }
        else if ch == '\r' { out.append("\\r"); }
        else if ch >= 32 { out.push(ch); }
    }
}

// Send one XML-plist packet over `/var/run/usbmuxd` and receive the complete XML-plist response body.
fn plist_rpc(req_xml: const u8[:], tag: u32, resp_xml_out: u8[>..]&) -> bool {
    resp_xml_out.clear();
    var sock_p: u8[>..] = [];
    resolve_socket_path(sock_p);
    if sock_p.len == 0 || !file_exists(sock_p[..]) { return false; }

    let fd = net::connect_unix(sock_p[..]);
    if fd < 0 { return false; }
    defer net::close(fd);
    let _ = net::set_timeout(fd, 2500, 2500);

    let total_len: u32 = (16 + req_xml.len) as! u32;
    var pkt: u8[>..] = [];
    push_u32_le(pkt, total_len);
    push_u32_le(pkt, USBMUX_VERSION_PLIST);
    push_u32_le(pkt, USBMUX_MSG_PLIST);
    push_u32_le(pkt, tag);
    pkt.append(req_xml);
    if !net::write_all(fd, pkt[..]) { return false; }

    // Read 16-byte header + full payload loop (Unix SOCK_STREAM may fragment).
    var raw: u8[>..] = [];
    var expected: i64 = 16;
    var reads: i32 = 0;
    while raw.len < expected && reads < 4096 {
        let want = expected - raw.len;
        let chunk = if want > 16384 { 16384 } else if want < 4096 { 4096 } else { want };
        let n = net::read(fd, raw, chunk);
        if n <= 0 { break; }
        reads += 1;
        if expected == 16 && raw.len >= 16 {
            let hdr_len = read_u32_le(raw[..], 0) as i64;
            if hdr_len < 16 || hdr_len > USBMUX_MAX_PACKET { return false; }
            expected = hdr_len;
        }
    }
    if raw.len < 16 || raw.len < expected { return false; }
    resp_xml_out.append(raw[16..expected]);
    return resp_xml_out.len > 0;
}

fn xml_extract_tag_after_key(xml: const u8[:], key_name: const u8[:], tag_open: const u8[:], tag_close: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    let needle = str("<key>", key_name, "</key>");
    let ki = find(xml, needle[..]);
    if ki < 0 { return false; }
    let after_key = xml[ki + needle.len..];
    let oi = find(after_key, tag_open);
    if oi < 0 { return false; }
    let val_start = after_key[oi + tag_open.len..];
    let ci = find(val_start, tag_close);
    if ci < 0 { return false; }
    out.append(trim(val_start[..ci]));
    return true;
}

fn parse_i32_dec(s: const u8[:]) -> i32 {
    var acc: i32 = 0;
    for i in s.len {
        let ch = s[i];
        if ch >= '0' && ch <= '9' {
            let d: i32 = ch - '0';
            if acc < 200000000 { acc = acc * 10 + d; }
        }
    }
    return acc;
}

// Query host's unique usbmuxd BUID (`MessageType = ReadBUID`).
// Succeeds on any live macOS/Linux host with usbmuxd running, even with 0 plugged phones.
fn read_buid(buid_out: u8[>..]&) -> bool {
    buid_out.clear();
    let req = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>ClientVersionString</key><string>kact-mobile-1.0</string><key>MessageType</key><string>ReadBUID</string><key>ProgName</key><string>kact</string></dict></plist>";
    var resp: u8[>..] = [];
    if !plist_rpc(req, 1, resp) { return false; }
    return xml_extract_tag_after_key(resp[..], "BUID", "<string>", "</string>", buid_out) && buid_out.len > 0;
}

// List attached physical iOS devices (`MessageType = ListDevices`).
fn list_usb_devices(out_devs: UsbMuxDevice[>..]&, note_out: u8[>..]&) -> bool {
    out_devs.clear();
    note_out.clear();
    let req = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>ClientVersionString</key><string>kact-mobile-1.0</string><key>MessageType</key><string>ListDevices</string><key>ProgName</key><string>kact</string></dict></plist>";
    var resp: u8[>..] = [];
    if !plist_rpc(req, 2, resp) {
        note_out.append("usbmuxd socket unreachable");
        return false;
    }

    // Parse each `<key>SerialNumber</key>` block inside `<key>DeviceList</key>`.
    let dl_idx = find(resp[..], "<key>DeviceList</key>");
    if dl_idx < 0 {
        note_out.append("usbmuxd ok (0 devices)");
        return true;
    }
    var pos: i64 = dl_idx;
    while pos < resp.len && out_devs.len < 16 {
        let rem = resp[pos..];
        let di = find(rem, "<key>DeviceID</key>");
        if di < 0 { break; }
        let after_di = rem[di + 19..];
        let next_di = find(after_di, "<key>DeviceID</key>");
        let slice = if next_di >= 0 { rem[di..di + 19 + next_di] } else { rem[di..] };
        var dev_id_s: u8[>..] = [];
        let _ = xml_extract_tag_after_key(slice, "DeviceID", "<integer>", "</integer>", dev_id_s);
        var udid_s: u8[>..] = [];
        let ok_u = xml_extract_tag_after_key(slice, "SerialNumber", "<string>", "</string>", udid_s);
        var conn_s: u8[>..] = [];
        let ok_c = xml_extract_tag_after_key(slice, "ConnectionType", "<string>", "</string>", conn_s);
        var prod_s: u8[>..] = [];
        let _ = xml_extract_tag_after_key(slice, "ProductID", "<integer>", "</integer>", prod_s);
        if ok_u && udid_s.len > 0 {
            out_devs.push(UsbMuxDevice {
                device_id: parse_i32_dec(dev_id_s[..]),
                product_id: parse_i32_dec(prod_s[..]),
                udid: kboot_ddd::clip(udid_s[..], 63),
                connection_type: kboot_ddd::clip(if ok_c && conn_s.len > 0 { conn_s[..] } else { "USB" }, 23),
            });
        }
        pos = pos + di + 19;
    }
    note_out.append(str("usbmuxd ok (", out_devs.len, " USB/WiFi iOS devices)")[..]);
    return true;
}

// Fetch decoded lockdown pairing plist directly from `/var/run/usbmuxd` (`MessageType = ReadPairRecord`).
fn read_pair_record(udid: const u8[:], plist_out: u8[>..]&) -> bool {
    plist_out.clear();
    if !mobile_toolchain_ctx::validate_udid(udid) { return false; }
    var req: u8[>..] = [];
    req.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>ClientVersionString</key><string>kact-mobile-1.0</string><key>MessageType</key><string>ReadPairRecord</string><key>PairRecordID</key><string>");
    req.append(udid);
    req.append("</string><key>ProgName</key><string>kact</string></dict></plist>");
    var resp: u8[>..] = [];
    if !plist_rpc(req[..], 3, resp) { return false; }
    var b64_raw: u8[>..] = [];
    if !xml_extract_tag_after_key(resp[..], "PairRecordData", "<data>", "</data>", b64_raw) { return false; }
    var clean_b64: u8[>..] = [];
    for i in b64_raw.len {
        let ch = b64_raw[i];
        if ch != ' ' && ch != '\n' && ch != '\r' && ch != '\t' { clean_b64.push(ch); }
    }
    if clean_b64.len == 0 { return false; }
    return base64::decode(plist_out, clean_b64[..]);
}

// Append physical USB/WiFi iOS devices discovered via usbmuxd into unified HostMobileDevice list.
fn append_usb_host_devices(devices_out: mobile_device_ctx::HostMobileDevice[>..]&) -> i32 {
    var usb_devs: UsbMuxDevice[>..] = [];
    var note: u8[>..] = [];
    if !list_usb_devices(usb_devs, note) { return 0; }
    var added: i32 = 0;
    for i in usb_devs.len {
        if devices_out.len >= 32 { break; }
        let d = usb_devs[i];
        devices_out.push(mobile_device_ctx::HostMobileDevice {
            platform: mobile_device_ctx::PLATFORM_IOS,
            udid: d.udid,
            name: kboot_ddd::clip(str("iOS Device (", d.connection_type[..], ")")[..], 63),
            runtime: kboot_ddd::clip(str("usbmuxd #", d.device_id)[..], 47),
            state: "Connected",
        });
        added += 1;
    }
    return added;
}

// Open a Pure-K USB TCP tunnel via usbmuxd `MessageType = Connect` (returns upgraded stream fd >= 0, caller closes).
fn connect_device_port(device_id: i32, port: i32) -> i64 {
    if device_id <= 0 || port <= 0 || port > 65535 { return -1; }
    var sock_p: u8[>..] = [];
    resolve_socket_path(sock_p);
    if sock_p.len == 0 || !file_exists(sock_p[..]) { return -1; }
    let fd = net::connect_unix(sock_p[..]);
    if fd < 0 { return -1; }
    let _ = net::set_timeout(fd, 2500, 2500);
    let port_be = htons_u16(port);
    var req: u8[>..] = [];
    req.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>ClientVersionString</key><string>kmobile-1.0</string><key>DeviceID</key><integer>");
    req.append(str(device_id)[..]);
    req.append("</integer><key>MessageType</key><string>Connect</string><key>PortNumber</key><integer>");
    req.append(str(port_be)[..]);
    req.append("</integer><key>ProgName</key><string>kmobile</string></dict></plist>");
    var pkt: u8[>..] = [];
    push_u32_le(pkt, (16 + req.len) as! u32);
    push_u32_le(pkt, USBMUX_VERSION_PLIST);
    push_u32_le(pkt, USBMUX_MSG_PLIST);
    push_u32_le(pkt, 4);
    pkt.append(req[..]);
    if !net::write_all(fd, pkt[..]) { net::close(fd); return -1; }
    var raw: u8[>..] = [];
    var expected: i64 = 16;
    var reads: i32 = 0;
    while raw.len < expected && reads < 2048 {
        let want = expected - raw.len;
        let chunk = if want > 16384 { 16384 } else { want };
        let n = net::read(fd, raw, chunk);
        if n <= 0 { break; }
        reads += 1;
        if expected == 16 && raw.len >= 16 {
            let hdr_len = read_u32_le(raw[..], 0) as i64;
            if hdr_len < 16 || hdr_len > USBMUX_MAX_PACKET { net::close(fd); return -1; }
            expected = hdr_len;
        }
    }
    if raw.len < expected { net::close(fd); return -1; }
    var num_s: u8[>..] = [];
    if !xml_extract_tag_after_key(raw[16..expected], "Number", "<integer>", "</integer>", num_s) || parse_i32_dec(num_s[..]) != 0 {
        net::close(fd);
        return -1;
    }
    return fd;
}

// Perform one 4-byte big-endian length-prefixed XML-plist RPC over an active lockdownd stream fd.
fn lockdownd_rpc(fd: i64, req_xml: const u8[:], resp_xml_out: u8[>..]&) -> bool {
    resp_xml_out.clear();
    if fd < 0 || req_xml.len == 0 || req_xml.len > USBMUX_MAX_PACKET { return false; }
    var pkt: u8[>..] = [];
    push_u32_be(pkt, req_xml.len as! u32);
    pkt.append(req_xml);
    if !net::write_all(fd, pkt[..]) { return false; }
    var hdr: u8[>..] = [];
    var r1: i32 = 0;
    while hdr.len < 4 && r1 < 16 {
        let n = net::read(fd, hdr, 4 - hdr.len);
        if n <= 0 { return false; }
        r1 += 1;
    }
    let body_len = read_u32_be(hdr[..], 0) as i64;
    if body_len <= 0 || body_len > USBMUX_MAX_PACKET { return false; }
    var r2: i32 = 0;
    while resp_xml_out.len < body_len && r2 < 4096 {
        let want = body_len - resp_xml_out.len;
        let chunk = if want > 16384 { 16384 } else { want };
        let n = net::read(fd, resp_xml_out, chunk);
        if n <= 0 { break; }
        r2 += 1;
    }
    return resp_xml_out.len == body_len;
}

// Tunnel to iOS lockdownd (port 62078) over usbmuxd and execute `QueryType` handshake.
fn lockdownd_query_type(device_id: i32, type_out: u8[>..]&) -> bool {
    type_out.clear();
    let fd = connect_device_port(device_id, 62078);
    if fd < 0 { return false; }
    defer net::close(fd);
    let req = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>Label</key><string>kmobile</string><key>Request</key><string>QueryType</string></dict></plist>";
    var resp: u8[>..] = [];
    if !lockdownd_rpc(fd, req, resp) { return false; }
    return xml_extract_tag_after_key(resp[..], "Type", "<string>", "</string>", type_out) && type_out.len > 0;
}

fn probe_usbmux_ex_json(probe_lockdown: bool, out: u8[>..]&) -> bool {
    out.clear();
    var sock_p: u8[>..] = [];
    resolve_socket_path(sock_p);
    let sock_exists = file_exists(sock_p[..]);
    var buid: u8[>..] = [];
    let ok_buid = if sock_exists { read_buid(buid) } else { false };
    var devs: UsbMuxDevice[>..] = [];
    var note: u8[>..] = [];
    let ok_list = if sock_exists { list_usb_devices(devs, note) } else { false };
    var ld_type: u8[>..] = [];
    if probe_lockdown && devs.len > 0 {
        let _ = lockdownd_query_type(devs[0].device_id, ld_type);
    }

    out.append("{\"ok\":"); out.append(if ok_buid || ok_list { "true" } else { "false" });
    out.append(",\"socket_path\":\""); jesc(out, sock_p[..]);
    out.append("\",\"socket_exists\":"); out.append(if sock_exists { "true" } else { "false" });
    out.append(",\"protocol\":\"usbmuxd-v1-plist\"");
    out.append(",\"buid\":\""); jesc(out, buid[..]);
    out.append("\",\"device_count\":"); out.append(str(devs.len)[..]);
    if probe_lockdown {
        out.append(",\"lockdown_type\":\""); jesc(out, ld_type[..]); out.append("\"");
    }
    out.append(",\"note\":\""); jesc(out, note[..]);
    out.append("\",\"devices\":[");
    for i in devs.len {
        if i > 0 { out.push(','); }
        out.append("{\"device_id\":"); out.append(str(devs[i].device_id)[..]);
        out.append(",\"product_id\":"); out.append(str(devs[i].product_id)[..]);
        out.append(",\"udid\":\""); jesc(out, devs[i].udid[..]);
        out.append("\",\"connection_type\":\""); jesc(out, devs[i].connection_type[..]);
        out.append("\"}");
    }
    out.append("]}");
    return ok_buid || ok_list;
}

fn probe_usbmux_json(out: u8[>..]&) -> bool {
    return probe_usbmux_ex_json(false, out);
}
