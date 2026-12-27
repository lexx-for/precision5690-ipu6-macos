# 02 · 架构设计（kext + 用户态 + Camera Extension）

## 1. 组件总览

| 组件 | 形态 | 运行位置 | 职责 | 状态 |
|---|---|---|---|---|
| `P5690IPU6.kext` | legacy IOKit kext（x86_64，GPL-2.0） | kernel | PCI IPU6 驱动、USB LJCA 驱动、SPI/I2C/GPIO 子系统、IVSC 控制、IPU6 Buttress/IOMMU/syscom/ISYS、DMA 与用户态客户端 | Phase 0 骨架已写（`kext/`） |
| `p5690camerad` | launchd daemon（C++/Rust） | user | 从 kext 取 raw Bayer 帧、debayer、AE/AWB、缩放、输出 NV12、控制传感器曝光/增益 | 未开始（M4） |
| `P5690CameraExt` | CMIO Camera Extension（`.systemextension` + app） | user | 把 daemon 的 NV12 帧作为系统摄像头喂给 FaceTime 等 | 未开始（M4） |
| `p5690ctl` | CLI | user | 调试：列设备、dump 寄存器、取单帧 raw、看统计 | 未开始 |

> 为什么用户态部分不塞进 kext：debayer/3A 用 CPU + Accelerate 写、崩了不影响内核、可热更新；
> kext 只保留必须在内核做的 DMA / MMIO / IRQ。

## 2. kext 内部结构（从 Linux 源码到 IOKit 类的映射）

```
P5690IPU6 (IOService, provider IOPCIDevice 0x7d198086)
 ├─ Buttress        寄存器层：MMIO map、power、CSE IPC、auth、TSC     ← ipu6-buttress.c
 ├─ CPD loader      ipu6epmtl_fw.bin 解析、pkg dir 构建、DMA 映射      ← ipu6-cpd.c
 ├─ Ipu6Mmu          IPU6 IOMMU（ISYS: L1/L2/IMMU, 2K 页, GDA 128 页） ← ipu6-mmu.c / ipu6-mmu-hw.c
 ├─ Syscom           固件队列/门铃（ISYS<->FW 共享内存 vivo 队列）     ← ipu6-fw-com.c
 ├─ Isys             上电、固件启动、CSI2 接收、DMA 写入用户缓冲        ← ipu6-isys*.c / ipu6-fw-isys.c
 └─ IOUserClient     open/close、mmap ring、DMA 缓冲登记、ioctl 控制

P5690LJCA (IOService, provider IOUSBHostDevice 0x8086:0b63)
 ├─ LjcaUsb          bulk out/in 收发、命令/应答匹配、超时重试         ← usb-ljca.c
 ├─ LjcaCore         多 cell 分发（SPI/I2C/GPIO）                       ← mfd/ljca.c
 ├─ LjcaSpi ──▶ IvscDevice (INTC10D0)：固件加载、TP 协议、mei_csi 桥   ← spi-ljca.c, ivsc-driver, vsc-tp.c, vsc-fw-loader.c, mei_csi.c
 ├─ LjcaI2c ──▶ Ov02e10：芯片 ID、上电/待机表、streaming、曝光/增益     ← i2c-ljca.c, ov02e10.c
 └─ LjcaGpio ──▶ 传感器/IVSC 复位、电源使能、LED
```

说明：

- **一个 kext、两个 personality** 只是因为它们通过不同总线枚举；两者若要互调，用 `IOService::waitForMatchingService`
  拿到对方 `IOService*`，通过一个内部 C++ 接口（`P5690Link` 单例）注册/查询，不走 IOKit property。
- `P5690LJCA` 在 `start()` 里 `open(provider, ...)` 后才能发控制/批量传输；Phase 0 只读属性并 `registerService()`。
- 用户态一次 `open` 只能有一个占用者（daemon），`p5690ctl` 在 daemon 停止时可用。

## 3. 数据面（DMA 与共享内存）

1. **固件区**：CPD 解析后，把 `iunit.met` 构建成 `_IUPKDR_` 包目录（见 `tools/cpd_dump.py` 末尾的编码说明），
   用 `IODMACommand`/`IOMemoryDescriptor` 拿物理/IOVA，写入 `FW_SOURCE_BASE_LO/HI`、`FW_SOURCE_SIZE`，CSE `BOOT_LOAD`。
2. **ISYS 帧缓冲**：每路 CSI2 stream 分配 4–8 个槽位（1928×1088×10bit ≈ 2.6 MiB/帧，取 16 MiB 对齐 4 MiB/槽 = 32 MiB），
   经 IPU6 ISYS IOMMU 映射成 IOVA，把 IOVA 写进 ISYS 的 CSI2 接收/写入描述符。
3. **用户态可见 ring**：kext 暴露一段共享内存（`IOSharedDataQueue` 或自管 `IOMemoryDescriptor` mmap）：
   - `p5690_frame_desc { u64 seq; u64 ts_ns; u32 width,height,stride,fourcc,bytes; u32 slot; u32 status; }`
   - 数据本身留在 DMA 槽位里（零拷贝）：daemon mmap 槽位，用完 `ioctl(P5690_IOC_QBUF/DQBUF)` 归还。
4. **中断**：MSI（单向量，共享）→ `IOInterruptEventSource` → 读 `ISR_STATUS`、清 `ISR_CLEAR`；ISYS 完成/帧结束/错误走 ISR 位分发。

## 4. 用户态软 ISP（`p5690camerad`）

