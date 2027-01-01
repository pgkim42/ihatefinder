APP = IHateFinder.app
BIN = $(APP)/Contents/MacOS

DIST = dist
RELEASE_APP = $(DIST)/$(APP)
RELEASE_FLAGS = -c release --arch arm64 --arch x86_64
# The system forgets what an app may read when its signature changes, as an ad-hoc one does with every build.
# Name a certificate from your keychain to keep the permissions: make run SIGN="Apple Development"
SIGN ?= -
VERSION ?= $(shell /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Support/Info.plist)
BUILD ?= 1
DMG = $(DIST)/IHateFinder-$(VERSION).dmg

.PHONY: test safety-stress safety-replay lint check hooks build run release-app dmg release

test:
	unset IHF_SAFETY_REPLAY IHF_SAFETY_COUNT IHF_SAFETY_SEED; swift test

safety-stress:
	unset IHF_SAFETY_REPLAY; \
	IHF_SAFETY_COUNT="$${COUNT-1000}" IHF_SAFETY_SEED="$${SEED-}" swift test --filter TransferPropertyTests

safety-replay:
	@set -eu; \
	file="$${CASE-}"; \
	case "$$file" in /*) ;; *) file="$$PWD/$$file" ;; esac; \
	if [ ! -f "$$file" ] || [ "$$(stat -Lf %z "$$file")" -gt 2097152 ]; then \
		echo 'Usage: make safety-replay CASE=path/to/case.json (max 2 MiB)' >&2; exit 2; \
	fi; \
	suite=$$(plutil -extract suite raw -expect string "$$file"); \
	case "$$suite" in \
		transfer) filter=TransferPropertyTests ;; \
		actions) filter=testReplayFileActions ;; \
		*) echo 'Unknown safety suite' >&2; exit 2 ;; \
	esac; \
	IHF_SAFETY_REPLAY="$$file" swift test --filter "$$filter"

# Strict: warnings fail, and inline `swiftlint:disable` is itself an error.
lint:
	swiftlint lint --strict --quiet

check: test lint

# Run `make check` before every push from this clone.
hooks:
	git config core.hooksPath .githooks

build:
	swift build
	rm -rf $(APP)
	mkdir -p $(BIN) $(APP)/Contents/Resources
	cp .build/debug/IHateFinder $(BIN)/IHateFinder
	cp Support/AppIcon.icns $(APP)/Contents/Resources/
	cp Support/Info.plist $(APP)/Contents/Info.plist
	codesign --force --deep --sign "$(SIGN)" $(APP)

run: build
	open $(APP)

# Universal (Apple Silicon + Intel) build.
release-app:
	swift build $(RELEASE_FLAGS)
	rm -rf $(RELEASE_APP)
	mkdir -p $(RELEASE_APP)/Contents/MacOS $(RELEASE_APP)/Contents/Resources
	cp Support/AppIcon.icns $(RELEASE_APP)/Contents/Resources/
	cp "$$(swift build $(RELEASE_FLAGS) --show-bin-path)/IHateFinder" $(RELEASE_APP)/Contents/MacOS/IHateFinder
	cp Support/Info.plist $(RELEASE_APP)/Contents/Info.plist
	plutil -replace CFBundleShortVersionString -string "$(VERSION)" $(RELEASE_APP)/Contents/Info.plist
	plutil -replace CFBundleVersion -string "$(BUILD)" $(RELEASE_APP)/Contents/Info.plist
	codesign --force --deep --sign "$(SIGN)" $(RELEASE_APP)

dmg: release-app
	rm -rf $(DIST)/dmg $(DMG)
	mkdir -p $(DIST)/dmg
	ditto $(RELEASE_APP) $(DIST)/dmg/$(APP)
	ln -s /Applications $(DIST)/dmg/Applications
	hdiutil create -volname IHateFinder -srcfolder $(DIST)/dmg -fs HFS+ -format UDZO -ov $(DMG)
	rm -rf $(DIST)/dmg

# Checks and builds here, then tags the pushed commit and publishes the DMG: make release VERSION=0.2.0
release:
	@Support/release.sh "$(if $(filter command line,$(origin VERSION)),$(VERSION))"
