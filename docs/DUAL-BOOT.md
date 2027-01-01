# 🔀 Android + Linux 双系统（evergo）

> 设备：Redmi Note 11T 5G / Redmi Note 11 5G（`evergo`，MT6833P，UFS 2.2，4K 逻辑扇区）
> 目标：保留原厂 Android（A 槽），把 Linux 安装到独立的 GPT 分区 `ubuntu`，两者不共享 `/data`，
> 通过 UEFI 菜单和 A/B 槽来回切换。
> 状态：2027-01 已在 256 GB 实机上验证通过（清理后的分区布局见 §2）。

本文以 **当前验证机的真实分区表和 UEFI 启动链** 为准，重点说明如何用 `parted` 重新切分
`userdata` 空间、部署独立 Linux 分区与 ESP，以及 Android/Linux 之间的切换和恢复。
旧 LK 单系统（Linux 直接占用整个 `userdata`）的构建/刷写流程已退役，本文 §8 说明如何从旧单系统
迁移；构建与环境变量说明见 [BUILDING.md](BUILDING.md)，部署后的日常使用见 [TUTORIAL.md](TUTORIAL.md)。

## 目录

- [1. 原理：A/B 槽 + UEFI 菜单](#1-原理ab-槽--uefi-菜单)
- [2. 当前实机分区表](#2-当前实机分区表)
- [3. 风险与准备](#3-风险与准备)
- [4. 用 parted 分区](#4-用-parted-分区)
- [5. 创建文件系统并部署 Linux](#5-创建文件系统并部署-linux)
- [6. UEFI 启动镜像与 boot 槽](#6-uefi-启动镜像与-boot-槽)
- [7. Android 与 Linux 之间切换](#7-android-与-linux-之间切换)
- [8. 从旧单系统迁移](#8-从旧单系统迁移)
- [9. 回滚与救援](#9-回滚与救援)
- [10. 常见问题](#10-常见问题)

---

## 1. 原理：A/B 槽 + UEFI 菜单

`evergo` 原厂是 A/B 双槽布局。双系统利用这两个槽分别放 Android 与 UEFI：

| 槽位 | 内容 | 作用 |
|:---|:---|:---|
| `boot_a` | 原厂 MIUI `boot.img`（必须恢复成原厂，不能用 TWRP 长期占用） | Android 槽 |
| `boot_b` | evergo UEFI 预启动镜像（`boot-uefi.img`） | UEFI 菜单、`Evergo Linux` |
| `misc` | Android `bootloader_control`，当前激活 **B 槽**（BCB 清零） | LK 决定下一次从 A 还是 B 启动 |

启动路径：

```text
默认（misc = B）:
LK → boot_b (UEFI 预启动) → UEFI BDS 菜单
  ├─ Evergo Linux     → ESP(sdc61) \linux\Image + \linux\evergo.dtb
  │                     → EFI stub → 内核 → initramfs → /dev/sdc60 (Ubuntu)
  ├─ Android (Slot A) → 写 misc active=A、清 BCB → 冷复位
  │                     → LK 从 boot_a 启动原厂 MIUI
  └─ UniXNU           → 可选，保留的原 XNU 菜单入口
```

- **Linux 不再放在 `userdata` 里**：根文件系统在独立的 `ubuntu` 分区（`/dev/sdc60`）。
- **Android 仍占 `super` / `boot_a` / `userdata` 等原厂分区**：`userdata` 只是被缩小，留给 Android
  的 `/data` 使用。
- **ESP 是真正的 GPT 分区**：`esp`（`/dev/sdc61`，FAT32，1 GiB，type `EF00`），UEFI 从这里读取
  `/linux/Image` 和 `/linux/evergo.dtb`。
- **UEFI 菜单每次开机都会显示**，不需要按住音量键；`Evergo Linux` 是默认第一项，`Android (Slot A)`
  排第二。菜单按键：**音量上/下移动，短按电源键确认，长按电源键退出菜单**。
- `misc` 的槽位元数据结构位于 `misc + 0x800`（32 字节 `bootloader_control`，CRC32 校验）。
  UEFI 的 `EvergoAndroidBoot` 会校验 CRC、把 A 槽优先级设为 15、清掉旧 BCB，然后复位交给 LK；
  该分区低于 GPT 的 `FirstUsableLBA=34`（`misc` 在 LBA 8..135），UEFI 直接解析整盘 GPT 定位它。

> ⚠️ 不要把旧版 `evergo-distro-builder` 的传统 LK `boot.img` 刷进 `boot_b`：当前仓库已退役该
> 构建路径，它也不是 UEFI 预启动镜像。双系统需要的是本仓库/Release 的 `boot-uefi.img`
> （由固定提交的 `Evergo-Mainline/evergo-uefi-port` 编译，包含 `EvergoAndroidBoot` 与 v74–v76
> 的 UFS/菜单优化；构建见 [BUILDING](BUILDING.md)）。

---

## 2. 当前实机分区表

实机（256 GB 机型，`/dev/sdc`）总容量 `62,480,384` 个 4K 扇区 = `244,064 MiB`。
**`parted unit s` 里的 “s” 是 4096 字节逻辑扇区，不是 512 字节扇区**；下文所有 LBA 都是 4K LBA。

| 分区号 | 名称 | 类型 | 起始 LBA | 结束 LBA | 大小 | 文件系统/用途 |
|---:|:---|:---:|---:|---:|---:|:---|
| 58 | `userdata` | `0700` | `3,162,112` | `45,436,671` | 42,274,560 扇区 ≈ 161.3 GiB | 留给 Android `/data`（首次使用需重建/格式化） |
| 60 | `ubuntu` | `8300` | `45,436,672` | `62,213,887` | 16,777,216 扇区 = 64 GiB | ext4，LABEL=`evergo`，Linux 根分区 |
| 61 | `esp` | `EF00` | `62,213,888` | `62,476,031` | 262,144 扇区 = 1 GiB | FAT32，LABEL=`ESP`，UEFI ESP |
| 59 | `flashinfo` | `0700` | `62,476,280` | `62,480,375` | 4,096 扇区 = 16 MiB | 原厂分区，**保持不动** |

补充说明：

- `esp` 和 `flashinfo` 之间有 248 个扇区（992 KiB）的原厂对齐空隙，不要动它。
- 原厂 `userdata` 原本从 `3,162,112` 一直延伸到 `62,476,031`（约 226.3 GiB）。双系统把这段空间
  前部缩成新的 `userdata`，尾部依次切出 `ubuntu`（64 GiB）和 `esp`（1 GiB）；`flashinfo`
  （分区 59）位于更后面，保持原样。
- `parted` 按 **起始 LBA** 排序显示，所以会看到 `58 → 60 → 61 → 59` 的编号顺序；这是正常的，
  不要按“最后一个编号就是最后一个分区”来判断。
- 不同容量机型（如 128 GB）的 `userdata` 结束 LBA 不同，**不要照抄上表数字**；先用
  `parted -s /dev/sdc unit s print free` 查出实际的 `userdata` 起止 LBA，再按 §4 的公式计算。

---

## 3. 风险与准备

### 会丢失什么

- **Android 的 `/data` 会丢失**：缩小 `userdata` 分区后，原来的加密/f2fs 文件系统不再匹配新分区，
  Android 必须重建（格式化）`userdata`。提前备份照片、聊天记录等；想保留加密数据只能先完整
  备份到外部存储，不能简单“无损缩容” FBE。
- **Windows/其他分区的文件系统不能直接保留**：Linux `ubuntu` 分区会被重新格式化/写入 rootfs。
- **不要用 `fastboot flash userdata`**：双系统里它写的是 Android 的 `userdata`，不是 Linux 根分区。
- **不要用 MiFlash/完整线刷包修修补补**：完整刷机会重写 GPT，直接抹掉 `ubuntu`/`esp` 分区；
  只有准备恢复原厂单系统时才用它。
- 改 GPT 前请确认 **Bootloader 已解锁**，并准备对应的原厂 fastboot 固件包作为最终回滚手段。

### 必须备份

在**不会修改分区表**的恢复环境（TWRP、Linux 救援环境或当前可用的 Ubuntu）里执行：

```sh
# 1) GPT 备份（恢复分区表时用；路径按实际设备名替换）
sgdisk --backup=/tmp/evergo-gpt-backup.bin /dev/sdc
parted -s /dev/sdc unit s print > /tmp/evergo-parted.txt

# 2) 原厂 boot_a（Android 启动镜像）和当前 misc 槽位
#    TWRP/Android 用 adb 写到 /tmp（不要假设 /sdcard 已挂载）；
#    Linux 下对应 /dev/disk/by-partlabel/boot_a 和 /dev/sdc1。
#    （如果 boot_a 现在是 TWRP，尽快从原厂固件取回匹配的 boot.img 稍后刷回）
adb shell 'dd if=/dev/block/by-name/boot_a of=/tmp/boot_a-backup.img bs=4M'
adb pull /tmp/boot_a-backup.img

adb shell 'dd if=/dev/block/by-name/misc of=/tmp/misc-initial.img bs=4096'
adb pull /tmp/misc-initial.img

# Linux 下等价命令：
# dd if=/dev/disk/by-partlabel/boot_a of=/root/boot_a-backup.img bs=4M
# dd if=/dev/sdc1 of=/root/misc-initial.img bs=4096
```

Linux 下 `misc` 是 `/dev/sdc1`（512 KiB）；`/dev/disk/by-partlabel/misc` **不存在**，因为该分区
低于 GPT 的 `FirstUsableLBA=34`，这是原厂布局的正常现象，不要试图“修复”。TWRP 里如果
`/dev/block/by-name/misc` 也不存在，直接用 `/dev/block/sdc1`（先用 `ls -l /dev/block/sdc*` 确认）。

### 在哪里执行分区操作

`parted` 不能安全地修改正在作为根分区使用的磁盘。请使用以下任一环境：

- TWRP/恢复环境（临时刷到 `boot_a`，操作完必须刷回原厂 Android `boot_a`）；或
- 独立的 Linux 救援/initramfs 环境（`/dev/sdc` 没有挂载根文件系统）。

不要在已启动的 Ubuntu（根分区就是 `/dev/sdc60`）里直接运行 `parted /dev/sdc`，也不要让
`/dev/sdc58`、`/dev/sdc60`、`/dev/sdc61` 处于挂载状态。

恢复环境中可能只有 `sgdisk` 没有 `parted`；TWRP 里的 `sgdisk` 可能不支持短选项，请统一使用
`--print`、`--new=...`、`--change-name=...`、`--typecode=...` 这类长选项（见 §4.4）。

---

## 4. 用 parted 分区

以下命令以当前 256 GB 实机为例（`/dev/sdc`，4K LBA）。**先执行只读检查，核对实际设备号和
LBA 后再执行修改命令。** 在支持 apt 的 Linux 救援环境中，所需工具为：
`parted dosfstools e2fsprogs gdisk`（TWRP 里通常已有 `sgdisk`，见 §4.4）。

### 4.1 查看现状与计算边界

```sh
# 只读检查：确认 /dev/sdc 大小约 244064 MiB，GPT 中有 super/userdata/flashinfo
parted -s /dev/sdc unit s print free
sgdisk --print /dev/sdc
```

当前实机的关键边界：

```text
userdata 原范围: 3162112 .. 62476031
目标布局:
  userdata 58: 3162112 .. 45436671   (保留前部约 161.3 GiB 给 Android)
  ubuntu   60: 45436672 .. 62213887  (64 GiB = 16777216 个 4K 扇区)
  esp      61: 62213888 .. 62476031  (1 GiB  = 262144 个 4K 扇区)
  flashinfo 59: 62476280 .. 62480375  (原厂，不动)
```

其他容量机型可以按下面的算术关系计算（先填入实际的 `ORIG_END`，并确认起止 LBA 都是
256 扇区 = 1 MiB 的整数倍）：

```sh
ORIG_END=62476031                    # 原厂 userdata 最后一个 LBA
UBUNTU_SECTORS=$((64 * 1024 * 1024 * 1024 / 4096)) # 16777216
ESP_SECTORS=$((1024 * 1024 * 1024 / 4096))         # 262144

ESP_END=$ORIG_END
ESP_START=$((ESP_END - ESP_SECTORS + 1))
UBUNTU_END=$((ESP_START - 1))
UBUNTU_START=$((UBUNTU_END - UBUNTU_SECTORS + 1))
NEW_USERDATA_END=$((UBUNTU_START - 1))
printf 'userdata 58: 3162112..%s\nubuntu 60: %s..%s\nesp 61: %s..%s\n' \
  "$NEW_USERDATA_END" "$UBUNTU_START" "$UBUNTU_END" "$ESP_START" "$ESP_END"
```

### 4.2 先处理文件系统，再缩分区

`parted resizepart` **只改 GPT 分区边界，不会缩小文件系统**：

- Android `userdata` 是加密/FBE 文件系统，不能安全缩容；反正它会被重建，直接让 Android 重新
  格式化/初始化即可（见 §5.1）。
- 如果这个分区里是**单系统 Linux 的 ext4 且想保留数据**，必须先在未挂载状态下
  `e2fsck -fy` + `resize2fs <新大小>` 把文件系统缩到新分区以内，再执行 `parted`；否则会破坏
  文件系统。更省事的做法是备份数据后重新部署 rootfs（§8）。
- 不要在 `userdata` 仍挂载的情况下操作；先卸载所有相关挂载点。

### 4.3 执行 parted 切分

在恢复/救援环境中（设备名以实际为准，可能是 `/dev/block/sdc` 而不是 `/dev/sdc`）。
**推荐交互式 parted**：parted 3.6 即使在 `-s` 脚本模式下，缩小分区仍会弹出
`警告: 缩小分区可导致数据丢失，你确定要继续吗？` 并要求在终端回答 `Yes`，直接写 `parted -s ... resizepart`
会失败（作者已实测）。

```text
# 进入交互式 parted（先确认这是正确的盘）
parted /dev/sdc unit s

(parted) print free

# 1) 缩小第 58 号 userdata 分区（原地修改，保留分区号和名称）
(parted) resizepart 58 45436671s
警告: 缩小分区可导致数据丢失，你确定要继续吗？
是/Yes/否/No? Yes

# 2) 在缩出的空间里创建 ubuntu 与 esp（parted 会自动分配 60、61）
(parted) mkpart ubuntu ext4 45436672s 62213887s
(parted) mkpart esp fat32 62213888s 62476031s

# 3) 给 esp 打上 UEFI 可识别的 ESP 标志（显示为 启动, esp / type EF00）
(parted) set 61 esp on

# 4) 核对：ubuntu 64 GiB、esp 1 GiB、flashinfo 59 完全没变，且无重叠
(parted) print free
(parted) quit

# 退出后再做只读校验
sgdisk --verify /dev/sdc
```

如果确实需要**纯脚本**执行缩分区，可以用 parted 的 `---pretend-input-tty`（注意是 3 个短横线）
配合输入 `Yes`，或在 TWRP 里直接用 §4.4 的 `sgdisk` 写法：

```sh
printf 'Yes\n' | parted ---pretend-input-tty /dev/sdc unit s resizepart 58 45436671s
# 之后的 mkpart / set 可以用普通 -s：
parted -s /dev/sdc unit s mkpart ubuntu ext4 45436672s 62213887s
parted -s /dev/sdc unit s mkpart esp fat32 62213888s 62476031s
parted -s /dev/sdc set 61 esp on
```

说明：

- `resizepart` 的结束 LBA 是**包含**的；`45436671s` 的下一扇区就是 `45436672s`，恰好接上
  `ubuntu` 的起始。
- `parted` 提示 `The resulting partition is not properly aligned` 说明边界没有按 256 扇区
  （1 MiB）对齐；重新核对 LBA，不要忽略。
- 如果 `set 61 esp on` 在你的 `parted` 版本里不被识别，可以使用 `set 61 boot on`，或者用
  `sgdisk --typecode=61:EF00 /dev/sdc`；最终用 `sgdisk --print /dev/sdc` 确认类型是 `EF00`。
- 如果提示 `Partition(s) ... are being used` 或 `unable to inform the kernel`，立刻停止：这说明
  你正在挂载该盘的环境里操作，换到恢复/救援环境重做，不要强行 `--force`。
- 修改完成后让内核重新读分区表（救援环境里可用 `partprobe /dev/sdc` 或直接重启）：

```sh
partprobe /dev/sdc || true
sync
```

重启后确认分区节点和标签：

```sh
lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL /dev/sdc
ls -l /dev/disk/by-partlabel/ubuntu /dev/disk/by-partlabel/esp
```

> 如果恢复环境里只有 TWRP 的 `sgdisk`，见下面的等价写法；**优先用 `parted resizepart`**，
> 它不会改变原分区的唯一 GUID。

### 4.4 没有 parted 时：TWRP 的 sgdisk 等价命令

先记录原分区 58 的 GUID（`sgdisk --info=58 /dev/block/sdc` 里的 `Partition unique GUID`），
再执行（TWRP 的 `sgdisk` 请用长选项）：

```sh
sgdisk --print /dev/block/sdc
sgdisk --backup=/tmp/evergo-gpt-backup.bin /dev/block/sdc

# 删除并重建 58：保留编号、名称、类型和原 GUID
# （下面是本机当前值；你的 userdata GUID 请用 sgdisk --info=58 查到的值替换）
sgdisk --delete=58 --new=58:3162112:45436671 \
  --change-name=58:userdata --typecode=58:0700 \
  --partition-guid=58:24d37dd4-caf8-1a6e-be45-89e4b0705843 \
  /dev/block/sdc

# 新建 ubuntu(60) 与 esp(61)
sgdisk --new=60:45436672:62213887 \
  --change-name=60:ubuntu --typecode=60:8300 /dev/block/sdc
sgdisk --new=61:62213888:62476031 \
  --change-name=61:esp --typecode=61:EF00 /dev/block/sdc

sgdisk --print /dev/block/sdc
```

> 当前实机的 `userdata` PARTUUID 是 `24d37dd4-caf8-1a6e-be45-89e4b0705843`，你的机器可能不同；
> 以 `sgdisk --info=58` / `lsblk` 的实际值为准。TWRP 若连 `sgdisk` 都没有，请换一个带
> `parted`/`sgdisk` 的 Linux 恢复环境，不要在主系统里硬改 GPT。

---

## 5. 创建文件系统并部署 Linux

以下步骤可以在能访问新分区的恢复环境（TWRP）或临时 Linux 环境完成。设备节点用
`/dev/disk/by-partlabel/...`（Linux）或 `/dev/block/by-name/...` / `/dev/block/sdcNN`（TWRP）；
如果 by-name 还没生成，直接用 `sdc60`/`sdc61`，先用 `ls -l` 确认。

### 5.1 格式化/重建 Android 的 userdata

新的 `userdata` 比原来的文件系统小，旧 Android 文件系统不能直接挂载。建议让 Android
首次启动时重新格式化，或在恢复环境执行 Factory Reset/格式化 data：

- TWRP：Wipe → Format Data（会重建文件系统并清除加密元数据）；
- 或 fastboot：`fastboot -w`（确认当前处于 fastboot，且已备份 Android 数据；是否支持取决于
  LK/fastboot 实现）；
- 如果 MIUI 首次从 A 槽启动时卡在“需要恢复出厂设置/输入旧密码”，进入 Recovery 格式化 data
  后重试。

> 不要在 Linux 下尝试挂载/修复旧的 `userdata`；它的旧超级块已经超出新分区范围。

### 5.2 写入 Ubuntu rootfs 到 `ubuntu` 分区

`evergo-distro-builder` 的 `out/rootfs.simg`（或 `out/rootfs.img.gz` 解压后）是 ext4 原始镜像
（`LABEL=evergo`），写入 64 GiB 的 `ubuntu` 分区后首次启动会自动扩容到分区大小：

```sh
# 宿主机：准备 raw rootfs（二选一）
# A. Release 里下载的是 rootfs-<distro>[-<edition>].img.gz：
gunzip -c rootfs-ubuntu-desktop.img.gz > rootfs.img
# B. 或者在仓库/CI 产物里拿 sparse 镜像，在宿主机转 raw：
#    simg2img rootfs-ubuntu-desktop.simg rootfs.img

# 方案 A（推荐）：宿主机压缩后推到 TWRP /tmp，由设备端解压流式写入
# 桌面镜像解压后约 12 GiB，不要假设 TWRP 的 /tmp（RAM）能放下 raw 文件！
gzip -1 -c rootfs.img > rootfs.img.gz
adb push rootfs.img.gz /tmp/rootfs.img.gz
adb shell 'ls -l /dev/block/sdc60 /dev/block/by-name/ubuntu 2>/dev/null'
adb shell 'gzip -dc /tmp/rootfs.img.gz | dd of=/dev/block/sdc60 bs=8M conv=fsync'
# 或者方案 B：不落盘到设备，直接把宿主机文件流进 adb shell
# adb shell 'dd of=/dev/block/sdc60 bs=8M conv=fsync' < rootfs.img

adb shell 'sync'
adb shell 'e2fsck -fy /dev/block/sdc60'
# 可选：写入后立即扩到分区大小；不执行的话首次启动 initramfs 也会自动扩容
adb shell 'resize2fs /dev/block/sdc60'
```

说明：

- **不要**把 rootfs 镜像刷到 `userdata` 分区（`fastboot flash userdata` 是旧单系统做法）；
  这里必须写到 `ubuntu` 分区（当前是 `/dev/sdc60`）。
- rootfs 镜像大小必须 ≤ 64 GiB；builder 的 minimal 默认 6 GiB、xfce/nano 8 GiB、phosh 10 GiB、
  desktop 12 GiB、Kali `nethunter` 16 GiB，均能放下，`resize2fs` 会扩到约 64 GiB 分区边界。
- 如果 TWRP 没有 `gzip`/`resize2fs`/`e2fsck`，可以在宿主机解压后用方案 B 流式写入，或写完镜像后
  在临时 Linux 救援环境执行 `e2fsck -fy` + `resize2fs`；不要在挂载状态下操作。
- 当前 builder 生成的 rootfs 已包含正确的 `/etc/fstab`（`LABEL=evergo`），不需要手工编辑。

### 5.3 rootfs 的 `/etc/fstab` 与 initramfs（当前 builder 已支持）

当前 `build.sh` 生成的 rootfs 会在 overlay 之后重写 `/etc/fstab`，根挂载项为：

```text
LABEL=evergo  /  ext4  defaults,noatime  0 1
proc          /proc  proc  defaults          0 0
sysfs         /sys   sysfs defaults          0 0
devtmpfs      /dev   devtmpfs defaults       0 0
```

mke2fs 创建镜像时使用 `-L evergo`，所以这个 fstab 对双系统 `ubuntu` 分区和旧单系统 loop0
回退路径都成立（也可以用 `PARTLABEL=ubuntu`，当前根文件系统两种标签都一致）。

当前 `build.sh` 生成的 initramfs 已适配双系统：

- 优先读 `/proc/cmdline` 的 `root=`（如果指向存在的块设备）；
- 否则依次探测 `/dev/sdc60`、`/dev/sda60`、`/dev/sdb60`、`/dev/sdd60`、
  `/dev/disk/by-partlabel/ubuntu`；
- 找不到独立分区时才回退旧的 `losetup -o 0x304000000 /dev/loop0 /dev/sdc` 单系统路径；
- 首次启动 `resize2fs` 的是所选根设备（双系统即 `ubuntu` 分区本身），不会扩到整个 `/dev/sdc`；
- 支持内核命令行 `evergo.shrink=<size>`：挂载前执行 `e2fsck -fy` + `resize2fs <rootdev> <size>`，
  用于旧单系统迁移时离线缩容（见 §8）。

> 只有用**旧版本** builder 构建的 rootfs/Image 才需要手工改 fstab/initramfs；当前仓库构建的产物
> 无需再修改 §5.3。


### 5.4 写入 ESP 镜像（或手动放入 Linux 内核/DTB）

ESP 只有 1 GiB，必须使用 FAT32；这台机器的 UFS 是 4K 逻辑扇区，ESP 必须使用 **4096 字节
逻辑扇区**（否则 UEFI/Windows 可能无法正确读取）。

#### 推荐：直接写入 `esp.img`

本仓库的 CI `esp` job / Release 提供 `esp.img` 与 `esp.img.gz`；本地可用
`ESP=1 ./build.sh` 或 `ESP_ONLY=1 ./build.sh` 生成。该镜像**已经是完整的
FAT32 文件系统**（1 GiB、4096 字节扇区、卷标 `ESP`），直接覆盖 ESP 分区即可，不需要先
`mkfs.vfat`：

```sh
# 在 Linux / Ubuntu / TWRP shell 中执行；先确保 ESP 未挂载
umount /mnt/esp 2>/dev/null || true

# 整镜像写入会覆盖 ESP 上原有全部文件，请先备份自定义文件（如旧 .bak）
dd if=/path/to/evergo-distro-builder/out/esp.img \
   of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
# 或在设备上接收 esp.img.gz 后：
# gzip -dc esp.img.gz | dd of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
```

> ⚠️ **只写 ESP 分区**（`/dev/sdc61` / `/dev/disk/by-partlabel/esp`），**不要**写成 `/dev/sdc`。
> 目标分区大小必须是 1 GiB（262144 个 4096 字节扇区）；`esp.img` 不是整盘镜像。

镜像内容：

```text
ESP (FAT32, 4096-byte sectors, LABEL=ESP, 1 GiB):
├─ /linux/Image                    ← EFI stub 内核（含支持 /dev/sdc60 的 initramfs）
├─ /linux/evergo.dtb               ← builder 的 out/evergo.dtb（UEFI 合并 LK memory/reserved/panel）
└─ /EFI/UniXNU/unixnu.toml         ← UniXNU 菜单的 Linux 入口（可选菜单；默认 UEFI 启动直接用 /linux/Image）
```

#### 手动方式（保留 ESP 上其他文件时）

需要保留 ESP 上已有自定义文件时，可以不整盘覆盖，而是格式化/挂载后复制文件：

```sh
# 仅在需要重建文件系统时执行；已有正确 ESP 可跳过 mkfs
mkfs.vfat -F 32 -S 4096 -n ESP /dev/disk/by-partlabel/esp
mkdir -p /mnt/esp
mount /dev/disk/by-partlabel/esp /mnt/esp
mkdir -p /mnt/esp/linux /mnt/esp/EFI/UniXNU

# 必须是当前主线内核的 EFI stub Image 和外部 DTB（不是旧 LK 的 boot.img）
cp /path/to/evergo-distro-builder/out/esp/linux/Image      /mnt/esp/linux/Image
cp /path/to/evergo-distro-builder/out/esp/linux/evergo.dtb /mnt/esp/linux/evergo.dtb
cp /path/to/evergo-distro-builder/config/esp/unixnu.toml   /mnt/esp/EFI/UniXNU/unixnu.toml
sync
umount /mnt/esp
```

- `Image` 与 `evergo.dtb` **必须成对更新**；UEFI 会读取外部 DTB，再将 LK 的 `/memory`、
  `/reserved-memory` 和 `/chosen/evergo,lcm` 合并进去。只换 `Image` 不换 DTB（或反之）会导致
  内存/面板/触控异常。
- `Image` 需要支持 UEFI 外部 DTB 启动的当前内核；旧的内嵌 DTB 内核不要用于此布局。
- `unixnu.toml` 不写 `args`/`dtb`，让 UniXNU 菜单复用 UEFI 已安装的外部 DTB 与 DTB 内的
  `/chosen/bootargs`，避免过期命令行覆盖 desktop 的 `gnome.initial-setup=1` 等选项。
- 如果 TWRP 里没有 `mkfs.vfat`，可以在 Linux 救援环境中格式化；或者把 ESP 格式化为标准
  FAT32 后在 Linux 下挂载写入。ESP 不要放超过 1 GiB 的文件。

---

## 6. UEFI 启动镜像与 boot 槽

### 6.1 `boot_b` 刷 UEFI 预启动镜像，`boot_a` 保留原厂 Android

双系统的 UEFI 启动镜像来源为 `Evergo-Mainline/evergo-uefi-port`（Mu-Silicium + evergoPkg +
`EvergoAndroidBoot`），固定提交由 `build.sh` 的 `UEFI_COMMIT` 指定。本仓库的 CI `uefi` job
或本地 `UEFI_ONLY=1 UEFI_NDK=... ./build.sh` 会编译 2 MiB FD + BootShim，并用
`scripts/pack-uefi-boot.py` 打包成 128 MiB 的 `boot-uefi.img`，直接刷到 **B 槽**；
Android 的原厂 `boot.img` 放在 **A 槽**：

```sh
# 先确认设备进入 fastboot（音量下 + 电源，或 Android 里 adb reboot bootloader）
fastboot devices

# A 槽：原厂 MIUI boot（如当前是 TWRP，必须先刷回匹配的原厂 boot.img）
fastboot flash boot_a stock_boot.img

# B 槽：包含 EvergoAndroidBoot 的 UEFI 预启动镜像（Release / out/boot-uefi.img）
fastboot flash boot_b boot-uefi.img

# 让 LK 默认从 B 槽启动 -> UEFI 菜单
fastboot --set-active=b
fastboot reboot
```

- `boot-uefi.img` 由本仓库从固定的 `evergo-uefi-port` 提交构建；本地/CI 产物均带明文
  `evergo-build stamp=EVERGO366 build=uefi-<sha> date=...`，可用 `fastboot getvar` 之外的
  文件哈希核对；历史 `boot-uefi-v*.img` 仍可继续使用，但不再由本仓库发布。
- 如果使用自建的 `evergo-uefi-port`，请确保包含 `Android (Slot A)` 菜单选项（v72 或更新）。
- `boot_a` 的原厂 `boot.img` 必须与当前 Android `super`/系统版本匹配；如果之前把 TWRP 刷在
  `boot_a`，分区操作完成后要恢复原厂 `boot_a`，否则 Android 槽启动的是 TWRP。
- **更新 `boot_b` 只能走 fastboot**：在 Ubuntu 里直接 `dd` 写 `/dev/sdc52`（`boot_b`）会被 UFS
  写保护拒绝（`Sense Key 0x7 Data Protect`）。修改 ESP 里的 `/linux/Image`、`/linux/evergo.dtb`
  则可以在 Ubuntu 中直接挂载 ESP 更新，不需要重刷 `boot_b`。
- 某些 LK/fastboot 版本在 `fastboot getvar current-slot` 里可能显示 `a` 但实际从 `b` 启动
  （这是本机已知现象）；判断是否进入 UEFI 菜单以实际重启结果为准（或看 `misc` 槽位元数据），
  不要只看 `getvar`。

### 6.2 进入 UEFI 菜单后的操作

每次开机（默认 B 槽）都会进入菜单，条目顺序：

```text
1. Evergo Linux      ← 默认第一项（UEFI 会先安装外部 DTB 再启动 ESP \linux\Image）
2. Android (Slot A)  ← 写 misc 激活 A 槽 → 冷复位 → LK 从 boot_a 启动 MIUI
3. UniXNU            ← 可选（仅当 ESP/FV 中有 UniXNU payload 时才需要关心）
```

操作键（`evergo-uefi-port` 的 BootManager）：

| 按键 | 动作 |
|:---|:---|
| 音量上 / 音量下 | 上/下移动选择 |
| 短按电源键 | 确认（Enter） |
| 长按电源键 | ESC / 返回 |

- 如果选 `Evergo Linux` 后黑屏/重启，先检查 ESP 里 `/linux/Image`、`/linux/evergo.dtb` 是否齐全，
  以及内核 initramfs 是否支持 `/dev/sdc60`。
- 选 `Android (Slot A)` 后 UEFI 会打印切换结果并自动复位；如果打印
  `misc partition not found` / CRC 错误，回到 §10 排查 `misc` 分区。

---

## 7. Android 与 Linux 之间切换

### 7.1 从 UEFI 菜单进入 Android

在 UEFI 菜单选 **`Android (Slot A)`**，UEFI 应用会：

1. 在整盘 GPT 里找到 `misc`（名称 `misc`、大小 512 KiB）；
2. 校验 `misc + 0x800` 的 `bootloader_control` 版本、槽数和 CRC32；
3. 清掉 `misc[0..0x7FF]` 的旧 BCB，写入 `active=_a`、A 槽优先级 15（必要时 B 槽降为 14）；
4. 回读校验后冷复位，LK 从 `boot_a` 启动原厂 MIUI。

> 第一次进入 Android 时因为 `userdata` 已经被重新分区/清空，MIUI 会重新初始化数据分区；如果
> 卡在解密/输入旧密码，进 Recovery 格式化 data（会清除 Android 数据）后重启。

### 7.2 从 Android 返回 Linux/UEFI

UEFI 菜单的 Android 选项把 `misc` 改成了 **A 槽**；Android 重启仍会从 `boot_a` 启动，因此需要
主动把激活槽切回 **B 槽**：

**方法一：fastboot（推荐）**

```sh
adb reboot bootloader
# 或关机后按住 音量下 + 电源 进入 fastboot

fastboot --set-active=b
fastboot reboot
```

`fastboot reboot` 后 LK 从 `boot_b` 启动 UEFI，随后出现 `Evergo Linux / Android (Slot A)` 菜单。
`getvar current-slot` 在本机可能显示错误，以重启进入 UEFI 菜单为准。

**方法二：恢复 B 槽 `misc` 镜像**

在 UEFI/Linux 正常、`misc` 为 B 槽时提前保存一份完整 `misc`（512 KiB）：

```sh
# Ubuntu 下（misc 是 /dev/sdc1；不要把 by-partlabel/misc 当必然存在）
dd if=/dev/sdc1 of=/root/misc-b-ready.img bs=4096 status=progress
sync
```

要回到 Linux 时，在 TWRP/恢复环境把这份完整的 512 KiB 镜像写回 `misc`（UEFI 实际只使用开头
4 KiB 的槽位/BCB 区域，写回整份镜像更稳妥；不要在系统已启动后随意覆盖 misc）：

```sh
adb push misc-b-ready.img /tmp/misc-b-ready.img
adb shell 'dd if=/tmp/misc-b-ready.img of=/dev/block/by-name/misc bs=4096 conv=fsync'
# 若 TWRP 没有 by-name/misc，把上面 of= 改为 of=/dev/block/sdc1
adb shell 'sync'
adb shell 'reboot'
```

> 两种方法选其一即可；日常切换优先用 `fastboot --set-active=b`。不要在 Ubuntu 里用 `dd` 写
> `boot_b`，见 §6.1 的 UFS 写保护说明。

### 7.3 在 Ubuntu 里更新内核/DTB（不重刷 boot_b）

启动进 Ubuntu 后，可以用完整 `esp.img` 覆盖 1 GiB 的 `esp` 分区（最简单，也会一起更新
`/EFI/UniXNU/unixnu.toml`）：

```sh
umount /mnt/esp 2>/dev/null || true
# 会覆盖 ESP 上全部文件，先备份自定义文件
dd if=/path/to/evergo-distro-builder/out/esp.img \
   of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
```

如果只想更新内核/DTB（保留 ESP 上其他文件），挂载后替换这两个文件：

```sh
mkdir -p /mnt/esp
mount /dev/disk/by-partlabel/esp /mnt/esp
cp /path/to/evergo-distro-builder/out/esp/linux/Image      /mnt/esp/linux/Image
cp /path/to/evergo-distro-builder/out/esp/linux/evergo.dtb /mnt/esp/linux/evergo.dtb
sync
umount /mnt/esp
```

- 只更新 Linux 内核或 DTB 时不需要动 `boot_b`/Android；两份文件必须成对更新；
- 更新 UEFI 固件本身时，用当前仓库 `UEFI_ONLY=1 UEFI_NDK=... ./build.sh`（或 CI `uefi`
  artifact / Release 的 `boot-uefi.img`）重新打包，并通过 fastboot 刷 `boot_b`。

---

## 8. 从旧单系统迁移

旧 Release 中的单系统镜像把 ext4 rootfs 写在 `userdata` 起始偏移
`0x304000000`（LBA `3,162,112`），initramfs 用 `losetup -o` 挂 `loop0`；这与双系统的
`ubuntu` 独立分区布局不兼容：

1. **推荐**：用 SSH/其他方式备份旧系统中的个人数据；按 §4 重新分区；按 §5 把**新的** rootfs
   镜像写入 `ubuntu` 分区（旧的 loop0 数据会被抛弃），再按 §5.4/§6 部署 ESP 和 UEFI。
2. **如果想保留旧 rootfs 内容**：必须在未挂载状态下先 `e2fsck -fy` + `resize2fs <≤64G>` 离线
   缩容，再把整个 rootfs 复制到新的 `ubuntu` 分区（恢复环境中的 `dd` 或先打包再解包）；
   旧 rootfs 位于 `userdata` 开头，新 `ubuntu` 位于 `userdata` 尾部空间，二者不是同一位置，
   不能只改 GPT 就完成迁移。随后把旧 rootfs 的 `/etc/fstab` 根项改为 `PARTLABEL=ubuntu`（或
   `LABEL=evergo`），并使用当前 builder 生成的支持 `/dev/sdc60` 的 `Image`/initramfs，见 §5.3。

当前仓库 `build.sh` 生成的 initramfs 已包含 `/dev/sdc60` 优先逻辑和 `evergo.shrink=<size>`
命令行钩子（见 §5.3），可直接用于迁移；如果使用旧版本构建的 Image，则需要先按 §5.3 更新 initramfs。

---

## 9. 回滚与救援

### 只想回 Android（保留或暂不使用 Linux）

```sh
fastboot --set-active=a
fastboot reboot
```

LK 会从 `boot_a` 启动 MIUI；如果 `userdata` 被改过，MIUI 可能要求重新格式化 data，确认后即可。
`boot_b` 里的 UEFI 和 `ubuntu`/`esp` 分区仍在，只是当前不启动 Linux。

### UEFI 进不去 / 菜单异常

- 关机后按住 **音量下 + 电源** 进入 fastboot（LK 在 boot_b 坏掉时仍可通过按键进入）；
- 先 `fastboot --set-active=a` 回 Android 验证机器正常；
- 重新刷一个验证过的 UEFI 预启动镜像到 B 槽：`fastboot flash boot_b boot-uefi.img`（或历史
  `boot-uefi-v*.img`），再 `fastboot --set-active=b`、`fastboot reboot`；
- 如果 `boot_a` 也被改坏，刷回原厂 `boot.img`；
- 如果 `misc` 被改坏，用备份 `misc-initial.img` / `misc-b-ready.img` 在恢复环境写回，或直接
  `fastboot --set-active=a` / `b` 让 LK 重建槽位状态。

### 完全恢复原厂（清除双系统）

使用小米官方对应版本线刷包（MiFlash/EDL fastboot 刷机）会重写 GPT 和所有分区，`ubuntu`、`esp`
以及双系统配置都会消失；这是恢复原厂最彻底的方法。不要在没有备份时随意执行。

### 只恢复 GPT 分区表

如果在分区过程中把表写坏，可在恢复环境用事先备份的 GPT 还原（**先确认数据是否可接受丢失**）：

```sh
sgdisk --load-backup=/tmp/evergo-gpt-backup.bin /dev/sdc
partprobe /dev/sdc || true
```

还原 GPT 只恢复分区表，不会恢复被覆盖的文件系统内容；之后仍需重新格式化/部署 Android
`userdata` 与 Linux `ubuntu`。

---

## 10. 常见问题

| 症状 | 原因/处理 |
|:---|:---|
| UEFI 菜单不出现，直接启动 Android | `misc` 当前是 A 槽；执行 `fastboot --set-active=b` 后重启。也要确认 `boot_b` 刷的是 UEFI 镜像且没有把 `boot_b` 刷成 Android/旧 `boot.img`。 |
| UEFI 菜单不出现，直接黑屏/重启 | `boot_b` 不是有效 UEFI 镜像，或 ESP `/linux/Image`/`evergo.dtb` 损坏。恢复：进 fastboot 重刷 `boot_b`，或 `fastboot --set-active=a` 先回 Android。 |
| 选 `Android (Slot A)` 报 `misc partition not found` / CRC/元数据无效 | `misc` 必须叫 `misc` 且大小为 512 KiB；不要在 `parted` 里删除/缩放分区 1，也不要改动它下面的 GPT 特殊区间。用 `parted unit s print` 核对它仍在 LBA 8..135。 |
| `fastboot getvar current-slot` 显示 `a` | 本机 LK 已知显示异常；以重启实际进入的系统/UEFI 菜单为准，不据此判断失败。 |
| Ubuntu 黑屏但 UEFI 菜单正常 | 多为旧版 initramfs 仍按 `loop0` 偏移挂根，或旧 fstab 还是 `/dev/loop0`。当前 builder 的 initramfs 会自动选 `/dev/sdc60`，fstab 为 `LABEL=evergo`（与 `PARTLABEL=ubuntu` 等价匹配）；检查 rootfs 镜像确实写到了 `ubuntu` 分区。 |
| Android 启动后卡在“输入旧密码”/解密失败 | `userdata` 被缩小/清空，旧 FBE 数据无法使用；进入 Recovery 格式化 data（会清除 Android 数据）后重启。 |
| `parted` 报 `unable to satisfy all constraints` / 分区重叠 | 自由空间边界不对；先用 `parted -s /dev/sdc unit s print free` 确认起始/结束 LBA，且 `ubuntu` 和 `esp` 必须在 `userdata` 新结束位置与 `flashinfo` 之间。 |
| `parted` 报分区正被使用 / kernel 无法重读 | 你正在挂载该盘的 Linux 中操作；改用 TWRP/救援环境，不要让 `/dev/sdc58/sdc60/sdc61` 处于挂载状态。 |
| Ubuntu 里 `dd` 写 `boot_b` 报 `Sense Key 0x7 Data Protect` | UFS boot 分区写保护；必须通过 fastboot 更新 `boot_b`（`fastboot flash boot_b ...`），ESP 的 `Image`/DTB 则可在 Ubuntu 中挂载更新。 |
| Android 正常但 Linux 没有网络/SSH | 与单系统相同，检查 `usb0` 是否为 `169.254.42.1`、内核/initramfs 是否正常启动；参考 [TUTORIAL.md](TUTORIAL.md) 与 [TROUBLESHOOTING.md](TROUBLESHOOTING.md)。 |

---

## 参考

- 分区与启动链实测记录（本机开发机路径）：`~/linux/MAINLINE-WORKLOG.md`（阶段 E「Android + Ubuntu 共存」、阶段 G「Android 槽切换」）
- UEFI 启动菜单与 Android 槽实现：`~/evergo-uefi-port`（`BootManager.c`、`EvergoAndroidBoot.c`）
- 单系统刷机与回滚：[TUTORIAL.md](TUTORIAL.md)
- 镜像构建与内核/initramfs：[BUILDING.md](BUILDING.md)
- 内核与启动排障：[TROUBLESHOOTING.md](TROUBLESHOOTING.md)
