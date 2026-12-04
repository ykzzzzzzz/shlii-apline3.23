# OpenRC 服务定义的安装、启动与开机自启登记。

install_services() {
	phase "安装 OpenRC 服务定义"
	[ -d "$REPO_DIR/openrc" ] || die "缺少 $REPO_DIR/openrc，请确认仓库完整克隆"
	for _f in "$SINGBOX_SERVICE" "$CF_SERVICE"; do
		_src="$REPO_DIR/openrc/$_f"
		[ -f "$_src" ] || die "缺少服务定义 $_src"
		_dst="/etc/init.d/$_f"
		cp "$_src" "$_dst.tmp.$$" || die "无法写入 $_dst"
		chmod 0755 "$_dst.tmp.$$"
		mv -f "$_dst.tmp.$$" "$_dst" || die "无法安装 $_dst"
		ok "已安装 $_dst"
	done
}

stop_services() {
	for _s in "$CF_SERVICE" "$SINGBOX_SERVICE"; do
		if service_exists "$_s" && service_running "$_s"; then
			rc-service "$_s" stop >/dev/null 2>&1 || true
		fi
	done
}

start_services() {
	phase "启动服务"
	record_log_offset
	if ! _out=$(rc-service "$SINGBOX_SERVICE" start 2>&1); then
		warn "sing-box 启动失败："
		printf '%s\n' "$_out" | redact | sed 's/^/    /' >&2
		return 1
	fi
	ok "sing-box 已启动"
	if ! _out=$(rc-service "$CF_SERVICE" start 2>&1); then
		warn "cloudflared-tunnel 启动失败："
		printf '%s\n' "$_out" | redact | sed 's/^/    /' >&2
		return 1
	fi
	ok "cloudflared-tunnel 已启动"
	return 0
}

enable_autostart() {
	phase "登记开机自启"
	rc-update add "$SINGBOX_SERVICE" default >/dev/null 2>&1 || return 1
	rc-update add "$CF_SERVICE" default >/dev/null 2>&1 || return 1
	ok "$SINGBOX_SERVICE 与 $CF_SERVICE 已加入 default 运行级别"
	return 0
}
