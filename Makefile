# serialize.py: the tests and the analyzer. PYTHON_FLOOR (CPython 3.11, the
# oldest release supported), PYTHON (the newest stable CPython) and MYPY (mypy,
# run under the floor) are the pins make/python-toolchain.mk builds into dist/
# (make dist-python) whenever dist/ holds them; the environment or the command
# line overrides. The package and its tests use the standard library only, so
# any CPython 3.11 or newer runs them; with no dist/ and nothing set, both
# interpreters are python3 from PATH and mypy is the floor's own module.
#
#   make dist-python && make test
#   make test PYTHON_FLOOR=python3.11 PYTHON=python3.15 MYPY="python3.11 -m mypy"

include make/python-toolchain.mk
include make/ci.mk
include make/release.mk
.DEFAULT_GOAL := test

PYTHON_FLOOR ?= python3
PYTHON ?= python3
MYPY ?= $(PYTHON_FLOOR) -m mypy

include make/roadmap.mk

.PHONY: test test-floor test-current mypy negative-control conformance docs-check docs-check-negative-control
test: test-floor test-current mypy negative-control

need = @if [ -z "$($(1))" ]; then echo "make $@ REFUSES: $(1) is unset; name the interpreter: make $@ $(1)=/path/to/it"; exit 1; fi

# Every test under one interpreter, isolated (-I): tests/run.py puts src/ and
# tests/ on sys.path and refuses a run that discovers no test.
test-floor:
	$(call need,PYTHON_FLOOR)
	$(PYTHON_FLOOR) -I tests/run.py

test-current:
	$(call need,PYTHON)
	$(PYTHON) -I tests/run.py

# The family corpus at the nightly root SERIALIZE_CORPUS_DIR names, under the
# floor: the same conformance test the nightly runs against upstream main.
conformance:
	$(call need,PYTHON_FLOOR)
	SERIALIZE_CORPUS_DIR="$(SERIALIZE_CORPUS_DIR)" $(PYTHON_FLOOR) -I tests/run.py test_conformance.ConformanceTest.test_corpus

# The package and its tests, strict, at the floor's language version.
mypy:
	$(call need,MYPY)
	MYPYPATH=src $(MYPY) --strict --python-version 3.11 --cache-dir build/mypy-cache src/serialize tests

# The corpus runner over a root with no vectors must go red by that name: a
# runner that ran nothing is never green.
negative-control:
	$(call need,PYTHON_FLOOR)
	@rm -rf build/negative-control && mkdir -p build/negative-control/empty
	@if SERIALIZE_CORPUS_DIR=build/negative-control/empty $(PYTHON_FLOOR) -I tests/run.py test_conformance.ConformanceTest.test_corpus > build/negative-control/log 2>&1; then \
		cat build/negative-control/log; echo "NEGATIVE CONTROL FAILED: the corpus test passed over a root with no vectors"; exit 1; fi
	@grep -q "is missing or empty" build/negative-control/log || \
		{ cat build/negative-control/log; echo "NEGATIVE CONTROL FAILED: the empty corpus root went red, but not by name"; exit 1; }
	@echo "negative control: a corpus root with no vectors turns the corpus test red, by name"

# The docs: every python block of README.md and DESIGN.md runs clean under the
# floor, and every relative link resolves.
docs-check:
	$(call need,PYTHON_FLOOR)
	$(PYTHON_FLOOR) -I tests/docs_check.py README.md DESIGN.md

# A broken example planted in a copy of README.md must turn docs-check red, by
# the planted example's name.
docs-check-negative-control:
	$(call need,PYTHON_FLOOR)
	@rm -rf build/negative-control/docs && mkdir -p build/negative-control/docs
	@cp README.md build/negative-control/docs/README-broken.md
	@printf '\n```python\nraise RuntimeError("planted-broken-example")\n```\n' >> build/negative-control/docs/README-broken.md
	@if $(PYTHON_FLOOR) -I tests/docs_check.py build/negative-control/docs/README-broken.md > build/negative-control/docs/log 2>&1; then \
		cat build/negative-control/docs/log; echo "NEGATIVE CONTROL FAILED: docs-check passed over a copy with a broken example"; exit 1; fi
	@grep -q "planted-broken-example" build/negative-control/docs/log || \
		{ cat build/negative-control/docs/log; echo "NEGATIVE CONTROL FAILED: docs-check went red, but not by the planted example"; exit 1; }
	@echo "negative control: a broken python example turns docs-check red, by name"

include make/fuzz.mk
