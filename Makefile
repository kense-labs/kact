K ?= k
PYTHON ?= python3
SOURCES := $(wildcard src/*.k)

.PHONY: all test integration verify
all: build/kact

verify:
	$(PYTHON) verification/verify.py

build:
	mkdir -p build

build/%: %.k $(SOURCES) | build
	$(K) build $< -o $@

test: build/kact build/test_phase2 build/test_phase5_servers build/test_unit_full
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
