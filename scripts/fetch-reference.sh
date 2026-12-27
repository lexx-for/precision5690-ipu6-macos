#!/usr/bin/env bash
# fetch-reference.sh — (re)populate reference/ with the Linux sources we port from.
# These are GPL-2.0 (kernel) / Apache-2.0 (HAL) and are kept out of git.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p reference
cd reference

fetch_zip() { # name url
  [ -d "$1" ] && { echo "skip $1"; return; }
  echo "fetch $1"
  curl -L --retry 3 -o "$1.zip" "$2"
  unzip -q -o "$1.zip"
  mv "$(unzip -Z1 "$1.zip" | head -1 | cut -d/ -f1)" "$1"
  rm -f "$1.zip"
}

fetch_zip ipu6-drivers      https://github.com/intel/ipu6-drivers/archive/refs/heads/master.zip
fetch_zip ivsc-driver       https://github.com/intel/ivsc-driver/archive/refs/heads/main.zip
fetch_zip usbio-drivers     https://github.com/intel/usbio-drivers/archive/refs/heads/main.zip
fetch_zip ipu6-camera-hal   https://github.com/intel/ipu6-camera-hal/archive/refs/heads/main.zip
fetch_zip ipu6-camera-bins  https://github.com/intel/ipu6-camera-bins/archive/refs/heads/main.zip

if [ ! -d linux ]; then
  git clone --depth 1 --filter=blob:none --sparse https://github.com/torvalds/linux.git linux
  cd linux
  git sparse-checkout set \
    drivers/media/pci/intel/ipu6 drivers/media/pci/intel/ivsc \
    drivers/media/pci/intel/ipu-bridge.c drivers/media/pci/intel/ipu-bridge.h \
    drivers/misc/mei/platform-vsc.c drivers/misc/mei/vsc-fw-loader.c \
    drivers/misc/mei/vsc-tp.c drivers/misc/mei/vsc-tp.h \
    drivers/usb/misc/usb-ljca.c drivers/mfd/ljca.c drivers/mfd/ljca.h \
    drivers/spi/spi-ljca.c drivers/i2c/busses/i2c-ljca.c drivers/gpio/gpio-ljca.c \
    drivers/media/i2c/ov02e10.c drivers/platform/x86/intel/int3472 \
    include/linux/mfd/ljca.h include/uapi/linux/ipu-psys.h
  cd ..
fi
echo "OK"
