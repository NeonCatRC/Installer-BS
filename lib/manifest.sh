# shellcheck shell=bash
# Manifest: parse the declarative package manifest as DATA — never source/eval it.
# Used by the builder (bs build). The runtime stub carries its own tiny copy so a
# package stays self-contained. Format reference: docs/PACKAGE-FORMAT.md.

declare -gA BS_MANIFEST=()

# Trim leading/trailing whitespace.
manifest::_trim() {
	local s="$1"
	s="${s#"${s%%[![:space:]]*}"}"
	s="${s%"${s##*[![:space:]]}"}"
	printf '%s' "$s"
}

# manifest::parse FILE
# Fills BS_MANIFEST from `key = value` lines. Comments (#) and blanks ignored.
# Values are taken verbatim and never executed: shell metacharacters stay inert.
manifest::parse() {
	local file="$1"
	[[ -f "$file" ]] || { ui::error "manifest not found: $file"; return 1; }
	manifest::parse_stream < "$file"
}

# manifest::parse_stream — the same, reading the manifest from stdin.
manifest::parse_stream() {
	local line key val
	BS_MANIFEST=()
	while IFS= read -r line || [[ -n "$line" ]]; do
		line="${line%$'\r'}"                       # tolerate CRLF
		[[ -z "${line//[[:space:]]/}" ]] && continue
		[[ "$(manifest::_trim "$line")" == \#* ]] && continue
		[[ "$line" != *=* ]] && continue
		key="$(manifest::_trim "${line%%=*}")"
		val="$(manifest::_trim "${line#*=}")"
		[[ -n "$key" ]] && BS_MANIFEST["$key"]="$val"
	done
	return 0
}

# manifest::valid_name NAME — the package-name slug. Shared by the builder and the
# installed-package registry, so a name can never carry a path into `rm -rf`.
manifest::valid_name() { [[ "$1" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; }

# manifest::validate
# Ensures required fields are present and the name is a safe slug.
manifest::validate() {
	local k missing=()
	for k in name version arch os exec; do
		[[ -n "${BS_MANIFEST[$k]:-}" ]] || missing+=("$k")
	done
	if ((${#missing[@]})); then
		ui::error "manifest is missing required field(s): ${missing[*]}"
		return 1
	fi
	if ! manifest::valid_name "${BS_MANIFEST[name]}"; then
		ui::error "invalid name '${BS_MANIFEST[name]}' (use lowercase a-z0-9._-)"
		return 1
	fi
	# command: the main launcher's name (defaults to name), a file in a bin dir.
	if [[ -n "${BS_MANIFEST[command]:-}" ]] && ! manifest::valid_name "${BS_MANIFEST[command]}"; then
		ui::error "invalid command '${BS_MANIFEST[command]}' (use lowercase a-z0-9._-)"
		return 1
	fi
	# version/arch/os end up in file and cache-dir names: no spaces, no slashes.
	if [[ ! "${BS_MANIFEST[version]}" =~ ^[A-Za-z0-9][A-Za-z0-9._+~-]*$ ]]; then
		ui::error "invalid version '${BS_MANIFEST[version]}' (use A-Za-z0-9._+~-, no spaces or slashes)"
		return 1
	fi
	for k in arch os; do
		if [[ ! "${BS_MANIFEST[$k]}" =~ ^[a-z0-9_]+$ ]]; then
			ui::error "invalid $k '${BS_MANIFEST[$k]}' (use lowercase a-z0-9_)"
			return 1
		fi
	done
	# Paths into the payload must stay inside it.
	local p
	local -a paths=("${BS_MANIFEST[exec]}")
	[[ -n "${BS_MANIFEST[icon]:-}" ]]            && paths+=("${BS_MANIFEST[icon]}")
	[[ -n "${BS_MANIFEST[bash_completion]:-}" ]] && paths+=("${BS_MANIFEST[bash_completion]}")
	if [[ -n "${BS_MANIFEST[extra_exec]:-}" ]]; then
		local -a ex; read -r -a ex <<< "${BS_MANIFEST[extra_exec]}"
		paths+=("${ex[@]}")
	fi
	for p in "${paths[@]}"; do
		manifest::_inside "$p" || { ui::error "path must be relative and inside the package: $p"; return 1; }
	done
}

# manifest::_inside PATH — relative, and no ".." component can climb out.
manifest::_inside() { [[ -n "$1" && "$1" != /* && "/$1/" != */../* ]]; }
