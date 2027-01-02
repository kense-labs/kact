// Infrastructure Layer: Production Pure-K -> Android Native (Multi-ABI ELF .so + JNI + Gradle APK/AAB) Builder.
// Emits standalone Pure-K C11 via `k -o kact_app.c --standalone --header kact_app.h`, compiles
// Android NDK Bionic shared libraries (`arm64-v8a`, `armeabi-v7a`, `x86_64`) or honest `zig cc`
// CI-only musl fallback when NDK is absent, generates a package-isolated zero-WebView Android host:
//   - KMOB v1/v2/v3 Canvas + StaticLayout multi-line text + OP_IMAGE(11) Bitmap LRU cache + OP_SHADOW(5)
//   - On-demand Choreographer.FrameCallback (auto-paused when idle or backgrounded)
//   - Thread-safe async redraw wakeup (`kmobile_host_request_redraw`) via cached JavaVM*
//   - Full CJK IME & soft keyboard (`onCreateInputConnection` + `InputMethodManager`)
//   - Dynamic `WindowInsets` (status bar, nav bar, display cutout, live IME keyboard height)
//   - Release APK/AAB + keystore signing (env passwords only) + fail-closed `apksigner verify`.

namespace mobile_android_builder;

import std;
import os;
import .host_exec;
import .icon_gen;
import .android_push;
import .host_media;
import kboot_ddd;
import src.domain.mobile.toolchain;
import src.domain.mobile.manifest;

struct AndroidBuildConfig {
    want_apk: bool = false,
    release_mode: bool = false,
    want_aab: bool = false,
    version_name: u8[..31] = "1.0.0",
    version_code: i32 = 1,
    min_sdk: i32 = 26,
    target_sdk: i32 = 35,
    abi_mask: i32 = 1, // bit0=arm64-v8a, bit1=armeabi-v7a, bit2=x86_64
    cleartext_debug: bool = true,
    url_scheme: u8[..31] = "",
    keystore_path: u8[..255] = "",
    key_alias: u8[..63] = "",
    icon_path: u8[..255] = "",
    perm_camera: u8[..127] = "",
    perm_microphone: u8[..127] = "",
    perm_notifications: bool = false,
}

fn load_android_config_from_project(project_dir: const u8[:], want_apk: bool, out: AndroidBuildConfig&) {
    out.want_apk = want_apk;
    var mf = mobile_manifest_ctx::MobileAppManifest { .. };
    var raw: u8[>..] = [];
    let p_km = str(project_dir, "/kmobile.kcl");
    let p_ka = str(project_dir, "/kact.kcl");
    if file_exists(p_km[..]) && read_file(p_km[..], raw) {
        let _ = mobile_manifest_ctx::parse_manifest_text(raw[..], mf);
    } else if file_exists(p_ka[..]) && read_file(p_ka[..], raw) {
        let _ = mobile_manifest_ctx::parse_manifest_text(raw[..], mf);
    }
    if mf.loaded {
        out.version_name = mf.version_name;
        out.version_code = mf.version_code;
        out.min_sdk = mf.android_min_sdk;
        out.target_sdk = mf.android_target_sdk;
        out.abi_mask = mf.android_abi_mask;
        out.cleartext_debug = mf.android_cleartext_debug;
        out.url_scheme = mf.url_scheme;
        out.icon_path = mf.icon_path;
        out.perm_camera = mf.perm_camera;
        out.perm_microphone = mf.perm_microphone;
        out.perm_notifications = mf.perm_notifications;
    }
}

fn resolve_android_sdk_root(out: u8[>..]&) -> bool {
    out.clear();
    var sdk: u8[>..] = [];
    if env("ANDROID_HOME", sdk) && sdk.len > 0 && is_dir(sdk[..]) {
        out.append(sdk[..]);
        return true;
    }
    sdk.clear();
    if env("ANDROID_SDK_ROOT", sdk) && sdk.len > 0 && is_dir(sdk[..]) {
        out.append(sdk[..]);
        return true;
    }
    var home: u8[>..] = [];
    if env("HOME", home) && home.len > 0 {
        let p1 = str(home[..], "/Library/Android/sdk");
        if is_dir(p1[..]) { out.append(p1[..]); return true; }
        let p2 = str(home[..], "/Android/Sdk");
        if is_dir(p2[..]) { out.append(p2[..]); return true; }
    }
    if is_dir("/opt/homebrew/share/android-commandlinetools") {
        out.append("/opt/homebrew/share/android-commandlinetools");
        return true;
    }
    return false;
}

fn resolve_ndk_root(out: u8[>..]&) -> bool {
    out.clear();
    var ndk: u8[>..] = [];
    if env("ANDROID_NDK_HOME", ndk) && ndk.len > 0 && is_dir(str(ndk[..], "/toolchains")[..]) {
        out.append(ndk[..]);
        return true;
    }
    var sdk: u8[>..] = [];
    if resolve_android_sdk_root(sdk) {
        let p_def = str(sdk[..], "/ndk-bundle");
        if is_dir(str(p_def[..], "/toolchains")[..]) { out.append(p_def[..]); return true; }
        // Probe latest versioned SDK NDK (`$ANDROID_HOME/ndk/<ver>`)
        var args: u8[>..] = [];
        host_exec::push_arg(args, "-c");
        host_exec::push_arg(args, "ls -1 \"$1/ndk\" 2>/dev/null | sort -V | tail -n 1");
        host_exec::push_arg(args, "--");
        host_exec::push_arg(args, sdk[..]);
        var sout: u8[>..] = []; var serr: u8[>..] = [];
        if host_exec::run_bin("/bin/sh", args[..], "", sout, serr, 3000) == 0 {
            let ver = trim(sout[..]);
            if ver.len > 0 {
                let p_ver = str(sdk[..], "/ndk/", ver);
                if is_dir(str(p_ver[..], "/toolchains")[..]) { out.append(p_ver[..]); return true; }
            }
        }
    }
    return false;
}

fn find_ndk_clang_for_abi(abi: const u8[:], min_sdk: i32, out: u8[>..]&) -> bool {
    out.clear();
    var ndk: u8[>..] = [];
    if !resolve_ndk_root(ndk) { return false; }
    let api = mobile_toolchain_ctx::clamp_min_sdk(min_sdk);
    let prefix = if abi == "armeabi-v7a" { "armv7a-linux-androideabi" }
                 else if abi == "x86_64" { "x86_64-linux-android" }
                 else { "aarch64-linux-android" };
    let hosts: const u8[:][3] = ["darwin-x86_64", "darwin-arm64", "linux-x86_64"];
    for i in 3 {
        let cand = str(ndk[..], "/toolchains/llvm/prebuilt/", hosts[i], "/bin/", prefix, api, "-clang");
        if file_exists(cand[..]) {
            out.append(cand[..]);
            return true;
        }
    }
    return false;
}

fn find_gradle_bin(out: u8[>..]&) -> bool {
    out.clear();
    if file_exists("/opt/homebrew/opt/gradle@8/bin/gradle") {
        out.append("/opt/homebrew/opt/gradle@8/bin/gradle");
        return true;
    }
    if file_exists("/usr/local/opt/gradle@8/bin/gradle") {
        out.append("/usr/local/opt/gradle@8/bin/gradle");
        return true;
    }
    return host_exec::find_bin("gradle", out);
}

fn write_android_compat_headers(compat_dir: const u8[:]) -> bool {
    let sys_dir = str(compat_dir, "/sys");
    let _ = host_exec::mkdir_all(sys_dir[..]);
    let rand_h = "#pragma once\n#include <stddef.h>\n#include <stdlib.h>\nstatic inline int getentropy(void *buf, size_t len) { arc4random_buf(buf, len); return 0; }\n";
    let spawn_h = "#pragma once\n#include <errno.h>\n#include <sys/types.h>\ntypedef int posix_spawn_file_actions_t;\ntypedef int posix_spawnattr_t;\n#define POSIX_SPAWN_SETPGROUP 0x02\nstatic inline int posix_spawn_file_actions_init(posix_spawn_file_actions_t *a) { (void)a; return 0; }\nstatic inline int posix_spawn_file_actions_destroy(posix_spawn_file_actions_t *a) { (void)a; return 0; }\nstatic inline int posix_spawn_file_actions_addopen(posix_spawn_file_actions_t *a, int fd, const char *p, int fl, mode_t m) { (void)a;(void)fd;(void)p;(void)fl;(void)m; return 0; }\nstatic inline int posix_spawnattr_init(posix_spawnattr_t *a) { (void)a; return 0; }\nstatic inline int posix_spawnattr_destroy(posix_spawnattr_t *a) { (void)a; return 0; }\nstatic inline int posix_spawnattr_setflags(posix_spawnattr_t *a, short f) { (void)a;(void)f; return 0; }\nstatic inline int posix_spawnattr_setpgroup(posix_spawnattr_t *a, pid_t p) { (void)a;(void)p; return 0; }\nstatic inline int posix_spawnp(pid_t *pid, const char *f, const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *at, char *const av[], char *const ev[]) { (void)pid;(void)f;(void)fa;(void)at;(void)av;(void)ev; return ENOSYS; }\n";
    return write_file(str(sys_dir[..], "/random.h")[..], rand_h) &&
           write_file(str(compat_dir, "/spawn.h")[..], spawn_h);
}

fn find_ndk_clang(out: u8[>..]&) -> bool {
    return find_ndk_clang_for_abi("arm64-v8a", 28, out);
}

fn find_android_build_tool(tool_name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var sdk: u8[>..] = [];
    if !resolve_android_sdk_root(sdk) { return false; }
    if !is_dir(str(sdk[..], "/build-tools")[..]) { return false; }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-c");
    host_exec::push_arg(args, "ls -1 \"$1/build-tools\" 2>/dev/null | sort -V | tail -n 1");
    host_exec::push_arg(args, "--");
    host_exec::push_arg(args, sdk[..]);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    if host_exec::run_bin("/bin/sh", args[..], "", sout, serr, 3000) != 0 { return false; }
    let ver = trim(sout[..]);
    if ver.len == 0 { return false; }
    let full = str(sdk[..], "/build-tools/", ver, "/", tool_name);
    if file_exists(full[..]) {
        out.append(full[..]);
        return true;
    }
    return false;
}

