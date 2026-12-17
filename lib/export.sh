# 客户端导出：Mihomo clash.yaml、Shadowrocket 分享链接与手填字段。
# 全部文件 0600 置于 0700 目录；终端只显示路径、端口与状态，不打印凭据。
# Cloudflare 节点可按「默认优选 IP / 手动输入 IP / 仅原始域名」三种模式导出。

: "${SHLII_CF_IPS_FILE:=$REPO_DIR/cf-ips.txt}"
: "${REALITY_ENABLED:=no}"

CF_IPS_FILE=$SHLII_CF_IPS_FILE
CF_EXPORT_MODE=''
CF_EXPORT_NODES=''

# Cloudflare 节点数：优选 IP 模式按 IP 数量，仅域名模式为 1，未启用为 0
cf_node_count() {
	if [ "$CF_ENABLED" != yes ]; then
		printf '0'
		return 0
	fi
	if [ -z "$CF_EXPORT_NODES" ]; then
		printf '1'
		return 0
	fi
	_n=0
	while IFS=' ' read -r _nm _srv; do
		[ -n "$_nm" ] || continue
		_n=$((_n + 1))
	done <<EOF
$CF_EXPORT_NODES
EOF
	printf '%s' "$_n"
}

export_node_count() {
	_n=1
	if [ "$HY2_ENABLED" = yes ]; then
		_n=$((_n + 1))
	fi
	if [ "$REALITY_ENABLED" = yes ]; then
		_n=$((_n + 1))
	fi
	if [ "$CF_ENABLED" = yes ]; then
		_n=$((_n + $(cf_node_count)))
	fi
	printf '%s' "$_n"
}

# base64 里的 = + / 作为查询参数值需要百分号编码
uri_escape() {
	printf '%s' "$1" | sed -e 's|%|%25|g' -e 's|+|%2B|g' -e 's|/|%2F|g' -e 's|=|%3D|g'
}

_cf_name_taken() {
	while IFS=' ' read -r _a _b; do
		if [ "$_a" = "$1" ]; then
			return 0
		fi
	done <<EOF
$CF_EXPORT_NODES
EOF
	return 1
}

_cf_ip_seen() {
	while IFS=' ' read -r _a _b; do
		if [ "$_b" = "$1" ]; then
			return 0
		fi
	done <<EOF
$CF_EXPORT_NODES
EOF
	return 1
}

# 节点名取 IP 最后一段，如 172.64.52.95 → <前缀>-cf-95；重名时追加序号
cf_node_add() {
	_ip=$1
	_last=${_ip##*.}
	_name="${NODE_PREFIX}-cf-${_last}"
	_i=2
	while _cf_name_taken "$_name"; do
		_name="${NODE_PREFIX}-cf-${_last}-${_i}"
		_i=$((_i + 1))
	done
	CF_EXPORT_NODES="${CF_EXPORT_NODES}${_name} ${_ip}
"
}

cf_export_reset() {
	CF_EXPORT_MODE=''
	CF_EXPORT_NODES=''
}

# 读取默认优选 IP 列表：跳过注释、空行、非法与重复条目
load_default_cf_ips() {
	cf_export_reset
	if [ ! -f "$CF_IPS_FILE" ]; then
		warn "未找到默认优选 IP 列表 $CF_IPS_FILE"
		return 1
	fi
	while IFS= read -r _ln || [ -n "$_ln" ]; do
		_ln=${_ln%%#*}
		_ln=$(printf '%s' "$_ln" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
		[ -n "$_ln" ] || continue
		if ! valid_ipv4 "$_ln"; then
			warn "忽略 $CF_IPS_FILE 中的非法 IP：$_ln"
			continue
		fi
		if _cf_ip_seen "$_ln"; then
			warn "忽略 $CF_IPS_FILE 中的重复 IP：$_ln"
			continue
		fi
		cf_node_add "$_ln"
	done < "$CF_IPS_FILE"
	if [ -z "$CF_EXPORT_NODES" ]; then
		warn "$CF_IPS_FILE 中没有可用 IP"
		return 1
	fi
	ok "已载入 $(cf_node_count) 个默认优选 IP"
	return 0
}

ask_manual_cf_ips() {
	cf_export_reset
	printf '  逐行输入优选 IPv4，直接回车结束输入。\n' >&2
	while :; do
		ask "优选 IP（回车结束）" ''
		[ -n "$REPLY_VALUE" ] || break
		if ! valid_ipv4 "$REPLY_VALUE"; then
			warn "不是合法 IPv4：$REPLY_VALUE"
			continue
		fi
		if _cf_ip_seen "$REPLY_VALUE"; then
			ok "已存在，忽略重复：$REPLY_VALUE"
			continue
		fi
		cf_node_add "$REPLY_VALUE"
	done
	if [ -z "$CF_EXPORT_NODES" ]; then
		die "没有输入任何有效 IP；如只需原始域名节点，请选择模式 3"
	fi
	ok "已录入 $(cf_node_count) 个优选 IP"
}

ask_cf_export_mode() {
	cf_export_reset
	if [ "$CF_ENABLED" != yes ]; then
		CF_EXPORT_MODE=none
		return 0
	fi
	printf '  Cloudflare 节点导出模式：\n' >&2
	printf '    1) 默认优选 IP（%s）\n' "$CF_IPS_FILE" >&2
	printf '    2) 手动输入 IP\n' >&2
	printf '    3) 仅原始域名\n' >&2
	while :; do
		ask "请选择导出模式" "1"
		case "$REPLY_VALUE" in
		1)
			if load_default_cf_ips; then
				CF_EXPORT_MODE=default
			else
				warn "默认优选 IP 不可用，本次改为仅原始域名"
				cf_export_reset
				CF_EXPORT_MODE=domain
			fi
			return 0
			;;
		2)
			ask_manual_cf_ips
			CF_EXPORT_MODE=manual
			return 0
			;;
		3)
			CF_EXPORT_MODE=domain
			return 0
			;;
		*)
			warn "请输入 1、2 或 3"
			;;
		esac
	done
}

