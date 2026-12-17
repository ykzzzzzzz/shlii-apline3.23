#!/bin/sh
# 本地静态与纯函数测试：不需要 root、不需要 Alpine、不访问网络。
# 真实 Alpine / BusyBox / OpenRC / 真实 NAT VPS / iPhone 的验收见 tests/README.md。
set -u

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$TESTS_DIR/.." && pwd)
TMP="$TESTS_DIR/tmp"

rm -rf "$TMP"
mkdir -p "$TMP"

PASS=0
FAIL=0
SKIP=0

pass() {
	PASS=$((PASS + 1))
	printf '  通过  %s\n' "$1"
}
fail() {
	FAIL=$((FAIL + 1))
	printf '  失败  %s\n' "$1"
}
skip() {
	SKIP=$((SKIP + 1))
	printf '  跳过  %s\n' "$1"
}

check_eq() {
	if [ "$1" = "$2" ]; then
		pass "$3"
	else
		fail "$3（期望 [$1]，实际 [$2]）"
	fi
}

check_true() {
	_tlabel=$1
	shift
	if "$@" >/dev/null 2>&1; then pass "$_tlabel"; else fail "$_tlabel"; fi
}

check_false() {
	_tlabel=$1
	shift
	if "$@" >/dev/null 2>&1; then fail "$_tlabel（不应成立）"; else pass "$_tlabel"; fi
}

case "$(uname -s 2>/dev/null)" in
MINGW* | MSYS* | CYGWIN*) IS_WINDOWS=yes ;;
*) IS_WINDOWS=no ;;
esac

b64_decode() {
	if command -v openssl >/dev/null 2>&1; then
		printf '%s' "$1" | openssl base64 -d -A 2>/dev/null
	else
		printf '%s' "$1" | base64 -d 2>/dev/null
	fi
}

json_valid() {
	if command -v node >/dev/null 2>&1; then
		node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$1" >/dev/null 2>&1
	elif command -v jq >/dev/null 2>&1; then
		jq -e . "$1" >/dev/null 2>&1
	else
		return 2
	fi
}

