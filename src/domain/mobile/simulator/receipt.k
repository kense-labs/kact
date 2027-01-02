// Domain Layer (ZERO I/O): deterministic receipt construction for the Pure-K
// app-level Android and iOS simulator. The receipt is derived from the command
// and final logical frame, so CI replay does not depend on official simulators.

namespace mobile_simulator_receipt_ctx;

import std;
import src.domain.mobile.replay;

fn build_replay_trace(platform: const u8[:], device_slug: const u8[:],
                      tap_x: i32, tap_y: i32, pinch_milli: i32, keyboard: bool,
                      frames: i32, swipe_x1: i32, swipe_y1: i32,
                      swipe_x2: i32, swipe_y2: i32, deep_link: const u8[:],
                      landscape: bool, frame_no: i64, timestamp_ms: i64,
                      frame_hash: i64, trace: mobile_replay_ctx::ReplayTrace&) {
    mobile_replay_ctx::clear_trace(trace);
    var seq: i64 = 1;
    let start_arg = str(platform, "/", device_slug);
    mobile_replay_ctx::append_event(
        trace, seq, 0, 0, "simulator.start", start_arg[..], true, frame_hash,
    );
    seq += 1;

    if landscape {
        mobile_replay_ctx::append_event(
            trace, seq, 0, 0, "mobile.rotate", "landscape", true, frame_hash,
        );
        seq += 1;
    }
    if deep_link.len > 0 {
        mobile_replay_ctx::append_event(
            trace, seq, 0, 0, "mobile.deep_link", deep_link, true, frame_hash,
        );
        seq += 1;
    }
    if keyboard {
        mobile_replay_ctx::append_event(
            trace, seq, 0, 0, "mobile.keyboard", "open", true, frame_hash,
        );
        seq += 1;
    }
    if tap_x >= 0 && tap_y >= 0 {
        let tap_arg = str(tap_x, ",", tap_y);
        mobile_replay_ctx::append_event(
            trace, seq, 0, 0, "mobile.touch.tap", tap_arg[..], true, frame_hash,
        );
        seq += 1;
    }
    if pinch_milli > 0 {
        let pinch_arg = str(pinch_milli);
        mobile_replay_ctx::append_event(
            trace, seq, 0, 0, "mobile.touch.pinch", pinch_arg[..], true, frame_hash,
        );
        seq += 1;
    }
    if swipe_x1 >= 0 && swipe_y1 >= 0 && swipe_x2 >= 0 && swipe_y2 >= 0 {
        let swipe_arg = str(swipe_x1, ",", swipe_y1, ",", swipe_x2, ",", swipe_y2);
        mobile_replay_ctx::append_event(
            trace, seq, 0, 0, "mobile.touch.swipe", swipe_arg[..], true, frame_hash,
        );
        seq += 1;
    }

    let frame_arg = str(frames);
    mobile_replay_ctx::append_event(
        trace, seq, 0, timestamp_ms, "mobile.frame.step", frame_arg[..], true, frame_hash,
    );
    seq += 1;
    let completion_arg = str(frame_no, "/", timestamp_ms);
    mobile_replay_ctx::append_event(
        trace, seq, 0, timestamp_ms, "simulator.complete", completion_arg[..], true, frame_hash,
    );
}
