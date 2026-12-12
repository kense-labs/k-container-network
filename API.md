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
- 快照提供下一跳决策。快照本身不执行内核写入，不包含租约过期计时、隧道封装和 UDP 接口。多个地址族须用不同快照，不提供跨表原子性。

## 从 Node 列表和事件维护 host-gw 快照

RouteStream 保存单一集群和地址族的节点身份、资源版本、路由快照和本机可用标志。调用者须从同一有序来源串行提供事件。每次发出请求前复制 table.serial 和 version，回包时原样传回。资源版本只比较相等性。

- list_nodes(body, cluster, link, local, expected, state) 接收完整 v1 NodeList。local 是本机名，expected 为发请求时的本地快照序号，首次为 0。拒绝非空 continue。初次需要本机 host-gw 租约。最多缓存 65 个节点，包含未启用 host-gw 的节点。
- watch_nodes(expected, cursor, status, body, state) 接收一次完整 Watch 响应。每行一个 JSON 事件，末尾须有换行。最多 128 条、1 MiB。支持新增、修改、删除及书签。空响应保持原状态。成功时按批次最终状态校验路由冲突、递增序号并更新游标。删除或停用本机时撤回全部远端路由，local_ready 变为 false，此时 table.local 仅用于保留范围。
- 仅纳入 flannel.alpha.coreos.com 下 kube-subnet-manager 为 true 且 backend-type 为 host-gw 的节点。按地址族从 spec.podCIDRs 或 spec.podCIDR 选择子网，从 public-ip 或 public-ipv6 读取下一跳。调用方负责提供正确集群的可信 Node 流。
- 11 表示格式错误，12 表示事件身份冲突，13 表示分页未完成。HTTP 或流内 410 置 expired 并保留旧表，必须重新列举。其余失败保留已发布快照，身份冲突或事件缺口后应重列，不跳过问题事件。不能检测调用方用当前游标重新标记的同 UID 乱序数据，不跨进程持久化，调用方显式调用 sync_routes 才下发到内核。

## Linux 路由下发

sync_routes(handle, device, ms, table, state) 使用调用者独占的已连接 NETLINK_ROUTE 套接字。仅支持小端 Linux。调用者提供已验证的完整 GatewayTable、节点网卡索引、1 至 60000 毫秒的单操作超时和初始为空的 KernelRoutes。K 标准库负责收发。当前 POSIX 运行时的 handle 等于文件描述符加一。调用方负责套接字创建、权限、关闭、独立网络命名空间和串行调用。不要传入其他协议或共享套接字。只读使用已发布的状态，不直接修改内部字段。

主表使用协议号 242 和 metric 4242，要求本部署独占这组配置。先撤回本实例确认安装且不再需要的路由，再以独占创建方式添加缺少的路由。不覆盖已存在的路由。内核每次确认后更新 installed，全部成功后才推进 committed。相同目标无需重复发送。各次调用要求更高的快照序号，设备、本机名和范围不可变。

返回 0 表示全部确认。负数为内核错误码，先前成功的操作保留。6 表示过期，8 表示作用域错误，15 表示参数、套接字或序号容量问题。14 表示没有可靠回执，uncertain 将阻止再次写入，必须由调用方先核对实际内核状态。无自动重试、启动时路由接管、整批回滚或其他写入者并发修改保护。仅在独立测试网络内联测，未实现路由转储及崩溃后对账。

## Linux IPv4 VXLAN

创建 RouteStream 时指定 vni 为 1–16777215，默认 0 沿用 host-gw。list_nodes 与 watch_nodes 读取受管节点的 vxlan 后端、public-ip 和 backend-data。要求 VNI 一致、VtepMAC 为非零单播且互不重复。stream_vtep 从有效快照提取节点。

