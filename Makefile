SHELL := /bin/bash
CXX := clang++
FLAGS := -std=c++17 -fobjc-arc -arch arm64 -mmacosx-version-min=12.0 -O2 -Wall -Isrc -Ivendor/openfx/include
LIBS := -framework Metal -framework Foundation -framework ImageIO
B := build/AutoLens.ofx.bundle
SOURCES := src/AutoLens.mm src/MetalKernel.mm
.PHONY: all test package clean
all: $(B)/Contents/MacOS/AutoLens.ofx

$(B)/Contents/MacOS/AutoLens.ofx: $(SOURCES) $(wildcard src/*.h) Info.plist data/profiles.json data/REVISION LICENSE NOTICE.md
	@mkdir -p $(@D) $(B)/Contents/Resources
	cp Info.plist $(B)/Contents/
	cp LICENSE NOTICE.md docs/OpenFX-LICENSE.md data/{COPYING.CC_BY-SA_3.0,REVISION,profiles.json} $(B)/Contents/Resources/
	$(CXX) $(FLAGS) -bundle $(SOURCES) $(LIBS) -o $@
	xattr -cr $(B)
	codesign --force --sign - $(B)
	xattr -cr $(B)
	codesign --verify --deep --strict $(B)

test: all
	mkdir -p build/bin
	$(CXX) $(FLAGS) tests/test.mm src/MetalKernel.mm $(LIBS) -o build/bin/test
	mkdir -p build/Resources
	cp data/profiles.json build/Resources/
	build/bin/test

package: test
	rm -f build/AutoLens-macOS-arm64.zip
	cd build && zip -q -r -X AutoLens-macOS-arm64.zip AutoLens.ofx.bundle
	tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	unzip -q build/AutoLens-macOS-arm64.zip -d "$$tmp" && \
	pkgbuild --root "$$tmp" --install-location /Library/OFX/Plugins --identifier io.github.musepy.autolens --version 1.0.1 build/AutoLens-macOS-arm64.pkg
	cd build && shasum -a 256 AutoLens-macOS-arm64.{zip,pkg} > SHA256SUMS

clean:
	rm -rf build
