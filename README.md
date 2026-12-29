# flclash-nowhere

把 [Nowhere](https://github.com/NodePassProject/Nowhere) 协议整合进
[FlClash](https://github.com/concord-net/FlClash) 的 Concord 内核：在 Clash YAML 中新增
`type: nowhere` 出站，支持 TCP（TLS 1.3）与 UDP（QUIC）双载体、Morph 掩码
（默认 grade core + cipher aes + prelude-policy fade）。另支持 Anywhere 的 ajson
订阅格式解析（见下「ajson：core 能解析 ≠ app 能拿到」）。

Nowhere protocol integration for FlClash's Concord core: adds a `type: nowhere`
outbound to Clash YAML with TCP (TLS 1.3) and UDP (QUIC) carriers and Morph
masking, plus parsing of Anywhere's ajson subscription format. This is an
unofficial, self-signed rebuild: only `lib/arm64-v8a/libconcord.so` differs
from the official FlClash APK. Read the known limitations and the
auto-update warning below before installing.

## 已知限制（先读）/ Known limitations

- **非官方自签包**：只替换官方 APK 内的 `libconcord.so` 后用本地密钥重签，
  与官方签名不同。安装前须先卸载官方版（先备份配置/订阅，卸载清数据）；
  本仓库各 nowhereN 包同签名，可互相覆盖安装。
- **用量信息只出现在节点列表**，不在配置页显示；它以一个只读信息节点的形式
  挂在节点列表底部。不要把这个用量节点写进 `proxy-groups` 的成员列表或
  规则目标：显式组列名会被 core 移除并给出警告，`GLOBAL`/`include-all`
  本就不收它。它在 core 内是虚拟出站：手动选中、规则直达或单节点测速
  都会立即以「read-only subscription info node」失败，不打开任何
  socket（不再真拨 127.0.0.1:1），也不会直连泄漏。
- **ajson 顶层 `dns` 段不生效**：anywhere-rs 3.0.0 起订阅可下发代理
  DNS（`dns` 段），本整合只导入节点、不应用订阅下发的 DNS（Clash
  模型无 per-subscription 落点，且订阅指定解析器有劫持/SSRF 面），
  转换时会给出忽略提示。需要自定义解析请在 profile 的 `dns:` 段手写。
- **没有手工添加 nowhere 节点的表单**：core 的 config-schema 里已登记
  nowhere 的字段与枚举（`proxy-keys`），但 FlClash 编辑器并不消费
  `proxy-keys`，所以 app 里仍无 nowhere 表单/字段补全，节点只能来自
  订阅转换、proxy-provider 或手写 YAML。
- **ajson 转换警告用户看不到（convert 路径）**：被跳过节点（direct、
  sudoku、无效节点）的警告在 provider 路径会并入 core 的
  Content.report（app 日志/报告可见）；但直导入走 convert 时，警告与
  `subscriptionInfo` 只存在于 core 的 convert 响应里，FlClash 的 Dart
  层目前只读响应中的 `proxies` 数组、不读 warnings/subscriptionInfo，
  所以用户界面上看不到这些警告，全部节点失败时逐节点原因也会丢失。
  这是 app 层限制，只换 libconcord.so 修不了。
- **grade `full` / cipher `chacha` 已 loopback 实测、未真机验证**：
  TCP 载体五组合（morph 关、core+aes、full+aes、core+chacha、
  full+chacha）各 5/5 通过本地 Portal loopback（含池冷/暖、错 key
  不毒化，见 REPORT.md），不止单元测试向量；但真机 + 真实 Portal 上
  验证过的只有默认组合 morph + core + aes + fade，full/chacha 的
  真机与 QUIC 载体组合仍无证据。
- **Tailscale 未真机验证**：`libconcord_tsnet.so` 保留官方库原样，未重编，
  在换核包上的加载与功能没有真机证据。
- **QUIC 载体互通靠真机证据**：开发环境禁 UDP，loopback 只验证了 TCP 载体；
  QUIC 的互通与测速来自真机（见 REPORT.md）。
- **QUIC 窗口/ACK 参数冻结待 A/B 数据**：当前 stream/conn 窗口 16/128 MiB、
  ACK 每 10 包、关 explicit pacing，是单机测速下定的，未经受控 A/B
  （交替中位数、晚高峰高丢包）裁决，不要当作已调优结论。
- **内存压力联动依赖宿主信号**：nowhere16 起，内存压力下会停
  预连接池补池（Critical 时驱逐 standby）、清各处 spare 缓冲、
  把 QUIC 连接窗动态钳到 32/16 MiB（解除后恢复）；但 Android
  宿主压力信号仅 MITM 开启时轮询，MITM 关时只剩 core watchdog
  的 RSS 一路，不覆盖全部低内存场景。
- **pin 只认叶子**：`pin` 是 Portal 叶证书的 SHA-256，与上游一致；
  中间证书指纹不会命中。`sni: none` / `pin: none` 表示缺省（上游语义）。
  `pin` 与 `skip-cert-verify` 同设时 pin 优先。
- **QUIC 载体 + `dialer-proxy` + 域名 `server` 直接失败（fail-closed）**：
  QUIC 载体经 dialer 拨号时不会在本机解析 Portal 域名（不泄漏给本机
  解析器），而是拒绝该连接；这种组合必须把 `server` 写成 IP（需要时
  另配 `sni`/`pin`）。TCP 载体把域名交 egress 拨号可远程解析；
  Flow 内的目标域名两载体都由 Portal 解析。

## ⚠ 关掉 app 内自动检查更新

换核包没有改 app 层，FlClash 的更新检查仍指向官方仓库
`concord-net/FlClash`。收到官方新版提示后**不要下载安装**：签名不同，
安装会失败；若卸载后装官方版，会丢 nowhere 功能与全部数据。
请在设置里关闭自动检查更新，升级只用本仓库的 nowhereN 包覆盖安装。

## 签名证书 / Signing certificate

本仓库 Release 的 nowhereN APK 由同一把本地 RSA 4096 密钥签名
（keystore 不随源码发布，别名 `flclash-nowhere`）：

- 证书 SHA-256 指纹：
  `d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a`
- Subject / Issuer：`CN=FlClash Nowhere (unofficial), O=local build`（自签）
- 有效期：2026-12-21 至 2056-12-13
- 签名方案：v2 + v3（无 v1）

安装前核对指纹（任一方式）：

```sh
# Android SDK build-tools
apksigner verify --print-certs FlClash-0.9.7-nowhere17-arm64.apk
# 输出中的 "Signer #1 certificate SHA-256 digest" 须与上面一致

# 或用 keytool 看 APK 内证书（v2/v3 签名时 keytool 可能读不到，优先 apksigner）
keytool -printcert -jarfile FlClash-0.9.7-nowhere17-arm64.apk
```

APK 本身的 SHA-256 写在每个 Release 的说明与发布记录里；但 APK 哈希与
Release 同属一个 GitHub 账号信任根，**证书指纹才是独立信任锚**——
请把指纹另行保存/多渠道核对，不要只信同仓库文件。

**密钥丢失处置**：签名密钥目前只有一份本地保管，**尚无备份**（本文不
声称已做任何备份）。若丢失，后续包只能换新密钥，所有已装用户必须
卸载（清数据）后重装新包，无法覆盖升级；若泄露，他人可签同包名
恶意包覆盖安装——发现指纹不符的「新版」一律不要装。建议维护者尽快
做一份离线加密备份（keystore + 密码分开存放、异地保存），并定期
验证备份可读；在备份真正完成前，请按「单点故障」理解本包的升级
连续性。

## 基线 / Baseline

- FlClash [v0.9.7](https://github.com/concord-net/FlClash/releases/tag/v0.9.7)
  （tag commit `d488ab6`），官方 arm64 APK
  `FlClash-0.9.7-android-arm64.apk`（49,893,320 字节，
  SHA-256 `691d481b8d6737070501470db54590cee123d3730170466b35f1615f61a8d5ce`）
- Concord 子模块 commit `75f4014f32e149732979cf167485820199263400`
  （[concord-net/concord](https://github.com/concord-net/concord)）
- Nowhere v3.7.1（与 v3.6.x 线格式兼容，3.7.1 无 wire/Morph 变更）
- 官方 `libconcord_tsnet.so` 原样保留，SHA-256
  `8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24`
  （打包脚本校验；源码在 Concord 的 `crates/tsnet/go`，基于
  sagernet/tailscale，vendored 登记见 Concord `vendor/PATCHES.md` 的
  tailscale 一节）

## 内容 / Contents

- `nowhere-concord-097.patch` — 对 Concord 上述 commit 的完整整合补丁
  （nowhere17 为 251 个文件：`fuzz` 57（多为 seeds）、`crates/config` 55、
  `crates/proxy` 38、`crates/tls` 16、`crates/rules` 15、`.agents` 13、
  `crates/group` 12、`vendor` 8、`crates/mitm` 6、`crates/engine` 5、
  `crates/common`/`crates/controller`/`crates/quic` 各 4、
  `crates/api`/`xtask` 各 3、`crates/inbound`/`schema` 各 2、
  `Cargo.lock`/`Cargo.toml`/`crates/proto`/`docs` 各 1）
- `REPORT.md` — 整合、互通测试与性能审计报告
- `docs/` — Nowhere 协议与 Concord 架构源码笔记
- `packaging/` — libconcord.so 交叉编译与换库重签脚本（参数化，见下）
- `.github/workflows/ci.yml` — 干净基线 apply 补丁 + 补丁触及 crate 全量 lib 测试（计数下限）+ xtask 全量门禁 + schema/fmt/clippy/shellcheck/打包源码校验与对抗样本门禁 + 版本一致性（脚本默认值/fixtures/README/tag）+ fuzz seed 回放子集 + `aarch64-linux-android` cargo check job（runner 预装 NDK，非发布构建）
- `.gitignore` — keystore/密码/APK/工具链等绝不提交的清单

## 配置示例 / Example

```yaml
proxies:
  - name: nowhere-tcp
    type: nowhere
    server: example.com
    port: 8848
    key: "0123456789abcdef0123456789abcdef"  # 示例值；填 32 位小写 hex Shared Key
    network: tcp        # tcp | udp
    morph: true
    grade: core         # core | full
    cipher: aes         # aes | chacha
    prelude-policy: fade
    udp: true
```

可选字段：`sni`、`pin`（叶证书 SHA-256，见已知限制）、
`skip-cert-verify`。Morph 参数是预共享的、不协商：节点与 Portal 两侧
morph/grade/cipher 必须完全一致，否则静默超时。

## ajson：core 能解析 ≠ app 能拿到

两件事要分开：

1. **core 能解析 ajson**（本补丁提供）：订阅转换与 proxy-provider 内容
   只要拿到 ajson 文档（`"anywhere": 1` 的 JSON5），就能解析出节点
   （Nowhere 节点默认 morph/core/aes/fade）；ajson 文档本身不是 profile，
   校验层会拒绝并逼 app 走转换。
2. **app 能不能拿到 ajson 取决于服务端分发**（本补丁不提供）：换核包只换
   内核，宿主抓订阅的请求头不在包内——没有 `User-Agent: Anywhere` /
   `X-Anywhere-Format: ajson/1` 注入。直导入订阅链接时，服务端按
   FlClash 现有 UA 分发什么格式就拿到什么；只有服务端对现有 UA 也返回
   ajson 时直导入才成立。

拿不到时可用 provider 包装模板（REPORT.md 的 ajson 章节）：在 profile 里
手写一个 proxy-provider，手工带上双头去抓订阅。注意代价：

- 订阅 URL 以明文写进 profile 文件，备份/分享 profile 即泄露订阅；
- UA 伪装成 Anywhere 可能触发服务端的风控或封号策略，自行评估。

## 构建 / Build

工具链取得方式（版本与脚本断言一致；下载后先验哈希再解压）：

- **Android NDK r28c**（28.2.13676358）：从
  `https://dl.google.com/android/repository/android-ndk-r28c-linux.zip`
  下载（722,261,334 字节，官方 SHA-1
  `a7b54a5de87fecd125a17d54f73c446199e72a64`，见 android/ndk 的 r28c
  release 页；macOS/Windows 包与哈希同页）。或用 SDK Manager 装
  `ndk;28.2.13676358`。解压后把目录放到 `packaging/toolchain/android-ndk-r28c`
  或用 `--ndk` / `ANDROID_NDK_HOME` 指过去。
- **Android build-tools 36.0.0**（zipalign/apksigner/aapt2）：SDK Manager
  装 `build-tools;36.0.0`，目录放到 `packaging/toolchain/android-16`
  或用 `--build-tools` / `ANDROID_BUILD_TOOLS` 指过去。
- **JDK 21**：Temurin 21（发布构建用 21.0.13.1+2，adoptium/temurin21-binaries
  的 GitHub release，tarball SHA-256 以该 release 公布值为准）；设
  `JAVA_HOME` 或放到 `packaging/toolchain/jdk-*`。
- **Rust**：装 [rustup](https://rustup.rs)，并
  `rustup target add aarch64-linux-android`；Concord 树内
  `rust-toolchain.toml` pin Rust **1.100.0**，rustup 会在树内自动选用
  （并校验组件哈希），宿主机默认 rustc 更新不影响，脚本断言树内
  实际版本。
- 另需 `zip`/`unzip`/`python3`/`git`。

脚本逐项断言、任一不符即中止：Concord 树 git HEAD 必须是基线 commit
`75f4014f32e149732979cf167485820199263400`，且工作树内容恰好等于
基线+补丁——补丁先 apply 到以 HEAD 为种子的临时 index，再逐个比对
全部 tracked 文件的 blob 哈希与 mode（100644/100755/120000），所以
在补丁触及文件里 hunk 之外追加任意行、或对任何 tracked 文件
`chmod +x`，都会让构建/签名中止（路径集相等 + reverse-check 看不见
这两类改动）；暂存区出现既非 HEAD 也非基线+补丁的第三版文件同样
中止。全树被 ignore 的文件也查（只有 `target/`、`target-*/` 等构建
产物白名单除外，被 ignore 的 `build.rs`/`.env`/`docs/private/` 会让
构建/签名中止），git 自身的隐藏机制一律拒绝
（`.git/info/exclude`/`info/attributes` 有生效行、
skip-worktree/assume-unchanged 标记、sparse-checkout、replace ref、
grafts、非空的 `objects/info/alternates`），`.git/config` 按
allowlist 校验——只接受普通 clone 与 actions/checkout 写入的键
（`core.sparseCheckout=false`、`protocol.version`、`gc.auto=0` 等，
布尔值按 git 语义解析，`sparseCheckout=2` 或 `"true"` 都算真而
拒绝），fsmonitor/hooks/filter 驱动/include.path/
`core.alternateRefsCommand`/`core.autocrlf` 等 allowlist 外的键
一律拒绝（partial clone 的 `extensions.partialclone`、
`remote.*.promisor`/`partialclonefilter` 同样不在 allowlist：
**不支持 partial/sparse clone，Concord 树必须是全量 clone**；
remote url 用传输助手语法 `scheme::address`（如 `ext::`、`fd::`，
会让 git 执行 `git-remote-<scheme>`）也拒绝，config 段头行尾有
杂质同样拒绝），祖先目录的 `.cargo/config`（cargo 会向上发现）也拒绝；
补丁文件缺失直接失败，不降级为标记文件检查。构建前会 unset 能重定向
构建/签名的继承环境（`RUSTC_WRAPPER`、`JAVA_TOOL_OPTIONS`、
`PYTHONPATH`、`GIT_DIR`、`LD_PRELOAD` 等，名字记入记录），构建用全新
隔离的 `CARGO_TARGET_DIR`（预置 `target/` 不会被复用），
`$CARGO_HOME/config` 存在默认失败（`--allow-cargo-home-config` 显式
放行并记入记录）。两个脚本都有 `--check-source-only` 只跑源码（及
库记录）校验、不构建不签名，且不能与任何 `--allow-*` 组合（退出码
2）；带 pin 覆盖时它会明说 NOT full-pin，不冒充全 pin 通过，swap 的
check-only 连密码文件都不读；check-only 报告的「full-pin」只指
源码/记录 pin，不等于 release-grade 判定。工具链版本与二进制 SHA-256
（clang/ld.lld/llvm-ar/llvm-ranlib/clang wrapper/libc++ 静态库/
compiler-rt/rustc/cargo/libstd、zipalign/aapt2/apksigner wrapper 与
jar/llvm-readelf 断言比对，apksigner.jar 缺失直接失败；
cmake/ninja/java/zip/unzip/python3/git 记录哈希，与记录观测值不同
则降级不失败；linux-x86_64 上与发布构建所用工具链的记录值比对——
这是「记录观测值」而非厂商公布的逐二进制哈希，能发现工具链被换，
不能证明工具链原始纯净；CARGO_HOME registry 缓存内容与 PATH 本身
不断言，工具在 PATH 解析后哈希——**release-grade 以 PATH 可信为
前提**，PATH 被污染时只能靠与记录观测值的哈希差异降级发现）；
官方 APK SHA-256、tsnet SHA-256
（且与构建时记录的 pin 一致，两处 pin 不得矛盾）、ELF 架构/对齐/
GNU_RELRO、GNU_STACK 非可执行、TEXTREL/BIND_NOW、无
RUNPATH/RPATH、SONAME 与官方一致、全类型导出符号（Bind 须
GLOBAL/WEAK、Vis 非 HIDDEN）、NEEDED、badging 精确匹配（native-code 须恰为
`'arm64-v8a'`）、签名方案 v2+v3 且单签名者、无 v1/v3.1/v4 与
`.idsig`、证书指纹（默认断言上面公布的值，传空值是错误；换自己的
key 须显式传 `--expected-cert-sha256` 并记入记录）、条目顺序与逐个
SHA-256 及元数据（压缩方式/属性/时间戳/extra 字段/注释/flag 位）
除 libconcord.so 外与官方一致；被签名的
libconcord.so 必须与构建记录（`libconcord.build.txt`，构建脚本写在
库旁边，含构建时的 version 标签、须与签名 `--version` 一致，缺
version 或 `release-grade: no` 的记录默认拒绝签名）一致，单独
`--expected-lib-sha256` 而无任何记录也会失败（无从核 version）。
记录还须自洽才按 `release-grade: yes` 接受：任何键不得重复
（读取与查重共用同一 `^[^:[:space:]]+:` 语法，`libc++-static-sha256`
这类带 `+` 的键也算、冒号后无空格也算），`allow-flags`/
`pin-overrides` 须为 none，`env-overrides` 里只能出现已知
pin/参数名且 pin 值须等于内置默认值（路径 pin 按 canonical
路径比较、空值等于默认、等价绝对路径不误杀，`KEY_ALIAS` 等非
pin 参数放行，但出现非空 `CARGO_HOME`/`RUSTUP_HOME` 即矛盾），
且 grade-yes 字段须齐全（concord commit、patch/tsnet 哈希、
`source-date-epoch`，构建记录另含 cmake/ninja/android toolchain
cmake 哈希与 `build-host: Linux-x86_64` 等）；自相矛盾的记录按
`release-grade: no` 处理。`--release-record-in` 传入的记录同
标准：其 `version` 须与签名 `--version` 一致（缺失或不一致
默认拒绝签名），grade 为 no/缺失/自相矛盾同样默认拒绝签名，
除非 `--allow-unpinned`。env 值含 `;`（记录分隔符）会在写入记录前
被拒绝，防一条变量伪造多条 env-overrides。构建/发布记录都会写明
`allow-flags`、`pin-overrides`、`env-overrides`、
`neutralized-env`、两个打包脚本与 ci.yml 的 SHA-256 与
`release-grade`：任一 pin 类 env/flag 值偏离内置默认值（基线
commit、补丁文件、tsnet/官方/证书 pin、树与工具链路径、工具链
哈希 pin 含 `none`、`SOURCE_DATE_EPOCH`、设置了
`CARGO_HOME`/`RUSTUP_HOME`/`JAVA_HOME` 等）都会记入
`pin-overrides` 并强制 `release-grade: no`，`--force` 覆盖发布（`--out`/`--release-record` 指向目录则即使
`--force` 也拒绝）、任一密码（keystore/key 分别记录来源）经 env
传入、keystore 位于 legacy 仓库内路径、非 linux-x86_64 主机、
宿主工具哈希偏离观测值、
构建与签名两次的脚本/python3/git 哈希不一致同样降级；version
标签与 `--jobs` 不是 pin，不影响 grade。事后能区分全 pin 构建与
放行构建、以及 APK 究竟由哪一版脚本构建/签名。这些校验的定位要
说清：它们是**一致性检查，不是溯源证明**。
构建记录是无签名的纯文本，能挡住误签旧库/错版本/与补丁不一致的树
这类事故；但持有签名密钥、又能改构建记录的人，仍可把任意 .so 签成
release——脚本无法证明某个 .so 确实由补丁源码构建。真正的信任锚是
上面公布的证书指纹与 Release 记录的哈希，第三方复核靠按本文步骤
重建后比对哈希。输出 APK/发布记录已存在时拒绝覆盖（悬空 symlink
也算已存在，`--force` 才覆盖且记入记录、非 release-grade）；
发布时先把两个文件 stage 成目标目录内的 fsync 临时文件，再先
发布记录、后发布 APK（无 `--force` 时用 hard link 发布，目标在
检查后出现会原子失败而不是被覆盖，APK 发布失败会回滚刚发布的
记录），崩溃至多留下无 APK 的记录，不会留下无记录的 APK，产物
mode 为 644。密码文件 group/other 可读或属主不是当前用户会被
拒绝，keystore 本身 group/other 可访问或属主不是当前用户也会被
拒绝（先 `chmod 600` 并确认属主）；keystore 与密码文件默认都
放在 `~/.config/flclash-nowhere/`（仓库内旧 keystore 路径仅作
带警告的回退且**不是 release-grade**，`.gitignore` 兜底防误提交；
要产出 grade-yes 包须先把 keystore 移到 `~/.config/flclash-nowhere/`
或用 `--keystore`/`KEYSTORE_PATH` 显式指定）。实验性绕过
开关（`--allow-unpinned` 等）只供本地调试，不要用它们产出对外
包，记录里会写 `release-grade: no`。脚本以 `bash packaging/...`
方式调用（发布渠道不保留 git 文件 mode，脚本落盘为 100644，
直接执行会 Permission denied）。

```sh
# 1. 取 Concord 基线并打补丁（目录名与脚本默认值一致）。
#    必须全量 clone：不支持 partial/sparse clone（--filter /
#    --depth / sparse-checkout 的树会被源码校验拒绝）。
git clone https://github.com/concord-net/concord concord-097
git -C concord-097 checkout 75f4014f32e149732979cf167485820199263400
git -C concord-097 apply ../nowhere-concord-097.patch

# 2. 交叉编译 libconcord.so（concord-097 / NDK r28c；脚本默认标签
#    即当前版 nowhere17）
bash packaging/build-libconcord.sh

# 3. 把官方 FlClash-0.9.7-android-arm64.apk 放到 packaging/ 后换库重签。
#    密码放 600 权限文件（首次用 read -s 写入，避免进 shell history），
#    不要写在命令行上；别名默认 flclash-nowhere。keystore 与密码文件
#    同放 ~/.config/flclash-nowhere/（keystore 本身也要 chmod 600）。
mkdir -p ~/.config/flclash-nowhere
install -m 600 /dev/null ~/.config/flclash-nowhere/keystore-password
read -rsp 'keystore password: ' pw; printf '%s\n' "$pw" > ~/.config/flclash-nowhere/keystore-password; unset pw; echo
KEYSTORE_PATH=/path/to/your.keystore \
KEYSTORE_PASSWORD_FILE=~/.config/flclash-nowhere/keystore-password \
bash packaging/swap-and-sign.sh \
  --expected-cert-sha256 <你的证书指纹>
```

两个脚本都可参数化（`--concord-dir`、`--official-apk`、`--out`、
`--ndk`、`--build-tools`、`--alias` 等，见各自 `--help`），默认值对应
nowhere17 构建。自己生成的 keystore 与本仓库 Release 签名不同，
装机前同样要先卸载已有版本。

**tsnet 匹配**：`libconcord_tsnet.so` 不重编、保留官方库，脚本以
SHA-256 pin 校验它与官方 APK 一致。注意这只是打包期校验：上游在
Android 上本就不做运行时 pin（库在已签名 APK 内、按裸名经 linker
namespace 加载），注入运行时 pin 反而会让加载器找不到库、打断
Tailscale，因此脚本不注入。**升版清单**：换 FlClash/Concord 基线时，
官方 APK、其 SHA-256 pin、tsnet SHA-256 pin、badging 期望值、Concord
子模块 commit 必须整套更新；绝不能新核心配旧 tsnet（C ABI 无版本握手）。

**可复现程度**：脚本固定 `SOURCE_DATE_EPOCH`（默认 zip 纪元）、
remap 构建机路径、zip 条目去 extra 字段，并自动生成发布记录
（`<apk>.release.txt`：APK 大小/SHA-256、libconcord.so 大小/SHA-256、
官方 APK 与 tsnet 哈希、证书指纹）。同一 libconcord.so + 同一密钥
重复打包逐字节一致（已验证）。但 libconcord.so 本身跨机器逐字节复现
不保证：NDK/Rust 版本已 pin 并断言，仍可能受构建机环境（路径 remap
覆盖不到的 C 依赖、并行构建顺序等）影响——第三方至多做到功能等价，
用发布记录里的 libconcord.so 哈希比对即可知是否逐字节相同。

## 许可证 / License

组合 effectively **GPL-3.0-only**：Nowhere 为 GPL-3.0-only，Concord 为
GPL-3.0-or-later，FlClash 为 GPL-3.0；本仓库补丁与文档按 GPL-3.0 发布，
移植代码（Nowhere 协议核心）保留上游 NodePassProject 版权与 SPDX
声明；ajson 解析等为本整合新写的代码只带 SPDX 声明、不挂
NodePassProject 版权。详见 [LICENSE](LICENSE)。

Release APK 的 corresponding source：本仓库的
`nowhere-concord-097.patch` + `packaging/` 脚本，加上 FlClash v0.9.7
（tag commit `d488ab6`）、其 Concord 子模块 commit
`75f4014f32e149732979cf167485820199263400`、Nowhere v3.7.1；APK 内
其余文件（含 `libconcord_tsnet.so`，源码见 Concord `crates/tsnet/go`
与 vendored tailscale）与官方 FlClash v0.9.7 arm64 APK 逐字节相同，
官方 APK 的 SHA-256 见「基线」。

Effectively GPL-3.0-only: Nowhere is GPL-3.0-only, Concord is
GPL-3.0-or-later, FlClash is GPL-3.0. Corresponding source for the
Release APKs is this repository's patch and packaging scripts plus
FlClash v0.9.7 (`d488ab6`), its Concord submodule commit above, and
Nowhere v3.7.1; everything else in the APK, including
`libconcord_tsnet.so`, is byte-identical to the official FlClash v0.9.7
arm64 APK.

上游 / Upstream:
[FlClash](https://github.com/concord-net/FlClash) ·
[Concord](https://github.com/concord-net/concord) ·
[Nowhere](https://github.com/NodePassProject/Nowhere) ·
[anywhere-rs](https://github.com/NodePassProject/anywhere-rs)
