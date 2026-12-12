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
