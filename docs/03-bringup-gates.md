# 03 · Bring-up Gates（M0–M5）

原则：**每个 gate 有明确的"通过证据"和"放弃/改道判据"**。M1、M2 是 Go/No-Go：如果 LJCA 协议或
CSE 固件认证走不通，就不在 M3 之后继续投入，改道（外置 USB UVC / 手机当摄像头）或停在只读研究。

| Gate | 一句话 | 预估 | 当前状态 |
|---|---|---|---|
| M0 | Recon：ACPI / USB / PCI / media 全量事实 | 1–2 周 | **进行中**：Windows 本机采集已完成（PnP、DSDT、驱动包固件）；剩完整 SSDT、DSDT 反汇编、PCI 配置空间、macOS 侧 ioreg |
| M1 | LJCA USB 通信 + SPI/I2C/GPIO + IVSC 固件启动 | 1.5–3 月 | 未开始（**IVSC 固件已找到**：`firmware/ivsc/`，含 OVTI02E1 专用包）；Phase 0 USB 探针已写 |
| M2 | IPU6 上电 + CSE 固件认证 + IOMMU/syscom/ISYS 启动 | 2–4 月 | 未开始（只读 dump 已写） |
| M3 | CSI-2 收流 + OV02E10 出图 + IVSC 桥接，拿到第一帧 raw | 1.5–3 月 | 未开始 |
| M4 | UserClient + 软 ISP + Camera Extension 端到端出画面 | 1–2 月 | 未开始 |
| M5 | 休眠/唤醒、多客户端、长稳、泄漏 | 1–2 月 | 未开始 |

---

## M0 · Recon

**目标**：把 `docs/01-hardware.md` 第 5 节的问题全部回答，并拿到 macOS 侧现状。

**步骤**

1. 在 Precision 5690 上启动 Ubuntu 24.04+ Live USB（Try 模式，不安装），挂载/拷贝本目录。
2. 未装任何额外包时先跑一次：
   ```bash
   sudo ./scripts/recon-linux.sh
   ```
   产物：`captures/linux-<host>-<time>.tar.gz`（`acpidump`/`iasl -d`、`lspci -vvv`、`lsusb -v`、`dmesg`、`/sys/bus/*/devices` 摘要、`/proc/iomem`、`/sys/kernel/debug/gpio` 如可读、固件目录清单+sha256）。
3. 如网络允许，安装 Intel 相机栈后再抓一次（用于对照，不是必需）：
   ```bash
   sudo add-apt-repository -y ppa:oem-solutions-group/intel-ipu6
   sudo apt update && sudo apt install -y intel-ipu6-dkms intel-ipu6-camera-bins intel-ipu6-camera-hal
   # 重启进入 Live 环境（若 DKMS 需要重载）；再跑：
   sudo ./scripts/recon-linux.sh --tag with-ipu6
   ```
   或按 Intel 官方 `ipu6-drivers` README 的 DKMS 方式构建。
4. 在黑苹果 macOS 侧跑：
   ```bash
   ./scripts/recon-macos.sh
   ```
   （需要 `acpidump`：可从 Acidanthera 的 `acpidump`/`iasl` 二进制取得，或用 OpenCore SysReport；脚本缺工具时会跳过并记录。）
5. 把两个 tar 包放回本项目的 `captures/`（已 gitignore），把关键结论填进 `docs/01-hardware.md`。

**通过证据**
- 拿到 `DSDT/SSDT` 反编译文本，能看到 `OVTI02E1`、`INTC10D0`、`INTC10CF`、`8086:7d19`(PNP0C02/PCI 设备 `_ADR`)。
- `lsusb -v -d 8086:0b63` 显示接口与 bulk in/out 端点。
- 至少一条 `dmesg`（未装 or 装了 ipu6 栈）显示 IPU6 的 BAR0 物理地址与大小、secure/non-secure 模式。
- 固件目录里有 `ipu6epmtl_fw.bin`；确认 IVSC 固件的文件名/大小。
- macOS 侧：`system_profiler SPHardwareDataType`、`ioreg` 相机/USB/IPU6 相关条目、SIP/AMFI/OpenCore 版本、macOS 版本。

**放弃判据**：无（M0 只是信息收集；如果真机不是 `8086:7d19` / `OVTI02E1`，整个方案要按实际硬件重写）。

---

## M1 · LJCA + IVSC（Go/No-Go #1）

**目标**：kext 的 `P5690LJCA` 能通过 USB 与 LJCA 固件通话，并在其上跑通 SPI→IVSC 固件加载与 I2C→OV02E10 读芯片 ID（`0x0000` 4 字节 = `0x45025610`）。

**任务分解**

