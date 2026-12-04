# Cloudflare Tunnel token 的获取、落盘与 Connector 注册状态判定。
# token 只经 stdin 写入文件，不出现在 argv、环境变量、日志或导出文件中。

CF_LOG_OFFSET=0
CONNECTOR_START_EPOCH=0
CONNECTOR_STATE=unknown
TOKEN_CHANGED=no
SCAN_FRESH_REG=''
SCAN_FRESH_AUTH=''
SCAN_UNVERIFIED=no
TAIL_C_OK=unknown

token_file_ok() {
	[ -f "$CF_TOKEN_FILE" ] || return 1
	[ -s "$CF_TOKEN_FILE" ] || return 1
	[ "$(file_mode "$CF_TOKEN_FILE")" = 600 ] || return 1
	return 0
}

write_token_file() {
	ensure_dir "$CF_DIR" 0700 || die "无法创建 $CF_DIR"
	_tmp="$CF_TOKEN_FILE.tmp.$$"
	cat > "$_tmp" <<EOF
$TOKEN_NEW
EOF
	_size=$(wc -c < "$_tmp" | tr -d ' ')
	if [ -z "$_size" ] || [ "$_size" -le 1 ]; then
		rm -f "$_tmp"
		die "token 写入异常，未替换 $CF_TOKEN_FILE"
	fi
	# here-doc 会带一个尾部换行；去掉它，避免依赖 cloudflared 是否裁剪空白
	if ! dd if="$_tmp" of="$_tmp.2" bs=1 count=$((_size - 1)) 2>/dev/null; then
		rm -f "$_tmp" "$_tmp.2"
		die "无法规范化 token 文件，未替换 $CF_TOKEN_FILE"
	fi
	chmod 600 "$_tmp.2"
	if ! mv -f "$_tmp.2" "$CF_TOKEN_FILE"; then
		rm -f "$_tmp" "$_tmp.2"
		die "无法替换 $CF_TOKEN_FILE"
	fi
	rm -f "$_tmp"
}

obtain_token() {
	phase "准备 Cloudflare Tunnel token"
	TOKEN_CHANGED=no
	if token_file_ok; then
		if ask_yesno "检测到已有 token 文件 $CF_TOKEN_FILE（权限 0600），是否复用？" y; then
			ok "复用已有 token 文件"
			return 0
		fi
	elif [ -f "$CF_TOKEN_FILE" ]; then
		warn "$CF_TOKEN_FILE 权限为 $(file_mode "$CF_TOKEN_FILE")，不是 0600；将写入新 token 并修正权限"
	fi

	if ! is_tty; then
		die "当前不是交互终端，无法隐藏读取 Tunnel token。请在交互终端运行，或先放置权限 0600 的 $CF_TOKEN_FILE 后重跑。"
	fi
	read_secret "请输入 Cloudflare Tunnel token（隐藏输入，不回显）"
	if [ -z "$REPLY_VALUE" ]; then
		die "token 不能为空，未写入任何文件"
	fi
	case "$REPLY_VALUE" in
	*[!A-Za-z0-9._=+/-]*)
		die "token 含有空白或非法字符，已中止（未写入任何文件）"
		;;
	esac
	TOKEN_NEW=$REPLY_VALUE
	REPLY_VALUE=''
	TOKEN_CHANGED=yes
	write_token_file
	ok "token 已写入 $CF_TOKEN_FILE（目录 0700，文件 0600，不含尾部换行）"
}

record_log_offset() {
	CONNECTOR_START_EPOCH=$(date +%s 2>/dev/null || printf '0')
	case "$CONNECTOR_START_EPOCH" in
	'' | *[!0-9]*) CONNECTOR_START_EPOCH=0 ;;
	esac
	if [ -f "$CF_LOG" ]; then
		CF_LOG_OFFSET=$(wc -c < "$CF_LOG" 2>/dev/null | tr -d ' ')
	else
		CF_LOG_OFFSET=0
	fi
	case "$CF_LOG_OFFSET" in
	'' | *[!0-9]*) CF_LOG_OFFSET=0 ;;
	esac
}

