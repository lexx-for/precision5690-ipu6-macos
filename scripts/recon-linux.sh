#!/usr/bin/env bash
# recon-linux.sh — collect everything needed to drive the Precision 5690 camera
# from a Linux live USB (preferred: Ubuntu 24.04+ or Fedora 41+).
# Run as root from the project root:   sudo ./scripts/recon-linux.sh
# Output: captures/linux-<timestamp>.tar.gz
set -u

OUT="${OUT:-captures/linux-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT"
exec > >(tee "$OUT/console.log") 2>&1

echo "== identity =="
uname -a
cat /etc/os-release 2>/dev/null
date -u

run() { # run <logfile> <cmd...>
  local f="$OUT/$1"; shift
  echo "---- $* -> $f"
  { "$@"; } >"$f" 2>&1 || true
}

# ---------- machine / ACPI ----------
run dmidecode.txt dmidecode
run lspci.txt lspci -nnvv
run lspci-ipu.txt lspci -nnvv -s 0000:00:05.0
run lspci-k.txt lspci -nnk
run sysfs-pci-ipu.txt sh -c 'for f in uevent modalias resource config revision vendor device class; do echo "## $f"; cat /sys/bus/pci/devices/0000:00:05.0/$f 2>/dev/null | head -c 4096 | xxd | head -60; done'
run lsusb-t.txt lsusb -t
run lsusb-v.txt lsusb -v
run dmesg.txt dmesg
run journal-cam.txt sh -c 'journalctl -k -b 2>/dev/null | grep -iE "ipu6|ivsc|vsc|ljca|ov02e10|camera|csi" || true'

# ACPI tables (DSDT/SSDT hold the _DSD graphs, INTC10D0, INTC10CF, OVTI02E1, INT3472)
if command -v acpidump >/dev/null; then
  mkdir -p "$OUT/acpi"
  (cd "$OUT/acpi" && acpidump -b >/dev/null 2>&1 || true)
  (cd "$OUT/acpi" && for t in *.dat; do [ -e "$t" ] && iasl -d "$t" >/dev/null 2>&1 || true; done)
else
  echo "acpidump missing (apt install acpica-tools)" | tee "$OUT/acpi-missing.txt"
  cp -r /sys/firmware/acpi/tables "$OUT/acpi-tables" 2>/dev/null || true
fi

# ACPI devices of interest
{
  for d in /sys/bus/acpi/devices/INT3472:* /sys/bus/acpi/devices/INTC10D0:* \
           /sys/bus/acpi/devices/INTC10CF:* /sys/bus/acpi/devices/OVTI02E1:* \
           /sys/bus/acpi/devices/INTC10* /sys/bus/acpi/devices/OVTI*; do
    [ -e "$d" ] || continue
    echo "==== $d"
    for f in path status uevent modalias hid; do
      [ -r "$d/$f" ] && { echo "-- $f"; cat "$d/$f"; }
    done
  done
} >"$OUT/acpi-devices.txt" 2>&1

# i2c / SPI / GPIO topology
run i2c-devices.txt sh -c 'for d in /sys/bus/i2c/devices/*; do echo "== $d"; cat $d/name 2>/dev/null; done'
run spi-devices.txt sh -c 'for d in /sys/bus/spi/devices/*; do echo "== $d"; cat $d/modalias 2>/dev/null; done'
run gpio-lines.txt sh -c 'for d in /sys/kernel/debug/gpio /sys/bus/gpio/devices/*; do echo "== $d"; cat $d 2>/dev/null; done'

# ---------- media / camera ----------
if command -v media-ctl >/dev/null; then
  for m in /dev/media*; do
    [ -e "$m" ] || continue
    run "media-ctl-$(basename "$m").txt" media-ctl -p -d "$m"
  done
fi
run v4l2-devices.txt sh -c 'v4l2-ctl --list-devices 2>&1; for v in /dev/video* /dev/v4l-subdev*; do [ -e "$v" ] || continue; echo "==== $v"; v4l2-ctl -d "$v" --info --list-formats-ext 2>&1 | head -80; done'
run v4l2-subdevs.txt sh -c 'for v in /dev/v4l-subdev*; do [ -e "$v" ] || continue; echo "==== $v"; v4l2-ctl -d "$v" --all 2>&1 | head -60; done'
run sysfs-cam.txt sh -c 'for d in /sys/class/video4linux/* /sys/bus/platform/devices/intel-ipu6* /sys/bus/pci/devices/0000:00:05.0/driver; do echo "== $d"; ls -l "$d" 2>/dev/null; done; echo; cat /sys/module/intel_ipu6/parameters/* 2>/dev/null'

# ---------- firmware / drivers ----------
run modules.txt sh -c 'lsmod | grep -iE "ipu|ivsc|vsc|ljca|ov02e10|mei" ; modinfo intel-ipu6 intel-ipu6-isys mei-vsc mei-vsc-hw mei-csi ov02e10 2>&1'
run fw-files.txt sh -c 'find /lib/firmware /usr/lib/firmware -type f \( -iname "*ipu6*" -o -iname "*vsc*" -o -iname "*ov02e10*" -o -iname "*aiqb*" \) -exec sha256sum {} \; 2>/dev/null'
run ipu6-dkms.txt sh -c 'dkms status 2>/dev/null; ls /usr/src 2>/dev/null; find / -name "ipu6epmtl_fw.bin" -o -name "ipu-psys*" 2>/dev/null | head'

# Keep a copy of the upstream ov02e10 register init for reference
if [ -r /sys/kernel/debug/dri/0/ipu6 ]; then cp -r /sys/kernel/debug/dri/0/ipu6 "$OUT/ipu6-debugfs" 2>/dev/null || true; fi

# Linux device tree / swnode info
run swnode.txt sh -c 'find /sys/devices -maxdepth 4 -name "software_node" -o -name "firmware_node" 2>/dev/null | head -80'

cd captures && tar czf "$(basename "$OUT").tar.gz" "$(basename "$OUT")" && cd ..
echo "DONE -> captures/$(basename "$OUT").tar.gz"
