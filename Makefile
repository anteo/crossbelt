CONFIGURATION ?= Release
APP := build/Build/Products/$(CONFIGURATION)/Filetor.app
LOCAL_CONFIGURATION ?= Debug
LOCAL_BUILD_DIR := $(CURDIR)/build/local
LOCAL_APP := $(LOCAL_BUILD_DIR)/Build/Products/$(LOCAL_CONFIGURATION)/Filetor.app
LOCAL_INSTALLED_APP := /Applications/Filetor Local.app
LOCAL_BUNDLE_ID := com.davidpraznik.Filetor.Local

ifneq ($(strip $(DEVELOPMENT_TEAM)),)
SIGNING_ARGS := DEVELOPMENT_TEAM="$(DEVELOPMENT_TEAM)" CODE_SIGN_IDENTITY="Apple Development"
endif

ifneq ($(strip $(BUILD_NUMBER)),)
BUILD_NUMBER_ARG := CURRENT_PROJECT_VERSION="$(BUILD_NUMBER)"
endif

.PHONY: build run install-local zip release clean

build:
	xcodebuild -project Filetor.xcodeproj \
		-scheme Filetor \
		-configuration "$(CONFIGURATION)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(CURDIR)/build" \
		$(SIGNING_ARGS) $(BUILD_NUMBER_ARG) build

run: build
	open "$(APP)"

install-local:
	xcodebuild -project FiletorLocal.xcodeproj \
		-scheme Filetor \
		-configuration "$(LOCAL_CONFIGURATION)" \
		-destination 'platform=macOS' \
		-derivedDataPath "$(LOCAL_BUILD_DIR)" \
		PRODUCT_BUNDLE_IDENTIFIER="$(LOCAL_BUNDLE_ID)" \
		INFOPLIST_KEY_CFBundleDisplayName="Filetor Local" \
		$(BUILD_NUMBER_ARG) build
	swift scripts/install-local.swift "$(LOCAL_APP)" "$(LOCAL_INSTALLED_APP)" "$(LOCAL_BUNDLE_ID)"

zip: build
	ditto -c -k --sequesterRsrc --keepParent "$(APP)" build/Filetor.zip

release:
	python3 scripts/release.py

clean:
	rm -rf build
