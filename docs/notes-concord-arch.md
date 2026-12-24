# Concord 新增 Nowhere outbound 接入点笔记

> **历史快照（2026-12-21，整合实施前）**：本文是动手前的只读
> 接入点分析，路径相对当时的 `concord/` 副本，部分结论（接入点
> 数量、模板选择、未验证项）已被实际实现与后续审计取代。当前
> 状态以仓库根目录的 README.md 与 REPORT.md 为准；本文只保留作
> 设计过程记录，不要按本文的「未验证/推荐」表述理解现状。

只读分析，未运行/构建/测试任何仓库代码。路径除注明外均相对 `concord/`。
已读 `AGENTS.md`、`.agents/{project,commands,rules,architecture}.md` 并深入代码。
Nowhere 的线协议细节不在本次任务材料内，涉及处按「若为 QUIC 系 / 若为自有 UDP+TCP 系」分支标注，未验证。

## 0. 结论先行

- 新增协议 = 在 `concord-config` 加配置类型与解析 + 在 `concord-proxy` 加一个协议模块 + `concord-common` 加一个 `OutboundKind` 变体。不需要新 crate，不需要改 engine/group/tunnel/api/proto。
- 推荐登记为 **T1** 类型（`T1_PROXY_TYPES`），先例是同样非 mihomo 的 `naive`（sing-box 协议，T1，`docs/compatibility.md` 有专节 "Outbounds mihomo Does Not Have"）。T0 是 mihomo 核心集，Nowhere 不属于。
- 模板：连接/会话模型抄 **Hysteria2**（共享 QUIC 会话、UDP datagram、dialer-proxy 载体、barred 处理最完整）；模块体量与结构抄 **TUIC**（319 行 mod.rs，更易读）；若 Nowhere 是自有加密的 TCP+UDP 双传输，TCP 侧抄 **Trojan**（`Link` + 懒头 + `dgram::StreamSession`），UDP 侧抄 Shadowsocks 的 `UdpRelay` 或 TUIC 的 datagram relay。
- 最大难点不在注册表（全是机械 match 臂），而在：① 会话复用与 `DialCx::barred`/`dialer-proxy` 载体的正确性（预热会话不能被 barred 的流复用）；② UDP `PacketSession` 的 poll 语义与批量/headroom 性能契约；③ xtask 源代码检查（stream_policy、tunables、ratchets、task_owner）对新代码的隐形约束；④ 若需新加密原语，依赖引入要过 `cargo deny` 与分层检查。

## 1. Crate 分层

`xtask/src/layers.rs` 的 `LAYERS` 常量是唯一事实源：每 crate 的 workspace 依赖边**精确**列举，多一条、少用一条都 fail；同时持有 release `opt-level`（`Speed`=3 / `Size`=s / `Inherit`=z）。

与 outbound 相关（自下而上）：

| crate | 职责 | workspace 依赖（精确） |
|---|---|---|
| `concord-common` | `Outbound`/`PacketSession`/`Stream` trait、`Address`、`DialCx/DialEnv`、注入 trait（`SocketFactory`/`HostResolver`/`NodeDialer`/`EventSink`）、`CoreError` | 无 |
| `concord-config` | YAML → 类型化定义（`ProxyDef`/`ProxyKind`），无 socket、无 tokio、无运行时对象 | common |
| `concord-platform` | `protect`、sockopt、平台 cfg | common |
| `concord-net` | `Sockets`（唯一出站 socket 入口）、dial（多地址竞速）、relay | common, platform |
| `concord-tls` | rustls(aws-lc-rs) + BoringSSL 双后端、指纹、REALITY、ECH、JLS、证书策略 | common, platform |
| `concord-transport` | ws/grpc/h2/xhttp/obfs/ShadowTLS/sing-mux 等承载层 `TransportStack`/`Layer` | common, tls |
| `concord-quic` | 与节点无关的 QUIC 件：socket obfs、端口跳跃、拥塞控制、共享连接、datagram hub、`SessionSocket`、任务跟踪 runtime | **仅 common** |
| `concord-proxy` | **outbound 协议实现所在地**：每协议一模块，`build.rs` 按 `ProxyKind` 分发；`node.rs` 的 `Egress`/`Link`、`quic.rs` 的 `QuicLink` 组合 dial+TLS+transport；`server` feature 下是协议服务端 | common, config, net, tls, transport, quic, platform, netstack |
| `concord-group` | 组、provider、健康检查；把 `ProxyDef` 建成 outbound 表，实现 `NodeDialer` | common, config, download, platform, **proxy**, tls |
| `concord-tunnel` | 路由、dial、UDP NAT、连接表 | common, rules, dns, group, net, platform |
| `concord-engine` | 组合根：apply、生命周期 | 几乎全部 |

对新增协议的影响：

- 只要实现落在 `crates/proxy/src/nowhere/` + 配置落在 `crates/config`，**不新增 workspace 依赖边，`check-layers` 无需改动**。proxy 已能到达 net/tls/transport/quic/netstack，足够。
- 新增第三方 crate：加到根 `Cargo.toml` 的 `[workspace.dependencies]` + `crates/proxy/Cargo.toml` 引用；跑 `cargo xtask check-layers` 与 `cargo deny check`（commands.md 要求 Cargo.toml 变更必跑这两项）。check-layers 只管 workspace 边与 opt-level，不管第三方，但 deny 管许可证/漏洞。
- 若想新开 crate（如 `concord-nowhere`）：必须在 `LAYERS` 加条目、根 `Cargo.toml` members + workspace.dependencies、release profile opt-level（数据路径须 `Speed`），且每条边都要真实使用。无必要，不推荐。
- `concord-config`/`concord-rules` 禁止到达 tokio（layers.rs `FORBIDDEN`，单独解析依赖图检查）：配置解析保持同步纯函数，密钥派生若放 config 只能用同步纯计算；重活放 proxy 的 `build()`。
- 循环依赖靠 common 里的 trait 打破：proxy 经 `DialEnv` 拿到 `SocketFactory`/`HostResolver`/`NodeDialer`，不要试图从 proxy 依赖 group/tunnel/engine。

