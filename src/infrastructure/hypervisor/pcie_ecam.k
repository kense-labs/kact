// Infrastructure Layer: Pure-K PCIe Root Complex ECAM (`0x40_1000_0000`) & BAR32 MMIO Router.
// Hosts Bus 0 devices:
//   00:00.0 Generic PCIe Host Bridge (1B36:0008)
//   00:01.0 Primary NVMe 1.4 Controller (1B36:0010, Windows in-box stornvme.sys + EDK2 NvmExpressDxe)
//   00:02.0 USB 3.0 xHCI Controller (1B36:000D, Windows in-box usbxhci.sys + EDK2 XhciDxe)
//   00:03.0 Secondary Read-Only NVMe 1.4 Controller (ISO / Cache disk when attached)
//   00:04.0 Virtio-Net Modern PCIe (1AF4:1041, optional)
//   00:05.0 Virtio-Vsock Modern PCIe (1AF4:1053, optional)
// Address decoding, BAR sizing, and MSI-X vector bounds backed by SMT-verified `pcie_ecam_ctx`.

namespace pcie_ecam;

import std;
import src.domain.hypervisor.mem_map;
import src.domain.hypervisor.pcie_ecam;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.hypervisor.nvme_pci;
import src.infrastructure.hypervisor.xhci_hid;
import src.infrastructure.hypervisor.virtio_mmio;
import src.infrastructure.hypervisor.virtio_pci;

const PCI_DEV_COUNT: i64 = 6;
const BAR0_SIZE_16K: u64 = 16384;

struct PciSlotCfg {
    present: bool = false,
    vendor_id: u16 = 0xFFFF,
    device_id: u16 = 0xFFFF,
    class_rev: u32 = 0, // [31:24]=BaseClass, [23:16]=SubClass, [15:8]=ProgIF, [7:0]=Rev
    command: u16 = 0x0006, // Memory Space + Bus Master
    status: u16 = 0x0010,  // Capabilities List
    int_line: u8 = 0,
    int_pin: u8 = 1,       // INTA#
    bar0_base: u32 = 0,
    bar0_size: u64 = BAR0_SIZE_16K,
    has_msix: bool = false,
    msix_ctrl: u16 = 15,   // 16 vectors (N-1 = 15), initially disabled
    has_virtio_caps: bool = false,
}

struct PcieComplex {
    enabled: bool = false,
    slots: PciSlotCfg[6] = [PciSlotCfg {}; 6],
    nvme0: nvme_pci::NvmeController = nvme_pci::NvmeController {},
    nvme1: nvme_pci::NvmeController = nvme_pci::NvmeController {},
    xhci: xhci_hid::XhciState = xhci_hid::XhciState {},
    vnet_pci: virtio_pci::VirtioPciDev = virtio_pci::VirtioPciDev {},
    vvsock_pci: virtio_pci::VirtioPciDev = virtio_pci::VirtioPciDev {},
}

