// Domain Layer (ZERO I/O): Bounded LRU Image/Texture Cache Policy for KMOB v3 OP_IMAGE.
// Prevents mobile OOM during photo-heavy chat scrolling (e.g. KChat avatars & media feeds).
// All bounds, byte-size arithmetic, and eviction invariants are proved via Native K SMT.

namespace mobile_image_cache_ctx;

import std;

const IMAGE_MAX_SLOTS: i32 = 128;
const IMAGE_MAX_DIM: i32 = 4096;
const IMAGE_MAX_BYTES_PER_IMG: i64 = 16777216; // 16 MiB single image ceiling (e.g. 2048x2048 RGBA)
const IMAGE_MAX_CACHE_BYTES: i64 = 33554432;   // 32 MiB total host texture cache ceiling

const IMAGE_FIT_COVER: i32 = 0;
const IMAGE_FIT_CONTAIN: i32 = 1;
const IMAGE_FIT_STRETCH: i32 = 2;

struct ImageSlot {
    image_id: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
    byte_len: i64 = 0,
    last_used_seq: i64 = 0,
    active: bool = false,
}

struct ImageCachePlan {
    slot_count: i32 = 0,
    used_bytes: i64 = 0,
    next_seq: i64 = 1,
    slots: ImageSlot[..128] = [],
}

// --- Formally Verified Pure Domain Contracts (Native K Builtin SMT) ---

fn is_valid_image_id(id: i32) -> bool
    ensures exact: result == (id >= 1 && id <= 65535)
{
    return id >= 1 && id <= 65535;
}

fn is_valid_fit_mode(mode: i32) -> bool
    ensures exact: result == (mode >= 0 && mode <= 2)
{
    return mode >= 0 && mode <= 2;
}

fn is_valid_image_dims(w: i32, h: i32) -> bool
    ensures exact: result == (w >= 1 && w <= 4096 && h >= 1 && h <= 4096)
{
    return w >= 1 && w <= 4096 && h >= 1 && h <= 4096;
}

fn calc_rgba_bytes(w: i32, h: i32) -> i64
    requires valid_w: w >= 1 && w <= 4096
    requires valid_h: h >= 1 && h <= 4096
    ensures positive: result >= 4
    ensures bounded: result <= 67108864
{
    let w64: i64 = w;
    let h64: i64 = h;
    return w64 * h64 * 4;
}

fn rgba_bytes_from_pixels(pixel_count: i64) -> i64
    requires valid_px: pixel_count >= 1 && pixel_count <= 16777216
    ensures positive: result >= 4
    ensures bounded: result <= 67108864
    ensures aligned4: (result % 4) == 0
{
    return pixel_count * 4;
}

fn is_upload_size_admissible(expected_bytes: i64, provided_bytes: i64) -> bool
    requires valid_exp: expected_bytes >= 4 && expected_bytes <= 67108864
    requires non_neg: provided_bytes >= 0
    ensures exact: result == (expected_bytes <= 16777216 && provided_bytes == expected_bytes)
{
    if expected_bytes > IMAGE_MAX_BYTES_PER_IMG { return false; }
    return provided_bytes == expected_bytes;
}

fn is_upload_admissible(w: i32, h: i32, provided_bytes: i64) -> bool {
    if !is_valid_image_dims(w, h) || provided_bytes < 4 { return false; }
    return is_upload_size_admissible(calc_rgba_bytes(w, h), provided_bytes);
}

fn needs_eviction(curr_slots: i32, curr_bytes: i64, incoming_bytes: i64) -> bool
    requires valid_slots: curr_slots >= 0 && curr_slots <= 128
    requires valid_curr: curr_bytes >= 0 && curr_bytes <= 33554432
    requires valid_in: incoming_bytes >= 4 && incoming_bytes <= 16777216
    ensures slot_cap: curr_slots < 128 || result
    ensures byte_cap: (curr_bytes + incoming_bytes <= 33554432) || result
{
    if curr_slots >= IMAGE_MAX_SLOTS { return true; }
    return curr_bytes + incoming_bytes > IMAGE_MAX_CACHE_BYTES;
}

