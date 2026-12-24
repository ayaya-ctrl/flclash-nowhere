# Nowhere（NW3）协议笔记 — 面向 FlClash / Concord 客户端 outbound 整合

> **历史快照（2026-12-21，整合实施前）**：本文基于当时克隆的
> Nowhere v3.6.2 上游源码（commit 见下）做只读分析，文中的
> 「未验证」项多数已在实现、loopback 与真机测试中销账，个别
> 表述可能已被后续版本/审计修正。当前状态与限制以仓库根目录
> 的 README.md 与 REPORT.md 为准；协议细节仍以上游 Nowhere
> 仓库与规范仓库为准。

> 只读源码分析，未运行仓库任何代码，未连接任何真实节点。
> 分析对象：`git clone --depth 50 https://github.com/NodePassProject/Nowhere`
> 落盘于 `nowhere-upstream/`。
> **分析的 commit：`00000cd5525853d820c7d1d720a073dae0157967`（`main` HEAD，同时是 tag `v3.6.2`，`Cargo.toml` version 3.6.2）。**
> 浅克隆中可见 tag `v3.3.0 … v3.6.1, v3.6.2`；即克隆时上游最新正式版已是 **v3.6.2**，比任务背景中的 v3.6.1（2026-12-06）新一版，`v3.6.1` 是 HEAD 之前的旧 tag。
> ⚠️ **未验证**：v3.6.1 → v3.6.2 之间是否有线协议变更（本次未做 tag 间 diff）。用户新加坡节点的服务端版本若是 3.6.1，动手实现前应补一次 `v3.6.1..v3.6.2` 的 protocol/transport 目录 diff 确认兼容性。
> 下文路径均为相对上游仓库根的路径。仓库内 `docs/protocol.md` 只是指向独立规范仓库 `NodePassProject/Nowhere-Protocol` 的链接页；本笔记的字节级结论全部来自本仓库源码与 `docs/`，未克隆规范仓库。

**一句话概括**：NW3 = 在 TLS 1.3（TCP 载体，每 Flow 一条连接）或 QUIC（UDP 载体，单连接多路复用）之上，用 TLS exporter 绑定的 HMAC AuthFrame 做连接认证，用 1 字节 FlowStart + SOCKS5 式目标地址开 Flow、1 字节 SetupResult 确认后转发裸 TCP 字节或带地址的 UDP 包；Morph 是可选的、配置预共享（不协商）的传输层字节掩码（prelude + 方向密钥流 XOR），套在 TLS/QUIC 之外、之下。

---

## 1. 许可证

- `LICENSE`：GNU GPL v3 全文，文件头 `Copyright (C) 2026 NodePassProject <https://github.com/NodePassProject>`。
- `Cargo.toml`：`license = "GPL-3.0-only"`（**only**，不是 or-later；LICENSE 末尾的 "or any later version" 是 GPL 附带的 how-to-apply 模板文字，不构成授权升级）。
- 每个源文件头都有 `// Copyright (C) 2026 NodePassProject …` + `// SPDX-License-Identifier: GPL-3.0-only`。
- **与 GPL-3.0 项目整合：兼容。** 把上游代码（哪怕改写/移植）并入 GPL-3.0 的 FlClash/Concord，许可证层面同为 GPL-3.0-only，无冲突。义务（GPLv3 通用要求，非法律意见）：
  - 保留版权声明与许可证声明（文件头 copyright + SPDX 建议原样保留在移植文件上）；
  - 修改过的文件标注已修改（GPLv3 §5a）；
  - 分发时提供对应源码、整体以 GPL-3.0 授权、不附加额外限制；
  - 无担保声明保留。
- 若只是照协议**独立重写**（不复制代码表达），版权义务弱得多，但仍建议在模块文档里署名协议出处（NodePassProject/Nowhere，GPL-3.0-only）——这是工程礼貌而非已验证的法律结论。

## 2. 角色模型（注意：客户端叫 Vector，不叫 Portal）

`README.md` 架构图 + `docs/egress.md`：

```text
Vector ──TLS/QUIC──▶ Portal ──Direct/SOCKS5──▶ Target
                       ▲
Egress ──TLS/QUIC──────┘        Egress ──TCP/UDP──▶ Target
```

| 角色 | 是什么 | 连接方向 |
|---|---|---|
| **Vector** | **客户端**。本地开 SOCKS5 入口（`in=`），把应用流量经 NW3 送到 Portal | 主动连 Portal |
| **Portal** | **服务端**（用户新加坡节点就是它）。监听 TLS 和/或 QUIC，认证后按固定出口 `out=` 转发：`direct` 直连目标、`[user:pass@]host:port` 走 SOCKS5 上游、`egress` 交给注册的 Egress | 被动监听 |
| **Egress** | 远程出口。主动连回 Portal 注册，Portal 把 Flow 反向开到它身上，由它连目标；其主机无需入站端口 | 主动连 Portal |

- **Concord outbound 要实现的是 Vector 侧**（任务背景里"客户端侧（Portal 角色）"的叫法与上游相反：Portal 是服务端）。Anywhere 里配置的节点 = Portal 的地址+共享密钥，Anywhere 本身扮演 Vector。
- Vector 与 Egress 都是 Portal 的传输层客户端，共用同一 Shared Key、同一套载体与 Morph；区别只在 AuthFrame 的角色密钥（§3.2）和注册流程。**客户端整合不需要实现 Egress**，但要知道 Portal 会用同一把钥匙区分两种角色。
- 一个 Portal 实例只有一个固定出口；Vector/Egress 各选一种载体（tcp 或 udp），Portal 可同时监听两种（同端口或分端口，见 §6）。

## 3. 线协议 NW3

常量：ALPN = `nw3`（`src/protocol/mod.rs: ALPN`）。**NW3 自身没有版本字段、没有能力协商**：版本靠 ALPN `nw3` + 强制 TLS 1.3 区分；Morph 开关/Grade/Cipher 靠两端配置预先一致（§5.5），不一致时握手直接失败（Morph TCP 下还是静默失败，见 §5.2）。

### 3.1 握手总流程（Vector 视角）

**TCP 载体**（`src/vector/tls.rs: ClientTls::connect_tcp`、`src/vector/client/mod.rs: PortalClient::open_tls_stream/open_tls_flow`；服务端 `src/portal/conn.rs: tcp`）：

