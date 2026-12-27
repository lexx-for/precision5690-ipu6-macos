# 00 · 可行性方案与边界（Raw-first）

## 1. 目标

在 **Dell Precision 5690 黑苹果**（Meteor Lake-H，IPU6EP-MTL `8086:7d19`，OV02E10 传感器）上，
让内置摄像头在 macOS 原生应用（FaceTime / Photo Booth / 浏览器 / Zoom）里出图。

约束（已核实的事实，不是猜测）：

| 约束 | 影响 |
|---|---|
| macOS 无 V4L2 / vb2 / dma-buf / fwnode / MFD / MEI / runtime PM 等价框架 | Linux 驱动不能"直接编译"，必须重写为 IOKit kext（BSD 层 + PCI + USB + 自己实现子系统） |
| `ia_pal` / `ia_aiq` / `libbroxton_ia_pal` 等是 Linux x86-64 ELF 闭源库，另有 ~30 MB `.aiqb` 调校数据 | 无法在 macOS 用户态加载；PSYS 图像管线不能照搬 |
| macOS 14+ 禁用 DAL 插件；DEXT 的 PCI transport entitlement 需 Apple 批准 | 只能走 legacy kext（`/Library/Extensions`，SIP/AMFI 放宽）+ 用户态 daemon + CMIO Camera Extension（或 CoreMediaIO DAL 不可用后的虚拟摄像头路径） |
| macOS 26 Tahoe 是最后一个支持 Intel 的版本 | 窗口期有限，但目标机器已存在，不需要考虑 ARM |
| 本仓库开发机只有 Windows + Python 3.11，没有 clang/cmake/macOS SDK | kext 只能"写好 → 拷贝到黑苹果编译/加载 → 把日志带回"，无法本地编译验证 |

## 2. 为什么只做 "Raw-first"

Linux 上让这颗摄像头出图 = **ISYS raw 采集** + **PSYS/用户态 HAL 做 ISP**。
其中 PSYS 固件（`ipu6epmtl_fw.bin` 里的 PSYS 部分）虽然随内核固件加载，但驱动它的 `ia_pal`
用户态库是闭源 Linux ELF，且 HAL 有 14 万行 C++ 和 30 MB 调校数据。把它整体搬到 macOS
不是"移植"，是重写一个相机 ISP——不可行。

所以方案边界被钉死为：

```
OV02E10 ─MIPI CSI-2─▶ IVSC (INTC10D0, CSI-2 bridge) ─MIPI CSI-2─▶ IPU6 ISYS ─DMA─▶ Raw Bayer 帧
   ▲ I2C over 8086:0b63 (LJCA)      ▲ SPI over LJCA (固件 + 控制)        ▲ BAR0 / IPU6 IOMMU / CSE 固件认证
                     P5690IPU6.kext（IOKit，GPL-2.0）
                                   │ IOUserClient + 共享内存 ring
                                   ▼
                     p5690camerad（用户态软 ISP：debayer + AE/AWB + 缩放 → NV12）
                                   │ POSIX shm
                                   ▼
                     P5690CameraExt（CMIO Camera Extension 虚拟摄像头）
```

**不做**：PSYS、`ia_pal`/`ia_aiq`、HDR/3A 调校复刻、Windows/虚拟机（越出"自研驱动栈"目标）、
带通路的硬件 ISP 加速（v1 先 CPU，后面可选 Metal/Accelerate）。

## 3. 工作分解与工作量估计（专家级实现者，单人）

| 阶段 | 内容 | 乐观 | 现实 | 关键风险 |
|---|---|---|---|---|
| M0 | recon（Linux Live + macOS）、ACPI 表确认 `_CRS`/`_DEP`/GPIO/电源资源 | 1 周 | 2 周 | 传感器/IVSC 的 ACPI 资源藏在 `_CRS`/`_DSD` 里，需 `iasl -d` 逐表读 |
| M1 | LJCA USB 协议（bulk in/out、命令队列）+ SPI/I2C/GPIO 三路 + IVSC 固件加载与启动（`vsc-tp`、`vsc-fw-loader`） | 1.5 月 | 3 月 | LJCA 私有协议细节；**IVSC 固件已解决**（Windows 驱动包 `firmware/ivsc/`：基础固件 + OVTI02E1 专用包）；I2C 时序 |
| M2 | IPU6：BAR0、Buttress 上电（ISYS+PSYS 域）、CSE IPC 认证（`FW_SOURCE_BASE` + `BOOT_LOAD` + `AUTH_RUN`）、IPU6 IOMMU、syscom 队列、ISYS 固件启动 | 2 月 | 4 月 | **Go/No-Go**：CSE 认证是否允许非 Apple/非 Windows 签名的固件；secure_mode；MSI 中断路由 |
| M3 | DWC CSI-2 PHY 配置、CSI2 口映射、OV02E10 上电序列（LJCA GPIO + I2C 寄存器表）、IVSC `mei_csi` 透传/桥接、拿到第一帧 raw | 1.5 月 | 3 月 | 多实体链路（IPU6↔IVSC↔sensor）时序；lane 极性/频率；无逻辑分析仪时靠 MMIO 状态机寄存器定位 |
| M4 | IOUserClient + DMA 环形缓冲、用户态 debayer/AE/AWB、Camera Extension 打包 | 1 月 | 2 月 | Camera Extension 签名/entitlement（本地开发可用 ad-hoc + SIP 放宽，或先做 `chpk` 预览进程验证） |
| M5 | 休眠唤醒、拔插、多客户端、长时间稳定性、内存/IOMMU 泄漏 | 1 月 | 2 月 | macOS 电源管理没有 runtime PM 对应物，需手写状态机 |
| 合计 | | ~7 月 | 13–16 人月 | 见 `docs/03-bringup-gates.md` 的放弃判据 |

