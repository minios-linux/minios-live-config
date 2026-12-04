# Makefile

## live-config(7) - System Configuration Components
## Copyright (C) 2016-2020 The Debian Live team
## Copyright (C) 2006-2015 Daniel Baumann <mail@daniel-baumann.ch>
##
## This program comes with ABSOLUTELY NO WARRANTY; for details see COPYING.
## This is free software, and you are welcome to redistribute it
## under certain conditions; see COPYING for details.


SHELL := sh -e

LANGUAGES = $(shell cd manpages/po && ls)

SCRIPTS = backend/*/*.init frontend/* components/*
CAPABILITIES_JSON = capabilities/minios-live-config.json
CC ?= cc
PKG_CONFIG ?= pkg-config
CFLAGS ?= -O2 -g
GLIB_CFLAGS = $(shell $(PKG_CONFIG) --cflags glib-2.0)
GLIB_LIBS = $(shell $(PKG_CONFIG) --libs glib-2.0)
MERGER = build/minios-update-dpkg-merge
MERGER_SOURCE = src/minios-update-dpkg-merge.c
STATE_TOOL = build/minios-dpkg-state
LOCK_SOURCE = src/minios-dpkg-lock.c
LOCK_FILES = $(LOCK_SOURCE) src/minios-dpkg-lock.h

.PHONY: all build test test-sanitize install clean distclean reinstall

all: build

test: build
	@echo -n "Checking for syntax errors"

	@for SCRIPT in $(SCRIPTS); \
	do \
		bash -n $${SCRIPT}; \
		echo -n "."; \
	done

	@echo " done."

	@echo -n "Validating capabilities inventory"
	@./scripts/validate-capabilities "$(CAPABILITIES_JSON)"
	@echo " done."

	@sh tests/minios-update-dpkg-native.sh
	@sh tests/minios-update-dpkg-regressions.sh
	@sh tests/dpkg-state.sh "$(CURDIR)/$(STATE_TOOL)"
	@bats tests/*.bats

build: $(MERGER) $(STATE_TOOL)

$(STATE_TOOL): src/minios-dpkg-state.c $(LOCK_FILES) Makefile
	mkdir -p build
	$(CC) $(CPPFLAGS) $(GLIB_CFLAGS) $(CFLAGS) -std=c11 -Wall -Wextra $(LDFLAGS) -o $@ $< $(LOCK_SOURCE) $(GLIB_LIBS)

$(MERGER): $(MERGER_SOURCE) $(LOCK_FILES) Makefile
	mkdir -p build
	$(CC) $(CPPFLAGS) $(GLIB_CFLAGS) $(CFLAGS) -std=c11 -Wall -Wextra $(LDFLAGS) -o $@ $< $(LOCK_SOURCE) $(GLIB_LIBS)

build/minios-update-dpkg-merge-sanitize: $(MERGER_SOURCE) $(LOCK_FILES) Makefile
	mkdir -p build
	$(CC) $(CPPFLAGS) $(GLIB_CFLAGS) $(CFLAGS) -O1 -g -std=c11 -Wall -Wextra -fsanitize=address,undefined -fno-omit-frame-pointer -no-pie $(LDFLAGS) -o $@ $< $(LOCK_SOURCE) $(GLIB_LIBS)

build/minios-dpkg-state-sanitize: src/minios-dpkg-state.c $(LOCK_FILES) Makefile
	mkdir -p build
	$(CC) $(CPPFLAGS) $(GLIB_CFLAGS) $(CFLAGS) -O1 -g -std=c11 -Wall -Wextra -fsanitize=address,undefined -fno-omit-frame-pointer -no-pie $(LDFLAGS) -o $@ $< $(LOCK_SOURCE) $(GLIB_LIBS)

test-sanitize: build/minios-update-dpkg-merge-sanitize build/minios-dpkg-state-sanitize
	MERGE_C_BINARY=$(CURDIR)/build/minios-update-dpkg-merge-sanitize sh tests/minios-update-dpkg-native.sh
	MERGE_C_BINARY=$(CURDIR)/build/minios-update-dpkg-merge-sanitize sh tests/minios-update-dpkg-regressions.sh
	sh tests/dpkg-state.sh "$(CURDIR)/build/minios-dpkg-state-sanitize"

install: build
	# Installing backend
	mkdir -p $(DESTDIR)/etc/init.d
	cp backend/sysvinit/live-config.init $(DESTDIR)/etc/init.d/live-config
	install -m 0755 backend/sysvinit/minios-dracut-exitrd.init \
		$(DESTDIR)/etc/init.d/minios-dracut-exitrd

	mkdir -p $(DESTDIR)/usr/lib/systemd/system $(DESTDIR)/usr/lib/systemd/system-generators
	cp backend/systemd/live-config.systemd $(DESTDIR)/usr/lib/systemd/system/live-config.service
	cp backend/systemd/live-config-getty-generator $(DESTDIR)/usr/lib/systemd/system-generators/

	# Installing frontend and components
	mkdir -p $(DESTDIR)/usr/bin $(DESTDIR)/usr/sbin $(DESTDIR)/usr/lib/live/config
	cp frontend/live-* $(DESTDIR)/usr/bin
	cp frontend/minios-* $(DESTDIR)/usr/sbin
	cp frontend/*.sh $(DESTDIR)/usr/lib/live/
	install -m 0755 $(MERGER) $(DESTDIR)/usr/lib/live/minios-update-dpkg-merge
	install -m 0755 $(STATE_TOOL) $(DESTDIR)/usr/bin/minios-dpkg-state
	cp components/* $(DESTDIR)/usr/lib/live/config

	mkdir -p $(DESTDIR)/var/lib/live/config

	# Installing shared data
	mkdir -p $(DESTDIR)/usr/share/live/config/user-default-groups.d
	cp -r VERSION share/* $(DESTDIR)/usr/share/live/config

	# Installing capabilities registry (schema 1)
	install -D -m 0644 "$(CAPABILITIES_JSON)" \
		"$(DESTDIR)/usr/share/minios/capabilities/minios-live-config.json"
	./scripts/validate-capabilities "$(DESTDIR)/usr/share/minios/capabilities/minios-live-config.json"

	# Installing docs
	mkdir -p $(DESTDIR)/usr/share/doc/live-config
	cp -r COPYING examples $(DESTDIR)/usr/share/doc/live-config

	# Installing manpages
	for MANPAGE in manpages/en/*; \
	do \
		SECTION="$$(basename $${MANPAGE} | awk -F. '{ print $$2 }')"; \
		install -D -m 0644 $${MANPAGE} $(DESTDIR)/usr/share/man/man$${SECTION}/$$(basename $${MANPAGE}); \
	done

	for LANGUAGE in $(LANGUAGES); \
	do \
		for MANPAGE in manpages/$${LANGUAGE}/*; \
		do \
			SECTION="$$(basename $${MANPAGE} | awk -F. '{ print $$3 }')"; \
			install -D -m 0644 $${MANPAGE} $(DESTDIR)/usr/share/man/$${LANGUAGE}/man$${SECTION}/$$(basename $${MANPAGE} .$${LANGUAGE}.$${SECTION}).$${SECTION}; \
		done; \
	done

clean:
	rm -rf build

distclean: clean
	@echo "Nothing to distclean."

reinstall: uninstall install
