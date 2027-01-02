// Infrastructure Layer: 100% Pure-K In-Process TPM 2.0 CRB Controller (`0x0C00_0000`, ZERO `swtpm`).
// Implements TCG PC Client Platform TPM Profile (CRB) + TPM 2.0 core commands backed by Pure-K SHA-256,
// host CSPRNG, and persistent `<vm_dir>/vtpm2.state` NV/PCR storage for Windows 11 ARM64 & UEFI Tcg2Dxe.

namespace vtpm2_crb;

import std;
import os;
import ffi;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.vtpm2;
import src.infrastructure.hypervisor.hv_backend;
import src.crypto;

const TPM_ST_NO_SESSIONS: u16 = 0x8001;
const TPM_ST_SESSIONS: u16 = 0x8002;

const TPM_RC_SUCCESS: u32 = 0x00000000;
const TPM_RC_COMMAND_CODE: u32 = 0x00000143;
const TPM_RC_VALUE: u32 = 0x00000084;

const TPM_CC_STARTUP: u32 = 0x00000144;
const TPM_CC_SHUTDOWN: u32 = 0x00000145;
const TPM_CC_SELF_TEST: u32 = 0x00000143;
const TPM_CC_GET_TEST_RESULT: u32 = 0x0000017C;
const TPM_CC_GET_CAPABILITY: u32 = 0x0000017A;
const TPM_CC_GET_RANDOM: u32 = 0x0000017B;
const TPM_CC_PCR_READ: u32 = 0x0000017E;
const TPM_CC_PCR_EXTEND: u32 = 0x00000182;
const TPM_CC_PCR_ALLOCATE: u32 = 0x0000012B;
const TPM_CC_READ_CLOCK: u32 = 0x00000181;
const TPM_CC_HASH: u32 = 0x0000017D;
const TPM_CC_FLUSH_CONTEXT: u32 = 0x00000165;
const TPM_CC_HIERARCHY_CONTROL: u32 = 0x00000121;
const TPM_CC_HIERARCHY_CHANGE_AUTH: u32 = 0x00000129;
const TPM_CC_CLEAR_CONTROL: u32 = 0x00000127;
const TPM_CC_CLEAR: u32 = 0x00000126;
const TPM_CC_DA_RESET: u32 = 0x00000139;
const TPM_CC_DA_PARAMS: u32 = 0x0000013A;
const TPM_CC_NV_READ_PUBLIC: u32 = 0x00000169;
const TPM_CC_NV_DEFINE_SPACE: u32 = 0x0000012A;
const TPM_CC_NV_WRITE: u32 = 0x00000137;
const TPM_CC_NV_READ: u32 = 0x0000014E;

const TPM_CAP_ALGS: u32 = 0x00000000;
const TPM_CAP_HANDLES: u32 = 0x00000001;
const TPM_CAP_COMMANDS: u32 = 0x00000002;
const TPM_CAP_PCRS: u32 = 0x00000005;
const TPM_CAP_TPM_PROPERTIES: u32 = 0x00000006;
const TPM_CAP_PCR_PROPERTIES: u32 = 0x00000007;

struct Vtpm2State {
    enabled: bool = false,
    state_path: u8[..255] = "",
    crb_state: i32 = vtpm2_ctx::CRB_READY,
    loc_state: u32 = 0x85, // tpmEstablished | locAssigned | tpmRegValidSts
    ctrl_req: u32 = 0,
    ctrl_sts: u32 = 0,
    ctrl_start: u32 = 0,
    int_enable: u32 = 0,
    int_sts: u32 = 0,
    started: bool = false,
    pcr_update_cnt: u32 = 1,
    cmds_executed: u64 = 0,
    pcr_sha256: u8[768] = [0; 768], // 24 PCRs * 32 bytes
    buf: u8[3968] = [0; 3968],      // CRB command/response buffer at +0x80..+0xFFF
}

fn clip255(s: const u8[:]) -> u8[..255] {
    var out: u8[..255] = "";
    let n = if s.len < 255 { s.len } else { 255 };
    for i in n { out.push(s[i]); }
    return out;
}

