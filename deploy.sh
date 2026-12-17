#!/bin/sh
# 一键部署：Alpine 3.21 / 3.23 x86_64 NAT VPS 上的 sing-box（Snell / 可选 Hysteria2 / 可选 VLESS REALITY / VLESS-WS）与 cloudflared。
# 用法：sh ./deploy.sh [--rotate] [--version] [--help]
set -eu

REPO_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)

. "$REPO_DIR/versions.env"
. "$REPO_DIR/lib/common.sh"
. "$REPO_DIR/lib/state.sh"
. "$REPO_DIR/lib/preflight.sh"
. "$REPO_DIR/lib/install.sh"
. "$REPO_DIR/lib/config.sh"
. "$REPO_DIR/lib/tunnel.sh"
. "$REPO_DIR/lib/service.sh"
. "$REPO_DIR/lib/verify.sh"
. "$REPO_DIR/lib/export.sh"

APPLY_ACTIVE=no
CLEANED=no
BACKUP_DIR=''

usage() {
	cat <<'EOF'
用法：sh ./deploy.sh [选项]

选项：
  --rotate       显式更换 Snell PSK、Hysteria2 密码、REALITY UUID/密钥对/short_id 与自签证书（默认沿用既有凭据）
  --export-only  只重新生成客户端导出：不重装、不重启服务、不更换凭据
  --version      显示脚本版本
  -h, --help     显示本帮助

流程：只读预检 → 既有部署审阅 → 交互提问 → 摘要确认 → 备份 → 准备并校验候选
      → 应用 → 服务器自检 → 登记开机自启 → 生成本机客户端导出

交互提问会依次确认：是否启用 UDP Hysteria2、是否启用 Cloudflare Tunnel（不启用则跳过
cloudflared、hostname、UUID、VLESS WS 入站与对应导出节点）、是否启用 VLESS REALITY
（默认否；启用时确认内部/外部 TCP 端口与 SNI，SNI 默认 www.npmjs.com）、端口、公网入口地址、
节点名前缀，以及 Cloudflare 节点导出模式（默认优选 IP / 手动输入 IP / 仅原始域名）。

--export-only 只读取 $MANAGED_ENV 里的既有参数与凭据并重写 $EXPORT_DIR，不会触碰
sing-box 配置、二进制、服务、Cloudflare Tunnel 与厂商映射；不能与 --rotate 同用。

备份完成后即进入事务保护：此后对证书、候选二进制、Tunnel token、配置、服务定义与
自启状态的每一处修改都在回滚范围内，直到整次部署成功结束才关闭保护。

脚本不会修改厂商面板端口映射，也不会修改 Cloudflare 路由或 DNS。
EOF
}

cleanup() {
	if [ "$CLEANED" = yes ]; then
		return 0
	fi
	CLEANED=yes
	restore_tty
	TOKEN_NEW=''
	if [ "$APPLY_ACTIVE" = yes ]; then
		warn "应用阶段未完成，正在回滚受管改动…"
		rollback_apply || warn "回滚未完全成功，请检查 $BACKUP_DIR"
		journal_write apply rolled-back
	fi
	lock_release
}

rollback_and_die() {
	warn "$1，正在回滚受管改动…"
	rollback_apply || warn "回滚未完全成功，请检查 $BACKUP_DIR"
	journal_write apply rolled-back
	APPLY_ACTIVE=no
	die "$1（已回滚）。备份与日志：$BACKUP_DIR 、$JOURNAL_FILE"
}

