// CBMC Bounded Model Check for src/domain/resource_budget_ctx.k
// Proves absence of signed integer overflow, division-by-zero, and admission invariant violations
// across all symbolic 32-bit/64-bit host snapshots and job claims within realistic physical bounds.

#include <stdint.h>
#include <stdbool.h>

typedef struct {
    int64_t total_ram_mb;
    int64_t reserve_host_ram_mb;
    int64_t max_guest_ram_mb;
    int32_t max_parallel_vms;
    int32_t max_parallel_native;
    int64_t swap_pause_mb;
    int64_t min_free_disk_gb;
} HostBudgetPolicy;

typedef struct {
    int64_t total_ram_mb;
    int64_t used_ram_mb;
    int64_t swap_used_mb;
    int64_t free_disk_gb;
    int32_t active_vms;
    int64_t active_guest_ram_mb;
    int32_t active_native_jobs;
} HostSnapshot;

typedef struct {
    bool is_vm;
    bool vm_already_running;
    bool is_native_compile;
    int64_t ram_mb;
    int32_t cpu_cores;
} JobClaim;

typedef struct {
    bool admitted;
    int32_t reason_code; // 0=ok, 1=invalid, 2=disk, 3=swap, 4=native, 5=vm_cnt, 6=guest_ram, 7=host_ram
    int64_t projected_ram_mb;
    int64_t projected_guest_ram_mb;
} AdmissionVerdict;

// Exact C translation of src/domain/resource_budget_ctx.k:46-102
static void evaluate_admission(const HostBudgetPolicy *pol, const HostSnapshot *snap,
                               const JobClaim *claim, AdmissionVerdict *out) {
    out->admitted = false;
    out->reason_code = 0;
    out->projected_ram_mb = snap->used_ram_mb;
    out->projected_guest_ram_mb = snap->active_guest_ram_mb;

    if (claim->ram_mb < 0 || claim->ram_mb > 131072 || pol->total_ram_mb <= 0 || pol->reserve_host_ram_mb < 0) {
        out->reason_code = 1;
        return;
    }
    if (snap->free_disk_gb < pol->min_free_disk_gb) {
        out->reason_code = 2;
        return;
    }
    if (snap->swap_used_mb >= pol->swap_pause_mb) {
        out->reason_code = 3;
        return;
    }
    if (claim->is_native_compile && snap->active_native_jobs >= pol->max_parallel_native) {
        out->reason_code = 4;
        return;
    }

    int64_t delta_guest_mb = (claim->is_vm && !claim->vm_already_running) ? claim->ram_mb : 0;
    int64_t delta_host_mb  = (claim->is_vm && claim->vm_already_running) ? 0 : claim->ram_mb;

    if (claim->is_vm && !claim->vm_already_running) {
        if (snap->active_vms >= pol->max_parallel_vms) {
            out->reason_code = 5;
            return;
        }
        if (snap->active_guest_ram_mb + delta_guest_mb > pol->max_guest_ram_mb) {
            out->reason_code = 6;
            return;
        }
    }

    int64_t eff_total = (snap->total_ram_mb > 0 && snap->total_ram_mb < pol->total_ram_mb)
                        ? snap->total_ram_mb : pol->total_ram_mb;
    int64_t proj_ram = snap->used_ram_mb + delta_host_mb;
    out->projected_ram_mb = proj_ram;
    out->projected_guest_ram_mb = snap->active_guest_ram_mb + delta_guest_mb;

    if (proj_ram + pol->reserve_host_ram_mb > eff_total) {
        out->reason_code = 7;
        return;
    }

    out->admitted = true;
    out->reason_code = 0;
}

// Exact C translation of src/domain/resource_budget_ctx.k adaptive host policy helpers
static int64_t reserve_host_ram_for_total(int64_t total_ram_mb) {
    if (total_ram_mb <= 8192) return 2048;
    if (total_ram_mb <= 16384) return 3072;
    if (total_ram_mb <= 24576) return 4096;
    if (total_ram_mb <= 32768) return 6144;
    return 8192;
}

static int64_t max_guest_ram_for_total(int64_t total_ram_mb) {
    if (total_ram_mb <= 8192) return total_ram_mb - 2048;
    if (total_ram_mb <= 16384) return total_ram_mb - 6144;
    if (total_ram_mb <= 24576) return total_ram_mb - 8192;
    return total_ram_mb - 12288;
}

static int64_t autofit_vm_ram_mb(int64_t requested_mb, int64_t headroom_mb, int64_t guest_left_mb) {
    int64_t cap = requested_mb;
    if (headroom_mb < cap) cap = headroom_mb;
    if (guest_left_mb < cap) cap = guest_left_mb;
    int64_t aligned = (cap / 256) * 256;
    if (aligned < 512) return 0;
    return aligned;
}

// Exact C translation of src/domain/resource_budget_ctx.k:105-115
static int32_t compute_safe_vm_concurrency(const HostBudgetPolicy *pol, int32_t requested, int64_t avg_vm_ram_mb) {
    int32_t eff = requested;
    if (eff < 1) eff = 1;
    if (eff > pol->max_parallel_vms) eff = pol->max_parallel_vms;
    if (avg_vm_ram_mb > 0) {
        int32_t by_ram = (int32_t)(pol->max_guest_ram_mb / avg_vm_ram_mb);
        if (by_ram < 1) return 1;
        if (eff > by_ram) eff = by_ram;
    }
    return eff;
}