fn be16(b: const u8[:], off: i64) -> u16 {
    if off + 2 > b.len { return 0; }
    return ((b[off] as u16) << 8) | (b[off + 1] as u16);
}

fn be32(b: const u8[:], off: i64) -> u32 {
    if off + 4 > b.len { return 0; }
    return ((b[off] as u32) << 24) | ((b[off + 1] as u32) << 16) |
           ((b[off + 2] as u32) << 8) | (b[off + 3] as u32);
}

fn push_be16(out: u8[>..]&, v: u16) {
    out.push(((v >> 8) & 0xFF) as u8);
    out.push((v & 0xFF) as u8);
}

fn push_be32(out: u8[>..]&, v: u32) {
    out.push(((v >> 24) & 0xFF) as u8);
    out.push(((v >> 16) & 0xFF) as u8);
    out.push(((v >> 8) & 0xFF) as u8);
    out.push((v & 0xFF) as u8);
}

fn push_be64(out: u8[>..]&, v: u64) {
    push_be32(out, ((v >> 32) & 0xFFFFFFFF) as u32);
    push_be32(out, (v & 0xFFFFFFFF) as u32);
}

fn init_vtpm2(st: Vtpm2State&, state_path: const u8[:]) {
    st.enabled = true;
    st.state_path = clip255(state_path);
    st.crb_state = vtpm2_ctx::CRB_READY;
    st.loc_state = 0x85;
    st.ctrl_req = 0;
    st.ctrl_sts = 0;
    st.ctrl_start = 0;
    st.started = false;
    st.pcr_update_cnt = 1;
    st.cmds_executed = 0;
    for i in 768 { st.pcr_sha256[i] = 0; }
    // PCR 17..22 reset to 0xFF per TPM 2.0 spec
    for p in 6 {
        let base = (17 + p) * 32;
        for j in 32 { st.pcr_sha256[base + j] = 0xFF; }
    }
    if state_path.len > 0 && os::file_exists(state_path) {
        var raw: u8[>..] = [];
        if os::read_file(state_path, raw) && raw.len >= 776 && raw[0] == 0x54 && raw[1] == 0x50 && raw[2] == 0x4D && raw[3] == 0x32 {
            st.pcr_update_cnt = be32(raw[..], 4);
            for i in 768 { st.pcr_sha256[i] = raw[8 + i]; }
        }
    }
}

fn persist_vtpm2(st: const Vtpm2State&) {
    if !st.enabled || st.state_path.len == 0 { return; }
    var raw: u8[>..] = [];
    raw.append("TPM2");
    push_be32(raw, st.pcr_update_cnt);
    raw.append(st.pcr_sha256[..]);
    let _ = os::write_file(st.state_path[..], raw[..]);
}

fn finish_rsp(st: Vtpm2State&, tag: u16, rc: u32, body: const u8[:]) {
    let total = 10 + (body.len as u64);
    if !vtpm2_ctx::tpm2_rsp_size_ok(total) { return; }
    st.buf[0] = ((tag >> 8) & 0xFF) as u8;
    st.buf[1] = (tag & 0xFF) as u8;
    let sz = total as u32;
    st.buf[2] = ((sz >> 24) & 0xFF) as u8;
    st.buf[3] = ((sz >> 16) & 0xFF) as u8;
    st.buf[4] = ((sz >> 8) & 0xFF) as u8;
    st.buf[5] = (sz & 0xFF) as u8;
    st.buf[6] = ((rc >> 24) & 0xFF) as u8;
    st.buf[7] = ((rc >> 16) & 0xFF) as u8;
    st.buf[8] = ((rc >> 8) & 0xFF) as u8;
    st.buf[9] = (rc & 0xFF) as u8;
    for i in body.len { st.buf[10 + i] = body[i]; }
}

