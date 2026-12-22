# MacTabs — autoscrolling tab viewer as a native Mac app.
# make            build build.noindex/MacTabs.app
# make run        build and launch
# make test       build + drive the app through the FIFO harness (tests/ui.sh; no focus steal)
# make test-full  the same plus the real-keystroke leg (steals focus — leave the Mac alone)
# make install    copy the bundle to ~/Applications
# make reload     install, and if MacTabs is running, reopen it in the background (no focus steal)
APP    := MacTabs
# ".noindex" keeps Spotlight out, and the bundle is updated in place: deleting and remaking it looks
# to macOS like an app uninstalled and installed, and it recomputes its app suggestions each time.
BUILD  := build.noindex
BUNDLE := $(BUILD)/$(APP).app
REL    := .build/release

all: $(BUNDLE)

$(BUNDLE): $(wildcard Sources/*/*.swift) Package.swift res/Info.plist
	swift build -c release
	mkdir -p $(BUNDLE)/Contents/MacOS $(BUNDLE)/Contents/Resources
	rsync -a $(REL)/$(APP) $(BUNDLE)/Contents/MacOS/
	rsync -a --delete $(REL)/*.bundle $(BUNDLE)/Contents/Resources/
	cp res/Info.plist $(BUNDLE)/Contents/
	cp tests/fixtures/sample.tab "$(BUNDLE)/Contents/Resources/Traditional - House of the Rising Sun.tab"
	@[ -f res/$(APP).icns ] && cp res/$(APP).icns $(BUNDLE)/Contents/Resources/ || true
	printf 'APPL????' > $(BUNDLE)/Contents/PkgInfo
	codesign --force --sign - $(BUNDLE)
	@echo "→ $(BUNDLE)"

run: all
	open $(BUNDLE)

test: all
	tests/ui.sh

test-full: all
	FULL=1 tests/ui.sh

install: all
	mkdir -p ~/Applications
	rsync -a --delete $(BUNDLE) ~/Applications/

reload: install
	@if pgrep -x MacTabs >/dev/null; then osascript -e 'tell application "MacTabs" to quit'; sleep 1; open -g ~/Applications/$(APP).app; fi

clean:
	rm -rf $(BUILD) .build

.PHONY: all run test test-full install reload clean
