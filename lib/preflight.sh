# 只读预检与既有部署审阅。审阅阶段的任何异常都直接中止，不写入任何文件。

MIGRATION_KIND=none
MIGRATION_MANAGED=''
MIGRATION_DISABLED=''
MIGRATION_UNKNOWN=''
MIGRATION_NOTES=''
DISABLED_PORTS=''
DISCOVERED_SNELL_PSK=''
DISCOVERED_HY2_PASSWORD=''
DISCOVERED_HY2_SNI=''
DISCOVERED_UUID=''
DISCOVERED_REALITY_UUID=''
DISCOVERED_REALITY_PRIVATE_KEY=''
DISCOVERED_REALITY_SHORT_ID=''
DISCOVERED_REALITY_SNI=''
DISCOVERED_REALITY_PORT=''
DISCOVERED_REALITY_MANAGED=no

# 受管入站的字段白名单：本脚本会重写这些入站，白名单之外的字段无法保留，
# 一旦出现就中止迁移，交由人工处理，不做静默丢弃。
SNELL_KEYS='["type","tag","listen","listen_port","version","psk"]'
HY2_KEYS='["type","tag","listen","listen_port","users","ignore_client_bandwidth","tls"]'
HY2_USER_KEYS='["name","password"]'
HY2_TLS_KEYS='["enabled","server_name","alpn","certificate_path","key_path"]'
VLESS_KEYS='["type","tag","listen","listen_port","users","transport"]'
VLESS_USER_KEYS='["name","uuid"]'
VLESS_TRANSPORT_KEYS='["type","path"]'
REALITY_KEYS='["type","tag","listen","listen_port","users","tls"]'
REALITY_USER_KEYS='["name","uuid","flow"]'
REALITY_TLS_KEYS='["enabled","server_name","reality"]'
REALITY_OBJ_KEYS='["enabled","handshake","private_key","short_id"]'
REALITY_HANDSHAKE_KEYS='["server","server_port"]'

_mig_note() {
	MIGRATION_NOTES="$MIGRATION_NOTES
  $1"
}

: "${SHLII_ALPINE_RELEASE:=/etc/alpine-release}"

ALPINE_RELEASE_FILE=$SHLII_ALPINE_RELEASE
ALPINE_VERSION=''

# 支持的发行版本：3.21.x 与 3.23.x（x86_64）。其余版本一律中止，不做任何改动。
check_alpine_version() {
	ALPINE_VERSION=''
	if [ -r "$ALPINE_RELEASE_FILE" ]; then
		ALPINE_VERSION=$(cat "$ALPINE_RELEASE_FILE")
	fi
	[ -n "$ALPINE_VERSION" ] || die "未找到 $ALPINE_RELEASE_FILE：本脚本只覆盖 Alpine 3.21.x / 3.23.x x86_64"
	case "$ALPINE_VERSION" in
	3.23.*) ok "Alpine $ALPINE_VERSION" ;;
	3.21.*)
		ok "Alpine $ALPINE_VERSION"
		warn "Alpine 3.21 尚未在真实机器上验证；sing-box 与 cloudflared 资产安装时会重新计算摘要并实际执行版本检查，不兼容会中止且不做改动"
		;;
	*) die "当前 Alpine 版本为 $ALPINE_VERSION，本脚本只覆盖 3.21.x 与 3.23.x" ;;
	esac
}

