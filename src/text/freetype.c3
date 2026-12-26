<*
 The part of the FreeType 2, HarfBuzz and Fontconfig C APIs used by bt::text.

 The structs mirror the public prefix of the C types; tests/unit/abi_layout_test.c3 compares
 sizes and offsets against the installed headers.
*>
module bt::text::ft @private;

typedef FtLibrary = void;

struct FtGeneric
{
	void* data;
	void* finalizer;
}

struct FtVector
{
	CLong x;
	CLong y;
}

struct FtBBox
{
	CLong x_min;
	CLong y_min;
	CLong x_max;
	CLong y_max;
}

struct FtBitmap
{
	CUInt rows;
	CUInt width;
	<* Offset from one row to the one below it; negative for bottom-up bitmaps. *>
	CInt pitch;
	char* buffer;
	CUShort num_grays;
	char pixel_mode;
	char palette_mode;
	void* palette;
}

struct FtGlyphMetrics
{
	CLong width;
	CLong height;
	CLong hori_bearing_x;
	CLong hori_bearing_y;
	CLong hori_advance;
	CLong vert_bearing_x;
	CLong vert_bearing_y;
	CLong vert_advance;
}

struct FtGlyphSlot
{
	FtLibrary* library;
	FtFace* face;
	FtGlyphSlot* next;
	CUInt glyph_index;
	FtGeneric generic_data;
	FtGlyphMetrics metrics;
	CLong linear_hori_advance;
	CLong linear_vert_advance;
	FtVector advance;
	CUInt format;
	FtBitmap bitmap;
	CInt bitmap_left;
	CInt bitmap_top;
	// Private members follow; only FreeType allocates this type.
}

<* All distances are 26.6 fixed point. *>
struct FtSizeMetrics
{
	CUShort x_ppem;
	CUShort y_ppem;
	CLong x_scale;
	CLong y_scale;
	CLong ascender;
	CLong descender;
	CLong height;
	CLong max_advance;
}

struct FtSize
{
	FtFace* face;
	FtGeneric generic_data;
	FtSizeMetrics metrics;
	// Private members follow.
}

<* Size of the bitmaps of a font without outlines. *>
struct FtBitmapSize
{
	CShort height;
	CShort width;
	CLong size;
	CLong x_ppem;
	CLong y_ppem;
}

struct FtFace
{
	CLong num_faces;
	CLong face_index;
	CLong face_flags;
	CLong style_flags;
	CLong num_glyphs;
	ZString family_name;
	ZString style_name;
	CInt num_fixed_sizes;
	FtBitmapSize* available_sizes;
	CInt num_charmaps;
	void* charmaps;
	FtGeneric generic_data;
	FtBBox bbox;
	CUShort units_per_em;
	CShort ascender;
	CShort descender;
	CShort height;
	CShort max_advance_width;
	CShort max_advance_height;
	CShort underline_position;
	CShort underline_thickness;
	FtGlyphSlot* glyph;
	FtSize* size;
	// Private members follow.
}

const CLong FACE_FLAG_SCALABLE = 1 << 0;
const CLong FACE_FLAG_COLOR = 1 << 14;
const CInt RENDER_MODE_NORMAL = 0;
const CInt LOAD_NO_BITMAP = 1 << 3;
const CInt LOAD_COLOR = 1 << 20;
const uint GLYPH_FORMAT_BITMAP = 'bits';
const char PIXEL_MODE_GRAY = 2;
const char PIXEL_MODE_BGRA = 7;

extern fn CInt init_free_type(FtLibrary** library) @cname("FT_Init_FreeType");
extern fn CInt done_free_type(FtLibrary* library) @cname("FT_Done_FreeType");
extern fn CInt new_face(FtLibrary* library, ZString path, CLong index, FtFace** face) @cname("FT_New_Face");
extern fn CInt done_face(FtFace* face) @cname("FT_Done_Face");
extern fn CInt set_pixel_sizes(FtFace* face, CUInt width, CUInt height) @cname("FT_Set_Pixel_Sizes");
extern fn CInt select_size(FtFace* face, CInt index) @cname("FT_Select_Size");
extern fn CUInt get_char_index(FtFace* face, CULong codepoint) @cname("FT_Get_Char_Index");
extern fn CInt load_glyph(FtFace* face, CUInt index, CInt flags) @cname("FT_Load_Glyph");
extern fn CInt render_glyph(FtGlyphSlot* slot, CInt mode) @cname("FT_Render_Glyph");
extern fn void embolden(FtGlyphSlot* slot) @cname("FT_GlyphSlot_Embolden");
extern fn void oblique(FtGlyphSlot* slot) @cname("FT_GlyphSlot_Oblique");
extern fn CInt load_char(FtFace* face, CULong codepoint, CInt flags) @cname("FT_Load_Char");

