<*
 The terminal window: connects the window, the program in the pseudoterminal and the terminal
 state between them.
*>
module bt::app;
import std::io, std::core::log, std::math @norecurse, std::time;
import bt::gfx, bt::text, bt::term, bt::pty, bt::input, bt::platform, bt::platform::wayland, bt::diag;

const int DEFAULT_COLUMNS @private = 100;
const int DEFAULT_ROWS @private = 30;
const sz HISTORY_LINES @private = 10_000;
const int LINES_PER_WHEEL_STEP @private = 3;

<* Output is processed for at most this long before other events get their turn. *>
const long READ_SLICE @private = 4_000_000;
<* A program that announces a frame has to finish it within this time, in milliseconds. *>
const long SYNCHRONIZED_LIMIT @private = 150;
const long AUTOSCROLL_INTERVAL @private = 40;

<* In nanoseconds. *>
const long DOUBLE_CLICK_TIME @private = 400_000_000;
<* A click that only activates the window does not move the cursor of the shell. *>
const long FOCUS_CLICK_TIME @private = 200_000_000;

const uint BAR_COLOR @private = 0x3B4656;
const uint BAR_COLOR_ACTIVE @private = 0x6B7C94;

enum Drag @private
{
	NOTHING,
	SELECTION,
	SCROLL_BAR,
	<* The button was pressed for the program. *>
	REPORTED,
}

struct TerminalApp (WindowHandler)
{
	Window* window;
	View view;
	Terminal terminal;
	Pty pty;
	TitleBar title_bar;
	bool focused;
	Clock focused_since;

	<* Numbers of the frames that have to show a change, like those in Terminal. *>
	ulong layout_changed;
	ulong title_changed;
	ulong bar_changed;
	<* The frame shown last, 0 if there was none. *>
	ulong shown;
	CursorLook cursor;
	Rect thumb;
	uint background;

	<* In physical pixels. *>
	double pointer_x;
	double pointer_y;
	Drag drag;
	uint drag_button;
	<* Cell under the pointer in the latest report to the program. *>
	Position reported;
	double thumb_grip;
	bool over_bar;
	<* Consecutive clicks on the same cell. *>
	int clicks;
	Clock clicked;
	Position clicked_cell;
	TitleButton pressed_button;
	double scroll_rest;
	<* The link under the pointer while Ctrl is held, 0 for none. *>
	uint hovered_link;
	uint pressed_link;
	<* The key whose press was meant for the terminal itself, so its release is too. *>
	uint own_key;

	<* Deadlines, 0 if there is none. *>
	Clock show_anyway;
	Clock autoscroll;

	long bytes_read;
	fault failure;
}

fn void? run_terminal(Options options, KernelSet kernels)
{
	TerminalApp app = { .view.kernels = kernels, .layout_changed = 1, .title_changed = 1, .bar_changed = 1 };
	View* view = &app.view;
	defer app.free();
	view.load_fonts(options.font_path, options.font_size)!;
	app.terminal.init(DEFAULT_COLUMNS, DEFAULT_ROWS, HISTORY_LINES);
	app.terminal.version = VERSION;
	app.pty = pty::spawn(options.command, DEFAULT_COLUMNS, DEFAULT_ROWS, VERSION)!;

	app.window = wayland::open({
		.title = "baremTTY",
		.app_id = "baremtty",
		.width = view.width_for(DEFAULT_COLUMNS),
		.height = view.height_for(DEFAULT_ROWS),
		.undecorated = options.title_bar,
	}, &app)!;
	app.window.watch(app.pty.master);
	app.window.watch(app.pty.process);
	defer if (options.diagnostics) app.report(kernels);
	app.window.run()!;
	if (app.failure) return app.failure~;
}

fn void TerminalApp.free(&self)
{
	if (self.window) self.window.close();
	if (self.pty.pid || self.pty.master) self.pty.close();
	self.terminal.free();
	self.view.free();
}

fn void TerminalApp.report(&self, KernelSet kernels)
{
	report_window(self.window, kernels);
	io::eprintfn("columns=%d", self.terminal.columns);
	io::eprintfn("rows=%d", self.terminal.rows);
	io::eprintfn("history=%d", self.terminal.grid.history);
	io::eprintfn("bytes_read=%d", self.bytes_read);
}

// ---- Drawing ----