## 2. 模板深挖：Hysteria2（主）/ TUIC / Trojan（对照）

### 2.1 Hysteria2 完整链路

```
YAML proxies: [{name, type: hysteria2, server, port, password, sni, obfs, up, down, ...}]
→ crates/config/src/proxy/parse.rs::parse_proxy(map, caps)
    Fields::tracked(map, replace_underscore=true)   # 字段读取追踪，未读字段→unknown_key
    parse_typed(): T2? / 不在 T0∪T1 → quarantine("'type': unknown proxy type")
                   不在 caps.proxy_types → quarantine("not implemented yet")
                   common_opts() + smux_opts() 先读公共字段
                   match type_name { "hysteria2" => ProxyKind::Hysteria2(Box::new(parse_hysteria2(f, caps)?)) }
    parse_hysteria2(): req_string("server")、u16("port")+port_or_ports()、tls_without_reality(f,"sni",caps)
                       且 tls.enabled=true、realm-opts 子表、其余字段逐个 f.string/f.loose/f.u64
→ crates/config/src/proxy/types.rs::Hysteria2Opts（纯数据，Clone+Debug+PartialEq+Eq）
  ProxyDef { name, common: CommonOpts, kind: ProxyKind, smux: Option<SmuxOpts>, ignored: Vec<Ignored> }
→ engine: crates/engine/src/apply.rs::capabilities() = Capabilities::full()（T0∪T1 全开）
→ group: crates/group/src/outbounds/build.rs 逐 def 调 factory.build_def()
         BuildError → 不中断 apply，节点隔离（quarantined_node 警告 + Ghost 占位）
→ crates/proxy/src/build.rs::build_outbound() → build_kind() match ProxyKind::Hysteria2(opts)
    → crates/proxy/src/hysteria2/mod.rs::build() → build_hy2()
        校验（ports 解析、realm 与 dialer-proxy/hop 互斥 → BuildError::invalid/unsupported）
        node_crypto(&opts.tls, server, "h3", ctx) → (server_name, Crypto)   # proxy/src/quic.rs
        组装 QuicLink { egress: Egress::new(name, &def.common), server: Address, server_name,
                        crypto, transport: LinkTransport::Switchable{...}, obfs, hop, tasks: ctx.tasks }
        info = egress.info(OutboundKind::Hysteria2, server, port, udp=true)  # 硬编码 true，不看 common.udp
        Arc::new_cyclic(|me| Hysteria2 { me, info, link, password, current: SessionSlot::default(), ... })
    外层 build_outbound 再按 def.smux 决定是否 smux::wrap()（对所有协议统一，Nowhere 自动获得）
→ TCP: Outbound::connect(cx, dst)
    open_stream(): crate::quic::open_bi(&current, cx, offer, quic)  # 缓存会话 open_bi 失败→忘掉并在 deadline 内重试一次
    offer(): cx.barred() 时不走共享槽、直连新建；否则 SessionSlot::offer() 复用/合并并发建连
    establish(): link.connect_any(cx)（多地址竞速）→ authenticate()（h3 POST https://hysteria/auth）
    流 = Kick::new(hy2_stream(HeadFirst::new(QuicStream::new(send, recv, Box::new(conn)), tcp_request(dst))))
         # HeadFirst 懒写协议头，Kick 处理零长写触发；conn 作为 hold 票据随流存活
→ UDP: Outbound::associate(cx, hint)
    conn = offer(cx); 服务端未开 UDP → io::Error::other("UDP disabled by server")
    Hy2Packets::new(quic_conn, &hub, udp_mtu, conn)  # crates/proxy/src/hysteria2/udp.rs，QUIC datagram + session id 分片
→ reset_sessions(): current.reset() 后 close（网络变化/内存压力时 engine 调用）
```

TUIC（`crates/proxy/src/tuic/mod.rs`，结构更小）：`parse_tuic` 校验 token 或 uuid+password（缺失→quarantine 而非硬错）；`build()` 里 `node_crypto(..., "h3", ctx)`、`QuicLink{transport: LinkTransport::Fixed(...), obfs: None, hop: None}`；TCP/UDP 各一个 `conn::Pool`；UDP 有 datagram / uni-stream 两种 `UdpMode`，或走 `uot`（UDP-over-TCP）；`info.udp=true` 硬编码。

Trojan（TCP 系对照，`crates/proxy/src/trojan.rs` 单文件 381 行）：

- `parse_trojan`：`req_string(password)`、`tls_opts(f, "sni", caps)` 后 `tls.enabled=true`、`network` 字段经 `transport()` 解析（ws/grpc 有效，h2/http 降为 Tcp）、`ss-opts` 子表。
- `build()`：`crate::link::build_link(LinkSpec{def, server, port, tls, transport, flavor: Flavor::Trojan}, ctx)` 得到 `node::Link`（egress+TLS connector+TransportStack）；`info.udp = def.common.udp`（**看用户 `udp:` 开关**，与 hy2/tuic 不同）。
- `connect`：`link.open(cx)`（egress.dial → TLS → transport layers）后 `Kick(HeadFirst(stream, header(CMD_TCP, dst)))`，头含 sha224(password) hex + SOCKS 地址编码（`concord_common::addr_codec::SOCKS`）。
- `associate`：同一条流上 CMD_UDP 头 + `dgram::StreamSession::new(stream, TrojanFrames, TrojanFrames, hint, tasks)`，`TrojanFrames` 实现 `dgram::Encoder/Decoder`（地址+长度+CRLF 分帧，8192 切片）。

