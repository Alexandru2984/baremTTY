#!/usr/bin/env bash
# Checks the protections of the executable that docs/security.md promises.
#
# usage: tests/integration/hardening.sh <baremtty>
# shellcheck disable=SC2329  # functions are called by name
set -euo pipefail
app=${1:?usage: hardening.sh <baremtty>}
failed=0
for tool in readelf nm; do
    command -v "$tool" >/dev/null || { echo "SKIPPED: $tool is not installed"; exit 77; }
done

headers=$(readelf -lW "$app")
dynamic=$(readelf -dW "$app")
symbols=$(nm -D "$app")

# has TEXT PATTERN, lacks TEXT PATTERN
has() { grep -qE "$2" <<<"$1"; }
lacks() { ! grep -qE "$2" <<<"$1"; }
# A failed bounds check has to end the program, see "safe" in project.json5.
checks_bounds() { grep -aq 'Array index out of bounds' "$app"; }

expect() { # DESCRIPTION, then a command that has to succeed
    local what=$1
    shift
    if "$@"; then echo "PASS $what"; else echo "FAIL $what" && failed=1; fi
}

expect 'position independent' has "$dynamic" 'Flags:.*PIE'
expect 'stack not executable' has "$headers" 'GNU_STACK.* RW +0x'
expect 'nothing both writable and executable' lacks "$headers" 'LOAD.* RWE '
expect 'relocations read-only' has "$headers" 'GNU_RELRO'
expect 'immediate binding' has "$dynamic" 'BIND_NOW'
expect 'stack canaries' has "$symbols" '__stack_chk_fail'
expect 'bounds checks' checks_bounds
expect 'no search path for libraries' lacks "$dynamic" 'RPATH|RUNPATH'
expect 'no text relocations' lacks "$dynamic" 'TEXTREL'
exit $failed
