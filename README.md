# serialize.py

[![CI](https://github.com/mas-bandwidth/serialize.py/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-bandwidth/serialize.py/actions/workflows/ci.yml)
[![License: BSD-3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue.svg)](LICENSE)

A bitpacking serialization library for **Python**, and a member of the
serialize family: wire compatible with the C++
[serialize](https://github.com/mas-bandwidth/serialize) library, which is the
reference, and with every other implementation that carries the same format
version ([COMPATIBILITY.md](https://github.com/mas-bandwidth/serialize/blob/main/COMPATIBILITY.md)
lists them). The same values produce the same bytes, so a stream written by one
reads in any other.

Pure Python, standard library only, CPython 3.11 and newer, with type hints
checked by mypy in strict mode.

If you would rather not write serialize functions by hand,
[Schema](https://github.com/mas-bandwidth/schema) generates them for Python and
many other languages from one definition of your data.

## Getting it

This is version 2.3.0. The library is not on PyPI, where the name `serialize`
belongs to an unrelated package. Install it from its release tag:

```sh
python3 -m pip install "git+https://github.com/mas-bandwidth/serialize.py@v2.3.0"
```

or name it in a `requirements.txt` or in a `pyproject.toml`'s `dependencies`:

```
serialize-py @ git+https://github.com/mas-bandwidth/serialize.py@v2.3.0
```

To vendor it instead, copy `src/serialize/` and `LICENSE` into your project: it
is one package with no dependency and no build step. Either way it is imported
as `serialize`.

Pin a release tag rather than `main`. A release states a format version, and two
endpoints interoperate only when they carry the same one.

## Use

One serialize function per message, written once against `Stream`, reads,
writes and measures. A scalar travels in a `Ref`:

```python
from serialize import ReadStream, Ref, Stream, WriteStream

def serialize_player(s: Stream, health: Ref[int], name: Ref[str]) -> bool:
    return s.serialize_int(health, 0, 100) and s.serialize_string(name, 32)

w = WriteStream(64)                        # capacity in bytes, a multiple of 8
serialize_player(w, Ref(87), Ref("golden"))
w.serialize_end()
w.flush()
packet = w.data()

r = ReadStream(packet)
health, name = Ref(0), Ref("")
if not (serialize_player(r, health, name) and r.serialize_end()):
    print(r.refusal())                     # "past_end", "invalid_utf8", ...
```

The operations: `serialize_bits`, `serialize_bool`, `serialize_uint8` to
`serialize_uint64`, `serialize_uint128`, `serialize_int`, `serialize_int64`,
`serialize_int128`, `serialize_fixed`, `serialize_int_relative`,
`serialize_float`, `serialize_double`, `serialize_compressed_float`,
`serialize_bytes`, `serialize_string`, `serialize_align`, `serialize_object` and
`serialize_end`.

**A read refusal is a value.** Every read returns `False` and leaves its `Ref`
unwritten; the stream keeps the first refusal's reason, from the closed list in
`Refusal`, and every later read refuses too. A reader never raises on any input,
and a bad declaration on read (a buffer size below 1, `min > max`) refuses as
`value_out_of_range`. `reject()` is the caller's own refusal (`rejected`), and
a nested `serialize_object` whose function returns `False` latches it too.

**Write and measure misuse raises `WriteMisuse`**, a `ValueError`, at the call
and before any bit is written: a value outside its range or bit width, a
non-finite float, text that is not encodable as UTF-8, holds a NUL or does not
fit its buffer, a bad declaration, a write that does not fit the room left, a
write after a `flush()` that ended the stream in a partial 64-bit word, and
`reject()` on a writer. Python has no release build, so these checks run on
every call. A writer never latches a refusal.

Values: integers of every width are `int`, `float` and `double` are `float`
(a `float` field carries the float32 nearest the value), `bytes` reads as
`bytes` and writes from any bytes-like object, and `string` is `str`, UTF-8 on
the wire. `MeasureStream` returns a bound that holds at every starting bit
position. `copy_string` bounds text for a `serialize_string`.

[DESIGN.md](DESIGN.md) records why it is built this way.

## Conformance

The wire is serialize's [STANDARD.md](STANDARD.md), **format version 2.1**.
Format 2.1 changed `serialize_int_relative` alone: an endpoint that carries
format 2.0 misreads those fields, so both ends of a protocol that uses that
operation carry the same format version. Every other operation has the same
bytes in both.

STANDARD.md, [IMPLEMENTING.md](IMPLEMENTING.md), the conformance corpus in
[conformance/](conformance/) and its negative controls in
[conformance-controls/](conformance-controls/) are vendored verbatim from
mas-bandwidth/serialize `v2.3.0` (commit `0ecb1471b012`), each file held to its
sha256 in [VENDORED](VENDORED). The library passes every vector with its stated
refusal reason, and every sabotage control (a copy of the library with one
refusal rule deleted) fails exactly its `.expected` list.

## Test

The tests use the standard library only, so any CPython 3.11 or newer runs them.
mypy is the one development dependency:

```sh
make test-floor PYTHON_FLOOR=python3.11      # every test under one interpreter
make test PYTHON_FLOOR=python3.11 PYTHON=python3.15 MYPY="python3.11 -m mypy"
```

`make test` runs every test under both interpreters, the oldest release
supported and the newest stable one, then mypy in strict mode and the corpus
runner's negative control. With nothing named, both interpreters are `python3`
from PATH and mypy is `python3 -m mypy`.

- `make docs-check` runs every example of this page and DESIGN.md and resolves
  their links.
- `make fuzz-replay` replays the saved fuzz corpus; `make fuzz FUZZ_SEED=1
  FUZZ_TIMEOUT=60` fuzzes live.
- `make mypy-install PYTHON_FLOOR=<a virtual environment's python>` installs the
  locked mypy there, each wheel held to its sha256.
- `make dist-python` builds the pinned toolchain into `dist/`, which `make test`
  then uses: CPython 3.11.18 and 3.15.2, each from its python.org source tarball
  and refused unless it matches its sha256, and mypy 1.18.2. The pins live in
  [make/python-toolchain.mk](make/python-toolchain.mk).

CI runs the same targets on Linux and macOS under the pinned releases, installed
by [.github/actions/python](.github/actions/python/action.yml); on macOS the
floor is 3.11.9, the newest 3.11 that `actions/setup-python` offers there. Each
night it also runs the family corpus from mas-bandwidth/serialize `main` and the
live fuzz. `make ci-check` refuses a workflow that runs an interpreter from PATH
or names a version other than the pins.

## Release

The version is the one [pyproject.toml](pyproject.toml) states. A release is cut
by the `release.yml` workflow and nowhere else, never by a bare tag:

```sh
gh workflow run release.yml --ref main -f version=vX.Y.Z
```

It runs the test suite, then `make release`, which refuses a version that is not
`vMAJOR.MINOR.PATCH`, one not greater than the newest release tag, one that
pyproject.toml does not state and a commit not on main, and otherwise tags that
one commit and pushes that tag alone. `make release-negative-control` checks
each refusal.

## License

[BSD 3-Clause](LICENSE), © Más Bandwidth LLC.