printf '\n[1] 语法检查（sh -n）\n'
for f in "$REPO_DIR/deploy.sh" "$REPO_DIR"/lib/*.sh "$REPO_DIR"/openrc/* "$TESTS_DIR/run-tests.sh"; do
	if sh -n "$f" 2>"$TMP/syntax.err"; then
		pass "sh -n $(basename "$f")"
	else
		fail "sh -n $f：$(cat "$TMP/syntax.err")"
	fi
done

export SHLII_BASE_DIR="$TMP/base"
export SHLII_CF_DIR="$TMP/cf"
export SHLII_CLOUDFLARED_BIN="$TMP/bin/cloudflared"
export SHLII_CF_LOG="$TMP/cloudflared-tunnel.log"
export NO_COLOR=1

. "$REPO_DIR/versions.env"
. "$REPO_DIR/lib/common.sh"
. "$REPO_DIR/lib/state.sh"
. "$REPO_DIR/lib/preflight.sh"
. "$REPO_DIR/lib/install.sh"
. "$REPO_DIR/lib/config.sh"
. "$REPO_DIR/lib/tunnel.sh"
. "$REPO_DIR/lib/service.sh"
. "$REPO_DIR/lib/verify.sh"
. "$REPO_DIR/lib/export.sh"

printf '\n[2] 输入校验边界\n'
check_true "端口 1 合法" valid_port 1
check_true "端口 65535 合法" valid_port 65535
check_true "端口 0080 合法（前导零）" valid_port 0080
check_false "端口 0 非法" valid_port 0
check_false "端口 65536 非法" valid_port 65536
check_false "端口 655356 非法" valid_port 655356
check_false "端口 80a 非法" valid_port 80a
check_false "端口 -1 非法" valid_port -1
check_false "端口空值非法" valid_port ''
check_false "端口含空格非法" valid_port ' 80'
normalize_port 0080
check_eq 80 "$NORM_PORT" "前导零被规范化"

check_true "UUID 合法" valid_uuid 00000000-0000-4000-8000-000000000000
check_false "UUID 缺段非法" valid_uuid 00000000-0000-4000-8000
check_false "UUID 含非十六进制非法" valid_uuid 0000000g-0000-4000-8000-000000000000

check_true "域名合法" valid_fqdn edge.example.com
check_false "单标签域名非法" valid_fqdn localhost
check_false "以连字符开头非法" valid_fqdn -bad.example.com
check_false "连续点非法" valid_fqdn a..example.com
check_false "含下划线非法" valid_fqdn bad_host.example.com

check_true "节点前缀合法" valid_name nat-01_x.y
check_false "节点前缀含空格非法" valid_name 'bad name'
check_false "节点前缀空值非法" valid_name ''
check_false "节点前缀超长非法" valid_name 123456789012345678901234567890123

check_true "IPv4 合法" valid_addr 203.0.113.10
check_true "IPv6 合法" valid_addr 2001:db8::1
check_true "域名作为地址合法" valid_addr edge.example.com
check_false "越界 IPv4 非法" valid_addr 999.1.1.1
check_false "地址空值非法" valid_addr ''

check_eq 'nat-01' "$(url_encode nat-01)" "名称编码为恒等（非保留字符）"
if ( url_encode 'bad name' ) >/dev/null 2>&1; then
	fail "含空格的名称应被拒绝"
else
	pass "含空格的名称被拒绝"
fi

_b64=$(base64_one_line 'chacha20-ietf-poly1305:PSK@203.0.113.10:62004')
case "$_b64" in
*'
'*) fail "base64 输出应为单行" ;;
*) pass "base64 输出为单行" ;;
esac

printf '\n[3] 交互行为\n'
printf 'y\n' > "$TMP/in_yes"
ask_yesno "测试" n < "$TMP/in_yes" >/dev/null 2>&1
check_eq yes "$REPLY_VALUE" "y 解析为 yes"

printf '\n' > "$TMP/in_empty"
ask_yesno "测试" n < "$TMP/in_empty" >/dev/null 2>&1
check_eq no "$REPLY_VALUE" "空输入使用默认 no"

printf 'maybe\ny\n' > "$TMP/in_retry"
ask_yesno "测试" n < "$TMP/in_retry" >/dev/null 2>&1
check_eq yes "$REPLY_VALUE" "非法输入后重问"

if ( printf '' | ask "标签" "默认值" ) >/dev/null 2>&1; then
	fail "EOF 应中止并返回非零"
else
	pass "EOF 中止并返回非零"
fi

printf '\n60004\n' > "$TMP/in_port1"
ask_port "外部端口" '' 1 tcp '' 0 < "$TMP/in_port1" >/dev/null 2>&1
check_eq 60004 "$REPLY_VALUE" "必填端口：空值被拒后接受 60004"

printf 'abc\n60004\n' > "$TMP/in_port2"
ask_port "外部端口" '' 1 tcp '' 0 < "$TMP/in_port2" >/dev/null 2>&1
check_eq 60004 "$REPLY_VALUE" "非数字端口被拒后重问"

printf '70000\n60004\n' > "$TMP/in_port3"
ask_port "外部端口" '' 1 tcp '' 0 < "$TMP/in_port3" >/dev/null 2>&1
check_eq 60004 "$REPLY_VALUE" "越界端口被拒后重问"

printf '10001\n60004\n' > "$TMP/in_port4"
ask_port "内部端口" '' 1 tcp "$VLESS_WS_PORT" 0 < "$TMP/in_port4" >/dev/null 2>&1
check_eq 60004 "$REPLY_VALUE" "TCP 内部端口不得与 $VLESS_WS_PORT/tcp 冲突"

printf '10001\n' > "$TMP/in_port5"
ask_port "UDP 内部端口" '' 1 udp "$VLESS_WS_PORT" 0 < "$TMP/in_port5" >/dev/null 2>&1
check_eq 10001 "$REPLY_VALUE" "UDP 端口不受 $VLESS_WS_PORT/tcp 限制"

printf '0080\n' > "$TMP/in_port6"
ask_port "外部端口" '' 1 tcp '' 0 < "$TMP/in_port6" >/dev/null 2>&1
check_eq 80 "$REPLY_VALUE" "前导零端口被规范化为 80"

printf '\n' > "$TMP/in_port7"
ask_port "可选端口" '' 0 tcp '' 0 < "$TMP/in_port7" >/dev/null 2>&1
check_eq '' "$REPLY_VALUE" "非必填端口允许留空"

if ( obtain_token ) < /dev/null >/dev/null 2>&1; then
	fail "无 TTY 且无 token 文件时应中止"
else
	pass "无 TTY 且无 token 文件时中止并给出可操作错误"
fi

printf '\n[4] 受管状态\n'
state_defaults
HY2_ENABLED=yes
TCP_IN=60004
TCP_OUT=62004
UDP_IN=60002
UDP_OUT=62002
PUBLIC_ADDR=203.0.113.10
NODE_PREFIX=demo
CF_HOSTNAME=edge.example.com
VLESS_UUID=00000000-0000-4000-8000-000000000000
SNELL_PSK=FIXTURE_SNELL_PSK_DO_NOT_USE
HY2_PASSWORD=FIXTURE_HY2_PASSWORD_DO_NOT_USE
HY2_SNI=hy2.example.com
CERT_MODE=selfsigned
if state_save >/dev/null 2>&1; then pass "state_save 写入成功"; else fail "state_save 写入失败"; fi
if [ "$IS_WINDOWS" = yes ]; then
	skip "Windows 下跳过 managed.env 权限位断言"
else
	check_eq 600 "$(file_mode "$MANAGED_ENV")" "managed.env 权限 0600"
fi

state_defaults
state_load
check_eq yes "$HY2_ENABLED" "状态回读 HY2_ENABLED"
check_eq 62004 "$TCP_OUT" "状态回读 TCP_OUT"
check_eq 203.0.113.10 "$PUBLIC_ADDR" "状态回读 PUBLIC_ADDR"
check_eq FIXTURE_SNELL_PSK_DO_NOT_USE "$SNELL_PSK" "状态回读 SNELL_PSK"
check_eq 00000000-0000-4000-8000-000000000000 "$VLESS_UUID" "状态回读 VLESS_UUID"

printf 'SNELL_PSK=bad value\nUNKNOWN_KEY=1\nTCP_OUT=62005\n' > "$MANAGED_ENV"
state_defaults
state_load 2>/dev/null
check_eq '' "$SNELL_PSK" "含非法字符的值被忽略"
check_eq 62005 "$TCP_OUT" "合法键仍被读取"

printf '\n[5] 单机锁与日志\n'
if lock_acquire >/dev/null 2>&1; then pass "首次获取锁"; else fail "首次获取锁失败"; fi
if ( lock_acquire ) >/dev/null 2>&1; then fail "第二个实例应被拒绝"; else pass "第二个实例被拒绝"; fi
lock_release
rm -rf "$LOCK_DIR"
mkdir -p "$LOCK_DIR"
printf '999999\n' > "$LOCK_DIR/pid"
if lock_acquire >/dev/null 2>&1; then pass "残留锁被清理"; else fail "残留锁未清理"; fi
lock_release

journal_write apply begin
if journal_pending >/dev/null 2>&1; then pass "未完成的应用被记录"; else fail "未完成的应用未被记录"; fi
journal_write apply done
if journal_pending >/dev/null 2>&1; then fail "完成的应用不应再标记为未完成"; else pass "完成后标记清除"; fi

printf '\n[6] 备份与回滚\n'
ensure_dir "$CONF_DIR" 0700
printf 'old-config\n' > "$CONF_FILE"
backup_begin
backup_capture "$CONF_FILE"
backup_capture "$TMP/not-exist"
backup_record_services
printf 'new-config\n' > "$CONF_FILE"
: > "$TMP/not-exist"
if rollback_apply >/dev/null 2>&1; then pass "rollback_apply 执行成功"; else fail "rollback_apply 执行失败"; fi
check_eq old-config "$(cat "$CONF_FILE")" "配置文件被恢复"
if [ -e "$TMP/not-exist" ]; then fail "原本不存在的文件应被移除"; else pass "原本不存在的文件被移除"; fi

printf 'old-binary\n' > "$TMP/binfile"
backup_begin
backup_move_aside "$TMP/binfile"
if [ -e "$TMP/binfile" ]; then fail "移走的文件应暂时不存在"; else pass "旧二进制被移走"; fi
rollback_apply >/dev/null 2>&1
check_eq old-binary "$(cat "$TMP/binfile")" "旧二进制被恢复"

# 候选文件与工作目录不属于变更前状态：回滚时必须清除
printf 'candidate\n' > "$TMP/candidate.bin"
mkdir -p "$TMP/workdir"
printf 'leftover\n' > "$TMP/workdir/leftover"
backup_begin
backup_capture "$CONF_FILE"
backup_mark_transient "$TMP/candidate.bin"
backup_mark_transient "$TMP/workdir"
printf 'new-candidate\n' > "$TMP/candidate.bin"
rollback_apply >/dev/null 2>&1
if [ -e "$TMP/candidate.bin" ]; then
	fail "候选文件应在回滚时被清除"
else
	pass "候选文件在回滚时被清除"
fi
if [ -e "$TMP/workdir" ]; then
	fail "工作目录应在回滚时被清除"
else
	pass "工作目录在回滚时被清除"
fi

# 事务保护必须在备份之后、任何写操作之前开启
_p1=$(grep -n 'APPLY_ACTIVE=yes' "$REPO_DIR/deploy.sh" | head -n 1 | cut -d: -f1)
_p2=$(grep -n 'resolve_credentials' "$REPO_DIR/deploy.sh" | head -n 1 | cut -d: -f1)
_p3=$(grep -n 'ensure_cert' "$REPO_DIR/deploy.sh" | head -n 1 | cut -d: -f1)
_p4=$(grep -n 'obtain_token' "$REPO_DIR/deploy.sh" | head -n 1 | cut -d: -f1)
if [ -n "$_p1" ] && [ -n "$_p2" ] && [ "$_p1" -lt "$_p2" ] && [ "$_p1" -lt "$_p3" ] && [ "$_p1" -lt "$_p4" ]; then
	pass "事务保护在备份完成后、凭据/证书/token 写入之前开启"
else
	fail "事务保护开启时机过早或过晚（APPLY_ACTIVE=$_p1 resolve=$_p2 cert=$_p3 token=$_p4）"
fi
_p5=$(grep -n '^	finish$' "$REPO_DIR/deploy.sh" | head -n 1 | cut -d: -f1)
_p6=$(grep -n 'APPLY_ACTIVE=no' "$REPO_DIR/deploy.sh" | tail -n 1 | cut -d: -f1)
if [ -n "$_p5" ] && [ -n "$_p6" ] && [ "$_p5" -lt "$_p6" ]; then
	pass "事务保护持续到导出完成之后才关闭"
else
	fail "事务保护应在 finish 之后才关闭（finish=$_p5 关闭=$_p6）"
fi

printf '\n[7] 配置生成\n'
state_defaults
TCP_IN=60004
TCP_OUT=62004
UDP_IN=60002
UDP_OUT=62002
PUBLIC_ADDR=203.0.113.10
NODE_PREFIX=demo
CF_HOSTNAME=edge.example.com
VLESS_UUID=00000000-0000-4000-8000-000000000000
SNELL_PSK=FIXTURE_SNELL_PSK_DO_NOT_USE
HY2_PASSWORD=FIXTURE_HY2_PASSWORD_DO_NOT_USE
HY2_SNI=hy2.example.com
HY2_ENABLED=no

render_config "$TMP/config-no-udp.json" >/dev/null 2>&1
_rc=0
json_valid "$TMP/config-no-udp.json" || _rc=$?
if [ "$_rc" = 2 ]; then
	skip "缺少 node 与 jq，跳过 JSON 结构校验"
elif [ "$_rc" = 0 ]; then
	pass "未启用 UDP 时生成的配置是合法 JSON"
else
	fail "未启用 UDP 时生成的配置不是合法 JSON"
fi
check_true "包含 Snell 入站" grep -q '"type": "snell"' "$TMP/config-no-udp.json"
check_true "Snell 服务端版本为 5" grep -q '"version": 5' "$TMP/config-no-udp.json"
check_false "未启用时不生成 Hysteria2 入站" grep -q '"type": "hysteria2"' "$TMP/config-no-udp.json"
check_true "VLESS 仅监听回环" grep -q '"listen": "127.0.0.1"' "$TMP/config-no-udp.json"
check_true "VLESS 使用 WS 路径 /cf" grep -q '"type": "ws", "path": "/cf"' "$TMP/config-no-udp.json"
check_true "出站只有 direct" grep -q '"outbounds": \[ { "type": "direct", "tag": "direct" } \]' "$TMP/config-no-udp.json"
check_true "DNS 策略为 prefer_ipv4" grep -q '"strategy": "prefer_ipv4"' "$TMP/config-no-udp.json"

HY2_ENABLED=yes
render_config "$TMP/config-udp.json" >/dev/null 2>&1
_rc=0
json_valid "$TMP/config-udp.json" || _rc=$?
if [ "$_rc" = 2 ]; then
	skip "缺少 node 与 jq，跳过 JSON 结构校验"
elif [ "$_rc" = 0 ]; then
	pass "启用 UDP 时生成的配置是合法 JSON"
else
	fail "启用 UDP 时生成的配置不是合法 JSON"
fi
check_true "启用时包含 Hysteria2 入站" grep -q '"type": "hysteria2"' "$TMP/config-udp.json"
check_true "Hysteria2 启用 TLS" grep -q '"enabled": true' "$TMP/config-udp.json"
check_true "Hysteria2 使用证书路径" grep -q "\"certificate_path\": \"$CERT_FILE\"" "$TMP/config-udp.json"
check_true "Hysteria2 忽略客户端带宽" grep -q '"ignore_client_bandwidth": true' "$TMP/config-udp.json"

printf '\n[8] 客户端导出\n'
CERT_FINGERPRINT='AA:BB:CC:DD'
CERT_PIN_B64='ZmFrZXBpbmJhc2U2NA=='
CERT_PIN_HEX='aabbccdd'
HY2_ENABLED=no
CF_ENABLED=yes
cf_export_reset
CF_EXPORT_MODE=domain
export_clients >/dev/null 2>&1
if [ "$IS_WINDOWS" = yes ]; then
	skip "Windows 下跳过导出文件权限位断言"
else
	check_eq 600 "$(file_mode "$EXPORT_DIR/clash.yaml")" "clash.yaml 权限 0600"
	check_eq 700 "$(file_mode "$EXPORT_DIR")" "导出目录权限 0700"
fi
check_true "clash 含 Snell 节点" grep -q '^    type: snell$' "$EXPORT_DIR/clash.yaml"
check_true "clash Snell 客户端版本为 4" grep -q '^    version: 4$' "$EXPORT_DIR/clash.yaml"
check_true "clash Snell 使用外部 TCP 端口" grep -q '^    port: 62004$' "$EXPORT_DIR/clash.yaml"
check_true "clash 含 VLESS 节点" grep -q '^    type: vless$' "$EXPORT_DIR/clash.yaml"
check_true "clash VLESS 端口为 443" grep -q '^    port: 443$' "$EXPORT_DIR/clash.yaml"
check_true "clash VLESS 使用 WS 路径" grep -q '^      path: /cf$' "$EXPORT_DIR/clash.yaml"
check_false "未启用时不导出 Hysteria2" grep -q 'hysteria2' "$EXPORT_DIR/clash.yaml"

_n=$(grep -c '^    type: snell$' "$EXPORT_DIR/clash.yaml")
_n2=$(grep -c '^    type: hysteria2$' "$EXPORT_DIR/clash.yaml")
_n3=$(grep -c '^    type: vless$' "$EXPORT_DIR/clash.yaml")
check_eq 2 "$((_n + _n2 + _n3))" "未启用 UDP 时导出 2 个节点"

_snell_link=$(grep '^snell://' "$EXPORT_DIR/shadowrocket.txt" | head -n 1)
if printf '%s' "$_snell_link" | grep -q 'version=4'; then
	pass "Shadowrocket Snell 链接标注 version=4"
else
	fail "Shadowrocket Snell 链接未标注 version=4"
fi
_payload=${_snell_link#snell://}
_payload=${_payload%%\?*}
check_eq "chacha20-ietf-poly1305:FIXTURE_SNELL_PSK_DO_NOT_USE@203.0.113.10:62004" \
	"$(b64_decode "$_payload")" "Snell 分享链接载荷使用外部端口与 PSK"
check_true "Shadowrocket VLESS 链接走 443 与 /cf" grep -q 'vless://.*:443?.*path=%2Fcf' "$EXPORT_DIR/shadowrocket.txt"

HY2_ENABLED=yes
export_clients >/dev/null 2>&1
_n=$(grep -c '^    type: snell$' "$EXPORT_DIR/clash.yaml")
_n2=$(grep -c '^    type: hysteria2$' "$EXPORT_DIR/clash.yaml")
_n3=$(grep -c '^    type: vless$' "$EXPORT_DIR/clash.yaml")
check_eq 3 "$((_n + _n2 + _n3))" "启用 UDP 时导出 3 个节点"
check_true "Hysteria2 不使用跳过校验" grep -q '^    skip-cert-verify: false$' "$EXPORT_DIR/clash.yaml"
check_true "Hysteria2 固定证书指纹" grep -q '^    fingerprint: "AA:BB:CC:DD"$' "$EXPORT_DIR/clash.yaml"
check_true "Shadowrocket Hysteria2 链接含 pinSHA256" grep -q 'hysteria2://.*pinSHA256=' "$EXPORT_DIR/shadowrocket.txt"
check_true "pinSHA256 值已做百分号编码" grep -q 'pinSHA256=[^#]*%3D' "$EXPORT_DIR/shadowrocket.txt"
check_false "pinSHA256 值不含未编码的等号" grep -q 'pinSHA256=[^#]*=' "$EXPORT_DIR/shadowrocket.txt"
check_true "手填字段含 base64 指纹" grep -q 'ZmFrZXBpbmJhc2U2NA==' "$EXPORT_DIR/manual-fields.txt"
check_true "手填字段含十六进制指纹" grep -q 'aabbccdd' "$EXPORT_DIR/manual-fields.txt"
check_true "手填字段写明 Cloudflare Service URL" grep -q 'http://127.0.0.1:10001' "$EXPORT_DIR/manual-fields.txt"

if grep -rq 'FIXTURE_TUNNEL_TOKEN_DO_NOT_USE' "$EXPORT_DIR" 2>/dev/null; then
	fail "导出文件中不应出现 token"
else
	pass "导出文件中没有 token"
fi

printf '\n[9] 凭据沿用与显式轮换\n'
state_defaults
SNELL_PSK=KEEP_PSK
HY2_ENABLED=yes
HY2_PASSWORD=KEEP_PW
ROTATE=no
resolve_credentials >/dev/null 2>&1
check_eq KEEP_PSK "$SNELL_PSK" "默认沿用既有 Snell PSK"
check_eq KEEP_PW "$HY2_PASSWORD" "默认沿用既有 Hysteria2 密码"

if command -v openssl >/dev/null 2>&1; then
	ROTATE=yes
	resolve_credentials >/dev/null 2>&1
	if [ "$SNELL_PSK" != KEEP_PSK ] && [ "${#SNELL_PSK}" -eq 64 ]; then
		pass "--rotate 更换 Snell PSK（64 位十六进制）"
	else
		fail "--rotate 未正确更换 Snell PSK"
	fi
	if [ "$HY2_PASSWORD" != KEEP_PW ] && [ "${#HY2_PASSWORD}" -eq 32 ]; then
		pass "--rotate 更换 Hysteria2 密码（32 位十六进制）"
	else
		fail "--rotate 未正确更换 Hysteria2 密码"
	fi
	ROTATE=no
else
	skip "缺少 openssl，跳过凭据轮换测试"
fi

printf '\n[10] token 落盘\n'
TOKEN_NEW='FIXTURE_TOKEN_ABC123'
if write_token_file >/dev/null 2>&1; then pass "token 写入成功"; else fail "token 写入失败"; fi
_size=$(wc -c < "$CF_TOKEN_FILE" | tr -d ' ')
check_eq "${#TOKEN_NEW}" "$_size" "token 文件不含尾部换行"
if [ "$IS_WINDOWS" = yes ]; then
	skip "Windows 下跳过权限位断言"
else
	check_eq 600 "$(file_mode "$CF_TOKEN_FILE")" "token 文件权限 0600"
	check_eq 700 "$(file_mode "$CF_DIR")" "token 目录权限 0700"
fi
if [ "$IS_WINDOWS" = yes ]; then
	skip "Windows 下跳过 token 权限识别断言"
else
	check_true "合规 token 文件可被识别" token_file_ok
	chmod 644 "$CF_TOKEN_FILE"
	check_false "权限不合规的 token 文件不被复用" token_file_ok
fi
TOKEN_NEW=''

printf '\n[11] 既有配置审阅\n'
if command -v jq >/dev/null 2>&1; then
	# 夹具里的证书路径是生产默认值；测试用的 BASE_DIR 不同，这里显式对齐后再审阅
	_cert=$CERT_FILE
	_key=$KEY_FILE
	CERT_FILE=/root/sing-box/conf/tls-cert.pem
	KEY_FILE=/root/sing-box/conf/tls-key.pem

	if classify_config "$TESTS_DIR/fixtures/seller-sb6-config.json" >/dev/null 2>&1; then
		pass "卖家五入站配置可被识别"
	else
		fail "卖家五入站配置未被识别：$MIGRATION_UNKNOWN"
	fi
	check_eq seller "$MIGRATION_KIND" "识别为卖家配置"
	check_true "计划停用 REALITY 入站" printf '%s' "$MIGRATION_DISABLED" | grep -q 'vless+reality'
	check_true "计划停用 TUIC 入站" printf '%s' "$MIGRATION_DISABLED" | grep -q 'tuic'
	check_true "计划停用 Snell v6 入站" printf '%s' "$MIGRATION_DISABLED" | grep -q 'snell v6'
	check_eq FIXTURE_SNELL_V5_PSK_DO_NOT_USE "$DISCOVERED_SNELL_PSK" "沿用 Snell v5 的 PSK"
	check_eq FIXTURE_HY2_PASSWORD_DO_NOT_USE "$DISCOVERED_HY2_PASSWORD" "沿用 Hysteria2 密码"
	check_eq hy2.example.com "$DISCOVERED_HY2_SNI" "沿用 Hysteria2 SNI"
	if printf '%s' "$MIGRATION_NOTES" | grep -q '0.0.0.0'; then
		pass "监听地址变更被明确告知"
	else
		fail "监听地址变更未被告知"
	fi

	classify_config "$TESTS_DIR/fixtures/legacy-with-vless-ws.json" >/dev/null 2>&1
	check_eq 33333333-3333-4333-8333-333333333333 "$DISCOVERED_UUID" "UUID 取自 VLESS WS 入站"
	check_true "REALITY 入站被列入停用" printf '%s' "$MIGRATION_DISABLED" | grep -q 'vless+reality'

	if classify_config "$TESTS_DIR/fixtures/unknown-inbound.json" >/dev/null 2>&1; then
		fail "未知入站应导致中止"
	else
		pass "未知入站导致中止"
	fi
	if [ -n "$MIGRATION_UNKNOWN" ]; then pass "未知入站给出原因"; else fail "未知入站未给出原因"; fi

	if classify_config "$TESTS_DIR/fixtures/custom-outbound-and-rules.json" >/dev/null 2>&1; then
		fail "自定义出站或路由规则应导致中止"
	else
		pass "自定义出站或路由规则导致中止"
	fi

	# 多同类入站、多用户、自定义字段必须中止，不能静默只保留第一个凭据
	if classify_config "$TESTS_DIR/fixtures/two-snell-v5.json" >/dev/null 2>&1; then
		fail "多个 Snell v5 入站应导致中止"
	else
		pass "多个 Snell v5 入站导致中止"
	fi
	if printf '%s' "$MIGRATION_UNKNOWN" | grep -q 'Snell v5'; then
		pass "多同类入站给出原因"
	else
		fail "多同类入站未给出原因：$MIGRATION_UNKNOWN"
	fi

	if classify_config "$TESTS_DIR/fixtures/hy2-two-users.json" >/dev/null 2>&1; then
		fail "多用户 Hysteria2 应导致中止"
	else
		pass "多用户 Hysteria2 导致中止"
	fi
	if printf '%s' "$MIGRATION_UNKNOWN" | grep -q '用户'; then
		pass "多用户入站给出原因"
	else
		fail "多用户入站未给出原因：$MIGRATION_UNKNOWN"
	fi

	if classify_config "$TESTS_DIR/fixtures/snell-custom-fields.json" >/dev/null 2>&1; then
		fail "自定义字段应导致中止"
	else
		pass "自定义字段导致中止"
	fi
	if printf '%s' "$MIGRATION_UNKNOWN" | grep -q 'network'; then
		pass "自定义字段名被列出"
	else
		fail "自定义字段名未被列出：$MIGRATION_UNKNOWN"
	fi

	CERT_FILE=$_cert
	KEY_FILE=$_key
else
	skip "缺少 jq，跳过既有配置审阅测试（Alpine 上可用 apk add jq 后重跑）"
fi

printf '\n[12] Connector 注册判定（只采信本次启动后的记录）\n'
if date -u -d '@0' '+%Y-%m-%dT%H:%M:%SZ' >/dev/null 2>&1; then
	_cflog=$CF_LOG
	CF_LOG="$TMP/cf-connector.log"
	SHLII_CONNECTOR_TIMEOUT=2
	_old=$(date -u -d "@$(( $(date +%s) - 7200 ))" '+%Y-%m-%dT%H:%M:%SZ')

	printf '%s INF Registered tunnel connection protocol=http2\n' "$_old" > "$CF_LOG"
	record_log_offset
	if check_connector >/dev/null 2>&1; then
		fail "旧日志中的注册记录不应判定为成功"
	else
		pass "旧日志中的注册记录不会被判定为成功"
	fi

	printf '%s INF Starting tunnel\n' "$_old" > "$CF_LOG"
	record_log_offset
	printf '%s INF Registered tunnel connection protocol=http2\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >> "$CF_LOG"
	if check_connector >/dev/null 2>&1; then
		pass "本次启动后的注册记录判定为成功"
	else
		fail "本次启动后的注册记录未被识别（状态 $CONNECTOR_STATE）"
	fi
	check_eq registered-http2 "$CONNECTOR_STATE" "识别出 http2 协议"

	printf '%s ERR Unauthorized\n' "$_old" > "$CF_LOG"
	record_log_offset
	printf '%s INF Starting tunnel\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >> "$CF_LOG"
	check_connector >/dev/null 2>&1
	check_eq retrying "$CONNECTOR_STATE" "旧鉴权失败不会触发 auth_failed"

	printf '%s INF Starting tunnel\n' "$_old" > "$CF_LOG"
	record_log_offset
	printf '%s ERR Unauthorized\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" >> "$CF_LOG"
	check_connector >/dev/null 2>&1
	check_eq auth_failed "$CONNECTOR_STATE" "本次鉴权失败识别为 auth_failed"

	printf '%s INF Starting tunnel\n' "$_old" > "$CF_LOG"
	record_log_offset
	printf 'INF Registered tunnel connection protocol=http2\n' >> "$CF_LOG"
	check_connector >/dev/null 2>&1
	check_eq unverified "$CONNECTOR_STATE" "没有时间戳的记录不判定为成功"

	# 日志被截断或轮转导致字节偏移失效时，旧记录同样不能算作本次成功
	printf '%s INF Registered tunnel connection protocol=http2\n' "$_old" > "$CF_LOG"
	CF_LOG_OFFSET=999999
	CONNECTOR_START_EPOCH=$(date +%s)
	check_connector >/dev/null 2>&1
	check_eq unverified "$CONNECTOR_STATE" "偏移失效后旧记录不判定为成功"

	CF_LOG=$_cflog
else
	skip "当前 date 不支持 -d @epoch，跳过 Connector 时间戳测试"
fi

printf '\n[13] 进程匹配（/proc + 实际二进制路径，不只靠进程名）\n'
# Windows 上无法创建符号链接，用 exe.target + readlink 替身模拟 /proc/<pid>/exe
_shimbin=$TMP/shimbin
mkdir -p "$_shimbin"
cat > "$_shimbin/readlink" <<'SHIM_EOF'
#!/bin/sh
_a=''
for _x in "$@"; do _a=$_x; done
case "$_a" in
*/exe)
	_d=${_a%/exe}
	if [ -f "$_d/exe.target" ]; then
		cat "$_d/exe.target"
		exit 0
	fi
	exit 1
	;;
