// Infrastructure Layer: Pure-K Minimal USB 3.0 xHCI PCIe Controller (Class 0x0C0330).
// Provides compliant xHCI Capability/Operational/Runtime/Doorbell registers + Command/Event Ring
// so EDK2 `XhciDxe` and Windows 11 in-box `usbxhci.sys` initialize cleanly with zero Code-10 errors.

namespace xhci_hid;

import std;
import src.infrastructure.hypervisor.hv_backend;

struct XhciState {
    enabled: bool = false,
    intx_spi: u32 = 36,
    usbcmd: u32 = 0,
    usbsts: u32 = 1, // HCHalted = 1 initially
    dnctrl: u32 = 0,
    crcr: u64 = 0,
    dcbaap: u64 = 0,
    config: u32 = 0,
    // Interrupter 0 Runtime Registers
    iman: u32 = 0,
    imod: u32 = 0,
    erstsz: u32 = 0,
    erstba: u64 = 0,
    erdp: u64 = 0,
    ev_ring_gpa: u64 = 0,
    ev_ring_size: u32 = 0,
    ev_idx: u32 = 0,
    ev_cycle: u32 = 1,
    cmd_ring_gpa: u64 = 0,
    cmd_cycle: u32 = 1,
    next_slot_id: u32 = 1,
}

fn init_xhci(x: XhciState&, intx_spi: u32) {
    x.enabled = true;
    x.intx_spi = intx_spi;
    x.usbcmd = 0;
    x.usbsts = 1; // HCHalted
    x.dnctrl = 0;
    x.crcr = 0;
    x.dcbaap = 0;
    x.config = 0;
    x.iman = 0;
    x.imod = 0;
    x.erstsz = 0;
    x.erstba = 0;
    x.erdp = 0;
    x.ev_ring_gpa = 0;
    x.ev_ring_size = 0;
    x.ev_idx = 0;
    x.ev_cycle = 1;
    x.cmd_ring_gpa = 0;
    x.cmd_cycle = 1;
    x.next_slot_id = 1;
}

fn push_event_trb(x: XhciState&, ram: const hv_backend::GuestRam&, param: u64, status: u32, flags: u32) {
    if x.ev_ring_gpa == 0 && x.erstba != 0 && x.erstsz > 0 {
        let seg_base, ok1 = hv_backend::ram_read_u64(ram, x.erstba);
        let seg_sz, ok2 = hv_backend::ram_read_u32(ram, x.erstba + 8);
        if ok1 && ok2 && seg_base != 0 && seg_sz > 0 {
            x.ev_ring_gpa = seg_base;
            x.ev_ring_size = seg_sz & 0xFFFF;
            x.ev_idx = 0;
            x.ev_cycle = 1;
        }
    }
    if x.ev_ring_gpa == 0 || x.ev_ring_size == 0 { return; }
    let trb_gpa = x.ev_ring_gpa + (x.ev_idx as u64) * 16;
    let _ = hv_backend::ram_write_u64(ram, trb_gpa, param);
    let _ = hv_backend::ram_write_u32(ram, trb_gpa + 8, status);
    let _ = hv_backend::ram_write_u32(ram, trb_gpa + 12, (flags & ~1) | (x.ev_cycle & 1));
    x.ev_idx += 1;
    if x.ev_idx >= x.ev_ring_size {
        x.ev_idx = 0;
        x.ev_cycle ^= 1;
    }
    x.usbsts |= (1 << 3); // EINT
    x.iman |= 1;          // IP
    if (x.usbcmd & (1 << 2)) != 0 && (x.iman & 2) != 0 {
        let _ = hv_backend::hv_gic_set_spi(x.intx_spi, 1);
    }
}

