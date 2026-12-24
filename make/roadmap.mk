# make/roadmap.mk: render ROADMAP.md from docs/roadmap.sexp.
.PHONY: roadmap
roadmap:
	$(call need,PYTHON_FLOOR)
	$(PYTHON_FLOOR) -I tests/roadmap_render.py docs/roadmap.sexp ROADMAP.md