esac
exit 1
SHIM_EOF
chmod +x "$_shimbin/readlink"

_proc=$TMP/fakeproc
rm -rf "$_proc"
mkdir -p "$_proc/1001" "$_proc/1002" "$_proc/1003" "$_proc/1004" "$_proc/1005" "$_proc/self"
printf 'sing-box\n' > "$_proc/1001/comm"
printf 'nginx\n' > "$_proc/1002/comm"
printf 'sing-box\n' > "$_proc/1003/comm"
printf 'sing-box-old\n' > "$_proc/1004/comm"
printf 'whatever\n' > "$_proc/1005/comm"
printf '%s (deleted)' "$BIN_PATH" > "$_proc/1004/exe.target"
printf '%s' "$BIN_PATH" > "$_proc/1005/exe.target"
PROC_DIR=$_proc

_pids=$(PATH="$_shimbin:$PATH"; proc_pids sing-box "$BIN_PATH" | tr '\n' ' ')
_pids=${_pids% }
check_eq "1001 1003 1004 1005" "$_pids" "按 /proc 的 comm 与 exe 路径合并匹配 PID"

_names=$(PATH="$_shimbin:$PATH"; proc_pids sing-box | tr '\n' ' ')
_names=${_names% }
check_eq "1001 1003" "$_names" "不传二进制路径时只按 comm 匹配"

