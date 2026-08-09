#!/bin/bash
#=========================================================================
#  MFA Mikrocomputer (Berufsfoerderungszentrum Essen, 8085)
#  MAT85+ monitor with the BFZ Mini-DOS 1.4 disk extension (1985)
#
#    ./run-minidos.sh            start in a window
#    ./run-minidos.sh --manual   start without the automatic key sequence
#    ./run-minidos.sh --check    headless self test, no window
#    ./run-minidos.sh --asm      re-assemble Mini-DOS from its 1985 source
#    ./run-minidos.sh --rebuild  rebuild the emulator from source (slow)
#
#  PRESS SPACE ONCE after reset - MAT85 has no baud rate generator and
#  measures the terminal speed from that first character.  Only then does
#  it print its banner.  Inside the DOS every menu letter needs <RETURN>.
#=========================================================================
set -euo pipefail
cd "$(dirname "$0")"

MACHINE=mfamdos
DISK=./disks/mfados.img
LUACAP=./lua/mdoscap.lua
KEYS='2: |6:F~|10:D~|16:A~'           # SPACE for the auto-baud, F = DOS, D = dir, A = drive
SECONDS_EMU=40

MAME=./bin/mfa
WORK=./work
MANUAL=no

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
	[ -x "$MAME" ] || die "$MAME is missing - run ./run-minidos.sh --rebuild"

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
	cp -f "$DISK" "$WORK/mdos.img"    # test on a copy, keep the shipped image pristine

	say "entering Mini-DOS and reading the directory of the disk"
	rm -f "$WORK/mdos.log"
	MFA_LOG="$WORK/mdos.log" MFA_SCRIPT="$KEYS" MFA_QUIT="$SECONDS_EMU" \
	timeout 600 "$MAME" "$MACHINE" \
		-rompath ./roms -flop1 "$WORK/mdos.img" -skip_gameinfo \
		-video none -sound none -nothrottle \
		-cfg_directory "$WORK/cfg" -nvram_directory "$WORK/nvram" \
		-autoboot_script "$LUACAP" -autoboot_delay 0 \
		>"$WORK/mame.log" 2>&1 || true

	[ -s "$WORK/mdos.log" ] || { tail -20 "$WORK/mame.log"; die "no console output captured"; }
	sed -e 's/\r$//' "$WORK/mdos.log"

	local guest=fail
	if grep -q 'MINI-DOS V1.4' "$WORK/mdos.log" && grep -q 'TESTFILE' "$WORK/mdos.log" \
	   && grep -q 'FREIE 4K-BYTE-BLOECKE' "$WORK/mdos.log"; then
		guest=ok
	fi

	# The check above taps the character inside the CPU, which proves the
	# software runs but says nothing about the serial line.  This second pass
	# looks at what the terminal actually displays, which is what the user
	# sees - a wrong frame format shows up here and nowhere else.
	say "checking what the terminal really displays"
	MFA_SCREENDUMP=22 MFA_AUTO=dir \
	timeout 600 "$MAME" "$MACHINE" \
		-rompath ./roms -flop1 "$WORK/mdos.img" -skip_gameinfo \
		-video none -sound none -nothrottle \
		-cfg_directory "$WORK/cfg" -nvram_directory "$WORK/nvram" \
		-snapshot_directory "$WORK/snap" \
		-autoboot_script ./lua/minidos-auto.lua -autoboot_delay 0 \
		>"$WORK/mdos-screen.log" 2>&1 || true

	local lit
	lit=$(awk '/^lit pixels:/{print $3}' "$WORK/mdos-screen.log" | tail -1)
	lit=${lit:-0}
	sed -n '/^lit pixels:/,$p' "$WORK/mdos-screen.log" | head -26
	info "screen shows $lit lit pixels (a blank screen with just a cursor is about 80)"

	hand_back_work

	say "result"
	[ "$guest" = ok ] || die "FAIL - the DOS did not answer as expected, see $WORK/mdos.log"
	[ "$lit" -gt 1000 ] || die "FAIL - the terminal screen is blank ($lit lit pixels).
    The guest is running but its output is not reaching the terminal - check
    the serial frame format in the driver."
	info "PASS - the DOS listed the file on the disk and the terminal displays it"
}

reassemble() {
	command -v python3 >/dev/null || die "python3 is required"
	prepare_work
	say "assembling BFZ Mini-DOS 1.4 from the 1985 source"
	python3 src/asm8085.py src/minidos14.asm "$WORK/minidos14.bin" 0x4000 0x1000
	if cmp -s "$WORK/minidos14.bin" roms/mfamdos/minidos14.bin; then
		info "identical to the shipped ROM image"
	else
		die "the freshly assembled image differs from the shipped one"
	fi
	hand_back_work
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
	[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || die "no graphical display - use ./run-minidos.sh --check instead"

	local auto=()
	say "starting MAT85+ with BFZ Mini-DOS 1.4"
	if [ "$MANUAL" = "no" ]; then
		auto=(-autoboot_script ./lua/minidos-auto.lua -autoboot_delay 0)
		info "the auto-baud SPACE and the  F  that enters the DOS are sent for you;"
		info "give it a few seconds, the banner prints at 2400 baud"
		info "MFA_AUTO=space stops at the monitor, MFA_AUTO=dir also lists drive A"
		info "pass --manual to type everything yourself"
	else
		info "PRESS SPACE once first - the monitor measures the terminal speed from"
		info "that character and only then prints its banner"
		info "then  F <RETURN>  enters the DOS"
	fi
	info "every menu letter needs <RETURN>:"
	info "  D <RETURN>  directory    F <RETURN>  format    S <RETURN>  save"
	info "  A <RETURN>  = drive A    Q <RETURN>  back to the monitor"
	info "close the window to quit"

	exec "$MAME" "$MACHINE" \
		-rompath ./roms -flop1 "$DISK" -skip_gameinfo \
		-window -nomaximize "${auto[@]}" \
		-cfg_directory "$WORK/cfg" -nvram_directory "$WORK/nvram"
}

case "${1:-}" in
	"")        interactive ;;
	--manual)  MANUAL=yes; interactive ;;
	--check)   check ;;
	--asm)     reassemble ;;
	--rebuild) rebuild; check ;;
	-h|--help) sed -n '3,14p' "$0" | sed 's/^#//' ;;
	*)         die "unknown option '$1' - try ./run-minidos.sh --help" ;;
esac