1. TCP 连接到 Portal（`TCP_NODELAY` 开）。
2. 若 Morph 开：客户端先发 **64 字节 Prelude + 12 字节 Nonce**（明文，编码见 §5.2），然后整个 TLS 字节流经 Morph 掩码（§5.3）。Morph 关：直接裸 TLS。
3. TLS 1.3 握手，ALPN 必须协商出 `nw3`，0-RTT/early data 禁用。证书验证见 §4.1。
4. 客户端取 TLS exporter（§3.2），在 TLS 通道内发 **AuthFrame（16 字节）**，紧接着发 **FlowStart + 目标地址**（TCP Flow）或仅 FlowStart（UDP Flow）。上游实现把 AuthFrame 与请求分两次 write，但 Portal 是顺序 read_exact，流水线合并发送亦可。
5. Portal 认证通过、拨通目标（或备好 UDP 出口）后回 **SetupResult（1 字节）**。`0x00`=READY 后才开始转发载荷。
   - ⚠️ **READY 之前不许发载荷**：Portal 在拨号期间监视入站字节，提前到达的载荷字节会让 Flow 以 `target payload arrived before READY` 失败（`src/portal/forward/incoming.rs: Incoming::closed`，`src/portal/forward/tcp.rs/udp.rs` 中与 dial 竞速）。Concord outbound 若有 early-data/预写习惯，必须缓冲到 READY。
6. 一条 TLS 连接 = 一个 Flow，Flow 结束连接即弃，**不可复用、不可多路复用**（`docs/configuration.md` "TLS dedicates a connection to each Flow"；Portal `serve` 只处理一个请求）。

**QUIC 载体**（`src/vector/client/quic.rs: connect_quic/open_quic_flow_inner/start_quic_flow`；服务端 `src/portal/conn.rs: quic/quic_authenticated`）：

1. 若 Morph 开：新 UDP socket 先发一个独立的 **12 字节 UDP Prelude 数据报**（§5.4），之后每个 QUIC 数据报都带 12 字节 Nonce 前缀并掩码。Morph 关：原生 QUIC。
2. QUIC 握手（TLS 1.3、ALPN `nw3`、0-RTT 关）。Portal 对未验证地址强制 Retry（`src/portal/runtime/mod.rs: quic_loop` 调 `incoming.retry()`）。
3. **AuthFrame 只出现在第一条客户端双向流（stream 0）开头**，与第一个 Flow 的 FlowStart+地址流水线连发（上游实现如此）。Portal 要求认证必须在 stream 0（`recv.id() != 0` 直接断开）。也支持"auth-only stream 0"：只发 AuthFrame 然后 FIN，Portal 静默结束该流、连接保持，后续流开 Flow（`src/portal/forward/mod.rs: serve_request` 对 stream 0 EOF 的特判；`docs/interoperability.md` 列为必测项）。
4. 后续 Flow 各开一条客户端双向流（stream 4, 8, 12, …），只发 FlowStart(+地址)，等 SetupResult。连接可长期复用、并发多 Flow；认证前 Portal 只给 1 条双向流额度，认证后放宽到 1024（`conn.rs: set_max_concurrent_bi_streams(1024)`）。客户端方向同理只允许服务端开 1 条双向流（实际不应开；Vector 收到服务端双向流会以 `role direction violation` 关连接，`client/quic.rs` 的 monitor 任务）、0 条单向流。
5. TCP Flow 的载荷走该流；UDP Flow 的载荷走 QUIC DATAGRAM，控制流保持打开但 READY 后不再传数据（§3.4）。

超时（上游默认值，`docs/configuration.md` + `src/common/config.rs`）：握手+认证 `NOW_HANDSHAKE_TIMEOUT`，未设置时由 Shared Key 确定性派生 3.0–30.0s（`HMAC-SHA256(key=SharedKey, "nowhere/handshake-timeout")` 取前 8 字节 BE64，`3000 + 100*(v % 271)` ms）；Flow 建立全程 `NOW_FLOW_SETUP_TIMEOUT` 默认 20s（含 DNS/连接/认证/READY 的总预算）。客户端实现应至少有同量级的总预算，Morph TCP 下 Portal 的静默拒绝会把失败拖满这个窗口（§5.2），超时设太短会误判、太长会卡死。

### 3.2 认证（AuthFrame）

`src/protocol/auth.rs`（`Credentials::from_shared_key`、`derive_key`、`encode_auth_frame`、`validate_auth_frame`）：

- **Shared Key**：恰好 **32 个小写十六进制字符**，URL 中 percent-decode 一次后**按 ASCII 文本字节使用，不做 hex 解码**（`validated_shared_key`）。`nowhere generate-key` 是 16 字节 CSPRNG 的 hex 编码，即 128 bit 熵；格式本身不保证熵。
- 派生（HKDF 形状的 HMAC 链，注意 salt 先哈希）：
  ```text
  salt       = SHA256("nowhere/nw3/auth-root")
  auth_root  = HMAC-SHA256(key=salt, msg=SharedKey_ascii)
  vector_key = HMAC-SHA256(key=auth_root, msg="vector-authentication" || 0x01)
  egress_key = HMAC-SHA256(key=auth_root, msg="egress-authentication" || 0x01)
  ```
- **Exporter**：TLS exporter，label = `EXPORTER-Nowhere-nw3-Auth`（`AUTH_EXPORTER_LABEL`），context = 空，长度 32 字节。TCP 载体用 rustls `export_keying_material(..., Some(&[]))`，QUIC 用 quinn `connection.export_keying_material(..., b"")`——同一连接两端导出值相同、不同连接不同，AuthFrame 因此天然绑定连接、不可跨连接重放（新连接 exporter 不同）。
- **AuthFrame（16 字节）**：
  ```text
  AuthFrame = HMAC-SHA256(key=vector_key, msg=transport_byte || exporter32)[0..16]
  transport_byte: 0x01 = TLS/TCP, 0x02 = QUIC   (AuthTransport)
  ```
  无 nonce/salt 字段在线上——随机性全部来自 exporter。
- Portal 对 vector/egress 两把钥匙都算一遍、常量时间比较（`subtle::ConstantTimeEq`），必须恰好命中一个角色；命中 Egress 但 Portal 不是 `out=egress` 也拒绝。认证失败直接断开、无错误码（Morph TCP 下还静默拖到 deadline，§5.2）。

### 3.3 Flow 建立帧

`src/protocol/flow.rs`（`FlowKind`、`read_flow_start`）、`src/protocol/request.rs`（`Target`、`encode_flow_request_into`、`encode_target_into`/`decode_target`）、`src/protocol/result.rs`（`SetupResult`）：

