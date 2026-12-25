CONFIGURATION ?= Release
APP_BUNDLE := Crossbelt.app
APP := build/Build/Products/$(CONFIGURATION)/$(APP_BUNDLE)
INSTALL_CONFIGURATION ?= Debug
INSTALL_APP := build/Build/Products/$(INSTALL_CONFIGURATION)/$(APP_BUNDLE)
INSTALLED_APP := /Applications/$(APP_BUNDLE)

ifneq ($(strip $(DEVELOPMENT_TEAM)),)
SIGNING_ARGS := DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="Apple Development"
endif

.PHONY: build run install zip release clean

build:
	xcodebuild -project Crossbelt.xcodeproj \
		-scheme Crossbelt \
		-configuration "$(CONFIGURATION)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(CURDIR)/build" \
		$(SIGNING_ARGS) build

run: build
	open "$(APP)"

install:
	$(MAKE) build CONFIGURATION="$(INSTALL_CONFIGURATION)"
	swift scripts/install.swift "$(INSTALL_APP)" "$(INSTALLED_APP)"

zip: build
	rm -f "build/Crossbelt.new.zip"
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" "build/Crossbelt.new.zip"
	mv -f "build/Crossbelt.new.zip" "build/Crossbelt.zip"

release: export CROSSBELT_RELEASE_VERSION := $(VERSION)
release:
	python3 scripts/release.py

clean:
	rm -rf build