fn void TerminalApp.draw(&self, Framebuffer* target, FrameInfo* info) @dynamic
{
	if (catch err = self.update_layout(info))
	{
		log::error("cannot scale the font: %s", err);
		self.failure = err;
		self.window.request_close();
		return;
	}
	self.find_changes();

	Terminal* terminal = &self.terminal;
	View* view = &self.view;
	Canvas canvas = { target, view.kernels };
	ulong base = info.contents;
	bool everything = !base || self.layout_changed > base;
	if (everything) canvas.clear(self.background);

	if (view.title_height && (everything || self.title_changed > base))
	{
		String title = terminal.title();
		self.title_bar.draw(view, target, title.len ? title : "baremTTY");
	}
	Damage* damage = &info.damage;
	if (view.title_height && self.title_changed > self.shown) damage.add({ 0, 0, view.width, view.title_height });

	int first_damaged = -1;
	for (int row = 0; row <= view.rows; row++)
	{
		if (row < view.rows && (everything || self.row_changed(row, base))) view.draw_row(target, terminal, row, &self.cursor);
		bool damaged = row < view.rows && self.row_changed(row, self.shown);
		if (damaged && first_damaged < 0) first_damaged = row;
		if (!damaged && first_damaged >= 0)
		{
			damage.add(view.row_area(first_damaged, row - first_damaged));
			first_damaged = -1;
		}
	}
	if (everything || self.bar_changed > base) self.draw_bar(&canvas);
	if (self.bar_changed > self.shown) damage.add(view.bar_track());
	// Any change of the link redraws all rows.
	if (view.hovered_link) view.draw_status(target, terminal.link_uri(view.hovered_link));

	if (self.layout_changed > self.shown)
	{
		*damage = {};
		damage.add({ 0, 0, view.width, view.height });
	}
	// Not visible outside of the window, which an empty list would not say.
	if (!damage.count) damage.add({ 0, 0, 1, 1 });
	self.shown = terminal.drawn();
	info.contents = self.shown;
}

<* Whether a visible row differs from how it was in an earlier frame. *>
fn bool TerminalApp.row_changed(&self, int row, ulong frame)
{
	sz y = row - self.terminal.view;
	if (self.terminal.all_changed > frame) return true;
	return y >= 0 && self.terminal.row_changed[y] > frame;
}

fn void? TerminalApp.update_layout(&self, FrameInfo* info)
{
	if (self.title_bar.maximized != self.window.maximized)
	{
		self.title_bar.maximized = self.window.maximized;
		self.title_changed = self.terminal.frame;
	}
	if (!self.view.layout(info)!) return;
	self.layout_changed = self.terminal.frame;
	View* view = &self.view;
	Terminal* terminal = &self.terminal;
	bool same_cells = view.cell_width == terminal.cell_width && view.cell_height == terminal.cell_height;
	bool same_size = view.columns == terminal.columns && view.rows == terminal.rows;
	if (same_cells && same_size) return;
	terminal.cell_width = view.cell_width;
	terminal.cell_height = view.cell_height;
	if (!same_size)
	{
		terminal.resize(view.columns, view.rows);
		self.drag = NOTHING;
	}
	self.pty.resize(view.columns, view.rows, view.columns * view.cell_width, view.rows * view.cell_height);
}

<* Finds out about changes that are not recorded where they happen. *>
fn void TerminalApp.find_changes(&self)
{
	Terminal* terminal = &self.terminal;
	CursorLook cursor = {
		.visible = !terminal.modes.hide_cursor && terminal.cursor.y + terminal.view < terminal.rows,
		.focused = self.focused,
		.x = terminal.cursor.x,
		.y = terminal.cursor.y,
		.shape = terminal.cursor_shape,
		.color = terminal.palette.cursor,
	};
	if (cursor.x > 0 && terminal.grid.line(cursor.y).at(cursor.x).flags & term::WIDE_TAIL) cursor.x--;
	if (cursor != self.cursor)
	{
		terminal.refresh_row(self.cursor.y);
		terminal.refresh_row(cursor.y);
		self.cursor = cursor;
	}
	Rect thumb = self.view.bar_thumb(terminal);
	if (thumb.y != self.thumb.y || thumb.height != self.thumb.height)
	{
		self.thumb = thumb;
		self.bar_changed = terminal.frame;
	}
	uint background = terminal.modes.reverse_screen ? terminal.palette.foreground : terminal.palette.background;
	if (background != self.background)
	{
		// Also the color of the margins.
		self.background = background;
		self.layout_changed = terminal.frame;
	}
}

