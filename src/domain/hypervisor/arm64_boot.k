// Domain Layer (ZERO I/O): ARM64 Linux Image Boot Protocol, ESR_EL2 Syndrome / Data Abort ISS Decoding,
// PSCI v1.0 Hypercall Classification, and Apple iOS VPHONE600AP Boot-Args Guardrails.
// Formally verified via Native K Builtin SMT.

namespace arm64_boot_ctx;

import std;

// ARM64 Linux Image magic ("ARM\x64" little-endian at offset 0x38)
const ARM64_IMAGE_MAGIC: u32 = 0x644D5241;
const ARM64_IMAGE_HDR_LEN: i64 = 64;

// Exception Class (ESR_EL2 bits [31:26])
const EC_WFI_WFE: u32 = 0x01;
const EC_HVC64: u32 = 0x16;
const EC_SMC64: u32 = 0x17;
const EC_SYSREG: u32 = 0x18;
const EC_DATA_ABORT_LOWER: u32 = 0x24;

// PSCI v1.0 Function IDs (SMC32 / SMC64)
const PSCI_VERSION: u32 = 0x84000000;
const PSCI_CPU_SUSPEND_32: u32 = 0x84000001;
const PSCI_CPU_OFF: u32 = 0x84000002;
const PSCI_CPU_ON_32: u32 = 0x84000003;
const PSCI_AFFINITY_INFO_32: u32 = 0x84000004;
const PSCI_MIGRATE_INFO_TYPE: u32 = 0x84000006;
const PSCI_SYSTEM_OFF: u32 = 0x84000008;
const PSCI_SYSTEM_RESET: u32 = 0x84000009;
const PSCI_FEATURES: u32 = 0x8400000A;
const PSCI_CPU_SUSPEND_64: u32 = 0xC4000001;
const PSCI_CPU_ON_64: u32 = 0xC4000003;
const PSCI_AFFINITY_INFO_64: u32 = 0xC4000004;

// PSCI Return Codes
const PSCI_RET_SUCCESS: i64 = 0;
const PSCI_RET_NOT_SUPPORTED: i64 = -1;
const PSCI_RET_INVALID_PARAMS: i64 = -2;
const PSCI_RET_ALREADY_ON: i64 = -4;

// PSCI Action Classification
const PSCI_ACT_UNKNOWN: i32 = 0;
const PSCI_ACT_VERSION: i32 = 1;
const PSCI_ACT_FEATURES: i32 = 2;
const PSCI_ACT_CPU_ON: i32 = 3;
const PSCI_ACT_CPU_OFF: i32 = 4;
const PSCI_ACT_SYSTEM_OFF: i32 = 5;
const PSCI_ACT_SYSTEM_RESET: i32 = 6;
const PSCI_ACT_AFFINITY_INFO: i32 = 7;
const PSCI_ACT_MIGRATE_INFO: i32 = 8;

// Guest Profile IDs (all 6 target OSes — Zero QEMU)
const PROFILE_LINUX_ARM64: i32 = 0;
const PROFILE_ANDROID_GKI: i32 = 1;
const PROFILE_IOS_VPHONE: i32 = 2;
const PROFILE_WINDOWS_ARM64: i32 = 3;
const PROFILE_OPENKYLIN: i32 = 4;
const PROFILE_MACOS_VZ: i32 = 5;

// ARM64 PSTATE for EL1h with DAIF masked (0x3c5)
const ARM64_PSTATE_EL1H_DAIF: u64 = 0x3C5;

fn extract_ec(syndrome: u64) -> u32
    ensures bounded: result <= 63
{
    return ((syndrome >> 26) & 0x3F) as u32;
}

fn decode_data_abort_width(sas: u64) -> u64
    requires valid_sas: sas <= 3
    ensures valid_width: result == 1 || result == 2 || result == 4 || result == 8
{
    if sas == 0 { return 1; }
    if sas == 1 { return 2; }
    if sas == 2 { return 4; }
    return 8;
}

// Decode ARM64 Data Abort ISS (ESR_EL2[24:0]): returns (is_valid, is_write, access_bytes, reg_idx, sign_extend)
fn decode_data_abort(syndrome: u64) -> bool, bool, u64, u64, bool
    ensures valid_width: !result_0 || (result_2 == 1 || result_2 == 2 || result_2 == 4 || result_2 == 8)
    ensures valid_reg: !result_0 || result_3 <= 31
{
    let isv = ((syndrome >> 24) & 1) != 0;
    if !isv { return false, false, 1, 0, false; }
    let sas = (syndrome / 4194304) % 4;
    let sse = ((syndrome / 2097152) % 2) != 0;
    let srt = (syndrome / 65536) % 32;
    let wnr = ((syndrome / 64) % 2) != 0;
    let width = decode_data_abort_width(sas);
    return true, wnr, width, srt, sse;
}