- **FlowStart：1 字节**。`0x00`=TCP，`0x01`=UDP。解码只看 bit0，其余 bit 是保留位、被忽略（`FlowKind::try_from`: `value & 1`）——发送端应只发 0x00/0x01。
- **TCP Flow** 紧跟目标地址（SOCKS5 ATYP 兼容编码，`Target`）：
  | ATYP | 格式 | 总长 |
  |---|---|---|
  | `0x01` IPv4 | `01 || ipv4(4) || port BE16` | 7 |
  | `0x03` 域名 | `03 || len(1) || domain || port BE16` | 4+len，len ≤ 253 |
  | `0x04` IPv6 | `04 || ipv6(16) || port BE16` | 19 |
  域名须是 ASCII/IDNA 线格式：label 1–63 字节、字母数字与连字符、不以连字符起止（`src/protocol/util.rs: validate_domain_bytes`）；端口不得为 0。域名由出口端（Portal/Egress）解析，客户端不要预解析——这是保留域名语义的关键。
- **UDP Flow** 无目标地址（多目标，逐包带地址，§3.4）。
- **SetupResult：1 字节**，Portal → Vector：
  | 值 | 含义 |
  |---|---|
  | `0x00` | READY，可以发载荷 |
  | `0x01` | InvalidRequest |
  | `0x02` | FlowLimit（Portal Flow 并发额度满） |
  | `0x03` | DialFailed（目标拨号/UDP 出口准备失败） |
  | `0x04` | InternalError |
  非 READY 时 Portal 写完该字节后 shutdown 写方向。READY 的语义是"目标已拨通/UDP 出口已备好"，不是"请求已收到"——所以 TCP Flow 的建立延迟包含 Portal 到目标的拨号时间。

### 3.4 载荷帧格式

**TCP Flow**：READY 后就是裸字节流，无长度前缀、无分帧（TLS 记录或 QUIC stream 自带边界/流控）。半关闭语义见 §3.6。

**UDP Flow**：每个 UDP 包的"body" = `Target编码（同 §3.3 地址格式） || UDP载荷`。上行地址是目的地，下行地址是**实际来源地址**（含域名型来源的保留，见 `docs/configuration.md` SOCKS 出口说明）。一个 Flow 可发往多个目的地。空 UDP 载荷允许（body 只有地址）。body 上限 65535 字节（`UDP_PACKET_MAX`）。

两种载体的封装不同：

- **TLS/TCP 载体 = UoT（UDP over stream）**（`src/protocol/uot.rs: write_udp_packet`，读侧 `src/vector/udp_flow/framing.rs: UotReadState`）：
  ```text
  u16 BE body_len || body
  ```
  就这么简单。注意这意味着 TCP 载体上的 UDP 是可靠有序的（队头阻塞），且受 TLS/TCP 流控。
- **QUIC 载体 = QUIC DATAGRAM**（`src/protocol/datagram.rs`）。每条 DATAGRAM：
  ```text
  首 4 字节 BE u32:  [type:2bit][flow_id:30bit]
  type 0 = DATA:     header || body
  type 1 = FRAGMENT: header || packet_id u32 BE || frag_index u8 || frag_count u8 || total_len u16 BE || body切片
  type 2 = CLOSE:    只有 header（4 字节整）
  type 3 = 非法
  ```
  - `flow_id` 由控制流的 QUIC stream id 派生、**不在线上协商**：`flow_id = (stream_id >> 2) + 1`（`src/protocol/flow.rs: udp_flow_id`）。Vector 开的流 0→1、4→2、8→3…；`MAX_FLOW_ID = 2^30-1`，耗尽则停新 Flow、排空并关连接重连。
  - body 放不进一条 DATAGRAM（`max_datagram_size`）时必须分片：`packet_id` 非零、每 Flow 内递增（回绕跳过 0，`src/common/datagram.rs: send_quic_udp_packet/take_packet_id`），`frag_count` 2..=255，`total_len` 是完整 body 长度。能整包发时禁止用分片格式。
  - 重组（`src/protocol/reassembly.rs: DatagramReassembler`）：按 `(flow_id, packet_id)`，默认最多 64 个未完成包、TTL 10s、字节预算与连接级 UDP 队列共享（默认 4 MiB）；元数据冲突/重复片冲突整包丢弃；乱序、重复（内容相同）容忍。
  - 未知 flow_id、未 READY 的 Flow、未认证连接的 DATAGRAM 一律丢弃（`src/transport/quic_runtime.rs: QuicConnection::dispatch`，route 有 `ready` 标志，READY 后才 `activate`）。
  - 对端若不支持 QUIC DATAGRAM（`max_datagram_size()` 为 None），UDP Flow 建立直接失败——客户端建 QUIC 连接时必须开启 datagram 收发缓冲（上游各 4 MiB）。

### 3.5 流控 / 窗口

NW3 应用层**没有自己的窗口协议**，全部借载体：

- TCP 载体：TCP 窗口 + TLS 记录。Morph 密钥流有每方向上限（ChaCha20 `2^38-64` 字节、AES-CTR `2^48` 字节，`src/transport/morph/cipher.rs: TcpCipher::limit`），到限报错断流——实际不可达，但实现要处理 seek/计数不溢出。
- QUIC 载体（`src/transport/quic.rs: TransportFlowControl`，`src/vector/client/quic.rs: connect_quic`，`src/portal/listener.rs: configure_transport`）：三档 profile，默认 `throughput`：单流接收窗口 4 MiB、连接接收窗口 32 MiB、发送窗口 32 MiB（`memory` 4/16/8、`balanced` 4/16/16）。认证前连接接收窗口压到 64 KiB，认证后抬升。拥塞控制 BBR（quinn `BbrConfig`）。
- QUIC DATAGRAM 不受 stream 流控约束，靠应用层预算兜底：连接级 UDP 队列/重组预留默认 4 MiB（`NOW_QUIC_UDP_QUEUE_BYTES`），每 Flow 的投递 channel 容量 64，队列满时非阻塞丢弃、不能拖死同连接其他 Flow。
- 可选限速 `rate`/`etar`（Mbps，Vector→Target / Target→Vector 方向）是各端本地策略，不上线协商。

### 3.6 心跳 / 保活与关闭语义

