# 测试说明与验收记录

## 本地测试

```sh
sh tests/run-tests.sh
```

- 只需要 POSIX `sh`（Git Bash、BusyBox ash、dash 均可），**不需要 root、不需要 Alpine、不访问网络**。
- 测试会读写 `tests/tmp/`（已在 `.gitignore` 中），不会触碰 `/root/sing-box` 或 `/etc`。
- 退出码：全部通过为 0，存在失败为 1。

### 覆盖范围

| 组 | 内容 |
| --- | --- |
| 1 | 全部脚本与 OpenRC 定义的 `sh -n` 语法检查 |
| 2 | 端口 / UUID / 域名 / 节点名 / 地址的边界校验，base64 单行 |
| 3 | 首个问题是 UDP 开关、禁用后不再询问 UDP 端口、必填与非法输入重问、EOF 中止、无 TTY 时拒绝读取 token |
| 4 | 受管状态 `managed.env` 读写往返、非法字符与未知键被忽略 |
| 5 | 单机锁（重复运行被拒、残留锁被清理）、应用日志的未完成标记 |
| 6 | 备份清单与回滚：文件恢复、原本不存在的文件被移除、被移走的旧二进制恢复、候选文件与工作目录被清除、事务保护的开启与关闭时机 |
| 7 | 生成的 sing-box 配置：JSON 合法性、Snell v5、VLESS 仅回环 + WS `/cf`、仅 direct 出站、启用/禁用 Hysteria2 |
| 8 | 导出（仅原始域名模式）：`clash.yaml` 节点数为 2 或 3、Snell 客户端 `version: 4`、使用外部端口、Shadowrocket 链接可解码、Hysteria2 固定指纹且不跳过校验、导出中不含 token |
| 9 | 默认沿用凭据，`--rotate` 才更换 |
| 10 | token 经 stdin 落盘、不含尾部换行、权限位与复用判定 |
| 11 | 既有配置审阅：卖家五入站识别与停用清单、UUID 只取自 VLESS WS 入站、未知入站与自定义出站/路由规则导致中止；多同类入站、多用户、白名单外自定义字段一律中止 |
| 12 | Connector 注册判定：只采信本次启动后的记录，旧注册与旧鉴权失败都不误判，时间戳缺失或日志被截断时不判定为成功 |
| 13 | 进程匹配：按 `/proc/<pid>/exe` 实际二进制路径（含 ` (deleted)` 后缀）与 `/proc/<pid>/comm` 合并匹配，不只靠进程名 |
| 14 | 回环 WebSocket 自检：HTTP 状态码与 curl 退出码分离；**curl 返回 101 且退出码 28 判定成功**；非 101、无输出、非 `/cf` 路径返回 101 均判失败；Cloudflare 未启用时跳过 |
| 15 | 监听归属与就绪重试：监听必须归属本脚本的 sing-box PID（`pid=` 记号精确匹配，4242 不会命中 42421）；进程稍晚出现时在有限次数内重试成功 |
| 16 | Cloudflare 开关：关闭时不生成 VLESS WS 入站、不导出对应节点、节点数 1 或 2、`managed.env` 记录 `CF_ENABLED` |
| 17 | Cloudflare 优选 IP 导出：默认列表 10 个 IP、节点名取最后一段、重名追加序号、注释/空行/重复/非法条目处理、三种导出文件同步、PROXY 组包含全部节点、保持证书校验、手动输入去重、`--export-only` 拒绝 `--rotate` 且拒绝非 root |
| 18 | Alpine 版本闸门：3.21.x 与 3.23.x 放行，3.20 / 3.22 与缺失 `alpine-release` 时中止 |
| 19 | 仓库自检：无 `set -x`、无仅跳过校验的导出、无硬编码 token、`--version` / `--help` / 未知参数 |

### 本次本地结果

环境：Windows 11 + Git Bash（`sh` 为 GNU bash 5.2 POSIX 模式），未使用 WSL、未使用 Docker。

```
结果：通过 205，失败 0，跳过 5
```

跳过的 5 项及原因：

1. `managed.env` 权限位断言 —— Windows 下 `chmod 600` 不产生 POSIX 权限位。
2. 导出目录与 `clash.yaml` 权限位断言 —— 同上。
3. token 文件权限位断言 —— 同上。
4. token 权限识别断言 —— 同上（依赖 0600 判定）。
5. 既有配置审阅（第 11 组）—— 本机没有 `jq`；在 Alpine 上 `apk add jq` 后重跑即可覆盖。

第 11 组另外用一份临时下载的 jq 1.7.1（未入库、已删除）单独跑过一遍：夹具与新增的多同类入站 / 多用户 / 自定义字段夹具共 16 项断言全部通过。这只验证了 jq 表达式本身，不代表 Alpine 上的最终结果。

