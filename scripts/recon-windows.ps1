# SPDX-License-Identifier: GPL-2.0
<#
recon-windows.ps1 - collect Precision 5690 camera-chain facts from Windows itself
(run in a normal PowerShell on the Precision 5690; no Linux/VM needed for this part).

Collects:
  * system/BIOS/OS info
  * ACPI DSDT and static SSDTs from HKLM\HARDWARE\ACPI (full DSDT is in the registry!)
  * PnP properties of IPU6 (8086:7d19), LJCA (8086:0b63), IVSC (INTC10D0/10CF),
    OV02E10 (OVTI02E1) and the LJCA ACPI functions (VGPO/VIC0/VIC1/VSPI)
  * driver-store package inventory + INF / tuning files
  * firmware files shipped with the Windows IVSC driver (base fw + per-sensor package
    for OVTI02E1) and the OV02E10 package -> copied to .\firmware\windows-extract\

Limitations:
  * Loaded SSDTs (other than the one Windows mirrors under HKLM\HARDWARE\ACPI\SSDT)
    and full ACPI disassembly need an elevated acpidump/RWEverything/OpenCore SysReport.
  * PCI config space (MSI capability, exact BAR0 address) is not exposed via PnP;
    use the macOS kext dump / Linux lspci for that.

Usage:
  powershell -ExecutionPolicy Bypass -File .\scripts\recon-windows.ps1
  powershell -ExecutionPolicy Bypass -File .\scripts\recon-windows.ps1 -OutDir D:\cap -FirmwareDir D:\fw
#>
[CmdletBinding()]
param(
    [string]$OutDir = "",
    [string]$FirmwareDir = ""
)

$ErrorActionPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir)     { $OutDir     = Join-Path $root ("captures\windows-recon-" + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
if (-not $FirmwareDir) { $FirmwareDir = Join-Path $root 'firmware\windows-extract' }
New-Item -ItemType Directory -Force -Path $OutDir, "$OutDir\acpi", "$OutDir\pnp" | Out-Null

function Save-Props($instanceId, $path) {
    $id = $instanceId -replace '[^A-Za-z0-9]', '_'
    Get-PnpDeviceProperty -InstanceId $instanceId | ForEach-Object {
        $v = $_.Data
        if ($v -is [byte[]]) { $v = ($v | ForEach-Object { $_.ToString('x2') }) -join ' ' }
        elseif ($v -is [string[]]) { $v = $v -join ' | ' }
        "{0} [{1}] = {2}" -f $_.KeyName, $_.Type, $v
    } | Set-Content -Encoding UTF8 (Join-Path $path "$id.txt")
    return $id
}

# ---------------------------------------------------------------- 1. system
$os  = Get-CimInstance Win32_OperatingSystem
$cs  = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
@(
    "Computer : $($cs.Manufacturer) / $($cs.Model)"
    "BIOS     : $($bios.SMBIOSBIOSVersion) $($bios.ReleaseDate)"
    "OS       : $($os.Caption) $($os.Version) build $($os.BuildNumber)"
    "Date     : $(Get-Date -Format o)"
) | Set-Content -Encoding UTF8 "$OutDir\system.txt"

# ---------------------------------------------------------------- 2. ACPI (registry mirror)
$acpiRoot = 'HKLM:\HARDWARE\ACPI'
foreach ($sig in 'DSDT', 'SSDT', 'FACS') {
    $base = Join-Path $acpiRoot $sig
    if (-not (Test-Path $base)) { continue }
    Get-ChildItem $base -Recurse | ForEach-Object {
        $key = $_
        foreach ($name in $key.Property) {
            $val = (Get-ItemProperty $key.PSPath).$name
            if ($val -is [byte[]] -and $val.Length -gt 64) {
                $rel = ($key.Name.Substring($key.Name.IndexOf($sig)) -replace '[\\:]', '_')
                $fn = Join-Path "$OutDir\acpi" ("$rel" + "_$name.bin")
                [IO.File]::WriteAllBytes($fn, $val)
            }
        }
    }
}
@"
ACPI notes
----------
acpi\DSDT_*.bin : full OEM DSDT (629637 bytes on Precision 5690, BIOS 1.28.1),
                  read from HKLM\HARDWARE\ACPI\DSDT. Contains IPU0/SPFD/CVFD/VGPO/VIC0/VIC1/VSPI/LNK1.
acpi\SSDT_*.bin : only the static SSDT mirrored by Windows (PmaxDv, 908 bytes).
Loaded SSDTs are NOT included here; for those run an elevated acpidump/RWEverything
on Windows, or run scripts/recon-linux.sh on a Linux Live USB (bare metal), or use
OpenCore SysReport when booted into macOS.
Disassemble with: iasl -d DSDT.bin  (ACPICA iasl for macOS/Linux)
"@ | Set-Content -Encoding UTF8 "$OutDir\acpi\README.txt"

# ---------------------------------------------------------------- 3. PnP devices
$match = 'INTC10D0|INTC10CF|INTC10D1|INTC10D2|INTC10D3|OVTI02E1|VEN_8086&DEV_7D19|VID_8086&PID_0B63'
$devs = Get-PnpDevice | Where-Object { $_.InstanceId -match $match }
$rows = foreach ($d in $devs) {
    $sid = Save-Props $d.InstanceId "$OutDir\pnp"
    $parent = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_Parent').Data
    $svc    = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_Service').Data
    $bios   = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_BiosDeviceName').Data
    [pscustomobject]@{ Status=$d.Status; Class=$d.Class; Service=$svc; Name=$d.FriendlyName; InstanceId=$d.InstanceId; Parent=$parent; BiosName=$bios }
}
$rows | Sort-Object InstanceId | Format-Table -AutoSize | Out-String -Width 260 | Set-Content -Encoding UTF8 "$OutDir\pnp-summary.txt"

# ---------------------------------------------------------------- 4. driver-store packages
$fr = Join-Path $env:WINDIR 'System32\DriverStore\FileRepository'
$pkgRx = '^(ivsc\.inf|ov02e10\.inf|iaisp64\.inf|spioed\.inf|usbi2c\.inf|usbspi\.inf|usbgpio\.inf|cvfusb)'
$inventory = foreach ($p in Get-ChildItem $fr -Directory | Where-Object { $_.Name -match $pkgRx }) {
    foreach ($f in Get-ChildItem $p.FullName -Recurse -File) {
        [pscustomobject]@{ Package=$p.Name; File=$f.FullName.Substring($p.FullName.Length + 1); Bytes=$f.Length }
    }
}
$inventory | Format-Table -AutoSize | Out-String -Width 260 | Set-Content -Encoding UTF8 "$OutDir\driverstore-inventory.txt"

# copy INF + tuning config + firmware candidates (never binaries like .sys)
function Copy-PkgFiles($pkgPattern, $dest, $extRx) {
    $p = Get-ChildItem $fr -Directory | Where-Object { $_.Name -match $pkgPattern } | Select-Object -First 1
    if (-not $p) { return }
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Get-ChildItem $p.FullName -Recurse -File | Where-Object { $_.Name -match $extRx } | ForEach-Object {
        $target = Join-Path $dest ($_.Name)
        if (-not (Test-Path $target)) { Copy-Item $_.FullName $target -Force }
    }
}
Copy-PkgFiles '^ivsc\.inf'     "$FirmwareDir\ivsc"     '^(ivsc_fw_.*\.bin|ivsc_pkg_ovti02e1_.*\.bin|ivsc_skucfg_ovti02e1_.*\.bin|ivsc_vcfg_ovti02e1_.*\.bin|IVSC\.inf)$'
Copy-PkgFiles '^ov02e10\.inf'  "$FirmwareDir\ov02e10"  '\.(aiqb|cpf|xml|inf)$'
Copy-PkgFiles '^iaisp64\.inf'  "$OutDir\inf"           '\.inf$'
Copy-PkgFiles '^spioed\.inf'   "$OutDir\inf"           '\.inf$'
Copy-PkgFiles '^usbi2c\.inf'   "$OutDir\inf"           '\.inf$'
Copy-PkgFiles '^usbspi\.inf'   "$OutDir\inf"           '\.inf$'
Copy-PkgFiles '^usbgpio\.inf'  "$OutDir\inf"           '\.inf$'
Copy-PkgFiles '^cvfusbbridge\.inf' "$OutDir\inf"       '\.inf$'
Copy-PkgFiles '^cvfusbbridgeextension\.inf' "$OutDir\inf" '\.inf$'

# checksums of extracted firmware/config
$hashFile = Join-Path $FirmwareDir 'SHA256SUMS.txt'
Get-ChildItem $FirmwareDir -Recurse -File | Where-Object { $_.Name -ne 'SHA256SUMS.txt' } | ForEach-Object {
    "{0}  {1}" -f (Get-FileHash -Algorithm SHA256 $_.FullName).Hash.ToLower(), $_.FullName.Substring($FirmwareDir.Length + 1)
} | Sort-Object | Set-Content -Encoding ASCII $hashFile

# ---------------------------------------------------------------- 5. optional iasl
$iasl = Get-Command iasl -ErrorAction SilentlyContinue
if ($iasl) {
    Get-ChildItem "$OutDir\acpi" -Filter '*.bin' | ForEach-Object {
        Push-Location $OutDir
        & $iasl.Source -d $_.FullName | Out-Null
        Pop-Location
    }
}

# ---------------------------------------------------------------- 6. summary
$msi = (Get-PnpDeviceProperty -InstanceId ($devs | Where-Object InstanceId -match 'VEN_8086&DEV_7D19' | Select-Object -First 1).InstanceId -KeyName 'DEVPKEY_PciDevice_InterruptSupport').Data
"Done. Output: $OutDir"
"Firmware/config extract: $FirmwareDir ($((Get-ChildItem $FirmwareDir -Recurse -File).Count) files)"
if ($msi) { "IPU6 DEVPKEY_PciDevice_InterruptSupport = $msi (3 = MSI + MSI-X enumerated)" }
