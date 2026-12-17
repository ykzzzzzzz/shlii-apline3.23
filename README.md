# shlii-apline3.23

在 **Alpine 3.21.x / 3.23.x x86_64 NAT VPS**（musl、BusyBox `ash`、OpenRC、cgroup 内存硬上限约 122 MiB）上，一条命令完成：

- 安装并配置 **sing-box**：Snell（TCP，必选）、Hysteria2（UDP，可选）、VLESS REALITY（TCP，可选，默认关闭，SNI 默认 `www.npmjs.com`）、VLESS over WebSocket（仅回环 `127.0.0.1:10001`，路径 `/cf`）
- 安装并配置 **cloudflared**：以 HTTP/2 连接 Cloudflare 边缘，把公共 hostname 转发到回环源站
- 注册 OpenRC 开机自启（`sing-box`、`cloudflared-tunnel`）
- 生成本机客户端导出：Mihomo `clash.yaml`、Shadowrocket 分享链接、手填字段

脚本是交互式的、幂等的、可回滚的；不会修改厂商面板端口映射，也不会修改 Cloudflare 路由或 DNS。

## 快速开始（唯一入口）

在 VPS 上以 root 执行：

```sh
apk add --no-cache git
git clone https://github.com/ykzzzzzzz/shlii-apline3.23.git
cd shlii-apline3.23
sh ./deploy.sh
```

- 全程需要**交互终端**（Tunnel token 要隐藏输入）。
- `sh ./deploy.sh --help` 查看选项；`--rotate` 显式更换凭据；`--export-only` 只重新生成客户端导出。
- 部署完成后仓库目录可以删除（服务定义已复制到 `/etc/init.d`）；但**重跑脚本需要它**，`--export-only` 也要靠它读取 `cf-ips.txt`。
- 依赖（`curl`/`openssl`/`jq` 等）会在你确认之后按需 `apk add --no-cache`，不做系统升级。
  如果本机**已有** sing-box 配置，审阅它需要 `jq`：缺失时脚本会中止并提示先 `apk add --no-cache jq`，不做任何改动。

## 前置条件

| 条件 | 说明 |
| --- | --- |
| 系统 | Alpine 3.21.x 或 3.23.x，`uname -m` 为 `x86_64`，OpenRC 可用；其它版本会在预检阶段中止且不做任何改动 |
| 权限 | root |
| 终端 | 交互式 TTY（用于隐藏输入 token） |
| 厂商面板 | 能把外部端口映射到本机内部端口；TCP 与 UDP 可使用相同或不同端口号 |
| Cloudflare | 可选。仅在交互提问中选择启用时需要：已创建 Tunnel 并拿到 token；已准备好一个公共 hostname |

## 交互流程

顺序固定，第一个问题就是 UDP 开关：

1. 是否启用 UDP Hysteria2？（首次安装默认 **否**）
2. 是否启用 Cloudflare Tunnel（经 Cloudflare 的 VLESS WS 节点）？（默认 **是**；选否则跳过后面 Cloudflare hostname/UUID/导出模式与全部 cloudflared 步骤）
3. 是否启用 VLESS REALITY？（首次安装默认 **否**；重跑时默认沿用上次选择）
4. Snell TCP 内部端口（默认 `60004`；不得与 `10001/tcp` 冲突）
5. Snell TCP 外部端口（必填，厂商面板映射）
6. 仅当启用 Hysteria2：UDP 内部端口（默认 `60002`）、UDP 外部端口（必填）
7. 仅当启用 REALITY：TCP 内部端口（默认 `60003`；接管卖家旧 REALITY 时默认沿用其监听端口；不得与 Snell 内部端口及 `10001/tcp` 冲突）、TCP 外部端口（必填，厂商面板映射；不得与 Snell 外部端口相同）、SNI（伪装目标域名，默认 `www.npmjs.com`，可改）
8. 公网入口地址（以厂商面板为准；脚本探测到的出口地址只作参考，不能替代入口地址）
9. 节点名前缀
10. 仅当启用 Cloudflare：公共 hostname、VLESS UUID（回车沿用已有 / 输入已有 UUID / 输入 `new` 生成新的）
11. 仅当启用 Cloudflare：节点导出模式（默认优选 IP / 手动输入 IP / 仅原始域名，直接回车即默认优选 IP）
12. 仅当启用 Hysteria2：TLS SNI 与证书来源（自签并导出指纹，或使用你提供的证书与私钥）

