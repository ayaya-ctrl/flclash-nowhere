# Contributing

这个仓库只维护一份对 Concord 的补丁（`nowhere-concord-097.patch`）、
打包脚本与文档；Concord/FlClash/Nowhere 本体的问题请去各自上游。

- 改补丁前先确认基线：FlClash v0.9.7（`d488ab6`）的 Concord 子模块
  commit `75f4014f32e149732979cf167485820199263400`。补丁必须能干净
  apply 到该 commit（CI 会验证）。
- 改动 vendored crate（`vendor/`）必须在同一提交里给
  `vendor/PATCHES.md` 补登记行（两张表 + 文件清单 bullet），
  否则上游的 `vendor_patches` 检查会失败。
- 改配置层字段时同步再生 schema（`cargo run -p xtask -- schema`），
  CI 跑 `schema --check`。
- 本地定向测试：

  ```sh
  cargo test --locked -p concord-config --lib ajson
  cargo test --locked -p concord-proxy --lib nowhere
  cargo run --locked -p xtask -- schema --check
  ```

- 不要提交订阅链接、token、真实节点、keystore 或密码；示例配置只用
  `example.com` 与明显的示例 key。
- 协议行为以 Nowhere 上游为准：与上游不一致处要在补丁注释里写明理由，
  并在 REPORT.md 记录验证方式（单元向量 / loopback / 真机）。