### 2.2 新增 Nowhere 需要改动/新增的每一个位置

必改（机械项）：

| # | 文件 | 改动 |
|---|---|---|
| 1 | `crates/config/src/proxy/types.rs` | 新增 `NowhereOpts` 结构体（`Clone, Debug, Default, PartialEq, Eq`，字段全 pub、字符串用 `String`、0/空表示未设）；`ProxyKind::Nowhere(Box<NowhereOpts>)` 变体；`ProxyKind::type_name()` 加 `"nowhere"` 臂；`ProxyKind::server()` 加 `Some((&o.server, o.port))` 臂（穷举 match，漏了编译不过） |
| 2 | `crates/config/src/proxy/parse.rs` | `"nowhere"` 加入 `T1_PROXY_TYPES`；`parse_typed` match 加臂；写 `parse_nowhere(f, caps)`（字段多时拆 `parse/nowhere.rs` 子模块，先例 `parse/naive.rs`、`parse/masque.rs`、`parse/wireguard.rs`） |
| 3 | `crates/common/src/outbound.rs` | `OutboundKind::Nowhere` 变体；`wire_name()` 加 `"Nowhere"`（Dart 侧字面比较，见该函数注释）；`is_l3()` 加臂（Nowhere 是代理协议 → `false` 组） |
| 4 | `crates/proxy/src/lib.rs` | `mod nowhere;` |
| 5 | `crates/proxy/src/build.rs` | `build_kind` match 加 `ProxyKind::Nowhere(opts) => crate::nowhere::build(def, opts, ctx)`（文件头注释明说 "a new protocol adds a module and a line here"） |
| 6 | `crates/proxy/src/nowhere/`（新） | `mod.rs`（`build()` + `impl Outbound`）、`wire.rs`（编解码）、`udp.rs`（`PacketSession` 实现）、`tests.rs` 或内联 `#[cfg(test)] mod tests`。单文件 ≤800 行、单函数 ≤120 行（xtask ratchets，新文件不进豁免表） |
| 7 | `schema/config-schema.json` | **不要手改**：`crates/config/src/schema.rs::config_schema()` 从 `T0/T1/T2_PROXY_TYPES` 生成 `proxy-types`，跑 `cargo xtask schema` 重新生成并同 commit 提交 |
| 8 | `docs/compatibility.md` | 在 "Outbounds mihomo Does Not Have" 下加 `### Nowhere (type: nowhere)` 一节（naive 先例：列全部选项键、与上游的差异表、UDP 前提）；scope 变化必须同步此文件（AGENTS.md 要求） |

条件改（按设计取舍）：

| # | 文件 | 条件 |
|---|---|---|
| 9 | `crates/config/src/proxy/warn.rs::tls_of()` | Nowhere 带 `TlsOpts` 时加臂，否则 `client-fingerprint` 弃用名警告覆盖不到它 |
| 10 | `crates/proxy/src/capabilities.rs::minimal()` | 测试 `every_advertised_type_gets_past_unsupported` 遍历 `Capabilities::full().proxy_types`，用 `{name,type,server,port}`+该臂补充字段构造最小节点，要求能 parse 且 build 不返回 `unsupported`。Nowhere 若有必填字段（如 password），必须在此加臂补齐 |
| 11 | `crates/config/tests/golden/proxies_t1.yaml` + `.json` | 建议加一行 nowhere 样例节点；改后 `CONCORD_BLESS=1 cargo test -p concord-config --test golden` 重写 json 并人工审 diff |
| 12 | `crates/config/src/share_link/{decode,encode}.rs` | 仅当要支持 `nowhere://` 分享链接时（decode 的 scheme match、encode 的 type match 各加臂 + tests.rs 用例） |
| 13 | `crates/proxy/Cargo.toml`（+根 `Cargo.toml`） | 仅当需要 proxy 尚未依赖的加密 crate 时（见 §5 已有清单）；新第三方 crate 还要进根 workspace.dependencies |
| 14 | `.agents/reference-choices.md` | 新增任何数值/`Duration` const（超时、窗口、队列、重试）必须在此登记 basis（A 规范/B 参考实现 file:line/C 机制推导/O 需求），否则 xtask `tunables` 测试 fail；线格式常数登记到 "Wire And Format Constants" |
| 15 | `crates/proxy/src/server/` + `crates/config/src/listener/` | 仅当还要做 Nowhere 服务端 listener 时——outbound-only 不需要（hy2/tuic 的 server 是独立工作量） |
| 16 | `fuzz/` | 仅当新增了网络面解析器且要 fuzz target 时（server head 类）；outbound 客户端解析服务端响应理论上也该有，但现有协议多只 fuzz 服务端 head，未验证 Nowhere 是否需要 |

明确不需要改：engine（capabilities 自动包含 T1）、group（`exclude-type`/filter 按 `type_name()` 字符串工作，provider override 是通用 map 合并）、tunnel、api/proto（节点类型以 `wire_name()` 字符串透传，`crates/group/src/views.rs`）、`crates/config/src/keys.rs` 与 `crates/config/tests/tiers.rs`（只管顶层/dns/tun 等 section 的键，**不管 proxy 字段**；proxy 字段是否生效由 parse 时的字段追踪保证，见 §4/§6）。

