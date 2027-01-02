// Domain Layer (ZERO I/O): Deterministic ARM64 Guest Physical Address (IPA) Memory Map,
// Alignment, Disjoint MMIO Routing, and Bounds-Safe GPA->Host Translation.
// Every invariant is formally proved via Native K Builtin SMT (`k verify --solver builtin`).

namespace mem_map_ctx;

import std;

// ARM64 Virtual Platform 40-bit IPA Layout (Linux/Android/iOS/Windows 11 ARM64 + Apple HVF GICv3 MSI)
const PFLASH0_BASE: u64 = 0x00000000;
const PFLASH0_SIZE: u64 = 0x04000000;        // 64 MiB Read-Only UEFI Code ROM
const PFLASH1_BASE: u64 = 0x04000000;
const PFLASH1_SIZE: u64 = 0x04000000;        // 64 MiB UEFI NVRAM vars.fd (CFI NOR)

const GIC_DIST_BASE: u64 = 0x08000000;
const GIC_DIST_SIZE: u64 = 0x00010000;       // 64 KiB
const GIC_MSI_BASE: u64 = 0x08020000;
const GIC_MSI_SIZE: u64 = 0x00010000;        // 64 KiB (Hardware GICv3 MSI Frame)
const GIC_MSI_SPI_BASE: u32 = 128;           // MSI SPIs 128..255
const GIC_MSI_SPI_COUNT: u32 = 128;
const GIC_REDIST_BASE: u64 = 0x080A0000;
const GIC_REDIST_SIZE: u64 = 0x00100000;     // 1 MiB (compact fallback)

const UART_PL011_BASE: u64 = 0x09000000;
const UART_PL011_SIZE: u64 = 0x00001000;     // 4 KiB
const UART_PL011_SPI: u32 = 33;              // SPI 1 -> INTID 33

const RTC_PL031_BASE: u64 = 0x09010000;
const RTC_PL031_SIZE: u64 = 0x00001000;      // 4 KiB
const RTC_PL031_SPI: u32 = 34;               // SPI 2 -> INTID 34

const FW_CFG_BASE: u64 = 0x09020000;
const FW_CFG_SIZE: u64 = 0x00001000;         // 4 KiB (UEFI fw_cfg DMA + ACPI + ramfb)

const VIRTIO_MMIO_BASE: u64 = 0x0A000000;
const VIRTIO_MMIO_STRIDE: u64 = 0x00000200;  // 512 B per slot
const VIRTIO_MMIO_SLOTS: u32 = 16;
const VIRTIO_MMIO_SIZE: u64 = 0x00002000;    // 16 * 512 B = 8 KiB
const VIRTIO_MMIO_SPI_BASE: u32 = 48;        // SPI 16..31 -> INTID 48..63

const VTPM2_CRB_BASE: u64 = 0x0C000000;
const VTPM2_CRB_SIZE: u64 = 0x00001000;      // 4 KiB (In-Process Pure-K TPM 2.0 CRB)

const GIC_REDIST_UEFI_BASE: u64 = 0x0E000000;
const GIC_REDIST_UEFI_SIZE: u64 = 0x02000000; // 32 MiB inside ArmVirtQemu 0x08000000..0x10000000 MMIO window
const GIC_REDIST_HIGH_BASE: u64 = 0x10000000;
const GIC_REDIST_HIGH_SIZE: u64 = 0x02000000; // 32 MiB (Linux/Android HVF fallback)

const PCIE_MMIO32_BASE: u64 = 0x12000000;
const PCIE_MMIO32_SIZE: u64 = 0x2CFF0000;    // ~719.9 MiB PCIe 32-bit BAR Window
const PCIE_PIO_BASE: u64 = 0x3EFF0000;
const PCIE_PIO_SIZE: u64 = 0x00010000;       // 64 KiB PCIe I/O Window
const PCIE_INTA_SPI_BASE: u32 = 35;          // PCIe INTx SPIs 35..38

