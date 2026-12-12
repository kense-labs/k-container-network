# 网络连接描述验收用例

状态为**待实现、未执行**。测试记录以 `K0972` 为前缀。

| 编号 | 准备和操作 | 预期结果 |
| --- | --- | --- |
| 01 | 为网络连接描述构造最小有效镜像或运行参数，调用 connect_network。对照组覆盖本地镜像与短生命周期实例。分别保存输入和输出 | 检查对象状态及事件的可观察结果。用本地服务和小镜像验证摘要、层顺序和停止清理 |
| 02 | 给 `connect_network` 传入超出声明范围的镜像或运行参数，检查 `network_diagnostic` | 启动失败后回收临时资源 |
| 03 | 在独立上下文中重放 01，交错执行一次失败路径 | 两份输入互不污染，成功样本仍符合 01，未遗留资源 |

验收依据为「用本地服务和小镜像验证摘要、层顺序和停止清理」。需保存实际输入、预期结果和可重复的运行命令。仅提交文档不能视为验收通过。

## VXLAN 验收

- tests/e2e.k 核对设备名称、网络序端口与 VNI 隔离。在 3 个写入阶段分别模拟内核拒绝和丢失确认，检查不提前记录成功、不在结果未知时继续写入。
- [双机测试](https://github.com/kense-labs/kense/tree/main/ecosystem/checks/vxlan)从隔离 Kubernetes API 获取节点，回放删除和重建，分别核对 VXLAN 设备收发、跨节点 UDP 和 HTTP、撤销时 TCP 不可达、陈旧操作拒绝及设备清理。

## 双栈 VXLAN 验收

- tests/e2e.k 验证同一个节点的两套子网及 MAC 地址，缺失 IPv6 注解不得借用 IPv4 注解，错误 VNI 保留旧快照，错误地址族不写入隧道。
- [双栈实测](https://github.com/kense-labs/kense/tree/main/ecosystem/checks/dual-vxlan)使用两台独立 Linux 客体，每台同时运行同 VNI 的两个隧道。在 IPv6 路由撤回时验证 IPv4 双向交换节点身份，并检查两个地址族各自的 HTTP、UDP、清理及冲突处理。

## 控制器重启验收

- tests/e2e.k 检查截断、重复别名、错误序号、中断标志、重复记录、缺失记录、缺失结束消息和额外结束消息。回环对端只收到读取链路的请求，失败不发布状态。
- [双机实测](https://github.com/kense-labs/kense/tree/main/ecosystem/checks/controller-restart)在控制器被终止后用原有 VXLAN 新建跨沙箱连接，拒绝错误归属和过期 MAC，核对五类内核记录，恢复后清理已删除节点并继续处理 API 中断、节点删除与重建。

## Flannel 子网文件

[端到端测试](tests/e2e.k)逐字节核对双栈文件，覆盖 IPv6 压缩、IPv4 /30、写入失败和非法子网回滚。[模型](verification/model.k)另枚举 1536 组字段，核对成功编码与失败保留。详见[有界结果](verification/README.md)。

## k-ipam

[纯 K 测试](tests/e2e.k)校验真实文件读写、路由输出、重复分配、地址耗尽、接口隔离、锁冲突、逐字节截断、释放及复用。[有限域模型](verification/model.k)增加 2592 条四步历史，逐步核对两个所有者的租约、状态与响应。[验证结果](verification/README.md)记录两个上界和源代码反例。

## k-flannel

[端到端程序](tests/e2e.k)核对 K3s 默认网桥参数、每个截断位置、非法委托参数、错误的命名空间和网关、CHECK 原结果转发。[模型](verification/model.k)独立构造记录，验证双栈、开关、标识和异常情形。两组上界与源码变异结果见[验证记录](verification/README.md)。
