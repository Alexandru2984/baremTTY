#!/usr/bin/env python3
"""Generates src/unicode/tables.c3 from the data files of the Unicode Character Database.

usage: tools/unicode_tables.py [--check] [DIRECTORY]

DIRECTORY holds the files of https://www.unicode.org/Public/16.0.0/ucd/ (on Debian and Ubuntu the
package `unicode-data` installs them to /usr/share/unicode). With --check nothing is written, but
the exit status tells whether the file in the repository is what would be generated.
"""
import re
import sys
from pathlib import Path

VERSION = "16.0.0"
OUTPUT = Path(__file__).resolve().parent.parent / "src/unicode/tables.c3"
SIZE = 0x110000

# Must match the enum BreakClass in src/unicode/graphemes.c3.
CLASSES = [
    "OTHER", "CONTROL", "CR", "LF", "EXTEND", "EXTEND_CONJUNCT", "LINKER", "ZWJ", "REGIONAL", "PREPEND", "SPACING",
    "HANGUL_L", "HANGUL_V", "HANGUL_T", "HANGUL_LV", "HANGUL_LVT", "PICTOGRAPHIC", "CONSONANT",
]
ZERO, NARROW, WIDE, AMBIGUOUS = range(4)
WIDTH_SHIFT = 5
VARIATION_BASE = 0x80


def read(path, version=True):
    text = path.read_text(encoding="utf-8")
    if version and VERSION not in text.split("\n", 1)[0] and VERSION not in text[:600]:
        sys.exit(f"{path} is not from Unicode {VERSION}")
    return text


def properties(text, column=1):
    """Yields (first, last, value) for the lines `XXXX..YYYY ; value`."""
    for line in text.splitlines():
        fields = [field.strip() for field in line.split("#")[0].split(";")]
        if len(fields) <= column:
            continue
        first, _, last = fields[0].partition("..")
        yield int(first, 16), int(last or first, 16), fields[column:]


def load(directory):
    category = ["Cn"] * SIZE
    pending = None
    for line in read(directory / "UnicodeData.txt", version=False).splitlines():
        fields = line.split(";")
        codepoint = int(fields[0], 16)
        first = codepoint if pending is None else pending
        pending = codepoint if fields[1].endswith(", First>") else None
        for i in range(first, codepoint + 1):
            category[i] = fields[2]

    width = ["N"] * SIZE
    text = read(directory / "EastAsianWidth.txt")
    for match in re.finditer(r"^# @missing: ([0-9A-F]+)\.\.([0-9A-F]+); (\w+)", text, re.M):
        value = match[3][0]  # "Neutral" or "Wide", or their short forms
        for i in range(int(match[1], 16), int(match[2], 16) + 1):
            width[i] = value
    for first, last, (value, *_) in properties(text):
        for i in range(first, last + 1):
            width[i] = value

    breaks = ["Other"] * SIZE
    for first, last, (value, *_) in properties(read(directory / "auxiliary/GraphemeBreakProperty.txt")):
        for i in range(first, last + 1):
            breaks[i] = value

    conjunct = {}
    for first, last, values in properties(read(directory / "DerivedCoreProperties.txt")):
        if values[0] == "InCB":
            for i in range(first, last + 1):
                conjunct[i] = values[1]

    pictographic = set()
    for first, last, (value, *_) in properties(read(directory / "emoji/emoji-data.txt", version=False)):
        if value == "Extended_Pictographic":
            pictographic.update(range(first, last + 1))

    bases = set()
    for line in read(directory / "emoji/emoji-variation-sequences.txt", version=False).splitlines():
        if match := re.match(r"([0-9A-F]+) FE0F\s*;", line):
            bases.add(int(match[1], 16))
    return category, width, breaks, conjunct, pictographic, bases