## 3. Outbound trait 接口

定义在 `crates/common/src/outbound.rs`：

```rust
#[async_trait]
pub trait Outbound: Send + Sync + 'static {
    fn info(&self) -> &OutboundInfo;
    fn rematch(&self) -> Option<&Rematch> { None }
    async fn connect(&self, cx: &DialCx<'_>, dst: &Address) -> io::Result<BoxStream>;
    async fn associate(&self, cx: &DialCx<'_>, hint: &Address) -> io::Result<Arc<dyn PacketSession>>;
    async fn associate_target<'a>(&self, cx: &DialCx<'_>, target: UdpTarget<&'a Address>)
        -> io::Result<(Arc<dyn PacketSession>, UdpTarget<&'a Address>)> { /* 默认转 associate */ }
    fn multi_destination_udp(&self) -> bool { true }   // false→tunnel 按目标拆会话（plain vmess 先例）
    fn dials_here(&self, network: Network) -> bool { false }  // 本机 socket 直拨才 true（DIRECT/WG 类）
    fn reset_sessions(&self) {}
    fn link_changed(&self) {}
    async fn resolve_udp(&self, cx: &DialCx<'_>, host: &str) -> Option<io::Result<UdpIp>> { None }
}
```

- `OutboundInfo { name: Arc<str>, kind: OutboundKind, addr: Arc<str>, udp: bool, provider, ip_version }`，用 `Egress::info(kind, server, port, udp)` 构造（带节点的 ip-version）。`udp` 决定组/拨号层是否放行 UDP（`crates/group/src/outbounds.rs::udp_of`、associate_via 时 false 直接 `CoreError::UdpUnsupported`）。**决策点**：hy2/tuic 硬编码 `true`（协议原生 UDP，服务端不开则 associate 时报错）；trojan/anytls 用 `def.common.udp`（用户 `udp: true` 才宣称）。Nowhere 若原生支持 UDP，建议学 hy2 硬编码 true；若 UDP 是可选传输模式，按模式决定。
- TCP 流类型 `BoxStream = Box<dyn Stream>`（`crates/common/src/stream.rs`）。`Stream: AsyncRead + AsyncWrite + Send + Unpin + 'static`，另有能力方法 `tcp()/into_tcp()/peer_addr()/needs_handshake()/direct()/into_split()` 与 buffer 需求/owned-buffer poll。**包装另一条流的 `Stream` 实现必须用 `concord_common::stream_policy!` 宏逐项声明 forward/own/default**，xtask `stream_policy` 测试强制；分帧/计量层禁止 forward `tcp`/`direct`（会让 relay 绕过它）。现成件：`proxy/src/lazy.rs` 的 `HeadFirst`（懒写协议头）+ `Kick`（零长写触发握手），hy2/tuic/trojan/vless 都用这对组合，Nowhere 的 TCP 头大概率也能套。
- UDP 接口 `PacketSession`（`crates/common/src/packet.rs`），全同步 poll、无 per-packet future/分配：
  ```rust
  pub trait PacketSession: Send + Sync {
      fn poll_send(&self, cx: &mut Context<'_>, pkt: &mut PacketBuf, dst: &Address) -> Poll<io::Result<()>>;
      fn poll_recv(&self, cx: &mut Context<'_>, buf: &mut PacketBuf) -> Poll<io::Result<Address>>;
      fn headroom(&self) -> usize { 0 }        // 协议头预留，PacketBuf::prepend 原地写头
      fn close(&self) {}
      fn batches(&self) -> bool { false }      // + poll_send_batch / poll_recv_batch / next_recv_len（可选批量路径）
      fn admit_udp(&self, target: UdpTarget) -> io::Result<UdpTarget> { Ok(target) }
      fn poll_target(...) // 默认转 poll_send(Address::Socket)
      fn watch(&self, watcher: &dyn SocketWatcher) {}  // 有自有 socket 时交给 TUN driver 轮询
  }
  ```
  语义：`poll_send` 返回 Ready 才可原地改写并消费 `pkt`，Pending 时 `pkt` 必须原样；`poll_recv` 把 payload 写进 `buf` 并返回来源 `Address`（可为 Domain）。会话模型：tunnel 按 (source, outbound) 共享一个 session、多目标复用（`multi_destination_udp()=true` 时），`associate` 的 `hint` 只是首个目标提示。错误 `BrokenPipe`/`NotConnected` 表示会话已死、tunnel 会退役它（`packet::is_gone`）。批量路径是性能项，第一版可只实现 poll_send/poll_recv，`batches()` 保持 false。
- dialer 集成：节点到自己服务器的路一律走 `crates/proxy/src/node.rs::Egress`（由 `def.name + def.common` 构造，内含 dialer-proxy 名、ip-version、interface、routing-mark、tfo/mptcp）：
  - TCP：`egress.dial(cx, &server_addr)`——有 dialer-proxy 时经 `cx.enter(name)` 做环检测后 `cx.env.nodes.dial_via(via, inner, server)`；否则 `concord_net::dial_stream` 直拨（多地址、tcp-concurrent、双栈竞速都在 net 层）。`Link::open()` 在此之上叠 TLS 与 transport。
  - UDP 载体：`egress.carrier(cx, peer_socket_addr) -> Option<Arc<dyn PacketSession>>`——有 dialer-proxy（或 mesh 认领）时返回上游节点的 UDP 会话，协议把自己的 datagram 塞进去；返回 None 才自己 bind。QUIC 系由 `QuicLink::open_socket` 统一处理（carrier → `concord_quic::SessionSocket` 伪装成 `AsyncUdpSocket`）。**自有 UDP 协议必须自己接这一步**，否则 `dialer-proxy` 对 Nowhere 的 UDP 传输静默失效——这是 mieru UDP 的已知限制（compatibility.md 明说 mieru UDP+dialer-proxy 构建时拒绝），要么接 carrier，要么学 mieru 在 build 时明确拒绝，不许静默直连。
  - `cx.barred()` 非空表示本次 dial 被禁止经过某节点（mesh/Tailscale 场景）：共享会话池必须绕开、直连新建（hy2 `offer()`、tuic `open_stream/associate` 先例），否则预热会话会把 barred 流带进被禁路径。
