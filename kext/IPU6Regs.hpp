/* SPDX-License-Identifier: GPL-2.0 */
/*
 * IPU6Regs.hpp — register offsets / IDs for Meteor Lake IPU6 (IPU6EP-MTL).
 *
 * Values transcribed from the Linux kernel driver sources (GPL-2.0):
 *   drivers/media/pci/intel/ipu6/ipu-platform-buttress-regs.h
 *   drivers/media/pci/intel/ipu-platform*.h
 *   drivers/media/pci/intel/ipu.h
 *   drivers/mfd/ljca.c
 * See reference/ for the fetched copies.
 */
#ifndef P5690_IPU6_REGS_HPP
#define P5690_IPU6_REGS_HPP

#include <IOKit/IOTypes.h>

namespace p5690 {

/* ---- PCI / USB IDs (Precision 5690, Meteor Lake-H) ---- */
static constexpr UInt16 kIntelVendorId       = 0x8086;
static constexpr UInt16 kIpu6MtlDeviceId     = 0x7d19; /* IPU6EP_MTL_PCI_ID */
static constexpr UInt16 kLjcaUsbProductId    = 0x0b63; /* USB_DEVICE(0x8086, 0x0b63) */
static constexpr UInt16 kOv02e10I2cAddr      = 0x10;      /* OVTI02E1 on i2c-OVTI02E1 (confirm from ACPI _CRS / recon) */
/* OV02E10 (Linux drivers/media/i2c/ov02e10.c): 32-bit chip ID at reg 0x0000 */
static constexpr UInt32 kOv02e10ChipIdReg    = 0x0000;
static constexpr UInt32 kOv02e10ChipIdVal    = 0x45025610;
/* Supported mode: 1928x1088 @30fps, 2 MIPI data lanes, 10-bit Bayer */
static constexpr UInt16 kOv02e10Width        = 1928;
static constexpr UInt16 kOv02e10Height       = 1088;
static constexpr UInt8  kOv02e10DataLanes    = 2;
static constexpr UInt8  kOv02e10RgbDepth     = 10;
static constexpr UInt64 kOv02e10LinkFreqHz   = 360000000ULL; /* LINK_FREQ_360MHZ */
static constexpr UInt32 kOv02e10MclkHz       = 19200000;     /* 19.2 MHz */
static constexpr UInt32 kOv02e10SclkHz       = 36000000;     /* 36 MHz */

/* ---- BAR0 MMIO (16 MiB), offsets used by the Buttress / ISYS block ---- */
enum : UInt32 {
    /* generic */
    kRegWdt                     = 0x8,
    kRegBtrsCtrl                = 0xc,

    /* firmware reset / frequency requests / power state */
    kRegFwResetCtl              = 0x30,
    kRegIsFreqCtl               = 0x34,
    kRegPsFreqCtl               = 0x38,
    kRegPwrState                = 0x5c,

    /* firmware loading */
    kRegFwSourceBaseLo          = 0x78,
    kRegFwSourceBaseHi          = 0x7c,
    kRegFwSourceSize            = 0x80,

    /* interrupts */
    kRegIsrStatus               = 0x90,
    kRegIsrEnabledStatus        = 0x94,
    kRegIsrEnable               = 0x98,
    kRegIsrClear                = 0x9c,

    /* security / CSE auth */
    kRegSecurityCtl             = 0x300,
    kRegSku                    = 0x314,
    kRegSecurityTouch           = 0x318,
    kRegCameraMask              = 0x84,

    /* CSE <-> IUnit IPC (firmware authentication) */
    kRegIu2CseDb0               = 0x100,
    kRegIu2CseData0             = 0x104,
    kRegIu2CseCsr               = 0x108,
    kRegCse2IuDb0               = 0x304,
    kRegCse2IuData0             = 0x308,
    kRegCse2IuCsr               = 0x30c,

    /* ISH <-> IUnit IPC (syscom / firmware boot) */
    kRegIsh2IuCsr               = 0x50,
    kRegIsh2IuDb0               = 0x54,
    kRegIsh2IuData0             = 0x58,
    kRegIu2IshDb0               = 0x10c,
    kRegIu2IshData0             = 0x110,
    kRegIu2IshData1             = 0x114,
    kRegIu2IshCsr               = 0x118,

    /* sensor clocking */
    kRegSensorFreqCtl           = 0x16c,
    kRegSensorClkCtl            = 0x170,

