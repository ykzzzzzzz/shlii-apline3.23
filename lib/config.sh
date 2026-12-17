# 凭据生成、TLS 证书、最小 sing-box 配置与候选校验。

CERT_FINGERPRINT=''
CERT_PIN_B64=''
CERT_PIN_HEX=''
: "${DISCOVERED_REALITY_UUID:=}"
: "${DISCOVERED_REALITY_PRIVATE_KEY:=}"
: "${DISCOVERED_REALITY_SHORT_ID:=}"
CERT_CHOICE=''
CERT_SRC_CERT=''
CERT_SRC_KEY=''

gen_snell_psk() { openssl rand -hex 32; }
gen_hy2_password() { openssl rand -hex 16; }

gen_uuid() {
	_b=${CANDIDATE_BIN:-$BIN_PATH}
	if [ -x "$_b" ]; then
		_u=$("$_b" generate uuid 2>/dev/null | tr -d '[:space:]') || _u=''
		if valid_uuid "$_u"; then
			printf '%s' "$_u"
			return 0
		fi
	fi
	if [ -r /proc/sys/kernel/random/uuid ]; then
		_u=$(cat /proc/sys/kernel/random/uuid)
		if valid_uuid "$_u"; then
			printf '%s' "$_u"
			return 0
		fi
	fi
	die "无法生成 UUID：既没有可用的 sing-box，也没有 /proc/sys/kernel/random/uuid"
}

# REALITY 密钥用已是依赖的 openssl 生成 X25519 密钥对：
# 私钥只在 shell 变量里流转，不落临时文件、不进 argv/环境变量/日志。
# sing-box 的 private_key/public_key 是 32 字节原始密钥的 base64url（无填充）。
_b64url_encode() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }

