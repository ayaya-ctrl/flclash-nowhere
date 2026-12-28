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
- 本地测试（与 CI 同口径：定向过滤 + 补丁触及 crate 的全量 lib
  套件 + xtask 全量门禁；在打过补丁的 Concord 树内跑）：

  ```sh
  cargo test --locked -p concord-config --lib ajson
  cargo test --locked -p concord-config --lib share_link
  cargo test --locked -p concord-config --test golden
  cargo test --locked -p concord-proxy --lib nowhere
  cargo test --locked -p xtask
  for p in concord-config concord-proxy concord-group concord-common \
           concord-api concord-controller concord-engine concord-proto \
           concord-tls concord-quic concord-inbound concord-mitm \
           concord-rules; do
    cargo test --locked -p "$p" --lib
  done
  cargo run --locked -p xtask -- schema --check
  cargo fmt --all --check
  cargo clippy --locked -p concord-api -p concord-common -p concord-config \
    -p concord-controller -p concord-engine -p concord-group \
    -p concord-proto -p concord-proxy -p concord-quic -p concord-tls \
    -p concord-inbound -p concord-mitm -p concord-rules \
    -p xtask --all-targets -- -D warnings
  ```

  integration tests（`crates/*/tests/`）除 config 的 golden 外
  CI 不跑（多套需要网络/UDP/TUN 或起进程，hosted runner 不可靠），
  属本地/手动门禁——改动触及时请本地补跑并在 PR 里说明。
- 打包脚本改动还要过：`bash -n`、shellcheck（CI 同版本）、两脚本
  shared-source-check 块字节一致、以及
  `bash packaging/build-libconcord.sh --check-source-only` 与
  `bash packaging/swap-and-sign.sh --check-source-only`
  （注意 check-only 的 full-pin 只指源码/记录 pin，不判定
  release-grade）。

- 不要提交订阅链接、token、真实节点、keystore 或密码；示例配置只用
  `example.com` 与明显的示例 key。
- 协议行为以 Nowhere 上游为准：与上游不一致处要在补丁注释里写明理由，
  并在 REPORT.md 记录验证方式（单元向量 / loopback / 真机）。