- socket 创建：只能经 `DialEnv.sockets: Arc<dyn SocketFactory>`（`crates/common/src/outbound.rs`）：`connect_tcp/connect_stream(target, &SockOpts)`、`bind_udp(peer_ip, &SockOpts)`、`prepare_foreign(raw, ipv6, dest, opts)`（给第三方库开的 socket 补 protect/接口/mark）。`clippy.toml` 禁 `TcpStream::connect`/`UdpSocket::bind`/`lookup_host`/`to_socket_addrs`（Android protect 与 DNS 回环问题）。SockOpts 从 `egress.sock_opts(cx.env)` 取；整隧道 UDP socket 设 `tunnel_udp_buffers: true`（QuicLink 先例）。
- DNS 谁做：
  - 节点服务器名：协议自己解析，但必须用 `cx.env.resolver.lookup(host, version, Initiator::Proxy)`（走 proxy-server-nameserver），现成件 `node::resolve_server(cx, &Address, version)`；QUIC 系 `QuicLink::connect_any` 用 `concord_net::dial_each` 对全部地址竞速。禁止系统解析。
  - TCP 目标 `dst`：可能是 `Address::Domain`——能把域名发给服务端就发域名（trojan/hy2 都发名字）；必须本地解析时用 `concord_common::candidates(cx, dst, version)`（会用 tunnel 预解析的 `Found`、打 DNS 计时点、处理 ip-version/ipv6 开关）。
  - UDP 目标：tunnel 已预解析为 `SocketAddr`（`crates/tunnel/src/target.rs::datagram_target`，除非协议覆写 `resolve_udp`），`poll_send` 的 `dst` 实际是 `Address::Socket`；`poll_recv` 返回的来源地址要如实填，tunnel 靠它做 NAT 回程匹配。
- 错误约定：运行时一律 `io::Result`；需要调用方分支的语义用 `concord_common::CoreError` 装进 io::Error（`TargetRefused` 服务端拒绝目标、`UdpUnsupported`、`DialerLoop`、`BarredNode`、`IpNotFound` 等，`no_retry()` 决定组是否重试）。构建期用 `crate::ctx::BuildError::{Invalid, Unsupported, Tls}`——两者都会让节点被隔离而非整配置失败，区别只在 capabilities 测试断言。错误文本**不许引用配置值**（可能是误填的密码，compatibility.md 明文），只报字段名与原因。
- 超时：tunnel 给每次 dial 5s 总 deadline（`crates/tunnel/src/tcp.rs::DIAL_TIMEOUT`，UDP 同），经 `DialCx.deadline` 传入，`cx.remaining()` 取剩余。协议自己的握手超时要与 remaining 取 min；无 deadline 时 QUIC 握手默认 5s（`proxy/src/quic.rs::HANDSHAKE_IDLE`）。超时错误用 `io::ErrorKind::TimedOut`。注意 hy2 的 `handshake-timeout` 语义是「握手在独立任务里跑、调用方放弃不取消建连」（`offer_detached`），抄之前先想清要不要这个语义。
- 任务：禁止 `tokio::spawn`（xtask `task_owner` 覆盖 proxy/quic/transport 等 crate），后台任务一律 `ctx.tasks.spawn(...)`（`concord_common::Tasks`，engine 停机时统一收尾）；QUIC 连接用 `concord_quic::close_on_stop(&tasks, conn)`。锁用 `concord_common::sync::lock` 而非 `Mutex::lock`（clippy 禁，poison 恢复）。

## 4. 配置解析细节

解析器是 `crates/config/src/lenient.rs::Fields`，刻意宽容、模拟 mihomo 的 Go 解码：

