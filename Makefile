K ?= k
K_BUILD_FLAGS ?= --locked
PYTHON ?= python3
# Ensure Homebrew tools (cmake/ninja) are visible in non-interactive shells without churning k-gfx cache keys.
ifneq ($(wildcard /opt/homebrew/bin/cmake),)
export PATH := /opt/homebrew/bin:$(PATH)
endif
# The macOS Java launcher can exist without a registered JDK; scope JDK 21 strictly to TLA+ targets.
ifneq ($(wildcard /opt/homebrew/opt/openjdk@21/bin/java),)
JDK21_PREFIX := PATH="/opt/homebrew/opt/openjdk@21/bin:$$PATH"
else
JDK21_PREFIX :=
endif
UNAME_S := $(shell uname -s)
CC ?= cc
SOURCES := $(wildcard src/*.k src/domain/*.k src/domain/*/*.k src/domain/*/*/*.k src/infrastructure/*.k src/infrastructure/*/*.k src/infrastructure/*/*/*.k src/infrastructure/mobile/host/*.inc src/application/*.k src/application/*/*.k src/application/*/*/*.k src/presentation/*.k src/presentation/*/*.k src/presentation/*/*/*.k src/interfaces/*.k)
ifeq ($(UNAME_S),Darwin)
HV_SHIM_LIB := build/libkact_hv.dylib
else
HV_SHIM_LIB := build/libkact_hv.so
endif

.PHONY: all hv-shim guest-agent lock audit site bundle-k3s bundle test test-dev test-local-build test-kgpui test-unified e2e-agent e2e-unified-mcp e2e-k3s e2e-local-build e2e-mobile integration verify verify-zero-qemu verify-native verify-hypervisor-tla verify-mobile-tla verify-fleet-tla verify-dev verify-local-build verify-agent verify-admission ga-gate
all: lock audit $(HV_SHIM_LIB) build/kact

site:
	$(PYTHON) docs/site/build.py --out build/site --check

bundle-k3s:
	bash scripts/bundle_k3s.sh

bundle: build/kact bundle-k3s

lock:
	$(K) lock --offline --locked

audit:
	$(K) audit

verify-native:
	$(K) verify src/domain/workspace_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/git_diff_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/krun_dockerfile_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/resource_budget_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/vm_fsm_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/release_policy_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/dashboard_nav_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/agent_session_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/gate_plan_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/split_diff_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/runner_match_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/vm_spec_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/session_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/scheduler_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/kcl_ctx.k --solver builtin --no-cache --stats
	$(K) verify src/domain/mobile_studio_ctx.k --solver builtin --no-cache --stats
	@for f in src/domain/hypervisor/*.k src/domain/mobile/*.k src/domain/mobile/simulator/policy.k src/domain/fleet/*.k src/domain/test_loop/*.k; do \
		echo "k verify $$f --solver builtin --no-cache --stats"; \
		$(K) verify "$$f" --solver builtin --no-cache --stats; \
	done

verify-hypervisor-tla:
	$(JDK21_PREFIX) bash tests/hypervisor/verify_tla.sh

verify-mobile-tla:
	$(JDK21_PREFIX) bash tests/mobile/verify_tla.sh

verify-fleet-tla:
	$(JDK21_PREFIX) bash tests/verify_fleet_tla.sh

verify-zero-qemu:
	$(PYTHON) -B tests/check_zero_qemu.py

verify: verify-zero-qemu verify-native verify-stack
	$(JDK21_PREFIX) $(PYTHON) verification/verify.py

verify-dev:
	$(JDK21_PREFIX) bash tests/verify_dev_tla.sh

verify-admission:
	$(PYTHON) verification/check_build_sql.py
	$(JDK21_PREFIX) $(PYTHON) verification/check_admission.py

verify-local-build: verify-admission
	$(JDK21_PREFIX) bash tests/verify_local_build_tla.sh
	bash tests/verify_local_build_bmc.sh

verify-agent:
	$(JDK21_PREFIX) bash tests/verify_agent_tla.sh

build:
	mkdir -p build

build/kact_hv_abi.c: src/infrastructure/hypervisor/abi_gen.k src/infrastructure/hypervisor/hv_abi_darwin.k src/infrastructure/hypervisor/hv_abi_linux.k src/infrastructure/hypervisor/hv_abi_win.k | build
	@set -eu; tmp=$$(mktemp "$@.XXXXXX"); trap 'rm -f "$$tmp"' EXIT; \
	$(K) run src/infrastructure/hypervisor/abi_gen.k > "$$tmp"; \
	test -s "$$tmp"; mv -f "$$tmp" "$@"

build/libkact_hv.dylib: build/kact_hv_abi.c | build
	$(CC) -shared -fPIC -O2 -pthread build/kact_hv_abi.c -framework Hypervisor -lm -o $@

build/libkact_hv.so: build/kact_hv_abi.c | build
	$(CC) -shared -fPIC -O2 -pthread build/kact_hv_abi.c -lm -o $@

hv-shim: $(HV_SHIM_LIB)

build/kact_guest_agent_abi.c: agent/guest_agent_abi_gen.k | build
	@set -eu; tmp=$$(mktemp "$@.XXXXXX"); trap 'rm -f "$$tmp"' EXIT; \
	$(K) run agent/guest_agent_abi_gen.k > "$$tmp"; \
	test -s "$$tmp"; mv -f "$$tmp" "$@"

guest-agent: build/kact_guest_agent_abi.c agent/guest_agent.k | build
	$(K) -o build/kact_guest_agent.c --standalone -O2 agent/guest_agent.k
	zig cc -target aarch64-linux-musl -static -O2 -pthread build/kact_guest_agent.c build/kact_guest_agent_abi.c -lm -o build/kact-guest-agent-linux-arm64

build/%: %.k $(SOURCES) k.kcl k.lock | build
	$(K) build $(K_BUILD_FLAGS) $< -O2 -o $@
ifeq ($(UNAME_S),Darwin)
	@if [ "$@" = "build/kact" ] && [ -f entitlements/hypervisor.entitlements ]; then \
		codesign --sign - --entitlements entitlements/hypervisor.entitlements --force $@; \
	fi
endif

test-dev: lock audit build/kact
	$(K) build $(K_BUILD_FLAGS) tests/test_kcl_domain.k -o build/test_kcl_domain
	build/test_kcl_domain
	$(K) build $(K_BUILD_FLAGS) tests/test_dev_engine.k -o build/test_dev_engine
	build/test_dev_engine

test-local-build: lock audit build/kact
	$(K) build $(K_BUILD_FLAGS) tests/test_local_build.k -O2 -o build/test_local_build
	build/test_local_build
	$(K) build $(K_BUILD_FLAGS) tests/test_git_diff.k -O2 -o build/test_git_diff
	build/test_git_diff

.PHONY: e2e-stack e2e-diff
e2e-stack: build/kact
	$(PYTHON) -B tests/stack_platform_e2e.py

e2e-diff: build/kact
	node tests/e2e_diff_unified.mjs

e2e-k3s: build/kact
	bash tests/run_k3s_dev_e2e.sh

e2e-local-build: build/kact
	bash tests/run_local_build_e2e.sh

test-kgpui: lock audit build/kact
	$(K) build $(K_BUILD_FLAGS) tests/test_kgpui_dashboard.k -o build/test_kgpui_dashboard
	build/test_kgpui_dashboard
	$(K) build $(K_BUILD_FLAGS) tests/test_kgpui_gpu_smoke.k -o build/test_kgpui_gpu_smoke
	build/test_kgpui_gpu_smoke

test-unified: lock audit $(HV_SHIM_LIB) build/kact
	$(K) build $(K_BUILD_FLAGS) tests/test_unified_fleet_and_ring.k -o build/test_unified_fleet_and_ring
	build/test_unified_fleet_and_ring

e2e-agent: build/kact
	$(PYTHON) -B tests/test_agent_mcp_e2e.py

e2e-unified-mcp: $(HV_SHIM_LIB) build/kact
	$(PYTHON) -B tests/test_unified_mcp_e2e.py

e2e-mobile: build/kact
	$(PYTHON) -B tests/test_mobile_studio_e2e.py

test: test-dev test-local-build test-kgpui test-unified build/test_phase2 build/test_phase5_servers build/test_unit_full
	build/test_phase2
	build/test_phase5_servers
	build/test_unit_full
	$(PYTHON) tests/test_cli.py
	$(PYTHON) -B tests/test_agent_mcp_e2e.py
	$(PYTHON) -B tests/test_unified_mcp_e2e.py

integration: test build/test_phase3 build/test_phase4
	build/test_phase3
	build/test_phase4
	$(PYTHON) tests/e2e_harness.py --suite cmd
	$(PYTHON) tests/e2e_harness.py --suite dryrun
	$(PYTHON) tests/e2e_harness.py --suite host
	$(PYTHON) tests/e2e_harness.py --suite advanced
	$(PYTHON) tests/e2e_harness.py --suite events --filter workflow --jobs 3
	$(PYTHON) tests/e2e_harness.py --suite events --filter matrix --jobs 2

.PHONY: verify-stack
verify-stack:
	$(JDK21_PREFIX) $(PYTHON) verification/stack/check.py

ga-gate: all verify-zero-qemu verify-native verify-hypervisor-tla verify-mobile-tla verify-fleet-tla verify-admission verify-stack test site
