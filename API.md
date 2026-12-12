# 网络连接描述接口草案

建议导入名为 `container_network`。以下为讨论用伪签名，未承诺 K ABI。

```text
connect_network(input, options) -> Result
network_diagnostic(error) -> Diagnostic
```

| 契约 | 含义 |
| --- | --- |
| 输入 | 镜像或运行参数，首个夹具使用「为网络连接描述构造最小有效镜像或运行参数，调用 connect_network。对照组覆盖本地镜像与短生命周期实例」 |
| 成功 | 返回对象状态及事件，可按[验收用例](ACCEPTANCE.md)复核 |
| 失败 | 保留错误分类和出错上下文。启动失败后回收临时资源 |
| 生命周期 | 调用方持有输入。跨调用保存的数据须显式复制或转移所有权 |

## host-gw 路由快照

Lease 依次包含节点名 node、Pod 子网 subnet 和该节点的同链路下一跳 via。每张 GatewayTable 只管理一个地址族，由调用方串行维护。

- replace_gateways(serial, cluster, link, local, rows, out) 以完整远端节点列表替换快照。cluster 为集群 Pod CIDR，link 为节点直连网段，local 为本机租约。两网段必须同族且不重叠。子网使用网络地址，前缀范围为 1 到地址位数减 2，节点子网须严格包含在集群范围内。支持 IPv4 和十六进制 IPv6。调用方负责使用可信的邻居信息并验证实际二层可达性。
- 初始序号为 0，调用方提供正数且严格递增的顺序号。快照固定集群 CIDR 文本、链路 CIDR 文本和本机名。最多 64 个远端节点。节点名、网关地址或子网冲突时整批拒绝。成功返回 0，空列表撤回所有远端路由。失败保持旧快照。6 表示过期，7 表示容量不足，8 表示范围或本机信息无效，9 表示远端租约无效，10 表示冲突。
- gateway_for(table, destination, out) 查找远端 Pod 地址所属租约。无匹配、本机地址、子网基址或 IPv4 广播地址返回 false 并保留输出。调用方只读取成功发布的快照，不直接修改内部前缀。
- 快照提供下一跳决策。没有内核路由增删、Kubernetes 订阅、租约过期计时、隧道封装和 UDP 接口。多个地址族须用不同快照，不提供跨表原子性。
