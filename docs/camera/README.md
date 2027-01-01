# 📷 相机文档

> 设备：Redmi Note 11 5G（`evergo` / MT6833P）
> 内核：`camera-clean`（SENINF/CAMSV3 + WL2866D + DW9768 + S5KJN1/IMX355/OV16A1Q）

## 当前状态一览

| 环节 | 状态 | 说明 |
|:---|:---:|:---|
| 内核相机栈 | ✅ | 三颗传感器分时复用 CAMSV3（`0x1a092000`，`cammux5`）；见 [HANDOFF.md](HANDOFF.md) |
| 主摄 S5KJN1 | ✅ | 4080x3072@30 全幅；1920x1080@60（4x bin/skip） |
| 超广角 IMX355 | ✅ | 3280x2464 全尺寸；1640x1232 模式 |
| 前摄 OV16A1Q | ✅ | 2304x1728@30；`orientation = <0>`（前置） |
| libcamera soft IPA | 🟡 | 已在 `evergo-cam` 0.8 分支验证；Ubuntu 自带 0.7 需要配置覆盖才能启用 |
| PipeWire / SPA | 🟡 | 需要 `evergo-rotation` 分支的 `libspa-libcamera.so` 以正确枚举竖版尺寸 |
| GNOME Snapshot | 🟡 | 预览/拍照可用；录像卡顿/画质与切换仍有优化项 |
| 发行版镜像集成 | 🚧 | 内核 pin、`config/evergo.config` 与 `rootfs-overlay.tar.gz` 尚未同步，见 [HANDOFF.md §5](HANDOFF.md#5-构建部署与发行版集成) |
| CAM_A / CQ / 厂商 ISP6S | ❌ | 已废弃路线，不再维护；仅作历史资料保留 |

## 文档索引

| 文档 | 内容 |
|:---|:---|
| [HANDOFF.md](HANDOFF.md) | **当前权威文档**：三摄现状、硬件拓扑、内核提交/配置、关键根因、验证判据、发行版集成缺口与遗留问题 |
| [REGISTERS.md](REGISTERS.md) | 当前 SENINF/CSI2/CAMSV 寄存器与数据格式速查（已去除废弃的 CAM_A/CQ 寄存器表） |
| [TOOLS.md](TOOLS.md) | 相机调试工具、三摄真机验证流程与安全注意事项 |
| [MATERIALS.md](MATERIALS.md) | Android 抓取、参考树、用户态仓库与历史调研资料位置 |

## 一句话结论

内核侧三颗相机已经通过 mainline V4L2/CAMSV3 链路稳定出图；当前主要工作是把已验证的 libcamera 0.8、
PipeWire 插件、调优和 udev/配置真正打包进发行版镜像，并继续打磨录像与自动对焦。