fn process_cmd_ring(x: XhciState&, ram: const hv_backend::GuestRam&) {
    if x.cmd_ring_gpa == 0 { return; }
    for _ in 64 {
        let p, ok0 = hv_backend::ram_read_u64(ram, x.cmd_ring_gpa);
        let ctrl, ok1 = hv_backend::ram_read_u32(ram, x.cmd_ring_gpa + 12);
        if !ok0 || !ok1 { break; }
        if (ctrl & 1) != (x.cmd_cycle & 1) { break; }
        let trb_type = (ctrl >> 10) & 0x3F;
        let cur_gpa = x.cmd_ring_gpa;
        if trb_type == 6 {
            // Link TRB
            x.cmd_ring_gpa = p & ~0xF;
            if ((ctrl >> 1) & 1) != 0 { x.cmd_cycle ^= 1; }
            continue;
        }
        x.cmd_ring_gpa += 16;
        var slot_id: u32 = (ctrl >> 24) & 0xFF;
        if trb_type == 9 {
            // Enable Slot Command -> assign slot 1..8
            slot_id = x.next_slot_id;
            x.next_slot_id = if x.next_slot_id < 8 { x.next_slot_id + 1 } else { 1 };
        }
        // Command Completion Event TRB (type = 33), completion code = 1 (Success)
        push_event_trb(x, ram, cur_gpa, (1 << 24), (33 << 10) | (slot_id << 24));
    }
}

fn bar0_read(x: const XhciState&, off: u64, width: u64) -> u64 {
    let _ = width;
    if !x.enabled { return 0; }
    // Capability Registers (0x00..0x3F): CAPLENGTH=0x40, HCIVERSION=0x0100
    if off == 0x00 { return 0x01000040; }
    if off == 0x04 { return (4 << 24) | (1 << 8) | 8; } // HCSPARAMS1: 4 ports, 1 interrupter, 8 slots
    if off == 0x08 { return 0x0000000F; }               // HCSPARAMS2
    if off == 0x0C { return 0x00000000; }               // HCSPARAMS3
    if off == 0x10 { return (0x0400 << 16) | 0x00000001; } // HCCPARAMS1: AC64=1, xECP=0x400 (offset 0x1000)
    if off == 0x14 { return 0x00003000; }               // DBOFF = 0x3000
    if off == 0x18 { return 0x00002000; }               // RTSOFF = 0x2000
    if off == 0x1C { return 0x00000000; }               // HCCPARAMS2

    // xHCI Extended Capabilities at 0x1000: Supported Protocol Capability (USB 3.0, Ports 1..4)
    if off == 0x1000 { return 0x03000002; }             // CapID=2 (Supported Protocol), Next=0, Rev 3.00
    if off == 0x1004 { return 0x20425355; }             // Name String "USB "
    if off == 0x1008 { return 0x00000401; }             // PortOffset=1, PortCount=4
    if off == 0x100C { return 0x00000000; }             // Protocol Slot Type=0

    // Operational Registers (0x40+)
    if off == 0x40 { return x.usbcmd as u64; }
    if off == 0x44 { return x.usbsts as u64; }
    if off == 0x48 { return 0x00000001; }               // PAGESIZE: 4 KiB
    if off == 0x54 { return x.dnctrl as u64; }
    if off == 0x58 { return x.crcr & 0xFFFFFFFF; }
    if off == 0x5C { return (x.crcr >> 32) & 0xFFFFFFFF; }
    if off == 0x70 { return x.dcbaap & 0xFFFFFFFF; }
    if off == 0x74 { return (x.dcbaap >> 32) & 0xFFFFFFFF; }
    if off == 0x78 { return x.config as u64; }

    // Port Register Sets (0x440 + port*0x10): 4 powered disconnected ports (PP=1, PLS=RxDetect)
    if off >= 0x440 && off < 0x480 {
        let reg = (off - 0x440) % 0x10;
        if reg == 0 { return (1 << 9) | (5 << 5); } // PP=1, PLS=5 (RxDetect)
        return 0;
    }

    // Runtime Registers (0x2000+)
    if off == 0x2000 { return ((hv_backend::monotonic_ns() / 125000) & 0x3FFF); } // MFINDEX
    if off == 0x2020 { return x.iman as u64; }
    if off == 0x2024 { return x.imod as u64; }
    if off == 0x2028 { return x.erstsz as u64; }
    if off == 0x2030 { return x.erstba & 0xFFFFFFFF; }
    if off == 0x2034 { return (x.erstba >> 32) & 0xFFFFFFFF; }
    if off == 0x2038 { return x.erdp & 0xFFFFFFFF; }
    if off == 0x203C { return (x.erdp >> 32) & 0xFFFFFFFF; }
    return 0;
}

