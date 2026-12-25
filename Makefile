# Binnacle — a Kubernetes client for macOS
#
# Quick start:
#   make           # debug-builds via SwiftPM into ./build/Binnacle.app
#   make run       # build + launch
#   make check     # compile only, no bundling/signing (agent / CI gate)
#   make test      # run the SwiftPM test suite
#   make install   # copy to /Applications/ and register with LaunchServices
#   make help      # full target list
#
# `swift build` and ./build.sh build the Mac app without an Xcode project. Xcode
# supplies only the toolchain (swift / codesign / notarytool / stapler). `make ios` builds
# the iPhone and iPad app with XcodeGen and xcodebuild. `make dist` produces a
# signed-and-stapled release zip once signing identities are configured.

CONFIG       := debug
APP          := build/Binnacle.app
LSREGISTER   := /System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister
MIN_MACOS    := 26
MIN_SWIFT    := 6.0

# The Xcode this repository builds with. `xcodes install` and `xcodes select` read the same file.
# xcodes installs Xcode <version> as Xcode-<version>.0.app, and GitHub's runners install it as Xcode_<version>.app.
# When one of those exists, every command make runs uses it, whatever `xcode-select` points at.
XCODE_VERSION := $(shell cat .xcode-version)
XCODE_APP     := $(firstword $(wildcard $(foreach v,$(XCODE_VERSION) $(XCODE_VERSION).0,/Applications/Xcode-$(v).app /Applications/Xcode_$(v).app)))
ifneq ($(XCODE_APP),)
export DEVELOPER_DIR := $(XCODE_APP)/Contents/Developer
endif

APP_NAME      := Binnacle
# build.sh writes this file.
ENTITLEMENTS  := build/Binnacle.entitlements
IOS_PROJECT   := Mobile/BinnacleMobile.xcodeproj
IOS_APP       := build/ios/Build/Products/Debug-iphonesimulator/Binnacle.app
IOS_ARCHIVE   := build/Binnacle.xcarchive

# ---------------------------------------------------------------------------
# Release variables
# ---------------------------------------------------------------------------
# Version is resolved in this order:
#   1. VERSION=... on the command line (one-off testing, no tag needed).
#   2. An exact `vX.Y.Z` git tag at HEAD (the canonical `make dist` path).
#   3. The VERSION file at the repo root (preview the pipeline pre-tag).
GIT_TAG_VERSION := $(shell git describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null | sed 's/^v//')
FILE_VERSION    := $(shell test -f VERSION && sed -n '1p' VERSION | tr -d '[:space:]')
VERSION         ?= $(or $(GIT_TAG_VERSION),$(FILE_VERSION))

DIST_DIR      := dist
NOTARY_ZIP    := $(DIST_DIR)/$(APP_NAME)-$(VERSION)-notary.zip
# mise's github backend picks a release asset by the OS and architecture in its name.
RELEASE_ZIP   := $(DIST_DIR)/$(APP_NAME)-$(VERSION)-macos-arm64.zip

# Dev signing identity (used by ./build.sh). Falls back to ad-hoc ("-") if
# the named identity is missing — fine for `make run` on your own machine.
DEV_IDENTITY  ?= -

# Distribution signing. Developer ID + hardened runtime + notarization.
# Pass TEAM_ID or CERT_NAME to `make dist`.
TEAM_ID       ?=
CERT_NAME     ?= $(if $(TEAM_ID),Developer ID Application: Bojan Rajkovic ($(TEAM_ID)),)

# The keychain profile that holds the notary API key. `make notary-setup` stores it.
# NOTARY_KEYCHAIN names a keychain other than the default, such as a temporary one in CI.
NOTARY_PROFILE  ?= binnacle-notary
NOTARY_KEYCHAIN ?=
NOTARY_KEYCHAIN_ARG := $(if $(NOTARY_KEYCHAIN),--keychain "$(NOTARY_KEYCHAIN)",)

PROVISION_PROFILE ?=

