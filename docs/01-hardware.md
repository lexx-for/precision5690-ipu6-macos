# 01 · 硬件与拓扑事实

本文只写**已从源码/上游信息核实**的事实；标 `[待 recon 确认]` 的条目必须用 `scripts/recon-linux.sh`
在真机上抓回来后再定稿。

## 1. 平台

| 项 | 值 |
|---|---|
| 机型 | Dell Precision 5690 |
| CPU | Intel Core Ultra（Meteor Lake-H，MTL） |
| IPU6 PCI | `8086:7d19`（`IPU6EP_MTL_PCI_ID`，`reference/ipu6-drivers/.../ipu.h:22`） |
| IPU6 BAR | BAR0，16 MiB，`IPU6_PCI_BAR=0`；IPU6 的 ISYS/PSYS 寄存器都在 BAR0 统一偏移 0（`ipu6-platform-regs.h`: `IPU6_UNIFIED_OFFSET 0`），ISYS DMEM 偏移 `0x200000`，PSYS DMEM 偏移 `0x100000` |
| IPU6 固件 | `ipu6epmtl_fw.bin`（466944 bytes，`$CPD` 容器）；Linux 路径 `intel/ipu/ipu6epmtl_fw.bin`（旧 `intel/ipu6epmtl_fw.bin`） |
| DMA 地址宽度 | 39-bit（`DMA_BIT_MASK(39)`，`ipu6.c`） |
| 传感器 | OmniVision **OV02E10**（ACPI HID `OVTI02E1`，Linux 驱动 `drivers/media/i2c/ov02e10.c`） |
| 传感器模式 | 仅一个：**1928×1088 @30fps，2-lane MIPI CSI-2，10-bit Bayer**；link freq 360 MHz；MCLK 19.2 MHz；SCLK 36 MHz |
| 传感器芯片 ID | 寄存器 `0x0000`（4 字节读）= `0x45025610` |
| 传感器 I2C 地址 | `0x10` `[待 recon 确认：来自 ACPI _CRS / `i2cdetect`]` |
| IVSC | Intel Visual Sensing Controller，ACPI `INTC10D0`；作为 MIPI CSI-2 bridge 连接 sensor 与 IPU6；固件经 SPI 加载 |
| IVSC 控制通道 | `mei_csi`（swnode `INTC10CF`；`ipu-bridge.c` 的 `ipu_sensor_config` 映射 `OVTI02E1`，link freq 360 MHz） |
| LJCA | Intel La Jolla Cove Adapter，USB `8086:0b63`（`usb-ljca.c`）；对 host 暴露 SPI / I2C / GPIO 三种"外设"；IVSC 挂在其 SPI 上，OV02E10 挂在其 I2C 上 |

## 2. 数据/控制通路

```
                ┌────────────────────────── PCIe ──────────────────────────┐
                │                                                          │
  ┌──────────┐  │   ┌──────────────────────┐        ┌────────────────────┐  │
  │ OV02E10  │──MIPI CSI2 (2 lane)──▶│ IVSC (INTC10D0)      │──MIPI──▶│ IPU6 ISYS (8086:7d19) │──DMA──▶ DRAM
  │ (OVTI02E1)│  │   └──────────────────────┘        └────────────────────┘  │
  └────┬─────┘  │        ▲ SPI (固件/控制)                 ▲ BAR0 CSR/IOMMU  │
       │ I2C    │        │                                  │ CSE IPC          │
       ▼        │   ┌────┴──────────────────────────────────┴───────────────┐  │
   USB 8086:0b63 (LJCA) ── bulk in/out ─────  host USB (IOUSBHostDevice)  │  │
                └──────────────────────────────────────────────────────────┘  │
```

要点：

1. **OV02E10 不在 IPU6 的 MIPI 直连口上**，而是 I2C 由 LJCA 代理访问；出图数据先经 IVSC 桥接。
   Linux 中这条链路靠 `ipu-bridge` 生成 swnode（`INTC10CF`）+ `ivsc` 驱动 + `mei_csi` 串起来。
2. IVSC 的固件/控制走 LJCA 暴露的 SPI，不是 PCIe。
3. IPU6 上电、固件认证、IOMMU、syscom、CSI2 接收都在 BAR0 内完成；CSE（CSME）通过
   `IU2CSEDATA0` / `CSE2IUDATA0` 一组 IPC 寄存器完成固件 `BOOT_LOAD` 与 `AUTH_RUN`。

## 3. 本机 Linux 已知现象

Ubuntu Launchpad **#2166564**（Precision 5690，内核日志摘要，二手信息，`[待 recon 确认]`）：

- `ivsc_csi: mei-csi probed without device fwnode`：IVSC 的 mei_csi 找不到 sensor fwnode
- `ov02e10 ... -517`（`-EPROBE_DEFER`）反复重试；相机不工作
- 休眠唤醒后 IVSC 固件不重载，摄像头彻底死掉（Linux 侧问题，不影响我们的 macOS 设计——我们不实现休眠自动重载，改用 M5 状态机）
- 社区常用 workaround：DKMS 安装 `intel-ipu6-dkms` / `intel-ipu6-camera-bins` / `intel-ipu6-camera-hal`（即 `ipu6-drivers` + `ivsc-driver` + `usbio-drivers`）

