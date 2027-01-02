// Infrastructure Layer: Fast Pure-K Mobile Execution Backends (Zero QEMU / Zero CoreSimulator):
//   - Engine A (KNix): Compile Pure-K mobile app (+ all 22 host C-ABI symbols) to Linux ARM64 ELF
//                      and execute directly inside zero-HV `knix` (~10-25ms cold start).
//   - Engine B (KVMM): Drive Pure-K MicroVMM `kvmm` (macOS HVF / Linux KVM, CoW <30ms snapshots)
//                      for full Android 36 ARM64 GKI & optional Apple Silicon `ios-vphone`.
//   - Track 4A (macOS Lightweight iOS Host): Compile Pure-K mobile app directly against macOS
//                      CoreGraphics + CoreText + ImageIO (<50ms cold start, zero SpringBoard).

namespace mobile_fast_runtime;

import std;
import os;
import .host_exec;
import src.domain.mobile.toolchain;

fn find_workspace_tool(env_key: const u8[:], bin_name: const u8[:], sibling_rel: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var ev: u8[>..] = [];
    if env_key.len > 0 && env(env_key, ev) && ev.len > 0 && file_exists(ev[..]) {
        out.append(ev[..]);
        return true;
    }
    let argv = args();
    if argv.len > 0 {
        // Resolve sibling repo paths relative to kmobile binary (e.g. .../kmobile/build/kmobile -> .../knix/build/knix)
        let exe = argv[0];
        var last_slash: i64 = -1;
        var prev_slash: i64 = -1;
        var prev2_slash: i64 = -1;
        for i in exe.len {
            if exe[i] == '/' {
                prev2_slash = prev_slash;
                prev_slash = last_slash;
                last_slash = i;
            }
        }
        if last_slash > 0 {
            let c0 = str(exe[..last_slash], "/", bin_name);
            if file_exists(c0[..]) { out.append(c0[..]); return true; }
        }
        if prev_slash > 0 {
            let c1 = str(exe[..prev_slash], "/", sibling_rel);
            if file_exists(c1[..]) { out.append(c1[..]); return true; }
        }
        if prev2_slash > 0 {
            let c2 = str(exe[..prev2_slash], "/", sibling_rel);
            if file_exists(c2[..]) { out.append(c2[..]); return true; }
        }
    }
    let rel1 = str("../", sibling_rel);
    if file_exists(rel1[..]) { out.append(rel1[..]); return true; }
    if host_exec::find_bin(bin_name, out) { return true; }
    return false;
}

fn find_knix_bin(out: u8[>..]&) -> bool {
    if find_workspace_tool("KMOBILE_KNIX_BIN", "knix", "knix/build/knix", out) { return true; }
    return find_workspace_tool("KRUN_KNIX_BIN", "knix", "knix/build/knix", out);
}

fn find_krun_bin(out: u8[>..]&) -> bool {
    return find_workspace_tool("KMOBILE_KRUN_BIN", "krun", "krun/build/krun", out);
}

fn find_kvmm_bin(out: u8[>..]&) -> bool {
    if find_workspace_tool("KMOBILE_KVMM_BIN", "kvmm", "kvmm/build/kvmm", out) { return true; }
    return find_workspace_tool("KRUN_KVMM_BIN", "kvmm", "kvmm/build/kvmm", out);
}

fn find_default_android_kernel(kernel_out: u8[>..]&, ramdisk_out: u8[>..]&) -> bool {
    kernel_out.clear();
    ramdisk_out.clear();
    var home: u8[>..] = [];
    if !env("HOME", home) || home.len == 0 { return false; }
    let apis: const u8[:][4] = ["android-36", "android-35", "android-34", "android-33"];
    let flavors: const u8[:][3] = ["google_apis_playstore", "google_apis", "default"];
    for ai in 4 {
        for fi in 3 {
            let base = str(home[..], "/Library/Android/sdk/system-images/", apis[ai], "/", flavors[fi], "/arm64-v8a");
            let kp = str(base[..], "/kernel-ranchu");
            if file_exists(kp[..]) {
                kernel_out.append(kp[..]);
                let rp = str(base[..], "/ramdisk.img");
                if file_exists(rp[..]) { ramdisk_out.append(rp[..]); }
                return true;
            }
        }
    }
    return false;
}

