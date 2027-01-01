<div align="center">

# 📱 红米 Note 11T 5G · 多发行版 Linux

**在 Redmi Note 11T 5G 上运行完整 Linux：UEFI 外部 DTB 启动、Android 双系统、SSH 可登、Snap 可用**

[![设备](https://img.shields.io/badge/设备-evergo%20%2F%20everpal-FF6900?style=for-the-badge&logo=xiaomi&logoColor=white)](https://github.com/Evergo-Mainline/evergo-distro-builder)
[![SoC](https://img.shields.io/badge/SoC-MT6833%20天玑810-00A3E0?style=for-the-badge)](https://github.com/Evergo-Mainline/evergo-distro-builder)
[![内核](https://img.shields.io/badge/内核-7.3.0--rc4-FCC624?style=for-the-badge&logo=linux&logoColor=black)](https://github.com/Evergo-Mainline/linux_evergo)
[![发行版](https://img.shields.io/badge/发行版-Arch%20%7C%20Debian%20%7C%20Ubuntu%20%7C%20Fedora%20%7C%20Kali%20NetHunter-1793D1?style=for-the-badge)](https://github.com/Evergo-Mainline/evergo-distro-builder/releases)
[![License](https://img.shields.io/badge/License-GPL--3.0--or--later-2ea44f?style=for-the-badge&logo=gnu&logoColor=white)](LICENSE)
[![CI](https://img.shields.io/github/actions/workflow/status/Evergo-Mainline/evergo-distro-builder/build.yml?style=for-the-badge&label=CI)](https://github.com/Evergo-Mainline/evergo-distro-builder/actions)

</div>

> 🍥 跑在手机裸硬件上的 **mainline Linux** —— 不是 Android，也不是套壳。
> 基于 [Evergo-Mainline/linux_evergo](https://github.com/Evergo-Mainline/linux_evergo) 主线内核与
> [Evergo-Mainline/evergo-uefi-port](https://github.com/Evergo-Mainline/evergo-uefi-port) 启动链，本仓库负责构建 **UEFI 固件/`boot-uefi.img`**、**ESP 镜像/`esp.img`**（含 `Image` + `evergo.dtb` + UniXNU 配置）以及多发行版 **rootfs**。

---

## 📑 目录

- [✨ 特性](#-特性)
- [🚀 快速开始](#-快速开始)
- [🖼️ 镜像矩阵](#️-镜像矩阵)
- [🎛️ 硬件支持](#️-硬件支持)
- [⚡ 性能数据](#-性能数据)
- [🛠️ 自行构建](#️-自行构建)
- [📖 文档](#-文档)
- [🧰 常用命令](#-常用命令)
- [⚠️ 警告](#️-警告)
- [🙏 致谢](#-致谢)
- [📜 License](#-license)

---

## ✨ 特性

| | |
|:---|:---|
| 📱 **完整 Linux** | Arch / Debian / Ubuntu / Fedora / Kali NetHunter 五发行版，`systemd` + 包管理器 + SSH，开箱即用 |
| 🤖 **Android + Linux 双系统** | UEFI 菜单切换 `Evergo Linux` / `Android (Slot A)` / `UniXNU`；独立 `ubuntu` + `esp` 分区 |
| 💾 **自动扩容** | rootfs 首次开机扩展到所在分区（双系统验证机 `ubuntu` 分区 64 GiB） |
| 🖥️ **多种形态** | `minimal` 命令行、`xfce` 轻量桌面、`phosh` 手机触控桌面、`desktop` 完整 Ubuntu 桌面；Kali 提供 `minimal`/`nano`/`nethunter`（XFCE + NetHunter full） |
| 📶 **Wi-Fi / USB 网络** | MediaTek WMT/gen4m Wi-Fi（固件随 rootfs 提供），CDC-NCM USB 网卡（`169.254.42.1`） |
| 🎮 **2.4 GHz + 1068 MHz** | 大核短时 2.4 GHz、GPU 最高 1068 MHz，性能全开（详见[性能数据](#-性能数据)） |
| 🔋 **电源完整** | MT6360 充电 + MT6359 电量计 + Type-C/PD 节点，`upower`/`power-profiles-daemon` 可用 |
| 🌡️ **温控 / 降频** | 13 路 LVTS + passive cooling，满载自动降频不烫手 |
| 📦 **Snap 可用** | 内核启用 squashfs XZ/ZSTD/LZ4/LZO，镜像预装并启用 snapd |
| 🔐 **启动链** | UEFI + ESP + 外部 DTB（内核 7.3 主线），SSH 密码登录 |

---

## 🚀 快速开始

### 1️⃣ 下载

前往 [**Releases**](https://github.com/Evergo-Mainline/evergo-distro-builder/releases)，下载：

- `boot-uefi.img` —— 128 MiB UEFI 预启动镜像（由 `evergo-uefi-port` 编译打包），用 `fastboot flash boot_b` 刷入
- `SILICIUM_UEFI.fd` —— 2 MiB UEFI 固件卷（stage1 hot-jump / 调试用，可选）
- `esp.img` / `esp.img.gz` —— 1 GiB FAT32（4096 字节扇区）ESP 文件系统镜像，已包含 `/linux/Image`、`/linux/evergo.dtb` 和 `/EFI/UniXNU/unixnu.toml`，可直接写入 `esp` 分区
- `Image` —— arm64 EFI-stub 内核（内嵌 initramfs），放到 ESP `/linux/Image`（也包含在 `esp.img` 中）
- `evergo.dtb` —— 外部设备树，放到 ESP `/linux/evergo.dtb`（也包含在 `esp.img` 中）
- `rootfs-<发行版>[-<edition>].simg` / `.img.gz` —— ext4 根文件系统
- `SHA256SUMS` —— 发布文件校验和

> 🧠 **不再区分内存变体**：UEFI 会把 LK 提供的实际内存/预留区/面板信息合并进外部 DTB，
> 4 / 6 / 8 GiB 共用同一份 `Image` + `evergo.dtb`。
>
> 📏 超过 GitHub Release 2 GiB 限制的 rootfs（常见于桌面版）只上传到 Actions artifacts，
> 请从对应 workflow run 下载。

### 2️⃣ 部署

当前版本采用 **UEFI + ESP + 独立 `ubuntu` 分区**启动，并支持与 Android 双系统共存。
完整分区、ESP 部署、UEFI `boot_b` 与槽切换步骤见 **[Android + Linux 双系统](docs/DUAL-BOOT.md)**。

概要：

1. 用本仓库/Release 的 `boot-uefi.img` 刷入 `boot_b`（由固定 commit 的 `Evergo-Mainline/evergo-uefi-port` 编译并用 `scripts/pack-uefi-boot.py` 打包）；
2. 按 DUAL-BOOT 用 `parted`/`sgdisk` 准备 `ubuntu`（ext4）与 `esp`（FAT32）分区；
3. 把 `esp.img` 写入 1 GiB 的 `esp` 分区（或手动把 `Image`、`evergo.dtb` 和 UniXNU 配置放入 ESP），把 rootfs 写入 `ubuntu` 分区；
4. 重启进入 UEFI 菜单选择 `Evergo Linux`。

> 旧的 LK 单系统 `boot.img` / `userdata` 刷法已随本版本构建链退役；旧 Release 仍可下载历史镜像。

### 3️⃣ 连上

首次开机自动扩容（约 1–10 分钟），随后：

```bash
ssh root@169.254.42.1        # 密码 evergo
```

手机通过 **USB RNDIS/NCM 网卡**接入：直连电脑零配置；插路由器还能上网。
没有串口 —— 一切操作走 SSH 或 `screen` 外接（可选）。

---

## 🖼️ 镜像矩阵

### 发行版

| 发行版 | 版本 | 默认 minimal rootfs | 包管理器 |
|:---|:---|:---:|:---|
| 🟦 **Arch Linux ARM** | rolling | 6 GiB | `pacman` |
| 🟥 **Debian** | 13 (trixie) | 6 GiB | `apt` |
| 🟧 **Ubuntu** | 26.04 LTS | 6 GiB | `apt` |
| 🟪 **Fedora** | 44 | 6 GiB | `dnf` |
| 🐉 **Kali NetHunter** | 2026.4 | 6 GiB（`nano` 8 / `nethunter` 16 GiB） | `apt` |

### 桌面形态（`edition`）

| edition | 内容 | 适合 |
|:---|:---|:---|
| `minimal` | SSH + NetworkManager + `nmtui` + `evergo-*` 工具（6 GiB） | 服务器 / 最稳最省内存 |
| `xfce` | XFCE + LightDM + 中文（8 GiB，Ubuntu） | 想要图形界面但不吃内存 |
| `phosh` | Phosh 手机触控桌面 + GDM 自动登录（10 GiB，Ubuntu） | 当触屏设备用 |
| `desktop` | **完整 `ubuntu-desktop`**：GNOME 全套应用、中文、IBus 拼音、Snap、相机用户态（12 GiB，Ubuntu） | 当主力桌面用 |
| `nano` | Kali NetHunter `nano` 官方 rootfs（8 GiB，仅 Kali） | Kali 轻量 CLI |
| `nethunter` | Kali NetHunter `full`：XFCE + NetHunter 全套工具（16 GiB，仅 Kali） | Kali NetHunter 桌面 |

> 🧑‍🚀 `desktop` 镜像**不预建账号**：首次开机由 GDM 拉起 **GNOME Initial Setup**，
> 语言、账号、密码全部由用户自己设置，真正做到开箱即用。
>
> 📦 桌面 rootfs 约 12 GiB，稀疏镜像通常超过 2 GiB，因此**只进 Actions artifacts，不进 Release**；
> Kali NetHunter `nethunter` full rootfs 更大（16 GiB 初始镜像），同样可能只留在 Actions artifacts。
> Release 里提供 `esp.img`/`esp.img.gz`、`Image`、`evergo.dtb`、UEFI 镜像和较小的 rootfs 镜像。
>
> ⚠️ Kali NetHunter 是本机**原生启动**的 Kali rootfs（不是 Android 下的 NetHunter APP/chroot）。
> 内核已内建 configfs HID/mass storage、HIDRAW/UHID、nftables/iptables/ipset 与 bridge/veth，
> Kali 镜像提供 `/usr/local/sbin/evergo-nethunter-gadget` 管理 HID 与 U 盘；
> 内置 MT6631 gen4m Wi-Fi 仍不支持 monitor/injection，USB host/外置 Wi-Fi 仍需硬件验证，
> 详见 [BUILDING.md](docs/BUILDING.md#kali-nethunter-说明)。

### 面板与触摸

| 面板 | `PANEL` 兼容字符串（回退值） | 触摸固件 |
|:---|:---|:---|
| 天马 Tianma | `k16a_36_02_0a_vdo,lcm` | `novatek_ts_fw.bin` |
| 华星 CSOT | `k16a_42_02_0b_vdo,lcm` | `novatek_ts_ct_fw.bin` |

内核会通过 UEFI 合并的 `/chosen/evergo,lcm` **自动识别实际面板并选择对应触摸固件**，
两种触摸固件都已内嵌进 `Image`；只有 A/B 测试时才需要用 `PANEL=` 强制回退 compatible 字符串。

---

## 🎛️ 硬件支持

| 子系统 | 状态 | 说明 |
|:---|:---:|:---|
| 主控 MT6833 / 天玑 810（8 核） | ✅ | 单 MC 域，`lscpu` 显示 8 物理核 |
| 启动链 / 双系统 | ✅ | UEFI 菜单（Linux / Android Slot A / UniXNU）+ 外部 DTB；独立 `ubuntu`/`esp` 分区 |
| 存储 128 GB UFS 2.2 | ✅ | 首次开机自动扩展到所在分区（验证机 `ubuntu` 64 GiB） |
| 显示 / 触摸 | ✅ | `mediatek-drm` + 90 Hz；两种 K16A 面板自动识别并加载对应 Novatek 固件 |
| Wi-Fi（MT6631 / gen4m） | ✅ | WMT 拉起 CONNSYS，固件由 rootfs `/lib/firmware` 提供；NetworkManager 管理；`regdom=CN` |
| 蓝牙 | 🟡 | BTIF + btmtkuart 可上电，initramfs 生成并持久化本地 BD 地址；BlueZ 传输待实测 |
| USB CDC-NCM | ✅ | 高速模式实测 ~5.2 MB/s |
| 音频 / 麦克风 | ✅ | MT6833 AFE + MT6359 sound card |
| 振动马达 | ✅ | AW8697 haptic |
| 充电 / 电量计 | ✅ | MT6360 charger + MT6359 fuel gauge + Type-C/PD |
| 传感器 | ✅ | ALS / 距离 / 加速度 / 陀螺仪 / 磁力计 |
| CPU DVFS | ✅ | 小核 950 MHz–2.0 GHz；大核 725 MHz–**2.4 GHz**（短时） |
| GPU DVFS | ✅ | Panfrost Mali-G57 MC2，390–**1068 MHz** |
| 温控 | ✅ | 13 路 LVTS + passive cooling，critical 115 °C |
| Snap / squashfs | ✅ | XZ / ZSTD / LZ4 / LZO 全开 |
| 虚拟化 / TUN / VHOST | ✅ | `kvm`、`vhost-net`、`tun` |
| 基带 / 通话 | ❌ | 未移植 |
| 相机 | 🟡 | 三摄（S5KJN1 / IMX355 / OV16A1Q）内核出图；`config/camera` + Ubuntu desktop 的 libcamera 0.8 / PipeWire SPA / Snapshot 用户态构建已接入；实机回归见 [相机文档](docs/camera/HANDOFF.md) |

---

## ⚡ 性能数据

真机实测（6 GiB 版本，室温，Thermal 默认策略）：

| 项目 | 数据 |
|:---|:---|
| 🧠 CPU 大核 | 短时 **2400 MHz**；8 核满载受 85 °C 温控回落 ~1950–2000 MHz |
| 🧮 SHA256 单线程 | 2.0 GHz **1229 MB/s** → 2.4 GHz **1476 MB/s**（+20%） |
| 🎮 GPU（OpenGL ES） | 880 MHz **21.5 fps** → 950 **23.2** → 1000 **24.4** → 1068 **26.0 fps**（+21%） |
| 💾 内存写 | ~1.93 GB/s（4.8 GB 写入） |
| 💽 UFS 顺序写 | ~257 MB/s |
| 🌡️ 8 核 5 分钟压力 | 稳定，温度平台 ~85 °C |
| 🔌 USB 网络 | ~5.2 MB/s |

---

## 🛠️ 自行构建

### 依赖

Ubuntu 24.04 主机（或 CI runner），需要：

```bash
sudo apt-get install -y build-essential gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
  ccache bc bison flex libssl-dev libelf-dev libncurses-dev cpio gzip xz-utils zstd \
  bzip2 unzip file python3 device-tree-compiler ca-certificates curl \
  debootstrap e2fsprogs qemu-user-static android-sdk-libsparse-utils \
  uuid-dev make git
```

构建 UEFI 镜像还需要 **Android NDK r26+**（验证版本 r30；提供 `clang`/`lld`/`llvm-objcopy`），
通过 `UEFI_NDK=/path/to/android-ndk-r30` 或 `ANDROID_NDK_ROOT` 指定；UEFI 源与 `deps.lock`
依赖树会自动拉取到 `out/`。ESP 镜像由 `scripts/make-esp-image.py` 用 Python 标准库直接生成，
不需要 `mkfs.vfat`/`mtools`，也不需要 root。

### 一句话构建

```bash
# 完整构建（内核 + DTB + 指定发行版 rootfs）
DISTRO=ubuntu EDITION=desktop ./build.sh

# 加上 UEFI 固件编译与打包
UEFI=1 DISTRO=ubuntu EDITION=desktop UEFI_NDK=$HOME/android-ndk-r30 ./build.sh

# 完整构建并附带 ESP 镜像 esp.img/.img.gz
ESP=1 DISTRO=ubuntu EDITION=desktop ./build.sh

# 只构建 UEFI 镜像 boot-uefi.img + SILICIUM_UEFI.fd（无需 root）
UEFI_ONLY=1 UEFI_NDK=$HOME/android-ndk-r30 ./build.sh

# 用已有的 out/Image + out/evergo.dtb 只打包 ESP 镜像（无需 root；CI esp job 同款模式）
ESP_ONLY=1 ./build.sh

# 只构建内核产物 Image + evergo.dtb（需要提供含 e2fsprogs 的 rootfs 供 initramfs 收集工具）
KERNEL_ONLY=1 INITRAMFS_ROOTFS=$PWD/rootfs-alpine ./build.sh

# 只构建 rootfs（不编译内核；CI 的 rootfs job 使用此模式）
ROOTFS_ONLY=1 DISTRO=ubuntu EDITION=desktop ./build.sh

# Kali NetHunter 原生 rootfs（官方 NetHunter ARM64 tarball）
ROOTFS_ONLY=1 DISTRO=kali EDITION=minimal ./build.sh
ROOTFS_ONLY=1 DISTRO=kali EDITION=nano ./build.sh
ROOTFS_ONLY=1 DISTRO=kali EDITION=nethunter ./build.sh   # full: XFCE + NetHunter 全套
```

产物在 `out/`：

```text
out/Image              # UEFI ESP /linux/Image
out/evergo.dtb         # UEFI ESP /linux/evergo.dtb
out/esp/linux/         # 上述两者的 ESP 拷贝目录
out/esp.img            # 1 GiB FAT32（4096B 扇区）ESP 镜像，含 /linux 与 /EFI/UniXNU
out/esp.img.gz         # esp.img 的 gzip 版本
out/rootfs.img         # ext4 rootfs（LABEL=evergo）
out/rootfs.img.gz      # gzip 原始镜像
out/rootfs.simg        # Android sparse 镜像
out/boot-uefi.img      # 128 MiB UEFI 预启动镜像（刷 boot_b）
out/SILICIUM_UEFI.fd   # 2 MiB UEFI 固件卷（stage1 hot-jump/调试）
out/SHA256SUMS
```

常用环境变量：

| 变量 | 默认 | 作用 |
|:---|:---|:---|
| `DISTRO` | `arch` | `arch` / `debian` / `ubuntu` / `fedora` / `kali` |
| `EDITION` | `minimal` | `minimal` / `xfce` / `desktop` / `phosh` / `nano` / `nethunter`（图形仅 Ubuntu；`nano`/`nethunter` 仅 Kali） |
| `PANEL` | `auto` | `auto` 由 UEFI/kernel 识别；可指定 `k16a_36_02_0a_vdo,lcm`（Tianma）或 `k16a_42_02_0b_vdo,lcm`（CSOT）作回退 |
| `ROOTFS_MB` | 见下 | minimal 6144 / xfce、nano 8192 / phosh 10240 / desktop 12288 / nethunter 16384 MiB |
| `NETHUNTER_VERSION` | `2026.4` | Kali 官方 NetHunter rootfs 版本（`KALI_ROOTFS_TARBALL` 可复用本地 tarball） |
| `KERNEL_ONLY` | `0` | `1` = 只构建 `Image` + `evergo.dtb` |
| `ROOTFS_ONLY` | `0` | `1` = 只构建 rootfs 镜像 |
| `UEFI_ONLY` | `0` | `1` = 只构建 `boot-uefi.img` + `SILICIUM_UEFI.fd`（无需 root） |
| `UEFI` | `0` | `1` = 完整构建时附带 UEFI 固件与 boot 镜像 |
| `ESP_ONLY` | `0` | `1` = 只用已有/指定的 `Image` + `evergo.dtb` 打包 `esp.img`（无需 root） |
| `ESP` | `0` | `1` = 完整构建时附带 `esp.img` + `esp.img.gz` |
| `ESP_IMAGE` / `ESP_DTB` | `out/Image` / `out/evergo.dtb` | `ESP_ONLY=1` 的输入文件（CI `esp` job 下载 artifact 后指定） |
| `ESP_CONFIG` | `config/esp/unixnu.toml` | 写入 ESP `/EFI/UniXNU/unixnu.toml` 的 UniXNU 配置 |
| `ESP_SIZE_MIB` | `1024` | ESP 镜像大小，默认与 1 GiB GPT `esp` 分区一致 |
| `UEFI_NDK` | `ANDROID_NDK_ROOT` | Android NDK r26+（验证 r30）根目录 |
| `UEFI_COMMIT` | 验证过的 pin | `Evergo-Mainline/evergo-uefi-port` 提交（见 [build.sh](build.sh)） |
| `INITRAMFS_ROOTFS` | — | `KERNEL_ONLY=1` 时提供含 `e2fsck`/`resize2fs` 的 rootfs（如 Alpine minirootfs） |
| `CAMERA_USERLAND` | `auto` | `auto` = Ubuntu desktop 自动构建相机用户态；`on`/`off` 强制开关 |

> 🧬 内核固定到 [`Evergo-Mainline/linux_evergo`](https://github.com/Evergo-Mainline/linux_evergo)
> 的验证提交（见 [build.sh](build.sh) 里的 `KERNEL_COMMIT`）；UEFI 固件固定到
> [`Evergo-Mainline/evergo-uefi-port`](https://github.com/Evergo-Mainline/evergo-uefi-port) 的
> 验证提交（`UEFI_COMMIT`），保证可复现。

### CI

GitHub Actions 全自动：

1. `plan` —— 静态校验脚本（含 UEFI 打包模板和 `config/esp/unixnu.toml`）并计算 distro/edition 矩阵（无内存变体）；
2. `kernel` —— `KERNEL_ONLY=1` 只编译一次内核，产出 `Image` + `evergo.dtb`；
3. `esp` —— 下载 `evergo-kernel` artifact，用 `ESP_ONLY=1` 打包 1 GiB FAT32 `esp.img`/`esp.img.gz`，并校验 FAT32/文件内容；
4. `rootfs` —— 各发行版/edition 并行 `ROOTFS_ONLY=1` 构建 rootfs（Ubuntu desktop 自动构建相机用户态；Kali 使用官方 NetHunter rootfs，minimal/nano/nethunter 可变体）；
5. `uefi` —— 拉取固定 commit 的 `evergo-uefi-port` 与 `deps.lock` 依赖树，用 Android NDK r30 编译 2 MiB FD + BootShim，产出 `boot-uefi.img` + `SILICIUM_UEFI.fd`；
6. `release` —— 汇总全部产物（含 ESP 镜像与 UEFI）、过滤 >2 GiB 文件、生成 `SHA256SUMS`，统一发布 `build-<YYYYMMDD>`（UTC 日期）Release。

---

## 📖 文档

| 文档 | 内容 |
|:---|:---|
| 📖 [刷机与使用教程](docs/TUTORIAL.md) | 下载、刷机、联网、首次登录、包管理、模式切换 |
| [Android + Linux 双系统](docs/DUAL-BOOT.md) | A/B 槽 + UEFI 菜单、`parted` 重新分区、ESP/rootfs 部署与切换 |
| [构建指南](docs/BUILDING.md) | 本地构建、CI、多发行版脚本、内核配置 |
| 🧩 [功能与内核模块](docs/MODULES.md) | 各功能对应内核配置/补丁 |
| 🔌 [硬件支持清单](docs/HARDWARE.md) | 硬件/虚拟化/PD/Snap 的验证状态 |
| 🧠 [内核提交记录](docs/KERNEL.md) | 每个内核功能的提交与实测结果 |
| 🩺 [抓 panic 日志](docs/PANIC.md) | 无串口时从 expdb 取回崩溃 trace |
| 🕳️ [踩坑记录](docs/TROUBLESHOOTING.md) | 按症状查：启动失败、不扩容、连不上、构建报错 |
| 📜 [文档索引](docs/README.md) | 全部文档导航 |
| 🤝 [参与贡献](CONTRIBUTING.md) | 提交规范、本地检查、测试清单 |

---

## 🧰 常用命令

```bash
evergo-mode status     # 当前 USB 网络模式（pc / router）
evergo-mode router     # DHCP 客户端，插路由器用（默认）
evergo-mode pc         # DHCP 服务端，直连电脑用
evergo-wifi scan       # 扫描 Wi-Fi
evergo-wifi connect "SSID" "密码"
evergo-wifi status     # 链路 / 地址 / 关联状态
evergo-wifi down       # 断开并关闭 Wi-Fi
evergo-info            # 一屏系统概览
```

---

## ⚠️ 警告

> 🗑️ **注意数据安全**：按 **[Android + Linux 双系统](docs/DUAL-BOOT.md)** 重新分区会改动/清空
> `userdata` 区域，请先备份 Android 数据；旧单系统刷法会直接覆盖整个 userdata（FBE 加密，主线 Linux
> 无法读取）。UEFI 菜单可切回 `Android (Slot A)`，或 `fastboot --set-active=a` 后重启；Android 可能需要
> 重新格式化数据分区。

> 🚫 **非官方支持**：本项目与小米、联发科无关，刷机风险自负。

> 🔋 **关机充电**：本机 fastboot 下无充电逻辑，长时间测试请保持供电。

---

## 🙏 致谢

| 贡献 | 来源 |
|:---|:---|
| 🧠 内核移植 | [Evergo-Mainline/linux_evergo](https://github.com/Evergo-Mainline/linux_evergo) |
| 🧱 UEFI 启动链 | [Evergo-Mainline/evergo-uefi-port](https://github.com/Evergo-Mainline/evergo-uefi-port)（Mu-Silicium + UniXNU） |
| 🐧 Arch 根文件系统 | [Arch Linux ARM](https://archlinuxarm.org/) |
| 💡 分区扩容思路 | [GengWei1997/linux-xiaomi-raphael-uboot](https://github.com/GengWei1997/linux-xiaomi-raphael-uboot) · [postmarketOS](https://postmarketos.org/) |
| 🔧 MT6833 主线化起点 | Poco M3 Pro 5G（camellia）项目 |
| 🧪 测试与反馈 | 所有在真机上刷过这个系统的朋友 |

---

## 📜 License

本仓库以 **GPL-3.0-or-later** 发布，完整条款见 [LICENSE](LICENSE)。

<div align="center">

⭐ 如果这个项目帮到你，点个 Star 支持一下

</div>