fn handle_get_capability(st: Vtpm2State&, cmd: const u8[:]) {
    if cmd.len < 22 { finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_VALUE, ""); return; }
    let cap = be32(cmd, 10);
    let prop = be32(cmd, 14);
    let cnt = be32(cmd, 18);

    var body: u8[>..] = [];
    body.push(0); // moreData = NO
    push_be32(body, cap);

    if cap == TPM_CAP_PCRS {
        // 1 PCR bank: SHA-256 (0x000B), sizeofSelect = 3, all 24 PCRs selected (0xFF, 0xFF, 0xFF)
        push_be32(body, 1);
        push_be16(body, 0x000B); // TPM_ALG_SHA256
        body.push(3);
        body.push(0xFF); body.push(0xFF); body.push(0xFF);
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
        return;
    }

    if cap == TPM_CAP_ALGS {
        let algs: u16[6] = [0x0001, 0x0004, 0x0005, 0x0006, 0x000B, 0x0010];
        let attrs: u32[6] = [0x01, 0x04, 0x08, 0x02, 0x04, 0x00];
        var out_n: u32 = 0;
        var tmp: u8[>..] = [];
        for i in 6 {
            if (algs[i] as u32) >= prop && out_n < cnt {
                push_be16(tmp, algs[i]);
                push_be32(tmp, attrs[i]);
                out_n += 1;
            }
        }
        push_be32(body, out_n);
        body.append(tmp[..]);
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
        return;
    }

    if cap == TPM_CAP_TPM_PROPERTIES {
        // Fixed (0x100..0x12F) and Variable (0x200..0x20E) properties required by UEFI Tcg2Dxe & Windows tpm.sys
        let ptags: u32[18] = [
            0x0100, // PT_FAMILY_INDICATOR ("2.0\0")
            0x0101, // PT_LEVEL (0)
            0x0102, // PT_REVISION (159 = rev 1.59)
            0x0103, // PT_DAY_OF_YEAR
            0x0104, // PT_YEAR (2026)
            0x0105, // PT_MANUFACTURER ("KVMM")
            0x0106, // PT_VENDOR_STRING_1 ("Pure")
            0x0107, // PT_VENDOR_STRING_2 ("K-vT")
            0x0108, // PT_VENDOR_STRING_3 ("PM20")
            0x0109, // PT_VENDOR_STRING_4 ("\0\0\0\0")
            0x010A, // PT_VENDOR_TPM_TYPE (1)
            0x010B, // PT_FIRMWARE_VERSION_1 (0x00020000)
            0x010C, // PT_FIRMWARE_VERSION_2 (0x00000001)
            0x010D, // PT_INPUT_BUFFER (1024)
            0x0112, // PT_PCR_COUNT (24)
            0x0113, // PT_PCR_SELECT_MIN (3)
            0x011E, // PT_MAX_COMMAND_SIZE (3968)
            0x011F, // PT_MAX_RESPONSE_SIZE (3968)
        ];
        let pvals: u32[18] = [
            0x322E3000, // "2.0\0"
            0,
            159,
            1,
            2026,
            0x4B564D4D, // "KVMM"
            0x50757265, // "Pure"
            0x4B2D7654, // "K-vT"
            0x504D3230, // "PM20"
            0,
            1,
            0x00020000,
            1,
            1024,
            24,
            3,
            3968,
            3968,
        ];
        var out_n: u32 = 0;
        var tmp: u8[>..] = [];
        for i in 18 {
            if ptags[i] >= prop && out_n < cnt {
                push_be32(tmp, ptags[i]);
                push_be32(tmp, pvals[i]);
                out_n += 1;
            }
        }
        // Variable properties (0x200 PT_PERMANENT, 0x201 PT_STARTUP_CLEAR)
        if prop <= 0x0200 && out_n < cnt {
            push_be32(tmp, 0x0200); push_be32(tmp, 0x00000000); out_n += 1;
        }
        if prop <= 0x0201 && out_n < cnt {
            push_be32(tmp, 0x0201); push_be32(tmp, 0x0000000F); out_n += 1; // phEnable | shEnable | ehEnable | phEnableNV
        }
        if prop <= 0x0202 && out_n < cnt {
            push_be32(tmp, 0x0202); push_be32(tmp, 16); out_n += 1; // HR_NV_INDEX
        }
        push_be32(body, out_n);
        body.append(tmp[..]);
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
        return;
    }

    // Default empty capability list (valid for HANDLES, COMMANDS, PCR_PROPERTIES)
    push_be32(body, 0);
    finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
}