// Emit C11 host shim implementing ALL 22 kmobile_host_* C-ABI symbols for zero-HV `knix` AArch64 ELF execution.
fn emit_knix_host_shim_c(out_path: const u8[:]) -> bool {
    var c: u8[>..] = [];
    c.append("#include <stdint.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n");
    c.append("#include \"kact_app.h\"\n\n");
    c.append("// All 22 kmobile_host_* C-ABI symbols bridged for Knix zero-HV sandbox\n");
    c.append("static char g_clip[4096]; static int32_t g_clip_len = 0;\n");
    c.append("void kmobile_host_request_redraw(void) {}\n");
    c.append("int32_t kmobile_host_upload_image_rgba(int32_t id, int32_t w, int32_t h, uint64_t ptr, int32_t len) { (void)ptr; return (id>0 && w>0 && h>0 && len==w*h*4) ? 1 : 0; }\n");
    c.append("int32_t kmobile_host_upload_image_encoded(int32_t id, uint64_t ptr, int32_t len) { (void)ptr; return (id>0 && len>0) ? 1 : 0; }\n");
    c.append("void kmobile_host_evict_image(int32_t id) { (void)id; }\n");
    c.append("void kmobile_host_haptic(int32_t style) { (void)style; }\n");
    c.append("void kmobile_host_set_clipboard(uint64_t ptr, int32_t len) { if (!ptr || len<=0) return; int32_t n = len<4095?len:4095; memcpy(g_clip,(const void*)(uintptr_t)ptr,(size_t)n); g_clip[n]=0; g_clip_len=n; }\n");
    c.append("int32_t kmobile_host_get_clipboard(uint64_t dst, int32_t cap) { if (!dst || cap<=0 || g_clip_len<=0) return 0; int32_t n = g_clip_len<cap?g_clip_len:cap; memcpy((void*)(uintptr_t)dst,g_clip,(size_t)n); return n; }\n");
    c.append("int32_t kmobile_host_sandbox_dir(uint64_t dst, int32_t cap) { const char *d = \"/work\"; int32_t n = 5; if (!dst || cap<n) return 0; memcpy((void*)(uintptr_t)dst, d, (size_t)n); return n; }\n");
    c.append("int32_t kmobile_host_open_url(uint64_t ptr, int32_t len) { (void)ptr; return len > 0 ? 1 : 0; }\n");
    c.append("void kmobile_host_pick_media(int32_t kind) { (void)kind; }\n");
    c.append("int32_t kmobile_host_audio_record_start(uint64_t p, int32_t l) { (void)p; (void)l; return 1; }\n");
    c.append("int32_t kmobile_host_audio_record_stop(void) { return 0; }\n");
    c.append("int32_t kmobile_host_audio_play(uint64_t p, int32_t l) { (void)p; (void)l; return 1; }\n");
    c.append("void kmobile_host_audio_stop(void) {}\n");
    c.append("void kmobile_host_notify(uint64_t tp, int32_t tl, uint64_t bp, int32_t bl) { (void)tp; (void)tl; (void)bp; (void)bl; }\n");
    c.append("void kmobile_host_request_permission(int32_t kind) { (void)kind; }\n");
    c.append("int32_t kmobile_host_measure_text(uint64_t ptr, int32_t len, int32_t size_x10, int32_t max_w, int32_t flags, uint64_t ow, uint64_t oh) {\n");
    c.append("  (void)ptr; (void)flags; int32_t fs = size_x10>0 ? size_x10/10 : 14; int32_t w = len * (fs * 6 / 10); if (max_w>0 && w>max_w) w=max_w;\n");
    c.append("  int32_t h = (fs * 14) / 10; if (ow) memcpy((void*)(uintptr_t)ow,&w,4); if (oh) memcpy((void*)(uintptr_t)oh,&h,4); return 1;\n}\n");
    c.append("int32_t kmobile_host_http_request(int32_t m, uint64_t u, int32_t ul, uint64_t h, int32_t hl, uint64_t b, int32_t bl, uint64_t o, int32_t oc, uint64_t ol) { (void)m;(void)u;(void)ul;(void)h;(void)hl;(void)b;(void)bl;(void)o;(void)oc;(void)ol; return -1; }\n");
    c.append("int32_t kmobile_host_audio_level(void) { return 0; }\n");
    c.append("int32_t kmobile_host_save_image(uint64_t p, int32_t l) { (void)p; return l>0?1:0; }\n");
    c.append("int32_t kmobile_host_share_file(uint64_t p, int32_t l, uint64_t m, int32_t ml) { (void)p;(void)m;(void)ml; return l>0?1:0; }\n");
    c.append("void kmobile_host_set_badge(int32_t n) { (void)n; }\n\n");
    c.append("int main(int argc, char **argv) {\n");
    c.append("  k_init(argc, argv);\n");
    c.append("  int32_t w = 393, h = 852, tap_x = -1, tap_y = -1;\n");
    c.append("  for (int i = 1; i < argc; i++) {\n");
    c.append("    if (strcmp(argv[i], \"--tap\") == 0 && i + 2 < argc) { tap_x = atoi(argv[i+1]); tap_y = atoi(argv[i+2]); i += 2; }\n");
    c.append("  }\n");
    c.append("  kact_mobile_init(w, h, 3);\n");
    c.append("  if (tap_x >= 0 && tap_y >= 0) { kact_mobile_touch(0, tap_x, tap_y, 0); kact_mobile_touch(2, tap_x, tap_y, 0); }\n");
    c.append("  int32_t n = kact_mobile_render_frame();\n");
    c.append("  if (n < 32 || n > 524288) { fprintf(stderr, \"invalid KMOB frame len %d\\n\", n); return 2; }\n");
    c.append("  uint8_t *buf = NULL;\n");
    c.append("  int owned = 1;\n");
    c.append("  int32_t words = (n + 3) / 4; buf = (uint8_t *)malloc((size_t)words * 4);\n");
    c.append("  for (int32_t i = 0; i < words; i++) { uint32_t v = (uint32_t)kact_mobile_frame_u32((k_i32)i); memcpy(buf + i*4, &v, 4); }\n");
    c.append("  uint32_t magic = 0; uint16_t ver = 0, ops = 0, sems = 0;\n");
    c.append("  memcpy(&magic, buf, 4); memcpy(&ver, buf + 4, 2); memcpy(&ops, buf + 14, 2); memcpy(&sems, buf + 16, 2);\n");
    c.append("  printf(\"{\\\"ok\\\":true,\\\"engine\\\":\\\"knix-arm64\\\",\\\"magic\\\":%u,\\\"kmob_version\\\":%u,\\\"frame_bytes\\\":%d,\\\"ops\\\":%u,\\\"semantics\\\":%u}\\n\", magic, ver, n, ops, sems);\n");
    c.append("  if (owned) free(buf);\n");
    c.append("  return (magic == 0x4B4D4F42U) ? 0 : 3;\n}\n");
    return write_file(out_path, c[..]);
}