fn void TerminalApp.draw_bar(&self, Canvas* canvas)
{
	canvas.fill_rect(self.view.bar_track(), self.background);
	bool active = self.over_bar || self.drag == SCROLL_BAR;
	if (self.thumb.height) canvas.fill_rect(self.thumb, active ? BAR_COLOR_ACTIVE : BAR_COLOR);
}

// ---- The program ----

fn void TerminalApp.descriptor_ready(&self, CInt descriptor) @dynamic
{
	self.read_output();
	// Everything the program has written before its end was read above.
	if (descriptor == self.pty.process && self.pty.ended()) self.window.request_close();
}

fn void TerminalApp.read_output(&self)
{
	Terminal* terminal = &self.terminal;
	// As much as the kernel queues, so that the program can go on writing during feed().
	char[65536] buffer @noinit;
	Clock start = clock::now();
	bool changed;
	do
	{
		char[] data = self.pty.read(&buffer);
		if (!data.len) break;
		terminal.feed(data);
		self.bytes_read += data.len;
		changed = true;
	}
	while ((long)start.to_now() < READ_SLICE);

	if (terminal.reply.len())
	{
		self.pty.write(terminal.reply.str_view());
		terminal.reply.clear();
	}
	else
	{
		self.pty.flush();
	}
	if (self.pty.hung_up)
	{
		self.window.unwatch(self.pty.master);
	}
	else
	{
		self.window.watch(self.pty.master, self.pty.wants_to_write());
	}
	if (!changed) return;
	if (terminal.title_changed)
	{
		terminal.title_changed = false;
		self.window.set_title(terminal.title_length ? terminal.title() : "baremTTY");
		self.title_changed = terminal.frame;
	}
	self.hand_over_clipboard();
	if (!terminal.modes.synchronized)
	{
		self.show_anyway = (Clock)0;
		self.window.request_redraw();
	}
	else if (self.show_anyway == (Clock)0)
	{
		self.show_anyway = clock::now() + (NanoDuration)(SYNCHRONIZED_LIMIT * 1_000_000);
	}
	self.update_timer();
}

<* Text that the program has sent for the clipboard, see Terminal.allow_clipboard. *>
fn void TerminalApp.hand_over_clipboard(&self)
{
	Terminal* terminal = &self.terminal;
	if (!terminal.wants_clipboard && !terminal.wants_primary) return;
	log::debug("the program has set the clipboard (%d bytes)", terminal.clipboard.len());
	if (terminal.wants_clipboard) self.window.copy_text(terminal.clipboard.str_view());
	terminal.wants_clipboard = false;
	terminal.wants_primary = false;
	terminal.clipboard.clear();
}

fn void TerminalApp.send(&self, String data)
{
	self.pty.write(data);
	if (!self.pty.hung_up) self.window.watch(self.pty.master, self.pty.wants_to_write());
}

<* There is a single timer for both deadlines. *>
fn void TerminalApp.update_timer(&self)
{
	Clock next = self.show_anyway;
	if (next == (Clock)0 || (self.autoscroll != (Clock)0 && self.autoscroll < next)) next = self.autoscroll;
	if (next == (Clock)0)
	{
		self.window.stop_timer();
		return;
	}
	self.window.set_timer(math::max((long)(next - clock::now()) / 1_000_000, 0L));
}

fn void TerminalApp.timer_expired(&self) @dynamic
{
	Clock now = clock::now();
	if (self.show_anyway != (Clock)0 && now >= self.show_anyway)
	{
		self.terminal.modes.synchronized = false;
		self.show_anyway = (Clock)0;
		self.window.request_redraw();
	}
	if (self.autoscroll != (Clock)0 && now >= self.autoscroll)
	{
		self.autoscroll = (Clock)0;
		if (self.drag == SELECTION) self.drag_selection();
	}
	self.update_timer();
}

// ---- Keyboard ----

