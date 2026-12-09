NAME        := HonestVinted
BUILD       := build
SOURCES     := src/Tweak.m src/HVRewriter.m src/SideloadFixes.m
MIN_IOS     := 15.0

IOS_SDK     := $(shell xcrun --sdk iphoneos --show-sdk-path 2>/dev/null)
IOS_CC      := xcrun --sdk iphoneos clang
WARN        := -Wall -Wextra -Wno-unused-parameter -Werror

.PHONY: all dylib test clean

all: dylib

dylib: $(BUILD)/$(NAME).dylib

$(BUILD)/$(NAME).dylib: $(SOURCES) src/HVRewriter.h
	@mkdir -p $(BUILD)
	$(IOS_CC) -arch arm64 -isysroot "$(IOS_SDK)" -miphoneos-version-min=$(MIN_IOS) \
		-fobjc-arc -O2 $(WARN) -dynamiclib \
		-install_name @rpath/$(NAME).dylib \
		-framework Foundation \
		-o $@ $(SOURCES)
	codesign --force --sign - $@

# Rewriter logic tests, built for and run on the macOS host.
test: $(BUILD)/rewriter-tests
	./$(BUILD)/rewriter-tests

$(BUILD)/rewriter-tests: tests/RewriterTests.m src/HVRewriter.m src/HVRewriter.h
	@mkdir -p $(BUILD)
	xcrun clang -fobjc-arc -O1 -g $(WARN) -framework Foundation -o $@ tests/RewriterTests.m src/HVRewriter.m

clean:
	rm -rf $(BUILD)
