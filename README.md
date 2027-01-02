<img src="https://avatars.githubusercontent.com/u/53193414?s=200&v=4" alt="logo" width="160" height="160" align="right">

# ImmortalWrt MTK 硬件卸载增强版

本仓库基于官方 [ImmortalWrt `openwrt-25.12`](https://github.com/immortalwrt/immortalwrt/tree/openwrt-25.12) 主线（Linux 6.12），整合 MediaTek 官方 [`mtk-openwrt-feeds`](https://git01.mediatek.com/openwrt/feeds/mtk-openwrt-feeds) 25.12 的以太网、PPE、QDMA、PPPQ、PCE、TOPS/NPU、EIP-197 与 WED 硬件加速补丁栈，同时保持与上游开源 `mt76` 无线驱动 ABI 兼容，面向 MediaTek Filogic 系列路由设备。

- 默认分支：`openwrt-25.12`（对齐跟踪 `immortalwrt/immortalwrt:openwrt-25.12`）
- 纯主线备份标签：`v25.12-pre-mtk-feeds`
- 默认登录地址：`http://192.168.1.1` 或 `http://immortalwrt.lan`，用户名 `root`，默认无密码

---

## 与 ImmortalWrt 25.12 主线的核心区别

| 特性模块 | ImmortalWrt 25.12 主线默认 | 本仓库增强版 |
| :--- | :--- | :--- |
| **单 PPE 流表容量与入表控制** | 固定 16,384 条，入表阈值硬编码为 30 | 动态扩展至 **32,768 条/PPE**（MT7986 / MT7987 / MT7988），MT7988 三组 PPE 合计 **98,304 槽位**；新增 `/sys/kernel/debug/mtk_ppe/bind_rate` 支持 `1..1000` 运行时调节入表阈值 |
| **32K 高半区 MIB 统计** | 仅支持 14 位索引（`0..16383`） | 放宽 `MTK_PPE_MIB_SER_CR_ADDR` 至 16 位，索引 `>= 0x4000` 硬件计包与字节统计准确 |
| **跨 PPE 二层桥接卸载** | 默认仅支持三层路由与 NAT 卸载 | 集成 `999-ppe-15` 原生 `nft_flow_offload` 二层桥接卸载，默认编入 `kmod-br-netfilter` 并开启 `bridge-nf-call-iptables`，电口、光口与无线同网段直通走硬件转发 |
| **PPPQ 端口队列隔离** | 未启用 | 内置 `pppq-ebl` 启动服务，自动开启 `/sys/kernel/debug/mtk_ppe/qos_toggle=2`，为各端口分配独立硬件整形队列，防止高速口突发流量挤占低速口 |
| **QDMA 硬件限速与 HQoS** | 仅基础发送队列 | 支持 MT7988 32 队列 / MT7981 16 队列的令牌桶限速、最小保障带宽、WRR 权重与 SP 严格优先级调度，支持 `nft` `ct mark` 与 PPE 硬件卸载共存 |
| **PDMA RSS 与 HW LRO** | 单收包中断 | 补全 MT7988 / MT7981 / MT7986 PDMA 中断定义，支持 4 路 RSS 队列分发与硬件 LRO（`ethtool -k` 动态开关） |
| **多核 SMP 与高并发流表优化** | 需手动配置中断亲和 | 默认内置 `smp_util`，纯有线与开源无线构建均自动绑定多核中断；默认将 `nf_ft_offload_*` 工作队列 `max_active` 设为 `1`，消除高并发建流时的多核锁争抢 |
| **硬件加速旁路标记** | 无统一旁路机制 | 支持 `ct mark 0x99` 跳过 PPE 硬件绑定，便于透明代理等分流规则共存 |
| **WED 无线硬件卸载增强** | 主线基础 WED 支持 | 合入与上游 `mt76` 兼容的 WED 修复、WDMA TID 规范化（`999-wed-99`）、`mt7915` WA TX 统计去竞态与 WED 流量自动重起 TX BA 补丁，以及无线接口热插拔自动重载入流表脚本（`98-mtk-wifi-flowtable`） |
| **虚拟接口卸载统计回补** | 开启 PPE 后 `br-lan`、`pppoe-wan` 统计失真 | 合入 `999-ppe-98` 补丁，为 Bridge、PPPoE 与 802.1Q VLAN 回补硬件卸载计数，消除面板速率尖峰 |
| **MT7988 TOPS/NPU 隧道卸载** | 未提供 | 集成 `kmod-pce` + `kmod-npu` + `kmod-npu-flow` + `npu-rebb-fw` 可选包，原生对接主线 `nftables flowtable`，支持 GRETAP、VXLAN、L2TPv2、PPTP 及叠加 EIP-197 IPsec 卸载（**默认关闭且硬件断电**） |
| **MT7988 EIP-197 Inline IPsec** | 默认编入 Look-aside 驱动 `kmod-crypto-hw-safexcel` | 移除默认的 `kmod-crypto-hw-safexcel`（日常加解密走 ARMv8 CE），改为提供可选的 MT7988 EIP-197 Inline IPsec 硬件卸载（`mtk-mt7988-ipsec-inline`，对接主线 XFRM 与 `nft_flow_offload`，默认关闭） |
| **观测、诊断与扩展工具** | 无配套面板与工具 | 提供 `luci-app-mtk-stats`（PPE/WED/QDMA 实时状态与 `bind_rate` 设置页）、`netsys_dbg_util`，以及面向 `mt7915` 的可选 Wi-Fi CSI 采集套件（`mtk-csi-daemon` + `luci-app-mtk-csi`） |
| **基础环境与安全加固** | 上游默认配置 | 默认时区 `Asia/Shanghai`、BPi-R4 网卡 MAC 持久化、`fullconenat-nft` 并发锁与生命周期加固且默认关闭 |

---

## 芯片支持范围与维护状态

| SoC 平台 | NETSYS 架构 | PPE 数量与单表容量 | QDMA 队列数 | 代表设备 | 当前验证与维护状态 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **MT7988A / MT7988D** | NETSYS v3 | 3 × 32,768（98,304 槽位） | 32 队列（最高 10 Gbps） | Banana Pi BPi-R4、BPi-R4 Pro、OpenWrt Two | **主力维护，已在 BPi-R4 实机全量压测通过** |
| **MT7981** | NETSYS v2 | 2 × 16,384（32,768 槽位） | 16 队列（最高 1 Gbps） | Cudy TR3000 v1、红米 AX3000T、GL-MT3000 | **主力维护，已在 Cudy TR3000 v1 实机全量压测通过** |
| **MT7987** | NETSYS v3.1 | 2 × 32,768（65,536 槽位） | 16 队列 | Banana Pi BPi-R4 Lite | 驱动与补丁层已覆盖，无实机未验证 |
| **MT7986** | NETSYS v2 | 2 × 32,768（65,536 槽位） | 16 队列（最高 1 Gbps） | TL-XDR6086、小米/红米 AX6000、GL-MT6000、BPi-R3 | **已知存在启动重启问题（TL-XDR6086 实测），暂不维护，请谨慎使用** |

> **维护说明**：本仓库目前仅在 **MT7988** 与 **MT7981** 实机上持续验证与维护。**MT7986** 在合入上游 `mtk-openwrt-feeds` 补丁栈后存在已知启动重启问题（上游 `openwrt-25.12` 主线正常），作者无 MT7986 主力设备且暂无维护计划，MT7986 用户请勿直接用于生产环境。

---

## 实机测试与性能上限摘要

### 1. Banana Pi BPi-R4（MT7988A，双 10G SFP+ 对双 2.5G 测试主机）

- **全双工 NAT 吞吐**：TX `2368.40 Mbps` + RX `2333.63 Mbps` = **`4702.03 Mbps`**（受限于测试端双 2.5G 网卡物理上限），路由器 CPU **`95% idle`**。
- **UDP 小包硬件转发**：64 字节最小帧实测 **`701.7 Kpps`**、512 字节帧 **`584 Kpps / 2413 Mbps`**，双口零丢包，CPU **`98.9% ~ 99.8% idle`**。
- **高并发与 32K 满表边界**：
  - 20,000 并发流稳态绑定 **`38,219` 条 `BND`**，叠加 `4686.62 Mbps` 双向满速时整机仍保持 **`68.1% idle`**；
  - 34,000 并发流冲击 32K 满表，峰值绑定 **`54,573` 条 `BND`**（`PPE1 82.7%`、`PPE2 83.9%`），零掉线，跨越 30 秒老化周期后自动清零并完整恢复。
- **QDMA 硬件限速与 HQoS**：100M / 500M / 1000M / 1500M / 2000M 五档控速误差 `< 0.5%`；1000M 调度器下最小保障 + WRR 3:1 实测 `67.8% : 32.2%`（理论 `67.5% : 32.5%`），SP 严格优先级抢占彻底，全程 **`99.9% idle`**。
- **跨 PPE 二层硬件交换**：千兆电口 `lan3`（PPE0）与光口 `sfp-lan`（PPE1）同网段双向互传，开启后 CPU 软中断从 `17.4%` 降至 **`0.1%`**，每秒中断从 `16,872` 降至 **`8`**，整机 **`99.9% idle`**。

### 2. Cudy TR3000 v1（MT7981，2.5G WAN + 1G LAN + Wi-Fi 6 5GHz 80MHz）

- **有线 NAT 吞吐与异构速率优化**：单向上行 **`941.0 Mbps`**、下行 **`942.0 Mbps`**、双向 **`1383 Mbps`**，CPU 空闲 **`99.37% ~ 99.56%`**。在 2.5G WAN 至 1G LAN 异构速率突发场景下，关闭 PPE 时纯软栈与软件流卸载因软中断排队掉速至 `794 ~ 797 Mbps`，开启硬件 PPE 后中断量下降约 `99.6%` 并跑满千兆线速。
- **UDP 小包与高并发 16K 边界**：512 字节 UDP 硬件转发 **`411.0 Mbps / 99.6 Kpps`**（CPU 空闲 `99.50%`）；20,000 双向并发流在 `bind_rate=15` 下双 16K PPE 峰值绑定 **`28,326` 条 `BND`**（总利用率 `86.4%`），后台千兆流满速无掉线。
- **Wi-Fi 6 WED v2 无线卸载**：5GHz 80MHz 无线至 WAN 下行实测 **`973 Mbps`**，WED v2 硬件直通占比 **`99.89%`**，`mt7915e wed_enable=Y` 与 `mt7981_wo.bin` 开机零干预自检通过。
- **QDMA HQoS**：多队列 WRR 权重分配实测与理论值 `71.88 : 28.12` 吻合，CPU 空闲 **`99.67%`**。

---

## 硬件加速功能与模块依赖清单

| 硬件加速功能 | 适用平台 | 默认状态 | 依赖的内核配置 / `kmod` / 软件包 | 生效前提与说明 |
| :--- | :--- | :---: | :--- | :--- |
| **PPE 三层路由与 NAT 卸载** | MT7988 / MT7981 / MT7987 | 默认启用 | 内核内置 `CONFIG_NF_FLOW_TABLE=y` + `kmod-nft-offload` + `firewall4` | 防火墙配置开启 `flow_offloading=1` 与 `flow_offloading_hw=1` |
| **PPE 二层桥接卸载** | MT7988 / MT7981 / MT7987 | 默认启用 | `kmod-br-netfilter` + `kmod-nft-offload` + `99-mtk-br-offload.conf` | 需保持 `net.bridge.bridge-nf-call-iptables=1` 与 `ip6tables=1` |
| **PPPQ 端口队列隔离与 HQoS** | MT7988 / MT7981 / MT7987 | 默认启用 | 内置 `pppq-ebl` 服务（无额外 `kmod`） | 开机自动向 `/sys/kernel/debug/mtk_ppe/qos_toggle` 写入 `2` |
| **多核 SMP 与流表队列调优** | MT7988 / MT7981 / MT7987 | 默认启用 | `smp_util` | 由 `filogic` 默认包引入，开机执行 `/sbin/smp-dispatch.sh` |
| **WED v2 无线硬件卸载** | MT7981 / MT7986 | 默认启用 | `kmod-mt7915e` + `kmod-mt7981-firmware`（或 `kmod-mt7986-firmware`）+ `mt7981-wo-firmware`（或 `mt7986-wo-firmware`） | `mt7915e` 默认注入模块参数 `wed_enable=Y`，配合 `98-mtk-wifi-flowtable` 自动将无线接口加入流表 |
| **TOPS/NPU 隧道卸载** | 仅 MT7988 | 默认关闭 | 一键元包 `mtk-mt7988-npu-offload`，自动拉起 `kmod-pce`、`kmod-npu`、`kmod-npu-flow`、`kmod-npu-flow-autoload`、`npu-rebb-fw`、`kmod-nft-offload` | 仅加速 GRETAP / VXLAN / L2TPv2 / PPTP（需按需勾选对应协议 `kmod-gre` / `kmod-vxlan` / `kmod-l2tp` / `kmod-pptp`）；不支持 WireGuard 或代理协议 |
| **EIP-197 Inline IPsec 卸载** | 仅 MT7988 | 默认关闭 | 一键元包 `mtk-mt7988-ipsec-inline`，自动拉起 `kmod-pce`、`kmod-crypto-eip`、`kmod-crypto-eip-inline`、`kmod-crypto-eip-autoload`、`kmod-crypto-eip-ddk-*`、`crypto-eip-inline-fw`、`kmod-ipsec`、`kmod-nft-offload` | 与 `kmod-crypto-hw-safexcel` 互斥；用户态需另装 `strongswan` 并设置 `hw_offload = packet`；仅加速 IPsec ESP |
| **前端硬件分类器 PCE** | 仅 MT7988 | 按需启用 | `kmod-pce`、`kmod-pce-autoload` | 可脱离 NPU 独立工作，通过 `/sys/kernel/debug/pce/` 提供 32 条 L3/L4 硬件分类规则与 16 条目的 IP 过滤表 |
| **卸载观测面板与调试工具** | 全平台 | 按需启用 | `luci-app-mtk-stats`（含 `luci-i18n-mtk-stats-zh-cn`）、`netsys_dbg_util` | `luci-app-mtk-stats` 依赖 `luci-base`、`rpcd-mod-ucode`、`ucode-mod-fs`、`ucode-mod-uci` |
| **MT7915 Wi-Fi CSI 采集** | MT7981 / MT7986 | 按需启用 | `kmod-mt7915e`（已内置 CSI 补丁）+ `mtk-csi-daemon` + `luci-app-mtk-csi` | `mtk-csi-daemon` 依赖 `libnl-tiny` |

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
- `Target System` -> `MediaTek ARM` -> `Subtarget` -> `Filogic 8x0 (MT798x)` -> 选择对应机型（如 `Banana Pi BPi-R4`、`Cudy TR3000 v1`）
- 常用配套包：`luci-app-mtk-stats`、`netsys_dbg_util`（`kmod-br-netfilter`、`smp_util` 与 `pppq-ebl` 已随 `filogic` 默认启用）

### MT7988 可选一键预设（默认关闭）

在 `make menuconfig` -> `MTK Properties` -> `Offload Presets` 中勾选，或在 `.config` 中追加对应条目：

- **启用 TOPS/NPU 隧道卸载**：
  ```ini
  CONFIG_PACKAGE_mtk-mt7988-npu-offload=y
  ```
- **启用 EIP-197 Inline IPsec 卸载**（可单独启用，也可与 NPU 叠加）：
  ```ini
  CONFIG_PACKAGE_mtk-mt7988-ipsec-inline=y
  ```

---

## 许可证与上游致谢

- 本项目遵循上游 ImmortalWrt / OpenWrt 协议，采用 [GPL-2.0-only](https://spdx.org/licenses/GPL-2.0-only.html) 开源许可。
- 上游项目：[ImmortalWrt](https://github.com/immortalwrt/immortalwrt)、[OpenWrt](https://openwrt.org)、[MediaTek mtk-openwrt-feeds](https://git01.mediatek.com/openwrt/feeds/mtk-openwrt-feeds)。