成功概率（专家全职、愿意做到 M3）：**20–35%**。最大不确定性不是代码量，而是 **M2 的 CSE 固件认证**
是否对第三方/非 Windows 加载路径开放，以及 **IVSC 固件文件能否合法取得并重放**。这两个在 M1/M2 就会被
证伪，因此先做；这也正是 "立刻行动" 的第一步。

## 4. 为什么不是更简单的路（保留记录）

- **USB UVC 摄像头 / 手机当摄像头**：1 小时可用，但不是"让内置摄像头工作"，已超出用户明确目标。
- **Android / Linux 虚拟机转发**：违反"不依赖 Linux/Windows/虚拟机"的约定，且 FaceTime 等对虚拟摄像头源有兼容性成本。
- **移植 PSYS + ia_pal**：不可行（闭源 ELF + 30 MB 调校数据 + 14 万行 HAL）。
- **DEXT 驱动**：PCI transport entitlement 拿不到，启动期无法绑定 IPU6；legacy kext 是本机唯一入口，但用户态部分仍用现代 CMIO Extension。

## 5. 决策记录

| # | 决策 | 理由 |
|---|---|---|
| D1 | kext 名 `P5690IPU6.kext`，bundle id `com.p5690.driver.P5690IPU6`，GPL-2.0 | 大量寄存器/流程源自 Linux 内核（GPL-2.0），派生作品必须 GPL-2.0 |
| D2 | 一个 kext 两个 personality：`P5690IPU6`（IOPCIDevice `0x7d198086`）+ `P5690LJCA`（IOUSBHostDevice `0x8086:0x0b63`） | IPU6 与 LJCA 是两条独立枚举总线，但共享传感器链路；同一 bundle 方便版本一致 |
| D3 | 固件不打包进仓库，运行时由用户放到 `/usr/local/share/p5690/ipu6epmtl_fw.bin` | 固件再分发许可不明确（Intel 二进制），仓库只放 SHA256 与校验工具 |
| D4 | 先只读 dump 寄存器（Phase 0），不写任何寄存器 | 避免在未看清 secure_mode / fw 状态前把设备锁死或进 WDT |
| D5 | 软 ISP 跑在用户态 CPU | 隔离崩溃；kext 只做 DMA 与 CSR；后续可换 Metal 实现 |
| D6 | 不实现 PSYS | 闭源 HAL 依赖，且 Raw-first 闭环不需要 |

## 6. 参考源码（已拉取到 `reference/`，均 .gitignore）

| 目录 | 用途 |
|---|---|
| `reference/linux/drivers/media/pci/intel/ipu6/` | 主线 IPU6 驱动（Buttress、CPD、MMU、ISYS、fw-com） |
| `reference/linux/drivers/media/pci/intel/ivsc/` | 主线 IVSC（`mei_csi`、`ivsc-csi` 等） |
| `reference/linux/drivers/misc/mei/vsc-*.c`、`platform-vsc.c` | IVSC 固件加载、TP 协议 |
| `reference/linux/drivers/usb/misc/usb-ljca.c`、`mfd/ljca.c`、`spi/spi-ljca.c`、`i2c/busses/i2c-ljca.c`、`gpio/gpio-ljca.c` | LJCA 全套 |
| `reference/linux/drivers/media/i2c/ov02e10.c` | 传感器驱动（芯片 ID、上电表、模式 1928×1088@30 2-lane） |
| `reference/ipu6-drivers/`、`ivsc-driver/`、`usbio-drivers/` | Intel 树外版本，与主线基本同步，便于交叉对照 |
| `reference/ipu6-camera-hal/` | 参考 `ipu6epmtl` 的配置/拓扑/寄存器序列（只读参考，不移植） |
| `reference/ipu6-camera-bins/` | 固件原始文件（`lib/firmware/intel/ipu/ipu6epmtl_fw.bin`，466944 bytes） |

已用 `tools/cpd_dump.py` 验证固件：`$CPD` 头合法，entry[1]=`iunit.met`（616 B，7 个 component），
entry[2]=`iunit`（462848 B，内层目录 7 项，offset 0x1000 起），`sys_ver=ipu6v6_IPU`，`fw_arch_ver=CSS3.0`。
