// Presentation Layer: Pure-K KMobile Studio & Sideload Store UI State Model.

namespace studio_model;

import std;
import kboot_ddd;
import src.domain.mobile.device;
import src.presentation.mobile.kui_mobile_runtime;

const THEME_LIGHT: i32 = 0;
const THEME_DARK: i32 = 1;
const LOCALE_ZH: i32 = 0;
const LOCALE_EN: i32 = 1;

const ACT_NONE: i64 = 0;
const ACT_TOGGLE_THEME: i64 = 10;
const ACT_TOGGLE_LOCALE: i64 = 11;
const ACT_DISMISS_TOAST: i64 = 12;

const ACT_MOBILE_ROTATE: i64 = 200;
const ACT_MOBILE_THEME: i64 = 201;
const ACT_MOBILE_KEYBOARD: i64 = 202;
const ACT_MOBILE_RELOAD: i64 = 203;
const ACT_MOBILE_TAP: i64 = 204;
const ACT_MOBILE_SWIPE_UP: i64 = 205;
const ACT_MOBILE_SWIPE_LEFT: i64 = 206;
const ACT_MOBILE_PINCH_IN: i64 = 207;
const ACT_MOBILE_PINCH_RESET: i64 = 208;
const ACT_MOBILE_PROBE_HOST: i64 = 209;
const ACT_MOBILE_TOGGLE_LIVE: i64 = 210;
const ACT_MOBILE_BUILD_IOS: i64 = 211;
const ACT_MOBILE_BUILD_AND: i64 = 212;
const ACT_MOBILE_DOCTOR: i64 = 213;
const ACT_MOBILE_TOGGLE_WATCH: i64 = 214;
const ACT_MOBILE_SIDELOAD_REFRESH: i64 = 215;

const ACT_MOBILE_DEVICE_BASE: i64 = 300;
const ACT_MOBILE_INSPECTOR_TAB_BASE: i64 = 320;
const ACT_MOBILE_HOST_BOOT_BASE: i64 = 340;
const ACT_MOBILE_SIDELOAD_INSTALL_BASE: i64 = 360;
const ACT_MOBILE_SIDELOAD_PAIR_BASE: i64 = 380;

struct StudioModel {
    theme: i32 = 1,          // THEME_DARK default
    locale: i32 = 0,         // LOCALE_ZH default
    repo_dir: u8[..255] = ".",
    checkpoint: i64 = 1,
    pending_cmd: u8[..63] = "",
    pending_arg: u8[..127] = "",
    toast_msg: u8[..127] = "",
    mobile: kui_mobile_runtime::MobileAppSession = kui_mobile_runtime::MobileAppSession { .. },
}

