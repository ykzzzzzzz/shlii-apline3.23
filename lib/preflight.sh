# 只读预检与既有部署审阅。审阅阶段的任何异常都直接中止，不写入任何文件。

MIGRATION_KIND=none
MIGRATION_MANAGED=''
MIGRATION_DISABLED=''
MIGRATION_UNKNOWN=''
DISABLED_PORTS=''
DISCOVERED_SNELL_PSK=''
DISCOVERED_HY2_PASSWORD=''
DISCOVERED_HY2_SNI=''
DISCOVERED_UUID=''

preflight_run() {
	phase "预检（只读）"
	if [ "$(id -u)" -ne 0 ]; then
		die "需要 root 权限：请以 root 运行 sh ./deploy.sh"
	fi
	ok "root 身份"

	ALPINE_VERSION=''
	if [ -r /etc/alpine-release ]; then
		ALPINE_VERSION=$(cat /etc/alpine-release)
	fi
	[ -n "$ALPINE_VERSION" ] || die "未找到 /etc/alpine-release：首版只覆盖 Alpine 3.23.x x86_64"
	case "$ALPINE_VERSION" in
	3.23.*) ok "Alpine $ALPINE_VERSION" ;;
	*) die "当前 Alpine 版本为 $ALPINE_VERSION，首版只覆盖 3.23.x" ;;
	esac

	_arch=$(uname -m)
	[ "$_arch" = x86_64 ] || die "当前架构为 $_arch，首版只覆盖 x86_64"
	ok "架构 $_arch"

	[ -d /etc/init.d ] || die "缺少 /etc/init.d：首版依赖 OpenRC"
	has_cmd rc-update || die "未找到 rc-update：首版依赖 OpenRC"
	ok "OpenRC 可用"

	if is_tty; then
		ok "交互终端可读取隐藏输入"
	else
		warn "当前不是交互终端：无法隐藏输入 Tunnel token，只能复用已存在的 $CF_TOKEN_FILE"
	fi

	_free_kb=$(df -Pk / 2>/dev/null | awk 'NR == 2 { print $4 }')
	if [ -n "$_free_kb" ]; then
		[ "$_free_kb" -ge 204800 ] || die "根分区可用空间不足 200 MiB（当前 $((_free_kb / 1024)) MiB）"
		ok "根分区可用 $((_free_kb / 1024)) MiB"
	fi

	report_memory
	report_deps
	report_existing
}

report_memory() {
	_max=''
	_cur=''
	if [ -r /sys/fs/cgroup/memory.max ]; then
		_max=$(cat /sys/fs/cgroup/memory.max)
		if [ -r /sys/fs/cgroup/memory.current ]; then _cur=$(cat /sys/fs/cgroup/memory.current); fi
	elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
		_max=$(cat /sys/fs/cgroup/memory/memory.limit_in_bytes)
		if [ -r /sys/fs/cgroup/memory/memory.usage_in_bytes ]; then _cur=$(cat /sys/fs/cgroup/memory/memory.usage_in_bytes); fi
	fi
	if [ -n "$_max" ] && [ "$_max" != max ]; then
		log "cgroup 内存上限 ${_max} 字节，当前使用 ${_cur:-未知} 字节"
	else
		log "未检测到 cgroup 内存上限"
	fi
}

report_deps() {
	_miss=''
	has_cmd curl || has_cmd wget || _miss="$_miss curl"
	has_cmd openssl || _miss="$_miss openssl"
	has_cmd jq || _miss="$_miss jq"
	has_cmd tar || _miss="$_miss tar"
	has_cmd sha256sum || _miss="$_miss coreutils"
	if [ -n "$_miss" ]; then
		log "缺少依赖（稍后用 apk 按需安装，不做系统升级）：$_miss"
	else
		ok "依赖齐全"
	fi
}

