# k-container-network

[English](README.md) | 简体中文

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE) [![K >= 0.8.5](https://img.shields.io/badge/K-%3E%3D0.8.5-0f766e.svg)](https://github.com/kense-labs/klang) [![版本](https://img.shields.io/badge/version-v0.2.2-1d4ed8.svg)](CHANGELOG.md) [![端到端覆盖率](https://img.shields.io/badge/E2E%20Coverage-100.00%25-16a34a.svg)](tests/e2e.k) [![形式化验证](https://img.shields.io/badge/TLC%201.7.4-PASS%20x2-16a34a.svg)](verification/README.md)

**K0972** · K 语言 **网络连接描述** 纯 K 库（所属领域：开发与运维 / 容器与镜像），隶属 [Kense K 语言生态目录](https://github.com/kense-labs/kense/tree/main/ecosystem)。

## 功能简介

解析 CNI 1.0.0 结果，按网络命名空间路径和接口名选择唯一接口，保留每种地址族至多一个 CIDR 和同族网关，显式释放本地描述。限 1 MiB、256 个接口和 512 条地址记录，每条须显式关联接口。增加 host-gw 路由快照。按地址族分别维护最多 64 个远端节点。只接受递增序号，固定作用域并拒绝重叠子网或重复下一跳，失败保持旧表。库不执行 CNI 插件。 新增完整 Kubernetes NodeList 和有限 Watch 批次，读取 Flannel host-gw 注解及单栈或双栈 Pod 子网。以 UID 隔离重建，以游标和本地序号隔离旧请求，410 后要求重新列举。 新增 Linux 小端 NETLINK_ROUTE 已连接套接字上的 host-gw 差异下发。独占创建并按逐条回执维护已安装集，回执不明时停止。 支持小端 Linux IPv4 VXLAN，解析节点的 VNI 和 VtepMAC，逐条确认设备、地址、转发表、永久邻居、路由的安装与逆序撤回。 增加同族 IPv6 VXLAN、独立读取双栈节点注解、完整 16 字节转发地址和冲突检查。 增加独占设备的进程重启恢复。只读核对 Linux VXLAN 链路、地址、转发表、永久邻居和路由后才发布状态。 增加单栈与双栈 Flannel 子网文件格式化、原子替换和首地址还原。 增加 k-ipam 插件，提供 CNI 1.0.0 单栈及双栈动态分配、检查、删除和版本查询。同一网络内按容器和接口持久化至多 1024 对租约。 新增 k-flannel CNI 1.0.0 元插件，生成 bridge 和 k-ipam 配置，保存网络、容器、接口及命名空间绑定的恢复记录，CHECK 和 DEL 使用旧计划。 子网文件新建使用 0644，替换保留九位权限。

## 架构设计

- **公开门面**：[`container_network.k`](container_network.k)（`namespace container_network;`）对外提供稳定的领域类型、错误诊断与核心 API。
- **隔离内部层**：[`internal/`](internal/)（`cni_atomic.k, cni_dotenv.k, cni_ip.k, network_val.k`）采用包级唯一命名空间封装核心算法与不变量，确保多包联合导入零命名冲突。
- **纯 K 零原生依赖**：100% 纯 K（`>=0.8.5`）实现，零 FFI / 零外部非 K 源码，支持 `k.kcl` + `k.lock` 离线确定性锁定。

## 安装与使用

通过最新版 K 语言包管理器（`k >= 0.8.5`）按 SemVer 语义化版本范围安装：

```sh
k add kense-labs/k-container-network --version "^0.2.2"
k lock
k audit
```

在 K 源码中直接导入根模块使用：

```k
import container_network;
```

完整的可运行端到端调用示例（含正常流程、错误诊断与隔离重放）请参见 [`tests/e2e.k`](tests/e2e.k)。

## 测试覆盖率与形式化验证

| 质量门禁 | 状态 | 证据文件 |
| --- | --- | --- |
| 纯 K 纯净度 | **PASS**（零 FFI、零外部非 K 代码） | [`container_network.k`](container_network.k) |
| 端到端测试 | **PASS**（`clang --coverage` + `llvm-cov` 实测 `.k` 源码行覆盖率 **100.00%**） | [`tests/e2e.k`](tests/e2e.k) |
| 形式化验证 | **PASS x2**（9800 项有限域观察值，TLC 1.7.4 `Prefix`/`Full` 双规模通过、`able-to-fail` 与 `escape-hatches: 0`） | [`verification/README.md`](verification/README.md) |
| 源码变异测试 | **KILLED**（单点语义变异被独立判据捕获并记录反例） | [`verification/contract.json`](verification/contract.json) |
| 包管理与演进 | **PASS**（`k lock`、`k audit`、`k build -O3 --lto --cpu=native`、`k publish --dry-run` 与消费方安装全通过） | [`k.kcl`](k.kcl) · [`CHANGELOG.md`](CHANGELOG.md) |
| 性能优化 | **PASS**（`-O3 --lto --cpu=native` 原生 LTO 编译与 BCE 边界检查消除） | [`k.kcl`](k.kcl) |


在仓库根目录执行一键本地验证：

```sh
k task ci
```

形式化验证域：四种 IP、七个前缀长度、三种网关及四种接口关联与重复情形。检查双栈前缀、地址有效性和失败状态不变。另测同名接口跨命名空间隔离、删除和重放。 保留 336 项。新增 8 个子网、8 个下一跳、4 个节点名与 3 个序号的 768 项组合，穷举一个 /24 的 256 个目标，并以 32 项组合检查双节点冲突和作用域隔离，共 1392 项。另测 IPv6、更新、撤回及 64 和 65 条容量边界。未证明内核转发、并发发布、任意输入或实际邻居可达性。 保留 1392 项，增加 4 种事件、4 种 UID、下一跳、后端、序号、游标和 HTTP 过期状态组合的 512 项，共 1904 项。另测截断、整批回退、书签、分页拒绝和过期后恢复。依赖单一有序来源，未证明任意事件交错、网络或内核行为。 在 1904 项后加入 512 组路由消息和回执条件，覆盖 IPv4 与 IPv6、添加与撤回、成功与内核拒绝、回显长度、序号、请求头、长度、类型与错误码。共 2416 项。另测超时、截断和重复提交。未证明内核状态、权限、多写入者一致性或崩溃恢复。 在 2416 项后增加 600 组 VNI、MAC 与 JSON 结构组合和 320 组 VXLAN 操作、方向、接口、端口、地址及 MAC 冲突组合，共 3336 项。内核实测和丢失确认试验独立执行。未证明持续同步、崩溃恢复、多个写入者或跨网段转发。 两个 Cases 上界从 2415、2416 分别增加 920，原 2416 项的 Expected、Observed 和 PostOK 与 4f310e4 完全相同。 保留 8f53f7c 的全部 3336 项判据和结果。两组 Cases 均增加 656。新增 5 种操作、16 种地址族与方向组合及 8 个 MTU 值的 640 项，另有 8 种地址写法与添加、删除方向的 16 项，检查冲突分类及拒绝后状态。内核双栈收发由独立实测覆盖，未证明跨族原子性、崩溃恢复或持续监听。 保留 cecd186 的 3992 项与原判据。两组 Cases 分别增加 896。双栈各 256 组归属与设备字段、各 4 类记录与 32 组损坏条件，以及 128 组多段响应标志、类型、序号与结束状态。未证明跨表原子性、主机重启、部分写入修复或任意并发交错。 保留 4888 项。两组 Cases 各增加 1536，核对网段归属、首地址、族配对、MTU、布尔值、失败保留及成功编码。不覆盖任意地址、并发写、权限保留或断电。 保留 6424 项，两个上界各增加 2592。对两个所有者、两个容量、三种操作穷举四步序列，核对分配、重复、排他、耗尽、删除、双栈输出和失败保留。独立 Linux 联测验证进程竞争。未证明任意崩溃时序、陈旧锁回收或与其他分配器共享地址池。 保留 9016 项。两组上界各增加 768，枚举 16 种网桥开关、三种地址族组合、两种地址转换设置和八种记录情形。核对规范格式、身份隔离、失败保留和委托字段。实际子进程和内核行为由 Linux 联测覆盖，不证明任意文件损坏或崩溃恢复。 保留 9784 项，新增 16 种网段、MTU、旧文件及权限组合，检查写入权限与失败保持。

## 版本演进与文档

本仓库严格遵循 [SemVer 2.0.0](https://semver.org/) 与 [K 生态版本演进规范](https://github.com/kense-labs/kense/blob/main/ecosystem/VERSIONING.md)。

- [变更日志](CHANGELOG.md) · [设计文档](DESIGN.md) · [接口契约](API.md) · [验收标准](ACCEPTANCE.md)

## 开源协议

本项目采用 [MIT 协议](LICENSE) 开源。
