// Domain Layer (ZERO I/O): Pure-K Flattened Device Tree (DTB / FDT v17, magic 0xd00dfeed)
// Builder for ARM64 Linux & AOSP GKI Kernels (GICv3, ARMv8 Timer, PSCI v1.0, PL011 UART, Virtio-MMIO).
// Zero external `dtc` dependency. Bounds & header invariants proved via Native K Builtin SMT.

namespace fdt_builder_ctx;

import std;
import .mem_map;

const FDT_MAGIC: u32 = 0xD00DFEED;
const FDT_VERSION: u32 = 17;
const FDT_LAST_COMP_VERSION: u32 = 16;
const FDT_HEADER_SIZE: u32 = 40;

const FDT_BEGIN_NODE: u32 = 1;
const FDT_END_NODE: u32 = 2;
const FDT_PROP: u32 = 3;
const FDT_END: u32 = 9;

const PHANDLE_GIC: u32 = 1;
const PHANDLE_CLK24: u32 = 2;
const PHANDLE_V2M: u32 = 3;

const MAX_FDT_BYTES: u32 = 262144; // 256 KiB

fn align4_u32(n: u32) -> u32
    requires bounded: n <= 262140
    ensures aligned: (result % 4) == 0
    ensures ge_input: result >= n
    ensures close: result < n + 4
{
    return ((n + 3) / 4) * 4;
}

fn validate_fdt_header(magic: u32, totalsize: u32, off_struct: u32, size_struct: u32, off_strings: u32, size_strings: u32) -> bool
    ensures valid_magic: !result || magic == 0xD00DFEED
    ensures valid_bounds: !result || (totalsize >= 40 && totalsize <= 262144 && off_struct >= 40 && off_struct + size_struct <= totalsize && off_strings >= 40 && off_strings + size_strings <= totalsize)
{
    if magic != FDT_MAGIC { return false; }
    if totalsize < FDT_HEADER_SIZE || totalsize > MAX_FDT_BYTES { return false; }
    if off_struct < FDT_HEADER_SIZE || off_struct > totalsize || size_struct > totalsize - off_struct { return false; }
    if off_strings < FDT_HEADER_SIZE || off_strings > totalsize || size_strings > totalsize - off_strings { return false; }
    return true;
}

fn push_be32(buf: u8[>..]&, v: u32) {
    buf.push(((v >> 24) & 0xFF) as u8);
    buf.push(((v >> 16) & 0xFF) as u8);
    buf.push(((v >> 8) & 0xFF) as u8);
    buf.push((v & 0xFF) as u8);
}

fn push_be64(buf: u8[>..]&, v: u64) {
    push_be32(buf, ((v >> 32) & 0xFFFFFFFF) as u32);
    push_be32(buf, (v & 0xFFFFFFFF) as u32);
}

fn pad4(buf: u8[>..]&) {
    while (buf.len % 4) != 0 { buf.push(0); }
}

fn intern_string(strings: u8[>..]&, name: const u8[:]) -> u32 {
    var pos: i64 = 0;
    while pos < strings.len {
        var end = pos;
        while end < strings.len && strings[end] != 0 { end += 1; }
        if strings[pos..end] == name { return pos as u32; }
        pos = end + 1;
    }
    let off = strings.len as u32;
    strings.append(name);
    strings.push(0);
    return off;
}

fn begin_node(st: u8[>..]&, name: const u8[:]) {
    push_be32(st, FDT_BEGIN_NODE);
    st.append(name);
    st.push(0);
    pad4(st);
}

fn end_node(st: u8[>..]&) {
    push_be32(st, FDT_END_NODE);
}

fn prop_raw(st: u8[>..]&, strings: u8[>..]&, name: const u8[:], val: const u8[:]) {
    let name_off = intern_string(strings, name);
    push_be32(st, FDT_PROP);
    push_be32(st, val.len as u32);
    push_be32(st, name_off);
    st.append(val);
    pad4(st);
}

fn prop_empty(st: u8[>..]&, strings: u8[>..]&, name: const u8[:]) {
    let name_off = intern_string(strings, name);
    push_be32(st, FDT_PROP);
    push_be32(st, 0);
    push_be32(st, name_off);
}

