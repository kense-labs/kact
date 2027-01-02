// Infrastructure Layer: Pure-K Virtio 1.0 Modern PCIe Transport Bridge.
// Exposes Virtio Modern PCIe BAR0 regions (COMMON_CFG +0x0000, NOTIFY_CFG +0x1000,
// ISR_CFG +0x2000, DEVICE_CFG +0x3000) delegating cleanly into existing Pure-K Virtio slots.

namespace virtio_pci;

import std;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.hypervisor.virtio_mmio;

struct VirtioPciDev {
    enabled: bool = false,
    pci_device_id: u16 = 0x1041, // 0x1041 = net, 0x1053 = vsock, 0x105A = fs
    pci_class: u32 = 0x020000,
    mmio_slot: u32 = 0,
    intx_spi: u32 = 38,
    device_feature_sel: u32 = 0,
    driver_feature_sel: u32 = 0,
    queue_select: u16 = 0,
    config_msix_vec: u16 = 0xFFFF,
}

fn bar0_read(dev: const VirtioPciDev&, bus: const virtio_mmio::VirtioBus&, off: u64, width: u64) -> u64 {
    let _ = width;
    if !dev.enabled || dev.mmio_slot >= bus.slot_count { return 0; }
    let s = bus.slots[dev.mmio_slot];

    // 1. COMMON_CFG (0x0000..0x003F)
    if off == 0x00 { return dev.device_feature_sel as u64; }
    if off == 0x04 {
        return if dev.device_feature_sel == 0 { s.device_features_lo as u64 } else { s.device_features_hi as u64 };
    }
    if off == 0x08 { return dev.driver_feature_sel as u64; }
    if off == 0x0C {
        return if dev.driver_feature_sel == 0 { s.driver_features_lo as u64 } else { s.driver_features_hi as u64 };
    }
    if off == 0x10 { return dev.config_msix_vec as u64; }
    if off == 0x12 { return virtio_mmio::MAX_QUEUES as u64; }
    if off == 0x14 { return (s.status & 0xFF) as u64; }
    if off == 0x15 { return (s.config_gen & 0xFF) as u64; }
    if off == 0x16 { return dev.queue_select as u64; }
    let qi = dev.queue_select as i64;
    if qi >= 0 && qi < virtio_mmio::MAX_QUEUES {
        if off == 0x18 { return 256; }
        if off == 0x1A { return 0xFFFF; } // queue_msix_vector
        if off == 0x1C { return if s.queues[qi].ready { 1 } else { 0 }; }
        if off == 0x1E { return qi as u64; } // queue_notify_off
        if off == 0x20 { return s.queues[qi].desc_lo as u64; }
        if off == 0x24 { return s.queues[qi].desc_hi as u64; }
        if off == 0x28 { return s.queues[qi].avail_lo as u64; }
        if off == 0x2C { return s.queues[qi].avail_hi as u64; }
        if off == 0x30 { return s.queues[qi].used_lo as u64; }
        if off == 0x34 { return s.queues[qi].used_hi as u64; }
    }

    // 2. ISR_CFG (0x2000)
    if off == 0x2000 { return s.interrupt_status as u64; }

    // 3. DEVICE_CFG (0x3000..0x30FF) -> delegates to Virtio-MMIO config space (+0x100)
    if off >= 0x3000 && off < 0x3100 {
        return virtio_mmio::mmio_read(bus, dev.mmio_slot, 0x100 + (off - 0x3000));
    }
    return 0;
}

fn bar0_write(dev: VirtioPciDev&, bus: virtio_mmio::VirtioBus&, ram: const hv_backend::GuestRam&, off: u64, width: u64, val: u64) {
    let _ = width;
    if !dev.enabled || dev.mmio_slot >= bus.slot_count { return; }
    if off == 0x00 { dev.device_feature_sel = (val & 0xFFFFFFFF) as u32; return; }
    if off == 0x08 { dev.driver_feature_sel = (val & 0xFFFFFFFF) as u32; return; }
    if off == 0x0C {
        virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x24, dev.driver_feature_sel as u64);
        virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x20, val);
        return;
    }
    if off == 0x10 { dev.config_msix_vec = (val & 0xFFFF) as u16; return; }
    if off == 0x14 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x70, val & 0xFF); return; }
    if off == 0x16 {
        dev.queue_select = (val & 0xFFFF) as u16;
        virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x30, val & 0xFFFF);
        return;
    }
    if off == 0x18 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x38, val & 0xFFFF); return; }
    if off == 0x1C { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x44, val & 1); return; }
    if off == 0x20 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x80, val & 0xFFFFFFFF); return; }
    if off == 0x24 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x84, val & 0xFFFFFFFF); return; }
    if off == 0x28 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x90, val & 0xFFFFFFFF); return; }
    if off == 0x2C { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x94, val & 0xFFFFFFFF); return; }
    if off == 0x30 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0xA0, val & 0xFFFFFFFF); return; }
    if off == 0x34 { virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0xA4, val & 0xFFFFFFFF); return; }

    // NOTIFY_CFG (0x1000 + queue_idx * 4)
    if off >= 0x1000 && off < 0x1100 {
        let qn = (off - 0x1000) / 4;
        virtio_mmio::mmio_write(bus, ram, dev.mmio_slot, 0x50, qn);
    }
}
