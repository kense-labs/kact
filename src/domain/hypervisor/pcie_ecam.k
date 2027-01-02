// Domain Layer (ZERO I/O): PCIe ECAM BDF Address Decoding, BAR Alignment & Non-Overlap,
// and Hardware GICv3 MSI-X Interrupt Range Proofs.
// Formally verified via Native K Builtin SMT (`k verify --solver builtin --no-cache --stats`).

namespace pcie_ecam_ctx;

import std;

const PCIE_MMIO32_START: u64 = 0x12000000;
const PCIE_MMIO32_END: u64 = 0x3EFF0000;
const PCIE_ECAM_WINDOW: u64 = 0x10000000; // 256 MiB = 256 buses * 32 devs * 8 funcs * 4096 B

// Decode an ECAM relative offset into (bus, device, function, reg_offset).
fn decode_ecam_offset(rel_addr: u64) -> u32, u32, u32, u32
    requires in_ecam: rel_addr < 0x10000000
    ensures valid_bus: result_0 < 256
    ensures valid_dev: result_1 < 32
    ensures valid_func: result_2 < 8
    ensures valid_reg: result_3 < 4096
{
    let bus = ((rel_addr >> 20) & 0xFF) as u32;
    let dev = ((rel_addr >> 15) & 0x1F) as u32;
    let func = ((rel_addr >> 12) & 0x07) as u32;
    let reg = (rel_addr & 0xFFF) as u32;
    return bus, dev, func, reg;
}

// PCI BAR sizing probe mask for power-of-two MMIO BAR sizes (4 KiB, 16 KiB, 64 KiB, 1 MiB).
fn bar_size_mask(size: u64) -> u64
    requires valid_bar_size: size == 4096 || size == 16384 || size == 65536 || size == 1048576
    ensures low_bits_zero: (result % size) == 0
    ensures nonzero: result > 0
{
    return 0xFFFFFFFF - (size - 1);
}

// Validate a 32-bit PCIe MMIO BAR placement is size-aligned and strictly inside PCIE_MMIO32.
fn validate_bar32_placement(base: u64, size: u64) -> bool
    requires valid_bar_size: size == 4096 || size == 16384 || size == 65536 || size == 1048576
    ensures aligned: !result || (base % size) == 0
    ensures in_window: !result || (base >= 0x12000000 && base + size <= 0x3EFF0000)
{
    if base < PCIE_MMIO32_START { return false; }
    if (base % size) != 0 { return false; }
    if base > PCIE_MMIO32_END - size { return false; }
    return true;
}

// Prove two non-empty BAR windows are strictly disjoint.
fn bars_disjoint(b1: u64, s1: u64, b2: u64, s2: u64) -> bool
    requires bounded: b1 <= 0x3F000000 && s1 >= 4096 && s1 <= 0x1000000 && b2 <= 0x3F000000 && s2 >= 4096 && s2 <= 0x1000000
    ensures exact: result == ((b1 + s1 <= b2) || (b2 + s2 <= b1))
{
    return (b1 + s1 <= b2) || (b2 + s2 <= b1);
}

// Map PCIe MSI-X vector index to a hardware GICv3 MSI frame SPI INTID.
fn resolve_msix_spi(vec_idx: u32, spi_base: u32, spi_count: u32) -> u32, bool
    requires valid_range: spi_base == 128 && spi_count == 128
    ensures valid_spi: !result_1 || (result_0 >= 128 && result_0 < 256)
{
    if vec_idx >= spi_count { return 0, false; }
    return spi_base + vec_idx, true;
}
