# make/python-toolchain.mk: the pinned toolchain. Included by the Makefile
# before its fallbacks.
#
# TWO INTERPRETERS AND ONE ANALYZER, all built or installed into dist/
# (gitignored), none of them found on PATH:
#
#   PYTHON_FLOOR  CPython 3.11.18, the oldest release supported (the newest
#                 3.11.x), built from the python.org source tarball
#   PYTHON        CPython 3.15.2, the newest stable release at pin time,
#                 built the same way
#   MYPY          mypy 1.18.2, installed into the floor interpreter from the
#                 hash-locked list make/python-mypy.lock, offline, with pip
#                 --require-hashes
#
# Each tarball is checked against the sha256 python.org publishes for it
# before anything is unpacked, and any other sha256 is refused by name. The
# build is ./configure && make, no optimization flags, and needs only a C
# compiler and the zlib headers: the package uses struct, math and sys, none of
# which needs an optional system library.
#
# When dist/ holds a pin, the Makefile's PYTHON_FLOOR, PYTHON and MYPY default
# to it; an explicit value on the command line or in the environment still
# wins, and without dist/ the Makefile falls back to python3 from PATH (a
# contributor's machine). CI never takes the fallback: .github/actions/python
# installs these releases with actions/setup-python and names them in the
# environment first, and make ci-check refuses a workflow that runs the tests
# without it.
#
# actions/setup-python has no 3.11.18 for macOS: the newest 3.11 it offers there
# is PYTHON_FLOOR_MACOS_VERSION, so that is the floor of the macOS jobs.
PYTHON_FLOOR_VERSION   := 3.11.18
PYTHON_FLOOR_MACOS_VERSION := 3.11.9
PYTHON_CURRENT_VERSION := 3.15.2
PYTHON_SHA256_3.11.18  := 5f62711b12470fd435f83f1451c1b1ef4a179aebc715c716874b0967567d814e
PYTHON_SHA256_3.15.2   := f74e1db0eabd651cd01e4e2a00201bd41866abe74869ab716f9bf33cbbaa0943
PYTHON_VERSIONS        := $(PYTHON_FLOOR_VERSION) $(PYTHON_CURRENT_VERSION)
PYTHON_BUILD_JOBS      ?= 8

PYTHON_FLOOR_PIN := $(CURDIR)/dist/python-$(PYTHON_FLOOR_VERSION)/bin/python3.11
PYTHON_PIN       := $(CURDIR)/dist/python-$(PYTHON_CURRENT_VERSION)/bin/python3.15
MYPY_PIN         := $(CURDIR)/dist/python-$(PYTHON_FLOOR_VERSION)/bin/mypy

ifneq ($(wildcard dist/python-$(PYTHON_FLOOR_VERSION)/PIN),)
PYTHON_FLOOR ?= $(PYTHON_FLOOR_PIN)
endif
ifneq ($(wildcard dist/python-$(PYTHON_CURRENT_VERSION)/PIN),)
PYTHON ?= $(PYTHON_PIN)
endif
ifneq ($(wildcard dist/python-$(PYTHON_FLOOR_VERSION)/MYPY),)
MYPY ?= $(MYPY_PIN)
endif

# THE ANALYZER'S WHEELS. mypy 1.18.2 is the newest mypy whose every dependency
# ships a pure-Python wheel, so one sha256 per wheel serves every OS.
# make/python-mypy.lock is the hash-locked list pip installs from; these are
# where the wheels come from. pip then refuses any wheel whose sha256 is not
# the lock's.
PYTHON_MYPY_VERSION := 1.18.2
PYTHON_MYPY_LOCK   := make/python-mypy.lock
PYTHON_MYPY_WHEELS := \
	https://files.pythonhosted.org/packages/87/e3/be76d87158ebafa0309946c4a73831974d4d6ab4f4ef40c3b53a385a66fd/mypy-1.18.2-py3-none-any.whl \
	https://files.pythonhosted.org/packages/79/7b/2c79738432f5c924bef5071f933bcc9efd0473bac3b4aa584a6f7c1c8df8/mypy_extensions-1.1.0-py3-none-any.whl \
	https://files.pythonhosted.org/packages/18/67/36e9267722cc04a6b9f15c7f3441c2363321a3ea07da7ae0c0707beb2a9c/typing_extensions-4.15.0-py3-none-any.whl \
	https://files.pythonhosted.org/packages/cc/20/ff623b09d963f88bfde16306a54e12ee5ea43e9b597108672ff3a408aad6/pathspec-0.12.1-py3-none-any.whl

# sha256 of a file, on Linux (sha256sum) or macOS (shasum)
python_sha256 = { sha256sum $(1) 2>/dev/null || shasum -a 256 $(1); } | cut -d" " -f1

