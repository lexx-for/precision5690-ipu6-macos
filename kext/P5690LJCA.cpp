/* SPDX-License-Identifier: GPL-2.0 */
/*
 * P5690LJCA — Phase 0 USB driver for the Intel LJCA (8086:0b63).
 *
 * Reference (Linux, GPL-2.0):
 *   drivers/usb/misc/usb-ljca.c   (USB transport, command queue)
 *   drivers/mfd/ljca.c            (MFD core, cells: spi/i2c/gpio)
 *   drivers/spi/spi-ljca.c
 *   drivers/i2c/busses/i2c-ljca.c
 *   drivers/gpio/gpio-ljca.c
 */
#include "P5690LJCA.hpp"
#include "IPU6Regs.hpp"

#include <IOKit/usb/IOUSBHostInterface.h>

#define super IOService
OSDefineMetaClassAndStructors(P5690LJCA, IOService)

bool P5690LJCA::start(IOService *provider)
{
    if (!super::start(provider))
        return false;

    fUsbDevice = OSDynamicCast(IOUSBHostDevice, provider);

    OSNumber *vid = OSDynamicCast(OSNumber, provider->getProperty("idVendor"));
    OSNumber *pid = OSDynamicCast(OSNumber, provider->getProperty("idProduct"));
    OSString *name = OSDynamicCast(OSString, provider->getProperty("USB Product Name"));
    const UInt32 vendor = vid ? vid->unsigned32BitValue() : 0;
    const UInt32 product = pid ? pid->unsigned32BitValue() : 0;

    IOLog("P5690LJCA: matched USB %04x:%04x \"%s\"%s\n",
          vendor, product, name ? name->getCStringNoCopy() : "?",
          fUsbDevice ? "" : " (provider is not IOUSBHostDevice)");

    if (vendor != p5690::kIntelVendorId || product != p5690::kLjcaUsbProductId) {
        IOLog("P5690LJCA: unexpected IDs, declining\n");
        return false;
    }

    /*
     * TODO(Phase 1): open the default interface, discover bulk in/out and
     * interrupt endpoints, submit the LJCA init sequence (GET_DEVICE_INFO),
     * then instantiate SPI (IVSC) and I2C (OV02E10) client drivers.
     */
    setProperty("LJCAVendorID", vendor, 32);
    setProperty("LJCAProductID", product, 32);

    registerService();
    return true;
}

void P5690LJCA::stop(IOService *provider)
{
    super::stop(provider);
}

void P5690LJCA::free()
{
    super::free();
}
