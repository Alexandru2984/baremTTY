# Thin front end for c3c. It prepares the inputs c3c cannot produce by itself (NASM objects
# and Wayland protocol bindings) and forwards everything else to the targets in project.json5.

C3C             ?= c3c
NASM            ?= nasm
PKG_CONFIG      ?= pkg-config
WAYLAND_SCANNER ?= wayland-scanner

BUILD     := build
GENERATED := $(BUILD)/generated
NATIVE    := $(BUILD)/native
TOOLS     := $(BUILD)/tools

PACKAGES := wayland-client wayland-cursor wayland-protocols xkbcommon freetype2 harfbuzz fontconfig libpng16 zlib
ifneq ($(MAKECMDGOALS),clean)
ifneq ($(shell $(PKG_CONFIG) --exists $(PACKAGES) && echo found),found)
$(error Development packages are missing, see docs/building.md. $(shell $(PKG_CONFIG) --print-errors --exists $(PACKAGES) 2>&1))
endif
endif

WAYLAND_XML   := $(shell $(PKG_CONFIG) --variable=pkgdatadir wayland-client)/wayland.xml
PROTOCOLS     := $(shell $(PKG_CONFIG) --variable=pkgdatadir wayland-protocols)

# Extensions, by the names of their files. libwayland itself has the interfaces of the core.
EXTENSIONS := xdg-shell xdg-decoration-unstable-v1 viewporter fractional-scale-v1 presentation-time \
              primary-selection-unstable-v1 text-input-unstable-v3
BINDINGS := $(GENERATED)/wayland.c3 $(foreach name,$(EXTENSIONS),$(GENERATED)/$(name).c3 $(GENERATED)/$(name)-protocol.c)

ASM_OBJECTS  := $(NATIVE)/cpu_features.o $(NATIVE)/fill_rect.o $(NATIVE)/blend_rect.o $(NATIVE)/blend_mask.o
TEST_OBJECTS := $(NATIVE)/abi_probe.o $(NATIVE)/abi_layout.o

# reloc-rel-dword flags every RIP-relative reference, which is exactly what PIE needs.
NASMFLAGS := -f elf64 -g -F dwarf -Wall -Werror -Wno-reloc-rel-dword
C3C_FLAGS := --threads 4

vpath %.asm asm/x86_64 asm/x86_64/framebuffer tests/native

.PHONY: all dev release install uninstall install-terminfo clean \
        test test-debug test-optimized test-wayland test-tmux test-terminfo test-applications test-gnome test-fallback test-memory test-hardening test-crashes test-resources soak everyday workday fuzz \
        bench bench-parser bench-render bench-latency bench-pacing bench-idle bench-build check-benchmarks

all: dev

dev: prepare
	$(C3C) build baremtty $(C3C_FLAGS)

release: prepare
	$(C3C) build baremtty-release $(C3C_FLAGS)

# The two suites are independent: `make -j2 test` runs them side by side.
test: test-debug test-optimized

test-debug: prepare $(TEST_OBJECTS)
	$(C3C) test baremtty-test $(C3C_FLAGS)

test-optimized: prepare $(TEST_OBJECTS)
	$(C3C) test baremtty-test-optimized $(C3C_FLAGS)

# Runs the release binary inside private headless compositors, see the script for its needs.
test-wayland: release
	tests/integration/wayland.sh $(BUILD)/release/baremtty

# Compares the interpretation of control sequences with an installed tmux, seed by seed.
test-tmux: prepare
	$(C3C) build screen-dump $(C3C_FLAGS)
	@printf '%s\n' 1 2 3 4 5 6 7 8 | xargs -P 4 -I % python3 tests/integration/compare_tmux.py $(BUILD)/test/screen-dump 100 %

test-terminfo: prepare
	$(C3C) build screen-dump $(C3C_FLAGS)
	tests/integration/terminfo.sh $(BUILD)/test/screen-dump

# The same with the output of real programs, as far as they are installed.
test-applications: prepare
	$(C3C) build screen-dump $(C3C_FLAGS)
	tests/integration/applications.py $(BUILD)/test/screen-dump

# In a GNOME Shell without a screen, inside of a sandbox.
test-gnome: release
	tests/integration/gnome.py $(BUILD)/release/baremtty

# The unit tests on an emulated CPU without AVX2, and under Valgrind.
test-fallback: test-optimized
	tests/integration/unit_under.sh qemu $(BUILD)/test-optimized/testrun

test-memory: test-optimized
	tests/integration/unit_under.sh valgrind $(BUILD)/test-optimized/testrun

test-hardening: release
	tests/integration/hardening.sh $(BUILD)/release/baremtty

# A program that crashes in several ways has to leave a report each time.
test-crashes: prepare
	$(C3C) build crash-test $(C3C_FLAGS)
	tests/integration/crashes.sh $(BUILD)/test/crash-test

# Memory, files, threads and CPU time under load, against fixed limits. `make soak MINUTES=240` goes on.
test-resources: release
	tests/integration/resources.py $(BUILD)/release/baremtty

MINUTES ?= 10
soak: release
	tests/integration/resources.py --minutes=$(MINUTES) $(BUILD)/release/baremtty

# One window, used like a person would for that long. A file build/everyday/stop ends it after the current round.
everyday: release
	tests/integration/everyday.py --minutes=$(MINUTES) $(BUILD)/release/baremtty

# The same in three windows with eleven tabs, which are never closed or cleared, and jobs that go on in hidden ones.
workday: release
	tests/integration/workday.py --minutes=$(MINUTES) $(if $(HARD),--hard=1) $(BUILD)/release/baremtty

