# Nowhere 整合进 FlClash（Concord）— 报告

## 当前状态（2026-12-29，nowhere17）

基线 FlClash 0.9.7 / Concord `75f4014f32e149732979cf167485820199263400` /
Nowhere v3.7.1。当前包 **FlClash-0.9.7-nowhere17-arm64.apk**
（50,140,052 字节，SHA256
`ace720647ac7abfe9ac1ab3f36d2aecbc5867690a2b582bcf8c0a8b26445e6ad`，
libconcord.so 36,256,968 字节 SHA256
`841e7134bba94512aaf278ea0a3f6015e66ab5ce1d20651069b6131c5788c5df`，
补丁 nowhere-concord-097.patch 1,768,854 字节（251 文件）SHA256
`fd027c0d463e48b34acc970836d14379809fbcd2d4b8e1b7b7e2fda38a53a3f1`
（fuzz seed 一文件以 GIT binary 表示），
build 脚本 SHA256
`f39cf8936ec21926b0baa0f05850e60f9e0f83fc71895f85f9e0a6b24a3a9447`，
swap 脚本 SHA256
`298ecc4cf347a7d7fa1b5958405c353855db0e7cd3b9d0b834217d10e055c478`，
两脚本默认标签即 nowhere17；ci.yml 本地副本已更新
（版本 nowhere17、floors 按第十一轮实测 85% 重算：config 467、
nowhere 132，新增 android-check job），release-grade: yes，
同 keystore 签名可覆盖安装 nowhere16，签名证书 SHA256 指纹
`d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a`，
701 条目逐条 SHA256 仅 `lib/arm64-v8a/libconcord.so`
与官方不同，apksigner v2+v3、zipalign -P16 通过，
PT_LOAD 全 0x4000。nowhere17 为第十一轮审计修复
（P0 VMess partial frame 明文泄漏、P1-1~P1-17 与 P2 精选：
masked 读去 memset、池速率 credit/deadline/sibling/backoff、
standby 主动过期与全局预算、DATAGRAM 512KiB 准入背压、
全局 probe 上限、fancy 分级预算全覆盖、订阅放大面封顶、
nowhere 链接语义对齐 AnywhereKit、TLS in-place seal、
chacha20 opt-3、AES 16/8 块批、CI android check 与版本门禁），
逐项见文末「第十一轮审计修复（nowhere17，2026-12-29）」。
本包为本地包，尚未推送/发布，等用户确认。F-07 定案：
QUIC idle 保持 180s，用户 2026-12-29 决定关闭、不再询问。
行为变化：超限订阅/filter/链接形态由接受变拒绝或跳过
（见文末章节清单）、DATAGRAM 超 512KiB 排队丢最新、
测速并发全局封顶 64、池 standby 主动过期/全局预算 64；
其余为分配/拷贝/锁优化，无 wire 语义变化。仍如实披露的
限制：convert 警告 Dart 不读、编辑器无 nowhere 表单、
签名密钥单份无备份（需离线备份）、QUIC+dialer-proxy
域名 server fail-closed、ajson dns 段不生效、jq 中间值
无硬上界、provider carry-over 未做。QUIC 窗口 16/128MiB、
ACK 每 10 包、关 explicit pacing、DATAGRAM buffer 4MiB、
keepalive 15s、idle 180s 冻结不变，待真机受控 A/B 裁决。
QUIC 数据面 VM 禁 UDP 无法本地互通，靠真机验证；TCP 载体与
v3.7.1 Portal 五组合 loopback 各 5/5（含池命中）。
xtask 194 全绿。发版纪律：打 tag 前 main CI 必须绿跑。
以下为按时间顺序的历史记录，顶部状态与文末章节为准。

## 一句话结论

Nowhere 的客户端（上游叫 Vector，Portal 是服务端）完全可以作为 Concord 的一个
`type: nowhere` outbound 整合：许可证同为 GPL-3.0、Concord 已有全部所需依赖
（tokio/rustls/quinn/aes/chacha20/sha2/hmac）、接入点只有 8 处机械改动。
协议核心（认证、Morph、线格式、配置解析）已写成独立 crate 并通过上游固定
测试向量；剩下的是 Concord 胶水层（TLS/QUIC 传输 + trait 实现）和真机互通测试。

## 完成度清单

| 部分 | 状态 |
|---|---|
| Nowhere 线协议研究（NW3/Morph/认证/帧格式） | ✅ `notes-nowhere-protocol.md` |
| Concord 架构接入点研究 | ✅ `notes-concord-arch.md` |
| v3.6.1→v3.6.2 线协议 diff | ✅ 仅重构，无线格式变化（用户服务端 3.6.1 兼容） |
| 协议核心实现 `nowhere-core`（零依赖） | ✅ 编译通过，16/16 测试过 |
| 上游向量验证（auth/Morph 密钥/AES TCP+UDP/prelude） | ✅ 全部命中 |
| Clash 配置格式设计 | ✅ 见下 |
| Concord 副本合入（config/proxy/common/tls 改动） | ✅ 8 处改动 + tls exporter 接口，见下 |
| Concord cargo check/test | ✅ 定向验证通过，见「编译验证结果」 |
| QUIC 载体（用户 udp 节点） | ✅ 已实现（第二阶段），定向编译/单元测试通过；互通未验证（VM 禁 UDP），见文末 |
| Android 打包 / FlClash UI 表单 | ✅ 换核 APK 已产出（文末）；UI 表单未做（订阅 YAML 直通不需要改 app） |
| 与真实 Portal 互通测试 | ✅ loopback 完成（TCP 路径），见「互通测试结果」；UoT 数据路径受 VM 限制未全验 |

## 协议原理（摘要，详见 notes-nowhere-protocol.md）

- 角色：Vector（客户端）→ Portal（服务端，用户新加坡节点）→ 目标；Egress 是
  远程出口，客户端整合不需要。
- 载体二选一：TCP = TLS 1.3（ALPN `nw3`，每 Flow 一条连接，不复用）；
  UDP = QUIC（单连接多路复用，stream 开 Flow，DATAGRAM 载 UDP 包）。
- 认证：Shared Key（32 位小写 hex，按 ASCII 字节用）经 HMAC 链派生角色钥匙；
  AuthFrame = HMAC(vector_key, transport_byte ‖ TLS exporter)[..16]，绑定连接
  不可重放。无版本字段、无能力协商，靠 ALPN + TLS 1.3 区分。
- Flow：1 字节 FlowStart（0=TCP，1=UDP）+ SOCKS5 式目标地址（域名原样发给
  出口解析），等 1 字节 SetupResult=READY 后才许发载荷（提前发会让 Flow 失败）。
  TCP 载荷裸字节流；UDP body = 目标地址 ‖ 载荷，TCP 载体上用 UoT
  （u16 长度前缀），QUIC 上用 DATAGRAM（4 字节头 + 分片/重组）。
- Morph：配置预共享、不协商的掩码层。TCP 先发 64 字节认证 prelude + 12 字节
  nonce，之后 TLS 流按记录结构选择性 XOR（Core：记录头全掩、appdata 载荷
  不掩；Full：全掩）；UDP 每包 12 字节 nonce 前缀，Core 只掩首 25+尾 16 字节。
  AES-128-CTR 与 ChaCha20 两种 mask cipher，**TCP 与 UDP 的 AES 初始化不同**
  （已在实现中区分并用上游向量验证）。fade 只是 prelude 底图外观，不上线。
  配置不一致时静默失败（挂到握手超时），排障先对配置。
- 证书：Portal 默认自签名（SAN=localhost），客户端靠 `pin`（叶子证书 SHA-256）
  验证；也可 CA 证书 + SNI。**用户节点是哪种、pin/sni 实际值未知，是连通的
  前置未知项。**
- 许可证：上游 GPL-3.0-only，与 Concord（GPL-3.0-or-later）整合兼容；
  移植文件保留版权/SPDX 声明、标注修改。

## 已实现：nowhere-core（`nowhere-core/`）

零依赖 Rust crate（SHA256/HMAC/AES-128/ChaCha20 自实现，合入 Concord 时换成
其已有 crate），模块：

- `auth.rs`：Shared Key 校验、角色钥匙派生、AuthFrame。
- `morph.rs`：Morph 密钥派生、TCP 记录掩码状态机（Core/Full、方向区分、
  任意分片）、UDP datagram 掩码/解掩码、认证 prelude 编解码、fade/full8/low7
  底图策略。
- `wire.rs`：FlowStart/SetupResult、Target 编解码（含域名校验）、UDP body、
  UoT 帧、QUIC DATAGRAM 头与 flow_id 派生。
- `config.rs`：节点选项结构 + `nowhere://` 分享链接解析（默认值 morph 开、
  grade core、cipher aes，省略不等于关 Morph）。

验证：`cargo test` 16/16 通过（Rust 1.100.1，与 Concord 要求的 1.100 匹配），
其中 auth 四组向量、Morph 派生向量、AES TCP/UDP 向量（含 2^40 偏移 seek）、
prelude 固定向量均与上游 `vectors.json`/测试期望值逐字节一致；另有 TCP Core
分片往返、datagram Core 边界长度（1/40/41/42/139/1200）往返测试。
实现中发现并修复一个真 bug：TCP Core 发送侧须在掩码前解析明文记录头、
接收侧在解掩码后解析，状态机已按方向拆分。

## 配置格式设计（Clash YAML）

与上游分享链接/Anywhere 参数对齐，字段 kebab-case，登记为 Concord T1 类型
（先例 naive）：

```yaml
proxies:
  - name: SG-Nowhere-TCP
    type: nowhere
    server: <portal-host>
    port: 8848
    key: "<32位小写hex Shared Key>"
    network: tcp          # tcp = TLS 载体；udp = QUIC 载体
    morph: true           # 默认 true（上游 3.6.0 起）
    grade: core           # core（默认）| full
    cipher: aes           # aes（默认，AES-128-CTR）| chacha
    prelude-policy: fade  # fade（默认）| full8 | low7，仅外观
    sni: ""               # 空 = 用 server；自签名 pin 模式可不填
    pin: "<64位小写hex 证书SHA-256>"  # 空 = 系统 CA 验证
    udp: true             # TCP 载体上 UDP 走 UoT
```

用户现有两条节点（TCP/UDP 各一，8848，Morph 开、AES、fade）迁移时还差三个值：
Shared Key 本身、证书模式与 pin/sni、Anywhere 的 grade 实际值（推定 core，
未验证）。这些不确认，协议全对也连不上且失败是静默超时。

## Concord 合入方案（待批准后执行，详见 notes-concord-arch.md）

必改 8 处：`crates/config/src/proxy/types.rs`（NowhereOpts + ProxyKind 变体）、
`parse.rs`（T1 登记 + parse_nowhere）、`crates/common/src/outbound.rs`
（OutboundKind::Nowhere）、`crates/proxy/src/lib.rs` + `build.rs`（模块+分发）、
新建 `crates/proxy/src/nowhere/`（mod/wire/udp/tests，nowhere-core 代码移植
进来并换用 Concord 已有 aes/chacha20/sha2/hmac）、`cargo xtask schema`
重新生成 schema、`docs/compatibility.md` 加专节。条件改：capabilities.rs
minimal 补必填字段、golden 样例、share_link 支持 `nowhere://`。
不需要新 crate、不改 engine/group/tunnel/api；FlClash app 不改也能用
（订阅 YAML 直通 core），改 app 只为手工编辑表单。

传输层要点（第一阶段 TCP 载体）：
- 每 Flow 一条 TLS 连接：egress.dial →（Morph 开：发 prelude+nonce，套
  TcpMasker 包装流）→ rustls TLS 1.3 + ALPN nw3 + pin verifier → exporter
  → AuthFrame+FlowStart+Target → 等 READY（缓冲早期载荷）→ 裸流转发。
- UDP 走 UoT：同连接上 u16 长度帧，PacketSession 适配 dgram::StreamSession。
- 实例级 Identity + 原子递增 Counter（prelude 防重放），进程重启换 Identity。
- barred/dialer-proxy：TCP 载体天然走 egress.dial；QUIC 阶段须接
  egress.carrier，否则学 mieru 在构建时明确拒绝，不许静默直连。

第二阶段 QUIC 载体：复用 proxy/src/quic.rs::QuicLink + concord-quic；
增量是 Morph UDP socket（逐包 nonce 前缀、GSO/GRO）、auth-on-stream-0
连接共享状态机、DATAGRAM 路由/分片重组/背压。工作量明显大于第一阶段。

## 阻塞（需要用户批准）

复制 Concord 到 `flclash-nowhere/concord` 时触发了系统执行风险检查，明确要求
不得构建/运行/编辑该副本内容，除非用户确认。因此 Concord 合入与
`cargo check -p concord-config -p concord-proxy` 尚未执行。批准后预计：
合入 8 处改动 → 定向 check/test（config 解析、capabilities、nowhere 模块）→
schema 重新生成 → 产出 patch。VM 1.5 CPU/6GB，proxy 首次构建含
BoringSSL/aws-lc C 构建，会慢但可控（限制 jobs、只查涉及 crate）。

## 剩余工作与风险

1. 用户批准后：Concord 合入 + 编译验证（第一阶段 TCP 载体）。
2. 互通测试：需要一个测试 Portal（自建或用户提供测试节点参数；不要用生产
   节点密钥做开发测试）。本地可用上游服务端二进制做 loopback interop，
   但运行上游二进制同样需要批准。
3. QUIC 载体第二阶段（用户 udp 节点要用）。
4. Android 打包：Concord 的 libconcord.so 构建 + FlClash 集成，属发布工程，
   不在本机验证范围；app 表单支持可后补。
5. 最大风险：Morph Core TCP 偏移记账在真实 TLS 分片/部分写下的正确性
   （已用向量+往返测试覆盖核心逻辑，真实流仍需 interop 验证）；证书模式
   未知项；Anywhere grade 默认值未验证。

## 合入与编译验证结果（2026-12-21，用户批准后执行）

合入内容（`concord/` 副本，git 已暂存未提交，patch 在 `nowhere-concord.patch`）：

- `crates/common/src/outbound.rs`：`OutboundKind::Nowhere` + `wire_name` + `is_l3=false`。
- `crates/config`：`NowhereOpts`（含 `skip-cert-verify`，报告初稿未列、合入时补上，避免用户写了静默失效）、
  `ProxyKind::Nowhere`、`type_name`/`server` 臂；`parse/nowhere.rs` 新解析器（Morph 默认开、
  未知 grade/cipher/network/prelude-policy 值 quarantine 而非忽略、`tls`/`alpn`/`client-fingerprint`/
  `reality-opts` 主动 ignore 并说明）；T1 登记 `"nowhere"`；golden t1 样例 + bless 后 json。
- `crates/tls/src/connector.rs`：新增 `TlsConnector::tls13_only` 与 `connect_exporter`
  （rustls buffered 路径导出 32 字节 exporter，label 由调用方给、context 为空 `Some(&[])`；
  非 rustls 后端明确报错不静默回退）。这是原 8 处清单外的一处：Concord 原有抽象不暴露 exporter，
  unbuffered 连接也无导出 API，只能走 buffered 路径。
- `crates/proxy/src/nowhere/`：`mod.rs` 胶水层（egress.dial → Morph prelude+掩码流 → TLS 1.3/ALPN nw3
  → AuthFrame+FlowStart(+Target) → 等 READY 后才返回流，READY 前不发载荷；dial deadline 全程生效；
  实例级 identity + 原子 counter；`network: udp` 构建时明确 unsupported 隔离，不静默走 TCP）、
  `udp.rs` UoT 分帧（与核心 `encode_uot` 逐字节交叉校验）、`auth/cipher/hash/morph/wire.rs`
  为 nowhere-core 逐字移植（仅改模块路径、clippy allow 标注、3 处 clippy 风格修正），
  自实现加密未换 Concord 的 aes/chacha20/sha2/hmac——保向量一致优先，换 crate 列为后续清理项。
- `lib.rs`/`build.rs`/`capabilities.rs` 登记与 minimal 样例；`schema/config-schema.json`
  经 `cargo xtask schema` 重新生成；`docs/compatibility.md` 加 Nowhere 专节。

验证结果（`-j 2`，`CARGO_INCREMENTAL=0`，工具链 1.100.0 按仓库 rust-toolchain 自动安装）：

- `cargo check -p concord-common -p concord-config` ✅；`cargo check -p concord-tls -p concord-proxy` ✅（零警告）。
- `cargo test -p concord-proxy --lib nowhere` ✅ 19/19（含上游 auth/Morph/AES/prelude 向量、掩码流 duplex 往返、UoT 往返、build 行为）。
- `cargo test -p concord-proxy --lib capabilities` ✅ 2/2（nowhere 最小节点可 parse+build）。
- `cargo test -p concord-config --lib nowhere` ✅ 3 个新解析测试；`--test golden` ✅ 3/3（bless 后人工审过 diff）。
- `cargo xtask schema --check` ✅；`cargo clippy -p concord-common -p concord-config -p concord-tls -p concord-proxy --lib -- -D warnings` ✅；`cargo fmt --check`（四 crate）✅。
- 未跑：全 workspace 构建、group/engine 等依赖 crate 测试、xtask 源代码检查全集（tunables/ratchets/stream_policy 等）、
  clippy --all-targets、Android 目标构建。VM 资源所限，按定向范围验证；xtask 检查可能对新增常数/文件行数提出登记要求，合入上游前需补跑。

## 剩余工作（更新）

1. **互通测试**：需要自建测试 Portal（不要用生产节点密钥）。本地 loopback interop 需运行上游服务端二进制，
   另行批准；在此之前「能编译、向量对」不等于「能连通」——Morph Core 偏移记账在真实 TLS 分片/部分写、
   exporter 导出路径、READY 时序都还没被真实对端验证过。
2. **QUIC 载体第二阶段**（用户 udp 节点）：Morph UDP socket、auth-on-stream-0、DATAGRAM 路由/分片；
   核心 datagram 代码已移植并带向量测试，但传输胶水未写，`network: udp` 目前构建期隔离。
3. **Android 打包**：libconcord.so 构建 + FlClash 集成属发布工程；订阅 YAML 直通不需要改 app，
   手工编辑表单（customProxyTypes 等）可后补。
4. **用户节点迁移未知项**（不变）：Shared Key 本身、证书模式与 pin/sni 实际值、Anywhere grade 实际值。
   三个值不确认，协议全对也连不上且静默超时。
5. 后续清理：自实现加密换 Concord 已有 crate；`nowhere://` 分享链接 decode/encode；
   xtask 检查全集与 reference-choices 常数登记。

## 互通测试结果（2026-12-21，用户批准本地自建 Portal 后执行）