.PHONY: all deps build check ios ios-project ios-archive testflight test release run clean install uninstall register help \
        icon check-version notary-setup sign zip-notary notarize staple zip-release \
        checksum verify-release dist github-release print-version kind-up kind-down test-kind

all: build

help:
	@echo "Build:"
	@echo "  make / build      Build $(CONFIG) into ./$(APP)  (default)"
	@echo "  check             Compile only (swift build) — no bundle/sign; CI/agent gate"
	@echo "  ios               Build the iPhone and iPad app for the simulator"
	@echo "  ios-project       Write $(IOS_PROJECT), which you can open in Xcode"
	@echo "  test              Run the SwiftPM test suite"
	@echo "  release           Build release into ./$(APP)"
	@echo "  run               Build and launch $(APP_NAME)"
	@echo "  icon              Regenerate build/AppIcon.icns from scripts/make-icon.swift"
	@echo "  clean             Remove ./build/ ./.build/ ./dist/"
	@echo "  deps              Verify build prerequisites (auto-run before build)"
	@echo ""
	@echo "Test cluster (see plans/testing.md):"
	@echo "  kind-up           Create the binnacle-test kind cluster with Dex and write build/kind/kubeconfig"
	@echo "  kind-down         Delete the binnacle-test cluster and build/kind/"
	@echo "  test-kind         Run KindTests against the binnacle-test cluster (runs kind-up first)"
	@echo ""
	@echo "Local install:"
	@echo "  install           Copy $(APP_NAME).app to /Applications/ and register it"
	@echo "  uninstall         Remove /Applications/$(APP_NAME).app"
	@echo "  register          Refresh LaunchServices for ./$(APP)"
	@echo ""
	@echo "Release pipeline (see plans/build-system.md):"
	@echo "  notary-setup      One-time: store the notary API key in keychain profile $(NOTARY_PROFILE)"
	@echo "  dist              Build → sign → notarize → staple → zip → checksum (needs tag v\$$(VERSION) at HEAD)"
	@echo "  github-release    Upload \$$(RELEASE_ZIP) + .sha256 to the published v\$$(VERSION) release"
	@echo "  ios-archive       Build a signed release archive of the iPhone and iPad app"
	@echo "  testflight        Run ios-archive, then upload the archive to TestFlight"
	@echo "  print-version     Print resolved release VERSION"
	@echo ""
	@echo "  help              Show this message"

# ---------------------------------------------------------------------------
# Prerequisite checks
# ---------------------------------------------------------------------------

deps:
	@echo "→ Checking build prerequisites..."
	@OS_VERSION=$$(sw_vers -productVersion 2>/dev/null); \
	if [ -z "$$OS_VERSION" ]; then \
	  echo "  ✗ Could not detect macOS version. $(APP_NAME) only builds on macOS."; exit 1; \
	fi; \
	OS_MAJOR=$$(echo $$OS_VERSION | cut -d. -f1); \
	if [ $$OS_MAJOR -lt $(MIN_MACOS) ]; then \
	  echo "  ✗ macOS $$OS_VERSION — $(APP_NAME) requires macOS $(MIN_MACOS).0 or newer."; exit 1; \
	fi; \
	echo "  ✓ macOS $$OS_VERSION"
	@command -v swift >/dev/null 2>&1 || { \
	  echo "  ✗ swift not on PATH. Install Xcode (App Store) or the Swift toolchain"; \
	  echo "    from https://swift.org/install/macos/, then re-run."; exit 1; }
	@XCODE_LINE=$$(xcodebuild -version 2>/dev/null | head -1); \
	if [ "$$XCODE_LINE" != "Xcode $(XCODE_VERSION)" ]; then \
	  echo "  ✗ $(APP_NAME) builds with Xcode $(XCODE_VERSION) (.xcode-version). Found: $${XCODE_LINE:-no Xcode}."; \
	  echo "    Install it with: xcodes install"; exit 1; \
	fi; \
	echo "  ✓ $$XCODE_LINE"
	@SW_LINE=$$(swift --version 2>&1 | head -1); \
	echo "  ✓ $$SW_LINE"
	@[ -f Package.swift ] || { echo "  ✗ Package.swift not found. Run make from the repo root."; exit 1; }
	@echo "  ✓ Package.swift present"
	@[ -x ./build.sh ] || { echo "  ✗ ./build.sh missing or not executable."; exit 1; }
	@echo "  ✓ build.sh present"
	@echo "→ Prerequisites OK."

