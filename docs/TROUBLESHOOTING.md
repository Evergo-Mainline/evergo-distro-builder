# 🕳️ 踩坑记录

> 这些都是用真机一次次刷机、看屏幕、抓日志换来的。按「症状 → 原因 → 解法」整理，方便后人直接搜索症状。
> 双系统（Android 共存、A/B 槽切换、`parted` 分区）见 [DUAL-BOOT.md](DUAL-BOOT.md)。

---

## 🔁 重启循环类

### 手机每 ~50 秒自己重启一次（看起来像「改主机名时重启」）

**症状**：用着用着突然重启；`ping` 一会儿通一会儿不通；第一次登录向导走到某一步就重启。

**真相**：这是硬件看门狗在复位，和向导做了什么**毫无关系**。50 秒 ≈ 31 秒看门狗超时 + 20 秒启动。向导只是刚好跑到那一步。

**三个叠加的 bug**：

| # | Bug | 后果 |
|:---:|:---|:---|
| 1 | initramfs 的 applet 列表**漏了 `awk`** | `delay()` 兜底用 `awk` 读 `/proc/uptime`，awk 不存在 → `_now` 恒为 0 → `while [ 0 -lt n ]` 永不退出 → **喂狗循环卡死** |
| 2 | 喂狗循环**跨 `switch_root` 存活** | 一直占着 `/dev/watchdog` → systemd 服务报 `Device or resource busy` → 谁也喂不了 |
| 3 | 服务用 `echo . > /dev/watchdog` | 每次**开-写-关**，`nowayout=0` 下**关闭即解除武装** → 从来没真正武装过 |

**排查命令**（在能连上 SSH 的窗口里跑）：

```bash
# 看 /dev/watchdog 是否被占用
echo . > /dev/watchdog        # 报 "Device or resource busy" 就是被占了
# 找谁占着
for p in /proc/[0-9]*; do ls -l $p/fd 2>/dev/null | grep -q watchdog && echo "$p $(cat $p/comm)"; done
# 看内核日志
dmesg | grep -i watchdog
# 看服务
systemctl status evergo-watchdog
```

**修复（3 处）**：

1. initramfs applet 列表补 `awk usleep ps kill`
2. init 在 `switch_root` 前 **kill 掉喂狗循环并关闭 fd**
3. systemd 单元**保持 fd 打开**：

```sh
ExecStart=/bin/sh -c 'for d in /dev/watchdog0 /dev/watchdog; do [ -e "$d" ] && { exec 3>"$d"; break; }; done; [ -e /proc/self/fd/3 ] || exec sleep infinity; while : ; do echo . >&3 || break; sleep 10; done'
```

> ⚠️ 千万不要用 `echo . > /dev/watchdog` —— 关闭 fd 会解除武装，等于没喂。

---

### `watchdog0: watchdog did not stop!` 刷屏

**原因**：用了 `echo . > /dev/watchdog` 这种开-写-关的写法，每次关闭内核都警告一次。

**解法**：按上面的写法**保持 fd 打开**。

---

## 启动类

> 当前启动链是 **UEFI（`boot_b`）+ ESP `/linux/Image` + `/linux/evergo.dtb`**；
> 旧的 LK 单系统 `boot.img` / AVB 路径已退役。

### 卡在 Redmi logo / 不进 UEFI 菜单

**排查顺序**：

1. 确认 `misc` 当前 active 槽是 B（`fastboot --set-active=b` 后重启）；
2. 确认 `boot_b` 刷的是由 `evergo-uefi-port` 编译打包的 `boot-uefi.img`，不是旧 `boot.img` 或 Android boot；
3. 确认 ESP 分区（FAT32，1 GiB）里有 `/linux/Image`、`/linux/evergo.dtb`，且路径、大小写正确；
4. 若改过分区，确认 ESP 类型为 `EF00`、卷标 `ESP`，且 `misc` 分区仍在原位置未被破坏。

详见 [DUAL-BOOT.md](DUAL-BOOT.md) 的分区、ESP 部署与槽切换章节。

---

### UEFI 菜单出现但选 `Evergo Linux` 后黑屏/重启

**原因**：`Image`/`evergo.dtb` 不匹配或损坏；或旧内核的 initramfs 仍按 `loop0` 挂载。

