# 🐧 evergo · 红米 Note 11T 5G 主线 Linux

Redmi Note 11T 5G（`evergo` / `everpal`，MT6833 / 天玑 810）的 **mainline Linux** 镜像。
不是 Android，也不是套壳 —— 当前版本通过 **UEFI + ESP + 外部 DTB** 启动，支持与 Android
双系统共存（见 [docs/DUAL-BOOT.md](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/DUAL-BOOT.md)）。

---

## 📦 本版本构建产物

| 文件 | 说明 |
|:---|:---|
| `boot-uefi.img` | 128 MiB UEFI 预启动镜像（由 `evergo-uefi-port` 固定提交编译，刷入 `boot_b`） |
| `SILICIUM_UEFI.fd` | 2 MiB UEFI 固件卷（stage1 hot-jump / 调试用） |
| `esp.img` | 1 GiB FAT32（4096 字节扇区、LABEL=ESP）ESP 文件系统镜像，含 `/linux/Image`、`/linux/evergo.dtb`、`/EFI/UniXNU/unixnu.toml`；直接写入 `esp` 分区 |
| `esp.img.gz` | `esp.img` 的 gzip 版本（传输用） |
| `Image` | arm64 EFI-stub 内核（内嵌 busybox initramfs）；已包含在 `esp.img`，也可手动放入 ESP `/linux/Image` |
| `evergo.dtb` | 外部设备树（三摄/面板/触摸/内存节点）；已包含在 `esp.img`，也可手动放入 ESP `/linux/evergo.dtb` |
| `rootfs-<发行版>[-<edition>].simg` | ext4 根文件系统（`LABEL=evergo`），Android sparse 镜像 |
| `rootfs-<发行版>[-<edition>].img.gz` | 同一 rootfs 的 gzip 原始镜像 |
| `SHA256SUMS` | 本 Release 所有文件的 SHA-256 校验和 |

**发行版**：Arch Linux ARM · Debian 13 (trixie) · Ubuntu 26.04 LTS · Fedora 44 · Kali NetHunter 2026.4

**edition**（图形界面仅 Ubuntu；`nano`/`nethunter` 仅 Kali）：

| edition | 内容 |
|:---|:---|
| `minimal` | SSH + NetworkManager + `evergo-*` 工具（默认 rootfs 6 GiB） |
| `xfce` | XFCE + LightDM 自动登录（默认 rootfs 8 GiB） |
| `desktop` | 完整 `ubuntu-desktop` + 中文 + GNOME Initial Setup + 相机用户态（默认 rootfs 12 GiB） |
| `phosh` | 手机触控桌面 Phosh（默认 rootfs 10 GiB） |
| `nano` | Kali NetHunter `nano` 官方 rootfs（默认 rootfs 8 GiB，仅 Kali） |
| `nethunter` | Kali NetHunter `full`：XFCE + NetHunter 全套（默认 rootfs 16 GiB，仅 Kali） |

> 🧠 **不再区分 6/8 GiB 内存变体**：UEFI 会把 LK 提供的实际内存/预留区/面板信息合并进
> 外部 DTB，同一份 `Image` + `evergo.dtb` 适配 4 / 6 / 8 GiB 与两种面板（Tianma / CSOT）。
>
> 📏 **Release 单文件上限 2 GiB**：超过 2 GiB 的 rootfs 镜像只上传到 Actions workflow
> artifacts（保留 14 天）并在 Release 中跳过；`esp.img`/`esp.img.gz`、`Image`、`evergo.dtb` 与较小的 rootfs 始终发布。
>
> ⚠️ Kali NetHunter 为**原生启动**到 `ubuntu` 分区的 Kali rootfs（不是 Android NetHunter
> APP/chroot）。内核已内建 HID/mass storage/netfilter/ipset 支持，Kali 提供
> `evergo-nethunter-gadget` 管理工具；内置 MT6631 Wi-Fi 不支持 monitor/injection，USB host/外置
> Wi-Fi 仍需硬件与设备树验证，详见 BUILDING.md 的 Kali NetHunter 说明。

---

## 🚀 部署概要

完整步骤（分区、ESP、UEFI 槽切换、回滚）见
[docs/DUAL-BOOT.md](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/DUAL-BOOT.md)。

1. **UEFI 预启动镜像**：使用本 Release 的 `boot-uefi.img`（由 CI 从固定 commit 的
   `Evergo-Mainline/evergo-uefi-port` 编译并打包），通过 `fastboot flash boot_b boot-uefi.img`
   写入 B 槽（UFS 写保护导致系统内不能 `dd` 写 boot 槽）。
2. **分区**：保留/新建独立 `ubuntu`（ext4，`LABEL=evergo`）与 FAT32 `esp` 分区；
   双系统布局参考 DUAL-BOOT 的 `parted` 步骤。
3. **ESP**：把 `esp.img`（1 GiB FAT32、4096 字节扇区、卷标 `ESP`）写入
   `/dev/disk/by-partlabel/esp`（`/dev/sdc61`），**不要写整盘 `/dev/sdc`**；镜像已包含
   `/linux/Image`、`/linux/evergo.dtb` 和 `/EFI/UniXNU/unixnu.toml`：

   ```bash
   # 会覆盖 ESP 原有全部文件，先备份自定义文件
   dd if=esp.img of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
   # 或：gzip -dc esp.img.gz | dd of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
   ```

   需要保留 ESP 上其他文件时，可挂载后手动复制 `Image`、`evergo.dtb` 与
   `config/esp/unixnu.toml`（见 docs/DUAL-BOOT.md §5.4）。
