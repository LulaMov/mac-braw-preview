UNAME_S := $(shell uname -s)

# Ignore Xcode's built-in SDK_DIR (e.g. .../MacOSX27.2.sdk) when it does not contain BlackmagicRawAPI.h.
ifneq ($(strip $(SDK_DIR)),)
ifeq ($(wildcard $(SDK_DIR)/Mac/Include/BlackmagicRawAPI.h)$(wildcard $(SDK_DIR)/Linux/Include/BlackmagicRawAPI.h),)
SDK_DIR :=
endif
endif

ifeq ($(strip $(SDK_DIR)),)
ifneq ($(strip $(BRAW_SDK_DIR)),)
SDK_DIR := $(BRAW_SDK_DIR)
else ifneq ($(wildcard /Applications/Blackmagic\ RAW/Blackmagic\ RAW\ SDK/Mac/Include/BlackmagicRawAPI.h),)
SDK_DIR := /Applications/Blackmagic RAW/Blackmagic RAW SDK
else ifneq ($(wildcard /Library/Application\ Support/Blackmagic\ Design/Blackmagic\ RAW/Blackmagic\ RAW\ SDK/Mac/Include/BlackmagicRawAPI.h),)
SDK_DIR := /Library/Application Support/Blackmagic Design/Blackmagic RAW/Blackmagic RAW SDK
endif
endif

CXX ?= clang++
CC ?= clang
AR ?= ar

BUILD_DIR := build
ARCH_FLAGS := $(if $(strip $(BRAW_ARCHS)),$(foreach a,$(BRAW_ARCHS),-arch $(a)),)
CXXFLAGS := -std=c++17 -O2 -Wall -Wextra $(ARCH_FLAGS) -Iinclude -Isrc
CFLAGS := -std=c11 -O2 -Wall -Wextra $(ARCH_FLAGS) -Iinclude

ifeq ($(UNAME_S),Darwin)
SDK_INCLUDE := $(SDK_DIR)/Mac/Include
SDK_LDFLAGS := -framework CoreFoundation
PROBE_LDFLAGS := -framework CoreFoundation -framework CoreGraphics -framework ImageIO
STATIC_ARCHIVE_CMD = /usr/bin/libtool -static -o "$@" $(BUILD_DIR)/braw_c_api.o $(BUILD_DIR)/dispatch.o
else
SDK_INCLUDE := $(SDK_DIR)/Linux/Include
SDK_LDFLAGS := -ldl -pthread
PROBE_LDFLAGS := -ldl -pthread
STATIC_ARCHIVE_CMD = $(AR) rcs "$@" $(BUILD_DIR)/braw_c_api.o $(BUILD_DIR)/dispatch.o
endif

DISPATCH_SRC := $(SDK_INCLUDE)/BlackmagicRawAPIDispatch.cpp
DEFAULT_CLIP := /Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw
ARCH_STAMP := $(BUILD_DIR)/.arch_flags

.PHONY: all lib cli probe test syntax clean check-sdk FORCE

all: lib cli probe

FORCE:

check-sdk:
	@if [ -z "$(SDK_DIR)" ] || [ ! -f "$(SDK_INCLUDE)/BlackmagicRawAPI.h" ]; then \
		echo "ERROR: Blackmagic RAW SDK headers not found. Set SDK_DIR=... (checked: $(SDK_INCLUDE)/BlackmagicRawAPI.h)" >&2; \
		exit 1; \
	fi

$(BUILD_DIR):
	@mkdir -p "$(BUILD_DIR)"

$(ARCH_STAMP): FORCE | $(BUILD_DIR)
	@desired="$(ARCH_FLAGS)"; \
	current=""; \
	if [ -f "$@" ]; then current="$$(cat "$@")"; fi; \
	if [ ! -f "$@" ] || [ "$$current" != "$$desired" ]; then \
		printf '%s' "$$desired" > "$@"; \
	fi

$(BUILD_DIR)/dispatch.o: check-sdk $(ARCH_STAMP) | $(BUILD_DIR)
	$(CXX) -std=c++17 -O2 $(ARCH_FLAGS) -Wno-unused-parameter -I"$(SDK_INCLUDE)" -c "$(DISPATCH_SRC)" -o "$@"

$(BUILD_DIR)/argparse.o: src/argparse.cpp src/argparse.h $(ARCH_STAMP) | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) -c src/argparse.cpp -o "$@"

$(BUILD_DIR)/braw.o: check-sdk src/braw.cpp src/braw.h src/argparse.h $(ARCH_STAMP) | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) -I"$(SDK_INCLUDE)" -c src/braw.cpp -o "$@"

$(BUILD_DIR)/main.o: check-sdk src/main.cpp src/braw.h src/argparse.h $(ARCH_STAMP) | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) -I"$(SDK_INCLUDE)" -c src/main.cpp -o "$@"

$(BUILD_DIR)/braw_c_api.o: check-sdk src/braw_c_api.cpp include/braw_decode.h $(ARCH_STAMP) | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) -I"$(SDK_INCLUDE)" -c src/braw_c_api.cpp -o "$@"

lib: $(BUILD_DIR)/libbrawdecode.a

$(BUILD_DIR)/libbrawdecode.a: $(BUILD_DIR)/braw_c_api.o $(BUILD_DIR)/dispatch.o
	rm -f "$@"
	$(STATIC_ARCHIVE_CMD)

cli: $(BUILD_DIR)/braw-decode

$(BUILD_DIR)/braw-decode: $(BUILD_DIR)/main.o $(BUILD_DIR)/braw.o $(BUILD_DIR)/argparse.o $(BUILD_DIR)/dispatch.o
	$(CXX) $(CXXFLAGS) $^ $(SDK_LDFLAGS) -o "$@"

probe: $(BUILD_DIR)/brawprobe

$(BUILD_DIR)/brawprobe: src/brawprobe_main.cpp $(BUILD_DIR)/libbrawdecode.a include/braw_decode.h | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) src/brawprobe_main.cpp $(BUILD_DIR)/libbrawdecode.a $(PROBE_LDFLAGS) -o "$@"

$(BUILD_DIR)/c_api_test: tests/c_api_test.c $(BUILD_DIR)/libbrawdecode.a include/braw_decode.h | $(BUILD_DIR)
	$(CC) $(CFLAGS) tests/c_api_test.c $(BUILD_DIR)/libbrawdecode.a -lc++ $(SDK_LDFLAGS) -o "$@"

syntax: check-sdk
	SDK_DIR="$(SDK_DIR)" ./tests/sdk6-syntax.sh

test:
	./tests/argparse-test.sh
	@if [ -n "$(SDK_DIR)" ] && [ -f "$(SDK_INCLUDE)/BlackmagicRawAPI.h" ]; then \
		$(MAKE) SDK_DIR="$(SDK_DIR)" syntax; \
		$(MAKE) SDK_DIR="$(SDK_DIR)" $(BUILD_DIR)/c_api_test; \
		if [ -f "$(DEFAULT_CLIP)" ]; then \
			"$(BUILD_DIR)/c_api_test" "$(DEFAULT_CLIP)"; \
		else \
			"$(BUILD_DIR)/c_api_test"; \
		fi; \
	else \
		echo "SKIP: Blackmagic RAW SDK not installed; ran argparse tests only."; \
	fi

clean:
	rm -rf "$(BUILD_DIR)"