第 1～12、14～17 组在非 Windows 的 POSIX 环境（含 Alpine 的 BusyBox ash）应可全部执行；本次未在 Alpine 上运行，见下方待实测。

第 13 组在 Windows 上用 `exe.target` 文件 + `readlink` 替身模拟 `/proc/<pid>/exe`（Git Bash 无法创建符号链接）；真实 `/proc` 上的 `readlink` 行为仍属待实测。

## 真实环境测试记录

### 第 1 次：真实 Alpine 3.23 NAT VPS（x86_64）—— 未通过，已回滚

这是本仓库**第一次在真实 VPS 上部署**，结果是失败并由脚本自动回滚，没有留下任何改动。

实际输出：

```text
== 服务器自检 ==
  ok 已启用配置通过 sing-box check
  ok sing-box 运行中
  ok cloudflared-tunnel 运行中
  !! 未找到 sing-box 进程
  !! 回环 /cf 未返回 101（HTTP 101000）
  !! 服务器自检未通过，正在回滚受管改动…
```

已实际通过的阶段（仅此而已）：只读预检、既有部署审阅、交互提问、摘要确认、备份、候选配置 `sing-box check`、应用（配置与二进制切换）、`sing-box` 与 `cloudflared-tunnel` 的 OpenRC 启动。

失败的两项与根因：

1. **回环 WebSocket 自检的确定性 Bug**（`lib/verify.sh`）。升级成功收到 HTTP 101 后连接保持打开，curl 一直等到 `--max-time` 并以退出码 28 结束；原实现把状态码与 `|| printf '000'` 写在同一个命令替换里，输出被拼成 `101000`，于是判定失败。已改为分别取回状态码与退出码：**只要状态码是 101 就判定握手成功**，退出码只用于诊断输出。
2. **进程查找只依赖进程名精确匹配**（`lib/common.sh` 的 `proc_pid`）。原实现只有 `pgrep -x` / `pidof`，在该 VPS 的 BusyBox 环境下取不到 PID，导致「未找到 sing-box 进程」并让监听核对整体失败。已改为优先按 `/proc/<pid>/exe` 的实际二进制路径（兼容 ` (deleted)` 后缀）与 `/proc/<pid>/comm` 匹配，`pgrep` / `pidof` 只作兜底；监听核对改为按 `pid=` 记号精确匹配全部 sing-box PID，并在启动后做有限次数的就绪重试（默认 10 次、间隔 1 秒）。

修复范围**没有**放宽任何安全检查：自检仍然必须通过，回滚仍然照常执行；没有用「跳过自检」来规避问题。

修复后的状态：**尚未在真实 VPS 上复测**。上面两项在本地只覆盖到纯函数与替身层面（第 13、14、15 组），真实 `/proc`、真实 curl、真实 OpenRC 启动时序仍需复测。

### 与本次相关的其它改动

- 新增「是否启用 Cloudflare Tunnel」选项。选否时：不下载/不启用 cloudflared、不询问 hostname 与 UUID、不生成 VLESS WS 入站、不导出对应节点、不做回环 WS 与 Connector 检查；本次关闭而上一轮启用过时会停用并移除 `cloudflared-tunnel` 服务定义与自启登记（二进制与 token 文件保留）。


## 待实测清单（必须在真实 Alpine NAT VPS 上完成）

以下各项**本次均未执行**，状态一律为「待实测」。请在 VPS 上跑完后，把结果与证据（日志片段、`rc-service status`、`ss -lntup`、客户端截图）补进本文件。

