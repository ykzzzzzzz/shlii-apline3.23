# 通用工具：路径常量、日志、输入校验、交互、原子写入、锁。
# 仅依赖 POSIX sh 与 BusyBox 工具，Alpine 3.21 / 3.23 的 ash 可直接运行。

: "${SHLII_BASE_DIR:=/root/sing-box}"
: "${SHLII_CF_DIR:=/etc/cloudflared}"
: "${SHLII_CLOUDFLARED_BIN:=/usr/local/bin/cloudflared}"
: "${SHLII_CF_LOG:=/var/log/cloudflared-tunnel.log}"
: "${SHLII_SINGBOX_SERVICE:=sing-box}"
: "${SHLII_CF_SERVICE:=cloudflared-tunnel}"
: "${SHLII_VLESS_WS_PORT:=10001}"
: "${SHLII_VLESS_WS_PATH:=/cf}"
: "${SHLII_PROC_DIR:=/proc}"
: "${ROTATE:=no}"
: "${EXPORT_ONLY:=no}"

BASE_DIR=$SHLII_BASE_DIR
BIN_PATH=$BASE_DIR/sing-box
CONF_DIR=$BASE_DIR/conf
CONF_FILE=$CONF_DIR/config.json
CANDIDATE_CONF=$CONF_DIR/config.json.candidate
MANAGED_ENV=$CONF_DIR/managed.env
CERT_FILE=$CONF_DIR/tls-cert.pem
KEY_FILE=$CONF_DIR/tls-key.pem
LOG_DIR=$BASE_DIR/logs
SINGBOX_LOG=$LOG_DIR/sing-box.log
EXPORT_DIR=$BASE_DIR/client-export
BACKUP_ROOT=$BASE_DIR/backups
JOURNAL_FILE=$BASE_DIR/apply.journal
LOCK_DIR=$BASE_DIR/.lock
WORK_DIR=$BASE_DIR/work

CF_DIR=$SHLII_CF_DIR
CF_TOKEN_FILE=$CF_DIR/token
CLOUDFLARED_BIN=$SHLII_CLOUDFLARED_BIN
CF_LOG=$SHLII_CF_LOG
SINGBOX_SERVICE=$SHLII_SINGBOX_SERVICE
CF_SERVICE=$SHLII_CF_SERVICE
VLESS_WS_PORT=$SHLII_VLESS_WS_PORT
VLESS_WS_PATH=$SHLII_VLESS_WS_PATH
PROC_DIR=$SHLII_PROC_DIR

SECRET_ACTIVE=0
REPLY_VALUE=''
NORM_PORT=''

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
	C_RESET=$(printf '\033[0m')
	C_INFO=$(printf '\033[36m')
	C_OK=$(printf '\033[32m')
	C_WARN=$(printf '\033[33m')
	C_ERR=$(printf '\033[31m')
else
	C_RESET=''
	C_INFO=''
	C_OK=''
	C_WARN=''
	C_ERR=''
fi

log() { printf '%s==>%s %s\n' "$C_INFO" "$C_RESET" "$*"; }
ok() { printf '%s  ok%s %s\n' "$C_OK" "$C_RESET" "$*"; }
warn() { printf '%s  !!%s %s\n' "$C_WARN" "$C_RESET" "$*" >&2; }
die() {
	printf '%s错误:%s %s\n' "$C_ERR" "$C_RESET" "$*" >&2
	exit 1
}
phase() { printf '\n%s== %s ==%s\n' "$C_INFO" "$*" "$C_RESET"; }

has_cmd() { command -v "$1" >/dev/null 2>&1; }
is_tty() { [ -t 0 ]; }

restore_tty() {
	if [ "$SECRET_ACTIVE" = 1 ]; then
		stty echo 2>/dev/null || true
		SECRET_ACTIVE=0
	fi
}