# ---------------------------------------------------------------------------
# Build (delegates to ./build.sh: swift build + bundle + codesign)
# ---------------------------------------------------------------------------

ICON_SCRIPT := scripts/make-icon.swift
APP_ICON    := build/AppIcon.icns
IOS_ICON    := Mobile/App/Assets.xcassets/AppIcon.appiconset/icon.png

# App icon: regenerated when the script changes. The script renders the icon
# at every macOS size and iconutil packages them.
$(APP_ICON): $(ICON_SCRIPT)
	@mkdir -p build
	@swift $(ICON_SCRIPT)
	@iconutil -c icns build/AppIcon.iconset -o $(APP_ICON)
	@echo "✓ $(APP_ICON)"

# The $(APP_ICON) recipe also writes this file, so this recipe runs the script only when the file is
# missing.
$(IOS_ICON): $(APP_ICON)
	@[ -f $@ ] || swift $(ICON_SCRIPT)

icon: $(APP_ICON) $(IOS_ICON)

build: deps $(APP_ICON)
	SIGN_IDENTITY="$(DEV_IDENTITY)" PROVISION_PROFILE="$(PROVISION_PROFILE)" VERSION="$(VERSION)" ./build.sh $(CONFIG)

release: deps $(APP_ICON)
	SIGN_IDENTITY="$(DEV_IDENTITY)" PROVISION_PROFILE="$(PROVISION_PROFILE)" VERSION="$(VERSION)" ./build.sh release

# Compile-only gate — no .app, no signing. CI / agent verification.
check: deps
	swift build -c $(CONFIG)
	@echo "✓ compiles ($(CONFIG))"

# Write the Xcode project for the iPhone and iPad app from Mobile/project.yml. Xcode reads package
# versions from inside the project, so this target copies in Package.resolved, which lists the
# versions that the Mac app uses.
ios-project: deps $(IOS_ICON)
	VERSION="$(VERSION)" mise exec -- xcodegen generate --quiet --spec Mobile/project.yml
	@mkdir -p $(IOS_PROJECT)/project.xcworkspace/xcshareddata/swiftpm
	@cp Package.resolved $(IOS_PROJECT)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
	@echo "✓ $(IOS_PROJECT)"

# Compile the iPhone and iPad app for the simulator. The app needs an ad hoc signature, because an
# unsigned app can't use the Keychain.
ios: ios-project
	xcodebuild build -quiet -project $(IOS_PROJECT) -scheme BinnacleMobile -destination 'generic/platform=iOS Simulator' \
	  -derivedDataPath build/ios -disableAutomaticPackageResolution ARCHS=arm64 CODE_SIGN_IDENTITY=-
	@echo "✓ $(IOS_APP)"

# Build a signed release archive of the iPhone and iPad app. App Store Connect rejects a build number
# that it already has, so the build number is the current time in UTC.
ios-archive: ios-project
	xcodebuild archive -quiet -project $(IOS_PROJECT) -scheme BinnacleMobile -destination 'generic/platform=iOS' \
	  -derivedDataPath build/ios -disableAutomaticPackageResolution -archivePath $(IOS_ARCHIVE) \
	  -allowProvisioningUpdates CURRENT_PROJECT_VERSION=$(shell date -u +%Y%m%d%H%M)
	@echo "✓ $(IOS_ARCHIVE)"
	@echo "  To upload it from Xcode, run 'open $(IOS_ARCHIVE)' and choose Distribute App."

# Use the Apple account that's signed in to Xcode to sign the archive for the App Store and upload it.
testflight: ios-archive
	xcodebuild -exportArchive -archivePath $(IOS_ARCHIVE) -exportOptionsPlist Mobile/ExportOptions.plist \
	  -allowProvisioningUpdates
	@echo "✓ uploaded $(IOS_ARCHIVE) to App Store Connect"