fn apply_action(m: StudioModel&, action: i64) -> bool {
    if action == ACT_NONE { return false; }
    if action == ACT_TOGGLE_THEME {
        m.theme = if m.theme == THEME_DARK { THEME_LIGHT } else { THEME_DARK };
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_TOGGLE_LOCALE {
        m.locale = if m.locale == LOCALE_EN { LOCALE_ZH } else { LOCALE_EN };
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_DISMISS_TOAST {
        m.toast_msg = "";
        return true;
    }
    if action == ACT_MOBILE_ROTATE {
        m.mobile.orientation = if m.mobile.orientation == mobile_device_ctx::ORIENT_PORTRAIT {
            mobile_device_ctx::ORIENT_LANDSCAPE
        } else {
            mobile_device_ctx::ORIENT_PORTRAIT
        };
        kui_mobile_runtime::push_gesture_event(
            m.mobile, "rotate", 0, 0, 0, 0, 1000,
            if m.mobile.orientation == mobile_device_ctx::ORIENT_LANDSCAPE { "rotate landscape" } else { "rotate portrait" },
        );
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_THEME {
        m.mobile.dark_mode = !m.mobile.dark_mode;
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_KEYBOARD {
        m.mobile.keyboard_open = !m.mobile.keyboard_open;
        kui_mobile_runtime::push_gesture_event(
            m.mobile, "key", 0, 0, 0, 0, 1000,
            if m.mobile.keyboard_open { "keyboard opened" } else { "keyboard dismissed" },
        );
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_RELOAD {
        kui_mobile_runtime::dispatch_hot_reload(m.mobile);
        m.pending_cmd = kboot_ddd::clip("mobile.reload", 63);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_TAP {
        kui_mobile_runtime::dispatch_touch_tap(m.mobile, 196, 420);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_SWIPE_UP {
        kui_mobile_runtime::dispatch_touch_swipe(m.mobile, 196, 620, 196, 280, 10);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_SWIPE_LEFT {
        kui_mobile_runtime::dispatch_touch_swipe(m.mobile, 320, 420, 80, 420, 8);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_PINCH_IN {
        kui_mobile_runtime::dispatch_touch_pinch(m.mobile, 196, 260, 1350);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_PINCH_RESET {
        kui_mobile_runtime::dispatch_touch_pinch(m.mobile, 196, 260, 1000);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_PROBE_HOST {
        m.pending_cmd = kboot_ddd::clip("mobile.probe_host", 63);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_TOGGLE_LIVE {
        m.mobile.live_user_mode = !m.mobile.live_user_mode;
        m.pending_cmd = kboot_ddd::clip("mobile.toggle_live", 63);
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_BUILD_IOS {
        m.pending_cmd = kboot_ddd::clip("mobile.build_ios", 63);
        m.mobile.inspector_tab = 1;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_BUILD_AND {
        m.pending_cmd = kboot_ddd::clip("mobile.build_android", 63);
        m.mobile.inspector_tab = 1;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_DOCTOR {
        m.pending_cmd = kboot_ddd::clip("mobile.doctor", 63);
        m.mobile.inspector_tab = 2;
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_TOGGLE_WATCH {
        m.mobile.watch_enabled = !m.mobile.watch_enabled;
        kui_mobile_runtime::push_device_log(m.mobile, if m.mobile.watch_enabled { "[watch] file watcher enabled" } else { "[watch] file watcher paused" });
        m.checkpoint += 1;
        return true;
    }
    if action == ACT_MOBILE_SIDELOAD_REFRESH {
        m.pending_cmd = kboot_ddd::clip("mobile.sideload_refresh", 63);
        m.mobile.inspector_tab = 3;
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_MOBILE_INSPECTOR_TAB_BASE && action < ACT_MOBILE_INSPECTOR_TAB_BASE + 4 {
        m.mobile.inspector_tab = (action - ACT_MOBILE_INSPECTOR_TAB_BASE) as! i32;
        if m.mobile.inspector_tab == 2 && m.mobile.doctor_json.len == 0 {
            m.pending_cmd = kboot_ddd::clip("mobile.doctor", 63);
        } else if m.mobile.inspector_tab == 3 && m.mobile.sideload_apps.len == 0 {
            m.pending_cmd = kboot_ddd::clip("mobile.sideload_refresh", 63);
        }
        m.checkpoint += 1;
        return true;
    }
    if action >= ACT_MOBILE_SIDELOAD_INSTALL_BASE && action < ACT_MOBILE_SIDELOAD_INSTALL_BASE + 16 {
        let si = (action - ACT_MOBILE_SIDELOAD_INSTALL_BASE) as! i32;
        if si >= 0 && si < (m.mobile.sideload_apps.len as! i32) {
            m.pending_cmd = kboot_ddd::clip("mobile.sideload_install", 63);
            m.pending_arg = kboot_ddd::clip(m.mobile.sideload_apps[si].id[..], 127);
            m.mobile.inspector_tab = 3;
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_MOBILE_SIDELOAD_PAIR_BASE && action < ACT_MOBILE_SIDELOAD_PAIR_BASE + 16 {
        let pi = (action - ACT_MOBILE_SIDELOAD_PAIR_BASE) as! i32;
        if pi >= 0 && pi < (m.mobile.sideload_apps.len as! i32) {
            m.mobile.sideload_status_msg = kboot_ddd::clip(str("Pairing target: ", m.mobile.sideload_apps[pi].name[..])[..], 127);
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_MOBILE_HOST_BOOT_BASE && action < ACT_MOBILE_HOST_BOOT_BASE + 16 {
        let hi = (action - ACT_MOBILE_HOST_BOOT_BASE) as! i32;
        if hi >= 0 && hi < (m.mobile.host_devices.len as! i32) {
            m.pending_cmd = kboot_ddd::clip("mobile.host_boot", 63);
            m.pending_arg = kboot_ddd::clip(m.mobile.host_devices[hi].udid[..], 127);
            m.mobile.inspector_tab = 1;
            m.checkpoint += 1;
            return true;
        }
        return false;
    }
    if action >= ACT_MOBILE_DEVICE_BASE && action < ACT_MOBILE_DEVICE_BASE + mobile_device_ctx::DEVICE_COUNT {
        let didx = (action - ACT_MOBILE_DEVICE_BASE) as! i32;
        m.mobile.device_idx = mobile_device_ctx::clamp_device_idx(didx);
        let dp = mobile_device_ctx::profile_for(m.mobile.device_idx);
        kui_mobile_runtime::push_gesture_event(m.mobile, "device", 0, 0, 0, 0, 1000, str("device -> ", dp.slug[..])[..]);
        kui_mobile_runtime::refresh_kui_frame(m.mobile);
        m.checkpoint += 1;
        return true;
    }
    return false;
}