preflight_run() {
	phase "预检（只读）"
	if [ "$(id -u)" -ne 0 ]; then
		die "需要 root 权限：请以 root 运行 sh ./deploy.sh"
	fi
	ok "root 身份"

	check_alpine_version

	_arch=$(uname -m)
	[ "$_arch" = x86_64 ] || die "当前架构为 $_arch，本脚本只覆盖 x86_64"
	ok "架构 $_arch"

	[ -d /etc/init.d ] || die "缺少 /etc/init.d：依赖 OpenRC"
	has_cmd rc-update || die "未找到 rc-update：依赖 OpenRC"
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

_mig_count() {
	jq -r "[.inbounds[]? | select($2)] | length" "$1" 2>/dev/null
}

_mig_user_count() {
	jq -r "first(.inbounds[]? | select($2) | ((.users // []) | length)) // 0" "$1" 2>/dev/null
}

_mig_value() {
	jq -r "first(.inbounds[]? | select($2) | $3) // \"\"" "$1" 2>/dev/null
}

# $4 为取值路径：入站本身用 "."，用户用 ".users[]"，TLS 用 "(.tls // {})"，传输用 "(.transport // {})"
_mig_extra_keys() {
	jq -r --argjson allow "$3" "[.inbounds[]? | select($2) | ($4 | (keys_unsorted - \$allow))] | add // [] | .[]" "$1" 2>/dev/null
}

_mig_check_extra() {
	_x=$(_mig_extra_keys "$1" "$2" "$3" "$4") || {
		MIGRATION_UNKNOWN="无法审阅既有 $5 的字段"
		return 1
	}
	if [ -n "$_x" ]; then
		MIGRATION_UNKNOWN="既有 $5 含有本脚本不支持的自定义字段：$(printf '%s' "$_x" | tr '\n' ' ')"
		return 1
	fi
	return 0
}

# 严格审计受管入站。多同类入站、多用户、白名单外的自定义字段一律中止，
# 绝不用"只保留第一个凭据"的方式静默重建单用户配置。
mig_audit_config() {
	_cfg=$1
	_sel_snell='.type == "snell" and (.version // 0) == 5'
	_sel_hy2='.type == "hysteria2"'
	_sel_ws='.type == "vless" and (.transport.type? // "") == "ws"'
	_sel_reality='.type == "vless" and (.tls.reality.enabled? // false) == true'
	_sel_reality_managed='.type == "vless" and (.tls.reality.enabled? // false) == true and (.tag // "") == "reality-in"'

	_snell_n=$(_mig_count "$_cfg" "$_sel_snell") || {
		MIGRATION_UNKNOWN="无法统计既有 Snell v5 入站数量"
		return 1
	}
	_hy2_n=$(_mig_count "$_cfg" "$_sel_hy2") || {
		MIGRATION_UNKNOWN="无法统计既有 Hysteria2 入站数量"
		return 1
	}
	_ws_n=$(_mig_count "$_cfg" "$_sel_ws") || {
		MIGRATION_UNKNOWN="无法统计既有 VLESS WS 入站数量"
		return 1
	}
	_reality_n=$(_mig_count "$_cfg" "$_sel_reality") || {
		MIGRATION_UNKNOWN="无法统计既有 VLESS REALITY 入站数量"
		return 1
	}
	_reality_managed_n=$(_mig_count "$_cfg" "$_sel_reality_managed") || {
		MIGRATION_UNKNOWN="无法统计既有受管 REALITY 入站数量"
		return 1
	}

	[ "$_snell_n" -le 1 ] || {
		MIGRATION_UNKNOWN="既有配置存在 $_snell_n 个 Snell v5 入站；多同类入站无法安全合并，请人工处理"
		return 1
	}
	[ "$_hy2_n" -le 1 ] || {
		MIGRATION_UNKNOWN="既有配置存在 $_hy2_n 个 Hysteria2 入站；多同类入站无法安全合并，请人工处理"
		return 1
	}
	[ "$_ws_n" -le 1 ] || {
		MIGRATION_UNKNOWN="既有配置存在 $_ws_n 个 VLESS WS 入站；多同类入站无法安全合并，请人工处理"
		return 1
	}
	[ "$_reality_managed_n" -le 1 ] || {
		MIGRATION_UNKNOWN="既有配置存在 $_reality_managed_n 个受管 VLESS REALITY 入站；多同类入站无法安全合并，请人工处理"
		return 1
	}

	if [ "$_snell_n" -eq 1 ]; then
		_mig_check_extra "$_cfg" "$_sel_snell" "$SNELL_KEYS" "." "Snell v5 入站" || return 1
		jq -e 'first(.inbounds[]? | select(.type == "snell" and (.version // 0) == 5) | (.psk | type == "string" and length > 0)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 Snell v5 入站缺少可用的 psk，无法无损迁移"
			return 1
		}
		_l=$(_mig_value "$_cfg" "$_sel_snell" '.listen') || {
			MIGRATION_UNKNOWN="无法读取既有 Snell v5 入站的 listen"
			return 1
		}
		if [ -n "$_l" ] && [ "$_l" != 0.0.0.0 ]; then
			_mig_note "Snell v5 监听地址 $_l 将统一改为 0.0.0.0"
		fi
	fi

	if [ "$_hy2_n" -eq 1 ]; then
		_mig_check_extra "$_cfg" "$_sel_hy2" "$HY2_KEYS" "." "Hysteria2 入站" || return 1
		_u=$(_mig_user_count "$_cfg" "$_sel_hy2") || {
			MIGRATION_UNKNOWN="无法读取既有 Hysteria2 入站的用户数量"
			return 1
		}
		[ "$_u" -eq 1 ] || {
			MIGRATION_UNKNOWN="既有 Hysteria2 入站包含 $_u 个用户；多用户配置无法自动迁移，请人工处理"
			return 1
		}
		_mig_check_extra "$_cfg" "$_sel_hy2" "$HY2_USER_KEYS" ".users[]" "Hysteria2 用户" || return 1
		jq -e 'first(.inbounds[]? | select(.type == "hysteria2") | (.users[0].password | type == "string" and length > 0)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 Hysteria2 入站缺少可用的用户密码，无法无损迁移"
			return 1
		}
		jq -e 'first(.inbounds[]? | select(.type == "hysteria2") | (.tls.enabled == true)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 Hysteria2 入站未启用 TLS；本脚本只生成启用 TLS 的配置，请人工处理"
			return 1
		}
		_mig_check_extra "$_cfg" "$_sel_hy2" "$HY2_TLS_KEYS" "(.tls // {})" "Hysteria2 TLS" || return 1
		jq -e --arg c "$CERT_FILE" --arg k "$KEY_FILE" 'first(.inbounds[]? | select(.type == "hysteria2") | (.tls.certificate_path == $c and .tls.key_path == $k)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 Hysteria2 证书路径与本脚本管理的 $CERT_FILE / $KEY_FILE 不一致；换证书会让已固定指纹的客户端失效，请人工处理"
			return 1
		}
		jq -e 'first(.inbounds[]? | select(.type == "hysteria2") | ((.tls.alpn // ["h3"]) == ["h3"])) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 Hysteria2 的 alpn 与本脚本使用的 h3 不一致，请人工处理"
			return 1
		}
		jq -e 'first(.inbounds[]? | select(.type == "hysteria2") | (.ignore_client_bandwidth == null or .ignore_client_bandwidth == true)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 Hysteria2 关闭了 ignore_client_bandwidth，与本脚本生成的配置不一致，请人工处理"
			return 1
		}
		_l=$(_mig_value "$_cfg" "$_sel_hy2" '.listen') || {
			MIGRATION_UNKNOWN="无法读取既有 Hysteria2 入站的 listen"
			return 1
		}
		if [ -n "$_l" ] && [ "$_l" != 0.0.0.0 ]; then
			_mig_note "Hysteria2 监听地址 $_l 将统一改为 0.0.0.0"
		fi
	fi

	if [ "$_ws_n" -eq 1 ]; then
		_mig_check_extra "$_cfg" "$_sel_ws" "$VLESS_KEYS" "." "VLESS WS 入站" || return 1
		_u=$(_mig_user_count "$_cfg" "$_sel_ws") || {
			MIGRATION_UNKNOWN="无法读取既有 VLESS WS 入站的用户数量"
			return 1
		}
		[ "$_u" -eq 1 ] || {
			MIGRATION_UNKNOWN="既有 VLESS WS 入站包含 $_u 个用户；多用户配置无法自动迁移，请人工处理"
			return 1
		}
		_mig_check_extra "$_cfg" "$_sel_ws" "$VLESS_USER_KEYS" ".users[]" "VLESS WS 用户" || return 1
		jq -e 'first(.inbounds[]? | select(.type == "vless" and (.transport.type? // "") == "ws") | (.users[0].uuid | type == "string" and length > 0)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS WS 入站缺少可用的 UUID，无法无损迁移"
			return 1
		}
		_mig_check_extra "$_cfg" "$_sel_ws" "$VLESS_TRANSPORT_KEYS" "(.transport // {})" "VLESS WS transport" || return 1
		jq -e --argjson want "$VLESS_WS_PORT" 'first(.inbounds[]? | select(.type == "vless" and (.transport.type? // "") == "ws") | (.listen_port == $want)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS WS 端口与本脚本固定的 $VLESS_WS_PORT 不一致；改动会让现有 Cloudflare 路由失效，请人工处理"
			return 1
		}
		jq -e --arg want "$VLESS_WS_PATH" 'first(.inbounds[]? | select(.type == "vless" and (.transport.type? // "") == "ws") | (.transport.path == $want)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS WS 路径与本脚本固定的 $VLESS_WS_PATH 不一致；改动会让现有 Cloudflare 路由失效，请人工处理"
			return 1
		}
		_l=$(_mig_value "$_cfg" "$_sel_ws" '.listen') || {
			MIGRATION_UNKNOWN="无法读取既有 VLESS WS 入站的 listen"
			return 1
		}
		if [ -n "$_l" ] && [ "$_l" != 127.0.0.1 ]; then
			_mig_note "VLESS WS 监听地址 $_l 将收紧为仅回环 127.0.0.1"
		fi
	fi

	# 受管 REALITY（tag reality-in，本脚本生成）严格审计；
	# 卖家旧 REALITY 不在此审计：它会在分类阶段列入停用清单，
	# 用户选择启用 REALITY 时再尽量接管其端口/UUID/私钥/short_id。
	if [ "$_reality_managed_n" -eq 1 ]; then
		_mig_check_extra "$_cfg" "$_sel_reality_managed" "$REALITY_KEYS" "." "VLESS REALITY 入站" || return 1
		_u=$(_mig_user_count "$_cfg" "$_sel_reality_managed") || {
			MIGRATION_UNKNOWN="无法读取既有 VLESS REALITY 入站的用户数量"
			return 1
		}
		[ "$_u" -eq 1 ] || {
			MIGRATION_UNKNOWN="既有 VLESS REALITY 入站包含 $_u 个用户；多用户配置无法自动迁移，请人工处理"
			return 1
		}
		_mig_check_extra "$_cfg" "$_sel_reality_managed" "$REALITY_USER_KEYS" ".users[]" "VLESS REALITY 用户" || return 1
		jq -e 'first(.inbounds[]? | select(.type == "vless" and (.tls.reality.enabled? // false) == true and (.tag // "") == "reality-in") | (.users[0].uuid | type == "string" and length > 0)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS REALITY 入站缺少可用的 UUID，无法无损迁移"
			return 1
		}
		jq -e 'first(.inbounds[]? | select(.type == "vless" and (.tls.reality.enabled? // false) == true and (.tag // "") == "reality-in") | (.users[0].flow == "xtls-rprx-vision")) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS REALITY 入站的 flow 不是 xtls-rprx-vision，与本脚本生成的配置不一致，请人工处理"
			return 1
		}
		jq -e 'first(.inbounds[]? | select(.type == "vless" and (.tls.reality.enabled? // false) == true and (.tag // "") == "reality-in") | (.tls.enabled == true)) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS REALITY 入站未启用 TLS；本脚本只生成启用 TLS 的配置，请人工处理"
			return 1
		}
		_mig_check_extra "$_cfg" "$_sel_reality_managed" "$REALITY_TLS_KEYS" "(.tls // {})" "VLESS REALITY TLS" || return 1
		_mig_check_extra "$_cfg" "$_sel_reality_managed" "$REALITY_OBJ_KEYS" "(.tls.reality // {})" "VLESS REALITY reality" || return 1
		_mig_check_extra "$_cfg" "$_sel_reality_managed" "$REALITY_HANDSHAKE_KEYS" "(.tls.reality.handshake // {})" "VLESS REALITY handshake" || return 1
		jq -e 'first(.inbounds[]? | select(.type == "vless" and (.tls.reality.enabled? // false) == true and (.tag // "") == "reality-in") | ((.tls.server_name | type == "string" and length > 0) and (.tls.reality.handshake.server == .tls.server_name) and (.tls.reality.handshake.server_port == 443))) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS REALITY 的 server_name 与 handshake 不一致（应为同一域名、端口 443），请人工处理"
			return 1
		}
		jq -e 'first(.inbounds[]? | select(.type == "vless" and (.tls.reality.enabled? // false) == true and (.tag // "") == "reality-in") | ((.tls.reality.private_key | type == "string" and length > 0) and ((.tls.reality.short_id // []) | length == 1))) // false' "$_cfg" >/dev/null 2>&1 || {
			MIGRATION_UNKNOWN="既有 VLESS REALITY 入站缺少私钥或 short_id 不为单个，无法无损迁移"
			return 1
		}
		_l=$(_mig_value "$_cfg" "$_sel_reality_managed" '.listen') || {
			MIGRATION_UNKNOWN="无法读取既有 VLESS REALITY 入站的 listen"
			return 1
		}
		if [ -n "$_l" ] && [ "$_l" != 0.0.0.0 ]; then
			_mig_note "VLESS REALITY 监听地址 $_l 将统一改为 0.0.0.0"
		fi
	fi

	return 0
}

