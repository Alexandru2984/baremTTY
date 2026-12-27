<*
 Keyboard state backed by libxkbcommon. The keymap always comes from the display server, so
 no layout is assumed. See compose.c3 for characters that take several keys.
*>
module bt::input;

typedef XkbContext @private = void;
typedef XkbKeymap @private = void;
typedef XkbState @private = void;

const CInt XKB_CONTEXT_NO_FLAGS     @private = 0;
const CInt XKB_KEYMAP_FORMAT_TEXT_V1 @private = 1;
const CInt XKB_KEYMAP_NO_FLAGS      @private = 0;
const CInt XKB_STATE_MODS_EFFECTIVE @private = 1 << 3;

<* Offset between evdev key codes, as sent by the server, and XKB key codes. *>
const uint EVDEV_OFFSET @private = 8;

extern fn XkbContext* xkb_context_new(CInt flags) @private;
extern fn void xkb_context_unref(XkbContext* context) @private;
extern fn XkbKeymap* xkb_keymap_new_from_buffer(XkbContext* context, char* buffer, usz length, CInt format, CInt flags) @private;
extern fn void xkb_keymap_unref(XkbKeymap* keymap) @private;
extern fn CInt xkb_keymap_key_repeats(XkbKeymap* keymap, uint key) @private;
extern fn XkbState* xkb_state_new(XkbKeymap* keymap) @private;
extern fn void xkb_state_unref(XkbState* state) @private;
extern fn uint xkb_state_key_get_one_sym(XkbState* state, uint key) @private;
extern fn CInt xkb_state_key_get_utf8(XkbState* state, uint key, char* buffer, usz size) @private;
extern fn uint xkb_state_key_get_layout(XkbState* state, uint key) @private;
extern fn CInt xkb_keymap_key_get_syms_by_level(XkbKeymap* keymap, uint key, uint layout, uint level, uint** syms) @private;
extern fn uint xkb_keysym_to_utf32(uint keysym) @private;
extern fn CInt xkb_state_update_mask(XkbState* state, uint depressed, uint latched, uint locked,
                                     uint depressed_layout, uint latched_layout, uint locked_layout) @private;
extern fn CInt xkb_state_mod_name_is_active(XkbState* state, ZString name, CInt type) @private;

excuse XKB_CONTEXT_FAILED, INVALID_KEYMAP;

struct Keyboard
{
	XkbContext* context;
	XkbKeymap* keymap;
	XkbState* state;
	<* Modifier keys that are down, one bit for each from Shift_L to Super_R. *>
	uint held;
	Composer composer;
}

<*
 Compiles a keymap in XKB text format v1 and replaces the current one. The previous keymap
 stays active if the new one is invalid.

 @param [in] text : "Keymap source without terminator"
*>
fn void? Keyboard.load_keymap(&self, String text)
{
	if (!self.context) self.context = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
	if (!self.context) return XKB_CONTEXT_FAILED~;

	XkbKeymap* keymap = xkb_keymap_new_from_buffer(self.context, text.ptr, text.len, XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_NO_FLAGS);
	if (!keymap) return INVALID_KEYMAP~;
	XkbState* state = xkb_state_new(keymap);
	if (!state)
	{
		xkb_keymap_unref(keymap);
		return INVALID_KEYMAP~;
	}
	xkb_state_unref(self.state);
	xkb_keymap_unref(self.keymap);
	self.keymap = keymap;
	self.state = state;
}

fn void Keyboard.update_modifiers(&self, uint depressed, uint latched, uint locked, uint layout)
{
	if (self.state) xkb_state_update_mask(self.state, depressed, latched, locked, 0, 0, layout);
}

<*
 Translates an evdev key code using the current keymap and modifier state. Without a keymap
 the event carries neither keysym nor text.