方法：上游克隆（v3.6.2）源码构建 Portal（debug，`cargo build --locked -j 2`，未用预编译
二进制/安装脚本），本地生成测试 Shared Key（存 `integration/test-key.txt`，可删；报告不写明文），
Portal 只监听 127.0.0.1 高位端口、自签名证书、pin 取自启动日志。客户端为合入后的
concord-proxy Nowhere outbound（`nowhere/mod.rs` 内 env 驱动的 `#[ignore]` 互通测试，
经公开的 parse+build 路径构造，真实拨号），echo 目标在测试进程内 loopback。
一键复跑：`integration/interop.sh`（Morph 开/关两轮；可传参单轮/单项）。

结果（debug 构建，耗时仅量级参考）：

| 用例 | Morph 开（AES-128-CTR+core+fade，同用户节点参数） | Morph 关 |
|---|---|---|
| TCP echo 1KiB | ✅ ~47ms | ✅ ~4ms |
| TCP echo 4MiB 完整性 | ✅ ~379ms | ✅ ~99ms |
| TCP 8 并发 Flow ×256KiB | ✅ ~590ms | ✅ ~101ms |
| TCP 域名目标（Portal 侧解析 localhost） | ✅ | （同代码路径，未单测） |
| 错误 key | ✅ 失败不挂死，但吃满 10s dial deadline（Morph prelude 认证失败被 Portal 静默丢弃，属上游设计） | ✅ 2.3ms 被拒（TLS unexpected-eof） |
| UDP UoT associate 握手（READY） | ✅ | ✅ |
| UDP UoT echo 全路径 | ⚠️ 未验证：本 VM 禁止一切 UDP sendto（EPERM，含 loopback），Portal 发往 echo 目标的 datagram 被静默丢弃；上游 Vector 对照实验同样被环境拦截，非客户端 bug。帧格式已与上游源码逐项核对（u16 BE 长度 + target‖payload，ATYP 与上游一致）且有单元交叉校验；测试内含环境探针，UDP 可用环境会自动跑全路径 | 同左 |

互通中未发现需修复的 bug；Morph Core 偏移记账在真实 TLS 分片下、exporter 导出、
READY 时序、prelude 防重放均被真实对端验证。Portal 日志仅有客户端未发 TLS
close_notify 的提示（流直接 drop），不影响转发；如需优雅关闭可后续在 shutdown 路径补。

## 剩余工作（互通后更新）

1. **QUIC 载体第二阶段**（用户 udp 节点）：Morph UDP socket、auth-on-stream-0、DATAGRAM
   路由/分片；核心 datagram 代码已移植带向量测试，传输胶水未写，`network: udp` 构建期隔离。
   注意本 VM 禁止 UDP 发送，QUIC 互通验证需换环境或真机。
2. **UoT 全路径验证**：需在允许 UDP 的环境跑 `integration/interop.sh`（探针会自动放行）。
3. **Android 打包**：libconcord.so + FlClash 集成；订阅 YAML 直通不需改 app，手工表单可后补。
4. **用户节点迁移未知项**（不变）：Shared Key、证书模式与 pin/sni、Anywhere grade 实际值。
5. 后续清理：自实现加密换 Concord 已有 crate；`nowhere://` 分享链接；xtask 检查全集。

## 第二阶段：QUIC 载体（2026-12-21，用户选择继续）

`network: udp` 从构建期 unsupported 改为正式支持，配置字段与 TCP 共用
（key/morph/grade/cipher/prelude-policy/sni/pin/skip-cert-verify），无新增字段。
实现严格对照上游 v3.6.2 源码（Vector 侧）：

- **连接复用**：每节点一条共享 QUIC 连接（SessionSlot + 建连锁）；首 Flow 与
  AuthFrame 流水线在 stream 0（auth 不单独发），后续 Flow 只写 FlowStart；
  READY 前不发载荷；SetupResult 非 READY 时连接保留复用，传输错误则弃连接。
  服务端发起流视为方向违规，close(1, "role direction violation")。
- **认证**：QUIC exporter（label `EXPORTER-Nowhere-nw3-Auth`、空 context、32B）
  + transport byte 2，与上游一致；ALPN 必须协商为 `nw3`；证书 pin/skip 语义与
  TCP 侧共用同一 TlsOptions。
- **传输参数**：上游 throughput 档（stream 窗口 4MiB、连接窗口认证前 64KiB
  → 首 Flow SetupResult 后 32MiB、send 窗口 32MiB、bi 流额度 1/uni 0、
  DATAGRAM 收发缓冲各 4MiB、keepalive 15s、idle 120s、BBR 默认参数）。
  Morph 开时 MTU 发现上限 1452−12=1440、endpoint 最大 UDP 载荷减 12。
- **Morph UDP socket**：经 concord-quic 新增的通用 `DatagramSeal` 扩展点接入
  WrappedSocket（`ObfsSpec::Sealed` 工厂，每连接新状态）：12B prelude 在首包前
  独立发出（发送失败不消耗、重试再发），每包 nonce 前缀（ChaCha20 keystream
  切片、近 2^38 上限重播种），Core 短头只掩码头 25B+尾 16B、长头/Full 全掩码，
  接收侧 ≤12B 包丢弃（吞对端 prelude）。
- **DATAGRAM 路由**：flow_id=(stream_id>>2)+1；route 在写 FlowStart 前注册、
  READY 后激活（READY 前到达的数据报丢弃）；DATA/FRAGMENT/CLOSE 帧严格解码；
  分片重组按上游预算（64 槽、10s TTL、4MiB 共享队列预算、冲突删槽、满表淘汰
  最旧）；每 Flow 队列 64；close 先移除 route 再发 CLOSE；控制流作存活信号
  监视（读到任何结果/STOP_SENDING/route cancel 即结束 Flow）。
- 常数已登记 `.agents/reference-choices.md`（Tunables + Wire 常数，basis B 引
  上游 file:line），xtask tunables/reference 检查通过。

与上游的已知偏差（均为 Concord 接口约束，线格式不变）：

1. DATAGRAM 发送用同步 `send_datagram`（缓冲满丢最旧，同 Hysteria2），上游用
   `send_datagram_wait` 背压；poll 型 PacketSession 无法等待。
2. WrappedSocket 密封路径关闭 GSO（每包单独发送），线格式正确、吞吐略低；
   GRO 接收按 stride 逐段解码。
3. 握手/open-flow 超时用 Concord 的 dial deadline（隧道默认 5s），不用上游
   key 派生 handshake timeout（3–30s）与 20s flow setup 超时；错误 key 在
   Morph 开时表现为吃满 deadline 静默超时（同 TCP 侧）。
4. 传输档位固定 throughput，不读上游 `NOW_TRANSPORT_MEMORY_PROFILE` 等 env。
5. 多地址拨号走 Concord 的 dial_each 竞速（上游逐个顺序尝试）。

验证结果（-j 2，定向）：

- `cargo check -p concord-proxy -p concord-quic` ✅ 零警告；
  `cargo clippy --lib -D warnings`（两 crate）✅；`cargo fmt --check` ✅。
- nowhere 单元测试 27 passed / 7 ignored（新增：帧严格解码、route ready 前
  丢弃/CLOSE cancel、乱序分片重组与冲突删槽、UDP prelude 形状、nonce 发生器
  切片与重播种、Morph seal 往返、传输参数镜像、QUIC 节点构建）。
- concord-quic 53 passed；3 个失败是既有真实 UDP socket 测试
  （salamander/release），本 VM 禁 UDP 发送所致，与本次改动无关；新增的
  prelude 顺序测试通过。concord-config 403 passed；capabilities 通过。
- TCP 互通回归（Morph 开一轮）✅ 全过；QUIC 互通三项（TCP echo+并发、
  DATAGRAM echo 含 4000B 分片、错误 key）已并入 `integration/interop.sh`
  （udp 轮次，端口 18850/18851），本机因 UDP sendto 被禁打印 skip，未验证。

未验证项：QUIC 与真实 Portal 的互通（握手/Retry、Morph socket、auth、
DATAGRAM 全路径）、UoT 数据全路径、Android 打包。下一步是 Android 打包
（见 NEXT-STEPS.md 路线 A），打包后按下面清单真机验证。

### 真机验证清单（打包后，手机上测 UDP 节点）

前置：先确认三个迁移未知项（Shared Key、证书 pin/sni 实际值、Anywhere 里
grade 实际值；用户 QUIC 节点已知 Morph 开、AES-128-CTR、prelude fade、端口
8848）。Shared Key 只填进手机上的订阅/YAML，不要发到聊天里。

节点 YAML 模板（占位符替换为真实值）：

```yaml
- name: 新加坡-Nowhere-QUIC
  type: nowhere
  server: <服务器地址>
  port: 8848
  key: <32 位小写 hex Shared Key>
  network: udp
  morph: true
  grade: core        # 以 Anywhere 实际值为准
  cipher: aes
  prelude-policy: fade
  pin: <64 位小写 hex 叶证书 SHA256>   # 或按实际证书模式改 sni/去掉 pin
  udp: true
```

步骤与预期现象：

1. 停掉 Anywhere（不能与 FlClash 同时占 VPN），FlClash 导入含该节点的订阅，
   选中节点。预期：节点不被置灰/警告（network: udp 已正式支持）。
2. 节点测速/延迟测试。预期：约 78ms 量级（与 Anywhere 里 QUIC 节点一致）；
   若一直超时，先查 key/grade/pin 是否与服务端一致（Morph 参数不匹配是
   静默超时，无明确报错）。
3. 浏览器打开任意 HTTPS 站点 + 看一段视频（TCP Flow 走 QUIC stream）。
   预期：正常加载；并发多标签页不卡死（单连接多 Flow）。
4. UDP 验证：用支持 QUIC 的应用（如 YouTube/Chrome 访问 HTTP/3 站点）或
   DNS 查询走代理。预期：正常解析/播放，说明 DATAGRAM 路径通。
5. 切到 TCP 节点（network: tcp）再切回 QUIC 节点各测一次。预期：切换后
   首次请求略慢（新建连接+认证），之后恢复；无残留断流。
6. 飞行模式开关一次或 WiFi↔5G 切换后继续浏览。预期：连接重建后恢复，
   不需要重启 FlClash。
7. （可选）故意改错 key 一位测速。预期：超时失败但不挂死 App；改回恢复。

## Android 打包（2026-12-21，换核路线）

产物：`FlClash-0.9.6-nowhere-arm64.apk`（49,406,131 字节，
SHA256 `4e7b0808495d3b75fe7ca73c37571266db293840954e1bf84b93c248dd190050`），
包名 `com.follow.clash`、versionName 0.9.6、minSdk 24，与官方版一致；
签名为本地新密钥（v2+v3，apksigner verify 通过，zipalign 通过），
**不能覆盖安装官方版**。

路线与验证：

- 官方 APK：GitHub concord-net/FlClash v0.9.6 release 的
  `FlClash-0.9.6-android-arm64.apk`（49,437,143 字节），SHA256 与 release
  digest 一致（`016b7f7d…`）。只替换 `lib/arm64-v8a/libconcord.so`，
  其余文件（含 `libcore_jni.so`、`libconcord_tsnet.so`、Flutter 层）原样保留。
- 内核构建：NDK r28c（28.2.13676358，与 FlClash 官方 ndkVersion 一致，
  dl.google.com 官方渠道）、Rust 1.100.1 + aarch64-linux-android 目标，
  `cargo build --release --locked -j 2 -p concord-android`，官方 release
  profile（opt-z + fat LTO + codegen-units=1 + strip）未降级，耗时 12 分 42 秒。
  环境变量按 Concord CI 的 android-ndk action 设置（API 24 clang、
  CMAKE_TOOLCHAIN_FILE wrapper、BINDGEN sysroot、BORING_BSSL_RUST_CPPLIB=
  c++_static、CONCORD_PRODUCT_NAME=FlClash）。构建脚本
  `packaging/build-libconcord.sh`，换核签名脚本 `packaging/swap-and-sign.sh`。
- ABI 对照（换核前验证）：我们编译的 libconcord.so 34,185,256 字节
  （官方 34,183,480，差 +1,776 字节即 Nowhere 代码），SHA256
  `db1f3b72dd094ffb48d4e59704f04f82ee4dfa70e44616193bc83d2b36af6902`；
  导出符号与官方逐字一致（8 个 concord_* C ABI + blake3 内部符号），
  NEEDED 同为 liblog/libdl/libm/libc，aarch64 stripped。APK 内嵌库哈希
  与构建产物一致，库内含 nowhere 相关字符串 166 处。
- Tailscale：本机构建未带 Go，tsnet 库未重编（构建警告，预期内）；
  APK 内保留官方 `libconcord_tsnet.so`，核心运行时加载它且不校验哈希
  （Android 官方构建本就不 pin）。Tailscale 功能未真机验证。
- 签名密钥：本地 keystore（RSA 4096，30 年，不随源码发布），
  密码单独保管（600 权限，不写进报告）。
  后续更新包必须用同一密钥签名才能覆盖安装本包，密钥文件勿删。

安装步骤（真机）：

1. 先在现有 FlClash 里备份配置/订阅（导出或截图留存订阅链接与设置）。
2. 卸载官方 FlClash（签名不同，不能覆盖；卸载会清数据，所以先备份）。
3. 安装 `FlClash-0.9.6-nowhere-arm64.apk`（系统会提示未知来源/风险，属重签名包正常现象）。
4. 恢复订阅，节点 YAML 按上文模板填（TCP 节点 `network: tcp`、
   QUIC 节点 `network: udp`，其余字段相同；Shared Key/pin 只填手机本地）。
5. 验证顺序：先 TCP 节点（已 loopback 互通验证，预期延迟约 78ms、
   浏览/视频正常），再 QUIC 节点（互通未验证，按上文真机清单测）；
   静默超时先查 key/grade/cipher/pin 是否与服务端一致，再查节点是否被
   订阅解析置灰（看 FlClash 日志/警告），最后才怀疑协议实现。
6. 回滚：卸载本包、重装官方 0.9.6（或 0.9.7）即可，配置重新导入。

未验证项：真机安装与启动、TCP/QUIC 节点连真实 Portal、Tailscale 加载、
MITM/模块等其余功能在换核包上的回归。APK 只换了核心库，App 层为官方
0.9.6 原样；与 0.9.7 的差异不在本包内。

## FlClash 0.9.7 包（2026-12-21，用户要求基于最新版、AES + core）

产物：`FlClash-0.9.7-nowhere-arm64.apk`（49,857,452 字节，
SHA256 `60deb58fbfd2c1f33392b25b01ac515de44cd2a99d5f3ba50b7a05f9b8b01c2b`），
包名 `com.follow.clash`、versionName 0.9.7、versionCode 2026124018、minSdk 24，
与官方版一致；签名与上一版 0.9.6-nowhere 包同一把本地密钥（v2+v3，
apksigner verify 通过，zipalign 通过），**可直接覆盖安装 0.9.6-nowhere 包**；
官方版签名不同，仍须先卸载官方版。

基线与 rebase：

- FlClash v0.9.7 tag（`d488ab6`）的 concord 子模块指针为
  `75f4014f32e149732979cf167485820199263400`，比 0.9.6 包的基线 `62ba5f9`
  多 93 个提交。新副本在 `concord-097/`（git worktree），
  rebase 后的 patch 为 `nowhere-concord-097.patch`（30 文件，+4233/−8）。
- `git apply --3way` 冲突 8 个文件，全部是上游新增 EasyTier 协议占了与
  Nowhere 相同的枚举/分发位置（`outbound.rs`、`types.rs`、`parse.rs`、
  `build.rs`、`capabilities.rs`、schema），逐处 keep-both 解决；
  `parse.rs` 未知类型的 quarantine 文案保留上游新格式。
- `docs/compatibility.md`：Nowhere 小节移到「Outbounds mihomo Does Not Have」
  下、linux-musl 章节之前，上游已改名的章节标题保留上游版。
- `.agents/reference-choices.md` 上游已拆成索引 + 分文件：Nowhere 参考条目
  随索引干净合入；11 行 Tunables 登记移入
  `reference-choices/tunables/proxy.md`，9 行 Wire 常数移入
  `reference-choices/wire.md`，均按字母序插在 `proxy::naive` 行之后。
- 接口变化一处：`PacketSession::poll_send` 上游改为
  `poll_send_with(cx, ticket, pkt, dst)`（ticket 用于撤回等待的 waker）。
  Nowhere QUIC 发送是同步 `send_datagram`、从不 Pending，ticket 不使用，
  只改签名；测试侧补 `PacketSessionExt` 导入。线格式与行为不变。

验证结果（-j 2，定向）：

- `cargo check` common/config/tls/quic/proxy ✅（适配 poll_send_with 后零错误）；
  `cargo fmt --check` ✅。
- nowhere 单元测试 27 passed / 7 ignored；config 解析 4 passed；
  capabilities 2 passed；golden 3 passed；`cargo xtask schema` 重新生成无 diff，
  `schema --check` ✅。
- TCP loopback 互通回归一轮（Morph 开、grade core、cipher aes、fade，
  `integration/interop-097.sh tcp 1`）：4/4 ✅（1KiB/4MiB echo、域名目标、
  8 并发、错误 key 10s 超时不挂死；UoT associate READY ✅，UoT echo 全路径
  仍因 VM 禁 UDP sendto 跳过）。QUIC 互通本机仍验不了，未验证。
- 官方 APK：GitHub concord-net/FlClash v0.9.7 release 的
  `FlClash-0.9.7-android-arm64.apk`（49,893,320 字节），SHA256 与 release
  digest 一致（`691d481b…`）。只替换 `lib/arm64-v8a/libconcord.so`。
- 内核构建：同 0.9.6 包工具链与官方 release profile 未降级
  （`packaging/build-libconcord-097.sh`，14 分 19 秒）。自编译
  libconcord.so 35,664,040 字节（官方 35,667,192，SHA256 `6300581b…`），
  导出符号与官方逐字一致（8 个 concord_* C ABI + blake3），NEEDED 同为
  liblog/libdl/libm/libc；APK 内嵌库哈希与构建产物一致，库内 nowhere
  相关字符串 167 处。换核签名脚本 `packaging/swap-and-sign-097.sh`。
- Tailscale 同 0.9.6 包：tsnet 未重编，保留官方 `libconcord_tsnet.so`，
  未真机验证。

节点配置（用户确认：Morph 开、AES、core；key/pin/server 只填手机本地）：

