# Cloudflare Tunnel token 的获取、落盘与 Connector 注册状态判定。
# token 只经 stdin 写入文件，不出现在 argv、环境变量、日志或导出文件中。

CF_LOG_OFFSET=0
CONNECTOR_STATE=unknown
TOKEN_CHANGED=no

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
	if [ -f "$CF_LOG" ]; then
		CF_LOG_OFFSET=$(wc -l < "$CF_LOG" 2>/dev/null | tr -d ' ')
	else
		CF_LOG_OFFSET=0
	fi
	[ -n "$CF_LOG_OFFSET" ] || CF_LOG_OFFSET=0
}

# 返回 0 表示已注册；CONNECTOR_STATE 取 registered-http2 / registered / auth_failed / retrying / nolog
check_connector() {
	CONNECTOR_STATE=unknown
	if [ ! -f "$CF_LOG" ]; then
		CONNECTOR_STATE=nolog
		return 1
	fi
	_deadline=$(( $(date +%s) + ${SHLII_CONNECTOR_TIMEOUT:-60} ))
	while [ "$(date +%s)" -lt "$_deadline" ]; do
		_recent=$(tail -n +$((CF_LOG_OFFSET + 1)) "$CF_LOG" 2>/dev/null || printf '')
		if [ -z "$_recent" ]; then
			_recent=$(tail -n 200 "$CF_LOG" 2>/dev/null || printf '')
		fi
		case "$_recent" in
		*'Registered tunnel connection'*)
			case "$_recent" in
			*'protocol=http2'*) CONNECTOR_STATE=registered-http2 ;;
			*) CONNECTOR_STATE=registered ;;
			esac
			return 0
			;;
		*'Unauthorized'* | *'unauthorized'* | *'failed to authenticate'* | *'invalid tunnel secret'* | *'Tunnel token is invalid'*)
			CONNECTOR_STATE=auth_failed
			return 1
			;;
		esac
		sleep 3
	done
	CONNECTOR_STATE=retrying
	return 1
}