- **TCP 载体**：Vector 侧无应用心跳、无 TCP keepalive（只有 Egress 的 TLS 待命连接设 15s keepalive，`docs/egress.md`）。已建立 TCP Flow 无读空闲超时。半关闭：一方向 EOF 后 shutdown 对端写方向，另一方向最多再等 `NOW_TCP_READ_TIMEOUT`（默认 30s，流量不重置）强制结束（`src/vector/flow.rs: relay_tcp`、`src/portal/forward/tcp.rs`）。
- **QUIC 载体**：keepalive 间隔 15s（客户端 `connect_quic` 设置；Egress 文档亦称两端 15s），传输空闲超时 = `NOW_UDP_IDLE_TIMEOUT` 默认 120s。UDP Flow 本身也有 120s 活动空闲超时（Portal 侧 `relay_udp` 的 idle 计时，有成功转发才重置）。
- **UDP Flow 关闭**（QUIC）：任一端可发 CLOSE DATAGRAM（type 2），但**不依赖它**——控制流 FIN / RESET / STOP_SENDING、空闲超时、连接丢失都独立回收 Flow 与重组状态（`src/vector/udp_flow/mod.rs: UdpTunnel::quic/close` 的监视任务）。客户端主动关 UDP Flow 时上游做法：移除本地 route + 发一条 CLOSE（best-effort）。
- **UDP Flow 关闭**（TLS/UoT）：关连接（shutdown 写方向）；包边界处 EOF 是正常关闭，截断的长度/载荷是错误（`UotReadState::read_packet`）。
- **QUIC 连接关闭**：上游用 application error code 0 + reason `"shutdown"`；角色方向违规用 code 1。Flow ID 耗尽时先 drain（默认 5s `NOW_SHUTDOWN_TIMEOUT`）再关。
- TCP Flow 在 QUIC 上：流 FIN = 半关闭，语义同 TCP；连接关闭则其上所有 Flow 一并结束。

## 4. 载体

### 4.1 TCP 载体 = TLS 1.3 over TCP（不是裸 TCP）

- 强制 **TLS 1.3**（rustls `with_protocol_versions(&[TLS13])`，两端都是）、ALPN `nw3`、无客户端证书、0-RTT 关（服务端 `max_early_data_size=0`、`send_half_rtt_data=false`；客户端 `enable_early_data=false`）。`src/common/tls.rs: new_server_configs_with_reload_interval`、`src/vector/tls.rs: ClientTls::new/with_config`。
- 服务端证书两种模式（Portal `tls=` 参数）：`tls=1`（默认）每次启动用 rcgen 现生成自签名证书（SAN 只有 `localhost`，`src/common/tls_cert.rs: new_self_signed_cert`），重启即换指纹；`tls=2` 加载 PEM 证书链+私钥（可为 CA 签发，支持热重载）。
- 客户端验证二选一（`ClientTls::new`）：
  - **系统 CA + 主机名验证**：`rustls-native-certs` 加载系统根，SNI = 配置的 `sni` 或 endpoint host（IP host 时 SNI 是 IP 字面量形式的 ServerName）。
  - **证书 pin**：`pin=` 64 位小写 hex = 叶子证书 DER 的 SHA-256。自定义 verifier（`PinnedCertificateVerification`）只比对指纹 + 校验 TLS 握手签名，**不查 CA 链、主机名、有效期**。自签名模式下这是唯一可行方式，指纹需经可信渠道比对（`nowhere fingerprint` 命令就是干这个的，它甚至在 `net=udp` 时也走 TCP/TLS 去取证书）。
- ⚠️ 对用户节点的推论：若新加坡 Portal 是默认 `tls=1` 自签名，Concord outbound **必须支持 pin**（或等价的"信任该自签名证书"字段），且 Anywhere 节点配置里应已有指纹信息可迁移。**未验证**：用户节点的证书模式与 Anywhere 侧字段（任务未提供）。
- Morph 与 TLS 的关系：Morph 在 TLS **之下**（先掩码再进 TCP socket），TLS 握手本身也被掩码（Core 模式下握手记录全掩码，§5.3）。所以抓包看到的不是标准 TLS ClientHello。

### 4.2 QUIC/UDP 载体

- 库：**quinn 0.11**（`quinn = 0.11.12`，features `runtime-tokio, rustls-ring, bloom, log`）+ `quinn-proto 0.11.19`；TLS 仍是 rustls（ring 后端），与 TCP 载体共用同一套 `ClientTls` 配置（`quic_client_config()` 把同一 `rustls::ClientConfig` 转成 `QuicClientConfig`），证书验证/pin/SNI 逻辑完全一致。
- Stream 用法：客户端双向流承载 Flow 建立 + TCP 载荷 / UDP 控制；DATAGRAM 承载 UDP body（§3.4）。单向流禁用。
- Morph 在 QUIC 之下、UDP socket 层：上游实现为自定义 `quinn::AsyncUdpSocket` 包装（`src/transport/morph/udp.rs: MorphUdpSocket`），逐数据报（含 GSO 分段逐段）加 Nonce 前缀+掩码，MTU 上限与 endpoint 最大 UDP 载荷各减 12 字节（`morph_endpoint_config`、`configure_morph_mtu`，MTU discovery 上限 1452-12）。
- Portal 侧 Morph UDP 入口在解掩码后、进 quinn 前过滤 QUIC 版本：长头且版本不在 quinn 默认支持列表（含 version 0）的数据报静默丢弃，不回 Version Negotiation（`supported_quic_packet`）；短头直接放行。此过滤只在 Morph 开时存在，原生 QUIC 保持标准行为。

## 5. Morph 混淆层

定位：**共享密钥的线缆图像掩码**，不是加密层——机密性/完整性由 TLS/QUIC 提供，Morph 只让抓包者看不出这是 TLS/QUIC（以及看不出记录/包头结构）。掩码是流密码 XOR，无 AEAD、无完整性（改密文字节只会让 TLS/QUIC 解密失败）。`src/transport/morph.rs` 及子模块 `cipher.rs / policy.rs / prelude.rs / tcp.rs / udp.rs / udp_socket.rs`。

### 5.1 密钥派生

`MorphKeys::derive`（注意与 Auth 的派生形状略有不同：这里 root 的 HMAC key 是标签原文、未先哈希）：

```text
morph_root = HMAC-SHA256(key="nowhere/nw3/morph", msg=SharedKey_ascii)
每把子钥 = HMAC-SHA256(key=morph_root, msg=info || 0x01)   // 32 字节
info ∈ { "tcp c2s", "tcp s2c", "udp c2s", "udp s2c", "tcp prelude auth", "tcp prelude mask" }
```

方向以**传输客户端**为准：Vector/Egress 发送用 c2s、接收用 s2c；Portal 相反。Egress 即使被 Portal 反向开 Flow，方向钥匙仍按它作为客户端的角色（`docs/egress.md` Morph 节）。

