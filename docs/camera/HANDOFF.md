# 📷 相机交接与现状（MT6833 / evergo）

> 设备：Xiaomi Redmi Note 11 5G（`evergo`，MT6833P）
> 更新：2027-01-01
> 本文合并并重写了内核仓库的 `HANDOFF-camera.md`（2026-12-05）与 `HANDOFF-2026-12-09.md`，删除已废弃的
> CAM_A/CQ、厂商 ISP6S 路线与旧 bring-up 打包流程；当前状态以本页为准。历史调研资料见
> [MATERIALS.md](MATERIALS.md)。

## 1. 当前状态

内核 `camera-clean` 已支持三颗相机，分时复用同一个 CAMSV3 采集引擎，三颗均在真机验证过出图：

| 相机 | 传感器 | 内核/出流 | 典型模式 |
|:---|:---|:---:|:---|
| 主摄 | 三星 S5KJN1 50 MP | ✅ | 4080x3072@30 全幅；1920x1080@60（4x bin/skip） |
| 超广角 | 索尼 IMX355 8 MP | ✅ | 3280x2464 全尺寸；1640x1232 模式 |
| 前摄 | 豪威 OV16A1Q 16 MP | ✅ | 2304x1728@30（2x2 bin） |

数据通路：

```text
S5KJN1  (i2c2 0x10, SENINF inst2 / PHY port1) ┐
IMX355  (i2c4 0x1a, SENINF inst4 / PHY port2) ├─→ CAMMUX5 → CAMSV3 (0x1a092000) → /dev/video0
OV16A1Q (i2c4 0x10, SENINF inst0 / PHY port0) ┘        → libcamera soft IPA → PipeWire → GNOME Snapshot
```

| 图层 | 状态 | 说明 |
|:---|:---:|:---|
| 内核驱动 / DTS | ✅ | SENINF、CAMSV30、CAMRAW、WL2866D、DW9768、S5KJN1、IMX355、OV16A1Q；见 §2、§3 |
| libcamera 0.8（`evergo-cam`） | ✅ | soft IPA/GPU debayer、旋转与格式修正；由 `scripts/camera-userland.sh` 按固定 SHA 构建并替换发行版 0.7（保留 0.7 SONAME 兼容链接） |
| PipeWire SPA（`evergo-rotation`） | ✅ | 修正旋转后的尺寸枚举、主摄 1080p60 优选与帧率上限；由 `scripts/camera-userland.sh` 编译并替换 `libspa-libcamera.so` |
| GNOME Snapshot | 🟡 | 预览/拍照已验证；helper 与 D-Bus 覆盖已纳入构建；录像画质、卡顿与切换仍有优化空间 |
| 发行版构建集成 | ✅ | 内核 pin/配置断言/DTB 检查、`config/camera` 与用户态构建已接入 `build.sh`；干净镜像三摄回归待做，见 §5 |

## 2. 硬件与设备树

| 项 | 主摄 S5KJN1 | 超广角 IMX355 | 前摄 OV16A1Q |
|:---|:---|:---|:---|
| I2C | `i2c@11d21000`（i2c2），0x10 | `i2c@11d22000`（i2c4），0x1a | `i2c@11d22000`（i2c4），0x10 |
| MCLK | 24 MHz，`camtg` → CMMCLK0 | 24 MHz，`camtg3` → CMMCLK2（GPIO51） | 24 MHz，`camtg4` → CMMCLK3（GPIO52） |
| Reset | GPIO54（低有效） | GPIO58（低有效） | GPIO60（低有效） |
| 供电 | WL2866D AVDD1/DVDD1 + MT6359 vcamio | WL2866D AVDD2/DVDD2 + MT6359 vcamio | WL2866D AVDD2/DVDD2 + MT6359 vcamio（与超广角共用） |
| 朝向 | `orientation = <1>`（后置） | `orientation = <1>`（后置） | `orientation = <0>`（前置） |
| 旋转 | `V4L2_CID_CAMERA_SENSOR_ROTATION = 90` | 同左 | 同左 |
| 对焦 | DW9768 VCM（i2c2 0x0c，`lens-focus`） | 无 | 无 |
| Link freq | 700 MHz | 360 MHz | 378 MHz |

