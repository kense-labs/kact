// Infrastructure Layer: Pure-K ACPI 6.4 Table & AML Generator + EDK2 BIOS Linker Loader.
// Generates RSDP, XSDT, FADT (HW-reduced + PSCI HVC), MADT (GICv3 + Hardware MSI Frame),
// GTDT, MCFG (40-bit ECAM), SPCR (PL011), PPTT, TPM2 (CRB), DSDT AML, and `etc/table-loader`.
// Table checksum & alignment invariants backed by SMT-verified `acpi_builder_ctx`.

namespace acpi_tables;

import std;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.acpi_builder;

const FILE_TABLES: const u8[:] = "etc/acpi/tables";
const FILE_RSDP: const u8[:] = "etc/acpi/rsdp";

root struct AcpiBlobSet {
    tables: u8[>..] = [],
    rsdp: u8[>..] = [],
    loader: u8[>..] = [],
}

fn push_u16(b: u8[>..]&, v: u16) {
    b.push((v & 0xFF) as u8);
    b.push(((v >> 8) & 0xFF) as u8);
}

fn push_u32(b: u8[>..]&, v: u32) {
    b.push((v & 0xFF) as u8);
    b.push(((v >> 8) & 0xFF) as u8);
    b.push(((v >> 16) & 0xFF) as u8);
    b.push(((v >> 24) & 0xFF) as u8);
}

fn push_u64(b: u8[>..]&, v: u64) {
    push_u32(b, (v & 0xFFFFFFFF) as u32);
    push_u32(b, ((v >> 32) & 0xFFFFFFFF) as u32);
}

fn write_u32_at(b: u8[>..]&, off: i64, v: u32) {
    b[off + 0] = (v & 0xFF) as u8;
    b[off + 1] = ((v >> 8) & 0xFF) as u8;
    b[off + 2] = ((v >> 16) & 0xFF) as u8;
    b[off + 3] = ((v >> 24) & 0xFF) as u8;
}

fn push_zeros(b: u8[>..]&, n: i64) {
    for _ in n { b.push(0); }
}

fn push_fixed_str(b: u8[>..]&, s: const u8[:], width: i64, pad_ch: u8) {
    let n = if s.len < width { s.len } else { width };
    for i in n { b.push(s[i]); }
    for _ in (width - n) { b.push(pad_ch); }
}

fn begin_acpi_hdr(b: u8[>..]&, sig: const u8[:], rev: u8) -> i64 {
    let start = b.len;
    push_fixed_str(b, sig, 4, 32);
    push_u32(b, 0);                     // Length (patched at finish)
    b.push(rev);                        // Revision
    b.push(0);                          // Checksum (patched at finish / loader)
    push_fixed_str(b, "KVMM  ", 6, 32); // OEM ID
    push_fixed_str(b, "KVMMVIRT", 8, 32); // OEM Table ID
    push_u32(b, 1);                     // OEM Revision
    push_fixed_str(b, "KVMM", 4, 32);   // Creator ID
    push_u32(b, 1);                     // Creator Revision
    return start;
}

fn finish_acpi_hdr(b: u8[>..]&, start: i64) -> u32 {
    let tlen = (b.len - start) as u32;
    write_u32_at(b, start + 4, tlen);
    b[start + 9] = 0;
    var sum: u32 = 0;
    for i in (tlen as i64) {
        sum = (sum + (b[start + i] as u32)) % 256;
    }
    b[start + 9] = acpi_builder_ctx::acpi_checksum_byte(sum) as u8;
    return tlen;
}

// --- EDK2 BIOS Linker Loader Commands (128 bytes each) ---

fn loader_allocate(ld: u8[>..]&, fname: const u8[:], align: u32, zone: u8) {
    let start = ld.len;
    push_u32(ld, 1); // COMMAND_ALLOCATE
    push_fixed_str(ld, fname, 56, 0);
    push_u32(ld, align);
    ld.push(zone);
    push_zeros(ld, 128 - (ld.len - start));
}