const RAM_BASE: u64 = 0x40000000;            // 1 GiB IPA start (up to 0x04_4000_0000 for 16 GiB)
const PCIE_ECAM_BASE: u64 = 0x4010000000;    // 256 GiB + 256 MiB (fits in 40-bit IPA <= 1 TiB)
const PCIE_ECAM_SIZE: u64 = 0x10000000;      // 256 MiB (Bus 0..255 ECAM)
const IPA_40BIT_LIMIT: u64 = 0x10000000000;  // 1 TiB (40-bit Apple Silicon HVF ceiling)

const MIN_RAM_BYTES: u64 = 67108864;         // 64 MiB
const MAX_RAM_BYTES: u64 = 17179869184;      // 16 GiB (supports 6-8 GiB KAct build VMs)
const PAGE_4K: u64 = 4096;
const PAGE_16K: u64 = 16384;
const ALIGN_2M: u64 = 2097152;

const KERNEL_LOAD_OFFSET: u64 = 0x00200000;  // 2 MiB into RAM (0x4020_0000)
const RAMDISK_LOAD_OFFSET: u64 = 0x04000000; // 64 MiB into RAM (0x4400_0000)
const FDT_MAX_SIZE: u64 = 0x00100000;        // 1 MiB reserved at top of RAM (2 MiB aligned)

// MMIO Device Routing Classification
const MMIO_NONE: i32 = 0;
const MMIO_UART_PL011: i32 = 1;
const MMIO_RTC_PL031: i32 = 2;
const MMIO_VIRTIO_SLOT: i32 = 3;
const MMIO_PFLASH0: i32 = 4;
const MMIO_PFLASH1: i32 = 5;
const MMIO_FW_CFG: i32 = 6;
const MMIO_VTPM2_CRB: i32 = 7;
const MMIO_PCIE_MMIO32: i32 = 8;
const MMIO_PCIE_PIO: i32 = 9;
const MMIO_PCIE_ECAM: i32 = 10;

fn is_valid_granule(granule: u64) -> bool
    ensures exact: result == (granule == 4096 || granule == 16384)
{
    return granule == PAGE_4K || granule == PAGE_16K;
}

fn is_valid_ram_size(ram_size: u64) -> bool
    ensures exact: result == (ram_size >= 67108864 && ram_size <= 17179869184 && (ram_size % 2097152) == 0)
{
    return ram_size >= MIN_RAM_BYTES && ram_size <= MAX_RAM_BYTES && (ram_size % ALIGN_2M) == 0;
}

fn clamp_ram_size(req_mb: u64) -> u64
    ensures valid: result >= 67108864 && result <= 17179869184 && (result % 2097152) == 0
{
    var mb = req_mb;
    if mb < 64 { mb = 64; }
    if mb > 16384 { mb = 16384; }
    let aligned_mb = (mb / 2) * 2;
    return aligned_mb * 1048576;
}

fn clamp_vcpu_count(req: u32) -> u32
    ensures bounds: result >= 1 && result <= 8
    ensures preserves: !(req >= 1 && req <= 8) || result == req
{
    if req < 1 { return 1; }
    if req > 8 { return 8; }
    return req;
}

fn gpa_to_ram_offset(gpa: u64, access_len: u64, ram_size: u64) -> u64, bool
    requires valid_ram: ram_size >= 67108864 && ram_size <= 17179869184 && (ram_size % 2097152) == 0
    requires valid_len: access_len >= 1 && access_len <= 134217728
    ensures in_bounds: !result_1 || (result_0 + access_len <= ram_size)
    ensures exact_base: !result_1 || (gpa >= 0x40000000 && gpa - 0x40000000 == result_0)
    ensures rejects_below: !(gpa < 0x40000000) || !result_1
{
    if gpa < RAM_BASE { return 0, false; }
    let off = gpa - RAM_BASE;
    if off >= ram_size || access_len > ram_size - off { return 0, false; }
    return off, true;
}