check_eq 1002 "$(PATH="$_shimbin:$PATH"; proc_pids nginx | tr '\n' ' ' | sed 's/ *$//')" "按名称匹配其他进程"
check_eq '' "$(PATH="$_shimbin:$PATH"; proc_pids no-such-proc | tr -d '\n')" "无匹配时返回空"
check_eq 1001 "$(PATH="$_shimbin:$PATH"; proc_pid sing-box "$BIN_PATH")" "proc_pid 返回首个匹配 PID"

_pids2=$(PATH="$_shimbin:$PATH"; proc_pids sing-box "$TMP/other-binary" | tr '\n' ' ')
_pids2=${_pids2% }
check_eq "1001 1003" "$_pids2" "exe 路径不匹配时仍按 comm 匹配"
PROC_DIR=$SHLII_PROC_DIR

printf '\n[14] 回环 WebSocket 自检（HTTP 状态码与 curl 退出码分离）\n'
_fakebin=$TMP/fakebin
mkdir -p "$_fakebin"
cat > "$_fakebin/curl" <<'CURL_EOF'
#!/bin/sh
_url=''
for _x in "$@"; do _url=$_x; done
case "$_url" in
*"/cf")
	printf '%s' "${FAKE_CF_CODE-101}"
	exit "${FAKE_CF_RC-28}"
	;;
*)
	printf '%s' "${FAKE_OTHER_CODE-404}"
	exit "${FAKE_OTHER_RC-0}"
	;;
esac
CURL_EOF
chmod +x "$_fakebin/curl"

ws_run() {
	(
		PATH="$_fakebin:$PATH"
		CF_ENABLED=$1
		CF_HOSTNAME=edge.example.com
		export FAKE_CF_CODE FAKE_CF_RC FAKE_OTHER_CODE FAKE_OTHER_RC
		verify_loopback_ws
	) >/dev/null 2>&1
}

