# 受管状态、应用日志、备份与回滚。

state_defaults() {
	HY2_ENABLED=no
	CF_ENABLED=yes
	REALITY_ENABLED=no
	TCP_IN=60004
	TCP_OUT=''
	UDP_IN=60002
	UDP_OUT=''
	REALITY_IN=60003
	REALITY_OUT=''
	REALITY_SNI=''
	REALITY_UUID=''
	REALITY_PRIVATE_KEY=''
	REALITY_PUBLIC_KEY=''
	REALITY_SHORT_ID=''
	PUBLIC_ADDR=''
	NODE_PREFIX=''
	CF_HOSTNAME=''
	VLESS_UUID=''
	SNELL_PSK=''
	HY2_PASSWORD=''
	HY2_SNI=''
	CERT_MODE=''
	PREV_HY2_ENABLED=no
	PREV_UDP_IN=''
	PREV_CF_ENABLED=no
	PREV_REALITY_ENABLED=no
	PREV_REALITY_IN=''
}

# 只接受白名单键与受限字符集，不使用 eval
state_load() {
	state_defaults
	[ -f "$MANAGED_ENV" ] || return 0
	while IFS='=' read -r _k _v; do
		case "$_k" in
		HY2_ENABLED | CF_ENABLED | REALITY_ENABLED | TCP_IN | TCP_OUT | UDP_IN | UDP_OUT | REALITY_IN | REALITY_OUT | REALITY_SNI | REALITY_UUID | REALITY_PRIVATE_KEY | REALITY_PUBLIC_KEY | REALITY_SHORT_ID | PUBLIC_ADDR | NODE_PREFIX | CF_HOSTNAME | VLESS_UUID | SNELL_PSK | HY2_PASSWORD | HY2_SNI | CERT_MODE) ;;
		*) continue ;;
		esac
		case "$_v" in
		*[!A-Za-z0-9._:/@=-]*)
			warn "忽略 managed.env 中含非法字符的键：$_k"
			continue
			;;
		esac
		case "$_k" in
		HY2_ENABLED) HY2_ENABLED=$_v ;;
		CF_ENABLED) CF_ENABLED=$_v ;;
		REALITY_ENABLED) REALITY_ENABLED=$_v ;;
		TCP_IN) TCP_IN=$_v ;;
		TCP_OUT) TCP_OUT=$_v ;;
		UDP_IN) UDP_IN=$_v ;;
		UDP_OUT) UDP_OUT=$_v ;;
		REALITY_IN) REALITY_IN=$_v ;;
		REALITY_OUT) REALITY_OUT=$_v ;;
		REALITY_SNI) REALITY_SNI=$_v ;;
		REALITY_UUID) REALITY_UUID=$_v ;;
		REALITY_PRIVATE_KEY) REALITY_PRIVATE_KEY=$_v ;;
		REALITY_PUBLIC_KEY) REALITY_PUBLIC_KEY=$_v ;;
		REALITY_SHORT_ID) REALITY_SHORT_ID=$_v ;;
		PUBLIC_ADDR) PUBLIC_ADDR=$_v ;;
		NODE_PREFIX) NODE_PREFIX=$_v ;;
		CF_HOSTNAME) CF_HOSTNAME=$_v ;;
		VLESS_UUID) VLESS_UUID=$_v ;;
		SNELL_PSK) SNELL_PSK=$_v ;;
		HY2_PASSWORD) HY2_PASSWORD=$_v ;;
		HY2_SNI) HY2_SNI=$_v ;;
		CERT_MODE) CERT_MODE=$_v ;;
		esac
	done < "$MANAGED_ENV"
	PREV_HY2_ENABLED=$HY2_ENABLED
	PREV_UDP_IN=$UDP_IN
	PREV_CF_ENABLED=$CF_ENABLED
	PREV_REALITY_ENABLED=$REALITY_ENABLED
	PREV_REALITY_IN=$REALITY_IN
}