fn init_pcie(
    pc: PcieComplex&,
    disk_path: const u8[:],
    disk_rw: bool,
    iso_path: const u8[:],
    net_slot: i32,
    vsock_slot: i32
) -> bool {
    pc.enabled = true;
    for i in PCI_DEV_COUNT { pc.slots[i] = PciSlotCfg {}; }

    // 00:00.0 Host Bridge
    pc.slots[0] = PciSlotCfg {
        present: true, vendor_id: 0x1B36, device_id: 0x0008,
        class_rev: 0x06000000, command: 0x0006, status: 0x0000,
        int_pin: 0, bar0_base: 0, bar0_size: 0,
    };

    // 00:01.0 Primary NVMe 1.4 Disk (BAR0 = 16 KiB, INT A -> SPI 35, MSI-X 16 vectors)
    if disk_path.len > 0 {
        if !nvme_pci::init_nvme(pc.nvme0, disk_path, disk_rw, 35, "KVMM-NVME-BOOT01") {
            return false;
        }
        pc.slots[1] = PciSlotCfg {
            present: true, vendor_id: 0x1B36, device_id: 0x0010,
            class_rev: 0x01080202, command: 0x0000, status: 0x0010,
            int_line: 35, int_pin: 1, bar0_base: 0x12000000, bar0_size: BAR0_SIZE_16K,
            has_msix: true, msix_ctrl: 15,
        };
    }

    // 00:02.0 USB 3.0 xHCI Controller (BAR0 = 16 KiB, INT A -> SPI 36)
    xhci_hid::init_xhci(pc.xhci, 36);
    pc.slots[2] = PciSlotCfg {
        present: true, vendor_id: 0x1B36, device_id: 0x000D,
        class_rev: 0x0C033001, command: 0x0000, status: 0x0000,
        int_line: 36, int_pin: 1, bar0_base: 0x12010000, bar0_size: BAR0_SIZE_16K,
    };

    // 00:03.0 Secondary NVMe 1.4 Read-Only Controller (Windows ISO / seed volume)
    if iso_path.len > 0 {
        if nvme_pci::init_nvme(pc.nvme1, iso_path, false, 37, "KVMM-NVME-MEDIA2") {
            pc.slots[3] = PciSlotCfg {
                present: true, vendor_id: 0x1B36, device_id: 0x0010,
                class_rev: 0x01080202, command: 0x0000, status: 0x0010,
                int_line: 37, int_pin: 1, bar0_base: 0x12020000, bar0_size: BAR0_SIZE_16K,
                has_msix: true, msix_ctrl: 15,
            };
        }
    }

    // 00:04.0 Virtio-Net Modern PCIe
    if net_slot >= 0 {
        pc.vnet_pci = virtio_pci::VirtioPciDev {
            enabled: true, pci_device_id: 0x1041, pci_class: 0x020000,
            mmio_slot: net_slot as u32, intx_spi: 38,
        };
        pc.slots[4] = PciSlotCfg {
            present: true, vendor_id: 0x1AF4, device_id: 0x1041,
            class_rev: 0x02000001, command: 0x0000, status: 0x0010,
            int_line: 38, int_pin: 1, bar0_base: 0x12030000, bar0_size: BAR0_SIZE_16K,
            has_virtio_caps: true,
        };
    }

    // 00:05.0 Virtio-Vsock Modern PCIe
    if vsock_slot >= 0 {
        pc.vvsock_pci = virtio_pci::VirtioPciDev {
            enabled: true, pci_device_id: 0x1053, pci_class: 0x078000,
            mmio_slot: vsock_slot as u32, intx_spi: 35,
        };
        pc.slots[5] = PciSlotCfg {
            present: true, vendor_id: 0x1AF4, device_id: 0x1053,
            class_rev: 0x07800001, command: 0x0000, status: 0x0010,
            int_line: 35, int_pin: 1, bar0_base: 0x12040000, bar0_size: BAR0_SIZE_16K,
            has_virtio_caps: true,
        };
    }

    return true;
}

fn close_pcie(pc: PcieComplex&) {
    nvme_pci::close_nvme(pc.nvme0);
    nvme_pci::close_nvme(pc.nvme1);
    pc.enabled = false;
}

