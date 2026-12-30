#!/usr/bin/env bash
# Builds baremtty-fuzz with AddressSanitizer, all checks of C3 and coverage.
#
# usage: tests/fuzz/build.sh <directory for the results>
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
out=$(realpath -m "${1:?usage: build.sh <directory>}")
[ -e "$(gcc -print-file-name=libasan.so)" ] || { echo "SKIPPED: gcc has no AddressSanitizer (package libasan8)"; exit 77; }
mkdir -p "$out/asm" "$out/objects"
cd "$out"
# Only what the targets need, without Wayland and FreeType.
c3c compile-only -O1 -g0 --threads 4 --sanitize=address --emit-asm --asm-out "$out/asm" --obj-out "$out/objects" --build-dir "$out/objects" \
    "$root"/tests/fuzz/*.c3 "$root"/tests/support/screen.c3 "$root"/src/{term,unicode,image,config,ssh,render,cpu}/*.c3 "$root"/src/input/events.c3 >/dev/null
block=0
for source in asm/*.s; do
    object=objects/$(basename "$source" .s).o
    # The fuzzer itself is not worth counting.
    case $(basename "$source") in
        bt.*.s) block=$(python3 "$root/tests/fuzz/instrument.py" "$block" "$source" "$source.instrumented") ;;
        *) sed -E '/^\s+\.(prefalign|file|loc)\b/d' "$source" >"$source.instrumented" ;;
    esac
    # LLVM writes the prefixes of thread-local addresses in a way the assembler warns about.
    gcc -c -Wa,--no-warn -x assembler "$source.instrumented" -o "$object"
done
gcc -fsanitize=address -o baremtty-fuzz objects/*.o "$root"/build/native/{cpu_features,fill_rect,blend_rect,blend_mask}.o -lpng16 -lz -lm
echo "$out/baremtty-fuzz: $block blocks"