1. `LjcaUsb`：`IOUSBHostDevice::open`、找第一个 bulk in/out 端点（`usb_find_common_endpoints` 逻辑对应），
   实现命令头/应答匹配（参考 `reference/linux/drivers/usb/misc/usb-ljca.c` 的 `struct ljca_usb_cmd_hdr` / `ljca_usb_transfer`）。
   先复刻 `ljca_usb_probe` 的初始化序列：`GET_DEVICE_INFO`、`SET_DRIVER_INFO`（或读固件版本/能力）等。
2. `LjcaCore`：按 `usb-ljca.c` + `mfd/ljca.c` 实现 `ljca_register_driver` 等价的 cell 驱动注册与枚举。
3. `LjcaI2c`：实现 `xfer`（组合消息、速率/长度上限），实例化 sensor 客户端，先只读 `reg 0x0000`（`0x300a` 属于误记，正确是 `0x0000` 4 字节 ID）。
4. `LjcaSpi`：按 `spi-ljca.c` 实现 controller，对接 IVSC 的 SPI 时序（`reference/linux/drivers/misc/mei/vsc-fw-loader.c` 的固件包格式与握手）。
5. `IvscDevice`：移植 `ivsc-driver` / 主线中的 `vsc-tp.c`、`vsc-fw-loader.c`、`platform-vsc.c` 的状态机；把 `mei_csi` 的职责先抽象成内部接口（M3 才用）。
6. 固件：把 IVSC 固件（`M0` 确认文件）与 `ipu6epmtl_fw.bin` 放到 `/usr/local/share/p5690/`，kext 里只读路径加载并校验 SHA256。

**通过证据**
- 内核日志：LJCA 枚举成功、`GET_DEVICE_INFO` 返回体长度与版本合理；bulk 传输无 timeout。
- I2C：读 OV02E10 `reg 0x0000` 得到 `0x45025610`。
- SPI：IVSC 固件加载完成并能读回状态（TP 握手到 `IDLE`/`READY`，具体状态名对照 `vsc-tp.h`）。
- 卸载 kext 后 USB 设备仍能被系统正常回收，不 panic。

**放弃/改道判据**
- 若 LJCA 固件需要 host 侧不存在的签名/解锁（例如每次上电必须 Windows 工具 `ljca` 预配置），且 2 周内无法突破 → 停下重估。
- 若 IVSC 固件无法从合法渠道获得（Windows 驱动/LVFS/BIOS 里都拿不到）→ 评估"绕过 IVSC、让 IPU6 直接收 OV02E10"（物理上不经 IVSC 时需要改线/切 MIPI 开关，通常不可行）或改道。

---

## M2 · IPU6 上电 + CSE 认证 + ISYS 固件启动（Go/No-Go #2）

**目标**：IPU6 完成 Linux `ipu6_pci_probe()` 的等价流程，ISYS 固件开始跑，且能建立 syscom 队列。

**任务分解**（逐函数对照 `reference/linux/drivers/media/pci/intel/ipu6/`）

1. `ipu6_pci_probe` 骨架：`IOPCIDevice::open`、`setMemoryEnable`、`setBusMasterEnable(true)`、BAR0 map、读 `SECURITY_CTL` 得到 `secure_mode`。
2. `ipu6_buttress_init`：清/使能 ISR（`irq_clear`/`irq_enable`）、读 `BTRS_CTRL[9:8]` 得到 ref_clk、读 `WDT`、执行 `ipu6_buttress_ipc_reset`（CSE IPC 复位握手，4 次重试）。
3. `Ipu6Cpd`：加载 `ipu6epmtl_fw.bin`，`ipu6_cpd_validate_cpd_file` 的检查（`$CPD`、`ent_cnt`、component id、metadata 大小），构建 ISYS/PSYS pkg dir，`ipu6_map_fw_region` 的 DMA 映射。
4. `Ipu6Mmu`：`ipu6_mmu_hw_init`（PSYS MMU 临时映射以加载固件）、ISYS 两个 MMU + IMMU 的 L1/L2 配置。
5. 中断：`request_irq` 对应 `IOService::getInterruptType`/`IOInterruptEventSource`（MSI 单向量）；对照 `ipu6_buttress_isr` 实现状态读/清。
6. `ButtressPower`：`ipu6_buttress_power` 的 `FREQ_CTL` 编码（START|ratio|qos|iccmax）与 `PWR_STATE` 轮询（IS: bits[4:3], PS: bits[7:6], UP_DONE=0x3，200 ms 超时）。
7. `ipu6_buttress_authenticate`：写 `FW_SOURCE_BASE/SIZE` → `IU2CSEDATA0=BOOT_LOAD(1)`，等 `CSE2IUDATA0 & BIT0`（≤5 s）→ `AUTH_RUN(2)`，等 `CSE2IUDATA0 & BIT1`（≤10 s）→ 确认 `SECURITY_CTL.AUTH_DONE` 且无 `AUTH_FAILED`。
8. SYSCOM 与 ISYS 固件启动：`ipu6_syscom_*` 队列、`ipu6_fw_isys` 初始化（`ipu6_isys_init`、固件版本查询、ISYS MMU 初始化、ISP 配置）。
9. 调试：`p5690ctl dump` 把 Buttress 寄存器全量读出来；对每个失败点把 `SECURITY_CTL`/`CSE2IUDATA0`/`PWR_STATE` 值打到日志。

