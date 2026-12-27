<*
 Characters typed with several keys: a dead key like ´ followed by a letter, or the Compose key
 followed by two others. The sequences are those of the locale, or the user's own in ~/.XCompose.
*>
module bt::input;
import std::core::log, std::io::file, std::os::env;
import libc;

typedef XkbComposeTable @private = void;
typedef XkbComposeState @private = void;

extern fn XkbComposeTable* xkb_compose_table_new_from_locale(XkbContext* context, ZString locale, CInt flags) @private;
extern fn XkbComposeTable* xkb_compose_table_new_from_buffer(XkbContext* context, char* buffer, usz length, ZString locale, CInt format, CInt flags) @private;
extern fn void xkb_compose_table_unref(XkbComposeTable* table) @private;
extern fn XkbComposeState* xkb_compose_state_new(XkbComposeTable* table, CInt flags) @private;
extern fn void xkb_compose_state_unref(XkbComposeState* state) @private;
extern fn void xkb_compose_state_reset(XkbComposeState* state) @private;
extern fn CInt xkb_compose_state_feed(XkbComposeState* state, uint keysym) @private;
extern fn CInt xkb_compose_state_get_status(XkbComposeState* state) @private;
extern fn CInt xkb_compose_state_get_utf8(XkbComposeState* state, char* buffer, usz size) @private;

const CInt XKB_COMPOSE_NOTHING   @private = 0;
const CInt XKB_COMPOSE_COMPOSING @private = 1;
const CInt XKB_COMPOSE_COMPOSED  @private = 2;

const uint KEY_MULTI = 0xff20;
<* From dead_grave to the last one that keysymdef.h has room for. *>
const uint FIRST_DEAD_KEY @private = 0xfe50;
const uint LAST_DEAD_KEY  @private = 0xfe9f;

<* xkbcommon allows no longer results. *>
const int COMPOSED_CAPACITY @private = 256;

<* What became of a key. *>
enum Composition
{
	<* It does not belong to a sequence. *>
	NOTHING,
	<* It was used up. *>
	PENDING,
	<* It was the last one: see Composer.text(). *>
	FINISHED,
}

struct Composer
{
	XkbComposeTable* table;
	XkbComposeState* state;
	<* Whether loading was tried. It takes about 2 ms, so it waits until a sequence may begin. *>
	bool loaded;
	bool searched;
	<* Sequences of the user may begin with any key. *>
	bool any_key;
	bool active;
	char[COMPOSED_CAPACITY] buffer;
	int length;
}

fn String Composer.text(&self) => (String)self.buffer[:self.length];

<* Feeds the press of a key to the current sequence or starts one. Not for repetitions. *>
fn Composition Keyboard.compose(&self, KeyEvent* event)
{
	Composer* composer = &self.composer;
	if (event.is_modifier()) return NOTHING;
	if (event.modifiers.ctrl || event.modifiers.alt || event.modifiers.logo)
	{
		// Shortcuts always work, and end what was begun.
		composer.reset();
		return NOTHING;
	}
	if (!composer.searched)
	{
		composer.searched = true;
		composer.any_key = has_own_sequences();
	}
	bool begins = composer.any_key || event.keysym == KEY_MULTI || (event.keysym >= FIRST_DEAD_KEY && event.keysym <= LAST_DEAD_KEY);
	if (!composer.active && !begins) return NOTHING;
	if (!composer.loaded) self.load_sequences(user_locale());
	if (!composer.state) return NOTHING;

	xkb_compose_state_feed(composer.state, event.keysym);
	switch (xkb_compose_state_get_status(composer.state))
	{
		case XKB_COMPOSE_NOTHING:
			composer.active = false;
			return NOTHING;
		case XKB_COMPOSE_COMPOSING:
			composer.active = true;
			return PENDING;
		case XKB_COMPOSE_COMPOSED:
			int length = xkb_compose_state_get_utf8(composer.state, &composer.buffer, COMPOSED_CAPACITY);
			composer.reset();
			composer.length = length > 0 && length < COMPOSED_CAPACITY ? length : 0;
			return FINISHED;
		default:
			// No sequence goes on like this. The key is lost as everywhere else, which also makes Esc cancel.
			composer.reset();
			return PENDING;
	}
}

fn void Composer.reset(&self)
{
	if (self.active && self.state) xkb_compose_state_reset(self.state);
	self.active = false;
	self.length = 0;
}

<* Without a locale, or with one that has no sequences, those of English are better than none. *>
fn void Keyboard.load_sequences(&self, ZString locale)
{
	self.composer.loaded = true;
	if (!self.context) return;
	XkbComposeTable* table = xkb_compose_table_new_from_locale(self.context, locale, 0);
	if (!table) table = xkb_compose_table_new_from_locale(self.context, "en_US.UTF-8", 0);
	if (!table)
	{
		log::warn("no compose sequences for %s, dead keys have no effect", locale);
		return;
	}
	self.composer.use(table);
}

<* @param [in] text : "Sequences in the format of Compose(5)" *>
fn bool Keyboard.set_sequences(&self, String text)
{
	const CInt FORMAT_TEXT_V1 = 1;
	self.composer.loaded = true;
	XkbComposeTable* table = xkb_compose_table_new_from_buffer(self.context, text.ptr, text.len, "C.UTF-8", FORMAT_TEXT_V1, 0);
	if (table) self.composer.use(table);
	return table != null;
}

fn void Composer.use(&self, XkbComposeTable* table)
{
	self.free_table();
	self.table = table;
	self.state = xkb_compose_state_new(table, 0);
}

fn void Composer.free_table(&self)
{
	if (self.state) xkb_compose_state_unref(self.state);
	if (self.table) xkb_compose_table_unref(self.table);
	self.state = null;
	self.table = null;
}

fn void Composer.free(&self)
{
	self.free_table();
	*self = {};
}

fn ZString user_locale() @private
{
	ZString[*] names = { "LC_ALL", "LC_CTYPE", "LANG" };
	foreach (name : names)
	{
		ZString value = libc::getenv(name);
		if (value && value[0]) return value;
	}
	return "C.UTF-8";
}

<* Whether one of the files exists that xkbcommon prefers to those of the system. *>
fn bool has_own_sequences() @private => @pool()
{
	if (env::tget_var("XCOMPOSEFILE") ?? "" != "") return true;
	String home = env::tget_var("HOME") ?? "";
	String config = env::tget_var("XDG_CONFIG_HOME") ?? "";
	if (!config.len) config = string::tformat("%s/.config", home);
	return file::exists(string::tformat("%s/XCompose", config)) || file::exists(string::tformat("%s/.XCompose", home));
}
