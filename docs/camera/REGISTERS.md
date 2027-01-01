# 📷 相机寄存器与数据格式速查（MT6833 / evergo）

> 仅保留当前 **SENINF → CAMSV3 → /dev/video0** 主线的寄存器与格式事实。
> CAM_A / CQ / 厂商 ISP6S 的寄存器调研已废弃，不再在本页维护；其历史资料见 [MATERIALS.md](MATERIALS.md)。
> 所有值均来自当前内核源码、`~/linux/camera-ref` 的 stock 快照与真机实测。

## 1. 地址表

| 模块 | 基址 | 说明 |
|:---|:---|:---|
| CAMSYS_MAIN | `0x1a000000` | 时钟/复位顶层 |
| SENINF | `0x1a004000` | 窗口 `0xa000`；每个 SENINF 实例步长 `0x1000` |
| SENINF 实例 0（前摄） | `0x1a004000` | CSI2 块在实例内 `+0xa00` → `0x1a004a00` |
| SENINF 实例 2（主摄） | `0x1a006000` | CSI2 块 `0x1a006a00` |
| SENINF 实例 4（超广） | `0x1a008000` | CSI2 块 `0x1a008a00` |
| CAMMUX | `0x1a004400` | 4 字节/字，每字节一个 cammux；`0x0400`/`0x0404` 为 cammux0..7 |
| CAMSV3 | `0x1a092000` | 当前唯一采集引擎（三摄分时复用） |
| MIPI D-PHY ANA | `0x11c80000` | 每 port 窗口步长 `0x4000`：port0 前摄，port1 主摄，port2 超广 |
| IOMMU | `0x14016000` | CAMSV3 使用 larb13 port6（DT `iommus = <&iommu 0x1a6>`） |

SENINF 内部偏移（相对 `0x1a004000`）：

| 偏移 | 名称 | 说明 |
|:---|:---|:---|
| `0x0010` | TOP_MUX | 每字节对应一个 mux 到 SENINF 实例的映射；主线 golden 为 `0x03020202`（按相机微调） |
| `0x0060 + 4*port` | PHY port 选择 | port0=0x60、port1=0x64、port2=0x68；互斥单点置位 |
| `0x0400` / `0x0404` | CAMMUX crossbar | 每字节一个 cammux：字索引 `k/4`，字节索引 `k%4`；`0x0404` 中 cammux5 为字节 1 |
| `0x0410` | CAMMUX enable | 置 `BIT(0) \| BIT(k)`；cammux0 给 CAM_A 保留，当前采集用 cammux5（k=5） |
| `0x0420` | CAM_MUX_OPT | cammux0 与 cammux5 的 VC/DT 配置，每个 cammux 4 字节 |
| `0x0500` / `0x0504` | CAM_MUX_CHK0/1 | 检查窗口，打包 `(height << 16) \| width` |
| `+0xd00 + 0x1000*mux` | mux 窗口块 | mux0 `0x0d00`、mux1 `0x1d00`；窗口寄存器 `+0x20/+0x28/+0x30` |

各相机的路由表（与 `mtk_seninf.c` 的 `mt6833_cams[]` 一致）：

| 相机 | seninf_id | PHY port | CSI2 块 | TOP_MUX | CAMMUX 检查窗口 |
|:---|:---:|:---:|:---|:---|:---|
| 主摄 S5KJN1 | 2 | 1 | `0x1a006a00` | `0x03020202` | `0x0c000ff0`（4080×3072） |
| 超广 IMX355 | 4 | 2 | `0x1a008a00` | `0x03020104` | `0x09a00cd0`（3280×2464） |
| 前摄 OV16A1Q | 0 | 0 | `0x1a004a00` | `0x03020200` | `0x06c00900`（2304×1728） |

CSI2 接收器（实例内 `+0xa00`）关键寄存器：

| 偏移 | 值/含义 |
|:---|:---|
| `+0x00` | `0x0000000f`（4 lane 使能） |
| `+0x04` | `0x001f0036`（对数据通路敏感，`0x1f0037` 会断流） |
| `+0x10` | `0x00000106`（INT_EN） |
| `+0x60`..`+0x6c` | `0x100 / 0x200 / 0x400 / 0x800`（4 lane） |
| `+0xd4`（实例 `+0xad4`） | 收到的包头（主摄运行中约 `0x13ec002b`：行长 5100，DT `0x2b`） |
| `+0xdc`（实例 `+0xadc`） | 接收活动计数，streaming 时持续递增 |
| SENINF 实例 `+0x210` | 写 1 启动接收器控制（不属于 CSI2 块） |

> 前摄与超广的某些实例（inst0/inst4）没有可写的 DT/VC option word：`0xa10` 保持 0 也可工作，
> 且 `+0xd0/+0xd4` 是接收状态，**不要照抄主摄的 option 写**；驱动用 `skip_csi2_opt` 标记。