### 5.2 TCP Prelude（64 字节）与 fade 策略

客户端每条 Morph TCP 连接先发 `Prelude(64) || Nonce(12)`，然后才是掩码后的 TLS 流（`src/transport/morph/tcp.rs: MorphTcpStream::connect/connect_with_bootstrap`）。Nonce 是 12 字节 CSPRNG 原样明文发送。

Prelude 本身是**带认证的引导块**（`src/transport/morph/prelude.rs: MorphKeys::encode_prelude/decode_prelude`、`ClientPrelude::allocate`）：

1. 先按 prelude policy 生成 64 字节随机"底图"（见下）。
2. 客户端实例持有一个随机 **Identity（u64）** 和单调递增 **Counter**（从 1 起，上限 `2^48-1`），每条连接分配一个 Counter。Identity 在实例首次使用时随机生成、只存内存；上游 Vector/Egress 一个实例内所有 Morph TCP 连接共用同一序列（`ClientTls` 持 `Arc<ClientPrelude>`）。
3. 编码：前 32 字节底图原样保留；后 32 字节的**最高位**原样保留，低 7 位被替换为 28 字节载荷的比特流（32×7=224=28×8）：
   ```text
   auth_input(62) = Nonce(12) || Prelude[0..32] || 高位打包(4) || Identity BE64 || Counter 低 6 字节 BE
   tag     = HMAC-SHA256(tcp_prelude_auth_key, auth_input)[0..14]
   mask    = HMAC-SHA256(tcp_prelude_mask_key, auth_input[0..48])
   payload(28) = (Identity(8) || Counter(6) || tag(14)) XOR mask[0..28]
   Prelude[32..64] 每字节 = 原最高位 || payload 的下 7 bit
   ```
4. Portal 解码验 tag（常量时间比较）、查 Counter 防重放：每 Identity 一个 1024-bit 滑动窗口，注册表 16384 条 FIFO 淘汰（`src/portal/replay.rs: ReplayProtection::precheck/commit`）。顺序很讲究：先 precheck → 读并语法校验 ClientHello（rustls Acceptor，不回 alert）→ commit Counter → 才开始 TLS 响应。认证全程（Prelude+Nonce+ClientHello+TLS+AuthFrame）共用一个从 accept 起算的 deadline；失败在 ClientHello 被接受前**静默持有 socket 到 deadline 才以 RST（SO_LINGER=0）断开**，不回任何字节（`src/portal/conn.rs: tcp`、`src/portal/prehello.rs`、`docs/security.md`）。

**fade 策略**（`src/transport/morph/policy.rs: PreludePolicy::generate_with`，环境变量 `NOW_MORPH_TCP_PRELUDE` / `NOW_MORPH_UDP_PRELUDE`，默认 `fade`）：只决定底图的字节分布，让开头看起来像渐变的文本→二进制：

| Policy | TCP Prelude 64 字节底图 | UDP Prelude 12 字节 |
|---|---|---|
| `fade`（默认） | 随机 A∈[8,12]、B∈[16,32]：`[0,A)` 可打印 ASCII（0x20–0x7e 均匀），`[A,B)` 低 7 位（0x00–0x7f），`[B,64)` 全 8 位 | 2 字节可打印 + 8 字节低 7 位 + 2 字节全 8 位 |
| `full8` | 全字节 0x00–0xff 均匀 | 同左 |
| `low7` | 全字节 0x00–0x7f 均匀 | 同左 |

编码后前 32 字节与后 32 字节的最高位保持底图原样，所以 fade 的"形状"在在线上大体保留（尾部低 7 位变成近均匀的载荷比特）。**Policy 是发送端本地选择、不协商、不上线**：Portal 用同一解码器接受全部三种分布。客户端选哪种只影响外观，选错不会连不上。

⚠️ 客户端实现要点：Identity/Counter 序列的生命周期必须与"一个 outbound 实例"绑定且 Counter 永不重用——若每次连接都新随机 Identity 也能连通，但会在 Portal 注册表里刷条目（16384 FIFO，可被挤掉从而失去防重放）；若持久化 Identity 却让 Counter 回退/重用，会被防重放窗口拒绝。最稳妥是照上游：实例级随机 Identity + 原子递增 Counter，进程重启换新 Identity。

### 5.3 TCP 掩码：Grade（Core / Full）与 Cipher

Bootstrap 之后，TLS 字节流双向掩码（`MorphTcpStream` 作为 `AsyncRead/AsyncWrite` 包装在 TcpStream 与 tokio-rustls 之间）。方向钥匙 + 本连接 Nonce 初始化流密码（`src/transport/morph/cipher.rs: TcpCipher::new`）：

- **ChaCha20-IETF**（`cipher=chacha`）：key = 方向子钥 32 字节，nonce = 12 字节 Nonce，计数器从 0。
- **AES-128-CTR**（`cipher=aes`，默认）：⚠️ 不是直接用子钥——先 `tmp = HMAC-SHA256(key=方向子钥, msg=Nonce)`，取 `tmp[0..16]` 作 AES-128 key，CTR 初始计数器块 = 全零 16 字节，大端递增（`Ctr128BE<Aes128>`）。

**Grade 决定掩哪些字节**（`src/transport/morph/tcp.rs: RecordState::span/advance/apply`）：

- **Full**：全部字节 XOR 密钥流，偏移连续。
- **Core**（默认）：按 TLS 记录结构选择性掩码——实现是一个跨任意分片的记录解析状态机：
  - 每个 TLS 记录的 **5 字节记录头永远掩码**；
  - 记录载荷：仅当记录头是 `[23, 3, 3]`（application_data, TLS1.2 兼容版本）且载荷 ≤ 18432 字节时**不掩码**（原样透传，密钥流按绝对偏移 seek 跳过）；其余记录（ClientHello 等握手记录、CCS、alert、超大 appdata）载荷全掩码。
  - 效果：握手阶段完全看不出 TLS；稳态 appdata 只有记录头被搅乱、载荷是 TLS 本身的密文原样。密钥流偏移 = 该方向 bootstrap 之后字节流的**绝对偏移**（Prelude/Nonce 不计），跳过区不消耗"位置"对应关系——两端都按绝对偏移 seek，所以部分写/部分读必须精确记账（上游 `poll_write` 里有专门的 partial-write 回滚 seek 逻辑，这是移植时最容易出 bug 的地方）。

### 5.4 UDP 掩码：每包 Nonce 前缀的 envelope

`src/transport/morph/udp.rs: MorphUdpSocket::try_send/poll_recv`、`cipher.rs: MorphCipher::apply_datagram/mask_datagram`：

