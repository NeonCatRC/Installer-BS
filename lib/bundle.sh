# shellcheck shell=bash
# Bundle: collect an executable's non-system shared libraries (AppImage-style),
# so a package can run on hosts that lack them. Libraries that must come from
# the host are excluded, as linuxdeploy/AppImage do.
#
# Caution: `ldd` may execute the target in some configurations. Only run it on
# binaries you trust — here, the packager's own. Bundling requires a native host.

# Never bundled (sonames, matched up to ".so"); the core of AppImage's excludelist:
# - glibc and its satellites: tied to the host loader, forward-compatible only;
# - the compiler runtime (libstdc++, libgcc_s): treated as system by default;
# - the GPU/display stack (GL/EGL/GLES/Vulkan, drm/gbm, X11/xcb): it must match
#   the host's drivers, a bundled copy breaks rendering on a foreign GPU;
# - fonts and audio (fontconfig/freetype/harfbuzz/expat, ALSA/JACK/PipeWire) and
#   a few ubiquitous ABI-stable libs (zlib, libgpg-error, libcom_err).
# A library you really need from the build host: place it in lib/ yourself
# (prepare()); bundling never overwrites what is already there.
BS_BUNDLE_EXCLUDE='^(ld-linux.*|libc|libm|libmvec|libpthread|libdl|librt|libresolv|libutil|libnsl|libanl|libBrokenLocale|libthread_db|libnss_[A-Za-z0-9_]+|libstdc\+\+|libgcc_s|libGL|libGLX|libGLdispatch|libOpenGL|libEGL|libGLES[A-Za-z0-9_]*|libvulkan|libdrm|libgbm|libX11|libX11-xcb|libxcb|libxcb-[A-Za-z0-9_-]+|libfontconfig|libfreetype|libharfbuzz|libexpat|libz|libasound|libjack|libpipewire-0\.3|libgpg-error|libcom_err)\.so'

# bundle::_is_elf FILE  -> true if FILE starts with the ELF magic
bundle::_is_elf() {
	local magic
	magic="$(head -c4 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
	[[ "$magic" == 7f454c46 ]]
}

# bundle::collect EXEC DEST_LIB_DIR [PAYLOAD_ROOT]
# Copies dependent .so files of EXEC into DEST_LIB_DIR, skipping the excluded
# set and anything the payload already carries (resolved inside PAYLOAD_ROOT,
# e.g. via an $ORIGIN rpath, or already present in DEST_LIB_DIR).
bundle::collect() {
	local exec="$1" dest="$2" root="${3:-}"
	command -v ldd >/dev/null 2>&1 || { ui::warn "ldd not found; skipping lib bundling"; return 0; }
	bundle::_is_elf "$exec"        || { ui::warn "exec is not an ELF binary; nothing to bundle"; return 0; }
	[[ -z "$root" ]] || root="$(readlink -f -- "$root")"

	local line soname path real copied=0 kept=0 skipped=0 made=0
	while IFS= read -r line; do
		[[ "$line" == *"=>"* ]] || continue                 # skip vdso / loader lines
		soname="$(manifest::_trim "${line%%=>*}")"
		path="${line#*=>}"; path="$(manifest::_trim "${path%%(*}")"
		if [[ -z "$path" || "$path" == *"not found"* ]]; then
			ui::warn "unresolved dependency: $soname"; continue
		fi
		[[ -e "$path" ]] || continue
		if [[ "$soname" =~ $BS_BUNDLE_EXCLUDE ]]; then skipped=$((skipped + 1)); continue; fi
		real="$(readlink -f -- "$path")"
		if [[ -e "$dest/$soname" ]] || { [[ -n "$root" ]] && [[ "$real" == "$root"/* ]]; }; then
			kept=$((kept + 1)); continue
		fi
		if ((made == 0)); then mkdir -p "$dest"; made=1; fi
		cp -L -- "$path" "$dest/$soname"
		copied=$((copied + 1))
	# lib/ is searched first, so a library placed there by hand resolves to the
	# payload's copy (and is kept) instead of being replaced by the host's.
	done < <(LD_LIBRARY_PATH="$dest${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ldd "$exec" 2>/dev/null || true)

	ui::info "bundled $copied lib(s), kept $kept already in the package, skipped $skipped base/host lib(s)"
}