fn read_cfg_dword(s: const PciSlotCfg&, reg_aligned: u32) -> u32 {
    if reg_aligned == 0x00 { return (s.vendor_id as u32) | ((s.device_id as u32) << 16); }
    if reg_aligned == 0x04 { return (s.command as u32) | ((s.status as u32) << 16); }
    if reg_aligned == 0x08 { return s.class_rev; }
    if reg_aligned == 0x0C { return 0x00000000; } // Header Type 0 (single-function endpoint)
    if reg_aligned == 0x10 {
        if s.bar0_size == 0 { return 0; }
        // 32-bit non-prefetchable Memory BAR (bits [3:0] = 0x0)
        return s.bar0_base & 0xFFFFFFF0;
    }
    if reg_aligned == 0x2C { return (s.vendor_id as u32) | ((s.device_id as u32) << 16); } // Subsystem VID/DID
    if reg_aligned == 0x34 {
        if s.has_msix || s.has_virtio_caps { return 0x40; }
        return 0;
    }
    if reg_aligned == 0x3C { return (s.int_line as u32) | ((s.int_pin as u32) << 8); }

    // Capability 0x40: MSI-X (ID = 0x11) for NVMe controllers (Table at BAR0 + 0x2000, PBA at BAR0 + 0x2800)
    if s.has_msix {
        if reg_aligned == 0x40 { return 0x00000011 | ((s.msix_ctrl as u32) << 16); }
        if reg_aligned == 0x44 { return 0x00002000; } // BIR=0, Table Offset=0x2000
        if reg_aligned == 0x48 { return 0x00002800; } // BIR=0, PBA Offset=0x2800
    }

    // Capability chain 0x40..0x80: Virtio 1.0 Modern PCIe Capabilities (Vendor Cap ID = 0x09)
    if s.has_virtio_caps {
        // Cap 1 @ 0x40: COMMON_CFG (type 1, BAR 0, off 0x0000, len 0x1000, next 0x50)
        if reg_aligned == 0x40 { return 0x01105009; }
        if reg_aligned == 0x44 { return 0x00000000; }
        if reg_aligned == 0x48 { return 0x00000000; }
        if reg_aligned == 0x4C { return 0x00001000; }
        // Cap 2 @ 0x50: NOTIFY_CFG (type 2, BAR 0, off 0x1000, len 0x1000, mult=4, next 0x64)
        if reg_aligned == 0x50 { return 0x02146409; }
        if reg_aligned == 0x54 { return 0x00000000; }
        if reg_aligned == 0x58 { return 0x00001000; }
        if reg_aligned == 0x5C { return 0x00001000; }
        if reg_aligned == 0x60 { return 0x00000004; }
        // Cap 3 @ 0x64: ISR_CFG (type 3, BAR 0, off 0x2000, len 0x1000, next 0x74)
        if reg_aligned == 0x64 { return 0x03107409; }
        if reg_aligned == 0x68 { return 0x00000000; }
        if reg_aligned == 0x6C { return 0x00002000; }
        if reg_aligned == 0x70 { return 0x00001000; }
        // Cap 4 @ 0x74: DEVICE_CFG (type 4, BAR 0, off 0x3000, len 0x1000, next 0x00)
        if reg_aligned == 0x74 { return 0x04100009; }
        if reg_aligned == 0x78 { return 0x00000000; }
        if reg_aligned == 0x7C { return 0x00003000; }
        if reg_aligned == 0x80 { return 0x00001000; }
    }
    return 0;
}

fn ecam_read(pc: const PcieComplex&, rel_addr: u64, width: u64) -> u64 {
    if !pc.enabled || rel_addr >= pcie_ecam_ctx::PCIE_ECAM_WINDOW { return 0xFFFFFFFF; }
    let bus, dev, func, reg = pcie_ecam_ctx::decode_ecam_offset(rel_addr);
    if bus != 0 || func != 0 || (dev as i64) >= PCI_DEV_COUNT || !pc.slots[dev as i64].present {
        return 0xFFFFFFFF;
    }
    let aligned = reg & ~3;
    let shift = ((reg & 3) * 8) as u64;
    let dw = read_cfg_dword(pc.slots[dev as i64], aligned) as u64;
    let v = dw >> shift;
    if width == 1 { return v & 0xFF; }
    if width == 2 { return v & 0xFFFF; }
    return v & 0xFFFFFFFF;
}