fn void TerminalApp.focus_changed(&self, bool focused) @dynamic
{
	self.focused = focused;
	self.focused_since = clock::now();
	self.title_bar.focused = focused;
	self.title_changed = self.terminal.frame;
	if (self.terminal.modes.focus_events) self.send(focused ? "\e[I" : "\e[O");
	self.window.request_redraw();
}

fn void TerminalApp.key_event(&self, KeyEvent* event) @dynamic
{
	if (event.is_modifier()) self.find_link(event.modifiers);
	if (event.pressed)
	{
		self.own_key = 0;
		if (self.shortcut(event))
		{
			self.own_key = event.code;
			return;
		}
	}
	else if (self.own_key && event.code == self.own_key)
	{
		self.own_key = 0;
		return;
	}
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	self.terminal.encode_key(event, &bytes);
	if (!bytes.len()) return;
	if (event.pressed && !event.is_modifier()) self.scroll_view(-self.terminal.view);
	self.send(bytes.str_view());
}

<* Handles the keys that belong to the terminal itself. *>
fn bool TerminalApp.shortcut(&self, KeyEvent* event)
{
	Modifiers held = event.modifiers;
	if (held.alt || held.logo) return false;
	if (held.shift && !held.ctrl)
	{
		switch (event.keysym)
		{
			case input::KEY_PAGE_UP:
			case input::KEY_KP_PAGE_UP:
				self.scroll_view(math::max(self.terminal.rows - 1, 1));
			case input::KEY_PAGE_DOWN:
			case input::KEY_KP_PAGE_DOWN:
				self.scroll_view(-(sz)math::max(self.terminal.rows - 1, 1));
			case input::KEY_HOME:
				self.scroll_view(self.terminal.grid.history);
			case input::KEY_END:
				self.scroll_view(-self.terminal.view);
			case input::KEY_INSERT:
				self.window.request_paste();
			default:
				return false;
		}
		return !self.terminal.in_alternate() || event.keysym == input::KEY_INSERT;
	}
	if (!held.ctrl) return false;
	switch (event.keysym)
	{
		case 'c':
		case 'C':
			if (!held.shift) return false;
			self.copy_selection();
		case 'v':
		case 'V':
			if (!held.shift) return false;
			self.window.request_paste();
		case '+':
		case '=':
		case input::KEY_KP_ADD:
			self.set_font_size(self.view.font_size + 1);
		case '-':
		case input::KEY_KP_SUBTRACT:
			self.set_font_size(self.view.font_size - 1);
		case '0':
			self.set_font_size(DEFAULT_FONT_SIZE);
		default:
			return false;
	}
	return true;
}

fn void TerminalApp.set_font_size(&self, int size)
{
	self.view.font_size = math::clamp(size, MIN_FONT_SIZE, MAX_FONT_SIZE);
	self.window.request_redraw();
}

fn void TerminalApp.copy_selection(&self)
{
	DString text;
	text.init(mem);
	defer text.free();
	self.terminal.copy_selection(&text);
	if (text.len()) self.window.copy_text(text.str_view());
}

fn void TerminalApp.text_pasted(&self, String text) @dynamic
{
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	self.terminal.encode_paste(text, &bytes);
	self.scroll_view(-self.terminal.view);
	self.send(bytes.str_view());
}

fn void TerminalApp.scroll_view(&self, sz count)
{
	sz before = self.terminal.view;
	self.terminal.scroll_view(count);
	if (self.terminal.view != before) self.window.request_redraw();
}

// ---- Pointer ----

fn void TerminalApp.pointer_event(&self, PointerEvent* event) @dynamic
{
	self.pointer_x = event.x * self.view.scale;
	self.pointer_y = event.y * self.view.scale;
	switch (event.action)
	{
		case PRESS:
			self.press(event);
		case RELEASE:
			self.release(event);
		case SCROLL:
			self.wheel(event);
		case ENTER:
		case MOTION:
			self.motion(event);
		case LEAVE:
			self.hover(NONE, false);
			self.show_link(0);
	}
}

// ---- Links ----

<* Looks for a link under the pointer. They only react while Ctrl is held. *>
fn void TerminalApp.find_link(&self, Modifiers held)
{
	uint link;
	Rect area = self.view.row_area(0, self.view.rows);
	if (held.ctrl && contains(area, self.pointer_x, self.pointer_y) && !self.reports_mouse())
	{
		Position cell = self.view.cell_at(self.pointer_x, self.pointer_y);
		if (cell.x < self.terminal.columns && cell.y < self.terminal.rows) link = self.terminal.link_at(cell.x, cell.y - self.terminal.view);
	}
	self.show_link(link);
}