## 2. CAMSV3（`0x1a092000`）

驱动内部：`regs = base + 0x10`（模块寄存器）、`regs_tg = base + 0x120`、`regs_img0 = base + 0x420`。
下表全部换算成相对 **CAMSV 基址的绝对偏移**：

| 偏移 | 名称 | 值/说明 |
|:---|:---|:---|
| `0x0010` | MODULE_EN | `0x40000015`（bit30 + TG/PAK/IMGO 等）；bit4 `IMGO_EN` |
| `0x0014` | FMT_SEL | 8-bit Bayer 为 `0x0`；需与协商格式一起写入 |
| `0x0018` | INT_EN | 驱动使用 `0x00021871`（去掉 IMGO_ERR/OVERRUN 以免错误风暴） |
| `0x001c` | INT_STATUS | bit0 VS1、bit4 TG_ERR、bit5 TG_GBERR、bit6 SOF、bit11/12 PASS1_DON、bit16 IMGO_ERR、bit17 OVERRUN |
| `0x0020` | SW_CTL | bit1 为只读 reset 状态（读回 2 正常；不要写 0 想“解复位”） |
| `0x002c` | IMGO_FBC | 运行中 `0x10` |
| `0x0030` | CLK_EN | 运行值 `0x8005`（TG+PAK+DMA DP 时钟） |
| `0x004c` | PAK | 8-bit Bayer 为 `0x48`（**真正决定打包**）；10-bit 为 `0x6`，旧的 `0x7` 是错误占位 |
| `0x0130` | TG_SEN_MODE | `0x00012001` |
| `0x0134` | TG_VF_CON | `0x1`（stream on 握手时置 `VFDATA_EN`） |
| `0x0138` | TG_SEN_GRAB_PXL | `(width * w_factor) << 16` |
| `0x013c` | TG_SEN_GRAB_LIN | `height << 16` |
| `0x0140` | TG_PATH_CFG | 复位值 0；不要写 0x1000 |
| `0x0168` | TG_FRAME_SIZE | `((width * w_factor) << 16) \| (height + 1)`，vendor-exact 回放后必须覆写 |
| `0x016c` | TG_INTER_ST | 低字段可看 VS/SOF；不是简单帧计数 |
| `0x0420` | IMGO_BASE | buffer IOVA（每帧由驱动更新） |
| `0x0430` | IMGO_XSIZE | `width * w_factor - 1`（**像素数-1**，不是 stride-1） |
| `0x0434` | IMGO_YSIZE | `height - 1` |
| `0x0438` | IMGO_STRIDE | `sparams.imgo_stride \| bpl`（8-bit 时高半 `0x0807`） |
| `0x043c` | IMGO_CON | `0x80000080`（厂商值） |
| `0x0440` / `0x0444` | IMGO_CON2 / CON3 | `0x00400030` / `0x00200010` |
| `0x0800` | CQ_EN | 主线保持 0（不走 CQ） |
| `0x0804` | CQ/header DMA base | 必须指向 **长期有效的 coherent scratch 页**；硬件每帧写 0x00/0x30 两个状态字（不初始化会报旧 `iova=0x12` fault） |
| `0x0a00` | FBC_IMGO_CTL1 | vendor 值 `0x8c00`；第一次 `PASS1_DON` 后由 IRQ 切到 `0x0c00`（提前写会 IMGO_ERR 风暴） |

### 数据格式与几何规则

```text
8-bit Bayer:  FMT_SEL=0, PAK=0x48
bpl        = ALIGN(DIV_ROUND_UP(width * bpp, 8), 16)
sizeimage  = bpl * height + 4 KiB   (吸收 CAMSV 16 字节突发尾巴)
XSIZE      = width * w_factor - 1
STRIDE     = sparams.imgo_stride | bpl
```

- 三颗传感器都只声明 8-bit Bayer mbus 码（主摄 `0x3002`、超广 `0x3014`、前摄 `0x3001`），
  避免 10-bit 通路的 `RAW10 << 6` 与软 ISP 10-bit 统计直方图越界。
- IMX355 的相位：未翻转默认是 `SRGGB8_1X8`（不是 BGGR）；S5KJN1 是 GRBG（不是 GBRG）。
- 输出尺寸需 `width % 64 == 0`；小于 `1152x1536` 的请求曾触发 IMGO 半初始化/内存破坏，不要对外暴露。

## 3. 历史（已废弃）

CAM_A（`0x1a030000`）与厂商 ISP6S/CQ 路线（CQ 描述符、`IMGO` 0x4820 窗口、`camraw` golden 回放等）
是早期调查方向。结论是厂商 ISP6S 与主线 CAMRAW 抢寄存器/IOMMU，且 CAMSV 旁路方案已能稳定出图；
相关数值不再作为实现依据，历史文本保存在 `~/linux` 的 `CAMERA-CQ.md`、`CAMERA-ISP-PLAN.md` 等存档中。
