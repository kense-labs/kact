K ?= k
PYTHON ?= python3
SOURCES := $(wildcard src/*.k src/domain/*.k src/infrastructure/*.k src/application/*.k src/interfaces/*.k)

.PHONY: all lock audit ui-console site bundle-k3s bundle test test-dev test-local-build e2e-k3s e2e-local-build integration verify verify-dev verify-local-build
all: lock audit build/kact

ui-console:
	node ui/build.mjs --console

site:
	$(PYTHON) docs/site/build.py --out build/site --check

bundle-k3s:
	bash scripts/bundle_k3s.sh

bundle: build/kact bundle-k3s

lock:
	@if "$(K)" help 2>&1 | grep -Eq '^[[:space:]]+lock([[:space:]]|$$)'; then "$(K)" lock; fi

audit:
	@if "$(K)" help 2>&1 | grep -Eq '^[[:space:]]+audit([[:space:]]|$$)'; then "$(K)" audit; fi

verify:
	$(PYTHON) verification/verify.py

verify-dev:
	bash tests/verify_dev_tla.sh

verify-local-build:
	bash tests/verify_local_build_tla.sh
	bash tests/verify_local_build_bmc.sh

build:
	mkdir -p build

build/%: %.k $(SOURCES) | build
	$(K) build $< -O2 -o $@

test-dev: lock audit build/kact
	$(K) build tests/test_kcl_domain.k -o build/test_kcl_domain
	build/test_kcl_domain
	$(K) build tests/test_dev_engine.k -o build/test_dev_engine
	build/test_dev_engine

test-local-build: lock audit build/kact
	$(K) build tests/test_local_build.k -O2 -o build/test_local_build
	@TMP_DB=$$(mktemp -u /tmp/kact-lb-unit-XXXXXX.db); KACT_BUILD_DB="$$TMP_DB" build/test_local_build; rc=$$?; rm -f "$$TMP_DB" "$$TMP_DB-wal" "$$TMP_DB-shm"; exit $$rc

e2e-k3s: build/kact
	bash tests/run_k3s_dev_e2e.sh

e2e-local-build: build/kact
	bash tests/run_local_build_e2e.sh

test: test-dev test-local-build build/test_phase2 build/test_phase5_servers build/test_unit_full
	build/test_phase2
	build/test_phase5_servers
	build/test_unit_full
	$(PYTHON) tests/test_cli.py

integration: test build/test_phase3 build/test_phase4
	build/test_phase3
	build/test_phase4
	$(PYTHON) tests/e2e_harness.py --suite cmd
	$(PYTHON) tests/e2e_harness.py --suite dryrun
	$(PYTHON) tests/e2e_harness.py --suite host
	$(PYTHON) tests/e2e_harness.py --suite advanced
	$(PYTHON) tests/e2e_harness.py --suite events --filter workflow --jobs 3
	$(PYTHON) tests/e2e_harness.py --suite events --filter matrix --jobs 2
