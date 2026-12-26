<*
 Keyboard state backed by libxkbcommon. The keymap always comes from the display server, so
 no layout is assumed. Dead keys, compose sequences and input methods are not handled yet.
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
extern fn CInt xkb_state_update_mask(XkbState* state, uint depressed, uint latched, uint locked,
                                     uint depressed_layout, uint latched_layout, uint locked_layout) @private;
extern fn CInt xkb_state_mod_name_is_active(XkbState* state, ZString name, CInt type) @private;

excuse XKB_CONTEXT_FAILED, INVALID_KEYMAP;

struct Keyboard
{
	XkbContext* context;
	XkbKeymap* keymap;
	XkbState* state;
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
	KeyEvent event = { .pressed = pressed };
	if (!self.state) return event;

	uint key = evdev_code + EVDEV_OFFSET;
	event.keysym = xkb_state_key_get_one_sym(self.state, key);
	event.modifiers = self.held_modifiers();
	if (pressed)
	{
		int length = xkb_state_key_get_utf8(self.state, key, &event.text_buffer, KEY_TEXT_CAPACITY);
		// A result that does not fit is truncated, possibly inside a code point: drop it.
		if (length > 0 && length < KEY_TEXT_CAPACITY) event.text_length = length;
	}
	return event;
}

fn Modifiers Keyboard.held_modifiers(&self)
{
	if (!self.state) return {};
	return {
		.shift = self.modifier_active("Shift"),
		.ctrl = self.modifier_active("Control"),
		.alt = self.modifier_active("Mod1"),
		.logo = self.modifier_active("Mod4"),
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
	xkb_state_unref(self.state);
	xkb_keymap_unref(self.keymap);
	xkb_context_unref(self.context);
	*self = {};
}
