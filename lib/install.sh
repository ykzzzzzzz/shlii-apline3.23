# 依赖与发行资产。下载、摘要校验与能力检查都在候选路径完成，apply 阶段才切换。

CANDIDATE_BIN=''
CLOUDFLARED_CANDIDATE=''
TOKEN_NEW=''

ensure_deps() {
	_need=''
	has_cmd curl || has_cmd wget || _need="$_need curl"
	has_cmd openssl || _need="$_need openssl"
	has_cmd jq || _need="$_need jq"
	has_cmd tar || _need="$_need tar"
	has_cmd sha256sum || _need="$_need coreutils"
	[ -d /etc/ssl/certs ] || _need="$_need ca-certificates"
	if [ -z "$_need" ]; then
		ok "依赖齐全"
		return 0
	fi
	log "按需安装依赖（不做系统升级）：$_need"
	has_cmd apk || die "缺少 apk，无法安装依赖：$_need"
	apk add --no-cache $_need || die "apk 安装依赖失败：$_need"
	ok "依赖安装完成"
}

_version_field() {
	awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }'
}

install_singbox() {
	phase "准备 sing-box $SINGBOX_VERSION"
	if [ -x "$BIN_PATH" ]; then
		_cur=$("$BIN_PATH" version 2>/dev/null | awk '/^sing-box version/ { print $3 }') || _cur=''
		if [ "$_cur" = "$SINGBOX_VERSION" ]; then
			ok "已安装 sing-box $_cur，无需下载"
			CANDIDATE_BIN=$BIN_PATH
			return 0
		fi
		log "本机 sing-box 版本为 ${_cur:-未知}，将替换为 $SINGBOX_VERSION"
	fi

	ensure_dir "$WORK_DIR" 0700 || die "无法创建工作目录 $WORK_DIR"
	_tmp="$WORK_DIR/singbox.$$"
	ensure_dir "$_tmp" 0700 || die "无法创建临时目录 $_tmp"

	if ! download_to "$SINGBOX_URL" "$_tmp/sb.tar.gz"; then
		rm -rf "$_tmp"
		die "下载 sing-box 资产失败：$SINGBOX_URL"
	fi
	_sum=$(sha256_of "$_tmp/sb.tar.gz")
	if [ "$_sum" != "$SINGBOX_SHA256" ]; then
		rm -rf "$_tmp"
		die "sing-box 资产摘要不匹配：期望 $SINGBOX_SHA256，实际 $_sum"
	fi
	ok "sing-box 资产摘要匹配"

	if ! tar -xzf "$_tmp/sb.tar.gz" -C "$_tmp"; then
		rm -rf "$_tmp"
		die "解压 sing-box 资产失败"
	fi
	_cand=$(find "$_tmp" -type f -name sing-box | head -n 1)
	if [ -z "$_cand" ]; then
		rm -rf "$_tmp"
		die "资产中未找到 sing-box 可执行文件"
	fi
	chmod 0755 "$_cand"
	_ver=$("$_cand" version 2>&1 | awk '/^sing-box version/ { print $3 }') || _ver=''
	if [ "$_ver" != "$SINGBOX_VERSION" ]; then
		rm -rf "$_tmp"
		die "候选 sing-box 版本不符：期望 $SINGBOX_VERSION，实际 ${_ver:-无法执行}"
	fi
	cp "$_cand" "$BIN_PATH.candidate" || {
		rm -rf "$_tmp"
		die "无法写入候选二进制 $BIN_PATH.candidate"
	}
	chmod 0755 "$BIN_PATH.candidate"
	CANDIDATE_BIN="$BIN_PATH.candidate"
	rm -rf "$_tmp"
	ok "候选二进制已就绪（尚未启用）：$CANDIDATE_BIN"
}

install_cloudflared() {
	phase "准备 cloudflared $CLOUDFLARED_VERSION"
	_need=yes
	if [ -x "$CLOUDFLARED_BIN" ]; then
		_cur=$("$CLOUDFLARED_BIN" --version 2>/dev/null | _version_field) || _cur=''
		if [ "$_cur" = "$CLOUDFLARED_VERSION" ]; then
			ok "已安装 cloudflared $_cur，无需下载"
			_need=no
		else
			log "本机 cloudflared 版本为 ${_cur:-未知}，将替换为 $CLOUDFLARED_VERSION"
		fi
	fi

	if [ "$_need" = yes ]; then
		ensure_dir "$WORK_DIR" 0700 || die "无法创建工作目录 $WORK_DIR"
		_tmp="$WORK_DIR/cloudflared.$$"
		ensure_dir "$_tmp" 0700 || die "无法创建临时目录 $_tmp"
		if ! download_to "$CLOUDFLARED_URL" "$_tmp/cloudflared"; then
			rm -rf "$_tmp"
			die "下载 cloudflared 资产失败：$CLOUDFLARED_URL"
		fi
		_sum=$(sha256_of "$_tmp/cloudflared")
		if [ "$_sum" != "$CLOUDFLARED_SHA256" ]; then
			rm -rf "$_tmp"
			die "cloudflared 资产摘要不匹配：期望 $CLOUDFLARED_SHA256，实际 $_sum"
		fi
		ok "cloudflared 资产摘要匹配"
		chmod 0755 "$_tmp/cloudflared"
		_ver=$("$_tmp/cloudflared" --version 2>&1 | _version_field) || _ver=''
		if [ "$_ver" != "$CLOUDFLARED_VERSION" ]; then
			rm -rf "$_tmp"
			die "候选 cloudflared 版本不符：期望 $CLOUDFLARED_VERSION，实际 ${_ver:-无法执行}"
		fi
		cp "$_tmp/cloudflared" "$CLOUDFLARED_BIN.candidate" || {
			rm -rf "$_tmp"
			die "无法写入候选二进制 $CLOUDFLARED_BIN.candidate"
		}
		chmod 0755 "$CLOUDFLARED_BIN.candidate"
		rm -rf "$_tmp"
		CLOUDFLARED_CANDIDATE="$CLOUDFLARED_BIN.candidate"
		ok "候选二进制已就绪（尚未启用）：$CLOUDFLARED_CANDIDATE"
	else
		CLOUDFLARED_CANDIDATE=$CLOUDFLARED_BIN
	fi

	if ! { "$CLOUDFLARED_CANDIDATE" tunnel run --help 2>&1; "$CLOUDFLARED_CANDIDATE" tunnel --help 2>&1; } | grep -q -- '--token-file'; then
		die "候选 cloudflared 不支持 --token-file（需要 2025.4.0 及以上）"
	fi
	ok "候选 cloudflared 支持 --token-file"
}

promote_singbox() {
	[ "$CANDIDATE_BIN" = "$BIN_PATH.candidate" ] || return 0
	backup_move_aside "$BIN_PATH"
	mv -f "$CANDIDATE_BIN" "$BIN_PATH" || die "无法启用候选 sing-box 二进制"
	ok "已启用 $BIN_PATH"
}

promote_cloudflared() {
	[ -x "$CLOUDFLARED_BIN.candidate" ] || return 0
	backup_move_aside "$CLOUDFLARED_BIN"
	mv -f "$CLOUDFLARED_BIN.candidate" "$CLOUDFLARED_BIN" || die "无法启用候选 cloudflared 二进制"
	ok "已启用 $CLOUDFLARED_BIN"
}