cf_export_mode_label() {
	case "$CF_EXPORT_MODE" in
	default) printf '默认优选 IP' ;;
	manual) printf '手动输入 IP' ;;
	domain) printf '仅原始域名' ;;
	none) printf '未启用 Cloudflare' ;;
	*)
		if [ -n "$CF_EXPORT_NODES" ]; then
			printf '优选 IP'
		else
			printf '仅原始域名'
		fi
		;;
	esac
}

# 逐行输出 "<节点名> <server>"；未选择模式或列表为空时退化为单个域名节点
cf_node_records() {
	if [ "$CF_ENABLED" != yes ]; then
		return 0
	fi
	if [ -z "$CF_EXPORT_NODES" ]; then
		printf '%s %s\n' "$(url_encode "${NODE_PREFIX}-cf")" "$CF_HOSTNAME"
		return 0
	fi
	printf '%s' "$CF_EXPORT_NODES"
}

export_clients() {
	phase "生成本机客户端导出"
	ensure_dir "$EXPORT_DIR" 0700 || die "无法创建 $EXPORT_DIR"

	N_SNELL=$(url_encode "${NODE_PREFIX}-snell")
	N_HY2=$(url_encode "${NODE_PREFIX}-hy2")
	N_REALITY=$(url_encode "${NODE_PREFIX}-reality")
	_addr_uri=$(addr_for_uri "$PUBLIC_ADDR")

	{
		printf '# 由 shlii-apline3.23 生成；含真实凭据，请勿分享或提交到仓库\n'
		printf 'mixed-port: 7890\n'
		printf 'allow-lan: false\n'
		printf 'mode: rule\n'
		printf 'log-level: info\n'
		printf 'proxies:\n'
		printf '  - name: "%s"\n' "$N_SNELL"
		printf '    type: snell\n'
		printf '    server: "%s"\n' "$PUBLIC_ADDR"
		printf '    port: %s\n' "$TCP_OUT"
		printf '    psk: "%s"\n' "$SNELL_PSK"
		printf '    version: 4\n'
		printf '    udp: true\n'
		printf '    reuse: true\n'
		if [ "$HY2_ENABLED" = yes ]; then
			printf '  - name: "%s"\n' "$N_HY2"
			printf '    type: hysteria2\n'
			printf '    server: "%s"\n' "$PUBLIC_ADDR"
			printf '    port: %s\n' "$UDP_OUT"
			printf '    password: "%s"\n' "$HY2_PASSWORD"
			printf '    sni: "%s"\n' "$HY2_SNI"
			printf '    skip-cert-verify: false\n'
			printf '    fingerprint: "%s"\n' "$CERT_FINGERPRINT"
			printf '    alpn:\n'
			printf '      - h3\n'
		fi
		if [ "$REALITY_ENABLED" = yes ]; then
			printf '  - name: "%s"\n' "$N_REALITY"
			printf '    type: vless\n'
			printf '    server: "%s"\n' "$PUBLIC_ADDR"
			printf '    port: %s\n' "$REALITY_OUT"
			printf '    uuid: "%s"\n' "$REALITY_UUID"
			printf '    network: tcp\n'
			printf '    tls: true\n'
			printf '    udp: false\n'
			printf '    flow: xtls-rprx-vision\n'
			printf '    servername: "%s"\n' "$REALITY_SNI"
			printf '    client-fingerprint: chrome\n'
			printf '    reality-opts:\n'
			printf '      public-key: "%s"\n' "$REALITY_PUBLIC_KEY"
			printf '      short-id: "%s"\n' "$REALITY_SHORT_ID"
		fi
		cf_node_records | while IFS=' ' read -r _nm _srv; do
			[ -n "$_nm" ] || continue
			printf '  - name: "%s"\n' "$_nm"
			printf '    type: vless\n'
			printf '    server: "%s"\n' "$_srv"
			printf '    port: 443\n'
			printf '    uuid: "%s"\n' "$VLESS_UUID"
			printf '    udp: true\n'
			printf '    tls: true\n'
			printf '    servername: "%s"\n' "$CF_HOSTNAME"
			printf '    network: ws\n'
			printf '    ws-opts:\n'
			printf '      path: %s\n' "$VLESS_WS_PATH"
			printf '      headers:\n'
			printf '        Host: "%s"\n' "$CF_HOSTNAME"
		done
		printf 'proxy-groups:\n'
		printf '  - name: PROXY\n'
		printf '    type: select\n'
		printf '    proxies:\n'
		printf '      - %s\n' "$N_SNELL"
		if [ "$HY2_ENABLED" = yes ]; then
			printf '      - %s\n' "$N_HY2"
		fi
		if [ "$REALITY_ENABLED" = yes ]; then
			printf '      - %s\n' "$N_REALITY"
		fi
		cf_node_records | while IFS=' ' read -r _nm _srv; do
			[ -n "$_nm" ] || continue
			printf '      - %s\n' "$_nm"
		done
		printf 'rules:\n'
		printf '  - MATCH,PROXY\n'
	} | write_private_file "$EXPORT_DIR/clash.yaml" 600 || die "无法写入 $EXPORT_DIR/clash.yaml"

	_snell_b64=$(base64_one_line "chacha20-ietf-poly1305:$SNELL_PSK@$_addr_uri:$TCP_OUT")
	{
		printf '# Shadowrocket 分享链接；含真实凭据，请勿分享或提交到仓库\n'
		printf '# Snell：客户端版本 4，端口为厂商映射的外部 TCP 端口\n'
		printf 'snell://%s?tfo=0&version=4#%s\n' "$_snell_b64" "$N_SNELL"
		if [ "$HY2_ENABLED" = yes ]; then
			printf '# Hysteria2：pinSHA256 为证书 SHA256 指纹（base64 形式，待实测）\n'
			printf 'hysteria2://%s@%s:%s?sni=%s&alpn=h3&pinSHA256=%s#%s\n' \
				"$HY2_PASSWORD" "$_addr_uri" "$UDP_OUT" "$HY2_SNI" "$(uri_escape "$CERT_PIN_B64")" "$N_HY2"
		fi
		if [ "$REALITY_ENABLED" = yes ]; then
			printf '# VLESS REALITY：直连外部 TCP 端口，SNI %s\n' "$REALITY_SNI"
			printf 'vless://%s@%s:%s?encryption=none&security=reality&sni=%s&pbk=%s&sid=%s&fp=chrome&flow=xtls-rprx-vision&type=tcp#%s\n' \
				"$REALITY_UUID" "$_addr_uri" "$REALITY_OUT" "$REALITY_SNI" \
				"$REALITY_PUBLIC_KEY" "$REALITY_SHORT_ID" "$N_REALITY"
		fi
		if [ "$CF_ENABLED" = yes ]; then
			printf '# VLESS WS：经 Cloudflare，端口 443，SNI 与 Host 均为 %s，路径 %s\n' \
				"$CF_HOSTNAME" "$VLESS_WS_PATH"
			cf_node_records | while IFS=' ' read -r _nm _srv; do
				[ -n "$_nm" ] || continue
				printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&type=ws&host=%s&path=%s#%s\n' \
					"$VLESS_UUID" "$_srv" "$CF_HOSTNAME" "$CF_HOSTNAME" \
					"$(uri_escape "$VLESS_WS_PATH")" "$_nm"
			done
		fi
	} | write_private_file "$EXPORT_DIR/shadowrocket.txt" 600 || die "无法写入 $EXPORT_DIR/shadowrocket.txt"

	{
		printf '# 手填字段；与分享链接等价地敏感，请勿分享\n'
		printf '\n[Snell]\n'
		printf '  服务器地址：%s\n' "$PUBLIC_ADDR"
		printf '  端口（厂商映射的外部 TCP 端口）：%s\n' "$TCP_OUT"
		printf '  PSK：%s\n' "$SNELL_PSK"
		printf '  客户端版本：4（服务端为 5；官方说明 v5 线协议与 v4 一致）\n'
		printf '  加密：chacha20-ietf-poly1305\n'
		printf '  Mihomo 附加字段：udp: true、reuse: true\n'
		if [ "$HY2_ENABLED" = yes ]; then
			printf '\n[Hysteria2]\n'
			printf '  服务器地址：%s\n' "$PUBLIC_ADDR"
			printf '  端口（厂商映射的外部 UDP 端口）：%s\n' "$UDP_OUT"
			printf '  密码：%s\n' "$HY2_PASSWORD"
			printf '  SNI：%s\n' "$HY2_SNI"
			printf '  ALPN：h3\n'
			printf '  证书校验：固定下列 SHA256 指纹，不要使用跳过校验\n'
			printf '  指纹（冒号十六进制，Mihomo fingerprint）：%s\n' "$CERT_FINGERPRINT"
			printf '  pinSHA256（base64 形式，待实测）：%s\n' "$CERT_PIN_B64"
			printf '  pinSHA256（十六进制形式，待实测）：%s\n' "$CERT_PIN_HEX"
		fi
		if [ "$REALITY_ENABLED" = yes ]; then
			printf '\n[VLESS REALITY]\n'
			printf '  服务器地址：%s\n' "$PUBLIC_ADDR"
			printf '  端口（厂商映射的外部 TCP 端口）：%s\n' "$REALITY_OUT"
			printf '  UUID：%s\n' "$REALITY_UUID"
			printf '  传输：TCP；TLS：REALITY；flow：xtls-rprx-vision\n'
			printf '  SNI / servername：%s\n' "$REALITY_SNI"
			printf '  公钥（public-key / pbk）：%s\n' "$REALITY_PUBLIC_KEY"
			printf '  short-id：%s\n' "$REALITY_SHORT_ID"
			printf '  客户端指纹：chrome\n'
		fi
		if [ "$CF_ENABLED" = yes ]; then
			printf '\n[VLESS WS，经 Cloudflare]\n'
			printf '  导出模式：%s\n' "$(cf_export_mode_label)"
			printf '  端口：443\n'
			printf '  UUID：%s\n' "$VLESS_UUID"
			printf '  TLS：开启并保持证书校验（不要跳过）；SNI：%s\n' "$CF_HOSTNAME"
			printf '  传输：WebSocket；路径：%s；Host：%s\n' "$VLESS_WS_PATH" "$CF_HOSTNAME"
			printf '  节点列表（名称 → server）：\n'
			cf_node_records | while IFS=' ' read -r _nm _srv; do
				[ -n "$_nm" ] || continue
				printf '    %s → %s\n' "$_nm" "$_srv"
			done
			printf '\n[Cloudflare 后台]\n'
			printf '  公共 hostname：%s\n' "$CF_HOSTNAME"
			printf '  Service URL：http://127.0.0.1:%s\n' "$VLESS_WS_PORT"
			printf '  注意：旧 origin 若仍指向 44444 或带有路径匹配规则，需要在后台自行修正\n'
		else
			printf '\n[Cloudflare]\n'
			printf '  本次未启用 Cloudflare：未创建 VLESS WS 入站，未生成对应节点\n'
		fi
	} | write_private_file "$EXPORT_DIR/manual-fields.txt" 600 || die "无法写入 $EXPORT_DIR/manual-fields.txt"

	ok "已生成 $(export_node_count) 个节点的导出文件"
}