    /* fabric / timers / CSI2 port mux */
    kRegFabricCmd               = 0x88,
    kRegTswCtl                  = 0x120,
    kRegTscLo                   = 0x164,
    kRegTscHi                   = 0x168,
    kRegCsi2PortConfigAb        = 0x200,
    kRegPsFreqCapabilities      = 0xf7498,
};

/* FW_RESET_CTL bits */
enum : UInt32 {
    kFwResetCtlStart            = 0x1,
    kFwResetCtlDone             = 0x2,
};

/* IS_FREQ_CTL / PS_FREQ_CTL bits */
enum : UInt32 {
    kFreqCtlStart               = 0x80000000,
    kFreqCtlRatioMask           = 0xff,
};

/* PWR_STATE */
enum : UInt32 {
    kPwrStateIsPwrShift         = 3,
    kPwrStateIsPwrMask          = 0x3 << 3,
    kPwrStatePsPwrShift         = 6,
    kPwrStatePsPwrMask          = 0x3 << 6,
    kPwrStateIsPwrUpDone        = 0x3,
    kPwrStatePsPwrUpDone        = 0x3,
};

/* SECURITY_CTL */
enum : UInt32 {
    kSecurityCtlFwSecureMode    = 1u << 16,
    kSecurityCtlFwSetupMask     = 0x1f,
    kSecurityCtlAuthDone        = 0x2,
    kSecurityCtlAuthFailed      = 0x8,
};

/* ISR bits */
enum : UInt32 {
    kIsrIsIrq                   = 1u << 0,
    kIsrPsIrq                   = 1u << 1,
    kIsrIpcExecDoneByCse        = 1u << 2,
    kIsrIpcExecDoneByIsh        = 1u << 3,
    kIsrIpcFromCseIsWaiting     = 1u << 4,
    kIsrIpcFromIshIsWaiting     = 1u << 5,
};

/* IPU6EP_MTL (MTL) firmware name expected in /usr/local/share/p5690/ */
static constexpr char kFirmwareName[] = "ipu6epmtl_fw.bin";
static constexpr char kFirmwarePath[] = "/usr/local/share/p5690/ipu6epmtl_fw.bin";

struct RegDesc {
    const char *name;
    UInt32      offset;
};

/* Read-only dump set for Phase 0 (before touching a single register). */
static const RegDesc kBootBlockRegs[] = {
    { "WDT",                 kRegWdt },
    { "BTRS_CTRL",           kRegBtrsCtrl },
    { "FW_RESET_CTL",        kRegFwResetCtl },
    { "IS_FREQ_CTL",         kRegIsFreqCtl },
    { "PS_FREQ_CTL",         kRegPsFreqCtl },
    { "PWR_STATE",           kRegPwrState },
    { "FW_SOURCE_BASE_LO",   kRegFwSourceBaseLo },
    { "FW_SOURCE_BASE_HI",   kRegFwSourceBaseHi },
    { "FW_SOURCE_SIZE",      kRegFwSourceSize },
    { "ISR_STATUS",          kRegIsrStatus },
    { "ISR_ENABLED_STATUS",  kRegIsrEnabledStatus },
    { "ISR_ENABLE",          kRegIsrEnable },
    { "SECURITY_CTL",        kRegSecurityCtl },
    { "SKU",                 kRegSku },
    { "SECURITY_TOUCH",      kRegSecurityTouch },
    { "CAMERA_MASK",         kRegCameraMask },
    { "IU2CSEDB0",           kRegIu2CseDb0 },
    { "IU2CSEDATA0",         kRegIu2CseData0 },
    { "IU2CSECSR",           kRegIu2CseCsr },
    { "CSE2IUDB0",           kRegCse2IuDb0 },
    { "CSE2IUDATA0",         kRegCse2IuData0 },
    { "CSE2IUCSR",           kRegCse2IuCsr },
    { "ISH2IUCSR",           kRegIsh2IuCsr },
    { "ISH2IUDB0",           kRegIsh2IuDb0 },
    { "IU2ISHDB0",           kRegIu2IshDb0 },
    { "IU2ISHCSR",           kRegIu2IshCsr },
    { "SENSOR_FREQ_CTL",     kRegSensorFreqCtl },
    { "SENSOR_CLK_CTL",      kRegSensorClkCtl },
    { "CSI2_PORT_CONFIG_AB", kRegCsi2PortConfigAb },
    { "PS_FREQ_CAPABILITIES", kRegPsFreqCapabilities },
};

} // namespace p5690

#endif /* P5690_IPU6_REGS_HPP */
