# Design: serialize.py

This page records why the Python port is built the way it is: the writer's
accumulator, the refusal model, and the float32 and finite-only rules. The wire
itself is [STANDARD.md](STANDARD.md); the family's implementation practice is
[IMPLEMENTING.md](IMPLEMENTING.md). Every claim names the code or test that
holds it. The measure of the design is [README.md](README.md)'s API and the
conformance corpus in [conformance/](conformance/) and
[conformance-controls/](conformance-controls/), vendored from
mas-bandwidth/serialize as [VENDORED](VENDORED) pins.

The port is pure Python, standard library only, CPython 3.11 and newer, and is
a checked build in every run: Python has no release build, so every
write-side check runs on every call (IMPLEMENTING.md U9).

## The writer's accumulator

A `WriteStream` packs fields into a bit stream. The accumulator that holds the
bits not yet on the wire is a **Python `int` of unbounded width**, with a
counter of how many bits it holds, and the output is an **append-only
`bytearray`**:

* `_put` ([src/serialize/_core.py:602](src/serialize/_core.py#L602)) ORs a
  field in above the bits already held (`acc |= value << held`), then moves
  every whole 64-bit word below into the `bytearray` as little-endian bytes
  (`out += (acc & M64).to_bytes(8, "little")`), shifting the remainder down.
* What is left — fewer than 64 bits — stays in the `int` until the next field.
  `flush()` completes the stream and moves nothing; `data()` appends the
  trailing partial word with its unused bits zeroed ([src/serialize/_core.py:739](src/serialize/_core.py#L739),
  [:749](src/serialize/_core.py#L749)). A flush that left a partial word ends
  the write: a further write raises `WriteMisuse` (IMPLEMENTING.md U11).

There is **no fixed word buffer, no ring, and no reused index arithmetic**: the
writer keeps no byte offset, no current-word slot, and no read-modify-write of
an output buffer. The bits live in one integer and a counter; the only
"arithmetic" past the OR is a shift and a subtraction per whole word moved.

Why this shape:

* **Correctness by construction.** Because the `int` is unbounded, a field can
  never overflow the accumulator, and because words are moved only when whole,
  no operation ever touches a partially-filled output byte twice. The per-field
  write path is one OR, one shift and one addition; there is no index to keep
  in step and no carry to get wrong.
* **It is fast on the workload that matters.** Real messages pack fields of
  very different widths — 1-bit booleans next to 64-bit integers. The measured
  comparison below shows the big-int accumulator is *faster* than a fixed
  `bytearray` with a bit pointer on exactly that workload, and only slightly
  behind on the narrow worst case of perfectly aligned whole-word appends.

### Measurements

Measured on CPython 3.13.7 (single-threaded), best of repeated runs, with
`time.perf_counter()`.

| Work | Rate |
| --- | --- |
| `serialize_int(r, 0, 1000)` (32-bit field) | 0.80 million fields/s (3.2 MB/s) |
| `serialize_uint64(r)` | 1.78 million fields/s (14.3 MB/s) |

End-to-end, the port writes well over half a million fields per second. The
comparison of accumulator designs runs the same logical append of half a
million fields whose widths are drawn from {1, 3, 5, 8, 9, 16, 24, 32, 40,
64} (both produce identical bytes):

| Accumulator | Fields/s |
| --- | --- |
| unbounded `int` + `bytearray` (this port) | 9.98 million |
| fixed `bytearray` + bit pointer (slice/index) | 3.06 million |

The big-int accumulator is ≈3.3× faster here. On the isolated, adversarial case
of 1M perfectly aligned 64-bit whole-word appends the slice version is ≈1.4×
faster (2.28M vs 1.67M words/s), but that is not the shape of a serialize
message, and the fixed-buffer version pays for its win with the per-field index
and masking state the port deliberately avoids.

## The refusal model

The port keeps the family's two mechanisms strictly separate (IMPLEMENTING.md
U7, U9):

* **A read refusal is a value.** Every read on a `ReadStream` returns `False`
  and leaves its `Ref` unwritten; the stream latches the first refusal's reason
  and every later read refuses, consumes nothing and writes nothing. The latch
  is `_fail` ([src/serialize/_core.py:792](src/serialize/_core.py#L792)):
  the reason is recorded once and the readable length is poisoned so the
  past-end check every read already makes refuses the rest. `refusal()`
  ([src/serialize/_core.py:1084](src/serialize/_core.py#L1084)) reports the
  first reason from the closed list in `Refusal`. A reader never raises on any
  input; caller misuse on read (a bad declaration, a buffer size below 1)
  refuses as `value_out_of_range`.

```python
from serialize import ReadStream, Ref

r = ReadStream(b"")
v = Ref(0)
assert r.serialize_int(v, 0, 100) is False
assert r.refusal() == "past_end"
assert v.value == 0          # left unwritten
```

* **Write and measure misuse raises `WriteMisuse`**, a `ValueError`
  ([src/serialize/_core.py:105](src/serialize/_core.py#L105)), at the call and
  before any bit is written: a value outside its range or bit width, a
  non-finite float, text that is not encodable as UTF-8, holds a NUL or does
  not fit its buffer, a bad declaration, a buffer size that is not a multiple
  of 8, an operation that does not fit the room left, a write after the flush
  that ended the stream, and `reject()` on a writer ([src/serialize/_core.py:733](src/serialize/_core.py#L733)). Misuse
  never latches: a write or measure stream has no refusal state, and `fail()` on
  a writer returns `False` and records nothing.

```python
from serialize import WriteStream, WriteMisuse

try:
    WriteStream(7)           # not a multiple of 8 bytes (U1)
except WriteMisuse:
    print("WriteMisuse raised")
```

Why this model: it is the family's rule, and it maps cleanly onto Python.
Reads are the untrusted path — a packet is input from the wire — so they report
failure as a value the caller can branch on without try/except, and they can
never crash the process. Writes are the trusted path where a bug is the
caller's, so failing loudly at the offending call (and before any bit is
written, IMPLEMENTING.md U10) surfaces the mistake immediately rather than
burying it in a later flush.

## float32 and finite-only rules

**Python has no float32 type**, so the port implements float32 by round-trip
through the `struct` codec: `float32_round` ([src/serialize/_core.py:159](src/serialize/_core.py#L159))
packs to `"<f"` and unpacks, rounding to nearest, ties to even, and returns the
infinity of the sign on overflow; `float32_bits` / `float32_from_bits`
([src/serialize/_core.py:175](src/serialize/_core.py#L175), [:181](src/serialize/_core.py#L181))
convert between `float` and the 32-bit pattern. This is a language necessity
(IMPLEMENTING.md U15), not part of the format. A `float` field carries the
float32 nearest the value; a `double` field is the Python `float` directly.

**The wire is finite-only for floats** (STANDARD.md, "Finite values only"): `float` and
`double` accept finite values only, a reader refuses a non-finite pattern as
`non_finite_float` ([src/serialize/_core.py:962](src/serialize/_core.py#L962),
[:973](src/serialize/_core.py#L973)), and a writer raises `WriteMisuse` for a
NaN or an infinity, tested after any narrowing the operation performs
([src/serialize/_core.py:382](src/serialize/_core.py#L382), [:394](src/serialize/_core.py#L394)).
`compressed_float` and its precomputed form are finite-only the same way.

```python
import struct
from serialize import ReadStream, Ref

nan_bits = struct.pack("<I", 0x7FC00000)   # a quiet NaN's float32 pattern
r = ReadStream(nan_bits)
f = Ref(0.0)
assert r.serialize_float(f) is False
assert r.refusal() == "non_finite_float"
```

Why: the standard says so, and the port enforces it at the boundary where it
can be checked cheaply — the reader inspects the exponent field of the pattern
it just read, and the writer inspects the bits after any narrowing, so a finite
double above `FLT_MAX` that narrows to an infinity is caught and never sent
(IMPLEMENTING.md, "The check model"). Negative zero and the subnormals are
finite and keep their exact bits, as the corpus pins. The round-trip and
refusal behaviour is covered by [tests/test_streams.py](tests/test_streams.py)
and the conformance vectors in [conformance/](conformance/) run by
[tests/test_conformance.py](tests/test_conformance.py).
