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

WAYLAND_XML   := $(shell $(PKG_CONFIG) --variable=pkgdatadir wayland-client)/wayland.xml
XDG_SHELL_XML := $(shell $(PKG_CONFIG) --variable=pkgdatadir wayland-protocols)/stable/xdg-shell/xdg-shell.xml

BINDINGS := $(GENERATED)/wayland.c3 $(GENERATED)/xdg_shell.c3 $(GENERATED)/xdg-shell-protocol.c

C3C_FLAGS := --threads 4

.PHONY: all dev release clean

all: dev

dev: prepare
	$(C3C) build baremtty $(C3C_FLAGS)

release: prepare
	$(C3C) build baremtty-release $(C3C_FLAGS)

clean:
	rm -rf $(BUILD)

# c3c does not create nested output directories.
.PHONY: prepare
prepare: $(BINDINGS)
	@mkdir -p $(BUILD)/obj $(BUILD)/obj-release $(BUILD)/dev $(BUILD)/release

$(TOOLS)/wayland_bindings: tools/wayland_bindings.c3
	@mkdir -p $(TOOLS)
	$(C3C) compile -O0 --build-dir $(TOOLS) -o $@ $< $(C3C_FLAGS)

$(GENERATED)/wayland.c3: $(WAYLAND_XML) $(TOOLS)/wayland_bindings
	@mkdir -p $(GENERATED)
	$(TOOLS)/wayland_bindings $< $@

$(GENERATED)/xdg_shell.c3: $(XDG_SHELL_XML) $(TOOLS)/wayland_bindings
	@mkdir -p $(GENERATED)
	$(TOOLS)/wayland_bindings $< $@

$(GENERATED)/xdg-shell-protocol.c: $(XDG_SHELL_XML)
	@mkdir -p $(GENERATED)
	$(WAYLAND_SCANNER) private-code $< $@