fn classify_psci(func_id: u32) -> i32
    ensures bounded: result >= 0 && result <= 8
{
    if func_id == PSCI_VERSION { return PSCI_ACT_VERSION; }
    if func_id == PSCI_FEATURES { return PSCI_ACT_FEATURES; }
    if func_id == PSCI_CPU_ON_32 || func_id == PSCI_CPU_ON_64 { return PSCI_ACT_CPU_ON; }
    if func_id == PSCI_CPU_OFF { return PSCI_ACT_CPU_OFF; }
    if func_id == PSCI_SYSTEM_OFF { return PSCI_ACT_SYSTEM_OFF; }
    if func_id == PSCI_SYSTEM_RESET { return PSCI_ACT_SYSTEM_RESET; }
    if func_id == PSCI_AFFINITY_INFO_32 || func_id == PSCI_AFFINITY_INFO_64 { return PSCI_ACT_AFFINITY_INFO; }
    if func_id == PSCI_MIGRATE_INFO_TYPE { return PSCI_ACT_MIGRATE_INFO; }
    return PSCI_ACT_UNKNOWN;
}

// Parse ARM64 Image page-size encoding from header flags[2:1]: 1->4KB, 2->16KB, 3->64KB, 0->unspecified(4KB)
fn arm64_image_page_size(flags: u64) -> u64
    ensures valid_page: result == 4096 || result == 16384 || result == 65536
{
    let ps = (flags >> 1) & 3;
    if ps == 2 { return 16384; }
    if ps == 3 { return 65536; }
    return 4096;
}

fn validate_arm64_image_header(magic: u32, image_size: u64, file_len: u64, ram_size: u64) -> bool
    requires valid_ram: ram_size >= 67108864 && ram_size <= 17179869184
    ensures needs_magic: !result || magic == 0x644D5241
    ensures fits_ram: !result || (file_len >= 64 && file_len <= ram_size - 0x00400000 && image_size <= ram_size - 0x00400000)
{
    if magic != ARM64_IMAGE_MAGIC { return false; }
    if file_len < 64 { return false; }
    let budget = ram_size - 0x00400000;
    if file_len > budget { return false; }
    if image_size > budget { return false; }
    return true;
}

fn profile_ipa_granule(profile: i32) -> u64
    requires valid_profile: profile >= 0 && profile <= 5
    ensures valid_granule: result == 4096 || result == 16384
    ensures ios_uses_16k: !(profile == 2) || result == 16384
    ensures macos_uses_16k: !(profile == 5) || result == 16384
    ensures windows_uses_4k: !(profile == 3) || result == 4096
    ensures openkylin_uses_4k: !(profile == 4) || result == 4096
{
    if profile == PROFILE_IOS_VPHONE || profile == PROFILE_MACOS_VZ { return 16384; }
    return 4096;
}

fn profile_ipa_bits(profile: i32) -> u32
    requires valid_profile: profile >= 0 && profile <= 5
    ensures valid_bits: result == 36 || result == 40
    ensures windows_uses_40bit: !(profile == 3) || result == 40
    ensures openkylin_uses_40bit: !(profile == 4) || result == 40
    ensures macos_uses_40bit: !(profile == 5) || result == 40
{
    if profile == PROFILE_WINDOWS_ARM64 || profile == PROFILE_OPENKYLIN || profile == PROFILE_MACOS_VZ { return 40; }
    return 36;
}

fn parse_profile_name(s: const u8[:]) -> i32 {
    if s == "android" || s == "android-gki" { return PROFILE_ANDROID_GKI; }
    if s == "ios" || s == "ios-vphone" { return PROFILE_IOS_VPHONE; }
    if s == "linux" || s == "linux-arm64" { return PROFILE_LINUX_ARM64; }
    if s == "windows" || s == "windows-arm64" || s == "win11" { return PROFILE_WINDOWS_ARM64; }
    if s == "openkylin" || s == "kylin" { return PROFILE_OPENKYLIN; }
    if s == "macos" || s == "macos-vz" || s == "darwin" { return PROFILE_MACOS_VZ; }
    return -1;
}

fn read_u32_le(b: const u8[:], off: i64) -> u32 {
    if off < 0 || off + 4 > b.len { return 0; }
    return b[off] | ((b[off + 1] as u32) << 8) | ((b[off + 2] as u32) << 16) | ((b[off + 3] as u32) << 24);
}

fn read_u64_le(b: const u8[:], off: i64) -> u64 {
    let lo = read_u32_le(b, off) as u64;
    let hi = read_u32_le(b, off + 4) as u64;
    return lo | (hi << 32);
}