随后打印脱敏摘要并要求确认；确认后才会备份、安装、校验、应用、自检、登记自启、生成导出。

### 不启用 Cloudflare 时

脚本不会下载或启用 cloudflared，不询问 hostname 与 UUID，不生成 VLESS WS 入站，也不导出 `-cf` 节点（节点数为 1 或 2），并跳过回环 WebSocket 与 Connector 检查。
如果上一轮启用过、本次选择关闭，脚本会在事务内停掉 `cloudflared-tunnel`、把它移出 `default` 运行级别并删除其服务定义（回滚会恢复）；`/usr/local/bin/cloudflared` 与 `/etc/cloudflared/token` 保留不删。

### VLESS REALITY（可选）

启用后新增一个 `reality-in` 入站：`0.0.0.0` 监听内部 TCP 端口，`flow: xtls-rprx-vision`，TLS `server_name` 与 REALITY `handshake.server` 均为所选 SNI、`handshake.server_port` 为 443。UUID、X25519 密钥对与 `short_id` 独立生成（密钥对由已是依赖的 openssl 生成），保存在 `managed.env`（0600）；重跑默认沿用，只有 `--rotate` 才更换（更换后旧客户端必须更新 UUID/公钥/short_id）。私钥只出现在服务端配置与 `managed.env` 中，终端摘要只显示脱敏形式，客户端导出只含公钥。关闭 REALITY 后重跑会撤掉其监听与导出节点，自检会确认旧内部端口已不再监听。

## Cloudflare 节点导出模式

启用 Cloudflare 时，导出会再问一次节点导出模式（**直接回车即默认优选 IP**）：

| 模式 | 行为 |
| --- | --- |
| 1) 默认优选 IP | 读取仓库根目录的 [`cf-ips.txt`](cf-ips.txt)，每个 IP 生成一个独立节点 |
| 2) 手动输入 IP | 逐行输入 IPv4，回车结束；格式非法会重问，重复会被忽略 |
| 3) 仅原始域名 | 只生成一个以 Cloudflare 域名为 server 的节点 |

每个优选 IP 生成一个独立的 VLESS WS TLS 节点：

- 节点名取 IP 最后一段，如 `172.64.52.95` → `au-cf-95`（前缀为你的节点名前缀）；最后一段相同时自动追加 `-2`、`-3` 避免重名
- `server` 为优选 IP，端口 `443`，`servername` / SNI / WS `Host` 均为当前 VPS 配置的 Cloudflare 域名，路径 `/cf`
- **保持 TLS 证书校验**，不会写 `skip-cert-verify: true`
- Clash 的 `PROXY` 选择组包含全部节点；`shadowrocket.txt` 与 `manual-fields.txt` 同步生成

`cf-ips.txt` 的维护方式：每行一个 IPv4，`#` 之后为注释，空行忽略；格式非法或重复的条目会被跳过并告警。改完执行 `sh ./deploy.sh --export-only` 即可重新生成，不需要重装或重启服务。

### `--export-only`

```sh
sh ./deploy.sh --export-only
```

只读取 `/root/sing-box/conf/managed.env` 里既有的端口、地址与凭据，重新生成 `/root/sing-box/client-export/` 下的三个文件。
**不重装、不重启服务、不更换凭据**，也不会触碰 sing-box 配置、二进制、Cloudflare Tunnel 与厂商映射；不能与 `--rotate` 同用。
缺少 `managed.env` 或缺少必要字段时会中止并说明原因。

## 部署结果

| 路径 | 内容 |
| --- | --- |
| `/root/sing-box/sing-box` | sing-box 可执行文件 |
| `/root/sing-box/conf/config.json` | 生效配置（0600） |
| `/root/sing-box/conf/managed.env` | 受管状态（端口、地址、凭据，0600） |
| `/root/sing-box/conf/tls-cert.pem`、`tls-key.pem` | Hysteria2 证书与私钥（0600） |
| `/root/sing-box/client-export/` | `clash.yaml`、`shadowrocket.txt`、`manual-fields.txt`（目录 0700，文件 0600） |
| `/root/sing-box/backups/<时间戳>/` | 本次改动的备份与清单 |
| `/root/sing-box/apply.journal` | 应用阶段日志（0600） |
| `/usr/local/bin/cloudflared` | cloudflared 可执行文件（仅启用 Cloudflare 时） |
| `/etc/cloudflared/token` | Tunnel token（目录 0700，文件 0600；仅启用 Cloudflare 时） |
| `/etc/init.d/sing-box`、`/etc/init.d/cloudflared-tunnel` | OpenRC 服务定义（后者仅启用 Cloudflare 时） |