fn fdt_load_gpa(ram_size: u64) -> u64
    requires valid_ram: ram_size >= 67108864 && ram_size <= 17179869184 && (ram_size % 2097152) == 0
    ensures aligned_2m: (result % 2097152) == 0
    ensures fits_in_ram: result >= 0x40000000 && result + 0x00100000 <= 0x40000000 + ram_size
{
    return RAM_BASE + ram_size - ALIGN_2M;
}

fn classify_core_mmio(gpa: u64, access_len: u64) -> i32
    requires valid_len: access_len >= 1 && access_len <= 8
    ensures valid_kind: result >= 0 && result <= 3
    ensures uart_exact: result != 1 || (gpa >= 0x09000000 && gpa <= 0x09001000 - access_len)
    ensures rtc_exact: result != 2 || (gpa >= 0x09010000 && gpa <= 0x09011000 - access_len)
    ensures virtio_exact: result != 3 || (gpa >= 0x0A000000 && gpa <= 0x0A002000 - access_len)
{
    if gpa >= 0x09000000 && gpa <= 0x09001000 - access_len { return 1; }
    if gpa >= 0x09010000 && gpa <= 0x09011000 - access_len { return 2; }
    if gpa >= 0x0A000000 && gpa <= 0x0A002000 - access_len { return 3; }
    return 0;
}

fn classify_fw_mmio(gpa: u64, access_len: u64) -> i32
    requires valid_len: access_len >= 1 && access_len <= 8
    ensures valid_kind: result == 0 || (result >= 4 && result <= 6)
    ensures pflash0_exact: result != 4 || (gpa <= 0x04000000 - access_len)
    ensures pflash1_exact: result != 5 || (gpa >= 0x04000000 && gpa <= 0x08000000 - access_len)
    ensures fwcfg_exact: result != 6 || (gpa >= 0x09020000 && gpa <= 0x09021000 - access_len)
{
    if gpa <= 0x04000000 - access_len { return 4; }
    if gpa >= 0x04000000 && gpa <= 0x08000000 - access_len { return 5; }
    if gpa >= 0x09020000 && gpa <= 0x09021000 - access_len { return 6; }
    return 0;
}

fn classify_pcie_tpm_mmio(gpa: u64, access_len: u64) -> i32
    requires valid_len: access_len >= 1 && access_len <= 8
    ensures valid_kind: result == 0 || (result >= 7 && result <= 9)
    ensures vtpm_exact: result != 7 || (gpa >= 0x0C000000 && gpa <= 0x0C001000 - access_len)
    ensures mmio32_exact: result != 8 || (gpa >= 0x12000000 && gpa <= 0x3EFF0000 - access_len)
    ensures pio_exact: result != 9 || (gpa >= 0x3EFF0000 && gpa <= 0x3F000000 - access_len)
{
    if gpa >= 0x0C000000 && gpa <= 0x0C001000 - access_len { return 7; }
    if gpa >= 0x12000000 && gpa <= 0x3EFF0000 - access_len { return 8; }
    if gpa >= 0x3EFF0000 && gpa <= 0x3F000000 - access_len { return 9; }
    return 0;
}

fn is_pcie_ecam_mmio(gpa: u64, access_len: u64) -> bool
    requires valid_len: access_len >= 1 && access_len <= 8
    ensures ecam_exact: result == (gpa >= 0x4010000000 && gpa <= 0x4020000000 - access_len)
{
    return gpa >= 0x4010000000 && gpa <= 0x4020000000 - access_len;
}

fn classify_mmio_kind(gpa: u64, access_len: u64) -> i32 {
    if access_len < 1 || access_len > 8 { return 0; }
    if is_pcie_ecam_mmio(gpa, access_len) { return 10; }
    let k1 = classify_core_mmio(gpa, access_len);
    if k1 != 0 { return k1; }
    let k2 = classify_fw_mmio(gpa, access_len);
    if k2 != 0 { return k2; }
    return classify_pcie_tpm_mmio(gpa, access_len);
}

