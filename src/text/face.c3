<* One face of a font file: opened with FreeType, shaped with HarfBuzz, drawn into images. *>
module bt::text;
import std::core::log, std::math, std::sort;
import bt::unicode, bt::text::ft @public, bt::text::hb @public;

<* The most glyphs one image is made of. More are left out. *>
const int MAX_PARTS @private = 64;
<* Side of the largest bitmap that is accepted from a font. *>
const int MAX_BITMAP @private = 2048;

struct Face @private
{
	FtFace* ft;
	HbFont* hb;
	<* The face has colored glyphs. They are only used if it was opened for them. *>
	bool color;
	<* It only has bitmaps of certain sizes. *>
	bool fixed;
	<* The font has no such face of its own, so derive it. *>
	bool embolden;
	bool slant;
	<* The size it is set to, which is smaller than wanted for a glyph that has to be squeezed. *>
	int size;
}

<* A glyph as FreeType drew it, relative to the start of the text on the baseline. *>
struct Part @private
{
	int left;
	int top;
	int width;
	int height;
	char[] coverage;
	uint[] pixels;
}

<* The outcome of shaping. The memory belongs to the buffer of HarfBuzz. *>
struct ShapedText @private
{
	HbGlyphInfo[] glyphs;
	HbGlyphPosition[] positions;
	<* The width of all glyphs in pixels. *>
	int advance;
	<* The font lacks at least one of the characters. *>
	bool incomplete;
}

<* Opens a face without setting a size. With `color`, one that only has colored bitmaps is fine too. *>
fn Face? open_face(FtLibrary* library, FontFile file, bool color = false) @private
{
	Face face;
	if (int err = ft::new_face(library, file.path, file.index, &face.ft))
	{
		log::error("cannot load font '%s' (FreeType error %d)", file.path, err);
		return FONT_LOAD_FAILED~;
	}
	face.color = color && face.ft.face_flags & ft::FACE_FLAG_COLOR != 0;
	face.fixed = face.ft.face_flags & ft::FACE_FLAG_SCALABLE == 0;
	if (face.fixed && !(face.color && face.ft.num_fixed_sizes > 0))
	{
		log::error("font '%s' is not scalable", file.path);
		face.close();
		return FONT_LOAD_FAILED~;
	}
	face.hb = hb::font_create(face.ft);
	hb::font_set_load_flags(face.hb, face.load_flags());
	return face;
}

fn void Face.close(&self)
{
	if (self.hb) hb::font_destroy(self.hb);
	if (self.ft) ft::done_face(self.ft);
	*self = {};
}

fn CInt Face.load_flags(&self) => self.color ? ft::LOAD_COLOR : ft::LOAD_NO_BITMAP;

fn void? Face.set_size(&self, int pixel_size)
{
	if (self.size == pixel_size) return;
	if (self.fixed)
	{
		// The smallest one that need not be enlarged, else the largest.
		int best;
		FtBitmapSize* sizes = self.ft.available_sizes;
		for (int i = 1; i < self.ft.num_fixed_sizes; i++)
		{
			CLong wanted = (CLong)pixel_size << 6;
			bool enough = sizes[i].y_ppem >= wanted;
			bool best_is_enough = sizes[best].y_ppem >= wanted;
			if (enough == best_is_enough ? (sizes[i].y_ppem < sizes[best].y_ppem) == enough : enough) best = i;
		}
		if (ft::select_size(self.ft, best) != 0) return FONT_LOAD_FAILED~;
	}
	else if (ft::set_pixel_sizes(self.ft, 0, (CUInt)pixel_size) != 0)
	{
		return FONT_LOAD_FAILED~;
	}
	hb::font_changed(self.hb);
	self.size = pixel_size;
}

fn uint Face.index(&self, uint codepoint) => ft::get_char_index(self.ft, codepoint);

<* Joiners and selectors have an effect on other characters, but no glyph of their own. *>
fn bool needs_glyph(uint codepoint) @private
{
	return !(codepoint >= 0x200B && codepoint <= 0x200F) && !(codepoint >= 0xFE00 && codepoint <= 0xFE0F)
		&& !(codepoint >= 0xE0000 && codepoint < 0xE1000) && codepoint != 0x2060;
}

fn bool Face.has_all(&self, uint[] text)
{
	foreach (c : text) if (needs_glyph(c) && !self.index(c)) return false;
	return true;
}