_b64url_decode() {
	_s=$(printf '%s' "$1" | tr -- '-_' '+/')
	while [ $(( ${#_s} % 4 )) -ne 0 ]; do
		_s="${_s}="
	done
	printf '%s' "$_s" | openssl base64 -d -A 2>/dev/null
}

# 生成新密钥对并写入 REALITY_PRIVATE_KEY / REALITY_PUBLIC_KEY
gen_reality_keypair() {
	_pem=$(openssl genpkey -algorithm X25519 2>/dev/null) || die "生成 REALITY X25519 密钥对失败"
	_priv=$(printf '%s' "$_pem" | openssl pkey -outform DER 2>/dev/null | tail -c 32 | _b64url_encode)
	_pub=$(printf '%s' "$_pem" | openssl pkey -pubout -outform DER 2>/dev/null | tail -c 32 | _b64url_encode)
	_pem=''
	if ! valid_reality_key "$_priv" || ! valid_reality_key "$_pub"; then
		die "生成的 REALITY 密钥格式异常，已中止"
	fi
	REALITY_PRIVATE_KEY=$_priv
	REALITY_PUBLIC_KEY=$_pub
}

# 由既有私钥推导公钥（接管卖家/既有 REALITY 入站时，配置里只有私钥）：
# 把 32 字节原始私钥拼回 PKCS#8 DER 前缀，交给 openssl 导出公钥。
reality_public_from_private() {
	valid_reality_key "$1" || return 1
	_pub=$(
		{
			printf '\060\056\002\001\000\060\005\006\003\053\145\156\004\042\004\040'
			_b64url_decode "$1"
		} | openssl pkey -inform DER -pubout -outform DER 2>/dev/null | tail -c 32 | _b64url_encode
	)
	valid_reality_key "$_pub" || return 1
	printf '%s' "$_pub"
}

gen_reality_short_id() { openssl rand -hex 8; }

# 仅在显式 --rotate 或缺少凭据时生成；沿用受管状态或既有配置中的值
resolve_credentials() {
	if [ "$ROTATE" = yes ]; then
		SNELL_PSK=$(gen_snell_psk)
		ok "已按 --rotate 更换 Snell PSK"
	elif [ -n "$SNELL_PSK" ]; then
		ok "沿用受管状态中的 Snell PSK"
	elif [ -n "$DISCOVERED_SNELL_PSK" ]; then
		SNELL_PSK=$DISCOVERED_SNELL_PSK
		ok "沿用既有配置中的 Snell PSK"
	else
		SNELL_PSK=$(gen_snell_psk)
		ok "已生成新的 Snell PSK"
	fi

	if [ "$HY2_ENABLED" = yes ]; then
		if [ "$ROTATE" = yes ]; then
			HY2_PASSWORD=$(gen_hy2_password)
			ok "已按 --rotate 更换 Hysteria2 密码"
		elif [ -n "$HY2_PASSWORD" ]; then
			ok "沿用受管状态中的 Hysteria2 密码"
		elif [ -n "$DISCOVERED_HY2_PASSWORD" ]; then
			HY2_PASSWORD=$DISCOVERED_HY2_PASSWORD
			ok "沿用既有配置中的 Hysteria2 密码"
		else
			HY2_PASSWORD=$(gen_hy2_password)
			ok "已生成新的 Hysteria2 密码"
		fi
	fi

	if [ "$REALITY_ENABLED" = yes ]; then
		if [ "$ROTATE" = yes ]; then
			REALITY_UUID=$(gen_uuid)
			gen_reality_keypair
			REALITY_SHORT_ID=$(gen_reality_short_id)
			ok "已按 --rotate 更换 REALITY UUID、密钥对与 short_id"
		else
			if valid_uuid "$REALITY_UUID"; then
				ok "沿用受管状态中的 REALITY UUID"
			elif valid_uuid "$DISCOVERED_REALITY_UUID"; then
				REALITY_UUID=$DISCOVERED_REALITY_UUID
				ok "沿用既有 REALITY 入站的 UUID"
			else
				REALITY_UUID=$(gen_uuid)
				ok "已生成新的 REALITY UUID"
			fi
			if valid_reality_key "$REALITY_PRIVATE_KEY"; then
				# 公钥始终由私钥推导，避免受管状态里公私钥不一致时导出错误公钥
				REALITY_PUBLIC_KEY=$(reality_public_from_private "$REALITY_PRIVATE_KEY") ||
					die "无法由受管状态中的 REALITY 私钥推导公钥，已中止"
				ok "沿用受管状态中的 REALITY 密钥对"
			elif valid_reality_key "$DISCOVERED_REALITY_PRIVATE_KEY"; then
				REALITY_PRIVATE_KEY=$DISCOVERED_REALITY_PRIVATE_KEY
				REALITY_PUBLIC_KEY=$(reality_public_from_private "$REALITY_PRIVATE_KEY") ||
					die "无法由既有 REALITY 入站的私钥推导公钥，已中止"
				ok "沿用既有 REALITY 入站的密钥对"
			else
				if [ -n "$DISCOVERED_REALITY_PRIVATE_KEY" ]; then
					warn "既有 REALITY 私钥格式无法识别，将生成新的密钥对（旧客户端需更新公钥）"
				fi
				gen_reality_keypair
				ok "已生成新的 REALITY 密钥对"
			fi
			if valid_short_id "$REALITY_SHORT_ID"; then
				ok "沿用受管状态中的 REALITY short_id"
			elif valid_short_id "$DISCOVERED_REALITY_SHORT_ID"; then
				REALITY_SHORT_ID=$DISCOVERED_REALITY_SHORT_ID
				ok "沿用既有 REALITY 入站的 short_id"
			else
				REALITY_SHORT_ID=$(gen_reality_short_id)
				ok "已生成新的 REALITY short_id"
			fi
		fi
	fi
}

cert_pins() {
	CERT_FINGERPRINT=$(openssl x509 -noout -fingerprint -sha256 -in "$CERT_FILE" 2>/dev/null | sed 's/^.*=//')
	CERT_PIN_B64=$(openssl x509 -outform der -in "$CERT_FILE" 2>/dev/null | openssl dgst -sha256 -binary | base64_stream)
	CERT_PIN_HEX=$(openssl x509 -outform der -in "$CERT_FILE" 2>/dev/null | openssl dgst -sha256 -binary | od -An -tx1 -v | tr -d ' \n')
	[ -n "$CERT_FINGERPRINT" ] || die "无法计算 $CERT_FILE 的 SHA256 指纹"
}

cert_selfsigned() {
	ensure_dir "$CONF_DIR" 0700 || die "无法创建 $CONF_DIR"
	_c="$CERT_FILE.tmp.$$"
	_k="$KEY_FILE.tmp.$$"
	if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
		-keyout "$_k" -out "$_c" -days 3650 \
		-subj "/CN=$HY2_SNI" -addext "subjectAltName=DNS:$HY2_SNI" >/dev/null 2>&1; then
		rm -f "$_c" "$_k"
		die "生成自签证书失败"
	fi
	chmod 600 "$_c" "$_k"
	mv -f "$_c" "$CERT_FILE"
	mv -f "$_k" "$KEY_FILE"
	CERT_MODE=selfsigned
	ok "已生成自签证书（有效期 3650 天）"
}

cert_from_user() {
	_c=$1
	_k=$2
	[ -f "$_c" ] || {
		warn "未找到证书文件 $_c"
		return 1
	}
	[ -f "$_k" ] || {
		warn "未找到私钥文件 $_k"
		return 1
	}
	openssl x509 -noout -in "$_c" >/dev/null 2>&1 || {
		warn "证书无法解析：$_c"
		return 1
	}
	openssl pkey -in "$_k" -noout >/dev/null 2>&1 || {
		warn "私钥无法解析：$_k"
		return 1
	}
	_pub1=$(openssl x509 -noout -pubkey -in "$_c" 2>/dev/null | openssl md5)
	_pub2=$(openssl pkey -in "$_k" -pubout 2>/dev/null | openssl md5)
	if [ "$_pub1" != "$_pub2" ]; then
		warn "证书与私钥不匹配"
		return 1
	fi
	if ! openssl x509 -noout -ext subjectAltName -in "$_c" 2>/dev/null | grep -q "$HY2_SNI"; then
		warn "证书 SAN 中未找到 $HY2_SNI；客户端固定指纹时仍可连接，请确认该证书用途"
	fi
	ensure_dir "$CONF_DIR" 0700 || return 1
	cp "$_c" "$CERT_FILE.tmp.$$" && chmod 600 "$CERT_FILE.tmp.$$" && mv -f "$CERT_FILE.tmp.$$" "$CERT_FILE" || return 1
	cp "$_k" "$KEY_FILE.tmp.$$" && chmod 600 "$KEY_FILE.tmp.$$" && mv -f "$KEY_FILE.tmp.$$" "$KEY_FILE" || return 1
	CERT_MODE=provided
	ok "已采用用户提供的证书"
	return 0
}

# 证书来源在确认前的提问阶段已选定（CERT_CHOICE），这里只做生成、校验与落盘
ensure_cert() {
	CERT_FINGERPRINT=''
	CERT_PIN_B64=''
	CERT_PIN_HEX=''
	if [ "$HY2_ENABLED" != yes ]; then
		return 0
	fi
	phase "准备 Hysteria2 TLS 证书"
	case "$CERT_CHOICE" in
	reuse)
		CERT_MODE=reuse
		if ! openssl x509 -noout -ext subjectAltName -in "$CERT_FILE" 2>/dev/null | grep -q "$HY2_SNI"; then
			warn "既有证书 SAN 中未找到 $HY2_SNI；客户端固定指纹时仍可连接，请确认该证书用途"
		fi
		ok "复用已有证书 $CERT_FILE"
		;;
	selfsigned)
		cert_selfsigned
		;;
	provided)
		cert_from_user "$CERT_SRC_CERT" "$CERT_SRC_KEY" || die "提供的证书不可用，未应用任何更改"
		;;
	*)
		die "内部错误：未知的证书来源 ${CERT_CHOICE:-未选择}"
		;;
	esac
	cert_pins
	ok "证书 SHA256 指纹：$CERT_FINGERPRINT"
}