- 三颗均走 4-lane MIPI CSI-2，SENINF 按 DTS 媒体链路自动选当前开流的输入（`mtk_seninf_linked_input()`），
  并在关闭时使用开流时记录的 `stream_input`，避免 link 被拆后关错相机。
- 每颗相机有自己的 SENINF 实例、CSI2 接收器与 D-PHY 模拟窗口（`0x11c80000 + 0x4000 * port`）。
  端口 0 从主摄让给前摄，主摄迁到端口 1；寄存器见 [REGISTERS.md](REGISTERS.md)。
- 三颗共用 CAMSV3（`0x1a092000`，`cammux5`）；CAMMUX 的 `0x0404` 是一个 32 位字，4 个字节分别对应
  cammux4..7，cammux5 按字节读改写指向当前 mux。

## 3. 内核配置与提交地图

当前相机验证分支为 `~/linux` 的 `camera-clean` 。与相机直接相关的配置：

```text
CONFIG_MTK_SENINF=y
CONFIG_MTK_CAMSV30=y
CONFIG_MTK_CAMRAW=y
CONFIG_VIDEO_S5KJN1=y
CONFIG_VIDEO_IMX355=y
CONFIG_VIDEO_OV16A1Q=y
CONFIG_VIDEO_DW9768=y
CONFIG_REGULATOR_WL2866D=y
CONFIG_DMABUF_HEAPS_SYSTEM=y
CONFIG_DMABUF_HEAPS_CMA=y
# CONFIG_VIDEO_MTK_SENINF is not set   ← 实验驱动，勿开
# CONFIG_MTK_CAMERA_ISP_RAW_SUPPORT is not set   ← 厂商 ISP6S，勿开
```

`build.sh` 在 `olddefconfig` 后会断言以上 10 个符号均为 `=y`，并拒绝
`CONFIG_VIDEO_MTK_SENINF=[ym]` 和 `CONFIG_MTK_CAMERA_ISP_RAW_SUPPORT=[ym]`。

> 厂商 ISP6S（`cam1_legacy@1a030000` / `CONFIG_MTK_CAMERA_ISP_RAW_SUPPORT`）与主线 CAMRAW/CAMSV
> 抢寄存器与 IOMMU，已弃用；请勿与主线路径同时启用。

`camera-clean` 中的主要相机提交（按主题）：

| 主题 | 提交 |
|:---|:---|
| 电源 / SMI / IOMMU / PHY / 稳压 | `b0714e5bb` pmdomain、`875807dd2` M4U、`b189d5715` TLB flush + larb ID、`4b43a741c` SMI、`272877b77` PWM、`9db324a00` WL2866D、`afc7bf555` D-PHY |
| ISP3.0 / SENINF / CAMSV | `837e88837`、`7e8525512`、`075bdec50`、`19c633fc3`、`414a07d0a`、`0bbef1be7`、`da3159c4c` |
| 传感器与 DTS | `bdf4238e6`、`5786e3d01`、`522f8c399`（S5KJN1 1080p60）、`be9a9268f`（IMX355）、`20f4b1b7d`（OV16A1Q）、`7fb48ad40`/`bc3d2ce2b`（相机栈 DTS）、`9875aa251`（配置） |

## 4. 关键事实与踩坑（不要重新推导）

1. **8-bit 通路是三摄软 ISP 正常工作的前提。** 三颗传感器都只声明 8-bit Bayer mbus 格式；
   CAMSV 8-bit 打包必须是 `PAK=0x48`、`FMT_SEL=0`（`fmt_to_sparams()` 按协商格式写 0x014/0x04c）。
   10-bit 通路会让 CAMSV 输出 `RAW10 << 6` 的 16-bit 样本，libcamera 的 10-bit 统计直方图越界
   （`statsBGGR10Line0`）或画面错误。不要恢复旧的占位值 `PAK=0x7` 或停放旧 golden 的 `0x6/0x1`。