# 诊断输出统一过一遍，避免把凭据写进终端或日志
redact() {
	sed -e "s|${SNELL_PSK:-__none__}|[REDACTED]|g" \
		-e "s|${HY2_PASSWORD:-__none__}|[REDACTED]|g" \
		-e "s|${VLESS_UUID:-__none__}|[REDACTED]|g" \
		-e "s|${REALITY_UUID:-__none__}|[REDACTED]|g" \
		-e "s|${REALITY_PRIVATE_KEY:-__none__}|[REDACTED]|g" \
		-e "s|${DISCOVERED_REALITY_PRIVATE_KEY:-__none__}|[REDACTED]|g" \
		-e "s|${TOKEN_NEW:-__none__}|[REDACTED]|g"
}

mask() {
	[ -n "${1:-}" ] || { printf '(未设置)'; return 0; }
	printf '%s…（共 %s 字符）' "$(printf '%s' "$1" | cut -c1-4)" "${#1}"
}

ensure_dir() {
	[ -d "$1" ] || mkdir -p "$1" || return 1
	chmod "$2" "$1" 2>/dev/null || true
}

write_private_file() {
	_path=$1
	_mode=$2
	ensure_dir "$(dirname "$_path")" 0700 || return 1
	_tmp="$_path.tmp.$$"
	( umask 077; cat > "$_tmp" ) || { rm -f "$_tmp"; return 1; }
	chmod "$_mode" "$_tmp" || { rm -f "$_tmp"; return 1; }
	mv -f "$_tmp" "$_path"
}

file_mode() {
	stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1" 2>/dev/null || printf ''
}

sha256_of() { sha256sum "$1" | awk '{ print $1 }'; }

base64_stream() {
	if has_cmd openssl; then
		openssl base64 -A
	else
		base64 | tr -d '\n'
	fi
}

base64_one_line() { printf '%s' "$1" | base64_stream; }

# 节点名与主机名均限制在 URI 非保留字符内，编码后与原值一致；
# 这里保留断言，防止未来放宽字符集后把未转义片段写进分享链接。
url_encode() {
	case "$1" in
	*[!A-Za-z0-9._~-]*) die "名称包含需要转义的字符：$1" ;;
	esac
	printf '%s' "$1"
}

addr_for_uri() {
	case "$1" in
	*:*) printf '[%s]' "$1" ;;
	*) printf '%s' "$1" ;;
	esac
}

valid_port() {
	_v=$1
	case "$_v" in
	'' | *[!0-9]*) return 1 ;;
	esac
	[ "${#_v}" -le 5 ] || return 1
	normalize_port "$_v"
	[ "$NORM_PORT" -ge 1 ] && [ "$NORM_PORT" -le 65535 ]
}

normalize_port() {
	NORM_PORT=$1
	while :; do
		case "$NORM_PORT" in
		0?*) NORM_PORT=${NORM_PORT#0} ;;
		*) break ;;
		esac
	done
}

valid_ipv4() {
	_ip=$1
	case "$_ip" in
	'' | *[!0-9.]*) return 1 ;;
	esac
	_n=0
	_rest=$_ip
	while [ -n "$_rest" ]; do
		case "$_rest" in
		*.*)
			_o=${_rest%%.*}
			_rest=${_rest#*.}
			;;
		*)
			_o=$_rest
			_rest=''
			;;
		esac
		case "$_o" in
		'' | *[!0-9]*) return 1 ;;
		esac
		[ "${#_o}" -le 3 ] || return 1
		[ "$_o" -ge 0 ] && [ "$_o" -le 255 ] || return 1
		_n=$((_n + 1))
	done
	[ "$_n" -eq 4 ]
}

valid_ipv6() {
	case "$1" in
	*:*)
		;;
	*) return 1 ;;
	esac
	case "$1" in
	*[!0-9A-Fa-f:]*) return 1 ;;
	esac
	return 0
}