render_config() {
	_out=$1
	{
		printf '{\n'
		printf '  "log": { "level": "info", "timestamp": true },\n'
		printf '  "dns": {\n'
		printf '    "servers": [ { "type": "local", "tag": "dns-local" } ],\n'
		printf '    "final": "dns-local",\n'
		printf '    "strategy": "prefer_ipv4"\n'
		printf '  },\n'
		printf '  "inbounds": [\n'
		printf '    {\n'
		printf '      "type": "snell",\n'
		printf '      "tag": "snell-in",\n'
		printf '      "listen": "0.0.0.0",\n'
		printf '      "listen_port": %s,\n' "$TCP_IN"
		printf '      "version": 5,\n'
		printf '      "psk": "%s"\n' "$SNELL_PSK"
		printf '    }'
		if [ "$HY2_ENABLED" = yes ]; then
			printf ',\n'
			printf '    {\n'
			printf '      "type": "hysteria2",\n'
			printf '      "tag": "hy2-in",\n'
			printf '      "listen": "0.0.0.0",\n'
			printf '      "listen_port": %s,\n' "$UDP_IN"
			printf '      "users": [ { "name": "default", "password": "%s" } ],\n' "$HY2_PASSWORD"
			printf '      "ignore_client_bandwidth": true,\n'
			printf '      "tls": {\n'
			printf '        "enabled": true,\n'
			printf '        "server_name": "%s",\n' "$HY2_SNI"
			printf '        "alpn": [ "h3" ],\n'
			printf '        "certificate_path": "%s",\n' "$CERT_FILE"
			printf '        "key_path": "%s"\n' "$KEY_FILE"
			printf '      }\n'
			printf '    }'
		fi
		if [ "$REALITY_ENABLED" = yes ]; then
			printf ',\n'
			printf '    {\n'
			printf '      "type": "vless",\n'
			printf '      "tag": "reality-in",\n'
			printf '      "listen": "0.0.0.0",\n'
			printf '      "listen_port": %s,\n' "$REALITY_IN"
			printf '      "users": [ { "name": "default", "uuid": "%s", "flow": "xtls-rprx-vision" } ],\n' "$REALITY_UUID"
			printf '      "tls": {\n'
			printf '        "enabled": true,\n'
			printf '        "server_name": "%s",\n' "$REALITY_SNI"
			printf '        "reality": {\n'
			printf '          "enabled": true,\n'
			printf '          "handshake": { "server": "%s", "server_port": 443 },\n' "$REALITY_SNI"
			printf '          "private_key": "%s",\n' "$REALITY_PRIVATE_KEY"
			printf '          "short_id": [ "%s" ]\n' "$REALITY_SHORT_ID"
			printf '        }\n'
			printf '      }\n'
			printf '    }'
		fi
		if [ "$CF_ENABLED" = yes ]; then
			printf ',\n'
			printf '    {\n'
			printf '      "type": "vless",\n'
			printf '      "tag": "vless-ws-in",\n'
			printf '      "listen": "127.0.0.1",\n'
			printf '      "listen_port": %s,\n' "$VLESS_WS_PORT"
			printf '      "users": [ { "name": "default", "uuid": "%s" } ],\n' "$VLESS_UUID"
			printf '      "transport": { "type": "ws", "path": "%s" }\n' "$VLESS_WS_PATH"
			printf '    }'
		fi
		printf '\n'
		printf '  ],\n'
		printf '  "outbounds": [ { "type": "direct", "tag": "direct" } ],\n'
		printf '  "route": {\n'
		printf '    "final": "direct",\n'
		printf '    "default_domain_resolver": { "server": "dns-local", "strategy": "prefer_ipv4" }\n'
		printf '  }\n'
		printf '}\n'
	} | write_private_file "$_out" 600
}

stage_and_check_config() {
	phase "生成并校验候选配置"
	render_config "$CANDIDATE_CONF" || die "无法写入候选配置 $CANDIDATE_CONF"
	_bin=${CANDIDATE_BIN:-$BIN_PATH}
	[ -x "$_bin" ] || die "没有可用于校验的 sing-box 二进制"
	ensure_dir "$WORK_DIR" 0700 || die "无法创建工作目录 $WORK_DIR"
	if ! "$_bin" check -c "$CANDIDATE_CONF" > "$WORK_DIR/check.out" 2>&1; then
		warn "候选配置未通过校验（输出已脱敏）："
		redact < "$WORK_DIR/check.out" | sed 's/^/    /' >&2
		die "候选配置校验失败，未应用任何更改"
	fi
	ok "候选配置通过 check：$CANDIDATE_CONF"
}

apply_config() {
	mv -f "$CANDIDATE_CONF" "$CONF_FILE" || die "无法切换到新配置 $CONF_FILE"
	chmod 600 "$CONF_FILE"
	ok "已启用配置 $CONF_FILE"
}