对我们 macOS 设计的三条结论：
- 不能假设 sensor 的 I2C 直接可达；**先 LJCA（M1）再谈 sensor（M3）**。
- IVSC 固件加载是独立 gate（M1）；它不在 `ivsc-driver` 仓库里，需从 Windows 驱动包 / LVFS / `ipu6-camera-bins` 之外找
  `[待 M0 确认可用性与文件名]`。
- ACPI 里相机相关 `_DEP` / `_CRS` / GPIO / `PowerResource` 必须完整 dump（M0）。

## 4. 寄存器参考（IPU6 Buttress，偏移均已写入 `kext/IPU6Regs.hpp`）

| 名称 | 偏移 | 说明 |
|---|---|---|
| `WDT` | 0x008 | 看门狗 |
| `BTRS_CTRL` | 0x00c | bits[9:8] 参考时钟指示（0→240MHz, 1→192MHz, 2→384MHz） |
| `FW_RESET_CTL` | 0x030 | BIT0 START, BIT1 DONE |
| `IS_FREQ_CTL` | 0x034 | BIT31 START, bits[19:16] ICCMAX, bits[15:8] QOS floor, bits[7:0] ratio |
| `PS_FREQ_CTL` | 0x038 | 同上（PSYS） |
| `PWR_STATE` | 0x05c | IS power FSM bits[4:3]，PS power FSM bits[7:6]；UP_DONE=0x3 |
| `FW_SOURCE_BASE_LO/HI` | 0x078/0x07c | 固件（CPD 包目录）DMA 地址 |
| `FW_SOURCE_SIZE` | 0x080 | 固件区大小 |
| `CAMERA_MASK` | 0x084 | 摄像头 mask |
| `ISR_STATUS/EN/CLEAR` | 0x090–0x09c | 中断状态/使能/清除 |
| `IU2CSEDB0/DATA0/CSR` | 0x100/0x104/0x108 | IUnit→CSE IPC；`DATA0`: `BOOT_LOAD=1`, `AUTH_RUN=2`, `AUTH_REPLACE=3`, `UPDATE_SECURE_TOUCH=16` |
| `CSE2IUDB0/DATA0/CSR` | 0x304/0x308/0x30c | CSE→IUnit IPC 应答（`BOOT_LOAD_DONE` BIT0, `AUTH_RUN_DONE` BIT1…） |
| `ISH2IUCSR/DB0/DATA0` | 0x050/0x054/0x058 | ISH→IUnit IPC |
| `IU2ISHDB0/DATA0/DATA1/CSR` | 0x10c–0x118 | IUnit→ISH IPC（syscom 队列/门铃） |
| `SKU` | 0x314 | bits[6:4] sku，bits[3:0] version |
| `SECURITY_CTL` | 0x300 | BIT16 secure mode；bits[4:0] fw setup；BIT0 SETUP_DONE，BIT1 AUTH_DONE，BIT3 AUTH_FAILED |
| `SECURITY_TOUCH` | 0x318 | secure touch 状态 |
| `SENSOR_FREQ_CTL / CLK_CTL` | 0x16c / 0x170 | 传感器时钟控制 |
| `TSW_CTL` | 0x120 | BIT8 soft reset |
| `FABRIC_CMD` | 0x088 | BIT0 START_TSC_SYNC，BIT4 IS_DRAIN |
| `TSC_LO / TSC_HI` | 0x164 / 0x168 | 时间戳 |
| `CSI2_PORT_CONFIG_AB` | 0x200 | CSI2 端口复用配置 |
| `PS_FREQ_CAPABILITIES` | 0xf7498 | PSYS 频率能力 |

Linux 关键超时/常量：`BUTTRESS_POWER_TIMEOUT_US=200ms`，`CSE_BOOTLOAD_TIMEOUT=5s`，
`CSE_AUTHENTICATE_TIMEOUT=10s`，`CSE_FWRESET_TIMEOUT=100ms`，`CSE_IPC_RESET_RETRY=4`。

## 5. 需要在 M0 用 recon 回答的问题

1. `_SB.PCI0` 下 `8086:7d19` 的 `_CRS`（BAR0 大小、是否 64-bit）、`_DSM`、`_PR3`/`_PS0` 等电源钩子。
2. `OVTI02E1` 与 `INTC10D0` / `INTC10CF` 的 ACPI 节点：`_HID`/`_CID`/`_UID`、`_CRS`（I2C 地址、GPIO、SPI 片选）、`_DEP`、`_DSD`（`clock-frequency`、`link-frequencies`、`data-lanes`、`lane-polarities`、`rotation`、`orientation`）。
   重点确认：**摄像头/IVSC 上电是否依赖 LJCA 的 GPIO**，以及 ACPI `PowerResource` 的 `_ON`/`_OFF` 顺序。
3. USB 描述符：`8086:0b63` 的配置/接口/端点（bulk in/out 端点号、wMaxPacketSize、接口类），以及是否存在多个 interface（LJCA 多 cell 复用）。
4. `lspci -vvv -s 00:05.0`（IPU6 的 BDF 待确认）：MSI/MSI-X capability、LTR、PM capability、`driver` 绑定。
5. Linux 上加载 `intel-ipu6-dkms` 前后 `dmesg` 中 `ipu6`/`ivsc`/`ljca`/`ov02e10` 的 probe 日志与 `media-ctl -p` 拓扑（用于和我们 M1–M3 的中间状态对照）。
6. `ls /lib/firmware/intel/ipu/`，确认 `ipu6epmtl_fw.bin`、IVSC 固件（`ivsc` / `vsc` 相关 `.bin`）是否存在及其名字/大小/SHA256。
