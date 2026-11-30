# kiyoctl - build with the Xcode command line tools (xcode-select --install). No other dependencies.
PREFIX ?= /usr/local
ARCHS  ?= -arch arm64 -arch x86_64
CFLAGS ?= -O2 -Wall -Wextra

all: kiyoctl kiyo-sharp

kiyoctl: kiyoctl.c
	$(CC) $(CFLAGS) $(ARCHS) -mmacosx-version-min=10.13 -o $@.new $< -framework IOKit -framework CoreFoundation -framework CoreMediaIO -framework Security
	mv $@.new $@

kiyo-sharp: kiyo-sharp.m
	$(CC) $(CFLAGS) $(ARCHS) -mmacosx-version-min=10.15 -fobjc-arc -o $@.new $< \
		-framework AVFoundation -framework CoreMedia -framework CoreVideo -framework Foundation
	mv $@.new $@


test: kiyoctl
	sh test-guard.sh && sh test.sh

install: all
	install -d $(PREFIX)/bin
	install -m 755 kiyoctl kiyo-sharp $(PREFIX)/bin/

uninstall:
	rm -f $(PREFIX)/bin/kiyoctl $(PREFIX)/bin/kiyo-sharp

clean:
	rm -rf kiyoctl kiyo-sharp *.new

.PHONY: all test install uninstall clean
