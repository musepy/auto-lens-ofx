SHELL := /bin/bash
CXX := clang++
FLAGS := -std=c++17 -fobjc-arc -arch arm64 -mmacosx-version-min=12.0 -O2 -Wall -Isrc -Ivendor/openfx/include
LIBS := -framework Metal -framework Foundation -framework ImageIO
B := build/AutoLens-macOS-arm64.zip
SOURCES := src/AutoLens.mm src/MetalKernel.mm
.PHONY: all test package clean
all: $(B)

$(B): $(SOURCES) $(wildcard src/*.h) Info.plist data/profiles.json data/REVISION LICENSE NOTICE.md scripts/bundle.sh docs/OpenFX-LICENSE.md
	mkdir -p build
	$(CXX) $(FLAGS) -bundle $(SOURCES) $(LIBS) -o build/AutoLens.ofx
	scripts/bundle.sh

test: all
	mkdir -p build/bin
	$(CXX) $(FLAGS) tests/test.mm src/MetalKernel.mm $(LIBS) -o build/bin/test
	mkdir -p build/Resources
	cp data/profiles.json build/Resources/
	build/bin/test
	$(CXX) $(FLAGS) tests/audit.mm -framework Foundation -o build/bin/audit

package: test
	tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	unzip -q build/AutoLens-macOS-arm64.zip -d "$$tmp" && \
	pkgbuild --root "$$tmp" --install-location /Library/OFX/Plugins --identifier io.github.musepy.autolens --version 1.0.1 build/AutoLens-macOS-arm64.pkg
	cd build && shasum -a 256 AutoLens-macOS-arm64.{zip,pkg} > SHA256SUMS

clean:
	rm -rf build

.PHONY: audit
audit:
	mkdir -p build/bin
	$(CXX) $(FLAGS) tests/audit.mm -framework Foundation -o build/bin/audit
	build/bin/audit
