<* Platform-neutral input events. *>
module bt::input;

bitstruct Modifiers : char
{
	bool shift;
	bool ctrl;
	bool alt;
	bool logo;
}

<* Room for the UTF-8 text of one key press, including the terminator xkbcommon writes. *>
const int KEY_TEXT_CAPACITY = 32;

struct KeyEvent
{
	<* X11 keysym after applying layout and modifiers. *>
	uint keysym;
	bool pressed;
	Modifiers modifiers;
	char[KEY_TEXT_CAPACITY] text_buffer;
	int text_length;
}

<* UTF-8 produced by the key, empty for releases and for keys without text. *>
fn String KeyEvent.text(&self) => (String)self.text_buffer[:self.text_length];

// The keysyms used by the application (values from X11/keysymdef.h).
const uint KEY_BACKSPACE = 0xff08;
const uint KEY_ESCAPE    = 0xff1b;
const uint KEY_LEFT      = 0xff51;
const uint KEY_RIGHT     = 0xff53;

enum PointerAction
{
	ENTER,
	LEAVE,
	MOTION,
	PRESS,
	RELEASE,
}

// Button codes from linux/input-event-codes.h.
const uint BUTTON_LEFT  = 0x110;
const uint BUTTON_RIGHT = 0x111;

struct PointerEvent
{
	PointerAction action;
	<* Position in logical (unscaled) window coordinates. *>
	double x;
	double y;
	<* Only meaningful for PRESS and RELEASE. *>
	uint button;
}
