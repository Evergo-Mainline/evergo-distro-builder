# 📷 摄像头与基带支持分析

> 摄像头部分已迁入相机文档；本页保留硬件摘要与基带调研，摄像头当前实现、构建集成与待办见
> **[camera/HANDOFF.md](camera/HANDOFF.md)**。
>
> 主线 `camera-clean` 已通过 SENINF → CAMSV3 让主摄 S5KJN1、超广 IMX355、前摄 OV16A1Q 分时出图；
> 旧 CAM_A/CQ、厂商 ISP6S 路线已废弃（与主线 CAMRAW 冲突）。

## 摄像头

| 项 | 内容 |
|:---|:---|
| 主摄 | 三星 S5KJN1 50 MP（i2c2 0x10，支持 4080x3072@30 与 1920x1080@60） |
| 超广角 | 索尼 IMX355 8 MP（i2c4 0x1a，3280x2464 / 1640x1232） |
| 前摄 | 豪威 OV16A1Q 16 MP（i2c4 0x10，2304x1728@30） |
| 微距/辅助 | 未接入（当前内核未支持） |
| 内核驱动 | `CONFIG_MTK_SENINF`、`CONFIG_MTK_CAMSV30`、`CONFIG_MTK_CAMRAW`、`CONFIG_REGULATOR_WL2866D`、`CONFIG_VIDEO_DW9768`，以及 S5KJN1/IMX355/OV16A1Q 三个 sensor 驱动；统一走 CAMSV3 → `/dev/video0` |
| 用户态 | libcamera 0.8 软 ISP + PipeWire SPA fork（`~/libcamera-evergo`、`~/pw-clone`）；已由 `build.sh` / `scripts/camera-userland.sh` 纳入发行版构建（Ubuntu desktop 默认） |
| 历史 | 早期“没有 MT6833 平台驱动”的结论已过时；CAM_A/CQ/厂商 ISP6S 调研仅作资料保留 |

硬件拓扑、寄存器、调试与发行版构建集成详见 [camera/HANDOFF.md](camera/HANDOFF.md)、
[camera/REGISTERS.md](camera/REGISTERS.md)、[camera/TOOLS.md](camera/TOOLS.md)。

## 基带 / SIM

### 硬件与固件

- 基带固件：`md1img.img`（stock images，约 65 MB），另随 `super.img` 的 vendor 里有 CCCI/MDF 相关库；
- AP 侧接口：`dpmaif@10014000`（modem data path，数据面）；控制面是 CCCI/mailbox；
- 主线上目前**没有任何** CCCI/MDF/EMD 驱动，也没有 modem 固件加载器；DT 里连 modem 节点都没有描述（A22x 也只在补丁里描述了 modem 的受保护电源域，见其 `0108-dt-bindings-soc-describe-guarded-MT6833-modem-power`）。

### A22x 同 SoC 的进度

A22x mainline 项目把 modem 作为长期目标，目前只能做到 **HS2 阶段**（约 1400+ 文件系统请求后遇到 DigRF assertion），SIM1/注册/通话/数据都不可用。也就是说同 SoC 的 modem bring-up 仍处于早期。

### 需要的工作

1. `md1img` 解析/加载（MTK 的 modem 固件格式、分区布局）；
2. CCCI/mailbox 驱动 + `dpmaif` 数据面驱动；
3. vendor RIL 协议适配（或 ModemManager 的 MTK 插件）；
4. SIM/EFS 文件系统、NV 数据、射频校准（vendor nvdata，主线无解析）。

工作量：**数月到一年级**，通信协议和射频校准是主要风险。短期不做。

## 结论

- 摄像头：内核态三摄已可用；剩余工作是发行版用户态相机栈打包、录像/切换打磨与自动对焦/标定，见 [camera/HANDOFF.md](camera/HANDOFF.md)；
- 基带：仍未支持，需要 CCCI/MDF 等长期驱动工程；
- 传感器 hub（SCP）、充电/电量、显示、触摸、WiFi/BT、音频、振动、手电筒等见 [HARDWARE](HARDWARE.md)。