**解法**：`Image` 与 `evergo.dtb` 必须成对更新；当前 builder 生成的 `Image` 内置支持 `/dev/sdc60`
与旧 loop0 回退的 initramfs，fstab 为 `LABEL=evergo`。重刷 ESP 两个文件后重试；
仍不行时确认 rootfs 确实写入 `ubuntu`（`/dev/sdc60`）分区。

---

### `Failed to execute /init (error -8)` / `error -2`

| 错误码 | 含义 | 原因 |
|:---:|:---|:---|
| `-8` (ENOEXEC) | 格式不对 | 把 **x86-64** 的 busybox 拷进了 aarch64 的 initramfs |
| `-2` (ENOENT) | 找不到 | `/init` 的 shebang 指向的 `/bin/sh` 不存在 |
| | | 或动态链接的 busybox 找不到 `/lib/ld-musl-*` |

**解法**：initramfs 一律用 **aarch64 静态** busybox，并确认 cpio 里 `bin/sh -> busybox` 存在。

---

### 每 31 / 33 秒重启一次

**原因**：硬件看门狗。

**说明**：LK 在跳转内核前会武装看门狗（31 秒超时），用户态必须持续喂。两个坑：

1. **没人喂** → 补一个后台循环 `while :; do echo . >&3; sleep 8; done &`
2. **用错 fd** → `switch_root` 会把 `/dev` 移到新根下，之后再 `open("/dev/watchdog")` 会失败。必须用 `switch_root` **之前**打开的 fd 3，并跨 `switch_root` 继承。

---

### 内核完全没启动，USB 都不枚举

**排查顺序**：

1. 确认 UEFI 菜单能出现；不能出现先查 `boot_b`、`misc` 槽位与 ESP（见上文）
2. 确认 ESP `/linux/Image` 与 `/linux/evergo.dtb` 存在且成对更新、大小非 0
3. 屏幕拍照看有没有 UEFI 报错或 `Kernel panic` 字样；`earlycon=efifb` 会把早期日志画到屏上
4. 换回**已验证能启动**的 `Image` + `evergo.dtb` 做对照，隔离是内核/DTB 还是 rootfs 的问题

---

## 文件系统类

### `resize.f2fs` 永久卡死

**症状**：initramfs 里跑 `resize.f2fs` 不返回，等 20 分钟也没动静；还会损坏文件系统。

**已试过全部无效**：
- `-F` 强制
- `< /dev/null` 避免交互提示
- 关闭 loop 的 `discard_max_bytes`

**结论**：这个机型上 **f2fs 无法扩容**。内核的 `F2FS_IOC_RESIZE_FS` 也只实现了缩小（`block_count > old_block_count` 直接返回 `-EINVAL`）。

**解法**：用 **ext4** + `resize2fs`（只扩元数据，秒级完成）。

---

### Fedora 启动正常，但根分区没扩容

**原因**：`/usr/lib64`。

**说明**：`collect-libs.py` 把所有动态库平铺到 `usr/lib`，但 **Fedora 的加载器只搜 `/usr/lib64`**，于是 initramfs 里的 `e2fsck` / `resize2fs` 报：

```
error while loading shared libraries: libext2fs.so.2: cannot open shared object file
```

扩容静默失败，而标记文件照样写，导致永远不会重试。

**解法**：库同时镜像到 `usr/lib64`；扩容标记只在 `resize2fs` **成功后**才写。

---

### 全新刷入后登不进去

**原因**：Arch 官方 tarball / Fedora 的 root 密码是**锁定**的（`root:*`），而镜像只允许密码登录。

**解法**：构建时 `echo "root:evergo" | chpasswd`，并 `passwd -S root` 确认是 `P`。

---

### `mount: failed to setup loop device`（CI）

**原因**：GitHub runner 的内核没有 f2fs 模块，且挂载需要 root。

**解法**：不挂载 —— 用 `mke2fs -d <目录>` 一步生成 ext4 镜像，不需要 loop、不需要 root。

---

### 目标目录建在 `/mnt/*` 上时 apt/dpkg 全挂

**症状**：

```
E: Could not change permissions for temporary file ... - fchmod (1: Operation not permitted)
```

**原因**：Windows DrvFs 挂载不支持 `fchmod`。

**解法**：rootfs 一律建在 WSL 原生 ext4（如 `/root/...`）上。

---

## 🐌 性能类

### USB 网络速度实测

