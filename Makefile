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

.PHONY: generate build-macos build-macos-direct build-ios check-app-icon test test-scripts release-direct clean

generate:
	xcodegen generate --spec project.yml

build-macos:
	xcodebuild -project Note62.xcodeproj -scheme Note62-macOS -destination 'platform=macOS' \
		-derivedDataPath $(DERIVED) $(SIGNING) build

build-macos-direct:
	xcodebuild -project Note62.xcodeproj -scheme Note62-macOS-Direct -destination 'platform=macOS' \
		-derivedDataPath $(DERIVED_DIRECT) $(SIGNING) build

# Verifies that the built app has the appearance-aware icon (light and dark variant) in Assets.car (#695).
# make check-app-icon [APP=path/to/Note62.app]; the default is the Debug build of build-macos.
check-app-icon:
	@scripts/check-app-icon.sh $(APP)

build-ios:
	xcodebuild -project Note62.xcodeproj -scheme Note62-iOS -destination 'generic/platform=iOS Simulator' \
		-derivedDataPath $(DERIVED) $(SIGNING) build

# Jedna sdílená build složka pro všechny balíčky (.build/spm), aby se společné závislosti překládaly jednou.
test:
	@SKIP_BUILD=1 scripts/test-packages.sh $(TEST_PACKAGES)

# Tests of the helpers of the release script (versions, local configuration); no Xcode needed.
test-scripts:
	@scripts/test-release-lib.sh
	@PYTHONDONTWRITEBYTECODE=1 python3 scripts/test-packages-changed.py

# Notarized DMG + Sparkle appcast of the direct version into .build/release/ (docs/11-distribuce.md). Uploads nothing.
# Without credentials try: make release-direct RELEASE_ARGS=--dry-run (or --adhoc)
release-direct:
	@scripts/release-direct.sh $(RELEASE_ARGS)

clean:
	rm -rf $(DERIVED) $(DERIVED_DIRECT) .build/spm Note62.xcodeproj
	@for p in $(PACKAGES); do rm -rf $$p/.build; done