# 审阅既有配置；返回 0 表示可继续，非 0 时 MIGRATION_UNKNOWN 给出原因
classify_config() {
	MIGRATION_KIND=none
	MIGRATION_MANAGED=''
	MIGRATION_DISABLED=''
	MIGRATION_UNKNOWN=''
	MIGRATION_NOTES=''
	DISABLED_PORTS=''
	DISCOVERED_SNELL_PSK=''
	DISCOVERED_HY2_PASSWORD=''
	DISCOVERED_HY2_SNI=''
	DISCOVERED_UUID=''
	DISCOVERED_REALITY_UUID=''
	DISCOVERED_REALITY_PRIVATE_KEY=''
	DISCOVERED_REALITY_SHORT_ID=''
	DISCOVERED_REALITY_SNI=''
	DISCOVERED_REALITY_PORT=''
	DISCOVERED_REALITY_MANAGED=no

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
			if [ "$_tag" = reality-in ]; then
				MIGRATION_MANAGED="$MIGRATION_MANAGED
  vless+reality $_tag $_port/tcp（保留）"
				DISCOVERED_REALITY_MANAGED=yes
			else
				MIGRATION_DISABLED="$MIGRATION_DISABLED
  vless+reality $_tag $_port/tcp（启用 REALITY 时可接管其端口/UUID/私钥/short_id）"
				DISABLED_PORTS="$DISABLED_PORTS $_port/tcp"
			fi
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

	if ! mig_audit_config "$_cfg"; then
		return 1
	fi

	DISCOVERED_SNELL_PSK=$(jq -r 'first(.inbounds[]? | select(.type == "snell" and (.version // 0) == 5) | .psk) // ""' "$_cfg")
	DISCOVERED_HY2_PASSWORD=$(jq -r 'first(.inbounds[]? | select(.type == "hysteria2") | .users[0].password) // ""' "$_cfg")
	DISCOVERED_HY2_SNI=$(jq -r 'first(.inbounds[]? | select(.type == "hysteria2") | .tls.server_name) // ""' "$_cfg")
	DISCOVERED_UUID=$(jq -r 'first(.inbounds[]? | select(.type == "vless" and (.transport.type? // "") == "ws") | .users[0].uuid) // ""' "$_cfg")
	# 只有一个 REALITY 入站时才提取接管信息；多个卖家入站全部列入停用清单，不任意接管其中一个
	if [ "${_reality_n:-0}" -eq 1 ]; then
		_sel_reality='.type == "vless" and (.tls.reality.enabled? // false) == true'
		DISCOVERED_REALITY_UUID=$(jq -r "first(.inbounds[]? | select($_sel_reality) | .users[0].uuid) // \"\"" "$_cfg")
		DISCOVERED_REALITY_PRIVATE_KEY=$(jq -r "first(.inbounds[]? | select($_sel_reality) | .tls.reality.private_key) // \"\"" "$_cfg")
		DISCOVERED_REALITY_SHORT_ID=$(jq -r "first(.inbounds[]? | select($_sel_reality) | .tls.reality.short_id[0]) // \"\"" "$_cfg")
		DISCOVERED_REALITY_SNI=$(jq -r "first(.inbounds[]? | select($_sel_reality) | .tls.server_name) // \"\"" "$_cfg")
		DISCOVERED_REALITY_PORT=$(jq -r "first(.inbounds[]? | select($_sel_reality) | .listen_port) // \"\"" "$_cfg")
	elif [ "${_reality_n:-0}" -gt 1 ]; then
		_mig_note "存在 $_reality_n 个既有 REALITY 入站，全部停用且不接管其凭据；启用 REALITY 时将生成新凭据"
	fi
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

	# 受管状态丢失但配置里有本脚本生成的 REALITY 入站时，默认继续启用并沿用其端口/SNI
	if [ "$DISCOVERED_REALITY_MANAGED" = yes ] && [ ! -f "$MANAGED_ENV" ]; then
		REALITY_ENABLED=yes
		if valid_port "$DISCOVERED_REALITY_PORT"; then
			normalize_port "$DISCOVERED_REALITY_PORT"
			REALITY_IN=$NORM_PORT
		fi
		if valid_fqdn "$DISCOVERED_REALITY_SNI"; then
			REALITY_SNI=$DISCOVERED_REALITY_SNI
		fi
	fi

	if [ -n "$MIGRATION_MANAGED" ]; then
		printf '  将保留并重写为受管入站：%s\n' "$MIGRATION_MANAGED"
	fi
	if [ -n "$MIGRATION_NOTES" ]; then
		printf '  迁移时会发生的受管变更：%s\n' "$MIGRATION_NOTES"
	fi
	if [ -n "$MIGRATION_DISABLED" ]; then
		printf '  将停用的既有入站：%s\n' "$MIGRATION_DISABLED"
		warn "以上入站会从新配置中移除，对应端口将不再监听；其余服务与文件保持不变。"
	fi
	if [ -z "$MIGRATION_MANAGED" ] && [ -z "$MIGRATION_DISABLED" ]; then
		ok "既有配置没有可识别的入站，按全新配置处理"
	fi
}
