# 🛠️ 构建指南

> 只关心部署与刷机？看 [Android + Linux 双系统](DUAL-BOOT.md) 与 [刷机教程](TUTORIAL.md)。
> 只想用？看 [README](../README.md)。

## 目录

- [架构概览](#架构概览)
- [GitHub Actions 构建](#github-actions-构建)
- [本地构建](#本地构建)
- [多发行版机制](#多发行版机制)
- [环境变量](#环境变量)
- [构建流程详解](#构建流程详解)
- [kernel 与设备树](#kernel-与设备树)
- [initramfs](#initramfs)
- [分区与偏移](#分区与偏移)
- [发版](#发版)
- [相机用户态集成（CAMERA_USERLAND）](#相机用户态集成camera_userland)
- [桌面版与中文](#桌面版与中文)
- [启动脚本与面板](#启动脚本与面板)

---

## 架构概览

当前启动链是 **UEFI + ESP + 外部 DTB**。`evergo-uefi-port`（UEFI 菜单/Android 槽切换/
外部 DTB 合并）也由本仓库拉取固定提交并编译，打包成 `boot-uefi.img` 刷入 `boot_b`：

```
build.sh
  ├─ 1. 内核      pinned linux_evergo → config/evergo.config → olddefconfig 断言
  │               → DTS 最小适配（panel 回退 / desktop bootargs）→ dtbs
  ├─ 2. 固件      仅内嵌两块 Novatek 触摸固件（WiFi/BT 固件留给 rootfs）
  ├─ 3. initramfs 内联 busybox + e2fsck/resize2fs → 内嵌进 Image
  ├─ 4. rootfs    scripts/distro-<name>.sh → overlay → (Ubuntu desktop 相机用户态)
  │               → mke2fs -d → rootfs.img / .img.gz / .simg
  ├─ 5. UEFI      pinned evergo-uefi-port → fetch-deps.sh → build.sh → build-shim.sh
  │               → pack-uefi-boot.py → boot-uefi.img / SILICIUM_UEFI.fd
  ├─ 6. ESP       scripts/make-esp-image.py → 1 GiB FAT32/4096B 扇区镜像
  │               → out/esp.img + out/esp.img.gz（Image + evergo.dtb + UniXNU）
  └─ 7. 产物      out/Image + out/evergo.dtb + out/esp/linux/ + out/esp.img
                  + out/boot-uefi.img
```

**关键设计**：

- 根文件系统先做成普通目录，最后才 `mke2fs -d` 写入镜像，不需要 loop 挂载；
- 内核 `Image` 与发行版无关：initramfs 是自包含的 busybox，只额外带 `e2fsck`/`resize2fs`；
- UEFI 启动时把 LK 提供的实际内存大小、`/reserved-memory` 和 `/chosen/evergo,lcm` 面板信息
  合并进外部 `evergo.dtb`，所以没有 6/8 GiB 内存变体，也无需为面板单独编内核。

旧的传统 LK 单系统构建路径（`boot.img`/`userdata`/AVB/vendor DTB/`config/patches`）已退役并从本仓库移除；
历史镜像仍可在旧 Release 中找到。

---

## GitHub Actions 构建

Fork 仓库 → **Actions** → 「build evergo images」→ **Run workflow**。

| 参数 | 可选值 | 说明 |
|:---|:---|:---|
| `distro` | `arch` / `debian` / `ubuntu` / `fedora` / `kali` / `all` | 构建哪些发行版 |
| `edition` | `minimal` / `desktop` / `xfce` / `phosh` / `nano` / `nethunter` / `both` / `all` | 图形界面仅 Ubuntu；`nano`/`nethunter` 仅 Kali；`both`=minimal+desktop |
| `panel` | `auto` 或 `k16a_36_02_0a_vdo,lcm`（Tianma）/ `k16a_42_02_0b_vdo,lcm`（CSOT） | 仅作为 DTS 回退值；UEFI 会自动识别实际面板 |
| `rootfs_mb` | 默认 `6144` | `minimal` 的 rootfs 初始大小；其他 edition 使用 build.sh 默认值（xfce/nano 8192 / phosh 10240 / desktop 12288 / nethunter 16384） |

### 流水线结构

```
plan（静态校验脚本/模板 + 生成 distro/edition 矩阵）
  ├─ kernel  （KERNEL_ONLY=1 + Alpine minirootfs 提供 e2fsck/resize2fs）
  │            → out/Image + out/evergo.dtb → artifact evergo-kernel
  ├─ esp     （ESP_ONLY=1；下载 evergo-kernel 的 Image/evergo.dtb，无需 root）
  │            → esp.img + esp.img.gz → artifact evergo-esp
  ├─ rootfs  （矩阵：各发行版/edition，ROOTFS_ONLY=1，不编译内核）
  │            → rootfs-<distro>[-<edition>].simg/.img.gz
  │            → artifact evergo-rootfs-<distro>[-<edition>]
  └─ uefi    （UEFI_ONLY=1；拉取 pinned evergo-uefi-port、deps.lock 依赖树与 Android NDK r30）
               → boot-uefi.img + SILICIUM_UEFI.fd → artifact evergo-uefi
release（单 job，下载全部 evergo-* artifacts）
  → 过滤 >2 GiB 的单个文件（保留在 workflow artifacts）
  → 生成 SHA256SUMS，统一发布 tag build-<YYYYMMDD>（UTC 日期）
```

要点：

- `kernel` job 只编译一次内核；`KERNEL_ONLY=1` 跳过发行版 rootfs，`INITRAMFS_ROOTFS` 指向
  Alpine minirootfs（chroot 内安装 `e2fsprogs e2fsprogs-extra`），initramfs 从中收集
  `e2fsck`/`resize2fs`。
- `rootfs` job 用 `ROOTFS_ONLY=1` 独立构建，不依赖 `kernel` job，也不再按 RAM 变体重复构建。
  Ubuntu desktop job 由 `CAMERA_USERLAND=auto` 自动触发相机用户态（libcamera 0.8 + PipeWire SPA +
  Snapshot helper）构建。Kali NetHunter job 使用官方 ARM64 NetHunter rootfs，默认 `minimal`，
  `nano`/`nethunter` 通过 edition 显式选择；`nethunter` 为 XFCE + NetHunter full（16 GiB 初始镜像）。
- `esp` job 下载 `evergo-kernel` artifact 的 `Image`/`evergo.dtb`，以 `ESP_ONLY=1` 运行
  `scripts/make-esp-image.py` 生成 1 GiB FAT32（4096 字节逻辑扇区、LABEL=ESP）的 `esp.img`，
  并用 `--check` 校验内部文件内容；上传 `evergo-esp` artifact（含 `esp.img` 与 `esp.img.gz`）。
- `uefi` job 用 `UEFI_ONLY=1` 拉取固定 commit 的 `Evergo-Mainline/evergo-uefi-port`，运行其
  `scripts/fetch-deps.sh`、`build.sh`、`build-shim.sh`，再用 `scripts/pack-uefi-boot.py` 和
  `config/uefi/` 模板打包 `boot-uefi.img`；NDK r30 与 UEFI 依赖树使用 Actions cache 缓存。
- GitHub Release 单 asset 上限 2 GiB：桌面 rootfs 的稀疏/压缩镜像通常超限，因此只上传到
  workflow artifacts（保留 14 天）并在 Release 阶段打印 `::warning::`；`boot-uefi.img`、
  `SILICIUM_UEFI.fd`、`esp.img`/`esp.img.gz`、`Image`、`evergo.dtb` 和较小的 rootfs 始终进入 Release。
- `plan` job 会先做脚本静态检查：`bash -n build.sh scripts/*.sh`、`python3 -m py_compile scripts/*.py`，
  并确认 `config/uefi/` 模板与 `config/esp/unixnu.toml` 存在。

### 清理老 release

Actions → 「cleanup old releases」→ **Run workflow**：

| 参数 | 说明 |
|:---|:---|
| `keep_last` | 保留最近几个 build（默认 5） |
| `dry_run` | 默认 `true`，只打印要删什么；确认后改 `false` 真删 |
| `delete_tags` | 连 git tag 一起删（默认 true） |

只删 tag 形如 `build-<YYYYMMDD>`（以及旧版 `build-<数字>`）的自动构建，手工 release 不动。
本地也可以用脚本（需要带 repo 写权限的 token）：

```bash
GITHUB_TOKEN=ghp_xxx ./scripts/cleanup-releases.py --keep 5 --dry-run
GITHUB_TOKEN=ghp_xxx ./scripts/cleanup-releases.py --keep 5 --yes
```

---

> 内核崩了怎么抓日志（无串口）：见 [PANIC.md](PANIC.md)。

## 本地构建

### 依赖

```bash
# Ubuntu / Debian 主机（与 CI 基本一致）
sudo apt install -y \
    build-essential gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu \
    ccache bc bison flex libssl-dev libelf-dev libncurses-dev \
    cpio gzip xz-utils zstd bzip2 unzip file python3 device-tree-compiler \
    ca-certificates curl debootstrap e2fsprogs qemu-user-static \
    android-sdk-libsparse-utils uuid-dev make git
```

还要安装 **Android NDK r26+**（验证版本 r30，提供 `clang`/`lld`/`llvm-objcopy`），
把路径交给 `UEFI_NDK` 或 `ANDROID_NDK_ROOT`：

```bash
curl -LO https://dl.google.com/android/repository/android-ndk-r30-linux.zip
unzip -q android-ndk-r30-linux.zip
export UEFI_NDK="$PWD/android-ndk-r30"
```

普通内核/rootfs 构建需要 **root**（chroot / loop 等步骤；脚本会在非 root 时自动尝试 `sudo -E`
重新执行）；`UEFI_ONLY=1` 与 `ESP_ONLY=1` 不需要 root。ESP 镜像由 `scripts/make-esp-image.py`
仅用 Python 标准库生成，不依赖 `mkfs.vfat`/`mtools`。工作目录应位于原生 Linux 文件系统
（`/mnt/*` 等 Windows 挂载不支持 `fchmod`，apt/dpkg 会失败）。

### 跑

```bash
git clone https://github.com/Evergo-Mainline/evergo-distro-builder.git
cd evergo-distro-builder

# 完整构建（内核 + DTB + rootfs）
sudo DISTRO=debian EDITION=minimal ./build.sh

# 同时构建 UEFI 固件与 boot-uefi.img
sudo UEFI=1 UEFI_NDK=$HOME/android-ndk-r30 DISTRO=debian EDITION=minimal ./build.sh

# 完整构建并附带 ESP 镜像 esp.img/esp.img.gz
sudo ESP=1 DISTRO=debian EDITION=minimal ./build.sh

# 只构建 UEFI 固件与 boot-uefi.img（无需 root）
UEFI_ONLY=1 UEFI_NDK=$HOME/android-ndk-r30 ./build.sh

# 用已有的 out/Image + out/evergo.dtb 只打包 ESP 镜像（无需 root；CI esp job 模式）
ESP_ONLY=1 ./build.sh

# 用指定预构建文件打包 ESP 镜像
ESP_ONLY=1 ESP_IMAGE=/path/Image ESP_DTB=/path/evergo.dtb ./build.sh

# 只构建内核产物 Image + evergo.dtb（需要含 e2fsprogs 的 rootfs 树）
sudo KERNEL_ONLY=1 INITRAMFS_ROOTFS=$PWD/rootfs-alpine ./build.sh

# 只构建 rootfs（CI rootfs job 的方式）
sudo ROOTFS_ONLY=1 DISTRO=ubuntu EDITION=desktop ./build.sh

# Kali NetHunter 原生 rootfs（官方 kali-nethunter-rootfs-*-arm64.tar.xz）
sudo ROOTFS_ONLY=1 DISTRO=kali EDITION=minimal ./build.sh
sudo ROOTFS_ONLY=1 DISTRO=kali EDITION=nano ./build.sh
sudo ROOTFS_ONLY=1 DISTRO=kali EDITION=nethunter ./build.sh
```

### 产物

```
out/boot-uefi.img       128 MiB UEFI 预启动镜像（fastboot 刷 boot_b）
out/SILICIUM_UEFI.fd    2 MiB UEFI 固件卷（stage1 hot-jump / 调试）
out/Image               arm64 EFI-stub 内核（内嵌 initramfs）→ ESP /linux/Image
out/evergo.dtb          外部设备树 → ESP /linux/evergo.dtb
out/esp/linux/          上述两份文件的 ESP 拷贝目录
out/esp.img             1 GiB FAT32（4096 字节扇区）ESP 文件系统镜像，含 /linux 与 /EFI/UniXNU
out/esp.img.gz          esp.img 的 gzip 版本（用于 TWRP/adb/SSH 传输）
out/rootfs.img          ext4 rootfs（LABEL=evergo），默认 6/8/10/12 GiB
out/rootfs.img.gz       gzip 原始镜像（用于 dd/传输）
out/rootfs.simg         Android sparse 镜像（写入 ubuntu 分区用）
out/SHA256SUMS          产物校验和（存在的文件）
```

UEFI 源固定到 `build.sh` 中的 `UEFI_COMMIT`，依赖由 UEFI 仓库的 `deps.lock` 固定；
部署与槽切换见 [Android + Linux 双系统](DUAL-BOOT.md)。

### 复用已下载的东西

```bash
# 复用内核源码树，省一次 clone（内核必须与 KERNEL_COMMIT 兼容；旧 pre-WiFi 树会被检测）
KERNEL_SRC=/root/linux-evergo ./build.sh

# 复用 Arch tarball
ARCH_TARBALL=/path/ArchLinuxARM-aarch64-latest.tar.gz ./build.sh

# 复用 Debian rootfs tarball（如果本地已有）
DEBIAN_ROOTFS_TARBALL=/path/debian-trixie-arm64.tar.xz ./build.sh
```

---

## 多发行版机制

**核心原则：能用官方预构建的 rootfs 就直接解压，Debian 没有官方 rootfs 时才 bootstrap。**

| 发行版 | 源文件 | 来源 |
|:---|:---|:---|
| Arch | `ArchLinuxARM-aarch64-latest.tar.gz` | archlinuxarm.org / 清华 / OCF |
| Debian | debootstrap 生成的 rootfs（`main`，minbase） | 清华 Debian 镜像 |
| Ubuntu | `ubuntu-base-26.04-base-arm64.tar.gz` | cdimage.ubuntu.com / 清华 |
| Fedora | `Fedora-WSL-Base-44-*.aarch64.wsl`（plain tar） | 清华 / USTC |
| Kali NetHunter | `kali-nethunter-rootfs-{minimal,nano,full}-arm64.tar.xz` | kali.download（版本固定 + SHA256SUMS） |

**为什么 Debian 用 debootstrap**：Debian 官方没有 root filesystem tarball；cloud.debian.org 的
`debian-<suite>-generic*.tar.xz` 是磁盘镜像而非文件树。脚本用 `debootstrap --foreign` +
qemu-user 二阶段（`--no-check-gpg`，包本身仍由 apt 校验）。也可用
`DEBIAN_ROOTFS_TARBALL=...` 复用本地 tarball。

**为什么其他发行版不 bootstrap**：Arch/Ubuntu/Fedora/Kali NetHunter 都有官方 rootfs tarball，
解压即可，不受宿主 apt 配置/代理/密钥轮换影响。Kali 使用 NetHunter 官方通用 ARM64 rootfs
（不是 Raspberry Pi 设备镜像，也不是 debootstrap）；默认固定 `NETHUNTER_VERSION=2026.4` 并校验
官方 `SHA256SUMS`。

### 脚本分工

```
scripts/distro-arch.sh      Arch 专属（tarball + pacman -Syu）
scripts/distro-debian.sh    Debian 专属（debootstrap + qemu 二阶段 + 调 common）
scripts/distro-ubuntu.sh    Ubuntu 专属（下载 + 解压 + 调 common）
scripts/distro-fedora.sh    Fedora 专属（下载 + 解压 + 调 common）
scripts/distro-kali.sh      Kali NetHunter 专属（官方 NetHunter tarball + 归一化 + 调 common）
scripts/distro-common.sh    debian/ubuntu/fedora/kali 的公共配置
scripts/camera-userland.sh  Ubuntu desktop 相机用户态（libcamera/PipeWire/Snapshot）构建
scripts/collect-libs.py     收集 initramfs 中动态工具所需的库
```

`distro-common.sh` 负责换源（清华 + `Acquire::ForceIPv4`）、全量升级、安装基础包、
设置 root 密码/主机名、mask 首启阻塞服务、校验 `sshd`/`e2fsck`/`resize2fs`/systemd/密码哈希等。
Debian/Ubuntu 会预装并启用 `snapd` 且确保不被 mask（`build.sh` 也会检查）。Kali 使用官方
NetHunter rootfs，跳过 rolling `dist-upgrade` 与 snapd，只补装 evergo 所需的基础网络/系统包；
`nethunter` 变体额外启用 LightDM XFCE 自动登录（`kali` 用户）。

### Kali NetHunter 说明

- 这是**原生启动**到独立 `ubuntu` 分区的 Kali NetHunter rootfs，不是 Android 下的 NetHunter
  APP/chroot。Android NetHunter 的 APP、`/data/local/nhsystem` 及 Android 内核补丁不适用。
- 变体：
  - `EDITION=minimal` → 官方 `kali-nethunter-rootfs-minimal-arm64.tar.xz`（CLI NetHunter core）
  - `EDITION=nano` → 官方 `nano` rootfs（8 GiB 初始 rootfs）
  - `EDITION=nethunter` → 官方 `full` rootfs（XFCE + NetHunter 全套，16 GiB 初始 rootfs）
- 官方 tarball 顶层为 `kali-arm64/`，`distro-kali.sh` 会展开并清理 Android/chroot 空目录；
  `/captures` 保留给 NetHunter 工具使用。
- 内核能力：`config/evergo.config` 已内建（本构建只生成 `Image`，不生成模块）NetHunter 所需
  `USB_CONFIGFS_F_HID`、`USB_CONFIGFS_MASS_STORAGE`、`HIDRAW`、`UHID`、`NF_TABLES`/`NFT_COMPAT`、
  legacy iptables（`NETFILTER_XTABLES_LEGACY` + `IP_NF_IPTABLES_LEGACY`）、`IP_SET` 及
  `BRIDGE`/`VETH`；`build.sh` 会在 `olddefconfig` 后断言这些符号必须为 `=y`。
- Kali rootfs 预装 `iptables`、`nftables`、`ipset`、`hostapd`、`dnsmasq-base`、`bridge-utils`、
  `ethtool`、`usbutils`，并提供 `/usr/local/sbin/evergo-nethunter-gadget`：
  - `status` 查看 gadget/UDC/函数状态
  - `hid keyboard|mouse|off` 挂载/卸载 HID，节点为 `/dev/hidg0`
  - `storage on <file|blockdev> [ro|rw]`、`storage off` 挂载/卸载大容量存储
  - 每次修改会解绑/重绑 UDC，`usb0` 可能短暂重新枚举；不要依赖一条 USB 网络 SSH 会话执行。
- 仍需硬件验证：内置 MT6631 gen4m Wi-Fi 驱动仅支持 STA/ADHOC/AP/P2P，**不支持 monitor/injection**；
  Type-C connector 当前为 sink-only `data-role=device`，OTG host/VBUS 与外置 USB Wi-Fi 尚未验证，
  外置 Wi-Fi 驱动/固件未默认启用；如需这些功能需要后续硬件/设备树验证。
- `nethunter` full 压缩包 1.6 GiB，解压/镜像体积大；若 `.simg`/`.img.gz` 超过 Release 2 GiB
  上限，会像 desktop rootfs 一样只保留在 Actions artifacts。

### 定制层 `rootfs-overlay.tar.gz`

所有发行版共用，`build.sh` 在 distro 脚本之后套上去：

> 相机静态配置不在 overlay 里，而是以可审阅的纯文本放在 `config/camera/`（`/etc/libcamera/configuration.yaml`、
> udev 规则、Snapshot D-Bus service 覆盖），由 `build.sh` 在所有镜像中复制。

| 文件 | 作用 |
|:---|:---|
| `/usr/local/bin/evergo-mode` | USB 网络模式切换 |
| `/usr/local/bin/evergo-wifi` | Wi-Fi 站点模式管理 |
| `/usr/local/bin/evergo-info` | 系统概览 |
| `/usr/local/bin/evergo-first-login` | 首次登录向导 |
| `/etc/evergo/wifi.conf.example` | 开机自动连 Wi-Fi 的配置模板 |
| `/etc/profile.d/00-evergo-welcome.sh` | 欢迎界面 + 触发向导 |
| `/etc/systemd/network/10-usb0.network` | usb0 配置 |
| `/etc/systemd/system/evergo-watchdog.service` | 喂狗（保持 fd 打开） |
| `/etc/systemd/system/evergo-wifi.service` | 自动连 Wi-Fi |
| `/etc/systemd/system/evergo-wmt.service` | 运行 `/usr/sbin/wmt-init` 拉起 CONN/Wi-Fi |
| `/etc/ssh/sshd_config.d/10-bringup.conf` | 仅密码登录（SSH keepalive） |

`build.sh` 还会为 Kali 镜像安装 `/usr/local/sbin/evergo-nethunter-gadget`（NetHunter configfs
HID/大容量存储管理，见上节），并在 overlay 解压后把 `/etc/fstab` 重写为
`LABEL=evergo / ext4 defaults,noatime 0 1`，因为 mke2fs 以 `-L evergo` 创建 rootfs；这同时适用于
双系统 `ubuntu` 分区与旧 loop0 回退路径。

### 加新发行版

1. 找一个**官方预构建 rootfs tarball**（不是 installer，不是 bootstrap）
2. 写 `scripts/distro-<name>.sh`：下载 + 解压到 `$1` 并调用 `distro-common.sh`
3. 在 `scripts/distro-common.sh` 的 `case` 里加分支（换源 / 升级 / 装包 / 设密码）
4. 在 `.github/workflows/build.yml` 的 `plan` job 里加上名字
5. 在 `build.sh` 的 `case "$DISTRO"` 里处理残留文件差异（如删掉 Arch 的 pacman 配置）

**必须满足**：

- `/sbin/init` 或 `/usr/lib/systemd/systemd` 存在
- `/usr/sbin/sshd`、`/usr/sbin/e2fsck`、`/usr/sbin/resize2fs` 存在
- root 密码/主机名已设；国内源已配置；首启会卡住的服务已 mask（但 snapd 不可 mask）

---

## 环境变量

| 变量 | 默认 | 说明 |
|:---|:---|:---|
| `DISTRO` | `arch` | `arch` / `debian` / `ubuntu` / `fedora` / `kali` |
| `EDITION` | `minimal` | `minimal` / `xfce` / `desktop` / `phosh` / `nano` / `nethunter`（图形界面目前 Ubuntu 专用；`nano`/`nethunter` 仅 Kali） |
| `PANEL` | `auto` | `auto` 保留 DTS 默认；也可指定 `k16a_36_02_0a_vdo,lcm` 或 `k16a_42_02_0b_vdo,lcm` 强制回退 compatible |
| `ROOTFS_MB` | 按 edition | minimal 6144 / xfce、nano 8192 / phosh 10240 / desktop 12288 / nethunter 16384 |
| `NETHUNTER_VERSION` | `2026.4` | Kali 官方 NetHunter rootfs 版本（`KALI_VERSION` 可作为别名） |
| `KALI_ROOTFS_TARBALL` | *(空)* | 复用本地 `kali-nethunter-rootfs-*.tar.xz` |
| `KALI_ROOTFS_MIRROR` | *(空)* | 覆盖 Kali NetHunter rootfs 下载目录基地址 |
| `KERNEL_ONLY` | `0` | `1` = 只构建 `Image` + `evergo.dtb`，跳过发行版 rootfs |
| `ROOTFS_ONLY` | `0` | `1` = 只构建 rootfs，跳过内核/initramfs |
| `UEFI_ONLY` | `0` | `1` = 只构建 `boot-uefi.img` + `SILICIUM_UEFI.fd`（无需 root） |
| `UEFI` | `0` | `1` = 完整构建时附带 UEFI 固件与 boot 镜像 |
| `UEFI_REPO` / `UEFI_COMMIT` | Evergo-Mainline/evergo-uefi-port / 当前验证 pin | UEFI 源码地址与固定提交（见 `build.sh`） |
| `UEFI_SRC` | *(空)* | 复用已有 `evergo-uefi-port` 源码树 |
| `UEFI_WORKDIR` | `out/work/uefi-tree` | 已准备好的 UEFI 依赖树（fetch-deps.sh 的目标） |
| `UEFI_SKIP_FETCH` | `0` | `1` = 跳过 `scripts/fetch-deps.sh`，复用 `UEFI_WORKDIR` |
| `UEFI_NDK` | `ANDROID_NDK_ROOT` / `ANDROID_NDK_HOME` | Android NDK r26+（验证 r30）根目录 |
| `UEFI_BUILD_LABEL` / `UEFI_BUILD_DATE` | `uefi-<UEFI commit short>` / UTC 日期 | 写入 `boot-uefi.img` padding 的 build stamp |
| `INITRAMFS_ROOTFS` | *(空)* | `KERNEL_ONLY=1` 时含 `e2fsck`/`resize2fs` 的 rootfs 目录（如 Alpine minirootfs） |
| `KERNEL_REPO` / `KERNEL_COMMIT` | Evergo-Mainline/linux_evergo / 当前验证 pin | 内核源码地址与固定提交（见 `build.sh`） |
| `KERNEL_SRC` | *(空)* | 复用已有内核源码树（必须含当前 pin 的 DTS/配置特性） |
| `KERNEL_ALLOW_BRANCH_FALLBACK` | `0` | 设为 `1` 才允许 pin 拉取失败时回退分支（不可复现，仅调试） |
| `CAMERA_USERLAND` | `auto` | `auto` = Ubuntu desktop 自动构建相机用户态；`on`/`off` 强制开关 |
| `LIBCAMERA_SRC` / `PIPEWIRE_SRC` / `SNAPSHOT_SCALE_SRC` | *(空)* | 复用本地相机用户态源码树（否则按固定 SHA 拉取） |
| `ARCH_TARBALL` | *(空)* | 复用 Arch ARM tarball |
| `DEBIAN_ROOTFS_TARBALL` | *(空)* | 复用 Debian rootfs tarball |
| `MIRROR_HOST` | `mirrors.ocf.berkeley.edu` | Alpine busybox 与部分发行版脚本使用的镜像站 |

---

## 构建流程详解

### 1. 内核与 DTB

```
① 取内核源码
   KERNEL_COMMIT=e0ba36305cc980f15a7c31db4642a36c65102974  ← 锁定 camera-clean 三摄版本
   git fetch --depth 1 origin $KERNEL_COMMIT && git checkout FETCH_HEAD

② 应用配置
   cp config/evergo.config $KOUT/.config
   sed CONFIG_INITRAMFS_SOURCE=$WORK/initramfs
   make olddefconfig
   → 断言 squashfs 解压器、WiFi（MTK_GEN4M_WIFI）、BT（BT_MTK_BTIF/BT_MTKUART）、
     相机 10 个符号均为 =y；禁止 MTK_MT6833_CONN / VIDEO_MTK_SENINF /
     MTK_CAMERA_ISP_RAW_SUPPORT 为 y/m，否则直接失败

③ DTS 最小适配
   • PANEL≠auto 时仅替换面板 compatible 回退值（UEFI 会通过 /chosen/evergo,lcm 覆盖）
   • EDITION=desktop 时幂等添加 gnome.initial-setup=1
   • 不重写 bootargs/内存/USB/GPU/相机节点：这些已是 pinned DTS 的验证配置

④ 编译 DTB + 内嵌触摸固件
   make dtbs
   检查 DTB 含 s5kjn1 / imx355 / ov16a1q 节点
   仅把 novatek_ts_ct_fw.bin / novatek_ts_fw.bin 复制到 out/work/fw 并写入
   CONFIG_EXTRA_FIRMWARE；不再内嵌 WiFi/BT 固件或 DTB
```

> ⚠️ **为什么锁 commit？**
> 固定 SHA 保证可复现；pin 拉取失败默认直接报错退出，而不是静默换分支。
> 旧的 `config/patches` 补丁已随 pin 更新退役（WMT HIF-SDIO 与 Novatek 按面板选固件逻辑已在树内）。

> 📦 **固件为什么只内嵌触摸？**
> 触摸在 rootfs 挂载前的启动早期就需要，因此两块 Novatek 触摸固件放进 `CONFIG_EXTRA_FIRMWARE`
> （`CONFIG_EXTRA_FIRMWARE_DIR=out/work/fw`）。Wi-Fi/BT 固件仍安装进 rootfs `/lib/firmware`，
> 由开机后的 `evergo-wmt.service` / `wmt-init` 和用户态驱动加载。

### 2. 根文件系统

见 [多发行版机制](#多发行版机制)。各发行版脚本在 chroot 内完成全量升级：

| 发行版 | 升级命令 | 位置 |
|:---|:---|:---|
| Arch | `pacman -Syu` | `scripts/distro-arch.sh` |
| Debian / Ubuntu | `apt-get update` → `upgrade` → `full-upgrade` → `autoremove` | `scripts/distro-common.sh` |
| Fedora | `dnf -y --refresh upgrade` | `scripts/distro-common.sh` |
| Kali NetHunter | `apt-get update` + `install`（不执行 rolling `dist-upgrade`） | `scripts/distro-kali.sh` / `scripts/distro-common.sh` |

`build.sh` 套 overlay 后：

1. 重写 `/etc/fstab`（`LABEL=evergo`，noatime）；
2. Debian/Ubuntu 校验 snapd 未 mask、socket 已启用（Kali 不预装 snapd）；
3. 复制 `config/camera/` 静态配置；
4. 按 `CAMERA_USERLAND` 调用 `scripts/camera-userland.sh`；
5. 把 `config/firmware/*` 全部安装到 `/lib/firmware/`，编译静态 `tools/wmt-init.c` 到
   `/usr/sbin/wmt-init`；
6. 处理发行版差异（删除 Arch pacman 残留、sudo/wheel 组、启用服务、hostname 等）；
7. mask 首启阻塞服务（**不含 snapd**）；
8. 处理 `xfce`/`phosh`/`desktop` 的显示管理器与账号/自动登录（desktop 不建用户，交给
   gnome-initial-setup）；Kali `nethunter` 的 LightDM/XFCE 自动登录在 `distro-common.sh` 中配置；
9. 生成 `out/rootfs.img` / `.img.gz` / `.simg`。

### 3. 镜像

```bash
mke2fs -t ext4 -F -L evergo -m 1 -q -d "$R" "$ROOTIMG"
cp out/rootfs.img; gzip -9 -c > rootfs.img.gz; img2simg > rootfs.simg
```

`-d` 直接目录生成，无需 loop 挂载。首次开机由 initramfs 的 `resize2fs` 扩展到所在分区。

### 4. ESP 镜像（`esp.img` / `esp.img.gz`）

`ESP_ONLY=1`（仅打包已有 `Image` + `evergo.dtb`，CI `esp` job 使用）或 `ESP=1`
（随完整构建）时，`build.sh` 调用 `scripts/make-esp-image.py` 生成可直接写入 GPT
`esp` 分区的文件系统镜像：

```bash
python3 scripts/make-esp-image.py \
    --image out/Image \
    --dtb out/evergo.dtb \
    --config config/esp/unixnu.toml \
    --size-mib 1024 --label ESP \
    --out out/esp.img
# build.sh 随后生成确定性的 gzip：gzip -9 -n -c out/esp.img > out/esp.img.gz
```

- 布局：1 GiB FAT32，**4096 字节逻辑扇区**、1 扇区/簇（4 KiB）、32 个保留扇区、2 份 FAT、
  合法 FSInfo 与备份引导扇区，卷标 `ESP`；数据簇数约 261,600，满足 EDK2 FatDxe 与 Linux vfat
  的 FAT32 要求。
- 内容：`/linux/Image`、`/linux/evergo.dtb` 与 `/EFI/UniXNU/unixnu.toml`。它不是整盘镜像，
  必须写入 **`/dev/disk/by-partlabel/esp`（`/dev/sdc61`）**，不能写入 `/dev/sdc`。
- `config/esp/unixnu.toml` 只提供 UniXNU 菜单的 Linux 入口，**不设置 `args`/`dtb`**：默认
  UEFI `Evergo Linux` 启动和 UniXNU 入口都会保留 UEFI 写入配置表的 `/linux/evergo.dtb` 与 DTB
  里的 `/chosen/bootargs`（包括 desktop 的 `gnome.initial-setup=1`），避免与 DTB 命令行重复或过期。
- 脚本在写入后自动回读校验：BPB/FAT32 几何、FAT 两份副本、FSInfo 空闲计数、目录树、
  文件大小与内容；`--check` 可单独校验已有镜像。全程不需要 root、`mkfs.fat` 或 `mtools`，
  相同输入生成结果确定。
- `ESP_IMAGE`/`ESP_DTB` 可指定 `ESP_ONLY=1` 的输入，`ESP_CONFIG` 可覆盖 UniXNU 配置，
  `ESP_SIZE_MIB` 可调整镜像大小（默认 1024，必须与目标分区一致）。

写入目标分区（先备份 ESP 上自定义文件；整镜像写入会覆盖分区上原有内容）：

```bash
sudo umount /mnt/esp 2>/dev/null || true
sudo dd if=out/esp.img of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
# 或传输后解压：gzip -dc esp.img.gz | sudo dd of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
```

`build.sh` 仍会保留 `out/esp/linux/` 拷贝目录（以及手动复制 `Image`/`evergo.dtb` 的更新方式）；
需要保留 ESP 上额外文件时，挂载分区后把 `out/esp/linux/*` 复制到 `/linux/` 并放置
`/EFI/UniXNU/unixnu.toml` 即可。

### 5. UEFI 固件与 `boot-uefi.img`

`UEFI_ONLY=1` 或 `UEFI=1` 时执行：

```bash
# 1) 固定提交的源码（默认 out/src/evergo-uefi-port）
# 2) 依赖树：scripts/fetch-deps.sh --workdir out/work/uefi-tree
#    （按 deps.lock 拉取 Mu-Silicium/mu_basecore/UniXNU/OpenSSL 等）
# 3) 编译 2 MiB 固件卷（热跳地址 0xB0000000, 0x200000）
( cd "$U" && bash scripts/build.sh --tree "$UEFI_TREE" --ndk "$UEFI_NDK" --out out/work/uefi/SILICIUM_UEFI.fd )
# 4) 链接 BootShim（ARM64 Image 头，LK 入口）
( cd "$U" && bash scripts/build-shim.sh --tree "$UEFI_TREE" --ndk "$UEFI_NDK" --out out/work/uefi/BootShim.bin )
# 5) 打包为 128 MiB boot_b 镜像
python3 scripts/pack-uefi-boot.py \
  --fd out/work/uefi/SILICIUM_UEFI.fd \
  --shim out/work/uefi/BootShim.bin \
  --dtb out/work/uefi-tree/Resources/DTBs/evergo.dtb \
  --template-dir config/uefi \
  --build-label "uefi-<UEFI commit short>" \
  --out out/boot-uefi.img
install -m 0644 out/work/uefi/SILICIUM_UEFI.fd out/SILICIUM_UEFI.fd
```

`config/uefi/` 保存从原厂 `boot_a` 提取的最小模板（2 KiB boot v2 header、appended vendor FDT、
169925 B dt table、1600 B `AVB0` vbmeta、64 B `AVBf` footer），不携带 128 MiB 原厂镜像。
`pack-uefi-boot.py` 会：

- 将 BootShim 的 ARM64 `image_size` 补丁为 `len(shim) + len(fd)`；
- 生成 `gzip(shim + fd) + vendor_fdt` 作为 kernel，`Resources/DTBs/evergo.dtb` 作为 ramdisk；
- 写入 stock header（保留加载地址/命令行/`tags_addr`，更新各区域尺寸与 header_size=1660）；
- 在 padding 中写入 `<<< evergo-build stamp=EVERGO366 build=... ... >>>` 明文戳；
- 保留 `AVB0` 元数据与 128 MiB 末尾的 `AVBf` footer，并回读逐字节自检。

未使用的 padding 以 0 填充（原验证主机脚本曾保留原厂镜像尾部旧 kernel 字节；这些字节在
header 声明的区域之外，LK 不会读取）。`UEFI` 仓库的 `Resources/DTBs/evergo.dtb` 是 UEFI
固件使用的 DTB（与内核构建出的 ESP 外部 `evergo.dtb` 不是同一个文件）；两者分别打包。

`UEFI_SRC` 可复用本地 `evergo-uefi-port` 源码树；`UEFI_WORKDIR` + `UEFI_SKIP_FETCH=1` 可复用
已准备的依赖树。`UEFI_NDK` 为空时，UEFI 脚本会搜索标准 Android SDK/NDK 路径。

---

## kernel 与设备树

### 当前外部 DTB 与固件布局

| 位置 | 谁用 | 内容 |
|:---|:---|:---|
| ESP `/linux/Image` | **UEFI** | `build.sh` 编译的 arm64 EFI-stub 内核 + busybox initramfs |
| ESP `/linux/evergo.dtb` | **UEFI** | 外部 DTB（`mt6833-xiaomi-evergo.dtb`）；UEFI 合并 LK mblocks/reserved-memory/面板名后再交给内核 |
| 内核 `CONFIG_EXTRA_FIRMWARE` | **内核** | 两块 Novatek 触摸固件（`novatek_ts_fw.bin`、`novatek_ts_ct_fw.bin`） |
| `tools/wmt-init.c` | **rootfs** | 静态 aarch64 `/usr/sbin/wmt-init`，由 `evergo-wmt.service` 执行 WMT loader/launcher ioctl 序列并应答 ROM patch 请求 |
| `config/firmware/` | **rootfs** | 全部 WMT/WiFi/BT 固件 + 触摸固件，安装到 `/lib/firmware/` |
| `config/camera/` | **rootfs** | libcamera 配置、udev 规则、Snapshot D-Bus service 覆盖 |

> 🔎 **DTB 是外部的**：内核已移除 `CONFIG_MT6833_EVERGO_FORCE_DT` 内嵌 DTB 逻辑
> （`setup_arch()` 不再读取 `firmware_request_builtin()` 的设备树），因此不要重新把 DTB 塞进
> `CONFIG_EXTRA_FIRMWARE`；启动日志也不再出现 `using embedded device tree`。
> UEFI 源码中的 `EvergoInstallExternalDtb` 负责把 LK 内存/保留区/面板名合并到 ESP 上的外部 DTB。

### 内核配置要点

- `CONFIG_MTK_GEN4M_WIFI=y`：gen4m WLAN + WMT 栈编译进内核，设备树节点来自 `mt6833.dtsi`
  （`consys@18002000` / `wifi@18000000` / `btif@1100c000`）；旧的 `CONFIG_MTK_MT6833_CONN`
  必须保持关闭。
- 蓝牙：`CONFIG_BT_MTK_BTIF=y` + `CONFIG_BT_MTKUART=y`，`CONFIG_BT_MTK=y`、
  `CONFIG_MAC80211=y`；initramfs 首次启动会生成并持久化本地 BD 地址到
  `/lib/firmware/mediatek/mt6833/BT_Addr`。
- 相机：`MTK_SENINF` / `MTK_CAMSV30` / `MTK_CAMRAW` / `VIDEO_S5KJN1` / `VIDEO_IMX355` /
  `VIDEO_OV16A1Q` / `VIDEO_DW9768` / `REGULATOR_WL2866D` / `DMABUF_HEAPS_SYSTEM` /
  `DMABUF_HEAPS_CMA` 均为 `=y`；`VIDEO_MTK_SENINF` 与 `MTK_CAMERA_ISP_RAW_SUPPORT` 必须关闭。
- Snap：`CONFIG_SQUASHFS_XZ/ZSTD/LZ4/LZO=y`（`build.sh` 在 olddefconfig 后断言）。
- 旧的内嵌 DTB 符号 `CONFIG_MT6833_EVERGO_FORCE_DT` 与看门狗 `CONFIG_MT6833_EVERGO_WDT`
  已不在当前内核 Kconfig 中，`config/evergo.config` 已清理。

### 面板与触摸

| 面板 | DTS 默认 compatible | 触摸固件 |
|:---|:---|:---|
| Tianma | `k16a_36_02_0a_vdo,lcm` | `novatek_ts_fw.bin` |
| CSOT | `k16a_42_02_0b_vdo,lcm` | `novatek_ts_ct_fw.bin` |

实际面板由 UEFI 从 LK 数据写入 `/chosen/evergo,lcm`；`evergo_lcm()` 优先使用该值，DTS compatible
仅作回退。两块触摸固件都内嵌在 `Image`，因此通常不需要手动指定 `PANEL`。

---

## initramfs

**约 4.7 MB**：静态 busybox（aarch64）+ 从 `INITRAMFS_ROOTFS`/rootfs 收集的 `e2fsck`、
`resize2fs` 及依赖库 + `gadget-setup.sh` + 内联 `init`。

**init 流程**：

```sh
挂载 proc/sys/devtmpfs
  ↓
configfs 建立 CDC-NCM（失败回退 RNDIS），配 169.254.42.1 + BBR/fq
  ↓
打开 /dev/watchdog，后台循环喂狗
  ↓
解析 /proc/cmdline 的 root= 与 evergo.shrink=
  ↓
选择根设备：root= → /dev/sdc60（或 sda60/sdb60/sdd60、by-partlabel/ubuntu）
             → 回退 losetup -o 0x304000000 /dev/loop0 /dev/sdc
  ↓
若有 evergo.shrink=<size>：e2fsck -fy + resize2fs <rootdev> <size>
  ↓
mount -t ext4 -o rw,noatime <rootdev> /newroot
  ↓
无 /.evergo-grown（首次开机）：umount → e2fsck -fp → resize2fs → 重新挂载 → touch 标记
  ↓
生成 BT_Addr（如不存在）/ 修复 /sbin/init 符号链接
  ↓
停止喂狗循环 + 关闭 watchdog fd（干净交接）
  ↓
switch_root /newroot /sbin/init
```

**失败时**：不进入 switch_root，日志写到 `/tmp/init.log`（可通过 root shell 调试）。
initramfs 里没有 dropbear；需要救援时使用 DUAL-BOOT 的 TWRP/旧内核方案。

---

## 分区与偏移

### 当前验证的双系统布局（4 KiB LBA，`/dev/sdc`）

```
总容量：62,480,384 扇区 = 244,064 MiB
├─ 58 userdata   LBA 3,162,112..45,436,671   (≈161.3 GiB，留给 Android /data)
├─ 60 ubuntu     LBA 45,436,672..62,213,887  (64 GiB，ext4 LABEL=evergo，Linux rootfs)
├─ 61 esp        LBA 62,213,888..62,476,031  (1 GiB，FAT32 LABEL=ESP，type EF00)
└─ 59 flashinfo  原厂不动
```

- 原厂 `misc` 是分区 1（LBA 8..135，512 KiB），低于 GPT `FirstUsableLBA=34`；
  UEFI 直接解析整盘 GPT 定位它。
- `boot_a` = 原厂/Android boot，`boot_b` = UEFI 预启动镜像（`boot-uefi.img`）；
  `misc` 当前 active B 槽。从 Android 回 Linux 用 `fastboot --set-active=b`。
- 详细 `parted`/`sgdisk` 步骤、ESP 部署与救援见 [Android + Linux 双系统](DUAL-BOOT.md)。

### 旧单系统偏移（initramfs 兼容回退）

| 常量 | 值 |
|:---|:---|
| `UD_OFF`（userdata 起始） | `0x304000000` = 12,952,010,752 B = 12,352 MiB |
| 根文件系统挂载 | 旧单系统：`losetup -o $UD_OFF /dev/loop0 /dev/sdc`，首启扩到盘尾 |
| 双系统 | 直接挂载 `/dev/sdc60`（`PARTLABEL=ubuntu`），首启扩到 64 GiB 分区末尾 |

initramfs 优先选择 `/dev/sdc60` 等独立分区，找不到时才回退旧的 loop0 偏移路径。

---

## 发版

单个 `release` job（在 `plan`/`kernel`/`rootfs`/`uefi`/`esp` 之后运行）：

1. 下载全部 `evergo-*` artifacts（`boot-uefi.img`、`SILICIUM_UEFI.fd`、`esp.img`/`esp.img.gz`、
   `Image`、`evergo.dtb`、各 `rootfs-*.simg/.img.gz`）；
2. 过滤单文件 >2 GiB 的资产并打印 warning（这些文件留在 workflow artifacts）；
3. 在 `release/` 中生成 `SHA256SUMS`；
4. 发布到 tag `build-<YYYYMMDD>`（UTC 日期），说明文件为 `.github/release-notes.md`。

### 发布前检查

- [ ] `bash -n build.sh scripts/*.sh`、YAML 语法检查通过
- [ ] 干净内核 worktree 上 `make olddefconfig` 通过，WiFi/BT/相机/squashfs 断言全部满足
- [ ] `uefi` job 产出 `boot-uefi.img`（128 MiB，`ANDROID!`/`AVBf`/stamp）与 `SILICIUM_UEFI.fd`（2 MiB）
- [ ] `kernel` job 产出 `Image` + `evergo.dtb`，DTB 含 `s5kjn1/imx355/ov16a1q`
- [ ] `esp` job 产出 1 GiB `esp.img`（FAT32/4096 字节扇区/LABEL=ESP），`scripts/make-esp-image.py --check`
  确认 `/linux/Image`、`/linux/evergo.dtb`、`/EFI/UniXNU/unixnu.toml` 内容一致
- [ ] 至少一个 rootfs job 通过，`dumpe2fs -h out/rootfs.img` 显示 `volume name: evergo`
- [ ] 真机部署：ESP `/linux/Image`+`evergo.dtb` 与 `boot_b` 正常启动，SSH `root@169.254.42.1` 可登
- [ ] `df -h /` 显示已扩展到 `ubuntu` 分区（或旧单系统盘尾）
- [ ] `dmesg | grep -i watchdog` 没有 `did not stop`
- [ ] `cat /etc/hostname` 是 `evergo`

---

## 相机用户态集成（CAMERA_USERLAND）

相机内核配置/DTB 断言和静态配置由 `build.sh` 负责：内核 pin 到三摄验证提交，`olddefconfig`
后检查 10 个相机符号 `=y` 并禁止厂商 ISP6S 与实验性 `VIDEO_MTK_SENINF`。

完整用户态由 `scripts/camera-userland.sh` 在 rootfs chroot 内用 qemu-user 构建安装：

- **`CAMERA_USERLAND=auto`（默认）**：`DISTRO=ubuntu` + `EDITION=desktop` 时自动 `on`，其余只复制
  内核配置、udev 规则和静态配置；`on`/`off` 可手动覆盖。
- **固定源码**：默认按固定 SHA 拉取 `Evergo-Mainline/libcamera`（0.8 `evergo-cam`）、
  `Evergo-Mainline/pipewire`（`evergo-rotation`）和 `Evergo-Mainline/snapshot-video-scale` 到
  `out/src/camera/`；可用 `LIBCAMERA_SRC` / `PIPEWIRE_SRC` / `SNAPSHOT_SCALE_SRC` 指向本地工作树。
- **安装结果**：libcamera 0.8 + `ipa_softisp.so` + `s5kjn1.yaml` tuning、`libspa-libcamera.so`、
  `libsnapshot-video-scale.so`、`/etc/libcamera/configuration.yaml`、udev 规则和 Snapshot D-Bus 覆盖。
- **ABI 兼容**：Ubuntu 自带的 `libcamera*.so.0.7.0` 会被替换，并建立 `0.7 -> 0.8` 兼容链接。
- **构建环境**：脚本在目标 rootfs 内用 apt 安装 meson/ninja/g++/开发头文件及 PipeWire/GStreamer/Snapshot
  运行包（需网络），宿主只需 `qemu-user-static` 和 chroot 权限；结束时清理临时 qemu/stage/policy-rc.d。
- **配置要点**：`configuration.yaml` 对 `mtk-seninf` 强制 `software_isp: true`，设置 `mode: gpu`、
  `threads: 6`（EGL 不可用时自动回退 CPU）；tuning 路径为
  `/usr/share/libcamera/ipa/softisp/s5kjn1.yaml`。

---

## 桌面版与中文

- `edition=minimal`：SSH + NetworkManager + `nmtui` + Wi-Fi/触摸，默认 6144 MiB rootfs。
- `edition=xfce`：XFCE + LightDM 自动登录（默认 8192 MiB）；overlay 带
  `/etc/X11/xorg.conf.d/10-evergo.conf`（`kmsdev=/dev/dri/card0`、`AccelMethod none`），
  否则 Xorg 在 platform DRM 找不到 busID 起不来。
- `edition=phosh`：Phosh + GDM 自动登录（默认 10240 MiB），AccountsService 会话设为 phosh。
- `edition=desktop`：完整 `ubuntu-desktop`（保留 recommends）+ 中文语言包、Noto CJK 字体、
  `ibus-libpinyin`；不预建用户、不自动登录，`build.sh` 幂等添加 `gnome.initial-setup=1`，
  首次开机由 GDM 拉起 GNOME Initial Setup；默认 12288 MiB，自动构建相机用户态。
- Kali `edition=minimal`/`nano`：无图形界面，SSH root 登录；`edition=nethunter`：官方 full
  rootfs + LightDM/XFCE 自动登录 `kali` 用户（`kali` 密码在镜像中设为 `evergo`）；图形/桌面
  逻辑不走 Ubuntu 专用分支。
- **所有发行版**都带中文字体和 `zh_CN.UTF-8` locale。
- **Snap**：内核 squashfs XZ/ZSTD/LZ4/LZO 全开，Ubuntu/Debian 预装 snapd 并确保不 mask。
  桌面版只用 apt pin 排除 snap 版 `firefox`/`thunderbird`（snapd 仍在镜像中可用）。

---

## 启动脚本与面板

- rootfs overlay 是发行版中立的：登录横幅从 `/etc/os-release` 读取发行版名；pacman 相关文件只在
  arch 镜像保留，其它发行版构建时删除。
- 面板选择：当前内核的 Novatek 触摸驱动通过 `of_find_compatible_node()` / `evergo_lcm` 选择
  `novatek_ts_fw.bin` 或 `novatek_ts_ct_fw.bin`；UEFI 会把 LK 面板名合并到外部 DTB 的
  `/chosen/evergo,lcm`，无需在构建时打补丁。
- 触摸固件与早期启动：只内嵌触摸固件；WiFi/BT 由 rootfs 提供（见 [kernel 与设备树](#kernel-与设备树)）。

---

<div align="center">

[← 返回 README](../README.md)

</div>