**通过证据**
- `SECURITY_CTL`：`FW_SECURE_MODE` 的值与 Linux 一致地报出（secure / non-secure）。
- `PWR_STATE` 的 IS 与 PS 都到 `UP_DONE(0x3)`。
- 固件认证成功：`AUTH_DONE=1`，`AUTH_FAILED=0`；`IU2CSECSR` 握手完成。
- ISYS 固件通过 syscom 回应版本查询（`ipu6_fw_isys_get_fw_version` 等价），无 WDT 超时。
- 连续 20 次模块加载/卸载无泄漏、无 panic。

**放弃/改道判据**
- `AUTH_RUN` 返回 `NACK`（`CSE2IUDATA0 & 0xffff == 0xf20`）或 `AUTH_FAILED`：说明 CSE 不接受此固件/来源。尝试 Linux 同款"unsigned fw"或 `non-secure` SKU 路径（BIOS 里关闭 CSME 安全启动/Intel Boot Guard 不可行则无解）。**若 secure 机器上无法过认证 → M2 失败，项目停止或改为外置摄像头**。
- `PWR_STATE` 长时间不到 `UP_DONE`：先查 ACPI 电源资源（M0 的 `_PR3`/`_PS0`/`PowerResource`，可能需要调用 ACPI 方法而不是只写 MMIO）；2 周内无进展 → 停下重估。
- ISR 完全收不到（MSI 路由问题）：可退化为轮询 `ISR_STATUS` 驱动状态机（性能差但能验证后续）。

---

## M3 · CSI-2 + OV02E10 + IVSC，第一帧 raw

**目标**：完整链路上电、配置、启动流，ISYS 收到 OV02E10 经 IVSC 发来的 1928×1088 10-bit Bayer 帧。

**任务分解**
1. `Ov02e10`：移植 `ov02e10_identify_module`、上电/待机表（`ov02e10_standby[]`/`ov02e10_streaming[]` 及全寄存器表 `mode_1928x1088_30fps_2lane[]`）、`ov02e10_set_stream`、曝光/增益控制；
   MCLK 19.2 MHz 由 IPU6 `SENSOR_CLK_CTL`/LJCA GPIO 提供（按 M0 ACPI 结果）。
2. `IvscBridge`：按 `mei_csi.c` 与 IVSC 固件的 CSI-2 透传/桥接控制（通道使能、lane 配置、sensor 上电时序）。
3. IPU6 DWC CSI-2 PHY + 端口映射：`CSI2_PORT_CONFIG_AB`、`ipu6-isys-csi2.c` 的端口/VC 配置、`ipu6-isys-phy.c`（DWC PHY 初始化序列，MTL 的速率配置）。
4. ISYS 接收：按 `ipu6-isys-queue.c` / `ipu6-fw-isys.c` 下发接收缓冲（IOVA + 大小），启动 stream，处理 `ISR` 帧完成；先做单路。
5. 调试：先使用 OV02E10 的 test pattern（`0x12`）或 IPU6 自带 TPG（`ipu6-isys-tpg.c`）验证 ISYS DMA 通路，再接真实 sensor。

**通过证据**
- 读到帧计数增加，DMA 缓冲内容非全 0、不是重复单值；长度 ≈ 1928×1088×10/8 对齐值。
- 导出 raw 文件（`p5690ctl capture --raw out.raw`），用 Python/ImageJ 按 BGGR 10-bit 解包可见图像轮廓（哪怕是绿屏/条纹）。
- 30 分钟内连续收流不丢帧 > 1%，无 WDT/ISYS 错误中断。

**放弃判据**：CSI2 PHY 无法 lock（PHY 状态寄存器始终非 ready）且对照 Linux 寄存器序列、多次 lane/时钟配置无果 → 重估。

---

## M4 · UserClient + 软 ISP + Camera Extension

**目标**：FaceTime/Zoom 选 "Precision 5690 Camera" 能看到正常色彩画面。

