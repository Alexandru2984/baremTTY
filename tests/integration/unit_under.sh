#!/usr/bin/env bash
# Runs the unit tests on an emulated CPU without AVX2, or under Valgrind.
#
# usage: tests/integration/unit_under.sh qemu|valgrind <testrun>
set -uo pipefail
tool=${1:?usage: unit_under.sh qemu|valgrind <testrun>}
tests=${2:?usage: unit_under.sh qemu|valgrind <testrun>}
log=$(dirname "$tests")/$tool.log

# The tests can only reset the signals 32 and 33 if QEMU has not inherited them ignored, which happens if the
# kernel or a sandbox has no clone3, see set_signal in src/pty/pty.c3.
reset_signals='import ctypes, os, sys
for number in 32, 33:
    ctypes.CDLL(None).syscall(13, number, bytes(32), None, 8)
os.execvp(sys.argv[1], sys.argv[1:])'

case $tool in
    qemu) program=qemu-x86_64 command=(python3 -c "$reset_signals" qemu-x86_64 -cpu Nehalem "$tests") ;;
    valgrind) program=valgrind command=(valgrind --error-exitcode=9 "$tests") ;;
    *) echo "unknown tool: $tool" >&2 && exit 2 ;;
esac
command -v "$program" >/dev/null || { echo "SKIPPED: $program is not installed"; exit 77; }

"${command[@]}" >"$log" 2>&1
status=$?
grep -aE 'SKIPPED:|Test Result|ERROR SUMMARY' "$log" | sed 's/^/  /'
# This one compares CPUID with /proc/cpuinfo. The first is emulated, the second is that of the host.
failed=$(grep -aE '^Testing .*FAIL' "$log" | grep -av detection_matches_kernel)
if [ -n "$failed" ] || { [ $status -ne 0 ] && ! grep -aq 'detection_matches_kernel.*FAIL' "$log"; }; then
    tail -n 60 "$log"
    echo "FAIL under $tool, all output is in $log"
    exit 1
fi
[ $status -eq 0 ] || echo "  detection_matches_kernel fails, as it has to on an emulated CPU"
echo "PASS under $tool"