collect_answers() {
	phase "交互配置"

	_def=no
	if [ "$HY2_ENABLED" = yes ]; then _def=yes; fi
	ask_yesno "是否启用 UDP Hysteria2？" "$_def"
	HY2_ENABLED=$REPLY_VALUE

	_def=yes
	if [ "$CF_ENABLED" = no ]; then _def=no; fi
	ask_yesno "是否启用 Cloudflare Tunnel（经 Cloudflare 的 VLESS WS 节点）？" "$_def"
	CF_ENABLED=$REPLY_VALUE
	if [ "$CF_ENABLED" != yes ]; then
		ok "未启用 Cloudflare：不安装 cloudflared、不询问 hostname 与 UUID、不创建 VLESS WS 入站与导出节点"
	fi

	_def=no
	if [ "$REALITY_ENABLED" = yes ]; then _def=yes; fi
	ask_yesno "是否启用 VLESS REALITY？" "$_def"
	REALITY_ENABLED=$REPLY_VALUE

	ask_port "Snell TCP 内部监听端口" "$TCP_IN" 0 tcp "$VLESS_WS_PORT" 1
	TCP_IN=$REPLY_VALUE
	ask_port "Snell TCP 外部端口（厂商面板映射，必填）" "$TCP_OUT" 1 tcp '' 0
	TCP_OUT=$REPLY_VALUE

	if [ "$HY2_ENABLED" = yes ]; then
		ask_port "Hysteria2 UDP 内部监听端口" "${UDP_IN:-60002}" 0 udp '' 1
		UDP_IN=$REPLY_VALUE
		ask_port "Hysteria2 UDP 外部端口（厂商面板映射，必填）" "$UDP_OUT" 1 udp '' 0
		UDP_OUT=$REPLY_VALUE
	else
		ok "未启用 Hysteria2：不再询问 UDP 端口，不创建 UDP 监听与导出节点"
	fi

	if [ "$REALITY_ENABLED" = yes ]; then
		_def=${REALITY_IN:-60003}
		# 接管卖家旧 REALITY 时，内部端口默认沿用其监听端口
		if [ "$PREV_REALITY_ENABLED" != yes ] && [ "$DISCOVERED_REALITY_MANAGED" != yes ] &&
			valid_port "$DISCOVERED_REALITY_PORT"; then
			normalize_port "$DISCOVERED_REALITY_PORT"
			_def=$NORM_PORT
		fi
		ask_port "VLESS REALITY TCP 内部监听端口" "$_def" 0 tcp "$VLESS_WS_PORT $TCP_IN" 1
		REALITY_IN=$REPLY_VALUE
		ask_port "VLESS REALITY TCP 外部端口（厂商面板映射，必填）" "$REALITY_OUT" 1 tcp "$TCP_OUT" 0
		REALITY_OUT=$REPLY_VALUE
		_def=$REALITY_SNI
		if [ -z "$_def" ] && [ "$DISCOVERED_REALITY_MANAGED" = yes ]; then
			_def=$DISCOVERED_REALITY_SNI
		fi
		if [ -z "$_def" ]; then _def=www.npmjs.com; fi
		while :; do
			ask "VLESS REALITY SNI（伪装目标域名）" "$_def"
			if valid_fqdn "$REPLY_VALUE"; then
				REALITY_SNI=$REPLY_VALUE
				break
			fi
			warn "SNI 需要是有效域名，例如 www.npmjs.com"
		done
		# 接管的旧入站端口若与本次 REALITY 内部端口相同，不再视为已停用端口
		_kept=''
		for _dp in $DISABLED_PORTS; do
			if [ "$_dp" != "$REALITY_IN/tcp" ]; then
				_kept="$_kept $_dp"
			fi
		done
		DISABLED_PORTS=$_kept
	else
		ok "未启用 VLESS REALITY：不创建 REALITY 监听与导出节点"
	fi

	_detected=$(detect_egress_ip 2>/dev/null || printf '')
	if [ -n "$PUBLIC_ADDR" ]; then
		_def=$PUBLIC_ADDR
	elif [ -n "$_detected" ]; then
		_def=$_detected
		warn "探测到出口地址 $_detected；NAT 入口地址以厂商面板为准，出口地址不能替代入口地址。"
	else
		_def=''
	fi
	while :; do
		ask "公网入口地址（厂商面板分配的地址）" "$_def"
		if valid_addr "$REPLY_VALUE"; then
			PUBLIC_ADDR=$REPLY_VALUE
			break
		fi
		warn "地址格式无效，请输入 IPv4、IPv6 或域名"
	done

	while :; do
		ask "节点名前缀" "${NODE_PREFIX:-nat}"
		if valid_name "$REPLY_VALUE"; then
			NODE_PREFIX=$REPLY_VALUE
			break
		fi
		warn "前缀仅允许字母、数字、点、下划线与连字符，最长 32 字符"
	done

	if [ "$CF_ENABLED" = yes ]; then
		while :; do
			ask "Cloudflare 公共 hostname" "$CF_HOSTNAME"
			if valid_fqdn "$REPLY_VALUE"; then
				CF_HOSTNAME=$REPLY_VALUE
				break
			fi
			warn "需要有效域名，例如 edge.example.com"
		done

		_def=$VLESS_UUID
		if [ -z "$_def" ]; then _def=$DISCOVERED_UUID; fi
		while :; do
			if [ -n "$_def" ]; then
				ask "VLESS UUID（回车沿用已有；输入已有 UUID 替换；输入 new 生成新的）" "$_def"
			else
				ask "VLESS UUID（回车自动生成；也可输入已有 UUID）" ''
			fi
			_v=$REPLY_VALUE
			case "$_v" in
			new | NEW)
				VLESS_UUID=$(gen_uuid)
				ok "已生成新的 VLESS UUID"
				break
				;;
			'')
				if [ -n "$_def" ]; then
					VLESS_UUID=$_def
					ok "沿用已有 VLESS UUID"
				else
					VLESS_UUID=$(gen_uuid)
					ok "已生成新的 VLESS UUID"
				fi
				break
				;;
			esac
			if valid_uuid "$_v"; then
				VLESS_UUID=$_v
				break
			fi
			warn "UUID 格式无效，应为 8-4-4-4-12 的十六进制"
		done

		ask_cf_export_mode
	fi

	CERT_CHOICE=''
	CERT_SRC_CERT=''
	CERT_SRC_KEY=''
	if [ "$HY2_ENABLED" = yes ]; then
		_def=$HY2_SNI
		if [ -z "$_def" ]; then _def=$DISCOVERED_HY2_SNI; fi
		if [ -z "$_def" ]; then _def=$CF_HOSTNAME; fi
		while :; do
			ask "Hysteria2 TLS SNI（证书域名）" "$_def"
			if valid_fqdn "$REPLY_VALUE"; then
				HY2_SNI=$REPLY_VALUE
				break
			fi
			warn "SNI 需要是有效域名"
		done

		if [ -f "$CERT_FILE" ] && [ -f "$KEY_FILE" ] && [ "$ROTATE" != yes ]; then
			CERT_CHOICE=reuse
			ok "将复用已有证书 $CERT_FILE"
		else
			printf '  证书来源：1) 自签并导出指纹固定  2) 使用我提供的证书与私钥（推荐）\n' >&2
			while :; do
				ask "请选择证书来源" "1"
				case "$REPLY_VALUE" in
				1)
					CERT_CHOICE=selfsigned
					break
					;;
				2)
					CERT_CHOICE=provided
					ask "证书文件路径（PEM）" ''
					CERT_SRC_CERT=$REPLY_VALUE
					ask "私钥文件路径（PEM）" ''
					CERT_SRC_KEY=$REPLY_VALUE
					break
					;;
				*)
					warn "请输入 1 或 2"
					;;
				esac
			done
		fi
	fi
}

