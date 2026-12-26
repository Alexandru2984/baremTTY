<*
 Text on a grid of cells. A font consists of its regular, bold and italic faces and of the fonts
 that provide what it lacks, see fallback.c3. The characters in box.c3 come from no font at all.

 A character, a cluster of several ones and, if wanted, a ligature is each one image that starts at
 the left edge of its cells. The images are kept, see glyph_cache.c3.
*>
module bt::text;
import std::core::log, std::math;
import bt::gfx, bt::unicode, bt::text::ft @public, bt::text::hb @public, bt::text::fc @public;

excuse FONT_NOT_FOUND, FONT_LOAD_FAILED, GLYPH_LOAD_FAILED;

const int MAX_PIXEL_SIZE = 512;
<* The longest run of characters that is searched for ligatures. *>
const int MAX_RUN = 16;
const uint REPLACEMENT_CHARACTER @private = 0xFFFD;
const uint NO_BREAK_SPACE @private = 0xA0;

struct FontFile
{
	ZString path;
	int index;
}

enum FontStyle : (CInt weight, CInt slant)
{
	REGULAR { fc::WEIGHT_REGULAR, fc::SLANT_ROMAN },
	BOLD { fc::WEIGHT_BOLD, fc::SLANT_ROMAN },
	ITALIC { fc::WEIGHT_REGULAR, fc::SLANT_ITALIC },
	BOLD_ITALIC { fc::WEIGHT_BOLD, fc::SLANT_ITALIC },
}

