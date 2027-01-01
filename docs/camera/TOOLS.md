# 🧰 相机调试与真机验证

> 设备端以 `root` 运行（SSH `root@169.254.42.1`，密码 `evergo`；系统起不来时可用 initramfs dropbear：
> `ssh -p 2222 root@169.254.42.1`）。
> 构建与安装见 [BUILDING.md](../BUILDING.md)；相机当前实现与发行版构建集成见 [HANDOFF.md](HANDOFF.md)。

## 1. 内核构建与部署（当前）

```sh
cd /home/local/linux
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"$(nproc)" dtbs
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j"$(nproc)" Image
```

- 当前启动链通过 UEFI 从 ESP 的 `/linux/Image` 与外部 `/linux/evergo.dtb` 启动：
  两份都更新，不能只换 `Image`（外部 DTB 由 UEFI 合并 LK 的 `/memory`、`/reserved-memory` 与 `/chosen/evergo,lcm`）。
- 设备上挂载 ESP（`/dev/sdc61` → `/mnt/esp`）后替换 `linux/Image`、`linux/evergo.dtb` 并 `sync`；
  分区名以 `lsblk`/`blkid` 为准。
- 旧 `mt6833-port/pack_bNNN.py`、COM24 串口和 `build_boot.py` 流程只作历史资料，不再用于当前验证。

## 2. 三摄真机验证

先停止桌面 PipeWire 对 `/dev/video0` 的占用（把 `evergo` 换成当前桌面用户名，可用 `loginctl list-sessions` 查）：

```sh
systemctl --user -M evergo@.host mask --runtime --now wireplumber.service pipewire.service pipewire.socket
pkill -x softisp_ipa_pro 2>/dev/null || true
fuser -k /dev/video0 2>/dev/null || true
```

等待 1 秒后逐个测试（`libcamerasrc` 由 libcamera 0.8 + Evergo SPA 提供）：

| 相机 | `camera-name` | setup mbus | 建议测试尺寸 |
|:---|:---|:---:|:---|
| 主摄 S5KJN1 | `/base/soc/i2c@11d21000/camera@10` | `0x3002` | `1080x1916`（1920x1080@60 模式）或 `1152x1536` |
| 超广 IMX355 | `/base/soc/i2c@11d22000/camera@1a` | `0x3014` | `1152x1536`（4:3 全视野） |
| 前摄 OV16A1Q | `/base/soc/i2c@11d22000/camera@10` | `0x3001` | `1152x1536`（传感器上限 30 fps） |

```sh
# 以主摄为例；30 帧左右应正常完成，无断言、无 Oops
gst-launch-1.0 libcamerasrc camera-name="/base/soc/i2c@11d21000/camera@10" \
    ! video/x-raw,width=1080,height=1916 ! fakesink
```

检查：

```sh
dmesg | grep -E 'seninf|camsv|s5kjn1|imx355|ov16a1q'
v4l2-ctl --list-devices
v4l2-ctl -d /dev/video0 --list-formats
gst-device-monitor-1.0 Video
```

- 成功时 `dmesg` 会有三颗传感器的 probe 与 `mtk-camsv-isp30 1a092000.camsv: setup: mbus=...`；
  `camsv` 中断计数递增、无持续 `IMGO_ERR`、无 `Bad page map`。
- 主摄 1080p60 模式必须请求竖版 `1080x1916`；`1920x1080`/`1080x1920` 会因 debayer 2px 边框退回 4080 模式。
- 测试完恢复桌面服务（用户名同上）：

```sh
systemctl --user -M evergo@.host unmask --runtime wireplumber.service pipewire.service pipewire.socket
systemctl --user -M evergo@.host start wireplumber.service pipewire.service
```

> 若之前用 `pkill -f gst-launch` 杀过进程，可能把 SPA 卡死；重启 PipeWire 后再测。
> 用 `pkill -x` 精确匹配，`pkill -f softisp_ipa_pro` 在某些 shell 下会连 SSH 自身一起杀掉。

## 3. GNOME Snapshot / 用户态检查