2. **IMGO 几何：**
   - `XSIZE = width * w_factor - 1`（像素数-1，不是 stride-1；1640 宽时 stride=1648、XSIZE 必须是 1639）；
   - `STRIDE = sparams.imgo_stride | bpl`，`bpl = ALIGN(DIV_ROUND_UP(width * bpp, 8), 16)`；
   - `sizeimage = bpl * height + SZ_4K`（尾部 4 KiB 留白吸收 CAMSV 16 字节突发尾巴）；
   - 输出尺寸必须满足 debayer 的 64 像素对齐（`width % 64 == 0`），并且不要向应用暴露过小尺寸
     （小于 `1152x1536` 的旧测试曾让 IMGO_EN=0/base=0 半初始化，造成内存破坏；> `1152x1536` 已验证）。
3. **vendor-exact CAMSV 回放表不是全部。** 回放后必须按协商格式覆写 `0x014`/`0x04c` 与
   `0x0168`（`(w * w_factor) << 16 | (h + 1)`）；`FBC_IMGO_CTL1 (0x0a00)` 的 `0x8c00 → 0x0c00`
   切换必须在第一次 `PASS1_DON` 后由 IRQ 做一次，不能提前写或写 0（会 IMGO_ERR 风暴）。
4. **SENINF 格式必须逐 pad 传播。** `seninf_set_fmt()` 要按 source pad 逐个写入协商后的 mbus，
   否则 source 全是默认格式，出现 `enum_fmt: mbus=...` 与 video 格式不匹配，pipeline 无法启动。
5. **SENINF/CAMMUX 路由：**
   - TOP mux `0x0010` 按字节读改写（第 `mux_id` 字节 ← `seninf_id`）；CAMMUX `0x0400`/`0x0404` 每字节一个
     cammux（字索引 `k/4`、字节 `k%4`）；`0x0410` 只置 `BIT(0)|BIT(k)`；
   - 不要清零 mux1 块（`0x1d00`）；PHY 端口选择 `0x60 + 4*port` 是互斥单点置位，不要保留 golden 里的 `{0x064,1}`；
   - 三摄的 `mt6833_cams[]` 表记录 seninf_id / phy_port / CSI2/PHY 值与 mux 窗口，新增相机先对照 stock dump。
6. **CAMSV 停流竞态：** IRQ 入口 `!streaming` 守卫必须**先回写清 `CAMSV_INT_STATUS` 再返回**，
   不要去屏蔽 `INT_EN`（启动窗口早到的 VSYNC 会被误伤，整流零中断）；否则中断线拉高会无限重入、整机硬死。
7. **CQ/frame-header DMA（0x0804）必须给长期有效的 coherent scratch 页。**
   即便 `0x0800` CQ_EN=0，硬件每帧仍向 `0x0804` 指向的地址写 0x00/0x30 状态字；未初始化会让 IOVA 0
   每帧报写 fault（旧 `iova=0x12`）。现在 probe 时分配 4 KiB scratch 并写绝对偏移 `0x0804`，stop/remove
   前不能释放。**不要通过映射 IOVA 0 或写 `0x0428` 绕过**（曾造成内存破坏/133k fault/s）。
8. **IOMMU TLB flush：** MT6833 相机 IOMMU 没有 bclk/独立 power-domain，runtime_status 可能永远 suspended；
   `mtk_iommu_tlb_flush_range_sync()` 不能因 `pm_runtime_get_if_in_use() <= 0` 跳过 flush，否则 IOVA 复用
   写到旧页面。larb 编号按 vendor `TF_LARB` 编码 `(comm << 2) | sub`；CAMSV3 的 iommus 指向 larb13 port6
   （`<&iommu 0x1a6>`）。
9. **朝向/旋转：** 主摄/超广 `orientation=<1>`（后置），前摄 `orientation=<0>`；三颗都声明 rotation=90。
   缺少 DT orientation 时不生成 `V4L2_CID_CAMERA_ORIENTATION`，libcamera 报无 location，GNOME Snapshot 会把
   它当成非后置而水平镜像预览。旋转在 libcamera `DebayerEGL`/`DebayerCpu` 与 SPA 插件中处理；
   **不要改传感器 HFLIP/VFLIP**，libcamera configure 会重置它们。