state_save() {
	{
		printf 'STATE_VERSION=1\n'
		printf 'HY2_ENABLED=%s\n' "$HY2_ENABLED"
		printf 'CF_ENABLED=%s\n' "$CF_ENABLED"
		printf 'REALITY_ENABLED=%s\n' "$REALITY_ENABLED"
		printf 'TCP_IN=%s\n' "$TCP_IN"
		printf 'TCP_OUT=%s\n' "$TCP_OUT"
		printf 'UDP_IN=%s\n' "$UDP_IN"
		printf 'UDP_OUT=%s\n' "$UDP_OUT"
		printf 'REALITY_IN=%s\n' "$REALITY_IN"
		printf 'REALITY_OUT=%s\n' "$REALITY_OUT"
		printf 'REALITY_SNI=%s\n' "$REALITY_SNI"
		printf 'REALITY_UUID=%s\n' "$REALITY_UUID"
		printf 'REALITY_PRIVATE_KEY=%s\n' "$REALITY_PRIVATE_KEY"
		printf 'REALITY_PUBLIC_KEY=%s\n' "$REALITY_PUBLIC_KEY"
		printf 'REALITY_SHORT_ID=%s\n' "$REALITY_SHORT_ID"
		printf 'PUBLIC_ADDR=%s\n' "$PUBLIC_ADDR"
		printf 'NODE_PREFIX=%s\n' "$NODE_PREFIX"
		printf 'CF_HOSTNAME=%s\n' "$CF_HOSTNAME"
		printf 'VLESS_UUID=%s\n' "$VLESS_UUID"
		printf 'SNELL_PSK=%s\n' "$SNELL_PSK"
		printf 'HY2_PASSWORD=%s\n' "$HY2_PASSWORD"
		printf 'HY2_SNI=%s\n' "$HY2_SNI"
		printf 'CERT_MODE=%s\n' "$CERT_MODE"
	} | write_private_file "$MANAGED_ENV" 600
}

journal_write() {
	ensure_dir "$BASE_DIR" 0700 || return 0
	printf '%s phase=%s state=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$1" "$2" >> "$JOURNAL_FILE"
	chmod 600 "$JOURNAL_FILE" 2>/dev/null || true
}

journal_pending() {
	[ -f "$JOURNAL_FILE" ] || return 1
	_last=$(tail -n 1 "$JOURNAL_FILE" 2>/dev/null || printf '')
	case "$_last" in
	*state=begin*)
		printf '%s' "$_last"
		return 0
		;;
	esac
	return 1
}

service_exists() { [ -f "/etc/init.d/$1" ]; }

service_in_default() {
	has_cmd rc-update || return 1
	rc-update show default 2>/dev/null | awk -v s="$1" '$1 == s { found = 1 } END { exit(found ? 0 : 1) }'
}

service_running() {
	has_cmd rc-service || return 1
	rc-service "$1" status >/dev/null 2>&1
}

backup_begin() {
	BACKUP_DIR="$BACKUP_ROOT/$(date '+%Y%m%d-%H%M%S')"
	ensure_dir "$BACKUP_DIR" 0700 || die "无法创建备份目录 $BACKUP_DIR"
	printf 'created=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" > "$BACKUP_DIR/manifest"
}

manifest_add() { printf '%s\n' "$*" >> "$BACKUP_DIR/manifest"; }

# 候选文件与工作目录不属于变更前状态：登记为 absent，回滚时直接清除
backup_mark_transient() { manifest_add "absent $1"; }

backup_capture() {
	_p=$1
	if [ -e "$_p" ]; then
		_name=$(printf '%s' "$_p" | tr '/' '_')
		cp -p "$_p" "$BACKUP_DIR/$_name" 2>/dev/null || cp "$_p" "$BACKUP_DIR/$_name" || return 1
		manifest_add "file $_p $_name"
	else
		manifest_add "absent $_p"
	fi
}

