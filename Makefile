# Note62 – sestavení a testy. Xcode se bere z /Applications/Xcode.app, pokud není DEVELOPER_DIR zadaný.
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer

PACKAGES := $(sort $(dir $(wildcard Packages/*/Package.swift)))
# Balíčky k testování (závislosti první, SharedUI poslední); jde přepsat: make test TEST_PACKAGES="Packages/VaultKit"
TEST_PACKAGES ?= $(shell python3 scripts/packages.py list --platform macos)
DERIVED  := .build/xcode
# Přímá verze má vlastní DerivedData: oba macOS targety dávají Note62.app a v jedné složce by se přepisovaly
DERIVED_DIRECT := .build/xcode-direct
# Bez podpisu, aby šlo sestavit i bez vývojářského účtu; pro podepsaný build přepište SIGNING=
SIGNING  ?= CODE_SIGNING_ALLOWED=NO

.PHONY: libgit2 generate build-macos build-macos-direct build-ios check-app-icon archive-ios test compile test-scripts release-direct clean

# Static libgit2 (offline-only) for GitKit, built from a pinned release; skipped when it is current (docs/11-distribuce.md).
libgit2:
	@scripts/build-libgit2.sh

generate:
	xcodegen generate --spec project.yml

build-macos: libgit2
	xcodebuild -project Note62.xcodeproj -scheme Note62-macOS -destination 'platform=macOS' \
		-derivedDataPath $(DERIVED) $(SIGNING) build

build-macos-direct: libgit2
	xcodebuild -project Note62.xcodeproj -scheme Note62-macOS-Direct -destination 'platform=macOS' \
		-derivedDataPath $(DERIVED_DIRECT) $(SIGNING) build

# Verifies that the built app has the appearance-aware icon (light and dark variant) in Assets.car (#695).
# make check-app-icon [APP=path/to/Note62.app]; the default is the Debug build of build-macos.
check-app-icon:
	@scripts/check-app-icon.sh $(APP)

build-ios: libgit2
	xcodebuild -project Note62.xcodeproj -scheme Note62-iOS -destination 'generic/platform=iOS Simulator' \
		-derivedDataPath $(DERIVED) $(SIGNING) build

# Unsigned archive of the iOS app for a device, then a check of what TestFlight needs (docs/11-distribuce.md). No account
# needed; SIGNING=-allowProvisioningUpdates signs it with the team of Config/Local.xcconfig. Uploads nothing.
archive-ios: libgit2 generate
	@scripts/archive-ios.sh $(SIGNING)

# Jedna sdílená build složka pro všechny balíčky (.build/spm), aby se společné závislosti překládaly jednou.
test: $(if $(findstring GitKit,$(TEST_PACKAGES)),libgit2)
	@SKIP_BUILD=1 scripts/test-packages.sh $(TEST_PACKAGES)

# Compiles the packages with their tests and runs nothing (the job "Compile packages (macOS)" of a pull request).
compile: $(if $(findstring GitKit,$(TEST_PACKAGES)),libgit2)
	@COMPILE_ONLY=1 scripts/test-packages.sh $(TEST_PACKAGES)

# Tests of the helpers of the release script (versions, local configuration); no Xcode needed.
test-scripts:
	@scripts/test-release-lib.sh
	@scripts/check-document-types.sh
	@scripts/check-test-defaults.sh
	@scripts/check-state-colors.sh
	@scripts/check-corners.sh
	@PYTHONDONTWRITEBYTECODE=1 python3 scripts/test-check-package-strings.py
	@python3 -B scripts/check-package-strings.py
	@PYTHONDONTWRITEBYTECODE=1 python3 scripts/test-l10n.py
	@python3 -B scripts/l10n.py check
	@PYTHONDONTWRITEBYTECODE=1 python3 scripts/test-packages-changed.py

# Notarized DMG + Sparkle appcast of the direct version into .build/release/ (docs/11-distribuce.md). Uploads nothing.
# Without credentials try: make release-direct RELEASE_ARGS=--dry-run (or --adhoc)
release-direct:
	@scripts/release-direct.sh $(RELEASE_ARGS)

clean:
	rm -rf $(DERIVED) $(DERIVED_DIRECT) .build/spm .build/libgit2 Packages/GitKit/Vendor Note62.xcodeproj
	@for p in $(PACKAGES); do rm -rf $$p/.build; done
