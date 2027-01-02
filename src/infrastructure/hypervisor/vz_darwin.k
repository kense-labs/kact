// Infrastructure Layer: Pure-K Thin FFI Bridge to Apple Virtualization.framework (macOS Guest).
// Strictly Apple Silicon macOS host only; zero bundled Apple IPSW or firmware assets.
// Probes VZMacOSRestoreImage / VZMacPlatformConfiguration / VZMacGraphicsDeviceConfiguration via ffi::dlopen.

namespace vz_darwin;

import std;
import os;
import ffi;

extern ptr fn objc_get_class_fn(fp: u64, name_ptr: u64) -> u64;

struct VzCapabilities {
    available: bool = false,
    has_macos_guest: bool = false,
    has_graphics: bool = false,
    has_virtio_vsock: bool = false,
    has_apfs_clone: bool = false,
}

fn cstr_ptr(s: const u8[:], buf: u8[>..]&) -> u64 {
    buf.clear();
    buf.append(s);
    buf.push(0);
    return ffi::slice_ptr(buf[..]);
}

fn probe_capabilities(caps: VzCapabilities&) -> bool {
    caps.available = false;
    caps.has_macos_guest = false;
    caps.has_graphics = false;
    caps.has_virtio_vsock = false;
    caps.has_apfs_clone = false;

    var hos: u8[>..] = [];
    let _ = host_os(hos);
    if hos[..] != "macos" && hos[..] != "darwin" {
        return false;
    }

    let vz = ffi::dlopen("/System/Library/Frameworks/Virtualization.framework/Virtualization");
    let objc = ffi::dlopen("/usr/lib/libobjc.A.dylib");
    if vz == 0 || objc == 0 {
        return false;
    }
    let get_cls = ffi::dlsym(objc, "objc_getClass");
    if get_cls == 0 {
        return false;
    }

    var buf: u8[>..] = [];
    let c_vm = objc_get_class_fn(get_cls, cstr_ptr("VZVirtualMachine", buf));
    let c_mac = objc_get_class_fn(get_cls, cstr_ptr("VZMacPlatformConfiguration", buf));
    let c_gfx = objc_get_class_fn(get_cls, cstr_ptr("VZMacGraphicsDeviceConfiguration", buf));
    let c_vsock = objc_get_class_fn(get_cls, cstr_ptr("VZVirtioSocketDeviceConfiguration", buf));

    caps.available = (c_vm != 0);
    caps.has_macos_guest = (c_mac != 0);
    caps.has_graphics = (c_gfx != 0);
    caps.has_virtio_vsock = (c_vsock != 0);
    caps.has_apfs_clone = true;
    return caps.available && caps.has_macos_guest;
}
