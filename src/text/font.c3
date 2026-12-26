<*
 Monospace text through FreeType. Every code point occupies one cell: there is no shaping, no
 combining mark placement, no wide character handling and no fallback to other fonts.
*>
module bt::text;
import std::core::log, std::collections, std::math;
import bt::gfx, bt::text::ft @public, bt::text::fc @public;

excuse FONT_NOT_FOUND, FONT_LOAD_FAILED, GLYPH_LOAD_FAILED;

const int MAX_PIXEL_SIZE = 512;
<* Bounds the glyph cache. It is far above what a Latin text needs; when full it starts over. *>
const sz MAX_CACHED_GLYPHS @private = 1024;
const uint REPLACEMENT_CHARACTER @private = 0xFFFD;

struct FontFile
{
	ZString path;
	int index;
}

struct Glyph
{
	<* Offset from the pen position on the baseline to the top left pixel of the mask. *>
	int left;
	int top;
	int width;
	int height;
	char[] coverage;
}

struct Font
{
	FtLibrary* library;
	FtFace* face;
	HashMap{uint, Glyph} glyphs;

	int pixel_size;
	<* Width of a cell and distance between baselines, in pixels. *>
	int advance;
	int line_height;
	<* Distance from the top of a line to its baseline. *>
	int ascent;
}

<*
 Asks Fontconfig for the user's preferred monospace font. The path is allocated with
 `allocator`.
*>
fn FontFile? find_monospace(Allocator allocator)
{
	if (!fc::init()) return FONT_NOT_FOUND~;
	// Nothing else uses Fontconfig, so its caches can go away immediately.
	defer fc::fini();

	FcPattern* pattern = fc::name_parse("monospace");
	if (!pattern) return FONT_NOT_FOUND~;
	defer fc::pattern_destroy(pattern);
	fc::config_substitute(null, pattern, fc::MATCH_PATTERN);
	fc::default_substitute(pattern);

	CInt result;
	FcPattern* match = fc::font_match(null, pattern, &result);
	if (!match) return FONT_NOT_FOUND~;
	defer fc::pattern_destroy(match);

	ZString path;
	if (fc::pattern_get_string(match, "file", 0, &path) != fc::RESULT_MATCH) return FONT_NOT_FOUND~;
	CInt index;
	fc::pattern_get_integer(match, "index", 0, &index);
	return { path.str_view().zstr_copy(allocator), index };
}

<* Loads a scalable font. Use Font.free() to release it, also after a failure. *>
fn void? Font.load(&self, FontFile file, int pixel_size)
{
	if (ft::init_free_type(&self.library) != 0) return FONT_LOAD_FAILED~;
	if (int err = ft::new_face(self.library, file.path, file.index, &self.face))
	{
		log::error("cannot load font '%s' (FreeType error %d)", file.path, err);
		return FONT_LOAD_FAILED~;
	}
	if (self.face.face_flags & ft::FACE_FLAG_SCALABLE == 0)
	{
		log::error("font '%s' is not scalable", file.path);
		return FONT_LOAD_FAILED~;
	}
	self.glyphs.init(mem);
	self.set_pixel_size(pixel_size)!;
}

<*
 Changes the size and drops all cached glyphs.
 @require pixel_size > 0
*>
fn void? Font.set_pixel_size(&self, int pixel_size)
{
	pixel_size = math::min(pixel_size, MAX_PIXEL_SIZE);
	if (pixel_size == self.pixel_size) return;
	if (ft::set_pixel_sizes(self.face, 0, (CUInt)pixel_size) != 0) return FONT_LOAD_FAILED~;
	self.drop_glyphs();
	self.pixel_size = pixel_size;

	FtSizeMetrics* metrics = &self.face.size.metrics;
	self.ascent = from_26_6(metrics.ascender);
	self.line_height = math::max(from_26_6(metrics.height), 1);
	// max_advance covers double width glyphs in some monospace fonts, so measure a letter.
	if (ft::load_char(self.face, 'M', ft::LOAD_NO_BITMAP) != 0) return GLYPH_LOAD_FAILED~;
	self.advance = math::max(from_26_6(self.face.glyph.advance.x), 1);
}