10. **用户态链路要求：**
    - libcamera 需要 Evergo 的 0.8 分支（`~/libcamera-evergo`，`evergo-cam`）；直接使用 Ubuntu 自带的 0.7
      没有软件 ISP/正确旋转。发行版构建由 `scripts/camera-userland.sh` 构建 0.8 并替换系统 0.7；
      0.7 可临时用 `/etc/libcamera/configuration.yaml` 给 `mtk-seninf` 打开 `software_isp: true`，
      但完整功能仍需 0.8。
    - PipeWire 需要 `~/pw-clone` 的 `evergo-rotation` 分支编译出的 `libspa-libcamera.so`，否则旋转后尺寸枚举
      会请求横向尺寸导致裁切/重复；发行版构建会编译并覆盖发行版自带的 SPA 插件。
    - `/etc/libcamera/configuration.yaml` 已设置 `software_isp.mode: gpu`（等价于设置
      `LIBCAMERA_SOFTISP_MODE=gpu`，DebayerEGL），避免 EGL 线程断言，且主摄可跑满 1080p60；EGL
      不可用时自动回退 CPU。无需再单独放 PipeWire `50-softisp-gpu.conf` drop-in。
    - `/dev/dma_heap/system` 必须对桌面用户可写：`/etc/udev/rules.d/70-dma-heap-video.rules`
      `SUBSYSTEM=="dma_heap", GROUP="video", MODE="0660", TAG+="uaccess"`；桌面用户需在 `video` 组
      （`/dev/media0`、`/dev/video0` 同理）。否则 soft IPA 报 `EACCES` 被禁用，应用无图。
    - `GSK_RENDERER=cairo` 会让 Snapshot 预览用软件渲染拖慢；`config/camera` 的 D-Bus service 覆盖已设
      `GSK_RENDERER=gl` 并通过 `LD_PRELOAD` 加载 `snapshot-video-scale` helper。
11. **已废弃，勿重复：** 厂商 ISP6S `cam1_legacy` + CAM_A CQ（8152 项 golden 回放、CQ 描述符编码、
    `camraw`/`ispd` 实验）、`CONFIG_VIDEO_MTK_SENINF` 实验壳、COM24 串口 + `pack_bNNN.py` 旧打包流程均已
    不再使用；`/dev/camera-isp` 不再出现在当前方案中。S5KJN1 除 4080x3072/8160x6144 外，现在已有
    1920x1080@60 模式（`522f8c399`）。
12. **运行时注意：**
    - 不要在流式期间读未上电的 PHY/时钟寄存器（`clk_summary`、`mtk-seninf/dump` 整窗、ANA 读改写会整机静默挂死）；
    - 不要运行时 unbind 相机 subdev（`imx355` 会触发 kernel Oops）；
    - 直接测 `/dev/video0` 前先停 PipeWire 并清掉残留 `softisp_ipa_pro`；用精确进程名 `pkill -x softisp_ipa_pro`，
      `pkill -f` 可能杀掉自己的 SSH 命令。

## 5. 构建、部署与发行版集成

### 当前启动/部署方式

- 内核改动后先 `make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- dtbs`，再 `make ... Image`；
  UEFI 启动链从 ESP 的 `/linux/Image` 与 `/linux/evergo.dtb` 加载（外部 DTB 由 UEFI 合并 LK 内存/预留区/面板名）。
  `build.sh` 现在直接输出 `out/Image`、`out/evergo.dtb` 与 `out/esp/linux/`（`ESP=1` 或
  `ESP_ONLY=1` 还会生成 1 GiB FAT32/4096B 扇区的 `out/esp.img`/`esp.img.gz`；`UEFI_ONLY=1` 时
  还会编译 `evergo-uefi-port` 并打包 `out/boot-uefi.img`）；部署到设备 ESP 时两份内核文件都要更新，
  不能只换 Image（整写 `esp.img` 会同时更新 UniXNU 配置）；具体部署见 [DUAL-BOOT.md](../DUAL-BOOT.md) 与 [BUILDING.md](../BUILDING.md)。
- 旧 LK 单系统 `boot.img` 构建路径已从仓库退役；不要用旧的 `mt6833-port/pack_bNNN.py` 流程。

