// Infrastructure Layer: Pure-K VirtIO-Input Controller (VirtIO Device ID 18).
// Injects Linux evdev keyboard, absolute pointer, wheel, and Android MT-B multi-touch
// directly into guest VirtIO input rings with <1ms latency (zero TCP/ADB overhead).

namespace virtio_input;

import std;

const VIRTIO_ID_INPUT: u32 = 18;

// Standard Linux evdev event types
const EV_SYN: u16 = 0x00;
const EV_KEY: u16 = 0x01;
const EV_REL: u16 = 0x02;
const EV_ABS: u16 = 0x03;

const SYN_REPORT: u16 = 0x00;
const BTN_LEFT: u16 = 0x110;
const BTN_TOUCH: u16 = 0x14A;
const ABS_X: u16 = 0x00;
const ABS_Y: u16 = 0x01;
const ABS_MT_SLOT: u16 = 0x2F;
const ABS_MT_POSITION_X: u16 = 0x35;
const ABS_MT_POSITION_Y: u16 = 0x36;
const ABS_MT_TRACKING_ID: u16 = 0x39;

const MAX_INPUT_QUEUE: i64 = 256;

struct InputEvent {
    ev_type: u16 = 0,
    code: u16 = 0,
    value: i32 = 0,
}

struct InputQueue {
    events: InputEvent[256] = [InputEvent { .. }; 256],
    head: i64 = 0,
    tail: i64 = 0,
    count: i64 = 0,
    dropped: u64 = 0,
}

fn enqueue(q: InputQueue&, ev_type: u16, code: u16, value: i32) -> bool {
    if q.count >= MAX_INPUT_QUEUE {
        q.dropped += 1;
        return false;
    }
    q.events[q.tail] = InputEvent { ev_type: ev_type, code: code, value: value };
    q.tail = (q.tail + 1) % MAX_INPUT_QUEUE;
    q.count += 1;
    return true;
}

fn dequeue(q: InputQueue&, out: InputEvent&) -> bool {
    if q.count <= 0 { return false; }
    out = q.events[q.head];
    q.head = (q.head + 1) % MAX_INPUT_QUEUE;
    q.count -= 1;
    return true;
}

fn push_key(q: InputQueue&, keycode: u16, pressed: bool) {
    let _ = enqueue(q, EV_KEY, keycode, if pressed { 1 } else { 0 });
    let _ = enqueue(q, EV_SYN, SYN_REPORT, 0);
}

fn push_abs_click(q: InputQueue&, abs_x: i32, abs_y: i32, down: bool) {
    let _ = enqueue(q, EV_ABS, ABS_X, abs_x);
    let _ = enqueue(q, EV_ABS, ABS_Y, abs_y);
    let _ = enqueue(q, EV_KEY, BTN_LEFT, if down { 1 } else { 0 });
    let _ = enqueue(q, EV_SYN, SYN_REPORT, 0);
}

fn push_mt_touch(q: InputQueue&, slot: i32, tracking_id: i32, abs_x: i32, abs_y: i32, active: bool) {
    let _ = enqueue(q, EV_ABS, ABS_MT_SLOT, slot);
    let _ = enqueue(q, EV_ABS, ABS_MT_TRACKING_ID, if active { tracking_id } else { -1 });
    if active {
        let _ = enqueue(q, EV_ABS, ABS_MT_POSITION_X, abs_x);
        let _ = enqueue(q, EV_ABS, ABS_MT_POSITION_Y, abs_y);
    }
    let _ = enqueue(q, EV_KEY, BTN_TOUCH, if active { 1 } else { 0 });
    let _ = enqueue(q, EV_SYN, SYN_REPORT, 0);
}