<* Rounds 26.6 fixed point to whole pixels. *>
fn int from_26_6(CLong value) @private => (int)((value + 32) >> 6);

<*
 Returns the rasterized glyph from the cache, rendering it on first use. Code points missing
 from the font yield its replacement box. The pointer is valid until the next call.
*>
fn Glyph*? Font.glyph(&self, uint codepoint)
{
	if (try cached = self.glyphs.get_ref(codepoint)) return cached;
	if (self.glyphs.len() >= MAX_CACHED_GLYPHS) self.drop_glyphs();

	if (ft::load_char(self.face, codepoint, ft::LOAD_RENDER | ft::LOAD_NO_BITMAP) != 0) return GLYPH_LOAD_FAILED~;
	FtGlyphSlot* slot = self.face.glyph;
	FtBitmap* bitmap = &slot.bitmap;
	// Bounded by the pixel size, so the conversion cannot truncate.
	int width = (int)bitmap.width;
	int height = (int)bitmap.rows;
	Glyph glyph = { .left = slot.bitmap_left, .top = slot.bitmap_top, .width = width, .height = height };
	if (width && height)
	{
		if (bitmap.pixel_mode != ft::PIXEL_MODE_GRAY) return GLYPH_LOAD_FAILED~;
		glyph.coverage = mem::alloc_array(char, (sz)width * (sz)height);
		for (int y = 0; y < height; y++)
		{
			char* source = bitmap.buffer + (sz)y * (sz)bitmap.pitch;
			glyph.coverage[(sz)y * (sz)width : width] = source[:width];
		}
	}
	self.glyphs.set(codepoint, glyph);
	return self.glyphs.get_ref(codepoint);
}

fn void Font.drop_glyphs(&self)
{
	self.glyphs.@each(; uint codepoint, Glyph glyph)
	{
		if (glyph.coverage.len) mem::free(glyph.coverage);
	};
	self.glyphs.clear();
}

fn void Font.free(&self)
{
	self.drop_glyphs();
	self.glyphs.free();
	if (self.face) ft::done_face(self.face);
	if (self.library) ft::done_free_type(self.library);
	*self = {};
}

<*
 Decodes one code point from the start of `text` and advances it. Malformed input yields
 U+FFFD and consumes a single byte.

 @require text.len > 0
*>
fn uint next_codepoint(String* text)
{
	sz size = text.len;
	Char32? decoded = conv::utf8_to_char32(text.ptr, &size);
	if (catch decoded)
	{
		*text = (*text)[1..];
		return REPLACEMENT_CHARACTER;
	}
	*text = (*text)[size..];
	return decoded;
}

<* Number of cells `text` occupies when drawn. *>
fn sz count_cells(String text)
{
	sz count;
	for (; text.len; count++) next_codepoint(&text);
	return count;
}

<* Splits off and returns the start of `text`, at most `cells` cells long. *>
fn String take_cells(String* text, sz cells)
{
	String start = *text;
	while (text.len && cells-- > 0) next_codepoint(text);
	return start[:start.len - text.len];
}

<*
 Draws one line of UTF-8 text with its top left corner at (x, y).
 @return "The x coordinate after the last cell"
*>
fn int draw(Canvas* canvas, Font* font, int x, int y, String text, uint rgb)
{
	while (text.len)
	{
		uint codepoint = next_codepoint(&text);
		// A glyph that cannot be rendered leaves its cell blank.
		if (try glyph = font.glyph(codepoint))
		{
			canvas.draw_mask(x + glyph.left, y + font.ascent - glyph.top, glyph.coverage, glyph.width, glyph.height, rgb);
		}
		x += font.advance;
	}
	return x;
}
