# shellcheck shell=bash
# Core: single source of truth for platform detection, global flag parsing and
# the subcommand dispatcher. No logic is duplicated across modules.

BS_NAME="installer-bs"
BS_VERSION="0.3.0"
readonly BS_NAME BS_VERSION

# core::detect_platform
# Normalizes uname into BS_OS / BS_ARCH. The ONLY place the platform is detected
# (the original duplicated this across three files). Non-fatal on unusual systems:
# the tool is just bash and may be inspected anywhere; `bs build` enforces a
# supported target later.
core::detect_platform() {
	local os arch
	os="$(uname -s 2>/dev/null || echo unknown)"
	arch="$(uname -m 2>/dev/null || echo unknown)"
	case "$os" in
		Linux) BS_OS=linux ;;
		*)     BS_OS="${os,,}" ;;
	esac
	case "$arch" in
		x86_64|amd64)  BS_ARCH=x86_64 ;;
		i?86)          BS_ARCH=x86 ;;
		aarch64|arm64) BS_ARCH=aarch64 ;;
		armv7l|armv6l) BS_ARCH=armhf ;;
		*)             BS_ARCH="$arch" ;;
	esac
}

# Temp paths registered by any module are removed on every exit (error, Ctrl-C,
# normal return) by ONE trap. Modules never set their own EXIT trap: a second
# one would silently replace the first and leak its temp dirs.
BS_CLEANUP=()
core::cleanup_add() { BS_CLEANUP+=("$@"); }
# shellcheck disable=SC2317  # invoked via the EXIT trap
core::_cleanup() { ((${#BS_CLEANUP[@]})) && rm -rf -- "${BS_CLEANUP[@]}"; return 0; }

# core::flag_value "$@" — inside an option loop: fail with a clear message when
# the option in $1 has no value after it (a bare double `shift` would make set -e
# exit without a word).
core::flag_value() { (($# > 1)) && return 0; ui::error "$(i18n::t err_flag_value "$1")"; return 1; }

# core::dispatch "$@"
# Parses global flags and routes to a subcommand. --lang switches only the UI
# language: $LANG is exported to every app `bs run` starts, so it stays as is.
core::dispatch() {
	trap core::_cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	local cmd=""
	local -a rest=()
	# Global flags are parsed only until the subcommand token. Everything after
	# it belongs to the subcommand (so `bs build src -o out` reaches pack::build).
	while (($#)) && [[ -z "$cmd" ]]; do
		case "$1" in
			-h|--help)    cmd=help ;;
			-V|--version) cmd=version ;;
			-y|--yes)     ui::set_assume_yes ;;
			--no-color)   ui::set_no_color ;;
			--debug)      BS_DEBUG=true ;;
			--lang)       core::flag_value "$@" || return 2; shift; i18n::load "$1" ;;
			--lang=*)     i18n::load "${1#*=}" ;;
			--)           shift; if (($#)); then cmd="$1"; shift; fi; break ;;
			-*)           ui::error "$(i18n::t err_unknown_flag "$1")"; return 2 ;;
			*)            cmd="$1" ;;
		esac
		shift
	done
	rest=("$@")

	if [[ "${BS_DEBUG:-false}" == true ]]; then
		core::detect_platform
		ui::info "debug: $BS_NAME $BS_VERSION on ${BS_OS}/${BS_ARCH}, lang=${BS_LANG:-en}, args=[${rest[*]:-}]"
	fi

	case "${cmd:-help}" in
		help)      core::cmd_help ;;
		version)   core::cmd_version ;;
		build)     pack::build "${rest[@]}" ;;
		make)      recipe::run "${rest[@]}" ;;
		sign)      sign::sign "${rest[@]}" ;;
		verify)    sign::verify "${rest[@]}" ;;
		info)      core::cmd_info "${rest[@]}" ;;
		run)       core::cmd_run "${rest[@]}" ;;
		list)      installed::list "${rest[@]}" ;;
		uninstall) installed::uninstall "${rest[@]}" ;;
		cache)     installed::cache "${rest[@]}" ;;
		*)         ui::error "$(i18n::t err_unknown_command "$cmd")"; return 2 ;;
	esac
}

# core::cmd_info PKG-or-NAME
# A package file is read as data (inspect.sh) — never executed, so `bs info` is
# safe on a file you don't trust yet. Otherwise the argument is looked up as an
# installed package name.
core::cmd_info() {
	local pkg="${1:-}"
	[[ -n "$pkg" ]] || { ui::error "$(i18n::t err_info_usage)"; return 2; }
	if [[ -f "$pkg" ]]; then
		inspect::info "$pkg"
		return
	fi
	installed::info_name "$pkg" && return 0
	ui::error "$(i18n::t err_not_found "$pkg")"
	return 1
}

# core::cmd_run PKG [args...]
# Front-end over executing the package directly; the .bs stays self-sufficient.
core::cmd_run() {
	local pkg="${1:-}"
	[[ -n "$pkg" ]] || { ui::error "$(i18n::t err_run_usage)"; return 2; }
	[[ -f "$pkg" ]] || { ui::error "$(i18n::t err_not_found "$pkg")"; return 1; }
	shift
	exec bash -- "$pkg" "$@"
}

core::cmd_version() {
	core::detect_platform
	printf '%s %s (%s/%s)\n' "$BS_NAME" "$BS_VERSION" "$BS_OS" "$BS_ARCH"
	ui::info "$(i18n::t version_quip)"
}

core::cmd_help() {
	cat <<EOF
$(i18n::t app_tagline)

$(i18n::t help_usage)

$(i18n::t help_commands)
  build      $(i18n::t help_build)
  make       $(i18n::t help_make)
  run        $(i18n::t help_run)
  list       $(i18n::t help_list)
  uninstall  $(i18n::t help_uninstall)
  cache      $(i18n::t help_cache)
  sign       $(i18n::t help_sign)
  verify     $(i18n::t help_verify)
  info       $(i18n::t help_info)
  version    $(i18n::t help_version)
  help       $(i18n::t help_help)

$(i18n::t help_options)
  -y, --yes        $(i18n::t help_opt_yes)
      --lang LANG  $(i18n::t help_opt_lang)
      --no-color   $(i18n::t help_opt_nocolor)
      --debug      $(i18n::t help_opt_debug)
  -h, --help       $(i18n::t help_opt_help)
  -V, --version    $(i18n::t help_opt_version)

$(i18n::t help_footer)
EOF
}