# 二进制体积大且已固定摘要：移走旧文件即可原样恢复，无需复制
backup_move_aside() {
	_p=$1
	if [ -e "$_p" ]; then
		_name=$(printf '%s' "$_p" | tr '/' '_')
		mv -f "$_p" "$BACKUP_DIR/$_name" || return 1
		manifest_add "moved $_p $_name"
	else
		manifest_add "absent $_p"
	fi
}

backup_record_services() {
	for _s in "$SINGBOX_SERVICE" "$CF_SERVICE"; do
		_exists=no
		_inrun=no
		_running=no
		_pid=''
		if service_exists "$_s"; then _exists=yes; fi
		if service_in_default "$_s"; then _inrun=yes; fi
		if service_running "$_s"; then _running=yes; fi
		_pid=$(proc_pid "$(service_proc_name "$_s")" "$(service_bin_path "$_s")")
		manifest_add "service $_s exists=$_exists in_default=$_inrun running=$_running pid=${_pid:-none}"
	done
}

service_proc_name() {
	case "$1" in
	"$SINGBOX_SERVICE") printf 'sing-box' ;;
	"$CF_SERVICE") printf 'cloudflared' ;;
	*) printf '%s' "$1" ;;
	esac
}

# 用于按 /proc/<pid>/exe 精确匹配进程，避免只靠进程名漏判
service_bin_path() {
	case "$1" in
	"$SINGBOX_SERVICE") printf '%s' "$BIN_PATH" ;;
	"$CF_SERVICE") printf '%s' "$CLOUDFLARED_BIN" ;;
	*) printf '' ;;
	esac
}

manifest_field() {
	printf '%s' "$1" | tr ' ' '\n' | awk -F= -v k="$2" '$1 == k { print $2; exit }'
}

_restore_service() {
	_s=$1
	_exists=$2
	_inrun=$3
	_running=$4
	if [ "$_exists" = no ]; then
		rm -f "/etc/init.d/$_s"
		if has_cmd rc-update; then rc-update del "$_s" default >/dev/null 2>&1; fi
		return 0
	fi
	if [ "$_inrun" = yes ]; then
		if has_cmd rc-update; then rc-update add "$_s" default >/dev/null 2>&1; fi
	else
		if has_cmd rc-update; then rc-update del "$_s" default >/dev/null 2>&1; fi
	fi
	if [ "$_running" = yes ]; then
		if has_cmd rc-service; then rc-service "$_s" start >/dev/null 2>&1; fi
	else
		if has_cmd rc-service; then rc-service "$_s" stop >/dev/null 2>&1; fi
	fi
	return 0
}

rollback_apply() {
	[ -n "${BACKUP_DIR:-}" ] && [ -f "$BACKUP_DIR/manifest" ] || {
		warn "没有可用备份清单，无法自动回滚"
		return 1
	}
	# 先停掉本次启动的服务，避免旧文件恢复后仍用新进程占端口
	for _s in "$CF_SERVICE" "$SINGBOX_SERVICE"; do
		if service_exists "$_s" && service_running "$_s"; then
			rc-service "$_s" stop >/dev/null 2>&1 || true
		fi
	done
	while read -r _kind _a _b; do
		case "$_kind" in
		file)
			if [ -f "$BACKUP_DIR/$_b" ]; then cp -p "$BACKUP_DIR/$_b" "$_a" 2>/dev/null || true; fi
			;;
		moved)
			if [ -f "$BACKUP_DIR/$_b" ]; then mv -f "$BACKUP_DIR/$_b" "$_a" 2>/dev/null || true; fi
			;;
		absent)
			rm -rf "$_a"
			;;
		esac
	done < "$BACKUP_DIR/manifest"
	while read -r _kind _a _b; do
		[ "$_kind" = service ] || continue
		_restore_service "$_a" "$(manifest_field "$_b" exists)" \
			"$(manifest_field "$_b" in_default)" "$(manifest_field "$_b" running)"
	done < "$BACKUP_DIR/manifest"
	return 0
}