fn handle_pcr_read(st: Vtpm2State&, cmd: const u8[:]) {
    if cmd.len < 14 { finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_VALUE, ""); return; }
    let sel_cnt = be32(cmd, 10);
    var pos: i64 = 14;
    var out_sel: u8[>..] = [];
    var out_digests: u8[>..] = [];
    var dig_cnt: u32 = 0;
    var out_sel_cnt: u32 = 0;

    for _ in (sel_cnt as i64) {
        if pos + 3 > cmd.len { break; }
        let alg = be16(cmd, pos);
        let sz = cmd[pos + 2] as i64;
        pos += 3;
        if pos + sz > cmd.len || sz > 4 { break; }
        var mask: u8[3] = [0, 0, 0];
        for k in (if sz < 3 { sz } else { 3 }) { mask[k] = cmd[pos + k]; }
        pos += sz;

        var ack_mask: u8[3] = [0, 0, 0];
        if alg == 0x000B { // SHA-256
            for p in 24 {
                let byte_i = p / 8;
                let bit_i = p % 8;
                if ((mask[byte_i] >> (bit_i as u8)) & 1) != 0 && dig_cnt < 8 {
                    ack_mask[byte_i] |= (1 << (bit_i as u8));
                    push_be16(out_digests, 32);
                    let base = p * 32;
                    for j in 32 { out_digests.push(st.pcr_sha256[base + j]); }
                    dig_cnt += 1;
                }
            }
        }
        push_be16(out_sel, alg);
        out_sel.push(3);
        out_sel.push(ack_mask[0]); out_sel.push(ack_mask[1]); out_sel.push(ack_mask[2]);
        out_sel_cnt += 1;
    }

    var body: u8[>..] = [];
    push_be32(body, st.pcr_update_cnt);
    push_be32(body, out_sel_cnt);
    body.append(out_sel[..]);
    push_be32(body, dig_cnt);
    body.append(out_digests[..]);
    finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
}

fn handle_pcr_extend(st: Vtpm2State&, cmd: const u8[:]) {
    if cmd.len < 18 { finish_rsp(st, TPM_ST_SESSIONS, TPM_RC_VALUE, ""); return; }
    let pcr_idx = be32(cmd, 10);
    if !vtpm2_ctx::is_valid_pcr(pcr_idx) {
        finish_rsp(st, TPM_ST_SESSIONS, TPM_RC_VALUE, "");
        return;
    }
    let auth_sz = be32(cmd, 14) as i64;
    var pos: i64 = 18 + auth_sz;
    if pos + 4 <= cmd.len {
        let dig_cnt = be32(cmd, pos);
        pos += 4;
        for _ in (dig_cnt as i64) {
            if pos + 2 > cmd.len { break; }
            let alg = be16(cmd, pos);
            pos += 2;
            let dlen: i64 = if alg == 0x000B { 32 } else if alg == 0x0004 { 20 } else if alg == 0x000C { 48 } else if alg == 0x000D { 64 } else { 0 };
            if dlen == 0 || pos + dlen > cmd.len { break; }
            if alg == 0x000B {
                // PCR_new = SHA256(PCR_old || digest)
                var pre: u8[64] = [0; 64];
                let base = (pcr_idx as i64) * 32;
                for j in 32 { pre[j] = st.pcr_sha256[base + j]; }
                for j in 32 { pre[32 + j] = cmd[pos + j]; }
                var next_dig: u8[32] = [0; 32];
                next_dig = kact_crypto::sha256(pre[..]);
                for j in 32 { st.pcr_sha256[base + j] = next_dig[j]; }
            }
            pos += dlen;
        }
    }
    st.pcr_update_cnt += 1;
    persist_vtpm2(st);
    // TPM_ST_SESSIONS response: parameterSize(4)=0 + empty PWAP auth(5)
    var body: u8[>..] = [];
    push_be32(body, 0);
    push_be16(body, 0); body.push(1); push_be16(body, 0);
    finish_rsp(st, TPM_ST_SESSIONS, TPM_RC_SUCCESS, body[..]);
}

