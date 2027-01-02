import std;
import os;
import .hv_abi_darwin;
import .hv_abi_linux;
import .hv_abi_win;

fn main() {
    let argv = args();
    var hos: u8[>..] = [];
    if argv.len >= 2 {
        hos.append(argv[1]);
    } else {
        let _ = host_os(hos);
    }
    if hos[..] == "linux" {
        hv_abi_linux::emit_linux_hv_shim();
    } else if hos[..] == "windows" {
        hv_abi_win::emit_windows_hv_shim();
    } else {
        hv_abi_darwin::emit_darwin_hv_shim();
    }
}
