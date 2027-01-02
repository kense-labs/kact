// Infrastructure Layer: Pure-K VirtIO-GPU-2D Device Controller (VirtIO Device ID 16).
// Handles 2D scanout setup, host backing transfer, and Dirty-Rect flushes directly into
// `shm_ring::publish_rgba_frame` for 60fps zero-copy rendering inside KStudio KGPUI.

namespace virtio_gpu_2d;

import std;
import src.domain.fleet.frame_ring;
import src.infrastructure.hypervisor.hv_backend;
import src.infrastructure.frame_ring.shm_ring;

const VIRTIO_ID_GPU: u32 = 16;
const VIRTIO_GPU_CMD_GET_DISPLAY_INFO: u32 = 0x0100;
const VIRTIO_GPU_CMD_RESOURCE_CREATE_2D: u32 = 0x0101;
const VIRTIO_GPU_CMD_SET_SCANOUT: u32 = 0x0103;
const VIRTIO_GPU_CMD_RESOURCE_FLUSH: u32 = 0x0104;
const VIRTIO_GPU_CMD_TRANSFER_TO_HOST_2D: u32 = 0x0105;
const VIRTIO_GPU_CMD_RESOURCE_ATTACH_BACKING: u32 = 0x0106;
const VIRTIO_GPU_RESP_OK_NODATA: u32 = 0x1100;
const VIRTIO_GPU_RESP_OK_DISPLAY_INFO: u32 = 0x1101;

struct Gpu2dState {
    enabled: bool = false,
    width: i32 = 1280,
    height: i32 = 720,
    scanout_res_id: u32 = 0,
    backing_gpa: u64 = 0,
    backing_len: u64 = 0,
    flush_count: u64 = 0,
    ring_path: u8[..255] = "",
    shadow_rgba: u8[>..] = [],
}

fn init_gpu_2d(st: Gpu2dState&, width: i32, height: i32, ring_path: const u8[:]) {
    st.enabled = true;
    st.width = if width >= 1 && width <= frame_ring::MAX_FRAME_W { width } else { 1280 };
    st.height = if height >= 1 && height <= frame_ring::MAX_FRAME_H { height } else { 720 };
    st.scanout_res_id = 0;
    st.backing_gpa = 0;
    st.backing_len = 0;
    st.flush_count = 0;
    st.ring_path.clear();
    let n = min(ring_path.len, 255);
    for i in n { st.ring_path.push(ring_path[i]); }
    let need = frame_ring::frame_buffer_bytes(st.width as i64, st.height as i64);
    st.shadow_rgba.clear();
    st.shadow_rgba.resize(need, 0);
}

// Flush a Dirty-Rect from guest RAM into the 3-slot lock-free shared frame ring.
fn flush_dirty_rect(st: Gpu2dState&, ram: const hv_backend::GuestRam&,
                    dx: i32, dy: i32, dw: i32, dh: i32) -> bool {
    if !st.enabled || st.backing_gpa == 0 { return false; }
    let cx, cy, cw, ch = frame_ring::clamp_dirty_rect(dx, dy, dw, dh, st.width, st.height);
    if cw == 0 || ch == 0 { return true; }
    let stride = frame_ring::frame_stride_bytes(st.width as i64);
    var row_buf: u8[>..] = [];
    row_buf.resize((cw as i64) * 4, 0);
    for ry in ch {
        let y = cy + ry;
        let row_off = (y as i64) * stride + (cx as i64) * 4;
        if !hv_backend::ram_read_bytes(ram, st.backing_gpa + (row_off as u64), row_buf[..]) {
            return false;
        }
        // Convert guest BGRX/XRGB8888 to RGBA8 for GPU upload
        for rx in cw {
            let src_i = (rx as i64) * 4;
            let dst_i = row_off + src_i;
            if dst_i + 3 < st.shadow_rgba.len {
                st.shadow_rgba[dst_i + 0] = row_buf[src_i + 2];
                st.shadow_rgba[dst_i + 1] = row_buf[src_i + 1];
                st.shadow_rgba[dst_i + 2] = row_buf[src_i + 0];
                st.shadow_rgba[dst_i + 3] = 255;
            }
        }
    }
    st.flush_count += 1;
    if st.ring_path.len > 0 {
        return shm_ring::publish_rgba_frame(st.ring_path[..], st.width, st.height,
                                            st.shadow_rgba[..], cx, cy, cw, ch);
    }
    return true;
}