valid_hostname() {
	_h=$1
	case "$_h" in
	'' | -* | .* | *.) return 1 ;;
	*[!A-Za-z0-9.-]*) return 1 ;;
	*..*) return 1 ;;
	esac
	[ "${#_h}" -le 253 ] || return 1
	_rest=$_h
	_last=''
	while [ -n "$_rest" ]; do
		case "$_rest" in
		*.*)
			_hn=${_rest%%.*}
			_rest=${_rest#*.}
			;;
		*)
			_hn=$_rest
			_rest=''
			;;
		esac
		[ -n "$_hn" ] || return 1
		[ "${#_hn}" -le 63 ] || return 1
		case "$_hn" in
		-* | *-) return 1 ;;
		esac
		_last=$_hn
	done
	# 顶级标签不能是全数字，否则 999.1.1.1 这类字符串会被误判为域名
	case "$_last" in
	*[!0-9]*) return 0 ;;
	esac
	return 1
}

valid_fqdn() {
	valid_hostname "$1" || return 1
	case "$1" in
	*.*) return 0 ;;
	esac
	return 1
}

valid_addr() { valid_ipv4 "$1" || valid_ipv6 "$1" || valid_hostname "$1"; }

valid_uuid() {
	_u=$1
	[ "${#_u}" -eq 36 ] || return 1
	case "$_u" in
	????????-????-????-????-????????????) ;;
	*) return 1 ;;
	esac
	case "$_u" in
	*[!0-9a-fA-F-]*) return 1 ;;
	esac
	_rest=$(printf '%s' "$_u" | tr -d '0-9a-fA-F')
	[ "$_rest" = '----' ] || return 1
	return 0
}

# REALITY 的 X25519 密钥是 32 字节的 base64url（无填充），固定 43 字符
valid_reality_key() {
	[ "${#1}" -eq 43 ] || return 1
	case "$1" in
	*[!A-Za-z0-9_-]*) return 1 ;;
	esac
	return 0
}

# REALITY short_id 是不超过 8 字节的十六进制串（偶数位，最长 16 字符）
valid_short_id() {
	case "$1" in
	'' | *[!0-9a-fA-F]*) return 1 ;;
	esac
	[ "${#1}" -le 16 ] || return 1
	[ $(( ${#1} % 2 )) -eq 0 ]
}

valid_name() {
	case "$1" in
	'' | *[!A-Za-z0-9._-]*) return 1 ;;
	esac
	[ "${#1}" -le 32 ]
}

# 输入统一写 stderr，值通过 REPLY_VALUE 返回，避免子 shell 丢失变量与 trap
ask() {
	_label=$1
	_def=${2:-}
	if [ -n "$_def" ]; then
		printf '%s [%s] ' "$_label" "$_def" >&2
	else
		printf '%s ' "$_label" >&2
	fi
	if ! IFS= read -r REPLY_VALUE; then
		restore_tty
		die "输入已结束（EOF），已中止；未应用任何更改。"
	fi
	[ -n "$REPLY_VALUE" ] || REPLY_VALUE=$_def
}

ask_yesno() {
	_label=$1
	_def=${2:-n}
	case "$_def" in
	y | Y | yes) _hint='Y/n' ;;
	*) _hint='y/N' ;;
	esac
	while :; do
		printf '%s [%s] ' "$_label" "$_hint" >&2
		if ! IFS= read -r REPLY_VALUE; then
			restore_tty
			die "输入已结束（EOF），已中止；未应用任何更改。"
		fi
		case "$REPLY_VALUE" in
		'') REPLY_VALUE=$_def ;;
		esac
		case "$REPLY_VALUE" in
		y | Y | yes | YES | Yes)
			REPLY_VALUE=yes
			return 0
			;;
		n | N | no | NO | No)
			REPLY_VALUE=no
			return 0
			;;
		esac
		warn "请输入 y 或 n"
	done
}