FAKE_CF_CODE=101
FAKE_CF_RC=28
FAKE_OTHER_CODE=404
FAKE_OTHER_RC=0
check_true "curl 返回 101 且退出码 28 时判定握手成功" ws_run yes

FAKE_CF_RC=0
check_true "curl 返回 101 且退出码 0 时判定握手成功" ws_run yes

FAKE_CF_CODE=404
FAKE_CF_RC=0
check_false "非 101 状态码判定失败" ws_run yes

FAKE_CF_CODE=''
FAKE_CF_RC=7
check_false "无输出且连接失败时判定失败" ws_run yes

FAKE_CF_CODE=101
FAKE_CF_RC=28
FAKE_OTHER_CODE=101
check_false "非 /cf 路径也返回 101 时判定失败" ws_run yes

FAKE_CF_CODE=404
FAKE_CF_RC=0
FAKE_OTHER_CODE=404
check_true "Cloudflare 未启用时跳过回环检查" ws_run no

if grep -q "printf '000'" "$REPO_DIR/lib/verify.sh"; then
	fail "verify.sh 不应再把 curl 退出码与状态码拼接到同一个输出里"
else
	pass "verify.sh 已分离状态码与 curl 退出码"
fi

printf '\n[15] 监听归属与启动就绪重试\n'
SHLII_READY_RETRIES=1
SHLII_READY_DELAY=0
TCP_IN=60004
HY2_ENABLED=no
CF_ENABLED=no
PREV_HY2_ENABLED=no
PREV_CF_ENABLED=no
DISABLED_PORTS=''
_FAKE_PIDS=''
_FAKE_TABLE=''

run_listener_check() {
	(
		proc_pids() { [ -n "$_FAKE_PIDS" ] && printf '%s\n' "$_FAKE_PIDS"; return 0; }
		listen_table() { printf '%s\n' "$_FAKE_TABLE"; }
		service_running() { return 0; }
		verify_listeners
	) >/dev/null 2>&1
}

_FAKE_PIDS=4242
_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=4242,fd=6))'
check_true "监听归属匹配本进程 PID 时通过" run_listener_check

_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=9999,fd=6))'
check_false "监听归属其他 PID 时不通过" run_listener_check

_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=42421,fd=6))'
check_false "pid=42421 不会被 pid=4242 前缀误判为同一进程" run_listener_check

_FAKE_PIDS=''
_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=4242,fd=6))'
check_false "找不到 sing-box 进程时不通过" run_listener_check

# 启动就绪：前几次还没有进程，随后出现，应在有限次数内重试成功
SHLII_READY_RETRIES=3
_cnt=$TMP/retry.count
printf '0' > "$_cnt"
_FAKE_PIDS=4242
_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=4242,fd=6))'
(
	proc_pids() {
		_n=$(cat "$_cnt" 2>/dev/null || printf 0)
		_n=$((_n + 1))
		printf '%s' "$_n" > "$_cnt"
		if [ "$_n" -lt 2 ]; then return 0; fi
		printf '4242\n'
	}
	listen_table() { printf '%s\n' "$_FAKE_TABLE"; }
	service_running() { return 0; }
	verify_listeners
) >/dev/null 2>&1
if [ "$(cat "$_cnt")" -ge 2 ]; then
	pass "进程稍后就绪时在重试次数内通过（尝试 $(cat "$_cnt") 次）"
else
	fail "未按预期重试（尝试 $(cat "$_cnt") 次）"
fi
SHLII_READY_RETRIES=1

printf '\n[16] Cloudflare 开关\n'
state_defaults
TCP_IN=60004
TCP_OUT=62004
UDP_IN=60002
UDP_OUT=62002
PUBLIC_ADDR=203.0.113.10
NODE_PREFIX=demo
CF_HOSTNAME=edge.example.com
VLESS_UUID=00000000-0000-4000-8000-000000000000
SNELL_PSK=FIXTURE_SNELL_PSK_DO_NOT_USE
HY2_PASSWORD=FIXTURE_HY2_PASSWORD_DO_NOT_USE
HY2_SNI=hy2.example.com
HY2_ENABLED=no
CF_ENABLED=no

render_config "$TMP/config-no-cf.json" >/dev/null 2>&1
_rc=0
json_valid "$TMP/config-no-cf.json" || _rc=$?
if [ "$_rc" = 2 ]; then
	skip "缺少 node 与 jq，跳过 JSON 结构校验"
elif [ "$_rc" = 0 ]; then
	pass "未启用 Cloudflare 时生成的配置是合法 JSON"
else
	fail "未启用 Cloudflare 时生成的配置不是合法 JSON"
fi
check_true "未启用 Cloudflare 时仍包含 Snell 入站" grep -q '"type": "snell"' "$TMP/config-no-cf.json"
check_false "未启用 Cloudflare 时不生成 VLESS WS 入站" grep -q '"type": "vless"' "$TMP/config-no-cf.json"

HY2_ENABLED=yes
render_config "$TMP/config-no-cf-udp.json" >/dev/null 2>&1
_rc=0
json_valid "$TMP/config-no-cf-udp.json" || _rc=$?
if [ "$_rc" = 2 ]; then
	skip "缺少 node 与 jq，跳过 JSON 结构校验"
elif [ "$_rc" = 0 ]; then
	pass "未启用 Cloudflare 且启用 UDP 时配置仍是合法 JSON"
else
	fail "未启用 Cloudflare 且启用 UDP 时配置不是合法 JSON"
fi
check_true "未启用 Cloudflare 且启用 UDP 时包含 Hysteria2 入站" grep -q '"type": "hysteria2"' "$TMP/config-no-cf-udp.json"
check_false "未启用 Cloudflare 且启用 UDP 时仍无 VLESS WS 入站" grep -q '"type": "vless"' "$TMP/config-no-cf-udp.json"

HY2_ENABLED=no
export_clients >/dev/null 2>&1
check_false "未启用 Cloudflare 时不导出 VLESS 节点" grep -q 'type: vless' "$EXPORT_DIR/clash.yaml"
check_false "未启用 Cloudflare 时不导出 vless 链接" grep -q 'vless://' "$EXPORT_DIR/shadowrocket.txt"
check_eq 1 "$(export_node_count)" "未启用 Hysteria2 与 Cloudflare 时导出 1 个节点"
check_true "手填字段写明未启用 Cloudflare" grep -q '未启用 Cloudflare' "$EXPORT_DIR/manual-fields.txt"

HY2_ENABLED=yes
export_clients >/dev/null 2>&1
check_eq 2 "$(export_node_count)" "未启用 Cloudflare 且启用 UDP 时导出 2 个节点"

CF_ENABLED=no
state_save >/dev/null 2>&1
CF_ENABLED=yes
state_load
check_eq no "$CF_ENABLED" "managed.env 记录并恢复 CF_ENABLED=no"
check_eq no "$PREV_CF_ENABLED" "记录上一轮的 CF_ENABLED"
CF_ENABLED=yes
state_save >/dev/null 2>&1

if grep -q '是否启用 Cloudflare Tunnel' "$REPO_DIR/deploy.sh"; then
	pass "deploy.sh 提供 Cloudflare 启用选项"
else
	fail "deploy.sh 缺少 Cloudflare 启用选项"
fi
if grep -q 'disable_cloudflared' "$REPO_DIR/deploy.sh"; then
	pass "deploy.sh 在关闭时移除既有 cloudflared 服务"
else
	fail "deploy.sh 未处理关闭 Cloudflare 的清理"
fi

printf '\n[17] Cloudflare 优选 IP 导出\n'
state_defaults
TCP_IN=60004
TCP_OUT=60002
PUBLIC_ADDR=203.0.113.10
NODE_PREFIX=au
CF_HOSTNAME=au.kaiyu.shop
VLESS_UUID=00000000-0000-4000-8000-000000000000
SNELL_PSK=FIXTURE_SNELL_PSK_DO_NOT_USE
HY2_ENABLED=no
CF_ENABLED=yes

# 仓库自带的默认列表：10 个 IP，按最后一段命名
CF_IPS_FILE=$REPO_DIR/cf-ips.txt
cf_export_reset
check_true "默认优选 IP 列表可载入" load_default_cf_ips
CF_EXPORT_MODE=default
check_eq 10 "$(cf_node_count)" "默认列表共 10 个 IP"
check_eq 11 "$(export_node_count)" "Snell + 10 个 CF 节点共 11 个"
check_true "节点名取 IP 最后一段" sh -c 'printf "%s\n" "$1" | grep -qx "au-cf-95 172.64.52.95"' sh "$(cf_node_records)"
check_true "其余 IP 也各自成节点" sh -c 'printf "%s\n" "$1" | grep -qx "au-cf-34 108.162.194.34"' sh "$(cf_node_records)"

