<img src="https://avatars.githubusercontent.com/u/53193414?s=200&v=4" alt="logo" width="160" height="160" align="right">

# ImmortalWrt MTK 硬件卸载增强版

本仓库基于官方 [ImmortalWrt `openwrt-25.12`](https://github.com/immortalwrt/immortalwrt/tree/openwrt-25.12) 主线（Linux 6.12），系统性整合 MediaTek 官方 [`mtk-openwrt-feeds`](https://git01.mediatek.com/openwrt/feeds/mtk-openwrt-feeds) 25.12 阶段的以太网、PPE、QDMA、PPPQ 与 WED 硬件加速栈，并保持与上游开源 `mt76` 无线驱动 ABI 兼容，面向 MediaTek Filogic（MT798x）全系列路由器设备。

- 默认分支：`openwrt-25.12`（直接对齐跟踪 `immortalwrt/immortalwrt:openwrt-25.12`）
- 纯主线备份标签：`v25.12-pre-mtk-feeds`
- 默认登录地址：`http://192.168.1.1` 或 `http://immortalwrt.lan`，用户名 `root`，默认无密码

---

## 与开源主线默认 PPE 特性对比

| 特性模块 | ImmortalWrt 25.12 开源主线默认 | 本仓库融合 MTK Feeds 增强版 |
| :--- | :--- | :--- |
| **单 PPE 流表容量** | 固定 16,384 条 | 动态扩展至 **32,768 条/PPE**（MT7986 / MT7987 / MT7988），MT7988 三组 PPE 合计 98,304 槽位 |
| **32K 高半区 MIB 统计** | 仅支持 14 位索引（`0..16383`） | 放宽 `MTK_PPE_MIB_SER_CR_ADDR` 至 16 位，索引 `>= 0x4000` 硬件计包与字节统计 100% 准确 |
| **跨 PPE 二层桥接卸载** | 默认仅支持三层路由 / NAT 卸载 | 集成 `999-ppe-15` 原生 `nft_flow_offload` 二层桥接卸载，默认编入 `kmod-br-netfilter` 并开启 `bridge-nf-call-iptables`，电口与光口同网段直通走硬件交换（兼容 `nikki` TPROXY 自动热切换） |
| **PPPQ 端口队列隔离** | 未启用 | 内置 `pppq-ebl` 启动服务，自动为各端口分配独立硬件整形队列，防止高速口突发流量挤占低速口 |
| **QDMA 硬件限速与 HQoS** | 仅基础发送队列，缺少完整调试与标记映射 | 支持 `qdma_sch0..3` / `qdma_txq0..31` 硬件令牌桶限速、最小保障带宽 + WRR 权重分配、SP 严格优先级，支持通过 `nft` `ct mark` 与硬件 PPE 卸载共存 |
| **PDMA RSS 与 HW LRO** | 单/基础收包中断 | 支持 4 路 PDMA RSS 队列分发与硬件 LRO（`ethtool -k` 动态开关） |
| **多核 SMP 与高并发优化** | 需手动配置或仅适配无线场景 | 内置 `smp_util`，纯有线与开源无线构建均自动绑定 4 核中断；默认将 `nf_ft_offload_*` 工作队列 `max_active` 串行化为 `1`，消除高并发下多核锁争抢 |
| **异常流量旁路标记** | 无统一标记 | 支持 `ct mark 0x99` 跳过硬件加速，便于透明代理等分流规则共存 |
| **无线硬件卸载（WED）** | 开源主线基础 WED | 合入与上游 `mt76` 兼容的 WED 修复、WMM TID 规范化（`999-wed-99`）与无线热插拔自动入流表（`98-mtk-wifi-flowtable`），保留上游无线驱动完整编译兼容性 |
| **虚拟接口卸载统计** | 开启 PPE 后 `br-lan` / `pppoe-wan` 统计缺失或失真 | 合入 `999-ppe-98` 补丁，为 Bridge / PPPoE / 802.1Q VLAN 回补硬件卸载计数并采用 1s/3s 自适应轮询，消除 LuCI 速率尖峰 |
| **MT7988 TOPS / NPU 隧道卸载** | 未提供 | 集成 `kmod-pce` + `kmod-npu` + `kmod-npu-flow` + `npu-rebb-fw` 可选包，原生对接主线 `flowtable`，支持 GRETAP / VXLAN / L2TPv2 / PPTP 及叠加 EIP-197 IPsec 硬件卸载（**默认关闭且硬件断电**） |
| **独立硬件加密引擎** | 默认未完整启用 | 补齐 MT7981 / MT7986 / MT7988 SafeXcel EIP-97 / EIP-197 支持与 XFRM 异步加密修复 |
| **调试与运维工具** | 无 | 内置 `netsys_dbg_util` 与 `/sys/kernel/debug/mtk_ppe/`、`/sys/kernel/debug/mtketh/` 全量硬件状态节点 |

---

## 支持芯片与设备范围

本仓库的驱动与硬件加速补丁作用于 `target/linux/mediatek/filogic` 公共代码层，MediaTek MT798x 全系列设备均可共享上述特性：

| SoC 平台 | NETSYS 架构 | PPE 数量与单表容量 | QDMA 队列数 | 代表设备举例 | 验证状态 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **MT7988A / MT7988D** | NETSYS v3 | 3 × 32,768（98,304 槽位） | 32 队列（最高 10 Gbps） | Banana Pi BPi-R4、BPi-R4 Pro、OpenWrt Two 等 | **已在 BPi-R4 实机全量压测通过** |
| **MT7987** | NETSYS v3.1 | 2 × 32,768（65,536 槽位） | 16 队列 | Banana Pi BPi-R4 Lite 等 | 驱动与补丁层已覆盖，待实机验证 |
| **MT7986** | NETSYS v2 | 2 × 32,768（65,536 槽位） | 16 队列（最高 1 Gbps） | 小米/红米 AX6000、GL-MT6000、TL-XDR6086、BPi-R3 等 | **已知存在启动异常/重启风险（TL-XDR6086 实测启动重启），暂不维护，请谨慎使用** |
| **MT7981** | NETSYS v2 | 2 × 16,384（32,768 槽位） | 16 队列（最高 1 Gbps） | Cudy TR3000 v1、红米 AX3000T、GL-MT3000、中兴 E2633 等 | **已在 Cudy TR3000 v1 实机全量压测通过（有线 + Wi-Fi 6 WED v2 + HQoS）** |

> **平台维护说明**：本仓库目前仅在 **MT7988** 与 **MT7981** 实机上持续验证与维护；**MT7986** 在引入上游 `mtk-openwrt-feeds` 补丁栈后存在已知启动重启问题（上游 `openwrt-25.12` 主线正常），因作者无 MT7986 主力设备且暂无维护计划，MT7986 用户请勿直接用于生产环境或自行回退相关补丁排查。

---

## BPi-R4 实机压测摘要

在 Banana Pi BPi-R4（双 10G SFP+ 连接双 2.5G 测试主机，硬件 NAT + Flowtable 全开）上的实测结果：

- **全双工 NAT 吞吐**：TX `2368.40 Mbps` + RX `2333.63 Mbps` = **`4702.03 Mbps`**（受限于测试端双 2.5G 网卡物理上限），路由器 CPU **`95% idle`**。
- **UDP 小包硬件转发**：64 字节最小帧实测 **`701.7 Kpps`**、512 字节帧 **`584 Kpps / 2413 Mbps`**，路由器双口零丢包，CPU **`98.9% ~ 99.8% idle`**。
- **高并发与 32K 满表边界**：
  - 20,000 并发流稳态绑定 **`38,219` 条 `BND`**，叠加 `4686.62 Mbps` 双向满速时整机仍保持 **`68.1% idle`**；
  - 34,000 并发流冲击 32K 满表，峰值绑定 **`54,573` 条 `BND`**（`PPE1 82.7%`、`PPE2 83.9%`），零掉线；静默跨越 30 秒老化周期后表项自动清零至 `0`，拆链后内存回落、性能 100% 恢复。
- **QDMA 硬件限速与调度**：100M / 500M / 1000M / 1500M / 2000M 五档控速误差 `< 0.5%`；1000M 调度器下最小保障 + WRR 3:1 实测 `67.8% : 32.2%`（理论 `67.5% : 32.5%`），SP 严格优先级抢占彻底，全程 **`99.9% idle`**。
- **跨 PPE 二层硬件交换**：千兆电口 `lan3`（PPE0）与光口 `sfp-lan`（PPE1）同网段双向互传，开启后 CPU 软中断从 `17.4%` 降至 **`0.1%`**，每秒中断从 `16,872` 降至 **`8`**，整机 **`99.9% idle`**。

---

## 快速编译

需使用大小写敏感的 Linux 构建环境（推荐 Debian / Ubuntu x86_64，至少 4GB 内存与 25GB 可用空间，请勿使用 `root` 用户直接编译）：

```bash
git clone -b openwrt-25.12 --single-branch https://github.com/0x5826/immortalwrt-mtk
cd immortalwrt-mtk
./scripts/feeds update -a
./scripts/feeds install -a
make menuconfig
make -j$(nproc)
```

建议在 `make menuconfig` 中按需勾选：
- `Target System`: `MediaTek ARM` -> `Subtarget`: `Filogic 8x0 (MT798x)` -> 选择对应机型（如 `Banana Pi BPi-R4`、`Cudy TR3000 v1`）
- 配套工具（可选）：`netsys_dbg_util`、`smp_util`
- `kmod-br-netfilter` 与 `pppq-ebl` 已随 `filogic` 目标默认启用

### MT7988 TOPS / NPU 隧道与 EIP-197 IPsec 硬件卸载（可选，默认关闭）

本仓库已为 MT7988（如 BPi-R4）集成基于主线 `nftables flowtable` 的 **TOPS / NPU 隧道卸载** 与 **EIP-197 IPsec Inline 硬件卸载** 能力（无需私有 `mtkhnat`），并在 `make menuconfig` → `MTK Properties` → `Offload Presets` 中提供**一键勾选元包**，避免遗漏依赖。**默认编译配置下均不选中，且已移除默认的 Look-aside `kmod-crypto-hw-safexcel`（日常纯净走 ARMv8 CE），零额外功耗与内存开销；对 MT7981 / MT7986 无任何影响。**

1. **一键启用 TOPS / NPU 隧道卸载（GRETAP / VXLAN / L2TPv2 / PPTP，不支持 WireGuard 或用户态代理）**：
   在 `menuconfig` 勾选 `MTK Properties → Offload Presets → mtk-mt7988-npu-offload`，或在 `.config` 中追加一行（自动级联 `kmod-npu-flow-autoload`、`npu-rebb-fw`、`kmod-pce`、`kmod-npu`、`kmod-ipsec`、`kmod-nft-offload`）：
   ```ini
   CONFIG_PACKAGE_mtk-mt7988-npu-offload=y
   ```

2. **一键启用 EIP-197 IPsec ESP 隧道 Inline 硬件卸载（可单独启用，也可与 NPU 叠加）**：
   在 `menuconfig` 勾选 `MTK Properties → Offload Presets → mtk-mt7988-ipsec-inline`，或在 `.config` 中追加一行（自动级联 `kmod-crypto-eip`、`kmod-crypto-eip-autoload`、`kmod-crypto-eip-inline`、`kmod-crypto-eip-ddk-*`、`crypto-eip-inline-fw`、`kmod-pce`、`kmod-nft-offload`，且不强制安装 `strongswan`）：
   ```ini
   CONFIG_PACKAGE_mtk-mt7988-ipsec-inline=y
   ```
   > **注意**：`mtk-mt7988-ipsec-inline` 已在 Kconfig 中与 `kmod-crypto-hw-safexcel` 设为互斥；用户态可按需另装 `strongswan` 并在配置中开启 `hw_offload = packet`。

---

## 许可证与上游致谢

- 本项目遵循上游 ImmortalWrt / OpenWrt 协议，采用 [GPL-2.0-only](https://spdx.org/licenses/GPL-2.0-only.html) 开源许可。
- 上游项目：[ImmortalWrt](https://github.com/immortalwrt/immortalwrt)、[OpenWrt](https://openwrt.org)、[MediaTek mtk-openwrt-feeds](https://git01.mediatek.com/openwrt/feeds/mtk-openwrt-feeds)。