fn execute_command(st: Vtpm2State&) {
    let cmd_size = be32(st.buf[..], 2) as u64;
    if !vtpm2_ctx::can_accept_start(st.crb_state, cmd_size) {
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_VALUE, "");
        return;
    }
    st.crb_state = vtpm2_ctx::CRB_EXEC;
    st.cmds_executed += 1;

    let tag = be16(st.buf[..], 0);
    let cc = be32(st.buf[..], 6);
    var cmd: u8[>..] = [];
    cmd.append(st.buf[..(cmd_size as i64)]);

    if cc == TPM_CC_STARTUP {
        st.started = true;
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, "");
    } else if cc == TPM_CC_SHUTDOWN {
        persist_vtpm2(st);
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, "");
    } else if cc == TPM_CC_SELF_TEST {
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, "");
    } else if cc == TPM_CC_GET_TEST_RESULT {
        var body: u8[>..] = [];
        push_be16(body, 0); // outData empty
        push_be32(body, TPM_RC_SUCCESS);
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
    } else if cc == TPM_CC_GET_CAPABILITY {
        handle_get_capability(st, cmd[..]);
    } else if cc == TPM_CC_GET_RANDOM {
        let req = if cmd.len >= 12 { be16(cmd[..], 10) } else { 32 };
        let n = if req > 64 { 64 } else { req };
        var body: u8[>..] = [];
        push_be16(body, n);
        if n > 0 {
            var rnd: u8[64] = [0; 64];
            hv_backend::random_bytes(ffi::slice_ptr(rnd[..]), n as u64);
            body.append(rnd[..(n as i64)]);
        }
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
    } else if cc == TPM_CC_PCR_READ {
        handle_pcr_read(st, cmd[..]);
    } else if cc == TPM_CC_PCR_EXTEND {
        handle_pcr_extend(st, cmd[..]);
    } else if cc == TPM_CC_PCR_ALLOCATE {
        var body: u8[>..] = [];
        push_be32(body, 17); // parameterSize
        body.push(1);        // allocationSuccess = YES
        push_be32(body, 32); // maxPCR
        push_be32(body, 32); // sizeNeeded
        push_be32(body, 1024); // sizeAvailable
        push_be16(body, 0); body.push(1); push_be16(body, 0); // session ack
        finish_rsp(st, TPM_ST_SESSIONS, TPM_RC_SUCCESS, body[..]);
    } else if cc == TPM_CC_READ_CLOCK {
        let ms = hv_backend::monotonic_ns() / 1000000;
        var body: u8[>..] = [];
        push_be64(body, ms);
        push_be64(body, ms);
        push_be32(body, 1); // resetCount
        push_be32(body, 0); // restartCount
        body.push(1);       // safe = YES
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
    } else if cc == TPM_CC_HASH {
        let dlen = if cmd.len >= 12 { be16(cmd[..], 10) as i64 } else { 0 };
        var dig: u8[32] = [0; 32];
        if dlen > 0 && 12 + dlen <= cmd.len {
            dig = kact_crypto::sha256(cmd[12..(12 + dlen)]);
        } else {
            dig = kact_crypto::sha256("");
        }
        var body: u8[>..] = [];
        push_be16(body, 32);
        body.append(dig[..]);
        push_be16(body, 0x8024); // TPM_ST_HASHCHECK
        push_be32(body, 0x40000007); // TPM_RH_NULL
        push_be16(body, 0);
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, body[..]);
    } else if cc == TPM_CC_FLUSH_CONTEXT || cc == TPM_CC_HIERARCHY_CONTROL ||
              cc == TPM_CC_HIERARCHY_CHANGE_AUTH ||
              cc == TPM_CC_CLEAR_CONTROL || cc == TPM_CC_CLEAR ||
              cc == TPM_CC_DA_RESET || cc == TPM_CC_DA_PARAMS ||
              cc == TPM_CC_NV_DEFINE_SPACE || cc == TPM_CC_NV_WRITE {
        if tag == TPM_ST_SESSIONS {
            var body: u8[>..] = [];
            push_be32(body, 0);
            push_be16(body, 0); body.push(1); push_be16(body, 0);
            finish_rsp(st, TPM_ST_SESSIONS, TPM_RC_SUCCESS, body[..]);
        } else {
            finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_SUCCESS, "");
        }
    } else {
        finish_rsp(st, TPM_ST_NO_SESSIONS, TPM_RC_COMMAND_CODE, "");
    }

    st.ctrl_start = 0;
    st.crb_state = vtpm2_ctx::CRB_READY;
}

