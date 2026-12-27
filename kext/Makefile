# P5690IPU6.kext — forked from Linux GPL-2.0 sources, so GPL-2.0.
# Build on the Hackintosh with Xcode Command Line Tools installed:
#   make            -> build/P5690IPU6.kext
#   make install    -> copies to /Library/Extensions and loads (SIP lowered / KDK installed)
#   make clean
#
# Note: kext development on a Hackintosh requires that the injection / security
# settings allow unsigned or ad-hoc-signed kexts (csr-active-config / amfi).
# Adjust KEXT_SIGN if you have a Developer ID.

KEXT_NAME      := P5690IPU6
BUNDLE         := build/$(KEXT_NAME).kext
CONTENTS       := $(BUNDLE)/Contents
BIN            := $(CONTENTS)/MacOS/$(KEXT_NAME)

SDK            := $(shell xcrun --sdk macosx --show-sdk-path)
KERNEL_HDRS    := $(SDK)/System/Library/Frameworks/Kernel.framework/Headers
KERNEL_PRIV    := $(SDK)/System/Library/Frameworks/Kernel.framework/PrivateHeaders

CXX            := xcrun --sdk macosx clang++
CXXFLAGS       := -arch x86_64 -mkernel -fapple-kext -fno-exceptions -fno-rtti \
                  -fno-builtin -nostdinc++ -std=c++17 -O2 -g \
                  -Wall -Wextra -Wno-unused-parameter -Wno-unused-private-field \
                  -Wno-invalid-offsetof -Wno-c++11-narrowing \
                  -I. -I$(KERNEL_HDRS) -I$(KERNEL_PRIV)
LDFLAGS        := -arch x86_64 -mkernel -nostdlib -Xlinker -kext -lkmod -lcc_kext

SRCS           := P5690IPU6.cpp P5690LJCA.cpp
OBJS           := $(SRCS:.cpp=.o)

.PHONY: all build install load unload clean

all: build

%.o: %.cpp IPU6Regs.hpp
	$(CXX) $(CXXFLAGS) -c $< -o $@

build: $(BIN) $(CONTENTS)/Info.plist

$(BIN): $(OBJS)
	@mkdir -p $(dir $@)
	$(CXX) $(LDFLAGS) $(OBJS) -o $@

$(CONTENTS)/Info.plist: Info.plist
	@mkdir -p $(CONTENTS)
	cp $< $@
	plutil -lint $@

# ---- deployment (run on macOS as root) ----
install: build
	sudo rm -rf /Library/Extensions/$(KEXT_NAME).kext
	sudo cp -R $(BUNDLE) /Library/Extensions/
	sudo chown -R root:wheel /Library/Extensions/$(KEXT_NAME).kext
	sudo chmod -R 755 /Library/Extensions/$(KEXT_NAME).kext
	sudo kmutil install --update-all
	sudo kcdestroy

load:
	sudo kextload $(BUNDLE)

unload:
	sudo kextunload $(BUNDLE)

clean:
	rm -f $(OBJS)
	rm -rf build
