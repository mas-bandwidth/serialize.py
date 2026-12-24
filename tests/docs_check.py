"""Check the family documents: run every python block and verify relative links.

usage: <python> -I tests/docs_check.py FILE.md [FILE.md ...]

Offline, standard library only. For each markdown file passed:

* every fenced ```python ... ``` block is written to a temp file that places
  this repository's src/ on sys.path, then run in a fresh interpreter under -I,
  so each block is isolated from the others and finds the package only through
  src/. A block that raises or exits non-zero fails the check, and the failure
  names the file and the block.
* every relative markdown link is resolved against the file's own directory and
  must name an existing file or directory.

The exit status is 0 exactly when every block runs clean and every relative link
resolves. External links and in-file anchors are not checked.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC = os.path.join(ROOT, "src")

LINK = re.compile(r"\[[^\]]*\]\(([^)]+)\)")
EXTERNAL = ("http://", "https://", "mailto:", "#", "/")


def _relative_links(path: str) -> list[str]:
    with open(path, encoding="utf-8") as f:
        text = f.read()
    links: list[str] = []
    for target in LINK.findall(text):
        target = target.strip()
        if not target or target.startswith(EXTERNAL):
            continue
        target = target.split("#", 1)[0]
        if target:
            links.append(target)
    return links


def _python_blocks(path: str) -> list[str]:
    blocks: list[str] = []
    with open(path, encoding="utf-8") as f:
        lines = f.read().splitlines()
    i = 0
    n = len(lines)
    while i < n:
        if lines[i].strip() == "```python":
            body: list[str] = []
            i += 1
            while i < n and lines[i].strip() != "```":
                body.append(lines[i])
                i += 1
            blocks.append("\n".join(body))
            i += 1
        else:
            i += 1
    return blocks


def _check_links(path: str) -> list[str]:
    base = os.path.dirname(path)
    failures: list[str] = []
    for link in _relative_links(path):
        resolved = os.path.normpath(os.path.join(base, link))
        if not os.path.exists(resolved):
            failures.append(f"FAIL: {path}: broken relative link \"{link}\" -> {resolved}")
    return failures


def _run_block(path: str, index: int, body: str) -> str | None:
    wrapper = f"import sys\nsys.path.insert(0, {SRC!r})\n" + body + "\n"
    with tempfile.TemporaryDirectory() as td:
        blockfile = os.path.join(td, f"block{index}.py")
        with open(blockfile, "w", encoding="utf-8") as f:
            f.write(wrapper)
        proc = subprocess.run(
            [sys.executable, "-I", blockfile],
            capture_output=True,
            text=True,
        )
    if proc.returncode == 0:
        return None
    detail = proc.stderr.strip() or f"exit status {proc.returncode}"
    return f"FAIL: {path}: python block {index} raised:\n{detail}"


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: <python> -I tests/docs_check.py FILE.md [FILE.md ...]", file=sys.stderr)
        return 2
    failures: list[str] = []
    for path in argv:
        blocks = _python_blocks(path)
        for i, body in enumerate(blocks, start=1):
            fail = _run_block(path, i, body)
            if fail is not None:
                failures.append(fail)
        links = _relative_links(path)
        link_failures = _check_links(path)
        failures.extend(link_failures)
        print(f"docs-check: {path}: {len(blocks)} python blocks, {len(links)} relative links", flush=True)
    if failures:
        for fail in failures:
            print(fail, file=sys.stderr)
        print(f"docs-check FAILED: {len(failures)} problem(s)", file=sys.stderr)
        return 1
    print(f"docs-check: ok ({len(argv)} file(s))")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