fn append_jni_exports_for_prefix(c: u8[>..]&, jni_prefix: const u8[:], class_name: const u8[:]) {
    let base = str("Java_", jni_prefix, "_", class_name, "_");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeInit(JNIEnv *e, jclass c, jint w, jint h, jint sc) {\n");
    c.append("    (void)e; (void)c; ensure_k_init(); km_lock(); jint r = (jint)kact_mobile_init(w, h, sc); km_unlock(); return r;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeSetViewport(JNIEnv *e, jclass c, jint w, jint h, jint sc, jint st, jint sb, jint dk) {\n");
    c.append("    (void)e; (void)c; ensure_k_init(); km_lock(); jint r = (jint)kact_mobile_set_viewport(w, h, sc, st, sb, dk); km_unlock(); return r;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeTick(JNIEnv *e, jclass c, jint fno, jint ts) {\n");
    c.append("    (void)e; (void)c; ensure_k_init();\n#if KMOB_HAS_TICK\n    km_lock(); jint r = (jint)kact_mobile_tick(fno, ts); km_unlock(); return r;\n#else\n    (void)ts; return fno;\n#endif\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeTouch(JNIEnv *e, jclass c, jint ph, jint x, jint y, jint pid) {\n");
    c.append("    (void)e; (void)c; ensure_k_init(); km_lock(); jint r = (jint)kact_mobile_touch(ph, x, y, pid); km_unlock(); return r;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativePinch(JNIEnv *e, jclass c, jint cx, jint cy, jint sm) {\n");
    c.append("    (void)e; (void)c; ensure_k_init(); km_lock(); jint r = (jint)kact_mobile_pinch(cx, cy, sm); km_unlock(); return r;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeKey(JNIEnv *e, jclass c, jint cp, jint bs) {\n");
    c.append("    (void)e; (void)c; ensure_k_init(); km_lock(); jint r = (jint)kact_mobile_key(cp, bs); km_unlock(); return r;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeImeEvent(JNIEnv *e, jclass c, jint kind, jstring text) {\n");
    c.append("    (void)c; ensure_k_init();\n");
    c.append("    if (!text) {\n        km_lock();\n#if KMOB_HAS_IME\n        jint r = (jint)kmobile_ime_event(kind, 0, 0);\n#else\n        jint r = (kind == 3) ? (jint)kact_mobile_key(0, 1) : 0;\n#endif\n        km_unlock(); return r;\n    }\n");
    c.append("    const char *u = (*e)->GetStringUTFChars(e, text, NULL);\n    jint rc = 0;\n");
    c.append("    if (u) {\n        size_t n = strlen(u); km_lock();\n");
    c.append("#if KMOB_HAS_IME\n        rc = (jint)kmobile_ime_event(kind, (k_u64)(uintptr_t)u, (k_i32)n);\n#else\n        if (kind == 1) { for (size_t i = 0; i < n; i++) kact_mobile_key((k_i32)(uint8_t)u[i], 0); rc = (jint)n; }\n#endif\n");
    c.append("        km_unlock(); (*e)->ReleaseStringUTFChars(e, text, u);\n    }\n    return rc;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeSetKeyboardHeight(JNIEnv *e, jclass c, jint kbPt) {\n");
    c.append("    (void)e; (void)c; ensure_k_init();\n#if KMOB_HAS_KB_H\n    km_lock(); jint r = (jint)kmobile_set_keyboard_height(kbPt); km_unlock(); return r;\n#else\n    (void)kbPt; return 0;\n#endif\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeLifecycle(JNIEnv *e, jclass c, jint ev) {\n");
    c.append("    (void)e; (void)c; ensure_k_init();\n#if KMOB_HAS_LIFE\n    km_lock(); jint r = (jint)kmobile_lifecycle(ev); km_unlock(); return r;\n#else\n    (void)ev; return 0;\n#endif\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeBackPressed(JNIEnv *e, jclass c) {\n");
    c.append("    (void)e; (void)c; ensure_k_init();\n#if KMOB_HAS_BACK\n    km_lock(); jint r = (jint)kmobile_back_pressed(); km_unlock(); return r;\n#else\n    return 0;\n#endif\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeSetSandboxDir(JNIEnv *e, jclass c, jstring dir) {\n");
    c.append("    (void)c; ensure_k_init(); if (!dir) return 0;\n");
    c.append("    const char *u = (*e)->GetStringUTFChars(e, dir, NULL);\n    jint rc = 0;\n");
    c.append("    if (u) {\n        size_t n = strlen(u); if (n > 511) n = 511; km_lock();\n        memcpy(g_sandbox_dir, u, n); g_sandbox_dir[n] = 0; g_sandbox_len = (int32_t)n;\n");
    c.append("#if KMOB_HAS_SBOX\n        rc = (jint)kmobile_set_sandbox_dir((k_u64)(uintptr_t)u, (k_i32)n);\n#endif\n");
    c.append("        km_unlock(); (*e)->ReleaseStringUTFChars(e, dir, u);\n    }\n    return rc;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeDeepLink(JNIEnv *e, jclass c, jstring url) {\n");
    c.append("    (void)c; ensure_k_init(); if (!url) return 0;\n");
    c.append("    const char *u = (*e)->GetStringUTFChars(e, url, NULL);\n");
    c.append("    km_lock();\n");
    c.append("    if (u) { for (size_t i = 0; u[i]; i++) kact_mobile_push_url_byte((k_i32)(uint8_t)u[i]); (*e)->ReleaseStringUTFChars(e, url, u); }\n");
    c.append("    jint r = (jint)kact_mobile_commit_url(); km_unlock(); return r;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeMediaLimit(JNIEnv *e, jclass c) {\n");
    c.append("    (void)e; (void)c;\n#if KMOB_HAS_MEDIA_LIMIT\n    return (jint)kmobile_media_limit();\n#else\n    return 0;\n#endif\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativeMediaResult(JNIEnv *e, jclass c, jint reqId, jint status, jstring path) {\n");
    c.append("    (void)c; ensure_k_init();\n");
    c.append("    if (!path) {\n#if KMOB_HAS_MEDIA_CB\n        km_lock(); jint r = (jint)kmobile_media_result(reqId, status, 0, 0); km_unlock(); return r;\n#else\n        (void)e; (void)reqId; (void)status; return 0;\n#endif\n    }\n");
    c.append("    const char *u = (*e)->GetStringUTFChars(e, path, NULL);\n    jint rc = 0;\n");
    c.append("    if (u) {\n        size_t n = strlen(u); km_lock();\n#if KMOB_HAS_MEDIA_CB\n        rc = (jint)kmobile_media_result(reqId, status, (k_u64)(uintptr_t)u, (k_i32)n);\n#else\n        (void)reqId; (void)status; (void)n;\n#endif\n        km_unlock(); (*e)->ReleaseStringUTFChars(e, path, u);\n    }\n    return rc;\n}\n");
    c.append("JNIEXPORT jint JNICALL "); c.append(base[..]); c.append("nativePermissionResult(JNIEnv *e, jclass c, jint permId, jint granted) {\n");
    c.append("    (void)e; (void)c; ensure_k_init();\n#if KMOB_HAS_PERM_CB\n    km_lock(); jint r = (jint)kmobile_permission_result(permId, granted); km_unlock(); return r;\n#else\n    (void)permId; (void)granted; return 0;\n#endif\n}\n");
    c.append("JNIEXPORT jbyteArray JNICALL "); c.append(base[..]); c.append("nativeRenderFrame(JNIEnv *e, jclass c) {\n");
    c.append("    (void)c; ensure_k_init();\n");
    c.append("    km_lock();\n");
    c.append("    int n = (int)kact_mobile_render_frame();\n");
    c.append("    if (n < 32 || n > 524288) { km_unlock(); return NULL; }\n");
    c.append("#if KMOB_HAS_FRAME_PTR\n");
    c.append("    uint64_t fptr = (uint64_t)kact_mobile_frame_ptr();\n");
    c.append("    if (fptr != 0) {\n");
    c.append("        jbyteArray zarr = (*e)->NewByteArray(e, n);\n");
    c.append("        if (zarr) (*e)->SetByteArrayRegion(e, zarr, 0, n, (const jbyte *)(uintptr_t)fptr);\n");
    c.append("        km_unlock(); return zarr;\n    }\n#endif\n");
    c.append("    int words = (n + 3) / 4;\n");
    c.append("    jbyte *tmp = (jbyte *)malloc((size_t)(words * 4));\n");
    c.append("    if (!tmp) { km_unlock(); return NULL; }\n");
    c.append("    for (int i = 0; i < words; i++) {\n");
    c.append("        uint32_t w = (uint32_t)kact_mobile_frame_u32(i);\n");
    c.append("        tmp[i*4+0] = (jbyte)(w & 255); tmp[i*4+1] = (jbyte)((w >> 8) & 255);\n");
    c.append("        tmp[i*4+2] = (jbyte)((w >> 16) & 255); tmp[i*4+3] = (jbyte)((w >> 24) & 255);\n");
    c.append("    }\n    km_unlock();\n");
    c.append("    jbyteArray arr = (*e)->NewByteArray(e, n);\n");
    c.append("    if (arr) (*e)->SetByteArrayRegion(e, arr, 0, n, tmp);\n");
    c.append("    free(tmp);\n    return arr;\n}\n");
}

fn write_jni_bridge_c(out_c: const u8[:], hdr_name: const u8[:], hdr_text: const u8[:], pkg_dir: const u8[:], jni_prefix: const u8[:], use_minimal_jni: bool) -> bool {
    let has_tick = find(hdr_text, "kact_mobile_tick(") >= 0;
    let has_ime = find(hdr_text, "kmobile_ime_event(") >= 0;
    let has_kb = find(hdr_text, "kmobile_set_keyboard_height(") >= 0;
    let has_life = find(hdr_text, "kmobile_lifecycle(") >= 0;
    let has_back = find(hdr_text, "kmobile_back_pressed(") >= 0;
    let has_sbox = find(hdr_text, "kmobile_set_sandbox_dir(") >= 0;
    let has_media_cb = find(hdr_text, "kmobile_media_result(") >= 0;
    let has_perm_cb = find(hdr_text, "kmobile_permission_result(") >= 0;
    let has_frame_ptr = find(hdr_text, "kact_mobile_frame_ptr(") >= 0;
    var c: u8[>..] = [];
    c.append("// Auto-generated by KMobile Pure-K Android Builder (Zero WebView / KMOB v1/v2/v3)\n");
    c.append("#include <stdint.h>\n#include <stddef.h>\n#include <stdlib.h>\n#include <string.h>\n#include <pthread.h>\n");
    if use_minimal_jni {
        // Standard JNI ABI definitions matching Android NDK <jni.h> (for NDK-less zig cc CI verification)
        c.append("#define JNIEXPORT __attribute__((visibility(\"default\")))\n#define JNICALL\n");
        c.append("#define JNI_VERSION_1_6 0x00010006\n");
        c.append("typedef int32_t jint; typedef int8_t jbyte; typedef void *jobject; typedef void *jclass;\n");
        c.append("typedef void *jstring; typedef void *jbyteArray; typedef void *jmethodID; typedef void JavaVM;\n");
        c.append("struct JNINativeInterface_ { void *r[169]; const char *(*GetStringUTFChars)(void*,jstring,uint8_t*);\n");
        c.append("  void (*ReleaseStringUTFChars)(void*,jstring,const char*); void *r2[5];\n");
        c.append("  jbyteArray (*NewByteArray)(void*,jint); void *r3[31];\n");
        c.append("  void (*SetByteArrayRegion)(void*,jbyteArray,jint,jint,const jbyte*); };\n");
        c.append("typedef const struct JNINativeInterface_ *JNIEnv;\n");
    } else {
        c.append("#include <jni.h>\n");
    }
    c.append("#include \""); c.append(hdr_name); c.append("\"\n\n");
    c.append(if has_tick { "#define KMOB_HAS_TICK 1\n" } else { "#define KMOB_HAS_TICK 0\n" });
    c.append(if has_ime { "#define KMOB_HAS_IME 1\n" } else { "#define KMOB_HAS_IME 0\n" });
    c.append(if has_kb { "#define KMOB_HAS_KB_H 1\n" } else { "#define KMOB_HAS_KB_H 0\n" });
    c.append(if has_life { "#define KMOB_HAS_LIFE 1\n" } else { "#define KMOB_HAS_LIFE 0\n" });
    c.append(if has_back { "#define KMOB_HAS_BACK 1\n" } else { "#define KMOB_HAS_BACK 0\n" });
    c.append(if has_sbox { "#define KMOB_HAS_SBOX 1\n" } else { "#define KMOB_HAS_SBOX 0\n" });
    c.append(if find(hdr_text, "kmobile_media_limit(") >= 0 { "#define KMOB_HAS_MEDIA_LIMIT 1\n" } else { "#define KMOB_HAS_MEDIA_LIMIT 0\n" });
    c.append(if has_media_cb { "#define KMOB_HAS_MEDIA_CB 1\n" } else { "#define KMOB_HAS_MEDIA_CB 0\n" });
    c.append(if has_perm_cb { "#define KMOB_HAS_PERM_CB 1\n" } else { "#define KMOB_HAS_PERM_CB 0\n" });
    c.append(if has_frame_ptr { "#define KMOB_HAS_FRAME_PTR 1\n" } else { "#define KMOB_HAS_FRAME_PTR 0\n" });
    c.append("\n");

    c.append("static pthread_mutex_t g_k_lock;\n");
    c.append("static pthread_once_t g_k_lock_once = PTHREAD_ONCE_INIT;\n");
    c.append("static void km_init_lock_once(void) { pthread_mutexattr_t a; pthread_mutexattr_init(&a); pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE); pthread_mutex_init(&g_k_lock, &a); pthread_mutexattr_destroy(&a); }\n");
    c.append("static inline void km_lock(void) { pthread_once(&g_k_lock_once, km_init_lock_once); pthread_mutex_lock(&g_k_lock); }\n");
    c.append("static inline void km_unlock(void) { pthread_mutex_unlock(&g_k_lock); }\n");
    c.append("static pthread_once_t g_k_once = PTHREAD_ONCE_INIT;\n");
    c.append("static char g_sandbox_dir[512] = \"\";\nstatic int32_t g_sandbox_len = 0;\n");
    c.append("static void do_k_init(void) { char *av[2] = {\"kact_mobile\", NULL}; k_init(1, av); }\n");
    c.append("static void ensure_k_init(void) { pthread_once(&g_k_once, do_k_init); }\n\n");

    if !use_minimal_jni {
        c.append("static JavaVM *g_jvm = NULL;\n");
        c.append("static jclass g_bridge_cls = NULL;\n");
        c.append("static jmethodID g_mid_redraw = NULL;\n");
        c.append("static jmethodID g_mid_upload_img = NULL;\n");
        c.append("static jmethodID g_mid_evict_img = NULL;\n");
        c.append("static jmethodID g_mid_haptic = NULL;\n");
        c.append("static jmethodID g_mid_clipboard_set = NULL;\n");
        c.append("static jmethodID g_mid_clipboard_get = NULL;\n");
        c.append("static jmethodID g_mid_pick_media = NULL;\n");
        c.append("static jmethodID g_mid_assets = NULL;\n");
        c.append("static jmethodID g_mid_audio_rec_start = NULL;\n");
        c.append("static jmethodID g_mid_audio_rec_stop = NULL;\n");
        c.append("static jmethodID g_mid_audio_active = NULL;\n");
        c.append("static jmethodID g_mid_audio_play = NULL;\n");
        c.append("static jmethodID g_mid_audio_stop = NULL;\n");
        c.append("static jmethodID g_mid_notify = NULL;\n");
        c.append("static jmethodID g_mid_req_perm = NULL;\n");
        c.append("static jmethodID g_mid_open_url = NULL;\n");
        c.append("static jmethodID g_mid_upload_img_enc = NULL;\n");
        c.append("static jmethodID g_mid_measure_text = NULL;\n");
        c.append("static jmethodID g_mid_http_req = NULL;\n");
        c.append("static jmethodID g_mid_audio_level = NULL;\n");
        c.append("static jmethodID g_mid_save_image = NULL;\n");
        c.append("static jmethodID g_mid_photo = NULL;\n");
        c.append("static jmethodID g_mid_share_file = NULL;\n");
        c.append("static jmethodID g_mid_document = NULL;\n");
        c.append("static jmethodID g_mid_set_badge = NULL;\n");
        c.append("static jmethodID g_mid_download_file = NULL;\n");
        c.append("static jmethodID g_mid_download_prog = NULL;\n");
        c.append("static jmethodID g_mid_install_apk = NULL;\n");
        c.append("static jmethodID g_mid_primary_abi = NULL;\n\n");
        c.append("static JNIEnv *km_get_env(int *attached_out) {\n");
        c.append("    *attached_out = 0; if (!g_jvm) return NULL;\n");
        c.append("    JNIEnv *env = NULL;\n");
        c.append("    if ((*g_jvm)->GetEnv(g_jvm, (void **)&env, JNI_VERSION_1_6) == JNI_OK) return env;\n");
        c.append("    if ((*g_jvm)->AttachCurrentThread(g_jvm, &env, NULL) == JNI_OK) { *attached_out = 1; return env; }\n");
        c.append("    return NULL;\n}\n");
        c.append("static void km_rel_env(int attached) { if (attached && g_jvm) (*g_jvm)->DetachCurrentThread(g_jvm); }\n");
        c.append("static inline int km_jni_clear_exc(JNIEnv *env) { if (env && (*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return 1; } return 0; }\n\n");
        c.append("static jmethodID km_static_mid(JNIEnv *env, jclass cls, const char *name, const char *sig) {\n");
        c.append("    jmethodID mid = (*env)->GetStaticMethodID(env, cls, name, sig);\n");
        c.append("    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); return NULL; }\n    return mid;\n}\n");
        c.append("JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {\n");
        c.append("    (void)reserved; g_jvm = vm; ensure_k_init();\n");
        c.append("    JNIEnv *env = NULL;\n");
        c.append("    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK && env) {\n");
        c.append("        jclass lc = (*env)->FindClass(env, \""); c.append(pkg_dir); c.append("/KMobileNativeBridge\");\n");
        c.append("        if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionClear(env); lc = NULL; }\n");
        c.append("        if (lc) {\n");
        c.append("            g_bridge_cls = (jclass)(*env)->NewGlobalRef(env, lc);\n");
        c.append("            g_mid_redraw = km_static_mid(env, g_bridge_cls, \"postRedrawFromNative\", \"()V\");\n");
        c.append("            g_mid_upload_img = km_static_mid(env, g_bridge_cls, \"uploadImageFromNative\", \"(III[B)V\");\n");
        c.append("            g_mid_evict_img = km_static_mid(env, g_bridge_cls, \"evictImageFromNative\", \"(I)V\");\n");
        c.append("            g_mid_haptic = km_static_mid(env, g_bridge_cls, \"hapticFromNative\", \"(I)V\");\n");
        c.append("            g_mid_clipboard_set = km_static_mid(env, g_bridge_cls, \"setClipboardFromNative\", \"([B)V\");\n");
        c.append("            g_mid_clipboard_get = km_static_mid(env, g_bridge_cls, \"getClipboardFromNative\", \"()[B\");\n");
        c.append("            g_mid_pick_media = km_static_mid(env, g_bridge_cls, \"pickMediaFromNative\", \"(II)V\");\n");
        c.append("            g_mid_assets = km_static_mid(env, g_bridge_cls, \"assetManagerFromNative\", \"()Landroid/content/res/AssetManager;\");\n");
        c.append("            g_mid_audio_rec_start = km_static_mid(env, g_bridge_cls, \"audioRecordStartFromNative\", \"([BI)I\");\n");
        c.append("            g_mid_audio_rec_stop = km_static_mid(env, g_bridge_cls, \"audioRecordStopFromNative\", \"()I\");\n");
        c.append("            g_mid_audio_active = km_static_mid(env, g_bridge_cls, \"audioActiveFromNative\", \"()I\");\n");
        c.append("            g_mid_audio_play = km_static_mid(env, g_bridge_cls, \"audioPlayFromNative\", \"([B)I\");\n");
        c.append("            g_mid_audio_stop = km_static_mid(env, g_bridge_cls, \"audioStopFromNative\", \"()V\");\n");
        c.append("            g_mid_notify = km_static_mid(env, g_bridge_cls, \"notifyFromNative\", \"(I[B[B)V\");\n");
        c.append("            g_mid_req_perm = km_static_mid(env, g_bridge_cls, \"requestPermissionFromNative\", \"(I)V\");\n");
        c.append("            g_mid_open_url = km_static_mid(env, g_bridge_cls, \"openUrlFromNative\", \"([B)I\");\n");
        c.append("            g_mid_upload_img_enc = km_static_mid(env, g_bridge_cls, \"uploadImageEncodedFromNative\", \"(I[BI)I\");\n");
        c.append("            g_mid_measure_text = km_static_mid(env, g_bridge_cls, \"measureTextFromNative\", \"([BIII)I\");\n");
        c.append("            g_mid_http_req = km_static_mid(env, g_bridge_cls, \"httpRequestFromNative\", \"([B[B[B[B[BI)[B\");\n");
        c.append("            g_mid_audio_level = km_static_mid(env, g_bridge_cls, \"audioLevelFromNative\", \"()I\");\n");
        c.append("            g_mid_save_image = km_static_mid(env, g_bridge_cls, \"saveImageFromNative\", \"([B)I\");\n");
        c.append("            g_mid_photo = km_static_mid(env, g_bridge_cls, \"photoFromNative\", \"([BI)I\");\n");
        c.append("            g_mid_share_file = km_static_mid(env, g_bridge_cls, \"shareFileFromNative\", \"([B[B)I\");\n");
        c.append("            g_mid_document = km_static_mid(env, g_bridge_cls, \"documentFromNative\", \"([B[BI)I\");\n");
        c.append("            g_mid_set_badge = km_static_mid(env, g_bridge_cls, \"setBadgeFromNative\", \"(I)V\");\n");
        c.append("            g_mid_download_file = km_static_mid(env, g_bridge_cls, \"downloadFileFromNative\", \"([B[B[BI)I\");\n");
        c.append("            g_mid_download_prog = km_static_mid(env, g_bridge_cls, \"downloadProgressFromNative\", \"()[J\");\n");
        c.append("            g_mid_install_apk = km_static_mid(env, g_bridge_cls, \"installApkFromNative\", \"([B)I\");\n");
        c.append("            g_mid_primary_abi = km_static_mid(env, g_bridge_cls, \"primaryAbiFromNative\", \"()[B\");\n");
        c.append("            (*env)->DeleteLocalRef(env, lc);\n        }\n    }\n");
        c.append("    return JNI_VERSION_1_6;\n}\n\n");

        // Host callbacks callable from Pure-K code (thread-safe + CheckJNI ExceptionCheck guarded!)
        c.append("#define KM_EXPORT __attribute__((visibility(\"default\"), used))\n");
        host_media::append_host(c, true);
        c.append("void kmobile_host_request_redraw(void) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_redraw) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_redraw); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("int32_t kmobile_host_upload_image_rgba(int32_t image_id, int32_t w, int32_t h, const uint8_t *rgba, int32_t byte_len) {\n");
        c.append("    if (image_id < 1 || w < 1 || w > 4096 || h < 1 || h > 4096 || !rgba || byte_len != w * h * 4) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); int ok = 0;\n");
        c.append("    if (!env || !g_bridge_cls || !g_mid_upload_img) { km_rel_env(att); return 0; }\n");
        c.append("    jbyteArray arr = (*env)->NewByteArray(env, byte_len);\n");
        c.append("    if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, byte_len, (const jbyte *)rgba); (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_upload_img, (jint)image_id, (jint)w, (jint)h, arr); ok = !km_jni_clear_exc(env); }\n");
        c.append("    if (arr) (*env)->DeleteLocalRef(env, arr);\n");
        c.append("    km_rel_env(att); return ok;\n}\n");
        c.append("void kmobile_host_evict_image(int32_t image_id) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_evict_img) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_evict_img, (jint)image_id); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("void kmobile_host_haptic(int32_t style) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_haptic) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_haptic, (jint)style); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("void kmobile_host_set_clipboard(const uint8_t *utf8, int32_t len) {\n");
        c.append("    if (!utf8 || len < 0 || len > 16384) return;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_clipboard_set) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *)utf8); (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_clipboard_set, arr); km_jni_clear_exc(env); }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("int32_t kmobile_host_get_clipboard(uint8_t *buf, int32_t cap) {\n");
        c.append("    if (!buf || cap <= 0) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); int32_t rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_clipboard_get) {\n");
        c.append("        jbyteArray res = (jbyteArray)(*env)->CallStaticObjectMethod(env, g_bridge_cls, g_mid_clipboard_get);\n");
        c.append("        if (!km_jni_clear_exc(env) && res) {\n");
        c.append("            jsize rlen = (*env)->GetArrayLength(env, res);\n");
        c.append("            int32_t n = (int32_t)rlen; if (n > cap) n = cap;\n");
        c.append("            if (n > 0) { (*env)->GetByteArrayRegion(env, res, 0, n, (jbyte *)buf); rc = !km_jni_clear_exc(env) ? n : 0; }\n");
        c.append("        }\n        if (res) (*env)->DeleteLocalRef(env, res);\n    }\n");
        c.append("    km_rel_env(att); return rc;\n}\n");
        c.append("void kmobile_host_pick_media(int32_t req_id, int32_t kind) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_pick_media) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_pick_media, (jint)req_id, (jint)kind); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("int32_t kmobile_host_audio_record_start(const uint8_t *path, int32_t path_len, int32_t max_sec) {\n");
        c.append("    if (!path || path_len <= 0 || path_len > 512) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_audio_rec_start) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, path_len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, path_len, (const jbyte *)path); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_audio_rec_start, arr, (jint)max_sec); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_audio_record_stop(void) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_audio_rec_stop) { rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_audio_rec_stop); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_audio_active(void) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_audio_active) { rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_audio_active); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_audio_play(const uint8_t *path, int32_t path_len) {\n");
        c.append("    if (!path || path_len <= 0 || path_len > 512) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_audio_play) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, path_len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, path_len, (const jbyte *)path); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_audio_play, arr); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("void kmobile_host_audio_stop(void) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_audio_stop) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_audio_stop); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("void kmobile_host_notify(int32_t id, const uint8_t *title, int32_t title_len, const uint8_t *body, int32_t body_len) {\n");
        c.append("    if (!title || title_len < 0 || title_len > 256 || !body || body_len < 0 || body_len > 1024) return;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_notify) {\n");
        c.append("        jbyteArray ta = (*env)->NewByteArray(env, title_len); jbyteArray ba = (*env)->NewByteArray(env, body_len);\n");
        c.append("        if (ta && ba && !km_jni_clear_exc(env)) { if (title_len > 0) (*env)->SetByteArrayRegion(env, ta, 0, title_len, (const jbyte *)title); if (body_len > 0) (*env)->SetByteArrayRegion(env, ba, 0, body_len, (const jbyte *)body); (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_notify, (jint)id, ta, ba); km_jni_clear_exc(env); }\n");
        c.append("        if (ta) (*env)->DeleteLocalRef(env, ta); if (ba) (*env)->DeleteLocalRef(env, ba);\n    }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("void kmobile_host_request_permission(int32_t perm_id) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_req_perm) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_req_perm, (jint)perm_id); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("int32_t kmobile_host_open_url(const uint8_t *utf8, int32_t len) {\n");
        c.append("    if (!utf8 || len <= 0 || len > 2048) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_open_url) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *)utf8); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_open_url, arr); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_upload_image_encoded(int32_t image_id, const uint8_t *bytes, int32_t len, int32_t max_dim) {\n");
        c.append("    if (image_id < 1 || !bytes || len <= 0 || len > 52428800) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_upload_img_enc) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *)bytes); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_upload_img_enc, (jint)image_id, arr, (jint)max_dim); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_measure_text(const uint8_t *utf8, int32_t len, int32_t size_x10, int32_t weight, int32_t max_w, int32_t *out_w, int32_t *out_h) {\n");
        c.append("    if (out_w) *out_w = 0; if (out_h) *out_h = 0;\n");
        c.append("    if (!utf8 || len <= 0 || len > 16384) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint packed = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_measure_text) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *)utf8); packed = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_measure_text, arr, (jint)size_x10, (jint)weight, (jint)max_w); if (km_jni_clear_exc(env)) packed = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att);\n");
        c.append("    if (packed <= 0) return 0;\n");
        c.append("    if (out_w) *out_w = (packed >> 16) & 0xFFFF;\n");
        c.append("    if (out_h) *out_h = packed & 0xFFFF;\n");
        c.append("    return 1;\n}\n");
        c.append("int32_t kmobile_host_http_request(const uint8_t *method, int32_t mlen, const uint8_t *url, int32_t ulen, const uint8_t *ctype, int32_t clen, const uint8_t *body, int32_t blen, const uint8_t *auth, int32_t alen, uint8_t *out_buf, int32_t out_cap, int32_t *out_status) {\n");
        c.append("    if (out_status) *out_status = 0;\n");
        c.append("    if (!method || mlen <= 0 || !url || ulen <= 0 || blen < 0 || blen > 52428800 || (blen > 0 && !body) || !out_buf || out_cap <= 0) return -1;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); int32_t rc = -1;\n");
        c.append("    if (env && g_bridge_cls && g_mid_http_req) {\n");
        c.append("        jbyteArray ma = (*env)->NewByteArray(env, mlen); jbyteArray ua = (*env)->NewByteArray(env, ulen);\n");
        c.append("        jbyteArray ca = (*env)->NewByteArray(env, clen > 0 ? clen : 0); jbyteArray ba = (*env)->NewByteArray(env, blen > 0 ? blen : 0); jbyteArray aa = (*env)->NewByteArray(env, alen > 0 ? alen : 0);\n");
        c.append("        if (ma && ua && ca && ba && aa && !km_jni_clear_exc(env)) {\n");
        c.append("            (*env)->SetByteArrayRegion(env, ma, 0, mlen, (const jbyte *)method); (*env)->SetByteArrayRegion(env, ua, 0, ulen, (const jbyte *)url);\n");
        c.append("            if (ctype && clen > 0) (*env)->SetByteArrayRegion(env, ca, 0, clen, (const jbyte *)ctype);\n");
        c.append("            if (body && blen > 0) (*env)->SetByteArrayRegion(env, ba, 0, blen, (const jbyte *)body);\n");
        c.append("            if (auth && alen > 0) (*env)->SetByteArrayRegion(env, aa, 0, alen, (const jbyte *)auth);\n");
        c.append("            jbyteArray res = (jbyteArray)(*env)->CallStaticObjectMethod(env, g_bridge_cls, g_mid_http_req, ma, ua, ca, ba, aa, (jint)out_cap);\n");
        c.append("            if (!km_jni_clear_exc(env) && res) {\n                jsize rlen = (*env)->GetArrayLength(env, res);\n");
        c.append("                if (rlen >= 4) {\n                    jbyte hdr[4]; (*env)->GetByteArrayRegion(env, res, 0, 4, hdr);\n");
        c.append("                    int32_t st = ((uint8_t)hdr[0]) | (((uint8_t)hdr[1]) << 8) | (((uint8_t)hdr[2]) << 16) | (((uint8_t)hdr[3]) << 24);\n");
        c.append("                    if (out_status) *out_status = st;\n");
        c.append("                    int32_t n = (int32_t)(rlen - 4); if (n > out_cap) n = out_cap;\n");
        c.append("                    if (n > 0) (*env)->GetByteArrayRegion(env, res, 4, n, (jbyte *)out_buf);\n");
        c.append("                    rc = !km_jni_clear_exc(env) ? n : -1;\n                }\n            }\n            if (res) (*env)->DeleteLocalRef(env, res);\n        }\n");
        c.append("        if (ma) (*env)->DeleteLocalRef(env, ma); if (ua) (*env)->DeleteLocalRef(env, ua); if (ca) (*env)->DeleteLocalRef(env, ca); if (ba) (*env)->DeleteLocalRef(env, ba); if (aa) (*env)->DeleteLocalRef(env, aa);\n    }\n");
        c.append("    km_rel_env(att); return rc;\n}\n");
        c.append("int32_t kmobile_host_audio_level(void) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_audio_level) { rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_audio_level); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_save_image(const uint8_t *bytes, int32_t len) {\n");
        c.append("    if (!bytes || len <= 0 || len > 52428800) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_save_image) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *)bytes); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_save_image, arr); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_photo(const uint8_t *bytes, int32_t len, int32_t op) {\n");
        c.append("    if (!bytes || len <= 0 || len > 52428800) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_photo) {\n");
        c.append("        jbyteArray arr = (*env)->NewByteArray(env, len);\n");
        c.append("        if (arr && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, arr, 0, len, (const jbyte *)bytes); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_photo, arr, op); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_share_file(const uint8_t *path, int32_t plen, const uint8_t *mime, int32_t mlen) {\n");
        c.append("    if (!path || plen <= 0 || plen > 512) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_share_file) {\n");
        c.append("        jbyteArray pa = (*env)->NewByteArray(env, plen); jbyteArray ma = (*env)->NewByteArray(env, mlen > 0 ? mlen : 0);\n");
        c.append("        if (pa && ma && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, pa, 0, plen, (const jbyte *)path); if (mime && mlen > 0) (*env)->SetByteArrayRegion(env, ma, 0, mlen, (const jbyte *)mime); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_share_file, pa, ma); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (pa) (*env)->DeleteLocalRef(env, pa); if (ma) (*env)->DeleteLocalRef(env, ma);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_document(const uint8_t *path, int32_t plen, const uint8_t *name, int32_t mlen, int32_t action) {\n");
        c.append("    if (!name || mlen <= 0 || mlen > 255 || !path || plen <= 0 || plen > 512) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_document) {\n");
        c.append("        jbyteArray pa = (*env)->NewByteArray(env, plen); jbyteArray ma = (*env)->NewByteArray(env, mlen > 0 ? mlen : 0);\n");
        c.append("        if (pa && ma && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, pa, 0, plen, (const jbyte *)path); if (name && mlen > 0) (*env)->SetByteArrayRegion(env, ma, 0, mlen, (const jbyte *)name); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_document, pa, ma, (jint)action); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (pa) (*env)->DeleteLocalRef(env, pa); if (ma) (*env)->DeleteLocalRef(env, ma);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("void kmobile_host_set_badge(int32_t count) {\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_set_badge) { (*env)->CallStaticVoidMethod(env, g_bridge_cls, g_mid_set_badge, (jint)count); km_jni_clear_exc(env); }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("int32_t kmobile_host_download_file(const uint8_t *url, int32_t ulen, const uint8_t *dest, int32_t dlen, const uint8_t *auth, int32_t alen, int32_t max_bytes) {\n");
        c.append("    if (!url || ulen <= 0 || !dest || dlen <= 0) return -1;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = -1;\n");
        c.append("    if (env && g_bridge_cls && g_mid_download_file) {\n");
        c.append("        jbyteArray ua = (*env)->NewByteArray(env, ulen); jbyteArray da = (*env)->NewByteArray(env, dlen); jbyteArray aa = (*env)->NewByteArray(env, alen > 0 ? alen : 0);\n");
        c.append("        if (ua && da && aa && !km_jni_clear_exc(env)) {\n");
        c.append("            (*env)->SetByteArrayRegion(env, ua, 0, ulen, (const jbyte *)url); (*env)->SetByteArrayRegion(env, da, 0, dlen, (const jbyte *)dest);\n");
        c.append("            if (auth && alen > 0) (*env)->SetByteArrayRegion(env, aa, 0, alen, (const jbyte *)auth);\n");
        c.append("            rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_download_file, ua, da, aa, (jint)max_bytes);\n");
        c.append("            if (km_jni_clear_exc(env)) rc = -1;\n        }\n");
        c.append("        if (ua) (*env)->DeleteLocalRef(env, ua); if (da) (*env)->DeleteLocalRef(env, da); if (aa) (*env)->DeleteLocalRef(env, aa);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("void kmobile_host_download_progress(int64_t *out_dl, int64_t *out_tot) {\n");
        c.append("    if (out_dl) *out_dl = 0; if (out_tot) *out_tot = 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att);\n");
        c.append("    if (env && g_bridge_cls && g_mid_download_prog) {\n");
        c.append("        jlongArray arr = (jlongArray)(*env)->CallStaticObjectMethod(env, g_bridge_cls, g_mid_download_prog);\n");
        c.append("        if (!km_jni_clear_exc(env) && arr && (*env)->GetArrayLength(env, arr) >= 2) {\n");
        c.append("            jlong v[2]; (*env)->GetLongArrayRegion(env, arr, 0, 2, v);\n");
        c.append("            if (!km_jni_clear_exc(env)) { if (out_dl) *out_dl = (int64_t)v[0]; if (out_tot) *out_tot = (int64_t)v[1]; }\n        }\n");
        c.append("        if (arr) (*env)->DeleteLocalRef(env, arr);\n    }\n");
        c.append("    km_rel_env(att);\n}\n");
        c.append("int32_t kmobile_host_install_apk(const uint8_t *path, int32_t plen) {\n");
        c.append("    if (!path || plen <= 0 || plen > 512) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); jint rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_install_apk) {\n");
        c.append("        jbyteArray pa = (*env)->NewByteArray(env, plen);\n");
        c.append("        if (pa && !km_jni_clear_exc(env)) { (*env)->SetByteArrayRegion(env, pa, 0, plen, (const jbyte *)path); rc = (*env)->CallStaticIntMethod(env, g_bridge_cls, g_mid_install_apk, pa); if (km_jni_clear_exc(env)) rc = 0; }\n");
        c.append("        if (pa) (*env)->DeleteLocalRef(env, pa);\n    }\n");
        c.append("    km_rel_env(att); return (int32_t)rc;\n}\n");
        c.append("int32_t kmobile_host_primary_abi(uint8_t *buf, int32_t cap) {\n");
        c.append("    if (!buf || cap <= 0) return 0;\n");
        c.append("    int att = 0; JNIEnv *env = km_get_env(&att); int32_t rc = 0;\n");
        c.append("    if (env && g_bridge_cls && g_mid_primary_abi) {\n");
        c.append("        jbyteArray res = (jbyteArray)(*env)->CallStaticObjectMethod(env, g_bridge_cls, g_mid_primary_abi);\n");
        c.append("        if (!km_jni_clear_exc(env) && res) {\n");
        c.append("            jsize rlen = (*env)->GetArrayLength(env, res); int32_t n = (int32_t)rlen; if (n > cap) n = cap;\n");
        c.append("            if (n > 0) { (*env)->GetByteArrayRegion(env, res, 0, n, (jbyte *)buf); rc = !km_jni_clear_exc(env) ? n : 0; }\n        }\n");
        c.append("        if (res) (*env)->DeleteLocalRef(env, res);\n    }\n");
        c.append("    km_rel_env(att); return rc;\n}\n");
    } else {
        c.append("JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) { (void)vm; (void)reserved; ensure_k_init(); return JNI_VERSION_1_6; }\n");
        c.append("void kmobile_host_request_redraw(void) {}\n");
        c.append("int32_t kmobile_host_upload_image_rgba(int32_t id, int32_t w, int32_t h, const uint8_t *p, int32_t n) { (void)id;(void)w;(void)h;(void)p;(void)n; return 0; }\n");
        c.append("void kmobile_host_evict_image(int32_t id) { (void)id; }\n");
        c.append("void kmobile_host_haptic(int32_t s) { (void)s; }\n");
        c.append("void kmobile_host_set_clipboard(const uint8_t *p, int32_t n) { (void)p;(void)n; }\n");
        c.append("int32_t kmobile_host_get_clipboard(uint8_t *b, int32_t c) { (void)b;(void)c; return 0; }\n");
        c.append("void kmobile_host_pick_media(int32_t r, int32_t k) { (void)r;(void)k; }\n");
        c.append("int32_t kmobile_host_audio_decode_wav(const uint8_t *src, int32_t sn, const uint8_t *dst, int32_t dn) { (void)src; (void)sn; (void)dst; (void)dn; return 0; }\n");
        c.append("int32_t kmobile_host_read_asset(const uint8_t *name, int32_t n, uint8_t *dst, int32_t cap) { (void)name; (void)n; (void)dst; (void)cap; return 0; }\n");
        c.append("int32_t kmobile_host_audio_record_start(const uint8_t *p, int32_t n, int32_t ms) { (void)p;(void)n;(void)ms; return 0; }\n");
        c.append("int32_t kmobile_host_audio_record_stop(void) { return 0; }\n");
        c.append("int32_t kmobile_host_audio_play(const uint8_t *p, int32_t n) { (void)p;(void)n; return 0; }\n");
        c.append("void kmobile_host_audio_stop(void) {}\n");
        c.append("void kmobile_host_notify(int32_t id, const uint8_t *t, int32_t tl, const uint8_t *b, int32_t bl) { (void)id;(void)t;(void)tl;(void)b;(void)bl; }\n");
        c.append("void kmobile_host_request_permission(int32_t p) { (void)p; }\n");
        c.append("int32_t kmobile_host_open_url(const uint8_t *p, int32_t n) { (void)p;(void)n; return 0; }\n");
        c.append("int32_t kmobile_host_upload_image_encoded(int32_t id, const uint8_t *p, int32_t n, int32_t md) { (void)id;(void)p;(void)n;(void)md; return 0; }\n");
        c.append("int32_t kmobile_host_measure_text(const uint8_t *p, int32_t n, int32_t sx, int32_t wt, int32_t mw, int32_t *ow, int32_t *oh) { (void)p;(void)n;(void)sx;(void)wt;(void)mw; if (ow) *ow=0; if (oh) *oh=0; return 0; }\n");
        c.append("int32_t kmobile_host_http_request(const uint8_t *m, int32_t ml, const uint8_t *u, int32_t ul, const uint8_t *c, int32_t cl, const uint8_t *b, int32_t bl, const uint8_t *a, int32_t al, uint8_t *ob, int32_t oc, int32_t *os) { (void)m;(void)ml;(void)u;(void)ul;(void)c;(void)cl;(void)b;(void)bl;(void)a;(void)al;(void)ob;(void)oc; if (os) *os=0; return -1; }\n");
        c.append("int32_t kmobile_host_audio_level(void) { return 0; }\n");
        c.append("int32_t kmobile_host_save_image(const uint8_t *b, int32_t l) { (void)b;(void)l; return 0; }\n");
        c.append("int32_t kmobile_host_photo(const uint8_t *b, int32_t l, int32_t op) { (void)op;(void)b;(void)l; return 0; }\n");
        c.append("int32_t kmobile_host_share_file(const uint8_t *p, int32_t pl, const uint8_t *m, int32_t ml) { (void)p;(void)pl;(void)m;(void)ml; return 0; }\n");
        c.append("void kmobile_host_set_badge(int32_t c) { (void)c; }\n");
        c.append("int32_t kmobile_host_download_file(const uint8_t *u, int32_t ul, const uint8_t *d, int32_t dl, const uint8_t *a, int32_t al, int32_t mb) { (void)u;(void)ul;(void)d;(void)dl;(void)a;(void)al;(void)mb; return -1; }\n");
        c.append("void kmobile_host_download_progress(int64_t *od, int64_t *ot) { if (od) *od=0; if (ot) *ot=0; }\n");
        c.append("int32_t kmobile_host_install_apk(const uint8_t *p, int32_t pl) { (void)p;(void)pl; return 0; }\n");
        c.append("int32_t kmobile_host_primary_abi(uint8_t *b, int32_t c) { (void)b;(void)c; return 0; }\n");
    }
    c.append("int32_t kmobile_host_sandbox_dir(uint8_t *buf, int32_t cap) {\n");
    c.append("    if (!buf || cap <= 0 || g_sandbox_len <= 0) return 0;\n");
    c.append("    int32_t n = g_sandbox_len < cap ? g_sandbox_len : cap;\n    memcpy(buf, g_sandbox_dir, (size_t)n); return n;\n}\n\n");

    // Export package-isolated KMobileNativeBridge JNI symbols
    append_jni_exports_for_prefix(c, jni_prefix, "KMobileNativeBridge");
    // Export legacy compatibility KActNativeBridge JNI symbols
    append_jni_exports_for_prefix(c, "dev_kense_mobile", "KActNativeBridge");
    return write_file(out_c, c[..]);
}

fn generate_android_icons(project_dir: const u8[:], and_dir: const u8[:], icon_path: const u8[:]) -> bool {
    if icon_path.len == 0 { return false; }
    var src: u8[>..] = [];
    if starts_with(icon_path, "/") {
        src.append(icon_path);
    } else {
        src.append(project_dir);
        src.append("/");
        src.append(icon_path);
    }
    if !file_exists(src[..]) { return false; }
    if mobile_icon_gen::run_icon_gen("android", src[..], and_dir) &&
       file_exists(str(and_dir, "/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")[..]) &&
       file_exists(str(and_dir, "/app/src/main/res/mipmap-xxxhdpi/ic_launcher_round.png")[..]) {
        return true;
    }
    var args: u8[>..] = [];
    host_exec::push_arg(args, "-c");
    host_exec::push_arg(args, "set -e; for pair in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do d=\"${pair%%:*}\"; sz=\"${pair##*:}\"; out=\"$2/app/src/main/res/mipmap-$d/ic_launcher.png\"; round=\"$2/app/src/main/res/mipmap-$d/ic_launcher_round.png\"; mkdir -p \"$(dirname \"$out\")\"; if command -v sips >/dev/null 2>&1; then sips -z \"$sz\" \"$sz\" \"$1\" --out \"$out\" >/dev/null 2>&1 || cp \"$1\" \"$out\"; else cp \"$1\" \"$out\"; fi; cp \"$out\" \"$round\"; done");
    host_exec::push_arg(args, "--");
    host_exec::push_arg(args, src[..]);
    host_exec::push_arg(args, and_dir);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    return host_exec::run_bin("/bin/sh", args[..], "", sout, serr, 15000) == 0 &&
           file_exists(str(and_dir, "/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")[..]) &&
           file_exists(str(and_dir, "/app/src/main/res/mipmap-xxxhdpi/ic_launcher_round.png")[..]);
}

// Optional KMOB text input extension. The last semantic word carries the
// UTF-8 limit. Only clients acknowledging the snapshot can open a native editor.
fn append_inline_editor(act: u8[>..]&) {
    act.append("        private boolean receivePicture(android.view.inputmethod.InputContentInfo item,int flags) {\n");
    act.append("            if (Build.VERSION.SDK_INT < 25 || !inForeground || item==null ||\n");
    act.append("                    !(getContext() instanceof KMobileActivity) || !item.getDescription().hasMimeType(\"image/*\")) return false;\n");
    act.append("            Uri uri=item.getContentUri();\n");
    act.append("            if (!\"content\".equals(uri.getScheme()) || KMobileNativeBridge.nativeImeEvent(8,null)!=1) return false;\n");
    act.append("            KMobileActivity a=(KMobileActivity)getContext();\n");
    act.append("            if ((a.getPackageName()+\".kmfileprovider\").equals(uri.getAuthority()) &&\n");
    act.append("                (uri.getLastPathSegment()==null || !uri.getLastPathSegment().startsWith(\"kmob_share_\"))) return false;\n");
    act.append("            int limit=KMobileNativeBridge.nativeMediaLimit();\n");
    act.append("            if (limit<=0) return false;\n");
    act.append("            int rid=KMobileNativeBridge.nativeImeEvent(9,null);\n");
    act.append("            if (rid<=0) return false;\n");
    act.append("            boolean grant=(flags&InputConnection.INPUT_CONTENT_GRANT_READ_URI_PERMISSION)!=0;\n");
    act.append("            try {\n");
    act.append("                if (grant) item.requestPermission();\n");
    act.append("                new Thread(() -> {\n");
    act.append("                    try { a.importPickedFile(rid,uri,limit,false,true); }\n");
    act.append("                    finally { if (grant) item.releasePermission(); }\n");
    act.append("                },\"KMobile keyboard image\").start();\n");
    act.append("                return true;\n");
    act.append("            } catch (RuntimeException e) {\n");
    act.append("                a.deliverPickedFile(rid,null,-1,false);\n");
    act.append("                if (grant) item.releasePermission();\n");
    act.append("                return false;\n");
    act.append("            }\n");
    act.append("        }\n");
    act.append("        private InlineEditor inline;\n");
    act.append("        private boolean editorDown;\n");
    act.append("        private int editableNode() {\n");
    act.append("            if (frame==null || frame.length<32) return -1;\n");
    act.append("            int first=32+40*u16(frame,14), end=first+24*u16(frame,16);\n");
    act.append("            if (end>frame.length) return -1;\n");
    act.append("            for (int p=end-24;p>=first;p-=24)\n");
    act.append("                if (i32(frame,p)==3 && i32(frame,p+20)>0 && i32(frame,p+20)<=8192) return p;\n");
    act.append("            return -1;\n");
    act.append("        }\n");
    act.append("        private Rect fieldBounds(int p) {\n");
    act.append("            int xy=i32(frame,p+4),wh=i32(frame,p+8);\n");
    act.append("            int x=(short)xy,y=(short)(xy>>>16);\n");
    act.append("            return new Rect(Math.round(x*density),Math.round(y*density),\n");
    act.append("                Math.round((x+(wh&65535))*density),Math.round((y+(wh>>>16))*density));\n");
    act.append("        }\n");
    act.append("        private String fieldText(int p) {\n");
    act.append("            int base=32+40*u16(frame,14)+24*u16(frame,16);\n");
    act.append("            int pair=i32(frame,p+16),off=base+(pair&65535),len=pair>>>16;\n");
    act.append("            return off+len<=frame.length ? new String(frame,off,len,StandardCharsets.UTF_8) : null;\n");
    act.append("        }\n");
    act.append("        private static int bytes(String text) { return text.getBytes(StandardCharsets.UTF_8).length; }\n");
    act.append("        private final class InlineEditor extends android.widget.EditText implements android.text.TextWatcher {\n");
    act.append("            int token;\n");
    act.append("            String previous;\n");
    act.append("            boolean valid=true;\n");
    act.append("            Object activeConnection;\n");
    act.append("            InlineEditor(String initial,int id,int limit) {\n");
    act.append("                super(KMobileRenderView.this.getContext());\n");
    act.append("                token=id;\n");
    act.append("                setSaveEnabled(false);\n");
    act.append("                setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO);\n");
    act.append("                setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_FLAG_MULTI_LINE);\n");
    act.append("                setImeOptions(EditorInfo.IME_FLAG_NO_EXTRACT_UI|EditorInfo.IME_ACTION_SEND);\n");
    act.append("                setTextSize(android.util.TypedValue.COMPLEX_UNIT_PX,15*density);\n");
    act.append("                setTextColor(lastDarkBar==1 ? 0xfffafafa : 0xff111318);\n");
    act.append("                android.graphics.drawable.GradientDrawable bg=new android.graphics.drawable.GradientDrawable();\n");
    act.append("                bg.setColor(lastDarkBar==1 ? 0xff18191d : 0xffffffff);\n");
    act.append("                bg.setCornerRadius(8*density);\n");
    act.append("                setBackground(bg);\n");
    act.append("                setMinWidth(0); setMinHeight(0);\n");
    act.append("                setPadding(Math.round(10*density),Math.round(4*density),0,Math.round(4*density));\n");
    act.append("                setIncludeFontPadding(false);\n");
    act.append("                setGravity(android.view.Gravity.CENTER_VERTICAL|android.view.Gravity.START);\n");
    act.append("                setTextDirection(View.TEXT_DIRECTION_FIRST_STRONG);\n");
    act.append("                setHorizontallyScrolling(false);\n");
    act.append("                setVerticalScrollBarEnabled(true);\n");
    act.append("                setText(initial);\n");
    act.append("                setSelection(initial.length());\n");
    act.append("                previous=initial;\n");
    act.append("                setFilters(new android.text.InputFilter[]{(src,a,b,dst,l,r) -> {\n");
    act.append("                    if (b-a<=limit) {\n");
    act.append("                        String next=dst.subSequence(0,l).toString()+src.subSequence(a,b)+dst.subSequence(r,dst.length());\n");
    act.append("                        if (next.indexOf(0)<0 && bytes(next)<=limit && StandardCharsets.UTF_8.newEncoder().canEncode(next)) return null;\n");
    act.append("                    }\n");
    act.append("                    performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS);\n");
    act.append("                    return dst.subSequence(l,r);\n");
    act.append("                }});\n");
    act.append("                addTextChangedListener(this);\n");
    act.append("                setOnEditorActionListener((v,action,key) -> {\n");
    act.append("                    if (action!=EditorInfo.IME_ACTION_SEND || !current()) return false;\n");
    act.append("                    KMobileNativeBridge.nativeImeEvent(5,null);\n");
    act.append("                    refreshFrame();\n");
    act.append("                    return true;\n");
    act.append("                });\n");
    act.append("            }\n");
    act.append("            boolean current() { return inline==this && valid && inForeground; }\n");
    act.append("            String header(int left,int right) {\n");
    act.append("                return token+\":\"+bytes(previous.substring(0,left))+\":\"+bytes(previous.substring(0,right))+\":\"+bytes(previous)+\":\"+previous;\n");
    act.append("            }\n");
    act.append("            void rememberSelection() {\n");
    act.append("                int a=getSelectionStart(), b=getSelectionEnd();\n");
    act.append("                if (current() && a>=0 && b>=0 && a<=previous.length() && b<=previous.length())\n");
    act.append("                    KMobileNativeBridge.nativeImeEvent(12,header(a,b));\n");
    act.append("            }\n");
    act.append("            @Override public void beforeTextChanged(CharSequence text,int start,int count,int after) {}\n");
    act.append("            @Override public void afterTextChanged(android.text.Editable text) {}\n");
    act.append("            @Override public void onTextChanged(CharSequence text,int start,int before,int count) {\n");
    act.append("                if (previous==null || !current()) return;\n");
    act.append("                String next=text.toString();\n");
    act.append("                if (next.equals(previous)) return;\n");
    act.append("                // Some IMEs replace just the low surrogate of a supplementary character.\n");
    act.append("                int a=start, b=start+before, c=start+count;\n");
    act.append("                if (a>0 && a<previous.length() && Character.isLowSurrogate(previous.charAt(a))) a--;\n");
    act.append("                if (b<previous.length() && Character.isLowSurrogate(previous.charAt(b))) { b++; c++; }\n");
    act.append("                valid=KMobileNativeBridge.nativeImeEvent(11,header(a,b)+next.substring(a,c))==1;\n");
    act.append("                if (valid) previous=next;\n");
    act.append("                requestFrame();\n");
    act.append("            }\n");
    act.append("            @Override public InputConnection onCreateInputConnection(EditorInfo info) {\n");
    act.append("                InputConnection base=super.onCreateInputConnection(info);\n");
    act.append("                if (base==null) return null;\n");
    act.append("                if (KMobileNativeBridge.nativeImeEvent(8,null)==1)\n");
    act.append("                    info.contentMimeTypes=new String[]{\"image/png\",\"image/jpeg\",\"image/webp\",\"image/gif\"};\n");
    act.append("                final Object identity=activeConnection=new Object();\n");
    act.append("                return new android.view.inputmethod.InputConnectionWrapper(base,false) {\n");
    act.append("                    private boolean live() { return current() && activeConnection==identity; }\n");
    act.append("                    @Override public boolean commitText(CharSequence text,int pos) { return live() && super.commitText(text,pos); }\n");
    act.append("                    @Override public boolean setComposingText(CharSequence text,int pos) { return live() && super.setComposingText(text,pos); }\n");
    act.append("                    @Override public boolean setComposingRegion(int start,int end) { return live() && super.setComposingRegion(start,end); }\n");
    act.append("                    @Override public boolean setSelection(int start,int end) { return live() && super.setSelection(start,end); }\n");
    act.append("                    @Override public boolean finishComposingText() { return live() && super.finishComposingText(); }\n");
    act.append("                    @Override public boolean deleteSurroundingText(int before,int after) { return live() && super.deleteSurroundingText(before,after); }\n");
    act.append("                    @Override public boolean deleteSurroundingTextInCodePoints(int before,int after) { return live() && super.deleteSurroundingTextInCodePoints(before,after); }\n");
    act.append("                    @Override public boolean sendKeyEvent(android.view.KeyEvent event) { return live() && super.sendKeyEvent(event); }\n");
    act.append("                    @Override public boolean performEditorAction(int action) { return live() && super.performEditorAction(action); }\n");
    act.append("                    @Override public boolean performContextMenuAction(int action) { return live() && super.performContextMenuAction(action); }\n");
    act.append("                    @Override public boolean commitText(CharSequence text,int pos,android.view.inputmethod.TextAttribute attr) { return live() && super.commitText(text,pos,attr); }\n");
    act.append("                    @Override public boolean setComposingText(CharSequence text,int pos,android.view.inputmethod.TextAttribute attr) { return live() && super.setComposingText(text,pos,attr); }\n");
    act.append("                    @Override public boolean setComposingRegion(int start,int end,android.view.inputmethod.TextAttribute attr) { return live() && super.setComposingRegion(start,end,attr); }\n");
    act.append("                    @Override public boolean replaceText(int start,int end,CharSequence text,int pos,android.view.inputmethod.TextAttribute attr) { return live() && super.replaceText(start,end,text,pos,attr); }\n");
    act.append("                    @Override public boolean commitContent(android.view.inputmethod.InputContentInfo item,int flags,Bundle opts) {\n");
    act.append("                        return live() && receivePicture(item,flags);\n");
    act.append("                    }\n");
    act.append("                };\n");
    act.append("            }\n");
    act.append("            void move(Rect r) {\n");
    act.append("                android.widget.FrameLayout.LayoutParams lp=(android.widget.FrameLayout.LayoutParams)getLayoutParams();\n");
    act.append("                if (lp!=null && lp.width==r.width() && lp.height==r.height() && lp.leftMargin==r.left && lp.topMargin==r.top) return;\n");
    act.append("                lp=new android.widget.FrameLayout.LayoutParams(r.width(),r.height(),android.view.Gravity.TOP|android.view.Gravity.LEFT);\n");
    act.append("                lp.leftMargin=r.left; lp.topMargin=r.top;\n");
    act.append("                setLayoutParams(lp);\n");
    act.append("            }\n");
    act.append("        }\n");
    act.append("        private void openInline(float x,float y,boolean hold) {\n");
    act.append("            int p=editableNode();\n");
    act.append("            if (inline!=null || !wantsKeyboard || p<0 || !(getParent() instanceof android.widget.FrameLayout)) return;\n");
    act.append("            Rect r=fieldBounds(p);\n");
    act.append("            if (!r.contains((int)x,(int)y)) return;\n");
    act.append("            String initial=fieldText(p);\n");
    act.append("            if (initial==null) return;\n");
    act.append("            int id=KMobileNativeBridge.nativeImeEvent(10,initial);\n");
    act.append("            if (id<=0) return;\n");
    act.append("            inputSession=new Object(); activeEditor=null; composing=false;\n");
    act.append("            InlineEditor field=new InlineEditor(initial,id,i32(frame,p+20));\n");
    act.append("            inline=field;\n");
    act.append("            field.move(r);\n");
    act.append("            ((android.widget.FrameLayout)getParent()).addView(field);\n");
    act.append("            field.requestFocus();\n");
    act.append("            field.addOnLayoutChangeListener(new View.OnLayoutChangeListener() {\n");
    act.append("                @Override public void onLayoutChange(View v,int l,int t,int rr,int b,int ol,int ot,int orr,int ob) {\n");
    act.append("                field.removeOnLayoutChangeListener(this);\n");
    act.append("                if (!field.current()) return;\n");
    act.append("                int pos=field.getOffsetForPosition(x-r.left,y-r.top);\n");
    act.append("                if (pos>=0) field.setSelection(Math.min(pos,field.length()));\n");
    act.append("                if (hold) field.performLongClick(x-r.left,y-r.top);\n");
    act.append("                field.post(() -> { if (field.current() && field.hasFocus()) showKeyboard(); });\n");
    act.append("                }\n");
    act.append("            });\n");
    act.append("        }\n");
    act.append("        // A cleared draft stays in the same focused view. Switching focus back to\n");
    act.append("        // the renderer here can lose the first key while the IME reconnects.\n");
    act.append("        private boolean resetInline() {\n");
    act.append("            if (inline==null || !inline.current() || !inline.hasFocus()) return false;\n");
    act.append("            int p=editableNode();\n");
    act.append("            if (p<0 || !\"\".equals(fieldText(p))) return false;\n");
    act.append("            int id=KMobileNativeBridge.nativeImeEvent(10,\"\");\n");
    act.append("            if (id<=0) return false;\n");
    act.append("            inline.activeConnection=null;\n");
    act.append("            inline.token=id;\n");
    act.append("            inline.previous=\"\";\n");
    act.append("            inline.setText(\"\");\n");
    act.append("            inline.setSelection(0);\n");
    act.append("            inline.move(fieldBounds(p));\n");
    act.append("            return true;\n");
    act.append("        }\n");
    act.append("        private void syncInline(boolean keep) {\n");
    act.append("            if (inline==null) return;\n");
    act.append("            int p=keep ? editableNode() : -1;\n");
    act.append("            if (p>=0 && inline.valid && inline.previous.equals(fieldText(p))) {\n");
    act.append("                inline.move(fieldBounds(p));\n");
    act.append("                return;\n");
    act.append("            }\n");
    act.append("            cancelShow();\n            InlineEditor old=inline;\n");
    act.append("            inline=null;\n");
    act.append("            old.removeTextChangedListener(old);\n");
    act.append("            if (old.getParent()!=null) ((android.view.ViewGroup)old.getParent()).removeView(old);\n");
    act.append("            requestFocus();\n");
    act.append("        }\n");
}

fn write_android_project_files(project_dir: const u8[:], and_dir: const u8[:], app_name: const u8[:], app_id: const u8[:],
                               cfg: const AndroidBuildConfig&, pkg_dot: const u8[:], pkg_dir: const u8[:],
                               push_config: const u8[:] = "") -> bool {
    let push = push_config.len > 0;
    let java_dir = str(and_dir, "/app/src/main/java/", pkg_dir);
    let legacy_dir = str(and_dir, "/app/src/main/java/dev/kense/mobile");
    let xml_dir = str(and_dir, "/app/src/main/res/xml");
    let _ = host_exec::mkdir_all(java_dir[..]);
    let _ = host_exec::mkdir_all(legacy_dir[..]);
    let _ = host_exec::mkdir_all(xml_dir[..]);
    let has_icon = generate_android_icons(project_dir, and_dir, cfg.icon_path[..]);

    let scheme = if cfg.url_scheme.len > 0 { cfg.url_scheme[..] } else { app_name };
    let vname = if cfg.version_name.len > 0 { cfg.version_name[..] } else { "1.0.0" };
    let vcode = mobile_manifest_ctx::clamp_version_code(cfg.version_code);
    let min_sdk = mobile_toolchain_ctx::clamp_min_sdk(cfg.min_sdk);
    let target_sdk = mobile_manifest_ctx::clamp_target_sdk(min_sdk, cfg.target_sdk);

    // Network security config: cleartext allowed ONLY for debuggable testing when configured
    var net_xml: u8[>..] = [];
    net_xml.append("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<network-security-config>\n");
    if cfg.cleartext_debug && !cfg.release_mode {
        net_xml.append("  <base-config cleartextTrafficPermitted=\"true\" />\n");
        net_xml.append("  <debug-overrides><trust-anchors><certificates src=\"user\" /></trust-anchors></debug-overrides>\n");
    } else {
        net_xml.append("  <base-config cleartextTrafficPermitted=\"false\" />\n");
    }
    net_xml.append("</network-security-config>\n");

    var man: u8[>..] = [];
    man.append("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n");
    man.append("<manifest xmlns:android=\"http://schemas.android.com/apk/res/android\">\n");
    man.append("  <uses-permission android:name=\"android.permission.INTERNET\" />\n");
    man.append("  <uses-permission android:name=\"android.permission.VIBRATE\" />\n");
    man.append("  <uses-permission android:name=\"android.permission.REQUEST_INSTALL_PACKAGES\" />\n");
    if cfg.perm_camera.len > 0 {
        man.append("  <uses-permission android:name=\"android.permission.CAMERA\" />\n");
    }
    if cfg.perm_microphone.len > 0 {
        man.append("  <uses-permission android:name=\"android.permission.RECORD_AUDIO\" />\n");
    }
    if cfg.perm_notifications {
        man.append("  <uses-permission android:name=\"android.permission.POST_NOTIFICATIONS\" />\n");
    }
    man.append("  <application android:label=\""); man.append(app_name);
    if has_icon {
        man.append("\" android:icon=\"@mipmap/ic_launcher\" android:roundIcon=\"@mipmap/ic_launcher_round");
    }
    man.append("\" android:theme=\"@android:style/Theme.DeviceDefault.NoActionBar\" android:hardwareAccelerated=\"true\" android:networkSecurityConfig=\"@xml/network_security_config\">\n");
    if push { android_push::append_manifest(man,pkg_dot); }
    man.append("    <activity android:name=\""); man.append(pkg_dot); man.append(".KMobileActivity\" android:exported=\"true\" android:configChanges=\"orientation|screenSize|keyboardHidden|uiMode\" android:windowSoftInputMode=\"adjustResize\">\n");
    man.append("      <intent-filter>\n        <action android:name=\"android.intent.action.MAIN\" />\n        <category android:name=\"android.intent.category.LAUNCHER\" />\n      </intent-filter>\n");
    man.append("      <intent-filter>\n        <action android:name=\"android.intent.action.VIEW\" />\n        <category android:name=\"android.intent.category.DEFAULT\" />\n        <category android:name=\"android.intent.category.BROWSABLE\" />\n        <data android:scheme=\""); man.append(scheme); man.append("\" />\n      </intent-filter>\n");
    man.append("    </activity>\n");
    man.append("    <provider android:name=\""); man.append(pkg_dot); man.append(".KMobileFileProvider\" android:authorities=\""); man.append(pkg_dot); man.append(".kmfileprovider\" android:exported=\"false\" android:grantUriPermissions=\"true\" />\n");
    man.append("  </application>\n</manifest>\n");

    var fp: u8[>..] = [];
    fp.append("package "); fp.append(pkg_dot); fp.append(";\n\n");
    fp.append("import android.content.ContentProvider;\nimport android.content.ContentValues;\nimport android.database.Cursor;\nimport android.database.MatrixCursor;\n");
    fp.append("import android.net.Uri;\nimport android.os.ParcelFileDescriptor;\nimport android.provider.OpenableColumns;\nimport java.io.File;\nimport java.io.FileNotFoundException;\n\n");
    fp.append("public final class KMobileFileProvider extends ContentProvider {\n");
    fp.append("    private File resolveSafe(Uri uri) {\n");
    fp.append("        if (getContext() == null || uri == null) return null;\n");
    fp.append("        String seg = uri.getLastPathSegment();\n");
    fp.append("        if (seg == null || (!seg.startsWith(\"kmob_cam_\") && !seg.startsWith(\"kmob_share_\") && !seg.startsWith(\"kmob_upd_\")) || seg.contains(\"/\") || seg.contains(\"..\")) return null;\n");
    fp.append("        return new File(getContext().getCacheDir(), seg);\n    }\n");
    fp.append("    @Override public boolean onCreate() { return true; }\n");
    fp.append("    private String displayName(Uri u, File f) {\n");
    fp.append("        String name = u.getQueryParameter(\"display\");\n");
    fp.append("        if (f.getName().startsWith(\"kmob_share_\") && name != null && !name.isEmpty()\n");
    fp.append("                && new File(name).getName().equals(name)) return name;\n");
    fp.append("        return f.getName();\n");
    fp.append("    }\n");
    fp.append("    static String documentType(String name) {\n");
    fp.append("        int end = name.lastIndexOf('.');\n");
    fp.append("        String type = end < 0 ? null : android.webkit.MimeTypeMap.getSingleton()\n");
    fp.append("            .getMimeTypeFromExtension(name.substring(end+1).toLowerCase(java.util.Locale.ROOT));\n");
    fp.append("        return type != null ? type : \"application/octet-stream\";\n");
    fp.append("    }\n");
    fp.append("    @Override public String getType(Uri u) {\n");
    fp.append("        File f = resolveSafe(u);\n");
    fp.append("        if (f != null && f.getName().startsWith(\"kmob_share_\") && u.getQueryParameter(\"display\") != null)\n");
    fp.append("            return documentType(displayName(u,f));\n");
    fp.append("        String s = u != null && u.getLastPathSegment() != null ? u.getLastPathSegment().toLowerCase(java.util.Locale.ROOT) : \"\";\n");
    fp.append("        if (s.endsWith(\".apk\")) return \"application/vnd.android.package-archive\";\n");
    fp.append("        if (s.endsWith(\".png\")) return \"image/png\";\n");
    fp.append("        if (s.endsWith(\".jpg\") || s.endsWith(\".jpeg\")) return \"image/jpeg\";\n");
    fp.append("        if (s.endsWith(\".pdf\")) return \"application/pdf\";\n");
    fp.append("        if (s.endsWith(\".m4a\")) return \"audio/mp4\";\n");
    fp.append("        if (s.endsWith(\".txt\")) return \"text/plain\";\n");
    fp.append("        return \"application/octet-stream\";\n    }\n");
    fp.append("    @Override public Cursor query(Uri u, String[] proj, String s, String[] sa, String so) {\n");
    fp.append("        File f = resolveSafe(u); if (f == null || !f.exists()) return null;\n");
    fp.append("        String[] cols = (proj != null && proj.length > 0) ? proj : new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};\n");
    fp.append("        MatrixCursor c = new MatrixCursor(cols, 1);\n");
    fp.append("        Object[] row = new Object[cols.length];\n");
    fp.append("        for (int i = 0; i < cols.length; i++) {\n");
    fp.append("            if (OpenableColumns.DISPLAY_NAME.equals(cols[i])) row[i] = displayName(u,f);\n");
    fp.append("            else if (OpenableColumns.SIZE.equals(cols[i])) row[i] = f.length();\n        }\n");
    fp.append("        c.addRow(row); return c;\n    }\n");
    fp.append("    @Override public Uri insert(Uri u, ContentValues v) { return null; }\n");
    fp.append("    @Override public int delete(Uri u, String s, String[] sa) { return 0; }\n");
    fp.append("    @Override public int update(Uri u, ContentValues v, String s, String[] sa) { return 0; }\n");
    fp.append("    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {\n");
    fp.append("        File f = resolveSafe(uri); if (f == null) throw new FileNotFoundException(\"denied\");\n");
    fp.append("        if (f.getName().startsWith(\"kmob_share_\") && !\"r\".equals(mode)) throw new FileNotFoundException(\"read only\");\n");
    fp.append("        int m = (mode != null && mode.contains(\"w\")) ? (ParcelFileDescriptor.MODE_READ_WRITE | ParcelFileDescriptor.MODE_CREATE | ParcelFileDescriptor.MODE_TRUNCATE) : ParcelFileDescriptor.MODE_READ_ONLY;\n");
    fp.append("        return ParcelFileDescriptor.open(f, m);\n    }\n}\n");

    var bridge: u8[>..] = [];
    bridge.append("package "); bridge.append(pkg_dot); bridge.append(";\n\n");
    bridge.append("import android.content.ClipData;\nimport android.content.ClipboardManager;\nimport android.content.Context;\n");
    bridge.append("import android.graphics.Bitmap;\nimport android.graphics.BitmapFactory;\nimport android.graphics.Typeface;\n");
    bridge.append("import android.media.MediaPlayer;\nimport android.media.MediaRecorder;\n");
    bridge.append("import android.os.Build;\nimport android.os.Handler;\nimport android.os.Looper;\nimport android.os.VibrationEffect;\nimport android.os.Vibrator;\n");
    bridge.append("import android.text.Layout;\nimport android.text.StaticLayout;\nimport android.text.TextPaint;\n");
    bridge.append("import java.io.ByteArrayOutputStream;\nimport java.io.InputStream;\nimport java.io.OutputStream;\nimport java.net.HttpURLConnection;\nimport java.net.URL;\n");
    bridge.append("import java.nio.ByteBuffer;\nimport java.nio.charset.StandardCharsets;\nimport java.util.Iterator;\nimport java.util.LinkedHashMap;\nimport java.util.Map;\n");
    bridge.append("import java.util.concurrent.CountDownLatch;\nimport java.util.concurrent.ExecutorService;\nimport java.util.concurrent.Executors;\nimport java.util.concurrent.TimeUnit;\nimport java.util.concurrent.atomic.AtomicLong;\nimport java.util.concurrent.atomic.AtomicReference;\n\n");
    bridge.append("public final class KMobileNativeBridge {\n");
    bridge.append("    static { System.loadLibrary(\"kact_mobile\"); }\n");
    bridge.append("    private static final Handler MAIN_HANDLER = new Handler(Looper.getMainLooper());\n");
    bridge.append("    private static final ExecutorService HTTP_POOL = Executors.newCachedThreadPool();\n");
    bridge.append("    private static final AtomicLong DL_BYTES = new AtomicLong(0L);\n");
    bridge.append("    private static final AtomicLong DL_TOTAL = new AtomicLong(0L);\n");
    bridge.append("    private static boolean hasCrlf(String s) { for (int i = 0; i < s.length(); i++) { char c = s.charAt(i); if (c == '\\r' || c == '\\n' || c == 0) return true; } return false; }\n");
    bridge.append("    public interface HostSink {\n        void requestRedrawAsync();\n        Context hostContext();\n        void pickMedia(int reqId, int kind);\n        void postNotification(int id, String title, String body);\n        void requestPermission(int permId);\n        boolean openUrl(String url);\n        int installApk(String path);\n    }\n");
    bridge.append("    public static volatile HostSink sink;\n");
    bridge.append("    private static final Object AUDIO_LOCK = new Object();\n    private static MediaRecorder recorder;\n    private static MediaPlayer player;\n");
    bridge.append("    private static final long MAX_IMAGE_BYTES = 52428800L;\n    private static long imageBytesUsed = 0L;\n");
    bridge.append("    public static final Map<Integer, Bitmap> IMAGES = new LinkedHashMap<Integer, Bitmap>(32, 0.75f, true);\n");
    bridge.append("    private static void putImageBounded(int id, Bitmap bmp) {\n");
    bridge.append("        long sz = bmp.getByteCount(); if (sz > MAX_IMAGE_BYTES) return;\n");
    bridge.append("        synchronized (IMAGES) {\n");
    bridge.append("            Bitmap prev = IMAGES.remove(id);\n            if (prev != null) imageBytesUsed = Math.max(0L, imageBytesUsed - prev.getByteCount());\n");
    bridge.append("            Iterator<Map.Entry<Integer, Bitmap>> it = IMAGES.entrySet().iterator();\n");
    bridge.append("            while (it.hasNext() && (IMAGES.size() >= 128 || imageBytesUsed + sz > MAX_IMAGE_BYTES)) {\n");
    bridge.append("                Map.Entry<Integer, Bitmap> e = it.next();\n                imageBytesUsed = Math.max(0L, imageBytesUsed - e.getValue().getByteCount());\n                it.remove();\n            }\n");
    bridge.append("            IMAGES.put(id, bmp); imageBytesUsed += sz;\n        }\n    }\n");
    bridge.append("    public static android.content.res.AssetManager assetManagerFromNative() { HostSink s = sink; return s == null ? null : s.hostContext().getAssets(); }\n");
    bridge.append("    public static void postRedrawFromNative() { HostSink s = sink; if (s != null) s.requestRedrawAsync(); }\n");
    bridge.append("    public static void uploadImageFromNative(int id, int w, int h, byte[] rgba) {\n");
    bridge.append("        if (id < 1 || w < 1 || h < 1 || rgba == null || rgba.length != w * h * 4 || rgba.length > MAX_IMAGE_BYTES) return;\n");
    bridge.append("        Bitmap bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888);\n");
    bridge.append("        bmp.copyPixelsFromBuffer(ByteBuffer.wrap(rgba));\n");
    bridge.append("        putImageBounded(id, bmp);\n");
    bridge.append("        postRedrawFromNative();\n    }\n");
    bridge.append("    public static void evictImageFromNative(int id) {\n        synchronized (IMAGES) { Bitmap prev = IMAGES.remove(id); if (prev != null) imageBytesUsed = Math.max(0L, imageBytesUsed - prev.getByteCount()); }\n    }\n");
    bridge.append("    @SuppressWarnings(\"deprecation\")\n    public static void hapticFromNative(int style) {\n");
    bridge.append("        HostSink s = sink; if (s == null) return;\n");
    bridge.append("        MAIN_HANDLER.post(() -> {\n            try {\n");
    bridge.append("                Vibrator v = (Vibrator) s.hostContext().getSystemService(Context.VIBRATOR_SERVICE);\n");
    bridge.append("                if (v != null) {\n                    if (Build.VERSION.SDK_INT >= 26) v.vibrate(VibrationEffect.createOneShot(style >= 2 ? 25 : 12, VibrationEffect.DEFAULT_AMPLITUDE));\n                    else v.vibrate(style >= 2 ? 25 : 12);\n                }\n            } catch (Throwable ignored) {}\n        });\n    }\n");
    bridge.append("    public static void setClipboardFromNative(byte[] utf8) {\n");
    bridge.append("        HostSink s = sink; if (s == null || utf8 == null) return;\n");
    bridge.append("        String txt = new String(utf8, StandardCharsets.UTF_8);\n");
    bridge.append("        MAIN_HANDLER.post(() -> {\n            try {\n");
    bridge.append("                ClipboardManager cm = (ClipboardManager) s.hostContext().getSystemService(Context.CLIPBOARD_SERVICE);\n");
    bridge.append("                if (cm != null) cm.setPrimaryClip(ClipData.newPlainText(\"kmobile\", txt));\n");
    bridge.append("            } catch (Throwable ignored) {}\n        });\n    }\n");
    bridge.append("    public static byte[] getClipboardFromNative() {\n");
    bridge.append("        HostSink s = sink; if (s == null) return null;\n");
    bridge.append("        AtomicReference<byte[]> out = new AtomicReference<>(null);\n");
    bridge.append("        Runnable readTask = () -> {\n            try {\n");
    bridge.append("                ClipboardManager cm = (ClipboardManager) s.hostContext().getSystemService(Context.CLIPBOARD_SERVICE);\n");
    bridge.append("                if (cm != null && cm.hasPrimaryClip() && cm.getPrimaryClip() != null && cm.getPrimaryClip().getItemCount() > 0) {\n");
    bridge.append("                    CharSequence cs = cm.getPrimaryClip().getItemAt(0).coerceToText(s.hostContext());\n");
    bridge.append("                    if (cs != null) out.set(cs.toString().getBytes(StandardCharsets.UTF_8));\n                }\n");
    bridge.append("            } catch (Throwable ignored) {}\n        };\n");
    bridge.append("        if (Looper.myLooper() == Looper.getMainLooper()) { readTask.run(); }\n");
    bridge.append("        else {\n            CountDownLatch l = new CountDownLatch(1);\n            MAIN_HANDLER.post(() -> { try { readTask.run(); } finally { l.countDown(); } });\n            try { l.await(2, TimeUnit.SECONDS); } catch (Throwable ignored) {}\n        }\n");
    bridge.append("        return out.get();\n    }\n");
    bridge.append("    public static void pickMediaFromNative(int reqId, int kind) { HostSink s = sink; if (s != null) s.pickMedia(reqId, kind); }\n");
    bridge.append("    public static void notifyFromNative(int id, byte[] title, byte[] body) {\n");
    bridge.append("        HostSink s = sink; if (s == null) return;\n");
    bridge.append("        s.postNotification(id, title != null ? new String(title, StandardCharsets.UTF_8) : \"\", body != null ? new String(body, StandardCharsets.UTF_8) : \"\");\n    }\n");
    bridge.append("    public static void requestPermissionFromNative(int permId) { HostSink s = sink; if (s != null) s.requestPermission(permId); }\n");
    bridge.append("    public static int openUrlFromNative(byte[] utf8) {\n");
    bridge.append("        HostSink s = sink; if (s == null || utf8 == null || utf8.length == 0) return 0;\n");
    bridge.append("        return s.openUrl(new String(utf8, StandardCharsets.UTF_8)) ? 1 : 0;\n    }\n");
    bridge.append("    public static int uploadImageEncodedFromNative(int id, byte[] data, int maxDim) {\n");
    bridge.append("        if (id < 1 || data == null || data.length == 0) return 0;\n");
    bridge.append("        try {\n");
    bridge.append("            int cap = maxDim > 0 ? Math.min(4096, maxDim) : 1024;\n");
    bridge.append("            BitmapFactory.Options bo = new BitmapFactory.Options(); bo.inJustDecodeBounds = true;\n");
    bridge.append("            BitmapFactory.decodeByteArray(data, 0, data.length, bo);\n");
    bridge.append("            if (bo.outWidth <= 0 || bo.outHeight <= 0) return 0;\n");
    bridge.append("            int samp = 1; while ((bo.outWidth / samp) > cap || (bo.outHeight / samp) > cap) samp *= 2;\n");
    bridge.append("            BitmapFactory.Options dec = new BitmapFactory.Options(); dec.inSampleSize = samp; dec.inPreferredConfig = Bitmap.Config.ARGB_8888;\n");
    bridge.append("            Bitmap bmp = BitmapFactory.decodeByteArray(data, 0, data.length, dec);\n");
    bridge.append("            if (bmp == null) return 0;\n");
    bridge.append("            putImageBounded(id, bmp);\n");
    bridge.append("            postRedrawFromNative(); return 1;\n");
    bridge.append("        } catch (Throwable ignored) { return 0; }\n    }\n");
    bridge.append("    @SuppressWarnings(\"deprecation\")\n    public static int measureTextFromNative(byte[] utf8, int sizeX10, int weight, int maxW) {\n");
    bridge.append("        if (utf8 == null || utf8.length == 0) return 0;\n");
    bridge.append("        try {\n");
    bridge.append("            String s = new String(utf8, StandardCharsets.UTF_8);\n");
    bridge.append("            TextPaint tp = new TextPaint(android.graphics.Paint.ANTI_ALIAS_FLAG);\n");
    bridge.append("            tp.setTextSize(sizeX10 > 0 ? (sizeX10 / 10.0f) : 14.0f);\n");
    bridge.append("            if (Build.VERSION.SDK_INT >= 28) tp.setTypeface(Typeface.create(Typeface.DEFAULT, Math.max(100, Math.min(900, weight)), false));\n");
    bridge.append("            else tp.setTypeface(weight >= 600 ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);\n");
    bridge.append("            int mw = maxW > 4 ? maxW : 1000;\n");
    bridge.append("            StaticLayout sl = Build.VERSION.SDK_INT >= 23\n");
    bridge.append("                ? StaticLayout.Builder.obtain(s, 0, s.length(), tp, mw).setIncludePad(false).setLineSpacing(2.0f, 1.15f).build()\n");
    bridge.append("                : new StaticLayout(s, tp, mw, Layout.Alignment.ALIGN_NORMAL, 1.15f, 2.0f, false);\n");
    bridge.append("            float maxL = 0f; for (int i = 0; i < sl.getLineCount(); i++) maxL = Math.max(maxL, sl.getLineWidth(i));\n");
    bridge.append("            int rw = Math.max(1, Math.min(65535, (int)Math.ceil(maxL)));\n");
    bridge.append("            int rh = Math.max(1, Math.min(65535, sl.getHeight()));\n");
    bridge.append("            return (rw << 16) | rh;\n");
    bridge.append("        } catch (Throwable ignored) { return 0; }\n    }\n");
    bridge.append("    private static byte[] httpErrorBytes(Throwable t) {\n");
    bridge.append("        String cls = t.getClass().getSimpleName();\n");
    bridge.append("        String msg = t.getMessage();\n");
    bridge.append("        String full = (msg != null && !msg.isEmpty()) ? (cls + \": \" + msg) : cls;\n");
    bridge.append("        if (full.length() > 160) full = full.substring(0, 160);\n");
    bridge.append("        android.util.Log.w(\"KMobileHttp\", full);\n");
    bridge.append("        byte[] eb = full.getBytes(StandardCharsets.UTF_8);\n");
    bridge.append("        byte[] out = new byte[4 + eb.length];\n");
    bridge.append("        System.arraycopy(eb, 0, out, 4, eb.length);\n");
    bridge.append("        return out;\n");
    bridge.append("    }\n");
    bridge.append("    private static byte[] httpRequestWorker(byte[] method, byte[] url, byte[] ctype, byte[] body, byte[] auth, int maxBytes) {\n");
    bridge.append("        String m = new String(method, StandardCharsets.UTF_8);\n");
    bridge.append("        String initU = new String(url, StandardCharsets.UTF_8);\n");
    bridge.append("        if (hasCrlf(m) || hasCrlf(initU) || !(initU.startsWith(\"http://\") || initU.startsWith(\"https://\"))) return null;\n");
    bridge.append("        int maxAttempts = (\"GET\".equals(m) || \"HEAD\".equals(m)) ? 3 : 1;\n");
    bridge.append("        Throwable lastErr = null;\n");
    bridge.append("        for (int attempt = 0; attempt < maxAttempts; attempt++) {\n");
    bridge.append("            try {\n");
    bridge.append("                String curM = m;\n");
    bridge.append("                String curU = initU;\n");
    bridge.append("                String origHost = new URL(curU).getHost();\n");
    bridge.append("                boolean sendAuth = (auth != null && auth.length > 0);\n");
    bridge.append("                for (int hop = 0; hop < 6; hop++) {\n");
    bridge.append("                    HttpURLConnection conn = (HttpURLConnection) new URL(curU).openConnection();\n");
    bridge.append("                    try {\n");
    bridge.append("                        conn.setRequestMethod(curM); conn.setConnectTimeout(10000); conn.setReadTimeout(20000); conn.setInstanceFollowRedirects(false);\n");
    bridge.append("                        conn.setRequestProperty(\"User-Agent\", \"KChat-Android/1.0\");\n");
    bridge.append("                        if (attempt > 0) conn.setRequestProperty(\"Connection\", \"close\");\n");
    bridge.append("                        if (curU.contains(\"api.github.com\")) conn.setRequestProperty(\"Accept\", \"application/vnd.github+json\");\n");
    bridge.append("                        if (ctype != null && ctype.length > 0) { String cs = new String(ctype, StandardCharsets.UTF_8); if (hasCrlf(cs)) return null; conn.setRequestProperty(\"Content-Type\", cs); }\n");
    bridge.append("                        if (sendAuth && auth != null && auth.length > 0) {\n");
    bridge.append("                            String as = new String(auth, StandardCharsets.UTF_8); if (hasCrlf(as)) return null;\n");
    bridge.append("                            if (as.charAt(0) == '\\u001e') {\n");
    bridge.append("                                for (String seg : as.substring(1).split(\"\\u001e\")) {\n");
    bridge.append("                                    int col = seg.indexOf(':'); if (col <= 0) continue;\n");
    bridge.append("                                    String hk = seg.substring(0, col).trim(); String hv = seg.substring(col + 1).trim();\n");
    bridge.append("                                    if (hk.isEmpty() || !hk.matches(\"[A-Za-z0-9-]+\") || hasCrlf(hv)) return null;\n");
    bridge.append("                                    conn.setRequestProperty(hk, hv);\n                                }\n");
    bridge.append("                            } else { conn.setRequestProperty(\"Authorization\", as); }\n                        }\n");
    bridge.append("                        if (hop == 0 && body != null && body.length > 0) { conn.setDoOutput(true); try (OutputStream os = conn.getOutputStream()) { os.write(body); } }\n");
    bridge.append("                        int st = conn.getResponseCode();\n");
    bridge.append("                        if ((st == 301 || st == 302 || st == 303 || st == 307 || st == 308)) {\n");
    bridge.append("                            String loc = conn.getHeaderField(\"Location\");\n");
    bridge.append("                            if (loc != null && !loc.isEmpty()) {\n");
    bridge.append("                                URL next = new URL(new URL(curU), loc);\n");
    bridge.append("                                if (!next.getHost().equalsIgnoreCase(origHost)) sendAuth = false;\n");
    bridge.append("                                curU = next.toString(); if (st == 303) curM = \"GET\"; continue;\n                            }\n                        }\n");
    bridge.append("                        InputStream is = st >= 400 ? conn.getErrorStream() : conn.getInputStream();\n");
    bridge.append("                        ByteArrayOutputStream out = new ByteArrayOutputStream();\n");
    bridge.append("                        out.write(st & 255); out.write((st >> 8) & 255); out.write((st >> 16) & 255); out.write((st >> 24) & 255);\n");
    bridge.append("                        int lim = maxBytes > 0 ? Math.min(maxBytes, 52428800) : 524288;\n");
    bridge.append("                        if (is != null) { try (InputStream in = is) { byte[] buf = new byte[8192]; int n, tot = 0; while ((n = in.read(buf)) > 0 && tot < lim) { int tk = Math.min(n, lim - tot); out.write(buf, 0, tk); tot += tk; } } }\n");
    bridge.append("                        return out.toByteArray();\n");
    bridge.append("                    } finally { conn.disconnect(); }\n                }\n");
    bridge.append("                return null;\n");
    bridge.append("            } catch (Throwable t) {\n");
    bridge.append("                lastErr = t;\n");
    bridge.append("                if (attempt + 1 < maxAttempts) { try { Thread.sleep(250L * (attempt + 1)); } catch (InterruptedException ie) { break; } }\n");
    bridge.append("            }\n");
    bridge.append("        }\n");
    bridge.append("        return lastErr != null ? httpErrorBytes(lastErr) : null;\n    }\n");
    bridge.append("    public static byte[] httpRequestFromNative(byte[] method, byte[] url, byte[] ctype, byte[] body, byte[] auth, int maxBytes) {\n");
    bridge.append("        if (Looper.myLooper() == Looper.getMainLooper()) {\n");
    bridge.append("            try { return HTTP_POOL.submit(() -> httpRequestWorker(method, url, ctype, body, auth, maxBytes)).get(30, TimeUnit.SECONDS); } catch (Throwable ignored) { return null; }\n");
    bridge.append("        }\n");
    bridge.append("        return httpRequestWorker(method, url, ctype, body, auth, maxBytes);\n    }\n");
    bridge.append("    public static int downloadFileFromNative(byte[] url, byte[] dest, byte[] auth, int maxBytes) {\n");
    bridge.append("        DL_BYTES.set(0L); DL_TOTAL.set(0L);\n");
    bridge.append("        try {\n");
    bridge.append("            String curU = new String(url, StandardCharsets.UTF_8);\n");
    bridge.append("            String dstPath = new String(dest, StandardCharsets.UTF_8);\n");
    bridge.append("            if (hasCrlf(curU) || !(curU.startsWith(\"http://\") || curU.startsWith(\"https://\")) || dstPath.isEmpty()) return -1;\n");
    bridge.append("            String origHost = new URL(curU).getHost();\n");
    bridge.append("            boolean sendAuth = (auth != null && auth.length > 0);\n");
    bridge.append("            int lim = maxBytes > 0 ? Math.min(maxBytes, 67108864) : 33554432;\n");
    bridge.append("            for (int hop = 0; hop < 6; hop++) {\n");
    bridge.append("                HttpURLConnection conn = (HttpURLConnection) new URL(curU).openConnection();\n");
    bridge.append("                try {\n");
    bridge.append("                    conn.setRequestMethod(\"GET\"); conn.setConnectTimeout(12000); conn.setReadTimeout(30000); conn.setInstanceFollowRedirects(false);\n");
    bridge.append("                    conn.setRequestProperty(\"User-Agent\", \"KChat-Android/1.0\");\n");
    bridge.append("                    if (sendAuth && auth != null && auth.length > 0) { String as = new String(auth, StandardCharsets.UTF_8); if (!hasCrlf(as)) conn.setRequestProperty(\"Authorization\", as); }\n");
    bridge.append("                    int st = conn.getResponseCode();\n");
    bridge.append("                    if (st == 301 || st == 302 || st == 303 || st == 307 || st == 308) {\n");
    bridge.append("                        String loc = conn.getHeaderField(\"Location\");\n");
    bridge.append("                        if (loc != null && !loc.isEmpty()) {\n");
    bridge.append("                            URL next = new URL(new URL(curU), loc);\n");
    bridge.append("                            if (!next.getHost().equalsIgnoreCase(origHost)) sendAuth = false;\n");
    bridge.append("                            curU = next.toString(); continue;\n                        }\n                    }\n");
    bridge.append("                    if (st < 200 || st >= 300) return st;\n");
    bridge.append("                    long cl = conn.getContentLengthLong();\n");
    bridge.append("                    if (cl > 0) DL_TOTAL.set(cl);\n");
    bridge.append("                    java.io.File outF = new java.io.File(dstPath);\n");
    bridge.append("                    java.io.File par = outF.getParentFile(); if (par != null) par.mkdirs();\n");
    bridge.append("                    java.io.File tmpF = new java.io.File(dstPath + \".part\");\n");
    bridge.append("                    long tot = 0L;\n");
    bridge.append("                    try (InputStream in = conn.getInputStream(); java.io.FileOutputStream fos = new java.io.FileOutputStream(tmpF)) {\n");
    bridge.append("                        byte[] buf = new byte[16384]; int n;\n");
    bridge.append("                        while ((n = in.read(buf)) > 0) {\n");
    bridge.append("                            if (tot + n > lim) { tmpF.delete(); return -2; }\n");
    bridge.append("                            fos.write(buf, 0, n); tot += n; DL_BYTES.set(tot);\n                        }\n");
    bridge.append("                        fos.getFD().sync();\n                    }\n");
    bridge.append("                    if (outF.exists()) outF.delete();\n");
    bridge.append("                    if (!tmpF.renameTo(outF)) { tmpF.delete(); return -3; }\n");
    bridge.append("                    if (DL_TOTAL.get() <= 0) DL_TOTAL.set(tot);\n");
    bridge.append("                    return st;\n");
    bridge.append("                } finally { conn.disconnect(); }\n            }\n            return -4;\n");
    bridge.append("        } catch (Throwable ignored) { return -1; }\n    }\n");
    bridge.append("    public static long[] downloadProgressFromNative() { return new long[]{ DL_BYTES.get(), DL_TOTAL.get() }; }\n");
    bridge.append("    public static int installApkFromNative(byte[] pathUtf8) {\n");
    bridge.append("        HostSink s = sink; if (s == null || pathUtf8 == null || pathUtf8.length == 0) return 0;\n");
    bridge.append("        return s.installApk(new String(pathUtf8, StandardCharsets.UTF_8));\n    }\n");
    bridge.append("    public static byte[] primaryAbiFromNative() {\n");
    bridge.append("        String abi = (Build.SUPPORTED_ABIS != null && Build.SUPPORTED_ABIS.length > 0) ? Build.SUPPORTED_ABIS[0] : \"arm64-v8a\";\n");
    bridge.append("        return abi.getBytes(StandardCharsets.UTF_8);\n    }\n");
    bridge.append("    @SuppressWarnings(\"deprecation\")\n    public static int audioRecordStartFromNative(byte[] pathUtf8, int maxSec) {\n");
    bridge.append("        if (pathUtf8 == null || pathUtf8.length == 0) return 0;\n");
    bridge.append("        String path = new String(pathUtf8, StandardCharsets.UTF_8);\n");
    bridge.append("        int clamped = Math.max(1, Math.min(300, maxSec));\n");
    bridge.append("        synchronized (AUDIO_LOCK) {\n            audioRecordStopFromNative();\n            MediaRecorder r = null;\n            try {\n");
    bridge.append("                r = new MediaRecorder();\n");
    bridge.append("                r.setAudioSource(MediaRecorder.AudioSource.MIC);\n");
    bridge.append("                r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);\n");
    bridge.append("                r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC);\n");
    bridge.append("                r.setAudioSamplingRate(24000);\n");
    bridge.append("                r.setMaxDuration(clamped * 1000);\n");
    bridge.append("                r.setOutputFile(path);\n");
    bridge.append("                r.prepare();\n");
    bridge.append("                r.start();\n");
    bridge.append("                recorder = r;\n");
    bridge.append("                return 1;\n");
    bridge.append("            } catch (Throwable ignored) { if (r != null) try { r.release(); } catch (Throwable ignoredRelease) {} return 0; }\n        }\n    }\n");
    bridge.append("    public static int audioRecordStopFromNative() {\n");
    bridge.append("        synchronized (AUDIO_LOCK) {\n            if (recorder == null) return 0;\n");
    bridge.append("            int ok = 1; try { recorder.stop(); } catch (Throwable ignored) { ok = 0; }\n");
    bridge.append("            try { recorder.release(); } catch (Throwable ignored) {}\n");
    bridge.append("            recorder = null; return ok;\n        }\n    }\n");
    bridge.append("    public static int audioActiveFromNative() {\n");
    bridge.append("        synchronized (AUDIO_LOCK) { return player == null ? 0 : 1; }\n");
    bridge.append("    }\n");
    bridge.append("    private static void finishPlayer(MediaPlayer p) {\n");
    bridge.append("        synchronized (AUDIO_LOCK) {\n");
    bridge.append("            if (p != player) return;\n");
    bridge.append("            player = null;\n");
    bridge.append("            p.release();\n");
    bridge.append("        }\n");
    bridge.append("        postRedrawFromNative();\n");
    bridge.append("    }\n");
    bridge.append("    public static int audioPlayFromNative(byte[] pathUtf8) {\n");
    bridge.append("        if (pathUtf8 == null || pathUtf8.length == 0) return 0;\n");
    bridge.append("        String path = new String(pathUtf8, StandardCharsets.UTF_8);\n");
    bridge.append("        synchronized (AUDIO_LOCK) {\n");
    bridge.append("            audioStopFromNative();\n");
    bridge.append("            try {\n");
    bridge.append("                MediaPlayer p = new MediaPlayer();\n");
    bridge.append("                player = p;\n");
    bridge.append("                p.setOnCompletionListener(done -> finishPlayer(done));\n");
    bridge.append("                p.setOnErrorListener((failed, what, extra) -> { finishPlayer(failed); return true; });\n");
    bridge.append("                p.setOnPreparedListener(ready -> {\n");
    bridge.append("                    synchronized (AUDIO_LOCK) {\n");
    bridge.append("                        if (player != ready) return;\n");
    bridge.append("                        try { ready.start(); } catch (IllegalStateException error) { finishPlayer(ready); }\n");
    bridge.append("                    }\n");
    bridge.append("                });\n");
    bridge.append("                p.setDataSource(path);\n");
    bridge.append("                p.prepareAsync();\n");
    bridge.append("                return 1;\n");
    bridge.append("            } catch (Exception error) { audioStopFromNative(); return 0; }\n");
    bridge.append("        }\n");
    bridge.append("    }\n");
    bridge.append("    public static void audioStopFromNative() {\n");
    bridge.append("        synchronized (AUDIO_LOCK) {\n            if (player == null) return;\n");
    bridge.append("            try { player.stop(); } catch (Throwable ignored) {}\n");
    bridge.append("            try { player.release(); } catch (Throwable ignored) {}\n");
    bridge.append("            player = null;\n        }\n    }\n");
    bridge.append("    public static int audioLevelFromNative() {\n");
    bridge.append("        synchronized (AUDIO_LOCK) {\n            if (recorder == null) return 0;\n");
    bridge.append("            try { int amp = recorder.getMaxAmplitude(); return Math.max(0, Math.min(100, amp * 100 / 32767)); } catch (Throwable ignored) { return 0; }\n        }\n    }\n");
    bridge.append("    private static String photoSuffix(byte[] data) throws java.io.IOException {\n");
    bridge.append("        android.graphics.BitmapFactory.Options bounds = new android.graphics.BitmapFactory.Options();\n");
    bridge.append("        bounds.inJustDecodeBounds = true;\n");
    bridge.append("        android.graphics.BitmapFactory.decodeByteArray(data,0,data.length,bounds);\n");
    bridge.append("        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) throw new java.io.IOException();\n");
    bridge.append("        if (\"image/jpeg\".equals(bounds.outMimeType)) return \".jpg\";\n");
    bridge.append("        if (\"image/png\".equals(bounds.outMimeType)) return \".png\";\n");
    bridge.append("        if (\"image/webp\".equals(bounds.outMimeType)) return \".webp\";\n");
    bridge.append("        if (\"image/gif\".equals(bounds.outMimeType)) return \".gif\";\n");
    bridge.append("        if (\"image/heif\".equals(bounds.outMimeType)) return \".heif\";\n");
    bridge.append("        if (\"image/avif\".equals(bounds.outMimeType)) return \".avif\";\n");
    bridge.append("        throw new java.io.IOException();\n");
    bridge.append("    }\n");
    bridge.append("    private static void storePhoto(Context ctx, byte[] data, String name, String type) throws java.io.IOException {\n");
    bridge.append("        android.content.ContentResolver resolver = ctx.getContentResolver();\n");
    bridge.append("        android.content.ContentValues cv = new android.content.ContentValues();\n");
    bridge.append("        cv.put(android.provider.MediaStore.MediaColumns.DISPLAY_NAME,name);\n");
    bridge.append("        cv.put(android.provider.MediaStore.MediaColumns.MIME_TYPE,type);\n");
    bridge.append("        if (Build.VERSION.SDK_INT >= 29) {\n");
    bridge.append("            cv.put(android.provider.MediaStore.MediaColumns.RELATIVE_PATH,\"Pictures/\"+ctx.getPackageName());\n");
    bridge.append("            cv.put(android.provider.MediaStore.MediaColumns.IS_PENDING,1);\n");
    bridge.append("        }\n");
    bridge.append("        android.net.Uri uri = resolver.insert(android.provider.MediaStore.Images.Media.EXTERNAL_CONTENT_URI,cv);\n");
    bridge.append("        if (uri == null) throw new java.io.IOException();\n");
    bridge.append("        boolean complete = false;\n");
    bridge.append("        try {\n");
    bridge.append("            try (OutputStream out = resolver.openOutputStream(uri,\"w\")) {\n");
    bridge.append("                if (out == null) throw new java.io.IOException();\n");
    bridge.append("                out.write(data);\n");
    bridge.append("            }\n");
    bridge.append("            if (Build.VERSION.SDK_INT >= 29) {\n");
    bridge.append("                cv.clear();\n");
    bridge.append("                cv.put(android.provider.MediaStore.MediaColumns.IS_PENDING,0);\n");
    bridge.append("                if (resolver.update(uri,cv,null,null) != 1) throw new java.io.IOException();\n");
    bridge.append("            }\n");
    bridge.append("            complete = true;\n");
    bridge.append("        } finally { if (!complete) resolver.delete(uri,null,null); }\n");
    bridge.append("    }\n");
    bridge.append("    // Retain the synchronous return convention for older callers.\n");
    bridge.append("    public static int saveImageFromNative(byte[] data) {\n");
    bridge.append("        HostSink host = sink;\n");
    bridge.append("        if (host == null || data == null || data.length == 0) return 0;\n");
    bridge.append("        try {\n");
    bridge.append("            String name = \"IMG_\"+System.currentTimeMillis()+photoSuffix(data);\n");
    bridge.append("            storePhoto(host.hostContext(),data,name,KMobileFileProvider.documentType(name));\n");
    bridge.append("            return 1;\n");
    bridge.append("        } catch (Exception ignored) { return 0; }\n");
    bridge.append("    }\n");
    bridge.append("    // 1 save, 2 clipboard, 3 share. JNI owns a fresh byte[] for each request.\n");
    bridge.append("    public static int photoFromNative(byte[] data, int action) {\n");
    bridge.append("        HostSink host = sink;\n");
    bridge.append("        if (host == null || !(host.hostContext() instanceof KMobileActivity) || action < 1 || action > 3 ||\n");
    bridge.append("                data == null || data.length == 0 || data.length > 52428800) return 0;\n");
    bridge.append("        KMobileActivity a = (KMobileActivity)host.hostContext();\n");
    bridge.append("        try {\n");
    bridge.append("            HTTP_POOL.execute(() -> {\n");
    bridge.append("                try {\n");
    bridge.append("                    String name = \"IMG_\"+System.currentTimeMillis()+photoSuffix(data);\n");
    bridge.append("                    String type = KMobileFileProvider.documentType(name);\n");
    bridge.append("                    if (action == 1) {\n");
    bridge.append("                        if (Build.VERSION.SDK_INT < 29) {\n");
    bridge.append("                            MAIN_HANDLER.post(() -> a.saveDocument(new java.io.ByteArrayInputStream(data),name,type));\n");
    bridge.append("                            return;\n");
    bridge.append("                        }\n");
    bridge.append("                        storePhoto(a,data,name,type);\n");
    bridge.append("                        MAIN_HANDLER.post(() -> a.documentStatus(true));\n");
    bridge.append("                    } else {\n");
    bridge.append("                        stageDocument(a,new java.io.ByteArrayInputStream(data),name,type,action);\n");
    bridge.append("                    }\n");
    bridge.append("                } catch (Exception e) { MAIN_HANDLER.post(() -> a.documentStatus(false)); }\n");
    bridge.append("            });\n");
    bridge.append("            return 1;\n");
    bridge.append("        } catch (RuntimeException rejected) { return 0; }\n");
    bridge.append("    }\n");
    bridge.append("    // Only an explicit document action creates an Android content grant.\n");
    bridge.append("    public static int documentFromNative(byte[] pathBytes, byte[] nameBytes, int action) {\n");
    bridge.append("        HostSink host = sink;\n");
    bridge.append("        if (host == null || !(host.hostContext() instanceof KMobileActivity) || action < 1 || action > 3) return 0;\n");
    bridge.append("        KMobileActivity a = (KMobileActivity)host.hostContext();\n");
    bridge.append("        String name = new String(nameBytes, StandardCharsets.UTF_8);\n");
    bridge.append("        if (name.isEmpty() || !new java.io.File(name).getName().equals(name)) return 0;\n");
    bridge.append("        try {\n");
    bridge.append("            // Hold an open descriptor so navigating back can unlink the original immediately.\n");
    bridge.append("            java.io.FileInputStream in = new java.io.FileInputStream(new String(pathBytes, StandardCharsets.UTF_8));\n");
    bridge.append("            String type = KMobileFileProvider.documentType(name);\n");
    bridge.append("            if (action == 2) {\n");
    bridge.append("                MAIN_HANDLER.post(() -> a.saveDocument(in,name,type));\n");
    bridge.append("                return 1;\n");
    bridge.append("            }\n");
    bridge.append("            try {\n");
    bridge.append("                HTTP_POOL.execute(() -> stageDocument(a,in,name,type,action));\n");
    bridge.append("            } catch (RuntimeException rejected) { in.close(); return 0; }\n");
    bridge.append("            return 1;\n");
    bridge.append("        } catch (Exception error) { return 0; }\n");
    bridge.append("    }\n");
    bridge.append("    private static void stageDocument(KMobileActivity a, java.io.InputStream in, String name, String type, int action) {\n");
    bridge.append("        java.io.File copy = null;\n");
    bridge.append("        try (java.io.InputStream src = in) {\n");
    bridge.append("            java.io.File dir = a.getCacheDir();\n");
    bridge.append("            java.io.File[] old = dir.listFiles((parent, child) -> child.startsWith(\"kmob_share_\"));\n");
    bridge.append("            if (old != null) for (java.io.File f : old)\n");
    bridge.append("                if (System.currentTimeMillis()-f.lastModified() > 86400000L) f.delete();\n");
    bridge.append("            copy = java.io.File.createTempFile(\"kmob_share_\", \".data\",dir);\n");
    bridge.append("            try (java.io.OutputStream out = new java.io.FileOutputStream(copy)) { copyDocument(src,out); }\n");
    bridge.append("            android.net.Uri uri = new android.net.Uri.Builder().scheme(\"content\")\n");
    bridge.append("                .authority(a.getPackageName()+\".kmfileprovider\").appendPath(copy.getName())\n");
    bridge.append("                .appendQueryParameter(\"display\",name).build();\n");
    bridge.append("            MAIN_HANDLER.post(() -> a.showDocument(uri,name,type,action));\n");
    bridge.append("        } catch (Exception error) {\n");
    bridge.append("            if (copy != null) copy.delete();\n");
    bridge.append("            MAIN_HANDLER.post(() -> a.documentStatus(false));\n");
    bridge.append("        }\n");
    bridge.append("    }\n");
    bridge.append("    private static void copyDocument(java.io.InputStream in, java.io.OutputStream out) throws java.io.IOException {\n");
    bridge.append("        byte[] buf = new byte[32768];\n");
    bridge.append("        int n;\n");
    bridge.append("        while ((n=in.read(buf)) != -1) out.write(buf,0,n);\n");
    bridge.append("    }\n");
    bridge.append("    static void writeDocument(KMobileActivity a, java.io.InputStream source, android.net.Uri dest) {\n");
    bridge.append("        try {\n");
    bridge.append("            HTTP_POOL.execute(() -> {\n");
    bridge.append("                try (java.io.InputStream in = source; java.io.OutputStream out = a.getContentResolver().openOutputStream(dest,\"wt\")) {\n");
    bridge.append("                    copyDocument(in,out);\n");
    bridge.append("                } catch (Exception e) { MAIN_HANDLER.post(() -> a.documentStatus(false)); return; }\n");
    bridge.append("                MAIN_HANDLER.post(() -> a.documentStatus(true));\n");
    bridge.append("            });\n");
    bridge.append("        } catch (RuntimeException error) {\n");
    bridge.append("            try { source.close(); } catch (Exception ignored) {}\n");
    bridge.append("            a.documentStatus(false);\n");
    bridge.append("        }\n");
    bridge.append("    }\n");
    bridge.append("    public static int shareFileFromNative(byte[] pathUtf8, byte[] mimeUtf8) {\n");
    bridge.append("        HostSink s = sink; if (s == null || pathUtf8 == null || pathUtf8.length == 0) return 0;\n");
    bridge.append("        String path = new String(pathUtf8, StandardCharsets.UTF_8);\n");
    bridge.append("        String mime = (mimeUtf8 != null && mimeUtf8.length > 0) ? new String(mimeUtf8, StandardCharsets.UTF_8) : \"*/*\";\n");
    bridge.append("        HTTP_POOL.execute(() -> {\n            try {\n                Context ctx = s.hostContext();\n                java.io.File src = new java.io.File(path);\n                if (!src.exists() || !src.isFile()) return;\n");
    bridge.append("                java.io.File dst = new java.io.File(ctx.getCacheDir(), \"kmob_share_\" + System.currentTimeMillis() + \"_\" + src.getName().replaceAll(\"[^a-zA-Z0-9._-]\", \"_\"));\n");
    bridge.append("                try (java.io.FileInputStream in = new java.io.FileInputStream(src); java.io.FileOutputStream out = new java.io.FileOutputStream(dst)) {\n");
    bridge.append("                    byte[] buf = new byte[8192]; int n; while ((n = in.read(buf)) > 0) out.write(buf, 0, n);\n                }\n");
    bridge.append("                android.net.Uri uri = android.net.Uri.parse(\"content://\" + ctx.getPackageName() + \".kmfileprovider/\" + dst.getName());\n");
    bridge.append("                MAIN_HANDLER.post(() -> {\n                    try {\n                        android.content.Intent i = new android.content.Intent(android.content.Intent.ACTION_SEND);\n");
    bridge.append("                        i.setType(mime); i.putExtra(android.content.Intent.EXTRA_STREAM, uri); i.addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION | android.content.Intent.FLAG_ACTIVITY_NEW_TASK);\n");
    bridge.append("                        ctx.startActivity(android.content.Intent.createChooser(i, \"Share\").addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK));\n                    } catch (Throwable ignored) {}\n                });\n            } catch (Throwable ignored) {}\n        });\n        return 1;\n    }\n");
    bridge.append("    public static void setBadgeFromNative(int count) { /* Android badges follow NotificationChannel count */ }\n");
    bridge.append("    public static native int nativeInit(int w, int h, int scale);\n");
    bridge.append("    public static native int nativeSetViewport(int w, int h, int scale, int safeTop, int safeBottom, int dark);\n");
    bridge.append("    public static native int nativeTick(int frameNo, int tsMs);\n");
    bridge.append("    public static native int nativeTouch(int phase, int x, int y, int pointerId);\n");
    bridge.append("    public static native int nativePinch(int cx, int cy, int scaleMilli);\n");
    bridge.append("    public static native int nativeKey(int codepoint, int backspace);\n");
    bridge.append("    public static native int nativeImeEvent(int kind, String text);\n");
    bridge.append("    public static native int nativeSetKeyboardHeight(int kbPt);\n");
    bridge.append("    public static native int nativeLifecycle(int ev);\n");
    bridge.append("    public static native int nativeBackPressed();\n");
    bridge.append("    public static native int nativeSetSandboxDir(String dir);\n");
    bridge.append("    public static native int nativeDeepLink(String url);\n");
    bridge.append("    public static native int nativeMediaLimit();\n");
    bridge.append("    public static native int nativeMediaResult(int reqId, int status, String path);\n");
    bridge.append("    public static native int nativePermissionResult(int permId, int granted);\n");
    bridge.append("    public static native byte[] nativeRenderFrame();\n}\n");

    var act: u8[>..] = [];
    act.append("package "); act.append(pkg_dot); act.append(";\n\n");
    act.append("import android.Manifest;\nimport android.app.Activity;\nimport android.app.Notification;\nimport android.app.NotificationChannel;\nimport android.app.NotificationManager;\n");
    act.append("import android.content.Context;\nimport android.content.Intent;\nimport android.content.pm.PackageManager;\n");
    act.append("import android.content.res.Configuration;\nimport android.graphics.Bitmap;\nimport android.graphics.Canvas;\nimport android.graphics.LinearGradient;\nimport android.graphics.Shader;\n");
    act.append("import android.graphics.Paint;\nimport android.graphics.Path;\nimport android.graphics.Rect;\nimport android.graphics.RectF;\n");
    act.append("import android.graphics.Typeface;\nimport android.net.Uri;\nimport android.os.Build;\nimport android.os.Bundle;\nimport android.os.Handler;\nimport android.os.Looper;\nimport android.provider.MediaStore;\n");
    act.append("import android.text.InputType;\nimport android.text.Layout;\nimport android.text.StaticLayout;\nimport android.text.TextPaint;\nimport android.text.TextUtils;\n");
    act.append("import android.view.Choreographer;\nimport android.view.KeyEvent;\nimport android.view.MotionEvent;\nimport android.view.ScaleGestureDetector;\n");
    act.append("import android.view.View;\nimport android.view.WindowInsets;\nimport android.view.accessibility.AccessibilityNodeInfo;\nimport android.view.accessibility.AccessibilityNodeProvider;\nimport android.view.inputmethod.BaseInputConnection;\n");
    act.append("import android.view.inputmethod.EditorInfo;\nimport android.view.inputmethod.InputConnection;\nimport android.view.inputmethod.InputMethodManager;\n");
    act.append("import java.io.File;\nimport java.io.FileOutputStream;\nimport java.io.InputStream;\nimport java.nio.charset.StandardCharsets;\n\n");
    android_push::append_alert_policy(act);
    if push { android_push::append_state(act); }
    act.append("public class KMobileActivity extends Activity implements KMobileNativeBridge.HostSink {\n    private final Handler mainHandler = new Handler(Looper.getMainLooper());\n    private KMobileRenderView renderView;\n    private int pendingMediaReqId = 0;\n    private File pendingCameraFile = null;\n    private Uri pendingInstallApkUri = null;\n");
    android_push::append_notification_builder(act);
    if push { android_push::append_service(act); }
    act.append("    @SuppressWarnings(\"deprecation\")\n    @Override protected void onCreate(Bundle savedInstanceState) {\n");
    act.append("        super.onCreate(savedInstanceState);\n");
    act.append("        if (Build.VERSION.SDK_INT >= 30) { getWindow().setDecorFitsSystemWindows(false); getWindow().setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING); }\n");
    act.append("        else { getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_STABLE | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN); }\n");
    act.append("        getWindow().setStatusBarColor(0x00000000);\n        getWindow().setNavigationBarColor(0x00000000);\n");
    act.append("        try {\n            Bitmap bm = null;\n            int rawId = getResources().getIdentifier(\"kmobile_app_icon\", \"drawable\", getPackageName());\n            if (rawId != 0) { bm = android.graphics.BitmapFactory.decodeResource(getResources(), rawId); }\n            if (bm == null) {\n                android.graphics.drawable.Drawable ic = getPackageManager().getApplicationIcon(getApplicationInfo());\n                if (ic != null) { bm = Bitmap.createBitmap(192, 192, Bitmap.Config.ARGB_8888); Canvas icC = new Canvas(bm); ic.setBounds(0, 0, 192, 192); ic.draw(icC); }\n            }\n            if (bm != null) { synchronized (KMobileNativeBridge.IMAGES) { KMobileNativeBridge.IMAGES.put(200, bm); } }\n        } catch (Throwable ignored) {}\n");
    act.append("        KMobileNativeBridge.sink = this;\n");
    if push {
        act.append("        PushService.install(this);\n");
    } else {
        // A plain build may replace a push-enabled one on the same device.
        act.append("        for (String key : new String[]{\"available\",\"token\",\"status\"}) new File(getFilesDir(),\"kmobile_push_\"+key).delete();\n");
    }
    act.append("        KMobileNativeBridge.nativeSetSandboxDir(getFilesDir().getAbsolutePath());\n");
    act.append("        renderView = new KMobileRenderView(this);\n");
    act.append("        setContentView(renderView);\n");
    act.append("        if (Build.VERSION.SDK_INT >= 33) {\n");
    act.append("            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, () -> {\n");
    act.append("                if (KMobileNativeBridge.nativeBackPressed() != 0) { if (renderView != null) renderView.refreshFrame(); } else { finish(); }\n");
    act.append("            });\n        }\n");
    act.append("        handleIntent(getIntent());\n    }\n");
    act.append("    @Override public void onConfigurationChanged(Configuration newConfig) {\n");
    act.append("        super.onConfigurationChanged(newConfig);\n");
    act.append("        if (renderView != null) renderView.post(() -> renderView.refreshFrame());\n    }\n");
    act.append("    private java.io.InputStream pendingDocument;\n");
    act.append("    void documentStatus(boolean ok) {\n");
    act.append("        boolean zh = \"zh\".equals(java.util.Locale.getDefault().getLanguage());\n");
    act.append("        android.widget.Toast.makeText(this,ok ? (zh ? \"文件已保存\" : \"File saved\")\n");
    act.append("            : (zh ? \"文件操作失败\" : \"File action failed\"), android.widget.Toast.LENGTH_SHORT).show();\n");
    act.append("    }\n");
    act.append("    void showDocument(android.net.Uri uri, String name, String type, int action) {\n");
    act.append("        if (isFinishing() || isDestroyed()) return;\n");
    act.append("        try {\n");
    act.append("            if (action == 2) {\n");
    act.append("                if (!hasWindowFocus()) { documentStatus(false); return; }\n");
    act.append("                android.content.ClipboardManager clipboard = getSystemService(android.content.ClipboardManager.class);\n");
    act.append("                clipboard.setPrimaryClip(android.content.ClipData.newUri(getContentResolver(),name,uri));\n");
    act.append("                if (Build.VERSION.SDK_INT < 33) android.widget.Toast.makeText(this,android.R.string.copy,android.widget.Toast.LENGTH_SHORT).show();\n");
    act.append("                return;\n");
    act.append("            }\n");
    act.append("            Intent intent = new Intent(action==1 ? Intent.ACTION_VIEW : Intent.ACTION_SEND);\n");
    act.append("            if (action==1) intent.setDataAndType(uri,type);\n");
    act.append("            else { intent.setType(type); intent.putExtra(Intent.EXTRA_STREAM,uri); }\n");
    act.append("            intent.setClipData(android.content.ClipData.newRawUri(name,uri));\n");
    act.append("            intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);\n");
    act.append("            startActivity(Intent.createChooser(intent,null));\n");
    act.append("        } catch (Exception e) { documentStatus(false); }\n");
    act.append("    }\n");
    act.append("    void saveDocument(java.io.InputStream source, String name, String type) {\n");
    act.append("        if (isFinishing() || isDestroyed() || pendingDocument != null) {\n");
    act.append("            try { source.close(); } catch (Exception ignored) {}\n");
    act.append("            return;\n");
    act.append("        }\n");
    act.append("        pendingDocument = source;\n");
    act.append("        try {\n");
    act.append("            Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE);\n");
    act.append("            i.setType(type).putExtra(Intent.EXTRA_TITLE,name);\n");
    act.append("            startActivityForResult(i,9102);\n");
    act.append("        } catch (Exception e) { closeDocument(); documentStatus(false); }\n");
    act.append("    }\n");
    act.append("    private void closeDocument() {\n");
    act.append("        if (pendingDocument != null) try { pendingDocument.close(); } catch (Exception ignored) {}\n");
    act.append("        pendingDocument = null;\n");
    act.append("    }\n");
    act.append("    @Override protected void onDestroy() {\n");
    act.append("        closeDocument();\n");
    act.append("        if (renderView != null) renderView.setForeground(false);\n");
    act.append("        KMobileNativeBridge.audioRecordStopFromNative();\n");
    act.append("        KMobileNativeBridge.audioStopFromNative();\n");
    act.append("        if (KMobileNativeBridge.sink == this) KMobileNativeBridge.sink = null;\n");
    act.append("        super.onDestroy();\n    }\n");
    act.append("    @Override public void requestRedrawAsync() { if (renderView != null) renderView.post(() -> renderView.refreshFrame()); }\n");
    act.append("    @Override public Context hostContext() { return this; }\n");
    act.append("    // Apps opting into a byte limit consume the temporary path during the callback.\n");
    act.append("    private void deliverPickedFile(int rid, File source, int status, boolean removeParent) {\n");
    act.append("        mainHandler.post(() -> {\n");
    act.append("            try {\n");
    act.append("                KMobileNativeBridge.nativeMediaResult(rid, status, status == 1 ? source.getAbsolutePath() : \"\");\n");
    act.append("            } finally {\n");
    act.append("                if (source != null) {\n");
    act.append("                    source.delete();\n");
    act.append("                    if (removeParent) source.getParentFile().delete();\n");
    act.append("                }\n");
    act.append("                if (renderView != null) renderView.refreshFrame();\n");
    act.append("            }\n");
    act.append("        });\n");
    act.append("    }\n");
    act.append("    private boolean pendingPortrait;\n");
    act.append("    // Media kind 4 supplies a bounded RGBA raster. The app owns cropping and confirmation.\n");
    act.append("    private void decodePortrait(File file) throws java.io.IOException {\n");
    act.append("        android.graphics.BitmapFactory.Options opts = new android.graphics.BitmapFactory.Options();\n");
    act.append("        opts.inJustDecodeBounds = true;\n");
    act.append("        android.graphics.BitmapFactory.decodeFile(file.getPath(),opts);\n");
    act.append("        if (opts.outWidth < 1 || opts.outHeight < 1) throw new java.io.IOException(\"Invalid image\");\n");
    act.append("        int sample = 1;\n");
    act.append("        while (Math.max(opts.outWidth,opts.outHeight) > 384L * sample) sample *= 2;\n");
    act.append("        android.graphics.Bitmap bitmap;\n");
    act.append("        if (android.os.Build.VERSION.SDK_INT >= 28) {\n");
    act.append("            final int factor = sample;\n");
    act.append("            bitmap = android.graphics.ImageDecoder.decodeBitmap(android.graphics.ImageDecoder.createSource(file),\n");
    act.append("                (decoder,info,source) -> {\n");
    act.append("                    decoder.setAllocator(android.graphics.ImageDecoder.ALLOCATOR_SOFTWARE);\n");
    act.append("                    decoder.setTargetSampleSize(factor);\n");
    act.append("                });\n");
    act.append("        } else {\n");
    act.append("            opts.inJustDecodeBounds = false;\n");
    act.append("            opts.inSampleSize = sample;\n");
    act.append("            bitmap = android.graphics.BitmapFactory.decodeFile(file.getPath(),opts);\n");
    act.append("        }\n");
    act.append("        if (bitmap == null) throw new java.io.IOException(\"Cannot decode image\");\n");
    act.append("        try (java.io.DataOutputStream out = new java.io.DataOutputStream(new java.io.BufferedOutputStream(new FileOutputStream(file)))) {\n");
    act.append("            int w = bitmap.getWidth(), h = bitmap.getHeight();\n");
    act.append("            if (w > 384 || h > 384) throw new java.io.IOException(\"Oversize raster\");\n");
    act.append("            out.writeShort(w);\n");
    act.append("            out.writeShort(h);\n");
    act.append("            int[] row = new int[w];\n");
    act.append("            for (int y = 0; y < h; y++) {\n");
    act.append("                bitmap.getPixels(row,0,w,0,y,w,1);\n");
    act.append("                for (int argb : row) out.writeInt((argb << 8) | (argb >>> 24));\n");
    act.append("            }\n");
    act.append("        } finally { bitmap.recycle(); }\n");
    act.append("    }\n");
    act.append("    private void importPickedFile(int rid, Uri uri, int limit, boolean portrait) {\n");
    act.append("        importPickedFile(rid,uri,limit,portrait,false);\n");
    act.append("    }\n");
    act.append("    private void importPickedFile(int rid, Uri uri, int limit, boolean portrait, boolean keyboard) {\n");
    act.append("        File file = null;\n");
    act.append("        File dir = null;\n");
    act.append("        int status = -1;\n");
    act.append("        try {\n");
    act.append("            String name = null;\n");
    act.append("            try (android.database.Cursor cursor = getContentResolver().query(uri,\n");
    act.append("                    new String[]{android.provider.OpenableColumns.DISPLAY_NAME}, null, null, null)) {\n");
    act.append("                if (cursor != null && cursor.moveToFirst()) name = cursor.getString(0);\n");
    act.append("            } catch (Exception ignored) {}\n");
    act.append("            if (name == null || name.isEmpty()) {\n");
    act.append("                String ext = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(getContentResolver().getType(uri));\n");
    act.append("                name = ext == null ? \"file.bin\" : \"file.\" + ext;\n");
    act.append("            }\n");
    act.append("            if (name.equals(\".\") || name.equals(\"..\") || name.indexOf('/') >= 0 || name.indexOf(92) >= 0 || name.indexOf(0) >= 0)\n");
    act.append("                throw new java.io.IOException(\"Invalid document name\");\n");
    act.append("            dir = new File(getCacheDir(), \"kmob_import_\" + java.util.UUID.randomUUID());\n");
    act.append("            if (!dir.mkdir()) throw new java.io.IOException(\"Cannot create import folder\");\n");
    act.append("            file = new File(dir, portrait ? \"portrait.rgba\" : name);\n");
    act.append("            int remaining = limit;\n");
    act.append("            try (InputStream in = getContentResolver().openInputStream(uri); FileOutputStream out = new FileOutputStream(file)) {\n");
    act.append("                byte[] buffer = new byte[32768];\n");
    act.append("                int n;\n");
    act.append("                while ((n = in.read(buffer)) != -1) {\n");
    act.append("                    if (n > remaining) throw new java.io.IOException(\"Attachment too large\");\n");
    act.append("                    out.write(buffer,0,n);\n");
    act.append("                    remaining -= n;\n");
    act.append("                }\n");
    act.append("            }\n");
    act.append("            if (keyboard) {\n");
    act.append("                android.graphics.BitmapFactory.Options bounds = new android.graphics.BitmapFactory.Options();\n");
    act.append("                bounds.inJustDecodeBounds = true;\n");
    act.append("                android.graphics.BitmapFactory.decodeFile(file.getPath(),bounds);\n");
    act.append("                String actual = bounds.outMimeType;\n");
    act.append("                if (bounds.outWidth < 1 || bounds.outHeight < 1 ||\n");
    act.append("                    !(\"image/jpeg\".equals(actual) || \"image/png\".equals(actual) ||\n");
    act.append("                      \"image/webp\".equals(actual) || \"image/gif\".equals(actual))) throw new java.io.IOException();\n");
    act.append("                if (!actual.equals(KMobileFileProvider.documentType(name))) {\n");
    act.append("                    File corrected = new File(dir,\"image.\"+android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(actual));\n");
    act.append("                    if (!file.renameTo(corrected)) throw new java.io.IOException();\n");
    act.append("                    file = corrected;\n");
    act.append("                }\n");
    act.append("            }\n");
    act.append("            if (remaining < limit) { if (portrait) decodePortrait(file); status = 1; }\n");
    act.append("        } catch (Exception ignored) {\n");
    act.append("            if (file == null && dir != null) dir.delete();\n");
    act.append("        }\n");
    act.append("        deliverPickedFile(rid,file,status,true);\n");
    act.append("    }\n");
    act.append("    @Override public void pickMedia(int reqId, int kind) {\n");
    act.append("        mainHandler.post(() -> {\n            pendingPortrait = kind == 4; pendingMediaReqId = reqId; pendingCameraFile = null;\n            try {\n");
    act.append("                Intent i;\n                if (kind == 2) {\n");
    act.append("                    i = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);\n");
    act.append("                    File cf = new File(getCacheDir(), \"kmob_cam_\" + reqId + \".jpg\");\n");
    act.append("                    Uri cu = Uri.parse(\"content://\" + getPackageName() + \".kmfileprovider/\" + cf.getName());\n");
    act.append("                    pendingCameraFile = cf;\n");
    act.append("                    i.putExtra(MediaStore.EXTRA_OUTPUT, cu);\n");
    act.append("                    i.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION | Intent.FLAG_GRANT_READ_URI_PERMISSION);\n                }\n");
    act.append("                else { i = new Intent(Intent.ACTION_OPEN_DOCUMENT); i.addCategory(Intent.CATEGORY_OPENABLE); i.setType(kind == 1 || kind == 4 ? \"image/*\" : \"*/*\"); }\n");
    act.append("                startActivityForResult(i, 9101);\n            } catch (Throwable ignored) { pendingMediaReqId = 0; pendingCameraFile = null; KMobileNativeBridge.nativeMediaResult(reqId, 0, \"\"); }\n        });\n    }\n");
    act.append("    @SuppressWarnings(\"deprecation\")\n    @Override public void postNotification(int id, String title, String body) {\n");
    act.append("        runOnUiThread(() -> {\n            try {\n");
    act.append("                NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);\n");
    act.append("                Notification.Builder nb = notificationBuilder(this,nm,\"kmobile_default\",\"Notifications\");\n");
    act.append("                if (nb == null) return;\n");
    act.append("                nb.setSmallIcon(android.R.drawable.ic_dialog_info).setContentTitle(title).setContentText(body);\n");
    act.append("                nm.notify(Math.max(1, id), nb.build());\n            } catch (Throwable ignored) {}\n        });\n    }\n");
    act.append("    @Override public void requestPermission(int permId) {\n");
    act.append("        mainHandler.post(() -> {\n");
    act.append("            if (Build.VERSION.SDK_INT < 23) { KMobileNativeBridge.nativePermissionResult(permId, 1); if (renderView != null) renderView.refreshFrame(); return; }\n");
    act.append("            String perm = null;\n");
    act.append("            if (permId == 1) perm = Manifest.permission.CAMERA;\n");
    act.append("            else if (permId == 2) perm = Build.VERSION.SDK_INT >= 33 ? \"android.permission.READ_MEDIA_IMAGES\" : Manifest.permission.READ_EXTERNAL_STORAGE;\n");
    act.append("            else if (permId == 3) perm = Manifest.permission.RECORD_AUDIO;\n");
    act.append("            else if (permId == 4 && Build.VERSION.SDK_INT >= 33) perm = \"android.permission.POST_NOTIFICATIONS\";\n");
    act.append("            if (perm == null || checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED) {\n");
    act.append("                KMobileNativeBridge.nativePermissionResult(permId, 1); if (renderView != null) renderView.refreshFrame();\n            } else { requestPermissions(new String[]{perm}, 9200 + permId); }\n        });\n    }\n");
    act.append("    @Override public boolean openUrl(String url) {\n");
    act.append("        if (url == null || url.isEmpty() || url.length() > 2048 || url.indexOf('\\r') >= 0 || url.indexOf('\\n') >= 0) return false;\n");
    act.append("        String lo = url.toLowerCase(java.util.Locale.ROOT);\n");
    act.append("        if (lo.startsWith(\"file:\") || lo.startsWith(\"javascript:\") || lo.startsWith(\"intent:\") || lo.startsWith(\"content:\") || lo.startsWith(\"data:\")) return false;\n");
    act.append("        mainHandler.post(() -> {\n");
    act.append("            try { Intent i = new Intent(Intent.ACTION_VIEW, Uri.parse(url)); i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(i); } catch (RuntimeException error) {\n");
    act.append("                String msg = java.util.Locale.getDefault().getLanguage().equals(\"zh\") ? \"无法打开链接，请检查浏览器\": \"Cannot open link. Check your browser.\";\n");
    act.append("                android.widget.Toast.makeText(this, msg, android.widget.Toast.LENGTH_SHORT).show();\n            }\n");
    act.append("        });\n        return true;\n    }\n");
    act.append("    @Override public int installApk(String path) {\n");
    act.append("        if (path == null || path.isEmpty()) return 0;\n");
    act.append("        try {\n");
    act.append("            File src = new File(path); if (!src.exists() || !src.isFile()) return 0;\n");
    act.append("            String safe = src.getName().replaceAll(\"[^a-zA-Z0-9._-]\", \"_\");\n");
    act.append("            if (!safe.toLowerCase(java.util.Locale.ROOT).endsWith(\".apk\")) safe = safe + \".apk\";\n");
    act.append("            File dst = new File(getCacheDir(), \"kmob_upd_\" + safe);\n");
    act.append("            if (!src.getCanonicalPath().equals(dst.getCanonicalPath())) {\n");
    act.append("                try (java.io.FileInputStream in = new java.io.FileInputStream(src); FileOutputStream out = new FileOutputStream(dst)) {\n");
    act.append("                    byte[] buf = new byte[16384]; int n; while ((n = in.read(buf)) > 0) out.write(buf, 0, n);\n                }\n            }\n");
    act.append("            Uri uri = Uri.parse(\"content://\" + getPackageName() + \".kmfileprovider/\" + dst.getName());\n");
    act.append("            if (Build.VERSION.SDK_INT >= 26 && !getPackageManager().canRequestPackageInstalls()) {\n");
    act.append("                pendingInstallApkUri = uri;\n");
    act.append("                mainHandler.post(() -> {\n");
    act.append("                    try { Intent s = new Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse(\"package:\" + getPackageName())); startActivity(s); } catch (Throwable ignored) {}\n");
    act.append("                });\n                return 2;\n            }\n");
    act.append("            mainHandler.post(() -> {\n");
    act.append("                try {\n");
    act.append("                    Intent i = new Intent(Intent.ACTION_VIEW);\n");
    act.append("                    i.setDataAndType(uri, \"application/vnd.android.package-archive\");\n");
    act.append("                    i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);\n");
    act.append("                    startActivity(i);\n                } catch (Throwable ignored) {}\n");
    act.append("            });\n            return 1;\n        } catch (Throwable ignored) { return 0; }\n    }\n");
    act.append("    @Override public void onRequestPermissionsResult(int reqCode, String[] perms, int[] res) {\n");
    if push { act.append("        if (reqCode == 9204) PushService.refresh(this);\n"); }
    act.append("        if (reqCode >= 9201 && reqCode <= 9204) {\n");
    act.append("            int ok = (res != null && res.length > 0 && res[0] == PackageManager.PERMISSION_GRANTED) ? 1 : 0;\n");
    act.append("            KMobileNativeBridge.nativePermissionResult(reqCode - 9200, ok);\n            if (renderView != null) renderView.refreshFrame();\n        }\n    }\n");
    act.append("    @SuppressWarnings(\"deprecation\")\n    @Override protected void onActivityResult(int reqCode, int resCode, Intent data) {\n");
    act.append("        super.onActivityResult(reqCode, resCode, data);\n");
    act.append("        if (reqCode == 9102) {\n");
    act.append("            if (pendingDocument == null) return;\n");
    act.append("            if (resCode != RESULT_OK || data == null || data.getData() == null ||\n");
    act.append("                    !\"content\".equals(data.getData().getScheme())) { closeDocument(); return; }\n");
    act.append("            java.io.InputStream source = pendingDocument;\n");
    act.append("            pendingDocument = null;\n");
    act.append("            KMobileNativeBridge.writeDocument(this,source,data.getData());\n");
    act.append("            return;\n");
    act.append("        }\n");
    act.append("        if (reqCode == 9101 && pendingMediaReqId > 0) {\n");
    act.append("            boolean portrait = pendingPortrait; pendingPortrait = false; int rid = pendingMediaReqId; pendingMediaReqId = 0;\n");
    act.append("            File camF = pendingCameraFile; pendingCameraFile = null;\n");
    act.append("            int limit = KMobileNativeBridge.nativeMediaLimit();\n");
    act.append("            if (limit > 0) {\n");
    act.append("                if (resCode != RESULT_OK) deliverPickedFile(rid,camF,0,false);\n");
    act.append("                else if (camF != null) deliverPickedFile(rid,camF,camF.length() > 0 && camF.length() <= limit ? 1 : -1,false);\n");
    act.append("                else if (data != null && data.getData() != null) {\n");
    act.append("                    Uri selected = data.getData();\n");
    act.append("                    new Thread(() -> importPickedFile(rid,selected,limit,portrait), \"KMobile import\").start();\n");
    act.append("                } else deliverPickedFile(rid,null,-1,false);\n");
    act.append("                return;\n");
    act.append("            }\n");
    act.append("            if (resCode == RESULT_OK && camF != null && camF.exists() && camF.length() > 0) {\n");
    act.append("                KMobileNativeBridge.nativeMediaResult(rid, 1, camF.getAbsolutePath());\n");
    act.append("                if (renderView != null) renderView.refreshFrame(); return;\n            }\n");
    act.append("            if (resCode != RESULT_OK || data == null) { KMobileNativeBridge.nativeMediaResult(rid, 0, \"\"); if (renderView != null) renderView.refreshFrame(); return; }\n");
    act.append("            try {\n");
    act.append("                Uri uri = data.getData();\n");
    act.append("                if (uri != null) {\n");
    act.append("                    String origName = null;\n");
    act.append("                    try (android.database.Cursor cur = getContentResolver().query(uri, new String[]{android.provider.OpenableColumns.DISPLAY_NAME}, null, null, null)) {\n");
    act.append("                        if (cur != null && cur.moveToFirst()) origName = cur.getString(0);\n                    } catch (Throwable ignored) {}\n");
    act.append("                    if (origName == null || origName.isEmpty()) {\n");
    act.append("                        String mt = getContentResolver().getType(uri);\n");
    act.append("                        String ext = mt != null ? android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mt) : null;\n");
    act.append("                        origName = (ext != null && !ext.isEmpty()) ? (\"file.\" + ext) : \"file.bin\";\n                    }\n");
    act.append("                    String safeName = origName.replaceAll(\"[^a-zA-Z0-9._-]\", \"_\");\n");
    act.append("                    if (safeName.length() > 80) safeName = safeName.substring(safeName.length() - 80);\n");
    act.append("                    File dst = new File(getCacheDir(), \"kmob_pick_\" + rid + \"_\" + safeName);\n");
    act.append("                    try (InputStream in = getContentResolver().openInputStream(uri); FileOutputStream out = new FileOutputStream(dst)) {\n");
    act.append("                        byte[] buf = new byte[8192]; int n; while (in != null && (n = in.read(buf)) > 0) out.write(buf, 0, n);\n                    }\n");
    act.append("                    KMobileNativeBridge.nativeMediaResult(rid, 1, dst.getAbsolutePath());\n");
    act.append("                } else if (data.getExtras() != null && data.getExtras().get(\"data\") instanceof Bitmap) {\n");
    act.append("                    File dst = new File(getCacheDir(), \"kmob_pick_\" + rid + \".jpg\");\n");
    act.append("                    try (FileOutputStream out = new FileOutputStream(dst)) { ((Bitmap) data.getExtras().get(\"data\")).compress(Bitmap.CompressFormat.JPEG, 90, out); }\n");
    act.append("                    KMobileNativeBridge.nativeMediaResult(rid, 1, dst.getAbsolutePath());\n                } else { KMobileNativeBridge.nativeMediaResult(rid, 0, \"\"); }\n");
    act.append("            } catch (Throwable ignored) { KMobileNativeBridge.nativeMediaResult(rid, 0, \"\"); }\n");
    act.append("            if (renderView != null) renderView.refreshFrame();\n        }\n    }\n");
    act.append("    @Override protected void onResume() {\n");
    act.append("        super.onResume(); KMobileNativeBridge.nativeImeEvent(17, android.animation.ValueAnimator.areAnimatorsEnabled() ? \"0\" : \"1\"); KMobileNativeBridge.nativeLifecycle(1); if (renderView != null) renderView.setForeground(true);\n");
    if push { act.append("        PushService.refresh(this);\n"); }
    act.append("        if (pendingInstallApkUri != null && Build.VERSION.SDK_INT >= 26 && getPackageManager().canRequestPackageInstalls()) {\n");
    act.append("            Uri u = pendingInstallApkUri; pendingInstallApkUri = null;\n");
    act.append("            try { Intent i = new Intent(Intent.ACTION_VIEW); i.setDataAndType(u, \"application/vnd.android.package-archive\"); i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(i); } catch (Throwable ignored) {}\n");
    act.append("        }\n    }\n");
    act.append("    @Override protected void onPause() { if (renderView != null) renderView.setForeground(false); KMobileNativeBridge.nativeLifecycle(2); super.onPause(); }\n");
    act.append("    @Override public void onLowMemory() { super.onLowMemory(); KMobileNativeBridge.nativeLifecycle(3); }\n");
    act.append("    @Override public void onBackPressed() { if (KMobileNativeBridge.nativeBackPressed() == 0) super.onBackPressed(); else if (renderView != null) renderView.refreshFrame(); }\n");
    act.append("    @Override protected void onNewIntent(Intent intent) { super.onNewIntent(intent); handleIntent(intent); }\n");
    act.append("    private void handleIntent(Intent intent) {\n");
    act.append("        Uri u = intent != null ? intent.getData() : null;\n");
    act.append("        if (u != null) { KMobileNativeBridge.nativeDeepLink(u.toString()); renderView.refreshFrame(); }\n    }\n");
    act.append("    private static int u16(byte[] b, int o) { return (b[o] & 255) | ((b[o+1] & 255) << 8); }\n");
    act.append("    private static int i32(byte[] b, int o) { return (b[o] & 255) | ((b[o+1] & 255) << 8) | ((b[o+2] & 255) << 16) | ((b[o+3] & 255) << 24); }\n");
    act.append("    private static int rgbaToArgb(int rgba) { return ((rgba & 255) << 24) | ((rgba >>> 8) & 0x00FFFFFF); }\n\n");
    act.append("    private static final class KMobileRenderView extends View implements Choreographer.FrameCallback {\n");
    act.append("        private byte[] frame;\n        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);\n");
    act.append("        private final TextPaint textPaint = new TextPaint(Paint.ANTI_ALIAS_FLAG);\n");
    act.append("        private final RectF tmpRect = new RectF(), tmpDst = new RectF();\n        private final Rect tmpSrc = new Rect(), tmpVis = new Rect();\n        private final Path tmpPath = new Path();\n");
    act.append("        private final ScaleGestureDetector pinch;\n        private float density = 3.0f;\n");
    act.append("        private int safeTopPt = 36, safeBottomPt = 24, frameNo = 0, lastLegacyKbPt = 0, lastDarkBar = -1;\n");
    act.append("        private final float[] tmpRadii = new float[8];\n");
    append_inline_editor(act);
    act.append("        private Object inputSession = new Object();\n");
    act.append("        private BaseInputConnection activeEditor;\n");
    act.append("        private boolean composing;\n");
    act.append("        private boolean deleteKey() {\n");
    act.append("            if (activeEditor == null) {\n");
    act.append("                KMobileNativeBridge.nativeImeEvent(3, null);\n");
    act.append("                requestFrame();\n");
    act.append("                return true;\n");
    act.append("            }\n");
    act.append("            android.text.Editable buf = activeEditor.getEditable();\n");
    act.append("            int start = BaseInputConnection.getComposingSpanStart(buf);\n");
    act.append("            if (composing && start >= 0 && start < buf.length()) {\n");
    act.append("                int end = Character.offsetByCodePoints(buf,buf.length(),-1);\n");
    act.append("                return activeEditor.setComposingText(buf.subSequence(start,end).toString(),1);\n");
    act.append("            }\n");
    act.append("            return activeEditor.deleteSurroundingTextInCodePoints(1,0);\n");
    act.append("        }\n");
    act.append("        private boolean inForeground = true, wantsKeyboard = false, tickScheduled = false, nativeInitialized = false;\n");
    act.append("        KMobileRenderView(Context ctx) {\n            super(ctx);\n");
    act.append("            density = Math.max(1.0f, ctx.getResources().getDisplayMetrics().density);\n");
    act.append("            setFocusable(true); setFocusableInTouchMode(true);\n");
    act.append("            if (Build.VERSION.SDK_INT >= 30) {\n");
    act.append("                setWindowInsetsAnimationCallback(new android.view.WindowInsetsAnimation.Callback(android.view.WindowInsetsAnimation.Callback.DISPATCH_MODE_STOP) {\n");
    act.append("                    @Override public WindowInsets onProgress(WindowInsets insets, java.util.List<android.view.WindowInsetsAnimation> running) {\n");
    act.append("                        android.graphics.Insets ime = insets.getInsets(WindowInsets.Type.ime());\n");
    act.append("                        keyboardInset(Math.round(ime.bottom / density));\n");
    act.append("                        return insets;\n                    }\n                });\n            }\n");
    act.append("            setOnApplyWindowInsetsListener((v, ins) -> {\n");
    act.append("                if (Build.VERSION.SDK_INT >= 30) {\n");
    act.append("                    android.graphics.Insets sys = ins.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());\n");
    act.append("                    android.graphics.Insets ime = ins.getInsets(WindowInsets.Type.ime());\n");
    act.append("                    safeTopPt = Math.round(sys.top / density);\n");
    act.append("                    safeBottomPt = Math.round(sys.bottom / density);\n");
    act.append("                    keyboardInset(Math.round(ime.bottom / density));\n");
    act.append("                } else {\n");
    act.append("                    safeTopPt = Math.round(ins.getSystemWindowInsetTop() / density);\n");
    act.append("                    safeBottomPt = Math.round(ins.getSystemWindowInsetBottom() / density);\n                }\n");
    act.append("                requestFrame(); return ins;\n            });\n");
    act.append("            getViewTreeObserver().addOnGlobalLayoutListener(() -> {\n");
    act.append("                if (Build.VERSION.SDK_INT < 30) {\n");
    act.append("                    getWindowVisibleDisplayFrame(tmpVis);\n");
    act.append("                    int rootH = getRootView().getHeight(); int obs = getHeight() - tmpVis.height();\n");
    act.append("                    int kbPt = (rootH > 0 && obs > (rootH * 15) / 100) ? Math.round(obs / density) : 0;\n");
    act.append("                    if (kbPt != lastLegacyKbPt) { lastLegacyKbPt = kbPt; keyboardInset(kbPt); }\n");
    act.append("                }\n            });\n");
    act.append("            pinch = new ScaleGestureDetector(ctx, new ScaleGestureDetector.SimpleOnScaleGestureListener() {\n");
    act.append("                @Override public boolean onScale(ScaleGestureDetector d) {\n");
    act.append("                    KMobileNativeBridge.nativePinch((int)(d.getFocusX()/density), (int)(d.getFocusY()/density), (int)(d.getScaleFactor()*1000));\n");
    act.append("                    refreshFrame(); return true;\n                }\n            });\n        }\n");
    act.append("        void setForeground(boolean fg) {\n");
    act.append("            inForeground = fg;\n            if (!fg) cancelShow();\n");
    act.append("            if (!fg && tickScheduled) { Choreographer.getInstance().removeFrameCallback(this); tickScheduled = false; }\n");
    act.append("            if (fg) refreshFrame();\n        }\n");
    act.append("        @Override public void doFrame(long frameTimeNanos) {\n");
    act.append("            tickScheduled = false;\n            if (!inForeground) return;\n            frameNo += 1;\n");
    act.append("            KMobileNativeBridge.nativeTick(frameNo, (int)(frameTimeNanos / 1000000L));\n");
    act.append("            refreshFrame();\n        }\n");
    act.append("        // Deliver edits immediately, but share one rendering pass with the animation tick.\n");
    act.append("        private void requestFrame() {\n");
    act.append("            if (!inForeground || tickScheduled || !nativeInitialized) return;\n");
    act.append("            tickScheduled = true;\n");
    act.append("            Choreographer.getInstance().postFrameCallback(this);\n");
    act.append("        }\n");
    act.append("        private int keyboardPt = 0;\n");
    act.append("        private void keyboardInset(int height) {\n");
    act.append("            if (height>0) cancelShow();\n            if (height == keyboardPt) return;\n");
    act.append("            keyboardPt = height;\n");
    act.append("            KMobileNativeBridge.nativeSetKeyboardHeight(height);\n");
    act.append("            requestFrame();\n");
    act.append("        }\n");
    act.append("        // One fallback while Android binds the editor. Never replay or restart input here.\n");
    act.append("        private Runnable pendingShow;\n");
    act.append("        private void cancelShow() {\n");
    act.append("            if (pendingShow!=null) { removeCallbacks(pendingShow); pendingShow=null; }\n");
    act.append("        }\n");
    act.append("        private void showKeyboard() {\n");
    act.append("            cancelShow();\n");
    act.append("            if (!inForeground || !wantsKeyboard) return;\n");
    act.append("            View target=inline!=null ? inline : this;\n");
    act.append("            if (!target.requestFocus() || !hasWindowFocus() || keyboardPt>0) return;\n");
    act.append("            InputMethodManager imm=getContext().getSystemService(InputMethodManager.class);\n");
    act.append("            if (imm==null) return;\n");
    act.append("            pendingShow=() -> {\n");
    act.append("                pendingShow=null;\n");
    act.append("                if (!inForeground || !wantsKeyboard || keyboardPt>0 || !hasWindowFocus() ||\n");
    act.append("                    !target.isAttachedToWindow() || !target.hasFocus() ||\n");
    act.append("                    target!=(inline!=null ? inline : this)) return;\n");
    act.append("                imm.showSoftInput(target,InputMethodManager.SHOW_IMPLICIT);\n");
    act.append("            };\n");
    act.append("            postDelayed(pendingShow,500);\n");
    act.append("            if (target==this && Build.VERSION.SDK_INT>=30 && getWindowInsetsController()!=null) {\n");
    act.append("                getWindowInsetsController().show(WindowInsets.Type.ime());\n");
    act.append("            } else {\n");
    act.append("                imm.showSoftInput(target,InputMethodManager.SHOW_IMPLICIT);\n");
    act.append("            }\n");
    act.append("        }\n");
    act.append("        @Override public void onWindowFocusChanged(boolean focused) {\n");
    act.append("            super.onWindowFocusChanged(focused);\n            if (!focused) cancelShow();\n");
    act.append("            if (focused && wantsKeyboard && keyboardPt == 0) showKeyboard();\n");
    act.append("        }\n");
    act.append("        @Override public boolean onCheckIsTextEditor() { return true; }\n");
    act.append("        @Override public InputConnection onCreateInputConnection(EditorInfo outAttrs) {\n");
    act.append("            if (inline!=null) return null;\n");
    act.append("            final boolean password = KMobileNativeBridge.nativeImeEvent(16,null)==1;\n");
    act.append("            outAttrs.inputType = InputType.TYPE_CLASS_TEXT | (password ? InputType.TYPE_TEXT_VARIATION_PASSWORD | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS : InputType.TYPE_TEXT_FLAG_MULTI_LINE);\n");
    act.append("            outAttrs.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI | (password ? EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING | EditorInfo.IME_ACTION_DONE : EditorInfo.IME_ACTION_SEND);\n");
    act.append("            if (Build.VERSION.SDK_INT >= 25 && KMobileNativeBridge.nativeImeEvent(8,null)==1)\n");
    act.append("                outAttrs.contentMimeTypes=new String[]{\"image/png\",\"image/jpeg\",\"image/webp\",\"image/gif\"};\n");
    act.append("            // Preserve the same field's UTF-16 suffix, never share writable spans with a retired connection.\n");
    act.append("            android.text.Editable previous = password || activeEditor == null ? null : activeEditor.getEditable();\n");
    act.append("            String suffix = previous == null ? \"\" : previous.toString();\n");
    act.append("            int preedit = previous == null || !composing ? -1 : BaseInputConnection.getComposingSpanStart(previous);\n");
    act.append("            outAttrs.initialSelStart = outAttrs.initialSelEnd = suffix.length();\n");
    act.append("            final Object session = new Object();\n");
    act.append("            inputSession = session;\n");
    act.append("            activeEditor = new BaseInputConnection(this, true) {\n");
    act.append("                {\n");
    act.append("                    android.text.Editable buf = getEditable();\n");
    act.append("                    buf.append(suffix);\n");
    act.append("                    android.text.Selection.setSelection(buf,buf.length());\n");
    act.append("                    if (preedit >= 0 && preedit < buf.length()) super.setComposingRegion(preedit,buf.length());\n");
    act.append("                }\n");
    act.append("                @Override public boolean sendKeyEvent(KeyEvent event) {\n");
    act.append("                    if (session != inputSession) return false;\n");
    act.append("                    if (event.getKeyCode() == KeyEvent.KEYCODE_DEL)\n");
    act.append("                        return event.getAction() != KeyEvent.ACTION_DOWN || deleteKey();\n");
    act.append("                    return super.sendKeyEvent(event);\n");
    act.append("                }\n");
    act.append("                @Override public boolean commitContent(android.view.inputmethod.InputContentInfo item, int flags, android.os.Bundle opts) {\n");
    act.append("                    return session==inputSession && receivePicture(item,flags);\n");
    act.append("                }\n");
    act.append("                @Override public boolean setComposingRegion(int start, int end) {\n");
    act.append("                    if (session != inputSession) return false;\n");
    act.append("                    android.text.Editable buf = getEditable();\n");
    act.append("                    int lo = Math.min(start, end), hi = Math.max(start, end);\n");
    act.append("                    if (lo == hi) return finishComposingText();\n");
    act.append("                    if (lo < 0 || hi != buf.length() || hi - lo > 256 || Character.isLowSurrogate(buf.charAt(lo))) return false;\n");
    act.append("                    if (composing) return getComposingSpanStart(buf) == lo && getComposingSpanEnd(buf) == hi;\n");
    act.append("                    // Native owns the document. Only reopen a verified suffix of this connection.\n");
    act.append("                    if (KMobileNativeBridge.nativeImeEvent(7, buf.subSequence(lo, hi).toString()) != 1) return false;\n");
    act.append("                    composing = true;\n");
    act.append("                    return super.setComposingRegion(lo, hi);\n");
    act.append("                }\n");
    act.append("                @Override public boolean commitText(CharSequence text, int newCursorPos) {\n");
    act.append("                    if (session != inputSession) return false;\n");
    act.append("                    if (!super.commitText(text == null ? \"\" : text, 1)) return false;\n");
    act.append("                    composing = false;\n");
    act.append("                    KMobileNativeBridge.nativeImeEvent(1, text == null ? \"\" : text.toString());\n");
    act.append("                    requestFrame();\n");
    act.append("                    return true;\n");
    act.append("                }\n");
    act.append("                @Override public boolean setComposingText(CharSequence text, int newCursorPos) {\n");
    act.append("                    if (session != inputSession) return false;\n");
    act.append("                    if (!super.setComposingText(text == null ? \"\" : text, 1)) return false;\n");
    act.append("                    composing = text != null && text.length() > 0;\n");
    act.append("                    KMobileNativeBridge.nativeImeEvent(2, composing ? text.toString() : \"\");\n");
    act.append("                    requestFrame();\n");
    act.append("                    return true;\n");
    act.append("                }\n");
    act.append("                @Override public boolean finishComposingText() {\n");
    act.append("                    if (session != inputSession) return false;\n");
    act.append("                    super.finishComposingText();\n");
    act.append("                    if (composing) {\n");
    act.append("                        composing = false;\n");
    act.append("                        KMobileNativeBridge.nativeImeEvent(6, null);\n");
    act.append("                        requestFrame();\n");
    act.append("                    }\n");
    act.append("                    return true;\n");
    act.append("                }\n");
    act.append("                // Surrounding deletion excludes the active preedit. A DEL key instead edits it.\n");
    act.append("                private boolean deleteBefore(int before, int after, boolean points) {\n");
    act.append("                    if (session != inputSession || before < 0 || after < 0) return false;\n");
    act.append("                    if (before == 0) return true;\n");
    act.append("                    android.text.Editable buf = getEditable();\n");
    act.append("                    int span = composing ? getComposingSpanStart(buf) : -1;\n");
    act.append("                    int end = span < 0 ? buf.length() : span;\n");
    act.append("                    int count;\n");
    act.append("                    int start;\n");
    act.append("                    if (points) {\n");
    act.append("                        count = Math.min(before,2048);\n");
    act.append("                        int available = Character.codePointCount(buf,0,end);\n");
    act.append("                        start = Character.offsetByCodePoints(buf,end,-Math.min(available,count));\n");
    act.append("                    } else {\n");
    act.append("                        start = Math.max(0,end-before);\n");
    act.append("                        if (start > 0 && Character.isLowSurrogate(buf.charAt(start))) start--;\n");
    act.append("                        count = Math.min(2048, Math.max(0,before-end) + Character.codePointCount(buf,start,end));\n");
    act.append("                    }\n");
    act.append("                    String pending = span < 0 ? null : buf.subSequence(end,buf.length()).toString();\n");
    act.append("                    buf.delete(start,end);\n");
    act.append("                    // Native backspace operates at the tail. Park and restore composition in this callback.\n");
    act.append("                    if (pending != null) KMobileNativeBridge.nativeImeEvent(2,\"\");\n");
    act.append("                    for (int i=0; i<count; i++) KMobileNativeBridge.nativeImeEvent(3,null);\n");
    act.append("                    if (pending != null) KMobileNativeBridge.nativeImeEvent(2,pending);\n");
    act.append("                    requestFrame();\n");
    act.append("                    return true;\n");
    act.append("                }\n");
    act.append("                @Override public boolean deleteSurroundingText(int before, int after) {\n");
    act.append("                    return deleteBefore(before,after,false);\n");
    act.append("                }\n");
    act.append("                @Override public boolean deleteSurroundingTextInCodePoints(int before, int after) {\n");
    act.append("                    return deleteBefore(before,after,true);\n");
    act.append("                }\n");
    act.append("                @Override public boolean performEditorAction(int actionCode) {\n");
    act.append("                    if (session != inputSession) return false;\n");
    act.append("                    finishComposingText();\n");
    act.append("                    getEditable().clear();\n");
    act.append("                    KMobileNativeBridge.nativeImeEvent(actionCode == EditorInfo.IME_ACTION_SEND ? 5 : 4, null);\n");
    act.append("                    requestFrame();\n");
    act.append("                    return true;\n");
    act.append("                }\n");
    act.append("            };\n");
    act.append("            return activeEditor;\n");
    act.append("        }\n");
    act.append("        void refreshFrame() {\n");
    act.append("            int w = Math.max(200, (int)(getWidth() / density));\n");
    act.append("            int h = Math.max(200, (int)(getHeight() / density));\n");
    act.append("            int uiMode = getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;\n");
    act.append("            int dark = uiMode == Configuration.UI_MODE_NIGHT_YES ? 1 : 0;\n");
    act.append("            KMobileNativeBridge.nativeSetViewport(w, h, Math.round(density), safeTopPt, safeBottomPt, dark);\n");
    act.append("            frame = KMobileNativeBridge.nativeRenderFrame();\n");
    act.append("            if (frame != null && frame.length >= 32) {\n");
    act.append("                int flags = u16(frame, 6);\n");
    act.append("                int isDarkF = (flags & 1) != 0 ? 1 : 0;\n");
    act.append("                if (isDarkF != lastDarkBar) {\n                    lastDarkBar = isDarkF;\n                    applySystemBarAppearance(isDarkF == 0);\n                }\n");
    act.append("                boolean wantKb = (flags & 2) != 0;\n                boolean needTick = (flags & 4) != 0;\n");
    act.append("                boolean retained=wantKb && wantsKeyboard && (flags & 8)!=0 && resetInline();\n                if (!retained) syncInline(wantKb && (flags & 8)==0);\n");
    act.append("                // Retire the old connection before restartInput can flush a late edit into the new field.\n");
    act.append("                if (wantKb != wantsKeyboard || (wantKb && (flags & 8) != 0)) { cancelShow(); inputSession = new Object(); activeEditor = null; composing = false; }\n");
    act.append("                if (wantKb && wantsKeyboard && (flags & 8) != 0) {\n");
    act.append("                    InputMethodManager imm = (InputMethodManager) getContext().getSystemService(Context.INPUT_METHOD_SERVICE);\n");
    act.append("                    if (imm != null) imm.restartInput(retained ? inline : this);\n");
    act.append("                }\n");
    act.append("                if (wantKb != wantsKeyboard) {\n");
    act.append("                    wantsKeyboard = wantKb;\n");
    act.append("                    InputMethodManager imm = (InputMethodManager) getContext().getSystemService(Context.INPUT_METHOD_SERVICE);\n");
    act.append("                    if (imm != null) {\n");
    act.append("                        if (wantKb) { imm.restartInput(this); showKeyboard(); }\n");
    act.append("                        else { imm.hideSoftInputFromWindow(getWindowToken(), 0); }\n                    }\n                }\n");
    act.append("                if (needTick) requestFrame();\n            }\n");
    act.append("            invalidate();\n        }\n");
    act.append("        @SuppressWarnings(\"deprecation\")\n        private void applySystemBarAppearance(boolean lightBars) {\n");
    act.append("            try {\n                if (Build.VERSION.SDK_INT >= 30) {\n");
    act.append("                    android.view.WindowInsetsController ctrl = getWindowInsetsController();\n");
    act.append("                    if (ctrl == null && getContext() instanceof Activity) ctrl = ((Activity) getContext()).getWindow().getInsetsController();\n");
    act.append("                    if (ctrl != null) {\n");
    act.append("                        int mask = android.view.WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS | android.view.WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;\n");
    act.append("                        ctrl.setSystemBarsAppearance(lightBars ? mask : 0, mask);\n                    }\n");
    act.append("                } else if (Build.VERSION.SDK_INT >= 23) {\n");
    act.append("                    int vis = getSystemUiVisibility();\n");
    act.append("                    vis = lightBars ? (vis | View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR) : (vis & ~View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);\n");
    act.append("                    setSystemUiVisibility(vis);\n                }\n            } catch (Throwable ignored) {}\n        }\n");
    act.append("        @Override protected void onSizeChanged(int w, int h, int ow, int oh) {\n");
    act.append("            super.onSizeChanged(w, h, ow, oh);\n");
    act.append("            if (!nativeInitialized) { nativeInitialized = true; KMobileNativeBridge.nativeInit(Math.max(200, (int)(w/density)), Math.max(200, (int)(h/density)), Math.round(density)); }\n");
    act.append("            requestApplyInsets(); refreshFrame();\n        }\n");
    act.append("        @Override public boolean onTouchEvent(MotionEvent ev) {\n");
    act.append("            pinch.onTouchEvent(ev);\n            int act = ev.getActionMasked();\n");
    act.append("            int ph = act == MotionEvent.ACTION_DOWN || act == MotionEvent.ACTION_POINTER_DOWN ? 0 : (act == MotionEvent.ACTION_MOVE ? 1 : (act == MotionEvent.ACTION_CANCEL ? 3 : 2));\n");
    act.append("            int idx = ev.getActionIndex();\n            int pid = ev.getPointerId(idx);\n");
    act.append("            if (act==MotionEvent.ACTION_DOWN) {\n");
    act.append("                if (inline!=null) inline.rememberSelection();\n");
    act.append("                int p=editableNode();\n");
    act.append("                editorDown=p>=0 && fieldBounds(p).contains((int)ev.getX(),(int)ev.getY());\n");
    act.append("            }\n");
    act.append("            if (act==MotionEvent.ACTION_CANCEL) editorDown=false;\n");
    act.append("            KMobileNativeBridge.nativeTouch(ph, (int)(ev.getX(idx)/density), (int)(ev.getY(idx)/density), pid);\n");
    act.append("            if (act == MotionEvent.ACTION_UP) {\n");
    act.append("                boolean retry = inline==null && wantsKeyboard && keyboardPt == 0;\n");
    act.append("                refreshFrame();\n");
    act.append("                if (editorDown) openInline(ev.getX(),ev.getY(),ev.getEventTime()-ev.getDownTime()>=android.view.ViewConfiguration.getLongPressTimeout());\n");
    act.append("                editorDown=false;\n");
    act.append("                if (retry && inline==null && wantsKeyboard) showKeyboard();\n");
    act.append("            } else requestFrame();\n");
    act.append("            return true;\n");
    act.append("        }\n");
    act.append("        @Override public boolean onKeyDown(int keyCode, KeyEvent ev) {\n");
    act.append("            if (keyCode == KeyEvent.KEYCODE_DEL) return deleteKey();\n");
    act.append("            int cp = ev.getUnicodeChar();\n");
    act.append("            if (cp > 0) { KMobileNativeBridge.nativeKey(cp, 0); requestFrame(); return true; }\n");
    act.append("            return super.onKeyDown(keyCode, ev);\n        }\n");
    act.append("        @Override protected void onDraw(Canvas canvas) {\n");
    act.append("            byte[] b = frame;\n            if (b == null || b.length < 32 || i32(b, 0) != 0x4B4D4F42) return;\n");
    act.append("            int opCnt = u16(b, 14), semCnt = u16(b, 16), txtLen = i32(b, 20);\n");
    act.append("            int txtBase = 32 + opCnt * 40 + semCnt * 24;\n            if (txtBase + txtLen > b.length) return;\n");
    act.append("            canvas.save(); canvas.scale(density, density);\n");
    act.append("            canvas.drawColor(rgbaToArgb(i32(b, 24)));\n");
    act.append("            int pos = 32;\n");
    act.append("            for (int i = 0; i < opCnt; i++, pos += 40) {\n");
    act.append("                int kind = i32(b, pos);\n");
    act.append("                float x = i32(b, pos+4), y = i32(b, pos+8), w = i32(b, pos+12), h = i32(b, pos+16);\n");
    act.append("                int ra = i32(b, pos+20); float rad = ra & 65535, aux = (ra >>> 16) & 65535;\n");
    act.append("                int fill = i32(b, pos+24), border = i32(b, pos+28), aux2 = i32(b, pos+32), tp = i32(b, pos+36);\n");
    act.append("                int tOff = tp & 65535, tLen = (tp >>> 16) & 65535;\n");
    act.append("                if (kind == 1 || kind == 10) {\n");
    act.append("                    tmpRect.set(x, y, x + w, y + h);\n");
    act.append("                    boolean hasAsym = (aux2 & 0x01000000) != 0;\n");
    act.append("                    boolean hasGrad = (aux2 == 2) && (border & 255) > 0;\n");
    act.append("                    boolean isTri = (aux2 >= 3 && aux2 <= 5);\n");
    act.append("                    if (hasAsym) {\n");
    act.append("                        float r0 = (aux2 & 63), r1 = ((aux2 >>> 6) & 63), r2 = ((aux2 >>> 12) & 63), r3 = ((aux2 >>> 18) & 63);\n");
    act.append("                        tmpRadii[0]=r0; tmpRadii[1]=r0; tmpRadii[2]=r1; tmpRadii[3]=r1; tmpRadii[4]=r2; tmpRadii[5]=r2; tmpRadii[6]=r3; tmpRadii[7]=r3;\n");
    act.append("                        tmpPath.reset(); tmpPath.addRoundRect(tmpRect, tmpRadii, Path.Direction.CW);\n");
    act.append("                    } else if (isTri) {\n");
    act.append("                        tmpPath.reset();\n");
    act.append("                        if (aux2 == 3) { tmpPath.moveTo(x + w, y); tmpPath.lineTo(x, y + h * 0.5f); tmpPath.lineTo(x + w, y + h); }\n");
    act.append("                        else if (aux2 == 4) { tmpPath.moveTo(x, y); tmpPath.lineTo(x + w, y + h * 0.5f); tmpPath.lineTo(x, y + h); }\n");
    act.append("                        else { tmpPath.moveTo(x, y + h); tmpPath.lineTo(x + w * 0.5f, y); tmpPath.lineTo(x + w, y + h); }\n");
    act.append("                        tmpPath.close();\n");
    act.append("                    }\n");
    act.append("                    if ((fill & 255) > 0) {\n");
    act.append("                        paint.setStyle(Paint.Style.FILL);\n");
    act.append("                        if (hasGrad) {\n                            paint.setAlpha(255); paint.setShader(new LinearGradient(x, y, x, y + h, rgbaToArgb(fill), rgbaToArgb(border), Shader.TileMode.CLAMP));\n");
    act.append("                        } else {\n                            paint.setShader(null); paint.setColor(rgbaToArgb(fill));\n                        }\n");
    act.append("                        if (hasAsym || isTri) canvas.drawPath(tmpPath, paint); else canvas.drawRoundRect(tmpRect, rad, rad, paint);\n");
    act.append("                        if (hasGrad) paint.setShader(null);\n                    }\n");
    act.append("                    if (kind == 1 && !hasGrad && !isTri && aux > 0 && (border & 255) > 0) {\n");
    act.append("                        paint.setStyle(Paint.Style.STROKE); paint.setStrokeWidth(aux); paint.setColor(rgbaToArgb(border));\n");
    act.append("                        if (hasAsym) canvas.drawPath(tmpPath, paint); else canvas.drawRoundRect(tmpRect, rad, rad, paint);\n                    }\n");
    act.append("                } else if (kind == 5) {\n");
    act.append("                    if (Build.VERSION.SDK_INT >= 28) {\n");
    act.append("                        paint.setStyle(Paint.Style.FILL); paint.setColor(rgbaToArgb(fill));\n");
    act.append("                        paint.setShadowLayer(aux > 0 ? aux : 8.0f, 0f, 2f, rgbaToArgb(fill));\n");
    act.append("                        tmpRect.set(x, y, x + w, y + h); canvas.drawRoundRect(tmpRect, rad, rad, paint);\n");
    act.append("                        paint.clearShadowLayer();\n");
    act.append("                    } else {\n");
    act.append("                        int argb = rgbaToArgb(fill); int baseA = (argb >>> 24) & 255; int rgb = argb & 0x00FFFFFF;\n");
    act.append("                        float sp = Math.max(2f, (aux > 0 ? aux : 8.0f) * 0.5f); paint.setStyle(Paint.Style.FILL);\n");
    act.append("                        paint.setColor(((baseA / 3) << 24) | rgb); tmpRect.set(x - sp, y - sp + 2f, x + w + sp, y + h + sp + 2f); canvas.drawRoundRect(tmpRect, rad + sp, rad + sp, paint);\n");
    act.append("                        paint.setColor(((baseA / 2) << 24) | rgb); tmpRect.set(x - sp * 0.4f, y - sp * 0.4f + 1f, x + w + sp * 0.4f, y + h + sp * 0.4f + 1f); canvas.drawRoundRect(tmpRect, rad + sp * 0.4f, rad + sp * 0.4f, paint);\n                    }\n");
    act.append("                } else if (kind == 11) {\n");
    act.append("                    Bitmap bmp; synchronized (KMobileNativeBridge.IMAGES) { bmp = KMobileNativeBridge.IMAGES.get((int)aux); }\n");
    act.append("                    if (bmp != null && w > 0 && h > 0) {\n");
    act.append("                        canvas.save(); tmpPath.reset(); tmpRect.set(x, y, x + w, y + h); tmpPath.addRoundRect(tmpRect, rad, rad, Path.Direction.CW); canvas.clipPath(tmpPath);\n");
    act.append("                        // Image ops reserve the unused border word for clockwise quarter turns.\n");
    act.append("                        if (border >= 1 && border <= 3) {\n");
    act.append("                            canvas.rotate(90f * border,x+w/2f,y+h/2f);\n");
    act.append("                            if ((border & 1) != 0) {\n");
    act.append("                                x += (w-h)/2f;\n");
    act.append("                                y += (h-w)/2f;\n");
    act.append("                                float oldW = w; w = h; h = oldW;\n");
    act.append("                            }\n");
    act.append("                        }\n");
    act.append("                        tmpDst.set(x, y, x + w, y + h);\n");
    act.append("                        if (aux2 != 2 && bmp.getWidth() > 0 && bmp.getHeight() > 0) {\n");
    act.append("                            float sx = w / bmp.getWidth(), sy = h / bmp.getHeight();\n");
    act.append("                            float sc = (aux2 == 1) ? Math.min(sx, sy) : Math.max(sx, sy);\n");
    act.append("                            float dw = bmp.getWidth() * sc, dh = bmp.getHeight() * sc;\n");
    act.append("                            tmpDst.set(x + (w - dw) * 0.5f, y + (h - dh) * 0.5f, x + (w + dw) * 0.5f, y + (h + dh) * 0.5f);\n                        }\n");
    act.append("                        paint.setShader(null); paint.setAlpha(255); paint.setFilterBitmap(true);\n");
    act.append("                        tmpSrc.set(0, 0, bmp.getWidth(), bmp.getHeight()); canvas.drawBitmap(bmp, tmpSrc, tmpDst, paint);\n");
    act.append("                        canvas.restore();\n                    }\n");
    act.append("                } else if (kind == 7) {\n");
    act.append("                    if (aux2 > 0 && aux2 < 255) { if (w > 0 && h > 0) canvas.saveLayerAlpha(x, y, x + w, y + h, aux2); else canvas.saveLayerAlpha(null, aux2); } else { canvas.save(); }\n");
    act.append("                } else if (kind == 8) {\n                    canvas.restore();\n");
    act.append("                } else if (kind == 9) {\n");
    act.append("                    if (x != 0 || y != 0) canvas.translate(x, y);\n");
    act.append("                    if (w > 0 && w != 1000) { float sc = w / 1000.0f; canvas.translate(rad, aux); canvas.scale(sc, sc); canvas.translate(-rad, -aux); }\n");
    act.append("                } else if (kind == 2 && tOff >= 0 && tLen > 0 && tOff + tLen <= txtLen) {\n");
    act.append("                    String s = new String(b, txtBase + tOff, tLen, StandardCharsets.UTF_8);\n");
    act.append("                    int wt = aux2 & 1023; int al = (aux2 >>> 10) & 3;\n");
    act.append("                    textPaint.setColor(rgbaToArgb(fill));\n");
    act.append("                    textPaint.setTextSize(aux > 0 ? (aux / 10.0f) : 13.0f);\n");
    act.append("                    if (Build.VERSION.SDK_INT >= 28) {\n                        textPaint.setTypeface(Typeface.create(Typeface.DEFAULT, Math.max(100, Math.min(900, wt)), false));\n");
    act.append("                    } else {\n                        textPaint.setTypeface(wt >= 600 ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);\n                    }\n");
    act.append("                    int maxW = w > 4 ? (int)w : 1000;\n");
    act.append("                    Layout.Alignment la = al == 1 ? Layout.Alignment.ALIGN_CENTER : (al == 2 ? Layout.Alignment.ALIGN_OPPOSITE : Layout.Alignment.ALIGN_NORMAL);\n");
    act.append("                    StaticLayout sl;\n");
    act.append("                    if (Build.VERSION.SDK_INT >= 23) {\n");
    act.append("                        StaticLayout.Builder sb = StaticLayout.Builder.obtain(s, 0, s.length(), textPaint, maxW).setAlignment(la).setIncludePad(false).setLineSpacing(2.0f, 1.15f);\n");
    act.append("                        if ((aux2 & 16384) != 0) sb.setTextDirection(android.text.TextDirectionHeuristics.RTL);\n");
    act.append("                        if ((aux2 & 8192) != 0) sb.setEllipsize(TextUtils.TruncateAt.END).setMaxLines(1);\n");
    act.append("                        sl = sb.build();\n");
    act.append("                    } else {\n");
    act.append("                        CharSequence cs = ((aux2 & 8192) != 0) ? TextUtils.ellipsize(s, textPaint, maxW, TextUtils.TruncateAt.END) : s;\n");
    act.append("                        sl = new StaticLayout(cs, textPaint, maxW, la, 1.15f, 2.0f, false);\n                    }\n");
    act.append("                    float yOff = ((aux2 & 32768) != 0 && h > 4) ? Math.max(0f, (h - sl.getHeight()) * 0.5f) : 0f;\n");
    act.append("                    canvas.save(); canvas.translate(x, y + yOff);\n");
    act.append("                    if (h > 4) canvas.clipRect(0, -yOff, maxW, h - yOff);\n");
    act.append("                    sl.draw(canvas); canvas.restore();\n");
    act.append("                } else if (kind == 3) {\n");
    act.append("                    canvas.save(); tmpPath.reset(); tmpRect.set(x, y, x+w, y+h); tmpPath.addRoundRect(tmpRect, rad, rad, Path.Direction.CW); canvas.clipPath(tmpPath);\n");
    act.append("                } else if (kind == 4) { canvas.restore(); }\n");
    act.append("                else if (kind == 6) {\n");
    act.append("                    paint.setStyle(Paint.Style.STROKE); paint.setStrokeCap(Paint.Cap.ROUND); paint.setStrokeJoin(Paint.Join.ROUND);\n");
    act.append("                    paint.setStrokeWidth(aux > 0 ? aux/10.0f : 1.6f); paint.setColor(rgbaToArgb(fill));\n");
    act.append("                    canvas.drawLine(x, y, w, h, paint);\n");
    act.append("                }\n            }\n            canvas.restore();\n        }\n");
    act.append("        @Override public AccessibilityNodeProvider getAccessibilityNodeProvider() {\n");
    act.append("            return new AccessibilityNodeProvider() {\n");
    act.append("                @SuppressWarnings(\"deprecation\")\n");
    act.append("                @Override public AccessibilityNodeInfo createAccessibilityNodeInfo(int vid) {\n");
    act.append("                    byte[] b = frame;\n");
    act.append("                    if (vid == HOST_VIEW_ID) {\n");
    act.append("                        AccessibilityNodeInfo root = AccessibilityNodeInfo.obtain(KMobileRenderView.this);\n");
    act.append("                        onInitializeAccessibilityNodeInfo(root);\n");
    act.append("                        if (b != null && b.length >= 32 && i32(b, 0) == 0x4B4D4F42) {\n");
    act.append("                            int sc = u16(b, 16); for (int i = 1; i <= sc; i++) root.addChild(KMobileRenderView.this, i);\n");
    act.append("                        }\n                        return root;\n                    }\n");
    act.append("                    if (b == null || b.length < 32 || i32(b, 0) != 0x4B4D4F42) return null;\n");
    act.append("                    int opCnt = u16(b, 14), semCnt = u16(b, 16), txtLen = i32(b, 20);\n");
    act.append("                    int semBase = 32 + opCnt * 40, txtBase = semBase + semCnt * 24;\n");
    act.append("                    if (vid < 1 || vid > semCnt || txtBase + txtLen > b.length) return null;\n");
    act.append("                    int sp = semBase + (vid - 1) * 24;\n");
    act.append("                    int role = i32(b, sp), xy = i32(b, sp + 4), wh = i32(b, sp + 8), idp = i32(b, sp + 12), lbp = i32(b, sp + 16);\n");
    act.append("                    int sx = (short)(xy & 65535), sy = (short)((xy >>> 16) & 65535), sw = wh & 65535, sh = (wh >>> 16) & 65535;\n");
    act.append("                    int ioff = idp & 65535, ilen = (idp >>> 16) & 65535, loff = lbp & 65535, llen = (lbp >>> 16) & 65535;\n");
    act.append("                    AccessibilityNodeInfo info = AccessibilityNodeInfo.obtain(KMobileRenderView.this, vid);\n");
    act.append("                    info.setPackageName(getContext().getPackageName());\n");
    act.append("                    info.setParent(KMobileRenderView.this);\n");
    act.append("                    info.setClassName(role == 1 ? \"android.widget.Button\" : (role == 3 ? \"android.widget.EditText\" : \"android.widget.TextView\"));\n");
    act.append("                    if (ioff >= 0 && ilen > 0 && ioff + ilen <= txtLen) info.setViewIdResourceName(new String(b, txtBase + ioff, ilen, StandardCharsets.UTF_8));\n");
    act.append("                    if (loff >= 0 && llen > 0 && loff + llen <= txtLen) { String lbl = new String(b, txtBase + loff, llen, StandardCharsets.UTF_8); info.setContentDescription(lbl); info.setText(lbl); }\n");
    act.append("                    Rect r = new Rect(Math.round(sx * density), Math.round(sy * density), Math.round((sx + sw) * density), Math.round((sy + sh) * density));\n");
    act.append("                    info.setBoundsInParent(r);\n");
    act.append("                    int[] loc = new int[2]; getLocationOnScreen(loc);\n");
    act.append("                    info.setBoundsInScreen(new Rect(r.left + loc[0], r.top + loc[1], r.right + loc[0], r.bottom + loc[1]));\n");
    act.append("                    info.setVisibleToUser(true); info.setEnabled(true);\n");
    act.append("                    if (role == 1 || role == 2 || role == 3) { info.setClickable(true); info.addAction(AccessibilityNodeInfo.ACTION_CLICK); }\n");
    act.append("                    return info;\n                }\n");
    act.append("                @Override public boolean performAction(int vid, int action, Bundle args) {\n");
    act.append("                    if (action == AccessibilityNodeInfo.ACTION_CLICK && frame != null && frame.length >= 32) {\n");
    act.append("                        int opCnt = u16(frame, 14), semCnt = u16(frame, 16);\n");
    act.append("                        if (vid >= 1 && vid <= semCnt) {\n");
    act.append("                            int sp = 32 + opCnt * 40 + (vid - 1) * 24;\n");
    act.append("                            int xy = i32(frame, sp + 4), wh = i32(frame, sp + 8);\n");
    act.append("                            int cx = (short)(xy & 65535) + (wh & 65535) / 2, cy = (short)((xy >>> 16) & 65535) + ((wh >>> 16) & 65535) / 2;\n");
    act.append("                            boolean reopen = i32(frame,sp)==3 && wantsKeyboard && keyboardPt==0;\n");
    act.append("                            KMobileNativeBridge.nativeTouch(0, cx, cy, 0);\n");
    act.append("                            KMobileNativeBridge.nativeTouch(2, cx, cy, 0);\n");
    act.append("                            refreshFrame();\n");
    act.append("                            if (reopen && wantsKeyboard) showKeyboard();\n");
    act.append("                            return true;\n");
    act.append("                        }\n                    }\n                    return false;\n                }\n            };\n        }\n    }\n}\n");

    // Legacy compatibility Java shims under dev.kense.mobile (preserves old E2E checks & launchers)
    var leg_bridge: u8[>..] = [];
    leg_bridge.append("package dev.kense.mobile;\n\npublic final class KActNativeBridge {\n");
    leg_bridge.append("    static { System.loadLibrary(\"kact_mobile\"); }\n");
    leg_bridge.append("    public static native int nativeInit(int w, int h, int scale);\n");
    leg_bridge.append("    public static native int nativeSetViewport(int w, int h, int scale, int safeTop, int safeBottom, int dark);\n");
    leg_bridge.append("    public static native int nativeTouch(int phase, int x, int y, int pointerId);\n");
    leg_bridge.append("    public static native int nativePinch(int cx, int cy, int scaleMilli);\n");
    leg_bridge.append("    public static native int nativeKey(int codepoint, int backspace);\n");
    leg_bridge.append("    public static native int nativeDeepLink(String url);\n");
    leg_bridge.append("    public static native byte[] nativeRenderFrame();\n}\n");

    var leg_act: u8[>..] = [];
    leg_act.append("package dev.kense.mobile;\n\npublic class KActMobileActivity extends ");
    leg_act.append(pkg_dot); leg_act.append(".KMobileActivity {}\n");

    // Build ABI filter list for app/build.gradle.kts
    var abi_list: u8[>..] = [];
    let mask = mobile_manifest_ctx::clamp_abi_mask(cfg.abi_mask);
    if (mask & mobile_manifest_ctx::ABI_ARM64_V8A) != 0 { abi_list.append("\"arm64-v8a\""); }
    if (mask & mobile_manifest_ctx::ABI_ARMEABI_V7A) != 0 { if abi_list.len > 0 { abi_list.append(", "); } abi_list.append("\"armeabi-v7a\""); }
    if (mask & mobile_manifest_ctx::ABI_X86_64) != 0 { if abi_list.len > 0 { abi_list.append(", "); } abi_list.append("\"x86_64\""); }

    let settings_kts = str(
        "pluginManagement {\n    repositories {\n        google()\n        mavenCentral()\n        gradlePluginPortal()\n    }\n}\n",
        "dependencyResolutionManagement {\n    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)\n    repositories {\n        google()\n        mavenCentral()\n    }\n}\n",
        "rootProject.name = \"", app_name, "\"\ninclude(\":app\")\n"
    );
    let root_gradle = if push {
        "plugins {\n    id(\"com.android.application\") version \"8.7.2\" apply false\n    id(\"com.google.gms.google-services\") version \"4.4.4\" apply false\n}\n"
    } else { "plugins {\n    id(\"com.android.application\") version \"8.7.2\" apply false\n}\n" };
    var app_gradle: u8[>..] = [];
    app_gradle.append("plugins { id(\"com.android.application\")");
    if push { app_gradle.append("\n    id(\"com.google.gms.google-services\")"); }
    app_gradle.append(" }\nandroid {\n");
    if !host_media::stage_asset(project_dir, and_dir, true, app_gradle) { return false; }
    app_gradle.append("    namespace = \""); app_gradle.append(pkg_dot); app_gradle.append("\"\n    compileSdk = "); app_gradle.append(str(target_sdk)[..]); app_gradle.append("\n");
    app_gradle.append("    defaultConfig {\n        applicationId = \""); app_gradle.append(pkg_dot); app_gradle.append("\"\n");
    app_gradle.append("        minSdk = "); app_gradle.append(str(min_sdk)[..]);
    app_gradle.append("\n        targetSdk = "); app_gradle.append(str(target_sdk)[..]);
    app_gradle.append("\n        versionCode = "); app_gradle.append(str(vcode)[..]);
    app_gradle.append("\n        versionName = \""); app_gradle.append(vname); app_gradle.append("\"\n");
    app_gradle.append("        ndk { abiFilters += listOf("); app_gradle.append(abi_list[..]); app_gradle.append(") }\n    }\n");
    app_gradle.append("    compileOptions {\n        sourceCompatibility = JavaVersion.VERSION_17\n        targetCompatibility = JavaVersion.VERSION_17\n    }\n");
    let needs_v1 = mobile_manifest_ctx::needs_apk_v1_signing(min_sdk);
    let has_rel_ks = cfg.release_mode && cfg.keystore_path.len > 0 && cfg.key_alias.len > 0;
    if needs_v1 || has_rel_ks {
        app_gradle.append("    signingConfigs {\n");
        if needs_v1 {
            app_gradle.append("        getByName(\"debug\") {\n            enableV1Signing = true\n            enableV2Signing = true\n        }\n");
        }
        if has_rel_ks {
            var ks_esc: u8[>..] = [];
            var ka_esc: u8[>..] = [];
            mobile_manifest_ctx::escape_kotlin_string(cfg.keystore_path[..], ks_esc);
            mobile_manifest_ctx::escape_kotlin_string(cfg.key_alias[..], ka_esc);
            app_gradle.append("        create(\"release\") {\n");
            app_gradle.append("            storeFile = file(\""); app_gradle.append(ks_esc[..]); app_gradle.append("\")\n");
            app_gradle.append("            storePassword = System.getenv(\"KMOBILE_KEYSTORE_PASS\") ?: \"\"\n");
            app_gradle.append("            keyAlias = \""); app_gradle.append(ka_esc[..]); app_gradle.append("\"\n");
            app_gradle.append("            keyPassword = System.getenv(\"KMOBILE_KEY_PASS\") ?: (System.getenv(\"KMOBILE_KEYSTORE_PASS\") ?: \"\")\n");
            if needs_v1 {
                app_gradle.append("            enableV1Signing = true\n            enableV2Signing = true\n");
            }
            app_gradle.append("        }\n");
        }
        app_gradle.append("    }\n");
        if has_rel_ks {
            app_gradle.append("    buildTypes {\n        getByName(\"release\") { signingConfig = signingConfigs.getByName(\"release\"); isMinifyEnabled = false }\n    }\n");
        }
    }
    app_gradle.append("}\n");
    if push {
        android_push::append_dependencies(app_gradle,push_config);
        let properties = str(and_dir,"/gradle.properties");
        if !file_exists(properties) && !write_file(properties,"android.useAndroidX=true\n") { return false; }
    }

    let ok_main = write_file(str(xml_dir[..], "/network_security_config.xml")[..], net_xml[..]) &&
                  write_file(str(and_dir, "/app/src/main/AndroidManifest.xml")[..], man[..]) &&
                  write_file(str(java_dir[..], "/KMobileFileProvider.java")[..], fp[..]) &&
                  write_file(str(java_dir[..], "/KMobileNativeBridge.java")[..], bridge[..]) &&
                  write_file(str(java_dir[..], "/KMobileActivity.java")[..], act[..]) &&
                  write_file(str(and_dir, "/settings.gradle.kts")[..], settings_kts[..]) &&
                  write_file(str(and_dir, "/build.gradle.kts")[..], root_gradle) &&
                  write_file(str(and_dir, "/app/build.gradle.kts")[..], app_gradle[..]);
    if !ok_main { return false; }
    var sdk_root: u8[>..] = [];
    if resolve_android_sdk_root(sdk_root) {
        let _ = write_file(str(and_dir, "/local.properties")[..], str("sdk.dir=", sdk_root[..], "\n")[..]);
    }
    let _ = write_file(str(legacy_dir[..], "/KActNativeBridge.java")[..], leg_bridge[..]);
    let _ = write_file(str(legacy_dir[..], "/KActMobileActivity.java")[..], leg_act[..]);
    return true;
}

// Build production Android multi-ABI ELF .so + package-isolated Android project + debug/release .apk or .aab.
fn build_android_artifact_ex(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                             app_id: const u8[:], cfg: const AndroidBuildConfig&,
                             out_path: u8[>..]&, log_out: u8[>..]&) -> bool {
    out_path.clear();
    log_out.clear();
    if !mobile_toolchain_ctx::validate_app_name(app_name) {
        log_out.append("invalid app_name");
        return false;
    }
    var pkg_dot: u8[>..] = []; var pkg_dir: u8[>..] = []; var jni_prefix: u8[>..] = [];
    if !mobile_manifest_ctx::bundle_id_to_java_pkg(app_id, pkg_dot, pkg_dir, jni_prefix) {
        log_out.append("invalid Android applicationId (must be reverse-DNS like dev.kense.app)");
        return false;
    }
    if !mobile_manifest_ctx::validate_version_name(cfg.version_name[..]) {
        log_out.append("invalid Android version_name");
        return false;
    }

    var k_bin: u8[>..] = [];
    var k_env: u8[>..] = [];
    if env("K_BIN", k_env) && trim(k_env[..]).len > 0 && file_exists(trim(k_env[..])) {
        k_bin.append(trim(k_env[..]));
    } else if !host_exec::find_bin("k", k_bin) {
        log_out.append("k compiler not found on PATH");
        return false;
    }

    let and_dir = str(project_dir, "/build/mobile/android");
    let jni_dir = str(and_dir[..], "/jni");
    let _ = host_exec::mkdir_all(jni_dir[..]);

    // Step 1: Emit standalone Pure-K C11 + C-ABI header
    let rel_c = "build/mobile/android/jni/kact_app.c";
    let rel_h = "build/mobile/android/jni/kact_app.h";
    let full_c = str(project_dir, "/", rel_c);
    var kargs: u8[>..] = [];
    host_exec::push_arg(kargs, "-c");
    host_exec::push_arg(kargs, "cd \"$1\" && shift && exec \"$@\"");
    host_exec::push_arg(kargs, "--");
    host_exec::push_arg(kargs, project_dir);
    host_exec::push_arg(kargs, k_bin[..]);
    host_exec::push_arg(kargs, "-o"); host_exec::push_arg(kargs, rel_c);
    host_exec::push_arg(kargs, "--standalone");
    host_exec::push_arg(kargs, "--header"); host_exec::push_arg(kargs, rel_h);
    host_exec::push_arg(kargs, "--stack-reserve"); host_exec::push_arg(kargs, "64M");
    if file_exists(str(project_dir, "/k.lock")[..]) { host_exec::push_arg(kargs, "--locked"); }
    if env("K_OFFLINE", k_env) && k_env[..] == "1" { host_exec::push_arg(kargs, "--offline"); }
    host_exec::push_arg(kargs, entry_file);
    var sout: u8[>..] = []; var serr: u8[>..] = [];
    let krc = host_exec::run_bin("/bin/sh", kargs[..], "", sout, serr, 90000);
    if sout.len > 0 { log_out.append(sout[..]); }
    if serr.len > 0 { log_out.append(serr[..]); }
    if krc != 0 || !file_exists(full_c[..]) {
        log_out.append("k --standalone C11 codegen failed");
        return false;
    }

    // Step 2: Emit complete package-isolated Android host project files
    var push_config: u8[>..] = [];
    if !android_push::resolve(pkg_dot[..],cfg.min_sdk,cfg.target_sdk,cfg.perm_notifications,push_config) {
        log_out.append("KMOBILE_FCM_CONFIG requires a matching Android google-services.json, notification permission, min SDK 23 and target SDK 33 or newer");
        return false;
    }
    if !write_android_project_files(project_dir, and_dir[..], app_name, app_id, cfg, pkg_dot[..], pkg_dir[..],push_config[..]) {
        log_out.append("failed writing Android host project files or staging KMOBILE_BUNDLE_FILE (one named file up to 64 MiB)");
        return false;
    }

    // Step 3: Cross-compile requested ABIs (Android NDK Bionic preferred; honest zig cc musl CI-only fallback)
    var ndk_cc_probe: u8[>..] = [];
    let has_ndk = find_ndk_clang_for_abi("arm64-v8a", cfg.min_sdk, ndk_cc_probe);
    var zig_bin: u8[>..] = [];
    let has_zig = host_exec::find_bin("zig", zig_bin);
    if !has_ndk && !has_zig {
        log_out.append("neither ANDROID_NDK_HOME clang nor zig found on PATH; wrote Android Gradle project at build/mobile/android");
        return false;
    }

    let jni_c = str(jni_dir[..], "/kact_jni_bridge.c");
    var hdr_txt: u8[>..] = [];
    let _ = read_file(str(project_dir, "/", rel_h)[..], hdr_txt);
    if !write_jni_bridge_c(jni_c[..], "kact_app.h", hdr_txt[..], pkg_dir[..], jni_prefix[..], !has_ndk) {
        log_out.append("failed writing kact_jni_bridge.c");
        return false;
    }

    let abi_names: const u8[:][3] = ["arm64-v8a", "armeabi-v7a", "x86_64"];
    let abi_bits: i32[3] = [mobile_manifest_ctx::ABI_ARM64_V8A, mobile_manifest_ctx::ABI_ARMEABI_V7A, mobile_manifest_ctx::ABI_X86_64];
    let mask = mobile_manifest_ctx::clamp_abi_mask(cfg.abi_mask);
    var primary_so: u8[>..] = [];
    var built_abis: i32 = 0;

    let compat_dir = str(and_dir[..], "/android_compat");
    let use_compat = has_ndk && cfg.min_sdk < 28;
    if use_compat {
        let _ = write_android_compat_headers(compat_dir[..]);
    }

    for ai in 3 {
        if (mask & abi_bits[ai]) == 0 { continue; }
        let abi = abi_names[ai];
        // When falling back to zig cc without NDK, compile arm64-v8a CI artifact only
        if !has_ndk && abi != "arm64-v8a" { continue; }
        let libs_dir = str(and_dir[..], "/app/src/main/jniLibs/", abi);
        let _ = host_exec::mkdir_all(libs_dir[..]);
        let out_so = str(libs_dir[..], "/libkact_mobile.so");

        var cargs: u8[>..] = [];
        var cc_bin: u8[>..] = [];
        if has_ndk {
            var abi_cc: u8[>..] = [];
            if !find_ndk_clang_for_abi(abi, cfg.min_sdk, abi_cc) {
                log_out.append(str("NDK clang missing for ABI ", abi)[..]);
                return false;
            }
            cc_bin.append(abi_cc[..]);
            host_exec::push_arg(cargs, "-shared");
            host_exec::push_arg(cargs, "-fPIC");
            host_exec::push_arg(cargs, if cfg.release_mode { "-O2" } else { "-O0" });
            host_exec::push_arg(cargs, "-w");
            if use_compat { host_exec::push_arg(cargs, "-I"); host_exec::push_arg(cargs, compat_dir[..]); }
            host_exec::push_arg(cargs, "-I"); host_exec::push_arg(cargs, jni_dir[..]);
            host_exec::push_arg(cargs, full_c[..]);
            host_exec::push_arg(cargs, jni_c[..]);
            host_exec::push_arg(cargs, "-llog");
            host_exec::push_arg(cargs, "-lmediandk");
            host_exec::push_arg(cargs, "-landroid");
            host_exec::push_arg(cargs, "-lm");
            host_exec::push_arg(cargs, "-o"); host_exec::push_arg(cargs, out_so[..]);
        } else {
            cc_bin.append(zig_bin[..]);
            host_exec::push_arg(cargs, "cc");
            host_exec::push_arg(cargs, "-target");
            host_exec::push_arg(cargs, "aarch64-linux-musl");
            host_exec::push_arg(cargs, "-shared");
            host_exec::push_arg(cargs, "-fPIC");
            host_exec::push_arg(cargs, "-O0");
            host_exec::push_arg(cargs, "-w");
            host_exec::push_arg(cargs, "-I"); host_exec::push_arg(cargs, jni_dir[..]);
            host_exec::push_arg(cargs, full_c[..]);
            host_exec::push_arg(cargs, jni_c[..]);
            host_exec::push_arg(cargs, "-lm");
            host_exec::push_arg(cargs, "-o"); host_exec::push_arg(cargs, out_so[..]);
        }
        sout.clear(); serr.clear();
        let crc = host_exec::run_bin(cc_bin[..], cargs[..], "", sout, serr, 240000);
        if sout.len > 0 { log_out.append(sout[..]); }
        if serr.len > 0 { log_out.append(serr[..]); }
        if crc != 0 || !file_exists(out_so[..]) {
            log_out.append(str("Android ", abi, " .so cross-compile failed")[..]);
            return false;
        }
        if primary_so.len == 0 { primary_so.append(out_so[..]); }
        built_abis += 1;
    }

    if built_abis == 0 {
        log_out.append("no Android ABI compiled");
        return false;
    }

    if !cfg.want_apk && !cfg.want_aab {
        out_path.append(primary_so[..]);
        if has_ndk {
            log_out.append(str("built ", built_abis, " Android NDK Bionic ABI(s) + package-isolated Android project (", pkg_dot[..], ")")[..]);
        } else {
            log_out.append(str("built arm64-v8a libkact_mobile.so via zig cc [musl-ci-only; NOT runnable on Bionic Android — set ANDROID_NDK_HOME for real APK] + package-isolated Android project (", pkg_dot[..], ")")[..]);
        }
        return true;
    }

    // Fail-closed: refuse to assemble an APK/AAB from a zig musl-ci-only .so!
    var gradle_bin: u8[>..] = [];
    var aapt2_bin: u8[>..] = [];
    let has_gradle = find_gradle_bin(gradle_bin);
    let has_bt = find_android_build_tool("aapt2", aapt2_bin);
    if !has_ndk || (!has_gradle && !has_bt) {
        out_path.append(primary_so[..]);
        log_out.append("compiled .so + Android project, but real ANDROID_NDK_HOME + ANDROID_HOME/gradle are required for runnable .apk/.aab assembly");
        return false;
    }

    if has_gradle {
        let task = if cfg.want_aab { "bundleRelease" }
                   else if cfg.release_mode { "assembleRelease" }
                   else { "assembleDebug" };
        var sdk_env: u8[>..] = [];
        let _ = resolve_android_sdk_root(sdk_env);
        var gargs: u8[>..] = [];
        host_exec::push_arg(gargs, "-c");
        host_exec::push_arg(gargs, "cd \"$1\" && if [ -n \"$4\" ]; then export ANDROID_HOME=\"$4\"; fi && if [ -z \"${JAVA_HOME:-}\" ] && [ -d /opt/homebrew/opt/openjdk@21 ]; then export JAVA_HOME=/opt/homebrew/opt/openjdk@21; export PATH=\"$JAVA_HOME/bin:$PATH\"; fi && exec \"$2\" \"$3\" --no-daemon --console=plain </dev/null");
        host_exec::push_arg(gargs, "--");
        host_exec::push_arg(gargs, and_dir[..]);
        host_exec::push_arg(gargs, gradle_bin[..]);
        host_exec::push_arg(gargs, task);
        host_exec::push_arg(gargs, sdk_env[..]);
        sout.clear(); serr.clear();
        let grc = host_exec::run_bin("/bin/sh", gargs[..], "", sout, serr, 240000);
        if sout.len > 0 { log_out.append(sout[..]); }
        if serr.len > 0 { log_out.append(serr[..]); }
        var out_art: u8[>..] = [];
        if cfg.want_aab {
            out_art.append(str(and_dir[..], "/app/build/outputs/bundle/release/app-release.aab")[..]);
        } else if cfg.release_mode {
            let signed_rel = str(and_dir[..], "/app/build/outputs/apk/release/app-release.apk");
            if file_exists(signed_rel[..]) {
                out_art.append(signed_rel[..]);
            } else {
                out_art.append(str(and_dir[..], "/app/build/outputs/apk/release/app-release-unsigned.apk")[..]);
            }
        } else {
            out_art.append(str(and_dir[..], "/app/build/outputs/apk/debug/app-debug.apk")[..]);
        }
        if grc == 0 && file_exists(out_art[..]) {
            // Fail-closed apksigner verification on signed APKs when apksigner is installed
            if !cfg.want_aab && (!cfg.release_mode || cfg.keystore_path.len > 0) {
                var signer_bin: u8[>..] = [];
                if find_android_build_tool("apksigner", signer_bin) {
                    let eff_min = mobile_toolchain_ctx::clamp_min_sdk(cfg.min_sdk);
                    var vargs: u8[>..] = [];
                    host_exec::push_arg(vargs, "-c");
                    host_exec::push_arg(vargs, "if [ -z \"${JAVA_HOME:-}\" ] && [ -d /opt/homebrew/opt/openjdk@21 ]; then export JAVA_HOME=/opt/homebrew/opt/openjdk@21; export PATH=\"$JAVA_HOME/bin:$PATH\"; fi && exec \"$1\" verify --verbose --min-sdk-version \"$3\" \"$2\"");
                    host_exec::push_arg(vargs, "--");
                    host_exec::push_arg(vargs, signer_bin[..]);
                    host_exec::push_arg(vargs, out_art[..]);
                    host_exec::push_arg(vargs, str(eff_min)[..]);
                    sout.clear(); serr.clear();
                    if host_exec::run_bin("/bin/sh", vargs[..], "", sout, serr, 15000) != 0 {
                        log_out.append("apksigner verify failed: "); log_out.append(serr[..]);
                        return false;
                    }
                }
            }
            out_path.append(out_art[..]);
            log_out.append(str("assembled & verified Android artifact via gradle ", task)[..]);
            return true;
        }
        return false;
    }

    out_path.append(primary_so[..]);
    log_out.append("built Android NDK .so; install gradle to assemble .apk/.aab");
    return false;
}

// Backwards-compatible wrapper loading `kmobile.kcl` / `kact.kcl` defaults automatically.
fn build_android_artifact(project_dir: const u8[:], entry_file: const u8[:], app_name: const u8[:],
                          app_id: const u8[:], want_apk: bool, out_path: u8[>..]&, log_out: u8[>..]&) -> bool {
    var cfg = AndroidBuildConfig { .. };
    load_android_config_from_project(project_dir, want_apk, cfg);
    return build_android_artifact_ex(project_dir, entry_file, app_name, app_id, cfg, out_path, log_out);
}
