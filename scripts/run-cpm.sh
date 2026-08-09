#!/bin/bash
#=========================================================================
#  MFA Mikrocomputer (Berufsfoerderungszentrum Essen, 8085)
#  CP/M 2.2 - the open source package by Mike Douglas / Robert Flossmann
#
#    ./run-cpm.sh            start CP/M in a window
#    ./run-cpm.sh --check    headless self test, no window
#    ./run-cpm.sh --rebuild  rebuild the emulator from source (slow, needs net)
#
#  At the  *  prompt of the MFAMON monitor type  B  to boot the disk.
#=========================================================================
set -euo pipefail
cd "$(dirname "$0")"

MACHINE=mfacpm
DISK=./disks/mcpm720.img
LUACAP=./lua/cap.lua
KEYS='3:B~|14:DIR~|22:STAT~'          # boot, then DIR and STAT at the A> prompt
SECONDS_EMU=30

MAME=./bin/mfa
WORK=./work

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
die()  { printf '\n\033[1;31m!!! %s\033[0m\n' "$*" >&2; exit 1; }

# MAME's own build cannot cope with a path containing spaces
case "$PWD" in
	*[[:space:]]*) die "the path contains a space: $PWD
    Move the package somewhere without spaces, e.g. ~/mfa-portable" ;;
esac

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi

# A run as root followed by one as a normal user leaves root-owned files
# behind.  Only ever reclaim *towards* the unprivileged user - doing this as
# root would hand the whole package to root and lock the normal user out.
if [ "$(id -u)" -ne 0 ] && [ -n "$(find . ! -user "$(id -un)" -print -quit 2>/dev/null)" ]; then
	say "reclaiming file ownership left behind by an earlier root run"
	$SUDO chown -R "$(id -u):$(id -g)" . 2>/dev/null \
		|| info "could not chown - continuing, see below if this breaks"
fi

ensure_runtime_deps() {
	[ -x "$MAME" ] || die "$MAME is missing - run ./run-cpm.sh --rebuild"

	local missing
	missing=$(ldd "$MAME" 2>/dev/null | awk '/not found/{print $1}' | sort -u || true)
	if [ -z "$missing" ]; then return 0; fi

	say "installing runtime libraries"
	info "missing: $(echo $missing | tr '\n' ' ')"
	$SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq
	$SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
		libsdl2-2.0-0 libsdl2-ttf-2.0-0 libfontconfig1 libpulse0 \
		libqt6core6 libqt6gui6 libqt6widgets6 libqt6dbus6 || true

	missing=$(ldd "$MAME" 2>/dev/null | awk '/not found/{print $1}' | sort -u || true)
	if [ -n "$missing" ]; then die "still missing shared libraries: $missing"; fi
	return 0
}

prepare_work() {
	# a scratch directory left behind by a root run can simply be thrown away
	if [ -e "$WORK" ] && [ ! -w "$WORK" ]; then rm -rf "$WORK" 2>/dev/null || true; fi
	mkdir -p "$WORK" 2>/dev/null || true
	[ -w "$WORK" ] || die "cannot write to $WORK - an earlier run as root owns it.
    Fix it with:   sudo rm -rf $WORK
    (or reclaim everything:   sudo chown -R \$(id -un) . )"
}

hand_back_work() {
	# running as root would leave root-owned scratch files behind and lock the
	# normal user out on the next run - hand them to whoever owns the package
	if [ "$(id -u)" -eq 0 ]; then
		chown -R "$(stat -c '%u:%g' .)" "$WORK" 2>/dev/null || true
	fi
}

check() {
	ensure_runtime_deps
	prepare_work
	cp -f "$DISK" "$WORK/cpm.img"     # test on a copy, keep the shipped image pristine

	say "booting CP/M 2.2 and running DIR and STAT"
	rm -f "$WORK/cpm.log"
	MFA_LOG="$WORK/cpm.log" MFA_SCRIPT="$KEYS" MFA_QUIT="$SECONDS_EMU" \
	timeout 600 "$MAME" "$MACHINE" \
		-rompath ./roms -flop1 "$WORK/cpm.img" -skip_gameinfo \
		-video none -sound none -nothrottle \
		-cfg_directory "$WORK/cfg" -nvram_directory "$WORK/nvram" \
		-autoboot_script "$LUACAP" -autoboot_delay 0 \
		>"$WORK/mame.log" 2>&1 || true

	[ -s "$WORK/cpm.log" ] || { tail -20 "$WORK/mame.log"; die "no console output captured"; }
	sed -e 's/\r$//' "$WORK/cpm.log"

	hand_back_work

	say "result"
	if grep -q 'MFA 720K' "$WORK/cpm.log" && grep -q 'PIP *COM' "$WORK/cpm.log" \
	   && grep -q 'R/W, Space' "$WORK/cpm.log"; then
		info "PASS - the monitor booted the disk, the CCP answered DIR and STAT"
	else
		die "FAIL - see $WORK/cpm.log"
	fi
}

rebuild() {
	say "installing build dependencies"
	$SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq
	$SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
		git build-essential python3 libsdl2-dev libsdl2-ttf-dev \
		libfontconfig1-dev libpulse-dev qt6-base-dev

	if [ ! -d mame ]; then
		say "cloning MAME (about 1.2 GB, this takes a while)"
		git clone --depth 1 https://github.com/mamedev/mame.git mame
	fi

	say "installing the MFA driver into the MAME tree"
	cp src/mfacpm.cpp mame/src/mame/skeleton/mfacpm.cpp
	python3 - <<-'EOF'
		p = "mame/src/mame/mame.lst"
		s = open(p, encoding="utf-8", errors="replace").read()
		if "skeleton/mfacpm.cpp" not in s:
		    s = s.replace("@source:skeleton/mfabfz.cpp",
		                  "@source:skeleton/mfacpm.cpp\nmfacpm\nmfamdos\n\n@source:skeleton/mfabfz.cpp", 1)
		    open(p, "w", encoding="utf-8").write(s)
		    print("    mame.lst patched")
	EOF

	# luaengine.cpp needs roughly 4 GB on its own - keep the job count low
	local jobs=$(( $(nproc) < 4 ? $(nproc) : 4 ))
	say "building (only the MFA driver is compiled in, -j$jobs)"
	info "this takes 30-60 minutes on a typical VM"
	( cd mame && make SUBTARGET=mfa SOURCES=src/mame/skeleton/mfacpm.cpp \
		NOWERROR=1 REGENIE=1 -j"$jobs" )

	mkdir -p bin && cp mame/mfa bin/mfa && strip bin/mfa
	info "bin/mfa rebuilt"
}

interactive() {
	ensure_runtime_deps
	prepare_work
	[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || die "no graphical display - use ./run-cpm.sh --check instead"

	say "starting CP/M 2.2"
	info "at the  *  prompt of the monitor type  B  to boot the disk"
	info "then try  DIR  and  STAT  at the  A>  prompt"
	info "close the window to quit"
	exec "$MAME" "$MACHINE" \
		-rompath ./roms -flop1 "$DISK" -skip_gameinfo \
		-window -nomaximize \
		-cfg_directory "$WORK/cfg" -nvram_directory "$WORK/nvram"
}

case "${1:-}" in
	"")        interactive ;;
	--check)   check ;;
	--rebuild) rebuild; check ;;
	-h|--help) sed -n '3,11p' "$0" | sed 's/^#//' ;;
	*)         die "unknown option '$1' - try ./run-cpm.sh --help" ;;
esac
