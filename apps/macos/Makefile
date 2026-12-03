# WHY: Simple, predictable build/test/bundle entry points matching the project spec.
# WHAT: Builds Ziran binary, runs Swift tests, assembles Ziran.app bundle, and launches it.
# WHERE: apps/macos/Makefile
# INVARIANTS: Zero third-party tools required; ad-hoc codesign keeps macOS permissions consistent; never touches production daemons.

APP_NAME := Ziran
BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME).app
CONFIG ?= debug

.PHONY: all build test app run clean

all: build

build:
	swift build -c $(CONFIG)

test:
	swift test

app:
	swift build -c release
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS"
	@mkdir -p "$(APP_BUNDLE)/Contents/Helpers"
	@mkdir -p "$(APP_BUNDLE)/Contents/Resources/Fonts"
	@mkdir -p "$(APP_BUNDLE)/Contents/Resources/Scenes"
	@cp ".build/release/$(APP_NAME)" "$(APP_BUNDLE)/Contents/MacOS/$(APP_NAME)"
	cd ../../adapter-v5 && go build -o "$(CURDIR)/$(APP_BUNDLE)/Contents/Helpers/ziran-adapter-v5" ./cmd/ziran-adapter-v5
	@cp "Resources/Info.plist" "$(APP_BUNDLE)/Contents/Info.plist"
	@cp Resources/Fonts/*.ttf "$(APP_BUNDLE)/Contents/Resources/Fonts/"
	@cp Resources/Scenes/* "$(APP_BUNDLE)/Contents/Resources/Scenes/"
	@codesign --force --deep --sign - "$(APP_BUNDLE)"
	@echo "Built $(APP_BUNDLE)"

run: app
	open "$(APP_BUNDLE)"

clean:
	rm -rf "$(BUILD_DIR)" .build