| 方向 | 吞吐 | 说明 |
|:---|---:|:---|
| 手机 → PC（NCM，1 GiB 持续） | **9.04 MB/s（76 Mbps）** | 最可靠的数据 |
| 手机 → PC（NCM，12 秒窗口） | 10.93 MB/s | 短时峰值 |
| 手机 → PC（NCM，256 MB） | 5.91 MB/s | 含慢启动 |
| PC → 手机（NCM，256 MB） | 5.56 MB/s | — |
| 手机 → PC（旧 RNDIS） | 3.59 MB/s（30 Mbps） | 基准 |

**NCM 相对 RNDIS 提升约 2.5 倍**，链路速度从 30 Mbps 提到 **426 Mbps**。

### 瓶颈在哪里 —— 是 MUSB 控制器，不是 CPU

一开始怀疑 CPU（因为没有 cpufreq 驱动），实测推翻了这个猜测：

**测量方法**：传输期间抓 `/proc/stat` 和 `/proc/interrupts` 的前后快照，算每核占用。

```
传输期间每核占用
  cpu0   2.8%
  cpu1   1.1%
  cpu2  63.3%    ← USB 中断全在这里
  cpu3   0.5%
  cpu4   1.2%
  cpu5   2.4%
  cpu6   0.1%
  cpu7   0.0%
```

| 假设 | 实测 | 结论 |
|:---|:---|:---|
| CPU 跑满 | 最忙核心 **63%** | ❌ 不是 CPU |
| 多核没利用 | musb 中断 175,996 次全在 CPU 2 | ✅ 确实是单核 |
| 软中断堆积 | RPS 摊到 CPU 4-7，速度 **+0%** | ❌ 不是软中断 |
| 纯内核锁 | RPS 无效 + CPU 有余量 | ❌ 不是锁 |
| **MUSB 硬件** | 9 MB/s ÷ 8000 微帧 ≈ 1125 B/微帧 | ✅ **就是它** |

**原理**：USB 2.0 高速的 Bulk 传输每 **125 µs** 一个微帧，理论上能塞 13 个 512B 包（≈53 MB/s）。
**MUSB 是 FIFO 架构，没有 DMA scatter-gather**，实测每微帧只走约 **2 个包**（1125 B），
所以卡在 9 MB/s。这是**控制器硬件限制，不是软件能调的**。

**这解释了为什么这些调整全部无效**：

| 调整 | 结果 |
|:---|:---|
| USB 中断绑到 CPU 2 | 无效（单核本来就没跑满） |
| RPS 软中断摊到 4 核 | **+0%** |
| `txqueuelen` 加到 4000 | 无效 |
| MTU 9000 | PC 端要管理员权限，未测出收益 |

### 为什么用 CDC-NCM 而不是继续用 RNDIS

`g_ether` 是 2008 年的老 gadget，**每个以太网帧一次 USB 传输**，不做聚合。
CDC-NCM 把多个帧装进一个 USB 传输（NTB），所以少了一半以上的中断和拷贝。

**配置**（`config/evergo.config`）：

```
CONFIG_USB_CONFIGFS=y
CONFIG_USB_CONFIGFS_NCM=y
CONFIG_USB_F_NCM=y
CONFIG_USB_F_RNDIS=y          # 保留做 fallback
CONFIG_USB_CONFIGFS_RNDIS=y
CONFIG_USB_ETH is not set     # 关掉 g_ether，腾出唯一的 UDC
```

**为什么不怕改坏**：`f_ncm` 和 `f_rndis` 都是 **configfs 函数**，initramfs 里
`config/gadget-setup.sh` 先试 NCM、失败自动退 RNDIS。两个都不依赖 `g_ether`。

### 为什么不做 cpufreq

即使做了也没用 —— **CPU 只有 63% 占用**，瓶颈在 USB 控制器。所以**本项目明确不做**：

1. 实测证明 CPU 有余量，调频不会提速
2. 加 `mtk-cpufreq` / `CCI` / OPP 是内核级大改动，有刷砖风险
3. 这台设备**没有串口兜底**

### 换协议能更快吗 —— 不能，协议层已经不是瓶颈

USB gadget 可选的网络协议：

| 协议 | 聚合 | Windows | Linux | 备注 |
|:---|:---:|:---:|:---:|:---|
| RNDIS | ❌ | ✅ 内建 | ✅ | 3.59 MB/s，已弃用 |
| CDC-ECM | ❌ | ❌ **不支持** | ✅ | 不通用 |
| **CDC-NCM** | ✅ NTB | ✅ Win10+ | ✅ | **11.1 MB/s，当前** |
| CDC-EEM | ✅ 更激进 | ❌ **不支持** | ✅ | PC 用不了 |
| CDC-MBIM | ✅ | ✅ 需移动宽带栈 | ✅ | 更重，无收益 |