show_summary() {
	phase "配置摘要（凭据已脱敏）"
	printf '  Snell：外部 TCP %s → 内部 %s/tcp，服务端 version 5，客户端 version 4\n' "$TCP_OUT" "$TCP_IN"
	if [ "$HY2_ENABLED" = yes ]; then
		printf '  Hysteria2：外部 UDP %s → 内部 %s/udp，SNI %s，证书来源 %s\n' \
			"$UDP_OUT" "$UDP_IN" "$HY2_SNI" "$CERT_CHOICE"
	else
		printf '  Hysteria2：未启用（不创建监听与导出节点）\n'
	fi
	if [ "$REALITY_ENABLED" = yes ]; then
		printf '  VLESS REALITY：外部 TCP %s → 内部 %s/tcp，SNI %s，flow xtls-rprx-vision\n' \
			"$REALITY_OUT" "$REALITY_IN" "$REALITY_SNI"
	else
		printf '  VLESS REALITY：未启用（不创建监听与导出节点）\n'
	fi
	printf '  VLESS WS：'
	if [ "$CF_ENABLED" = yes ]; then
		printf '127.0.0.1:%s%s，经 Cloudflare hostname %s\n' \
			"$VLESS_WS_PORT" "$VLESS_WS_PATH" "$CF_HOSTNAME"
		printf '  Cloudflare 导出模式：%s（%s 个节点）\n' \
			"$(cf_export_mode_label)" "$(cf_node_count)"
	else
		printf '未启用（未选择 Cloudflare）\n'
	fi
	printf '  公网入口地址：%s；节点名前缀：%s\n' "$PUBLIC_ADDR" "$NODE_PREFIX"
	printf '  凭据：Snell PSK %s；Hysteria2 密码 %s；VLESS UUID %s；REALITY UUID %s\n' \
		"$(mask "$SNELL_PSK")" "$(mask "$HY2_PASSWORD")" "$(mask "$VLESS_UUID")" \
		"$(mask "$REALITY_UUID")"
	printf '\n  需要你在厂商面板完成：TCP %s → %s/tcp' "$TCP_OUT" "$TCP_IN"
	if [ "$HY2_ENABLED" = yes ]; then
		printf '，UDP %s → %s/udp' "$UDP_OUT" "$UDP_IN"
	fi
	if [ "$REALITY_ENABLED" = yes ]; then
		printf '，REALITY TCP %s → %s/tcp' "$REALITY_OUT" "$REALITY_IN"
	fi
	if [ "$CF_ENABLED" = yes ]; then
		printf '\n  需要你在 Cloudflare Zero Trust 完成：%s 的 Service 设为 http://127.0.0.1:%s\n' \
			"$CF_HOSTNAME" "$VLESS_WS_PORT"
	else
		printf '\n  Cloudflare：本次不启用，无需配置 Tunnel 与公共 hostname\n'
	fi
	printf '  脚本不会替你修改厂商映射、Cloudflare 路由或 DNS。\n'
}