**任务分解**
1. `IOUserClient`：`open/close/externalMethod`，buffer ring（见 `docs/02-architecture.md` §3–§5）。
2. `p5690camerad`：raw 取帧 → 10-bit 解包 → debayer → CCM/gamma → 简易 AE/AWB（通过 kext ioctl 写 sensor）→ 缩放到目标分辨率 → NV12 写 shm。
3. `P5690CameraExt`：CMIOExtensionProvider + sink stream（1280×720 NV12 30fps），从 shm 读帧；容器 App 引导启用；
   `systemextensionsctl developer on` 本地开发。
4. 端到端联调：曝光收敛时间 < 2 s、白平衡不偏绿、延迟 < 150 ms、CPU < 1.5 核。

**通过证据**：FaceTime 设置里能选中并看到画面；Photo Booth 可拍照；`log stream` 无持续错误。

**放弃判据**：Camera Extension 在本机黑苹果无法加载且 `systemextensionsctl` 显示 entitlement/签名硬限制 → 退化为独立预览 App（非系统摄像头）并明确告知用户。

---

## M5 · 电源管理与稳定性

- 系统睡眠前停流、`stop()` 释放 DMA/IRQ/MMU；唤醒后完整重走 M1–M3 的初始化（不假设固件仍在跑）。
- 拔掉 LJCA / 关闭摄像头隐私开关 / 设备热拔插后的恢复。
- 多客户端（FaceTime + 浏览器同时开）用单一 daemon 多路分发。
- 长稳：连续 2 小时 1080p30，记录 RSS、VM 泄漏、帧率抖动。
- 文档化安装脚本（`scripts/install-macos.sh`，M4 再写）。

---

## 当前仓库进度（相对 gate）

| 产物 | 对应 gate | 状态 |
|---|---|---|
| `scripts/recon-windows.ps1` | M0 | 已在 Precision 5690 的 Windows 上运行：PnP 9 个相关设备、DSDT 629,637 B、驱动包清单 32 KB、固件 27 个文件 + SHA256 |
| `firmware/ivsc/` | M1 | 从 Windows `ivsc.inf` 驱动包提取：基础固件 `ivsc_fw_a{0,1,1_prod}.bin` + OVTI02E1 专用包/配置（`firmware/windows-extract/SHA256SUMS.txt`） |
| `reference/windows/` | M1–M4 | Windows 驱动 INF（IVSC/ov02e10/iaisp64/SpiOed/UsbI2c/UsbSpi/UsbGpio/CvfUsbBridge）与 OV02E10 的 aiqb/xml/cpf |
| `scripts/recon-linux.sh`、`scripts/recon-macos.sh` | M0 剩余 | 已写，`bash -n` 通过；等裸机 Linux Live 与 macOS 运行 |
| `kext/IPU6Regs.hpp`、`kext/P5690IPU6.{hpp,cpp}` | M0/Phase 0 | 已写：只读 dump Buttress 寄存器 + 安全位；未在 macOS 编译（本机无 SDK） |
| `kext/P5690LJCA.{hpp,cpp}` | M1 起点 | 已写：Phase 0 匹配 `8086:0b63`、记录 VID/PID；未编译 |
| `kext/Info.plist`、`kext/Makefile` | M0 | 已写；Makefile 用 `xcrun`，`make install` 走 `kmutil` |
| `tools/cpd_dump.py` + `firmware/ipu6epmtl_fw.bin` | M2 准备 | 已下载并在 Windows 上验证解析（`$CPD` 合法、7 个 component、内层 7 项） |
| `reference/*` | 全程 | 已拉取（.gitignore）；`linux/` 为主线的 73 个相关文件稀疏检出 |
| `docs/00..03` | — | 已完成 |

**下一步**：无需先做 VMware 虚拟机。剩余 M0 项按需补齐：
- 完整 SSDT / DSDT 反汇编：把 `captures/windows-acpi/DSDT.bin` 拷到 macOS/Linux 用 `iasl -d` 反汇编；
  动态 SSDT 需裸机 Linux Live 或管理员 `acpidump`/RWEverything；拿到后重点看 `\_SB.PC00.LNK1`（OV02E10 的
  `_CRS`/I2C 地址/GPIO）与 `\_SB.PC00.SPFD`/`IPU0` 的电源资源和 `_DSM`。
- Linux 栈基线（可选但推荐）：裸机 Linux Live 跑 `scripts/recon-linux.sh`（VMware 虚拟机拿不到宿主 PCI/ACPI）。
- 黑苹果侧：跑 `scripts/recon-macos.sh`；`cd kext && make`，`kextutil -n -d build/P5690IPU6.kext` 校验依赖后
  `sudo kextload build/P5690IPU6.kext`，把 `ioreg -l | grep -i P5690` 与
  `log show --last 2m --predicate 'eventMessage CONTAINS "P5690"'` 的输出带回。
