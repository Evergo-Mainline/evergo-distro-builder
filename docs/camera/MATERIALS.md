# 📦 相机资料与参考位置

> 大文件不进 git；本页只记录本机工作树、Android 抓取归档和参考资料的路径与用途。
> 当前实现和结论以 [HANDOFF.md](HANDOFF.md) 为准。

## 1. 当前工作树与软件栈

| 路径 | 内容 |
|:---|:---|
| `/home/local/linux` | 内核源码，`camera-clean` 分支；相机驱动与 DTS 在此 |
| `/home/local/evergo-distro-builder` | 发行版 rootfs/打包仓库；相机静态配置 `config/camera/`、用户态构建 `scripts/camera-userland.sh`、`docs/camera/` 与 `tools/camera/` |
| `/home/local/libcamera-evergo` | libcamera 0.8 fork，分支 `evergo-cam`（soft IPA、旋转、S5KJN1/OV16A1Q 支持）；发行版构建固定到 `43a31f96eb257726bde5111faa879303cff1d610` |
| `/home/local/pw-clone` | PipeWire fork，分支 `evergo-rotation`（修改 `libspa-libcamera.so` 尺寸枚举）；发行版构建固定到 `3654999b1b8247b97648f8e37a5708edef5f4c6d` |
| `/home/local/snapshot-video-scale` | GNOME Snapshot 录像缩放/码率 helper；发行版构建固定到 `b099947c3cd4228c565b529e8b301c157cdbaac5` |
| `/home/local/evergo-uefi-port` | UEFI 启动链（外部 DTB 合并、ESP 加载、菜单/Android 槽） |
| `/home/local/mt6833-port` | 非 git 实验台/归档（历史 `pack_*` 已移入 `archive/`；见下） |
| `/home/local/kernel_xiaomi_mt6833` | 小米 4.14 vendor 内核源码（imgsensor、seninf、camera_isp、sensor 表） |
| `/home/local/mt6895-ref`、`/home/local/k50-camera` | MT6895/ISP7.1 参考实现（寄存器偏移不可跨代照抄，仅可参考流程/编码） |
| `/home/local/linux/camera-ref/` | 早期 Android 寄存器快照 bin（SENINF/CAM_A/CAMSV） |

## 2. Android 抓取与厂商资料

| 路径 | 内容 |
|:---|:---|
| `/home/local/mt6833-port/dump/archive/android-cam-dumps/` | stock MIUI 三摄抓取：`seninf_cam0/1/2*.bin`、`ana_stock_*.bin`（当前 SENINF/PHY 表的来源） |
| `/home/local/mt6833-port/dblob.txt` | Android CAM_A（ISP6S）整块寄存器快照（历史） |
| `/home/local/mt6833-port/camcap2/` | CAM_A/CAMSV/SENINF/mux 寄存器快照文本 |
| `/home/local/mt6833-port/ispcap/` | CQ/ISP 会话抓包（`cqs-*`、`isp-*`、`rec-cq-*`） |
| `/home/local/mt6833-port/hal/libcamdrv_isp.so` | vendor 相机 HAL 库 |
| `/home/local/mt6833-port/hal/REVERSE_ENGINEERING.md` | 厂商 HAL 逆向笔记 |
| `/home/local/mt6833-port/ref/ccmx/`、`/home/local/mt6833-port/ref-tree/` | 另一份 MT6833 移植（ccmx200）的 DTS/驱动片段与整树快照 |
| `/home/local/mt6833-port/tools/` | 早期 Alpine rootfs 和打包工具（历史，当前发行版不用） |

## 3. 内核仓库中的相机调研存档

以下文件保留在 `/home/local/linux`，是 bring-up 各阶段的详细记录/资料，**不是当前手册**：

| 文件 | 说明 |
|:---|:---|
| `CAMERA-ULTRAWIDE.md` | IMX355 超广角硬件画像、stock 对比、PHY 窗口实测；部分结论已被后续多摄共存提交更新 |
| `CAMERA-FRONT.md` | 前摄 OV16A1Q 电气事实、8-bit 通路、CAMSV 停流竞态、三摄 b677 验证记录 |
| `CAMERA-CQ.md` | CAM_A CQ 专题；已废弃的 ISP6S 路线调查，仅作历史参考 |
| `CAMERA-KERNEL-PLAN.md`、`CAMERA-ISP-PLAN.md`、`CAMERA-SENINF-PLAN.md` | 早期计划与分析（部分结论已过时） |
| `CAMERA-BRINGUP.md`、`CAMERA-MODEM.md` | 早期硬件拓扑/调研与 modem 资料 |
| `CAMERA-PREVIEW-ROTATION.md` | 旋转/尺寸需求的早期记录（后来由 libcamera/SPA 定制解决） |
| `MAINLINE-WORKLOG.md` | 内核移植总工作日志（未跟踪文档，最新系统/UEFI/相机进度以它和本目录 HANDOFF 为准） |

## 4. 历史文档归档

- 原 `HANDOFF-camera.md`（2026-12-05）与 `HANDOFF-2026-12-09.md` 已合并、删减并更新为本目录
  [HANDOFF.md](HANDOFF.md)，并从内核仓库移除；完整旧文本可在内核仓库 git 历史中查到
  （例如提交 `b9da0f52d docs: record the MT6833 evergo camera bring-up`）。
- 已删除的旧流程不再维护：`D:\evergo\...` / WSL `/root/reposnap` / `/root/memtree` 构建路径、
  `pack_bNNN.py` / COM24 串口流程、Alpine rootfs 工具链、CAM_A/CQ golden 回放脚本。
- 抓取/差分方法概要（若需重新抓取）：在 stock MIUI root 下通过 `/dev/mem` 或 vendor
  `/dev/camera-isp`、`/dev/seninf` mmap 读取寄存器窗口；同一场景连拍三次剔除动态寄存器；
  对比时按物理基址窗口逐字差分。当前主线可直接用 `tools/camera/camdump`、`campeek` 读取运行态。