```yaml
proxies:
  - name: 新加坡-Nowhere-TCP
    type: nowhere
    server: <服务器地址>
    port: 8848
    key: <32 位小写 hex Shared Key>
    network: tcp
    morph: true
    grade: core
    cipher: aes
    prelude-policy: fade
    pin: <64 位小写 hex 叶证书 SHA256>   # 或按实际证书模式改 sni/去掉 pin
    udp: true
  - name: 新加坡-Nowhere-QUIC
    type: nowhere
    server: <服务器地址>
    port: 8848
    key: <32 位小写 hex Shared Key>
    network: udp
    morph: true
    grade: core
    cipher: aes
    prelude-policy: fade
    pin: <64 位小写 hex 叶证书 SHA256>   # 或按实际证书模式改 sni/去掉 pin
    udp: true
```

安装/升级：

1. 已装 0.9.6-nowhere 包：直接覆盖安装本包，配置保留。
2. 装的是官方版（0.9.6/0.9.7 均然）：先备份配置/订阅，卸载官方版，
   再装本包，恢复订阅。签名不同不能覆盖，卸载清数据。
3. 验证顺序同前：先 TCP 节点（预期约 78ms），再 QUIC 节点；
   静默超时先查 key/grade/cipher/pin 与服务端一致性。
4. 回滚：卸载本包重装官方 0.9.7。

未验证项：真机安装/启动与覆盖升级、TCP/QUIC 连真实 Portal、Tailscale
加载、其余功能回归。

## QUIC 载体慢的根因与修复（2026-12-22，真机测速后）

真机 Speedtest（新加坡，5G）：TCP 节点下载 917 Mbps / 上传 77.1 Mbps；UDP（QUIC）节点下载 89.5 Mbps / 上传 50.3 Mbps，空闲 ping 接近（125/133ms），UDP 下载负载延迟 2476ms。

根因（两路独立源码审计 + 本机 bench 一致）：Morph 的 AES 是移植时自实现的软件 AES，`sbox()` 每字节现算 GF(2^8) 求逆、无查表（crates/proxy/src/nowhere/cipher.rs 旧版），且 UDP 每包新建 keystream 重做密钥扩展。实测整包 Core masking 约 152µs/包，单核约 6.6k pps，@1400B 约 73Mbps 上限——与真机 89.5Mbps 下载、负载延迟爆炸的签名吻合（driver 单任务逐包 unmask + ACK seal，排队推高延迟并污染 BBR 采样）。TCP 载体正常是因为 Core 只掩 TLS 记录头、密钥扩展每连接一次，每字节成本低约 50 倍。上游用 `aes` crate（ARMv8 硬件 AES），亚微秒级。传输参数（窗口/BBR/MTU/DATAGRAM 缓冲）与上游逐项一致，窗口升级、stream 额度、socket 缓冲均已排除。

修复：
1. AES 换 workspace `aes` crate（硬件加速），去掉 AesCtr/ChaCha20 构造时的冗余 refill。本机同法 bench：55ns/包（约 2700×）。
2. Sealed socket 路径恢复 GSO：try_send 按 segment_size 逐段 seal（每段均匀 +overhead）后一次 sendmsg，max_transmit_segments 对 Seal 透传底层（Gecko 仍为 1）。上游 Morph socket 本就保留 GSO。

验证：cargo check 零警告；clippy -D warnings 通过；fmt 通过；nowhere 单元测试 27 passed/7 ignored；concord-quic 58 passed，3 个失败为既有真实 UDP socket 测试（VM 禁 UDP，与本次无关）；TCP loopback 互通回归全过，QUIC 互通仍因 VM 禁 UDP 未验证。

新包：FlClash-0.9.7-nowhere2-arm64.apk，49,853,356 字节，SHA256 9a9484bbdc0051ee728a94606553eb512ba22609a219350b4ec4eca56116829f，同 keystore 签名可覆盖安装。真机复测：同节点同服务器 Speedtest 对比 UDP 下载与负载延迟；预期下载大幅上升、负载延迟回落到与 TCP 同量级。若上传仍明显低，再查 vendored BBR explicit pacing。

## UDP 剩余约 17% 差距的二次审计与修复（2026-12-22，nowhere3）

真机复测（用户确认）：UDP 939/82.8 Mbps、下载负载延迟 559ms；TCP
1130/88.6 Mbps、380ms。下载差 −16.9%、上传差 −6.5%。三路逐行对照
（上游 Vector v3.6.2 / Concord Hysteria2 / 固有开销与拷贝路径）结论：

### 参数对照要点

| 项 | 上游 Vector | 我们（修复前） | Hysteria2 |
|---|---|---|---|
| stream/conn/send 窗口 | 4/32/32 MiB | 4/32/32 MiB（一致） | 8/20/16 MiB |
| ACK 阈值/max_ack_delay | 每2包/25ms | 一致 | 一致 |
| MTU 发现上限（Morph） | 1440 | 一致 | 1452（无 Morph） |
| BBR 本体 | stock quinn-proto：无 explicit pacing，cwnd 时钟 | vendored：explicit pacing 按 bw 估计硬限速 | vendored explicit（或 Brutal） |
| initial_rtt | 333ms | 333ms | 100ms |
| socket 缓冲 | 系统默认 | 7MiB 请求（更大） | 7MiB 请求 |
| 本地 CID | 8B | 0B（更省） | 0B |
| DATAGRAM 缓冲 | 4/4 MiB | 一致 | ~2/1 MiB |

下载发送方是 Portal（stock BBR），客户端参数层与上游逐项一致且
socket/CID/driver 批量占优；下载差距不在参数劣势。上传发送方是我们，
vendored explicit pacing 与上游 stock 存在实质差异。

### 量化归因

- 线上字节开销【确定】约 2.3pp：Morph nonce 12B/包 0.8pp +
  QUIC 头/AEAD tag/STREAM 帧 vs TLS 记录摊薄 1.5pp。不可消除
  （上游 Vector 同样承担）。
- stream 窗口管线【嫌疑，高】：4MiB/stream，Speedtest 若 4 连接聚合
  16MiB，队列把 RTT 推到数百 ms 后窗口/RTT 自限在 ~940Mbps 量级，
  与实测吻合；Hy2 用 8MiB。连接数 ≥6 则此项排除。
- explicit pacing【嫌疑，高，上传】：bw 估计滞后等比压低上传速率，
  量级可解释上传 −6.5% 的大部；对下载无直接作用（ACK 不受准入）。
- 每包 Box 分配+AES 密钥扩展【确定存在】：UDP AES 密钥为常数，
  旧实现每包新建 AesCtr → Box 分配 + 全扩展，84k pps 下载 +
  42k ACK/s ≈ 126k 次/秒。单项约 0.3–0.8µs/包，仅 CPU 饱和时
  兑现为吞吐。
- 单共享连接两级串行 driver vs TCP 多连接多核【结构性】：Hy2 同病；
  负载延迟多出的 179ms 更像 BBR 排队 + ACK 时钟，非 CPU 队列。
- 5G 单次测速波动【嫌疑】：±10–20% 常见，上传差仅 6.5% 暗示
  下载 16.9% 含波动成分，需 A/B/A 交替复测压掉。
- 已排除：窗口数值与升级时序（与上游一致）、ACK、MTU/GSO/GRO、
  socket 缓冲、CID、DATAGRAM 队列（Speedtest TCP 流不走）、
  TUN 成本（两载体相同）、relay 32KiB 缓冲。

### 修复（nowhere3）

1. stream 窗口 4→8 MiB（对齐 Hy2）、连接窗口 32→64 MiB（偏离上游
   throughput 档，reference-choices 已登记理由；窗口是信用，
   内存只缓冲 relay 未读部分）。
2. vendored BBR 新增 `explicit_pacing(bool)` 开关（默认开，其余协议
   不变）；Nowhere 关闭，回到 stock 式 cwnd 时钟 pacing，与上游
   Vector 行为一致。代价：上传排队可能略升，换吞吐。
3. UDP AES 扩展密钥按方向缓存（DatagramAes，Arc 共享），消除每包
   Box 分配与密钥扩展；新增等价性单元测试（Core/Full ×
   13/41/42/1400B 与未缓存路径逐字节一致）。

验证：cargo check 零警告；clippy -D warnings 通过；nowhere 单元测试
28 passed/7 ignored（新增缓存等价测试）；concord-quic 58 passed，
3 个失败为既有真实 UDP socket 测试（VM 禁 UDP）；TCP loopback
互通回归 4/4（Morph 开 AES+core+fade）；QUIC 互通仍因 VM 禁 UDP
未验证。

新包：FlClash-0.9.7-nowhere3-arm64.apk，49,857,452 字节，
SHA256 92f7709cf1e8ccbbcd856ebcb5d21a932a1263563a4132b2a43e59cc4b232355，
同 keystore 签名可覆盖安装 nowhere2。patch 已更新
（nowhere-concord-097.patch，31 文件）。

真机复测方法：同节点、同 Speedtest 服务器、同一网络，TCP/UDP
交替各测 3 次取中位数（A/B/A/B/A/B 顺序压 5G 漂移）。预期：
UDP 下载中位数应明显高于 939、与 TCP 差距收窄到个位数百分比
（固有开销约 2.3pp + 波动）；上传回到 ~88Mbps 量级；负载延迟
可能不降反升（关 explicit pacing 的代价），若延迟升幅不可接受
再权衡。若 UDP 中位数仍低 TCP >10%，下一步查：测速连接数、
current_mtu 是否探到 1440、FlClash 线程 CPU 是否单核打满。

## UDP 剩余约 13% 差距的第三轮审计与修复（2026-12-22，nowhere4）

真机复测（nowhere3）：UDP 下载 964 vs TCP 1105 Mbps，差约 −12.8%。
三路审计结论：CPU 逐包成本已排除（硬件 AES 后单包成本远低于链路
pps 需求）；vendored quinn-proto 接收方向与 stock 等价；可修复嫌疑
剩窗口与 ACK 频率两项，另有客户端不可改项与波动。

### 归因表

| 项 | 量级/状态 | 客户端可改 |
|---|---|---|
| 固有线上字节开销（Morph nonce 12B/包 + QUIC 头/AEAD tag/STREAM 帧 vs TLS 记录摊薄） | 约 2.3pp【确定】 | 否，上游 Vector 同样承担 |
| stream/conn 窗口自限（8/64 MiB，高负载 RTT + 少连接数时窗口/RTT 封顶；官方 anywhere-rs stream 窗自动增长至 64 MiB、conn 窗 512 MiB） | 【嫌疑】可解释剩余差距的大部 | 是，本次 16/128 MiB |
| 本地 ACK 每 2 包一次（anywhere-rs 每 10 包）；但 conn driver 无界 drain 后每周期发一个 ACK，实际 ACK 速率远低于 42k/s | 【嫌疑，收益可能小】 | 是，本次对齐每 10 包 |
| 上传方向 Portal ACK 频率（Portal 广播 min_ack_delay=1ms，支持 ACK_FREQUENCY） | 【嫌疑，上传】 | 是，本次请求每 10 包 |
| Portal send_window 32 MiB | 【不可改】服务端参数 | 否 |
| 单共享连接 BBR（下载发送方是 Portal 的 stock BBR，单连接单 cwnd 时钟 vs TCP 多连接多核） | 【结构性】 | 否（协议单连接设计） |
| 5G 乱序/重排触发即时 ACK 与 BBR 采样噪声 | 【嫌疑】 | 部分（reordering 阈值保持 1 保丢包信号，未放宽） |
| 5G 单次测速波动 | ±10–20% 常见【嫌疑】 | 否，靠交替中位数压掉 |

### 修复（nowhere4）

1. stream 窗口 8→16 MiB、conn 窗口 64→128 MiB（信用非内存；
   reference-choices tunables/proxy.md 同步更新理由）。
2. vendored quinn-proto `TransportConfig` 新增
   `local_ack_eliciting_threshold` 旋钮（默认 1，其余协议不变）；
   Data 空间 `PendingAcks` 初始化从 config 读取，Initial/Handshake
   保持 1 不拖握手。Nowhere 设 9（每 10 包 ACK，对齐 anywhere-rs；
   reordering_threshold 保持 1，max_ack_delay 25ms 不变）。
   新增单元测试：阈值 9 时前 9 包不要求即时 ACK、第 10 包要求，
   且乱序仍即时 ACK。
3. Nowhere `TransportConfig` 设 `ack_frequency_config`
   （threshold 9、reordering 1、max_ack_delay 不设即用 Portal
   自己的 25ms），让 Portal 对上传每 10 包 ACK。
4. 卫生项：MorphSeal prelude 检查加 AtomicBool 快路径，prelude
   发出后每次 try_send（含 ACK 批次）不再取锁。双拷贝合一/XOR
   向量化本次不做（改动面大、收益≈0）。
5. debug 日志：QUIC 连接关闭时一行记录 frame_tx.acks、
   frame_tx.ack_frequency、udp_rx/tx datagrams、path.current_mtu、
   black_holes_detected、lost_packets（`nowhere quic connection
   closed`），便于真机裁决 MTU/ACK 假设。

验证：cargo check（concord-proxy/concord-quic）零警告；clippy
-D warnings（concord-proxy/concord-quic/quinn-proto lib）通过；
fmt（concord-proxy/concord-quic）通过——注：vendored
datagrams.rs、streams/state.rs 两文件在改动前即非 rustfmt 干净，
未纳入本次 diff；nowhere 单元测试 28 passed/7 ignored；
quinn-proto pending_acks 测试 4 passed（含新增阈值测试，经
vendor manifest 直跑）；xtask tunables/reference_choices/
vendor_patches 43 passed；TCP loopback 互通回归 4/4（Morph 开
AES+core+fade，`integration/interop-097.sh tcp 1`）。QUIC 互通
仍因 VM 禁 UDP 未验证。

新包：FlClash-0.9.7-nowhere4-arm64.apk，49,857,452 字节，
SHA256 4a1014fb2c827f1c37891eefb232074976e9bf8cb81dc4246a83aa022669a9f8，
同 keystore 签名（v2+v3 verify 通过，导出符号与官方一致）可覆盖
安装 nowhere3。patch 已更新（nowhere-concord-097.patch，34 文件，
新增 vendored transport/spaces/connection-mod 三文件）。打包脚本
`packaging/swap-and-sign-nowhere4.sh`（build 仍用
build-libconcord-097.sh）。

真机复测方法：同节点、同 Speedtest 服务器、同一网络，TCP/UDP
交替各测 3 次取中位数（A/B/A/B/A/B 压 5G 漂移）。预期：UDP 下载
中位数与 TCP 差距收窄到个位数百分比（固有约 2.3pp + 波动）；
若仍低 >10%，开 debug 日志、测完切一次节点或停代理触发连接关闭，
看 `nowhere quic connection closed` 一行：current_mtu 是否探到
1440（Morph 上限）、black_holes_detected 是否 >0、
ack_frames_tx 与 udp_rx_datagrams 之比是否约 1:10（乱序多时更高）、
lost_packets 量级，据此区分 MTU/ACK/丢包/窗口嫌疑。

## ajson 订阅直导入（2026-12-22，nowhere5）

Anywhere 的 ajson 订阅格式（JSON5 文档，顶层 `"anywhere": 1`）接入 Concord。
解析器在 `crates/config/src/ajson/`（嗅探锚定顶层 `anywhere` 版本键、JSON5、
模板递归合并、结构化/分享链接/keyed-link 三种 proxy 形式、Nowhere 默认
morph 开 + grade core + cipher aes + prelude-policy fade、sudoku 保留节点
map 待 load quarantine、direct 跳过并警告、零可用节点报错；合成样本
16 测试）。接入三处分流点：

1. **文档/校验层主动拒绝**（`crates/config/src/raw.rs` 的
   `parse_encrypted_document` 与 `parse_raw_str`，即 profile_document /
   read_document / parse_raw / profile_base / load 的共同漏斗）：嗅探到
   ajson 即报 `AJSON subscription requires conversion before it can be
   loaded as a profile`。原因：ajson 是合法 JSON、能被当 YAML 文档读过
   校验（compose + RawConfig::from_document 不查 proxy 的 `type`），但
   apply 时节点缺 `type` 必失败；校验层先拒绝，app 才会走官方
   convert 回退钩子。嗅探只认顶层 `anywhere` 键，flow-style Clash
   YAML/JSON 配置不受影响（有测试）。
2. **convert 路径**（`crates/config/src/share_link/decode.rs`
   `decode_subscription_bytes`，即 core 的 convert.subscription）：
   嗅探到 ajson（明文或 base64 包裹）即解析并返回其 proxies 列表，
   app 把转换结果写成 proxies-only YAML 落盘。结构化 sudoku 节点保留
   在列表中由后续 load quarantine；被跳过节点（direct、sudoku 链接、
   无效节点）的警告在此路径无报告通道、会丢失；零可用节点报错。
3. **provider 内容**（`crates/config/src/provider.rs`
   `parse_provider_content_bounded`）：开头嗅探 ajson 并返回 proxies，
   支持 proxy-providers 的 http 源带双头抓取 ajson。sudoku/零可用
   处理同 convert 路径。

完整 load 路径**不**直通 ajson，理由：apply 读已落盘文件走
document_of → profile_document → RawConfig::from_document，不经过
parse_raw；若只让 parse_raw/profile_base 直通解析，校验会通过而
apply 仍失败、convert 永不触发，正是本次要修的故障形态；若连文档层
一起直通，则与「逼 app 走 convert、由 app 生成自己的 profile」的
既定导入流程冲突。故 ajson 原文落盘时 apply 会得到上面那句明确
报错，而不是 missing type。

### 抓取头限制与两种用法

订阅抓取在 FlClash 的 Dart app 层，core 无法注入
`User-Agent: Anywhere` 与 `X-Anywhere-Format: ajson/1` 双头；服务端
是否回 ajson 取决于它对 app 现有请求头的判断。因此：

- **粘贴订阅链接直导入**：服务端回 ajson 时，校验被拒 → app 走
  convert → 节点导入（含 Nowhere 节点，默认参数如上）；服务端回
  Clash YAML/链接列表时走原有路径。能否拿到 ajson 取决于服务端，
  core 侧无法保证。
- **proxy-provider 包装配置（确定方案）**：把订阅写成一个
  proxy-provider，http 源自带双头，服务端按 ajson 回，core 解析
  provider 内容。模板（占位符替换为真实订阅链接，链接只填手机
  本地）：

```yaml
proxy-providers:
  ajson-sub:
    type: http
    url: "<订阅链接>"
    interval: 3600
    header:
      User-Agent: ["Anywhere"]
      X-Anywhere-Format: ["ajson/1"]
    health-check:
      enable: true
      url: https://www.gstatic.com/generate_204
      interval: 300
proxy-groups:
  - name: 节点选择
    type: select
    use: [ajson-sub]
rules:
  - MATCH,节点选择
```

注意 provider 路径只取 proxies：ajson 文档的 name/usage/icon 与
自带分组不进 profile，分组与规则由包装配置自己写；sudoku 节点会被
quarantine 置灰（本 core 不支持 Sudoku）。