<* Chooses and places the glyphs for a text. *>
fn ShapedText Face.shape(&self, HbBuffer* buffer, uint[] text, bool ligatures)
{
	hb::buffer_clear(buffer);
	hb::buffer_add(buffer, text.ptr, (CInt)text.len, 0, (CInt)text.len);
	hb::buffer_guess_properties(buffer);
	HbFeature[*] none = {
		{ 'liga', 0, 0, CUInt::max },
		{ 'clig', 0, 0, CUInt::max },
		{ 'calt', 0, 0, CUInt::max },
	};
	hb::shape(self.hb, buffer, ligatures ? null : &none, ligatures ? 0 : none.len);
	CUInt count;
	HbGlyphInfo* infos = hb::buffer_infos(buffer, &count);
	HbGlyphPosition* positions = hb::buffer_positions(buffer, &count);
	ShapedText result = { .glyphs = infos[:(sz)count], .positions = positions[:(sz)count] };
	int advance;
	foreach (i, &position : result.positions)
	{
		advance += math::clamp(position.x_advance, -MAX_BITMAP * 64, MAX_BITMAP * 64);
		if (!result.glyphs[i].glyph && needs_glyph(text[result.glyphs[i].cluster])) result.incomplete = true;
	}
	result.advance = (advance + 32) >> 6;
	return result;
}

<* Draws a single glyph. `x` and `y` are where its origin is, `y` upwards. *>
fn Part? Face.draw(&self, uint index, int x, int y)
{
	if (ft::load_glyph(self.ft, index, self.load_flags()) != 0) return GLYPH_LOAD_FAILED~;
	FtGlyphSlot* slot = self.ft.glyph;
	if (self.embolden) ft::embolden(slot);
	if (self.slant) ft::oblique(slot);
	if (slot.format != ft::GLYPH_FORMAT_BITMAP && ft::render_glyph(slot, ft::RENDER_MODE_NORMAL) != 0) return GLYPH_LOAD_FAILED~;

	FtBitmap* bitmap = &slot.bitmap;
	if (bitmap.width > MAX_BITMAP || bitmap.rows > MAX_BITMAP) return GLYPH_LOAD_FAILED~;
	int width = (int)bitmap.width;
	int height = (int)bitmap.rows;
	Part part = { .left = x + slot.bitmap_left, .top = y + slot.bitmap_top, .width = width, .height = height };
	if (!width || !height) return part;
	switch (bitmap.pixel_mode)
	{
		case ft::PIXEL_MODE_GRAY:
			part.coverage = mem::alloc_array(char, (sz)width * height);
			for (int row = 0; row < height; row++)
			{
				char* source = bitmap.buffer + (sz)row * (sz)bitmap.pitch;
				part.coverage[(sz)row * width : width] = source[:width];
			}
		case ft::PIXEL_MODE_BGRA:
			part.pixels = mem::alloc_array(uint, (sz)width * height);
			for (int row = 0; row < height; row++)
			{
				uint* source = (uint*)(bitmap.buffer + (sz)row * (sz)bitmap.pitch);
				part.pixels[(sz)row * width : width] = source[:width];
			}
		default:
			return GLYPH_LOAD_FAILED~;
	}
	return part;
}

fn void Part.free(&self)
{
	if (self.coverage.len) mem::free(self.coverage.ptr);
	if (self.pixels.len) mem::free(self.pixels.ptr);
	*self = {};
}

<*
 Puts the glyphs of a text together. What is outside of `limits`, relative to the start of the text
 with `y` upwards from the baseline, is cut off.