# ask_port <标签> <默认值> <是否必填 0|1> <协议 tcp|udp> <禁止端口（空格分隔，可多个）> <是否检查本机占用 0|1>
ask_port() {
	_label=$1
	_def=${2:-}
	_req=${3:-0}
	_proto=${4:-tcp}
	_forbid=${5:-}
	_local=${6:-1}
	while :; do
		ask "$_label" "$_def"
		if [ -z "$REPLY_VALUE" ]; then
			if [ "$_req" = 1 ]; then
				warn "该项必填，请输入 1-65535 的十进制端口"
				continue
			fi
			return 0
		fi
		if ! valid_port "$REPLY_VALUE"; then
			warn "端口必须是 1-65535 的十进制整数：$REPLY_VALUE"
			continue
		fi
		normalize_port "$REPLY_VALUE"
		_v=$NORM_PORT
		_conflict=''
		if [ "$_proto" = tcp ]; then
			for _fp in $_forbid; do
				if [ "$_v" = "$_fp" ]; then
					_conflict=$_fp
					break
				fi
			done
		fi
		if [ -n "$_conflict" ]; then
			if [ "$_conflict" = "$VLESS_WS_PORT" ]; then
				warn "不能与本机 VLESS WS 回环端口 $_conflict/tcp 冲突"
			else
				warn "不能与已选择的 TCP 端口 $_conflict 冲突"
			fi
			continue
		fi
		if [ "$_local" = 1 ]; then
			if port_listening "$_proto" "$_v"; then
				if port_is_managed "$_proto" "$_v"; then
					ok "端口 $_v/$_proto 由本机受管 sing-box 监听，将复用"
				else
					warn "端口 $_v/$_proto 已被占用：$(port_owner "$_proto" "$_v")"
					continue
				fi
			else
				_rc=$?
				[ "$_rc" = 2 ] && warn "缺少 ss 或 netstat，无法检查 $_v/$_proto 占用"
			fi
		fi
		REPLY_VALUE=$_v
		return 0
	done
}

read_secret() {
	_label=$1
	if ! is_tty; then
		die "当前不是交互终端，无法隐藏读取 $_label。请在交互终端运行，或先放置权限 0600 的 $CF_TOKEN_FILE 后重跑。"
	fi
	printf '%s ' "$_label" >&2
	stty -echo 2>/dev/null || die "无法关闭终端回显，已中止"
	SECRET_ACTIVE=1
	if ! IFS= read -r REPLY_VALUE; then
		restore_tty
		die "输入已结束（EOF），已中止；未应用任何更改。"
	fi
	restore_tty
	printf '\n' >&2
}

# 输出 "proto|addr|port|proc" 行；proc 归一化为含 pid=<n> 的片段
listen_table() {
	if has_cmd ss; then
		ss -lntup 2>/dev/null | awk '
			NR == 1 { next }
			{
				proto = $1; local = $5; proc = $NF
				n = split(local, a, ":"); port = a[n]
				addr = substr(local, 1, length(local) - length(port) - 1)
				print proto "|" addr "|" port "|" proc
			}'
	elif has_cmd netstat; then
		netstat -lntup 2>/dev/null | awk '
			NR <= 2 { next }
			{
				proto = $1; local = $4; proc = $NF
				n = split(local, a, ":"); port = a[n]
				addr = substr(local, 1, length(local) - length(port) - 1)
				if (proc ~ /^[0-9]+\//) { split(proc, b, "/"); proc = "pid=" b[1] ",name=" b[2] }
				print proto "|" addr "|" port "|" proc
			}'
	else
		return 2
	fi
}

port_listening() {
	_table=$(listen_table) || return 2
	printf '%s\n' "$_table" | awk -F'|' -v p="$1" -v port="$2" '
		$1 == p && $3 == port { found = 1 }
		END { exit(found ? 0 : 1) }'
}

port_owner() {
	_table=$(listen_table 2>/dev/null) || { printf '未知'; return 0; }
	_line=$(printf '%s\n' "$_table" | awk -F'|' -v p="$1" -v port="$2" '$1 == p && $3 == port { print $4; exit }')
	[ -n "$_line" ] || _line='未知'
	printf '%s' "$_line"
}

port_is_managed() {
	_owner=$(port_owner "$1" "$2")
	case "$_owner" in
	*sing-box*) return 0 ;;
	esac
	return 1
}