**实测证明协议层没问题**（64 MB 传输，三种 qdisc 对比）：

```
qdisc fq          11.01 MB/s   tx_packets +6330   IRQ +143330   468 B/中断
qdisc pfifo_fast  11.08 MB/s   tx_packets +5765   IRQ +142766   470 B/中断
qdisc fq_codel    11.09 MB/s   tx_packets +5507   IRQ +142440   471 B/中断
```

两个关键数字：

| 计算 | 结果 | 含义 |
|:---|:---|:---|
| 64 MB ÷ 6330 tx_packets | **10,110 B/包** | **NCM 聚合确实生效**（约 10 KB 一个 NTB）|
| 64 MB ÷ 143,330 中断 | **468 B/中断** | **但 MUSB 把传输拆成 512B 包，每包一次中断** |

**所以瓶颈在 USB 控制器，不在协议**：

```
应用层:  10 KB NTB 交给 USB 栈          ✅ NCM 聚合正常
USB 层:  MUSB 拆成 512B 包逐个发送      ❌ 每个包一次中断
         → 8000 微帧/秒 × 2 包 × 512B ≈ 8.2 MB/s
         → 实测 11 MB/s（部分微帧塞 3 个）
```

换 EEM 或 MBIM 只会改变「怎么聚合上层数据」，**底层的 512B 包 + 每包中断一点没变**，
所以吞吐不会变。

> 💡 **队列调度也无关**：fq / pfifo_fast / fq_codel 三种 qdisc 实测
> 11.01 / 11.08 / 11.09 MB/s，差异在噪声内。

**唯一能突破的方向**：改 MUSB 驱动启用 DMA + 多包传输（一次中断传多个包）。
这属于内核驱动级改造，风险高（这台设备没有串口兜底，改坏只能拆机），预计收益
20-30 MB/s。**本项目不做**。

### BBR：加了，但吞吐没变

内核里编了 `CONFIG_TCP_CONG_BBR=y` + `CONFIG_NET_SCH_FQ=y` + `CONFIG_DEFAULT_NET_SCH="fq"`，
initramfs 启动时切 `bbr` 并给 usb0 挂 `fq`，rootfs 里也有
`/etc/sysctl.d/90-evergo.conf`。

**BBR 和 CUBIC 实测六个数字完全一样**（256 MB 交替跑三次）：

```
bbr    5.94 MB/s
cubic  5.94 MB/s
bbr    5.94 MB/s
cubic  5.94 MB/s
bbr    5.94 MB/s
cubic  5.94 MB/s
```

小数点后两位一模一样。**这本身就是结论：拥塞控制不是变量，链路没有拥塞。**

BBR 擅长「丢包不等于拥塞」的场景（高延迟、有丢包的广域网）。我们的链路是
**USB 局域网直连、零丢包**，CUBIC 已经跑满硬件能力，BBR 没有发挥空间。

> 💡 保留 BBR 是因为它对「远距离 + 大缓冲」的场景更稳，成本为零；但不是提速手段。

### 真实的吞吐曲线：有 20 秒固定开销

| 传输量 | 耗时 | 平均速率 |
|---:|---:|---:|
| 256 MB | 43.1 s | 5.94 MB/s |
| 1 GiB | 114.1 s | 8.97 MB/s |
| 2 GiB | 204.1 s | 10.03 MB/s |

三点线性拟合：

```
时间 = 20.1 秒 + 数据量 / 11.1 MB/s
```

**稳态吞吐 11.1 MB/s（89 Mbps）**，前面有约 **20 秒固定开销**（TCP 慢启动 + NCM
缓冲填充）。测速时用大文件才能看到真实速率。

### 所有软件调优都试过了，全部无效

| 尝试 | 结果 |
|:---|:---|
| USB 中断绑到 CPU 2 | 无效（单核本来就只 63%） |
| RPS 软中断摊到 CPU 4-7 | **+0.2%** |
| `txqueuelen` 加到 4000 | 无效 |
| TCP 缓冲区加到 16M（`rmem_max`/`wmem_max`/`tcp_rmem`/`tcp_wmem`） | **+0.9%**（9.04 → 9.12） |
| `ethtool -K usb0 gso on` | ❌ `Could not change any device features` |
| `ethtool -K usb0 tso on` | ❌ `tx-tcp-segmentation: off [fixed]` |
| `ethtool -K usb0 sg on` | ❌ `tx-scatter-gather: off [fixed]` |
| MTU 9000 | ❌ 见下 |