.PHONY: dist-python
dist-python: $(foreach v,$(PYTHON_VERSIONS),dist/python-$(v)/PIN)
	@$(MAKE) --no-print-directory dist/python-$(PYTHON_FLOOR_VERSION)/MYPY
	@$(foreach v,$(PYTHON_VERSIONS),echo "dist-python: CPython $(v) sha256 $(PYTHON_SHA256_$(v)) at dist/python-$(v)";)
	@echo "dist-python: $$($(MYPY_PIN) --version) at $(MYPY_PIN)"

# One interpreter: download, check, unpack into build/, configure with the
# dist/ prefix, build, install. PIN is written last, so a build that stopped
# part way leaves no PIN and the next run starts it again.
dist/python-%/PIN:
	@sha='$(PYTHON_SHA256_$*)'; if [ -z "$$sha" ]; then \
		echo "dist-python REFUSES: $* is not a pinned CPython version (the pins are $(PYTHON_VERSIONS))"; exit 1; fi
	@mkdir -p dist build
	@if [ ! -f dist/Python-$*.tgz ]; then \
		curl -fsSL -o dist/Python-$*.tgz.part https://www.python.org/ftp/python/$*/Python-$*.tgz && \
		mv dist/Python-$*.tgz.part dist/Python-$*.tgz; fi
	@got=$$($(call python_sha256,dist/Python-$*.tgz)); \
	if [ "$$got" != "$(PYTHON_SHA256_$*)" ]; then \
		echo "dist-python REFUSES: dist/Python-$*.tgz has sha256 $$got, the pin is $(PYTHON_SHA256_$*)"; \
		echo "  delete dist/Python-$*.tgz and run make dist-python again; a tarball that does not match the pin is never built"; \
		exit 1; fi
	@rm -rf build/python-src-$* dist/python-$* && mkdir -p build/python-src-$*
	@tar -xzf dist/Python-$*.tgz -C build/python-src-$*
	@echo "dist-python: building CPython $* (log: build/python-src-$*/build.log)"
	@cd build/python-src-$*/Python-$* && \
		{ ./configure --prefix=$(CURDIR)/dist/python-$* --disable-test-modules --with-ensurepip=install && \
		  $(MAKE) -j$(PYTHON_BUILD_JOBS) && $(MAKE) install; } > ../build.log 2>&1 || \
		{ tail -40 ../build.log; echo "dist-python: CPython $* did not build"; exit 1; }
	@echo "$* $(PYTHON_SHA256_$*)" > $@

# The analyzer, into the interpreter $(1): each wheel fetched by URL, then pip
# installs from that directory alone (--no-index), every wheel held to the
# lock's sha256 (--require-hashes). No index is consulted and nothing is
# resolved: the lock names every dependency.
define python_mypy_install
	@mkdir -p dist/python-wheels
	@for u in $(PYTHON_MYPY_WHEELS); do f=dist/python-wheels/$${u##*/}; \
		if [ ! -f $$f ]; then curl -fsSL -o $$f.part $$u && mv $$f.part $$f || exit 1; fi; done
	@$(1) -I -m pip install --quiet --no-index --no-cache-dir --disable-pip-version-check \
		--require-hashes --find-links dist/python-wheels -r $(PYTHON_MYPY_LOCK)
endef

dist/python-$(PYTHON_FLOOR_VERSION)/MYPY: dist/python-$(PYTHON_FLOOR_VERSION)/PIN $(PYTHON_MYPY_LOCK)
	$(call python_mypy_install,$(PYTHON_FLOOR_PIN))
	@cp $(PYTHON_MYPY_LOCK) $@

# the same analyzer into the PYTHON_FLOOR named: CI's interpreter, or a venv's
.PHONY: mypy-install
mypy-install:
	$(call need,PYTHON_FLOOR)
	$(call python_mypy_install,$(PYTHON_FLOOR))

# THE PINS ARE WHAT THEY SAY: PYTHON's and PYTHON_FLOOR's own sys.version_info
# is the pinned release and MYPY's own --version is the locked mypy, for the
# three the tests would use; a refusal names the pin.
.PHONY: python-toolchain-check
python-toolchain-check:
	@PYTHON_CURRENT_VERSION=$(PYTHON_CURRENT_VERSION) PYTHON_FLOOR_VERSION=$(PYTHON_FLOOR_VERSION) \
		PYTHON_MYPY_VERSION=$(PYTHON_MYPY_VERSION) PYTHON='$(PYTHON)' PYTHON_FLOOR='$(PYTHON_FLOOR)' \
		MYPY='$(MYPY)' sh make/python-toolchain-check.sh