监听：

- `TCP_IN/tcp`（Snell，服务端 `version: 5`，客户端 `version: 4`）
- `UDP_IN/udp`（Hysteria2，仅启用时）
- `REALITY_IN/tcp`（VLESS REALITY，仅启用时；默认内部端口 `60003`）
- `127.0.0.1:10001/tcp`（VLESS WS，路径 `/cf`，仅供 cloudflared 回环访问；仅启用 Cloudflare 时）

## 你必须手动完成的两件事

1. **厂商面板端口映射**：把外部 TCP 端口映射到本机 `TCP_IN/tcp`；启用 Hysteria2 时再把外部 UDP 端口映射到 `UDP_IN/udp`；启用 REALITY 时再把其外部 TCP 端口映射到 `REALITY_IN/tcp`（与 Snell 的外部 TCP 端口不能相同）。脚本不检测也不修改面板。
2. **Cloudflare Zero Trust**（仅在启用 Cloudflare 时）：把公共 hostname 的 **Service URL 设为 `http://127.0.0.1:10001`**（不是 443，不是 44444）。
   - 客户端使用 `<hostname>:443`、TLS、SNI 与 WS Host 均为该 hostname、路径 `/cf`。
   - 如果该 hostname 以前指向 `44444`，或带有路径匹配规则，需要在后台自行修正。
   - cloudflared 到边缘走 HTTP/2；回环源站保持 HTTP + WebSocket；客户端到边缘是 TLS。

脚本不会假设 token 有权修改路由或 DNS。

## 客户端

导出目录里有三个文件。节点数 = 1（Snell）+ 1（Hysteria2，启用时）+ 1（REALITY，启用时）+ Cloudflare 节点数（优选 IP 模式下等于 IP 数量，仅域名模式为 1）：

- `clash.yaml`：最小 Mihomo 配置，含 `PROXY` 选择组与 `MATCH,PROXY`（选择组包含全部节点）
  - Snell：`type: snell`、`version: 4`、`udp: true`、`reuse: true`、端口为**外部** TCP 端口
  - Hysteria2：`skip-cert-verify: false` + `fingerprint`（证书 SHA256 指纹），不要改成跳过校验
  - VLESS REALITY（仅启用时）：节点名 `<前缀>-reality`，`network: tcp`、`tls: true`、`udp: false`、`flow: xtls-rprx-vision`、`servername` 为 SNI、`client-fingerprint: chrome`、`reality-opts.public-key` / `short-id`，端口为**外部** TCP 端口
  - VLESS（仅启用 Cloudflare 时）：`port: 443`、`tls: true`、`network: ws`、`ws-opts.path: /cf`、`headers.Host`；优选 IP 模式下每个 IP 一个节点，`server` 为 IP、`servername` 与 `Host` 为域名
- `shadowrocket.txt`：Snell（`version=4`）、Hysteria2（`pinSHA256`）、VLESS REALITY 分享链接（`security=reality`，含 `sni`/`pbk`/`sid`/`fp=chrome`/`flow`，仅启用时）、每个 Cloudflare 节点一条 VLESS WS 分享链接
- `manual-fields.txt`：等价的手填字段，含两种形式的证书指纹与 Cloudflare 节点列表

分享链接与原始凭据同样敏感，不要贴到公开位置。

## 幂等、备份与回滚