Overlay 指定物理网卡、预留的空闲接口索引、地址池、底层网段、本节点与隧道参数。默认 VNI 1、端口 8472、MTU 1450。调用者应根据链路 MTU 调整。tunnel_link 创建专用设备及 /32 地址。sync_tunnel 按版本核对同一来源的不可变快照，先撤销过期条目，再逐个添加远端转发表项、永久邻居及 onlink 路由。tunnel_peer 可在停机时按完整端点逆序释放。清空远端后调用 tunnel_link 删除地址和设备。删除按 Tunnel 中记录的实际设备执行，配置参数只在创建时生效。

要求专用已连接 NETLINK_ROUTE 句柄，调用者独占设备及状态。每步等待 1–60000 毫秒。返回 0 成功，负数为内核错误，6 表示过期或重复，8–10 表示作用域或端点冲突，14 表示回执不明须停止并独立核对内核，15 表示输入或阶段错误。已确认操作不会自动回滚，明确拒绝后可从记录的步骤继续或逆序删除。单流最多 64 个远端，同一底层网段，不支持任意并发修改或重启后接管已有设备。

## 双栈 VXLAN

IPv6 使用独立的 RouteStream、Tunnel、接口索引和套接字。地址池和底层链路须同族。IPv6 流从 podCIDRs 选择 IPv6 子网，只读取 public-ipv6 和 backend-v6-data。两个地址族可共享 VNI 和 UDP 端口。缺失或错配的 IPv6 数据导致本次 IPv6 列表或事件批次失败，保留上一次快照。

IPv6 默认设备名为 flannel-v6.加 VNI，超过 4 位的 VNI 使用 vxlan6. 前缀以符合设备名长度限制。为隧道配置 /128 本地地址。MTU 允许 1280–65465，调用方须预留外层头部空间。底层 MTU 为 1500 时测试分别设置 IPv4 为 1450、IPv6 为 1430。比较隧道端点冲突时按地址字节判重。两个地址族独立提交，不保证跨族原子性。

## 进程重启后恢复 VXLAN

创建时可给 Overlay.owner 设置稳定的 1–128 字节可见 ASCII 标识。空值沿用原流程，不能恢复。指定标识后，tunnel_link 在独占创建设备成功后再单独设置接口别名 kense: 加标识，等待确认才添加地址。标识应区分部署和设备所有者，不能作为认证凭据。

recover_tunnel(fd, ms, cfg, prior, out) 使用新开的、专用且已连接的 NETLINK_ROUTE 套接字。prior 来自上一次确认后的完整节点记录。out 必须是空 Tunnel。恢复时须保证旧进程已退出，当前进程独占此设备。依次读出链路、地址、转发表、永久邻居和路由。核对设备索引、别名、MAC、MTU、VXLAN 参数和受管条目。每类最多 128 个小于 65536 字节的数据报，读取等待预算 1–60000 毫秒。

成功返回 0，out 记录已确认端点，不继承旧版本号。使用新 RouteStream 重新列举并调用 sync_tunnel。失败时不修改 out 或内核，关闭本次套接字后再决定如何处理。14 表示响应不完整或不确定，20–24 分别表示链路、地址、转发表、邻居和路由不符。不会接管部分写入、缺失或归属不符的设备。五次读取没有跨表原子性，假设无并行修改。

调用者负责原子保存每次确认后的完整记录，并提供同一设备的可信标识。若写入中途崩溃且记录与内核不再一致，应独立核对。设备已被移除或主机已重启时需走新建流程。

## Flannel 子网文件

SubnetFile 保存网络和已掩码的本地子网，按 IPv4、IPv6、MTU、ipmasq 排列。decode_subnets 按同一顺序接收六个文件值并写入结果，禁用族传两个空串。本地地址须为网络首地址加一，每族限单网段，子网必须在集群范围内。IPv4 前缀为 1–30，IPv6 为 1–126。MTU 上限 65535，含 IPv6 时下限 1280，否则为 68。

encode_subnets 以首个主机地址输出文件内容，save_subnets 在已有父目录内原子替换文件。0 成功，25 数据无效，26 写入失败。失败保留原输出。调用方管理目录和权限，串行写入。未处理旧版逗号列表、缺失 MTU 或任意非首位主机地址。

## k-ipam