- 客户端新 socket 的第一个数据报之前，先发一个独立的 **12 字节 UDP Prelude 数据报**（按 policy 生成的纯随机，无认证编码）。它对 Portal 没有语义——Portal 收到 ≤12 字节的数据报在解掩码阶段就丢弃；Prelude 丢了也不影响后续（`docs/interoperability.md` 明确要求测这点）。WouldBlock 时重试同一份 Prelude 字节；一旦提交成功即消耗。服务端方向不发 Prelude。
- 之后**每个 QUIC 数据报**（GSO 批量时逐 segment）在线上是：
  ```text
  Nonce(12, 明文) || MaskedQUICPacket
  ```
  Nonce 由 ChaCha20 密钥流发生器逐个产出：32 字节 CSPRNG 种子、零 nonce 的 ChaCha20 流，连续切 12 字节，接近 `2^38-64` 字节时重新播种（`UdpNonceGenerator`）。不是计数器，唯一性靠密钥流不重复。
- 掩码密码（方向子钥 `udp c2s/s2c` + 该包 Nonce）：
  - **ChaCha20-IETF**：key 32 字节、nonce 12 字节，同 TCP。
  - **AES-128-CTR**：⚠️ 与 TCP 不同——key 直接取方向子钥前 16 字节，CTR 初始计数器块 = `Nonce(12) || 0x00000000`，大端递增。**TCP 与 UDP 的 AES 初始化方式不一致，移植时极易写反。**
- **Grade（Core）**：`mask_datagram` 规则：
  - Full、或包长 ≤ 41 字节、或（发送侧且）QUIC 长头包（首字节 bit7=1，如 Initial/Handshake/Retry）：**全包掩码**；
  - Core 且短头包且长度 > 41：只掩**前 25 字节 + 最后 16 字节**，中间原样，尾部按绝对偏移 seek 密钥流；
  - 接收侧先解前 25 字节、看解出的首字节是不是长头，再决定解剩余全部还是只解尾 16 字节（因为掩码后首字节不可读）。
  - 41/42 字节是分界（25+16=41），上游测试专门覆盖。

### 5.5 Morph 开/关的线上区别与协商方式

- **无协商**：开关、Grade、Cipher 全是配置项，两端必须预先一致（`parse_morph`，`docs/configuration.md` Morph settings）。线上没有任何字段声明"我开了 Morph"，Portal 按自己配置决定是否先读 Prelude/是否解掩码。
- Morph 关（`morph=0`）：TCP 上是标准 TLS（ClientHello 明文可见，Portal 走普通 TlsAcceptor、失败有正常 alert）；UDP 上是原生 QUIC（有 Version Negotiation 等标准行为）。
- Morph 开：TCP 先 76 字节 bootstrap 再掩码 TLS，认证失败静默+RST；UDP 每包多 12 字节 Nonce 前缀、版本过滤静默丢包。两端配置不一致的典型症状：连接挂到握手超时（3–30s）后被 RST/无响应，没有可读错误——排障时先对配置。
- 默认值：`morph=1, grade=core, cipher=aes`（自 3.6.0 起；`MorphGrade::DEFAULT=Core`、`MorphCipher::DEFAULT=Aes`、`parse_morph` 缺省启用）。即使 `morph=0`，grade/cipher 取值仍会被校验合法性。

## 6. 配置与分享格式

`docs/configuration.md` + `src/common/endpoint.rs: ServiceEndpoint::parse`、`src/vector/config.rs: PortalClientConfig::parse`、`src/transport/morph.rs: parse_morph`。

### 6.1 角色 URL 与 endpoint 语法

```text
portal://KEY@ENDPOINT[?out=…&tls=…&morph=…]
vector://KEY@ENDPOINT?in=[USER:PASS@]HOST:PORT[&sni=…&pin=…&morph=…]
egress://KEY@ENDPOINT[?sni=…&pin=…&morph=…]
```

- `KEY` = 32 位小写 hex Shared Key（percent-decode 一次）；不接受 password 组件与 fragment（分享链接的 `#NAME` 除外）。
- ENDPOINT：`HOST:PORT`（Portal=双载体同端口；Vector=TLS；Egress=QUIC）或路径式 `HOST/tcp:PORT`、`HOST/udp:PORT`、Portal 可 `HOST/tcp:PORT/udp:PORT` 分端口；载体名可带地址族后缀 `tcp4/tcp6/udp4/udp6`。HOST 可为域名/IPv4/`[IPv6]`，Portal 另可 `*` 通配监听。
- 查询参数重复时取第一个值（`query_first`）；未知参数在角色 URL 中被忽略（除 `in` 等特判）。

主要参数（默认值）：

| 参数 | 角色 | 取值/默认 |
|---|---|---|
| `out` | Portal | `direct`（默认）/ `egress` / `[USER:PASS@]HOST:PORT`（SOCKS5 上游） |
| `tls`,`crt`,`key` | Portal | `1` 自签名（默认）/ `2` PEM 文件（crt+key 必填） |
| `in` | Vector | 本地 SOCKS5 监听 `[USER:PASS@]HOST:PORT`，必填 |
| `sni` | Vector/Egress | ASCII 域名；空/`none`/缺省 = endpoint host |
| `pin` | Vector/Egress | 64 位小写 hex 证书 SHA-256；空/`none`/缺省 = 系统 CA 验证 |
| `morph` | 全部 | `1`（默认）/ `0` |
| `grade` | 全部 | `core`（默认）/ `full` |
| `cipher` | 全部 | `aes`（默认）/ `chacha` |
| `rate`,`etar` | 全部 | Mbps 限速，`0`=不限（默认） |
| `dial/dial4/dial6` | Portal/Egress | 出口源地址绑定，默认 `auto` |

运行时环境变量（`NOW_*`，§3.1/3.5 已提及的超时与窗口外）：`NOW_MORPH_TCP_PRELUDE`/`NOW_MORPH_UDP_PRELUDE`（fade/full8/low7）、`NOW_TRANSPORT_MEMORY_PROFILE`、`NOW_QUIC_UDP_QUEUE_BYTES` 等——这些是上游二进制的本地调参，**不是协议字段**，Concord 不需要照搬，但 prelude policy 若要给用户选项，语义应与此一致。

### 6.2 分享链接

```text
nowhere://KEY@HOST:PORT?net=tcp&morph=1&grade=core&cipher=aes#NAME
nowhere://KEY@HOST:PORT?net=udp&morph=0#NAME
```