# Run the test suite.
test: deps
	swift test
	@echo "✓ tests pass"

kind-up:
	scripts/kind/up.sh

# Run KindTests against the binnacle-test cluster, creating it first if needed.
test-kind: kind-up
	BINNACLE_KIND_KUBECONFIG=$(CURDIR)/build/kind/kubeconfig swift test --filter KindTests
	@echo "✓ kind tests pass"

kind-down:
	scripts/kind/down.sh

print-version:
	@echo "VERSION=$(VERSION)"
	@echo "  git tag at HEAD: $(if $(GIT_TAG_VERSION),$(GIT_TAG_VERSION),(none))"
	@echo "  VERSION file:    $(if $(FILE_VERSION),$(FILE_VERSION),(missing))"

# ---------------------------------------------------------------------------
# Run / install / register
# ---------------------------------------------------------------------------

run: release
	open "$(APP)"

install: release
	@if [ ! -d "$(APP)" ]; then echo "✗ $(APP) missing — build failed?"; exit 1; fi
	rm -rf /Applications/$(APP_NAME).app
	cp -R "$(APP)" /Applications/
	@echo "✓ copied to /Applications/$(APP_NAME).app"
	$(LSREGISTER) -f /Applications/$(APP_NAME).app
	@echo "✓ registered /Applications/$(APP_NAME).app with LaunchServices"

uninstall:
	@if [ -d /Applications/$(APP_NAME).app ]; then \
	  rm -rf /Applications/$(APP_NAME).app 2>/dev/null || sudo rm -rf /Applications/$(APP_NAME).app; \
	  echo "✓ removed /Applications/$(APP_NAME).app"; \
	else \
	  echo "  (no /Applications/$(APP_NAME).app to remove)"; \
	fi

register: build
	$(LSREGISTER) -f "$(APP)"
	@echo "✓ registered $(APP) with LaunchServices"

# ---------------------------------------------------------------------------
# Clean
# ---------------------------------------------------------------------------

clean:
	rm -rf build .build $(DIST_DIR)
	@echo "✓ removed build/, .build/, and $(DIST_DIR)/"

# ---------------------------------------------------------------------------
# Release pipeline: sign → zip-notary → notarize → staple → zip-release →
# checksum → verify-release. The two-zip dance is on purpose: Apple's notary
# service operates on a zip; stapling writes the ticket back into the .app;
# the zip we distribute must be a fresh one taken AFTER stapling.
#
# Run it from the release's tag:
#
#   git fetch --tags && git checkout v0.1.0 && make dist github-release TEAM_ID=XXXXXXXXXX
# ---------------------------------------------------------------------------

dist: check-version clean release sign zip-notary notarize staple zip-release checksum verify-release
	@echo "✓ release artifact ready: $(RELEASE_ZIP)"
	@echo "  next: make github-release"

check-version:
	@if [ -z "$(GIT_TAG_VERSION)" ]; then \
	  echo "✗ make dist requires an exact 'vX.Y.Z' git tag at HEAD."; \
	  echo "  Publish a release on GitHub, then check out its tag."; \
	  exit 1; \
	fi
	@if [ "$(GIT_TAG_VERSION)" != "$(FILE_VERSION)" ]; then \
	  echo "✗ tag v$(GIT_TAG_VERSION) doesn't match the VERSION file ($(FILE_VERSION))."; \
	  echo "  Bump VERSION to $(GIT_TAG_VERSION) on main before publishing the release."; \
	  exit 1; \
	fi
	@echo "→ release version $(VERSION)"

