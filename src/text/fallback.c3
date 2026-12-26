<*
 Finds characters the main font lacks in other installed fonts. Only fonts with outlines are used,
 which leaves out most color emoji.
*>
module bt::text;
import std::core::log, std::collections;
import bt::text::ft @public, bt::text::fc @public;

const int MAX_FALLBACK_FONTS @private = 12;

struct Fallback @private
{
	FtFace*[MAX_FALLBACK_FONTS] faces;
	int count;
}

fn FtFace*? Fallback.find(&self, FtLibrary* library, uint codepoint) => @pool()
{
	// Asking Fontconfig takes milliseconds, and a script rarely comes with just one character.
	foreach (face : self.faces[:self.count])
	{
		if (ft::get_char_index(face, codepoint)) return face;
	}
	if (self.count == MAX_FALLBACK_FONTS || !start_fontconfig()) return FONT_NOT_FOUND~;

	FcPattern* pattern = fc::name_parse("monospace");
	FcCharSet* wanted = fc::charset_create();
	defer
	{
		fc::pattern_destroy(pattern);
		fc::charset_destroy(wanted);
	}
	fc::charset_add_char(wanted, codepoint);
	fc::pattern_add_charset(pattern, "charset", wanted);
	fc::pattern_add_bool(pattern, "outline", 1);
	fc::pattern_add_bool(pattern, "color", 0);
	FontFile file = match_font(tmem, pattern, codepoint)!;
	FtFace* face = open_face(library, file)!;
	if (!ft::get_char_index(face, codepoint))
	{
		ft::done_face(face);
		return FONT_NOT_FOUND~;
	}
	log::debug("fallback font for U+%04X: %s (face %d)", codepoint, file.path, file.index);
	self.faces[self.count++] = face;
	return face;
}

fn void Fallback.free(&self)
{
	foreach (face : self.faces[:self.count]) ft::done_face(face);
	*self = {};
}