export_clients >/dev/null 2>&1
check_eq 10 "$(grep -c '^    type: vless$' "$EXPORT_DIR/clash.yaml")" "clash 生成 10 个 VLESS 节点"
check_eq 10 "$(grep -c '^    server: "172.64.52.95"$\|^    server: "108.162.198.242"$\|^    server: "108.162.198.208"$\|^    server: "108.162.198.116"$\|^    server: "108.162.198.25"$\|^    server: "108.162.198.218"$\|^    server: "108.162.198.97"$\|^    server: "108.162.198.96"$\|^    server: "173.245.58.33"$\|^    server: "108.162.194.34"$' "$EXPORT_DIR/clash.yaml")" "clash 的 server 全部是优选 IP"
check_eq 10 "$(grep -c '^    servername: "au.kaiyu.shop"$' "$EXPORT_DIR/clash.yaml")" "servername 全部是当前 Cloudflare 域名"
check_eq 10 "$(grep -c '^        Host: "au.kaiyu.shop"$' "$EXPORT_DIR/clash.yaml")" "WS Host 全部是当前 Cloudflare 域名"
check_eq 10 "$(grep -c '^    port: 443$' "$EXPORT_DIR/clash.yaml")" "端口全部为 443"
check_eq 10 "$(grep -c '^      path: /cf$' "$EXPORT_DIR/clash.yaml")" "路径全部为 /cf"
check_false "优选 IP 节点不跳过证书校验" grep -q 'skip-cert-verify: true' "$EXPORT_DIR/clash.yaml"
check_eq 11 "$(sed -n '/proxy-groups:/,/^rules:/p' "$EXPORT_DIR/clash.yaml" | grep -c '^      - ')" "PROXY 组包含全部 11 个节点"
check_true "PROXY 组含优选 IP 节点" grep -q '^      - au-cf-95$' "$EXPORT_DIR/clash.yaml"
check_eq 10 "$(grep -c '^vless://' "$EXPORT_DIR/shadowrocket.txt")" "Shadowrocket 生成 10 条 VLESS 链接"
check_true "Shadowrocket 链接用优选 IP 作地址" grep -q '^vless://.*@172.64.52.95:443?' "$EXPORT_DIR/shadowrocket.txt"
check_true "Shadowrocket 链接的 SNI 与 Host 为域名" grep -q 'sni=au.kaiyu.shop&type=ws&host=au.kaiyu.shop&path=%2Fcf#au-cf-95' "$EXPORT_DIR/shadowrocket.txt"
check_true "手填字段列出优选 IP 节点" grep -q 'au-cf-242 → 108.162.198.242' "$EXPORT_DIR/manual-fields.txt"
check_true "手填字段标注导出模式" grep -q '导出模式：默认优选 IP' "$EXPORT_DIR/manual-fields.txt"
check_true "完成摘要标注导出模式" sh -c 'printf "%s\n" "$1" | grep -q "默认优选 IP"' sh "$(print_export_summary)"

# 自定义列表：注释、空行、空白、重复与非法条目
_ips=$TMP/cf-ips-custom.txt
printf '# 注释\n\n  1.2.3.4  \n1.2.3.4\n999.1.1.1\n1.2.3\n5.6.7.8 # 行尾注释\n' > "$_ips"
CF_IPS_FILE=$_ips
cf_export_reset
check_true "自定义列表可载入" load_default_cf_ips
check_eq 2 "$(cf_node_count)" "跳过注释、空行、重复与非法后剩 2 个"
check_true "非法 IP 被跳过" sh -c 'printf "%s\n" "$1" | grep -qv "999.1.1.1"' sh "$(cf_node_records)"
check_true "重复 IP 只保留一个" sh -c 'printf "%s\n" "$1" | grep -c "1.2.3.4" | grep -qx 1' sh "$(cf_node_records)"

# 最后一段相同时追加序号，避免节点重名
_ips2=$TMP/cf-ips-collide.txt
printf '10.0.0.95\n10.0.1.95\n10.0.2.95\n' > "$_ips2"
CF_IPS_FILE=$_ips2
cf_export_reset
load_default_cf_ips >/dev/null 2>&1
check_eq 3 "$(cf_node_count)" "最后一段相同的三个 IP 都保留"
check_true "重名节点追加序号" sh -c 'printf "%s\n" "$1" | grep -qx "au-cf-95-2 10.0.1.95"' sh "$(cf_node_records)"

# 列表缺失：返回失败，由调用方回退为仅原始域名
CF_IPS_FILE=$TMP/no-such-cf-ips.txt
cf_export_reset
check_false "列表缺失时载入失败" load_default_cf_ips

# 仅原始域名模式
cf_export_reset
CF_EXPORT_MODE=domain
check_eq 1 "$(cf_node_count)" "仅原始域名模式只有 1 个 CF 节点"
check_true "仅原始域名模式用域名作 server" sh -c 'printf "%s\n" "$1" | grep -qx "au-cf au.kaiyu.shop"' sh "$(cf_node_records)"
export_clients >/dev/null 2>&1
check_eq 1 "$(grep -c '^    type: vless$' "$EXPORT_DIR/clash.yaml")" "仅原始域名模式导出 1 个 VLESS 节点"
check_true "仅原始域名模式 server 为域名" grep -q '^    server: "au.kaiyu.shop"$' "$EXPORT_DIR/clash.yaml"

# 手动输入：逐行读取，去重并拒绝非法值
cf_export_reset
ask_manual_cf_ips >/dev/null 2>&1 <<'EOF'
1.2.3.4
1.2.3.4
not-an-ip

EOF
CF_EXPORT_MODE=manual
check_eq 1 "$(cf_node_count)" "手动输入去重并拒绝非法值后剩 1 个"
check_true "手动输入的节点按最后一段命名" sh -c 'printf "%s\n" "$1" | grep -qx "au-cf-4 1.2.3.4"' sh "$(cf_node_records)"

# --export-only：不重装、不重启服务、不更换凭据
check_false "--export-only 不能与 --rotate 同用" sh "$REPO_DIR/deploy.sh" --export-only --rotate
check_true "--help 说明 --export-only" sh -c 'sh "$0" --help | grep -q -- --export-only' "$REPO_DIR/deploy.sh"
if [ "$(id -u)" -ne 0 ]; then
	check_false "非 root 执行 --export-only 被拒绝" sh "$REPO_DIR/deploy.sh" --export-only
else
	skip "当前以 root 运行，跳过 --export-only 的非 root 拒绝断言"
fi

CF_IPS_FILE=$SHLII_CF_IPS_FILE
cf_export_reset

printf '\n[18] Alpine 版本闸门\n'
_rel=$TMP/alpine-release
_version_check() {
	sh -c '. "$0/lib/common.sh"; . "$0/lib/preflight.sh"; ALPINE_RELEASE_FILE="$1"; check_alpine_version' \
		"$REPO_DIR" "$_rel" >/dev/null 2>&1
}

printf '3.23.4\n' > "$_rel"
check_true "Alpine 3.23.x 通过预检" _version_check
printf '3.21.3\n' > "$_rel"
check_true "Alpine 3.21.x 通过预检" _version_check
printf '3.22.1\n' > "$_rel"
check_false "Alpine 3.22.x 被拒绝" _version_check
printf '3.20.6\n' > "$_rel"
check_false "Alpine 3.20.x 被拒绝" _version_check
rm -f "$_rel"
check_false "缺少 alpine-release 时中止" _version_check

printf '\n[19] 仓库自检\n'
if grep -rn 'set -x' "$REPO_DIR/deploy.sh" "$REPO_DIR/lib" "$REPO_DIR/openrc" >/dev/null 2>&1; then
	fail "脚本不应开启 set -x（会泄露凭据）"
else
	pass "脚本未开启 set -x"
fi
if grep -rn 'skip-cert-verify: true' "$REPO_DIR/deploy.sh" "$REPO_DIR/lib" "$REPO_DIR/openrc" >/dev/null 2>&1; then
	fail "不应出现仅跳过校验的导出"
else
	pass "没有仅跳过校验的导出"
fi
if grep -rq 'FIXTURE_TUNNEL_TOKEN_DO_NOT_USE' "$REPO_DIR/deploy.sh" "$REPO_DIR/lib" "$REPO_DIR/openrc" 2>/dev/null; then
	fail "脚本中不应硬编码 token"
else
	pass "脚本中没有硬编码 token"
fi

_out=$(sh "$REPO_DIR/deploy.sh" --version 2>/dev/null)
check_eq "$SHLII_VERSION" "$_out" "--version 输出脚本版本"
if sh "$REPO_DIR/deploy.sh" --help >/dev/null 2>&1; then pass "--help 正常退出"; else fail "--help 退出异常"; fi
if sh "$REPO_DIR/deploy.sh" --bogus >/dev/null 2>&1; then fail "未知参数应被拒绝"; else pass "未知参数被拒绝"; fi

printf '\n[20] VLESS REALITY（可选入站）\n'
check_true "REALITY 密钥格式合法（43 字符 base64url）" valid_reality_key abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ
check_false "REALITY 密钥过短非法" valid_reality_key abc
check_false "REALITY 密钥含非法字符非法" valid_reality_key 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOP+'
check_true "short_id 合法" valid_short_id 0123abcd
check_false "short_id 奇数位非法" valid_short_id 0123abc
check_false "short_id 超长非法" valid_short_id 0123456789abcdef01
check_false "short_id 非十六进制非法" valid_short_id xyz
check_true "默认 SNI www.npmjs.com 合法" valid_fqdn www.npmjs.com
check_false "SNI 单标签非法" valid_fqdn npmjs
check_false "SNI 含下划线非法" valid_fqdn www_npmjs.com