module bt::text::hb @private;
import bt::text::ft @public;

typedef HbFont = void;
typedef HbBuffer = void;

struct HbGlyphInfo
{
	<* Number of the glyph in the font. *>
	uint glyph;
	uint mask;
	<* Position of its first character in the text. *>
	uint cluster;
	uint[2] reserved;
}

<* In 26.6 fixed point. *>
struct HbGlyphPosition
{
	int x_advance;
	int y_advance;
	int x_offset;
	int y_offset;
	uint reserved;
}

struct HbFeature
{
	uint tag;
	uint value;
	CUInt start;
	CUInt end;
}

const int DIRECTION_LTR = 4;

extern fn HbFont* font_create(FtFace* face) @cname("hb_ft_font_create_referenced");
extern fn void font_changed(HbFont* font) @cname("hb_ft_font_changed");
extern fn void font_set_load_flags(HbFont* font, CInt flags) @cname("hb_ft_font_set_load_flags");
extern fn void font_destroy(HbFont* font) @cname("hb_font_destroy");
extern fn HbBuffer* buffer_create() @cname("hb_buffer_create");
extern fn void buffer_destroy(HbBuffer* buffer) @cname("hb_buffer_destroy");
extern fn void buffer_clear(HbBuffer* buffer) @cname("hb_buffer_clear_contents");
extern fn void buffer_add(HbBuffer* buffer, uint* text, CInt length, CUInt offset, CInt count) @cname("hb_buffer_add_codepoints");
extern fn void buffer_guess_properties(HbBuffer* buffer) @cname("hb_buffer_guess_segment_properties");
extern fn void buffer_set_direction(HbBuffer* buffer, CInt direction) @cname("hb_buffer_set_direction");
extern fn void shape(HbFont* font, HbBuffer* buffer, HbFeature* features, CUInt count) @cname("hb_shape");
extern fn HbGlyphInfo* buffer_infos(HbBuffer* buffer, CUInt* length) @cname("hb_buffer_get_glyph_infos");
extern fn HbGlyphPosition* buffer_positions(HbBuffer* buffer, CUInt* length) @cname("hb_buffer_get_glyph_positions");

module bt::text::fc @private;

typedef FcPattern = void;
typedef FcCharSet = void;

const CInt MATCH_PATTERN = 0;
const CInt RESULT_MATCH = 0;
const CInt WEIGHT_REGULAR = 80;
const CInt WEIGHT_BOLD = 200;
const CInt SLANT_ROMAN = 0;
const CInt SLANT_ITALIC = 100;

extern fn CInt init() @cname("FcInit");
extern fn void fini() @cname("FcFini");
extern fn FcPattern* pattern_create() @cname("FcPatternCreate");
extern fn FcPattern* name_parse(ZString name) @cname("FcNameParse");
extern fn CInt config_substitute(void* config, FcPattern* pattern, CInt kind) @cname("FcConfigSubstitute");
extern fn void default_substitute(FcPattern* pattern) @cname("FcDefaultSubstitute");
extern fn FcPattern* font_match(void* config, FcPattern* pattern, CInt* result) @cname("FcFontMatch");
extern fn CInt pattern_get_string(FcPattern* pattern, ZString object, CInt index, ZString* value) @cname("FcPatternGetString");
extern fn CInt pattern_get_integer(FcPattern* pattern, ZString object, CInt index, CInt* value) @cname("FcPatternGetInteger");
extern fn CInt pattern_get_charset(FcPattern* pattern, ZString object, CInt index, FcCharSet** value) @cname("FcPatternGetCharSet");
extern fn CInt pattern_add_charset(FcPattern* pattern, ZString object, FcCharSet* value) @cname("FcPatternAddCharSet");
extern fn CInt pattern_add_string(FcPattern* pattern, ZString object, ZString value) @cname("FcPatternAddString");
extern fn CInt pattern_add_integer(FcPattern* pattern, ZString object, CInt value) @cname("FcPatternAddInteger");
extern fn CInt pattern_add_bool(FcPattern* pattern, ZString object, CInt value) @cname("FcPatternAddBool");
extern fn FcCharSet* charset_create() @cname("FcCharSetCreate");
extern fn CInt charset_add_char(FcCharSet* set, uint codepoint) @cname("FcCharSetAddChar");
extern fn CInt charset_has_char(FcCharSet* set, uint codepoint) @cname("FcCharSetHasChar");
extern fn void charset_destroy(FcCharSet* set) @cname("FcCharSetDestroy");
extern fn void pattern_destroy(FcPattern* pattern) @cname("FcPatternDestroy");
