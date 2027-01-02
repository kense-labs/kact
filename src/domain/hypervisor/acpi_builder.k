// Domain Layer (ZERO I/O): ACPI 6.4 Table Checksum, Alignment, and Header Bounds Verification.
// Formally verified via Native K Builtin SMT (`k verify --solver builtin --no-cache --stats`).

namespace acpi_builder_ctx;

import std;

const ACPI_STD_HDR_LEN: u32 = 36;
const ACPI_RSDP_V2_LEN: u32 = 36;
const ACPI_MAX_TABLE_LEN: u32 = 65536;

// Compute the exact checksum byte so that (sum_mod256 + result) % 256 == 0.
fn acpi_checksum_byte(sum_mod256: u32) -> u32
    requires valid_sum: sum_mod256 < 256
    ensures byte_range: result < 256
    ensures zero_mod256: ((sum_mod256 + result) % 256) == 0
{
    if sum_mod256 == 0 { return 0; }
    return 256 - sum_mod256;
}

fn align8_u32(n: u32) -> u32
    requires safe_n: n <= 0xFFFFFFF0
    ensures aligned: (result % 8) == 0
    ensures monotonic: result >= n && result - n < 8
{
    let rem = n % 8;
    if rem == 0 { return n; }
    return n + (8 - rem);
}

fn validate_acpi_table_len(length: u32, min_len: u32) -> bool
    requires valid_min: min_len >= 36 && min_len <= 65536
    ensures bounded: !result || (length >= min_len && length <= 65536)
{
    return length >= min_len && length <= ACPI_MAX_TABLE_LEN;
}
