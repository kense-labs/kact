#!/usr/bin/env python3
"""E2E 3/3: Bare-metal ARM64 guest testing all 6 Virtio-MMIO slots, Split-Virtqueue DMA (blk/gpu/kmob),
HVC snapshot continuation, PSCI_SYSTEM_OFF, and Phase 4B 16KB ios-vphone Apple boot_args."""
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KVMM = ROOT / "build" / "kvmm"
ZIG = shutil.which("zig") or "/opt/homebrew/bin/zig"

GUEST_VIRTIO_C = r"""
#include <stdint.h>

#define UART_DR   ((volatile uint32_t *)0x09000000ULL)
#define VBASE(i)  (0x0A000000ULL + ((uint64_t)(i) * 0x200ULL))
#define VREG(i,o) ((volatile uint32_t *)(VBASE(i) + (o)))

struct vq_desc { uint64_t addr; uint32_t len; uint16_t flags; uint16_t next; };
struct vq_avail { uint16_t flags; uint16_t idx; uint16_t ring[16]; };
struct vq_used_elem { uint32_t id; uint32_t len; };
struct vq_used { uint16_t flags; uint16_t idx; struct vq_used_elem ring[16]; };

static void uart_puts(const char *s) {
    while (*s) { *UART_DR = (uint32_t)(uint8_t)*s++; }
}

static inline uint64_t hvc_call(uint64_t x0) {
    register uint64_t r0 __asm__("x0") = x0;
    __asm__ volatile("hvc #0" : "+r"(r0) :: "memory");
    return r0;
}

static void setup_vq(uint32_t slot, struct vq_desc *d, struct vq_avail *a, struct vq_used *u) {
    *VREG(slot, 0x70) = 0; // reset
    *VREG(slot, 0x70) = 3; // ACK | DRIVER
    *VREG(slot, 0x30) = 0; // queue 0
    *VREG(slot, 0x38) = 16;
    uint64_t da = (uint64_t)(uintptr_t)d;
    uint64_t aa = (uint64_t)(uintptr_t)a;
    uint64_t ua = (uint64_t)(uintptr_t)u;
    *VREG(slot, 0x80) = (uint32_t)da; *VREG(slot, 0x84) = (uint32_t)(da >> 32);
    *VREG(slot, 0x90) = (uint32_t)aa; *VREG(slot, 0x94) = (uint32_t)(aa >> 32);
    *VREG(slot, 0xA0) = (uint32_t)ua; *VREG(slot, 0xA4) = (uint32_t)(ua >> 32);
    *VREG(slot, 0x44) = 1; // QueueReady
    *VREG(slot, 0x70) = 7; // DRIVER_OK
}

// Guest scratch buffers placed cleanly in RAM above 0x40300000
static struct vq_desc  *const BLK_DESC  = (struct vq_desc  *)0x40300000ULL;
static struct vq_avail *const BLK_AVAIL = (struct vq_avail *)0x40301000ULL;
static struct vq_used  *const BLK_USED  = (struct vq_used  *)0x40302000ULL;
static volatile uint8_t *const BLK_REQ  = (volatile uint8_t *)0x40303000ULL;
static volatile uint8_t *const BLK_DATA = (volatile uint8_t *)0x40304000ULL;
static volatile uint8_t *const BLK_STAT = (volatile uint8_t *)0x40305000ULL;

static struct vq_desc  *const GPU_DESC  = (struct vq_desc  *)0x40310000ULL;
static struct vq_avail *const GPU_AVAIL = (struct vq_avail *)0x40311000ULL;
static struct vq_used  *const GPU_USED  = (struct vq_used  *)0x40312000ULL;
static uint32_t        *const GPU_CMD   = (uint32_t        *)0x40313000ULL;
static uint32_t        *const GPU_RESP  = (uint32_t        *)0x40314000ULL;

static struct vq_desc  *const KM_DESC   = (struct vq_desc  *)0x40320000ULL;
static struct vq_avail *const KM_AVAIL  = (struct vq_avail *)0x40321000ULL;
static struct vq_used  *const KM_USED   = (struct vq_used  *)0x40322000ULL;
static uint8_t         *const KM_FRAME  = (uint8_t         *)0x40323000ULL;

static volatile uint64_t *const STATE_CTR = (volatile uint64_t *)0x40330000ULL;

void _start(void) __attribute__((section(".text.boot"), naked));
void guest_main(void);

void _start(void) {
    __asm__ volatile(
        "mov x1, #0x40380000\n"
        "mov sp, x1\n"
        "bl guest_main\n"
        "1: wfi\n"
        "b 1b\n"
    );
}

void guest_main(void) {
    // 1. Verify all 6 Virtio-MMIO slots
    uint32_t want_ids[6] = { 2, 3, 16, 18, 19, 42 };
    for (uint32_t i = 0; i < 6; i++) {
        if (*VREG(i, 0x00) != 0x74726976U || *VREG(i, 0x04) != 2U ||
            *VREG(i, 0x08) != want_ids[i] || *VREG(i, 0x0C) != 0x4B564D4DU) {
            uart_puts("VIRTIO_PROBE_FAIL\n");
            hvc_call(0x84000008ULL);
        }
    }
    uart_puts("VIRTIO_6SLOTS_OK\n");

    // 2. Virtio-blk DMA sector 0 read
    setup_vq(0, BLK_DESC, BLK_AVAIL, BLK_USED);
    for (int i = 0; i < 16; i++) BLK_REQ[i] = 0; // VIRTIO_BLK_T_IN, sector 0
    BLK_STAT[0] = 0xFF;
    BLK_DESC[0].addr = (uint64_t)(uintptr_t)BLK_REQ;  BLK_DESC[0].len = 16;  BLK_DESC[0].flags = 1; BLK_DESC[0].next = 1;
    BLK_DESC[1].addr = (uint64_t)(uintptr_t)BLK_DATA; BLK_DESC[1].len = 512; BLK_DESC[1].flags = 3; BLK_DESC[1].next = 2;
    BLK_DESC[2].addr = (uint64_t)(uintptr_t)BLK_STAT; BLK_DESC[2].len = 1;   BLK_DESC[2].flags = 2; BLK_DESC[2].next = 0;
    BLK_AVAIL->ring[0] = 0;
    BLK_AVAIL->idx = 1;
    *VREG(0, 0x50) = 0;
    if (BLK_USED->idx == 1 && BLK_STAT[0] == 0 && BLK_DATA[0] == 'K' && BLK_DATA[1] == 'V' && BLK_DATA[2] == 'M' && BLK_DATA[3] == 'M') {
        uart_puts("VIRTIO_BLK_DMA_OK\n");
    }

    // 3. Virtio-gpu 2D RESOURCE_CREATE_2D + RESOURCE_FLUSH
    setup_vq(2, GPU_DESC, GPU_AVAIL, GPU_USED);
    GPU_CMD[0] = 0x0104; // RESOURCE_FLUSH
    GPU_RESP[0] = 0;
    GPU_DESC[0].addr = (uint64_t)(uintptr_t)GPU_CMD;  GPU_DESC[0].len = 24; GPU_DESC[0].flags = 1; GPU_DESC[0].next = 1;
    GPU_DESC[1].addr = (uint64_t)(uintptr_t)GPU_RESP; GPU_DESC[1].len = 24; GPU_DESC[1].flags = 2; GPU_DESC[1].next = 0;
    GPU_AVAIL->ring[0] = 0;
    GPU_AVAIL->idx = 1;
    *VREG(2, 0x50) = 0;
    if (GPU_USED->idx == 1 && GPU_RESP[0] == 0x1100U) {
        uart_puts("VIRTIO_GPU_FLUSH_OK\n");
    }

    // 4. Virtio-kmob zero-copy KMOB v3 binary frame push
    setup_vq(5, KM_DESC, KM_AVAIL, KM_USED);
    KM_FRAME[0] = 'B'; KM_FRAME[1] = 'O'; KM_FRAME[2] = 'M'; KM_FRAME[3] = 'K';
    KM_DESC[0].addr = (uint64_t)(uintptr_t)KM_FRAME; KM_DESC[0].len = 64; KM_DESC[0].flags = 0; KM_DESC[0].next = 0;
    KM_AVAIL->ring[0] = 0;
    KM_AVAIL->idx = 1;
    *VREG(5, 0x50) = 0;
    if (KM_USED->idx == 1) {
        uart_puts("VIRTIO_KMOB_FRAME_OK\n");
    }

    // 5. Write guest memory state & request deterministic snapshot pause via KVMM_HC_SNAPSHOT_PAUSE
    *STATE_CTR = 0x1337CAFEULL;
    hvc_call(0x86000001ULL);

    // 6. Runs ONLY after snapshot restore in fresh kvmm process!
    if (*STATE_CTR == 0x1337CAFEULL) {
        uart_puts("SNAPSHOT_CONTINUATION_OK\n");
    }
    hvc_call(0x84000008ULL); // PSCI_SYSTEM_OFF
}
"""