uint32_t nondet_u32(void);
bool nondet_bool(void);

void harness(void) {
    HostBudgetPolicy pol = {
        .total_ram_mb = 32768,
        .reserve_host_ram_mb = 7168,
        .max_guest_ram_mb = 13312,
        .max_parallel_vms = 2,
        .max_parallel_native = 1,
        .swap_pause_mb = 4096,
        .min_free_disk_gb = 30
    };

    // Bounded symbolic generators (zero CPROVER escape hatches):
    // Physical host telemetry bounds: 0..512 GiB RAM, 0..100 TiB disk, 0..64 VMs
    HostSnapshot snap;
    snap.total_ram_mb = (int64_t)(nondet_u32() % 524289u);
    snap.used_ram_mb = (int64_t)(nondet_u32() % 524289u);
    snap.swap_used_mb = (int64_t)(nondet_u32() % 524289u);
    snap.free_disk_gb = (int64_t)(nondet_u32() % 102401u);
    snap.active_vms = (int32_t)(nondet_u32() % 65u);
    snap.active_guest_ram_mb = (int64_t)(nondet_u32() % 524289u);
    snap.active_native_jobs = (int32_t)(nondet_u32() % 65u);

    // Symbolic claim spans [-1024, 262144] MiB to exercise negative and over-limit fail-closed guards
    JobClaim claim;
    claim.is_vm = nondet_bool();
    claim.vm_already_running = nondet_bool();
    claim.is_native_compile = nondet_bool();
    claim.ram_mb = (int64_t)(nondet_u32() % 263169u) - 1024;
    claim.cpu_cores = (int32_t)(nondet_u32() % 65u);

    AdmissionVerdict v;
    evaluate_admission(&pol, &snap, &claim, &v);

    // Cover checks prove every key path is genuinely exercised (non-vacuous)
    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(v.admitted && claim.is_vm && !claim.vm_already_running), "cover: new vm admitted");
    __CPROVER_assert(!(!v.admitted && v.reason_code == 1), "cover: invalid claim rejected");
    __CPROVER_assert(!(!v.admitted && v.reason_code == 3), "cover: swap pressure rejected");
    __CPROVER_assert(!(!v.admitted && v.reason_code == 6), "cover: guest ram limit rejected");
    __CPROVER_assert(!(!v.admitted && v.reason_code == 7), "cover: host ram reserve rejected");

    // R1: Invalid negative/huge RAM claim is NEVER admitted
    __CPROVER_assert(!(claim.ram_mb < 0 || claim.ram_mb > 131072) || !v.admitted,
                     "R1: fail-closed on invalid RAM claim");
    // R2: Admitted job NEVER violates host RAM reserve ceiling
    int64_t eff_total = (snap.total_ram_mb > 0 && snap.total_ram_mb < pol.total_ram_mb)
                        ? snap.total_ram_mb : pol.total_ram_mb;
    __CPROVER_assert(!v.admitted || (v.projected_ram_mb + pol.reserve_host_ram_mb <= eff_total),
                     "R2: host RAM reserve ceiling preserved");
    // R3: New VM admission NEVER exceeds max_parallel_vms or max_guest_ram_mb
    __CPROVER_assert(!(v.admitted && claim.is_vm && !claim.vm_already_running) ||
                     (snap.active_vms < pol.max_parallel_vms && v.projected_guest_ram_mb <= pol.max_guest_ram_mb),
                     "R3: new VM respects parallel and guest RAM limits");
    // R4: Swap pressure or low disk NEVER admits a job
    __CPROVER_assert(!(snap.swap_used_mb >= pol.swap_pause_mb || snap.free_disk_gb < pol.min_free_disk_gb) || !v.admitted,
                     "R4: swap pressure and disk floor block admission");

    // R5: Safe concurrency clamping always stays within [1, max_parallel_vms] and fits guest RAM
    int32_t req_c = (int32_t)(nondet_u32() % 37u) - 4;
    int64_t vm_mb = (int64_t)(nondet_u32() % 32769u);
    int32_t safe_c = compute_safe_vm_concurrency(&pol, req_c, vm_mb);
    __CPROVER_assert(safe_c >= 1 && safe_c <= pol.max_parallel_vms,
                     "R5: safe VM concurrency bounded in [1, max_parallel_vms]");

    // R6: Adaptive host RAM policy never starves 8-16 GiB hosts or overflows up to 512 GiB
    int64_t host_ram = 4096 + (int64_t)(nondet_u32() % 520193u);
    int64_t ad_res = reserve_host_ram_for_total(host_ram);
    int64_t ad_gst = max_guest_ram_for_total(host_ram);
    __CPROVER_assert(ad_res >= 2048 && ad_res <= 8192 && ad_res < host_ram && ad_gst >= 2048 && ad_gst < host_ram,
                     "R6: adaptive host reserve and guest ceiling strictly bounded below host RAM");

    // R7: Autofit RAM never exceeds requested, headroom, or guest budget
    int64_t af_req = 256 + (int64_t)(nondet_u32() % 65281u);
    int64_t af_hd = (int64_t)(nondet_u32() % 524289u);
    int64_t af_gl = (int64_t)(nondet_u32() % 524289u);
    int64_t af_out = autofit_vm_ram_mb(af_req, af_hd, af_gl);
    __CPROVER_assert(af_out == 0 || (af_out >= 512 && af_out <= af_req && af_out <= af_hd && af_out <= af_gl),
                     "R7: autofit RAM bounded and safe");
}
