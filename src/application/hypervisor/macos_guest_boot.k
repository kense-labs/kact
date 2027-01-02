// Application Layer: Apple Silicon macOS Guest Lifecycle via Virtualization.framework.
// Enforces Apple licensing guardrails: Apple Silicon host only, user-supplied local IPSW required,
// never exports macOS guest boxes, supports APFS CoW disk clone reset.

namespace macos_guest_boot;

import std;
import os;
import src.domain.fleet.unified_device;
import src.infrastructure.hypervisor.vz_darwin;
import src.infrastructure.hypervisor.disk_image;

struct MacosGuestSpec {
    vm_dir: u8[..255] = "",
    ipsw_path: u8[..255] = "",
    disk_path: u8[..255] = "",
    vcpus: i32 = 4,
    ram_mib: i32 = 4096,
    width_px: i32 = 1440,
    height_px: i32 = 900,
    frame_ring_path: u8[..255] = "",
}

fn validate_guest_spec(spec: const MacosGuestSpec&, err_out: u8[>..]&) -> bool {
    err_out.clear();
    if unified_device::can_export_os_box(unified_device::OS_MACOS) {
        err_out.append("compliance violation: macOS guest export must remain disabled");
        return false;
    }
    var caps = vz_darwin::VzCapabilities { .. };
    if !vz_darwin::probe_capabilities(caps) {
        err_out.append("Apple Virtualization.framework macOS guest requires an Apple Silicon macOS host");
        return false;
    }
    if spec.ipsw_path.len == 0 || !file_exists(spec.ipsw_path[..]) {
        err_out.append("macOS guest requires a user-supplied local IPSW file (--ipsw PATH)");
        return false;
    }
    if !ends_with(spec.ipsw_path[..], ".ipsw") {
        err_out.append("invalid macOS restore image (expected .ipsw)");
        return false;
    }
    if spec.ram_mib < 2048 || spec.ram_mib > 65536 {
        err_out.append("macOS guest RAM must be between 2048 and 65536 MiB");
        return false;
    }
    return true;
}

// Instant <50ms APFS copy-on-write clean environment reset from golden base disk.
fn reset_disk_apfs_cow(golden_disk: const u8[:], live_disk: const u8[:], err_out: u8[>..]&) -> bool {
    err_out.clear();
    if golden_disk.len == 0 || !file_exists(golden_disk) {
        err_out.append("golden macOS base disk not found");
        return false;
    }
    var cow_native = false;
    return disk_image::clone_cow(golden_disk, live_disk, "", cow_native, err_out);
}