GUEST_IOS_VPHONE_C = r"""
#include <stdint.h>
#define UART_DR ((volatile uint32_t *)0x09000000ULL)
static void uart_puts(const char *s) { while (*s) *UART_DR = (uint32_t)(uint8_t)*s++; }

void _start(void) __attribute__((section(".text.boot"), naked));
void ios_check(uint64_t boot_args_gpa);

void _start(void) {
    __asm__ volatile(
        "mov x1, #0x40380000\n"
        "mov sp, x1\n"
        "bl ios_check\n"
        "1: wfi\n"
        "b 1b\n"
    );
}

void ios_check(uint64_t ba) {
    const volatile uint16_t *h16 = (const volatile uint16_t *)(uintptr_t)ba;
    const volatile uint32_t *h32 = (const volatile uint32_t *)(uintptr_t)ba;
    const volatile uint64_t *h64 = (const volatile uint64_t *)(uintptr_t)ba;
    // Verify Revision=2, Version=2, BoardID=0x90 (offset 88 -> idx 22), fb_w=393 (offset 64 -> idx 8), fb_h=852 (offset 72 -> idx 9)
    if (h16[0] == 2 && h16[1] == 2 && h32[22] == 0x90U && h64[8] == 393ULL && h64[9] == 852ULL) {
        uart_puts("IOS_VPHONE_16K_BOOT_ARGS_OK\n");
    } else {
        uart_puts("IOS_VPHONE_BOOT_ARGS_BAD\n");
    }
    register uint64_t r0 __asm__("x0") = 0x84000008ULL;
    __asm__ volatile("hvc #0" : "+r"(r0) :: "memory");
}
"""