- 单机锁：同一台机器同时只允许一个实例；残留锁会按 PID 判定清理。
- 重跑时端口、选项、凭据从 `managed.env` 或既有配置恢复；同参数不会新增入站、不会重复注册服务、不会无谓重启。
- 只有显式选择才更换凭据：`--rotate`，或在 UUID 提问时输入 `new`。
- 只改外部端口时，仅更新导出与受管参数。
- 显式关闭 Hysteria2 或 REALITY 会撤掉其监听与导出节点。
- 迁移卖家旧部署（`sb6.sh`）时：按入站类型 / tag / 实际端口识别，列出将被停用的入站（REALITY、TUIC、Snell v6），其余服务与文件保持不动；遇到无法识别的入站、非 `direct` 出站或自定义路由规则时**立即停止且不做任何改动**。卖家旧 REALITY 若本次选择启用 REALITY，会尽量接管其内部监听端口、UUID、私钥（公钥由私钥推导）与 `short_id`；SNI 不接管，默认改用 `www.npmjs.com`（可在提问时改回），外部映射端口仍需在提问时确认。私钥格式无法识别时生成新密钥对并明确警告。
- 迁移审阅是「宁可中止，不可静默丢配置」：受管入站（Snell v5 / Hysteria2 / VLESS WS / tag 为 `reality-in` 的 VLESS REALITY）出现多个同类入站、多个用户、白名单之外的自定义字段、Hysteria2 未启用 TLS 或证书路径不在本脚本管理范围内、VLESS WS 端口或路径与固定的 `10001` / `/cf` 不一致、REALITY 的 flow 不是 `xtls-rprx-vision` 或 `server_name` 与 handshake 不一致时，一律**中止且不做任何改动**，并点名具体入站、用户数或字段名，交由人工处理。脚本绝不会只保留第一个凭据再重建单用户配置。
- 迁移时确实会改变的受管项（例如监听地址统一为 `0.0.0.0`、VLESS WS 收紧到 `127.0.0.1`）会在摘要前逐条列出。
- 备份带时间戳、放在私有目录；二进制采用「移走旧文件」而非复制，回滚时原样恢复。
- 事务保护在**备份完成后立即开启**，一直持续到自启登记与客户端导出全部成功才关闭：证书生成或覆盖、候选二进制、Tunnel token、配置、服务定义与自启状态的每一次写入都在回滚范围内；候选文件与工作目录在回滚时一律清除。
- 应用阶段记录到 `apply.journal`；候选配置先 `sing-box check -c <候选>` 通过再原子替换。
- 候选失败、服务起不来、本地监听不符、token 被明确拒绝，或自启登记与导出阶段出错时回滚受管改动；首次安装失败会撤销本次服务与自启登记。回滚会按备份记录停启服务，可能带来一次短暂中断。
- 服务器自检里「找不到 sing-box 进程」与「回环 WebSocket 未返回 101」是**首次真实 VPS 部署**暴露的两个缺陷（详见 [`tests/README.md`](tests/README.md) 的真实环境测试记录）：前者是 `proc_pid` 只靠 `pgrep -x`/`pidof` 的进程名精确匹配，后者是 curl 收到 101 后因连接保持打开而超时（退出码 28）、状态码与 `|| printf '000'` 被拼成 `101000`。现已改为按 `/proc` + 实际二进制路径匹配 PID、按 `pid=` 记号精确核对监听归属、状态码与退出码分离，并在启动后做有限次数就绪重试（默认 10 次、间隔 1 秒）；**修复后尚未在真实 VPS 上复测**。
- Connector 注册判定只采信**本次启动之后**产生的日志记录（行首 RFC3339 时间戳不早于启动时刻）：旧日志里的注册成功不会算作本次成功，旧日志里的鉴权失败也不会触发回滚；时间戳缺失或日志被截断时报告为「无法确认」，既不判定成功也不回滚。

## 秘密处理

- 不在进程参数、环境变量、日志或导出文件中出现 token 与凭据；诊断输出统一脱敏。
- 处理凭据期间不开启 shell tracing。
- token 经 stdin 写入，目录 0700、文件 0600、不含尾部换行；只由 root 读取。
- 终端只显示文件位置、端口与验证状态。

## 版本固定

见 `versions.env`：

| 组件 | 版本 | 资产 | SHA256 |
| --- | --- | --- | --- |
| sing-box | 1.14.7 | `sing-box-1.14.7-linux-amd64-musl.tar.gz` | `eeefe94753321ecf679d5f12e5e7c287889304be50a7185b975a55a6e900fc39` |
| cloudflared | 2026.12.0 | `cloudflared-linux-amd64` | `55a73f40dfac9bee4a3bde83d8e8ff9364ba35816c4921adca949dc4fb9ba3ef` |

摘要取自 GitHub Releases API 的 asset digest 字段（cloudflared 另与发行说明中的 SHA256 列表一致），**不是在本地下载后计算的**；脚本安装时会重新计算并比对，不一致即中止。cloudflared 另会检查是否支持 `--token-file`（需要 2025.4.0 及以上）。