# Fuzzing with AddressSanitizer and coverage: first everything that ever failed, then every target for
# FUZZ_SECONDS. What reaches new code is kept in build/fuzz/corpus for the next time.
FUZZ_SECONDS ?= 20
FUZZ_SEED    ?= 1
FUZZ_TARGETS := terminal split utf8 graphemes config servers ssh keys clipboard uris canvas pictures
fuzz: prepare
	tests/fuzz/build.sh $(BUILD)/fuzz
	@for t in $(FUZZ_TARGETS); do \
		mkdir -p $(BUILD)/fuzz/corpus/$$t; \
		set -- tests/fuzz/regressions/$$t/*; \
		[ ! -e "$$1" ] || $(BUILD)/fuzz/baremtty-fuzz $$t "$$@" || exit 1; \
	done
	@cd $(BUILD)/fuzz && printf '%s\n' $(FUZZ_TARGETS) | xargs -P 4 -I % \
		./baremtty-fuzz % --seconds=$(FUZZ_SECONDS) --seed=$(FUZZ_SEED) --corpus=corpus/% --save=corpus/%

# For the current user by default, so no privileges are needed. The program is renamed into place:
# windows that are open keep the old one.
PREFIX  ?= $(HOME)/.local
DESTDIR ?=
install: release
	install -Dm755 $(BUILD)/release/baremtty $(DESTDIR)$(PREFIX)/bin/.baremtty.new
	mv -f $(DESTDIR)$(PREFIX)/bin/.baremtty.new $(DESTDIR)$(PREFIX)/bin/baremtty
	install -Dm644 data/baremtty.desktop $(DESTDIR)$(PREFIX)/share/applications/baremtty.desktop
	install -Dm644 data/baremtty.svg $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/baremtty.svg

uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/baremtty $(DESTDIR)$(PREFIX)/share/applications/baremtty.desktop \
		$(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/baremtty.svg

install-terminfo:
	tic -x -o $(HOME)/.terminfo terminfo/baremtty.terminfo

# Run one after the other: they must not compete for memory bandwidth.
bench: bench-build
	$(BUILD)/bench/baremtty-bench
	@echo; echo "The same with a C3 reference compiled without auto-vectorization:"
	$(BUILD)/bench/baremtty-bench-scalar

# Interpretation of terminal output alone. benchmarks/terminals/compare.py measures whole terminals.
bench-parser: prepare
	$(C3C) build baremtty-bench-parser $(C3C_FLAGS)
	python3 benchmarks/terminals/compare.py --megabytes=20 --write-workloads=$(BUILD)/bench/workloads
	$(BUILD)/bench/baremtty-bench-parser $(addprefix $(BUILD)/bench/workloads/,plain colored unicode screen short_lines)

bench-render: prepare
	$(C3C) build baremtty-bench-render $(C3C_FLAGS)
	$(BUILD)/bench/baremtty-bench-render 1920x1200 3840x2160@2

# In a compositor without a screen, or with FRAMES=--live on the one you are looking at.
FRAMES ?=
bench-latency bench-pacing bench-idle: bench-%: release
	benchmarks/frames/frames.py $* $(FRAMES)

bench-build: prepare
	$(C3C) build baremtty-bench $(C3C_FLAGS)
	$(C3C) build baremtty-bench-scalar $(C3C_FLAGS)

# Nothing is measured, this only finds out whether the benchmarks still compile.
check-benchmarks: bench-build
	$(C3C) build baremtty-bench-parser $(C3C_FLAGS)
	$(C3C) build baremtty-bench-render $(C3C_FLAGS)

clean:
	rm -rf $(BUILD)

# c3c does not create nested output directories.
.PHONY: prepare
prepare: $(BINDINGS) $(ASM_OBJECTS)
	@mkdir -p $(addprefix $(BUILD)/,obj obj-release obj-test obj-test-optimized obj-bench obj-bench-scalar obj-bench-parser obj-bench-render obj-dump bench dev release test test-optimized)

$(NATIVE)/%.o: %.asm
	@mkdir -p $(NATIVE)
	$(NASM) $(NASMFLAGS) -o $@ $<

$(NATIVE)/abi_layout.o: tests/native/abi_layout.c
	@mkdir -p $(NATIVE)
	$(CC) -c -Wall -Werror $(shell $(PKG_CONFIG) --cflags freetype2 harfbuzz fontconfig wayland-client wayland-cursor) -o $@ $<

$(TOOLS)/wayland_bindings: tools/wayland_bindings.c3
	@mkdir -p $(TOOLS)
	$(C3C) compile -O0 --build-dir $(TOOLS) -o $@ $< $(C3C_FLAGS)

$(GENERATED)/wayland.c3: $(WAYLAND_XML) $(TOOLS)/wayland_bindings
	@mkdir -p $(GENERATED)
	$(TOOLS)/wayland_bindings $< $@

vpath %.xml $(addprefix $(PROTOCOLS)/,stable/xdg-shell stable/viewporter stable/presentation-time \
	staging/fractional-scale unstable/xdg-decoration unstable/primary-selection unstable/text-input)

$(GENERATED)/%.c3: %.xml $(TOOLS)/wayland_bindings
	@mkdir -p $(GENERATED)
	$(TOOLS)/wayland_bindings $< $@

$(GENERATED)/%-protocol.c: %.xml
	@mkdir -p $(GENERATED)
	$(WAYLAND_SCANNER) private-code $< $@