fn loader_add_pointer(ld: u8[>..]&, dst_file: const u8[:], src_file: const u8[:], off: u32, sz: u8) {
    let start = ld.len;
    push_u32(ld, 2); // COMMAND_ADD_POINTER
    push_fixed_str(ld, dst_file, 56, 0);
    push_fixed_str(ld, src_file, 56, 0);
    push_u32(ld, off);
    ld.push(sz);
    push_zeros(ld, 128 - (ld.len - start));
}

fn loader_add_checksum(ld: u8[>..]&, fname: const u8[:], csum_off: u32, start_off: u32, length: u32) {
    let start = ld.len;
    push_u32(ld, 3); // COMMAND_ADD_CHECKSUM
    push_fixed_str(ld, fname, 56, 0);
    push_u32(ld, csum_off);
    push_u32(ld, start_off);
    push_u32(ld, length);
    push_zeros(ld, 128 - (ld.len - start));
}

// --- Minimal Pure-K AML Bytecode Helpers ---

fn aml_push_pkg_len(out: u8[>..]&, body_len: i64) {
    if body_len + 1 < 64 {
        out.push(((body_len + 1) & 0x3F) as u8);
    } else if body_len + 2 < 4096 {
        let l = (body_len + 2) as u32;
        out.push((0x40 | (l & 0x0F)) as u8);
        out.push(((l >> 4) & 0xFF) as u8);
    } else {
        let l = (body_len + 3) as u32;
        out.push((0x80 | (l & 0x0F)) as u8);
        out.push(((l >> 4) & 0xFF) as u8);
        out.push(((l >> 12) & 0xFF) as u8);
    }
}

fn aml_int(out: u8[>..]&, v: u32) {
    if v == 0 { out.push(0x00); }
    else if v == 1 { out.push(0x01); }
    else if v <= 0xFF { out.push(0x0A); out.push(v as u8); }
    else if v <= 0xFFFF { out.push(0x0B); push_u16(out, v as u16); }
    else { out.push(0x0C); push_u32(out, v); }
}

fn aml_str(out: u8[>..]&, s: const u8[:]) {
    out.push(0x0D);
    out.append(s);
    out.push(0);
}

fn aml_name_int(out: u8[>..]&, name4: const u8[:], v: u32) {
    out.push(0x08);
    push_fixed_str(out, name4, 4, 95);
    aml_int(out, v);
}

fn aml_name_str(out: u8[>..]&, name4: const u8[:], s: const u8[:]) {
    out.push(0x08);
    push_fixed_str(out, name4, 4, 95);
    aml_str(out, s);
}

fn aml_name_buf(out: u8[>..]&, name4: const u8[:], payload: const u8[:]) {
    out.push(0x08);
    push_fixed_str(out, name4, 4, 95);
    var bbody: u8[>..] = [];
    aml_int(bbody, payload.len as u32);
    bbody.append(payload);
    out.push(0x11); // BufferOp
    aml_push_pkg_len(out, bbody.len);
    out.append(bbody[..]);
}

fn aml_device(out: u8[>..]&, name4: const u8[:], body: const u8[:]) {
    out.push(0x5B); out.push(0x82); // DeviceOp
    aml_push_pkg_len(out, 4 + body.len);
    push_fixed_str(out, name4, 4, 95);
    out.append(body);
}

fn aml_scope(out: u8[>..]&, name4: const u8[:], body: const u8[:]) {
    out.push(0x10); // ScopeOp
    aml_push_pkg_len(out, 4 + body.len);
    push_fixed_str(out, name4, 4, 95);
    out.append(body);
}

fn crs_mem32_fixed(r: u8[>..]&, base: u32, len: u32) {
    r.push(0x86); push_u16(r, 9);
    r.push(0x01); // ReadWrite
    push_u32(r, base);
    push_u32(r, len);
}

fn crs_ext_irq(r: u8[>..]&, gsi: u32) {
    r.push(0x89); push_u16(r, 6);
    r.push(0x01); // ResourceConsumer, Level, ActiveHigh, Exclusive
    r.push(0x01); // Interrupt table count = 1
    push_u32(r, gsi);
}

fn crs_end(r: u8[>..]&) {
    r.push(0x79); r.push(0x00);
}