验证：新增三处接入点单元测试（合成样本，含 flow-style 不误伤、
base64 包裹、sudoku 保留、零可用报错）；concord-config 全测试
467 passed（lib，含 ajson 16 + 新增 3）；cargo check
config/proxy/engine 零警告；clippy concord-config --all-targets
-D warnings 通过；fmt（config/proxy）通过；nowhere 单元测试
28 passed / 7 ignored；TCP loopback 互通回归 4/4（Morph 开
AES+core+fade，`integration/interop-097.sh tcp 1`；UoT echo 全路径
仍因 VM 禁 UDP sendto 跳过，QUIC 互通仍未验证）。

新包：FlClash-0.9.7-nowhere5-arm64.apk，49,902,508 字节，
SHA256 f6185ef8d5011bc9cfd4d37010d4b569aee205acb00df0e4d9bcdc00a73d3873，
同 keystore 签名（v2+v3 verify 通过，导出符号与官方一致，APK 内嵌
libconcord.so 哈希与构建产物一致）可覆盖安装 nowhere4。patch 已
更新（nowhere-concord-097.patch，45 文件，含 ajson 模块；已验证可
干净 apply 到 Concord 基线 75f4014）。打包脚本
`packaging/swap-and-sign-nowhere5.sh`（build 仍用
build-libconcord-097.sh）。

真机验证方法：覆盖安装 nowhere5 后，(1) 粘贴订阅链接导入，看
Nowhere 节点是否出现且参数为 morph/core/aes/fade（服务端回 ajson
时）；(2) 或导入上面的 provider 包装配置（链接填本地），看节点
列表与测速；sudoku 节点置灰属预期。两者都失败时看 FlClash 日志里
是校验拒绝后 convert 报错，还是服务端根本没回 ajson。

## ajson 用量显示（2026-12-22，nowhere6）

真机反馈：nowhere5 直导入 ajson 成功但看不到用量。溯源结论（FlClash
0.9.7 Dart 源码 + Concord core）：配置页用量只认 Dart 抓取层解析的
`subscription-userinfo` 响应头，convert 响应 Dart 只读 `proxies` 数组、
兄弟字段丢弃，校验返回类型只有错误字符串——只换 libconcord.so 无法
让配置页显示用量；该 ajson 响应显然没发该头（或 total=0）。ajson
正文 `usage` 此前已解析但在 convert/provider 边界被丢弃。

nowhere6 三件套：

1. **直导入可见兜底**：convert 列表末尾追加只读信息节点
   `用量 已用 X/Y · 剩余 Z · 到期 YYYY-MM-DD`（type ss、127.0.0.1:1
   死节点，fail-closed：测速失败被自动组跳过，误选只断不断漏；
   已用=upload+download，1024 进制，total 缺失写「不限量」，
   到期为 UTC 日期）。用量是导入/刷新那一刻的快照，刷新订阅后更新。
   格式化在 `crates/config/src/ajson/mod.rs` `usage_info_node`。
2. **convert 正规通道**：`ProxyList` 新增可选 `subscriptionInfo`
   （skip_serializing_if，非 ajson 响应字节不变），engine/api 透传
   ajson usage；当前 app 不读，为 app 将来接显示铺路。
3. **provider 正规通道**：provider 内容的 ajson usage 逐字段覆盖
   响应头 figures 并复用 `.subscription-info` 旁车落盘，
   `provider.list/get` 的 `subscriptionInfo` 有值，app 代理页
   provider 列表可显示（provider 包装配置用法）。

验证：concord-config 469 passed（含用量格式化/convert 尾节点/
provider usage 新测试）；group provider 63 passed；nowhere 单元
28 passed/7 ignored；clippy 改动 crate --all-targets -D warnings
通过；fmt 通过；TCP loopback 互通回归 4/4。engine 的
udp_quota 测试因 VM 禁 UDP（PermissionDenied）失败，与本次无关。
QUIC 互通仍未验证。

新包：FlClash-0.9.7-nowhere6-arm64.apk，49,906,604 字节，
SHA256 0357aebb7a8142c468883bd48cec66175f7ac4bd2a037e1c83124d52c311f7b3，
同 keystore 签名（v2+v3 verify 通过，导出符号与官方一致）可覆盖
安装 nowhere5。打包脚本 `packaging/swap-and-sign-nowhere6.sh`。

真机验证方法：覆盖安装 nowhere6 后刷新 ajson 订阅（配置页下拉/
更新），进代理页节点列表滚到底部，应看到「用量 已用 X/Y · 剩余 Z
· 到期 …」节点；不要选中它。配置页卡片仍不显示用量（app 层限制，
见上）。provider 包装配置用法则在代理页 provider 列表看用量条。

## 审计修复（2026-12-23，nowhere7）

外部审计报告（H1-H5、M1-M16、L1-L12、P1-P12、O1-O10，含动态验证
第九节）逐项核实后修复。性能红线：硬件 AES/GSO/AES 扩展密钥缓存
不回退；窗口 16/128MiB、ACK 每 10 包、关 explicit pacing、DATAGRAM
4MiB 缓冲冻结（O3/O4 待 A/B 中位数+晚高峰数据裁决，改参数可能降速）。

已修：
- H1 ajson 嗅探裸 `/` 死循环（前进一字节+步数上限，回归测试）。
- H2 ajson 警告部分送达（provider 并入 Content.report，Dart 有消费；
  convert 响应带 warnings/subscriptionInfo 字段、非 ajson 响应字节
  不变，但 FlClash Dart 只读 proxies，用户仍看不到，全失败时逐节点
  原因丢失——第二轮审计 R2-N5，app 层限制，README 已如实披露）。
- H3 key/pin/server/port 校验前移 parse 层 quarantine，坏 key 不再
  fail-open 到 DIRECT（回归测试；ajson 路径 port=0/空 server 原已拒）。
- H4 构建/换库脚本参数化入库（默认 nowhere7），README 三步可复现。
- H5 README 公布签名证书指纹与核对命令、密钥丢失处置。
- M1 模板合并上限（proxies ≤10000、合并克隆 ≤64MiB、JSON5 值/字符串
  总量上限，回归测试）。
- M2 用量死节点 `x-usage-info` 标记：不进 GLOBAL/include-all、encode
  跳过，节点保留。
- M3 未知键记 note、近似拼写（gradee/morphh 等）invalid 并提示。
- M4 QUIC CLOSE/控制流结束后 poll_recv 排空返回 BrokenPipe，route 移除。
- M5 TCP Morph keystream 上限与上游一致（ChaCha 2^38-64、AES 2^48）。
- M6 schema/api.json 再生，usage 全 None 返回 None、缺失保持缺失。
- M7 provider usage 整组替换、全 None 不写、unchanged 路径重应用。
- M8 README 区分「core 能解析」与「app 能拿到」（宿主抓取头不在
  换核包内，Dart 层限制，文档明示为替代）。
- M9 config-schema nowhere 字段/枚举登记（proxy-keys）；但 FlClash
  编辑器不消费 proxy-keys，app 里仍无 nowhere 表单（README 已披露）；
  vendor/PATCHES.md 登记 ACK 阈值、explicit_pacing、DATAGRAM 丢弃
  计数三项 vendored 改动。
- M10 工具链 pin+校验（NDK r28c、Rust 1.100.0 树内断言、官方 APK
  SHA256、tsnet 打包期 pin、badging/符号断言失败退出）、密码 env:
  来源不进 argv、mktemp+trap。
- M11 tsnet 打包期 SHA256 pin 并断言与官方一致；不注入运行时 pin
  （上游 Android 本就不 pin，注入会打断加载，脚本留实验开关并注明）；
  升版清单含 tsnet 匹配。
- M12 SOURCE_DATE_EPOCH、remap 补全、发布记录自动生成
  （APK/lib 大小与 SHA256、证书指纹），README 说明可复现边界。
- M13 README 明示关 app 内自动检查更新（官方版签名墙）。
- M14 移植文件补 Copyright (C) 2026 NodePassProject + SPDX，新文件
  补 SPDX；README 许可证 effectively GPL-3.0-only、FlClash/Concord/
  tsnet 来源指针。（第二轮审计指出新写的 ajson 代码也挂了
  NodePassProject 版权、归属不准，且 ajson/tests.rs 与
  group/provider/payload.rs 两文件缺 SPDX；nowhere8 已修正文件头：
  新写代码去 NodePassProject 版权行只留 SPDX，两文件补 SPDX。）
- M15 REPORT 顶部当前状态（本节上方）+ README 已知限制前置。
- M16 publish/.github/workflows/ci.yml（干净基线 apply patch +
  schema check + ajson/nowhere 定向测试）+ CONTRIBUTING.md。
- L1 重组槽周期过期（watcher 睡到最近到期，≤30s）。
- L2 Flow 建立内部上限 20s（两载体，min(caller deadline, 20s)）。
- L3 UoT 坏 Target 包丢弃继续；发送超限/非法域名静默丢弃。
- L4 pin 改叶子-only 校验（与上游一致），文档同步。
- L5 QUIC+dialer-proxy 本机解析文档明示（无低风险远程解析路径）。
- L6 nowhere:// 分享链接 encode/decode 对称。
- L7 SHA256/HMAC/ChaCha20 换 workspace crate（ChaCha SIMD），
  Credentials/MorphKeys 只保留用到的钥匙，Debug 全脱敏
  （含 NowhereOpts）。
- L8 prelude 取/发/标记同锁；fade 改上游拒绝采样。
- L9 sni/pin `none`=缺省（parse+build）；udp:false 对 QUIC 节点记
  note；dispatch 每 64 包 yield；packet_id 回绕 CAS 不发 0；
  MaskedStream Core appdata 直通（O9）。
- L10 重复键 note/anywhere 重复报错、carried groups 坏组 note、
  smux/udp-over-tcp 吞掉 note、ss 空密码 note、grade/cipher=none
  不静默变默认、hysteria 速率 clamp/brutal 带宽 note、base64 ajson
  provider 与 convert 一致。
- O1 Nowhere endpoint 本地 CID 0→8（切网/NAT rebinding 迁移）。
- O2 无活跃 Flow 180s 关缓存会话（停 keepalive 永久唤醒）。
- O5 UDP 发送 headroom 原地组帧（2 分配 2 拷贝→1 分配 1 拷贝），
  接收 dispatch 不 clone Sender、permit 移出锁外、域名免 String。
- O6 Seal open 返回偏移去 memmove（GRO 两次拷贝→一次）。
- O7 AesCtr 字宽 XOR+4 块并行 encrypt_blocks、连续段免 seek。
- O8 DATAGRAM 丢弃计数（vendor tx/rx + hub queue/budget）入连接
  关闭 debug 日志；4MiB 缓冲数值冻结。
- O10 见 O5 锁外 permit/route 无 clone。

不成立/已销账不修：
- L11 stored/页对齐建议：动态验证推翻（官方同样 deflate 非对齐、
  extractNativeLibs=true），不做 zip -0；其余脚本小项已随 M10 修。
- L12 三版同字节数：机制查清（verity padding 对齐吸收），发布记录
  已由脚本自动生成。
- H3 port=0/空 server 子项：ajson 路径原已被拒，仅 YAML 路径成立，
  已随 H3 一并前移校验。
- L9 分片 TooLarge 孤儿：上游 parity，改不 retry 会把可恢复 MTU
  shrink 变丢包，不改。
- L10 flow-style JSON 带顶层 anywhere 误 claim：与畸形 ajson 不可
  区分，保留报错；链接 query 重复键 first-wins、path 段丢弃未改。
- P10/P11/P12：推测/无定论，靠真机 debug 日志与 A/B 数据，不预改。

冻结待数据：O3 ACK/pacing 对齐、O4 窗口分级/回退、P5 发送缓冲
数值。用连接关闭日志 ack_frames_tx 与 datagram 计数、交替中位数、
晚高峰高丢包三组数据裁决。

验证：concord-config lib 482 passed；golden 3、capabilities 1；
group provider 64；nowhere 单元 37 passed/7 ignored（含上游向量）；
concord-tls 333；xtask 全量 194 passed（schema/ratchets/tunables/
vendor 登记门禁）；clippy 改动 crate --all-targets -D warnings 干净；
fmt 通过；patch 对 Concord 75f4014 `git apply --check` 干净
（75 文件）；TCP loopback 互通 Morph AES+core+fade 4/4、morph off
4/4（错误 key 分别 10s 超时拒绝/2.3ms 拒绝，均不挂死；UoT echo
因 VM 禁 UDP 跳过）。QUIC 互通 VM 无法验，靠真机。

新包：FlClash-0.9.7-nowhere7-arm64.apk，49,931,156 字节，SHA256
b2745f5f27877bd9ac85daf2d65e15602cab40e9b28b774f4058a3ab051a301d，
libconcord.so 35,810,248 字节 SHA256
c14dac07129c59c4e3a2af48ef8c5834cd2be244155c1f4f53afe3079090e882，
同 keystore 签名（证书指纹
d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a，
v2+v3、701 条目仅 libconcord.so 不同、badging/符号断言通过）可
覆盖安装 nowhere6。构建：`packaging/build-libconcord.sh --version
nowhere7` + `packaging/swap-and-sign.sh --version nowhere7`。

真机复测：覆盖安装 nowhere7；刷新 ajson 订阅看节点列表底部用量
节点（且 GLOBAL/include-all 组里不应出现它）；UDP 节点下载中切
WiFi↔5G 看是否不断流（CID 8）；选中 UDP 节点后静置 5 分钟以上
再用，看会话是否已过期重建、待机唤醒是否减少；同节点同
Speedtest 服务器 TCP/UDP 交替各 3 次取中位数与 nowhere6 对比
（预期不降速，拷贝消除可能略升）。

## 第二轮审计修复与性能优化（nowhere8，2026-12-23）

对象：第二轮审计报告（nowhere7/86d6832，R2-N1..N12 + 第一轮
⚠️ 残留 + 性能清单 1-12）。逐项核实后修复成立项；宿主层做不到
的如实披露，不假装修好。

修复：N1 重名改名 O(n)（10000 同名 debug 11.47s→0.77s）、N2
carried group 哈希解析+组/引用上限（9.45s→0.83s）、N3 near-miss
键长预检+带状编辑距离+report 警告总量上限（50000 未知键
7.15s→0.18s，20 万字符键 1.41s→0.007s）、N6 值/字符串上限早
触发（65MiB 字符串 4.39s→0.012s Err）、N9 carried group 只剩
DIRECT 发警告、N4 barred QUIC 会话 180s 过期、N7 poll_recv 先
排空再 BrokenPipe、N8 ChaCha seek 失败 poison、N10 CI
permissions/persist-credentials/action SHA pin/缓存 key/零匹配
假绿防护/tag 触发、N11 脚本校验 Concord commit/补丁精确已
应用/产物哈希对应/工具链哈希、N12 脚本杂项与文档表述修正；
M2 x-usage-info 统一谓词防伪造、M3 未知键残留面、M7 usage
Option 全链+304 重贴、H2 convert 全失败逐节点原因进 core API
错误消息（Dart 不读 warnings 仍是 app 层限制）。

性能：TCP Ember 式预连接池（上限 8、TTL min(27s, Portal 派生
handshake_timeout-1s)、需求驱动 refill、barred/dialer-proxy
排除、reset 清池、命中计数日志；新 Flow 省约 2 RTT【推测】）；
BBR 起步对齐 Hy2（initial_window 32 包/initial_rtt 100ms，仅
上传侧）；MaskedStream Core record 分段 vectored write 真消除
拷贝（bench 3327→约 6900 MiB/s，loopback duplex 实测）；hub 锁
细化+快速哈希、nonce 批量生成、seal segments/pool 命中可观测
日志、prelude+nonce 合并 write。冻结不改：窗口 16/128MiB、
ACK10+关 pacing、DATAGRAM 4MiB、keepalive 15s——无真机 A/B
数据不盲改，待关闭日志+交替中位数裁决。

验证：config lib 489 passed；nowhere 42 passed/9 ignored；xtask
194 passed（schema/ratchets/tunables/vendor 门禁）；clippy
proxy/config --all-targets -D warnings 干净；fmt 通过；patch
13851 行/87 文件对 75f4014 apply --check 干净；TCP loopback
五组合（morph0/core-aes/full-aes/core-chacha/full-chacha）各
5/5 含池冷/暖/barred 绕过/reset/错 key 不毒化。QUIC 数据面
VM 禁 UDP 靠真机。

新包：FlClash-0.9.7-nowhere8-arm64.apk，49,959,828 字节，
SHA256 da27d81feed83fa84fc2c9e1130b8e487dda38b32550d36c4770443a68f7fab0，
libconcord.so 35,874,328 字节 SHA256
0f481e07091c7ecbdf3d5abb7653be15bf779f8206cdcfc3108a357ebf616d66，
同 keystore 可覆盖安装 nowhere7，701 条目逐条 SHA256 仅
libconcord.so 与官方不同。

真机复测：覆盖安装 nowhere8；冷 Flow 时延（TCP 节点新连接
首字节）；UDP 下载切网；静置 5 分钟；Speedtest 同服务器
TCP/UDP 交替各 3 次中位数对比 nowhere7；回收连接关闭日志
ack/dropped/mtu/lost/seal_max_segments 供参数 A/B 裁决。

## 第三轮审计修复与性能优化（nowhere9，2026-12-23）

对象：第三轮审计报告（nowhere8 b364c250/main 2f86fd3，C-N1..N4、
S1/S2/S3/S5/S6/S7 + 第一、二轮残留 + 性能清单 1-10）。逐项核实
后修复成立项；宿主层做不到的如实披露，不假装修好。

修复：C-N1 探活排除（新增 Initiator::Probe，url-test/健康检查/
delay API/fallback/smart 探活全部汇聚单一 probe() 拨号点标记，
池三重排除：不命中、不 refill、不计 credit，测速不再低约 2 RTT
污染选路）；池 credit 衰减（初始备 1、并发 miss 才扩至 8、命中
-1、无并发 15s 减半）；standby 借出前活性检查回收死 fd；
池命中短 deadline（clamp(2×establish EWMA, 1s, 5s) 且 ≤剩余预算
一半）+黑洞整池失效窗口内 fresh 重拨，不再挂满 20s；refill 失败
bump generation；auth_sent 改 AuthFrame 写出瞬间打戳。S1 脚本
git status 恰等于补丁路径集校验（含未跟踪/被 ignore 的 .cargo）、
表述改如实（一致性检查非溯源）；S2 脚本默认 nowhere9、swap 校验
build record version；S3 json5 数字 token 1KiB 上限扫描中拒；
S5 usage 谓词要求键集恰为写出的 8 键；S6 carried group 重名改名
去重、组引用组支持、环剪边、空组级联；S7 FastHasher 进程级随机
种子。残留：R2-N7 poll_recv 竞态消除（锁内排队+顺序点明确）；
R2-N9 builtin-only 组警告覆盖 [DIRECT,REJECT] 等形状；R2-N3 汇总
行计入上限（总数永不超 cap）；M3 YAML Morph 五键 near-miss 升
quarantine（其余键仍 Warn）；M7 controller shapes usage 缺失省略
不拼 0、用量节点单侧缺失如实展示；M2 显式组用量节点移除+警告、
default-selected 清理。CI 加固随本版 tag（permissions read、
persist-credentials:false、action SHA pin、假绿防护、fmt/clippy/
xtask schema 步骤、runner pin ubuntu-24.04）；README full/chacha
表述与本报告一致（loopback 五组合实测）。

