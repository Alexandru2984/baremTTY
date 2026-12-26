<* Platform-neutral input events. *>
module bt::input;

bitstruct Modifiers : char
{
	bool shift;
	bool ctrl;
	bool alt;
	bool logo;
	bool caps_lock;
	bool num_lock;
}

<* Room for the UTF-8 text of one key press, including the terminator xkbcommon writes. *>
const int KEY_TEXT_CAPACITY = 32;

struct KeyEvent
{
	<* X11 keysym after applying layout and modifiers. *>
	uint keysym;
	<* The code of the key itself, from linux/input-event-codes.h. *>
	uint code;
	<* The keysym without any modifiers. *>
	uint plain_keysym;
	<* The characters of the key in the current layout without modifiers and with Shift, 0 if none. *>
	uint unshifted;
	uint shifted;
	<* The character that the key at this place has on a US keyboard, 0 if none. *>
	uint us_layout;
	bool pressed;
	<* Generated because the key is held down. *>
	bool repeated;
	Modifiers modifiers;
	char[KEY_TEXT_CAPACITY] text_buffer;
	int text_length;
}

<* UTF-8 produced by the key, empty for releases and for keys without text. *>
fn String KeyEvent.text(&self) => (String)self.text_buffer[:self.text_length];

<* Whether the key only has an effect on others, like Shift or a lock. *>
fn bool KeyEvent.is_modifier(&self)
{
	return (self.keysym >= KEY_SHIFT_LEFT && self.keysym <= KEY_HYPER_RIGHT) || self.keysym == KEY_NUM_LOCK
		|| (self.keysym >= 0xfe01 && self.keysym <= 0xfe13); // ISO_Lock to ISO_Level5_Lock
}

// The keysyms used by the application (values from X11/keysymdef.h).
const uint KEY_BACKSPACE = 0xff08;
const uint KEY_TAB       = 0xff09;
const uint KEY_BACK_TAB  = 0xfe20;
const uint KEY_RETURN    = 0xff0d;
const uint KEY_ESCAPE    = 0xff1b;
const uint KEY_HOME      = 0xff50;
const uint KEY_LEFT      = 0xff51;
const uint KEY_UP        = 0xff52;
const uint KEY_RIGHT     = 0xff53;
const uint KEY_DOWN      = 0xff54;
const uint KEY_PAGE_UP   = 0xff55;
const uint KEY_PAGE_DOWN = 0xff56;
const uint KEY_END       = 0xff57;
const uint KEY_INSERT    = 0xff63;
const uint KEY_DELETE    = 0xffff;
const uint KEY_F1        = 0xffbe;
const uint KEY_F4        = 0xffc1;
const uint KEY_F5        = 0xffc2;
const uint KEY_F11       = 0xffc8;
const uint KEY_F12       = 0xffc9;
const uint KEY_F35       = 0xffe0;
const uint KEY_NUM_LOCK    = 0xff7f;
const uint KEY_SHIFT_LEFT  = 0xffe1;
const uint KEY_SHIFT_RIGHT = 0xffe2;
const uint KEY_CTRL_LEFT   = 0xffe3;
const uint KEY_CTRL_RIGHT  = 0xffe4;
const uint KEY_CAPS_LOCK   = 0xffe5;
const uint KEY_ALT_LEFT    = 0xffe9;
const uint KEY_ALT_RIGHT   = 0xffea;
const uint KEY_LOGO_LEFT   = 0xffeb;
const uint KEY_LOGO_RIGHT  = 0xffec;
const uint KEY_HYPER_RIGHT = 0xffee;
// The numeric keypad with NumLock.
const uint KEY_KP_0         = 0xffb0;
// The numeric keypad without NumLock.
const uint KEY_KP_ENTER     = 0xff8d;
const uint KEY_KP_ADD       = 0xffab;
const uint KEY_KP_SUBTRACT  = 0xffad;
const uint KEY_KP_HOME      = 0xff95;
const uint KEY_KP_LEFT      = 0xff96;
const uint KEY_KP_UP        = 0xff97;
const uint KEY_KP_RIGHT     = 0xff98;
const uint KEY_KP_DOWN      = 0xff99;
const uint KEY_KP_PAGE_UP   = 0xff9a;
const uint KEY_KP_PAGE_DOWN = 0xff9b;
const uint KEY_KP_END       = 0xff9c;
const uint KEY_KP_BEGIN     = 0xff9d;
const uint KEY_KP_INSERT    = 0xff9e;
const uint KEY_KP_DELETE    = 0xff9f;

enum PointerAction
{
	ENTER,
	LEAVE,
	MOTION,
	PRESS,
	RELEASE,
	SCROLL,
}

// Button codes from linux/input-event-codes.h.
const uint BUTTON_LEFT  = 0x110;
const uint BUTTON_RIGHT = 0x111;
const uint BUTTON_MIDDLE = 0x112;

struct PointerEvent
{
	PointerAction action;
	<* Position in logical (unscaled) window coordinates. *>
	double x;
	double y;
	<* Only meaningful for PRESS and RELEASE. *>
	uint button;
	<*
	 Only meaningful for SCROLL, positive is down. Wheels with detents report whole steps, touch
	 pads and smooth wheels a distance in logical pixels and no steps.
	*>
	int scroll_steps;
	double scroll_distance;
}