### 发行版镜像构建集成（已实现）

相机内核与用户态已经纳入 `evergo-distro-builder` 的可复现构建（`build.sh` + `scripts/camera-userland.sh`）：

1. **内核**：`build.sh` 默认 pin `KERNEL_COMMIT=e0ba36305cc980f15a7c31db4642a36c65102974`（`camera-clean`
   三摄版本）；`config/evergo.config` 已同步 §3 的全部相机配置并关闭厂商 ISP6S；`olddefconfig` 后强制
   断言 10 个相机符号为 `=y`、禁止 `VIDEO_MTK_SENINF` / `MTK_CAMERA_ISP_RAW_SUPPORT` 为 `y/m`；
   `dtbs` 后检查 DTB 含 `s5kjn1`、`imx355`、`ov16a1q` 节点。
2. **静态配置**（`config/camera/`，所有发行版镜像都会复制）：
   - `/etc/libcamera/configuration.yaml`：对 `mtk-seninf` 强制 `software_isp: true`，
     `software_isp.mode: gpu`、`threads: 6`；
   - `/etc/udev/rules.d/70-dma-heap-video.rules`：
     `SUBSYSTEM=="dma_heap", GROUP="video", MODE="0660", TAG+="uaccess"`（`/dev/media*`、`/dev/video*`
     走发行版默认 uaccess 规则）；
   - `/usr/local/share/dbus-1/services/org.gnome.Snapshot.service`：以
     `LD_PRELOAD=/usr/local/lib/libsnapshot-video-scale.so GSK_RENDERER=gl` 启动 Snapshot（覆盖
     `/usr/share/dbus-1/services/org.gnome.Snapshot.service`）。
3. **用户态构建**（`CAMERA_USERLAND=auto`，默认仅在 `DISTRO=ubuntu` + `EDITION=desktop` 启用）：
   `scripts/camera-userland.sh` 在 rootfs chroot 内用 qemu-user 安装构建/运行包并编译安装：
   - **libcamera 0.8**：固定 `Evergo-Mainline/libcamera` 提交
     `43a31f96eb257726bde5111faa879303cff1d610`，用 meson 只构建 `simple` pipeline + `softisp` IPA，
     安装 `libcamera.so.0.8.0`、`libcamera-base.so.0.8.0`、`libcamera/ipa/ipa_softisp.so` + `.sign`、
     `/usr/share/libcamera/ipa/softisp/s5kjn1.yaml`（注意路径是 `softisp/`，不是旧文档的 `simple/`）；
     删除 Ubuntu 自带 `libcamera*.so.0.7.0`，建立 `libcamera.so.0.7 -> libcamera.so.0.8.0`、
     `libcamera-base.so.0.7 -> libcamera-base.so.0.8.0` 兼容链接。Evergo 0.8 保留旧
     `generateConfiguration(Span<>)` 符号；已验证 Ubuntu 26.04 的 GStreamer 插件与系统 SPA 插件所需的
     0.7 符号全部存在于 0.8；
   - **PipeWire SPA**：固定 `Evergo-Mainline/pipewire` 提交
     `3654999b1b8247b97648f8e37a5708edef5f4c6d`，只复制 `spa/include` 与 `spa/plugins/libcamera`
     并编译其四个源文件，把 `libspa-libcamera.so` 安装到
     `/usr/lib/aarch64-linux-gnu/spa-0.2/libcamera/`；
   - **Snapshot helper**：固定 `Evergo-Mainline/snapshot-video-scale` 提交
     `b099947c3cd4228c565b529e8b301c157cdbaac5`，编译安装
     `/usr/local/lib/libsnapshot-video-scale.so`；
   - 开发时可用 `LIBCAMERA_SRC` / `PIPEWIRE_SRC` / `SNAPSHOT_SCALE_SRC` 指向本地工作树；
     脚本结束前校验配置、tuning、IPA 签名、SPA、helper 以及关键 `.so` 的 `ldd` 无 `not found`，
     并清理 `/tmp/evergo-camera` 与临时 qemu。
   - `CAMERA_USERLAND=on|off` 可强制开启/关闭；其他发行版/精简版默认只装内核与静态配置。