prepare_and_apply() {
	ensure_deps

	phase "备份"
	backup_begin
	backup_capture "$CONF_FILE"
	backup_capture "$MANAGED_ENV"
	backup_capture "$CERT_FILE"
	backup_capture "$KEY_FILE"
	backup_capture "$CF_TOKEN_FILE"
	backup_capture "/etc/init.d/$SINGBOX_SERVICE"
	backup_capture "/etc/init.d/$CF_SERVICE"
	backup_record_services
	# 候选文件与工作目录不属于变更前状态：回滚时一律清除
	backup_mark_transient "$BIN_PATH.candidate"
	backup_mark_transient "$CLOUDFLARED_BIN.candidate"
	backup_mark_transient "$CANDIDATE_CONF"
	backup_mark_transient "$WORK_DIR"
	backup_mark_transient "$CF_TOKEN_FILE.tmp.$$"
	backup_mark_transient "$CF_TOKEN_FILE.tmp.$$.2"
	ok "备份目录：$BACKUP_DIR"

	# 备份一完成就开启事务保护：证书、候选二进制、Tunnel token、配置与服务状态
	# 之后的每一次写入都在回滚范围内，直到整次部署成功结束才关闭。
	APPLY_ACTIVE=yes
	journal_write apply begin

	resolve_credentials
	ensure_cert
	install_singbox
	stage_and_check_config
	if [ "$CF_ENABLED" = yes ]; then
		install_cloudflared
		obtain_token
	else
		ok "Cloudflare 未启用：跳过 cloudflared 下载与 Tunnel token 获取"
	fi

	phase "应用"
	stop_services
	promote_singbox
	if [ "$CF_ENABLED" = yes ]; then
		promote_cloudflared
	fi
	apply_config
	state_save
	install_services
	disable_cloudflared

	if ! start_services; then
		rollback_and_die "服务启动失败"
	fi
	if ! verify_local; then
		rollback_and_die "服务器自检未通过"
	fi

	if [ "$CF_ENABLED" != yes ]; then
		ok "Cloudflare 未启用：跳过 Connector 检查"
		TOKEN_NEW=''
		return 0
	fi

	phase "检查 Cloudflare Connector"
	if check_connector; then
		ok "Connector 已注册（$CONNECTOR_STATE）"
	else
		case "$CONNECTOR_STATE" in
		auth_failed)
			rollback_and_die "Tunnel token 被拒绝或无法注册"
			;;
		nolog)
			warn "未找到 $CF_LOG，无法确认 Connector 注册状态；服务保持运行，可稍后查看日志"
			;;
		unverified)
			warn "日志中存在注册或鉴权记录，但无法确认是否属于本次启动（时间戳缺失或早于启动时刻）；不做成功判定，也不回滚。请人工检查 $CF_LOG。"
			;;
		*)
			warn "限时内未观察到本次启动后的 Connector 注册（状态：$CONNECTOR_STATE）。这可能是网络或 Cloudflare 侧问题，不代表本机配置损坏；服务保持运行，可稍后重试。"
			;;
		esac
	fi

	TOKEN_NEW=''
}