report_existing() {
	printf '  sing-box 二进制 %s：' "$BIN_PATH"
	if [ -x "$BIN_PATH" ]; then
		printf '存在（%s）\n' "$("$BIN_PATH" version 2>/dev/null | awk '/^sing-box version/ { print $3 }')"
	else
		printf '缺失\n'
	fi
	printf '  sing-box 配置 %s：%s\n' "$CONF_FILE" "$([ -f "$CONF_FILE" ] && printf '存在' || printf '缺失')"
	printf '  受管状态 %s：%s\n' "$MANAGED_ENV" "$([ -f "$MANAGED_ENV" ] && printf '存在' || printf '缺失')"
	printf '  OpenRC 服务 %s：%s\n' "$SINGBOX_SERVICE" "$([ -f "/etc/init.d/$SINGBOX_SERVICE" ] && printf '存在' || printf '缺失')"
	printf '  cloudflared 二进制 %s：' "$CLOUDFLARED_BIN"
	if [ -x "$CLOUDFLARED_BIN" ]; then
		printf '存在（%s）\n' "$("$CLOUDFLARED_BIN" --version 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }')"
	else
		printf '缺失\n'
	fi
	printf '  OpenRC 服务 %s：%s\n' "$CF_SERVICE" "$([ -f "/etc/init.d/$CF_SERVICE" ] && printf '存在' || printf '缺失')"
	if [ -f "$CF_TOKEN_FILE" ]; then
		printf '  Tunnel token 文件 %s：存在（权限 %s）\n' "$CF_TOKEN_FILE" "$(file_mode "$CF_TOKEN_FILE")"
	else
		printf '  Tunnel token 文件 %s：缺失\n' "$CF_TOKEN_FILE"
	fi
	_table=$(listen_table) || {
		warn "缺少 ss 与 netstat，无法列出现有监听"
		return 0
	}
	printf '  当前监听：\n'
	printf '%s\n' "$_table" | sed 's/^/    /'
}