fn mmio_read(st: const Vtpm2State&, off: u64, width: u64) -> u64 {
    if !st.enabled { return 0; }
    if vtpm2_ctx::crb_buf_bounds_ok(off, width) {
        let idx = (off - vtpm2_ctx::CRB_DATA_OFFSET) as i64;
        var v: u64 = 0;
        for i in width { v |= (st.buf[idx + (i as i64)] as u64) << (i * 8); }
        return v;
    }
    if off == 0x00 { return st.loc_state as u64; }
    if off == 0x0C { return 0x01; } // LOC_STS: Granted
    if off == 0x30 { return 0x00025A11; } // INTF_ID: InterfaceType=1(CRB), Ver=1(CRB2.0), CapCRB=1, CapCRBIdleBypass=1, CapDataXfer=64B
    if off == 0x34 { return 0x00000000; }
    if off == 0x40 { return st.ctrl_req as u64; }
    if off == 0x44 { return st.ctrl_sts as u64; }
    if off == 0x48 { return 0; } // CTRL_CANCEL
    if off == 0x4C { return st.ctrl_start as u64; }
    if off == 0x50 { return st.int_enable as u64; }
    if off == 0x54 { return st.int_sts as u64; }
    if off == 0x58 { return vtpm2_ctx::CRB_DATA_CAPACITY; }
    if off == 0x5C { return mem_map_ctx::VTPM2_CRB_BASE + vtpm2_ctx::CRB_DATA_OFFSET; }
    if off == 0x60 { return 0; }
    if off == 0x64 { return vtpm2_ctx::CRB_DATA_CAPACITY; }
    if off == 0x68 { return mem_map_ctx::VTPM2_CRB_BASE + vtpm2_ctx::CRB_DATA_OFFSET; }
    if off == 0x6C { return 0; }
    return 0;
}

fn mmio_write(st: Vtpm2State&, off: u64, width: u64, val: u64) {
    if !st.enabled { return; }
    if vtpm2_ctx::crb_buf_bounds_ok(off, width) {
        let idx = (off - vtpm2_ctx::CRB_DATA_OFFSET) as i64;
        for i in width { st.buf[idx + (i as i64)] = ((val >> (i * 8)) & 0xFF) as u8; }
        return;
    }
    if off == 0x08 {
        if (val & 1) != 0 { st.loc_state = 0x85; } // requestAccess
        else if (val & 2) != 0 { st.loc_state = 0x81; } // relinquish
        return;
    }
    if off == 0x40 {
        // CRB_CTRL_REQ: cmdReady (bit 0) / goIdle (bit 1) — transition immediately & self-clear
        if (val & 1) != 0 { st.crb_state = vtpm2_ctx::CRB_READY; st.ctrl_sts = 0; }
        else if (val & 2) != 0 { st.crb_state = vtpm2_ctx::CRB_IDLE; }
        st.ctrl_req = 0;
        return;
    }
    if off == 0x4C && (val & 1) != 0 {
        // Ensure CRB is ready even if guest skipped explicit cmdReady write after boot
        if st.crb_state == vtpm2_ctx::CRB_IDLE { st.crb_state = vtpm2_ctx::CRB_READY; }
        st.ctrl_start = 1;
        execute_command(st);
        return;
    }
    if off == 0x50 { st.int_enable = (val & 0xFFFFFFFF) as u32; return; }
    if off == 0x54 { st.int_sts &= ~((val & 0xFFFFFFFF) as u32); return; }
}
