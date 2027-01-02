// Infrastructure Layer: ARM PrimeCell PL011 UART + PL031 RTC Emulation in Pure K.
// Supports Linux `amba-pl011` and `earlycon=pl011,0x09000000` with live TX output, RX FIFO, and GIC SPI 33.

namespace pl011_uart;

import std;
import os;
import src.domain.hypervisor.mem_map;
import .hv_backend;

const UART_DR: u64 = 0x000;
const UART_RSR: u64 = 0x004;
const UART_FR: u64 = 0x018;
const UART_IBRD: u64 = 0x024;
const UART_FBRD: u64 = 0x028;
const UART_LCR_H: u64 = 0x02C;
const UART_CR: u64 = 0x030;
const UART_IFLS: u64 = 0x034;
const UART_IMSC: u64 = 0x038;
const UART_RIS: u64 = 0x03C;
const UART_MIS: u64 = 0x040;
const UART_ICR: u64 = 0x044;

const FR_RXFE: u32 = 0x10; // RX FIFO empty
const FR_TXFE: u32 = 0x80; // TX FIFO empty
const INT_RX: u32 = 0x10;
const INT_TX: u32 = 0x20;

root struct Pl011State {
    ibrd: u32 = 0,
    fbrd: u32 = 0,
    lcr_h: u32 = 0,
    cr: u32 = 0x0300, // TXE | RXE enabled
    ifls: u32 = 0x12,
    imsc: u32 = 0,
    ris: u32 = 0,
    irq_asserted: bool = false,
    echo_stdout: bool = true,
    tx_log: u8[>..] = [],
    rx_buf: u8[>..] = [],
    rx_head: i64 = 0,
}

fn update_irq(u: Pl011State&) {
    let mis = u.ris & u.imsc;
    let want = mis != 0;
    if want != u.irq_asserted {
        u.irq_asserted = want;
        let _ = hv_backend::hv_gic_set_spi(mem_map_ctx::UART_PL011_SPI, if want { 1 } else { 0 });
    }
}

fn push_rx_bytes(u: Pl011State&, data: const u8[:]) {
    if data.len == 0 { return; }
    u.rx_buf.append(data);
    u.ris |= INT_RX;
    update_irq(u);
}

fn mmio_read(u: Pl011State&, off: u64) -> u64 {
    if off == UART_DR {
        if u.rx_head < u.rx_buf.len {
            let b = u.rx_buf[u.rx_head];
            u.rx_head += 1;
            if u.rx_head >= u.rx_buf.len {
                u.rx_buf.clear();
                u.rx_head = 0;
                u.ris &= ~INT_RX;
                update_irq(u);
            }
            return b;
        }
        return 0;
    }
    if off == UART_RSR { return 0; }
    if off == UART_FR {
        var fr: u32 = FR_TXFE;
        if u.rx_head >= u.rx_buf.len { fr |= FR_RXFE; }
        return fr;
    }
    if off == UART_IBRD { return u.ibrd; }
    if off == UART_FBRD { return u.fbrd; }
    if off == UART_LCR_H { return u.lcr_h; }
    if off == UART_CR { return u.cr; }
    if off == UART_IFLS { return u.ifls; }
    if off == UART_IMSC { return u.imsc; }
    if off == UART_RIS { return u.ris; }
    if off == UART_MIS { return u.ris & u.imsc; }
    // ARM PrimeCell PL011 Peripheral & Cell Identification Registers
    if off == 0xFE0 { return 0x11; }
    if off == 0xFE4 { return 0x10; }
    if off == 0xFE8 { return 0x14; }
    if off == 0xFEC { return 0x00; }
    if off == 0xFF0 { return 0x0D; }
    if off == 0xFF4 { return 0xF0; }
    if off == 0xFF8 { return 0x05; }
    if off == 0xFFC { return 0xB1; }
    return 0;
}

fn mmio_write(u: Pl011State&, off: u64, val: u64) {
    let v = (val & 0xFFFFFFFF) as u32;
    if off == UART_DR {
        let ch = (v & 0xFF) as u8;
        if u.tx_log.len < 4194304 { u.tx_log.push(ch); }
        if u.echo_stdout {
            var one: u8[1] = [ch];
            write_stdout(one[..]);
        }
        u.ris |= INT_TX;
        update_irq(u);
        return;
    }
    if off == UART_IBRD { u.ibrd = v & 0xFFFF; return; }
    if off == UART_FBRD { u.fbrd = v & 0x3F; return; }
    if off == UART_LCR_H { u.lcr_h = v & 0xFF; return; }
    if off == UART_CR { u.cr = v & 0xFFFF; return; }
    if off == UART_IFLS { u.ifls = v & 0x3F; return; }
    if off == UART_IMSC { u.imsc = v & 0x7FF; update_irq(u); return; }
    if off == UART_ICR { u.ris &= ~v; update_irq(u); return; }
}

// ARM PrimeCell PL031 Real-Time Clock (read-only seconds counter + PrimeCell IDs)
fn pl031_read(off: u64) -> u64 {
    if off == 0x000 {
        return (hv_backend::monotonic_ns() / 1000000000) + 1700000000;
    }
    if off == 0xFE0 { return 0x31; }
    if off == 0xFE4 { return 0x10; }
    if off == 0xFE8 { return 0x04; }
    if off == 0xFEC { return 0x00; }
    if off == 0xFF0 { return 0x0D; }
    if off == 0xFF4 { return 0xF0; }
    if off == 0xFF8 { return 0x05; }
    if off == 0xFFC { return 0xB1; }
    return 0;
}
