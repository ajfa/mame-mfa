#!/bin/bash
# MFA Mikrocomputer - CP/M 2.2 (deramp / Mike Douglas open source package)
#
#   ./run-cpm.sh            interactive window
#   ./run-cpm.sh --check    headless boot test, prints the console log
#
# At the MFAMON prompt type  B  to boot CP/M.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
MAME="${MAME:-$HERE/mfa}"
ROMS="$HERE/roms"
DISK="${DISK:-$HERE/disks/mcpm720.img}"

COMMON=(-rompath "$ROMS" -flop1 "$DISK" -skip_gameinfo)

if [ "${1:-}" = "--check" ]; then
	LOG=${LOG:-/tmp/mfa-console.log}
	MFA_LOG="$LOG" \
	MFA_SCRIPT="${MFA_SCRIPT:-3:B~|14:DIR~|22:STAT~}" \
	MFA_QUIT="${MFA_QUIT:-30}" \
	"$MAME" mfacpm "${COMMON[@]}" \
		-video none -sound none -nothrottle \
		-autoboot_script "$HERE/cap.lua" -autoboot_delay 0 \
		>/tmp/mfa-mame.log 2>&1
	echo "----- console -----"
	cat "$LOG"
else
	exec "$MAME" mfacpm "${COMMON[@]}" -window -nomaximize
fi
