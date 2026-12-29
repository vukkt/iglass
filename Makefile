# Development tasks. Requires: python3 (palette build), shellcheck and bats-core (lint/tests);
# zsh and fish for their completion tests (skipped without them).

SHELL_FILES := bin/iglass lib/*.sh install.sh tools/*.sh tests/*.bash tests/*.bats completions/iglass.bash

# Suites tagged macos need macOS tools (plutil, defaults); on Linux the rest run. Files tagged as
# a whole are left out there, because newer bats versions fail on a file with no tests to run.
ifeq ($(shell uname -s),Linux)
BATS_FILTER := --filter-tags "!macos"
BATS_FILES := $(shell grep -L '^. bats file_tags=macos' tests/*.bats)
else
BATS_FILTER :=
BATS_FILES := $(wildcard tests/*.bats)
endif
# How many bats files run at the same time.
TEST_JOBS := 4

.PHONY: all palettes themes lint test check-generated check

all: palettes themes

## Rebuild data/palette.json, docs/contrast-report.md and themes/*.itermcolors
palettes:
	python3 tools/build_palettes.py

# Writes the prebuilt files for people who don't use the CLI into the folder $(1): iglass.json
# (iTerm2), ghostty/ (real Liquid Glass for macOS 26+), kitty/ and warp/.
define export_themes
bin/iglass export --terminal iterm2 > $(1)/iglass.json
NO_COLOR=1 bin/iglass export --terminal ghostty --glass native --dir $(1)/ghostty >/dev/null
NO_COLOR=1 bin/iglass export --terminal kitty --dir $(1)/kitty >/dev/null
NO_COLOR=1 IGLASS_PLATFORM=macos bin/iglass export --terminal warp --dir $(1)/warp >/dev/null
endef

## Rebuild the prebuilt files in themes/
themes:
	rm -rf themes/ghostty themes/kitty themes/warp
	$(call export_themes,themes)

lint:
	shellcheck $(SHELL_FILES)

## Run the palette tests, then the bats files, several at a time. Each file's results are printed
## together when it finishes; the biggest files start first, so a long one isn't left for last.
test:
	python3 -m unittest discover -s tests -p 'test_*.py'
	@ls -S $(BATS_FILES) | xargs -P $(TEST_JOBS) -n 1 sh -c ' \
		out=$$(bats $(BATS_FILTER) "$$1" 2>&1) && result=passed || result=FAILED; \
		printf "%s\n%s: %s\n\n" "$$out" "$$1" "$$result"; \
		[ "$$result" = passed ]' sh || \
		{ echo 'Some tests failed: look for "FAILED" and "not ok" above.' >&2; exit 1; }

## Fail when generated files don't match their sources
check-generated:
	python3 tools/build_palettes.py --check
	rm -rf .check-themes && mkdir .check-themes
	$(call export_themes,.check-themes)
	@stale=; for f in iglass.json ghostty kitty warp; do \
		diff -r themes/$$f .check-themes/$$f >/dev/null || \
			{ echo "themes/$$f is out of date: run make themes" >&2; stale=1; }; \
	done; rm -rf .check-themes; [ -z "$$stale" ]

check: lint check-generated test