4. **部署后注意**：替换 `.so` 后重启 PipeWire/WirePlumber；修改 udev 后
   `udevadm control --reload && udevadm trigger` 并重新登录刷新 uaccess ACL。验证机若还是手工部署的旧
   rootfs（系统 libcamera 0.7、无 `/etc/libcamera/configuration.yaml`、`/dev/dma_heap/system` 为
   `root:root 0600`），需要重新刷入用新 `build.sh` 生成的镜像；旧镜像不会自动更新。

## 6. 验证判据

详见 [TOOLS.md](TOOLS.md)。快速检查：

```sh
dmesg | grep -E 'seninf|camsv|s5kjn1|imx355|ov16a1q'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats
```

- dmesg 应出现三颗传感器 probe、`mtk-camsv-isp30 1a092000.camsv: setup: mbus=...`，且无持续
  `IMGO_ERR`/`Bad page map`；`setup` 的 mbus 预期为主摄 `0x3002`、超广 `0x3014`、前摄 `0x3001`（8-bit）。
- `gst-launch-1.0 libcamerasrc camera-name=... ! video/x-raw ! fakesink` 三摄各应稳定出帧；
  `camera-name` 为主摄 `/base/soc/i2c@11d21000/camera@10`、超广 `/base/soc/i2c@11d22000/camera@1a`、
  前摄 `/base/soc/i2c@11d22000/camera@10`（以 `gst-device-monitor-1.0 Video` 当前枚举为准）。
- libcamera 日志中应看到 `Setup mbus=...`、`Configuring streams`、`PASS1_DON`；用 Snapshot 检查三摄预览/切换。

## 7. 遗留问题

- **干净镜像回归**：发行版构建已接入（见 §5）；下一步在干净镜像上回归三摄预览/拍照/录像/切换。
- **录像/切换**：预览可用，但录像画质/卡顿与相机切换稳定性仍需打磨（包括 PipeWire/Portal 重开、Snapshot 尺寸）。
- **自动对焦/标定**：主摄 DW9768 VCM 驱动与 DTS 已接入，但 libcamera CDAF、校准（AF/闪光/LSC）仍未完成；
  vendor 的 `s5kjn1sunny_mipi_raw_tuning.so` 为私有格式，不能直接喂给 libcamera，目前只有简单
  `s5kjn1.yaml` tuning。
- **输出尺寸限制**：不要提供 `< 1152x1536` 或非 64 对齐的像素尺寸（见 §4-2），否则可能触发 IMGO_EN=0
  的内存破坏；主摄 1080p60 应请求 `1080x1916`，4:3 相机请求 `1152x1536` 等竖版尺寸。
- **其它摄像头**：微距/辅助传感器未纳入当前 bring-up。

## 8. 资料与工作环境

- 内核：`/home/local/linux`（`camera-clean`）；发行版构建：`/home/local/evergo-distro-builder`
- UEFI 启动链：`/home/local/evergo-uefi-port`；当前 ESP/Image/DTB 见 `docs/KERNEL.md` 与项目记录
- 用户态源码：`/home/local/libcamera-evergo`（`evergo-cam`）、`/home/local/pw-clone`（`evergo-rotation`）、
  `/home/local/snapshot-video-scale`
- 设备：SSH `root@169.254.42.1`（密码 `evergo`）；系统起不来时用 initramfs dropbear `ssh -p 2222 root@169.254.42.1`；
  日志：pstore `/var/lib/systemd/pstore/console-ramoops-0`，expdb 用 `scripts/read-expdb.sh`（只含 LK/GZ，不含内核日志）
- 历史资料：`/home/local/mt6833-port`（非 git 实验台，`dump/archive/android-cam-dumps/`、`dblob.txt`、`camcap2/`、
  `ispcap/`、`hal/`、`ref/` 等），详见 [MATERIALS.md](MATERIALS.md)
- 相关文档：[REGISTERS.md](REGISTERS.md) 寄存器速查、[TOOLS.md](TOOLS.md) 调试与验证流程、
  [MATERIALS.md](MATERIALS.md) 原始资料清单