- 字段命名 kebab-case（`skip-cert-verify`、`obfs-password`、`hop-interval`）；proxy 节点解析时 `replace_underscore=true` 且大小写折叠，所以 `skip_cert_verify`、`Skip-Cert-Verify` 也能读。子选项用 `-opts` 后缀 map（`realm-opts`、`ss-opts`、`ech-opts`），`f.sub("xxx-opts")` 取子 Fields（共享 ignored 收集）。例外先例：vmess 的 `alterId`（靠折叠读 `alterid`）。
- 类型宽容：`f.string()` 接受数字/布尔标量转文本；`f.boolean()` 接受 `"true"/"yes"/"on"/1` 等；`f.loose(key, fallback)` 读 mihomo 不校验范围的 int——越界/负数不报错，记一条 ignored 警告并用 fallback（调优类数字都该用 loose）；`f.req_string/req_u16` 登记必填，缺失在 `f.finish()` 时硬错 `'' has unset fields: password, port`，整配置被拒。**必填与否是语义决策**：缺了节点根本不能工作→req（trojan password）；缺了只是不支持→quarantine（tuic 无 token 也无 uuid+password）；有合理默认→普通 string/boolean/loose。
- 未知字段：`parse_proxy` 用 tracked Fields 记录每个字段是否被读过，未读的经 `note_unknown` 记 `info` 级 `unknown_key` 警告（节点照常工作）；例外白名单 `type/udp-over-tcp/skip-cert-verify/up/down/name-cert-verify` 不报（provider override 可能给任何节点塞这些）。协议自己不用的已知键用 `f.ignore(key, why)` 主动读掉并记 `not_applied` info（如 hy2 的 `reality-opts` → "this type does not use REALITY"），比 unknown_key 更准确。**推论：Nowhere 的每个字段必须在 parse_nowhere 里被读到，哪怕只是 ignore，否则用户写了会收到 unknown_key——这正是字段生效与否的保证机制。**
- 节点被跳过的结构化警告：两条路都汇入 `LoadReport`（`crates/config/src/report.rs`），对外是 `Warning { level, code, path, message, key, subject }`，code 稳定、message 可变：
  1. 解析期隔离：`parse_typed` 返回 `Fail::Quarantine(reason)` → `ProxyParse::Quarantined{name, kind, reason}` → profile 记 `proxy_quarantined` warning（subject=节点名）、节点进 `quarantined` 表、引用它的组丢弃该成员、依赖它 dialer-proxy 的节点连带隔离；组因此变空则拒连不回退。
  2. 构建期隔离：`build()` 返回 `BuildError` → group 层同样 `quarantined_node` 警告 + Ghost 占位（选中它时报 "proxy X is not supported by this core: reason"）。
  硬错（`ConfigError`）则整 profile 被拒、回退空配置直连——只用于配置本身写错（缺必填、类型不可转换），不支持的组合一律走隔离。
- 密码/密钥字段先例：`password`（trojan/hy2/anytls/ss）、`token`（tuic v4）、`uuid`+`password`（tuic v5）、`psk`（snell）、`auth-str`/`auth`（hysteria v1）、`private-key`/`public-key`/`pre-shared-key`（wireguard/masque，base64 文本）、`username`+`password`（socks5/http/ssh/mieru/shadowquic/naive）。密钥类字段在 config 层只存 `String`，解码/校验放 proxy `build()`（如 tuic `parse_uuid` 失败→`BuildError::invalid`），这样坏密钥只隔离节点不拒整配置。证书/私钥字段可填 PEM 文本或 home 内文件路径，经 `BuildCtx::read_file/read_pem_or_file` 读（路径被 HomeDir 约束）。
- network/udp 开关先例：公共 `udp: bool` 在 `CommonOpts`（所有节点可写）；传输选择有三种风格——`network: tcp|ws|grpc|h2|http|xhttp`（vmess/vless/trojan，`Transport` 枚举）、`transport: TCP|UDP`（mieru，大写值）、布尔开关 `quic: true`（naive）、`udp-over-tcp`+`udp-over-tcp-version`（ss/naive/tuic 的 UoT）。Nowhere 若有 TCP/UDP 双模式，建议 `network: tcp|udp` 小写值与 Clash 习惯对齐（未验证其上游配置长什么样，需与 Nowhere 官方配置格式核对后再定）。
- TLS 选项表达：复用 `TlsOpts`（types.rs）+ `parse/tls.rs` 的三个入口——`tls_opts(f, name_key, caps)`（含 reality/shadow-tls/jls）、`tls_without_reality(f, name_key, caps)`（hy2/tuic/anytls，reality-opts 被 ignore 警告）、`plain_tls(f)`（socks5/http，只 sni/skip-cert-verify/fingerprint/证书）。字段：SNI 键名按协议惯例二选一 `sni`（trojan/hy2/tuic/anytls）或 `servername`（vmess/vless）；`alpn: [..]`、`skip-cert-verify`、`fingerprint`（SHA-256 证书 pin）、`certificate`/`private-key`（客户端证书）、`name-cert-verify`、`client-fingerprint`（uTLS 指纹名）、`ech-opts{enable,config,query-server-name}`。`tls.enabled` 由协议决定：强制 TLS 的协议 parse 后置 true 且不读 `tls:` 键；可选 TLS 的读 `f.boolean("tls")`。Nowhere 若自带加密且不用 TLS，就不要挂 TlsOpts，相关键会被 unknown_key 提示——这是正确行为。

## 5. 已有可复用组件

