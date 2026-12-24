"""The fuzz harness of serialize.py (the nightly tier the family carries).

Two properties, both deterministic from a seed, both required of a conforming
port (STANDARD.md, "Reader Obligations"; IMPLEMENTING.md U5):

  (a) a round trip: random sequences of operations with random lawful values
      write bytes that read back to the same values, and whose canonical
      rewrite is exactly those bytes;
  (b) a read: arbitrary (random or mutated) byte strings through random
      operation sequences never raise, and every read is either accepted with
      a byte-identical canonical rewrite or refused with a reason from the
      closed list.

A fixed crate of expectation cases (crafted inputs with a stated outcome) is
part of every seed, so the negative control has a deterministic, named red.

Modes

  fuzz.py --replay DIR [--src DIR]
      Replay the saved corpus: every seed file in DIR (an integer on its first
      line) runs its fixed suite. Deterministic, a few seconds: the per-commit
      gate. Exits 1 on any failure.

  fuzz.py --seed N [--iterations N] [--timeout S] [--src DIR]
      Live fuzz from seed N. With --timeout, runs until the wall clock budget
      S seconds is spent (the nightly run); with --iterations, runs exactly N
      of each case shape. Exits 1 on any failure.

--src names the directory holding the serialize package (default: this
repository's src/). The negative control points it at a sabotaged copy.
"""

from __future__ import annotations

import os
import random
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
DEFAULT_SRC = os.path.join(REPO, "src")

RELATIVE_MAX = (1 << 31) - 1
UINT128_LIMIT = 1 << 128


class Op:
    """One operation: a name, its declaration arguments, the value it carries,
    and, for object, its nested operations."""

    __slots__ = ("name", "args", "value", "children")

    def __init__(self, name, args=(), value=None, children=None):
        self.name = name
        self.args = args
        self.value = value
        self.children = children


REF = None


def load(src):
    """Import the serialize package from src, isolated."""
    global REF
    sys.path[:0] = [src]
    sys.dont_write_bytecode = True
    import serialize

    REF = serialize.Ref
    return serialize


def reasons(s):
    """The closed refusal list, from the exported Refusal constants."""
    names = (
        "PAST_END",
        "VALUE_OUT_OF_RANGE",
        "NONZERO_PADDING",
        "TRAILING_DATA",
        "NON_FINITE_FLOAT",
        "INVALID_UTF8",
        "EMBEDDED_NUL",
        "NON_CANONICAL",
        "REJECTED",
    )
    return frozenset(getattr(s.Refusal, n) for n in names)


SENT = object()

CHARS = [chr(c) for c in range(0x20, 0x7F)] + ["é", "€", "中", "😀"]


def gen_string_value(rng, max_bytes):
    n = rng.randint(0, 8)
    text = "".join(rng.choice(CHARS) for _ in range(n))
    while True:
        data = text.encode("utf-8")
        if len(data) <= max_bytes:
            return text
        text = text[:-1]


def gen_fixed(rng):
    width = rng.choice([8, 16, 32, 64, 128])
    ib = rng.randint(1, width)
    fb = width - ib
    signed = rng.random() < 0.5 and ib > 1
    cap = (1 << (ib - 1)) - 1 if signed else (1 << ib) - 1
    limit = (1 << 63) - 1
    if cap > limit:
        cap = limit
    if signed:
        lo = rng.randint(-cap, -1)
        hi = rng.randint(lo, cap)
    else:
        lo = rng.randint(0, cap)
        hi = rng.randint(lo, cap)
    raw_min = lo << fb
    raw_span = (hi - lo) << fb
    value = raw_min + rng.randint(0, raw_span)
    return (ib, fb, lo, hi), value


def gen_compressed(rng, s):
    for _ in range(200):
        mn = float(rng.randint(-5000, 4999))
        span = rng.randint(1, 10000)
        mx = mn + span
        res = rng.choice([0.01, 0.1, 1.0, 10.0, 100.0, 0.5, 2.0])
        if s.compressed_float_params(mn, mx, res) is not None:
            value = rng.uniform(-1e4, 1e4)
            return (mn, mx, res), value
    raise AssertionError("could not generate a valid compressed_float declaration")


def gen_relative(rng):
    prev = rng.randint(0, RELATIVE_MAX - 1)
    if rng.random() < 0.5:
        # a uniform draw almost never leaves the absolute tier
        cur = min(prev + rng.randint(1, 1 << rng.randint(0, 17)), RELATIVE_MAX)
    else:
        cur = rng.randint(prev + 1, RELATIVE_MAX)
    return (prev,), cur