fn bytes_after_evict(curr_bytes: i64, victim_bytes: i64) -> i64
    requires valid_curr: curr_bytes >= 0 && curr_bytes <= 33554432
    requires valid_victim: victim_bytes >= 0 && victim_bytes <= curr_bytes
    ensures non_neg: result >= 0
    ensures shrinks: result <= curr_bytes
{
    return curr_bytes - victim_bytes;
}

fn bytes_after_insert(curr_bytes: i64, incoming_bytes: i64) -> i64
    requires valid_curr: curr_bytes >= 0 && curr_bytes <= 33554432
    requires valid_in: incoming_bytes >= 4 && incoming_bytes <= 16777216
    requires fits: curr_bytes + incoming_bytes <= 33554432
    ensures bounded: result <= 33554432
    ensures grows: result > curr_bytes
{
    return curr_bytes + incoming_bytes;
}

fn find_lru_victim(cache: const ImageCachePlan&) -> i32 {
    var victim: i32 = -1;
    var best_seq: i64 = 9223372036854775807;
    for i in cache.slots.len {
        if cache.slots[i].active && cache.slots[i].last_used_seq < best_seq {
            best_seq = cache.slots[i].last_used_seq;
            victim = i as! i32;
        }
    }
    return victim;
}

fn plan_upsert_image(cache: ImageCachePlan&, image_id: i32, w: i32, h: i32, provided_bytes: i64, evicted_ids: i32[>..]&) -> bool {
    evicted_ids.clear();
    if !is_valid_image_id(image_id) || !is_valid_image_dims(w, h) || provided_bytes < 0 {
        return false;
    }
    if !is_upload_admissible(w, h, provided_bytes) {
        return false;
    }

    // Update existing slot in-place if image_id already cached
    for i in cache.slots.len {
        if cache.slots[i].active && cache.slots[i].image_id == image_id {
            let old_b = cache.slots[i].byte_len;
            if old_b <= cache.used_bytes {
                cache.used_bytes = cache.used_bytes - old_b;
            } else {
                cache.used_bytes = 0;
            }
            cache.slots[i].active = false;
            if cache.slot_count > 0 { cache.slot_count -= 1; }
            break;
        }
    }

    // Evict LRU slots until both slot count and memory budget fit
    var evict_steps: i32 = 0;
    while evict_steps < IMAGE_MAX_SLOTS && needs_eviction(cache.slot_count, cache.used_bytes, provided_bytes) {
        let vi = find_lru_victim(cache);
        if vi < 0 { break; }
        let vb = cache.slots[vi].byte_len;
        evicted_ids.push(cache.slots[vi].image_id);
        cache.slots[vi].active = false;
        if cache.slot_count > 0 { cache.slot_count -= 1; }
        if vb <= cache.used_bytes {
            cache.used_bytes = bytes_after_evict(cache.used_bytes, vb);
        } else {
            cache.used_bytes = 0;
        }
        evict_steps += 1;
    }

    if cache.slot_count >= IMAGE_MAX_SLOTS || cache.used_bytes + provided_bytes > IMAGE_MAX_CACHE_BYTES {
        return false;
    }

    let seq = cache.next_seq;
    cache.next_seq += 1;
    let entry = ImageSlot {
        image_id: image_id,
        width: w,
        height: h,
        byte_len: provided_bytes,
        last_used_seq: seq,
        active: true,
    };

    for i in cache.slots.len {
        if !cache.slots[i].active {
            cache.slots[i] = entry;
            cache.slot_count += 1;
            cache.used_bytes = bytes_after_insert(cache.used_bytes, provided_bytes);
            return true;
        }
    }
    if cache.slots.len < IMAGE_MAX_SLOTS {
        cache.slots.push(entry);
        cache.slot_count += 1;
        cache.used_bytes = bytes_after_insert(cache.used_bytes, provided_bytes);
        return true;
    }
    return false;
}