- scheme `nowhere`，只接受 `HOST:PORT`（无载体路径），`#NAME` 显示名（percent-encode）。
- 参数：`net=tcp|udp`（默认 tcp）、`morph=0|1`（默认 1）、`grade=core|full`（默认 core）、`cipher=aes|chacha`（默认 aes）。生成的链接总是写 `net`+`morph`，Morph 开时再写 `grade`+`cipher`，关时省略后两者。输入时缺省走默认值。
- 分享链接规范里**没有 `pin`**；`sni` 仅 `fingerprint` 命令额外接受。文档明说"Client applications define their own support for additional share-link parameters"——即 Anywhere 若在链接里加了 `pin`/`sni` 等参数，属客户端私有扩展。**未验证**：Anywhere 实际生成/解析的分享链接字段集。

### 6.3 Anywhere 节点参数 → 上游字段映射

基于任务给定的用户节点参数（Anywhere 客户端，新加坡，TCP 与 QUIC/UDP 两条，端口 8848，Morph 开、mask cipher AES-128-CTR、prelude policy fade）：

| Anywhere 参数（任务描述） | 上游对应 | 值 |
|---|---|---|
| network = tcp | 分享链接 `net=tcp` / Vector endpoint `HOST/tcp:8848` | TLS 载体 |
| network = udp | `net=udp` / `HOST/udp:8848` | QUIC 载体 |
| Morph 开启 | `morph=1` | — |
| mask cipher AES-128-CTR | `cipher=aes` | §5.3/5.4 的 AES 初始化（TCP/UDP 不同！） |
| Morph prelude policy fade | 环境变量 `NOW_MORPH_TCP_PRELUDE=fade` / `NOW_MORPH_UDP_PRELUDE=fade` 的等价本地设置 | **不在分享链接里、不协商**，纯发送端外观 |
| （未提及）Grade | `grade=core`（上游默认） | ⚠️ **未验证** Anywhere 默认/用户实际值；若 Anywhere 默认不是 core，映射要改 |
| （未提及）SNI / 证书 pin | `sni=` / `pin=`（Vector 参数，非分享链接规范字段） | ⚠️ **未验证**：节点证书模式（自签名 vs CA）与 Anywhere 侧字段，整合前必须向用户确认，否则 TCP/QUIC 都会卡在证书验证 |

两条节点（tcp/udp 各一条）对应同一 Portal 的双载体监听（同端口 8848 的 TCP+UDP，或分开配置），Shared Key 相同。

## 7. 加密原语清单

上游 `Cargo.toml` 依赖中与协议/密码相关的部分（版本为分析 commit 的锁定声明）：

| 用途 | 算法 | crate | 密钥/参数长度 |
|---|---|---|---|
| 认证与派生 | HMAC-SHA256（HKDF 形状的手工链） | `hmac 0.13` + `sha2 0.11` | Shared Key 32 ASCII 字节（128 bit 熵）；子钥 32 字节；AuthFrame 截断 16 字节；Prelude tag 截断 14 字节 |
| 证书指纹 | SHA-256 | `sha2` | pin 32 字节（64 hex） |
| Morph 掩码 | ChaCha20-IETF | `chacha20 0.10` | key 32 字节，nonce 12 字节 |
| Morph 掩码 | AES-128-CTR（Ctr128BE） | `aes 0.9` + `ctr 0.10` | key 16 字节（来源见 §5.3/5.4），计数器块 16 字节 |
| 传输加密 | TLS 1.3（rustls，ring 后端）；QUIC 内置 TLS 1.3 | `rustls 0.23`（features ring,std）、`tokio-rustls 0.26`、`quinn 0.11` | 由 TLS 协商；exporter 32 字节 |
| 常量时间比较 | — | `subtle 2.6` | AuthFrame / Prelude tag |
| 随机数 | OS CSPRNG | `getrandom 0.4` | Nonce 12、Identity 8、Prelude 底图、UDP Nonce 发生器种子 32 |
| 自签名证书生成（服务端） | rcgen（ring） | `rcgen 0.14` | 客户端整合不需要 |
| 系统根证书（客户端 CA 模式） | — | `rustls-native-certs 0.8` | Android 上 Concord 如何取系统根需另行确认（未验证） |

注意：**Morph 层没有 AEAD**；NW3 应用层也没有自己的 AEAD——机密性与完整性完全由 TLS 1.3/QUIC 提供，HMAC 只做认证与派生。

## 8. 上游测试向量（可复用）

- **`src/tests/protocol/vectors.json`**：固定参考向量（文档强调"expected bytes are independent reference values"，`docs/testing.md`）。含：Shared Key `0123456789abcdef0123456789abcdef`、auth salt/root、exporter label 与示例 exporter `000102…1f`、vector/egress × tcp/quic 四组 role_key 与 AuthFrame。例如 vector+tcp：role_key `1b5bddc7…e5c95fb`，AuthFrame `1a26d8eb72ead8a223b54fd1f04f8e32`；另含 FlowStart、UDP stream_id→flow_id 映射（含边界 4294967288→1073741823）、SetupResult、RegistrationResult 编码。
- **`src/tests/transport/morph.rs: derives_fixed_hkdf_sha256_keys`**：`MorphKeys::derive(b"test portal key")` 的 tcp_c2s/tcp_s2c/udp_c2s/udp_s2c 固定值（如 tcp_c2s `f3d2fabc…11ea1014`）。
- **`src/tests/transport/morph/cipher.rs`**：`aes_matches_tcp_and_udp_vectors`——固定 key/nonce/明文下 TCP AES（含 seek 到 `2^40+19` 偏移）与 UDP AES 的期望密文，正好能验证 §5.3/5.4 两种初始化的区别；`core_datagram_masks_the_expected_ranges_at_absolute_offsets` 覆盖 Core UDP 的 1/40/41/42/139 字节与长/短头。
- **`src/tests/transport/morph/prelude.rs`**：`independent_fixed_tag_and_encoded_tail_match`——固定底图/Nonce/Identity/Counter 下 tag `abb825c613d58ecda8d6489ea975`（14 字节）与编码后尾部 32 字节 `898f9c84…4d86`；另有极值向量与逐比特变异测试。
- 其余编解码测试：`src/tests/protocol/{auth,datagram,flow,request,result,uot,reassembly}.rs`（Target 编解码、DATAGRAM 头/分片、UoT 头等），`src/tests/transport/morph/{tcp,udp,policy}.rs`（Core TCP 记录分类、部分写、UDP envelope/GSO 分段、fade 分布）。
- 建议 Concord 实现直接把 `vectors.json` + 上述 Morph 固定向量搬成单元测试（GPL-3.0 同许可证，保留出处注释即可）。

