# 📖 刷机与使用教程

> 从下载到能用，一步步来。本文面向 **UEFI + ESP + 外部 DTB** 的当前构建，
> 完整分区与 Android 双系统步骤见 [Android + Linux 双系统](DUAL-BOOT.md)。遇到问题查
> [踩坑记录](TROUBLESHOOTING.md)。

## 目录

- [一、准备](#一准备)
- [二、下载镜像](#二下载镜像)
- [三、刷入](#三刷入)
- [四、首次开机](#四首次开机)
- [五、联网](#五联网)
- [六、首次登录向导](#六首次登录向导)
- [七、日常使用](#七日常使用)
- [八、路由器桥接](#八路由器桥接)
- [九、常见问题](#九常见问题)

---

## 一、准备

### 你需要

| 项目 | 说明 |
|:---|:---|
| 手机 | Redmi Note 11T 5G（`evergo` / `everpal`） |
| 电脑 | Windows / Linux / macOS |
| 工具 | [platform-tools](https://developer.android.com/studio/releases/platform-tools)（含 `fastboot`） |
| 线缆 | **能传数据的** USB 线（很多线只能充电） |

### 解锁 Bootloader

手机必须已解锁（`fastboot oem device-info` 里 `Device unlocked: true`）。小米的解锁流程见官网，需要账号绑定 7 天。

---

## 二、下载镜像

打开 [**Releases**](https://github.com/Evergo-Mainline/evergo-distro-builder/releases)，选最新一版。

### 文件命名规则

```
boot-uefi.img                          ← 128 MiB UEFI 预启动镜像（刷入 boot_b）
SILICIUM_UEFI.fd                       ← 2 MiB UEFI 固件卷（可选，调试用）
esp.img                                ← 1 GiB FAT32 ESP 镜像（含 Image/evergo.dtb/UniXNU）
esp.img.gz                             ← esp.img 的 gzip 版本（传输用）
Image                                  ← arm64 EFI-stub 内核（内嵌 initramfs）
evergo.dtb                             ← 外部设备树（含三摄/面板/触摸）
rootfs-<发行版>[-<edition>].img.gz     ← ext4 根文件系统（LABEL=evergo）
rootfs-<发行版>[-<edition>].simg       ← Android sparse 镜像（写入 ubuntu 分区用）
SHA256SUMS                             ← 发布文件校验和
```

> 📏 GitHub Release 单文件上限 2 GiB：超过限制的 rootfs（常见于 `desktop`、Kali
> `nethunter` full）只上传到 Actions artifacts，请到对应 workflow run 下载。

### 选哪个

| 项目 | 选择 |
|:---|:---|
| 发行版 | `arch` / `debian` / `ubuntu` / `fedora` / `kali` |
| 图形界面 | 仅 Ubuntu 提供 `xfce` / `phosh` / `desktop`；Kali 提供 `nano` / `nethunter`（full XFCE）；其他发行版用 `minimal` |
| RAM 大小 | 无需选择：同一份 `Image` + `evergo.dtb` 适配 4 / 6 / 8 GiB |
| 面板 | 无需选择：UEFI 自动识别 Tianma / CSOT 并加载对应触摸固件 |
| Kali NetHunter | 原生启动 rootfs；HID/mass storage/netfilter 内核支持已内建，外置 Wi-Fi/USB host 仍需硬件验证；内置 Wi-Fi 不支持 monitor/injection（见 [BUILDING.md](BUILDING.md#kali-nethunter-说明)） |

### 校验（建议）

```bash
# Linux / macOS
sha256sum -c SHA256SUMS

# Windows（逐个文件）
certutil -hashfile rootfs-ubuntu-desktop.img.gz SHA256
```

---

## 三、部署（UEFI + 双系统）

当前版本的启动链是 **UEFI + FAT32 ESP + 独立 ext4 `ubuntu` 分区**，并支持与 Android 双系统
共存。完整步骤（含 `parted` 分区、ESP 部署、UEFI 菜单与槽切换、回滚救援）见
[**Android + Linux 双系统**](DUAL-BOOT.md)。下面是概要：

1. **UEFI 预启动镜像**：使用本 Release 的 `boot-uefi.img`（由 `evergo-uefi-port` 固定提交编译），
   在 fastboot 下写入 B 槽（`fastboot flash boot_b boot-uefi.img`）；
2. **分区**：按 DUAL-BOOT 准备 `ubuntu`（ext4）与 `esp`（FAT32）分区；
3. **ESP**：把 Release/构建产出的 `esp.img`（或 `esp.img.gz`，1 GiB FAT32、4096 字节扇区、
   卷标 `ESP`，已包含 `/linux/Image`、`/linux/evergo.dtb`、`/EFI/UniXNU/unixnu.toml`）写入
   1 GiB 的 `esp` 分区（`/dev/sdc61`，`PARTLABEL=esp`），**不要写整盘 `/dev/sdc`**：

   ```bash
   # 会覆盖 ESP 原有全部文件，先备份自定义文件
   dd if=esp.img of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
   # 压缩传输后：gzip -dc esp.img.gz | dd of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
   ```

   需要保留 ESP 上已有其他文件时，可改为挂载分区后手动复制 `Image`、`evergo.dtb` 与
   `config/esp/unixnu.toml`（见 [DUAL-BOOT §5.4](DUAL-BOOT.md#54-写入-esp-镜像或手动放入-linux-内核dtb)）。

4. **rootfs**：把 `rootfs-*.simg` 或解压后的 `rootfs-*.img` 写入 `ubuntu` 分区
   （TWRP/adb 或 SSH `dd`，具体命令见 [DUAL-BOOT §5.2](DUAL-BOOT.md#52-写入-ubuntu-rootfs-到-ubuntu-分区)）；
5. **重启**：进入 UEFI 菜单选择 `Evergo Linux`；选 `Android (Slot A)` 回 Android，
   从 Android 回 Linux 用 `fastboot --set-active=b` 后重启。

> 旧的 LK 单系统 `boot.img` / `userdata` 刷法已随本版本构建链退役；若使用旧 Release，
> 请参考对应历史版本的刷机说明。

---

## 四、首次开机

### 时间

| 阶段 | 耗时 |
|:---|:---|
| 内核启动 + USB 网卡枚举 | ~20 秒 |
| 首次扩容（6 GiB → 所在分区，双系统验证机 64 GiB） | 1-10 分钟 |
| 用户态启动到 SSH | ~60 秒 |
| **之后每次开机** | **~60-90 秒** |

### 扩容在做什么

```
初始镜像 6 GiB  →  挂载 → e2fsck → resize2fs → 重新挂载 → 打标记
                 ↓
        所在分区（双系统为 ubuntu 64 GiB）
```

`resize2fs` 只扩元数据，所以很快。完成后会在根目录留一个 `/.evergo-grown` 标记，**下次开机跳过**。

> 如果扩容失败，标记**不会**写入 —— 下次开机会自动重试。

---

## 五、联网

> ⚠️ **没有串口！** COM / 串口控制台已完全移除。手机通过 **USB CDC-NCM/RNDIS 网卡**接入。

### 手机的两个身份

手机内部**固定**持有链路本地地址 **`169.254.42.1/16`**，这是永远不变的锚点。在此基础上 `usb0` 有两种模式：

| 模式 | 命令 | 手机做什么 | 适用场景 |
|:---|:---|:---|:---|
| 🌐 **router**（默认） | `evergo-mode router` | **DHCP 客户端** + 保持 `169.254.42.1` | 插路由器，**要外网** |
| 💻 **pc** | `evergo-mode pc` | **DHCP 服务端**（`192.168.42.1/24`） | 直连电脑，没路由器 |

### 场景一：直连电脑（最简单）

```
┌──────────┐   USB 线   ┌──────────┐
│   手机    │◄─────────►│   电脑    │
│169.254.42.1│          │ 自动 APIPA│
└──────────┘            └──────────┘
```

**电脑什么都不用配。** Windows / macOS / Linux 都会自动给 RNDIS 网卡分配 `169.254.x.x`，和 `169.254.42.1` 天然同网段。

```bash
ssh root@169.254.42.1      # 密码 evergo
```

**验证每一步**：

```bash
# ① 网卡出现了吗
#   Windows: ipconfig | findstr 169.254
#   Linux:   ip addr show | grep 169.254

# ② 网卡是 Up 吗
#   Windows: 网络适配器里看状态
#   Linux:   ip link

# ③ ping 通吗
ping 169.254.42.1

# ④ 端口通吗
#   Windows: Test-NetConnection 169.254.42.1 -Port 22
#   Linux:   nc -zv 169.254.42.1 22
```

### 场景二：插路由器（要外网）

```
┌──────────┐  USB 线  ┌──────────┐        ┌────────┐
│   手机    │◄────────►│  路由器   │◄──────►│ 互联网  │
│ DHCP 客户端│          │  br-lan  │        └────────┘
└──────────┘            └──────────┘
```

手机作为 **DHCP 客户端**加入路由器 LAN，拿到 `192.168.x.x`，**直接就能上网**：

```bash
# 在手机上
ping -c 3 baidu.com
apt update              # 或 pacman -Sy / dnf check-update
```

**这时怎么 SSH 进去？**

```bash
# 办法 1：查路由器的 DHCP 租约表，找 usb0 的 MAC 对应 IP
# 办法 2（推荐）：插电脑用 169.254.42.1 登录，然后
evergo-info             # 看所有 IP
```

> 💡 `169.254.42.1` 在 router 模式下**依然存在**，插电脑永远是后门。

### OpenWrt 路由器的坑

OpenWrt 默认**不会**把 USB 网卡桥进 LAN，需要装热插拔脚本 → [八、路由器桥接](#八路由器桥接)。

---

## 六、首次登录向导

第一次 SSH 登录进入彩色向导：

```
  ┌──────────────────────────────────────────────────────────────┐
  │   🐧  evergo   ·   Debian GNU/Linux 13   ·   首次登录设置      │
  │       Redmi Note 11T 5G  ·  MediaTek MT6833                  │
  └──────────────────────────────────────────────────────────────┘

  [1/3]  用户账户
  ─────────────────────────────────────────────────────────────
  ?  创建普通用户？[Y/n]
  ?  用户名 [evergo] :
  ?  密码（输入时不显示）  :
  ?  再输一次           :

  [2/3]  主机名
  ?  主机名 [evergo] :

  [3/3]  root 密码
  ?  修改 root 密码？[y/N]
```

**全部可以跳过**，直接继续用 `root` / `evergo`。

跳过向导后想重新跑：

```bash
evergo-first-login --force
```

### 登录后的欢迎界面

```
                                      root@evergo
                   -`                -----------
                  .o+`               OS       Debian GNU/Linux 13
                 `ooo/               Kernel   7.3.0-rc4-g805764287e7b
                `+oooo:              Uptime   5 hours, 6 mins
               `+oooooo:             Packages 203 (dpkg)
               -+oooooo+:            Shell    bash
             `/:-:++oooo+:           Memory   495 MiB / 5.63 GiB
            `/++++/+++++++:          Disk     2.1 GiB / 63 GiB (3%) ext4
           `/+++ooooooooooooo/`      CPU      mt6833 (8)
          ./ooosssso++osssssso+      -----------
         .oossssso-````/ossssss+     Network  usb0
        -osssssso.      :ssssssso.   Local IP 169.254.42.1
```

---

## 七、日常使用

### `evergo-mode` —— 切换 USB 网络模式

```bash
evergo-mode status      # 查看当前
evergo-mode router      # DHCP 客户端（插路由器）
evergo-mode pc          # DHCP 服务端（直连电脑免配置）
```

模式会持久化，重启后保持。

### Kali NetHunter gadget（仅 Kali）—— HID 与 U 盘模拟

```bash
sudo evergo-nethunter-gadget status
sudo evergo-nethunter-gadget hid keyboard   # 挂载 HID 键盘，节点 /dev/hidg0
sudo evergo-nethunter-gadget storage on /root/usb-share.img rw
sudo evergo-nethunter-gadget storage off
sudo evergo-nethunter-gadget hid off
```

挂载/卸载会重新绑定 UDC，`usb0` 可能短暂重新枚举；建议在本机终端执行，不要在依赖 `usb0` 的
SSH 会话里操作。

### `evergo-info` —— 系统概览

```bash
evergo-info
```

### 包管理器

```bash
# Arch
pacman -Syu
pacman -S <包名>

# Debian / Ubuntu
apt update
apt install <包名>

# Fedora
dnf update
dnf install <包名>
```

> 📦 **国内源已预配置**（清华），开箱即用。

### 服务管理

```bash
systemctl status sshd
systemctl restart systemd-networkd
journalctl -u evergo-watchdog -n 50
```

### 关机 / 重启

```bash
poweroff
reboot
```

---

## 八、路由器桥接

OpenWrt / LibWrt 默认不桥接 USB 网卡。把脚本放到 `/etc/hotplug.d/net/40-evergo-usb`：

```sh
#!/bin/sh
# 手机插入路由器 USB 口后自动桥进 br-lan
[ "$ACTION" = "add" ] || exit 0
case "$INTERFACE" in wan|lan3|pppoe-wan*|rmnet*) exit 0 ;; esac
DEVLINK=$(readlink -f "/sys/class/net/$INTERFACE/device" 2>/dev/null)
case "$DEVLINK" in *usb*) ;; *) exit 0 ;; esac
[ -e "/sys/class/net/$INTERFACE/brport" ] && exit 0
ip link set "$INTERFACE" up
ip link set "$INTERFACE" master br-lan
```

```bash
chmod +x /etc/hotplug.d/net/40-evergo-usb
```

然后手机插上路由器 USB 口，就会被 DHCP 分配地址，直接联网。

---

## 九、常见问题

| 现象 | 原因 | 怎么办 |
|:---|:---|:---|
| 网卡**完全没出现** | 内核没启动 / 线只能充电 | 换线；确认 UEFI 菜单与 ESP `/linux/Image` + `evergo.dtb` |
| 网卡 **Disconnected** | initramfs 阶段，正在扩容 | 等 1-10 分钟 |
| 网卡 **Up 但 ping 不通** | 还没到用户态 | 再等；看屏幕有没有报错 |
| **ping 通但 22 端口关** | sshd 没启动 | 查 [踩坑](TROUBLESHOOTING.md) |
| **卡在 Redmi logo / 不进 UEFI 菜单** | `boot_b` 未刷入或 ESP 缺少启动文件 | 重新 fastboot 刷 UEFI 镜像；检查 ESP `/linux/Image`、`/linux/evergo.dtb` |
| **开机后每 50 秒重启** | 看门狗没被喂 | 查 [踩坑记录](TROUBLESHOOTING.md#重启循环类) |
| **根分区还是 6 GiB** | 扩容失败或未挂到 `ubuntu` 分区 | 查 [踩坑记录](TROUBLESHOOTING.md#文件系统类) |
| `pacman -Sy` / `apt update` 失败 | 手机没外网 | 插路由器，别插电脑 |

更多 → **[docs/TROUBLESHOOTING.md](TROUBLESHOOTING.md)**

---

## 回滚到 Android

如果保留了 Android 分区（双系统）：在 UEFI 菜单选择 `Android (Slot A)`，或：

```bash
fastboot --set-active=a
fastboot reboot
```

Android 可能会要求重新格式化 data 分区（如果它被 Linux 改动过）。

想彻底恢复原厂：用小米官方线刷工具（MiFlash）刷完整包。

> 想在保留 Android 的同时运行 Linux：不要直接把 Linux 刷进 `userdata`，请按
> **[Android + Linux 双系统](DUAL-BOOT.md)** 的 `parted` 分区流程操作（GPT 切出独立 `ubuntu`/`esp`，
> UEFI 菜单配合 A/B 槽切换）。

---

<div align="center">

[← 返回 README](../README.md)

</div>
