# 服务器自检：配置、服务、监听与回环 WebSocket 升级。
# 进程归属按 /proc + 实际二进制路径判定，不依赖进程名精确匹配；
# 启动后进程与监听可能稍晚就绪，因此在有限次数内重试，最后一次才判定失败。

: "${SHLII_READY_RETRIES:=10}"
: "${SHLII_READY_DELAY:=1}"
: "${REALITY_ENABLED:=no}"
: "${PREV_REALITY_ENABLED:=no}"
: "${PREV_REALITY_IN:=}"

LISTEN_TABLE=''

# $4 为空格分隔的 PID 列表：按 pid=N 记号精确匹配，避免 123 命中 1234
listener_matches() {
	printf '%s\n' "$LISTEN_TABLE" | awk -F'|' -v p="$1" -v port="$2" -v addr="$3" -v pids="$4" '
		function owned(cell,   n, i, t) {
			n = split(pids, t, " ")
			for (i = 1; i <= n; i++) {
				if (t[i] == "") continue
				if (match(cell, "pid=" t[i] "(,|$)")) return 1
			}
			return 0
		}
		$1 == p && $3 == port {
			if (addr == "0.0.0.0") {
				if ($2 == "0.0.0.0" || $2 == "*" || $2 == "[::]" || $2 == "::") {
					if (owned($4)) found = 1
				}
			} else if ($2 == addr) {
				if (owned($4)) found = 1
			}
		}
		END { exit(found ? 0 : 1) }'
}

verify_config() {
	ensure_dir "$WORK_DIR" 0700 || return 1
	if ! "$BIN_PATH" check -c "$CONF_FILE" > "$WORK_DIR/check-final.out" 2>&1; then
		warn "已启用配置未通过 check："
		redact < "$WORK_DIR/check-final.out" | sed 's/^/    /' >&2
		return 1
	fi
	ok "已启用配置通过 sing-box check"
	return 0
}

verify_services_running() {
	_fail=0
	for _s in "$SINGBOX_SERVICE" "$CF_SERVICE"; do
		if [ "$_s" = "$CF_SERVICE" ] && [ "$CF_ENABLED" != yes ]; then
			if service_exists "$_s"; then
				if service_running "$_s"; then
					warn "Cloudflare 未启用，但 $_s 仍在运行"
					_fail=1
				else
					ok "Cloudflare 未启用，$_s 未运行"
				fi
			else
				ok "Cloudflare 未启用，未安装 $_s"
			fi
			continue
		fi
		if service_running "$_s"; then
			ok "$_s 运行中"
		else
			warn "$_s 未运行"
			_fail=1
		fi
	done
	return $_fail
}

# 单次核对：返回 0 表示进程、监听全部符合预期
_verify_listeners_once() {
	_fail=0
	_pids=$(proc_pids sing-box "$BIN_PATH" | tr '\n' ' ')
	_pids=${_pids% }
	if [ -z "$_pids" ]; then
		if service_running "$SINGBOX_SERVICE"; then
			warn "OpenRC 报告 $SINGBOX_SERVICE 运行中，但按 $PROC_DIR 与二进制路径 $BIN_PATH 都找不到 sing-box 进程"
		else
			warn "未找到 sing-box 进程（$PROC_DIR 与二进制路径 $BIN_PATH 均未匹配）"
		fi
		return 1
	fi
	ok "sing-box 进程 PID $_pids"
	if ! LISTEN_TABLE=$(listen_table); then
		warn "缺少 ss 与 netstat，无法核对监听"
		return 1
	fi

	if listener_matches tcp "$TCP_IN" 0.0.0.0 "$_pids"; then
		ok "Snell 监听 tcp $TCP_IN"
	else
		warn "缺少预期监听 tcp $TCP_IN（归属 PID $_pids）"
		_fail=1
	fi

	if [ "$HY2_ENABLED" = yes ]; then
		if listener_matches udp "$UDP_IN" 0.0.0.0 "$_pids"; then
			ok "Hysteria2 监听 udp $UDP_IN"
		else
			warn "缺少预期监听 udp $UDP_IN（归属 PID $_pids）"
			_fail=1
		fi
	elif [ "$PREV_HY2_ENABLED" = yes ] && [ -n "$PREV_UDP_IN" ]; then
		if port_listening udp "$PREV_UDP_IN"; then
			warn "Hysteria2 已停用，但 $PREV_UDP_IN/udp 仍在监听"
			_fail=1
		else
			ok "已停用的 $PREV_UDP_IN/udp 未监听"
		fi
	fi

	if [ "$REALITY_ENABLED" = yes ]; then
		if listener_matches tcp "$REALITY_IN" 0.0.0.0 "$_pids"; then
			ok "VLESS REALITY 监听 tcp $REALITY_IN"
		else
			warn "缺少预期监听 tcp $REALITY_IN（归属 PID $_pids）"
			_fail=1
		fi
	elif [ "$PREV_REALITY_ENABLED" = yes ] && [ -n "$PREV_REALITY_IN" ] &&
		[ "$PREV_REALITY_IN" != "$TCP_IN" ] && [ "$PREV_REALITY_IN" != "$VLESS_WS_PORT" ]; then
		if port_listening tcp "$PREV_REALITY_IN"; then
			warn "VLESS REALITY 已停用，但 $PREV_REALITY_IN/tcp 仍在监听"
			_fail=1
		else
			ok "已停用的 $PREV_REALITY_IN/tcp 未监听"
		fi
	fi

	if [ "$CF_ENABLED" = yes ]; then
		if listener_matches tcp "$VLESS_WS_PORT" 127.0.0.1 "$_pids"; then
			ok "VLESS WS 监听 tcp 127.0.0.1:$VLESS_WS_PORT"
		else
			warn "缺少预期监听 tcp 127.0.0.1:$VLESS_WS_PORT（归属 PID $_pids）"
			_fail=1
		fi
	elif [ "$PREV_CF_ENABLED" = yes ]; then
		if port_listening tcp "$VLESS_WS_PORT"; then
			warn "Cloudflare 已停用，但 $VLESS_WS_PORT/tcp 仍在监听"
			_fail=1
		else
			ok "已停用的 $VLESS_WS_PORT/tcp 未监听"
		fi
	fi

	for _dp in $DISABLED_PORTS; do
		_p=${_dp%%/*}
		_proto=${_dp#*/}
		if port_listening "$_proto" "$_p"; then
			warn "已停用的入站端口 $_dp 仍在监听"
			_fail=1
		else
			ok "已停用的入站端口 $_dp 未监听"
		fi
	done

	return $_fail
}