# 审阅既有配置；返回 0 表示可继续，非 0 时 MIGRATION_UNKNOWN 给出原因
classify_config() {
	MIGRATION_KIND=none
	MIGRATION_MANAGED=''
	MIGRATION_DISABLED=''
	MIGRATION_UNKNOWN=''
	DISABLED_PORTS=''
	DISCOVERED_SNELL_PSK=''
	DISCOVERED_HY2_PASSWORD=''
	DISCOVERED_HY2_SNI=''
	DISCOVERED_UUID=''

	_cfg=$1
	has_cmd jq || {
		MIGRATION_UNKNOWN="缺少 jq，无法审阅既有配置 $_cfg"
		return 1
	}
	jq -e . "$_cfg" >/dev/null 2>&1 || {
		MIGRATION_UNKNOWN="既有配置 $_cfg 不是合法 JSON"
		return 1
	}
	if ! jq -e '((keys_unsorted? // []) - ["log","dns","inbounds","outbounds","route","experimental"]) | length == 0' "$_cfg" >/dev/null 2>&1; then
		MIGRATION_UNKNOWN="既有配置包含未识别的顶层配置键"
		return 1
	fi
	if ! jq -e '[.outbounds[]? | select((.type // "") != "direct")] | length == 0' "$_cfg" >/dev/null 2>&1; then
		MIGRATION_UNKNOWN="既有配置包含非 direct 的自定义出站"
		return 1
	fi
	if ! jq -e '((.route.rules? // []) | length == 0) and ((.route.rule_set? // []) | length == 0)' "$_cfg" >/dev/null 2>&1; then
		MIGRATION_UNKNOWN="既有配置包含自定义路由规则或规则集"
		return 1
	fi

	ensure_dir "$WORK_DIR" 0700 || {
		MIGRATION_UNKNOWN="无法创建工作目录 $WORK_DIR"
		return 1
	}
	_rows="$WORK_DIR/inbounds.$$"
	if ! jq -r '
		.inbounds[]? | [
			(.type // "?"),
			(.tag // "-"),
			((.listen_port // 0) | tostring),
			(if .type == "snell" then ((.version // 0) | tostring) else "-" end),
			(if .type == "vless" then
				(if (.transport.type? // "") == "ws" then "ws"
				 elif (.tls.reality.enabled? // false) == true then "reality"
				 else "other" end)
			 else "-" end)
		] | join("|")
	' "$_cfg" > "$_rows"; then
		MIGRATION_UNKNOWN="无法解析既有配置的入站列表"
		return 1
	fi

	while IFS='|' read -r _t _tag _port _ver _kind; do
		[ -n "$_t" ] || continue
		case "$_t:$_kind:$_ver" in
		snell:-:5)
			MIGRATION_MANAGED="$MIGRATION_MANAGED
  snell v5 $_tag $_port/tcp（保留）"
			;;
		hysteria2:-:-)
			MIGRATION_MANAGED="$MIGRATION_MANAGED
  hysteria2 $_tag $_port/udp（保留）"
			;;
		vless:ws:-)
			MIGRATION_MANAGED="$MIGRATION_MANAGED
  vless+ws $_tag $_port/tcp（保留）"
			;;
		vless:reality:-)
			MIGRATION_DISABLED="$MIGRATION_DISABLED
  vless+reality $_tag $_port/tcp"
			DISABLED_PORTS="$DISABLED_PORTS $_port/tcp"
			;;
		tuic:-:-)
			MIGRATION_DISABLED="$MIGRATION_DISABLED
  tuic $_tag $_port/udp"
			DISABLED_PORTS="$DISABLED_PORTS $_port/udp"
			;;
		snell:-:6)
			MIGRATION_DISABLED="$MIGRATION_DISABLED
  snell v6 $_tag $_port/tcp"
			DISABLED_PORTS="$DISABLED_PORTS $_port/tcp"
			;;
		*)
			MIGRATION_UNKNOWN="发现无法识别的入站：type=$_t tag=$_tag port=$_port"
			rm -f "$_rows"
			return 1
			;;
		esac
	done < "$_rows"
	rm -f "$_rows"

	if [ -n "$MIGRATION_MANAGED" ]; then
		MIGRATION_KIND=managed
	fi
	if [ -n "$MIGRATION_DISABLED" ]; then
		MIGRATION_KIND=seller
	fi

	DISCOVERED_SNELL_PSK=$(jq -r 'first(.inbounds[]? | select(.type == "snell" and (.version // 0) == 5) | .psk) // ""' "$_cfg")
	DISCOVERED_HY2_PASSWORD=$(jq -r 'first(.inbounds[]? | select(.type == "hysteria2") | .users[0].password) // ""' "$_cfg")
	DISCOVERED_HY2_SNI=$(jq -r 'first(.inbounds[]? | select(.type == "hysteria2") | .tls.server_name) // ""' "$_cfg")
	DISCOVERED_UUID=$(jq -r 'first(.inbounds[]? | select(.type == "vless" and (.transport.type? // "") == "ws") | .users[0].uuid) // ""' "$_cfg")
	return 0
}

discover_existing() {
	phase "既有部署审阅"
	if [ -f "/etc/init.d/$SINGBOX_SERVICE" ]; then
		if ! grep -q "$BIN_PATH" "/etc/init.d/$SINGBOX_SERVICE" 2>/dev/null ||
			! grep -q "$CONF_FILE" "/etc/init.d/$SINGBOX_SERVICE" 2>/dev/null; then
			die "/etc/init.d/$SINGBOX_SERVICE 未指向 $BIN_PATH 与 $CONF_FILE，属于无法识别的服务定义；请人工确认后处理，脚本不做改动。"
		fi
		ok "/etc/init.d/$SINGBOX_SERVICE 指向本脚本管理的路径"
	fi
	if [ -f "/etc/init.d/$CF_SERVICE" ]; then
		if ! grep -q "$CLOUDFLARED_BIN" "/etc/init.d/$CF_SERVICE" 2>/dev/null ||
			! grep -q "$CF_TOKEN_FILE" "/etc/init.d/$CF_SERVICE" 2>/dev/null; then
			die "/etc/init.d/$CF_SERVICE 未指向 $CLOUDFLARED_BIN 与 $CF_TOKEN_FILE，属于无法识别的服务定义；请人工确认后处理，脚本不做改动。"
		fi
		ok "/etc/init.d/$CF_SERVICE 指向本脚本管理的路径"
	fi

	if [ ! -f "$CONF_FILE" ]; then
		ok "未发现既有 sing-box 配置，按首次安装处理"
		return 0
	fi

	if ! classify_config "$CONF_FILE"; then
		printf '  无法审阅既有配置：%s\n' "$MIGRATION_UNKNOWN" >&2
		die "既有配置无法可靠识别，已停止且未做任何改动。请先人工确认 $CONF_FILE，再决定是否迁移。"
	fi

	if [ -n "$MIGRATION_MANAGED" ]; then
		printf '  将保留并重写为受管入站：%s\n' "$MIGRATION_MANAGED"
	fi
	if [ -n "$MIGRATION_DISABLED" ]; then
		printf '  将停用的既有入站：%s\n' "$MIGRATION_DISABLED"
		warn "以上入站会从新配置中移除，对应端口将不再监听；其余服务与文件保持不变。"
	fi
	if [ -z "$MIGRATION_MANAGED" ] && [ -z "$MIGRATION_DISABLED" ]; then
		ok "既有配置没有可识别的入站，按全新配置处理"
	fi
}