- 输入：Bayer 10-bit packed（OV02E10 输出格式待 Linux `ov02e10.c` 的 `mbus_code` 确认，通常 `MEDIA_BUS_FMT_SBGGR10_1X10`），1928×1088@30。
- 步骤：解包 10-bit → 黑电平/坏点（固定表）→ 去马赛克（Malvar-He-Cutler 或 bilinear）→ 3×3 CCM → 亮度 gamma →
  自动曝光（按分区亮度目标调整曝光/增益，经 I2C 写回 sensor）→ 自动白平衡（灰度世界，限幅）→ 双线性缩放到请求分辨率（默认 1280×720）→ NV12。
- 性能预算：1928×1088×30 ≈ 63 MPix/s，单核 AVX2 做 bilinear+简单 AWB 足够；必要时用 Accelerate/vImage 或 Metal compute。
- 3A 先做"能看"级别：手动默认曝光/增益由 recon 的已知可用寄存器值起手，再闭环 AE。

## 5. 控制面与 IOUserClient ABI（草案）

```
enum P5690Ioctl {
  P5690_IOC_GET_INFO      = 0x100,  // 返回 PCA ids, fw status, sensor id, 能力
  P5690_IOC_SENSOR_READ   = 0x101,  // { reg, len } -> value（经 LJCA I2C）
  P5690_IOC_SENSOR_WRITE  = 0x102,
  P5690_IOC_REQBUFS       = 0x103,
  P5690_IOC_QBUF / DQBUF  = 0x104 / 0x105,
  P5690_IOC_STREAMON/OFF  = 0x106 / 0x107,
  P5690_IOC_SET_CTRL      = 0x108,  // exposure, gain, test_pattern
  P5690_IOC_DUMP_REGS     = 0x109,  // 调试
};
```

- 先用 `IOUserClient::externalMethod` + `IOExternalMethodArguments`；参数用标量结构 + 共享内存 mmap。
- 寄存器/固件/授权的调试入口都要求 root（daemon 以 root 跑；Camera Extension 不需要 root，它只读 shm）。

## 6. Camera Extension

- 目标：系统里出现名为 "Precision 5690 Camera" 的虚拟摄像头，`AVCaptureDevice` 可见。
- 结构：`P5690CameraExt.systemextension`（CMIOExtensionProvider，作为 sink 提供 1280×720 NV12 @30），
  容器 App 负责安装/启用（引导用户去 系统设置→隐私与安全性→相机扩展）。
- 数据传递：daemon 把 NV12 帧写入 POSIX shm（`/tmp/p5690cam.shm` 或 `~/Library/Caches`）并更新 seq；extension 在 sink 的
  `streamProperties` 线程里按 30fps 轮询/用 `dispatch_source` 定时器取最新帧，避免跨进程 XPC 拷贝大帧。
- 签名：本地开发阶段 ad-hoc 签名 + `systemextensionsctl developer on`；上架才需要 Developer ID + notarization。
- 备选（若 CMIO Extension 在本机黑苹果上 entitlement 受限）：一个 App 用 `AVCaptureVideoDataOutput` 不适用（那是消费者）；
  退路是 `CoreMediaIO` DAL 插件（macOS 14+ 被禁），所以 CMIO Extension 是唯一正路，M4 先验证 `CameraExtension` 模板能否加载。

## 7. 内存/并发/错误模型

- kext 内所有 MMIO 访问经 `volatile UInt32*` 封装 + `OSSynchronizeIO()`；寄存器轮询用 `IODelay`/`IOSleep` 有界循环，绝不无界自旋。
- 所有 DMA 缓冲用 `IOMemoryDescriptor` + `IODMACommand`（或 `IOBufferMemoryDescriptor` + `getPhysicalSegment`），
  设备 DMA mask 39-bit（x86_64 下 `IODMACommand` 取到的地址天然满足）。
- 错误路径必须在 `start()` 中回滚：释放 map、close PCI、注销服务；M1 之后每个子模块 `init()/fini()` 成对。
- 看门狗：M2 起在 Buttress 初始化后必须喂 WDT（`WDT` 写入 `1`），否则固件挂死后无法恢复 `[待对照 ipu6-buttress.c 确认喂法]`。

## 8. 签名、SIP 与加载（黑苹果注意）

- 本地开发：`csr-active-config` 放宽（至少允许未签名 kext）、`amfi_get_out_of_my_way=1`（OpenCore boot-arg）；
  kext 放 `/Library/Extensions`，`kmutil install --update-all` 或 `kextload`。
- 不需要 Apple 的 PCI transport entitlement，因为用的是 legacy kext 而非 DriverKit。
- `Info.plist` 里 `OSBundleLibraries` 版本号按目标 macOS 的 `com.apple.kpi.*` 实际版本调整（示例 20.0 为占位，
  用 `kextlibs -undef-symbols P5690IPU6` 校验）。

## 9. 测试与可观测性

- `ioreg -l -p IODeviceTree -r -n P5690IPU6` / `ioreg -l -r -c P5690IPU6` 看属性和匹配。
- `log show --last 2m --predicate 'eventMessage CONTAINS "P5690"'` 看 `IOLog`。
- 每阶段把关键寄存器值 setProperty 成 `OSData`/`OSNumber`，不必重编译就能从 ioreg 读状态。
- 内核崩了：`panic` 日志在 `/Library/Logs/DiagnosticReports/` 或 `nvram boot-args` 加 `keepsyms=1 debug=0x100`。