finish() {
	if ! enable_autostart; then
		if [ "$CF_ENABLED" = yes ]; then
			warn "登记开机自启失败，请手动执行：rc-update add $SINGBOX_SERVICE default && rc-update add $CF_SERVICE default"
		else
			warn "登记开机自启失败，请手动执行：rc-update add $SINGBOX_SERVICE default"
		fi
	fi
	export_clients

	phase "完成"
	print_export_summary
	printf '\n  仍需你完成并实测（本脚本未做外部验证）：\n'
	printf '    1) 厂商面板端口映射：TCP %s → %s/tcp' "$TCP_OUT" "$TCP_IN"
	if [ "$HY2_ENABLED" = yes ]; then
		printf '，UDP %s → %s/udp' "$UDP_OUT" "$UDP_IN"
	fi
	if [ "$REALITY_ENABLED" = yes ]; then
		printf '，REALITY TCP %s → %s/tcp' "$REALITY_OUT" "$REALITY_IN"
	fi
	if [ "$CF_ENABLED" = yes ]; then
		printf '\n    2) Cloudflare Zero Trust：%s 的 Service 设为 http://127.0.0.1:%s\n' \
			"$CF_HOSTNAME" "$VLESS_WS_PORT"
		printf '    3) 用 Mihomo 与 Shadowrocket 做真实代理连通性测试\n'
		printf '    4) 重启 VPS 后复检服务、监听与 Connector\n'
	else
		printf '\n    2) 用 Mihomo 与 Shadowrocket 做真实代理连通性测试\n'
		printf '    3) 重启 VPS 后复检服务与监听\n'
	fi
}