def gen_op(rng, depth, s):
    roll = rng.randrange(100)
    if depth < 2 and roll < 5:
        m = rng.randint(1, 4)
        children = [gen_op(rng, depth + 1, s) for _ in range(m)]
        return Op("object", (), None, children)
    if roll < 20:
        w = rng.randint(1, 64)
        return Op("bits", (w,), rng.getrandbits(w))
    if roll < 27:
        return Op("bool", (), rng.random() < 0.5)
    if roll < 32:
        return Op("align")
    if roll < 40:
        bits = (rng.getrandbits(1) << 31) | (rng.randint(0, 254) << 23) | rng.getrandbits(23)
        return Op("float", (), s.float32_from_bits(bits))
    if roll < 48:
        bits = (rng.getrandbits(1) << 63) | (rng.randint(0, 2046) << 52) | rng.getrandbits(52)
        return Op("double", (), s.float64_from_bits(bits))
    if roll < 56:
        lo = rng.randint(-(1 << 31), (1 << 31) - 1)
        hi = rng.randint(lo, (1 << 31) - 1)
        return Op("int", (lo, hi), rng.randint(lo, hi))
    if roll < 62:
        lo = rng.randint(-(1 << 63), (1 << 63) - 1)
        hi = rng.randint(lo, (1 << 63) - 1)
        return Op("int64", (lo, hi), rng.randint(lo, hi))
    if roll < 68:
        lo = rng.randint(-(1 << 127), (1 << 127) - 1)
        hi = rng.randint(lo, (1 << 127) - 1)
        return Op("int128", (lo, hi), rng.randint(lo, hi))
    if roll < 73:
        return Op("uint128", (), rng.getrandbits(128))
    if roll < 82:
        args, value = gen_fixed(rng)
        return Op("fixed", args, value)
    if roll < 88:
        args, value = gen_relative(rng)
        return Op("int_relative", args, value)
    if roll < 94:
        args, value = gen_compressed(rng, s)
        return Op("compressed_float", args, value)
    if roll < 97:
        count = rng.randint(0, 40)
        return Op("bytes", (count,), rng.randbytes(count))
    buffer_size = rng.randint(1, 64)
    return Op("string", (buffer_size,), gen_string_value(rng, buffer_size - 1))


def gen_ops(rng, s):
    ops = [gen_op(rng, 0, s) for _ in range(rng.randint(1, 6))]
    ops.append(Op("end"))
    return ops


def op_write(s, op):
    name = op.name
    if name == "object":
        def body(stream):
            for child in op.children:
                if not op_write(stream, child):
                    return False
            return True

        return s.serialize_object(body)
    ref = REF(op.value)
    if name == "bits":
        return s.serialize_bits(ref, op.args[0])
    if name == "bool":
        return s.serialize_bool(ref)
    if name == "align":
        return s.serialize_align()
    if name == "float":
        return s.serialize_float(ref)
    if name == "double":
        return s.serialize_double(ref)
    if name == "int":
        return s.serialize_int(ref, *op.args)
    if name == "int64":
        return s.serialize_int64(ref, *op.args)
    if name == "int128":
        return s.serialize_int128(ref, *op.args)
    if name == "uint128":
        return s.serialize_uint128(ref)
    if name == "fixed":
        return s.serialize_fixed(ref, *op.args)
    if name == "int_relative":
        return s.serialize_int_relative(op.args[0], ref)
    if name == "compressed_float":
        return s.serialize_compressed_float(ref, *op.args)
    if name == "bytes":
        return s.serialize_bytes(ref, op.args[0])
    if name == "string":
        return s.serialize_string(ref, op.args[0])
    if name == "end":
        return s.serialize_end()
    raise AssertionError(f"no writer for {name}")


def write_tree(s, ops):
    for op in ops:
        if not op_write(s, op):
            return False
    return True


def op_read(s, op):
    name = op.name
    if name == "object":
        node = Op("object", op.args, None, [])
        def body(stream):
            all_ok = True
            for child in op.children:
                ok, child_node = op_read(stream, child)
                node.children.append(child_node)
                if not ok:
                    all_ok = False
            return all_ok

        ok = s.serialize_object(body)
        return ok, node
    ref = REF(SENT)
    args = op.args
    if name == "bits":
        ok = s.serialize_bits(ref, args[0])
    elif name == "bool":
        ok = s.serialize_bool(ref)
    elif name == "align":
        ok = s.serialize_align()
    elif name == "float":
        ok = s.serialize_float(ref)
    elif name == "double":
        ok = s.serialize_double(ref)
    elif name == "int":
        ok = s.serialize_int(ref, *args)
    elif name == "int64":
        ok = s.serialize_int64(ref, *args)
    elif name == "int128":
        ok = s.serialize_int128(ref, *args)
    elif name == "uint128":
        ok = s.serialize_uint128(ref)
    elif name == "fixed":
        ok = s.serialize_fixed(ref, *args)
    elif name == "int_relative":
        ok = s.serialize_int_relative(args[0], ref)
    elif name == "compressed_float":
        ok = s.serialize_compressed_float(ref, *args)
    elif name == "bytes":
        ok = s.serialize_bytes(ref, args[0])
    elif name == "string":
        ok = s.serialize_string(ref, args[0])
    elif name == "end":
        ok = s.serialize_end()
    else:
        raise AssertionError(f"no reader for {name}")
    return ok, Op(name, args, ref.value if ok else SENT)