性能：MaskedStream 多 record vectored 合并（16 records/write 时
内层 write 调用 16896→1792，-89%【实测确定性指标】；吞吐中位
3561→5955 MiB/s【dev profile 口径，共享 CPU 噪声大，不宣称精确
百分比】；单 record 不回退）；MaskedStream 拆半边（读写独立
masker，无锁 split）；hub 预算 Semaphore→AtomicUsize CAS
（reserve+drop 105.4→82.1 ns/op、dispatch+drain 834→700 ns/op
【实测】）；GSO/GRO 日志补全（关闭日志 gro_segments/gso_segments/
udp_rx_ios/udp_tx_ios/seal_singles + 建连日志）。冻结不改：
窗口 16/128MiB、ACK10+关 pacing（无受控 A/B）；DATAGRAM 4MiB
不降（864Mbps 时 BDP 约 8.4MB，1MiB 仅约 12% BDP，突发吸收变差；
排队收益只在 buffer 填满时兑现）；keepalive 15s 不改（会话 180s
过期下省电可忽略，25s 有 NAT 映射风险）。

验证：config lib 502 passed；nowhere 58 passed/11 ignored；
common 132、group 351、controller 通过（一次 group/controller
组合跑出现 1 例失败、复跑全过，疑似时序 flaky）；golden 3、
capabilities 1；xtask 194 passed（schema/ratchets/tunables/vendor
门禁，超限函数/文件已拆分而非记录放行）；clippy config/proxy/
common/group/controller --all-targets -D warnings 干净；fmt 通过；
patch 15760 行/90 文件对 75f4014 apply --check 干净，脚本
--check-source-only 通过（树恰为基线+补丁 90 路径）；TCP loopback
五组合（morph0/core-aes/full-aes/core-chacha/full-chacha）各 4/4
含池命中/barred 绕过/错 key 不挂死。QUIC 数据面 VM 禁 UDP 靠真机。

新包：FlClash-0.9.7-nowhere9-arm64.apk，49,976,212 字节，
SHA256 a0a0270c6b27f18e1b6fb8fdc236fcc82e5154ee1485518c87382bef4d7c624c，
libconcord.so 35,908,616 字节 SHA256
2ee8f444a86776056812877b8374fd204de40e6f1941342fd9d949e3d4774536，
同 keystore 可覆盖安装 nowhere8，701 条目逐条 SHA256 仅
libconcord.so 与官方不同，证书指纹不变。

真机复测：覆盖安装 nowhere9；自动组探活后看连接数（探活不应
每节点备 8 条）与选路延迟；TCP 冷 Flow 首字节；UDP 下载切网；
静置 5 分钟；Speedtest 同服务器 TCP/UDP 交替各 3 次中位数对比
nowhere8；回收连接关闭日志 ack/dropped/mtu/lost/gro_segments/
gso_segments 供参数 A/B 裁决。

## 从严复审修复与性能优化（nowhere10，2026-12-23）

对象：第二轮从严复审（nowhere9）成立项。补记说明：本章节在
nowhere10 发布时并不存在——报告顶部声称「逐项销账见文末」，
文末实际仍是 nowhere9 章节，第三轮从严复审（nowhere10，
main `88e3ad8` / tag `3b1bb35`）将其列为高优先级问题。本章
据第三轮复审报告与本报告/release record 现有数字补记，
修复声称与复审裁决分开写，不把未修写成已修；本章没有的数字
就是当时没有记录，不事后编造。

修复（本版改动）：H1 net= 核心解析、H3 merge 消费式、H4
provider usage 事务、H5 链接适配、H6 XHTTP、H2 carried
groups 送达与 SSRF 校验；MaskedStream 错误暂存/截断/vectored、
池 credit/EWMA/一锁 take、探活排除；git 隐藏机制封堵
（info/exclude、ignored build.rs、skip-worktree/assume-unchanged、
replace ref、grafts、fsmonitor/include.path、祖先 .cargo 实测
全挡）、.gitignore、ELF/签名断言、原子发布、VERSION 白名单、
密码文件权限、CI xtask 全量/clippy 扩到全部触及 crate/
shellcheck/cache exact key/golden/dependabot。