struct Font
{
	FtLibrary* library;
	HbBuffer* buffer;
	Face[FontStyle::len] faces;
	Fallback fallback;
	GlyphCache cache;
	<* ASCII without the detour over the cache. *>
	Glyph[128][FontStyle::len] ascii;
	bool[128][FontStyle::len] ascii_loaded;
	<* Draw emoji in one color like text. *>
	bool plain_emoji;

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

<*
 Asks Fontconfig for a font family by its name, or for a generic one such as "monospace". The path
 is allocated with `allocator`.
 @return? FONT_NOT_FOUND : "Also if Fontconfig only has a replacement for the family"
*>
fn FontFile? find_font(Allocator allocator, String family, FontStyle style = REGULAR) => @pool()
{
	if (!start_fontconfig()) return FONT_NOT_FOUND~;
	FcPattern* pattern = fc::pattern_create();
	if (!pattern) return FONT_NOT_FOUND~;
	defer fc::pattern_destroy(pattern);
	fc::pattern_add_string(pattern, "family", family.zstr_tcopy());
	fc::pattern_add_integer(pattern, "weight", style.weight);
	fc::pattern_add_integer(pattern, "slant", style.slant);
	bool generic = family == "monospace";
	return match_font(allocator, pattern, family: generic ? "" : family);
}

<* The preferred monospace font of the user. *>
fn FontFile? find_monospace(Allocator allocator, FontStyle style = REGULAR) => find_font(allocator, "monospace", style);

<* The best font that has all the characters in `required` and, if one is named, belongs to the family. *>
fn FontFile? match_font(Allocator allocator, FcPattern* pattern, uint[] required = {}, String family = "") @private
{
	fc::config_substitute(null, pattern, fc::MATCH_PATTERN);
	fc::default_substitute(pattern);

	CInt result;
	FcPattern* match = fc::font_match(null, pattern, &result);
	if (!match) return FONT_NOT_FOUND~;
	defer fc::pattern_destroy(match);
	// Fontconfig returns the best font, even if it does not fit.
	if (required.len)
	{
		FcCharSet* available;
		if (fc::pattern_get_charset(match, "charset", 0, &available) != fc::RESULT_MATCH) return FONT_NOT_FOUND~;
		foreach (c : required) if (needs_glyph(c) && !fc::charset_has_char(available, c)) return FONT_NOT_FOUND~;
	}
	if (family.len)
	{
		bool same;
		ZString name;
		for (CInt i = 0; !same && fc::pattern_get_string(match, "family", i, &name) == fc::RESULT_MATCH; i++)
		{
			same = !name.str_view().compare_to_ignore_case(family);
		}
		if (!same) return FONT_NOT_FOUND~;
	}
	ZString path;
	if (fc::pattern_get_string(match, "file", 0, &path) != fc::RESULT_MATCH) return FONT_NOT_FOUND~;
	CInt index;
	fc::pattern_get_integer(match, "index", 0, &index);
	return { path.str_view().zstr_copy(allocator), index };
}

<*
 Loads a scalable font with the same face for all styles. Use Font.free() to release it, also after a
 failure.
*>
fn void? Font.load(&self, FontFile file, int pixel_size)
{
	if (ft::init_free_type(&self.library) != 0) return FONT_LOAD_FAILED~;
	self.buffer = hb::buffer_create();
	foreach (style : FontStyle::values) self.load_style(style, file, style != REGULAR)!;
	self.set_pixel_size(pixel_size)!;
}

<*
 Replaces the face for a style. If the file is not really of this style, it is made bold or slanted.
*>
fn void? Font.load_style(&self, FontStyle style, FontFile file, bool derive)
{
	Face face = open_face(self.library, file)!;
	face.embolden = derive && style.weight == fc::WEIGHT_BOLD;
	face.slant = derive && style.slant == fc::SLANT_ITALIC;
	if (self.pixel_size) face.set_size(self.pixel_size)!;
	self.faces[style.ordinal].close();
	self.faces[style.ordinal] = face;
	self.drop_glyphs();
}

<*
 Changes the size and drops all cached glyphs.
 @require pixel_size > 0
*>
fn void? Font.set_pixel_size(&self, int pixel_size)
{
	pixel_size = math::min(pixel_size, MAX_PIXEL_SIZE);
	if (pixel_size == self.pixel_size) return;
	foreach (&face : self.faces) face.set_size(pixel_size)!;
	self.drop_glyphs();
	self.pixel_size = pixel_size;

	FtFace* face = self.faces[0].ft;
	FtSizeMetrics* metrics = &face.size.metrics;
	self.ascent = from_26_6(metrics.ascender);
	// The recommended distance is rounded and can be too small for what is below the baseline.
	int extent = self.ascent - from_26_6(metrics.descender);
	self.line_height = math::max(from_26_6(metrics.height), extent, 1);
	double scale = metrics.y_scale / 65536.0;
	self.line_thickness = math::max(from_26_6((CLong)(face.underline_thickness * scale)), 1);
	int below = math::max(from_26_6((CLong)(-(double)face.underline_position * scale)), 1);
	self.underline = math::min(self.ascent + below, self.line_height - self.line_thickness);
	// max_advance covers double width glyphs in some monospace fonts, so measure a letter.
	if (ft::load_char(face, 'M', ft::LOAD_NO_BITMAP) != 0) return GLYPH_LOAD_FAILED~;
	self.advance = math::max(from_26_6(face.glyph.advance.x), 1);
}

<* Rounds 26.6 fixed point to whole pixels. *>
fn int from_26_6(CLong value) @private => (int)((value + 32) >> 6);

<*
 The image of a character that takes `cells` cells. If no font has it, the result is a replacement
 box, and if it cannot be drawn an empty image. The pointer is valid until the next call.
*>
fn Glyph* Font.glyph(&self, uint codepoint, int cells = 1, FontStyle style = REGULAR)
{
	if (codepoint < 128)
	{
		Glyph* glyph = &self.ascii[style.ordinal][codepoint];
		if (!self.ascii_loaded[style.ordinal][codepoint])
		{
			*glyph = self.render(style, { codepoint }, 1) ?? {};
			self.ascii_loaded[style.ordinal][codepoint] = true;
		}
		return glyph;
	}
	bool box = is_box_character(codepoint);
	GlyphKey key = { .kind = CHARACTER, .style = (char)(box ? 0 : style.ordinal), .cells = (char)cells, .codepoint = codepoint };
	uint hash = key.hash();
	if (Glyph* cached = self.cache.find(&key, hash)) return cached;
	if (box)
	{
		int width = self.advance * cells;
		Glyph glyph = { .top = self.ascent, .width = width, .height = self.line_height };
		glyph.coverage = mem::new_array(char, (sz)width * self.line_height);
		draw_box_character(codepoint, glyph.coverage, width, self.line_height);
		return self.cache.add(&key, hash, glyph);
	}
	if (!unicode::width(codepoint))
	{
		// A mark without a letter would be drawn over the character before it.
		return self.cache.add(&key, hash, self.render(style, { NO_BREAK_SPACE, codepoint }, cells) ?? {});
	}
	return self.cache.add(&key, hash, self.render(style, { codepoint }, cells) ?? {});
}

<*
 The image of a cluster of several characters, see glyph().
 @require text.len > 0
*>
fn Glyph* Font.cluster(&self, uint[] text, int cells, FontStyle style = REGULAR)
{
	GlyphKey key = { .kind = CLUSTER, .style = (char)style.ordinal, .cells = (char)cells, .text = text };
	uint hash = key.hash();
	if (Glyph* cached = self.cache.find(&key, hash)) return cached;
	return self.cache.add(&key, hash, self.render(style, text, cells) ?? {});
}

<*
 The image of characters of one cell each if the font has a ligature for them, or null.
 @require text.len <= MAX_RUN
*>
fn Glyph* Font.ligature(&self, uint[] text, FontStyle style = REGULAR)
{
	GlyphKey key = { .kind = RUN, .style = (char)style.ordinal, .cells = (char)text.len, .text = text };
	uint hash = key.hash();
	Glyph* glyph = self.cache.find(&key, hash);
	if (!glyph) glyph = self.cache.add(&key, hash, self.render_ligature(style, text) ?? { .plain = true });
	return glyph.plain ? null : glyph;
}

fn Glyph? Font.render_ligature(&self, FontStyle style, uint[] text)
{
	Face* face = &self.faces[style.ordinal];
	face.set_size(self.pixel_size)!;
	ShapedText shaped = face.shape(self.buffer, text, true);
	bool same = shaped.glyphs.len == text.len;
	foreach (i, &info : shaped.glyphs) same = same && info.glyph == face.index(text[i]);
	int width = (int)text.len * self.advance;
	// Something that does not fill the cells exactly would not stay on the grid.
	if (same || shaped.incomplete || math::abs(shaped.advance - width) > 1) return { .plain = true };
	return face.compose(&shaped, self.limits(width));
}

<* An image never needs more than its cells and a bit of overhang to the sides. *>
fn Limits Font.limits(&self, int width)
{
	return { -self.advance, width + self.advance, self.ascent, self.ascent - self.line_height };
}

fn Glyph? Font.render(&self, FontStyle style, uint[] text, int cells)
{
	int room = self.advance * cells;
	if (!self.plain_emoji && is_emoji(text))
	{
		if (try glyph = self.render_emoji(text, room)) return glyph;
	}
	Face* face = &self.faces[style.ordinal];
	face.set_size(self.pixel_size)!;
	ShapedText shaped = face.shape(self.buffer, text, false);
	if (shaped.incomplete)
	{
		if (try other = self.fallback.find(self.library, text))
		{
			face = other;
			face.set_size(self.pixel_size)!;
			shaped = face.shape(self.buffer, text, false);
		}
	}
	// Other fonts have other widths. Make the text fit and center it.
	if (shaped.advance > room)
	{
		face.set_size(math::max(self.pixel_size * room / shaped.advance, 1))!;
		shaped = face.shape(self.buffer, text, false);
	}
	int left = (room - shaped.advance) / 2;
	Limits limits = self.limits(room);
	limits.left -= left;
	limits.right -= left;
	Glyph glyph = face.compose(&shaped, limits)!;
	glyph.left += left;
	return glyph;
}

<* Whether a cluster is meant to be a small picture and not a symbol in the color of the text. *>
fn bool is_emoji(uint[] text) @private
{
	char properties = unicode::properties(text[0]);
	BreakClass class = unicode::class_of(properties);
	if (text.len > 1)
	{
		if (text[1] == unicode::VARIATION_TEXT) return false;
		if (text[1] == unicode::VARIATION_EMOJI) return true;
		if (class == REGIONAL || class == PICTOGRAPHIC) return true;
	}
	bool skin_tone = text[0] >= 0x1F3FB && text[0] <= 0x1F3FF;
	return (class == PICTOGRAPHIC && unicode::width_of(properties) == 2) || skin_tone;
}

<* Draws a color emoji, as large as the cells allow. *>
fn Glyph? Font.render_emoji(&self, uint[] text, int room)
{
	Face* face = self.fallback.find_emoji(self.library)!;
	face.set_size(self.line_height)!;
	ShapedText shaped = face.shape(self.buffer, text, true);
	if (shaped.incomplete) return GLYPH_LOAD_FAILED~;
	Glyph glyph = face.compose(&shaped, { -MAX_BITMAP, 2 * MAX_BITMAP, MAX_BITMAP, -MAX_BITMAP })!;
	if (!glyph.pixels.len)
	{
		glyph.free();
		return GLYPH_LOAD_FAILED~;
	}
	float scale = math::min((float)room / glyph.width, (float)self.line_height / glyph.height);
	int width = math::clamp((int)(glyph.width * scale + 0.5f), 1, room);
	int height = math::clamp((int)(glyph.height * scale + 0.5f), 1, self.line_height);
	glyph.scale(width, height);
	glyph.left = (room - width) / 2;
	glyph.top = self.ascent - (self.line_height - height) / 2;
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
	self.cache.clear();
	foreach (&style : self.ascii) foreach (&glyph : style) glyph.free();
	self.ascii_loaded = {};
}

fn void Font.free(&self)
{
	self.drop_glyphs();
	self.fallback.free();
	foreach (&face : self.faces) face.close();
	if (self.buffer) hb::buffer_destroy(self.buffer);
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
 Draws an image. (x, y) is the top left corner of its first cell. `opacity` only concerns colored
 images.
*>
fn void Font.draw_glyph(&self, Canvas* canvas, Glyph* glyph, int x, int y, uint rgb, char opacity = 255)
{
	x += glyph.left;
	y += self.ascent - glyph.top;
	if (glyph.pixels.len)
	{
		canvas.draw_image(x, y, glyph.pixels, glyph.width, glyph.height, opacity);
	}
	else
	{
		canvas.draw_mask(x, y, glyph.coverage, glyph.width, glyph.height, rgb);
	}
}

<*
 Draws one line of UTF-8 text with its top left corner at (x, y), one cell per code point.
 @return "The x coordinate after the last cell"
*>
fn int draw(Canvas* canvas, Font* font, int x, int y, String text, uint rgb)
{
	while (text.len)
	{
		font.draw_glyph(canvas, font.glyph(next_codepoint(&text)), x, y, rgb);
		x += font.advance;
	}
	return x;
}