fn void TerminalApp.show_link(&self, uint link)
{
	if (link == self.view.hovered_link) return;
	self.view.hovered_link = link;
	self.terminal.touch_all();
	self.window.request_redraw();
}

<* Only addresses for a browser or mail program. Others, like file:, could start programs. *>
fn bool may_open(String uri) @private
{
	const String[*] SCHEMES = { "http://", "https://", "mailto:" };
	foreach (scheme : SCHEMES)
	{
		if (uri.len > scheme.len && !uri[:scheme.len].compare_to_ignore_case(scheme)) return true;
	}
	return false;
}

<* Only called for a click of the user. The complete address was shown before. *>
fn void open_link(String uri) @private
{
	if (!may_open(uri))
	{
		log::warn("links of this kind are not opened: %s", uri);
		return;
	}
	if (catch pty::launch({ "xdg-open", uri })) log::warn("cannot open the link");
}

fn bool TerminalApp.over_bar_area(&self)
{
	Rect track = self.view.bar_track();
	// Reaches to the edge of the window.
	track.x -= 2 * self.view.scale;
	track.width = self.view.width - track.x;
	return self.thumb.height && contains(track, self.pointer_x, self.pointer_y);
}

<* An edge of the window that can be dragged at the position of the event. *>
fn ResizeEdge? TerminalApp.edge_at(&self, PointerEvent* event)
{
	if (self.window.fixed_edges || self.window.decorated) return NOTHING_HIT~;
	return resize_edge_at(event.x, event.y, self.window.width, self.window.height);
}

<* Whether the program wants mouse events. Shift always keeps them for the terminal. *>
fn bool TerminalApp.reports_mouse(&self)
{
	return self.terminal.modes.mouse != OFF && !self.window.held_modifiers().shift;
}

fn void TerminalApp.hover(&self, TitleButton button, bool bar)
{
	if (button != self.title_bar.hovered)
	{
		self.title_bar.hovered = button;
		self.title_changed = self.terminal.frame;
		self.window.request_redraw();
	}
	if (bar != self.over_bar)
	{
		self.over_bar = bar;
		self.bar_changed = self.terminal.frame;
		self.window.request_redraw();
	}
}

fn void TerminalApp.press(&self, PointerEvent* event)
{
	View* view = &self.view;
	if (self.drag != NOTHING) return; // another button is held
	if (event.button == input::BUTTON_LEFT)
	{
		if (try edge = self.edge_at(event))
		{
			self.window.begin_resize(edge);
			return;
		}
	}
	bool same_place = self.count_click();
	if (self.pointer_y < view.title_height)
	{
		self.press_title(event, same_place);
		return;
	}
	if (event.button == input::BUTTON_LEFT && self.over_bar_area())
	{
		// Keep the grabbed point under the pointer. Outside of the thumb, center it there first.
		double grabbed = self.pointer_y - self.thumb.y;
		self.thumb_grip = grabbed >= 0 && grabbed < self.thumb.height ? grabbed : self.thumb.height / 2.0;
		self.drag = SCROLL_BAR;
		self.bar_changed = self.terminal.frame;
		self.window.request_redraw();
		self.drag_bar();
		return;
	}
	Position cell = view.cell_at(self.pointer_x, self.pointer_y);
	if (self.reports_mouse())
	{
		int button = mouse_button(event.button);
		if (button == term::MOUSE_NONE) return;
		self.drag = REPORTED;
		self.drag_button = event.button;
		self.reported = cell;
		self.report_mouse(PRESS, button, cell);
		return;
	}
	if (event.button != input::BUTTON_LEFT) return;
	self.find_link(self.window.held_modifiers());
	self.pressed_link = self.view.hovered_link;
	bool selected = self.terminal.selection.active;
	self.drag = SELECTION;
	Point point = self.terminal.point_at(cell.x, cell.y);
	if (self.window.held_modifiers().shift && selected)
	{
		self.terminal.extend_selection(point);
	}
	else
	{
		self.terminal.start_selection(point, self.clicks == 2 ? SelectionUnit.WORD : self.clicks == 3 ? SelectionUnit.LINE : SelectionUnit.CELL);
	}
	self.window.request_redraw();
}

