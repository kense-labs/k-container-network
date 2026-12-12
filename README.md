# k-container-network

K0972 · 网络连接描述 · **实验性实现** · [MIT](LICENSE) · [生态目录](https://github.com/kense-labs/kense/tree/main/ecosystem)

解析 CNI 1.0.0 结果，按网络命名空间路径和接口名选择唯一接口，保留每种地址族至多一个 CIDR 和同族网关，显式释放本地描述。限 1 MiB、256 个接口和 512 条地址记录，每条须显式关联接口。增加 host-gw 路由快照。按地址族分别维护最多 64 个远端节点。只接受递增序号，固定作用域并拒绝重叠子网或重复下一跳，失败保持旧表。库不执行 CNI 插件。 新增完整 Kubernetes NodeList 和有限 Watch 批次，读取 Flannel host-gw 注解及单栈或双栈 Pod 子网。以 UID 隔离重建，以游标和本地序号隔离旧请求，410 后要求重新列举。 新增 Linux 小端 NETLINK_ROUTE 已连接套接字上的 host-gw 差异下发。独占创建并按逐条回执维护已安装集，回执不明时停止。 支持小端 Linux IPv4 VXLAN，解析节点的 VNI 和 VtepMAC，逐条确认设备、地址、转发表、永久邻居、路由的安装与逆序撤回。

## 使用与验证

在消费项目运行 `k add kense-labs/k-container-network` 和 `k lock`，然后在源码中使用 `import container_network;`。

[实现](container_network.k) · [端到端示例](tests/e2e.k) · [验证记录与反例](verification/README.md)

~~~sh
k install --locked --offline
k test --locked --offline
k verify
k build --locked --offline
~~~

四种 IP、七个前缀长度、三种网关及四种接口关联与重复情形。检查双栈前缀、地址有效性和失败状态不变。另测同名接口跨命名空间隔离、删除和重放。 保留 336 项。新增 8 个子网、8 个下一跳、4 个节点名与 3 个序号的 768 项组合，穷举一个 /24 的 256 个目标，并以 32 项组合检查双节点冲突和作用域隔离，共 1392 项。另测 IPv6、更新、撤回及 64 和 65 条容量边界。未证明内核转发、并发发布、任意输入或实际邻居可达性。 保留 1392 项，增加 4 种事件、4 种 UID、下一跳、后端、序号、游标和 HTTP 过期状态组合的 512 项，共 1904 项。另测截断、整批回退、书签、分页拒绝和过期后恢复。依赖单一有序来源，未证明任意事件交错、网络或内核行为。 在 1904 项后加入 512 组路由消息和回执条件，覆盖 IPv4 与 IPv6、添加与撤回、成功与内核拒绝、回显长度、序号、请求头、长度、类型与错误码。共 2416 项。另测超时、截断和重复提交。未证明内核状态、权限、多写入者一致性或崩溃恢复。 在 2416 项后增加 600 组 VNI、MAC 与 JSON 结构组合和 320 组 VXLAN 操作、方向、接口、端口、地址及 MAC 冲突组合，共 3336 项。内核实测和丢失确认试验独立执行。未证明持续同步、崩溃恢复、多个写入者或跨网段转发。 两个 Cases 上界从 2415、2416 分别增加 920，原 2416 项的 Expected、Observed 和 PostOK 与 4f310e4 完全相同。

[设计](DESIGN.md)、[接口草案](API.md)和[验收规划](ACCEPTANCE.md)保留立项时的约定。已验证边界以当前证据为准。
