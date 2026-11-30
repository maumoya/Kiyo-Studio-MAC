# kiyoctl - build with the Xcode command line tools (xcode-select --install). No other dependencies.
PREFIX ?= /usr/local
ARCHS  ?= -arch arm64 -arch x86_64
CFLAGS ?= -O2 -Wall -Wextra
APP     = KiyoBar.app

all: kiyoctl kiyo-sharp

kiyoctl: kiyoctl.c
	$(CC) $(CFLAGS) $(ARCHS) -mmacosx-version-min=10.13 -o $@.new $< -framework IOKit -framework CoreFoundation
	mv $@.new $@

kiyo-sharp: kiyo-sharp.m
	$(CC) $(CFLAGS) $(ARCHS) -mmacosx-version-min=10.15 -fobjc-arc -o $@.new $< \
		-framework AVFoundation -framework CoreMedia -framework CoreVideo -framework Foundation
	mv $@.new $@

# The menu-bar app: one Swift file, with kiyoctl inside the bundle. Signed ad hoc (no developer account needed).
app: kiyoctl kiyo-sharp app/KiyoBar.swift app/Info.plist
	rm -rf $(APP) && mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	swiftc -O -target arm64-apple-macos11 -o $(APP)/Contents/MacOS/KiyoBar.arm64 app/KiyoBar.swift
	swiftc -O -target x86_64-apple-macos10.15 -o $(APP)/Contents/MacOS/KiyoBar.x86_64 app/KiyoBar.swift
	lipo -create -output $(APP)/Contents/MacOS/KiyoBar $(APP)/Contents/MacOS/KiyoBar.arm64 $(APP)/Contents/MacOS/KiyoBar.x86_64
	rm $(APP)/Contents/MacOS/KiyoBar.arm64 $(APP)/Contents/MacOS/KiyoBar.x86_64
	cp app/Info.plist $(APP)/Contents/Info.plist
	cp kiyoctl $(APP)/Contents/Resources/kiyoctl
	cp kiyo-sharp $(APP)/Contents/Resources/kiyo-sharp
	codesign --force --deep -s - $(APP)

test: kiyoctl
	sh test.sh

install: all
	install -d $(PREFIX)/bin
	install -m 755 kiyoctl kiyo-sharp $(PREFIX)/bin/

uninstall:
	rm -f $(PREFIX)/bin/kiyoctl $(PREFIX)/bin/kiyo-sharp

clean:
	rm -rf kiyoctl kiyo-sharp $(APP) *.new

.PHONY: all app test install uninstall clean
