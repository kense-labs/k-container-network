# k-container-network

K0972 · 网络连接描述 · **实验性实现** · [MIT](LICENSE) · [生态目录](https://github.com/kense-labs/kense/tree/main/ecosystem)

解析 CNI 1.0.0 结果，按网络命名空间路径和接口名选择唯一接口，保留每种地址族至多一个 CIDR 和同族网关，显式释放本地描述。限 1 MiB、256 个接口和 512 条地址记录，每条须显式关联接口。只检查连接描述，未执行 CNI 插件、修改 Linux 网络、验证路由或 DNS。

## 使用与验证

在消费项目运行 `k add kense-labs/k-container-network` 和 `k lock`，然后在源码中使用 `import container_network;`。

[实现](container_network.k) · [端到端示例](tests/e2e.k) · [验证记录与反例](verification/README.md)

~~~sh
k install --locked --offline
k test --locked --offline
k verify
k build --locked --offline
~~~

四种 IP、七个前缀长度、三种网关及四种接口关联与重复情形。检查双栈前缀、地址有效性和失败状态不变。另测同名接口跨命名空间隔离、删除和重放。

[设计](DESIGN.md)、[接口草案](API.md)和[验收规划](ACCEPTANCE.md)保留立项时的约定。已验证边界以当前证据为准。