// Engine A: Compile Pure-K mobile app to Linux AArch64 PIE ELF for zero-HV `knix` (~10-20ms cold start)
fn build_knix_arm64_elf(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                        out_elf: u8[>..]&, log_out: u8[>..]&) -> bool {
    out_elf.clear();
    log_out.clear();
    if !mobile_toolchain_ctx::validate_app_name(app_name) {
        log_out.append("invalid app_name");
        return false;
    }
    var k_bin: u8[>..] = [];
    if !host_exec::find_bin("k", k_bin) { log_out.append("k compiler not found"); return false; }
    var zig_bin: u8[>..] = [];
    if !host_exec::find_bin("zig", zig_bin) { log_out.append("zig compiler not found (needed for aarch64-linux-musl ELF)"); return false; }

    let out_dir = str(project_dir, "/build/mobile/knix");
    let _ = host_exec::mkdir_all(out_dir[..]);
    let app_c = str(out_dir[..], "/kact_app.c");
    let app_h = str(out_dir[..], "/kact_app.h");
    let shim_c = str(out_dir[..], "/kmobile_knix_shim.c");
    let elf_p = str(out_dir[..], "/", app_name, ".elf");

    // 1. Emit standalone C11 from Pure-K app
    var kargs: u8[>..] = [];
    host_exec::push_arg(kargs, "-c");
    host_exec::push_arg(kargs, "cd \"$1\" && shift && exec \"$@\"");
    host_exec::push_arg(kargs, "--");
    host_exec::push_arg(kargs, project_dir);
    host_exec::push_arg(kargs, k_bin[..]);
    host_exec::push_arg(kargs, "-o");
    host_exec::push_arg(kargs, app_c[..]);
    host_exec::push_arg(kargs, "--standalone");
    host_exec::push_arg(kargs, "--header");
    host_exec::push_arg(kargs, app_h[..]);
    host_exec::push_arg(kargs, "-O2");
    host_exec::push_arg(kargs, entry_file);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin("/bin/sh", kargs[..], "", sout, serr, 120000) != 0 {
        log_out.append(sout[..]); log_out.append(serr[..]);
        return false;
    }

    if !emit_knix_host_shim_c(shim_c[..]) {
        log_out.append("failed to write kmobile_knix_shim.c");
        return false;
    }

    // 2. Compile kact_app.c -> kact_app.o (suppressing its standalone main), then link real Linux AArch64 PIE ELF
    let app_o = str(out_dir[..], "/kact_app.o");
    var z1: u8[>..] = [];
    host_exec::push_arg(z1, "cc");
    host_exec::push_arg(z1, "-target");
    host_exec::push_arg(z1, "aarch64-linux-musl");
    host_exec::push_arg(z1, "-fPIE");
    host_exec::push_arg(z1, "-O2");
    host_exec::push_arg(z1, "-DKACT_MOBILE_EMBEDDED=1");
    host_exec::push_arg(z1, "-Dmain=kact_app_unused_main");
    host_exec::push_arg(z1, "-c");
    host_exec::push_arg(z1, app_c[..]);
    host_exec::push_arg(z1, "-o");
    host_exec::push_arg(z1, app_o[..]);
    sout.clear(); serr.clear();
    if host_exec::run_bin(zig_bin[..], z1[..], "", sout, serr, 120000) != 0 {
        log_out.append(sout[..]); log_out.append(serr[..]);
        return false;
    }

    var zargs: u8[>..] = [];
    host_exec::push_arg(zargs, "cc");
    host_exec::push_arg(zargs, "-target");
    host_exec::push_arg(zargs, "aarch64-linux-musl");
    host_exec::push_arg(zargs, "-fPIE");
    host_exec::push_arg(zargs, "-pie");
    host_exec::push_arg(zargs, "-O2");
    host_exec::push_arg(zargs, "-I");
    host_exec::push_arg(zargs, out_dir[..]);
    host_exec::push_arg(zargs, shim_c[..]);
    host_exec::push_arg(zargs, app_o[..]);
    host_exec::push_arg(zargs, "-lm");
    host_exec::push_arg(zargs, "-o");
    host_exec::push_arg(zargs, elf_p[..]);
    sout.clear(); serr.clear();
    if host_exec::run_bin(zig_bin[..], zargs[..], "", sout, serr, 120000) != 0 {
        log_out.append(sout[..]); log_out.append(serr[..]);
        return false;
    }
    out_elf.append(elf_p[..]);
    return true;
}