- QUIC 栈：vendored `quinn 0.11.12`/`quinn-proto 0.11.19`（`vendor/quinn*`，patch 在根 Cargo.toml）。客户端连接的现成入口不在 quic crate 而在 `crates/proxy/src/quic.rs::QuicLink`：`node_crypto(tls, server, default_alpn, ctx)` 建 rustls QUIC 配置（含 ECH lookup）、`connect()`（首地址）/`connect_any()`（多地址竞速，hy2/tuic/shadowquic 用）/`connect_on()`（已有 socket，realm 打洞用）、`open_bi()`（缓存会话失效重试一次）。`concord-quic` 提供：`Transport` 配置构建器（窗口/idle/keepalive/datagram frame/拥塞）、拥塞控制 `cubic()/new_reno()/bbr_factory(BbrProfile)/Brutal/SwitchFactory`、socket obfs `ObfsSpec::{Salamander,Gecko,XPlus,WeChat}`、端口跳跃 `Hop`、`SessionSocket`（把 PacketSession 伪装成 AsyncUdpSocket，dialer-proxy 载体）、`SharedConn/DatagramHub/Sessions/Inbox`（datagram 会话分发）、`QuicStream`（send/recv 半 + hold 票据 → `Stream`）、`TrackedRuntime/close_on_stop`。若 Nowhere 的 UDP 模式就是标准 QUIC+TLS1.3，这套可整段复用；若是自有 UDP 加密，则只复用 carrier/SessionSlot/dgram 件。
- TLS 栈：`crates/tls` 双后端——rustls 0.23 + aws-lc-rs（默认，握手后切自研 record engine）、BoringSSL 5.4（`client-fingerprint` 需要浏览器 ClientHello 时）。入口：`TlsConnector::connect_whole_dialing/connect_dialing`（TCP）、`quic_client_config(options, trust, alpn)`/`QuicTls`（QUIC，含 ECH）、`TlsOptions`（sni/alpn/skip-cert-verify/name-cert-verify/fingerprint pin/客户端证书/reality/jls/ech）。proxy 侧映射层 `crates/proxy/src/tlsmap.rs::{tls_options, connector, TlsSpec}` 把 config 的 `TlsOpts` 转成 `TlsOptions`，新协议直接用，不要自己拼。
- 加密依赖（`crates/proxy/Cargo.toml` 已有）：`aes`（仅分组密码）、`chacha20`（含 xchacha）、`chacha20poly1305`、`sha1/sha2/md-5/hmac/blake2/blake3/shake`、`argon2`、`aws-lc-rs`、`shadowsocks` crate（AEAD/stream cipher 全家，含 2022 版）、`base64/hex/uuid/rand`。注意：`aes-gcm` 只在 `concord-tls` 依赖里，proxy 要用需在 proxy Cargo.toml 加 `aes-gcm = { workspace = true }`（根已定义，属小改动）；workspace 里**没有** `hkdf`、`x25519-dalek`、`ctr` 等 crate——HKDF/X25519 大概率走已依赖的 `aws-lc-rs`（其 hkdf/x25519 API 本次未验证），CTR 模式有 ssr/mieru 手写先例（`crates/proxy/src/ssr/cipher.rs`、`mieru/cipher.rs`）。新增第三方 crate 前先查根 Cargo.toml 是否已有。
- 多路复用先例：① 通用 `smux`（sing-mux，`crates/transport/src/singmux/` 含 smux/yamux/h2mux 三种线格式）在 `build_outbound` 统一包装，任何新协议自动获得 `smux:` 配置支持，UDP 经 `only-tcp` 决定走 mux 还是内层；② 协议内会话池：hy2/tuic 共享一条 QUIC 连接多 stream、anytls `pool.rs/session.rs` 自有帧多路复用、mieru `sessions.rs`；③ 并发建连合并：`crates/proxy/src/session_slot.rs::SessionSlot::offer/offer_detached/reset/forget`；④ UDP-over-stream 分帧：`crates/proxy/src/dgram/` 的 `Encoder/Decoder/StreamSession`（字节流载体）与 `UdpRelay/Opener`（UDP 中继载体，ss/socks5 用）、`crates/proxy/src/uot.rs`（UDP-over-TCP v1/v2）；⑤ 地址编解码 `concord_common::addr_codec::{SOCKS, ...}`。

## 6. 测试惯例

- 单元测试内联在实现文件底部 `#[cfg(test)] mod tests`（hy2 的 mod.rs/stream.rs/wire.rs、tuic 各文件、trojan.rs 皆然），大时拆 `tests.rs`（anytls/mieru 先例）。proxy crate 禁 unwrap/expect/indexing（lib.rs `#![deny(...)]`），测试里用 `#[allow(clippy::unwrap_used, reason = "...")]` 显式放行。
- 配置解析测试在 `crates/config/src/proxy/parse.rs` 的 `mod tests`：`json!({...})` 构造节点 map，`def()/error()/texts()` 辅助函数断言解析结果、硬错文本、ignored 警告文本。Nowhere 至少加：正常解析、缺必填硬错、不支持组合 quarantine、未知键/ignore 警告。
- 协议行为测试用 loopback 真服务端：`crates/proxy/src/testing.rs` 提供 `test_env()/test_env_with(nodes)`（假 SocketFactory/Resolver/NodeDialer）、`test_tasks()`、`quic_server()`、双栈 QUIC 服务端等；hy2 测试里有完整的 accepting_server fixture 验重试/deadline/barred。Nowhere 应至少有：TCP echo 全链路、UDP echo、会话复用、服务端拒绝/认证失败、dialer-proxy 载体（若支持）。
- `crates/proxy/src/capabilities.rs::every_advertised_type_gets_past_unsupported` 自动覆盖新类型（见 §2.2 第 10 项）。
- golden：`crates/config/tests/golden/proxies_t1.yaml` 加样例后 bless（见 §2.2 第 11 项）；golden 只验 raw 解析回显，不验语义。
- tiers：`crates/config/tests/tiers.rs` + `keys.rs` **不涉及 proxy 字段**，新字段无需登记 sample；proxy 类型的 tier 登记就是 `T1_PROXY_TYPES` 本身，并经 schema 生成进 `schema/config-schema.json`。`cargo xtask schema --check` 会卡住未重新生成的 schema。
- interop：`crates/proxy/tests/interop.rs` 的 `#[ignore]` 测试靠环境变量指向外部 peer 二进制（如 `CONCORD_MIHOMO`），无 peer 时明确 fail 不假装通过。Nowhere 若有官方服务端二进制，可照此加 `CONCORD_NOWHERE` 类用例（需同步 `.github/actions/` 与 `check-interop-peers`，属 CI 工作，第一版可缓）。
- xtask 源代码检查（`cargo test -p xtask`）会扫新代码：stream_policy（Stream 包装声明）、tunables（const 登记）、ratchets（文件/函数行数）、task_owner（禁 tokio::spawn）、unsafe_policy（proxy 禁 unsafe）、doc_paths（文档里反引号路径必须存在）。写代码时按 §3 约定即可避开。

## 7. 构建与验证命令（VM 资源有限版）

