# shellcheck shell=bash
# Inspect: read a .bs package's metadata WITHOUT running it. A package is a
# script, so `bash pkg.bs --info` executes whatever its stub says; `bs info`
# must not. The payload is located by its marker line, decompressed by its
# magic bytes, and only the manifest member is read — as data.

# inspect::manifest PKG — stream the manifest embedded in PKG to stdout.
inspect::manifest() {
	local pkg="$1" line magic
	line="$(grep -m1 -an '^__BS_PAYLOAD__$' -- "$pkg" 2>/dev/null | cut -d: -f1 || true)"
	[[ -n "$line" ]] || { ui::error "$(i18n::t err_not_package "$pkg")"; return 1; }
	line=$((line + 1))
	magic="$( { tail -n +"$line" -- "$pkg" | head -c6 | od -An -tx1 | tr -d ' \n'; } 2>/dev/null || true)"
	local -a dec
	case "$magic" in
		fd377a585a00*) dec=(xz -dc) ;;
		1f8b*)         dec=(gzip -dc) ;;
		*) ui::error "$(i18n::t err_not_package "$pkg")"; return 1 ;;
	esac
	command -v "${dec[0]}" >/dev/null 2>&1 || { ui::error "$(i18n::t err_need_tool "${dec[0]}")"; return 127; }
	# The manifest is packed first: GNU tar can stop right after it.
	local -a occ=()
	tar --version 2>/dev/null | grep -q GNU && occ=(--occurrence=1)
	{ tail -n +"$line" -- "$pkg" | "${dec[@]}" 2>/dev/null | tar -xO "${occ[@]}" manifest 2>/dev/null; } || true
}

# inspect::info PKG — print the package card (same layout as the stub's --info).
inspect::info() {
	local pkg="$1" mf
	mf="$(inspect::manifest "$pkg")" || return
	manifest::parse_stream <<< "$mf"
	local k
	for k in name version arch os exec; do
		[[ -n "${BS_MANIFEST[$k]:-}" ]] || { ui::error "$(i18n::t err_not_package "$pkg")"; return 1; }
	done
	local -n M=BS_MANIFEST
	printf '%s %s (%s/%s)\n' "${M[name]}" "${M[version]}" "${M[os]}" "${M[arch]}"
	[[ -n "${M[pretty_name]:-}" ]] && printf '  name        %s\n' "${M[pretty_name]}"
	[[ -n "${M[comment]:-}" ]]     && printf '  comment     %s\n' "${M[comment]}"
	printf '  exec        %s\n' "${M[exec]}"
	[[ -n "${M[command]:-}" ]]     && printf '  command     %s\n' "${M[command]}"
	[[ -n "${M[extra_exec]:-}" ]]  && printf '  extra_exec  %s\n' "${M[extra_exec]}"
	[[ -n "${M[categories]:-}" ]]  && printf '  categories  %s\n' "${M[categories]}"
	[[ -n "${M[mime_types]:-}" ]]  && printf '  mime_types  %s\n' "${M[mime_types]}"
	[[ -n "${M[min_glibc]:-}" ]]   && printf '  min_glibc   %s\n' "${M[min_glibc]}"
	[[ -n "${M[build_id]:-}" ]]    && printf '  build_id    %s\n' "${M[build_id]:0:12}"
	printf '  format      %s\n' "${M[format_version]:-1}"
	printf '  bundle_libs %s, isolate_home %s\n' "${M[bundle_libs]:-false}" "${M[isolate_home]:-false}"
}
