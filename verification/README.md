# 有限域契约验证

- 实现提交 `2b686421fb8551c4430245d7f72bd7188cba6936`，工具 `k v0.4.1-65-gaa152f5 (runtime ad0b647c1a57)`
- [端到端程序](../tests/e2e.k) 通过。验证范围为解析 CNI 1.0.0 结果，按网络命名空间路径和接口名选择唯一接口，保留每种地址族至多一个 CIDR 和同族网关，显式释放本地描述。限 1 MiB、256 个接口和 512 条地址记录，每条须显式关联接口。只检查连接描述，未执行 CNI 插件、修改 Linux 网络、验证路由或 DNS。
- [独立判据及枚举](model.k) 生成 336 个观察值，期望为真的有 9 个，为假的有 327 个。
- 输入边界为四种 IP、七个前缀长度、三种网关及四种接口关联与重复情形。检查双栈前缀、地址有效性和失败状态不变。另测同名接口跨命名空间隔离、删除和重放。
- 契约文件 SHA-256 为 `00f6ed0d0ec012041b56cdeb74b24c97863ba45e1b1d28e91bb6e3baf9dcf3cc`。

## 结果

```text
states: 671 generated, 336 distinct, 0 left on queue, depth 2
actions (times enabled): Done=335 Evaluate=335
VERDICT: PASS
states: 673 generated, 337 distinct, 0 left on queue, depth 2
actions (times enabled): Done=336 Evaluate=336
VERDICT: PASS
```

TLC 穷举前 N−1 和全部 N 个观察值。每个编号由 K 测试程序的循环确定。每行包含编号、独立预期、实际判定与后置条件。模型校验判定相符且后置条件成立。检查对象是实际 K 代码在有限域内的结果表，不覆盖未枚举输入、真实并发交错、编译器正确性或外部服务行为。

## 反例

在临时副本把 `width > n * 8` 改为 `width >= n * 8` 后，第 24 号观察值出现反例。预期 1，实际 0，后置条件 0。模型中反转 Observed 判断也触发 ContractHolds 违规。原始源码未被更改。

## 复核

运行 `k run tests/e2e.k` 和 `k run verification/model.k`。正式复核使用 kense 主仓库的 [验证脚本](https://github.com/kense-labs/kense/blob/main/ecosystem/verify.py) 和 dmoka/skills 的 model-check-design 工具。
