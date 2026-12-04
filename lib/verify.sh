# 服务器自检：配置、服务、监听与回环 WebSocket 升级。

LISTEN_TABLE=''

listener_matches() {
	printf '%s\n' "$LISTEN_TABLE" | awk -F'|' -v p="$1" -v port="$2" -v addr="$3" -v pid="$4" '
		$1 == p && $3 == port {
			if (addr == "0.0.0.0") {
				if ($2 == "0.0.0.0" || $2 == "*" || $2 == "[::]" || $2 == "::") {
					if (index($4, "pid=" pid) > 0) found = 1
				}
			} else if ($2 == addr) {
				if (index($4, "pid=" pid) > 0) found = 1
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
		if service_running "$_s"; then
			ok "$_s 运行中"
		else
			warn "$_s 未运行"
			_fail=1
		fi
	done
	return $_fail
}

verify_listeners() {
	_fail=0
	_pid=$(proc_pid sing-box)
	if [ -z "$_pid" ]; then
		warn "未找到 sing-box 进程"
		return 1
	fi
	ok "sing-box 进程 PID $_pid"
	if ! LISTEN_TABLE=$(listen_table); then
		warn "缺少 ss 与 netstat，无法核对监听"
		return 1
	fi

	if listener_matches tcp "$TCP_IN" 0.0.0.0 "$_pid"; then
		ok "Snell 监听 tcp $TCP_IN"
	else
		warn "缺少预期监听 tcp $TCP_IN"
		_fail=1
	fi

	if [ "$HY2_ENABLED" = yes ]; then
		if listener_matches udp "$UDP_IN" 0.0.0.0 "$_pid"; then
			ok "Hysteria2 监听 udp $UDP_IN"
		else
			warn "缺少预期监听 udp $UDP_IN"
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

	if listener_matches tcp "$VLESS_WS_PORT" 127.0.0.1 "$_pid"; then
		ok "VLESS WS 监听 tcp 127.0.0.1:$VLESS_WS_PORT"
	else
		warn "缺少预期监听 tcp 127.0.0.1:$VLESS_WS_PORT"
		_fail=1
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

verify_loopback_ws() {
	if ! has_cmd curl; then
		warn "缺少 curl，跳过回环 WebSocket 升级检查"
		return 0
	fi
	_key=$(head -c 16 /dev/urandom 2>/dev/null | base64_stream)
	[ -n "$_key" ] || {
		warn "无法生成 WebSocket key，跳过回环检查"
		return 0
	}
	_code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 6 \
		-H "Host: $CF_HOSTNAME" -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
		-H 'Sec-WebSocket-Version: 13' -H "Sec-WebSocket-Key: $_key" \
		"http://127.0.0.1:$VLESS_WS_PORT$VLESS_WS_PATH" 2>/dev/null || printf '000')
	if [ "$_code" = 101 ]; then
		ok "回环 $VLESS_WS_PATH 接受 WebSocket 升级（HTTP 101）"
	else
		warn "回环 $VLESS_WS_PATH 未返回 101（HTTP $_code）"
		return 1
	fi
	_code2=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 6 \
		-H "Host: $CF_HOSTNAME" -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
		-H 'Sec-WebSocket-Version: 13' -H "Sec-WebSocket-Key: $_key" \
		"http://127.0.0.1:$VLESS_WS_PORT/" 2>/dev/null || printf '000')
	if [ "$_code2" = 101 ]; then
		warn "非 $VLESS_WS_PATH 路径也返回 101，路径未被校验"
		return 1
	fi
	ok "非 $VLESS_WS_PATH 路径未接受升级（HTTP $_code2）"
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