| 项目 | 验收方式 | 状态 |
| --- | --- | --- |
| Alpine 3.21 全流程 | 预检放行 3.21.x；候选 sing-box / cloudflared 能在 3.21 的 musl 上执行并通过版本检查；服务、监听、自检、导出均正常 | 待实测（版本闸门已放行，真实机器未验证） |
| Cloudflare 优选 IP 导出 | 默认列表生成的节点在 Mihomo / Shadowrocket 上可加载并连通；`--export-only` 在真实 VPS 上不改动服务、配置与凭据 | 待实测（本地仅覆盖列表解析、命名与三种导出文件） |
| 全新安装：TCP + Cloudflare | 监听集合恰为 `TCP_IN/tcp` 与 `127.0.0.1:10001/tcp`；导出 2 个节点 | 待实测 |
| 全新安装：TCP + UDP + Cloudflare | 监听集合恰为三项；导出 3 个节点 | 待实测 |
| 全新安装：不启用 Cloudflare | 只监听 `TCP_IN/tcp`（启用 UDP 时再加 `UDP_IN/udp`）；不安装 `cloudflared-tunnel`；导出 1 或 2 个节点 | 待实测（新增选项，本地仅覆盖纯函数） |
| 从启用 Cloudflare 改为不启用 | `cloudflared-tunnel` 停止且移出 default 运行级别；`10001/tcp` 不再监听；导出不含 VLESS 节点 | 待实测（新增选项） |
| TCP 与 UDP 使用相同端口号 | 两种协议各自正常监听，互不冲突 | 待实测 |
| TCP 与 UDP 使用不同端口号 | 同上 | 待实测 |
| 服务与 PID 归属 | `rc-service status` 正常；`ss -lntup` 显示监听进程为 sing-box | **第 1 次实测失败**（`pgrep -x` 取不到 PID），修复后待复测 |
| 回环 WebSocket 升级 | `curl` 对 `http://127.0.0.1:10001/cf` 返回 101，其他路径不返回 101 | **第 1 次实测失败**（状态码与退出码被拼成 `101000`），修复后待复测 |
| Connector 注册 | 日志出现 `Registered tunnel connection` 且 `protocol=http2` | 待实测 |
| 开机自启与重启复检 | `rc-update show default` 含两个服务；重启后服务、监听、Connector 均恢复 | 待实测 |
| 低内存运行 | cgroup 上限 128000000 字节下记录 `memory.current` / `memory.peak` / `memory.events`，无新增 OOM | 待实测 |
| 卖家旧部署迁移 | 五入站配置被识别；REALITY / TUIC / Snell v6 被停用且端口不再监听；其余服务不受影响 | 待实测 |
| 重跑幂等 | 同参数重跑不新增入站、不重启不必要的服务、凭据不变 | 待实测 |
| 仅改外部端口 | 只更新导出与受管参数，配置与服务不变 | 待实测 |
| 关闭后再启用 Hysteria2 | 关闭后监听与导出节点消失；启用后恢复 | 待实测 |
| 未知自定义配置 | 脚本中止且不做任何改动，输出可操作原因 | 待实测 |
| 多同类入站 / 多用户 / 白名单外字段 | 脚本中止且不做任何改动，原因里点名具体入站、用户数或字段名 | 待实测 |
| 两个实例并发 | 第二个实例被拒绝 | 待实测 |
| 失败与回滚 | 下载失败、摘要不符、候选配置非法、服务起不来、token 被拒、应用中断；文件、权限、服务状态与运行级别均恢复，退出码与日志能定位阶段 | 待实测 |
| 秘密不外泄 | 进程参数、正常输出、失败日志、CI 产物中均无 token 与凭据 | 待实测 |
| Mihomo 加载 | `clash.yaml` 可被目标 Mihomo 版本加载 | 待实测 |
| Shadowrocket Snell 链接 | 在真实 iOS 版本上可解析并连接（`version=4`） | 待实测 |
| Hysteria2 证书校验方式 | `pinSHA256` 用 base64 还是十六进制需在真实客户端确认；导出同时给出两种形式 | 待实测 |
| 外部真实代理连通性 | 客户端经真实映射 + Cloudflare 公共入口完成鉴权与转发 | 待实测 |

只有「真实映射 + Cloudflare 公共入口 + 目标客户端端到端转发」都通过，才能把对应路径标为「通过」。仅测端口开放、DNS、HTTP 页面或 WebSocket 升级时，真实代理连通性必须保持「待测」。

## 夹具

`tests/fixtures/` 全部使用虚构凭据（`FIXTURE_*`、`00000000-0000-4000-8000-000000000000` 等），不得替换为真实值：

- `seller-sb6-config.json`：卖家五入站配置（REALITY / Hysteria2 / TUIC / Snell v5 / Snell v6）
- `legacy-with-vless-ws.json`：卖家入站 + 既有 VLESS WS，用于验证 UUID 只取自 WS 入站
- `unknown-inbound.json`：含无法识别的入站类型
- `custom-outbound-and-rules.json`：含非 direct 出站与自定义路由规则
- `two-snell-v5.json`：两个 Snell v5 入站，用于验证多同类入站会中止
- `hy2-two-users.json`：Hysteria2 两个用户，用于验证多用户会中止
- `snell-custom-fields.json`：Snell v5 带 `network` / `obfs` 等白名单外字段，用于验证自定义字段会中止
- `managed-reality.json`：本脚本生成的受管配置（Snell v5 + tag `reality-in` 的 VLESS REALITY + VLESS WS），用于验证重跑识别与幂等
- `managed.env.sample`：受管状态样例（含 REALITY 字段）
- `token.sample`：虚构 token