fn bar0_write(x: XhciState&, ram: const hv_backend::GuestRam&, off: u64, width: u64, val: u64) {
    if !x.enabled { return; }
    if off == 0x40 {
        let v = (val & 0xFFFFFFFF) as u32;
        if (v & 2) != 0 {
            // HCRST: Host Controller Reset (completes immediately)
            x.usbcmd = 0;
            x.usbsts = 1; // HCHalted
            x.iman = 0;
            x.ev_ring_gpa = 0;
            let _ = hv_backend::hv_gic_set_spi(x.intx_spi, 0);
            return;
        }
        x.usbcmd = v;
        if (v & 1) != 0 { x.usbsts &= ~1; } // Running
        else { x.usbsts |= 1; }             // Halted
        return;
    }
    if off == 0x44 {
        // RW1C status bits
        x.usbsts &= ~((val & 0x1C) as u32);
        if (x.usbsts & (1 << 3)) == 0 { let _ = hv_backend::hv_gic_set_spi(x.intx_spi, 0); }
        return;
    }
    if off == 0x54 { x.dnctrl = (val & 0xFFFFFFFF) as u32; return; }
    if off == 0x58 {
        if width == 8 { x.crcr = val; } else { x.crcr = (x.crcr & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF); }
        x.cmd_ring_gpa = x.crcr & ~0x3F;
        x.cmd_cycle = (x.crcr & 1) as u32;
        return;
    }
    if off == 0x5C {
        x.crcr = (x.crcr & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32);
        x.cmd_ring_gpa = x.crcr & ~0x3F;
        return;
    }
    if off == 0x70 {
        if width == 8 { x.dcbaap = val; } else { x.dcbaap = (x.dcbaap & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF); }
        return;
    }
    if off == 0x74 { x.dcbaap = (x.dcbaap & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32); return; }
    if off == 0x78 { x.config = (val & 0xFFFFFFFF) as u32; return; }

    if off == 0x2020 {
        let v = (val & 0xFFFFFFFF) as u32;
        if (v & 1) != 0 { x.iman &= ~1; let _ = hv_backend::hv_gic_set_spi(x.intx_spi, 0); }
        x.iman = (x.iman & 1) | (v & 2);
        return;
    }
    if off == 0x2024 { x.imod = (val & 0xFFFFFFFF) as u32; return; }
    if off == 0x2028 { x.erstsz = (val & 0xFFFF) as u32; return; }
    if off == 0x2030 {
        if width == 8 { x.erstba = val; } else { x.erstba = (x.erstba & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF); }
        x.ev_ring_gpa = 0;
        return;
    }
    if off == 0x2034 { x.erstba = (x.erstba & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32); x.ev_ring_gpa = 0; return; }
    if off == 0x2038 {
        if width == 8 { x.erdp = val & ~0x8; } else { x.erdp = ((x.erdp & 0xFFFFFFFF00000000) | (val & 0xFFFFFFFF)) & ~0x8; }
        let _ = hv_backend::hv_gic_set_spi(x.intx_spi, 0);
        return;
    }
    if off == 0x203C { x.erdp = (x.erdp & 0xFFFFFFFF) | ((val & 0xFFFFFFFF) << 32); return; }

    // Doorbell 0 (Host Controller Command Ring) at 0x3000
    if off == 0x3000 {
        process_cmd_ring(x, ram);
    }
}