<* Counts up to three clicks in a row on the same cell. *>
fn bool TerminalApp.count_click(&self)
{
	Position cell = self.view.cell_at(self.pointer_x, self.pointer_y);
	Clock now = clock::now();
	bool again = self.clicks && (long)(now - self.clicked) < DOUBLE_CLICK_TIME && cell.x == self.clicked_cell.x && cell.y == self.clicked_cell.y;
	self.clicks = again && self.clicks < 3 ? self.clicks + 1 : 1;
	self.clicked = now;
	self.clicked_cell = cell;
	return again;
}

fn void TerminalApp.press_title(&self, PointerEvent* event, bool again)
{
	if (event.button == input::BUTTON_RIGHT)
	{
		self.window.show_menu((int)event.x, (int)event.y);
		return;
	}
	if (event.button != input::BUTTON_LEFT) return;
	self.pressed_button = button_at(&self.view, self.pointer_x, self.pointer_y);
	if (self.pressed_button != NONE) return;
	if (again)
	{
		self.clicks = 0;
		self.window.toggle_maximized();
		return;
	}
	self.window.begin_move();
}

fn void TerminalApp.release(&self, PointerEvent* event)
{
	if (event.button == input::BUTTON_LEFT && self.pressed_button != NONE)
	{
		TitleButton button = self.pressed_button;
		self.pressed_button = NONE;
		if (button != button_at(&self.view, self.pointer_x, self.pointer_y)) return;
		switch (button)
		{
			case MINIMIZE: self.window.minimize();
			case MAXIMIZE: self.window.toggle_maximized();
			case CLOSE:    self.window.request_close();
			default:       break;
		}
		return;
	}
	Drag drag = self.drag;
	if (drag == NOTHING || (drag == REPORTED ? event.button != self.drag_button : event.button != input::BUTTON_LEFT)) return;
	self.drag = NOTHING;
	switch (drag)
	{
		case REPORTED:
			self.report_mouse(RELEASE, mouse_button(event.button), self.view.cell_at(self.pointer_x, self.pointer_y));
		case SCROLL_BAR:
			self.bar_changed = self.terminal.frame;
			self.window.request_redraw();
		case SELECTION:
			self.autoscroll = (Clock)0;
			self.update_timer();
			if (self.terminal.selection.active) break;
			if (self.pressed_link)
			{
				self.find_link(self.window.held_modifiers());
				if (self.view.hovered_link == self.pressed_link) open_link(self.terminal.link_uri(self.pressed_link));
				break;
			}
			self.move_shell_cursor();
		default:
			break;
	}
}

<*
 Takes the cursor of the shell to the clicked character by sending arrow keys, which every line
 editor understands. Programs that read lines on their own would misunderstand them, so only the
 shell gets any.
*>
fn void TerminalApp.move_shell_cursor(&self)
{
	Terminal* terminal = &self.terminal;
	if (terminal.in_alternate() || terminal.view || (long)(clock::now() - self.focused_since) < FOCUS_CLICK_TIME) return;
	if (!self.pty.in_foreground()) return;
	Position cell = self.view.cell_at(self.pointer_x, self.pointer_y);
	int distance = terminal.distance_from_cursor(terminal.point_at(cell.x, cell.y));
	if (!distance) return;
	KeyEvent key = { .keysym = distance < 0 ? input::KEY_LEFT : input::KEY_RIGHT, .pressed = true };
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	for (int i = 0; i < math::abs(distance); i++) terminal.encode_key(&key, &bytes);
	self.send(bytes.str_view());
}

fn void TerminalApp.motion(&self, PointerEvent* event)
{
	switch (self.drag)
	{
		case SCROLL_BAR:
			self.drag_bar();
			return;
		case SELECTION:
			self.drag_selection();
			return;
		default:
			break;
	}
	Position cell = self.view.cell_at(self.pointer_x, self.pointer_y);
	bool inside = self.pointer_y >= self.view.title_height;
	if (self.drag == REPORTED || (inside && self.reports_mouse()))
	{
		if (cell.x != self.reported.x || cell.y != self.reported.y)
		{
			self.reported = cell;
			self.report_mouse(MOVE, self.drag == REPORTED ? mouse_button(self.drag_button) : term::MOUSE_NONE, cell);
		}
	}
	self.find_link(self.window.held_modifiers());
	bool bar = self.over_bar_area();
	self.hover(button_at(&self.view, self.pointer_x, self.pointer_y), bar);
	ZString cursor = inside && !bar && !self.reports_mouse() ? (ZString)"text" : (ZString)"default";
	if (self.view.hovered_link) cursor = "pointer";
	if (try edge = self.edge_at(event)) cursor = resize_cursor(edge);
	self.window.set_cursor(cursor);
}