第三轮复审逐项裁决（销账以此为准）：H3 已修；H1/H2/H4/H6
部分；H5 基本未修——http/https 只加 scheme 名，无默认端口
（无端口节点消失）、path/query 静默丢、https 恒
skip-cert-verify:true 安全降级，hy2 带宽/gecko、vless
allowInsecure/ech/fp、gRPC authority、冒号密码仍丢且 notes
恒空，H1 扩展字段（prelude/sni/pin/insecure）仍无警告被
Anywhere 静默丢；H4 事务一半，download() 仍在状态码校验前
save_info(header)，404/500 header 照样污染；H6 错类型报错，
但误杀 Anywhere 合法形（对象 range 等），downloadSettings
security 非法静默降明文。H2 SSRF 校验不成立：手写
probe_url_ok 与下游 WHATWG Url::parse 差分，`0x7f000001`、
`2130706433`、`%31%32%37.0.0.1`、`%6cocalhost`、
`127.0.0.1\`、`localhost.` 全部通过直达 loopback，DNS
私网/单标签未挡，interval 无下限。载体 M1/M2/M3/M7 已修，
M4 GRO socket、M6 窗口冻结、L12/L15 未修；MaskedStream/池
上一轮项已修（M-5 部分）。

新回归（高）：QUIC 未缓存会话无限泄漏——barred/probe/forget
后会话最后 FlowHold drop 后 Session Arc 归零，watcher 持
Weak upgrade 失败退出、永不 close，reader/stats 任务持 quinn
Connection clone，15s keepalive 无限续命、idle 永不触发；
本轮探活改每探必建新连接，url-test 周期探活等于周期泄漏
连接+任务+电量。修复方向：watcher 强持有+idle 退出，或未
缓存 active 归零即 close。

打包/CI 残留（第三轮复审 24 切片）：源码身份仍非内容精确
——补丁触及文件 hunk 外追加任意行或 chmod +x，
check-source-only 实测 exit 0 宣称 exactly baseline+patch；
release-grade 与 env/flag pin 覆盖脱钩（pin 被改只记录不
降级，swap 不查 build record 自洽，自相矛盾的 record 被接受
并宣称 full-pin）；git config denylist 有缺口
（sparseCheckout=2、core.alternateRefsCommand 实测通过）；
工具链多为记录非断言（wrapper/sysroot/registry/PATH/python
本体）；ELF 缺 RUNPATH/SONAME/RELRO 检查、v4 未断言；发布
TOCTOU 与成对原子性；CI 测试非全量、cache key 不含镜像
版本；README 仍直调 100644 脚本、密码路径与 keystore 目录
不一致。上述项在后续轮次修复，不在本章声称已修。

tag 与 main 分歧：tag v0.9.7-nowhere10=`3b1bb35`，main
`88e3ad8` 领先 6 提交，只改 ci.yml 与两脚本（+94/-23），
补丁/README/REPORT/.gitignore 与 tag 逐字节相同，APK 的 lib
源码身份不受影响；但 tag 树自身 CI 无法通过（脚本 git 模式
100644 而 CI `test -x`、shellcheck SC2015、source check 误杀
actions/checkout 写的 sparseCheckout=false/protocol.version、
golden 用 `--lib golden` 过滤器而非 `--test golden`），即打
tag 时 CI 是红的或未跑完，与「先更新 CI 再打 tag」的原声称
不符；main 的脚本/CI 才是能过的版本。build/release record
当时不记两脚本自身哈希，事后无法区分 APK 由 tag 版还是
main 版脚本构建/签名。

性能：已优化确认 MaskedStream 分档切片表（单 record
2KiB→128B）/scratch 复用/shrink 迟滞、hub 路由先行/
finalizer/淘汰先行、seal singles 64 采样+差分、池一锁零
分配 take、merge 线性化、名长上限；cipher AES 硬件加速+
四块并行、ChaCha SIMD，非瓶颈。最大固定税在 TLS 层
（结构性）：connect_exporter 停留在 Buffered rustls，relay
into_split 时 try_into_record 必失败，读写共一把锁，
TlsConn 无 poll_write_vectored，MaskedStream 的 vectored 在
生产栈喂不到；第一优化为 READY 前转 Record 引擎，预期
CPU/GB -10~30%【推测，需 concord-bench 裁决】。代码新增 6
形状矩阵与 seal bench；本报告当时无 nowhere10 新 bench
数字，第三轮复审主审计 release 实测（共享 CPU、duplex 双
拷贝、单轮）：core-1x16k 12135 MiB/s、core-16x16k 13200、
core-64x1k 7035、core-100b 238、full-16x16k 868、背压 8k
3636；multi x1 11320 vs x16 13084 MiB/s、内层调用
17152→1792；hub reserve+drop 83.7ns、dispatch+drain
454.6ns（优于 nowhere9 报告 700ns 口径）；seal single
281.7ns、open 71.7ns；pool take+refill-cycle 534.3ns。单
record 形状 release 下不慢于多 record 的 92%。均为 duplex
口径、非真机。窗口/ACK/buffer 冻结不变，待真机受控 A/B。

验证（第三轮复审复核记录）：ajson 59 passed、share_link
32 passed、nowhere 80 passed/14 ignored、golden 3 passed、
schema/fmt/clippy 干净，build 脚本 check-source-only 通过
（full-pin）；release bench 6 项全过，数字见上。未验证：
QUIC 真机、APK 实物、Android 构建（复审未改源码）。

新包：FlClash-0.9.7-nowhere10-arm64.apk，49,992,596 字节，
SHA256
2a4b34279a7abb455b86fe6bb97527bc2f4cf59247d8ced58865f23595d88fe3，
libconcord.so 35,954,552 字节 SHA256
2ace3b0b467a2ea4cf383b4dfa9e778a1f0735a48492b6880ac9033bbf2c6792，
补丁 SHA256
9f931fb4a4f5b2fe707480a9ac1bae428b985ac1165743c164675b5b0f50b571，
同 keystore 签名（证书指纹
d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a，
v2+v3、701 条目仅 libconcord.so 不同）可覆盖安装 nowhere9。
构建：`bash packaging/build-libconcord.sh --version
nowhere10` + `bash packaging/swap-and-sign.sh --version
nowhere10`。

真机复测：覆盖安装 nowhere10；自动组探活后看连接数与
待机唤醒（QUIC 未缓存会话泄漏回归下探活周期泄漏，复测
重点）；UDP 节点下载中切 WiFi↔5G；静置 5 分钟以上再用；
Speedtest 同服务器 TCP/UDP 交替各 3 次中位数对比 nowhere9；
ajson 订阅刷新看用量节点与节点丢失情况（H5 链接丢字段
未修，http/https 无端口节点与扩展字段静默丢弃需人工核对）。

## 第三轮复审修复（nowhere11，2026-12-24）

对象：第三轮从严复审（nowhere10）成立项，五切片修复。
补记说明：本章在 nowhere11 发布时同样缺失——报告顶部声称
「逐项销账见文末『第三轮复审修复（nowhere11）』」，文末实际
仍是 nowhere10 章节；第六轮审计将其列为问题，CI 现有
「REPORT claimed chapters exist」门禁（顶部声称的章节名
必须真实存在为标题）防再漂移。本章据 nowhere11 的
release record、顶部状态块与五轮审计记录补记，没有的
数字不事后编造。

五切片销账：A masked/pool（MaskedStream 与 TCP 预连接池
的复审项）；B QUIC 会话泄漏等（未缓存会话在最后 FlowHold
释放后 watcher 持 Weak 永不 close、keepalive 无限续命的
高优先级回归修复，探活周期不再周期泄漏连接+任务）；
C ajson/SSRF/H5（carried-group probe URL 与下游 WHATWG
解析的差分封堵、share-link 适配补齐、provider usage
事务顺序）；D 打包/CI（源码身份内容精确校验、record
自洽、CI 全量 lib 门禁）；E TLS Record 转换（READY 前
转 Record 引擎，split 两方向各持记录、无共锁）。

五轮销账口径：nowhere7–nowhere11 五轮审计每轮「全部
修复、重点提升性能」，窗口/ACK/DATAGRAM buffer/
keepalive 全程冻结待真机受控 A/B；每版同 keystore
覆盖安装、脱敏源码同步 GitHub、APK 上 Release。
nowhere11 之后 CI 在 main 全绿（含全量 lib 门禁）；
其中一步失败是补丁回归（第五轮 30s url-test interval
下限打破上游 engine lifecycle 测试的 interval:1），
仅改测试（smart 类型、下限保留），nowhere11 APK/tag/
Release 不受影响。

性能口径：TLS Record 转换 loopback release bench
1.07–1.09x；其余沿用 nowhere10 章的 duplex 口径数字
（共享 CPU、双拷贝、非真机），本版无新 bench 数字时
不声称新提升。QUIC 窗口 16/128MiB、ACK 每 10 包、关
explicit pacing、DATAGRAM 4MiB、keepalive 15s 冻结
不变。

tag 与 main 身份：nowhere11 源码提交 `c9d99c3`，tag
`50369c8`，其后 main 有 CI 修复提交（index.sparse=false
allowlist、注释提交，run #28 在 `90490ad` 全绿）；
补丁/README/REPORT 与 tag 的差异只在脚本/CI 层，APK
的 lib 源码身份以补丁哈希为准（见顶部状态块与
release record），不以 tag 树冒充构建输入。

新包（当时）：FlClash-0.9.7-nowhere11-arm64.apk，
50,033,556 字节，SHA256
`c12ad00aca6b4fb3e4efa9c64528ba05e0e764f2724fc720899ca70fd3ecb182`，
libconcord.so 36,025,048 字节 SHA256
`43e7fe19be8fd367ef41e4f6f19ba7782ba194cc76f305761ac09c6c71f21799`，
release-grade: yes，同 keystore 签名可覆盖安装
nowhere10，701 条目逐条 SHA256 仅
`lib/arm64-v8a/libconcord.so` 与官方不同。仍如实披露：
convert 警告 Dart 不读、编辑器无 nowhere 表单、签名
密钥单份无备份、QUIC+dialer-proxy 域名 server
fail-closed、crates/quic socket 层 GRO 坏 segment 项
未动。QUIC 数据面 VM 禁 UDP 无法本地互通，靠真机
验证；TCP 载体五组合 loopback 各 5/5（含池命中）。

## 第六轮审计修复与性能优化（nowhere12，2026-12-24）

对象：第六轮审计（11 份报告，覆盖 nowhere11 及
FlClash/Concord/Nowhere/anywhere-rs/prism_ui/vendor）
成立项，三批次实施 + 整合验证。原则不变：补丁/脚本/
CI/README 能修的修；纯上游 app/prism/vendor 问题只
在本文档以证据为界记录，不声称已修（C 档，见下）。

批次 A（nowhere/tls）：masked reserve/cap+80、pool
generation、cancelled_wait、seal opened exact、
mark_cached 返回 bool 并重试、expire 用 >=、poll_flush、
split stats 分桶计数（SplitStats crate 根 re-export）、
refill guard、DatagramAes 借用、close 释放 hold、
UNCACHED_DIAL_LIMIT=4 并发上限（tunables 已登记）。
masked core-16x16k inner_calls 1408→896。

批次 B（config/api 等 12 项）：DNS 私网拦截、notes API、
H4/H6、convert 上限、重复键 first-wins、jq env、
inbound/controller fail-closed、shadowquic/hy2/rules/
vmess 边界、fuzz seeds（share_link 与 tls_record_read
两组新种子随补丁发布）、lifecycle 双组测试。

批次 C（脚本/CI/文档）：grade 子 shell 修复、record
自洽校验、M5/M4/M6、README dialer fail-closed 说明、
CI floor 上调 + adversarial 扩例 + REPORT 章节门禁
（本地 ci.yml 571 行；workflows 无法经 snapshot 通道
推送，diff 概要见交付报告，待有 workflow 权限时同步）。

整合补项：SplitStats crate 根 re-export；
UNCACHED_DIAL_LIMIT 及批次 B 新增常量
（MAX_QUERY_NOTES/MAX_LINK_NOTES/hy2 realm MAX_BODY/
shadowquic MAX_PENDING_PACKETS/MAX_PENDING_BYTES/
rules BACKTRACK_LIMIT）tunables 登记；xtask ratchet
超限拆分不放行——encode.rs 拆 protocols 子模块、
masked.rs 拆 halves、quic.rs 拆 helpers、
decode_socks_http 提取 apply_tls_fields、
validate_extra 提取 validate_xmux，ratchets.txt
未抬限。

行为变化（用户可见）：① 重复键 first-wins：ajson/链接
里同一键重复出现时以第一个为准（此前后者覆盖），
与上游读取顺序对齐；② controller 空 secret
fail-closed：secret 为空时拒绝启动 controller 而非
无鉴权开放；③ inbound 空 users fail-closed：入站
用户列表为空时拒绝该入站而非放行任意用户；④ legacy
keystore 降级：keystore 仍在旧 in-tree 路径
（packaging/）时构建只记 release-grade: no 并警告，
正式包须把 keystore 放到 ~/.config/flclash-nowhere/
（600 权限）。本版即按新路径打包。

上游/C 档记录（不声称已修）：FlClash Dart 层不读
convert warnings/subscriptionInfo（host UI warnings
展示需 app 层改动，换核修不了）；编辑器无 nowhere
表单（不消费 proxy-keys）；prism_ui 与 vendor 的
纯上游问题以审计证据记录，未在本补丁改动；Concord
main（v0.1.1+3）与 Nowhere main 重构均未进正式
release，不追 main；crates/quic socket 层 GRO 坏
segment 项仍未动。DNS 私网拦截已在本版补上，但
解析器层面的残余（单标签名、解析后地址复核时机）
仍以真机与后续审计为准，不声称全封。

bench（release profile，duplex 双拷贝、共享 CPU、
每轮进程内 3 reps 中位数、5 轮再取中位数；绝对值
随负载漂移，只作相对口径）：core-1x16k 6444、
core-16x16k 7480、core-16x16k-chacha 6692、
core-64x1k 4315、core-100b 448、full-16x16k 1092、
full-16x16k-chacha 932、core-16x16k-bp8k 2493
MiB/s；core-16x16k inner_calls 896（批次 A 前
1408，-36%），slices 17386。窗口/ACK/buffer/
keepalive 冻结不变，待真机受控 A/B 中位数裁决，
不以本机数字声称真机提升。

验证：cargo fmt --all --check 干净；clippy 11 crate
（CI 清单 api/common/config/controller/engine/group/
proto/proxy/quic/tls/xtask，另加 inbound/mitm/rules）
--all-targets -D warnings 干净；测试 config 533、
group 355、tls 338、common 132、controller 24、
proto 10、proxy nowhere 115、capabilities 2、golden 3、
api 74、mitm 535、rules 188、xtask 194 全过；
TCP loopback 五组合（morph 关/core+aes/full+aes/
core+chacha/full+chacha）各 5/5。环境性失败如实
记录：api 1、engine 37、inbound 15、quic 3 均为
VM 禁 UDP（PermissionDenied/超时）或 root 绕过文件
权限断言，非本补丁回归，CI（非 root、有 UDP）口径
不同；config adversarial 计时测试在高负载下曾
4.048s 略超 4s 界，复跑全过。补丁对基线 75f4014
apply --check 干净且应用后与工作树逐文件一致；
build 脚本 --check-source-only 通过（171 补丁路径
精确）。

新包：见顶部状态块（APK/lib/补丁/脚本/ci 哈希）。
同 keystore 签名可覆盖安装 nowhere11；本版不打
tag、不上传 Release（源码同步 main）。

真机复测：覆盖安装 nowhere12；UDP 节点下载中切
WiFi↔5G、静置 5 分钟以上再用、自动组探活后看连接
数与待机唤醒（QUIC 会话泄漏与 cancelled_wait 回归
重点）；Speedtest 同服务器 TCP/UDP 交替各 3 次中
位数对比 nowhere11；ajson 订阅刷新看用量节点、节点
丢失与重复键 first-wins 是否改变既有节点；controller
空 secret 与 inbound 空 users 的配置若在用会被拒绝，
先补齐再升级。

## 第七轮审计修复与性能优化（nowhere13，2026-12-24）

对象：第七轮审计（外部第五轮从严审计，7 份报告 429 行，
覆盖 nowhere12 及 FlClash/Concord/Nowhere/anywhere-rs/
prism/vendor 全关联仓库）成立项，三批次实施 + 整合验证。
上游基线全部仍成立（FlClash main 漂移只在 site/、Concord
main 为 release 工具链、Nowhere main 重构+Ember 无新
release、anywhere-rs 零漂移、prism 仅版本 bump、vendor/
Cargo.lock 零差异），不追 main。

批次 A（nowhere/tls + 性能）：SplitStats 双计消除（每连接
恰计一次、枚举分桶、删逐流 debug 日志）；mark_cached 重试
仅 Ready（Refused 不二次拨号）；pool 新代 deadline 重算、
hold/invalidate 锁外 drop、take 循环 64 轮硬上限；Record
seal buffer 复用池（sealer 全改自有实现，wire 逐字节等价
测试；分配 1/record→稳态 0，指针恒定测试证明）；
answer_key_update load 快路径（每写省一次 RMW，微基准
load 0.58ns vs swap 16.03ns）；域名校验 per-flow 一条目
缓存（UoT 域名包免 String 分配）。seal opened 每包原子
保留：多线程 open + snapshot exact 对账语义下线程本地
计数会 stranded 尾巴，注释写明，不为性能牺牲 exact。

批次 B（config + 上游七区残留）：COMPATIBLE 绕过 DNS
私网拦截封死（eff.direct 认 DIRECT|COMPATIBLE，含嵌套
组）；probe_host 单次 parse + 存规范化 URL；notes 聚合
收集侧 cap 200（内存有界，past-cap 格式化 CPU 未消除
如实记）；alias 归一（大小写/数值/anytls 长短形/bool
坏 alias fallthrough）；cache gate 免全文件复核哈希
（304 keep hash 2→0 次，外部改写下一轮整包修复，TOCTOU
取舍注释明示）；xhttp mode 大小写一致；controller 纯
空白 secret 视为无、localhost. 与 127/8 简写认回环；
realm 增量 dechunk O(n)（去 O(n²) 重扫重拷）、head
上限 10MiB→1MiB；rules fancy 聚合预算（每 flow 最多
100 次 fancy evaluation）+ mitm pattern 100k 同口径 +
超限采样日志；shadowquic introduced id 预算 8192；
fuzz seeds 补齐五 target + 有效性自检入常规测试
（xhttp seed 无自动 validity test 如实记）；ajson Rc
借用化（id-bearing proxy 省 3 次克隆/proxy，分配算术
无 bench）；vmess/xhttp extra 重复键检测 + note（仍
last-wins，差分明示）。

批次 C（脚本/CI/文档）：REPORT 章节门禁修复（正则容忍
跨行、空 claimed 必红、精确标题+非空正文，四负例实测
拦截）；两脚本默认 version 改 nowhere13；REPORT 顶部
三处不实更正（tag/ci 同步/controller 表述）+ 轮次对照
表 + nowhere12 行为变化发行说明补记；README 补丁构成
更新为 209 文件实测分布；CI floor 注释计数更新至本轮
实际；发版纪律入顶部（打 tag 前 main CI 绿跑）。
整合修复：xtask 三项（fuzz lock 最小更新仅 tracing 一行、
ratchets 拆分 decode/hysteria + 函数抽取 + test-only
计数回落、tunables 三处登记），ratchets 未抬限。

性能口径：形状矩阵 inner_calls 与 nowhere12 逐项一致
（core-16x16k 896、core-1x16k 8576、chacha 896、
64x1k 2432、100b 203124、full 896、bp8k 33800），
吞吐中位受共享 CPU 负载漂移不可比（core-16x16k 本轮
14824 vs 上轮 7480 MiB/s，不作提升宣称）；确定性收益：
seal 分配 1/record→稳态 0、answer 每写省 1 RMW、
域名包免 validate 扫描+String 分配、cache 304 免 2 次
全文件哈希、realm dechunk O(n²)→O(n)、notes 内存
有界、ajson 省 3 克隆/proxy。Record「1.07–1.09x」旧
声称证据不足（审计 55 指出）：降格为 bench 方向性估计，
原始轮次未发布，不作生产提升引用。冻结项（窗口/ACK/
pacing/DATAGRAM/keepalive）未动。

行为变化（用户可见）：COMPATIBLE 与 DIRECT 一样触发
named probe URL 丢弃；carried group probe URL 存规范化
形式；notes 只存前 200 其余计数汇总；alias 判断更宽容、
bool 坏 alias fallthrough；cache 304 当轮不查外部改写、
下一轮修复；xhttp mode 大小写接受；controller 纯空白
secret 视为无、localhost./127 简写认回环；realm head
上限 1MiB、chunk size line >8KiB 拒绝；rules 同 flow
第 101 次起 fancy evaluation 读作 no match；MITM pattern
backtrack 1M→100k；shadowquic introduced 上限 8192；
SplitStats native 改连接数、逐流 debug 日志消失；QUIC
首流 Refused 不再二次拨号；pool take 超 64 轮改鲜拨。

验证：fmt 全仓干净；clippy 14 crate（api/common/config/
controller/engine/group/proto/proxy/quic/tls/xtask +
inbound/mitm/rules）--all-targets -D warnings 干净；
测试 config 536、group 357、tls 340、common 132、
controller 24、proto 10、nowhere 119（16 ignored）、
mitm 535、rules 190、golden 3、capabilities 1、
fuzz_seeds 3、xtask 194；TCP loopback 五组合
（core/aes、morph0、full/aes、core/chacha、full/chacha）
各 5/5 含池命中；patch 209 文件 apply --check 对基线
75f4014 干净（--binary --full-index）；check-source-only
通过（4729 tracked blob-hash+mode）；打包 release-grade
yes，701 条目仅 lib 不同。环境失败如实记：engine/api/
proxy 的 UDP 类测试在 VM 禁 UDP 下失败/超时（与本轮
改动无关，realm control 10/10、shadowquic udp 2/2 定向
通过）；config adversarial 时序测试高负载 flaky，单独
重跑通过。QUIC 数据面靠真机验证。

C 档/未修披露：convert 警告 Dart 不读、编辑器无 nowhere
表单、签名密钥单份无备份、QUIC+dialer-proxy 域名
server fail-closed、crates/quic socket GRO 坏 segment
未动、hub Permit Arc 原子保留（安全替代会死锁）、
seal opened 原子保留（exact 对账）、notes past-cap
格式化 CPU、xhttp fuzz seed 无自动 validity test、
prism 0.2.0 changelog 与 diff 不符（上游文档债）、
Nowhere main Ember 未跟进（三方一致停 3.6.2 语义）。

## 第八轮审计修复与性能优化（nowhere14，2026-12-24）

对象：第八轮审计（外部第六轮从严审计）成立项，三批次
实施 + 整合验证，重点提升优化性能。基线不变：FlClash
0.9.7 / Concord 75f4014 / Nowhere v3.6.2，不追 main。

批次 A（nowhere/tls + 性能）：SplitStats fallback 双计
修复——split_counted 认领标记随连接移动（buffered→
record、拒绝回退、relay split 重试），每连接恰计一次，
第七轮「恰计一次」声称至此对 fallback 路径也成立；
TLS record spare buffer 上限 8→4，每连接钉住内存约
131→65KiB（8×~16.4KiB→4×），常见 relay chunk（≤4
record）仍稳态零分配，满宽写回收 4、其余分配后在
drain 时丢弃；write_header 改 reserve_exact 避免
容量过度增长；Nowhere UDP 域名目标缓存由单条目扩为
4 槽 LRU（命中提升至 MRU、插入淘汰 LRU），多域名
UoT 流免反复校验扫描与 String 分配；seal 多尺寸交替
测试证明分配有界（容量只涨到最大 record 后收敛，
不随尺寸模式反复 realloc）；memset 清零评估后不改
（注释写明取舍：清零成本与收益不成比例，buffer 不
跨连接共享）。Nowhere main 的 QUIC reuse 解耦对照：
整合侧刻意耦合的竞态面已由现有测试覆盖，上游解耦
不是整合侧的正确性缺口，不跟进 main 重构，停在
v3.6.2 语义。

批次 B（config + 上游残留）：ruleset query 预算句柄
贯穿——FancyBudget 改为调用方持有的公开句柄，
match_domain/match_ip 新增 *_with_budget 形式（handle
层同步），同一 flow/lookup 的多次查询共享一个聚合
上限而非每次重置；生产调用方 engine/apply.rs 经 dns
DomainMatch trait 仍 per-query，整合评估结论为记录
跟进不穿透：fancy 仅对 http.url 计费（eval/prog 两
处），domain/ip 查询不带 URL、永不计费，穿透需改
dns trait 全链（DomainMatch/IpMatch 签名、全部 impl
与 resolver 调用点）而当前收益为零，待将来 domain
查询真带 URL 时再穿；provider cache 304 keep 前以
len+mtime 校验文件（元数据取自读 digest 的同一
handle），外部改写同轮回退整包下载、不再 touch
过后下一轮才发现，Unread 路径的取舍注释明示；
duplicate-key note 带 JSON 点路径（如
downloadSettings.xhttpSettings.extra.xmux），定位
不再靠猜；realm dechunk extend_line 先做 cap 预检
再 extend，超限 size line 不先拷入内存；controller
回环判定拒绝前导 `+` 的 host 写法（Rust 数字解析
与 resolver 读法不一致处一律按需 secret 处理）；
超限日志采样计数按 kind 分开（rules fancy 的
per-pattern/aggregate、mitm pattern 的 match/
replace），一种的采样相位不再吞掉另一种的首报；
shadowquic introduced id cap 拒绝加采样日志；
notes past-cap 改 lazy 格式化短路（push_note/
push_lazy 闭包），超 cap 后计数仍精确但不为无人读
的 note 格式化字符串，第七轮「past-cap 格式化 CPU
未消除」至此消除。ajson bench 无现成入口，本轮未
新建（记录在案，不为 bench 造 harness）。

批次 C（打包/CI/文档）：CI 测试计数 floor 按实际
重算（config 456、group 303、tls 289、controller
20、nowhere 101、ajson 53、share_link 35；proxy
800 注释改口径为已证明下限、不冒充 85%）；REPORT
章节门禁排除纯子标题正文（标题下只有 ### 子标题
不算非空，正反例实测）；release-record-in 增加
version 一致性校验，不一致拒绝（--allow-unpinned
显式降级），CI adversarial 33 例全过；版本 bump
nowhere14（两脚本默认标签、ci.yml mini-tree
record、README）；脚本哈希 build
45d61dc5…、swap 1fd156ff…。整合修复：tunables
tls.md 的 MAX_SPARE_RECORD_BUFFERS 同步为 4；
xtask ratchets 两项 test-only 计数超限不抬限——
proxy 的 cached_hosts 移入 tests 模块作自由函数、
tls 的两个 cfg(test) 访问器合并为一个 cfg(test)
impl 块，计数回落至限内。

性能口径：形状矩阵 inner_calls 与 nowhere13 逐项
一致（core-1x16k 8576、core-16x16k 896、chacha
896、64x1k 2432、100b 203124、full 896、bp8k
33800），slices 同步一致；吞吐中位只记录不宣称
（core-16x16k 本轮 15667 MiB/s，共享 CPU 负载
漂移不可比）。确定性收益：spare 钉住内存减半
（131→65KiB/连接）、域名缓存 4 槽 LRU 免多域名
反复校验+分配、notes past-cap 免格式化、cache
304 外部改写同轮发现免一轮脏读、realm 超限行
免拷入、duplicate-key note 可定位。冻结项（窗口/
ACK/pacing/DATAGRAM/keepalive）未动。

行为变化（用户可见）：controller 前导 `+` host
（如 +127.0.0.1）不再认回环、按需 secret 处理；
provider cache 文件被外部改写后 304 不再 keep、
同轮整包重下；duplicate-key 警告带路径；超限
日志首报按 kind 各自出现、shadowquic cap 拒绝
有采样日志；SplitStats fallback 连接不再双计；
其余为内存/分配优化，无配置语义变化。

验证：fmt 全仓干净；clippy 14 crate（api/common/
config/controller/engine/group/proto/proxy/quic/
tls/xtask + inbound/mitm/rules）--all-targets
-D warnings 干净；测试 config 537、group 358、
tls 343、common 132、controller 24、proto 10、
nowhere 120（16 ignored）、mitm 536、rules 192、
golden 3、capabilities 2、ajson 63、share_link
43、fuzz_seeds 3、xtask 194；TCP loopback 五组合
（core/aes、morph0、full/aes、core/chacha、
full/chacha）各 5/5 含池命中；patch 211 文件
1,352,626 字节 apply --check 对基线 75f4014 干净
（--binary --full-index，fuzz seed 非 UTF-8 以
binary 表示）；check-source-only 通过（4729
tracked blob-hash+mode）；打包 release-grade
yes，701 条目仅 lib 不同，v2+v3+zipalign 通过，
同 keystore 覆盖 nowhere13。QUIC 数据面靠真机
验证（VM 禁 UDP）。

C 档/未修披露：convert 警告 Dart 不读、编辑器无
nowhere 表单、签名密钥单份无备份、QUIC+
dialer-proxy 域名 server fail-closed、crates/
quic socket GRO 坏 segment 未动、hub Permit Arc
原子保留、真机 SplitStats 回收与参数 A/B 未
裁决、ajson bench 未建、memset 评估不改、engine/
dns 预算穿透记录跟进（见批次 B）、Nowhere main
QUIC reuse 解耦不跟进（三方一致停 3.6.2 语义）。

## Nowhere v3.7.1 跟进审计与性能优化（内部预发布构建，未公开，2026-12-27）

上游 Nowhere 2026-12-27 发 v3.7.1 正式版（tag 00000df，
跳过 3.7.0 编号；v3.6.2..v3.7.1 共 24 提交、121 文件）。
按用户 2026-12-25 标准执行六轮审计（每轮标准提升一个
大台阶，第五轮发现确定问题后修复并加第六轮，第六轮无
确定问题才发包）。FlClash/Concord 基线不变
（0.9.7 / 75f4014），Nowhere 基线 3.6.2→3.7.1。

第一轮（变更深挖）：wire format、AuthFrame、Morph 语义/
密钥派生、SetupResult、UDP DATAGRAM 帧、配置键（URL
query 与 NOW_* env 集合 diff 为空）、docs/protocol.md 与
configuration.md 全部未动；TargetRef 借用重构与 Morph
TCP vectored write（fab5c97）逐字节等价核实。无线上
不兼容，nowhere14 与 3.7.1 Portal 本就互通。

第二轮（协议参数对照）：上游新增 Vector TLS Ember
预连接池（容量 8、速率型信用、flush 后 refill、作废只清
claim 时刻已发布、指数退避）与我方 nowhere8 自研池逐项
对照——我方并发型信用、短命中 deadline+冷重试、barred/
mesh/via 排除、零闲置唤醒保留，吸收三项：refill 提前
到请求 flush 后、作废范围收窄、成功清退避+指数退避
3→30s。QUIC 复用解耦（4fd15e8）吸收：首请求写出即
共享连接、首个合法 SetupResult（含 Refused）确认并扩窗
（修 Refused 不扩窗偏差）、pending 计数决定未确认会话
生死；barred/probe 不种缓存、forget/reset 竞态、闲置
180s 过期保留。QUIC 参数上游零变化，冻结值
（16/128MiB、ACK 每 10、关 explicit pacing、DATAGRAM
4MiB、keepalive 15s）继续冻结。

第三轮（性能路径）：上游 10 个性能提交无一需原样吸收
（MaskedStream 128 segment 任意切分压过 fab5c97 的
4 record 对齐批；DATAGRAM 预成帧、UDP 借用目标我方
已有）。我方确定收益项落地：StreamOutbox 容量回收
（UoT 发送稳态每 burst 省 1 分配+倍增拷贝，spare 保留
上限 128KiB）、每 flow target 栈编码去 String/Vec 分配、
set_receive_window 会话级一次门控、nonce 批量一次
apply、address_of 域名直构省解析扫描。max_datagram_size
缓存与 recv batch 列需真机 A/B，不预先承诺。

ajson 顶层 dns 段决定（anywhere-rs 3.0.0）：不跟进功能、
部分跟进可见性。理由：ajson 三条路径只取 proxies、无
交付通道，Clash DNS 是 profile 全局一份与 per-subscription
结构错配，订阅指定解析器有 SSRF/劫持面且现有私网守卫
不在上游拨号路径上。落地：转换时专用忽略提示（不回显
server 值、未知键洪水下仍保留）、README 已知限制明示。
重议触发：Dart 层开始消费 convert 响应字段、或出现依赖
该段的真实订阅、或 anywhere-rs 语义核实后有安全落点。

第四轮（回归安全）：fmt 全仓干净；clippy proxy/config
--all-targets -D warnings 干净；nowhere 136 passed
（16 ignored）、config 538、group 358、tls 343、common
132、controller 24、proto 10、mitm 536、rules 192、
golden 3、ajson 65、share_link 43；inbound 121 passed
+15 UDP listener 失败（VM 禁 UDP 环境项，非回归）；
与自建 v3.7.1 Portal TCP loopback 五组合
（core/aes、morph0、full/aes、core/chacha、full/chacha）
各 5/5 含池命中。QUIC 数据面 VM 禁 UDP，靠真机验证。

第五轮（从严全覆盖）：确定问题 2 项——D1 QUIC
setup_failed 快照与 hold 释放非原子（双 pending 同失败
无人重试、陈旧快照可误 evict 刚确认会话）；D2 ajson dns
提示可被未知键洪水挤出 info 上限。另 CI 覆盖缺口：
inbound/mitm/rules 三 crate 不在 CI，与头部宣称不符；
floors 过期一轮。第六轮修复 D1（release 同临界区返回
释放后状态决策）/D2（dns 提示优先保留）+ backoff 语义
一致化 + spare 上限，CI 补三 crate clippy+lib+floor
（inbound 115、mitm 455、rules 163）与 floors 按实测
重算（config 457、group 304、tls 291、nowhere 115、
ajson 55、share_link 36）；第六轮复审无确定问题，达
发包门槛。

行为变化：QUIC 首 flow 出口拨号不再阻塞并发 flow；
Refused 也扩连接窗；Ember refill 在 READY 前触发、
作废保留 claim 后新连接、退避指数化；ajson 含 dns 段
时多一条忽略提示；其余为分配/拷贝优化，无配置语义
变化。patch 212 文件 1,423,002 字节（--binary
--full-index），check-source-only 通过（4729 tracked
blob-hash+mode），release-grade yes，701 条目仅
libconcord.so 与官方不同，v2+v3+zipalign 通过，同
keystore 覆盖 nowhere14。

未修披露：convert 警告 Dart 不读、编辑器无 nowhere
表单、签名密钥单份无备份、QUIC+dialer-proxy 域名
server fail-closed、ajson dns 段不生效（上）、冻结参数
待真机 A/B、max_datagram_size 缓存/recv batch 待 A/B。
## 第九轮审计修复批次 D：已落地复核与 ARCH/OPS（2026-12-28）

PERF-01（QUIC 首流解耦）已落地且强于审计蓝图：首 flow 头写出即
publish 共享会话（quic.rs establish_and_start，publish 在
await_setup 之前），dialing 锁只罩建立+首写+publish，等待者醒来
先查 cached_session 并行 start_reserved，不等首 flow 的
SetupResult；首个合法结果（含 Refused）确认并扩窗
（confirm_for_setup_byte）；pending 计数决定未确认会话生死，
setup_failed 同临界区决策（内部构建 D1 修复）。16 并发冷启动
只触发 1 次 QUIC 握手由 dialing 锁+publish 语义保证，probe/
barred 不种缓存（cache_eligible）、并发上限 4。

PERF-08（Ember）已落地：需求驱动 refill（首个 request flush
触发、READY 前，DemandOnce 去重）、credit 并发型（起 1、上限
POOL_MAX=8、15s 半衰、命中衰减）、TTL 由 key 派生 Portal
handshake 期限减 1s、上限 27s（pool.rs pool_ttl；上游
min(27s, hs-max(500ms,hs/10))，我方更保守）、无周期 refill 故
闲置自然归零且零唤醒、失败指数退避 3→30s、作废只清 claim
时刻已发布。TCP_NODELAY 在 socket 层统一开启
（crates/net/src/sockets.rs configure_tcp，所有直拨 TCP 含
Nowhere 载体与 refill；经 dialer 时底层出站同理），有真连接
测试断言 nodelay。首包合并：fresh 路径 AuthFrame+FlowStart
单栈缓冲单 write、Morph prelude+nonce 单 write；审计建议的
FlowStart+上层首帧载荷合并与协议冲突（payload 必须等
READY），不做。ClientConfig 每节点一份 TlsConnector 复用；
TLS session resumption 全局禁用（trust.rs，防跨服务器状态），
池命中已省握手，不为 Ember 单开。审计的 refill 并发 ≤2 与
TTL 20s 不采纳：上游 Ember 上限即 8，TTL 须贴 Portal 期限
而非固定 20s（短期限 Portal 会先杀 standby）。

ARCH-01：
- ajson 快路径：不做，量化与理由见本节末尾。
- 虚拟用量节点：已落地。历轮硬化（GLOBAL/include-all 排除、
  显式组列名移除+警告、provider use 排除、share-link 跳过、
  dialer 依赖隔离、x-usage-info 精确形状谓词防藏节点）之外，
  本批把 build_outbound 对 usage_info 节点改为虚拟出站
  VirtualInfo（crates/proxy/src/reject.rs）：kind/addr/udp
  保持 ss/127.0.0.1:1/false 宿主视图不变，connect/associate/
  resolve_udp 立即 Unsupported「read-only subscription info
  node」，零 socket、零 DNS。规则直达、单节点测速、手动选中
  不再真拨 loopback。publish/README 已知限制同步改述。
- QUIC+dialer-proxy 域名：维持 fail-closed。远端解析需新子
  系统：选哪个解析器（硬编码公共 DNS 泄漏查询给第三方且违
  用户 DNS 策略；用 profile nameserver 需把 resolver 策略穿
  过 proxy 层）、TTL 缓存、rebinding/私网过滤（解析结果由
  hop 拨号，可达 hop 内网）、双栈选择。收益只覆盖
  QUIC+dialer+域名这一窄组合，TCP 载体同组合可远程解析、
  QUIC 写 IP+sni/pin 可用。安全取舍维持现状，错误信息已明示
  原因与改法。
- vendor 瘦身：不做大重构。vendor 7 文件 = quinn-proto 6 +
  PATCHES.md，实质 3 个 opt-in 小旋钮（local ACK threshold、
  BBR explicit_pacing opt-out、DATAGRAM drop counters），
  默认全为 stock 行为、PATCHES.md 有台账与 revert 证据；
  inbound/mitm/rules/group 触及多为历轮审计发现的安全硬化
  （空 users fail-closed、jq env 影子、regex 预算、provider
  校验），非 Nowhere 枚举污染，剥离等于回退修复。若其他批次
  改 ACK/pacing 冻结值使旋钮无用，整合阶段再评估删旋钮。

OPS-01：
- probe 错误分类对齐上游 3.7.1（07650d8 + cf88844）：新增
  stage/setup_timeout/setup_result_eof（nowhere/mod.rs），
  TCP 载体分 portal dial / morph prelude / TLS-Morph
  handshake / setup result EOF / flow setup timed out，QUIC
  载体分 QUIC handshake / setup result EOF / timeout；措辞
  对齐上游「failed to read setup result: unexpected end of
  stream」。kind 与 cause 链保留（common::error::context），
  CoreError 直通保 CoreError::of 分类；行为语义不变，仅
  probe/日志可诊断性。组测速错误串即 err.to_string()，直接
  受益。
- 密钥备份/官方更新检查：publish/README 已有专节（关自动
  更新警告、指纹信任锚、密钥单份无备份+丢失处置+离线加密
  异地备份建议），核查无缺口，未实际打包密钥，等用户决定。

§2.3-2.6 与 11 项限制对照：2.3 vendor/跨层见上（前提部分
不成立）；2.4 用量伪节点本批虚拟化解决；2.5 QUIC+dialer
维持披露、full/chacha 与 tsnet 真机空白维持披露、ajson
双头维持披露（README「core 能解析 ≠ app 能拿到」+provider
模板及 URL 明文/UA 风控代价；core 自动注入双头会误伤其他
订阅且属伪装，不做）；2.6 密钥/更新检查文档已齐、备份待
用户。11 项：1 自签冲突维持披露（备份待用户）；2 用量节点
已解决（虚拟出站）；3 无表单维持（换核边界）；4 convert
警告维持（Dart 不读）；5 full/chacha 维持披露；6 tsnet
维持披露；7 QUIC CI loopback 维持（VM 禁 UDP，真机证据）；
8 冻结参数归其他批次 A/B；9 pin 叶证书维持（与上游一致）；
10 QUIC+dialer 域名维持 fail-closed（理由上）；11 官方
更新检查维持披露（README 专节）。

量化（ajson bench，release，本机多批次并行构建 load 5-7，
绝对值偏高、比例可用；严格 JSON 文档，nowhere 节点）：
500 节点/99KB：parse_ajson 全程 15.7ms，其中自研 JSON5
解析 3.46ms、serde_json::Value 2.35ms；5000 节点/1.0MB：
227.8 / 46.2 / 42.2ms；10000 节点（上限）/2.0MB：
813.8 / 159.5 / 145.6ms。即解析只占全程约 20%，转换占
80%；serde 快路径端到端收益 <2%（500 节点约 1.1ms），
且自研解析器已与 serde 同量级（慢约 10-30%，非审计假设
的数倍至十倍）。语义上 plain serde_json::Value 是重复键
last-wins，会推翻 first-wins 防夹带语义与 duplicate 提示、
duplicate anywhere 硬错误，并绕过 MAX_VALUES/字符串/深度
预算；保语义需自写 visitor+预算计数，收益进一步消失。
结论：不做快路径，serde_json 本就是现有依赖、无新依赖
问题，纯粹收益不抵双轨一致性风险。重议触发：转换路径
先优化到解析成为瓶颈，或出现 >10000 节点真实订阅。

本批改动文件：crates/proxy/src/reject.rs（VirtualInfo+测
试）、build.rs（usage_info 虚拟化）、nowhere/mod.rs
（stage/setup_timeout/setup_result_eof+TCP 阶段标注）、
nowhere/quic.rs（QUIC 阶段标注）、nowhere/tests.rs（stage
测试）、config/src/ajson/usage_node.rs（文档）、
publish/README.md（已知限制改述）。测试：proxy nowhere+
reject 148 passed/16 ignored，config ajson 65 passed；
fmt 已跑改动文件。遗留：密钥离线备份待用户决定；冻结
参数/vendor 旋钮去留归整合阶段随其他批次裁决；full/
chacha/tsnet/QUIC loopback 真机证据维持披露。

## 第九轮审计修复与性能优化（nowhere15，2026-12-28）

对象：第九轮审计 13 项，四批次核实修复 + 整合验证。
基线不变：FlClash 0.9.7 / Concord 75f4014 / Nowhere
v3.7.1，不追 main。裁决口径：确定修复（本轮落地）/
已落地（历轮已做、本轮复核）/ 排除（前提或机制论断
经代码核查不成立）/ 维持披露（已知限制不改）。

| 项 | 裁决 | 依据 |
|---|---|---|
| AUD-01 16KiB 页对齐 | 排除 + 硬化 | PT_LOAD 全 0x4000、.so 压缩存储、zipalign -P16 通过；build 脚本钉 link-arg max-page-size=16384、swap zipalign -P 16，防工具链漂移 |
| PERF-01 QUIC 首流解耦 | 已落地（强于蓝图） | 首 flow 头写出即 publish、Refused 也确认扩窗、pending 计数决定生死（批次 D 复核） |
| PERF-05 编译期 +aes | 排除 | aes crate 运行时分派硬件 AES；编译期 +aes 有 SIGILL 风险，不开 |
| PERF-06 Morph 热路径分配 | 前提排除 | 零分配已证；形状矩阵 core-16x16k inner_calls 896 不变，加锁定测试 |
| PERF-07 seal scratch 增长 | 确定修复 | reserve_exact 精确预留，批量 seal 一次长到确切大小（锁定测试） |
| PERF-08 Ember 预连接池 | 已落地（强于蓝图） | 需求驱动 refill、并发信用上限 8、TTL 贴 Portal 期限、指数退避 3→30s、零闲置唤醒 |
| PERF-09 DATAGRAM/UoT 拷贝与锁 | 确定修复 | max_datagram_size 缓存（每包少 1 锁）；UoT 目标头直写 outbox 少 1 拷贝 |
| PERF-10 构建/中继 | 排除 | fat LTO+cgu1 已开、热包 opt3、mimalloc 不引入；中继 32KiB 池化 + 8 批量已在 |
| ARCH-01 ajson/用量节点/QUIC+dialer/vendor | 部分落地 | ajson 快路径量化后不做（端到端 <2%，见批次 D 节）；虚拟用量节点落地（VirtualInfo 零 socket）；QUIC+dialer 维持 fail-closed；vendor 不瘦身 |
| OPS-01 probe 错误分类 | 确定修复 | 对齐上游 3.7.1 阶段标注（portal dial/morph prelude/TLS-Morph handshake/setup result EOF/timeout、QUIC handshake） |
| 冻结：ACK 每 10 包 | 维持冻结 | 机制论断代码核查不成立；待真机裁决实验（下） |
| 冻结：explicit pacing 关 | 维持冻结 | 同上；与上游 stock quinn 行为一致 |
| 冻结：窗口 16/128MiB | 维持冻结 + host 钳制接入 | Android 不变；host QuicWindowLimit 接入（config/quic/mod），iOS 钳制 stream 1MiB/conn 4MiB |

冻结项真机裁决实验设计（未执行，待真机）：同一节点、
同一时段交替 A/B（冻结值 vs 候选值），每组至少 10 次
交替取中位数，指标为单流下载/上传吞吐、首字节延迟、
晚高峰高丢包时段复测；ACK 候选为每 2/4 包、pacing
候选为开 explicit pacing、窗口候选为 8/64 与 32/256MiB。
单次测速不裁决；中位数差 <5% 视为无差异、保持冻结。

行为变化（用户可见）：ajson 用量信息节点变为虚拟
出站——手动选中、规则直达、单节点测速立即以
「read-only subscription info node」失败，零 socket、
零 DNS，不再真拨 127.0.0.1:1；probe/组测速错误串带
阶段标注（如「portal dial failed」「failed to read
setup result: unexpected end of stream」），kind 与
cause 链保留；host 窗口钳制只影响 iOS 宿主（Android
窗口不变）；QUIC 连接关闭 debug 日志多 confirmed/
pending_setups 两字段。其余为分配/拷贝/锁优化与
脚本硬化，无配置语义变化。

整合修复（第九轮集成时发现）：内部构建遗留 xtask
两项红——ratchets（ajson/mod.rs 810 行、quic.rs
1079 行、establish_and_start 155 行、proxy test-only
24→26）与 tunables（MAX_SPARE_CAPACITY 行值、
POOL_REFILL_BACKOFF 改名未登记）。本轮不抬限：
note_document_keys 移入 ajson/notices.rs；quic.rs
建立半部拆到 quic/establish.rs（establish/
watch_direction/write_flow_head/await_setup/
finish_published/publish_session + failure 决策），
establish_and_start 降至限内；pending_snapshot 接入
连接关闭 debug 日志去 cfg(test)，test-only 回落；
tunables 三行按实测登记。xtask 194 全绿。

验证：fmt 全仓干净；clippy 14 crate（api/common/
config/controller/engine/group/proto/proxy/quic/tls/
xtask + inbound/mitm/rules）--all-targets -D warnings
干净；测试 config 539、group 358、tls 343、common
132、controller 24、proto 10、nowhere 142（16
ignored）、reject 6、mitm 536、rules 192、golden 3、
capabilities 2、ajson 65、share_link 43、fuzz_seeds
3、xtask 194；inbound 121 过 + 15 UDP listener 失败
（VM 禁 UDP 环境项）；reject 过滤命中的 masque/ech
QUIC 8 例同为 VM 禁 UDP 超时，非回归。TCP loopback
五组合（core/aes、morph0、full/aes、core/chacha、
full/chacha）对自建 v3.7.1 Portal 各 5/5 含池命中。
patch 214 文件 1,449,256 字节 SHA256
06169884…79e14（--binary --full-index，fuzz seed
非 UTF-8 以 binary 表示），check-source-only 两脚本
通过（4730 tracked blob-hash+mode）；打包
release-grade yes，APK 50,074,516 字节 SHA256
5d8b3942…17fae，libconcord.so 36,118,456 字节
SHA256 01e02404…e6998，701 条目仅 libconcord.so
与官方不同，v2+v3+zipalign -P16 通过，PT_LOAD
全 0x4000，同 keystore 覆盖 nowhere14。CI floors
按实测 85% 重算（config 458、nowhere 120，其余
不变），mini-tree record 版本 nowhere15。QUIC
数据面靠真机验证（VM 禁 UDP）。

未修披露：convert 警告 Dart 不读、编辑器无 nowhere
表单、签名密钥单份无备份（待用户离线备份）、
QUIC+dialer-proxy 域名 server fail-closed、ajson
dns 段不生效、冻结参数待真机 A/B（实验设计上）、
full/chacha 与 tsnet 真机空白、pin 只认叶子。

## 第十轮审计修复（nowhere16，2026-12-29）

对象：第十轮外部审计 F-01~F-10，核实清单见本地
audit-round10/VERIFY.md（9 项确定、F-07 为可选策略、F-08 为
未来 rebase 风险）。审计补丁 09/10/11 均 corrupt 且 F-05 部分
编译不过、F-07 ACK 部分不完整，全部手工落地并修正核实中
发现的坑。编号对应：本地 nowhere16（第九轮内容）已作为公开
nowhere15 发布；本章内容为公开 nowhere16，旧本地 nowhere16
APK 已归档为 archive/*-local-previous，避免同名混淆。基线
不变：FlClash 0.9.7 / Concord 75f4014 / Nowhere v3.7.1，
不追 main。

| 项 | 裁决 | 落地 |
|---|---|---|
| F-01 池内 Buffered 半包 NST 退化共锁 | 确定修复 | establish flush 后立即 try_into_record，入池即 RecordStream；分段 NST 回归测试 |
| F-02 池 Hit 自减 credit 锯齿 | 确定修复 | 删 Hit 自减、保留 credit_at 刷新（审计补丁误删，后者会使活跃期中途半衰）；三波×4 并发全命中测试 |
| F-03 Core+AES QUIC 包未进 4 块并行 | 确定修复 | core 四块 [0,1,tail,tail+1] 一次 encrypt_blocks；全对齐向量逐字节等价 |
| F-04 单包 nonce 批缓存 + IP 快路径 | 确定修复 | 64-nonce 预取缓存；IP 目标 19B 快路径（含审计漏掉的 udp encode 路径） |
| F-05 内存压力联动缺失 | 确定修复 | 见下节 |
| F-06 ajson 万节点转换热点 | 确定修复 | validate 零分配快路径（完整不变量校验）+ 静态 NearMiss 表 + 模板预清洗 |
| F-07 QUIC 60s idle + 慢启动 ACK | 未做，需用户拍板 | idle 180→60 是省电与恢复延迟互换，与性能方向冲突；ACK 补丁不完整（会永久每 2 包 ACK），不合入 |
| F-08 concord 主线 43 冲突 + SessionSlot 断裂 | 延期 | 当前基线不修；基线升级时用拆分补丁栈 + SessionSlot 适配器一并处理，rebase 风险留待届时 |
| F-09 JSON5 行终止符/skip_string 续行 | 确定修复 | CR/U+2028/U+2029 注释终止、\<CR><LF> 续行、escape() \<U+2028> 续行 |
| F-10 server trim 与 IPv6 括号成对剥离 | 确定修复 | 先 trim 再成对剥单层，与 anywhere-rs 一致 |

F-05 内存压力（防杀后台向）：摘掉 memory_pressure() 的
cfg(test/testing) 门控（生产构建此前不存在该函数，审计补丁
编译不过的根源），六处接信号并补审计漏项——TLS record spare
（≤4×~16.4KiB/连接，压力下全清）、QUIC socket 两条 seal
scratch（thread-local 快速路径与锁内 scratch 都清，审计只清
前者）、dgram outbox spare（≤128KiB/会话）、masked pending+
segments（≤256KiB+80/流，drain 后安全清）、TCP 预连接池
（Warning 停补池且落地 refill 不入池、Critical 驱逐全部
standby，≤8 条）、QUIC 连接窗动态钳制（Warning 32MiB=
上游 profile、Critical 16MiB；确认时、新流时、watcher
30s tick 三路同步，压力解除自动恢复，不再整会话钉死；
vendor quinn-proto 缩窗 debt 在扩窗时先抵扣，防 shrink/
expand 循环把对端额度放大到任一窗口之上，PATCHES.md
台账同步）。常驻回收量化（压力触发后）：每 TLS 连接
≤65KiB、每 UDP 会话 ≤128KiB 量级、每 masked 流
≤256KiB、每线程/每 socket seal scratch 至最大 GSO 批、
池 standby 全数（Critical）、QUIC 未读重组信用上限
128→32/16MiB。信号链 caveat：Android host 压力信号仅
MITM 开启时轮询，MITM 关时只剩 watchdog RSS 一路，接了
有用但不覆盖全部低内存场景；已保留 spare 只在下次活动
时清（与既有 packet/stream_buffer 模式一致）。

性能汇总（结构性计数与 VM bench；VM 数字有漂移，不外推
真机百分比）：

| 项 | 量化 |
|---|---|
| F-03 AES 并行 | Core+AES QUIC 包每包 3~4 次串行单块 encrypt_block → 1 次 4 路并行 encrypt_blocks（收发双向每包省 4~6 次串行块延迟与分派）；零分配不变 |
| F-02 冷拨号 | 4 并发波次 credit 不再被 Hit 砍到 1：第 2、3 波 4/4 命中（修复前第 3 波 1/4），每波少 2~3 条冷拨号、每条 ≥2 RTT；池上限仍 8、空闲 15s 半衰 |
| F-06 ajson | 万节点转换分配 -62%（VM bench，比例可用、绝对值漂移）；validate 二次 parse_proxy 与每节点 NearMiss 构造消除 |
| F-01 | 稳态零成本；命中退化时消除每 poll 共锁 + 每记录堆分配，池内不再常驻 rustls 握手状态 |
| F-04 | 单包 ChaCha generate 调用 -98.4%（64 合 1，锁次数不变）；IP 包免 257B 栈清零（至多 238B，可能已被编译器消除） |
| F-05 | 非吞吐项：压力时回收见上；无压力时每处仅一次原子加载 |

整合修复：morph.rs 非测试行 860 超 800 ratchet 上限，
prelude/nonce 拆到 morph/prelude.rs（不抬限）；common
test-only 计数 6→4 下调登记；MAX_IP_TARGET_LEN 与
UDP_NONCE_STREAM_LIMIT 路径补 wire 登记。xtask 194 全绿。

验证：fmt 全仓干净；clippy 14 crate（api/common/config/
controller/engine/group/proto/proxy/quic/tls/xtask +
inbound/mitm/rules）--all-targets -D warnings 干净；
测试 config 543、nowhere 150（17 ignored）、mitm 536、
rules 192、group 358、tls 343、common 132、controller
24、proto 10、xtask 194、engine oom 29；inbound 121 过
+15 UDP listener 失败、quic 60 过 +3 UDP 失败、dgram
relay 2 例、api 1 例、engine 全量 36 例——均为 VM 禁
UDP/权限环境项（PermissionDenied 实测），非回归。
TCP loopback 五组合（core/aes、morph0、full/aes、
core/chacha、full/chacha）对自建 v3.7.1 Portal 各 5/5
含池命中。patch 219 文件 1,521,166 字节 SHA256
599b48b9…dbd2a（--binary --full-index），check-source-only
通过（219 patch paths，4732 tracked blob-hash+mode）。
打包 release-grade yes，APK 50,078,612 字节 SHA256
9b54bfb0…b98f，libconcord.so 36,137,272 字节 SHA256
11060158…375，701 条目仅 libconcord.so 与官方不同，
v2+v3+zipalign -P16 通过，PT_LOAD 全 0x4000，同
keystore 覆盖 nowhere15；打包脚本默认标签同步升
nowhere16 后重编重签，脚本哈希与发布记录一致。QUIC 数据面靠真机验证（VM 禁 UDP）。

未修披露：F-07 idle 60s 待用户拍板（ACK 不做）；F-08
rebase 风险留待 concord 基线升级；convert 警告 Dart
不读、编辑器无 nowhere 表单、签名密钥单份无备份、
QUIC+dialer-proxy 域名 server fail-closed、ajson dns
段不生效、冻结参数待真机 A/B、full/chacha 与 tsnet
真机空白、pin 只认叶子。

## 第十一轮审计修复（nowhere17，2026-12-29）

对象：第十一轮外部审计（nowhere16，1 P0 + 17 P1 + P2 精选），
四批次核实修复 + 整合验证。基线不变：FlClash 0.9.7 /
Concord 75f4014 / Nowhere v3.7.1，不追 main。F-07 定案记录：
用户 2026-12-29 决定 QUIC idle 保持 180s、F-07 关闭、以后
不再询问；本轮未改 idle（180s）、窗口 16/128MiB、ACK 每
10 包、explicit pacing 关、DATAGRAM buffer 4MiB。

| 项 | 裁决 | 落地与量化 |
|---|---|---|
| P0-1 VMess partial frame 明文泄漏 | 确定修复 | frame 事务化（双计数预检+回滚）、outbox 回滚+致命毒化（单包拒绝不误杀）、CFB 回滚；热路径 +2 次 u32 比较，零分配。未预留 End 帧（恰好耗尽以 EOF 关闭，无泄漏） |
| P1-1 masked 读 memset | 确定修复（幅度修正） | ReadBuf unfilled 直交 inner，memset 字节/poll 由 max(0,allowed-已初始化)→0；unsafe 豁免登记 rules.md+xtask EXEMPT。VM 微基准 256KiB memset 约 5-20µs/次，不外推真机% |
| P1-2 池 credit 速率模型 | 确定修复 | ember 同模型（tau=1s、每 flow +1），target=max(并发,速率)；模拟命中 19/60→56/60 |
| P1-3 池 deadline 误杀 | 确定修复 | READY EWMA 入 deadline（1s→3s 场景，上界 5s 不变）；超时只弃连接不清池 |
| P1-4 refill sibling/backoff | 确定修复 | 失败不取消 sibling、backoff 只 arm 一次、fresh 成功清 backoff；空池窗口 30s→下个成功即恢复 |
| P1-5 idle standby 过期/pressure | 确定修复（proxy 侧） | sweeper（有 standby 才 armed、1s tick）TTL/Critical/trim/全局预算 64；outbox spare idle 30s 释放（约 256KiB/会话→0） |
| P1-6 DATAGRAM 背压 | 确定修复（4MiB 冻结） | 512KiB all-or-nothing 准入、drop-newest、CLOSE 不被挤；排队上界 10Mbps 约 3.2s→0.41s。512KiB 为 A/B 起点 |
| P1-7 QUIC 窗口 pressure 竞态 | 确定修复（16/128 冻结） | window_lock 串行化 sync、锁内重读 pressure |
| P1-8 shadowquic cap 绕过 | 确定修复 | recv_ids 上界 65536→8192、pending TTL 10s、refuse 唤醒+waiter 上限 10s |
| P1-9 全局 probe 上限 | 确定修复 | per-engine 信号量 64（排队不计 deadline）、delay 默认 32/上限 64；reload 重叠理论峰值 128，如实披露 |
| P1-10 fancy 预算覆盖/扣费 | 确定修复 | DOMAIN/PROCESS/URL 全覆盖、分级 tier [1k,10k,100k] 扣费；普通 lookaround 单 flow 100→10000 次 |
| P1-11 near-miss DP 放大 | 确定修复 | 栈上 DP 零分配+长度分桶+有界缓存；未知键 >256（ajson）/>512（nowhere）fail-closed |
| P1-12 filter 无上限 | 确定修复 | 总长/parts/pattern 上限、fancy size_limit、编译缓存+命中集 memoize（G×N→不同 filter×N） |
| P1-13 nowhere 链接语义 | 确定修复 | 对照 AnywhereKit：空值/别名冲突/morph 非 0-1/userinfo 密码/无括号 IPv6 等拒绝；encode 静默丢字段改 note |
| P1-14 链接列表/query 上限 | 确定修复 | 订阅 64MiB/行数/节点 10000/单行 64KiB/query 256 对；单链接直达省 2-3 遍；xhttp 解包 ≤4 层消 O(n²) |
| P1-15 raw YAML 深度/大小 | 确定修复（机制修正） | 文档 ≤64MiB、flow/block 各 128+总深度 128 |
| P1-16 CI Android check | 确定落地 | android-check job（aarch64 cargo check，runner NDK 非 pin r28c，边界写明）；本地 NDK 同命令验到编译阶段，整合后全绿待 CI |
| P1-17 tag/脚本版本一致性 | CI 门禁落地；密钥单点只披露 | 脚本默认值/fixtures/README/tag 四处断言；密钥备份仍待维护者，README 已披露 |
| P2 chacha20 opt-3 | 已采用 | A/B 体积 +48B，x86 吞吐中位数相同（SIMD 主导），ARM 收益未实测不外推 |
| P2 AES 8/16 块批 | 已做 16/8/4 分级 | encrypt_blocks 调用 256KiB 4096→1024 次；VM dev bench 宽16 +30% 量级，不外推真机 |
| P2 UDP 热路径 | 子集 | reassembly watcher 唤醒由每 slot→每最早 expiry；批量 API/GSO/hub 配额未动（中高风险） |
| P2 GSO 段上限 | 只评估不改 | vendor 常量 10 为有意保留登记值；建议单独 vendor 轮试 32+真机 A/B |
| P2 BBR/ACK | 冻结未动 | 待真机 A/B，无新证据推翻 |
| P2 GRO bound | 已修复 | 按段+KiB 计工作量、预算 512/poll；满 GRO meta 139 单位 |
| P2 TLS in-place seal | 已落地 | ≤16KiB 原地 seal 省一次 memcpy（16KiB 约 1-2µs ARM 量级）；mtu=0 不缩读粒度；>16KiB 回退拷贝 |
| P2 record poll_write 重复发送 | 已修复 | seal 后 drain 出错报 Ok(accepted)、seal 出错 poison；重试不重发 |
| P2 controller 快照 | 已修复 | 借用序列化每记录省约 7-25+ 分配；共享帧 25ms 窗口 S 订阅者构建 S→1 |
| P2 MITM pattern/jq 预算 | pattern 已修；jq 无低风险修法 | pattern 分级+aggregate 2M steps/stretch；jq 中间值仍无硬上界（jaq 无 fuel，shadow 语义风险），如实披露 |
| P2 provider carry-over/jitter/single-flight | jitter/single-flight 已修；carry-over 未做 | 同 node 配置探针 G→1 拨号；相位分散 min(period/10,30s)；carry-over 需 engine 改造，超出低风险子集 |
| P2 缓存哈希/etag | 已修复 | etag ≤1024B；meta 命中跳过全文件读+SHA256（304 路径 1→0 次） |
| P2 规则集 warnings/MRS | warnings 已修；MRS 子集 | warnings ≤101 条/单条 ≤515B；MRS capacity ≤1.5×len+64KiB；compiled cache 属 engine 未做 |
| P2 ajson/config | 已修复 | sniff 8MiB 预算、LoadReport 1000/表、carried probe ≤32、Anywhere 可读三处修复、简单类型省一遍 parse+深克隆消除 |
| P2 fuzz seeds/CI 回放 | 已落地 | 新增 nowhere_tcp_chacha_full 与 ajson_nowhere seed（共 158 seeds/18 target）；CI seed 非空+nowhere/ajson 断言+TLS currency 回放；不跑 libFuzzer（未 pin nightly） |
| P2 CI 缓存/cargo-deny | 缓存已落地；deny 暂缓 | registry/target 拆分、restore 前缀止于 lockfile；deny 需验证 action pin 后单独 job |

整合事项：新 tunable 常量 19 条登记
.agents/reference-choices/tunables/（config 内联字面量按
规则不入闸）；ratchets 不抬限拆分（pool→state/guards/sweep、
nowhere build 独立、json5 lex、六个超长函数抽 helper、
proxy test-only 回落：dgram TTL 改参数注入）；README 补丁
文件数以最终 patch 251 为准；批次 A 已知失败复核：
shadowquic 集成 TimedOut 为 VM 环境（UDP sendto 实测
EPERM，握手 5s 超时），非并行改动，单元测试全过。

行为变化（用户可见）：未知键洪泛/超限 filter/超限订阅/
畸形 nowhere 链接由接受变拒绝或跳过该节点；encode notes
新增 dialer-proxy/udp:false 命名；DATAGRAM 排队超 512KiB
丢最新包；测速并发全局封顶；池 standby 主动过期与全局
预算；fancy 规则普通 pattern 不再被最坏扣费误杀、灾难性
pattern 全规则类型计入预算；其余无 wire/配置语义变化。

验证：fmt 全仓干净；clippy 14 crate（api/common/config/
controller/engine/group/proto/proxy/quic/tls/xtask +
inbound/mitm/rules）--all-targets -D warnings 干净；
测试 config 550、ajson 71、share_link 45、golden 3、
fuzz_seeds 3、group 361、common 132、controller 25、
proto 10、rules 195、tls 347、mitm 537、nowhere 156、
proxy 相关子集 223、engine oom 29、xtask 194；
api 75+1、quic 60+4、inbound 121+15、shadowquic 集成与
proxy 全量 UDP 类失败均为 VM 禁 UDP 环境项（sendto
EPERM 实测），非回归；proxy 全量因 UDP 超时未在 VM 跑完，
相关子集全过。TCP loopback 五组合（core/aes、morph0、
full/aes、core/chacha、full/chacha）对自建 v3.7.1 Portal
各 5/5 含池命中。patch 251 文件 1,768,610 字节 SHA256
167bcec9…1858（--binary --full-index），check-source-only
通过（251 patch paths，4739 tracked blob-hash+mode）。
打包 release-grade yes，APK 50,140,052 字节 SHA256
ace72064…e6ad，libconcord.so 36,256,968 字节 SHA256
841e7134…5df，701 条目仅 libconcord.so 与官方不同，
v2+v3+zipalign -P16 通过，PT_LOAD 全 0x4000，同 keystore
覆盖 nowhere16。CI floors 按实测 85% 重算（config 467、
nowhere 132 等），android-check job 保留。本包尚未推送/
发布，等用户确认；打 tag 前 main CI 必须绿跑。

未修披露：convert 警告 Dart 不读、编辑器无 nowhere 表单、
签名密钥单份无备份、QUIC+dialer-proxy 域名 server
fail-closed、ajson dns 段不生效、冻结参数待真机 A/B、
jq 中间值无硬上界、provider carry-over 未做、GSO 段上限
待 vendor 轮、full/chacha 与 tsnet 真机空白、pin 只认叶子。

CI 修复（main CI #50，2026-12-29）：patch-tests 唯一失败
engine `a_profile_past_the_resource_budget_is_read_and_a_rule_set_is_not`
——上游旧测试断言 >64MiB profile 仍可读，与第十一轮 P1-15
有意行为变化（profile/override 文档 ≤64MiB，yaml.rs）冲突，
本地确定性复现（validate 返回 "the profile is larger than
64 MiB"）。修复为更新该测试语义：恰在预算内可读、超 1 字节
拒绝、规则集仍不读；改动仅在 #[cfg(test)] 内，libconcord.so
与 APK 哈希不变（ace72064…e6ad），补丁更新为 1,768,610 字节
SHA256 167bcec9…1858，check-source-only 通过。

CI 修复二（main CI #52，2026-12-29）：android-check 绿，
patch-tests 唯一失败 concord-quic
`a_flood_of_undecodable_datagrams_yields_instead_of_busy_looping`
（socket.rs，断言 inbox 剩 36、实得 0）。根因：第十一轮
GRO work bound 把每 poll 丢弃上限由 64 批改为 512 work
units（段+KiB，MAX_DROPPED_WORK_PER_POLL），该测试仍按旧
64 上限推 100 个 3 字节不可解码包——每包计 1 单位，100
远低于 512，全部被消费后队列空返回 Pending。本地确定性
复现（QueueSocket 假 socket，不需真实 UDP，与 CI 同断言
同数值），非 flaky、非实现 bug。修复为同步测试语义：推
600 包，断言恰消费 512、剩 88、Pending 且自唤醒；另修
poll_recv 一处过期注释（yield after 64）。改动仅测试与
注释，libconcord.so 与 APK 哈希不变（ace72064…e6ad），
补丁更新为 1,768,854 字节 SHA256 fd027c0d…53a3f1，
check-source-only 通过（251 patch paths，4739 tracked
blob-hash+mode）；concord-quic lib 本地 61 过、3 项真实
UDP 环境失败（VM 禁 UDP）。