printf '60004\n60003\n' > "$TMP/in_rport1"
ask_port "REALITY 内部端口" '' 1 tcp "10001 60004" 0 < "$TMP/in_rport1" >/dev/null 2>&1
check_eq 60003 "$REPLY_VALUE" "REALITY 内部端口不得与 Snell 内部端口冲突"
printf '62004\n62003\n' > "$TMP/in_rport2"
ask_port "REALITY 外部端口" '' 1 tcp "62004" 0 < "$TMP/in_rport2" >/dev/null 2>&1
check_eq 62003 "$REPLY_VALUE" "REALITY 外部端口不得与 Snell 外部端口冲突"

# 状态往返
state_defaults
REALITY_ENABLED=yes
REALITY_IN=60003
REALITY_OUT=62003
REALITY_SNI=www.npmjs.com
REALITY_UUID=44444444-4444-4444-8444-444444444444
REALITY_PRIVATE_KEY=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ
REALITY_PUBLIC_KEY=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq
REALITY_SHORT_ID=0123abcd
state_save >/dev/null 2>&1
state_defaults
state_load
check_eq yes "$REALITY_ENABLED" "状态回读 REALITY_ENABLED"
check_eq 60003 "$REALITY_IN" "状态回读 REALITY_IN"
check_eq 62003 "$REALITY_OUT" "状态回读 REALITY_OUT"
check_eq www.npmjs.com "$REALITY_SNI" "状态回读 REALITY_SNI"
check_eq 44444444-4444-4444-8444-444444444444 "$REALITY_UUID" "状态回读 REALITY_UUID"
check_eq abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ "$REALITY_PRIVATE_KEY" "状态回读 REALITY_PRIVATE_KEY"
check_eq ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq "$REALITY_PUBLIC_KEY" "状态回读 REALITY_PUBLIC_KEY"
check_eq 0123abcd "$REALITY_SHORT_ID" "状态回读 REALITY_SHORT_ID"
check_eq yes "$PREV_REALITY_ENABLED" "记录上一轮的 REALITY_ENABLED"
check_eq 60003 "$PREV_REALITY_IN" "记录上一轮的 REALITY_IN"

# 配置生成：开 / 关
state_defaults
TCP_IN=60004
TCP_OUT=62004
PUBLIC_ADDR=203.0.113.10
NODE_PREFIX=demo
CF_HOSTNAME=edge.example.com
VLESS_UUID=00000000-0000-4000-8000-000000000000
SNELL_PSK=FIXTURE_SNELL_PSK_DO_NOT_USE
HY2_ENABLED=no
CF_ENABLED=no
REALITY_ENABLED=no
render_config "$TMP/config-no-reality.json" >/dev/null 2>&1
check_false "未启用时不生成 REALITY 入站" grep -q 'reality-in' "$TMP/config-no-reality.json"

REALITY_ENABLED=yes
REALITY_IN=60003
REALITY_OUT=62003
REALITY_SNI=www.npmjs.com
REALITY_UUID=44444444-4444-4444-8444-444444444444
REALITY_PRIVATE_KEY=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ
REALITY_PUBLIC_KEY=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq
REALITY_SHORT_ID=0123abcd
render_config "$TMP/config-reality.json" >/dev/null 2>&1
_rc=0
json_valid "$TMP/config-reality.json" || _rc=$?
if [ "$_rc" = 2 ]; then
	skip "缺少 node 与 jq，跳过 JSON 结构校验"
elif [ "$_rc" = 0 ]; then
	pass "启用 REALITY 时生成的配置是合法 JSON"
else
	fail "启用 REALITY 时生成的配置不是合法 JSON"
fi
if command -v jq >/dev/null 2>&1; then
	check_eq reality-in "$(jq -r 'first(.inbounds[] | select(.tls.reality.enabled == true) | .tag)' "$TMP/config-reality.json")" "REALITY 入站 tag 为 reality-in"
	check_eq 60003 "$(jq -r 'first(.inbounds[] | select(.tag == "reality-in") | .listen_port)' "$TMP/config-reality.json")" "REALITY 入站监听内部端口"
	check_eq xtls-rprx-vision "$(jq -r 'first(.inbounds[] | select(.tag == "reality-in") | .users[0].flow)' "$TMP/config-reality.json")" "REALITY 用户 flow 为 xtls-rprx-vision"
	check_eq www.npmjs.com "$(jq -r 'first(.inbounds[] | select(.tag == "reality-in") | .tls.server_name)' "$TMP/config-reality.json")" "REALITY server_name 为 SNI"
	check_eq www.npmjs.com "$(jq -r 'first(.inbounds[] | select(.tag == "reality-in") | .tls.reality.handshake.server)' "$TMP/config-reality.json")" "REALITY handshake server 为 SNI"
	check_eq 443 "$(jq -r 'first(.inbounds[] | select(.tag == "reality-in") | .tls.reality.handshake.server_port)' "$TMP/config-reality.json")" "REALITY handshake 端口为 443"
	check_eq 0123abcd "$(jq -r 'first(.inbounds[] | select(.tag == "reality-in") | .tls.reality.short_id[0])' "$TMP/config-reality.json")" "REALITY short_id 写入配置"
	check_false "REALITY 公钥不写入服务端配置" grep -q 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq' "$TMP/config-reality.json"
fi

# 客户端导出：开 / 关
cf_export_reset
export_clients >/dev/null 2>&1
check_eq 2 "$(export_node_count)" "仅 Snell + REALITY 时导出 2 个节点"
check_true "clash 含 REALITY 节点" grep -q '^  - name: "demo-reality"$' "$EXPORT_DIR/clash.yaml"
check_true "clash REALITY 使用外部端口" grep -q '^    port: 62003$' "$EXPORT_DIR/clash.yaml"
check_true "clash REALITY flow" grep -q '^    flow: xtls-rprx-vision$' "$EXPORT_DIR/clash.yaml"
check_true "clash REALITY servername" grep -q '^    servername: "www.npmjs.com"$' "$EXPORT_DIR/clash.yaml"
check_true "clash REALITY 公钥" grep -q '^      public-key: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq"$' "$EXPORT_DIR/clash.yaml"
check_true "clash REALITY short-id" grep -q '^      short-id: "0123abcd"$' "$EXPORT_DIR/clash.yaml"
check_true "PROXY 组含 REALITY 节点" grep -q '^      - demo-reality$' "$EXPORT_DIR/clash.yaml"
check_true "Shadowrocket REALITY 链接" grep -q '^vless://44444444-4444-4444-8444-444444444444@203.0.113.10:62003?encryption=none&security=reality&sni=www.npmjs.com&pbk=ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopq&sid=0123abcd&fp=chrome&flow=xtls-rprx-vision&type=tcp#demo-reality$' "$EXPORT_DIR/shadowrocket.txt"
check_true "手填字段含 REALITY 段" grep -q '^\[VLESS REALITY\]$' "$EXPORT_DIR/manual-fields.txt"
check_false "导出文件不含 REALITY 私钥" grep -rq 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ' "$EXPORT_DIR"

REALITY_ENABLED=no
export_clients >/dev/null 2>&1
check_eq 1 "$(export_node_count)" "关闭 REALITY 后导出 1 个节点"
check_false "关闭 REALITY 后不导出其节点" grep -q 'demo-reality' "$EXPORT_DIR/clash.yaml"
check_false "关闭 REALITY 后不导出其链接" grep -q 'security=reality' "$EXPORT_DIR/shadowrocket.txt"

# --export-only 路径：只靠 managed.env 重新生成 REALITY 节点
REALITY_ENABLED=yes
state_save >/dev/null 2>&1
state_defaults
state_load
cf_export_reset
export_clients >/dev/null 2>&1
check_true "--export-only 状态可重新生成 REALITY 节点" grep -q '^  - name: "demo-reality"$' "$EXPORT_DIR/clash.yaml"
if grep -q 'REALITY_SNI' "$REPO_DIR/deploy.sh"; then
	pass "deploy.sh 的 --export-only 校验 REALITY 字段"
else
	fail "deploy.sh 未校验 REALITY 字段"
fi