*>
fn Glyph? Face.compose(&self, ShapedText* text, Limits limits)
{
	Part[MAX_PARTS] parts;
	int count;
	defer foreach (&part : parts[:count]) part.free();
	bool colored;
	long pen_x;
	long pen_y;
	foreach (i, &position : text.positions)
	{
		if (count == MAX_PARTS) break;
		int x = (int)math::clamp((pen_x + position.x_offset + 32) >> 6, (long)-MAX_BITMAP, (long)MAX_BITMAP);
		int y = (int)math::clamp((pen_y + position.y_offset + 32) >> 6, (long)-MAX_BITMAP, (long)MAX_BITMAP);
		pen_x += position.x_advance;
		pen_y += position.y_advance;
		Part part = self.draw(text.glyphs[i].glyph, x, y)!;
		// A mark has no width and is drawn to the left of its origin, unless the font relies on
		// positions and has none for this letter. Then it belongs over the letter too.
		if (i && !position.x_advance && !position.x_offset && part.left >= x) part.left -= x;
		parts[count++] = part;
		colored |= part.pixels.len > 0;
	}

	Limits box = { int::max, int::min, int::min, int::max };
	foreach (&part : parts[:count])
	{
		if (!part.width || !part.height) continue;
		box.left = math::min(box.left, part.left);
		box.right = math::max(box.right, part.left + part.width);
		box.top = math::max(box.top, part.top);
		box.bottom = math::min(box.bottom, part.top - part.height);
	}
	box.left = math::max(box.left, limits.left);
	box.right = math::min(box.right, limits.right);
	box.top = math::min(box.top, limits.top);
	box.bottom = math::max(box.bottom, limits.bottom);
	if (box.left >= box.right || box.bottom >= box.top) return {};

	Glyph glyph = { .left = box.left, .top = box.top, .width = box.right - box.left, .height = box.top - box.bottom };
	sz size = (sz)glyph.width * glyph.height;
	if (colored)
	{
		glyph.pixels = mem::new_array(uint, size);
	}
	else
	{
		glyph.coverage = mem::new_array(char, size);
	}
	foreach (&part : parts[:count]) glyph.add(part);
	return glyph;
}

<* A rectangle around the origin of a text, `y` upwards. *>
struct Limits @private
{
	int left;
	int right;
	int top;
	int bottom;
}

fn void Glyph.add(&self, Part* part)
{
	int from_x = math::max(self.left, part.left);
	int to_x = math::min(self.left + self.width, part.left + part.width);
	int from_y = math::min(self.top, part.top);
	int to_y = math::max(self.top - self.height, part.top - part.height);
	for (int y = from_y; y > to_y; y--)
	{
		sz target = (sz)(self.top - y) * self.width - self.left;
		sz source = (sz)(part.top - y) * part.width - part.left;
		for (int x = from_x; x < to_x; x++)
		{
			if (self.pixels.len)
			{
				// A part without colors in a colored image is black.
				uint over = part.pixels.len ? part.pixels[source + x] : (uint)part.coverage[source + x] << 24;
				uint* under = &self.pixels[target + x];
				*under = blend_premultiplied(over, *under);
			}
			else
			{
				uint a = self.coverage[target + x];
				uint b = part.coverage[source + x];
				self.coverage[target + x] = (char)(a + b - (a * b + 127) / 255);
			}
		}
	}
}

fn uint blend_premultiplied(uint over, uint under) @private
{
	uint inverse = 255 - (over >> 24);
	uint result;
	for (uint shift = 0; shift < 32; shift += 8)
	{
		uint channel = (over >> shift & 0xFF) + ((under >> shift & 0xFF) * inverse + 127) / 255;
		result |= math::min(channel, 255u) << shift;
	}
	return result;
}

<*
 Changes the size of a colored image. Each new pixel is the average of the area it covers, which
 looks good for the usual case of making it much smaller.
 @require width > 0, height > 0, self.pixels.len > 0
*>
fn void Glyph.scale(&self, int width, int height)
{
	uint[] pixels = mem::alloc_array(uint, (sz)width * height);
	float step_x = (float)self.width / width;
	float step_y = (float)self.height / height;
	for (int y = 0; y < height; y++)
	{
		float top = y * step_y;
		float bottom = math::min(top + step_y, (float)self.height);
		for (int x = 0; x < width; x++)
		{
			float left = x * step_x;
			float right = math::min(left + step_x, (float)self.width);
			float[<4>] sum;
			float area;
			for (int row = (int)top; row < self.height && (float)row < bottom; row++)
			{
				float covered_y = math::min(bottom, (float)(row + 1)) - math::max(top, (float)row);
				for (int column = (int)left; column < self.width && (float)column < right; column++)
				{
					float covered = covered_y * (math::min(right, (float)(column + 1)) - math::max(left, (float)column));
					uint pixel = self.pixels[(sz)row * self.width + column];
					float[<4>] channels = { (float)(pixel & 0xFF), (float)(pixel >> 8 & 0xFF), (float)(pixel >> 16 & 0xFF), (float)(pixel >> 24) };
					sum += channels * (float[<4>])covered;
					area += covered;
				}
			}
			uint result;
			for (int i = 0; i < 4; i++) result |= (uint)math::clamp(sum[i] / math::max(area, 0.0001f) + 0.5f, 0.0f, 255.0f) << (8 * i);
			pixels[(sz)y * width + x] = result;
		}
	}
	mem::free(self.pixels.ptr);
	self.pixels = pixels;
	self.width = width;
	self.height = height;
}
