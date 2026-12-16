CONFIGURATION ?= Release
APP := build/Build/Products/$(CONFIGURATION)/Filetor.app

ifneq ($(strip $(DEVELOPMENT_TEAM)),)
SIGNING_ARGS := DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="Apple Development"
endif

ifneq ($(strip $(BUILD_NUMBER)),)
BUILD_NUMBER_ARG := CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)"
endif

.PHONY: build run zip release clean

build:
	xcodebuild -project Filetor.xcodeproj \
		-scheme Filetor \
		-configuration "$(CONFIGURATION)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(CURDIR)/build" \
		$(SIGNING_ARGS) $(BUILD_NUMBER_ARG) build

run: build
	open "$(APP)"

zip: build
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" build/Filetor.zip

release:
	python3 scripts/release.py

clean:
	rm -rf build
