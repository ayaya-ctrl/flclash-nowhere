# flclash-nowhere

把 [Nowhere](https://github.com/NodePassProject/Nowhere) 协议整合进 [FlClash](https://github.com/chen08209/FlClash) 的 Concord 内核：在 Clash YAML 中新增 `type: nowhere` 出站，支持 TCP（TLS 1.3）与 UDP（QUIC）双载体、Morph 掩码（grade core + cipher aes + prelude-policy fade）。另支持 Anywhere 的 ajson 订阅直导入：订阅转换与 proxy-provider 内容均可解析 ajson（Nowhere 节点默认 morph/core/aes/fade），ajson 文档本身不是 profile、校验层会拒绝并逼 app 走转换（详见 REPORT.md 的 ajson 章节，含带 `User-Agent: Anywhere` + `X-Anywhere-Format: ajson/1` 双头的 provider 包装模板）。

Nowhere protocol integration for FlClash's Concord core: adds a `type: nowhere` outbound to Clash YAML, with TCP (TLS 1.3) and UDP (QUIC) carriers and Morph masking (grade core, cipher aes, prelude-policy fade). It also reads Anywhere's ajson subscription format where a subscription's proxies are taken (subscription conversion and proxy-provider content), defaulting Nowhere nodes to morph/core/aes/fade; an ajson document loaded as a profile is refused so the host falls back to converting it (see the ajson section of REPORT.md, including a provider wrapper template carrying the `User-Agent: Anywhere` + `X-Anywhere-Format: ajson/1` headers).

## 基线 / Baseline

- FlClash 0.9.7，Concord 子模块 commit `75f4014f32e149732979cf167485820199263400`
- Nowhere v3.6.2（协议层与 v3.6.1 线格式兼容）

## 内容 / Contents

- `nowhere-concord-097.patch` — 对 Concord 的完整整合补丁（apply 到上述 Concord commit）
- `REPORT.md` — 整合、互通测试与四轮性能审计报告
- `docs/` — Nowhere 协议与 Concord 架构源码笔记
- `packaging/` — libconcord.so 交叉编译与换库重签脚本（签名密钥自备，见下）

## 配置示例 / Example

```yaml
proxies:
  - name: nowhere-tcp
    type: nowhere
    server: example.com
    port: 8848
    key: "0123456789abcdef0123456789abcdef"  # 32 位小写 hex Shared Key
    network: tcp        # tcp | udp
    morph: true
    grade: core         # core | full
    cipher: aes         # aes | chacha
    prelude-policy: fade
    udp: true
```

可选字段：`sni`、`pin`（自签证书 leaf SHA-256 指纹）、`skip-cert-verify`。

## 构建 / Build

1. 克隆 Concord 到上述 commit，`git apply nowhere-concord-097.patch`。
2. 用 Android NDK r28c 交叉编译 `libconcord.so`（arm64-v8a）：`packaging/build-libconcord.sh`（需设置 `ANDROID_NDK_HOME`）。
3. 取官方 FlClash 0.9.7 arm64 APK，替换 `lib/arm64-v8a/libconcord.so` 后用自己的 keystore 重签：`packaging/swap-and-sign.sh`（需设置 `KEYSTORE_PATH` 与 `KEYSTORE_PASSWORD` 环境变量）。

注意：重签后签名与官方版不同，安装前需先卸载官方版（先备份配置）；后续自建包之间可覆盖安装。

Note: re-signed builds differ from the official signature; uninstall the official app first (back up your config), subsequent self-built packages overlay each other.

## 许可证 / License

GPL-3.0。FlClash/Concord 为 GPL-3.0，Nowhere 为 GPL-3.0-only；本仓库的补丁与文档按 GPL-3.0 发布，移植代码保留上游版权与 SPDX 声明。详见 [LICENSE](LICENSE)。

GPL-3.0. FlClash/Concord are GPL-3.0 and Nowhere is GPL-3.0-only; this repository's patch and documentation are released under GPL-3.0, with upstream copyright and SPDX notices preserved in ported code. See [LICENSE](LICENSE).

上游 / Upstream: [FlClash](https://github.com/chen08209/FlClash) · [Nowhere](https://github.com/NodePassProject/Nowhere) · [anywhere-rs](https://github.com/NodePassProject/anywhere-rs)