# 只重新生成客户端导出：读取既有受管状态，不安装、不启停服务、不改凭据
export_only_main() {
	phase "仅重新生成客户端导出"
	if [ "$(id -u)" -ne 0 ]; then
		die "需要 root 权限：请以 root 运行 sh ./deploy.sh --export-only"
	fi
	lock_acquire
	state_load
	[ -f "$MANAGED_ENV" ] || die "未找到 $MANAGED_ENV：--export-only 只能用于已完成部署的机器"
	[ -n "$SNELL_PSK" ] || die "$MANAGED_ENV 缺少 Snell PSK，请完整重跑一次部署"
	[ -n "$TCP_OUT" ] || die "$MANAGED_ENV 缺少 Snell 外部端口，请完整重跑一次部署"
	[ -n "$PUBLIC_ADDR" ] || die "$MANAGED_ENV 缺少公网入口地址，请完整重跑一次部署"
	valid_name "$NODE_PREFIX" || die "$MANAGED_ENV 缺少可用的节点名前缀，请完整重跑一次部署"
	if [ "$CF_ENABLED" = yes ]; then
		[ -n "$CF_HOSTNAME" ] || die "$MANAGED_ENV 缺少 Cloudflare hostname，请完整重跑一次部署"
		[ -n "$VLESS_UUID" ] || die "$MANAGED_ENV 缺少 VLESS UUID，请完整重跑一次部署"
	fi
	if [ "$HY2_ENABLED" = yes ]; then
		[ -n "$HY2_PASSWORD" ] || die "$MANAGED_ENV 缺少 Hysteria2 密码，请完整重跑一次部署"
		[ -n "$HY2_SNI" ] || die "$MANAGED_ENV 缺少 Hysteria2 SNI，请完整重跑一次部署"
		[ -f "$CERT_FILE" ] || die "缺少证书 $CERT_FILE，无法导出 Hysteria2 指纹"
		cert_pins
	fi
	if [ "$REALITY_ENABLED" = yes ]; then
		[ -n "$REALITY_OUT" ] || die "$MANAGED_ENV 缺少 REALITY 外部端口，请完整重跑一次部署"
		valid_fqdn "$REALITY_SNI" || die "$MANAGED_ENV 缺少可用的 REALITY SNI，请完整重跑一次部署"
		valid_uuid "$REALITY_UUID" || die "$MANAGED_ENV 缺少可用的 REALITY UUID，请完整重跑一次部署"
		valid_reality_key "$REALITY_PRIVATE_KEY" || die "$MANAGED_ENV 缺少可用的 REALITY 私钥，请完整重跑一次部署"
		REALITY_PUBLIC_KEY=$(reality_public_from_private "$REALITY_PRIVATE_KEY") ||
			die "无法由 $MANAGED_ENV 中的 REALITY 私钥推导公钥，请完整重跑一次部署"
		valid_short_id "$REALITY_SHORT_ID" || die "$MANAGED_ENV 缺少可用的 REALITY short_id，请完整重跑一次部署"
	fi
	ok "沿用 $MANAGED_ENV 中的端口、地址与凭据；不重装、不重启服务、不更换凭据"

	ask_cf_export_mode
	export_clients

	phase "完成"
	print_export_summary
}

main() {
	preflight_run
	lock_acquire
	state_load

	if _pending=$(journal_pending); then
		warn "上次应用未完成：$_pending"
		warn "本次按现有文件继续，不会自动重放；如需恢复请参考 $BACKUP_ROOT 与 $JOURNAL_FILE"
	fi

	discover_existing
	collect_answers
	show_summary

	if ! ask_yesno "确认应用以上配置？" n; then
		log "已取消，未做任何更改。"
		exit 0
	fi

	prepare_and_apply
	finish
	journal_write apply done
	APPLY_ACTIVE=no
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

while [ $# -gt 0 ]; do
	case "$1" in
	--rotate) ROTATE=yes ;;
	--export-only) EXPORT_ONLY=yes ;;
	--version)
		printf '%s\n' "$SHLII_VERSION"
		exit 0
		;;
	-h | --help)
		usage
		exit 0
		;;
	*) die "未知参数：$1（--help 查看用法）" ;;
	esac
	shift
done

if [ "$EXPORT_ONLY" = yes ]; then
	if [ "$ROTATE" = yes ]; then
		die "--export-only 不能与 --rotate 同用：前者不得更换凭据"
	fi
	export_only_main
else
	main
fi