- 新镜像由 `build.sh` 复制 `config/camera/`，Ubuntu desktop 默认 `CAMERA_USERLAND=auto` 自动构建
  libcamera 0.8 + `evergo-rotation` SPA + Snapshot helper（见
  [HANDOFF.md §5](HANDOFF.md#发行版镜像构建集成已实现)）。
- 手工确认已部署：`/etc/libcamera/configuration.yaml`（含 `software_isp.mode: gpu`）、
  `/etc/udev/rules.d/70-dma-heap-video.rules` 与用户 `video`/uaccess 权限、
  `/usr/share/libcamera/ipa/softisp/s5kjn1.yaml`、`libcamera.so.0.7 -> libcamera.so.0.8.0`。
  `configuration.yaml` 已负责 GPU 模式，不需要单独的 PipeWire GPU drop-in。
- Snapshot 通过 `/usr/local/share/dbus-1/services/org.gnome.Snapshot.service` 覆盖启动（`LD_PRELOAD` +
  `GSK_RENDERER=gl`）。
- 启动 `gtk-launch org.gnome.Snapshot`，检查预览、拍照和三摄切换；`pw-dump | grep -i libcamera` 应能看到相机节点。
- 若 Snapshot 卡顿但 `gst-launch`/SSH 正常，检查 `GSK_RENDERER` 是否被设为 `cairo`：
  桌面会话应为 GL（`GSK_RENDERER=gl`），`cairo` 会让预览走软件渲染。
- 修改 `libcamera.so.0.8.0` / `libspa-libcamera.so` 后必须重启 PipeWire/WirePlumber（必要时 `reset-failed` 后再 start），
  否则加载的还是旧库；部署 .so 后记得 `sync`。

## 4. 调试工具与 debugfs

仓库内 `tools/camera/` 提供静态 aarch64 工具（`make` 交叉编译，见目录内 README）：

| 工具 | 用途 |
|:---|:---|
| `camcap /dev/video0` | 最小 V4L2 MMAP 采集，验证帧是否真正写入内存 |
| `camgraph /dev/media0` | 打印 media controller 拓扑与 link 状态 |
| `campeek <phys> [count] [stride]` | 通过 `/dev/mem` 读物理寄存器 |
| `campoke <phys> <val>` | 写物理寄存器（**只用于已知安全的调试，勿在流式时乱写**） |
| `camdump <phys> <len> > out.bin` | 导出寄存器窗口，与 Android stock dump 差分 |
| `caminfo` / `camprobe` | 早期 CAM_A 调试工具（历史路线，当前 CAMSV 方案不需要） |

内核 debugfs（CAMSV 路径）：

- `/sys/kernel/debug/mtk-camsv/regs`（只读）：MODULE_EN/FMT_SEL/INT_EN/INT_STATUS/PAK/TG/IMGO、`scratch_dma`、`cq_base_804` 等。
- `/sys/kernel/debug/mtk-camsv/win`（只写）：临时覆盖 IMGO 窗口（例如测试时缩小窗口）。
- `/sys/kernel/debug/mtk-camsv/poke`、`peek`：CAMSV 寄存器/缓冲调试。
- `/sys/kernel/debug/mtk-camsv/iovachk`、`physpeek`：IOVA→PA 与物理内存小窗口查看。
- `/sys/kernel/debug/mtk-seninf/csi2`、`dump`、`stream`、`muxfix`、`poke`：SENINF/CSI2 状态与调试。

日志：

```sh
# 最近一次异常启动的 ramoops
cat /var/lib/systemd/pstore/console-ramoops-0
# 从 expdb 读 LK/GZ 日志（不含内核日志）
/home/local/evergo-distro-builder/scripts/read-expdb.sh
```

## 5. 安全注意事项

- 不要在 streaming 中并发通过 debugfs 读 sensor 寄存器（曾触发内核 oops）。
- 不要读未上电的 PHY/时钟寄存器（`clk_summary`、整窗 `mtk-seninf/dump`、ANA 窗口读改写会导致整机静默挂死）。
- 不要运行时 unbind `imx355` 等相机 subdev（会触发 kernel Oops）。
- 不要碰 CAMSV `0x0428` 或再次映射 IOVA 0（旧 IOVA fault 已由 0x0804 scratch 页修复）。
- 测试直接 V4L2 前先停 PipeWire，避免 `/dev/video0` 被占用；优先通过驱动内启动序列配置，避免零散 poke 状态机。
