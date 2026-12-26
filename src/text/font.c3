<*
 Monospace text through FreeType. Every code point is drawn on its own into one or two cells:
 there is no shaping and no placement of combining marks. Characters the font lacks come from
 other installed ones, see fallback.c3, and those in box.c3 from no font at all.
*>
module bt::text;
import std::core::log, std::collections, std::math;
import bt::gfx, bt::text::ft @public, bt::text::fc @public;

excuse FONT_NOT_FOUND, FONT_LOAD_FAILED, GLYPH_LOAD_FAILED;

const int MAX_PIXEL_SIZE = 512;
<* Bounds the glyph cache. When full it starts over. *>
const sz MAX_CACHED_GLYPHS = 4096;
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
	<* ASCII without the detour over the map. *>
	Glyph[128] ascii;
	bool[128] ascii_loaded;
	Fallback fallback;
	<* The font has no such face of its own, so derive it. *>
	bool embolden;
	bool slant;

	int pixel_size;
	<* Width of a cell and distance between baselines, in pixels. *>
	int advance;
	int line_height;
	<* Distance from the top of a line to its baseline. *>
	int ascent;
	<* From the top of a line. *>
	int underline;
	int line_thickness;
}

enum FontStyle : (ZString pattern, bool bold, bool italic)
{
	REGULAR { "monospace", false, false },
	BOLD { "monospace:bold", true, false },
	ITALIC { "monospace:italic", false, true },
	BOLD_ITALIC { "monospace:bold:italic", true, true },
}

<*
 Asks Fontconfig for the user's preferred monospace font. The path is allocated with
 `allocator`.
*>
fn FontFile? find_monospace(Allocator allocator, FontStyle style = REGULAR)
{
	if (!start_fontconfig()) return FONT_NOT_FOUND~;
	FcPattern* pattern = fc::name_parse(style.pattern);
	if (!pattern) return FONT_NOT_FOUND~;
	defer fc::pattern_destroy(pattern);
	return match_font(allocator, pattern);
}

fn FontFile? match_font(Allocator allocator, FcPattern* pattern, uint required = 0) @private
{
	fc::config_substitute(null, pattern, fc::MATCH_PATTERN);
	fc::default_substitute(pattern);

	CInt result;
	FcPattern* match = fc::font_match(null, pattern, &result);
	if (!match) return FONT_NOT_FOUND~;
	defer fc::pattern_destroy(match);
	if (required)
	{
		// Fontconfig returns the best font, even if it does not fit.
		FcCharSet* available;
		if (fc::pattern_get_charset(match, "charset", 0, &available) != fc::RESULT_MATCH) return FONT_NOT_FOUND~;
		if (!fc::charset_has_char(available, required)) return FONT_NOT_FOUND~;
	}
	ZString path;
	if (fc::pattern_get_string(match, "file", 0, &path) != fc::RESULT_MATCH) return FONT_NOT_FOUND~;
	CInt index;
	fc::pattern_get_integer(match, "index", 0, &index);
	return { path.str_view().zstr_copy(allocator), index };
}

<* Loads a scalable font. Use Font.free() to release it, also after a failure. *>
fn void? Font.load(&self, FontFile file, int pixel_size)
{
	self.glyphs.init(mem);
	if (ft::init_free_type(&self.library) != 0) return FONT_LOAD_FAILED~;
	self.face = open_face(self.library, file)!;
	self.set_pixel_size(pixel_size)!;
}

fn FtFace*? open_face(FtLibrary* library, FontFile file) @private
{
	FtFace* face;
	if (int err = ft::new_face(library, file.path, file.index, &face))
	{
		log::error("cannot load font '%s' (FreeType error %d)", file.path, err);
		return FONT_LOAD_FAILED~;
	}
	if (face.face_flags & ft::FACE_FLAG_SCALABLE == 0)
	{
		log::error("font '%s' is not scalable", file.path);
		ft::done_face(face);
		return FONT_LOAD_FAILED~;
	}
	return face;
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
	// The recommended distance is rounded and can be too small for what is below the baseline.
	int extent = self.ascent - from_26_6(metrics.descender);
	self.line_height = math::max(from_26_6(metrics.height), extent, 1);
	double scale = metrics.y_scale / 65536.0;
	self.line_thickness = math::max(from_26_6((CLong)(self.face.underline_thickness * scale)), 1);
	int below = math::max(from_26_6((CLong)(-(double)self.face.underline_position * scale)), 1);
	self.underline = math::min(self.ascent + below, self.line_height - self.line_thickness);
	// max_advance covers double width glyphs in some monospace fonts, so measure a letter.
	if (ft::load_char(self.face, 'M', ft::LOAD_NO_BITMAP) != 0) return GLYPH_LOAD_FAILED~;
	self.advance = math::max(from_26_6(self.face.glyph.advance.x), 1);
}

