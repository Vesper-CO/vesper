SHELL := /bin/bash
# Use `make VERBOSE=1` to print commands.
$(VERBOSE).SILENT:

# Builds Vesper for iOS on macOS: `make package` gives artifacts/xyz.playvesper.java-<version>-ios.ipa (unsigned;
# sign it when you sideload). Needs Xcode (iPhoneOS SDK), cmake and ldid. Run `make horizon` first for Java
# Edition (Horizon, built with Rust: rustup target add aarch64-apple-ios); without it the app has no Java.

SOURCEDIR   := $(shell printf "%q\n" "$(shell pwd)")
OUTPUTDIR   := $(SOURCEDIR)/artifacts
WORKINGDIR  := $(SOURCEDIR)/Natives/build
VERSION     := 1.0.5
RELEASE     ?= 0
SDKPATH     ?= $(shell xcrun --sdk iphoneos --show-sdk-path)
JOBS        ?= $(shell sysctl -n hw.logicalcpu)
APP         := $(WORKINGDIR)/Vesper.app

ifeq (1,$(RELEASE))
CMAKE_BUILD_TYPE := Release
else
CMAKE_BUILD_TYPE := Debug
endif

ifneq ($(shell uname -s),Darwin)
$(error Vesper for iOS builds on macOS with Xcode)
endif

all: clean package dsym

help:
	echo 'make horizon   builds Horizon (Java Edition, Rust) into build/horizon'
	echo 'make native    builds the app binary'
	echo 'make assets    compiles Assets.xcassets'
	echo 'make payload   makes artifacts/Payload/Vesper.app'
	echo 'make package   makes the unsigned .ipa'
	echo 'make dsym      writes debug symbols'
	echo 'make clean     removes build output'

horizon:
	echo '[Vesper $(VERSION)] horizon'
	bash $(SOURCEDIR)/horizon/build.sh

native:
	echo '[Vesper $(VERSION)] native'
	mkdir -p $(WORKINGDIR)
	cd $(WORKINGDIR) && cmake \
		-DCMAKE_BUILD_TYPE=$(CMAKE_BUILD_TYPE) \
		-DCMAKE_CROSSCOMPILING=true \
		-DCMAKE_SYSTEM_NAME=Darwin \
		-DCMAKE_SYSTEM_PROCESSOR=aarch64 \
		-DCMAKE_OSX_SYSROOT="$(SDKPATH)" \
		-DCMAKE_OSX_ARCHITECTURES=arm64 \
		-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
		-DCMAKE_C_FLAGS="-arch arm64" \
		..
	cmake --build $(WORKINGDIR) --config $(CMAKE_BUILD_TYPE) -j$(JOBS)

assets:
	echo '[Vesper $(VERSION)] assets'
	xcrun actool $(SOURCEDIR)/Natives/Assets.xcassets \
		--compile $(SOURCEDIR)/Natives/resources \
		--platform iphoneos \
		--minimum-deployment-target 14.0 \
		--app-icon AppIcon-Light \
		--output-partial-info-plist /dev/null

payload: native assets
	echo '[Vesper $(VERSION)] payload'
	mkdir -p $(APP)/Base.lproj $(APP)/Frameworks
	cp -R $(SOURCEDIR)/Natives/resources/en.lproj/LaunchScreen.storyboardc $(APP)/Base.lproj/
	cp -R $(SOURCEDIR)/Natives/resources/* $(APP)/
	# The native mods compiled into the game (horizon/native_mods.py): their packages, beside the executable.
	rm -rf $(APP)/horizon-native-mods
	if [ -d $(SOURCEDIR)/build/horizon/native-mods ]; then cp -R $(SOURCEDIR)/build/horizon/native-mods $(APP)/horizon-native-mods; fi
	rm -rf $(OUTPUTDIR)/Payload
	mkdir -p $(OUTPUTDIR)/Payload
	cp -R $(APP) $(OUTPUTDIR)/Payload/
	ldid -S $(OUTPUTDIR)/Payload/Vesper.app
	ldid -S$(SOURCEDIR)/entitlements.sideload.xml $(OUTPUTDIR)/Payload/Vesper.app/Vesper
	chmod -R 755 $(OUTPUTDIR)/Payload

package: payload
	echo '[Vesper $(VERSION)] package'
	cd $(OUTPUTDIR) && rm -f xyz.playvesper.java-$(VERSION)-ios.ipa && zip --symlinks -qr xyz.playvesper.java-$(VERSION)-ios.ipa Payload

dsym: payload
	echo '[Vesper $(VERSION)] dsym'
	dsymutil --arch arm64 $(OUTPUTDIR)/Payload/Vesper.app/Vesper -o $(OUTPUTDIR)/Vesper.dSYM

clean:
	rm -rf $(WORKINGDIR) $(OUTPUTDIR)

.PHONY: all help horizon native assets payload package dsym clean
