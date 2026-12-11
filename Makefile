# kiyoctl - build with the Xcode command line tools (xcode-select --install). No other dependencies.
PREFIX ?= /usr/local
ARCHS  ?= -arch arm64 -arch x86_64
CFLAGS ?= -O2 -Wall -Wextra

all: kiyoctl kiyo-sharp
	@echo "Built. Read TERMS.md before you install: it says what kiyoctl does and does not do."

kiyoctl: kiyoctl.c gamer.c gamer.h version.h
	$(CC) $(CFLAGS) $(ARCHS) -mmacosx-version-min=10.13 -o $@.new kiyoctl.c gamer.c -framework IOKit -framework CoreFoundation -framework CoreMediaIO -framework Security
	mv $@.new $@

kiyo-sharp: kiyo-sharp.m sharp.h parse.h
	$(CC) $(CFLAGS) $(ARCHS) -mmacosx-version-min=10.15 -fobjc-arc -o $@.new $< \
		-framework AVFoundation -framework CoreMedia -framework CoreVideo -framework Foundation
	mv $@.new $@

# The glare-aware focus score (sharp.h) on a drawn scene: no camera needed, CI runs it.
test-sharp: test_sharp.c sharp.h
	$(CC) $(CFLAGS) -o test_sharp $<
	./test_sharp

# GAMER mode core (gamer.c): lowers and restores child processes it starts itself; no camera, CI runs it.
test-gamer: test_gamer.c gamer.c gamer.h
	$(CC) $(CFLAGS) -o test_gamer test_gamer.c gamer.c
	./test_gamer

test: kiyoctl test-gamer
	sh test-guard.sh && sh test.sh

# The terms come first: install goes ahead only after you type OK (or set ACCEPT_TERMS=1 once you have read them).
terms:
	@cat TERMS.md; echo; \
	if [ "$(ACCEPT_TERMS)" = 1 ]; then echo "Terms accepted (ACCEPT_TERMS=1)."; \
	elif [ -t 0 ]; then printf 'Type OK to accept the terms and install: '; read a; \
		case "$$a" in OK|ok|Ok) ;; *) echo "Not installed: the terms were not accepted."; exit 1;; esac; \
	else echo "Not installed: read TERMS.md, then run again with ACCEPT_TERMS=1."; exit 1; fi

install: all terms
	install -d $(PREFIX)/bin
	install -m 755 kiyoctl kiyo-sharp $(PREFIX)/bin/

# macOS installer: dist/KiyoStudio-<version>.pkg (version from version.h). See installer/build-pkg.sh.
pkg:
	sh installer/build-pkg.sh

uninstall:
	rm -f $(PREFIX)/bin/kiyoctl $(PREFIX)/bin/kiyo-sharp

# Everything kiyoctl saved for you: settings, per-app settings and the guard log. Run it as yourself (no sudo).
uninstall-data:
	rm -rf "$(HOME)/.kiyoctl" "$(HOME)/.kiyoctl-guard.log" "$(HOME)/.kiyoctl.d"
	@echo "kiyoctl settings, per-app settings and guard log removed."

clean:
	rm -rf kiyoctl kiyo-sharp test_sharp test_gamer *.new

.PHONY: all test test-sharp test-gamer terms install pkg uninstall uninstall-data clean
