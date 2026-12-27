# Precision 5690 内置摄像头（Meteor Lake IPU6 / OV02E10）macOS 驱动

目标：在 **Dell Precision 5690 黑苹果**（Meteor Lake-H，IPU6EP-MTL，`8086:7d19`）上，
用自研 macOS 驱动栈让内置摄像头出画面，不依赖 Linux / Windows / 虚拟机。

> 状态（2026-12-27）：**Windows 本机 M0 采集已完成**（PnP 拓扑、完整 DSDT、IPU6/LJCA/IVSC/OV02E10 驱动信息、
> IVSC 固件与 OV02E10 配置已提取，见 `docs/01-hardware.md` §6）。kext 骨架尚未在 macOS 上编译；
> 仍缺：完整 SSDT 与 DSDT 反汇编（iasl）、PCI 配置空间、黑苹果侧 ioreg、Linux 栈基线。

## 目录

| 路径 | 作用 |
|---|---|
| `docs/00-plan.md` | 可行方案、分层、取舍与边界 |
| `docs/01-hardware.md` | 本机已核实硬件/拓扑/ID 事实 |
| `docs/02-architecture.md` | kext + 用户态 + Camera Extension 的接口设计 |
| `docs/03-bringup-gates.md` | M0–M5 阶段与每阶段的通过/放弃判据 |
| `scripts/recon-windows.ps1` | 在 Precision 5690 的 **Windows 本机**（非管理员）采集 PnP/DSDT/驱动包固件；已实际运行 |
| `scripts/recon-linux.sh` | 在 Precision 5690 的 Linux Live USB（裸机）上抓 ACPI/USB/PCI/media 全量信息 |
| `scripts/recon-macos.sh` | 在黑苹果侧抓系统/PCI/USB/ioreg 信息 |
| `kext/` | `P5690IPU6.kext` 骨架（PCI IPU6 probe + LJCA USB probe + BAR 寄存器 dump） |
| `reference/` | 上游 Linux 源码（gitignore，`scripts/fetch-reference.sh` 生成） |
| `tools/token_usage.py` | 只读 OpenCode 本地数据库，生成 token 用量台账 |
| `telemetry/` | `token-usage.md` / `token-usage.csv`：本会话累计 token 快照 |

## 当前可行方案一句话

**不做** PSYS/闭源 HAL 的移植（不可能：`ia_pal`/`ia_aiq`/PG 生成器是 Linux ELF 二进制 + 30 MB 调校数据）。
做 **"Raw-first"** 最小闭环：

```
OV02E10 ──MIPI CSI2──▶ IVSC (mei_csi) ──MIPI CSI2──▶ IPU6 ISYS ──DMA──▶ Raw Bayer 帧
   ▲ I2C over USB-LJCA            ▲ SPI over USB-LJCA (固件)         ▲ PCIe BAR0 / IPU MMU / CSE 认证
   └──────────── P5690IPU6.kext（IOKit kext：USB + SPI/I2C + IPU6 ISYS + MMU + DMA）────────────┘
                                   │ IOUserClient (共享内存 ring)
                                   ▼
                     p5690camerad（用户态软 ISP：debayer + 简易 AE/AWB → NV12）
                                   │ POSIX shared memory
                                   ▼
                     P5690CameraExt（CMIO Camera Extension，虚拟摄像头 → FaceTime/Zoom/浏览器）
```

## 立即可做的三步

0. **（已完成）** Windows 本机运行 `powershell -ExecutionPolicy Bypass -File .\scripts\recon-windows.ps1`，
   得到 PnP 拓扑、DSDT、IVSC 固件（`firmware/ivsc/`）与驱动包清单。
1. 剩余 M0 项：在 Precision 5690 上启动 Ubuntu/Fedora Live USB（裸机，**不要在 VMware 里跑**——
   VM 看不到宿主 ACPI/PCI，具体见 `docs/01-hardware.md` §6.4），把本目录拷进去，
   `sudo ./scripts/recon-linux.sh`，把 `captures/linux-*.tar.gz` 带回来。
   若想顺便验证硬件本身：按 `docs/01-hardware.md` 安装 `intel-ipu6-drivers` DKMS + HAL 后
   再跑一次 recon（包含 media 拓扑与固件路径）。
2. 在黑苹果侧 `./scripts/recon-macos.sh`（需要 `acpidump`，或用 OpenCore SysReport）。
3. 在 macOS + Xcode Command Line Tools 下 `cd kext && make`，加载 `P5690IPU6.kext`，
   `ioreg -l | grep P5690IPU6` + `dmesg | grep P5690IPU6` 应看到 BAR0 映射与只读寄存器 dump。

## 参考

- Linux 主线：`drivers/media/pci/intel/ipu6/*`（ISYS/Buttress/MMU/CPD）、`ipu-bridge.c`、
  `drivers/media/pci/intel/ivsc/mei_csi.c`、`drivers/misc/mei/vsc-*.c`、`platform-vsc.c`、
  `drivers/usb/misc/usb-ljca.c`、`drivers/mfd/ljca.c`、`drivers/spi/spi-ljca.c`、
  `drivers/i2c/busses/i2c-ljca.c`、`drivers/gpio/gpio-ljca.c`、`drivers/media/i2c/ov02e10.c`
- 树外：`intel/ipu6-drivers`（PSYS + 传感器）、`intel/ivsc-driver`、`intel/usbio-drivers`、
  `intel/ipu6-camera-hal`、`intel/ipu6-camera-bins`
- 本机已知 Linux 现象：Ubuntu Launchpad #2166564（Precision 5690：`8086:7d19` + `OVTI02E1` +
  `INTC10D0`(IVSC SPI) + `INTC10CF`(mei-csi swnode)；休眠后 IVSC 固件不重载导致摄像头死掉）

## Token 用量统计

`tools/token_usage.py` 以只读方式读取 OpenCode 本地数据库（`~/.local/share/opencode/opencode.db`，
可用 `--db` 覆盖），从 `session_v2` 取当前会话（`$OPENCODE_SESSION_ID`，可用 `--session` 覆盖）的
权威累计计数，并在 `telemetry/token-usage.csv` 追加变化快照、重写 `telemetry/token-usage.md`。

```bash
python tools/token_usage.py --label "M1"     # 记录一次快照（计数未变则不追加）
python tools/token_usage.py --json           # 只打印 JSON
```

口径：`reported_tokens_total = input + output + reasoning + cache_read + cache_write`（OpenCode
原始计数之和；本会话 prompt 大部分命中缓存，故 `cache_read` 占大头）。`input + output + reasoning`
为非缓存 token 量；`output` 与 `reasoning` 分开统计。最新累计见
[`telemetry/token-usage.md`](telemetry/token-usage.md)。

## License

Kext 与移植代码：GPL-2.0（源自 Linux 内核的寄存器定义与逻辑）。用户态工具独立目录另行标注。