print_export_summary() {
	printf '  导出目录：%s（0700，文件 0600）\n' "$EXPORT_DIR"
	printf '    clash.yaml（%s 个节点）\n' "$(export_node_count)"
	printf '    shadowrocket.txt\n'
	printf '    manual-fields.txt\n'
	printf '  外部端口：TCP %s' "$TCP_OUT"
	if [ "$HY2_ENABLED" = yes ]; then
		printf '，UDP %s' "$UDP_OUT"
	fi
	if [ "$REALITY_ENABLED" = yes ]; then
		printf '，REALITY TCP %s' "$REALITY_OUT"
	fi
	printf '\n'
	if [ "$REALITY_ENABLED" = yes ]; then
		printf '  VLESS REALITY：%s:%s，SNI %s\n' "$PUBLIC_ADDR" "$REALITY_OUT" "$REALITY_SNI"
	fi
	if [ "$CF_ENABLED" = yes ]; then
		printf '  Cloudflare：%s → http://127.0.0.1:%s%s（%s，%s 个节点）\n' \
			"$CF_HOSTNAME" "$VLESS_WS_PORT" "$VLESS_WS_PATH" \
			"$(cf_export_mode_label)" "$(cf_node_count)"
	else
		printf '  Cloudflare：未启用（无 VLESS WS 节点）\n'
	fi
}