`.agents/commands.md` 的 Test Scope 原则：按变更范围跑，**永不 `--workspace`、永不 full gate**；编辑中跑改动 crate 的测试，review 前跑 fmt + clippy + 测试（改动 crate + 依赖它的 crate + xtask）+ 触及的 xtask 检查。Release 构建（fat LTO + BoringSSL/aws-lc）分钟级，本任务不需要。

针对 Nowhere（改动 config/common/proxy）且 1.5 CPU/6GB 的最小序列（未实际运行，仅建议）：

```sh
cd concord
export CARGO_INCREMENTAL=0 CARGO_PROFILE_DEV_DEBUG=line-tables-only
# 1) 先只 check 两个 crate（proxy 会拉起 boring-sys/aws-lc-sys 的 C 构建，首次最贵；之后靠共享 target 增量）
cargo check -p concord-config -p concord-proxy
# 2) 定向测试：config 解析+golden，proxy 的 capabilities 与 nowhere 模块
cargo test -p concord-config --test golden
cargo test -p concord-proxy capabilities
cargo test -p concord-proxy nowhere
# 3) schema 重新生成后校验（改了 T1 列表必跑）
cargo xtask schema
cargo xtask schema --check
# 4) review 前：fmt、clippy（只改动 crate）、分层与源代码检查
cargo fmt --check
cargo clippy -p concord-config -p concord-proxy -p concord-common --all-targets -- -D warnings
cargo xtask check-layers
cargo test -p xtask
# 5) 若动了 Cargo.toml 再加：cargo deny check
```

注意：`concord-proxy`/`concord-config` 不依赖 `concord-tsnet`，避开 engine 就不会触发 Go 构建脚本；不要给每个 crate 单独 `CARGO_TARGET_DIR`（commands.md 明令共享主 target，否则依赖重复编译、磁盘爆炸）；并行度如需限制可用 `CARGO_BUILD_JOBS=2`（此为本笔记建议，非仓库规定）。依赖 proxy 的 crate（group/engine）按 commands.md 本应在 review 前一并测，但 VM 上可先只测 proxy+config+xtask，把 group/engine 测试留到有资源的机器并在交付说明里注明未跑项——commands.md 要求「跑不了的检查要说明哪项、为什么」，不要默默跳过。

## 8. FlClash app 层（`FlClash/`，只读）

结论：**订阅 YAML 直通可行，app 层不改也能用**；改 app 只为手工编辑/导入/补全体验。

- 直通路径：订阅下载后 `lib/models/profile.dart::_saveFile()` 把原始字节写临时文件 → 经 core `config.validate` 校验（`lib/core/controller.dart::validateProfile`）→ 原样复制为 profile 文件；apply 时把 profile 路径传给 core（`config.apply`），节点列表由 core 回报（profileOutbounds，类型是 `wire_name()` 字符串）。app 不解析、不改写节点字段，所以 core 一旦支持 `type: nowhere`，含 Nowhere 节点的订阅立刻可用，节点在 UI 里以名字+类型字符串正常显示/选择/测速（测速走 core）。
- app 内的类型枚举只服务于「可编辑」场景：
  - `lib/models/clash_config.dart::customProxyTypes`（硬编码列表）+ `ProxyField` 字段适用性/必填/选项逻辑：手工新建/编辑节点表单（`lib/views/profiles/custom/custom_proxy_edit.dart`，且还要 core capabilities 的 `supportsProxyType` 放行——core 报告的 proxy-types 来自 schema，Nowhere 进 T1 后自动放行，但表单列表本身硬编码，不加就没有 nowhere 选项）。
  - `lib/models/custom_profile_import.dart::_editableProxy()`：把外部配置导入「自定义配置」时，不在 `customProxyTypes` 的节点被**跳过**（skipped 计数）——Nowhere 节点经此路径导入会丢，普通订阅 profile 不受影响。
  - `lib/features/editor/clash_schema.dart`：YAML 编辑器补全/校验的 `_proxyTypes` 与每类型字段表（注意 naive 至今不在此表，只有生成的 tier 表里有——先例说明编辑器支持可以滞后）。
  - `lib/features/editor/generated/concord_tiers.dart`：由 `tool/generate_concord_tiers.dart` 从 concord 的 `schema/config-schema.json` 生成，schema 更新后重跑生成器即可，勿手改。
  - `lib/common/constant.dart::shareLinkSchemes`：分享链接 scheme 白名单，仅当做 `nowhere://` 链接时加。
  - `test/providers/custom_state_test.dart`：断言 `customProxyTypes` ⊆ core 已知类型、且每类型的表单字段覆盖 core 解析器读取的键（它会解析 concord 源码里的 parse 函数）——给 app 加 nowhere 表单时此测试会强制字段表与 `parse_nowhere` 对齐。
- 建议顺序：先只改 core（订阅直通即刻可用）→ 再按需补 app 表单（customProxyTypes + ProxyField 适用性 + clash_schema 字段表 + 重跑 tiers 生成器 + 相关测试）。

## 附：未验证事项

- Nowhere 线协议（传输模式、握手、加密、UDP 封装、配置字段名）不在任务材料内，§2/§4 的字段与模式建议需与 Nowhere 官方文档/源码核对后定稿。
- `aws-lc-rs` 的 HKDF/X25519 等 API 可用性未查。
- FlClash 节点卡片对未知 `wire_name` 的图标/文案回退未逐处核（仅确认类型以字符串透传）；订阅直通结论基于 profile 原样落盘 + core 校验/apply 路径，未实际运行 app 验证。
- 所有命令均未运行（任务要求只读），耗时与通过情况未验证。