fn append_dsdt(tables: u8[>..]&, ncpus: u32, enable_pcie: bool, enable_vtpm: bool) -> u32, u32 {
    let start = begin_acpi_hdr(tables, "DSDT", 2);
    var sb: u8[>..] = [];

    // 1. CPU0 .. CPU(ncpus-1) (_HID "ACPI0007", _UID ci)
    for ci in ncpus {
        var cbody: u8[>..] = [];
        aml_name_str(cbody, "_HID", "ACPI0007");
        aml_name_int(cbody, "_UID", ci);
        var cname: u8[4] = [67, 80, 85, (48 + (ci as u8))]; // "CPU0".."CPU7"
        aml_device(sb, cname[..], cbody[..]);
    }

    // 2. PL011 Serial Console COM0 (_HID "ARMH0011")
    var com: u8[>..] = [];
    aml_name_str(com, "_HID", "ARMH0011");
    aml_name_int(com, "_UID", 0);
    var com_crs: u8[>..] = [];
    crs_mem32_fixed(com_crs, mem_map_ctx::UART_PL011_BASE as u32, mem_map_ctx::UART_PL011_SIZE as u32);
    crs_ext_irq(com_crs, mem_map_ctx::UART_PL011_SPI);
    crs_end(com_crs);
    aml_name_buf(com, "_CRS", com_crs[..]);
    aml_device(sb, "COM0", com[..]);

    // 3. PCIe Root Complex PCI0 (_HID PNP0A08, _CID PNP0A03, _CCA 1, _OSC, _CRS, _PRT)
    if enable_pcie {
        var pci: u8[>..] = [];
        aml_name_int(pci, "_HID", 0x080AD041); // EISAID("PNP0A08")
        aml_name_int(pci, "_CID", 0x030AD041); // EISAID("PNP0A03")
        aml_name_int(pci, "_SEG", 0);
        aml_name_int(pci, "_BBN", 0);
        aml_name_int(pci, "_UID", 0);
        aml_name_int(pci, "_CCA", 1);          // DMA cache-coherent on ARM64!
        aml_name_int(pci, "_STA", 0x0F);

        // Method (_OSC, 4, NotSerialized) { Return (Arg3) } -> grants native PCIe control
        pci.push(0x14); // MethodOp
        aml_push_pkg_len(pci, 7);
        pci.append("_OSC");
        pci.push(0x04); // 4 args
        pci.push(0xA4); pci.push(0x6B); // ReturnOp Arg3

        // _CRS: Bus 0..255 + MMIO32 (0x1200_0000..0x3EFE_FFFF) + PIO (0..0xFFFF -> 0x3EFF_0000)
        var pcrs: u8[>..] = [];
        // WordBusNumber (tag 0x88, len 13)
        pcrs.push(0x88); push_u16(pcrs, 13);
        pcrs.push(0x02); // Bus number range
        pcrs.push(0x0C); // MinFixed | MaxFixed
        pcrs.push(0x00);
        push_u16(pcrs, 0); push_u16(pcrs, 0); push_u16(pcrs, 255); push_u16(pcrs, 0); push_u16(pcrs, 256);
        // DWordMemory (tag 0x87, len 23)
        pcrs.push(0x87); push_u16(pcrs, 23);
        pcrs.push(0x00); // Memory range
        pcrs.push(0x0C); // MinFixed | MaxFixed
        pcrs.push(0x01); // ReadWrite, NonCacheable
        push_u32(pcrs, 0);
        push_u32(pcrs, mem_map_ctx::PCIE_MMIO32_BASE as u32);
        push_u32(pcrs, (mem_map_ctx::PCIE_MMIO32_BASE + mem_map_ctx::PCIE_MMIO32_SIZE - 1) as u32);
        push_u32(pcrs, 0);
        push_u32(pcrs, mem_map_ctx::PCIE_MMIO32_SIZE as u32);
        // DWordIO (tag 0x87, len 23)
        pcrs.push(0x87); push_u16(pcrs, 23);
        pcrs.push(0x01); // IO range
        pcrs.push(0x0C); // MinFixed | MaxFixed
        pcrs.push(0x03); // EntireRange
        push_u32(pcrs, 0);
        push_u32(pcrs, 0);
        push_u32(pcrs, 0xFFFF);
        push_u32(pcrs, mem_map_ctx::PCIE_PIO_BASE as u32);
        push_u32(pcrs, mem_map_ctx::PCIE_PIO_SIZE as u32);
        crs_end(pcrs);
        aml_name_buf(pci, "_CRS", pcrs[..]);

        // _PRT: Package of 32 entries (slots 0..7 x pins 0..3 -> GIC SPIs 35..38)
        var prt_elems: u8[>..] = [];
        for dev_i in 8 {
            for pin_i in 4 {
                var ebody: u8[>..] = [];
                aml_int(ebody, (((dev_i as u32) << 16) | 0xFFFF));
                aml_int(ebody, pin_i as u32);
                aml_int(ebody, 0);
                aml_int(ebody, mem_map_ctx::PCIE_INTA_SPI_BASE + (((dev_i + pin_i) % 4) as u32));
                prt_elems.push(0x12); // PackageOp
                aml_push_pkg_len(prt_elems, 1 + ebody.len);
                prt_elems.push(4);
                prt_elems.append(ebody[..]);
            }
        }
        pci.push(0x08);
        pci.append("_PRT");
        pci.push(0x12);
        aml_push_pkg_len(pci, 1 + prt_elems.len);
        pci.push(32);
        pci.append(prt_elems[..]);

        aml_device(sb, "PCI0", pci[..]);
    }

    // 4. Pure-K In-Process TPM 2.0 CRB Device TPM0 (_HID "MSFT0101")
    if enable_vtpm {
        var tpm: u8[>..] = [];
        aml_name_str(tpm, "_HID", "MSFT0101");
        aml_name_str(tpm, "_CID", "MSFT0101");
        aml_name_int(tpm, "_UID", 1);
        aml_name_int(tpm, "_STA", 0x0F);
        var tcrs: u8[>..] = [];
        crs_mem32_fixed(tcrs, mem_map_ctx::VTPM2_CRB_BASE as u32, mem_map_ctx::VTPM2_CRB_SIZE as u32);
        crs_end(tcrs);
        aml_name_buf(tpm, "_CRS", tcrs[..]);
        aml_device(sb, "TPM0", tpm[..]);
    }

    aml_scope(tables, "_SB_", sb[..]);
    let tlen = finish_acpi_hdr(tables, start);
    return start as u32, tlen;
}

