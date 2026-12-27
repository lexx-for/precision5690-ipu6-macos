/* SPDX-License-Identifier: GPL-2.0 */
/*
 * P5690LJCA — USB side of the camera path on the Dell Precision 5690.
 *
 * The camera sensor (OV02E10) sits on the I2C adapter exported by the Intel
 * La Jolla Cove Adapter (USB 8086:0b63), and the IVSC (INTC10D0, the CSI-2
 * bridge between sensor and IPU6) is reached over the same adapter's SPI.
 *
 * Phase 0: match the USB device, log descriptors/properties, stay passive.
 * Later: implement the LJCA command protocol (usb-ljca.c), then the
 * SPI (IVSC firmware load + vsc-tp) and I2C (OV02E10) cells, GPIO.
 */
#ifndef P5690_LJCA_HPP
#define P5690_LJCA_HPP

#include <IOKit/IOService.h>
#include <IOKit/IOLib.h>
#include <IOKit/usb/IOUSBHostDevice.h>

class P5690LJCA : public IOService
{
    OSDeclareDefaultStructors(P5690LJCA)

public:
    virtual bool start(IOService *provider) APPLE_KEXT_OVERRIDE;
    virtual void stop(IOService *provider) APPLE_KEXT_OVERRIDE;
    virtual void free() APPLE_KEXT_OVERRIDE;

private:
    IOUSBHostDevice *fUsbDevice;
};

#endif /* P5690_LJCA_HPP */