fn extract_last_json_line(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    var end = raw.len;
    while end > 0 && (raw[end - 1] == '\n' || raw[end - 1] == '\r' || raw[end - 1] == ' ') { end -= 1; }
    var start = end;
    while start > 0 && raw[start - 1] != '\n' { start -= 1; }
    out.append(raw[start..end]);
    out.push('\n');
}

fn run_knix_arm64_elf(elf_path: const u8[:], out_json: u8[>..]&, err_out: u8[>..]&) -> bool {
    out_json.clear();
    err_out.clear();
    var knix_p: u8[>..] = [];
    if !find_knix_bin(knix_p) {
        err_out.append("knix binary not found (set KMOBILE_KNIX_BIN or build ../knix)");
        return false;
    }
    var rargs: u8[>..] = [];
    host_exec::push_arg(rargs, "run");
    host_exec::push_arg(rargs, "--");
    host_exec::push_arg(rargs, elf_path);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(knix_p[..], rargs[..], "", sout, serr, 15000);
    if rc != 0 {
        err_out.append(serr[..]);
        if err_out.len == 0 { err_out.append(str("knix exited with code ", rc)[..]); }
        return false;
    }
    extract_last_json_line(sout[..], out_json);
    return true;
}

// Track 4A: Emit macOS native Objective-C Apple CoreGraphics + CoreText + ImageIO lightweight host
// (Zero CoreSimulator, Zero SpringBoard, <50ms cold start rendering genuine Apple typography/graphics).
fn emit_macos_ios_host_m(out_path: const u8[:]) -> bool {
    var m: u8[>..] = [];
    m.append("#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n#import <CoreText/CoreText.h>\n#import <ImageIO/ImageIO.h>\n");
    m.append("#include <stdint.h>\n#include <stdio.h>\n#include <stdlib.h>\n#include <string.h>\n#include \"kact_app.h\"\n\n");
    m.append("// All 22 kmobile_host_* C-ABI symbols (macOS native Apple CoreText/CoreGraphics host)\n");
    m.append("void kmobile_host_request_redraw(void) {}\n");
    m.append("int32_t kmobile_host_upload_image_rgba(int32_t id, int32_t w, int32_t h, uint64_t p, int32_t l) { (void)p; return (id>0&&w>0&&h>0&&l==w*h*4)?1:0; }\n");
    m.append("int32_t kmobile_host_upload_image_encoded(int32_t id, uint64_t p, int32_t l) { (void)p; return (id>0&&l>0)?1:0; }\n");
    m.append("void kmobile_host_evict_image(int32_t id) { (void)id; }\n");
    m.append("void kmobile_host_haptic(int32_t s) { (void)s; }\n");
    m.append("void kmobile_host_set_clipboard(uint64_t p, int32_t l) { (void)p;(void)l; }\n");
    m.append("int32_t kmobile_host_get_clipboard(uint64_t d, int32_t c) { (void)d;(void)c; return 0; }\n");
    m.append("int32_t kmobile_host_sandbox_dir(uint64_t d, int32_t c) { const char *t=\"/tmp\"; if(!d||c<4) return 0; memcpy((void*)(uintptr_t)d,t,4); return 4; }\n");
    m.append("int32_t kmobile_host_open_url(uint64_t p, int32_t l) { (void)p; return l>0?1:0; }\n");
    m.append("void kmobile_host_pick_media(int32_t k) { (void)k; }\n");
    m.append("int32_t kmobile_host_audio_record_start(uint64_t p, int32_t l) { (void)p;(void)l; return 1; }\n");
    m.append("int32_t kmobile_host_audio_record_stop(void) { return 0; }\n");
    m.append("int32_t kmobile_host_audio_play(uint64_t p, int32_t l) { (void)p;(void)l; return 1; }\n");
    m.append("void kmobile_host_audio_stop(void) {}\n");
    m.append("void kmobile_host_notify(uint64_t tp, int32_t tl, uint64_t bp, int32_t bl) { (void)tp;(void)tl;(void)bp;(void)bl; }\n");
    m.append("void kmobile_host_request_permission(int32_t k) { (void)k; }\n");
    m.append("int32_t kmobile_host_measure_text(uint64_t ptr, int32_t len, int32_t sz10, int32_t max_w, int32_t flags, uint64_t ow, uint64_t oh) {\n");
    m.append("  (void)flags; if (!ptr || len<=0) return 0;\n");
    m.append("  @autoreleasepool {\n");
    m.append("    NSString *s = [[NSString alloc] initWithBytes:(const void*)(uintptr_t)ptr length:(NSUInteger)len encoding:NSUTF8StringEncoding];\n");
    m.append("    if (!s) return 0;\n");
    m.append("    CGFloat fsz = sz10 > 0 ? (CGFloat)sz10 / 10.0 : 14.0;\n");
    m.append("    CTFontRef font = CTFontCreateWithName(CFSTR(\".SFNS-Regular\"), fsz, NULL);\n");
    m.append("    NSDictionary *attrs = @{ (id)kCTFontAttributeName: (__bridge id)font };\n");
    m.append("    NSAttributedString *as = [[NSAttributedString alloc] initWithString:s attributes:attrs];\n");
    m.append("    CTFramesetterRef fs = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)as);\n");
    m.append("    CGSize fit = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRangeMake(0, 0), NULL, CGSizeMake(max_w>0?(CGFloat)max_w:4096.0, 4096.0), NULL);\n");
    m.append("    CFRelease(fs); CFRelease(font);\n");
    m.append("    int32_t w = (int32_t)(fit.width + 0.99); int32_t h = (int32_t)(fit.height + 0.99);\n");
    m.append("    if (ow) memcpy((void*)(uintptr_t)ow,&w,4); if (oh) memcpy((void*)(uintptr_t)oh,&h,4); return 1;\n  }\n}\n");
    m.append("int32_t kmobile_host_http_request(int32_t m, uint64_t u, int32_t ul, uint64_t h, int32_t hl, uint64_t b, int32_t bl, uint64_t o, int32_t oc, uint64_t ol) { (void)m;(void)u;(void)ul;(void)h;(void)hl;(void)b;(void)bl;(void)o;(void)oc;(void)ol; return -1; }\n");
    m.append("int32_t kmobile_host_audio_level(void) { return 0; }\n");
    m.append("int32_t kmobile_host_save_image(uint64_t p, int32_t l) { (void)p; return l>0?1:0; }\n");
    m.append("int32_t kmobile_host_share_file(uint64_t p, int32_t l, uint64_t m, int32_t ml) { (void)p;(void)m;(void)ml; return l>0?1:0; }\n");
    m.append("void kmobile_host_set_badge(int32_t n) { (void)n; }\n\n");
    m.append("static void set_rgba(CGContextRef ctx, uint32_t rgba, int stroke) {\n");
    m.append("  CGFloat r=((rgba>>24)&255)/255.0, g=((rgba>>16)&255)/255.0, b=((rgba>>8)&255)/255.0, a=(rgba&255)/255.0;\n");
    m.append("  if (stroke) CGContextSetRGBStrokeColor(ctx,r,g,b,a); else CGContextSetRGBFillColor(ctx,r,g,b,a);\n}\n");
    m.append("static int render_kmob_to_png(const uint8_t *buf, int32_t len, int32_t w, int32_t h, int32_t scale, const char *png_path) {\n");
    m.append("  if (len < 32) return 0;\n");
    m.append("  uint32_t magic=0; uint16_t ops=0, sems=0; int32_t txt_len=0; uint32_t bg=0;\n");
    m.append("  memcpy(&magic,buf,4); memcpy(&ops,buf+14,2); memcpy(&sems,buf+16,2); memcpy(&txt_len,buf+20,4); memcpy(&bg,buf+24,4);\n");
    m.append("  if (magic != 0x4B4D4F42U) return 0;\n");
    m.append("  int32_t txt_base = 32 + (int32_t)ops * 40 + (int32_t)sems * 24;\n");
    m.append("  if (txt_base + txt_len > len) return 0;\n");
    m.append("  CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();\n");
    m.append("  CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)(w*scale), (size_t)(h*scale), 8, (size_t)(w*scale*4), cs, kCGImageAlphaPremultipliedLast);\n");
    m.append("  CGColorSpaceRelease(cs); if (!ctx) return 0;\n");
    m.append("  CGContextTranslateCTM(ctx, 0, (CGFloat)(h*scale)); CGContextScaleCTM(ctx, (CGFloat)scale, -(CGFloat)scale);\n");
    m.append("  set_rgba(ctx, bg, 0); CGContextFillRect(ctx, CGRectMake(0, 0, w, h));\n");
    m.append("  for (int32_t i = 0; i < (int32_t)ops; i++) {\n");
    m.append("    const uint8_t *p = buf + 32 + i * 40;\n");
    m.append("    int32_t k,x,y,rw,rh,aux2; uint32_t ra,fill,border,tp;\n");
    m.append("    memcpy(&k,p,4); memcpy(&x,p+4,4); memcpy(&y,p+8,4); memcpy(&rw,p+12,4); memcpy(&rh,p+16,4);\n");
    m.append("    memcpy(&ra,p+20,4); memcpy(&fill,p+24,4); memcpy(&border,p+28,4); memcpy(&aux2,p+32,4); memcpy(&tp,p+36,4);\n");
    m.append("    uint32_t rad = ra & 65535U, aux = (ra >> 16) & 65535U, toff = tp & 65535U, tlen = (tp >> 16) & 65535U;\n");
    m.append("    if (k == 1 || k == 5 || k == 10) {\n");
    m.append("      CGFloat cr = (CGFloat)rad; if (cr > rw/2.0) cr = rw/2.0; if (cr > rh/2.0) cr = rh/2.0;\n");
    m.append("      CGPathRef path = CGPathCreateWithRoundedRect(CGRectMake(x,y,rw,rh), cr, cr, NULL);\n");
    m.append("      if ((fill & 255) > 0) { set_rgba(ctx, fill, 0); CGContextAddPath(ctx, path); CGContextFillPath(ctx); }\n");
    m.append("      if (k == 1 && aux > 0 && (border & 255) > 0) { set_rgba(ctx, border, 1); CGContextSetLineWidth(ctx, (CGFloat)aux); CGContextAddPath(ctx, path); CGContextStrokePath(ctx); }\n");
    m.append("      CGPathRelease(path);\n");
    m.append("    } else if (k == 2 && tlen > 0 && (int32_t)(toff + tlen) <= txt_len) {\n");
    m.append("      NSString *str = [[NSString alloc] initWithBytes:buf+txt_base+toff length:tlen encoding:NSUTF8StringEncoding];\n");
    m.append("      if (str) {\n");
    m.append("        CGFloat fsz = aux > 0 ? (CGFloat)aux / 10.0 : 13.0;\n");
    m.append("        CTFontRef font = CTFontCreateWithName(CFSTR(\".SFNS-Regular\"), fsz, NULL);\n");
    m.append("        CGColorRef col = CGColorCreateSRGB(((fill>>24)&255)/255.0,((fill>>16)&255)/255.0,((fill>>8)&255)/255.0,(fill&255)/255.0);\n");
    m.append("        NSDictionary *attrs = @{ (id)kCTFontAttributeName: (__bridge id)font, (id)kCTForegroundColorAttributeName: (__bridge id)col };\n");
    m.append("        NSAttributedString *as = [[NSAttributedString alloc] initWithString:str attributes:attrs];\n");
    m.append("        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);\n");
    m.append("        CGContextSaveGState(ctx); CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));\n");
    m.append("        CGContextSetTextPosition(ctx, (CGFloat)x, (CGFloat)y + fsz);\n");
    m.append("        CTLineDraw(line, ctx); CGContextRestoreGState(ctx);\n");
    m.append("        CFRelease(line); CGColorRelease(col); CFRelease(font);\n      }\n");
    m.append("    } else if (k == 3) { CGContextSaveGState(ctx); CGContextClipToRect(ctx, CGRectMake(x,y,rw,rh)); }\n");
    m.append("    else if (k == 4) { CGContextRestoreGState(ctx); }\n  }\n");
    m.append("  CGImageRef img = CGBitmapContextCreateImage(ctx); CGContextRelease(ctx); if (!img) return 0;\n");
    m.append("  CFURLRef url = (__bridge CFURLRef)[NSURL fileURLWithPath:[NSString stringWithUTF8String:png_path]];\n");
    m.append("  CGImageDestinationRef dst = CGImageDestinationCreateWithURL(url, CFSTR(\"public.png\"), 1, NULL);\n");
    m.append("  if (!dst) { CGImageRelease(img); return 0; }\n");
    m.append("  CGImageDestinationAddImage(dst, img, NULL); bool ok = CGImageDestinationFinalize(dst);\n");
    m.append("  CFRelease(dst); CGImageRelease(img); return ok ? 1 : 0;\n}\n\n");
    m.append("int main(int argc, char **argv) {\n");
    m.append("  @autoreleasepool {\n");
    m.append("    k_init(argc, argv);\n");
    m.append("    const char *snap_png = NULL; int32_t dark = 1;\n");
    m.append("    for (int i = 1; i < argc; i++) {\n");
    m.append("      if (strcmp(argv[i], \"--snap-png\") == 0 && i+1<argc) { snap_png = argv[++i]; }\n");
    m.append("      else if (strcmp(argv[i], \"--dark\") == 0 && i+1<argc) { dark = atoi(argv[++i]); }\n");
    m.append("    }\n");
    m.append("    kact_mobile_init(393, 852, 2);\n");
    m.append("    int32_t n = (int32_t)kact_mobile_render_frame();\n");
    m.append("    if (n < 32 || n > 524288) return 2;\n");
    m.append("    int32_t w = (n+3)/4; uint8_t *buf=(uint8_t*)malloc((size_t)w*4); int owned=1;\n");
    m.append("    for (int32_t i=0;i<w;i++){uint32_t v=(uint32_t)kact_mobile_frame_u32((k_i32)i);memcpy(buf+i*4,&v,4);}\n");
    m.append("    int png_ok = 1;\n");
    m.append("    if (snap_png) png_ok = render_kmob_to_png(buf, n, 393, 852, 2, snap_png);\n");
    m.append("    uint16_t ver=0, ops=0; memcpy(&ver,buf+4,2); memcpy(&ops,buf+14,2);\n");
    m.append("    printf(\"{\\\"ok\\\":%s,\\\"engine\\\":\\\"macos-ios-coretext\\\",\\\"zero_simulator\\\":true,\\\"kmob_version\\\":%u,\\\"frame_bytes\\\":%d,\\\"ops\\\":%u}\\n\", png_ok?\"true\":\"false\", ver, n, ops);\n");
    m.append("    if (owned) free(buf);\n");
    m.append("    return png_ok ? 0 : 3;\n  }\n}\n");
    return write_file(out_path, m[..]);
}

