"""Render docs/roadmap.sexp into ROADMAP.md, offline, standard library only.

usage: <python> -I tests/roadmap_render.py docs/roadmap.sexp ROADMAP.md

The source of truth is the sexp; this file only rearranges it. The format is a
minimal Lisp: `;` starts a comment to end of line, atoms are bare symbols or
double-quoted strings, and lists are `(...)`. A roadmap is

    (roadmap
      (adopted 2026-11-10)
      (item
        (id rd-0001)
        (status done)
        (title "A title")
        (body "A body, which may span lines.")))

Items are grouped by status in the order candidate, planned, in-progress, done,
and within a status sorted by id.
"""

from __future__ import annotations

import sys

STATUS_ORDER = ("candidate", "planned", "in-progress", "done")
STATUS_LABEL = {"candidate": "Candidate", "planned": "Planned", "in-progress": "In progress", "done": "Done"}


class ParseError(ValueError):
    pass


def tokenize(text: str) -> list[object]:
    tokens: list[object] = []
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if c.isspace():
            i += 1
        elif c == ";":
            j = text.find("\n", i)
            i = n if j < 0 else j + 1
        elif c in "()":
            tokens.append(c)
            i += 1
        elif c == '"':
            j = i + 1
            buf: list[str] = []
            while j < n:
                ch = text[j]
                if ch == "\\" and j + 1 < n:
                    buf.append(text[j + 1])
                    j += 2
                elif ch == '"':
                    break
                else:
                    buf.append(ch)
                    j += 1
            if j >= n:
                raise ParseError("unterminated string")
            tokens.append(("str", "".join(buf)))
            i = j + 1
        else:
            j = i
            while j < n and not text[j].isspace() and text[j] not in '();"':
                j += 1
            tokens.append(("sym", text[i:j]))
            i = j
    return tokens


def parse(tokens: list[object]) -> object:
    pos = 0

    def _parse() -> object:
        nonlocal pos
        if pos >= len(tokens):
            raise ParseError("unexpected end of file")
        t = tokens[pos]
        if t == "(":
            pos += 1
            lst: list[object] = []
            while pos < len(tokens) and tokens[pos] != ")":
                lst.append(_parse())
            if pos >= len(tokens):
                raise ParseError("missing closing parenthesis")
            pos += 1
            return lst
        if t == ")":
            raise ParseError("unexpected closing parenthesis")
        pos += 1
        return t[1] if isinstance(t, tuple) else t

    node = _parse()
    if pos != len(tokens):
        raise ParseError("trailing tokens after the roadmap")
    return node


def _pair(el: object) -> tuple[str, object] | None:
    if isinstance(el, list) and len(el) >= 2 and isinstance(el[0], str):
        return el[0], el[1] if len(el) == 2 else el[1:]
    return None


def load(path: str) -> tuple[object, list[dict[str, object]]]:
    with open(path, encoding="utf-8") as f:
        text = f.read()
    root = parse(tokenize(text))
    if not isinstance(root, list) or not root or root[0] != "roadmap":
        raise ParseError(f"{path}: the file must be a (roadmap ...) list")
    adopted: object = None
    items: list[dict[str, object]] = []
    for el in root[1:]:
        if not isinstance(el, list) or not el:
            continue
        if el[0] == "adopted":
            adopted = el[1] if len(el) > 1 else None
        elif el[0] == "item":
            item: dict[str, object] = {}
            for sub in el[1:]:
                pair = _pair(sub)
                if pair is not None:
                    item[pair[0]] = pair[1]
            for field in ("id", "status", "title", "body"):
                if field not in item:
                    raise ParseError(f"{path}: an item is missing a {field!r} field")
            items.append(item)
    return adopted, items


def _status(item: dict[str, object]) -> str:
    status = str(item["status"])
    return status if status in STATUS_ORDER else "candidate"


def render(adopted: object, items: list[dict[str, object]]) -> str:
    lines: list[str] = []
    lines.append("# serialize.py roadmap")
    lines.append("")
    header = "The canonical source of this roadmap is [docs/roadmap.sexp](docs/roadmap.sexp); ROADMAP.md is rendered from it by `tests/roadmap_render.py`, so edit the sexp, never this file."
    if adopted is not None:
        header += f" Adopted {adopted}."
    lines.append(header)
    lines.append("")
    grouped: dict[str, list[dict[str, object]]] = {s: [] for s in STATUS_ORDER}
    for item in items:
        grouped[_status(item)].append(item)
    for status in STATUS_ORDER:
        group = grouped[status]
        if not group:
            continue
        lines.append(f"## {STATUS_LABEL[status]}")
        lines.append("")
        for item in sorted(group, key=lambda it: str(it["id"])):
            lines.append(f"### {item['id']} — {item['title']}")
            lines.append("")
            body = str(item["body"])
            for para in body.split("\n"):
                para = para.strip()
                if para:
                    lines.append(para)
            lines.append("")
    while lines and lines[-1] == "":
        lines.pop()
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: <python> -I tests/roadmap_render.py docs/roadmap.sexp ROADMAP.md", file=sys.stderr)
        return 2
    src, dst = argv
    adopted, items = load(src)
    md = render(adopted, items)
    with open(dst, "w", encoding="utf-8") as f:
        f.write(md)
    print(f"roadmap: {dst} rendered from {src} ({len(items)} items)", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