fn pad8(b: u8[>..]&) {
    while (b.len % 8) != 0 { b.push(0); }
}

// Build complete ACPI 6.4 blobs (`etc/acpi/tables`, `etc/acpi/rsdp`, `etc/table-loader`).
fn build_acpi_64(
    ncpus: u32,
    gic_redist_base: u64,
    gic_redist_size: u64,
    enable_pcie: bool,
    enable_vtpm: bool,
    out: AcpiBlobSet&
) {
    out.tables.clear();
    out.rsdp.clear();
    out.loader.clear();

    let cpus = mem_map_ctx::clamp_vcpu_count(ncpus);
    var tbl_offs: u32[12] = [0; 12];
    var tbl_lens: u32[12] = [0; 12];
    var tbl_cnt: i64 = 0;

    // 1. DSDT (referenced by FADT.X_DSDT)
    let dsdt_off, dsdt_len = append_dsdt(out.tables, cpus, enable_pcie, enable_vtpm);
    let _ = dsdt_len;
    pad8(out.tables);

    // 2. FADT (Rev 6, 276 bytes: HW_REDUCED_ACPI | LOW_POWER_S0_IDLE, ARM_BOOT_ARCH = PSCI + HVC)
    let fadt_off = begin_acpi_hdr(out.tables, "FACP", 6) as u32;
    push_zeros(out.tables, 276 - 36);
    write_u32_at(out.tables, (fadt_off as i64) + 112, (1 << 20) | (1 << 21)); // HW_REDUCED | LOW_POWER_S0_IDLE
    // ARM_BOOT_ARCH at offset 129: bit 0 PSCI_COMPLIANT, bit 1 PSCI_USE_HVC
    out.tables[(fadt_off as i64) + 129] = 0x03;
    out.tables[(fadt_off as i64) + 131] = 4; // FADT minor version = 4 (ACPI 6.4)
    // X_DSDT at offset 140 (8 bytes): relative offset to DSDT inside etc/acpi/tables
    write_u32_at(out.tables, (fadt_off as i64) + 140, dsdt_off);
    let fadt_len = finish_acpi_hdr(out.tables, fadt_off as i64);
    tbl_offs[tbl_cnt] = fadt_off; tbl_lens[tbl_cnt] = fadt_len; tbl_cnt += 1;
    pad8(out.tables);

    // 3. MADT (Rev 5: GICC x cpus + GICD v3 + GIC MSI Frame + GICR)
    let madt_off = begin_acpi_hdr(out.tables, "APIC", 5) as u32;
    push_u32(out.tables, 0); // Local Interrupt Controller Address
    push_u32(out.tables, 0); // Flags
    for ci in cpus {
        // GICC structure (type 0x0B, length 80 bytes for ACPI 6.4)
        out.tables.push(0x0B);
        out.tables.push(80);
        push_u16(out.tables, 0);           // Reserved
        push_u32(out.tables, ci);          // CPU Interface Number
        push_u32(out.tables, ci);          // ACPI Processor UID
        push_u32(out.tables, 1);           // Flags: Enabled
        push_u32(out.tables, 0);           // Parking Protocol Version
        push_u32(out.tables, 23);          // Performance Interrupt GSIV (PMU PPI 23)
        push_u64(out.tables, 0);           // Parked Address
        push_u64(out.tables, 0);           // Physical Base Address (unused for GICv3 sysreg)
        push_u64(out.tables, 0);           // GICV
        push_u64(out.tables, 0);           // GICH
        push_u32(out.tables, 25);          // VGIC Maintenance Interrupt (PPI 25)
        push_u64(out.tables, gic_redist_base + (ci as u64) * 0x20000); // GICR Base Address
        push_u64(out.tables, ci as u64);   // MPIDR (Aff0 = ci)
        out.tables.push(0);                // Processor Power Efficiency Class
        out.tables.push(0);                // Reserved
        push_u16(out.tables, 0);           // SPE overflow IRQ
    }
    // GICD structure (type 0x0C, length 24 bytes)
    out.tables.push(0x0C); out.tables.push(24);
    push_u16(out.tables, 0);
    push_u32(out.tables, 0);               // GIC ID
    push_u64(out.tables, mem_map_ctx::GIC_DIST_BASE);
    push_u32(out.tables, 0);               // System Vector Base
    out.tables.push(3);                    // GIC Version 3
    push_zeros(out.tables, 3);
    // GIC MSI Frame structure (type 0x0D, length 24 bytes) — Apple HVF Hardware MSI Frame!
    if enable_pcie {
        out.tables.push(0x0D); out.tables.push(24);
        push_u16(out.tables, 0);
        push_u32(out.tables, 0);           // GIC MSI Frame ID
        push_u64(out.tables, mem_map_ctx::GIC_MSI_BASE);
        push_u32(out.tables, 1);           // Flags: SPI Count/Base Select override
        push_u16(out.tables, mem_map_ctx::GIC_MSI_SPI_COUNT as u16);
        push_u16(out.tables, mem_map_ctx::GIC_MSI_SPI_BASE as u16);
    }
    // GICR Redistributor Range structure (type 0x0E, length 16 bytes)
    out.tables.push(0x0E); out.tables.push(16);
    push_u16(out.tables, 0);
    push_u64(out.tables, gic_redist_base);
    push_u32(out.tables, gic_redist_size as u32);
    let madt_len = finish_acpi_hdr(out.tables, madt_off as i64);
    tbl_offs[tbl_cnt] = madt_off; tbl_lens[tbl_cnt] = madt_len; tbl_cnt += 1;
    pad8(out.tables);

    // 4. GTDT (Rev 3, 104 bytes: ARMv8 Generic Timer GSIVs 29/30/27/26)
    let gtdt_off = begin_acpi_hdr(out.tables, "GTDT", 3) as u32;
    push_u64(out.tables, 0xFFFFFFFFFFFFFFFF); // CntControlBase (none)
    push_u32(out.tables, 0);                  // Reserved
    push_u32(out.tables, 29); push_u32(out.tables, 2); // Secure EL1 (PPI 13 -> 29, level low)
    push_u32(out.tables, 30); push_u32(out.tables, 2); // Non-Secure EL1 (PPI 14 -> 30, level low)
    push_u32(out.tables, 27); push_u32(out.tables, 2); // Virtual Timer (PPI 11 -> 27, level low)
    push_u32(out.tables, 26); push_u32(out.tables, 2); // Non-Secure EL2 (PPI 10 -> 26, level low)
    push_u64(out.tables, 0xFFFFFFFFFFFFFFFF); // CntReadBase (none)
    push_u32(out.tables, 0);                  // Platform Timer Count
    push_u32(out.tables, 104);                // Platform Timer Offset
    push_u32(out.tables, 0);                  // Virtual EL2 Timer GSIV
    push_u32(out.tables, 0);                  // Virtual EL2 Timer Flags
    let gtdt_len = finish_acpi_hdr(out.tables, gtdt_off as i64);
    tbl_offs[tbl_cnt] = gtdt_off; tbl_lens[tbl_cnt] = gtdt_len; tbl_cnt += 1;
    pad8(out.tables);

    // 5. MCFG (PCIe ECAM at 40-bit IPA 0x40_1000_0000)
    if enable_pcie {
        let mcfg_off = begin_acpi_hdr(out.tables, "MCFG", 1) as u32;
        push_u64(out.tables, 0); // Reserved
        push_u64(out.tables, mem_map_ctx::PCIE_ECAM_BASE);
        push_u16(out.tables, 0); // PCI Segment Group 0
        out.tables.push(0);      // Start Bus 0
        out.tables.push(255);    // End Bus 255
        push_u32(out.tables, 0); // Reserved
        let mcfg_len = finish_acpi_hdr(out.tables, mcfg_off as i64);
        tbl_offs[tbl_cnt] = mcfg_off; tbl_lens[tbl_cnt] = mcfg_len; tbl_cnt += 1;
        pad8(out.tables);
    }

    // 6. SPCR (Rev 2, 80 bytes: ARM PL011 Serial Console)
    let spcr_off = begin_acpi_hdr(out.tables, "SPCR", 2) as u32;
    out.tables.push(0x03);               // Interface Type: ARM PL011 UART
    push_zeros(out.tables, 3);
    // Generic Address Structure (12 bytes): SystemMemory, 8-bit, offset 0, byte access, 0x0900_0000
    out.tables.push(0x00); out.tables.push(8); out.tables.push(0); out.tables.push(1);
    push_u64(out.tables, mem_map_ctx::UART_PL011_BASE);
    out.tables.push(0x08);               // Interrupt Type: ARM GIC
    out.tables.push(0);                  // PC-AT IRQ (none)
    push_u32(out.tables, mem_map_ctx::UART_PL011_SPI);
    out.tables.push(7);                  // Baud rate: 115200
    out.tables.push(0);                  // Parity: None
    out.tables.push(1);                  // Stop bits: 1
    out.tables.push(0);                  // Flow control: None
    out.tables.push(0);                  // Terminal type: VT100
    out.tables.push(0);                  // Language
    push_u16(out.tables, 0xFFFF); push_u16(out.tables, 0xFFFF); // PCI DID/VID none
    push_zeros(out.tables, 12);          // PCI bus/dev/func/flags/seg + reserved
    let spcr_len = finish_acpi_hdr(out.tables, spcr_off as i64);
    tbl_offs[tbl_cnt] = spcr_off; tbl_lens[tbl_cnt] = spcr_len; tbl_cnt += 1;
    pad8(out.tables);

    // 7. PPTT (Rev 2: 1 Package/Cluster + `cpus` Leaf Processor Nodes — required by Windows 11 ARM64)
    let pptt_off = begin_acpi_hdr(out.tables, "PPTT", 2) as u32;
    let pkg_node_off: u32 = 36;
    // Package node (Type 0, Length 20)
    out.tables.push(0); out.tables.push(20); push_u16(out.tables, 0);
    push_u32(out.tables, 1);             // Flags: Physical Package
    push_u32(out.tables, 0);             // Parent = none
    push_u32(out.tables, 0);             // ACPI Processor ID
    push_u32(out.tables, 0);             // Private resources = 0
    for ci in cpus {
        out.tables.push(0); out.tables.push(20); push_u16(out.tables, 0);
        push_u32(out.tables, 0x0A);      // Flags: ACPI Processor ID valid (bit 1) | Node is a Leaf (bit 3)
        push_u32(out.tables, pkg_node_off); // Parent = package
        push_u32(out.tables, ci);        // ACPI Processor UID matching MADT
        push_u32(out.tables, 0);
    }
    let pptt_len = finish_acpi_hdr(out.tables, pptt_off as i64);
    tbl_offs[tbl_cnt] = pptt_off; tbl_lens[tbl_cnt] = pptt_len; tbl_cnt += 1;
    pad8(out.tables);

    // 8. TPM2 Table (Rev 4: StartMethod = 7 [CRB], ControlAreaAddress = 0x0C00_0040)
    if enable_vtpm {
        let tpm2_off = begin_acpi_hdr(out.tables, "TPM2", 4) as u32;
        push_u16(out.tables, 0);         // Platform Class = Client (0)
        push_u16(out.tables, 0);         // Reserved
        push_u64(out.tables, mem_map_ctx::VTPM2_CRB_BASE + 0x40); // Control Area Address
        push_u32(out.tables, 7);         // Start Method = 7 (Command Response Buffer)
        push_zeros(out.tables, 12);      // Start Method Specific Parameters
        let tpm2_len = finish_acpi_hdr(out.tables, tpm2_off as i64);
        tbl_offs[tbl_cnt] = tpm2_off; tbl_lens[tbl_cnt] = tpm2_len; tbl_cnt += 1;
        pad8(out.tables);
    }

    // 9. XSDT (64-bit pointers to all tables above — relative offsets patched by loader)
    let xsdt_off = begin_acpi_hdr(out.tables, "XSDT", 1) as u32;
    for i in tbl_cnt {
        push_u64(out.tables, tbl_offs[i] as u64);
    }
    let xsdt_len = finish_acpi_hdr(out.tables, xsdt_off as i64);
    pad8(out.tables);

    // 10. RSDP v2 (36 bytes in `etc/acpi/rsdp`)
    out.rsdp.append("RSD PTR ");
    out.rsdp.push(0);                    // Checksum1 (offset 8)
    push_fixed_str(out.rsdp, "KVMM  ", 6, 32);
    out.rsdp.push(2);                    // Revision 2 (ACPI 2.0+)
    push_u32(out.rsdp, 0);               // RsdtAddress (unused on ARM64)
    push_u32(out.rsdp, 36);              // Length
    push_u64(out.rsdp, xsdt_off as u64); // XsdtAddress (relative offset into etc/acpi/tables, patched by loader)
    out.rsdp.push(0);                    // Extended Checksum (offset 32)
    push_zeros(out.rsdp, 3);

    // 11. Emit BIOS Linker Loader commands (`etc/table-loader`)
    loader_allocate(out.loader, FILE_TABLES, 64, 1); // ZONE_HIGH
    loader_allocate(out.loader, FILE_RSDP, 16, 1);   // ZONE_HIGH

    // Patch FADT.X_DSDT -> DSDT & recompute FADT checksum
    out.tables[(fadt_off as i64) + 9] = 0;
    loader_add_pointer(out.loader, FILE_TABLES, FILE_TABLES, fadt_off + 140, 8);
    loader_add_checksum(out.loader, FILE_TABLES, fadt_off + 9, fadt_off, fadt_len);

    // Patch XSDT 64-bit table pointers & recompute XSDT checksum
    out.tables[(xsdt_off as i64) + 9] = 0;
    for i in tbl_cnt {
        loader_add_pointer(out.loader, FILE_TABLES, FILE_TABLES, xsdt_off + 36 + (i as u32) * 8, 8);
    }
    loader_add_checksum(out.loader, FILE_TABLES, xsdt_off + 9, xsdt_off, xsdt_len);

    // Patch RSDP.XsdtAddress -> XSDT & compute RSDP checksum1 (0..20) + checksum2 (0..36)
    loader_add_pointer(out.loader, FILE_RSDP, FILE_TABLES, 24, 8);
    loader_add_checksum(out.loader, FILE_RSDP, 8, 0, 20);
    loader_add_checksum(out.loader, FILE_RSDP, 32, 0, 36);
}