<* Rounds 26.6 fixed point to whole pixels. *>
fn int from_26_6(CLong value) @private => (int)((value + 32) >> 6);

<*
 Returns the rasterized glyph from the cache, rendering it on first use. `cells` is the width of
 the character. If no font has it, the result is a replacement box. The pointer is valid until the
 next call.
*>
fn Glyph*? Font.glyph(&self, uint codepoint, int cells = 1)
{
	if (codepoint < 128)
	{
		if (!self.ascii_loaded[codepoint])
		{
			self.ascii[codepoint] = self.render(codepoint, 1)!;
			self.ascii_loaded[codepoint] = true;
		}
		return &self.ascii[codepoint];
	}
	if (try cached = self.glyphs.get_ref(codepoint)) return cached;
	if (self.glyphs.len() >= MAX_CACHED_GLYPHS) self.drop_glyphs();
	self.glyphs.set(codepoint, self.render(codepoint, cells))!;
	return self.glyphs.get_ref(codepoint);
}

fn Glyph? Font.render(&self, uint codepoint, int cells)
{
	if (is_box_character(codepoint))
	{
		int width = self.advance * cells;
		Glyph glyph = { .top = self.ascent, .width = width, .height = self.line_height };
		glyph.coverage = mem::new_array(char, (sz)width * self.line_height);
		draw_box_character(codepoint, glyph.coverage, width, self.line_height);
		return glyph;
	}
	FtFace* face = self.face;
	CUInt index = ft::get_char_index(face, codepoint);
	int room = 0;
	if (!index && codepoint >= 128)
	{
		if (try other = self.fallback.find(self.library, codepoint))
		{
			face = other;
			index = ft::get_char_index(face, codepoint);
			room = self.advance * cells;
			if (ft::set_pixel_sizes(face, 0, (CUInt)self.pixel_size) != 0) return GLYPH_LOAD_FAILED~;
		}
	}
	if (ft::load_glyph(face, index, ft::LOAD_NO_BITMAP) != 0) return GLYPH_LOAD_FAILED~;
	int left;
	if (room)
	{
		// Other fonts have other widths. Make the glyph fit and center it.
		int advance = from_26_6(face.glyph.advance.x);
		if (advance > room)
		{
			int size = math::max(self.pixel_size * room / advance, 1);
			if (ft::set_pixel_sizes(face, 0, (CUInt)size) != 0) return GLYPH_LOAD_FAILED~;
			if (ft::load_glyph(face, index, ft::LOAD_NO_BITMAP) != 0) return GLYPH_LOAD_FAILED~;
			advance = from_26_6(face.glyph.advance.x);
		}
		left = (room - advance) / 2;
	}
	else
	{
		if (self.embolden) ft::embolden(face.glyph);
		if (self.slant) ft::oblique(face.glyph);
	}
	if (ft::render_glyph(face.glyph, ft::RENDER_MODE_NORMAL) != 0) return GLYPH_LOAD_FAILED~;

	FtGlyphSlot* slot = face.glyph;
	FtBitmap* bitmap = &slot.bitmap;
	// Bounded by the pixel size, so the conversion cannot truncate.
	int width = (int)bitmap.width;
	int height = (int)bitmap.rows;
	Glyph glyph = { .left = left + slot.bitmap_left, .top = slot.bitmap_top, .width = width, .height = height };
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
	return glyph;
}

bool fontconfig_started @private;

<* FcInit() may be called again, but leaks memory then (seen in Fontconfig 2.17.1). *>
fn bool start_fontconfig() @private
{
	if (!fontconfig_started) fontconfig_started = fc::init() != 0;
	return fontconfig_started;
}

<* Releases the memory of Fontconfig once no more fonts are needed. *>
fn void shut_down()
{
	if (fontconfig_started) fc::fini();
	fontconfig_started = false;
}

fn void Font.drop_glyphs(&self)
{
	self.glyphs.@each(; uint codepoint, Glyph glyph)
	{
		if (glyph.coverage.len) mem::free(glyph.coverage);
	};
	self.glyphs.clear();
	foreach (&glyph : self.ascii)
	{
		if (glyph.coverage.len) mem::free(glyph.coverage);
	}
	self.ascii = {};
	self.ascii_loaded = {};
}

fn void Font.free(&self)
{
	self.drop_glyphs();
	self.glyphs.free();
	self.fallback.free();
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