def read_tree(s, ops):
    all_ok = True
    back = []
    for op in ops:
        ok, node = op_read(s, op)
        back.append(node)
        if not ok:
            all_ok = False
    return all_ok, back


def flatten(ops):
    out = []
    for op in ops:
        if op.name == "object":
            out.extend(flatten(op.children))
        else:
            out.append(op)
    return out


def capacity_for(bits):
    return ((bits + 7) // 8) * 8 + 16


def canonical_writeback_check(s, back, data):
    ms = s.MeasureStream()
    try:
        if not write_tree(ms, back):
            return "accepted read: the canonical measure returned False"
    except Exception as e:
        return f"accepted read: the canonical measure raised {type(e).__name__}: {e}"
    ws = s.WriteStream(capacity_for(ms.bits_processed()))
    try:
        if not write_tree(ws, back):
            return "accepted read: the canonical rewrite returned False"
    except Exception as e:
        return f"accepted read: the canonical rewrite raised {type(e).__name__}: {e}"
    ws.flush()
    if ws.data() != data:
        return "accepted read: the canonical rewrite does not reproduce the bytes"
    return None


def check_read(s, ops, data):
    rs = s.ReadStream(data)
    try:
        ok, back = read_tree(rs, ops)
    except Exception as e:
        return f"read raised {type(e).__name__}: {e}"
    if ok:
        return canonical_writeback_check(s, back, data)
    reason = rs.refusal()
    if reason not in reasons(s):
        return f"refused with a reason outside the closed list: {reason!r}"
    return None


def write_packet(s, ops):
    ms = s.MeasureStream()
    if not write_tree(ms, ops):
        raise RuntimeError("the measure refused a lawful write")
    ws = s.WriteStream(capacity_for(ms.bits_processed()))
    if not write_tree(ws, ops):
        raise RuntimeError("the write refused a lawful value")
    ws.flush()
    return ws.data()


def do_roundtrip(rng, s):
    ops = gen_ops(rng, s)
    try:
        data = write_packet(s, ops)
    except Exception as e:
        return f"round trip write raised {type(e).__name__}: {e}"
    rs = s.ReadStream(data)
    try:
        ok, back = read_tree(rs, ops)
    except Exception as e:
        return f"round trip read raised {type(e).__name__}: {e}"
    if not ok:
        return f"round trip refused as {rs.refusal()}"
    for a, b in zip(flatten(ops), flatten(back)):
        if a.name in ("compressed_float", "align", "end"):
            continue
        if a.name == "float":
            if s.float32_bits(a.value) != s.float32_bits(b.value):
                return "round trip value mismatch at a float"
            continue
        if a.name == "double":
            if s.float64_bits(a.value) != s.float64_bits(b.value):
                return "round trip value mismatch at a double"
            continue
        if a.value != b.value:
            return f"round trip value mismatch at {a.name}"
    return canonical_writeback_check(s, back, data)


def mutate_bytes(rng, data):
    if not data:
        return data + rng.randbytes(rng.randint(1, 4))
    d = bytearray(data)
    m = rng.randrange(6)
    if m == 0:
        d[rng.randrange(len(d))] ^= 1 << rng.randrange(8)
    elif m == 1:
        d[rng.randrange(len(d))] ^= 0xFF
    elif m == 2:
        d[-1] |= 1
    elif m == 3:
        d = d[: rng.randrange(1, len(d) + 1)]
    elif m == 4:
        d = d + rng.randbytes(rng.randint(1, 4))
    else:
        i = rng.randrange(len(d))
        j = rng.randrange(len(d))
        d[i], d[j] = d[j], d[i]
    return bytes(d)


def do_mutate(rng, s):
    ops = gen_ops(rng, s)
    try:
        data = write_packet(s, ops)
    except Exception as e:
        return f"mutate source write raised {type(e).__name__}: {e}"
    return check_read(s, ops, mutate_bytes(rng, data))


def do_randomread(rng, s):
    ops = gen_ops(rng, s)
    data = rng.randbytes(rng.randint(0, 64))
    return check_read(s, ops, data)


CRAFTED = [
    ([Op("bits", (8,), 0xAB), Op("end")], b"\xab", "accept"),
    ([Op("bits", (1,), 1), Op("align"), Op("end")], b"\xff", ("refuse", "nonzero_padding")),
    ([Op("bits", (3,), 7), Op("end")], b"\x0f", ("refuse", "nonzero_padding")),
    ([Op("bits", (8,), 1), Op("end")], b"\x01\x00", ("refuse", "trailing_data")),
    ([Op("bits", (8,), 0), Op("end")], b"", ("refuse", "past_end")),
]


def check_crafted(s, spec):
    ops, data, expect = spec
    rs = s.ReadStream(data)
    ok, back = read_tree(rs, ops)
    if expect == "accept":
        if not ok:
            return f"a crafted accepted case refused as {rs.refusal()}"
        return canonical_writeback_check(s, back, data)
    reason = expect[1]
    if ok:
        return f"expected refusal {reason}, got accept"
    if rs.refusal() != reason:
        return f"expected refusal {reason}, got {rs.refusal()}"
    return None


ROUNDTRIP = 30
MUTATE = 30
RANDREAD = 30


def run_seed(s, seed):
    rng = random.Random(seed)
    failures = []
    for idx, spec in enumerate(CRAFTED):
        res = safe(lambda spec=spec: check_crafted(s, spec))
        if res:
            failures.append(f"seed {seed}: crafted case {idx}: {res}")
    for i in range(ROUNDTRIP):
        res = safe(lambda i=i: do_roundtrip(rng, s))
        if res:
            failures.append(f"seed {seed}: round trip [{i}]: {res}")
    for i in range(MUTATE):
        res = safe(lambda i=i: do_mutate(rng, s))
        if res:
            failures.append(f"seed {seed}: mutate [{i}]: {res}")
    for i in range(RANDREAD):
        res = safe(lambda i=i: do_randomread(rng, s))
        if res:
            failures.append(f"seed {seed}: random read [{i}]: {res}")
    return failures


def safe(fn):
    try:
        return fn()
    except Exception as e:
        return f"harness exception {type(e).__name__}: {e}"


def replay(s, directory):
    entries = sorted(os.listdir(directory))
    if not entries:
        print("FUZZ FAIL: the corpus is empty")
        return 1
    failures = []
    for entry in entries:
        path = os.path.join(directory, entry)
        try:
            with open(path, encoding="utf-8") as fh:
                text = fh.read().strip()
        except OSError as e:
            failures.append(f"corpus {entry}: unreadable: {e}")
            continue
        if not text.isdigit():
            failures.append(f"corpus {entry}: not a seed (an integer)")
            continue
        failures.extend(run_seed(s, int(text)))
    for failure in failures:
        print("FUZZ FAIL: " + failure)
    cases = len(entries) * (ROUNDTRIP + MUTATE + RANDREAD + len(CRAFTED))
    print(f"fuzz replay: {len(failures)} failures across {len(entries)} seeds, {cases} cases")
    return 1 if failures else 0


def live(s, seed, iterations, timeout):
    rng = random.Random(seed)
    failures = []
    for idx, spec in enumerate(CRAFTED):
        res = safe(lambda spec=spec: check_crafted(s, spec))
        if res:
            failures.append(f"seed {seed}: crafted case {idx}: {res}")
    count = 0
    deadline = time.monotonic() + timeout if timeout is not None else None
    shapes = (
        lambda: do_roundtrip(rng, s),
        lambda: do_mutate(rng, s),
        lambda: do_randomread(rng, s),
    )
    while True:
        for fn in shapes:
            res = safe(fn)
            if res:
                failures.append(res)
            count += 1
            if (deadline is not None and time.monotonic() >= deadline) or (
                iterations is not None and count >= iterations
            ):
                break
        if (deadline is not None and time.monotonic() >= deadline) or (
            iterations is not None and count >= iterations
        ):
            break
        if deadline is not None and iterations is None and count >= 1_000_000:
            break
    for failure in failures:
        print("FUZZ FAIL: " + failure)
    window = f"{timeout}s" if timeout is not None else str(iterations)
    print(f"fuzz: {count} cases in a {window} budget, {len(failures)} failures")
    return 1 if failures else 0


def main():
    argv = sys.argv[1:]

    def opt(name, default=None):
        for i, arg in enumerate(argv):
            if arg == name:
                return argv[i + 1] if i + 1 < len(argv) else default
        return default

    replay_dir = opt("--replay")
    seed = opt("--seed")
    timeout = opt("--timeout")
    iterations = opt("--iterations")
    src = opt("--src") or DEFAULT_SRC
    s = load(src)
    if replay_dir is not None:
        return replay(s, replay_dir)
    if seed is None:
        print("fuzz.py: give --replay DIR or --seed N (with --timeout or --iterations)")
        return 2
    time_budget = float(timeout) if timeout is not None else None
    iter_budget = int(iterations) if iterations is not None else None
    if time_budget is None and iter_budget is None:
        iter_budget = 300
    return live(s, int(seed), iter_budget, time_budget)


if __name__ == "__main__":
    sys.exit(main())