*>
fn KeyEvent Keyboard.translate(&self, uint evdev_code, bool pressed)
{
	KeyEvent event = { .code = evdev_code, .pressed = pressed };
	if (!self.state) return event;

	uint key = evdev_code + EVDEV_OFFSET;
	event.keysym = xkb_state_key_get_one_sym(self.state, key);
	event.modifiers = self.held_modifiers();
	event.plain_keysym = self.keysym(key, 0);
	event.unshifted = character_of(event.plain_keysym);
	event.shifted = character_of(self.keysym(key, 1));
	if (evdev_code < US_LAYOUT.len) event.us_layout = US_LAYOUT[evdev_code];
	if (event.is_modifier()) self.apply_modifier_key(&event);
	if (pressed)
	{
		int length = xkb_state_key_get_utf8(self.state, key, &event.text_buffer, KEY_TEXT_CAPACITY);
		// A result that does not fit is truncated, possibly inside a code point: drop it.
		if (length > 0 && length < KEY_TEXT_CAPACITY) event.text_length = length;
	}
	return event;
}

<* The characters of a US keyboard by key code, from linux/input-event-codes.h. *>
const char[58] US_LAYOUT @private = "\0\x001234567890-=\0\0qwertyuiop[]\0\0asdfghjkl;'`\0\\zxcvbnm,./\0\0\0 ";

<* The keysym of a key with (1) or without (0) Shift, whatever is held now. *>
fn uint Keyboard.keysym(&self, uint key, uint level)
{
	uint layout = xkb_state_key_get_layout(self.state, key);
	uint* syms;
	if (layout == uint::max || xkb_keymap_key_get_syms_by_level(self.keymap, key, layout, level, &syms) != 1) return 0;
	return syms[0];
}

fn uint character_of(uint keysym) @private
{
	uint character = xkb_keysym_to_utf32(keysym);
	return character < ' ' || character == 0x7F ? 0 : character;
}

<*
 The server announces the effect of a modifier key after the key itself, but the event should
 include it. A modifier stays set as long as the same key on the other side is held.
*>
fn void Keyboard.apply_modifier_key(&self, KeyEvent* event)
{
	uint index = event.keysym - KEY_SHIFT_LEFT;
	if (index > KEY_LOGO_RIGHT - KEY_SHIFT_LEFT) return;
	if (event.pressed)
	{
		self.held |= 1u << index;
	}
	else
	{
		self.held &= ~(1u << index);
	}
	uint pair = 3u << (index & ~1u);
	bool active = self.held & pair != 0;
	switch (KEY_SHIFT_LEFT + (index & ~1u))
	{
		case KEY_SHIFT_LEFT: event.modifiers.shift = active;
		case KEY_CTRL_LEFT:  event.modifiers.ctrl = active;
		case KEY_ALT_LEFT:   event.modifiers.alt = active;
		case KEY_LOGO_LEFT:  event.modifiers.logo = active;
	}
	if (event.keysym == KEY_CAPS_LOCK && event.pressed && !event.modifiers.caps_lock) event.modifiers.caps_lock = true;
}

<* The keys were released while another window had the focus. *>
fn void Keyboard.forget_held_keys(&self)
{
	self.held = 0;
	self.composer.reset();
}

fn Modifiers Keyboard.held_modifiers(&self)
{
	if (!self.state) return {};
	return {
		.shift = self.modifier_active("Shift"),
		.ctrl = self.modifier_active("Control"),
		.alt = self.modifier_active("Mod1"),
		.logo = self.modifier_active("Mod4"),
		.caps_lock = self.modifier_active("Lock"),
		.num_lock = self.modifier_active("Mod2"),
	};
}

<* Whether the keymap wants the key to repeat while held. Modifiers do not. *>
fn bool Keyboard.repeats(&self, uint evdev_code)
{
	return self.keymap && xkb_keymap_key_repeats(self.keymap, evdev_code + EVDEV_OFFSET) != 0;
}

fn bool Keyboard.modifier_active(&self, ZString name)
{
	return xkb_state_mod_name_is_active(self.state, name, XKB_STATE_MODS_EFFECTIVE) > 0;
}

fn void Keyboard.free(&self)
{
	self.composer.free();
	xkb_state_unref(self.state);
	xkb_keymap_unref(self.keymap);
	xkb_context_unref(self.context);
	*self = {};
}
