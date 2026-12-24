# serialize.py roadmap

The canonical source of this roadmap is [docs/roadmap.sexp](docs/roadmap.sexp); ROADMAP.md is rendered from it by `tests/roadmap_render.py`, so edit the sexp, never this file.

## Candidate

### rd-0002 — A benchmark harness against the C++ reference

IMPLEMENTING.md makes speed part of the job: time each operation and
compare with the C++ implementation, so a regression in throughput is caught
at review rather than after a release.

### rd-0003 — Split read_ and write_ convenience forms

Offer split write forms (and typed conveniences) for code that only
reads or only writes, under the conditions U15 sets: each wire-identical to
its unified form and making every write-misuse check that form makes.

## Done

### rd-0001 — Port the serialize wire format to Python

The package carries the three streams, Ref, the refusal list and
the reference helpers at wire format 2.1; it passes the vendored corpus vector
for vector and keeps the uniform behaviour rules U1 to U16 of
IMPLEMENTING.md.