proc_pid() {
	_p=$(proc_pids "$1" "${2:-}" | head -n 1)
	if [ -n "$_p" ]; then
		printf '%s' "$_p"
		return 0
	fi
	if has_cmd pgrep; then
		pgrep -x "$1" 2>/dev/null | head -n 1
	elif has_cmd pidof; then
		pidof "$1" 2>/dev/null | awk '{ print $1 }'
	fi
}

# 列出匹配进程的 PID（每行一个）。
# 先按 /proc/<pid>/exe 的真实二进制路径匹配，再按 /proc/<pid>/comm 匹配，
# 最后才由 proc_pid 退回 pgrep/pidof：BusyBox 的 pgrep -x 在部分环境不可用或行为不同，
# 只靠进程名精确匹配会漏判。
proc_pids() {
	_name=$1
	_bin=${2:-}
	for _d in "$PROC_DIR"/[0-9]*; do
		[ -d "$_d" ] || continue
		_pid=${_d##*/}
		_match=no
		if [ -n "$_bin" ]; then
			_target=$(readlink "$_d/exe" 2>/dev/null) || _target=''
			case "$_target" in
			*' (deleted)') _target=${_target% (deleted)} ;;
			esac
			if [ "$_target" = "$_bin" ]; then
				_match=yes
			fi
		fi
		if [ "$_match" = no ] && [ -r "$_d/comm" ]; then
			_comm=''
			read -r _comm < "$_d/comm" 2>/dev/null || true
			if [ "$_comm" = "$_name" ]; then
				_match=yes
			fi
		fi
		if [ "$_match" = yes ]; then
			printf '%s\n' "$_pid"
		fi
	done
}

download_to() {
	_url=$1
	_dest=$2
	if has_cmd curl; then
		curl -fsSL --retry 3 --connect-timeout 15 --max-time 900 -o "$_dest" "$_url"
	elif has_cmd wget; then
		wget -q -T 30 -O "$_dest" "$_url"
	else
		die "需要 curl 或 wget 才能下载发行资产"
	fi
}

detect_egress_ip() {
	has_cmd curl || return 1
	for _u in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
		_ip=$(curl -4 -fsS --connect-timeout 3 --max-time 6 "$_u" 2>/dev/null | tr -d '[:space:]') || _ip=''
		if valid_ipv4 "$_ip"; then
			printf '%s' "$_ip"
			return 0
		fi
	done
	return 1
}

lock_acquire() {
	ensure_dir "$BASE_DIR" 0700 || die "无法创建 $BASE_DIR"
	if mkdir "$LOCK_DIR" 2>/dev/null; then
		printf '%s\n' "$$" > "$LOCK_DIR/pid"
		return 0
	fi
	_owner=$(cat "$LOCK_DIR/pid" 2>/dev/null || printf 'unknown')
	if [ "$_owner" != unknown ] && ! kill -0 "$_owner" 2>/dev/null; then
		warn "发现残留锁（PID $_owner 已不存在），已清理"
		rm -rf "$LOCK_DIR"
		if mkdir "$LOCK_DIR" 2>/dev/null; then
			printf '%s\n' "$$" > "$LOCK_DIR/pid"
			return 0
		fi
	fi
	die "另一个实例正在运行（PID $_owner）。请等待其结束后重试。"
}

lock_release() { [ -d "$LOCK_DIR" ] && rm -rf "$LOCK_DIR"; return 0; }
