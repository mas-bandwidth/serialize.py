; serialize.py roadmap: ideas and wanted features.
;
; ROADMAP.md is rendered from this file by tests/roadmap_render.py on `make
; roadmap`; edit this file, never the rendering. Statuses are candidate,
; planned, in-progress and done, in that order of display.

(roadmap
  (item
    (id rd-0001)
    (status done)
    (title "Port the serialize wire format to Python")
    (body "The package carries the three streams, Ref, the refusal list and
the reference helpers at wire format 2.1; it passes the vendored corpus vector
for vector and keeps the uniform behaviour rules U1 to U16 of
IMPLEMENTING.md."))

  (item
    (id rd-0002)
    (status candidate)
    (title "A benchmark harness against the C++ reference")
    (body "IMPLEMENTING.md makes speed part of the job: time each operation and
compare with the C++ implementation, so a regression in throughput is caught
at review rather than after a release."))

  (item
    (id rd-0003)
    (status candidate)
    (title "Split read_ and write_ convenience forms")
    (body "Offer split write forms (and typed conveniences) for code that only
reads or only writes, under the conditions U15 sets: each wire-identical to
its unified form and making every write-misuse check that form makes.")))
