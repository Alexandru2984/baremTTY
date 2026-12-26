#!/usr/bin/env python3
"""Generates the fonts in tests/data/fonts, which make tests of rendering independent of installed ones.

All shapes are rectangles that lie exactly on the pixels at a size of 16 pixels: a cell is 8 x 16,
the baseline is 12 pixels below its top. The fonts are not hinted. Needs fontTools.

usage: tools/test_fonts.py [DIRECTORY]
"""
import struct
import sys
import zlib
from pathlib import Path

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import newTable
from fontTools.ttLib.tables import otTables  # noqa: F401  (registers the tables)
from fontTools.ttLib.tables.BitmapGlyphMetrics import SmallGlyphMetrics
from fontTools.ttLib.tables.C_B_D_T_ import cbdt_bitmap_format_17
from fontTools.ttLib.tables.E_B_L_C_ import BitmapSizeTable, Strike, eblc_index_sub_table_1
from fontTools.ttLib.tables.E_B_L_C_ import SbitLineMetrics

UNIT = 10  # font units per pixel at the size of the tests
SIZE = 16


def rectangles(*boxes):
    """Boxes are x, y, width, height in pixels, y upwards from the baseline."""
    pen = TTGlyphPen(None)
    for x, y, width, height in boxes:
        left, bottom, right, top = (UNIT * v for v in (x, y, x + width, y + height))
        pen.moveTo((left, bottom))
        pen.lineTo((left, top))
        pen.lineTo((right, top))
        pen.lineTo((right, bottom))
        pen.closePath()
    return pen.glyph()


def build(name, glyphs, characters, features="", finish=None, path=None):
    """`glyphs` maps names to (width in pixels, boxes)."""
    builder = FontBuilder(UNIT * SIZE, isTTF=True)
    order = [".notdef", *glyphs]
    glyphs = {".notdef": (8, [(1, 0, 6, 1), (1, 9, 6, 1), (1, 1, 1, 8), (6, 1, 1, 8)]), **glyphs}
    builder.setupGlyphOrder(order)
    builder.setupCharacterMap(characters)
    builder.setupGlyf({g: rectangles(*boxes) for g, (_, boxes) in glyphs.items()})
    glyf = builder.font["glyf"]
    builder.setupHorizontalMetrics({g: (UNIT * width, glyf[g].xMin if glyphs[g][1] else 0) for g, (width, _) in glyphs.items()})
    builder.setupHorizontalHeader(ascent=12 * UNIT, descent=-4 * UNIT)
    builder.setupOS2(sTypoAscender=12 * UNIT, sTypoDescender=-4 * UNIT, usWinAscent=12 * UNIT, usWinDescent=4 * UNIT)
    builder.setupNameTable({"familyName": name, "styleName": "Regular"})
    builder.setupPost(underlinePosition=-2 * UNIT, underlineThickness=UNIT, isFixedPitch=1)
    # Without any instructions FreeType would hint the font by itself.
    builder.font["prep"] = newTable("prep")
    builder.font["prep"].program = __import__("fontTools.ttLib.tables.ttProgram", fromlist=["Program"]).Program()
    builder.font["prep"].program.fromBytecode(bytes([0xB0, 0, 0x21] * 4))
    if features:
        addOpenTypeFeaturesFromString(builder.font, features)
    if finish:
        finish(builder)
    # The same input has to give the same file.
    builder.font["head"].created = builder.font["head"].modified = 3_600_000_000
    builder.font.recalcTimestamp = False
    builder.save(path)


def grid_font(path):
    glyphs = {
        "space": (8, []),
        "M": (8, [(1, 0, 6, 8)]),
        "a": (8, [(1, 0, 6, 6)]),
        "aacute": (8, [(1, 0, 6, 6), (2, 8, 4, 2)]),
        # Drawn left of the origin, as in most fonts.
        "acute": (0, [(-5, 7, 2, 2)]),
        # A mark for which the font has no position: it would end up in the next cell.
        "stray": (0, [(3, -3, 2, 2)]),
        "hyphen": (8, [(1, 4, 6, 1)]),
        "greater": (8, [(2, 2, 4, 5)]),
        "equal": (8, [(1, 3, 6, 1), (1, 6, 6, 1)]),
        "empty": (8, []),
        # The usual way in fonts for programming: the last glyph covers the cells before it.
        "arrow": (8, [(-7, 4, 14, 2)]),
        "wide": (16, [(1, 0, 14, 10)]),
        "broad": (32, [(2, 0, 28, 8)]),
        "smile": (16, [(2, 0, 12, 10)]),
    }
    characters = {
        0x20: "space", 0xA0: "space", 0x4D: "M", 0x61: "a", 0xE1: "aacute", 0x301: "acute", 0x323: "stray",
        0x2D: "hyphen", 0x3E: "greater", 0x3D: "equal", 0x4E16: "wide", 0x4E17: "broad", 0x263A: "smile",
    }
    features = """
        languagesystem DFLT dflt;
        languagesystem latn dflt;
        table GDEF { GlyphClassDef [a M aacute wide],, [acute stray],; } GDEF;
        markClass acute <anchor -40 70> @top;
        feature mark { pos base a <anchor 40 80> mark @top; pos base M <anchor 40 90> mark @top; } mark;
        feature calt { sub hyphen' greater by empty; sub empty greater' by arrow; } calt;
    """
    build("Bare Grid", glyphs, characters, features, path=path)


