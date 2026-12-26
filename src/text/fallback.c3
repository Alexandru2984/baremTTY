<* Finds what the main font lacks in other installed fonts: characters, whole clusters and color emoji. *>
module bt::text;
import std::core::log, std::math;
import bt::unicode, bt::text::ft @public, bt::text::fc @public;

const int MAX_FALLBACK_FONTS @private = 24;
<* Characters no font has. Asking Fontconfig again would take milliseconds each time. *>
const int MAX_MISSING @private = 256;

struct Fallback @private
{
	Face[MAX_FALLBACK_FONTS] faces;
	int count;
	<* The font for emoji, looked up on first use. *>
	Face emoji;
	bool emoji_searched;
	uint[MAX_MISSING] missing;
	<* Counts on when the oldest ones are replaced. *>
	int missing_count;
	<* Families that are tried before Fontconfig chooses one. Not owned. *>
	String[] preferred;
	bool preferred_loaded;
	<* Do not search for more fonts, for tests. *>
	bool offline;
}

<* A face that has all characters of the text, or at least the first one. *>
fn Face*? Fallback.find(&self, FtLibrary* library, uint[] text)
{
	// A script rarely comes with just one character, so the next one is likely in the same font.
	self.load_preferred(library);
	foreach (&face : self.faces[:self.count]) if (face.has_all(text)) return face;
	if (!self.is_missing(text[0]))
	{
		if (try face = self.load_for(library, text)) return face;
	}
	foreach (&face : self.faces[:self.count]) if (face.has_all(text[:1])) return face;
	if (text.len == 1 || self.is_missing(text[0])) return FONT_NOT_FOUND~;
	return self.load_for(library, text[:1]);
}

fn bool Fallback.is_missing(&self, uint codepoint)
{
	foreach (c : self.missing[:math::min(self.missing_count, MAX_MISSING)]) if (c == codepoint) return true;
	return false;
}

fn void Fallback.load_preferred(&self, FtLibrary* library) => @pool()
{
	if (self.preferred_loaded) return;
	self.preferred_loaded = true;
	foreach (family : self.preferred)
	{
		if (self.count == MAX_FALLBACK_FONTS) return;
		FontFile? file = find_font(tmem, family);
		if (catch file)
		{
			log::warn("there is no font '%s' to fall back on", family);
			continue;
		}
		if (try face = open_face(library, file)) self.faces[self.count++] = face;
	}
}

<* Asks Fontconfig for a font with outlines that has the whole text. *>
fn Face*? Fallback.load_for(&self, FtLibrary* library, uint[] text) => @pool()
{
	if (self.offline || self.count == MAX_FALLBACK_FONTS || !start_fontconfig()) return FONT_NOT_FOUND~;
	FcPattern* pattern = fc::name_parse("monospace");
	FcCharSet* wanted = fc::charset_create();
	defer
	{
		fc::pattern_destroy(pattern);
		fc::charset_destroy(wanted);
	}
	foreach (c : text) if (needs_glyph(c)) fc::charset_add_char(wanted, c);
	fc::pattern_add_charset(pattern, "charset", wanted);
	fc::pattern_add_bool(pattern, "outline", 1);
	fc::pattern_add_bool(pattern, "color", 0);
	FontFile? file = match_font(tmem, pattern, text);
	if (catch err = file)
	{
		if (text.len == 1) self.missing[self.missing_count++ % MAX_MISSING] = text[0];
		return err~;
	}
	Face face = open_face(library, file)!;
	if (!face.has_all(text))
	{
		face.close();
		return FONT_NOT_FOUND~;
	}
	log::debug("fallback font for U+%04X: %s (face %d)", text[0], file.path, file.index);
	self.faces[self.count] = face;
	return &self.faces[self.count++];
}

<* The color emoji font of the system. *>
fn Face*? Fallback.find_emoji(&self, FtLibrary* library) => @pool()
{
	if (!self.emoji_searched)
	{
		self.emoji_searched = true;
		if (!start_fontconfig()) return FONT_NOT_FOUND~;
		FcPattern* pattern = fc::name_parse("emoji");
		defer fc::pattern_destroy(pattern);
		fc::pattern_add_bool(pattern, "color", 1);
		FontFile file = match_font(tmem, pattern)!;
		Face face = open_face(library, file, true)!;
		if (!face.color)
		{
			face.close();
			return FONT_NOT_FOUND~;
		}
		log::debug("emoji font: %s (face %d)", file.path, file.index);
		self.emoji = face;
	}
	if (!self.emoji.ft) return FONT_NOT_FOUND~;
	return &self.emoji;
}

fn void Fallback.free(&self)
{
	foreach (&face : self.faces[:self.count]) face.close();
	self.emoji.close();
	*self = {};
}
