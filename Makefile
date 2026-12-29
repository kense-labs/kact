K ?= k
K_BUILD_FLAGS ?= --locked
PYTHON ?= python3
# The macOS Java launcher can exist without a registered JDK.
ifneq ($(wildcard /opt/homebrew/opt/openjdk@21/bin/java),)
verify verify-stack: export PATH := /opt/homebrew/opt/openjdk@21/bin:$(PATH)
endif
SOURCES := $(wildcard src/*.k src/domain/*.k src/infrastructure/*.k src/application/*.k src/presentation/*.k src/interfaces/*.k)

.PHONY: all lock audit site bundle-k3s bundle test test-dev test-local-build test-kgpui e2e-agent e2e-k3s e2e-local-build integration verify verify-zero-qemu verify-native verify-dev verify-local-build verify-agent verify-admission
all: lock audit build/kact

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

verify-zero-qemu:
	$(PYTHON) -B tests/check_zero_qemu.py

verify: verify-zero-qemu verify-native verify-stack
	$(PYTHON) verification/verify.py

verify-dev:
	bash tests/verify_dev_tla.sh

verify-admission:
	$(PYTHON) verification/check_build_sql.py
	$(PYTHON) verification/check_admission.py

verify-local-build: verify-admission
	bash tests/verify_local_build_tla.sh
	bash tests/verify_local_build_bmc.sh

verify-agent:
	bash tests/verify_agent_tla.sh

build:
	mkdir -p build

build/%: %.k $(SOURCES) k.kcl k.lock | build
	$(K) build $(K_BUILD_FLAGS) $< -O2 -o $@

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

e2e-agent: build/kact
	$(PYTHON) -B tests/test_agent_mcp_e2e.py

test: test-dev test-local-build test-kgpui build/test_phase2 build/test_phase5_servers build/test_unit_full
	build/test_phase2
	build/test_phase5_servers
	build/test_unit_full
	$(PYTHON) tests/test_cli.py
	$(PYTHON) -B tests/test_agent_mcp_e2e.py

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
	$(PYTHON) verification/stack/check.py