def layered_font(path):
    """Colors in layers of outlines (COLR version 0)."""
    glyphs = {
        "square": (16, []),
        "red": (16, [(0, -4, 16, 16)]),
        "green": (16, [(4, 0, 8, 8)]),
    }

    def finish(builder):
        builder.setupCOLR({"square": [("red", 0), ("green", 1)]}, version=0)
        builder.setupCPAL([[(1.0, 0.0, 0.0, 1.0), (0.0, 1.0, 0.0, 1.0)]])

    build("Bare Layers", glyphs, {0x1F600: "square"}, finish=finish, path=path)


def png(width, height, pixel):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + b"".join(bytes(pixel(x, y)) for x in range(width)) for y in range(height))
    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")


def bitmap_font(path):
    """Colored bitmaps of 32 x 32 pixels (CBDT), and a sequence of characters with one of its own."""
    images = {
        # Left half blue, right half transparent.
        "half": png(32, 32, lambda x, y: (0, 0, 255, 255) if x < 16 else (0, 0, 0, 0)),
        "family": png(32, 32, lambda x, y: (255, 255, 0, 255)),
    }
    glyphs = {name: (32, []) for name in ("half", "person", "joiner", "family")}
    glyphs["joiner"] = (0, [])
    images["person"] = png(32, 32, lambda x, y: (0, 255, 0, 255))

    def finish(builder):
        font = builder.font
        order = font.getGlyphOrder()
        data = {}
        for name, image in images.items():
            glyph = cbdt_bitmap_format_17(b"", font)
            glyph.metrics = SmallGlyphMetrics()
            glyph.metrics.height = glyph.metrics.width = glyph.metrics.Advance = 32
            glyph.metrics.BearingX = 0
            glyph.metrics.BearingY = 26
            glyph.imageData = image
            data[name] = glyph
        cbdt = font["CBDT"] = newTable("CBDT")
        cbdt.version = 3.0
        cbdt.strikeData = [data]
        size = BitmapSizeTable()
        for direction in ("hori", "vert"):
            line = SbitLineMetrics()
            line.ascender, line.descender, line.widthMax = 26, -6, 32
            line.caretSlopeNumerator = line.caretSlopeDenominator = line.caretOffset = 0
            line.minOriginSB = line.minAdvanceSB = line.maxBeforeBL = line.minAfterBL = line.pad1 = line.pad2 = 0
            setattr(size, direction, line)
        size.colorRef, size.ppemX, size.ppemY, size.bitDepth, size.flags = 0, 32, 32, 32, 1
        strike = Strike()
        strike.bitmapSizeTable = size
        strike.indexSubTables = []
        # Glyphs with consecutive numbers share a table.
        for name in sorted(data, key=order.index):
            table = eblc_index_sub_table_1(b"", font)
            table.indexFormat, table.imageFormat = 1, 17
            table.names = [name]
            table.firstGlyphIndex = table.lastGlyphIndex = order.index(name)
            strike.indexSubTables.append(table)
        cblc = font["CBLC"] = newTable("CBLC")
        cblc.version = 3.0
        cblc.strikes = [strike]
        for tag in ("glyf", "loca"):
            del font[tag]

    features = "feature ccmp { sub person joiner person by family; } ccmp;"
    build("Bare Bitmaps", glyphs, {0x1F601: "half", 0x1F468: "person", 0x200D: "joiner"}, features, finish, path)


if __name__ == "__main__":
    directory = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).parent.parent / "tests/data/fonts")
    directory.mkdir(parents=True, exist_ok=True)
    grid_font(directory / "grid.ttf")
    layered_font(directory / "layers.ttf")
    bitmap_font(directory / "bitmaps.ttf")