fn virtio_mmio_decode(gpa: u64, access_len: u64) -> u64, u64
    requires valid_gpa: gpa >= 0x0A000000 && gpa < 0x0A002000
    requires valid_len: access_len == 1 || access_len == 2 || access_len == 4 || access_len == 8
    ensures valid_slot: result_0 < 16
    ensures valid_off: result_1 < 512
{
    let rel = gpa - VIRTIO_MMIO_BASE;
    return rel / VIRTIO_MMIO_STRIDE, rel % VIRTIO_MMIO_STRIDE;
}

fn virtio_slot_base(slot: u32) -> u64
    requires valid_slot: slot < 16
    ensures in_window: result >= 0x0A000000 && result + 0x200 <= 0x0A002000
{
    return VIRTIO_MMIO_BASE + slot * VIRTIO_MMIO_STRIDE;
}

fn virtio_slot_irq(slot: u32) -> u32
    requires valid_slot: slot < 16
    ensures valid_spi: result >= 48 && result <= 63
{
    return VIRTIO_MMIO_SPI_BASE + slot;
}

fn layout_is_disjoint() -> bool
    ensures always_true: result
{
    let pf0_end = PFLASH0_BASE + PFLASH0_SIZE;
    let pf1_end = PFLASH1_BASE + PFLASH1_SIZE;
    let gic_dist_end = GIC_DIST_BASE + GIC_DIST_SIZE;
    let gic_msi_end = GIC_MSI_BASE + GIC_MSI_SIZE;
    let gic_redist_end = GIC_REDIST_BASE + GIC_REDIST_SIZE;
    let uart_end = UART_PL011_BASE + UART_PL011_SIZE;
    let rtc_end = RTC_PL031_BASE + RTC_PL031_SIZE;
    let fwcfg_end = FW_CFG_BASE + FW_CFG_SIZE;
    let virtio_end = VIRTIO_MMIO_BASE + VIRTIO_MMIO_SIZE;
    let vtpm_end = VTPM2_CRB_BASE + VTPM2_CRB_SIZE;
    let redist_uefi_end = GIC_REDIST_UEFI_BASE + GIC_REDIST_UEFI_SIZE;
    let redist_hi_end = GIC_REDIST_HIGH_BASE + GIC_REDIST_HIGH_SIZE;
    let mmio32_end = PCIE_MMIO32_BASE + PCIE_MMIO32_SIZE;
    let pio_end = PCIE_PIO_BASE + PCIE_PIO_SIZE;
    let max_ram_end = RAM_BASE + MAX_RAM_BYTES;
    let ecam_end = PCIE_ECAM_BASE + PCIE_ECAM_SIZE;
    return pf0_end <= PFLASH1_BASE &&
           pf1_end <= GIC_DIST_BASE &&
           gic_dist_end <= GIC_MSI_BASE &&
           gic_msi_end <= GIC_REDIST_BASE &&
           gic_redist_end <= UART_PL011_BASE &&
           uart_end <= RTC_PL031_BASE &&
           rtc_end <= FW_CFG_BASE &&
           fwcfg_end <= VIRTIO_MMIO_BASE &&
           virtio_end <= VTPM2_CRB_BASE &&
           vtpm_end <= GIC_REDIST_UEFI_BASE &&
           redist_uefi_end <= GIC_REDIST_HIGH_BASE &&
           redist_hi_end <= PCIE_MMIO32_BASE &&
           mmio32_end <= PCIE_PIO_BASE &&
           pio_end <= RAM_BASE &&
           max_ram_end <= PCIE_ECAM_BASE &&
           ecam_end <= IPA_40BIT_LIMIT;
}