# 解析行首 RFC3339 时间戳（可带小数秒）为 epoch；无法解析时返回非 0
line_epoch() {
	_ts=${1%% *}
	case "$_ts" in
	????-??-??T??:??:??.*Z) _ts="${_ts%%.*}Z" ;;
	esac
	case "$_ts" in
	????-??-??T??:??:??Z) ;;
	*) return 1 ;;
	esac
	_d=${_ts%T*}
	_t=${_ts#*T}
	_t=${_t%Z}
	_e=$(date -u -d "$_d $_t" +%s 2>/dev/null) || return 1
	case "$_e" in
	'' | *[!0-9]*) return 1 ;;
	esac
	printf '%s' "$_e"
}

# 扫描一段日志文本，把匹配到的记录按"是否属于本次启动"分开。
# 只有行首时间戳不早于启动时刻的记录才算本次启动后产生；旧记录一律不采信。
scan_log_region() {
	SCAN_FRESH_REG=''
	SCAN_FRESH_AUTH=''
	SCAN_UNVERIFIED=no
	[ -n "${1:-}" ] || return 0
	_start=$CONNECTOR_START_EPOCH
	while IFS= read -r _ln; do
		case "$_ln" in
		*'Registered tunnel connection'*) _cat=reg ;;
		*'Unauthorized'* | *'unauthorized'* | *'failed to authenticate'* | *'invalid tunnel secret'* | *'Tunnel token is invalid'*) _cat=auth ;;
		*) continue ;;
		esac
		_e=''
		if [ "$_start" -gt 0 ]; then
			_e=$(line_epoch "$_ln") || _e=''
		fi
		if [ -n "$_e" ] && [ "$_e" -ge "$_start" ]; then
			if [ "$_cat" = reg ]; then
				[ -n "$SCAN_FRESH_REG" ] || SCAN_FRESH_REG=$_ln
			else
				[ -n "$SCAN_FRESH_AUTH" ] || SCAN_FRESH_AUTH=$_ln
			fi
		else
			SCAN_UNVERIFIED=yes
		fi
	done <<SHLII_LOG_EOF
$1
SHLII_LOG_EOF
	return 0
}

# 返回 0 表示本次启动后已注册。
# CONNECTOR_STATE 取 registered-http2 / registered / auth_failed / retrying / unverified / nolog
check_connector() {
	CONNECTOR_STATE=unknown
	if [ ! -f "$CF_LOG" ]; then
		CONNECTOR_STATE=nolog
		return 1
	fi
	_offset=$CF_LOG_OFFSET
	_saw_unverified=no
	_deadline=$(( $(date +%s) + ${SHLII_CONNECTOR_TIMEOUT:-60} ))
	while [ "$(date +%s)" -lt "$_deadline" ]; do
		_size=$(wc -c < "$CF_LOG" 2>/dev/null | tr -d ' ')
		case "$_size" in
		'' | *[!0-9]*) _size=0 ;;
		esac
		if [ "$_size" -lt "$_offset" ]; then
			# 日志被截断或轮转，字节偏移失效；仍只按时间戳采信本次启动后的记录
			_offset=0
		fi
		if [ "$TAIL_C_OK" = unknown ]; then
			if tail -c +1 /dev/null >/dev/null 2>&1; then
				TAIL_C_OK=yes
			else
				TAIL_C_OK=no
			fi
		fi
		if [ "$TAIL_C_OK" = yes ]; then
			_recent=$(tail -c +$((_offset + 1)) "$CF_LOG" 2>/dev/null || printf '')
		else
			# 退化为整份读取；时间戳判定保证旧记录不会被误认为本次成功
			_recent=$(cat "$CF_LOG" 2>/dev/null || printf '')
		fi
		scan_log_region "$_recent"
		[ "$SCAN_UNVERIFIED" = no ] || _saw_unverified=yes
		if [ -n "$SCAN_FRESH_AUTH" ]; then
			CONNECTOR_STATE=auth_failed
			return 1
		fi
		if [ -n "$SCAN_FRESH_REG" ]; then
			case "$SCAN_FRESH_REG" in
			*'protocol=http2'*) CONNECTOR_STATE=registered-http2 ;;
			*) CONNECTOR_STATE=registered ;;
			esac
			return 0
		fi
		sleep 3
	done
	if [ "$_saw_unverified" = yes ]; then
		CONNECTOR_STATE=unverified
		return 1
	fi
	CONNECTOR_STATE=retrying
	return 1
}