fn build_macos_ios_host(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                        out_bin: u8[>..]&, log_out: u8[>..]&) -> bool {
    out_bin.clear();
    log_out.clear();
    if !mobile_toolchain_ctx::validate_app_name(app_name) { log_out.append("invalid app_name"); return false; }
    var k_bin: u8[>..] = [];
    if !host_exec::find_bin("k", k_bin) { log_out.append("k compiler not found"); return false; }
    var clang_bin: u8[>..] = [];
    if !host_exec::find_bin("clang", clang_bin) { log_out.append("clang not found"); return false; }

    let out_dir = str(project_dir, "/build/mobile/macos-ios");
    let _ = host_exec::mkdir_all(out_dir[..]);
    let app_c = str(out_dir[..], "/kact_app.c");
    let app_h = str(out_dir[..], "/kact_app.h");
    let host_m = str(out_dir[..], "/kmobile_macos_ios_host.m");
    let exe_p = str(out_dir[..], "/", app_name);

    var kargs: u8[>..] = [];
    host_exec::push_arg(kargs, "-c");
    host_exec::push_arg(kargs, "cd \"$1\" && shift && exec \"$@\"");
    host_exec::push_arg(kargs, "--");
    host_exec::push_arg(kargs, project_dir);
    host_exec::push_arg(kargs, k_bin[..]);
    host_exec::push_arg(kargs, "-o");
    host_exec::push_arg(kargs, app_c[..]);
    host_exec::push_arg(kargs, "--standalone");
    host_exec::push_arg(kargs, "--header");
    host_exec::push_arg(kargs, app_h[..]);
    host_exec::push_arg(kargs, "-O2");
    host_exec::push_arg(kargs, entry_file);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin("/bin/sh", kargs[..], "", sout, serr, 120000) != 0 {
        log_out.append(sout[..]); log_out.append(serr[..]);
        return false;
    }
    if !emit_macos_ios_host_m(host_m[..]) { log_out.append("failed writing macos-ios host"); return false; }

    // Compile app C + Objective-C Apple CoreGraphics/CoreText host natively (zero CoreSimulator!)
    let app_o = str(out_dir[..], "/kact_app.o");
    var c1: u8[>..] = [];
    host_exec::push_arg(c1, "-O2");
    host_exec::push_arg(c1, "-DKACT_MOBILE_EMBEDDED=1");
    host_exec::push_arg(c1, "-Dmain=kact_app_unused_main");
    host_exec::push_arg(c1, "-c");
    host_exec::push_arg(c1, app_c[..]);
    host_exec::push_arg(c1, "-o");
    host_exec::push_arg(c1, app_o[..]);
    sout.clear(); serr.clear();
    if host_exec::run_bin(clang_bin[..], c1[..], "", sout, serr, 120000) != 0 {
        log_out.append(sout[..]); log_out.append(serr[..]);
        return false;
    }

    var c2: u8[>..] = [];
    host_exec::push_arg(c2, "-O2");
    host_exec::push_arg(c2, "-fobjc-arc");
    host_exec::push_arg(c2, "-I");
    host_exec::push_arg(c2, out_dir[..]);
    host_exec::push_arg(c2, host_m[..]);
    host_exec::push_arg(c2, app_o[..]);
    host_exec::push_arg(c2, "-framework"); host_exec::push_arg(c2, "Foundation");
    host_exec::push_arg(c2, "-framework"); host_exec::push_arg(c2, "CoreGraphics");
    host_exec::push_arg(c2, "-framework"); host_exec::push_arg(c2, "CoreText");
    host_exec::push_arg(c2, "-framework"); host_exec::push_arg(c2, "ImageIO");
    host_exec::push_arg(c2, "-lm");
    host_exec::push_arg(c2, "-o");
    host_exec::push_arg(c2, exe_p[..]);
    sout.clear(); serr.clear();
    if host_exec::run_bin(clang_bin[..], c2[..], "", sout, serr, 120000) != 0 {
        log_out.append(sout[..]); log_out.append(serr[..]);
        return false;
    }
    out_bin.append(exe_p[..]);
    return true;
}