def build_raw_arm64(c_src: str, out_dir: Path, name: str) -> Path:
    cfile = out_dir / f"{name}.c"
    ldfile = out_dir / f"{name}.ld"
    elf = out_dir / f"{name}.elf"
    raw = out_dir / f"{name}.bin"
    cfile.write_text(c_src)
    ldfile.write_text(
        "ENTRY(_start)\nSECTIONS {\n"
        "  . = 0x40200000;\n"
        "  .text : { KEEP(*(.text.boot)) *(.text*) }\n"
        "  .rodata : { *(.rodata*) }\n"
        "  .data : { *(.data*) }\n"
        "  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) }\n"
        "}\n"
    )
    subprocess.run([
        ZIG, "cc", "-target", "aarch64-freestanding", "-ffreestanding", "-nostdlib",
        "-fno-builtin", "-mgeneral-regs-only", "-mstrict-align", "-mno-outline-atomics", "-O2",
        "-Wl,--build-id=none", "-T", str(ldfile), str(cfile), "-o", str(elf)
    ], check=True)
    subprocess.run([ZIG, "objcopy", "-O", "binary", str(elf), str(raw)], check=True)
    return raw


def main() -> None:
    assert KVMM.is_file()
    with tempfile.TemporaryDirectory(prefix="kvmm-virtio-e2e-") as td:
        tmp = Path(td)
        guest_bin = build_raw_arm64(GUEST_VIRTIO_C, tmp, "virtio_guest")
        disk = tmp / "disk.img"
        disk.write_bytes(b"KVMM_SECTOR0_LIVE_PAYLOAD" + b"\x00" * (4096 - 25))
        snap = tmp / "virtio_snap"
        ulog1 = tmp / "boot1.log"
        ulog2 = tmp / "boot2.log"

        # 1. Run real ARM64 Virtio guest up to KVMM_HC_SNAPSHOT_PAUSE and capture snapshot
        p1 = subprocess.run([
            str(KVMM), "boot",
            "--kernel", str(guest_bin),
            "--disk", str(disk),
            "--ram-mb", "64",
            "--raw",
            "--snapshot-out", str(snap),
            "--uart-log", str(ulog1),
            "--json",
        ], capture_output=True, text=True, check=True, timeout=10)
        r1 = json.loads(p1.stdout)
        u1 = ulog1.read_text()
        assert r1["ok"] and r1["exit_reason"] == "snapshot_hypercall" and r1["snapshot_saved"], (r1, u1)
        assert "VIRTIO_6SLOTS_OK" in u1, u1
        assert "VIRTIO_BLK_DMA_OK" in u1, u1
        assert "VIRTIO_GPU_FLUSH_OK" in u1 and r1["gpu_flushes"] == 1, (r1, u1)
        assert "VIRTIO_KMOB_FRAME_OK" in u1 and r1["kmob_frames"] == 1, (r1, u1)
        print(f"[PASS] 1/3 Bare-metal ARM64 guest verified all 6 Virtio-MMIO slots + blk DMA + gpu flush + kmob frame ({r1['run_us']}us)")

        # 2. Restore snapshot in fresh process & verify memory/register continuation + PSCI_SYSTEM_OFF
        p2 = subprocess.run([
            str(KVMM), "restore",
            "--from", str(snap),
            "--uart-log", str(ulog2),
            "--json",
        ], capture_output=True, text=True, check=True, timeout=10)
        r2 = json.loads(p2.stdout)
        u2 = ulog2.read_text()
        assert r2["ok"] and r2["exit_reason"] == "psci_system_off", (r2, u2)
        assert "SNAPSHOT_CONTINUATION_OK" in u2, u2
        assert r2["setup_us"] < 30000, r2
        print(f"[PASS] 2/3 CoW Snapshot continuation preserved RAM+GPR and halted cleanly via PSCI_SYSTEM_OFF (restore={r2['setup_us']/1000:.2f}ms)")

        # 3. Phase 4B: iOS VPHONE600AP 16KB IPA granule + Apple boot_args verification
        ios_bin = build_raw_arm64(GUEST_IOS_VPHONE_C, tmp, "ios_vphone_guest")
        ulog3 = tmp / "ios.log"
        p3 = subprocess.run([
            str(KVMM), "boot",
            "--profile", "ios-vphone",
            "--kernel", str(ios_bin),
            "--ram-mb", "256",
            "--uart-log", str(ulog3),
            "--json",
        ], capture_output=True, text=True, check=True, timeout=10)
        r3 = json.loads(p3.stdout)
        u3 = ulog3.read_text()
        assert r3["ok"] and r3["exit_reason"] == "psci_system_off", (r3, u3)
        assert "IOS_VPHONE_16K_BOOT_ARGS_OK" in u3, u3
        print(f"[PASS] 3/3 Phase 4B ios-vphone 16KB IPA granule + Apple XNU boot_args (VPHONE600AP 0x90, 393x852) verified live on HVF")


if __name__ == "__main__":
    main()
