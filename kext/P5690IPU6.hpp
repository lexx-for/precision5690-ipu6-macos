/* SPDX-License-Identifier: GPL-2.0 */
/*
 * P5690IPU6 — IOKit driver for the Meteor Lake IPU6 (8086:7d19) on Dell
 * Precision 5690, targeting the camera path only.
 *
 * Phase 0: map BAR0, dump the Buttress boot-block registers read-only.
 * Later phases: buttress power-up, CSE firmware auth + ISYS boot, IPU MMU,
 * syscom, ISYS capture, user client. See docs/.
 */
#ifndef P5690_IPU6_HPP
#define P5690_IPU6_HPP

#include <IOKit/IOService.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOMemoryDescriptor.h>
#include <IOKit/pci/IOPCIDevice.h>

class P5690IPU6 : public IOService
{
    OSDeclareDefaultStructors(P5690IPU6)

public:
    virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE;
    virtual void stop(IOService *provider) APPLE_KEXT_OVERRIDE;
    virtual void free() APPLE_KEXT_OVERRIDE;

private:
    IOPCIDevice   *fPci;
    IOMemoryMap   *fMap;
    UInt8         *fBar;
    IOByteCount    fBarLength;

    UInt32 mmioRead32(UInt32 offset) const;
    void   dumpBootBlockRegisters();
    void   dumpMmioWindow(UInt32 offset, UInt32 length);
    void   loadFirmwareCheck();
};

#endif /* P5690_IPU6_HPP */
