// CBMC Bounded Model Check for src/domain/vm_spec_ctx.k
// Proves compliance red line, lease-safe overlay reset, 3-layer CoW diff minimality,
// and absence of UB/overflow across all symbolic VM spec, lock, and local state combinations.

#include <stdint.h>
#include <stdbool.h>

enum {
    DIFF_IN_SYNC = 0,
    DIFF_LOCK_STALE = 1,
    DIFF_BUILD_LAYER1 = 2,
    DIFF_BUILD_FULL = 3,
    DIFF_MISSING_VM = 4
};

enum {
    OS_LINUX = 0,
    OS_WINDOWS = 1
};

enum {
    BASE_CLOUDIMG = 0,
    BASE_LICENSED_ISO = 1
};

enum {
    STATE_STOPPED = 0,
    STATE_READY = 1,
    STATE_RUNNING = 2,
    STATE_BUSY = 3
};

typedef struct {
    int32_t action;
    bool needs_layer0;
    bool needs_layer1;
    bool lock_drifted;
} VmDiffResult;

// Exact C mirror of src/domain/vm_spec_ctx.k:can_export_box
static bool can_export_box(int32_t os_kind, int32_t base_kind, bool has_name) {
    if (os_kind == OS_WINDOWS) return false;
    if (base_kind == BASE_LICENSED_ISO) return false;
    return has_name;
}

// Exact C mirror of src/domain/vm_spec_ctx.k:can_reset_overlay
static bool can_reset_overlay(int32_t active_leases, int32_t vm_state) {
    if (active_leases > 0) return false;
    if (vm_state == STATE_RUNNING || vm_state == STATE_BUSY) return false;
    return true;
}

// Exact C mirror of src/domain/vm_spec_ctx.k:compute_diff
static void compute_diff(uint32_t spec_os, uint32_t spec_tools,
                         bool has_lock, uint32_t lock_os, uint32_t lock_tools,
                         bool local_exists, uint32_t local_os, uint32_t local_tools,
                         VmDiffResult *r) {
    bool lock_ok = has_lock && (lock_os == spec_os) && (lock_tools == spec_tools) && (spec_tools != 0u);
    r->lock_drifted = !lock_ok;

    if (!local_exists) {
        r->action = DIFF_MISSING_VM;
        r->needs_layer0 = true;
        r->needs_layer1 = true;
        return;
    }

    bool l0_match = (local_os != 0u) && (local_os == spec_os);
    bool l1_match = (local_tools != 0u) && (local_tools == spec_tools);

    if (!l0_match) {
        r->action = DIFF_BUILD_FULL;
        r->needs_layer0 = true;
        r->needs_layer1 = true;
        return;
    }
    if (!l1_match) {
        r->action = DIFF_BUILD_LAYER1;
        r->needs_layer0 = false;
        r->needs_layer1 = true;
        return;
    }
    if (r->lock_drifted) {
        r->action = DIFF_LOCK_STALE;
        r->needs_layer0 = false;
        r->needs_layer1 = false;
        return;
    }
    r->action = DIFF_IN_SYNC;
    r->needs_layer0 = false;
    r->needs_layer1 = false;
}

uint32_t nondet_u32(void);
bool nondet_bool(void);

void harness(void) {
    // Bounded symbolic inputs (0 CPROVER escape hatches)
    int32_t os_kind = (int32_t)(nondet_u32() % 2u);
    int32_t base_kind = (int32_t)(nondet_u32() % 2u);
    bool has_name = nondet_bool();

    int32_t active_leases = (int32_t)(nondet_u32() % 8u);
    int32_t vm_state = (int32_t)(nondet_u32() % 4u);

    uint32_t spec_os = (nondet_u32() % 4u) + 1u;
    uint32_t spec_tools = (nondet_u32() % 4u) + 1u;
    bool has_lock = nondet_bool();
    uint32_t lock_os = nondet_u32() % 5u;
    uint32_t lock_tools = nondet_u32() % 5u;
    bool local_exists = nondet_bool();
    uint32_t local_os = nondet_u32() % 5u;
    uint32_t local_tools = nondet_u32() % 5u;

    bool exportable = can_export_box(os_kind, base_kind, has_name);
    bool resettable = can_reset_overlay(active_leases, vm_state);
    VmDiffResult d;
    compute_diff(spec_os, spec_tools, has_lock, lock_os, lock_tools,
                 local_exists, local_os, local_tools, &d);

    // Cover checks prove every key path is non-vacuously reached
    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!exportable, "cover: linux cloudimg exportable");
    __CPROVER_assert(!(d.action == DIFF_IN_SYNC), "cover: diff in sync");
    __CPROVER_assert(!(d.action == DIFF_LOCK_STALE), "cover: diff lock stale");
    __CPROVER_assert(!(d.action == DIFF_BUILD_LAYER1), "cover: fast layer1 rebuild");
    __CPROVER_assert(!(d.action == DIFF_BUILD_FULL), "cover: full layer0+1 rebuild");

    // V1: Windows or local-licensed-iso is NEVER exportable as a shared box
    __CPROVER_assert(!(os_kind == OS_WINDOWS || base_kind == BASE_LICENSED_ISO) || !exportable,
                     "V1: licensed or Windows VM never exported");

    // V2: Active lease or running/busy VM NEVER permits overlay reset
    __CPROVER_assert(!(active_leases > 0 || vm_state == STATE_RUNNING || vm_state == STATE_BUSY) || !resettable,
                     "V2: leased or live VM refuses overlay reset");

    // V3: Fast Layer 1 rebuild NEVER invalidates Layer 0 when Layer 0 hash matches
    __CPROVER_assert(!(local_exists && local_os == spec_os && local_tools != spec_tools) ||
                     (d.action == DIFF_BUILD_LAYER1 && !d.needs_layer0 && d.needs_layer1),
                     "V3: L1-only drift never rebuilds L0");

    // V4: DIFF_IN_SYNC strictly guarantees local L0, local L1, and lock all match spec
    __CPROVER_assert(!(d.action == DIFF_IN_SYNC) ||
                     (local_exists && local_os == spec_os && local_tools == spec_tools &&
                      has_lock && lock_os == spec_os && lock_tools == spec_tools &&
                      !d.needs_layer0 && !d.needs_layer1 && !d.lock_drifted),
                     "V4: in-sync requires exact L0, L1, and lock match");

    // V5: Missing local VM always requires full L0+L1 materialization
    __CPROVER_assert(local_exists || (d.action == DIFF_MISSING_VM && d.needs_layer0 && d.needs_layer1),
                     "V5: missing VM triggers full materialization");
}
