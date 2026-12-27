module bt::tests::compose @private;
import bt::input @public;
import bt::tests::keyboard @public;

const String SEQUENCES = `
<dead_acute> <e>             : "é" eacute
<dead_acute> <dead_acute>    : "´" acute
<Multi_key> <minus> <greater> : "→" U2192
<Multi_key> <f> <a> <m>      : "👨‍👩‍👧"
`;

fn Composition press(Keyboard* keyboard, uint code, uint modifiers = 0)
{
	keyboard.update_modifiers(modifiers, 0, 0, 0);
	KeyEvent event = keyboard.translate(code, true);
	return keyboard.compose(&event);
}

fn void load(Keyboard* keyboard, ZString layout, ZString variant)
{
	keyboard::load_layout(keyboard, layout, variant);
	assert(keyboard.set_sequences(SEQUENCES));
}

const uint KEY_APOSTROPHE = 40;
const uint KEY_E = 18;
const uint KEY_T = 20;
const uint KEY_C = 46;
const uint KEY_ESC = 1;
const uint CTRL = 4;

module bt::tests::compose @test;
import std::core::test;
import bt::input @public, bt::term @public;

fn void dead_keys_change_the_next_letter()
{
	Keyboard keyboard;
	defer keyboard.free();
	load(&keyboard, "us", "intl");
	test::eq(press(&keyboard, KEY_E), Composition.NOTHING);
	test::eq(press(&keyboard, KEY_APOSTROPHE), Composition.PENDING);
	test::eq(press(&keyboard, KEY_E), Composition.FINISHED);
	test::eq(keyboard.composer.text(), "é");
	test::eq(press(&keyboard, KEY_E), Composition.NOTHING);
	press(&keyboard, KEY_APOSTROPHE);
	test::eq(press(&keyboard, KEY_APOSTROPHE), Composition.FINISHED);
	test::eq(keyboard.composer.text(), "´");
}

fn void unknown_sequences_are_dropped()
{
	Keyboard keyboard;
	defer keyboard.free();
	load(&keyboard, "us", "intl");
	uint[*] codes = { KEY_T, KEY_ESC };
	foreach (code : codes)
	{
		press(&keyboard, KEY_APOSTROPHE);
		test::eq(press(&keyboard, code), Composition.PENDING);
		test::eq(press(&keyboard, code), Composition.NOTHING);
	}
}

fn void shortcuts_end_a_sequence()
{
	Keyboard keyboard;
	defer keyboard.free();
	load(&keyboard, "us", "intl");
	press(&keyboard, KEY_APOSTROPHE);
	test::eq(press(&keyboard, KEY_C, CTRL), Composition.NOTHING);
	test::eq(press(&keyboard, KEY_E), Composition.NOTHING);
	// Another window gets the focus.
	press(&keyboard, KEY_APOSTROPHE);
	keyboard.forget_held_keys();
	test::eq(press(&keyboard, KEY_E), Composition.NOTHING);
}

fn void results_can_be_several_characters()
{
	Keyboard keyboard;
	defer keyboard.free();
	load(&keyboard, "us", "intl");
	KeyEvent[*] keys = { { .keysym = input::KEY_MULTI }, { .keysym = 'f' }, { .keysym = 'a' }, { .keysym = 'm' } };
	foreach (i, &key : keys) test::eq(keyboard.compose(key), i == 3 ? Composition.FINISHED : Composition.PENDING);
	test::eq(keyboard.composer.text(), "👨‍👩‍👧");
}

<* Those of the system, if they are installed. *>
fn void sequences_come_from_the_locale()
{
	Keyboard keyboard;
	defer keyboard.free();
	load(&keyboard, "us", "intl");
	keyboard.load_sequences("ro_RO.UTF-8");
	if (!keyboard.composer.state) return;
	press(&keyboard, KEY_APOSTROPHE);
	test::eq(press(&keyboard, KEY_E), Composition.FINISHED);
	test::eq(keyboard.composer.text(), "é");
}

fn void composed_text_is_encoded()
{
	Terminal t;
	t.init(80, 24, 0);
	defer t.free();
	DString out;
	out.init(mem);
	defer out.free();
	t.encode_text("é\x1b\u009b2J→", &out);
	test::eq(out.str_view(), "é2J→");
	out.clear();
	// Programs that want numbers for all keys get them for text without a key as well.
	t.feed("\x1b[>31u");
	t.encode_text("é→", &out);
	test::eq(out.str_view(), "\x1b[0;;233:8594u");
	out.clear();
	t.feed("\x1b[=8u");
	t.encode_text("é", &out);
	test::eq(out.str_view(), "é");
	out.clear();
	t.encode_text("\n", &out);
	test::eq(out.len(), (sz)0);
}