4. **rootfs**：把 `rootfs-*.simg`（或 `rootfs-*.img.gz` 解压后的 raw）写入 `ubuntu`
   分区（TWRP/adb 或 SSH `dd`），必要时 `e2fsck -f`。
5. **启动**：重启进入 UEFI 菜单，选择 `Evergo Linux`；`Android (Slot A)` 返回 Android，
   从 Android 回 Linux 用 `fastboot --set-active=b` 后重启。

> 旧的 LK 单系统 `boot.img` / `userdata` 刷法已随本版本构建链退役；旧 Release 仍保留历史文件。

---

## ⏳ 首次开机

首次开机由 initramfs 自动把 ext4 根文件系统扩展到所在分区：

- 双系统：自动优先挂载 `/dev/sdc60`（`PARTLABEL=ubuntu`），6 GiB 初始镜像扩展到整个
  `ubuntu` 分区（验证机 64 GiB，可用约 63 GiB）；支持内核参数 `evergo.shrink=<size>`
  在挂载前缩容。
- 旧单系统安装：自动回退到 `/dev/sdc` 的 `loop0` 固定偏移 `0x304000000`，扩展到盘尾。
- 扩展成功后写入 `/.evergo-grown` 标记，后续开机跳过；失败则不写标记，下次自动重试。

启动后手机通过 USB **CDC-NCM（RNDIS 回退）** 网卡接入，固定持有 `169.254.42.1/16`：

```bash
ssh root@169.254.42.1        # 密码 evergo，首次登录进入设置向导
```

---

## ✅ 当前功能摘要

| 子系统 | 状态 | 说明 |
|:---|:---:|:---|
| 主控 / 存储 | ✅ | MT6833 8 核；128 GB UFS 2.2，双系统 rootfs 自动扩容 |
| 启动链 | ✅ | UEFI 菜单（`Evergo Linux` / `Android (Slot A)` / `UniXNU`）+ 外部 DTB |
| 显示 / 触摸 | ✅ | mediatek-drm + 90 Hz；两种 K16A 面板由 UEFI `/chosen/evergo,lcm` 自动选择触摸固件 |
| Wi-Fi | ✅ | MT6631 / gen4m + WMT/gen4m（Wi-Fi 固件随 rootfs `/lib/firmware` 提供） |
| 蓝牙 | 🟡 | BTIF + btmtkuart 可上电，initramfs 生成并持久化本地 BD 地址；BlueZ 文件传输待实测 |
| USB 网络 | ✅ | CDC-NCM 高速模式，直连电脑 169.254.42.1，插路由器可上网 |
| CPU / GPU 调频 | ✅ | CPU 小核 950 MHz–2.0 GHz、大核最高 2.4 GHz；GPU Panfrost 390–1068 MHz |
| 温控 / 电源 | ✅ | 13 路 LVTS + passive cooling；MT6360 充电 + MT6359 电量计 + Type-C/PD |
| 音频 / 振动 / 传感器 | ✅ | MT6833 AFE + MT6359 codec；AW8697；ALS/加速度等 |
| Snap / squashfs | ✅ | 内核 XZ/ZSTD/LZ4/LZO；镜像预装并启用 snapd |
| 虚拟化 | ✅ | KVM / VHOST / TUN |
| 相机 | 🟡 | 三摄 S5KJN1 / IMX355 / OV16A1Q 内核 SENINF→CAMSV3 出图；`config/camera` 静态配置与 Ubuntu desktop libcamera 0.8 + PipeWire SPA + Snapshot 用户态构建已集成，实机回归/录像待继续 |
| 基带 / 通话 / NFC | ❌ | 未移植 |

---

## 📚 文档

| 文档 | 内容 |
|:---|:---|
| [README](https://github.com/Evergo-Mainline/evergo-distro-builder#readme) | 项目总览、镜像矩阵、构建概览 |
| [Android + Linux 双系统](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/DUAL-BOOT.md) | UEFI 菜单、分区、ESP/rootfs 部署、槽切换与救援 |
| [刷机与使用教程](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/TUTORIAL.md) | 部署后首次开机、SSH、联网与日常使用 |
| [构建指南](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/BUILDING.md) | 本地/CI 构建、环境变量、内核与 initramfs |
| [硬件支持](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/HARDWARE.md) · [相机](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/camera/HANDOFF.md) | 子系统详情与遗留问题 |

---

## ⚠️ 警告

> 🗑️ **注意数据安全**：按 [docs/DUAL-BOOT.md](https://github.com/Evergo-Mainline/evergo-distro-builder/blob/main/docs/DUAL-BOOT.md)
> 重新分区会改动/清空 `userdata` 区域，请先备份 Android 数据；旧单系统刷法会直接覆盖整个
> `userdata`。想回 Android 可在 UEFI 菜单选 `Android (Slot A)` 或 `fastboot --set-active=a`。
>
> 🚫 **非官方支持**：本项目与小米、联发科无关。刷机有风险，变砖自负。

---

<div align="center">

**GPL-3.0-or-later**

🙏 内核移植：[Evergo-Mainline/linux_evergo](https://github.com/Evergo-Mainline/linux_evergo)

</div>