fn prop_u32(st: u8[>..]&, strings: u8[>..]&, name: const u8[:], v: u32) {
    var b: u8[>..] = [];
    push_be32(b, v);
    prop_raw(st, strings, name, b[..]);
}

fn prop_u64(st: u8[>..]&, strings: u8[>..]&, name: const u8[:], v: u64) {
    var b: u8[>..] = [];
    push_be64(b, v);
    prop_raw(st, strings, name, b[..]);
}

fn prop_str(st: u8[>..]&, strings: u8[>..]&, name: const u8[:], val: const u8[:]) {
    var b: u8[>..] = [];
    b.append(val);
    b.push(0);
    prop_raw(st, strings, name, b[..]);
}

fn prop_str2(st: u8[>..]&, strings: u8[>..]&, name: const u8[:], s1: const u8[:], s2: const u8[:]) {
    var b: u8[>..] = [];
    b.append(s1); b.push(0);
    b.append(s2); b.push(0);
    prop_raw(st, strings, name, b[..]);
}

fn prop_reg2(st: u8[>..]&, strings: u8[>..]&, base: u64, size: u64) {
    var b: u8[>..] = [];
    push_be64(b, base);
    push_be64(b, size);
    prop_raw(st, strings, "reg", b[..]);
}

fn hex_u64(v: u64, out: u8[>..]&) {
    let digits = "0123456789abcdef";
    var started = false;
    for i in 16 {
        let shift = (15 - i) * 4;
        let nib = ((v >> (shift as u64)) & 0xF) as i64;
        if nib != 0 || started || i == 15 {
            out.push(digits[nib]);
            started = true;
        }
    }
}

struct FdtMachineSpec {
    vcpu_count: u32 = 1,
    ram_size: u64 = 536870912,       // 512 MiB default
    gic_dist_size: u64 = 0x00010000,
    gic_redist_base: u64 = 0x080A0000,
    gic_redist_size: u64 = 0x00100000,
    virtio_count: u32 = 4,
    initrd_start: u64 = 0,
    initrd_end: u64 = 0,
    bootargs: u8[..511] = "console=ttyAMA0 earlycon=pl011,0x09000000 root=/dev/vda rw",
    enable_uefi: bool = false,
    enable_pcie: bool = false,
    enable_vtpm: bool = false,
}

