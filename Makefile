CONFIGURATION ?= Release
APP := build/Build/Products/$(CONFIGURATION)/Filetor.app

ifneq ($(strip $(DEVELOPMENT_TEAM)),)
SIGNING_ARGS := DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="Apple Development"
endif

.PHONY: build run zip clean

build:
	xcodebuild -project Filetor.xcodeproj \
		-scheme Filetor \
		-configuration "$(CONFIGURATION)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(CURDIR)/build" \
		$(SIGNING_ARGS) build

run: build
	open "$(APP)"

zip: build
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" build/Filetor.zip

clean:
	rm -rf build
