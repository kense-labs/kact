# Verification at 5fcfe40

**Four scheduler invariants passed at both sizes. CBMC verified exact byte
equality up to 32 bytes.** No counterexample arose in the original checks.
The five deliberately faulty variants all failed their intended checks.
The user approved this scope before the rules were frozen.

## Reproduce

Run `make verify` with both `84eb9e7` and `93142c9` in the Git history.
The runner pins both complete source files to `93142c9`. It also compares
the scheduler and comparator through the ends of their files byte for byte
with the original `84eb9e7` model baseline. The KRun migration shifted the
scheduler by one line and a new helper shifted the comparator by twenty
lines. The model anchors and escape-hatch checks retain the original baseline.
It downloads [dmoka/skills at d1006e1](https://github.com/dmoka/skills/tree/d1006e14b02b3aa8ea2c4e7532eeeb6db1b41ede)
and checksum-verified tla2tools 1.7.4 under `build/`. The first run needs
network access. No daemon or workflow fixtures are required.

Use Python 3, Git, Bash, Perl, curl, Java 11+ (tested on 21), K with its C
toolchain and CBMC 6.11.0. Set `JAVA` to a Java executable if needed. Place
`cbmc` on PATH or use the bundled copy from Kani 0.68.0. Tested on macOS arm64
with K v0.2.2-1-gad64ed9-dirty. Generated C is compiler-specific. Unexpected
output or a missing verdict stops verification. The [run record](results.txt)
contains the verdicts. Full CBMC logs are generated under `.bmc/`.

## Parallel stage

[Stage.tla](../specs/tla/Stage.tla) models a single coordinator and two
matrix jobs. The first enables fail-fast and the second disables it.
The scheduler scans tasks in job order. Workers can post in any order.
Every launch consumes a slot until the coordinator takes that result,
including time spent waiting in the queue.

| Configuration | Items per job | Stage cap | Job cap | Generated | Distinct | Queue left | Depth |
|---|---:|---:|---:|---:|---:|---:|---:|
| Stage | 3 | 3 | 2 | 28,590 | 9,712 | 0 | 25 |
| Larger | 4 | 4 | 3 | 568,700 | 175,155 | 0 | 33 |

Both configurations allow concurrent siblings, a pending sibling and
competition for the last stage slot. TLC reached all five actions with
deadlock checking enabled. Each mutation below was run separately on Stage.

| Invariant | Outcome | Source in runner.k | Mutation in Stage.tla causing VIOLATION |
|---|---|---|---|
| StageLimit · outstanding tasks stay within the stage cap | sync | 2188–2202 | 28 · allow launch at the cap |
| JobLimit · each job stays within its own cap | sync | 2191–2196 | 27 · admit a sibling at the cap |
| NoLateLaunch · no pending sibling starts after processing a fail-fast failure | sync | 2235–2245 | 65 · leave the sibling pending |
| FailureSticks · a processed failure survives later results | sync | 2232–2258 | 61 · check for a nonexistent status |

**Abstraction.** The coordinator alone reads and changes its counters and
task states. The model derives counts from running entries at dispatch
boundaries. Posting cannot change eligibility. An immediate post can be
ordered after bookkeeping because the coordinator cannot receive until it
finishes dispatch. Posts during the cancellation scan commute with its
private writes. The FIFO stores task IDs. Choosing the outcome at receipt
covers all four possible replies, including cancellations, without modeling
the worker internals. Every launched worker is assumed to start, return
one valid message and join successfully. Early error replies follow the
same post transition (runner.k lines 1981, 2066, 2075, 2084 and 2110).

These are finite safety checks. They exclude global interrupts, corrupted
messages, resource exhaustion and nested sequential execution. They do not
prove fairness, active cancellation latency, runtime queue correctness,
physical thread counts or behavior for arbitrary job sizes. A worker can
finish before the coordinator processes its failure. The fail-fast rule
starts at processing time.

## Signature comparison

[Rule R1](bmc-rules.md) · **VERIFIED** in 44.8 s · 5/5 covers reached.
The XOR mutant was caught in 41.6 s. Frozen SHA-256
`c45ab3e10d5c2da7834eec9b8d75558592ec0942da624b0a5540df0c6fbe79d9`.

[The extractor](../bmc/extract.py) compiles the existing K test entry
point with inlining level zero and bounds-check elimination disabled.
It takes the actual C function generated for `src/crypto.k:180–185`,
its slice declaration and checked-index macro. The [harness](../bmc/comparison.c)
turns runtime traps into assertions and omits compiler prediction and
alignment hints. It calls the extracted function on two independently
symbolic buffers. Successful allocation is required for nonempty slices.
All lengths 0 through 32 are reachable by byte remainder modulo 33. The
unwind limit of 33 includes the exit check of every loop.

The independent oracle compares lengths and each byte. Coverage includes
entry, unequal lengths, empty inputs, a matching 32-byte pair and differing
contents at equal length. The runner interprets the five intentionally
false cover assertions as reachability witnesses. The mutant replaces the
accumulating OR with XOR in the generated header. Two identical differences
can then cancel. Only R1 failed beyond the cover probes. The script checks
that the header is restored.

This checks functional equality of the extracted C with the stated ABI
assumptions. Timing, cryptographic strength, the compiler, longer inputs,
the local container runtime and the rest of kact are outside the proof. Neither escape-hatch
scan reported a weakening. No production files changed.

---

## Dev Orchestrator & Local Cross-Platform Build Verification (`make verify-dev` / `make verify-local-build`)

In addition to the original `Stage.tla` and `src/crypto.k` proofs above, `kact` maintains **7 additional code-anchored TLA+ specifications (30 invariants, 0 escape hatches)** and **2 additional CBMC 6.11.0 bounded model checks (12 covers, 10 rules, 2/2 planted mutants caught)** covering the KCL dev loop, 32 GiB host memory budget guard, 6-arch wave scheduler, 3-layer CoW Git VM-as-Code, and 3-stage release barrier:

| Spec / CBMC Target | Command | Scope | Invariants / Rules | Mutants Killed |
|---|---|---|---|---|
| `specs/tla/DevReconcileLoop.tla` | `make verify-dev` | Dirty gen tracking, `fall_back_on`, Live Update vs full rebuild, disable | 4 | 4/4 |
| `specs/tla/ResourceDagAndDisable.tla` | `make verify-dev` | Upstream/downstream DAG gating, disabled dep blocking, `kact ci` verdict | 3 | 3/3 |
| `specs/tla/ControlPlaneCasAndCleanup.tla` | `make verify-dev` | SQLite WAL command queue at-most-once, Port-Forward validity, 0-orphan teardown | 4 | 4/4 |
| `specs/tla/VmLeaseAndBudget.tla` | `make verify-local-build` | 32 GiB guest RAM cap (`<= 13 GiB`), `<= 2` parallel VMs, 0 orphan `swtpm`/PID, `ejectSafe` | 5 | 5/5 |
| `specs/tla/ReleaseTwoPhaseGate.tla` | `make verify-local-build` | No update feed before 6-arch binary verification, macOS notarization & commit match | 4 | 4/4 |
| `specs/tla/WaveSchedulerDag.tla` | `make verify-local-build` | Cross-compile DAG dependency order, wave concurrency cap, upstream failure skip | 4 | 4/4 |
| `specs/tla/VmAsCodeCoW.tla` | `make verify-local-build` | Lease-protected L2 reset, RO L0/L1 backing chain, cache preservation, Windows 403 export block | 6 | 6/6 |
| `bmc/build_budget.c` (CBMC 6.11.0) | `make verify-local-build` | Pressure-aware 32 GiB RAM / host reserve / swap / disk admission arithmetic (`resource_budget_ctx.k`) | 6 covers / 5 rules | 1/1 (R2 reserve mutant) |
| `bmc/vm_iac_policy.c` (CBMC 6.11.0) | `make verify-local-build` | Windows `local-licensed-iso` export block, reset lease guard, CoW diff minimality (`vm_spec_ctx.k`) | 6 covers / 5 rules | 1/1 (V1 compliance mutant) |
