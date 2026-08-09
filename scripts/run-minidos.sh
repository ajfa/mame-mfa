#!/bin/bash
# MFA Mikrocomputer - MAT85+ monitor with the BFZ Mini-DOS 1.4 extension
#
#   ./run-minidos.sh            interactive window
#   ./run-minidos.sh --check    headless test, prints the console log
#
# IMPORTANT: MAT85 measures the terminal's baud rate from the first
# character it receives, and that character must be <SPACE>.  So after
# reset press SPACE once - the banner appears only then.
#
# Then:  F <CR>   enters Mini-DOS
#        D <CR>   directory      A <CR>  = drive A
#        F <CR>   format         S <CR>  = save,  L <CR> = load
#        Q <CR>   back to MAT85
# Every menu letter has to be terminated with <CR>.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
MAME="${MAME:-$HERE/mfa}"
DISK="${DISK:-$HERE/disks/fmt320.img}"

COMMON=(-rompath "$HERE/roms" -flop1 "$DISK" -skip_gameinfo)

if [ "${1:-}" = "--check" ]; then
	LOG=${LOG:-/tmp/mfa-minidos.log}
	MFA_LOG="$LOG" \
	MFA_SCRIPT="${MFA_SCRIPT:-2: |6:F~|10:D~|16:A~}" \
	MFA_QUIT="${MFA_QUIT:-40}" \
	"$MAME" mfamdos "${COMMON[@]}" \
		-video none -sound none -nothrottle \
		-autoboot_script "$HERE/mdoscap.lua" -autoboot_delay 0 \
		>/tmp/mfa-mame.log 2>&1
	echo "----- console -----"
	sed -e 's/<PC=[0-9A-F]* SP=[0-9A-F]* A=[0-9A-F]* HL=[0-9A-F]*>//g' "$LOG"
else
	exec "$MAME" mfamdos "${COMMON[@]}" -window -nomaximize
fi
