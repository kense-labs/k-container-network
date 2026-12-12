# 有限域契约验证

- 实现提交 `feed763a9ae3ade4f35afaef29558670939cfaee`，工具 `k v0.4.1-65-gaa152f5 (runtime ad0b647c1a57)`
- [端到端程序](../tests/e2e.k) 通过。验证范围为解析 CNI 1.0.0 结果，按网络命名空间路径和接口名选择唯一接口，保留每种地址族至多一个 CIDR 和同族网关，显式释放本地描述。限 1 MiB、256 个接口和 512 条地址记录，每条须显式关联接口。增加 host-gw 路由快照。按地址族分别维护最多 64 个远端节点。只接受递增序号，固定作用域并拒绝重叠子网或重复下一跳，失败保持旧表。库不执行 CNI 插件。 新增完整 Kubernetes NodeList 和有限 Watch 批次，读取 Flannel host-gw 注解及单栈或双栈 Pod 子网。以 UID 隔离重建，以游标和本地序号隔离旧请求，410 后要求重新列举。 新增 Linux 小端 NETLINK_ROUTE 已连接套接字上的 host-gw 差异下发。独占创建并按逐条回执维护已安装集，回执不明时停止。
- [独立判据及枚举](model.k) 生成 2416 个观察值，期望为真的有 283 个，为假的有 2133 个。
- 输入边界为四种 IP、七个前缀长度、三种网关及四种接口关联与重复情形。检查双栈前缀、地址有效性和失败状态不变。另测同名接口跨命名空间隔离、删除和重放。 保留 336 项。新增 8 个子网、8 个下一跳、4 个节点名与 3 个序号的 768 项组合，穷举一个 /24 的 256 个目标，并以 32 项组合检查双节点冲突和作用域隔离，共 1392 项。另测 IPv6、更新、撤回及 64 和 65 条容量边界。未证明内核转发、并发发布、任意输入或实际邻居可达性。 保留 1392 项，增加 4 种事件、4 种 UID、下一跳、后端、序号、游标和 HTTP 过期状态组合的 512 项，共 1904 项。另测截断、整批回退、书签、分页拒绝和过期后恢复。依赖单一有序来源，未证明任意事件交错、网络或内核行为。 在 1904 项后加入 512 组路由消息和回执条件，覆盖 IPv4 与 IPv6、添加与撤回、成功与内核拒绝、回显长度、序号、请求头、长度、类型与错误码。共 2416 项。另测超时、截断和重复提交。未证明内核状态、权限、多写入者一致性或崩溃恢复。
- 契约文件 SHA-256 为 `9b604074f8c2cd1b0f46cc6cb495f6bed8b7690c4b625cbd43836aa821f7ebab`。

## 结果

```text
states: 4831 generated, 2416 distinct, 0 left on queue, depth 2
actions (times enabled): Done=2415 Evaluate=2415
VERDICT: PASS
states: 4833 generated, 2417 distinct, 0 left on queue, depth 2
actions (times enabled): Done=2416 Evaluate=2416
VERDICT: PASS
```

TLC 穷举前 N−1 和全部 N 个观察值。每个编号由 K 测试程序的循环确定。每行包含编号、独立预期、实际判定与后置条件。模型校验判定相符且后置条件成立。检查对象是实际 K 代码在有限域内的结果表，不覆盖未枚举输入、真实并发交错、编译器正确性或外部服务行为。

## 反例

在临时副本把 `reply[8..12] != request[8..12] || reply[20..36] != request[..16]` 改为 `reply[20..36] != request[..16]` 后，第 1920 号观察值出现反例。预期 0，实际 1，后置条件 0。模型中反转 Observed 判断也触发 ContractHolds 违规。原始源码未被更改。

## 复核

运行 `k run tests/e2e.k` 和 `k run verification/model.k`。正式复核使用 kense 主仓库的 [验证脚本](https://github.com/kense-labs/kense/blob/main/ecosystem/verify.py) 和 dmoka/skills 的 model-check-design 工具。