fn run_macos_ios_host(bin_path: const u8[:], snap_png: const u8[:], out_json: u8[>..]&, err_out: u8[>..]&) -> bool {
    out_json.clear();
    err_out.clear();
    var rargs: u8[>..] = [];
    if snap_png.len > 0 {
        host_exec::push_arg(rargs, "--snap-png");
        host_exec::push_arg(rargs, snap_png);
    }
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(bin_path, rargs[..], "", sout, serr, 15000);
    if rc != 0 {
        err_out.append(serr[..]);
        if err_out.len == 0 { err_out.append(str("macos-ios host exited with code ", rc)[..]); }
        return false;
    }
    extract_last_json_line(sout[..], out_json);
    return true;
}

// Engine B: Execute or CoW-restore a Pure-K `kvmm` ARM64 MicroVM (Android GKI or iOS VPHONE600AP)
fn run_kvmm_vm(
    profile: const u8[:],
    kernel_path: const u8[:],
    ramdisk_path: const u8[:],
    restore_from: const u8[:],
    snapshot_out: const u8[:],
    stop_marker: const u8[:],
    max_ms: i64,
    out_json: u8[>..]&,
    err_out: u8[>..]&
) -> bool {
    out_json.clear();
    err_out.clear();
    var kvmm_p: u8[>..] = [];
    if !find_kvmm_bin(kvmm_p) {
        err_out.append("kvmm binary not found (set KMOBILE_KVMM_BIN or build ../kvmm)");
        return false;
    }
    var kargs: u8[>..] = [];
    if restore_from.len > 0 {
        host_exec::push_arg(kargs, "restore");
        host_exec::push_arg(kargs, "--from");
        host_exec::push_arg(kargs, restore_from);
    } else {
        var kp: u8[>..] = [];
        var rp: u8[>..] = [];
        if kernel_path.len > 0 {
            kp.append(kernel_path);
            rp.append(ramdisk_path);
        } else if profile == "android" {
            if !find_default_android_kernel(kp, rp) {
                err_out.append("no Android ARM64 kernel-ranchu found in SDK (pass --kernel PATH)");
                return false;
            }
        } else {
            err_out.append("kvmm-ios requires user-supplied --kernel <kernelcache.bin> (Apple firmware is never bundled)");
            return false;
        }
        host_exec::push_arg(kargs, "boot");
        host_exec::push_arg(kargs, "--profile");
        host_exec::push_arg(kargs, profile);
        host_exec::push_arg(kargs, "--kernel");
        host_exec::push_arg(kargs, kp[..]);
        if rp.len > 0 {
            host_exec::push_arg(kargs, "--ramdisk");
            host_exec::push_arg(kargs, rp[..]);
        }
        host_exec::push_arg(kargs, "--ram-mb");
        host_exec::push_arg(kargs, "256");
    }
    if stop_marker.len > 0 {
        host_exec::push_arg(kargs, "--stop-marker");
        host_exec::push_arg(kargs, stop_marker);
    }
    if snapshot_out.len > 0 {
        host_exec::push_arg(kargs, "--snapshot-out");
        host_exec::push_arg(kargs, snapshot_out);
    }
    let tmo = if max_ms > 0 { max_ms } else { 5000 };
    host_exec::push_arg(kargs, "--max-ms");
    host_exec::push_arg(kargs, str(tmo)[..]);
    host_exec::push_arg(kargs, "--json");

    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let rc = host_exec::run_bin(kvmm_p[..], kargs[..], "", sout, serr, (tmo as i32) + 15000);
    if rc != 0 {
        err_out.append(serr[..]);
        if err_out.len == 0 { err_out.append(sout[..]); }
        return false;
    }
    out_json.append(sout[..]);
    return true;
}