编译 `k build cmd/ipam.k -o build/k-ipam`。在独占的 Linux 测试网络使用，预先建立受信任的私有目录 /var/lib/cni/k-ipam。不得与其他分配器共用地址池。此插件只管理地址，bridge 负责网卡与路由。

- CNI 1.0.0，支持 VERSION、ADD、CHECK、DEL。读取 CNI_COMMAND、CNI_CONTAINERID、CNI_IFNAME 和标准输入。使用 ipam.type 为 k-ipam，ranges 每族一个集合，每集合一个仅含 subnet 的对象。可选 routes 接受 dst 和同族 gw。限输入 65536 字节，路由编码至多 4096 字节。只支持动态分配，不处理静态请求和扩展参数。
- ipam_run(root, body, cmd, id, iface, reply, wait_ms) 在同一网络按容器和接口分配。网络名和容器 ID 限 128 字节，接口名限 15 字节。网络地址与首个主机地址保留，IPv4 广播地址保留。取各族均可用的首个空位，每网络最多 1024 个。重复 ADD 返回原地址，CHECK 核对租约，删除不存在的租约也成功。
- 每个网络的前缀与顺序固定。更换前先停止调用并清空租约，再迁移账本。文件通过同目录原子替换写入，符号链接锁由所有写入者协作使用。进程异常退出残留的锁会阻止后续写入，需在确认没有写入者后由管理员处理。未提供自动垃圾回收、磁盘故障恢复或跨主机同步。
- 成功返回 0，失败保持 reply。27 请求无效，28 账本损坏或作用域不一致，29 缺租约，30 地址耗尽，31 文件错误，32 获取锁超时。CNI 错误码为 100 加上述值。

## k-flannel

运行 `k build cmd/flannel.k -o build/k-flannel`。这是针对 Linux K3s 网桥配置的 CNI 1.0.0 元插件。支持 VERSION、ADD、CHECK、DEL。测试时将 k-flannel、k-ipam 和上游 bridge 放在 /opt/cni/bin，创建受信任的 /var/lib/cni/k-flannel 与 /var/lib/cni/k-ipam 目录，设置 CNI_PATH。每个网络使用独占地址池。

- flannel_input 读取最多 65536 字节 JSON。type 为 k-flannel，delegate 支持 bridge 名称和 isGateway、isDefaultGateway、hairpinMode、forceAddress 四个布尔项。使用固定的 k-ipam 和 bridge。flannel_ranges 读取子网文件内容并恢复网络前缀，bridge_config 生成地址范围、集群路由、MTU 与地址转换配置。
- flannel_run 从环境读取 CNI_COMMAND、CNI_CONTAINERID、CNI_IFNAME 和 CNI_NETNS。ADD 在调用 bridge 前保存规范记录，重复 ADD 被拒绝。即使上游调用失败也保留恢复记录，调用方按 CNI 生命周期执行 DEL。CHECK 要求 prevResult，校验地址族、子网、网关和接口后交给 bridge 核对。
- CHECK 和 DEL 使用保存的计划，不依赖当前 subnet.env。非空命名空间路径必须与记录一致。DEL 仅在委托成功后移除记录，记录不存在时重复 DEL 成功。每个网络、容器、接口组合以符号链接互斥，进程异常退出遗留的锁需停止相关操作后人工核查。
- 25 子网异常，32 锁不可用，33 请求错误，34 记录已存在，35 记录或身份错误，36 委托失败，37 超时或输出过长，38 网络结果不符，39 存储错误。CNI 错误码另加 100。固定路径 bridge 的等待上限为 15 秒，标准输出限 1 MiB。
- 仅覆盖单网桥配置，每族一个子网。未实现完整 Flannel 守护进程、任意委托插件、运行时扩展参数、端口映射、带宽整形或旧版缓存迁移。

save_subnets 现使用 POSIX 原子替换，新文件模式为 0644，替换已有普通文件时保留低九位权限。父目录须已存在且受信，拒绝末级链接，不保留所有者或 ACL。