## 9. 实现工作量评估（Concord 客户端 outbound）

⚠️ 前提说明：本次未查看 Concord 的 `Cargo.toml`，其现有依赖**未验证**；以下"可复用"以"Concord 作为 Rust 内核大概率已有 tokio/rustls"为假设，动手前需核对实际版本与 feature（尤其 rustls 是否 ring 后端、是否已有 quinn）。

### 9.1 最小可用：TCP 载体 + Morph（覆盖用户 tcp 节点）

需要的模块（按上游对应物）：

1. **配置解析**：outbound 字段 server/port/key/net/morph/grade/cipher/sni/pin/prelude-policy + 分享链接 `nowhere://` 导入。纯解析，小。
2. **密钥派生**：Auth + Morph 两套 HMAC 链（§3.2/5.1）。需要 `hmac`+`sha2`（或用 ring 的 HMAC/SHA256 替代，省依赖；但要注意 ring API 形状）。小，拿 §8 向量验。
3. **Morph TCP 包装流**：`AsyncRead/AsyncWrite` 包装 TcpStream——bootstrap 发送、prelude 编码（含实例级 Identity/Counter 状态）、Core 记录状态机 / Full 直通、AES/ChaCha 密钥流与绝对偏移记账、partial write 回滚。**这是 TCP 阶段最难、最易错的模块**（上游 `transport/morph/{tcp,cipher,prelude,policy}.rs` 合计约 700 行量级，含大量边界处理）。需要 `aes`+`ctr`+`chacha20`（或 ring 无 ChaCha20 流密码/AES-CTR 的现成组合，大概率要引入 RustCrypto 三件套）。
4. **TLS 客户端**：tokio-rustls 之上强制 TLS1.3+ALPN `nw3`、pin verifier、SNI、exporter 导出。Concord 若已有 TLS outbound 基础设施，需确认能否拿到 exporter 与自定义 verifier——这是与现有抽象层摩擦最可能发生的地方。中等。
5. **Flow 建立**：AuthFrame+FlowStart+Target 编码、等 READY（缓冲早期载荷）、SetupResult 错误映射到 Concord 的拨号错误。中小。
6. **TCP 转发**：READY 后裸流双向拷贝 + 半关闭 + 30s 尾等。复用 Concord 现有 relay 即可，但注意每 Flow 一条 TLS 连接、无连接池复用，握手开销（含 Morph 静默失败的长超时）要体现在拨号超时策略里。
7. **UDP over TCP（UoT）**：2 字节长度前缀 + 地址 body，与 Concord 的 UDP outbound 接口对接（多目标、回包带源地址）。中小；注意域名目标要原样编码进 body、不要本地解析。

### 9.2 第二阶段：QUIC 载体（覆盖用户 udp 节点）

明显更重，增量模块：

8. **Morph UDP socket**：实现 quinn `AsyncUdpSocket` 包装——逐包/逐 GSO segment 加 Nonce 前缀与掩码、GRO 接收拆分、Prelude 首包、MTU/载荷上限调整。GSO/GRO 的 segment 记账是坑（上游 `udp.rs` 的 `poll_recv` 有大量防御性长度处理）。需要 quinn（若 Concord 已有 QUIC outbound 如 Hysteria2/TUIC，多半已有 quinn，但版本与 socket 抽象是否允许自定义 `AsyncUdpSocket` 需确认）。
9. **QUIC 连接管理**：连接复用与重连、auth-on-stream-0 状态机（首 Flow 流水线 vs auth-only）、并发流额度、方向违规处理、Flow ID 耗尽 drain、keepalive/idle 参数。连接是 outbound 实例级共享状态，与 Concord 的 per-flow 拨号模型需要一层适配（上游 `PortalClient.quic: Mutex<Option<…>>` 可参考）。
10. **UDP DATAGRAM 路由**：flow_id 派生、route 注册/READY 激活、CLOSE 与控制流生命周期联动、分片发送与重组（64 槽/10s/预算）、队列背压丢弃。中等偏大。

### 9.3 依赖增量小结

- 大概率已有（待核对）：`tokio`、`rustls`、`tokio-rustls`、`bytes`、（QUIC 阶段）`quinn`。
- 大概率新增：`hmac`、`sha2`（或 ring 等价物）、`aes`、`ctr`、`chacha20`、`subtle`（可手写常量时间比较省掉）、`getrandom`（或用现有 rand 体系的 CSPRNG）。
- 不需要：`rcgen`（服务端证书）、`rustls-native-certs`（除非 CA 验证模式要在 Android 上取系统根，届时另议）、telemetry/SOCKS 入口等上游应用层部分。

### 9.4 最大难点（排序）

1. **Morph Core TCP 的记录状态机 + 部分 I/O 偏移记账**：掩码区间依赖 TLS 记录边界，读写分片任意、写可能部分成功，密钥流 seek 必须与对端绝对偏移严格一致，一处错位整条连接报废且无错误信息（对端静默）。上游实现可移植（同 GPL-3.0），但要适配 Concord 的流抽象与取消语义。
2. **QUIC 阶段的 Morph socket + 连接共享状态机**（若做 udp 节点）：GSO/GRO、auth-on-stream-0、DATAGRAM 路由/重组/背压，是一整套子系统而非一个编解码器。
3. **与 Concord 现有 outbound 抽象的摩擦点**：exporter 导出、pin verifier、READY 前禁止发载荷、每 Flow 新 TLS 连接、UDP 多目标带域名 body——单看都不难，但都可能要求改接口。
4. **配置面未知项**：用户节点证书模式/pin、Anywhere 的 grade 默认值、分享链接私有参数——不确认就可能"协议全对但连不上"，且 Morph 失败模式是静默超时，排障成本高。

### 9.5 未验证清单（动手前补）

- [ ] v3.6.1 → v3.6.2 线协议 diff（用户服务端版本）。
- [ ] 用户 Portal 证书模式（自签名 pin / CA）、Anywhere 节点里的 sni/pin/grade 实际值与分享链接字段。
- [ ] Concord 现有依赖与版本（tokio/rustls/quinn/aes/chacha20 等）、outbound 接口形状（UDP 接口、early data、半关闭语义）。
- [ ] 独立规范仓库 `Nowhere-Protocol/PROTOCOL.md` 与本仓库实现是否有出入（本笔记以实现为准；互操作以服务端实际行为为准）。
