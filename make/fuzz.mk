# fuzz targets (see fuzz/fuzz.py). Replay is the per-commit gate: it runs the
# saved corpus under fuzz/corpus deterministically, in seconds. The live run
# is the nightly tier, time-boxed by an argument and never by a wall clock
# inside a test. The negative control replays over a copy of src/serialize with
# one planted defect, a read that accepts a set padding bit, and requires the
# replay to go red by that rule's name.

FUZZ_SEED ?= 1
FUZZ_TIMEOUT ?= 60

.PHONY: fuzz fuzz-replay fuzz-replay-negative-control

fuzz:
	$(call need,PYTHON)
	$(PYTHON) -I fuzz/fuzz.py --seed $(FUZZ_SEED) --timeout $(FUZZ_TIMEOUT)

fuzz-replay:
	$(call need,PYTHON)
	$(PYTHON) -I fuzz/fuzz.py --replay fuzz/corpus

fuzz-replay-negative-control:
	$(call need,PYTHON)
	@rm -rf build/fuzz-negative-control && mkdir -p build/fuzz-negative-control/src
	@cp -r src/serialize build/fuzz-negative-control/src/serialize
	@$(PYTHON) -I -c "import sys; p = sys.argv[1]; s = open(p).read(); a = 'if pad and self._take(pad) != 0:'; assert s.count(a) == 1, 'plant site not found'; open(p, 'w').write(s.replace(a, a[:-1] + ' and False:'))" build/fuzz-negative-control/src/serialize/_core.py
	@if $(PYTHON) -I fuzz/fuzz.py --replay fuzz/corpus --src build/fuzz-negative-control/src > build/fuzz-negative-control/log 2>&1; then \
		echo "NEGATIVE CONTROL FAILED: the replay stayed green over a reader that accepts set padding"; exit 1; fi
	@grep -q "nonzero_padding" build/fuzz-negative-control/log || \
		{ echo "NEGATIVE CONTROL FAILED: the replay went red, but not by name"; cat build/fuzz-negative-control/log; exit 1; }
	@echo "fuzz negative control: a padding-accept reader turns the replay red, by name"
