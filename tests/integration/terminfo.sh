#!/usr/bin/env bash
# Checks terminfo/baremtty.terminfo: it compiles without warnings, its keys are those of xterm, and its
# strings have the effect that ncurses expects from them.
#
# usage: tests/integration/terminfo.sh <screen-dump binary>
set -euo pipefail
export LC_ALL=C

root=$(cd "$(dirname "$0")/../.." && pwd)
dump=$(realpath "${1:?usage: terminfo.sh <screen-dump binary>}")
for tool in tic infocmp tput; do
    command -v "$tool" >/dev/null || { echo "SKIPPED: $tool is not installed"; exit 77; }
done
work=$(mktemp -d "${TMPDIR:-/tmp}/baremtty-terminfo.XXXXXX")
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL $*" >&2; exit 1; }

warnings=$(tic -c -x "$root/terminfo/baremtty.terminfo" 2>&1)
[ -z "$warnings" ] || fail "tic: $warnings"
tic -x -o "$work" "$root/terminfo/baremtty.terminfo"
export TERMINFO=$work TERM=xterm-baremtty

# Everything has the same value as for xterm-256color, apart from what baremTTY adds or lacks.
infocmp -x -1 xterm-baremtty | sort >"$work/ours"
TERMINFO='' infocmp -x -1 xterm-256color | sort >"$work/xterm"
other=$(comm -23 "$work/ours" "$work/xterm" | sed -n 's/^\t\([A-Za-z0-9]*\)[=#,].*/\1/p' | tr '\n' ' ')
expected='Hls Smulx Su Sync Tc cnorm cvvis is2 rmcup rs2 setrgbb setrgbf sgr smcup '
[ "$other" = "$expected" ] || fail "other values than xterm-256color for '$other', expected '$expected'"

# screen COLUMNS ROWS EXPECTED: compares the screen that the terminal makes of standard input, and
# the position of the cursor.
screen() {
    local got
    got=$("$dump" "$1" "$2" | sed 's/ *$//' | tr '\n' '|')
    [ "$got" = "$3" ] || fail "the screen is '$got' instead of '$3'"
}
{
    printf 'one\r\ntwo\r\nthree'
    tput cup 0 1; tput ich 2; printf 'xy'
    tput cup 1 0; tput dch 1; tput cuf 1; tput ech 1
    tput cup 2 2; tput el1; tput hpa 6; printf 'z'
    tput sc; tput cup 3 0; tput rep 120 4; tput rc; printf '!'
} | screen 10 4 'oxyne|w|   ee z!|xxxx|8,2|'
{ printf 'a\r\nb\r\nc\r\nd'; tput csr 1 2; tput cup 2 0; tput ind; tput cup 1 0; tput il 1; printf 'n'; tput csr 0 3; tput home; } |
    screen 5 4 "a|n|c|d|0,0|"
{ tput smacs; printf 'lqk'; tput rmacs; printf 'lqk'; tput smcup; printf 'other'; tput rmcup; } |
    screen 8 2 "┌─┐lqk||6,0|"
[ "$(tput colors)" = 256 ] || fail "wrong number of colors"
echo "PASS terminfo"
