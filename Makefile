SWIPL ?= swipl
SWIPL_LD ?= swipl-ld
PKG_CONFIG ?= pkg-config
PREFIX ?= /usr/local
BINDIR ?= $(PREFIX)/bin
PACKDIR ?= $(PREFIX)/share/swi-prolog/pack
DESTDIR ?=
INSTALL ?= install
PACK_NAME := prolog_rlm
VERSION := $(shell sed -n "s/^version('\([^']*\)').*/\1/p" pack.pl)

SHARED_OBJECT_EXTENSION := $(shell $(SWIPL) -q -g "current_prolog_flag(shared_object_extension,E),write(E),halt.")

TREE_SITTER_CFLAGS := $(shell $(PKG_CONFIG) --cflags tree-sitter)
TREE_SITTER_LIBS := $(shell $(PKG_CONFIG) --libs tree-sitter)

FOREIGN_DIR := foreign
TREE_SITTER_FOREIGN := $(FOREIGN_DIR)/rlm_tree_sitter.$(SHARED_OBJECT_EXTENSION)
TREE_SITTER_SOURCES := \
	c/rlm_tree_sitter.c \
	c/rlm_tree_sitter_support.c \
	c/rlm_tree_sitter_lifetime.c \
	c/rlm_tree_sitter_language.c \
	c/rlm_tree_sitter_parser.c \
	c/rlm_tree_sitter_node.c \
	c/rlm_tree_sitter_query.c

.PHONY: all install dist research-approval tree-sitter-ffi tree-sitter-test-grammars tree-sitter-test clean

# SWI's pack installer invokes both the default build and `make install` when a
# Makefile is present. The core Prolog pack has no mandatory generated/native
# artifacts, so both phases intentionally succeed without compiling optional
# parser support.
all:
	@true

install: all
	$(INSTALL) -d "$(DESTDIR)$(PACKDIR)/$(PACK_NAME)"
	cp -R pack.pl prolog bin app skills "$(DESTDIR)$(PACKDIR)/$(PACK_NAME)/"
	$(INSTALL) -d "$(DESTDIR)$(BINDIR)"
	sed -e 's|@PACKDIR@|$(PACKDIR)|g' -e 's|@ENTRY@|prolog-rlm|g' \
		scripts/prolog-rlm-launcher.sh.in > "$(DESTDIR)$(BINDIR)/prolog-rlm"
	chmod 755 "$(DESTDIR)$(BINDIR)/prolog-rlm"
	sed -e 's|@PACKDIR@|$(PACKDIR)|g' -e 's|@ENTRY@|prolog-rlm-zara|g' \
		scripts/prolog-rlm-launcher.sh.in > "$(DESTDIR)$(BINDIR)/prolog-rlm-zara"
	chmod 755 "$(DESTDIR)$(BINDIR)/prolog-rlm-zara"

dist:
	mkdir -p dist
	git archive --format=tar.gz --prefix=prolog-rlm-$(VERSION)/ \
		-o dist/prolog-rlm-$(VERSION).tar.gz HEAD

research-approval:
	$(SWIPL) -q -s scripts/validate_research_approval.pl

tree-sitter-ffi: $(TREE_SITTER_FOREIGN)

$(TREE_SITTER_FOREIGN): $(TREE_SITTER_SOURCES) c/rlm_tree_sitter_internal.h
	@mkdir -p $(FOREIGN_DIR)
	$(SWIPL_LD) -shared -o $@ $(TREE_SITTER_SOURCES) $(TREE_SITTER_CFLAGS) $(TREE_SITTER_LIBS) -pthread -ldl

tree-sitter-test-grammars:
	./scripts/build-tree-sitter-test-grammars.sh

tree-sitter-test: tree-sitter-ffi tree-sitter-test-grammars
	$(SWIPL) -q -s test/run_tree_sitter_tests.pl

clean:
	rm -f $(TREE_SITTER_FOREIGN)
	rm -rf test/fixtures/tree-sitter