fn build_arm64_virt_dtb(spec: const FdtMachineSpec&, dtb_out: u8[>..]&) -> bool {
    dtb_out.clear();
    let ncpus = mem_map_ctx::clamp_vcpu_count(spec.vcpu_count);
    var st: u8[>..] = [];
    var strings: u8[>..] = [];

    // Root node "/"
    begin_node(st, "");
    prop_str(st, strings, "compatible", "linux,dummy-virt");
    prop_u32(st, strings, "#address-cells", 2);
    prop_u32(st, strings, "#size-cells", 2);
    prop_u32(st, strings, "interrupt-parent", PHANDLE_GIC);

    // /chosen
    begin_node(st, "chosen");
    if !spec.enable_uefi && spec.bootargs.len > 0 {
        prop_str(st, strings, "bootargs", spec.bootargs[..]);
    }
    prop_str(st, strings, "stdout-path", "/pl011@9000000");
    if spec.initrd_end > spec.initrd_start {
        prop_u64(st, strings, "linux,initrd-start", spec.initrd_start);
        prop_u64(st, strings, "linux,initrd-end", spec.initrd_end);
    }
    end_node(st);

    // /memory@40000000
    begin_node(st, "memory@40000000");
    prop_str(st, strings, "device_type", "memory");
    prop_reg2(st, strings, mem_map_ctx::RAM_BASE, spec.ram_size);
    end_node(st);

    // /cpus
    begin_node(st, "cpus");
    prop_u32(st, strings, "#address-cells", 1);
    prop_u32(st, strings, "#size-cells", 0);
    for ci in ncpus {
        let cname = str("cpu@", ci);
        begin_node(st, cname[..]);
        prop_str(st, strings, "device_type", "cpu");
        prop_str(st, strings, "compatible", "arm,arm-v8");
        prop_str(st, strings, "enable-method", "psci");
        prop_u32(st, strings, "reg", ci);
        end_node(st);
    }
    end_node(st);

    // /psci
    begin_node(st, "psci");
    prop_str2(st, strings, "compatible", "arm,psci-1.0", "arm,psci-0.2");
    prop_str(st, strings, "method", "hvc");
    end_node(st);

    // /timer (ARMv8 Generic Timer PPIs: sec-phys 13, ns-phys 14, virt 11, hyp 10; level-low = 8)
    begin_node(st, "timer");
    prop_str(st, strings, "compatible", "arm,armv8-timer");
    prop_empty(st, strings, "always-on");
    var tirq: u8[>..] = [];
    push_be32(tirq, 1); push_be32(tirq, 13); push_be32(tirq, 8);
    push_be32(tirq, 1); push_be32(tirq, 14); push_be32(tirq, 8);
    push_be32(tirq, 1); push_be32(tirq, 11); push_be32(tirq, 8);
    push_be32(tirq, 1); push_be32(tirq, 10); push_be32(tirq, 8);
    prop_raw(st, strings, "interrupts", tirq[..]);
    end_node(st);

    // /intc@8000000 (GICv3)
    begin_node(st, "intc@8000000");
    prop_str(st, strings, "compatible", "arm,gic-v3");
    prop_u32(st, strings, "#interrupt-cells", 3);
    prop_u32(st, strings, "#address-cells", 2);
    prop_u32(st, strings, "#size-cells", 2);
    prop_empty(st, strings, "interrupt-controller");
    prop_empty(st, strings, "ranges");
    prop_u32(st, strings, "phandle", PHANDLE_GIC);
    var greg: u8[>..] = [];
    push_be64(greg, mem_map_ctx::GIC_DIST_BASE);
    push_be64(greg, spec.gic_dist_size);
    push_be64(greg, spec.gic_redist_base);
    push_be64(greg, spec.gic_redist_size);
    prop_raw(st, strings, "reg", greg[..]);
    if spec.enable_pcie {
        // Hardware GICv3 MSI Frame (GICv2m-compatible) at 0x0802_0000 for PCIe MSI/MSI-X
        begin_node(st, "v2m@8020000");
        prop_str(st, strings, "compatible", "arm,gic-v2m-frame");
        prop_empty(st, strings, "msi-controller");
        prop_reg2(st, strings, mem_map_ctx::GIC_MSI_BASE, mem_map_ctx::GIC_MSI_SIZE);
        prop_u32(st, strings, "arm,msi-base-spi", mem_map_ctx::GIC_MSI_SPI_BASE);
        prop_u32(st, strings, "arm,msi-num-spis", mem_map_ctx::GIC_MSI_SPI_COUNT);
        prop_u32(st, strings, "phandle", PHANDLE_V2M);
        end_node(st);
    }
    end_node(st);

    // /apb-pclk (24 MHz fixed clock for PL011)
    begin_node(st, "apb-pclk");
    prop_str(st, strings, "compatible", "fixed-clock");
    prop_u32(st, strings, "#clock-cells", 0);
    prop_u32(st, strings, "clock-frequency", 24000000);
    prop_str(st, strings, "clock-output-names", "clk24mhz");
    prop_u32(st, strings, "phandle", PHANDLE_CLK24);
    end_node(st);

    // /pl011@9000000
    begin_node(st, "pl011@9000000");
    prop_str2(st, strings, "compatible", "arm,pl011", "arm,primecell");
    prop_reg2(st, strings, mem_map_ctx::UART_PL011_BASE, mem_map_ctx::UART_PL011_SIZE);
    var uirq: u8[>..] = [];
    push_be32(uirq, 0); push_be32(uirq, 1); push_be32(uirq, 4); // SPI 1 (INTID 33), level-high
    prop_raw(st, strings, "interrupts", uirq[..]);
    var clks: u8[>..] = [];
    push_be32(clks, PHANDLE_CLK24); push_be32(clks, PHANDLE_CLK24);
    prop_raw(st, strings, "clocks", clks[..]);
    prop_str2(st, strings, "clock-names", "uartclk", "apb_pclk");
    end_node(st);

    if spec.enable_uefi {
        // /pl031@9010000 (ARM PrimeCell RTC)
        begin_node(st, "pl031@9010000");
        prop_str2(st, strings, "compatible", "arm,pl031", "arm,primecell");
        prop_reg2(st, strings, mem_map_ctx::RTC_PL031_BASE, mem_map_ctx::RTC_PL031_SIZE);
        var rirq: u8[>..] = [];
        push_be32(rirq, 0); push_be32(rirq, 2); push_be32(rirq, 4);
        prop_raw(st, strings, "interrupts", rirq[..]);
        prop_u32(st, strings, "clocks", PHANDLE_CLK24);
        prop_str(st, strings, "clock-names", "apb_pclk");
        end_node(st);

        // /fw-cfg@9020000 (UEFI fw_cfg DMA for ACPI 6.4 table-loader + GOP ramfb)
        begin_node(st, "fw-cfg@9020000");
        prop_str(st, strings, "compatible", "qemu,fw-cfg-mmio");
        prop_reg2(st, strings, mem_map_ctx::FW_CFG_BASE, 0x18);
        prop_empty(st, strings, "dma-coherent");
        end_node(st);

        // /flash@0 (PFLASH0 64 MiB Code ROM + PFLASH1 64 MiB CFI NOR vars.fd)
        begin_node(st, "flash@0");
        prop_str(st, strings, "compatible", "cfi-flash");
        var freg: u8[>..] = [];
        push_be64(freg, mem_map_ctx::PFLASH0_BASE);
        push_be64(freg, mem_map_ctx::PFLASH0_SIZE);
        push_be64(freg, mem_map_ctx::PFLASH1_BASE);
        push_be64(freg, mem_map_ctx::PFLASH1_SIZE);
        prop_raw(st, strings, "reg", freg[..]);
        prop_u32(st, strings, "bank-width", 4);
        end_node(st);

        if spec.enable_vtpm {
            // /tpm@c000000 (EDK2 PlatformPeiLib discovers PcdTpmBaseAddress; Tpm2Ptp reads INTF_ID=1 -> CRB!)
            begin_node(st, "tpm@c000000");
            prop_str(st, strings, "compatible", "tcg,tpm-tis-mmio");
            prop_reg2(st, strings, mem_map_ctx::VTPM2_CRB_BASE, mem_map_ctx::VTPM2_CRB_SIZE);
            end_node(st);
        }
    }

    if spec.enable_pcie {
        // /pcie@10000000 (PCIe Generic ECAM Host Bridge at 40-bit IPA 0x40_1000_0000)
        begin_node(st, "pcie@10000000");
        prop_str(st, strings, "compatible", "pci-host-ecam-generic");
        prop_str(st, strings, "device_type", "pci");
        prop_u32(st, strings, "#address-cells", 3);
        prop_u32(st, strings, "#size-cells", 2);
        prop_u32(st, strings, "#interrupt-cells", 1);
        prop_u32(st, strings, "linux,pci-domain", 0);
        prop_empty(st, strings, "dma-coherent");
        prop_reg2(st, strings, mem_map_ctx::PCIE_ECAM_BASE, mem_map_ctx::PCIE_ECAM_SIZE);
        var brng: u8[>..] = [];
        push_be32(brng, 0); push_be32(brng, 255);
        prop_raw(st, strings, "bus-range", brng[..]);
        // ranges: PIO (0x3EFF_0000) + MMIO32 (0x1200_0000..0x3EFF_0000)
        var prng: u8[>..] = [];
        push_be32(prng, 0x01000000); push_be64(prng, 0); push_be64(prng, mem_map_ctx::PCIE_PIO_BASE); push_be64(prng, mem_map_ctx::PCIE_PIO_SIZE);
        push_be32(prng, 0x02000000); push_be64(prng, mem_map_ctx::PCIE_MMIO32_BASE); push_be64(prng, mem_map_ctx::PCIE_MMIO32_BASE); push_be64(prng, mem_map_ctx::PCIE_MMIO32_SIZE);
        prop_raw(st, strings, "ranges", prng[..]);
        // msi-map -> GICv3 MSI Frame
        var mmap: u8[>..] = [];
        push_be32(mmap, 0); push_be32(mmap, PHANDLE_V2M); push_be32(mmap, 0); push_be32(mmap, 0x10000);
        prop_raw(st, strings, "msi-map", mmap[..]);
        // interrupt-map-mask + interrupt-map (swizzle slots 0..3 x pins 1..4 -> SPIs 3..6 = INTID 35..38)
        var imask: u8[>..] = [];
        push_be32(imask, 0x1800); push_be32(imask, 0); push_be32(imask, 0); push_be32(imask, 7);
        prop_raw(st, strings, "interrupt-map-mask", imask[..]);
        var imap: u8[>..] = [];
        for dev_i in 4 {
            for pin_i in 4 {
                let spi_num: u32 = 3 + (((dev_i + pin_i) % 4) as u32);
                push_be32(imap, (dev_i as u32) << 11); push_be32(imap, 0); push_be32(imap, 0);
                push_be32(imap, (pin_i + 1) as u32);
                push_be32(imap, PHANDLE_GIC);
                push_be32(imap, 0); push_be32(imap, 0); // GIC 2 address cells
                push_be32(imap, 0); push_be32(imap, spi_num); push_be32(imap, 4); // SPI level-high
            }
        }
        prop_raw(st, strings, "interrupt-map", imap[..]);
        end_node(st);
    }

    // /virtio_mmio@<addr> (active slots)
    let nv = if spec.virtio_count > mem_map_ctx::VIRTIO_MMIO_SLOTS { mem_map_ctx::VIRTIO_MMIO_SLOTS } else { spec.virtio_count };
    for vi in nv {
        let base = mem_map_ctx::virtio_slot_base(vi);
        var vname: u8[>..] = [];
        vname.append("virtio_mmio@");
        hex_u64(base, vname);
        begin_node(st, vname[..]);
        prop_str(st, strings, "compatible", "virtio,mmio");
        prop_reg2(st, strings, base, mem_map_ctx::VIRTIO_MMIO_STRIDE);
        var virq: u8[>..] = [];
        push_be32(virq, 0); push_be32(virq, 16 + vi); push_be32(virq, 4); // SPI 16+vi, level-high
        prop_raw(st, strings, "interrupts", virq[..]);
        prop_empty(st, strings, "dma-coherent");
        end_node(st);
    }

    end_node(st); // end root "/"
    push_be32(st, FDT_END);

    // Memory reservation block: 16 zero bytes (single terminating entry)
    let off_mem_rsvmap: u32 = FDT_HEADER_SIZE;
    let off_dt_struct: u32 = off_mem_rsvmap + 16;
    let size_dt_struct: u32 = st.len as u32;
    let off_dt_strings: u32 = off_dt_struct + size_dt_struct;
    let size_dt_strings: u32 = strings.len as u32;
    let total_raw = off_dt_strings + size_dt_strings;
    if total_raw > MAX_FDT_BYTES - 4 { return false; }
    let totalsize = align4_u32(total_raw);
    if !validate_fdt_header(FDT_MAGIC, totalsize, off_dt_struct, size_dt_struct, off_dt_strings, size_dt_strings) {
        return false;
    }

    push_be32(dtb_out, FDT_MAGIC);
    push_be32(dtb_out, totalsize);
    push_be32(dtb_out, off_dt_struct);
    push_be32(dtb_out, off_dt_strings);
    push_be32(dtb_out, off_mem_rsvmap);
    push_be32(dtb_out, FDT_VERSION);
    push_be32(dtb_out, FDT_LAST_COMP_VERSION);
    push_be32(dtb_out, 0); // boot_cpuid_phys
    push_be32(dtb_out, size_dt_strings);
    push_be32(dtb_out, size_dt_struct);
    // 16-byte empty mem_rsvmap terminator
    for _ in 16 { dtb_out.push(0); }
    dtb_out.append(st[..]);
    dtb_out.append(strings[..]);
    pad4(dtb_out);
    return true;
}