fn void TerminalApp.drag_bar(&self)
{
	sz view = self.view.view_for_thumb(&self.terminal, self.pointer_y - self.thumb_grip);
	self.scroll_view(view - self.terminal.view);
}

fn void TerminalApp.drag_selection(&self)
{
	Terminal* terminal = &self.terminal;
	Rect area = self.view.row_area(0, self.view.rows);
	// Beyond the edge, the text scrolls as long as the pointer stays there.
	bool above = self.pointer_y < area.y;
	int bottom = area.y + area.height;
	bool below = self.pointer_y >= bottom;
	if (above || below)
	{
		if (self.autoscroll == (Clock)0)
		{
			self.scroll_view(above ? 1 : -1);
			self.autoscroll = clock::now() + (NanoDuration)(AUTOSCROLL_INTERVAL * 1_000_000);
			self.update_timer();
		}
	}
	else if (self.autoscroll != (Clock)0)
	{
		self.autoscroll = (Clock)0;
		self.update_timer();
	}
	Position cell = self.view.cell_at(self.pointer_x, self.pointer_y);
	Point point = terminal.point_at(cell.x, cell.y);
	Selection* selection = &terminal.selection;
	bool moved = point.line != selection.anchor.line || point.x != selection.anchor.x;
	if (!selection.active && !moved) return;
	if (selection.active && point.line == selection.head.line && point.x == selection.head.x) return;
	terminal.extend_selection(point);
	self.window.request_redraw();
}

fn int mouse_button(uint button) @private
{
	switch (button)
	{
		case input::BUTTON_LEFT:   return term::MOUSE_LEFT;
		case input::BUTTON_MIDDLE: return term::MOUSE_MIDDLE;
		case input::BUTTON_RIGHT:  return term::MOUSE_RIGHT;
		default:                   return term::MOUSE_NONE;
	}
}

fn void TerminalApp.report_mouse(&self, MouseAction action, int button, Position cell)
{
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	self.terminal.encode_mouse(action, button, cell.x, cell.y, self.window.held_modifiers(), &bytes);
	self.send(bytes.str_view());
}

fn void TerminalApp.wheel(&self, PointerEvent* event)
{
	Terminal* terminal = &self.terminal;
	int lines = event.scroll_steps * LINES_PER_WHEEL_STEP;
	if (!event.scroll_steps)
	{
		// Collect small movements until they make up a line.
		self.scroll_rest += event.scroll_distance * self.view.scale / self.view.cell_height;
		lines = (int)self.scroll_rest;
		self.scroll_rest -= lines;
	}
	if (!lines) return;
	if (self.window.held_modifiers().ctrl)
	{
		self.set_font_size(self.view.font_size + (lines < 0 ? 1 : -1));
		return;
	}
	if (self.reports_mouse())
	{
		int count = event.scroll_steps ? math::abs(event.scroll_steps) : math::abs(lines);
		Position cell = self.view.cell_at(self.pointer_x, self.pointer_y);
		for (int i = 0; i < count; i++) self.report_mouse(PRESS, lines < 0 ? term::MOUSE_WHEEL_UP : term::MOUSE_WHEEL_DOWN, cell);
		return;
	}
	if (!terminal.in_alternate())
	{
		self.scroll_view(-(sz)lines);
		return;
	}
	if (terminal.modes.no_alternate_scroll) return;
	// Pagers and editors without mouse support scroll with the arrow keys.
	KeyEvent key = { .keysym = lines < 0 ? input::KEY_UP : input::KEY_DOWN, .pressed = true };
	DString bytes;
	bytes.init(mem);
	defer bytes.free();
	for (int i = 0; i < math::abs(lines); i++) terminal.encode_key(&key, &bytes);
	self.send(bytes.str_view());
}
