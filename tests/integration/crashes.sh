#!/usr/bin/env bash
# Checks the reports of a program that crashes in several ways.
#
# usage: tests/integration/crashes.sh <crash-test>
set -uo pipefail
app=$(realpath "${1:?usage: crashes.sh <crash-test>}")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# crashes KIND STATUS PATTERN...: every pattern has to match a line of the report
crashes() {
    local kind=$1 status=$2 problem='' pattern report
    shift 2
    HOME=$work/$kind timeout 10 "$app" "$kind" >"$work/$kind.out" 2>&1
    local got=$?
    [ "$got" -eq "$status" ] || problem="exit status $got instead of $status"
    report=$(find "$work/$kind/.local/state/baremtty" -name 'crash-*-*.txt' 2>/dev/null)
    if [ -f "$report" ]; then
        for pattern in '^baremtty 1.2.3 has crashed' "$@"; do
            grep -qE "$pattern" "$report" || problem="no line like '$pattern' in the report"
        done
        ! grep -q 'text-of-the-terminal' "$report" || problem='text in the report'
        ! grep -qF "$work" "$report" || problem='a path in the report'
        grep -qF "there is a report in $report" "$work/$kind.out" || problem='the path was not printed'
        [ "$(stat -c %a "$report")" = 600 ] || problem='others can read the report'
        [ "$(HOME=$work/$kind "$app" recent)" = "$report" ] || problem='the report was not found again'
    else
        problem='not exactly one report'
    fi
    if [ -z "$problem" ]; then
        echo "PASS $kind"
    else
        echo "FAIL $kind: $problem"
        cat "$work/$kind.out" "$report" 2>/dev/null
        failed=1
    fi
}

here='\+0x[0-9a-f]+ .* <- here$'
lines=()
command -v /usr/bin/addr2line >/dev/null && lines=('crash_test.main at crash.c3:[0-9]+')
crashes index 134 '^Array index out of bounds .*, in main \(crash.c3:[0-9]+\)$' "${lines[@]}"
crashes message 134 '^2 is not right, in main' "${lines[@]}"
crashes null 139 '^SIGSEGV at the address 0x10$' "$here" "${lines[@]}"
# There is no room left on the stack, and too many calls to name all of them.
crashes stack 139 '^SIGSEGV at the address 0x7' "$here" 'endless'
crashes abort 134 '^SIGABRT$' "$here" "${lines[@]}"
crashes heap 134 '^SIGABRT$' "$here" "${lines[@]}"

# Without a crash nothing is written.
HOME=$work/none "$app" none
if [ -e "$work/none" ]; then echo 'FAIL none: something was written'; failed=1; else echo 'PASS none'; fi

# Nowhere to write to: what is known goes to the standard error.
mkdir "$work/file" && touch "$work/file/.local"
HOME=$work/file "$app" null >"$work/out" 2>&1
if [ $? -eq 139 ] && grep -qE "$here" "$work/out"; then echo 'PASS no directory'; else echo 'FAIL no directory'; cat "$work/out"; failed=1; fi
exit $failed