Snell 服务端使用 `version: 5`、客户端使用 `version: 4`，依据是 sing-box 官方说明：v5 的线协议与 v4 一致，因此不提供独立的 v4 服务端或 v5 客户端。

## 已知限制与待实测

本仓库的自动化测试只覆盖静态与纯函数逻辑（`sh tests/run-tests.sh`）。以下内容**尚未在真实环境验证**，完整清单与验收方式见 [`tests/README.md`](tests/README.md)：

- 真实 Alpine 3.23 / BusyBox ash / OpenRC 上的安装、启动、自启与重启复检
- **Alpine 3.21 全流程**：版本闸门已放行 3.21.x，但真实机器上的 musl / BusyBox / OpenRC 行为、以及固定版本的 sing-box（musl 资产）与 cloudflared 能否在 3.21 上正常执行，均未验证。脚本会在安装阶段重新计算摘要并实际执行候选二进制的版本检查，不兼容即中止且不做改动
- 真实 NAT VPS 的端口映射、Cloudflare Connector 注册、外部客户端端到端转发
- **首次真实 VPS 部署在服务器自检阶段失败并已回滚**（进程查找与回环 WebSocket 两处缺陷）；修复后**尚未复测**，真实 `/proc`、真实 curl 与 OpenRC 启动时序仍属待实测
- 不启用 Cloudflare 的整条路径（本地只覆盖配置生成、导出与状态读写）
- **Cloudflare 优选 IP 导出与 `--export-only`**：本地只覆盖列表解析、去重、节点命名与三种导出文件的同步；优选 IP 是否真的比域名更快、以及这些节点在 Mihomo / Shadowrocket 上的实际连通性，均未在真实客户端验证
- cgroup 128000000 字节上限下的内存表现（脚本只在 OpenRC 服务里设置了 `GOMEMLIMIT` / `GOGC` / `GODEBUG` 起始值，实测峰值待补）
- Shadowrocket 真实 iOS 版本对 Snell 链接与 Hysteria2 `pinSHA256`（base64 还是十六进制）的解析
- Mihomo 目标版本对 `clash.yaml` 的实际加载
- **VLESS REALITY 真实连通性**：本地测试只覆盖配置/导出/状态/识别逻辑；真实 NAT VPS 上 REALITY 入站的外部映射、SNI 目标站可达性、Mihomo/Shadowrocket 真实客户端握手与晚高峰表现均未实测

另外：

- 交互提问本身没有超时；下载与 Connector 观察有明确时间上限。
- 脚本不做外部连通性测试，只做本机自检（配置、服务、监听、回环 WebSocket 升级、Connector 注册状态）。

## 目录结构

```
deploy.sh                 唯一入口
lib/common.sh             路径常量、日志、校验、交互、原子写入、锁
lib/state.sh              受管状态、应用日志、备份与回滚
lib/preflight.sh          只读预检与既有配置审阅
lib/install.sh            依赖与发行资产（候选校验后才切换）
lib/config.sh             凭据、证书、最小配置生成与候选校验
lib/tunnel.sh             token 获取、落盘与 Connector 状态判定
lib/service.sh            OpenRC 服务安装、启动与自启登记
lib/verify.sh             服务器自检
lib/export.sh             客户端导出（含 Cloudflare 优选 IP 三种模式）
openrc/sing-box           sing-box 服务定义
openrc/cloudflared-tunnel cloudflared 服务定义
versions.env              固定版本、资产与摘要
cf-ips.txt                Cloudflare 默认优选 IP 列表（每行一个 IPv4，可含 # 注释）
tests/run-tests.sh        本地测试
tests/fixtures/           虚构凭据夹具
tests/README.md           测试说明与待实测清单
.gitattributes            统一 LF 行尾，保证脚本在 Linux 上可直接执行
```

## 参考与许可

- 设计参考：[`ska196/sing-box`](https://github.com/ska196/sing-box)（提交 `ce35af653043a99512d03ca77bf591b38db398c8`）。该仓库**未声明许可证**，本仓库没有复制其代码，只参考了已验证可用的配置形态与 OpenRC 写法。
- Shadowrocket 的 `snell://` 链接格式参考 OpenSnell（GPL-3.0）的公开格式描述，本仓库为独立实现，未复制其代码。
- 本仓库目前**没有附带 LICENSE 文件**；如需开源发布，请先决定许可证。