# 凭据：沿用 / 接管 / 轮换
if command -v openssl >/dev/null 2>&1; then
	state_defaults
	SNELL_PSK=KEEP_PSK
	HY2_ENABLED=no
	REALITY_ENABLED=yes
	REALITY_UUID=44444444-4444-4444-8444-444444444444
	gen_reality_keypair
	_keep_priv=$REALITY_PRIVATE_KEY
	_keep_pub=$REALITY_PUBLIC_KEY
	REALITY_SHORT_ID=0123abcd
	ROTATE=no
	DISCOVERED_REALITY_UUID=''
	DISCOVERED_REALITY_PRIVATE_KEY=''
	DISCOVERED_REALITY_SHORT_ID=''
	resolve_credentials >/dev/null 2>&1
	check_eq "$_keep_priv" "$REALITY_PRIVATE_KEY" "默认沿用既有 REALITY 私钥"
	check_eq "$_keep_pub" "$REALITY_PUBLIC_KEY" "默认沿用既有 REALITY 公钥"
	check_eq "$_keep_pub" "$(reality_public_from_private "$_keep_priv")" "可由私钥推导公钥"

	# 接管既有入站：只有私钥时推导公钥
	REALITY_UUID=''
	REALITY_PRIVATE_KEY=''
	REALITY_PUBLIC_KEY=''
	REALITY_SHORT_ID=''
	DISCOVERED_REALITY_UUID=44444444-4444-4444-8444-444444444444
	DISCOVERED_REALITY_PRIVATE_KEY=$_keep_priv
	DISCOVERED_REALITY_SHORT_ID=89abcdef
	resolve_credentials >/dev/null 2>&1
	check_eq 44444444-4444-4444-8444-444444444444 "$REALITY_UUID" "接管既有 REALITY UUID"
	check_eq "$_keep_priv" "$REALITY_PRIVATE_KEY" "接管既有 REALITY 私钥"
	check_eq "$_keep_pub" "$REALITY_PUBLIC_KEY" "接管时由私钥推导公钥"
	check_eq 89abcdef "$REALITY_SHORT_ID" "接管既有 REALITY short_id"

	# 私钥格式无法识别时生成新密钥对，不中止
	REALITY_PRIVATE_KEY=''
	REALITY_PUBLIC_KEY=''
	DISCOVERED_REALITY_PRIVATE_KEY=FIXTURE_REALITY_PRIVATE_KEY_DO_NOT_USE
	resolve_credentials >/dev/null 2>&1
	if valid_reality_key "$REALITY_PRIVATE_KEY" && valid_reality_key "$REALITY_PUBLIC_KEY"; then
		pass "既有私钥不可识别时生成新密钥对"
	else
		fail "既有私钥不可识别时未生成新密钥对"
	fi

	_old_uuid=$REALITY_UUID
	_old_priv=$REALITY_PRIVATE_KEY
	_old_sid=$REALITY_SHORT_ID
	ROTATE=yes
	resolve_credentials >/dev/null 2>&1
	if [ "$REALITY_UUID" != "$_old_uuid" ] && valid_uuid "$REALITY_UUID"; then
		pass "--rotate 更换 REALITY UUID"
	else
		fail "--rotate 未正确更换 REALITY UUID"
	fi
	if [ "$REALITY_PRIVATE_KEY" != "$_old_priv" ] && valid_reality_key "$REALITY_PRIVATE_KEY" &&
		[ "$REALITY_PUBLIC_KEY" = "$(reality_public_from_private "$REALITY_PRIVATE_KEY")" ]; then
		pass "--rotate 更换 REALITY 密钥对且公私钥匹配"
	else
		fail "--rotate 未正确更换 REALITY 密钥对"
	fi
	if [ "$REALITY_SHORT_ID" != "$_old_sid" ] && valid_short_id "$REALITY_SHORT_ID"; then
		pass "--rotate 更换 REALITY short_id"
	else
		fail "--rotate 未正确更换 REALITY short_id"
	fi
	ROTATE=no
else
	skip "缺少 openssl，跳过 REALITY 凭据测试"
fi

# 既有配置识别：受管 / 卖家 / 异常
if command -v jq >/dev/null 2>&1; then
	if classify_config "$TESTS_DIR/fixtures/managed-reality.json" >/dev/null 2>&1; then
		pass "受管 REALITY 配置可被识别"
	else
		fail "受管 REALITY 配置未被识别：$MIGRATION_UNKNOWN"
	fi
	check_eq managed "$MIGRATION_KIND" "受管 REALITY 配置识别为 managed"
	check_eq yes "$DISCOVERED_REALITY_MANAGED" "标记为受管 REALITY 入站"
	if printf '%s' "$MIGRATION_MANAGED" | grep -q 'vless+reality reality-in 60003/tcp'; then
		pass "受管 REALITY 入站列入保留清单"
	else
		fail "受管 REALITY 入站未列入保留清单：$MIGRATION_MANAGED"
	fi
	check_eq '' "$MIGRATION_DISABLED" "受管 REALITY 配置无停用入站"
	check_eq 44444444-4444-4444-8444-444444444444 "$DISCOVERED_REALITY_UUID" "提取受管 REALITY UUID"
	check_eq 0123abcd "$DISCOVERED_REALITY_SHORT_ID" "提取受管 REALITY short_id"
	check_eq www.npmjs.com "$DISCOVERED_REALITY_SNI" "提取受管 REALITY SNI"
	check_eq 60003 "$DISCOVERED_REALITY_PORT" "提取受管 REALITY 端口"

	_cert=$CERT_FILE
	_key=$KEY_FILE
	CERT_FILE=/root/sing-box/conf/tls-cert.pem
	KEY_FILE=/root/sing-box/conf/tls-key.pem
	classify_config "$TESTS_DIR/fixtures/seller-sb6-config.json" >/dev/null 2>&1
	CERT_FILE=$_cert
	KEY_FILE=$_key
	check_eq no "$DISCOVERED_REALITY_MANAGED" "卖家 REALITY 入站不是受管入站"
	check_eq 11111111-1111-4111-8111-111111111111 "$DISCOVERED_REALITY_UUID" "提取卖家 REALITY UUID 供接管"
	check_eq 60001 "$DISCOVERED_REALITY_PORT" "提取卖家 REALITY 端口供接管"
	check_eq 0123abcd "$DISCOVERED_REALITY_SHORT_ID" "提取卖家 REALITY short_id 供接管"
	if printf '%s' "$MIGRATION_DISABLED" | grep -q 'vless+reality'; then
		pass "卖家 REALITY 入站仍列入停用清单"
	else
		fail "卖家 REALITY 入站未列入停用清单"
	fi

	jq '(.inbounds[] | select(.tag == "reality-in") | .network) = "tcp"' \
		"$TESTS_DIR/fixtures/managed-reality.json" > "$TMP/reality-custom.json"
	if classify_config "$TMP/reality-custom.json" >/dev/null 2>&1; then
		fail "受管 REALITY 自定义字段应导致中止"
	else
		pass "受管 REALITY 自定义字段导致中止"
	fi
	if printf '%s' "$MIGRATION_UNKNOWN" | grep -q 'network'; then
		pass "受管 REALITY 自定义字段名被列出"
	else
		fail "受管 REALITY 自定义字段名未被列出：$MIGRATION_UNKNOWN"
	fi

	jq '(.inbounds[] | select(.tag == "reality-in") | .users) += [{"name": "guest", "uuid": "55555555-5555-4555-8555-555555555555", "flow": "xtls-rprx-vision"}]' \
		"$TESTS_DIR/fixtures/managed-reality.json" > "$TMP/reality-two-users.json"
	if classify_config "$TMP/reality-two-users.json" >/dev/null 2>&1; then
		fail "多用户受管 REALITY 应导致中止"
	else
		pass "多用户受管 REALITY 导致中止"
	fi
else
	skip "缺少 jq，跳过 REALITY 配置识别测试"
fi

# 监听自检：启用时核对，关闭后核对旧端口停用
SHLII_READY_RETRIES=1
SHLII_READY_DELAY=0
TCP_IN=60004
HY2_ENABLED=no
CF_ENABLED=no
PREV_HY2_ENABLED=no
PREV_CF_ENABLED=no
DISABLED_PORTS=''
REALITY_ENABLED=yes
REALITY_IN=60003
PREV_REALITY_ENABLED=yes
PREV_REALITY_IN=60003
_FAKE_PIDS=4242
_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=4242,fd=6))
tcp|0.0.0.0|60003|users:(("sing-box",pid=4242,fd=7))'
check_true "REALITY 监听归属匹配时通过" run_listener_check
_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=4242,fd=6))'
check_false "缺少 REALITY 监听时不通过" run_listener_check
REALITY_ENABLED=no
check_true "关闭 REALITY 且旧端口未监听时通过" run_listener_check
_FAKE_TABLE='tcp|0.0.0.0|60004|users:(("sing-box",pid=4242,fd=6))
tcp|0.0.0.0|60003|users:(("other",pid=9999,fd=7))'
check_false "关闭 REALITY 但旧端口仍监听时不通过" run_listener_check
PREV_REALITY_ENABLED=no
PREV_REALITY_IN=''

if grep -q '是否启用 VLESS REALITY' "$REPO_DIR/deploy.sh"; then
	pass "deploy.sh 提供 REALITY 启用选项"
else
	fail "deploy.sh 缺少 REALITY 启用选项"
fi
if grep -q 'www.npmjs.com' "$REPO_DIR/deploy.sh"; then
	pass "REALITY SNI 默认 www.npmjs.com"
else
	fail "REALITY SNI 默认值缺失"
fi

printf '\n结果：通过 %s，失败 %s，跳过 %s\n' "$PASS" "$FAIL" "$SKIP"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