notary-setup:
	@command -v xcrun >/dev/null 2>&1 || { echo "✗ xcrun not found — install Xcode or the Command Line Tools"; exit 1; }
	@if [ -z "$(NOTARY_KEY)" ] || [ -z "$(NOTARY_KEY_ID)" ] || [ -z "$(NOTARY_ISSUER_ID)" ]; then \
	  echo "✗ make notary-setup needs an App Store Connect API key:"; \
	  echo "    make notary-setup NOTARY_KEY=AuthKey_XXXXXXXXXX.p8 NOTARY_KEY_ID=XXXXXXXXXX NOTARY_ISSUER_ID=<uuid>"; \
	  echo "  Create a key in App Store Connect → Users and Access → Integrations → Team Keys."; \
	  exit 1; \
	fi
	@echo "→ storing the notary API key in keychain profile '$(NOTARY_PROFILE)'"
	xcrun notarytool store-credentials "$(NOTARY_PROFILE)" \
	  --key "$(NOTARY_KEY)" --key-id "$(NOTARY_KEY_ID)" --issuer "$(NOTARY_ISSUER_ID)" \
	  $(NOTARY_KEYCHAIN_ARG)
	@echo "✓ stored. 'make dist' / 'make notarize' will use profile '$(NOTARY_PROFILE)'."

sign: release
	@if [ -z "$(CERT_NAME)" ]; then echo "✗ CERT_NAME required (set TEAM_ID, or pass CERT_NAME=...)"; exit 1; fi
	@echo "→ signing $(APP) as $(CERT_NAME)"
	codesign --force --options runtime --timestamp \
	  --entitlements "$(ENTITLEMENTS)" \
	  --sign "$(CERT_NAME)" "$(APP)"
	codesign --verify --strict --verbose=2 "$(APP)"

zip-notary: sign
	@mkdir -p "$(DIST_DIR)"
	rm -f "$(NOTARY_ZIP)"
	ditto -c -k --keepParent "$(APP)" "$(NOTARY_ZIP)"
	@echo "✓ wrote $(NOTARY_ZIP)"

notarize: zip-notary
	@if [ -z "$(NOTARY_PROFILE)" ]; then \
	  echo "✗ NOTARY_PROFILE is empty. Run 'make notary-setup' once first."; \
	  exit 1; \
	fi
	@echo "→ submitting $(NOTARY_ZIP) via profile '$(NOTARY_PROFILE)' (a few minutes)"
	xcrun notarytool submit "$(NOTARY_ZIP)" \
	  --keychain-profile "$(NOTARY_PROFILE)" $(NOTARY_KEYCHAIN_ARG) \
	  --wait

staple: notarize
	xcrun stapler staple "$(APP)"
	xcrun stapler validate "$(APP)"

# No resource forks or extended attributes: ditto stores them as ._ files, which unzip tools other
# than Archive Utility (mise's included) write into the bundle, breaking its signature.
zip-release: staple
	rm -f "$(RELEASE_ZIP)"
	ditto -c -k --norsrc --noextattr --keepParent "$(APP)" "$(RELEASE_ZIP)"
	@echo "✓ wrote $(RELEASE_ZIP)"

checksum: zip-release
	cd "$(DIST_DIR)" && shasum -a 256 "$$(basename $(RELEASE_ZIP))" > "$$(basename $(RELEASE_ZIP)).sha256"
	@echo "✓ wrote $(RELEASE_ZIP).sha256"

verify-release: zip-release
	spctl --assess --type execute --verbose "$(APP)"
	codesign --verify --deep --strict --verbose=2 "$(APP)"

github-release:
	@if ! command -v gh >/dev/null 2>&1; then echo "✗ gh CLI not installed (brew install gh)"; exit 1; fi
	@if [ -z "$(VERSION)" ]; then echo "✗ VERSION required (tag or override)"; exit 1; fi
	@if [ ! -f "$(RELEASE_ZIP)" ]; then echo "✗ $(RELEASE_ZIP) not found — run make dist first"; exit 1; fi
	@if [ ! -f "$(RELEASE_ZIP).sha256" ]; then echo "✗ $(RELEASE_ZIP).sha256 not found — run make dist first"; exit 1; fi
	@# --clobber lets a re-run of a failed release replace assets an earlier attempt uploaded.
	gh release upload "v$(VERSION)" "$(RELEASE_ZIP)" "$(RELEASE_ZIP).sha256" --clobber
	@echo "✓ uploaded to v$(VERSION)"
