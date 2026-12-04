# 客户端导出：Mihomo clash.yaml、Shadowrocket 分享链接与手填字段。
# 全部文件 0600 置于 0700 目录；终端只显示路径、端口与状态，不打印凭据。

export_node_count() {
	_n=1
	if [ "$HY2_ENABLED" = yes ]; then
		_n=$((_n + 1))
	fi
	if [ "$CF_ENABLED" = yes ]; then
		_n=$((_n + 1))
	fi
	printf '%s' "$_n"
}

# base64 里的 = + / 作为查询参数值需要百分号编码
uri_escape() {
	printf '%s' "$1" | sed -e 's|%|%25|g' -e 's|+|%2B|g' -e 's|/|%2F|g' -e 's|=|%3D|g'
}

export_clients() {
	phase "生成本机客户端导出"
	ensure_dir "$EXPORT_DIR" 0700 || die "无法创建 $EXPORT_DIR"

	N_SNELL=$(url_encode "${NODE_PREFIX}-snell")
	N_HY2=$(url_encode "${NODE_PREFIX}-hy2")
	N_CF=$(url_encode "${NODE_PREFIX}-cf")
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
		if [ "$CF_ENABLED" = yes ]; then
			printf '  - name: "%s"\n' "$N_CF"
			printf '    type: vless\n'
			printf '    server: "%s"\n' "$CF_HOSTNAME"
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
		fi
		printf 'proxy-groups:\n'
		printf '  - name: PROXY\n'
		printf '    type: select\n'
		printf '    proxies:\n'
		printf '      - %s\n' "$N_SNELL"
		if [ "$HY2_ENABLED" = yes ]; then
			printf '      - %s\n' "$N_HY2"
		fi
		if [ "$CF_ENABLED" = yes ]; then
			printf '      - %s\n' "$N_CF"
		fi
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
		if [ "$CF_ENABLED" = yes ]; then
			printf '# VLESS WS：经 Cloudflare，路径 %s\n' "$VLESS_WS_PATH"
			printf 'vless://%s@%s:443?encryption=none&security=tls&sni=%s&type=ws&host=%s&path=%%2Fcf#%s\n' \
				"$VLESS_UUID" "$CF_HOSTNAME" "$CF_HOSTNAME" "$CF_HOSTNAME" "$N_CF"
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
		if [ "$CF_ENABLED" = yes ]; then
			printf '\n[VLESS WS，经 Cloudflare]\n'
			printf '  服务器：%s\n' "$CF_HOSTNAME"
			printf '  端口：443\n'
			printf '  UUID：%s\n' "$VLESS_UUID"
			printf '  TLS：开启；SNI：%s\n' "$CF_HOSTNAME"
			printf '  传输：WebSocket；路径：%s；Host：%s\n' "$VLESS_WS_PATH" "$CF_HOSTNAME"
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
		printf '，UDP %s\n' "$UDP_OUT"
	else
		printf '（未启用 UDP Hysteria2）\n'
	fi
	if [ "$CF_ENABLED" = yes ]; then
		printf '  Cloudflare：%s → http://127.0.0.1:%s%s\n' "$CF_HOSTNAME" "$VLESS_WS_PORT" "$VLESS_WS_PATH"
	else
		printf '  Cloudflare：未启用（无 VLESS WS 节点）\n'
	fi
}
