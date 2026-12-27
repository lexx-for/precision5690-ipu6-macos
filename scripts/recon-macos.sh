#!/bin/bash
# recon-macos.sh — snapshot a Precision 5690 Hackintosh for driver development.
# Run from the project root on the macOS side:  ./scripts/recon-macos.sh
OUT="${OUT:-captures/macos-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT"
exec > >(tee "$OUT/console.log") 2>&1

echo "== os =="
sw_vers 2>/dev/null
uname -a
sysctl -n hw.model machdep.cpu.brand_string 2>/dev/null
nvram -p 2>/dev/null | grep -iE 'boot-args|csr|SecureBoot|bootercfg' || true
csrutil status 2>/dev/null

echo "== kexts =="
kextstat 2>/dev/null | grep -viE '^Index|com\.apple' | head -80
kmutil showloaded --collection auxiliary 2>/dev/null | head -60

echo "== io device tree / pci =="
ioreg -p IOService -l -w0 2>/dev/null | grep -iE 'IOPCIDevice|<class IOPCIDevice|IOName = "pci|vendor-id|device-id|8086,|7d19' | head -100 >"$OUT/ioreg-pci.txt"
ioreg -r -c IOPCIDevice -l -w0 2>/dev/null >"$OUT/ioreg-IOPCIDevice.txt"
ioreg -r -n IOService -l -w0 2>/dev/null | grep -iE 'ipu|ivsc|ov02|camera|ljca' | head -60 >"$OUT/ioreg-cam.txt"

echo "== usb =="
system_profiler SPUSBDataType 2>/dev/null >"$OUT/usb.txt"
ioreg -p IOUSB -l -w0 2>/dev/null >"$OUT/ioreg-IOUSB.txt"

echo "== displays / gpu (context) =="
system_profiler SPDisplaysDataType 2>/dev/null >"$OUT/gpu.txt"
system_profiler SPHardwareDataType 2>/dev/null >"$OUT/hw.txt"

echo "== acpi tables =="
if [ -x /usr/local/bin/acpidump ] || command -v acpidump >/dev/null; then
  mkdir -p "$OUT/acpi" && (cd "$OUT/acpi" && acpidump -b 2>/dev/null; ls -la)
else
  echo "acpidump not found; copy DSDT/SSDT dump from Linux or use OpenCore SysReport (Misc->Debug->SysReport)." >"$OUT/acpi-note.txt"
fi

echo "== memory map hints =="
sysctl -n hw.memsize hw.ncpu hw.physicalcpu 2>/dev/null

echo "DONE -> $OUT"
