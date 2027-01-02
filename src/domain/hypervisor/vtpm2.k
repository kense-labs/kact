// Domain Layer (ZERO I/O): TCG PC Client TPM 2.0 CRB (Command Response Buffer)
// State Machine, PCR Index Bounds, and Command/Response Buffer Guardrails.
// Formally verified via Native K Builtin SMT (`k verify --solver builtin --no-cache --stats`).

namespace vtpm2_ctx;

import std;

// CRB Lifecycle States (mirrors KvmmWindowsDevices.tla)
const CRB_IDLE: i32 = 0;
const CRB_READY: i32 = 1;
const CRB_EXEC: i32 = 2;
const CRB_COMPLETE: i32 = 3;

const CRB_DATA_OFFSET: u64 = 0x80;
const CRB_WINDOW_SIZE: u64 = 0x1000;
const CRB_DATA_CAPACITY: u64 = 3968; // 4096 - 128
const TPM2_HDR_BYTES: u64 = 10;
const TPM2_PCR_COUNT: u32 = 24;

fn is_valid_crb_state(s: i32) -> bool
    ensures exact: result == (s >= 0 && s <= 3)
{
    return s >= 0 && s <= 3;
}

fn can_accept_start(state: i32, cmd_size: u64) -> bool
    requires valid_state: state >= 0 && state <= 3
    ensures requires_ready: !result || state == 1
    ensures valid_size: !result || (cmd_size >= 10 && cmd_size <= 3968)
{
    return state == CRB_READY && cmd_size >= TPM2_HDR_BYTES && cmd_size <= CRB_DATA_CAPACITY;
}

fn is_valid_pcr(pcr_index: u32) -> bool
    ensures exact: result == (pcr_index < 24)
{
    return pcr_index < TPM2_PCR_COUNT;
}

fn crb_buf_bounds_ok(mmio_off: u64, access_len: u64) -> bool
    requires valid_len: access_len >= 1 && access_len <= 8
    ensures in_data_buf: !result || (mmio_off >= 0x80 && mmio_off + access_len <= 0x1000)
{
    return mmio_off >= CRB_DATA_OFFSET && mmio_off <= CRB_WINDOW_SIZE - access_len;
}

fn tpm2_rsp_size_ok(rsp_size: u64) -> bool
    ensures exact: result == (rsp_size >= 10 && rsp_size <= 3968)
{
    return rsp_size >= TPM2_HDR_BYTES && rsp_size <= CRB_DATA_CAPACITY;
}