# 启动后进程与监听可能稍晚就绪：有限次数重试，最后一次才把失败原因输出并判失败
verify_listeners() {
	_try=1
	while :; do
		_rc=0
		_out=$(_verify_listeners_once 2>&1) || _rc=$?
		if [ "$_rc" -eq 0 ]; then
			printf '%s\n' "$_out"
			return 0
		fi
		if [ "$_try" -ge "$SHLII_READY_RETRIES" ]; then
			printf '%s\n' "$_out" >&2
			return 1
		fi
		log "等待进程与监听就绪（第 $_try/$SHLII_READY_RETRIES 次，${SHLII_READY_DELAY}s 后重试）"
		_try=$((_try + 1))
		sleep "$SHLII_READY_DELAY"
	done
}

# 探测一次：把 HTTP 状态码与 curl 退出码分开取回。
# 升级成功（101）后连接保持打开，curl 会等到 --max-time 以 28 退出，
# 这时 HTTP 状态码依然有效，不能与退出码混在同一个命令替换里拼接。
ws_probe() {
	_url=$1
	_key=$2
	WS_PROBE_CODE=''
	WS_PROBE_RC=0
	WS_PROBE_CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 6 \
		-H "Host: $CF_HOSTNAME" -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
		-H 'Sec-WebSocket-Version: 13' -H "Sec-WebSocket-Key: $_key" \
		"$_url" 2>/dev/null) || WS_PROBE_RC=$?
	return 0
}

verify_loopback_ws() {
	if [ "$CF_ENABLED" != yes ]; then
		ok "Cloudflare 未启用，跳过回环 WebSocket 升级检查"
		return 0
	fi
	if ! has_cmd curl; then
		warn "缺少 curl，跳过回环 WebSocket 升级检查"
		return 0
	fi
	_key=$(head -c 16 /dev/urandom 2>/dev/null | base64_stream)
	[ -n "$_key" ] || {
		warn "无法生成 WebSocket key，跳过回环检查"
		return 0
	}
	ws_probe "http://127.0.0.1:$VLESS_WS_PORT$VLESS_WS_PATH" "$_key"
	if [ "$WS_PROBE_CODE" = 101 ]; then
		ok "回环 $VLESS_WS_PATH 接受 WebSocket 升级（HTTP 101，curl 退出码 $WS_PROBE_RC）"
	else
		warn "回环 $VLESS_WS_PATH 未返回 101（HTTP ${WS_PROBE_CODE:-无输出}，curl 退出码 $WS_PROBE_RC）"
		return 1
	fi
	ws_probe "http://127.0.0.1:$VLESS_WS_PORT/" "$_key"
	if [ "$WS_PROBE_CODE" = 101 ]; then
		warn "非 $VLESS_WS_PATH 路径也返回 101，路径未被校验"
		return 1
	fi
	ok "非 $VLESS_WS_PATH 路径未接受升级（HTTP ${WS_PROBE_CODE:-无输出}，curl 退出码 $WS_PROBE_RC）"
	return 0
}

verify_local() {
	phase "服务器自检"
	_fail=0
	verify_config || _fail=1
	verify_services_running || _fail=1
	verify_listeners || _fail=1
	verify_loopback_ws || _fail=1
	return $_fail
}
