# 🧭 后续开发计划与待办（EVERGO-CONTINUE）

> 本页汇总"主线已经可用"之外、仍值得继续做的方向。历史细节见 [KERNEL](KERNEL.md)、[HARDWARE](HARDWARE.md)、
> [TROUBLESHOOTING](TROUBLESHOOTING.md)；相机专项见 [camera/README](camera/README.md)。

## 🎯 近期优先

| 方向 | 状态 | 说明 | 相关 |
|:---|:---|:---|:---|
| 相机用户态打包 | 🚧 待回归 | 已接入 `build.sh` + `scripts/camera-userland.sh`（`auto`=Ubuntu desktop）；待干净镜像三摄回归 | [camera/HANDOFF](camera/HANDOFF.md) |
| 电源键亮屏（DRM unblank 超时） | 🚧 未修 | 见 [MODULES](MODULES.md) 已知风险 #1 | [MODULES](MODULES.md) |
| PSCI idle（`cpuidle-exp`） | 🚧 实验分支 | 状态生效，但压力/休眠下会挂，未合并 | [KERNEL](KERNEL.md) |
| 蓝牙文件传输 | ❓ 待实测 | 内核配置已补，文件传输未验证 | [MODULES](MODULES.md) |

## 📷 相机下一步

1. 在干净发行版镜像（Ubuntu desktop，`CAMERA_USERLAND=auto`）上回归三摄预览/拍照/录像/切换，
   校验 libcamera 0.8、SPA、tuning、udev 权限与 Snapshot helper 的端到端效果。
2. 继续优化录像画质、卡顿与切换稳定性（PipeWire/Portal 重开、Snapshot 尺寸）。
3. 完成主摄 DW9768 VCM 自动对焦、标定与调优。

内核 pin、`config/evergo.config` 断言、`config/camera/` 静态配置与用户态构建已完成，见
[camera/HANDOFF.md](camera/HANDOFF.md)。

## 🔧 中期方向

| 方向 | 说明 |
|:---|:---|
| 其它摄像头 | 主摄/超广/前摄已接入；微距/辅助摄像头尚未支持 |
| 相机用户态打包 | 已接入构建流程；后续按真机回归结果迭代 `config/camera/` 与 `scripts/camera-userland.sh` |
| 自动对焦/标定 | DW9768 VCM 已接入；libcamera CDAF、AF/闪光/LSC 标定待完成（vendor tuning 为私有格式） |
| 基带 / SIM | 无 CCCI/MDF 驱动，属长期工程，见 [CAMERA-MODEM](CAMERA-MODEM.md) |

## 🧪 稳定性与体验

- 传感器：TSL2522 ALS、LSM6DSO 未完全可用（见 [HARDWARE](HARDWARE.md)）
- 休眠：s2idle 已验证可进/出，默认不自动休眠（策略待定）
- 随机 panic 抓取流程见 [PANIC](PANIC.md)；压力测试方法见 [STRESS](STRESS.md)

## 🤝 参与方式

- 内核改动：`Evergo-Mainline/linux_evergo`（基线 `master` = `865d67f39`，开发分支按主题命名）
- 构建/打包：`Evergo-Mainline/evergo-distro-builder`（`master` 保持已验证镜像，实验在特性分支）
- 规则：**能真机构建、刷写、测试通过后再提交**；实验性调试代码放特性分支
