# shellcheck shell=bash
# Sign: real OpenPGP detached signatures for .bs packages (via gpg). This is
# actual cryptography for authenticity — as opposed to the original's MD5, which
# was paraded as "integrity protection". The optional .sha256 sidecar only
# catches corruption; the .sig proves who built the package.

# sign::sign PKG [-k KEYID]
sign::sign() {
	local pkg="" key=""
	while (($#)); do
		case "$1" in
			-k|--key) core::flag_value "$@" || return 2; shift; key="$1" ;;
			-*) ui::error "unknown sign option: $1"; return 2 ;;
			*) if [[ -z "$pkg" ]]; then pkg="$1"; else ui::error "unexpected argument: $1"; return 2; fi ;;
		esac
		shift
	done
	[[ -n "$pkg" ]] || { ui::error "$(i18n::t err_sign_usage)"; return 2; }
	[[ -f "$pkg" ]] || { ui::error "$(i18n::t err_not_found "$pkg")"; return 1; }
	command -v gpg >/dev/null 2>&1 || { ui::error "$(i18n::t err_no_gpg)"; return 127; }

	local args=(--batch --yes --armor --detach-sign --output "$pkg.sig")
	[[ -n "$key" ]] && args+=(--local-user "$key")
	if gpg "${args[@]}" "$pkg"; then
		ui::ok "$(i18n::t sign_done "$pkg.sig")"
	else
		ui::error "$(i18n::t sign_fail)"; return 1
	fi
}

# sign::_sha256_ok PKG — the sidecar's FIRST field against the package's own hash.
# (`sha256sum -c` would check whatever file name the sidecar happens to list.)
sign::_sha256_ok() {
	local pkg="$1" want="" got
	read -r want _ < "$pkg.sha256" || true
	got="$(sha256sum -- "$pkg" | cut -d' ' -f1)"
	want="${want#\\}"; got="${got#\\}"   # sha256sum's escape marker for odd names
	[[ -n "$want" && "${want,,}" == "$got" ]]
}

# sign::_gpg_check SIG FILE — gpg's machine-readable verdict, not its localized
# prose. Sets _BS_SIG (good|bad|revoked|nokey|error), _BS_SIG_FPR (signing key
# fingerprint, or the missing key's id), _BS_SIG_PRI (primary key fpr), _BS_SIG_WHO.
sign::_gpg_check() {
	local st line
	local -a f
	_BS_SIG=error; _BS_SIG_FPR=""; _BS_SIG_PRI=""; _BS_SIG_WHO=""
	st="$(LC_ALL=C gpg --batch --status-fd 1 --verify -- "$1" "$2" 2>/dev/null || true)"
	while IFS= read -r line; do
		read -r -a f <<< "$line"
		case "${f[1]:-}" in
			BADSIG)              _BS_SIG=bad; return 0 ;;
			REVKEYSIG)           _BS_SIG=revoked; return 0 ;;
			NO_PUBKEY)           _BS_SIG=nokey; _BS_SIG_FPR="${f[2]:-}" ;;
			GOODSIG|EXPKEYSIG)   _BS_SIG_WHO="${line#*"${f[2]}" }" ;;
			VALIDSIG)            _BS_SIG=good; _BS_SIG_FPR="${f[2]:-}"; _BS_SIG_PRI="${f[11]:-}" ;;
		esac
	done <<< "$st"
	return 0
}

# sign::_norm_key FPR — uppercase hex without spaces / 0x; empty if not a key id
# of at least 16 hex digits (a shorter suffix would match far too many keys).
sign::_norm_key() {
	local k="${1//[[:space:]]/}"; k="${k#0x}"; k="${k^^}"
	[[ "$k" =~ ^[0-9A-F]{16,40}$ ]] && printf '%s' "$k"
	return 0
}

# sign::verify PKG [-k FPR]
# Checks the .sha256 sidecar (corruption) and the .sig (authenticity). With a
# key (-k or $BS_TRUSTED_KEY) the signature is required and must be made by it;
# without one, any key in your keyring counts. Fails when there is nothing to check.
sign::verify() {
	local pkg="" key="${BS_TRUSTED_KEY:-}"
	while (($#)); do
		case "$1" in
			-k|--key) core::flag_value "$@" || return 2; shift; key="$1" ;;
			-*) ui::error "unknown verify option: $1"; return 2 ;;
			*) if [[ -z "$pkg" ]]; then pkg="$1"; else ui::error "unexpected argument: $1"; return 2; fi ;;
		esac
		shift
	done
	[[ -n "$pkg" ]] || { ui::error "$(i18n::t err_verify_usage)"; return 2; }
	[[ -f "$pkg" ]] || { ui::error "$(i18n::t err_not_found "$pkg")"; return 1; }
	local want=""
	if [[ -n "$key" ]]; then
		want="$(sign::_norm_key "$key")"
		[[ -n "$want" ]] || { ui::error "$(i18n::t err_bad_key "$key")"; return 2; }
	fi
	local rc=0 checked=0

	if [[ -f "$pkg.sha256" ]]; then
		checked=1
		command -v sha256sum >/dev/null 2>&1 || { ui::error "$(i18n::t err_no_sha256sum)"; return 127; }
		if sign::_sha256_ok "$pkg"; then
			ui::ok "$(i18n::t verify_sha_ok)"
		else
			ui::error "$(i18n::t verify_sha_bad)"; rc=1
		fi
	fi

	if [[ -f "$pkg.sig" ]]; then
		checked=1
		command -v gpg >/dev/null 2>&1 || { ui::error "$(i18n::t err_no_gpg)"; return 127; }
		sign::_gpg_check "$pkg.sig" "$pkg"
		case "$_BS_SIG" in
			good)
				if [[ -n "$want" && "$_BS_SIG_FPR" != *"$want" && "$_BS_SIG_PRI" != *"$want" ]]; then
					ui::error "$(i18n::t verify_sig_wrongkey "$_BS_SIG_FPR" "$want")"; rc=1
				else
					ui::ok "$(i18n::t verify_sig_ok)"
					ui::info "$(i18n::t verify_sig_by "${_BS_SIG_WHO:-?}" "$_BS_SIG_FPR")"
				fi ;;
			nokey)   ui::error "$(i18n::t verify_sig_nokey "$_BS_SIG_FPR")"; rc=1 ;;
			revoked) ui::error "$(i18n::t verify_sig_revoked)"; rc=1 ;;
			bad)     ui::error "$(i18n::t verify_sig_bad)"; rc=1 ;;
			*)       ui::error "$(i18n::t verify_sig_error)"; rc=1 ;;
		esac
	elif [[ -n "$want" ]]; then
		checked=1
		ui::error "$(i18n::t verify_sig_required "$want")"; rc=1
	fi

	((checked == 1)) || { ui::error "$(i18n::t verify_nothing)"; return 1; }
	return "$rc"
}