**手机的 usb0 上 GSO / TSO / scatter-gather 全部是 `[fixed] off`**，这是 `u_ether`
框架的硬限制，内核不允许改。所以 gadget 只能一个包一个包地发。

### 巨型帧：这条路彻底堵死

| 环节 | 支持 9000？ |
|:---|:---|
| 手机 gadget（NCM 端） | ✅ 支持到 15412 |
| OpenWrt（Linux `cdc_ncm`） | ✅ 支持，但需手配 |
| **Windows NCM 驱动** | ❌ **上限 1500，无 `JumboPacket` 属性** |
| OpenWrt 桥 `br-lan` | ⚠️ MTU 取所有端口最小值 |

Windows 上执行 `netsh interface ipv4 set subinterface "以太网 5" mtu=9000` 会报
**「参数不正确」** —— 不是权限问题，驱动压根没有这个能力（`UsbNcm Host Device`
10.0.26100.9818 的高级属性里没有 Jumbo Packet）。

端到端任何一跳是 1500，整条路径就按 1500 走。只要经过 Windows，巨型帧永远无意义。

> 💡 **OpenWrt 不需要为巨型帧做任何配置**，它只需要那个桥接热插拔脚本
> （见 [刷机教程](TUTORIAL.md#八路由器桥接)），那跟 MTU 无关。

### 结论

**9 MB/s（77 Mbps）就是这台设备在当前内核下的实际天花板。**

想再快只能让 MUSB 走 DMA（改控制器驱动），风险太大不值得 —— 这台设备没有串口兜底。

---

## 网络类

### 插电脑 ping 不通

**排查**：

```bash
# 1. 网卡有没有枚举（Windows 设备管理器看 "USB Ethernet/RNDIS Gadget"）
# 2. 等够时间 —— 首次开机要扩容，约 10 分钟
# 3. 网卡状态是不是 Up
```

**注意**：扩容期间 USB 已经枚举（内核侧），但 `usb0` 还没配 IP，所以 **ping 不通是正常的**。

---

### Ubuntu / Fedora 启动后没有 SSH

**原因**：首启联网服务卡住。

**说明**：`ubuntu-advantage.service`、`ua-reboot-cmds`、`cloud-init` 这些服务在**没有外网**时会等待/重试，把开机拖到十几分钟。Fedora 还会启用 `NetworkManager`，和我们的 `systemd-networkd` **抢 usb0**，结果谁都没配上地址。

**解法**：构建时 mask 掉这些服务 + mask `NetworkManager`。

---

### `pacman -Sy` / `apt update` 失败（手机上）

**说明**：如果你把手机插在**电脑**上，手机没有外网 —— 这是正常的。要更新软件包，把手机插到**路由器**的 USB 口上。

---

### `Could not connect to server ... after 1 ms`（构建时）

**原因**：`getent hosts` 返回了 IPv6 地址，而 qemu chroot 里没有 IPv6 路由。

**解法**：用 `getent ahostsv4` 强制取 A 记录。

---

## 📷 相机类

### 新镜像里相机仍不可用 / 仍加载系统 libcamera 0.7

**排查**：

```sh
# 1. 内核与 DTB（镜像构建日志也会断言）
grep -E 'CONFIG_(MTK_SENINF|MTK_CAMSV30|MTK_CAMRAW|VIDEO_S5KJN1|VIDEO_IMX355|VIDEO_OV16A1Q|VIDEO_DW9768|REGULATOR_WL2866D|DMABUF_HEAPS_SYSTEM|DMABUF_HEAPS_CMA)=' /boot/config-* 2>/dev/null || true
dmesg | grep -E 'seninf|camsv|s5kjn1|imx355|ov16a1q'
# 2. 用户态栈是否真的装进 rootfs
ls -l /etc/libcamera/configuration.yaml /etc/udev/rules.d/70-dma-heap-video.rules
ls -l /usr/share/libcamera/ipa/softisp/s5kjn1.yaml
ls -l /usr/lib/aarch64-linux-gnu/libcamera*.so* /usr/lib/aarch64-linux-gnu/libcamera/ipa/ipa_softisp.so*
ls -l /usr/lib/aarch64-linux-gnu/spa-0.2/libcamera/libspa-libcamera.so
ls -l /usr/local/lib/libsnapshot-video-scale.so
readlink -f /usr/lib/aarch64-linux-gnu/libcamera.so.0.7   # 应指向 libcamera.so.0.8.0
```

**常见原因**：

- 构建时设了 `CAMERA_USERLAND=off`，或镜像不是 Ubuntu desktop（`auto` 在这些组合下默认只装内核/静态配置）；
  需要完整用户态时用 `CAMERA_USERLAND=on` 重建，或直接看 `scripts/camera-userland.sh` 的日志。
- 旧镜像没有重新刷入：之前手工部署的 rootfs 仍是系统 libcamera 0.7、没有配置文件与 udev 规则。
- `/usr/share/libcamera/ipa/simple/s5kjn1.yaml` 是旧文档路径；0.8 实际安装路径是 `ipa/softisp/`。

---

### `/dev/dma_heap/system` 报 `EACCES` / soft IPA 被禁用

**原因**：`/dev/dma_heap/system` 默认可能是 `root:root 0600`，桌面用户既不在 `video` 组也没有 uaccess ACL。

**排查与修复**：

```sh
ls -l /dev/dma_heap/system /dev/media0 /dev/video0
getfacl -p /dev/dma_heap/system 2>/dev/null || true   # 需要 acl 包
cat /etc/udev/rules.d/70-dma-heap-video.rules
udevadm control --reload && udevadm trigger --subsystem-match=dma_heap
```

规则内容应为：

```text
SUBSYSTEM=="dma_heap", GROUP="video", MODE="0660", TAG+="uaccess"
```

规则修改后要**重新登录桌面**（或重新触发 udev）才会刷新 ACL；不要只靠手工 `chmod`，否则重启/重插设备后会失效。
`/dev/media*` 和 `/dev/video*` 由发行版默认 uaccess 规则处理，无需重复写规则。

---

### GStreamer / Snapshot 启动报 libcamera 符号缺失或加载失败

**原因**：系统 0.7 的 `libcamera*.so.0.7.0` 未删除或被 `ldconfig` 重新指回；或者 0.8 的 IPA 签名/依赖不完整。

**排查**：

```sh
ls -l /usr/lib/aarch64-linux-gnu/libcamera*.so* /usr/lib/aarch64-linux-gnu/libcamera-base.so*
ldconfig -p | grep libcamera
ldd /usr/lib/aarch64-linux-gnu/gstreamer-1.0/libgstlibcamera.so | grep 'not found' || true
ldd /usr/lib/aarch64-linux-gnu/spa-0.2/libcamera/libspa-libcamera.so | grep 'not found' || true
ls -l /usr/lib/aarch64-linux-gnu/libcamera/ipa/ipa_softisp.so*
```

`libcamera.so.0.7` 必须是到 `libcamera.so.0.8.0` 的符号链接，且目录里不应再有旧的 `libcamera.so.0.7.0`。
`scripts/camera-userland.sh` 构建时会删除旧文件、创建兼容链接并校验 `ipa_softisp.so.sign` 和 `ldd`；
若手工替换后重启无效，执行 `ldconfig` 并重启 PipeWire/WirePlumber，必要时 `systemctl --user reset-failed` 后再启动。

---

### GNOME Snapshot 预览卡顿 / 旋转不对 / helper 未生效

- 确认 `/usr/local/share/dbus-1/services/org.gnome.Snapshot.service` 优先于发行版的
  `/usr/share/dbus-1/services/org.gnome.Snapshot.service`，其 `Exec` 含
  `LD_PRELOAD=/usr/local/lib/libsnapshot-video-scale.so` 和 `GSK_RENDERER=gl`；
  `snapshot` 的 desktop 文件是 `DBusActivatable=true`，需通过会话总线激活才能吃到覆盖。
- `GSK_RENDERER=cairo` 会让 Snapshot 预览走软件渲染而卡顿；桌面会话应为 GL。
- 修改 `.so` 后重启 PipeWire/WirePlumber；测试 `gst-launch` 前先停 PipeWire 并 `pkill -x softisp_ipa_pro`
  （不要用 `pkill -f`，可能杀掉 SSH 自己）。
- 确认 `configuration.yaml` 中 `software_isp.mode: gpu` 生效；EGL 不可用时会自动回退 CPU。

---

### `camera-userland.sh` 构建失败

常见位置：

- **chroot 内 apt 失败**：检查 rootfs 的 `/etc/apt/sources.list`、`/etc/resolv.conf` 与 `/etc/hosts`；
  `scripts/camera-userland.sh` 会照常使用 `distro-common.sh` 留下的镜像源和 DNS。
- **qemu 无法执行**：确认宿主已安装 `qemu-user-static`，且 `/proc/sys/fs/binfmt_misc/qemu-aarch64`
  已注册（`qemu-aarch64-static --version` 只能证明二进制存在）。
- **源码拉取失败**：脚本按固定 SHA 拉取 `Evergo-Mainline/libcamera`、`Evergo-Mainline/pipewire`、
  `Evergo-Mainline/snapshot-video-scale`；网络受限时可用 `LIBCAMERA_SRC` / `PIPEWIRE_SRC` /
  `SNAPSHOT_SCALE_SRC` 指向本地树，或删除 `out/src/camera/<repo>` 重试。
- **磁盘不足**：libcamera meson 构建会在 rootfs 的 `/tmp/evergo-camera` 展开源码和对象文件，结束后自动清理；
  根分区需留出足够余量。

更多相机调试见 [camera/TOOLS.md](camera/TOOLS.md) 与 [camera/HANDOFF.md](camera/HANDOFF.md)。

---

## 构建类

### `The source tree is not clean`（`O=out` 内置编译）

**原因**：源码树里残留 `include/config`、`include/generated` 等。

**解法**：`O=out` 时把这些残留删掉再编。

---

### `modprobe: FATAL: Module f2fs not found`（CI）

**原因**：Azure runner 内核没有 f2fs。

**解法**：同上，改用 `mke2fs -d`。

---

### `failed to commit transaction (not enough free disk space)`

**原因**：`pacman` 的 `CheckSpace` 会去 stat 缓存目录的挂载点，而普通目录 chroot 不是挂载点。

**解法**：构建时 `sed -i 's/^CheckSpace/#CheckSpace/'`。

---

### Ubuntu/Debian 的 apt 签名校验失败

**症状**：

```
At least one invalid signature was encountered.
```

**原因**（两种）：

1. 宿主机的 `debian-archive-keyring` **太旧**（比如 2023 版签不了 trixie）
2. 走了 HTTP 代理，代理 **MITM 改写**了 `InRelease`

**解法**：

- 换成最新的 keyring（从镜像站拉 `debian-archive-keyring_2025.1_all.deb`，`dpkg-deb -x` 取出 `.gpg`）
- **国内镜像不要走代理**，直连

---

### Fedora 在 CI 里 `rpmdb missing`

**症状**：

```
!! rpmdb missing at /usr/lib/sysimage/rpm
```

**原因**：Ubuntu 的 `rpm` 默认 `%_dbpath=~/.rpmdb`（rootless），dnf `--installroot` 时数据库位置取决于 `$HOME`：

| 场景 | `$HOME` | 实际落点 |
|:---|:---|:---|
| 本地 `bash build.sh` | `/root` | `$R/root/.rpmdb` ✅ |
| CI `sudo -E` | `/home/runner` | `$R/home/runner/.rpmdb` ❌ |

**解法**：不要假设路径，用 `find "$R" -name .rpmdb` 搜出来再搬。

---

### `rm -rf` 把宿主 `/sys` 删了

**原因**：`out/work/rootfs` 下有残留 bind mount，`rm -rf` 会穿过去。

**解法**：删除前先 `umount`，并检查 `/proc/self/mountinfo`。

---

### `sleep: not found` 刷屏

**原因**：initramfs 里的 busybox 缺少 applet 软链接。

**解法**：`delay()` 分层回退 —— 有 `sleep` 用 `sleep`，没有用 `usleep`，再没有就轮询 `/proc/uptime`。这样无论哪种 busybox 都不会刷屏或空转。

---

## 内核类

### 上游 `main` 编出来的内核能启动吗？

**现在能。** 当前锁定的是 `master` 上的 `805764287e7b`（`cb9ba2ee` + 6 个 WMT/gen4m 提交），实测能启动，Wi-Fi 可用。

历史上作者重写过 `main`：早期 `main`（9c62af69）能编译但循环重启，所以 `build.sh` 一直按 SHA 锁定而不是跟分支。这条经验保留：**不要改成跟分支构建**。

---

### 上游旧树是残缺的（`config/port` 已不需要）

早期的上游树缺 3 个 dt-bindings 头文件，还引用了不存在的头：

- 缺 `dt-bindings/pinctrl/mediatek,mt6833-pinfunc.h`
- 缺 `dt-bindings/power/mediatek,mt6833-power.h`
- 引用不存在的 `gce/mediatek,mt6833-gce.h`、`memory/mt6833-larb-port.h`、`reset/mediatek,mt6833-resets.h`

**当时的解法**：6 个文件 vendor 到 `config/port/`，构建前覆盖。

**现在**：pinned 树 `805764287e7b` 是完整的，那 3 个头文件与树里完全一致，所以 `config/port` 已整个删除。注意其中 3 个 DTS 是 **pre-WiFi** 旧版本，再覆盖回去会删掉 consys/wifi/btif 节点，不要恢复这套逻辑。

---

### 开机看不到小企鹅 🐧

**原因**（两层）：

1. 内核确实画了 logo（`CONFIG_LOGO=y` + `LOGO_LINUX_CLUT224=y`）
2. 但 **init 往控制台打了十几行日志**，把 logo 滚出了屏幕

**解法**：`log()` 只写文件，不写控制台。

> ⚠️ 别去掉 `fbcon=nodefer` —— 实测去掉后内核根本到不了用户态。

---

### `f2fs: Unknown parameter 'offset'`

**原因**：`mount -o loop,offset=` 不支持 f2fs。

**解法**：先 `losetup -o <offset> /dev/loop0 /dev/sdc`，再 `mount /dev/loop0`。

---

## 打包 / 部署类

### 大 rootfs 镜像怎么传给设备

Release 中的 `rootfs-*.simg` 是 Android sparse 镜像，`rootfs-*.img.gz` 是 gzip 原始镜像；
双系统部署请用 TWRP/adb 或 SSH 把镜像写入 `ubuntu` 分区（`/dev/sdc60`），不要用
`fastboot flash userdata`（那是旧单系统做法）。完整命令与流式写入示例见
[DUAL-BOOT.md](DUAL-BOOT.md) 的「写入 Ubuntu rootfs」章节。

- 设备端 TWRP 缺少 `gzip`/`resize2fs`/`e2fsck` 时，可在宿主机解压后用 adb 流式写入，或写完后在
  临时 Linux 救援环境执行 `e2fsck -fy` + `resize2fs`（不要在挂载状态下操作）；
- 首次启动 initramfs 也会自动完成扩容，因此写完 raw 镜像后不手动 `resize2fs` 也可启动。

---

## 历史方案（已退役）

| 方案 | 结果 |
|:---|:---|
| f2fs 离线扩容（`resize.f2fs`） | ❌ 永久卡死 + 损坏文件系统 |
| f2fs 在线扩容（内核 ioctl） | ❌ 内核只实现缩小 |
| 100 GiB 整镜像 | ✅ 能构建，但产物过大，违背「小镜像」原则 |
| LK 单系统 `boot.img` + AVB footer | 已随当前 UEFI 外部 DTB 启动链退役 |
| 旧 LK initramfs（固定 loop0 偏移） | 已改为优先 `/dev/sdc60` + 旧 loop0 回退 |

当前方案：**约 4.7 MB 手写 busybox initramfs + ext4 rootfs（`LABEL=evergo`）+ `resize2fs` + UEFI 外部 DTB**。

---

<div align="center">

遇到这里没写的问题，欢迎提 Issue 并附上**屏幕照片**和 `dmesg`。

</div>

## snap 安装报错 “cannot mount squashfs image … bad superblock”

这是内核缺 squashfs 解压算法，不是镜像坏了。`snapd` 下载的 snap 用 xz/zstd 压缩，
如果内核只开了 `CONFIG_SQUASHFS_ZLIB`，`snap install` 会在挂载阶段失败，`dmesg` 里能看到：

```
Filesystem uses "zstd" compression. This is not supported
```

修复（构建镜像时）是在 `config/evergo.config` 里打开：

```
CONFIG_SQUASHFS_ZLIB=y
CONFIG_SQUASHFS_XZ=y
CONFIG_SQUASHFS_ZSTD=y
CONFIG_SQUASHFS_LZ4=y
CONFIG_SQUASHFS_LZO=y
```

然后重新构建内核。`build.sh` 会在 `make olddefconfig` 之后检查这几项，缺了直接报错退出；
CI 的 kernel job 也会在构建完成后校验，防止再退回只有 ZLIB 的配置。
验证：

```bash
mount -t squashfs -o loop test-xz.sq /mnt && echo ok
snap install snap-store
```

