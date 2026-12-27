module bt::tests::keyboard @private;
import libc;
import bt::input @public;

// xkbcommon can compile a keymap from layout names, which stands in for the compositor here.
struct XkbRuleNames { ZString rules, model, layout, variant, options; }
extern fn XkbKeymap* xkb_keymap_new_from_names(XkbContext* context, XkbRuleNames* names, CInt flags);
extern fn ZString xkb_keymap_get_as_string(XkbKeymap* keymap, CInt format);

// Key codes from linux/input-event-codes.h.
const uint KEY_ESC = 1;
const uint KEY_Q = 16;
const uint KEY_Y = 21;
const uint KEY_SEMICOLON = 39;
const uint KEY_F1 = 59;

fn void load_layout(Keyboard* keyboard, ZString layout, ZString variant = null)
{
	XkbContext* context = input::xkb_context_new(0);
	defer input::xkb_context_unref(context);
	XkbRuleNames names = { .layout = layout, .variant = variant };
	XkbKeymap* keymap = xkb_keymap_new_from_names(context, &names, 0);
	assert(keymap != null);
	defer input::xkb_keymap_unref(keymap);
	ZString text = xkb_keymap_get_as_string(keymap, 1);
	defer libc::free(text);
	keyboard.load_keymap(text.str_view())!!;
}

module bt::tests::keyboard @test;
import std::core::test;
import bt::input;

fn void translation_follows_the_keymap()
{
	Keyboard keyboard;
	defer keyboard.free();
	load_layout(&keyboard, "us");
	KeyEvent event = keyboard.translate(KEY_Y, true);
	test::eq(event.text(), "y");
	load_layout(&keyboard, "de");
	event = keyboard.translate(KEY_Y, true);
	test::eq(event.text(), "z");
	event = keyboard.translate(KEY_SEMICOLON, true);
	test::eq(event.text(), "ö");
}

fn void modifiers_change_text_and_flags()
{
	Keyboard keyboard;
	defer keyboard.free();
	load_layout(&keyboard, "us");
	keyboard.update_modifiers(1, 0, 0, 0); // Shift is modifier index 0
	KeyEvent event = keyboard.translate(KEY_Q, true);
	test::eq(event.text(), "Q");
	test::eq(event.modifiers.shift, true);
	test::eq(event.modifiers.ctrl, false);
	keyboard.update_modifiers(4, 0, 0, 0); // Control is modifier index 2
	event = keyboard.translate(KEY_Q, true);
	test::eq(event.modifiers.ctrl, true);
}

fn void releases_and_function_keys_have_no_text()
{
	Keyboard keyboard;
	defer keyboard.free();
	load_layout(&keyboard, "us");
	KeyEvent event = keyboard.translate(KEY_Q, false);
	test::eq(event.pressed, false);
	test::eq(event.text().len, 0L);
	test::eq(keyboard.translate(KEY_F1, true).text_length, 0);
	test::eq(keyboard.translate(KEY_ESC, true).keysym, input::KEY_ESCAPE);
}

fn void invalid_keymaps_are_rejected()
{
	Keyboard keyboard;
	defer keyboard.free();
	test::eq(keyboard.translate(KEY_Q, true).keysym, 0U);
	load_layout(&keyboard, "us");
	test::@error(keyboard.load_keymap("not a keymap"), input::INVALID_KEYMAP);
	KeyEvent event = keyboard.translate(KEY_Q, true); // the previous keymap survives
	test::eq(event.text(), "q");
}
