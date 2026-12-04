# OpenRC 服务定义的安装、启动与开机自启登记。
# Cloudflare 未启用时不安装、不启动、不登记其服务；本次显式关闭时停用并移除既有定义。

install_services() {
	phase "安装 OpenRC 服务定义"
	[ -d "$REPO_DIR/openrc" ] || die "缺少 $REPO_DIR/openrc，请确认仓库完整克隆"
	_list=$SINGBOX_SERVICE
	if [ "$CF_ENABLED" = yes ]; then
		_list="$SINGBOX_SERVICE $CF_SERVICE"
	fi
	for _f in $_list; do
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

# 本次选择不启用 Cloudflare：停掉并移除既有服务定义与自启登记（均在回滚范围内）
disable_cloudflared() {
	if [ "$CF_ENABLED" = yes ]; then
		return 0
	fi
	if ! service_exists "$CF_SERVICE"; then
		ok "Cloudflare 未启用：未安装 $CF_SERVICE，无需移除"
		return 0
	fi
	if service_running "$CF_SERVICE"; then
		rc-service "$CF_SERVICE" stop >/dev/null 2>&1 || warn "停止 $CF_SERVICE 失败，请手动检查"
	fi
	if has_cmd rc-update; then
		rc-update del "$CF_SERVICE" default >/dev/null 2>&1 || true
	fi
	rm -f "/etc/init.d/$CF_SERVICE" || die "无法移除 /etc/init.d/$CF_SERVICE"
	ok "Cloudflare 未启用：已停用并移除 $CF_SERVICE（$CLOUDFLARED_BIN 与 $CF_TOKEN_FILE 保留未删）"
	return 0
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
	if [ "$CF_ENABLED" != yes ]; then
		ok "Cloudflare 未启用，不启动 $CF_SERVICE"
		return 0
	fi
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
	if [ "$CF_ENABLED" != yes ]; then
		ok "$SINGBOX_SERVICE 已加入 default 运行级别（Cloudflare 未启用）"
		return 0
	fi
	rc-update add "$CF_SERVICE" default >/dev/null 2>&1 || return 1
	ok "$SINGBOX_SERVICE 与 $CF_SERVICE 已加入 default 运行级别"
	return 0
}
