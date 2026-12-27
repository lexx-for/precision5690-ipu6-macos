/* SPDX-License-Identifier: GPL-2.0 */
/*
 * P5690IPU6 — Phase 0: probe Meteor Lake IPU6 (8086:7d19), map BAR0 and dump
 * the Buttress boot-block registers read-only.
 *
 * Reference (Linux, GPL-2.0):
 *   drivers/media/pci/intel/ipu6/ipu6.c          ipu6_pci_probe()
 *   drivers/media/pci/intel/ipu6/ipu6-buttress.c ipu6_buttress_init()
 *   drivers/media/pci/intel/ipu6/ipu6-buttress.h register accessors
 *
 * Linux probe order we are going to mirror in later phases:
 *   1. map BAR0, enable memory + bus master, set DMA mask 39-bit
 *   2. read SECURITY_CTL.FW_SECURE_MODE -> secure_mode
 *   3. load ipu6epmtl_fw.bin, validate CPD, copy package dir + map FW region
 *   4. power up ISYS then PSYS via IS_FREQ_CTL / PS_FREQ_CTL + PWR_STATE
 *   5. request MSI IRQ
 *   6. CSE authenticate (BOOT_LOAD -> BOOTLOADER_MAGIC 0xb00710ad at
 *      PSYS base + 0x15c -> AUTHENTICATE_RUN -> SECURITY_CTL == AUTH_DONE)
 *   7. IPU6 MMU init, syscom init, ISYS firmware start
 */
#include "P5690IPU6.hpp"
#include "IPU6Regs.hpp"

#include <IOKit/IOLib.h>
#include <IOKit/IOTimerEventSource.h>

#define super IOService
OSDefineMetaClassAndStructors(P5690IPU6, IOService)

bool P5690IPU6::start(IOService *provider)
{
    if (!super::start(provider))
        return false;

    fPci = OSDynamicCast(IOPCIDevice, provider);
    if (!fPci) {
        IOLog("P5690IPU6: provider is not IOPCIDevice\n");
        return false;
    }
    fPci->retain();

    /* Open the device so PCI config space / power management are accessible. */
    if (!fPci->open(this)) {
        IOLog("P5690IPU6: IOPCIDevice::open failed (continuing read-only)\n");
    }

    fPci->setMemoryEnable(true);

    const UInt32 id = fPci->configRead32(kIOPCIConfigVendorID);
    const UInt8  rev = fPci->configRead8(kIOPCIConfigRevisionID);
    IOLog("P5690IPU6: PCI vendor/device %04x:%04x rev %02x\n",
          id & 0xffff, (id >> 16) & 0xffff, rev);
    if ((id & 0xffff) != p5690::kIntelVendorId ||
        ((id >> 16) & 0xffff) != p5690::kIpu6MtlDeviceId) {
        IOLog("P5690IPU6: unexpected PCI ID, bailing out\n");
        return false;
    }

    IOMemoryDescriptor *mem =
        fPci->getDeviceMemoryWithRegister(kIOPCIConfigBaseAddress0);
    if (!mem) {
        IOLog("P5690IPU6: no BAR0 memory descriptor\n");
        return false;
    }

    /* Map the whole 16 MiB BAR, uncached. */
    fMap = mem->map(0, 0, 0, 0, kIOMapAnywhere | kIOMapInhibitCache);
    if (!fMap) {
        IOLog("P5690IPU6: BAR0 map failed\n");
        return false;
    }
    fBar = (UInt8 *)fMap->getVirtualAddress();
    fBarLength = (IOByteCount)fMap->getLength();
    IOLog("P5690IPU6: BAR0 mapped len=0x%llx va=%p\n",
          (unsigned long long)fBarLength, fBar);

    dumpBootBlockRegisters();
    loadFirmwareCheck();
    dumpMmioWindow(0x0, 0x80);

    /* Publish what we saw in the IORegistry for offline inspection. */
    setProperty("PCIRevisionID", rev, 8);
    setProperty("BAR0Length", (unsigned long long)fBarLength, 64);

    registerService();
    return true;
}

void P5690IPU6::stop(IOService *provider)
{
    super::stop(provider);
}

void P5690IPU6::free()
{
    if (fMap) {
        fMap->release();
        fMap = NULL;
        fBar = NULL;
    }
    if (fPci) {
        fPci->close(this);
        fPci->release();
        fPci = NULL;
    }
    super::free();
}

UInt32 P5690IPU6::mmioRead32(UInt32 offset) const
{
    if (!fBar || offset + 4 > fBarLength)
        return 0xffffffffu;
    UInt32 v = *(volatile UInt32 *)(fBar + offset);
    OSSynchronizeIO();
    return v;
}

void P5690IPU6::dumpBootBlockRegisters()
{
    IOLog("P5690IPU6: --- Buttress boot-block registers (read-only) ---\n");
    for (size_t i = 0; i < sizeof(p5690::kBootBlockRegs) / sizeof(p5690::kBootBlockRegs[0]); i++) {
        const p5690::RegDesc &r = p5690::kBootBlockRegs[i];
        IOLog("P5690IPU6:   %-22s [0x%05x] = 0x%08x\n",
              r.name, r.offset, mmioRead32(r.offset));
    }
    IOLog("P5690IPU6: --- end ---\n");
}

void P5690IPU6::dumpMmioWindow(UInt32 offset, UInt32 length)
{
    for (UInt32 off = offset; off < offset + length; off += 16) {
        IOLog("P5690IPU6: %05x: %08x %08x %08x %08x\n", off,
              mmioRead32(off + 0), mmioRead32(off + 4),
              mmioRead32(off + 8), mmioRead32(off + 12));
    }
}

/*
 * Phase 0 only checks whether the firmware file has been staged by the user:
 *   sudo mkdir -p /usr/local/share/p5690
 *   sudo cp ipu6epmtl_fw.bin /usr/local/share/p5690/
 * Actual firmware parsing / loading arrives in Phase 2.
 */
void P5690IPU6::loadFirmwareCheck()
{
    IOLog("P5690IPU6: expecting firmware at %s (%s)\n",
          p5690::kFirmwarePath, p5690::kFirmwareName);
    IOLog("P5690IPU6: secure_mode bit (SECURITY_CTL[16]) = %u, FW_SETUP = 0x%x\n",
          (mmioRead32(p5690::kRegSecurityCtl) & p5690::kSecurityCtlFwSecureMode) ? 1 : 0,
          mmioRead32(p5690::kRegSecurityCtl) & p5690::kSecurityCtlFwSetupMask);
}