fn ecam_write(pc: PcieComplex&, rel_addr: u64, width: u64, val: u64) {
    if !pc.enabled || rel_addr >= pcie_ecam_ctx::PCIE_ECAM_WINDOW { return; }
    let bus, dev, func, reg = pcie_ecam_ctx::decode_ecam_offset(rel_addr);
    if bus != 0 || func != 0 || (dev as i64) >= PCI_DEV_COUNT || !pc.slots[dev as i64].present {
        return;
    }
    let di = dev as i64;
    let aligned = reg & ~3;
    if aligned == 0x04 && (reg & 3) == 0 {
        pc.slots[di].command = (val & 0xFFFF) as u16;
        return;
    }
    if aligned == 0x10 && pc.slots[di].bar0_size > 0 {
        let w32 = (val & 0xFFFFFFFF) as u32;
        if w32 == 0xFFFFFFFF || (w32 & 0xFFFFFFF0) == 0xFFFFFFF0 {
            pc.slots[di].bar0_base = pcie_ecam_ctx::bar_size_mask(BAR0_SIZE_16K) as u32;
        } else {
            let candidate = (w32 & 0xFFFFFFF0) as u64;
            if pcie_ecam_ctx::validate_bar32_placement(candidate, BAR0_SIZE_16K) {
                pc.slots[di].bar0_base = candidate as u32;
            }
        }
        return;
    }
    if aligned == 0x3C && (reg & 3) == 0 {
        pc.slots[di].int_line = (val & 0xFF) as u8;
        return;
    }
    if aligned == 0x40 && pc.slots[di].has_msix {
        let ctrl16 = if (reg & 3) == 2 { (val & 0xFFFF) as u16 } else if width == 4 { ((val >> 16) & 0xFFFF) as u16 } else { pc.slots[di].msix_ctrl };
        pc.slots[di].msix_ctrl = (ctrl16 & 0xC000) | 15;
        let msix_on = ((pc.slots[di].msix_ctrl >> 15) & 1) != 0 && ((pc.slots[di].msix_ctrl >> 14) & 1) == 0;
        if di == 1 { pc.nvme0.msix_enabled = msix_on; }
        if di == 3 { pc.nvme1.msix_enabled = msix_on; }
    }
}

fn mmio32_read(pc: const PcieComplex&, bus: const virtio_mmio::VirtioBus&, gpa: u64, width: u64) -> u64 {
    if !pc.enabled { return 0; }
    for di in 1..PCI_DEV_COUNT {
        let s = pc.slots[di];
        if !s.present || s.bar0_size == 0 || s.bar0_base == 0 { continue; }
        let base = s.bar0_base as u64;
        if gpa >= base && gpa + width <= base + s.bar0_size {
            let off = gpa - base;
            if di == 1 { return nvme_pci::bar0_read(pc.nvme0, off, width); }
            if di == 2 { return xhci_hid::bar0_read(pc.xhci, off, width); }
            if di == 3 { return nvme_pci::bar0_read(pc.nvme1, off, width); }
            if di == 4 { return virtio_pci::bar0_read(pc.vnet_pci, bus, off, width); }
            if di == 5 { return virtio_pci::bar0_read(pc.vvsock_pci, bus, off, width); }
        }
    }
    return 0;
}

fn mmio32_write(pc: PcieComplex&, bus: virtio_mmio::VirtioBus&, ram: const hv_backend::GuestRam&, gpa: u64, width: u64, val: u64) {
    if !pc.enabled { return; }
    for di in 1..PCI_DEV_COUNT {
        let s = pc.slots[di];
        if !s.present || s.bar0_size == 0 || s.bar0_base == 0 { continue; }
        let base = s.bar0_base as u64;
        if gpa >= base && gpa + width <= base + s.bar0_size {
            let off = gpa - base;
            if di == 1 { nvme_pci::bar0_write(pc.nvme0, ram, off, width, val); return; }
            if di == 2 { xhci_hid::bar0_write(pc.xhci, ram, off, width, val); return; }
            if di == 3 { nvme_pci::bar0_write(pc.nvme1, ram, off, width, val); return; }
            if di == 4 { virtio_pci::bar0_write(pc.vnet_pci, bus, ram, off, width, val); return; }
            if di == 5 { virtio_pci::bar0_write(pc.vvsock_pci, bus, ram, off, width, val); return; }
        }
    }
}