def break_class(i, breaks, conjunct, pictographic):
    simple = {
        "Control": "CONTROL", "CR": "CR", "LF": "LF", "ZWJ": "ZWJ", "Regional_Indicator": "REGIONAL", "Prepend": "PREPEND",
        "SpacingMark": "SPACING", "L": "HANGUL_L", "V": "HANGUL_V", "T": "HANGUL_T", "LV": "HANGUL_LV", "LVT": "HANGUL_LVT",
    }
    if breaks[i] in simple:
        # The rules combine these properties only with the values handled below.
        assert i not in pictographic and conjunct.get(i, "Extend") == "Extend", hex(i)
        assert breaks[i] == "ZWJ" or i not in conjunct, hex(i)
        return simple[breaks[i]]
    if breaks[i] == "Extend":
        assert i not in pictographic, hex(i)
        return {None: "EXTEND", "Extend": "EXTEND_CONJUNCT", "Linker": "LINKER"}[conjunct.get(i)]
    assert breaks[i] == "Other", breaks[i]
    if i in pictographic:
        assert i not in conjunct, hex(i)
        return "PICTOGRAPHIC"
    assert conjunct.get(i) in (None, "Consonant"), hex(i)
    return "CONSONANT" if i in conjunct else "OTHER"


def cell_width(i, category, width, breaks):
    """The policy described in docs/unicode.md."""
    if 0x1160 <= i < 0x1200 or 0xD7B0 <= i < 0xD800:
        return ZERO  # the rest of a Hangul syllable, whose first part is wide
    if i in (0x3164, 0xFFA0):
        return ZERO  # invisible fillers
    if i == 0xAD or breaks[i] == "Prepend":
        return NARROW  # visible although they are format characters
    if category[i] in ("Mn", "Me", "Cf", "Cc", "Zl", "Zp") or breaks[i] == "Control":
        return ZERO
    if width[i] in "WF":
        return WIDE
    # Private characters are ambiguous too, but fonts for terminals fill them with narrow symbols.
    if width[i] == "A" and category[i] != "Co":
        return AMBIGUOUS
    return NARROW


def generate(directory):
    category, width, breaks, conjunct, pictographic, bases = load(directory)
    values = bytearray(SIZE)
    for i in range(SIZE):
        value = CLASSES.index(break_class(i, breaks, conjunct, pictographic))
        value |= cell_width(i, category, width, breaks) << WIDTH_SHIFT
        if i in bases:
            value |= VARIATION_BASE
        values[i] = value

    blocks, index = {}, bytearray()
    for start in range(0, SIZE, 256):
        block = bytes(values[start : start + 256])
        index.append(blocks.setdefault(block, len(blocks)))
    assert len(blocks) <= 256

    def literal(data):
        return "\n".join(f'\tx"{data[i : i + 64].hex()}"' for i in range(0, len(data), 64))

    return f"""<*
 Generated by tools/unicode_tables.py from the Unicode Character Database {VERSION}. Do not edit.

 Copyright (c) 1991-2024 Unicode, Inc. Unicode and the Unicode Logo are registered trademarks of
 Unicode, Inc. in the U.S. and other countries. The data are used under the Unicode License V3, see
 docs/licenses/unicode.txt.
*>
module bt::unicode;

const String UNICODE_VERSION = "{VERSION}";

<* Block of 256 code points for the upper bits of a code point. *>
const char[{len(index)}] BLOCK_INDEX @private =
{literal(index)};

<*
 One byte per code point: the break class in bits 0 to 4, the width in bits 5 and 6 (3 is
 ambiguous), and in bit 7 whether the variation selectors for text and emoji style apply.
*>
const char[{len(blocks) * 256}] BLOCKS @private =
{literal(b"".join(blocks))};
"""


def main():
    arguments = [argument for argument in sys.argv[1:] if argument != "--check"]
    text = generate(Path(arguments[0] if arguments else "/usr/share/unicode"))
    if "--check" in sys.argv:
        if OUTPUT.read_text(encoding="utf-8") != text:
            sys.exit(f"{OUTPUT} is not up to date")
        print("the Unicode tables are up to date")
        return
    OUTPUT.write_text(text, encoding="utf-8")


main()
