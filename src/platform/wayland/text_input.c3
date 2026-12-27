<*
 Input methods (text-input-unstable-v3): the compositor passes on text that was not typed key by
 key, for example Chinese characters, dictation or emoji chosen from a list.
*>
module bt::platform::wayland;
import std::core::log;
import bt::wl, bt::gfx;

struct TextInput @private
{
	ZwpTextInputManagerV3* manager;
	ZwpTextInputV3* handle;
	bool enabled;
	<* The place of the cursor that the compositor knows. *>
	Rect told;

	// Collected until the event `done`.
	DString preedit;
	int preedit_begin;
	int preedit_end;
	DString finished;
	<* Whether the window has been told about a preedit that is not empty. *>
	bool shown;
}

<* Input methods keep to a few words, so more than this is a mistake. *>
const sz MAX_INPUT_TEXT @private = 64 * 1024;

fn void Window.watch_text_input(&self)
{
	TextInput* input = &self.text_input;
	if (!input.manager || !self.seat.handle || input.handle) return;
	input.handle = input.manager.get_text_input(self.seat.handle);
	if (!input.handle) return;
	input.handle.add_listener(&text_input_listener, self);
	input.preedit.init(mem);
	input.finished.init(mem);
}

fn void TextInput.forget_seat(&self)
{
	if (!self.handle) return;
	self.handle.destroy();
	self.preedit.free();
	self.finished.free();
	*self = { .manager = self.manager };
}

fn void TextInput.free(&self)
{
	self.forget_seat();
	if (self.manager) self.manager.destroy();
	self.manager = null;
}

<* Tells where text appears, so that suggestions can be shown next to it. In logical pixels. *>
fn void Window.set_text_cursor(&self, Rect place)
{
	TextInput* input = &self.text_input;
	if (!input.enabled) return;
	Rect told = input.told;
	if (place.x == told.x && place.y == told.y && place.width == told.width && place.height == told.height) return;
	input.told = place;
	input.handle.set_cursor_rectangle(place.x, place.y, place.width, place.height);
	input.handle.commit();
}

ZwpTextInputV3Listener text_input_listener @private = {
	.enter = &on_text_enter,
	.leave = &on_text_leave,
	.preedit_string = &on_preedit,
	.commit_string = &on_finished_text,
	.delete_surrounding_text = &on_delete_text,
	.done = &on_text_done,
};

fn void on_text_enter(void* data, ZwpTextInputV3* handle, WlSurface* surface) @private
{
	Window* self = data;
	self.text_input.enabled = true;
	handle.enable();
	handle.set_content_type(wl::ZWP_TEXT_INPUT_V3_CONTENT_HINT_NONE, wl::ZWP_TEXT_INPUT_V3_CONTENT_PURPOSE_TERMINAL);
	Rect place = self.text_input.told;
	handle.set_cursor_rectangle(place.x, place.y, place.width, place.height);
	handle.commit();
}

fn void on_text_leave(void* data, ZwpTextInputV3* handle, WlSurface* surface) @private
{
	Window* self = data;
	TextInput* input = &self.text_input;
	input.enabled = false;
	handle.disable();
	handle.commit();
	input.preedit.clear();
	input.finished.clear();
	self.show_preedit();
}

fn void on_preedit(void* data, ZwpTextInputV3* handle, ZString text, int begin, int end) @private
{
	TextInput* input = &((Window*)data).text_input;
	replace_text(&input.preedit, text);
	input.preedit_begin = begin;
	input.preedit_end = end;
}

fn void on_finished_text(void* data, ZwpTextInputV3* handle, ZString text) @private
{
	replace_text(&((Window*)data).text_input.finished, text);
}

fn void replace_text(DString* target, ZString text) @private
{
	target.clear();
	if (!text) return;
	String source = text.str_view();
	if (source.len <= MAX_INPUT_TEXT) target.append_string(source);
}

<* The text around the cursor is never told, since only the program knows what belongs together. *>
fn void on_delete_text(void* data, ZwpTextInputV3* handle, uint before, uint after) @private {}

fn void on_text_done(void* data, ZwpTextInputV3* handle, uint serial) @private
{
	Window* self = data;
	TextInput* input = &self.text_input;
	// Without a new one the old preedit ends here.
	self.show_preedit();
	if (input.finished.len()) self.handler.text_entered(input.finished.str_view());
	input.preedit.clear();
	input.finished.clear();
}

fn void Window.show_preedit(&self)
{
	TextInput* input = &self.text_input;
	bool active = input.preedit.len() > 0;
	if (!active && !input.shown) return;
	input.shown = active;
	self.handler.preedit_changed(input.preedit.str_view(), input.preedit_begin, input.preedit_end);
}
