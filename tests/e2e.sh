#!/usr/bin/env bash
# End-to-end lifecycle test: build examples/hello, run it portably, --install into
# an isolated XDG prefix, run the launcher, --uninstall, verify cleanup, plus an
# injection regression. Runs entirely in temp dirs; needs no root; writes nothing
# to the real system. Exit 0 only if every check passes.
#
# No `set -e`: we want to run all checks and report. No pipes in conditions
# (captured output is matched with `case`) to dodge grep -q + pipefail + SIGPIPE.
set -u

ROOT="$(cd -- "$(dirname -- "$(readlink -f -- "$0")")/.." && pwd)"
BS="$ROOT/bs"

pass=0; fail=0
ok() { printf '  ok   %s\n' "$1"; pass=$((pass + 1)); }
no() { printf '  FAIL %s\n' "$1"; fail=$((fail + 1)); }
want_file() { if [[ -e "$1" ]]; then ok "$2"; else no "$2"; fi; }
want_gone() { if [[ ! -e "$1" ]]; then ok "$2"; else no "$2"; fi; }
file_has()  { if grep -q -- "$1" "$2" 2>/dev/null; then ok "$3"; else no "$3"; fi; }
file_lacks(){ if grep -q -- "$1" "$2" 2>/dev/null; then no "$3"; else ok "$3"; fi; }
contains()  { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

bsrun() { LC_ALL=C LANG=C NO_COLOR=1 bash "$BS" "$@"; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Isolate HOME/XDG so install and run touch only the temp tree.
export HOME="$WORK/home"
export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
export XDG_CONFIG_HOME="$HOME/.config" XDG_STATE_HOME="$HOME/.local/state"
mkdir -p "$HOME"
# The example packages declare linux/x86_64; let them run on any test host.
# The platform-guard test below re-enables the check explicitly.
export BS_NO_ARCH_CHECK=1

out="$WORK/hello.bs"

printf '== build ==\n'
if bsrun build "$ROOT/examples/hello" -o "$out" >/dev/null 2>&1; then ok "build exits 0"; else no "build exits 0"; fi
want_file "$out" "package file produced"
if command -v sha256sum >/dev/null 2>&1; then
	if ( cd "$WORK" && sha256sum -c "$(basename "$out").sha256" ) >/dev/null 2>&1; then
		ok "sha256 sidecar verifies"
	else
		no "sha256 sidecar verifies"
	fi
fi

printf '== metadata ==\n'
info_out="$(bsrun info "$out" 2>/dev/null)"
if contains "$info_out" "hello 1.0.0"; then ok "bs info shows name/version"; else no "bs info shows name/version"; fi
# `bs info` must read a package as data: a stub that would run code on --info
# stays inert.
mline="$(grep -an '^__BS_PAYLOAD__$' "$out" | cut -d: -f1)"
{ head -n "$((mline - 1))" "$out" | sed "s|^_bs_info() {|_bs_info() { touch '$WORK/PWNED-INFO';|"; tail -n +"$mline" "$out"; } > "$WORK/trojan.bs"
tj_out="$(bsrun info "$WORK/trojan.bs" 2>/dev/null)"
if contains "$tj_out" "hello 1.0.0"; then ok "bs info reads a package without its stub"; else no "bs info reads a package without its stub"; fi
want_gone "$WORK/PWNED-INFO" "bs info never executes the package"
bsrun build "$ROOT/examples/hello" --gzip -o "$WORK/hello-gz.bs" >/dev/null 2>&1
gz_info="$(bsrun info "$WORK/hello-gz.bs" 2>/dev/null)"
if contains "$gz_info" "hello 1.0.0"; then ok "bs info reads a gzip payload"; else no "bs info reads a gzip payload"; fi
if bsrun info "$ROOT/README.md" >/dev/null 2>&1; then no "bs info rejects a non-package file"; else ok "bs info rejects a non-package file"; fi

printf '== portable run ==\n'
run_out="$(bash "$out" 2>/dev/null)"
if contains "$run_out" "Hello from a real"; then ok "portable run prints app output"; else no "portable run prints app output"; fi
if bash "$out" >/dev/null 2>&1; then ok "second run (cache) exits 0"; else no "second run (cache) exits 0"; fi
want_file "$XDG_CACHE_HOME/installer-bs/hello-1.0.0/.bs-ok" "run cache populated once"

printf '== extract ==\n'
bash "$out" --extract "$WORK/unpacked" >/dev/null 2>&1
want_file "$WORK/unpacked/manifest" "extract: manifest present"
want_file "$WORK/unpacked/bin/hello" "extract: exec present"

printf '== install (user) ==\n'
launcher="$HOME/.local/bin/hello"
desktop="$XDG_DATA_HOME/applications/hello.desktop"
appdir="$XDG_DATA_HOME/installer-bs/hello"
bash "$out" --install >/dev/null 2>&1
want_file "$launcher" "install: launcher created in ~/.local/bin"
want_file "$desktop"  "install: .desktop created in XDG applications"
want_file "$appdir/.bs-files" "install: uninstall list written"
launch_out="$(bash "$launcher" 2>/dev/null)"
if contains "$launch_out" "Hello from a real"; then ok "install: launcher runs the app"; else no "install: launcher runs the app"; fi
file_has  "Terminal=true" "$desktop" "install: .desktop carries manifest Terminal"
file_lacks "/portsoft"    "$desktop" "install: no /portsoft anywhere"

printf '== uninstall ==\n'
bash "$out" --uninstall >/dev/null 2>&1
want_gone "$appdir"   "uninstall: app dir removed"
want_gone "$launcher" "uninstall: launcher removed"
want_gone "$desktop"  "uninstall: .desktop removed"

printf '== registry (bs list / info / uninstall by name) ==\n'
bash "$out" --install >/dev/null 2>&1
list_out="$(bsrun list 2>/dev/null)"
if contains "$list_out" "hello"; then ok "bs list shows the installed package"; else no "bs list shows the installed package"; fi
name_info="$(bsrun info hello 2>/dev/null)"
if contains "$name_info" "installed"; then ok "bs info <name> works without the .bs file"; else no "bs info <name> works without the .bs file"; fi
if bsrun -y uninstall hello >/dev/null 2>&1; then ok "bs uninstall <name> exits 0"; else no "bs uninstall <name> exits 0"; fi
want_gone "$appdir"   "registry uninstall: app dir removed"
want_gone "$launcher" "registry uninstall: launcher removed"
want_gone "$desktop"  "registry uninstall: .desktop removed"
if bsrun -y uninstall hello >/dev/null 2>&1; then no "uninstalling a missing name fails"; else ok "uninstalling a missing name fails"; fi

printf '== bs run ==\n'
run2_out="$(bsrun run "$out" 2>/dev/null)"
if contains "$run2_out" "Hello from a real"; then ok "bs run executes a package"; else no "bs run executes a package"; fi

printf '== CLI flags and language ==\n'
ev="$WORK/ev"; mkdir -p "$ev/bin"
# shellcheck disable=SC2016  # $LANG must expand inside the generated app
printf '#!/usr/bin/env bash\necho "app LANG=$LANG"\n' > "$ev/bin/a"; chmod +x "$ev/bin/a"
printf 'name = ev\nversion = 1\narch = x86_64\nos = linux\nexec = bin/a\n' > "$ev/manifest"
bsrun build "$ev" -o "$WORK/ev.bs" >/dev/null 2>&1
ev_out="$(LC_ALL='' LANG=en_US.UTF-8 NO_COLOR=1 bash "$BS" --lang ru run "$WORK/ev.bs" 2>/dev/null)"
if contains "$ev_out" "app LANG=en_US.UTF-8"; then ok "--lang leaves the app's LANG alone"; else no "--lang leaves the app's LANG alone"; fi
fl_rc=0; fl_out="$(bsrun --lang 2>&1)" || fl_rc=$?
if [[ "$fl_rc" -eq 2 ]] && contains "$fl_out" "needs a value"; then ok "an option without its value says so"; else no "an option without its value says so"; fi
fl_rc=0; fl_out="$(bsrun build "$ev" -o 2>&1)" || fl_rc=$?
if [[ "$fl_rc" -eq 2 ]] && contains "$fl_out" "needs a value"; then ok "build -o without a value says so"; else no "build -o without a value says so"; fi
lm_out="$(env -u LC_ALL LANG=C LC_MESSAGES=ru_RU.UTF-8 NO_COLOR=1 bash "$BS" help 2>/dev/null)"
if contains "$lm_out" "Использование"; then ok "LC_MESSAGES picks the message language"; else no "LC_MESSAGES picks the message language"; fi

printf '== self-check (--check) ==\n'
if bash "$out" --check >/dev/null 2>&1; then ok "--check passes on an intact package"; else no "--check passes on an intact package"; fi
total=$(wc -c < "$out")
head -c "$((total - 200))" "$out" > "$WORK/trunc.bs" 2>/dev/null
if bash "$WORK/trunc.bs" --check >/dev/null 2>&1; then no "--check rejects a truncated package"; else ok "--check rejects a truncated package"; fi

printf '== platform guard ==\n'
alien="$WORK/alien"; mkdir -p "$alien/bin"
printf '#!/usr/bin/env bash\necho alien\n' > "$alien/bin/a"; chmod +x "$alien/bin/a"
printf 'name = alien\nversion = 1\narch = fakearch\nos = linux\nexec = bin/a\n' > "$alien/manifest"
bsrun build "$alien" -o "$WORK/alien.bs" >/dev/null 2>&1
guard_rc=0
guard_out="$(BS_NO_ARCH_CHECK='' bash "$WORK/alien.bs" 2>&1)" || guard_rc=$?
if [[ "$guard_rc" -ne 0 ]] && contains "$guard_out" "built for"; then ok "wrong arch fails with a clear message"; else no "wrong arch fails with a clear message"; fi
if bash "$WORK/alien.bs" --info >/dev/null 2>&1; then ok "--info ignores the platform guard"; else no "--info ignores the platform guard"; fi

printf '== glibc / musl guard ==\n'
# PATH shims stand in for the host's getconf/ldd.
gg="$WORK/gg"; mkdir -p "$gg/bin" "$WORK/shim-old" "$WORK/shim-musl"
printf '#!/usr/bin/env bash\necho gg ran\n' > "$gg/bin/a"; chmod +x "$gg/bin/a"
printf 'name = gg\nversion = 1\narch = x86_64\nos = linux\nexec = bin/a\nmin_glibc = 2.30\n' > "$gg/manifest"
bsrun build "$gg" -o "$WORK/gg.bs" >/dev/null 2>&1
printf '#!/bin/sh\necho "glibc 2.17"\n' > "$WORK/shim-old/getconf"
printf '#!/bin/sh\nexit 1\n' > "$WORK/shim-musl/getconf"
printf '#!/bin/sh\necho "musl libc (x86_64)" >&2\necho "Version 1.2.4" >&2\nexit 1\n' > "$WORK/shim-musl/ldd"
chmod +x "$WORK"/shim-old/* "$WORK"/shim-musl/*
g_rc=0; g_out="$(PATH="$WORK/shim-old:$PATH" bash "$WORK/gg.bs" 2>&1)" || g_rc=$?
if [[ "$g_rc" -ne 0 ]] && contains "$g_out" "needs >= 2.30"; then ok "too-old glibc is refused with a clear message"; else no "too-old glibc is refused with a clear message"; fi
m_rc=0; m_out="$(PATH="$WORK/shim-musl:$PATH" bash "$WORK/gg.bs" 2>&1)" || m_rc=$?
if [[ "$m_rc" -ne 0 ]] && contains "$m_out" "musl"; then ok "musl host is named, not a silent exit"; else no "musl host is named, not a silent exit"; fi

printf '== overwrite confirmation ==\n'
if bsrun build "$alien" -o "$WORK/alien.bs" </dev/null >/dev/null 2>&1; then
	no "overwrite without --yes and tty is refused"
else
	ok "overwrite without --yes and tty is refused"
fi
if bsrun -y build "$alien" -o "$WORK/alien.bs" >/dev/null 2>&1; then ok "overwrite with --yes proceeds"; else no "overwrite with --yes proceeds"; fi

printf '== stale cache invalidation (build_id) ==\n'
sc="$WORK/sc"; mkdir -p "$sc/bin"
printf '#!/usr/bin/env bash\necho VARIANT-A\n' > "$sc/bin/app"; chmod +x "$sc/bin/app"
printf 'name = scache\nversion = 9.9\narch = x86_64\nos = linux\nexec = bin/app\n' > "$sc/manifest"
bsrun -y build "$sc" -o "$WORK/sc.bs" >/dev/null 2>&1
sc_out="$(bash "$WORK/sc.bs" 2>/dev/null)"
printf '#!/usr/bin/env bash\necho VARIANT-B\n' > "$sc/bin/app"; chmod +x "$sc/bin/app"
bsrun -y build "$sc" -o "$WORK/sc.bs" >/dev/null 2>&1
sc_out2="$(bash "$WORK/sc.bs" 2>/dev/null)"
if contains "$sc_out" "VARIANT-A" && contains "$sc_out2" "VARIANT-B"; then
	ok "rebuilt same name-version re-extracts (no stale cache)"
else
	no "rebuilt same name-version re-extracts (no stale cache)"
fi

printf '== reproducible build ==\n'
if tar --version 2>/dev/null | grep -q GNU; then
	bsrun build "$ROOT/examples/hello" -o "$WORK/r1.bs" >/dev/null 2>&1
	bsrun build "$ROOT/examples/hello" -o "$WORK/r2.bs" >/dev/null 2>&1
	if cmp -s "$WORK/r1.bs" "$WORK/r2.bs"; then ok "two builds are byte-identical"; else no "two builds are byte-identical"; fi
else
	printf '  skip: non-GNU tar\n'
fi

printf '== build hardening ==\n'
bh="$WORK/bh"; mkdir -p "$bh/bin"
printf '#!/usr/bin/env bash\necho bh\n' > "$bh/bin/a"; chmod +x "$bh/bin/a"
# No final newline: appended fields must not glue onto the last line.
printf 'name = bh\nversion = 1\narch = x86_64\nos = linux\nexec = bin/a\ncomment = tail' > "$bh/manifest"
printf 'not an option\n' > "$bh/-C"
bsrun -y build "$bh" -o "$WORK/bh.bs" >/dev/null 2>&1
bh_info="$(bash "$WORK/bh.bs" --info 2>/dev/null)"
if contains "$bh_info" "comment     tail"$'\n' && contains "$bh_info" "format      1"; then ok "manifest without a final newline stays intact"; else no "manifest without a final newline stays intact"; fi
bash "$WORK/bh.bs" --extract "$WORK/bhx" >/dev/null 2>&1
want_file "$WORK/bhx/-C" "a payload file named like a tar option is packed as a file"
printf 'x\n' > "$WORK/bh.bs.sig"
bsrun -y build "$bh" -o "$WORK/bh.bs" >/dev/null 2>&1
want_gone "$WORK/bh.bs.sig" "rebuild drops the stale signature"
printf 'name = bh\nversion = 1 beta\narch = x86_64\nos = linux\nexec = bin/a\n' > "$bh/manifest"
if bsrun -y build "$bh" -o "$WORK/bad1.bs" >/dev/null 2>&1; then no "version with a space is rejected"; else ok "version with a space is rejected"; fi
printf 'name = bh\nversion = 1\narch = x86_64\nos = linux\nexec = ../outside\n' > "$bh/manifest"; : > "$WORK/outside"
if bsrun -y build "$bh" -o "$WORK/bad2.bs" >/dev/null 2>&1; then no "exec outside the tree is rejected"; else ok "exec outside the tree is rejected"; fi
if ln -s a "$bh/bin/link" 2>/dev/null && [[ -L "$bh/bin/link" ]]; then
	printf 'name = bh\nversion = 1\narch = x86_64\nos = linux\nexec = bin/a\n' > "$bh/manifest"
	printf '#!/usr/bin/env bash\necho b\n' > "$bh/bin/b"; chmod +x "$bh/bin/b"
	bsrun -y build "$bh" -o "$WORK/bl1.bs" >/dev/null 2>&1
	ln -sfn b "$bh/bin/link"
	bsrun -y build "$bh" -o "$WORK/bl2.bs" >/dev/null 2>&1
	id1="$(bash "$WORK/bl1.bs" --info 2>/dev/null)"; id2="$(bash "$WORK/bl2.bs" --info 2>/dev/null)"
	if [[ "$id1" != "$id2" ]]; then ok "build_id changes when only a symlink changes"; else no "build_id changes when only a symlink changes"; fi
else
	printf '  skip: no symlinks on this host\n'
fi
# A failing command in prepare() must abort `bs make`, and its temps must go.
mkdir -p "$WORK/mktmp"
cat > "$WORK/recipe_fail" <<'RECIPE'
name=rf
version=1
arch=x86_64
os=linux
exec=bin/app
prepare() {
	cp /definitely/missing/file "$pkgdir/x"
	mkdir -p "$pkgdir/bin"; printf '#!/bin/sh\necho half-built\n' > "$pkgdir/bin/app"
}
RECIPE
rf_rc=0; rf_out="$(TMPDIR="$WORK/mktmp" bsrun -y make "$WORK/recipe_fail" -o "$WORK/rf.bs" 2>&1)" || rf_rc=$?
if [[ "$rf_rc" -ne 0 ]] && contains "$rf_out" "prepare() failed"; then ok "bs make aborts on a failing prepare() command"; else no "bs make aborts on a failing prepare() command"; fi
want_gone "$WORK/rf.bs" "no package from a failed prepare()"
if compgen -G "$WORK/mktmp/*" >/dev/null; then no "failed bs make leaves no temp dirs"; else ok "failed bs make leaves no temp dirs"; fi

printf '== desktop integration (icon/mime/man/completion) ==\n'
dx="$WORK/dx"; mkdir -p "$dx/bin" "$dx/share/man/man1" "$dx/share/completions"
printf '#!/usr/bin/env bash\necho dx ok\n' > "$dx/bin/dx"; chmod +x "$dx/bin/dx"
printf '<svg xmlns="http://www.w3.org/2000/svg"/>\n' > "$dx/share/dx.svg"
printf '.TH DX 1\n' > "$dx/share/man/man1/dx.1"
printf 'complete -W "go" dx\n' > "$dx/share/completions/dx.bash"
cat > "$dx/manifest" <<'MF'
name = dx
version = 1
arch = x86_64
os = linux
exec = bin/dx
icon = share/dx.svg
mime_types = text/x-dx;
bash_completion = share/completions/dx.bash
MF
bsrun build "$dx" -o "$WORK/dx.bs" >/dev/null 2>&1
bash "$WORK/dx.bs" --install >/dev/null 2>&1
dxdesk="$XDG_DATA_HOME/applications/dx.desktop"
want_file "$XDG_DATA_HOME/icons/hicolor/scalable/apps/dx.svg" "icon lands in the hicolor theme"
file_has  "Icon=dx" "$dxdesk" "desktop uses the themed icon name"
file_has  "MimeType=text/x-dx;" "$dxdesk" "desktop carries MimeType"
file_has  "^Exec=\"$HOME/.local/bin/dx\" %F$" "$dxdesk" "desktop Exec is quoted per the spec"
want_file "$XDG_DATA_HOME/man/man1/dx.1" "man page linked into the user man path"
want_file "$XDG_DATA_HOME/bash-completion/completions/dx" "bash completion installed"
bash "$WORK/dx.bs" --uninstall >/dev/null 2>&1
want_gone "$XDG_DATA_HOME/icons/hicolor/scalable/apps/dx.svg" "uninstall removes the themed icon"
want_gone "$XDG_DATA_HOME/man/man1/dx.1" "uninstall removes the man link"
want_gone "$XDG_DATA_HOME/bash-completion/completions/dx" "uninstall removes the completion"

printf '== command (launcher name != package name) ==\n'
# ripgrep-style: the package is "ripgrepx", users type "rgx"; bash-completion
# looks up completions/<command>, so the file must be named after it too.
cm="$WORK/cm"; mkdir -p "$cm/bin" "$cm/share"
printf '#!/usr/bin/env bash\necho cm ran\n' > "$cm/bin/rgx"; chmod +x "$cm/bin/rgx"
printf 'complete -W "x" rgx\n' > "$cm/share/rgx.bash"
printf 'name = ripgrepx\nversion = 1\narch = x86_64\nos = linux\nexec = bin/rgx\ncommand = rgx\nbash_completion = share/rgx.bash\n' > "$cm/manifest"
bsrun build "$cm" -o "$WORK/cm.bs" >/dev/null 2>&1
bash "$WORK/cm.bs" --install >/dev/null 2>&1
cm_out="$(bash "$HOME/.local/bin/rgx" 2>/dev/null)"
if contains "$cm_out" "cm ran"; then ok "launcher is named by command"; else no "launcher is named by command"; fi
want_gone "$HOME/.local/bin/ripgrepx" "no launcher under the package name"
want_file "$XDG_DATA_HOME/bash-completion/completions/rgx" "completion is named by command"
file_has "^Exec=\"$HOME/.local/bin/rgx\"" "$XDG_DATA_HOME/applications/ripgrepx.desktop" "desktop entry runs the command launcher"
bash "$WORK/cm.bs" --uninstall >/dev/null 2>&1
want_gone "$HOME/.local/bin/rgx" "uninstall removes the command launcher"
printf 'name = ripgrepx\nversion = 1\narch = x86_64\nos = linux\nexec = bin/rgx\ncommand = rgx\nextra_exec = bin/rgx\n' > "$cm/manifest"
if bsrun -y build "$cm" -o "$WORK/cm2.bs" >/dev/null 2>&1; then no "extra_exec colliding with command is rejected"; else ok "extra_exec colliding with command is rejected"; fi

printf '== extra_exec + clean upgrade ==\n'
up="$WORK/up"; mkdir -p "$up/bin"
printf '#!/usr/bin/env bash\necho upapp v1\n' > "$up/bin/upapp"; chmod +x "$up/bin/upapp"
printf '#!/usr/bin/env bash\necho xtool here\n' > "$up/bin/xtool"; chmod +x "$up/bin/xtool"
printf 'name = upapp\nversion = 1\narch = x86_64\nos = linux\nexec = bin/upapp\nextra_exec = bin/xtool\n' > "$up/manifest"
bsrun build "$up" -o "$WORK/up1.bs" >/dev/null 2>&1
bash "$WORK/up1.bs" --install >/dev/null 2>&1
want_file "$HOME/.local/bin/xtool" "extra_exec gets its own launcher"
xt_out="$(bash "$HOME/.local/bin/xtool" 2>/dev/null)"
if contains "$xt_out" "xtool here"; then ok "extra launcher runs the extra exec"; else no "extra launcher runs the extra exec"; fi
# v2 drops the extra tool; --install over v1 must not leave its launcher behind.
rm -f "$up/bin/xtool"
printf 'name = upapp\nversion = 2\narch = x86_64\nos = linux\nexec = bin/upapp\n' > "$up/manifest"
bsrun build "$up" -o "$WORK/up2.bs" >/dev/null 2>&1
bash "$WORK/up2.bs" --install >/dev/null 2>&1
want_gone "$HOME/.local/bin/xtool" "upgrade removes the dropped extra launcher"
file_has "version = 2" "$XDG_DATA_HOME/installer-bs/upapp/manifest" "upgrade replaced the payload"
bash "$WORK/up2.bs" --uninstall >/dev/null 2>&1

printf '== data safety (foreign paths, atomic upgrade) ==\n'
ds="$WORK/ds"; mkdir -p "$ds/bin" "$HOME/.local/bin"
printf '#!/usr/bin/env bash\necho ds v1\n' > "$ds/bin/ds"; chmod +x "$ds/bin/ds"
# Incompressible filler, so cutting the file in half truncates the payload.
head -c 200000 /dev/urandom > "$ds/bin/blob"
printf 'name = ds\nversion = 1\narch = x86_64\nos = linux\nexec = bin/ds\n' > "$ds/manifest"
bsrun build "$ds" -o "$WORK/ds.bs" >/dev/null 2>&1
dsdir="$XDG_DATA_HOME/installer-bs/ds"
# A same-named dir that is not ours must survive both --install and --uninstall.
mkdir -p "$dsdir"; echo keep > "$dsdir/USER-DATA"
if bash "$WORK/ds.bs" --install >/dev/null 2>&1; then no "install refuses a foreign app dir"; else ok "install refuses a foreign app dir"; fi
if bash "$WORK/ds.bs" --uninstall >/dev/null 2>&1; then no "uninstall refuses a foreign app dir"; else ok "uninstall refuses a foreign app dir"; fi
want_file "$dsdir/USER-DATA" "foreign app dir left untouched"
rm -rf "$dsdir"
# The launcher path is already taken by the user's own script.
printf '#!/bin/sh\necho mine\n' > "$HOME/.local/bin/ds"
if bash "$WORK/ds.bs" --install >/dev/null 2>&1; then no "install refuses to overwrite a foreign file"; else ok "install refuses to overwrite a foreign file"; fi
file_has "echo mine" "$HOME/.local/bin/ds" "foreign file left as it was"
want_gone "$dsdir" "refused install leaves no app dir"
if bash "$WORK/ds.bs" --install --force >/dev/null 2>&1; then ok "--force takes the path over"; else no "--force takes the path over"; fi
file_has "Generated by Installer-BS" "$HOME/.local/bin/ds" "forced install wrote its launcher"
# A truncated download must not destroy the working install.
dsize=$(wc -c < "$WORK/ds.bs")
head -c "$((dsize / 2))" "$WORK/ds.bs" > "$WORK/ds-half.bs"
if bash "$WORK/ds-half.bs" --install >/dev/null 2>&1; then no "truncated package fails to install"; else ok "truncated package fails to install"; fi
ds_out="$(bash "$HOME/.local/bin/ds" 2>/dev/null)"
if contains "$ds_out" "ds v1"; then ok "failed upgrade keeps the old install working"; else no "failed upgrade keeps the old install working"; fi
if compgen -G "$dsdir.bs-*" >/dev/null; then no "failed upgrade leaves no staging dir"; else ok "failed upgrade leaves no staging dir"; fi
bash "$WORK/ds.bs" --uninstall >/dev/null 2>&1
want_gone "$HOME/.local/bin/ds" "uninstall removes the taken-over file"
# The registry takes a package name, never a path.
mkdir -p "$WORK/victim"; : > "$WORK/victim/.bs-files"; printf 'name = victim\n' > "$WORK/victim/manifest"
if bsrun -y uninstall "../../../../victim" >/dev/null 2>&1; then no "bs uninstall rejects a path as name"; else ok "bs uninstall rejects a path as name"; fi
want_file "$WORK/victim/manifest" "path-like name removed nothing"
# An isolated home cannot be shared by all users of a system install.
printf 'name = dsiso\nversion = 1\narch = x86_64\nos = linux\nexec = bin/ds\nisolate_home = true\n' > "$ds/manifest"
bsrun -y build "$ds" -o "$WORK/dsiso.bs" >/dev/null 2>&1
iso_rc=0; iso_out="$(bash "$WORK/dsiso.bs" --install --system 2>&1)" || iso_rc=$?
if [[ "$iso_rc" -ne 0 ]] && contains "$iso_out" "isolated home"; then ok "isolate_home refuses a --system install"; else no "isolate_home refuses a --system install"; fi

printf '== recipe build (deb) ==\n'
if command -v ar >/dev/null 2>&1; then
	debroot="$WORK/debroot"; mkdir -p "$debroot/usr/bin"
	printf '#!/usr/bin/env bash\necho debby ok\n' > "$debroot/usr/bin/debby"; chmod +x "$debroot/usr/bin/debby"
	( cd "$debroot" && tar -czf "$WORK/data.tar.gz" . )
	printf '2.0\n' > "$WORK/debian-binary"
	tar -czf "$WORK/control.tar.gz" --files-from /dev/null
	( cd "$WORK" && ar rc fake.deb debian-binary control.tar.gz data.tar.gz )
	debsum="$(sha256sum "$WORK/fake.deb" | cut -d' ' -f1)"
	cat > "$WORK/recipe_deb" <<RECIPE
name=debby
version=1.0
arch=x86_64
os=linux
exec=usr/bin/debby
source_type=deb
source_url=$WORK/fake.deb
source_sha256=$debsum
RECIPE
	# A Windows (mingw) ar writes `ar p` output in text mode (\n -> \r\n), which
	# corrupts any binary member: that host cannot read a .deb at all. Compare
	# bytes (Cygwin's $(...) would hide the \r).
	if ! ar p "$WORK/fake.deb" debian-binary 2>/dev/null | cmp -s - "$WORK/debian-binary"; then
		printf '  skip: this ar mangles binary output (mingw?)\n'
	else
		if bsrun make "$WORK/recipe_deb" -o "$WORK/debby.bs" >/dev/null 2>&1; then ok "recipe build (deb) exits 0"; else no "recipe build (deb) exits 0"; fi
		deb_out="$(bash "$WORK/debby.bs" 2>/dev/null)"
		if contains "$deb_out" "debby ok"; then ok "deb-sourced package runs"; else no "deb-sourced package runs"; fi
	fi
else
	printf '  skip: no ar (binutils)\n'
fi

printf '== cache command ==\n'
cache_list="$(bsrun cache 2>/dev/null)"
if contains "$cache_list" "installer-bs"; then ok "bs cache lists extraction dirs"; else no "bs cache lists extraction dirs"; fi
if bsrun -y cache clean scache >/dev/null 2>&1; then ok "bs cache clean <name> exits 0"; else no "bs cache clean <name> exits 0"; fi
want_gone "$XDG_CACHE_HOME/installer-bs/scache-9.9" "named cache dir removed"
want_file "$XDG_CACHE_HOME/installer-bs/hello-1.0.0" "other cache dirs survive a named clean"
bsrun -y cache clean >/dev/null 2>&1
want_gone "$XDG_CACHE_HOME/installer-bs/hello-1.0.0" "full clean removes the rest"
for n in cc cc-two; do
	mkdir -p "$WORK/$n/bin"; printf '#!/usr/bin/env bash\necho %s\n' "$n" > "$WORK/$n/bin/a"; chmod +x "$WORK/$n/bin/a"
	printf 'name = %s\nversion = 1\narch = x86_64\nos = linux\nexec = bin/a\n' "$n" > "$WORK/$n/manifest"
	bsrun build "$WORK/$n" -o "$WORK/$n.bs" >/dev/null 2>&1; bash "$WORK/$n.bs" >/dev/null 2>&1
done
bsrun -y cache clean cc >/dev/null 2>&1
want_gone "$XDG_CACHE_HOME/installer-bs/cc-1" "clean <name> removes that package's cache"
want_file "$XDG_CACHE_HOME/installer-bs/cc-two-1" "clean <name> spares a name that merely starts the same"

printf '== portable isolated home ==\n'
ih="$WORK/ih"; mkdir -p "$ih/bin"
# shellcheck disable=SC2016  # $HOME must expand inside the generated app, not here
printf '#!/usr/bin/env bash\necho run >> "$HOME/state"; wc -l < "$HOME/state"\n' > "$ih/bin/app"; chmod +x "$ih/bin/app"
printf 'name = ih\nversion = 1\narch = x86_64\nos = linux\nexec = bin/app\nisolate_home = true\n' > "$ih/manifest"
bsrun -y build "$ih" -o "$WORK/ih.bs" >/dev/null 2>&1
bash "$WORK/ih.bs" >/dev/null 2>&1
printf '# rebuilt\n' >> "$ih/bin/app"
bsrun -y build "$ih" -o "$WORK/ih.bs" >/dev/null 2>&1
ih_out="$(bash "$WORK/ih.bs" 2>/dev/null)"
if [[ "$ih_out" == *2 ]]; then ok "rebuilt package keeps the isolated home"; else no "rebuilt package keeps the isolated home"; fi
printf 'name = ih\nversion = 2\narch = x86_64\nos = linux\nexec = bin/app\nisolate_home = true\n' > "$ih/manifest"
bsrun -y build "$ih" -o "$WORK/ih2.bs" >/dev/null 2>&1
ih_out2="$(bash "$WORK/ih2.bs" 2>/dev/null)"
if [[ "$ih_out2" == *3 ]]; then ok "new version starts from the previous home"; else no "new version starts from the previous home"; fi
want_file "$XDG_CACHE_HOME/installer-bs/ih-1/home/state" "previous version keeps its own home"
cache_ls="$(bsrun cache 2>/dev/null)"
if contains "$cache_ls" "home/"; then ok "bs cache flags dirs holding app data"; else no "bs cache flags dirs holding app data"; fi
bash "$WORK/ds-half.bs" >/dev/null 2>&1
if compgen -G "$XDG_CACHE_HOME/installer-bs/ds-1.tmp.*" >/dev/null; then no "failed portable run leaves no temp dir"; else ok "failed portable run leaves no temp dir"; fi

printf '== injection regression ==\n'
evil="$WORK/evil"; mkdir -p "$evil/bin"
printf '#!/usr/bin/env bash\necho hi\n' > "$evil/bin/x"; chmod +x "$evil/bin/x"
# A malicious comment value: must be stored/printed as data, never executed.
# shellcheck disable=SC2016  # the $(...) must stay literal in the manifest
printf 'name = evil\nversion = 1\narch = x86_64\nos = linux\nexec = bin/x\ncomment = $(touch %s/PWNED)\n' "$WORK" > "$evil/manifest"
bsrun build "$evil" -o "$WORK/evil.bs" >/dev/null 2>&1
bash "$WORK/evil.bs" --info >/dev/null 2>&1
want_gone "$WORK/PWNED" "manifest value is data, not executed"

printf '== recipe build (tar) ==\n'
app="$WORK/app"; mkdir -p "$app/bin"
printf '#!/usr/bin/env bash\necho recipe app ok\n' > "$app/bin/demo"; chmod +x "$app/bin/demo"
( cd "$app" && tar -czf "$WORK/demo.tgz" -- * )
sum="$(sha256sum "$WORK/demo.tgz" | cut -d' ' -f1)"
cat > "$WORK/recipe" <<RECIPE
name=demo
version=2.0
arch=x86_64
os=linux
exec=bin/demo
source_type=tar
source_url=$WORK/demo.tgz
source_sha256=$sum
RECIPE
if bsrun make "$WORK/recipe" -o "$WORK/demo.bs" >/dev/null 2>&1; then ok "recipe build (tar) exits 0"; else no "recipe build (tar) exits 0"; fi
want_file "$WORK/demo.bs" "recipe produced package"
rout="$(bash "$WORK/demo.bs" 2>/dev/null)"
if contains "$rout" "recipe app ok"; then ok "recipe package runs"; else no "recipe package runs"; fi
# A wrong checksum must abort the build.
sed 's/^source_sha256=.*/source_sha256=deadbeef/' "$WORK/recipe" > "$WORK/recipe_bad"
if bsrun make "$WORK/recipe_bad" -o "$WORK/bad.bs" >/dev/null 2>&1; then no "recipe rejects bad sha256"; else ok "recipe rejects bad sha256"; fi

printf '== bundling (compiled binary + custom .so) ==\n'
if [[ "$(uname -s)" == Linux ]] && { command -v cc >/dev/null 2>&1 || command -v gcc >/dev/null 2>&1; }; then
	if bsrun make "$ROOT/examples/greeter/recipe" -o "$WORK/greeter.bs" >/dev/null 2>&1; then ok "greeter recipe builds (ldd bundling)"; else no "greeter recipe builds (ldd bundling)"; fi
	# The custom library now exists ONLY inside the package; running it proves the
	# bundle is found via the runtime's LD_LIBRARY_PATH.
	gout="$(bash "$WORK/greeter.bs" 2>/dev/null)"
	if contains "$gout" "greetings from a bundled shared library"; then ok "bundled .so resolved at runtime"; else no "bundled .so resolved at runtime"; fi
	bash "$WORK/greeter.bs" --extract "$WORK/gx" >/dev/null 2>&1
	want_file "$WORK/gx/lib/libgreet.so" "package carries the bundled libgreet.so"
	# No build-temp path is baked into the binary: two builds are identical.
	bsrun make "$ROOT/examples/greeter/recipe" -o "$WORK/greeter2.bs" >/dev/null 2>&1
	if cmp -s "$WORK/greeter.bs" "$WORK/greeter2.bs"; then ok "greeter builds are byte-identical"; else no "greeter builds are byte-identical"; fi
	# Rebuilding the unpacked tree: the lib already in the payload is kept, not
	# re-copied (or replaced) from the host.
	gb_out="$(bsrun -y build "$WORK/gx" -o "$WORK/gx2.bs" 2>&1)"
	if contains "$gb_out" "bundled 0 lib(s), kept 1"; then ok "bundling keeps a library the payload already carries"; else no "bundling keeps a library the payload already carries"; fi
else
	printf '  skip: no C compiler\n'
fi
# The exclude list keeps the host's GPU/display/glibc stack out of packages,
# and only that: app libraries still get bundled.
ex_re="$(sed -n "s/^BS_BUNDLE_EXCLUDE='\(.*\)'$/\1/p" "$ROOT/lib/bundle.sh")"
ex_bad=""
for so in libGL.so.1 libEGL.so.1 libvulkan.so.1 libdrm.so.2 libX11.so.6 libxcb-shm.so.0 libfontconfig.so.1 libasound.so.2 libnss_files.so.2 libresolv.so.2 ld-linux-x86-64.so.2; do
	[[ "$so" =~ $ex_re ]] || ex_bad+=" $so"
done
for so in libssl.so.1.1 libQt5Core.so.5 libgreet.so libpng16.so.16 libzstd.so.1; do
	[[ "$so" =~ $ex_re ]] && ex_bad+=" !$so"
done
if [[ -n "$ex_re" && -z "$ex_bad" ]]; then ok "bundle excludelist: host stack out, app libs in"; else no "bundle excludelist: host stack out, app libs in ($ex_bad)"; fi

printf '== verify without a signature ==\n'
cp "$WORK/ev.bs" "$WORK/naked.bs"
if bsrun verify "$WORK/naked.bs" >/dev/null 2>&1; then no "verify fails when there is nothing to check"; else ok "verify fails when there is nothing to check"; fi
# A sidecar that names another file must not vouch for this one.
( cd "$WORK" && sha256sum dx.bs > naked.bs.sha256 )
if bsrun verify "$WORK/naked.bs" >/dev/null 2>&1; then no "verify: a sidecar for another file does not match"; else ok "verify: a sidecar for another file does not match"; fi
if bash "$WORK/naked.bs" --check >/dev/null 2>&1; then no "--check: a sidecar for another file does not match"; else ok "--check: a sidecar for another file does not match"; fi

printf '== sign / verify ==\n'
if command -v gpg >/dev/null 2>&1; then
	export GNUPGHOME="$WORK/gnupg"; mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"
	cat > "$WORK/keyparams" <<'KEY'
%no-protection
Key-Type: eddsa
Key-Curve: ed25519
Name-Real: BS Test
Name-Email: test@bs.local
Expire-Date: 0
%commit
KEY
	if gpg --batch --gen-key "$WORK/keyparams" >/dev/null 2>&1; then
		if bsrun sign "$out" >/dev/null 2>&1; then ok "sign creates a signature"; else no "sign creates a signature"; fi
		want_file "$out.sig" "signature file produced"
		if bsrun verify "$out" >/dev/null 2>&1; then ok "verify accepts a good signature"; else no "verify accepts a good signature"; fi
		cp "$out" "$WORK/tampered.bs"; printf 'x' >> "$WORK/tampered.bs"; cp "$out.sig" "$WORK/tampered.bs.sig"
		if bsrun verify "$WORK/tampered.bs" >/dev/null 2>&1; then no "verify rejects a tampered package"; else ok "verify rejects a tampered package"; fi
		fpr="$(gpg --batch --with-colons --list-keys 2>/dev/null | awk -F: '/^fpr:/{print $10; exit}')"
		other=0123456789ABCDEF0123456789ABCDEF01234567
		if bsrun verify "$out" -k "$fpr" >/dev/null 2>&1; then ok "verify -k accepts the expected signer"; else no "verify -k accepts the expected signer"; fi
		if bsrun verify "$out" -k "$other" >/dev/null 2>&1; then no "verify -k rejects another signer"; else ok "verify -k rejects another signer"; fi
		if BS_TRUSTED_KEY="$other" bash "$out" --check >/dev/null 2>&1; then no "--check honours BS_TRUSTED_KEY"; else ok "--check honours BS_TRUSTED_KEY"; fi
		# A public key missing from the keyring means "unverified", not "forged".
		mkdir -p "$WORK/gnupg-empty"; chmod 700 "$WORK/gnupg-empty"
		nk_rc=0; nk_out="$(GNUPGHOME="$WORK/gnupg-empty" bsrun verify "$out" 2>&1)" || nk_rc=$?
		if [[ "$nk_rc" -ne 0 ]] && contains "$nk_out" "not in your keyring" && ! contains "$nk_out" "BAD"; then
			ok "verify: unknown signer is reported as unverified, not BAD"
		else
			no "verify: unknown signer is reported as unverified, not BAD"
		fi
		ck_rc=0; ck_out="$(GNUPGHOME="$WORK/gnupg-empty" bash "$out" --check 2>&1)" || ck_rc=$?
		if [[ "$ck_rc" -eq 0 ]] && contains "$ck_out" "not in your keyring"; then ok "--check: unknown signer is a note, not a failure"; else no "--check: unknown signer is a note, not a failure"; fi
	else
		printf '  skip: gpg key generation failed\n'
	fi
else
	printf '  skip: gpg not installed\n'
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
